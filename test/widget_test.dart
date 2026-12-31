import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pure_deficit/ai.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:sqflite/sqflite.dart';

class _Provider extends Fake implements ApiProvider {
  @override
  final String id, baseUrl, modelName;
  _Provider(this.id, this.baseUrl, this.modelName);
}

class _Apis extends Fake implements ApiStore {
  final ApiProvider selected, alternate;
  _Apis(this.selected, this.alternate);
  @override
  Future<ApiProvider?> active() async => selected;
  @override
  Future<ApiProvider?> find(String id) async =>
      id == alternate.id ? alternate : null;
  @override
  Future<String> keyFor(String id, {String? baseUrl}) async => 'test-only-$id';
}

class _UsageDb extends Fake implements Database {
  final rows = <RowData>[];
  @override
  Future<int> insert(
    String table,
    RowData values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    expect(table, 'api_usage_logs');
    rows.add(values);
    return rows.length;
  }
}

class _Store extends Fake implements LocalDb {
  @override
  final _UsageDb db = _UsageDb();
  @override
  final ApiStore apis;
  _Store(this.apis);
}

void main() {
  test('四种请求逐笔计量，本地回环验证用量、图片估算、失败及指定卡片测试', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final bodies = <Map>[];
    var status = 200, reply = <String, Object?>{}, includeUsage = true;
    server.listen((request) async {
      expect(request.uri.path, '/v1/chat/completions');
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      bodies.add(body);
      expect(
        request.headers.value('Authorization'),
        'Bearer test-only-${body['model']}',
      );
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          if (includeUsage)
            'usage': {
              'prompt_tokens': 120,
              'completion_tokens': 15,
              'total_tokens': 135,
            },
          if (status != 200) 'error': {'message': 'test-only-primary'},
          'choices': [
            {
              'message': {'content': '模型输出： ${jsonEncode(reply)}'},
            },
          ],
        }),
      );
      await request.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}';
    final store = _Store(
      _Apis(
        _Provider('primary', url, 'primary'),
        _Provider('other', url, 'other'),
      ),
    );
    final ledger = Ledger(store)
      ..profile = const Plan({
        'start': 70,
        'target': 65,
        'days': 100,
        'height': 170,
        'age': 31,
        'sex': '男',
        'activity': 1.2,
        'began': '2026-12-01',
      })
      ..kg = 70.2
      ..entries = [
        {'category': '早餐', 'kcal': 150},
        {'category': '午餐', 'kcal': 410},
        {'category': '晚餐', 'kcal': 660},
      ];
    final snapshot = ledger.snapshot();
    reply = {
      'items': [
        {'name': '小米粥', 'kcal': 130},
      ],
      'next_meal_advice': '下一餐建议',
      'advice': '旧版字段',
    };
    includeUsage = false;
    final dir = await Directory.systemTemp.createTemp('meal-images');
    addTearDown(() => dir.delete(recursive: true));
    final first = await File(
      '${dir.path}/before.jpg',
    ).writeAsBytes([255, 216, 255, 217]);
    final second = await File('${dir.path}/after.jpg').writeAsBytes([1, 2, 3]);
    await AiService.estimate(
      store,
      'consult',
      snapshot,
      imagePaths: [first.path, second.path],
    );
    expect(
      bodies.first['messages'][1]['content'][1]['image_url']['url'],
      'data:image/jpeg;base64,/9j/2Q==',
    );
    final blocks = bodies.first['messages'][1]['content'] as List;
    expect(blocks.map((b) => b['type']), ['text', 'image_url', 'image_url']);
    expect(blocks.last['image_url']['url'], 'data:image/jpeg;base64,AQID');
    final rows = store.db.rows;
    expect(rows.single['is_estimated'], 1);
    expect(rows.single['prompt_tokens'], greaterThan(300));
    expect(rows.single['completion_tokens'], greaterThan(0));
    final imageTokens = rows.single['prompt_tokens'] as int;
    await AiService.estimate(store, 'consult', snapshot);
    // Photos also add a separate system instruction. Exclude that text
    // when checking that each of the two images costs 300 estimated tokens.
    int systemTokens(Map body) {
      final text = body['messages'][0]['content'] as String;
      final ascii = text.runes.where((r) => r <= 127).length;
      return (ascii + 3) ~/ 4 + text.runes.length - ascii;
    }

    final extraText = systemTokens(bodies.first) - systemTokens(bodies.last);
    expect(imageTokens - (rows.last['prompt_tokens'] as int) - extraText, 600);
    includeUsage = true;
    expect((await AiService.estimate(store, 'log', snapshot)).advice, '下一餐建议');
    expect(bodies.last['messages'][0]['content'], contains('next_meal_advice'));
    expect(rows.last['prompt_tokens'], 120);
    expect(rows.last['completion_tokens'], 15);
    expect(rows.last['total_tokens'], 135);
    expect(rows.last['is_estimated'], 0);
    reply = {'advice': '本地回环验证'};
    expect(await AiService.refreshAdvice(store, snapshot), '本地回环验证');
    for (final body in bodies.skip(1)) {
      final messages = body['messages'] as List;
      final state = jsonDecode(messages[1]['content'])['状态快照'];
      expect(state['今日基础摄入预算（千卡）'], 1552);
      expect(state['今日累计已摄入（千卡）'], 1220);
      expect(state['今日已记录运动消耗（千卡）'], 0);
      expect(state['今日剩余可摄入（千卡）'], 332);
      expect(messages[0]['content'], contains('记录运动消耗会增加剩余额度'));
    }
    ledger.entries.add({'category': '运动', 'kcal': 200});
    expect(ledger.todayTotalBurned, 2137);
    expect(ledger.targetDeficit, 385);
    expect(ledger.todayBudget, 1752);
    expect(ledger.snapshot()['今日动态预算（千卡）'], ledger.todayBudget);
    expect(ledger.snapshot()['今日累计已摄入（千卡）'], 1220);
    expect(ledger.snapshot()['今日剩余可摄入（千卡）'], 532);
    ledger.entries.add({'category': '加餐', 'kcal': 100});
    expect(ledger.snapshot()['今日剩余可摄入（千卡）'], 432);
    final originalPlan = ledger.profile!;
    ledger.profile = Plan({...originalPlan.row, 'days': 10});
    expect(ledger.todayBudget, 0);
    expect(ledger.remainingKcal, -1320);
    ledger.profile = originalPlan;
    reply = {'ok': true};
    expect(
      await AiService.testProvider(store, 'other'),
      rows.last['latency_ms'],
    );
    expect(rows.last['provider_id'], 'other');
    expect(bodies.last['model'], 'other');
    expect(jsonEncode(bodies.last), isNot(contains('状态快照')));
    status = 429;
    await expectLater(
      AiService.refreshAdvice(store, snapshot),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'redacted error',
          allOf(contains('429'), isNot(contains('test-only'))),
        ),
      ),
    );
    expect(rows.last['is_success'], 0);
    expect(rows.last['provider_id'], 'primary');
    expect(rows.last['total_tokens'], 135);
    status = 200;
    includeUsage = false;
    reply = {'ok': false};
    await expectLater(
      AiService.testProvider(store, 'other'),
      throwsFormatException,
    );
    expect(rows.last['is_success'], 0);
    expect(rows.last['is_estimated'], 1);
    expect(rows.map((r) => r['request_type']), [
      'consult',
      'consult',
      'log',
      'refresh_advice',
      'test',
      'refresh_advice',
      'test',
    ]);
    expect(rows.length, bodies.length);
    for (final row in rows) {
      expect(
        row['logical_date'],
        logicalDate(
          DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
        ),
      );
      expect(row['latency_ms'], greaterThanOrEqualTo(0));
    }
  });

  test('逻辑日从当地凌晨四点开始', () {
    expect(logicalDate(DateTime(2024, 3, 1, 3, 59)), '2024-02-29');
    expect(logicalDate(DateTime(2024, 3, 1, 4)), '2024-03-01');
    expect(logicalDate(DateTime(2026, 1, 1, 0)), '2025-12-31');
  });
  test('按初始体重计算周期，按当前体重计算预算', () {
    final row = {
      'id': 1,
      'start': 75.0,
      'target': 65.0,
      'height': 175.0,
      'age': 30,
      'activity': 1.2,
      'sex': '男',
    };
    final p = Plan(row);
    expect(p.days, 172);
    expect(p.bmr(72), 1668.75);
    expect(p.base(72), 2002.5);
    expect(p.deficit, 448);
    expect(p.budget(72), 2003 - 448);
    expect(Plan({...row, 'sex': '女'}).bmr(72), 1502.75);
    expect(Plan({...row, 'days': 90}).deficit, greaterThan(800));
  });
  test('带围栏、说明和字符串括号的中转响应', () {
    expect(
      decodeReply('分析如下：\n```json\n{"advice":"吃点 {蔬菜}"}\n```')['advice'],
      '吃点 {蔬菜}',
    );
    expect(() => decodeReply('无结果'), throwsFormatException);
    expect(
      () => Estimate.parse({
        'items': [
          {'name': '米饭', 'kcal': -5},
        ],
      }),
      throwsFormatException,
    );
  });
  test('兼容根地址、v1 和完整端点', () {
    for (final url in [
      'https://example.com',
      'https://example.com/v1/',
      'https://example.com/v1/chat/completions',
    ]) {
      expect(ApiConfig(url, '', 'model').endpoint.path, '/v1/chat/completions');
    }
  });
}
