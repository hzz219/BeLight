import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pure_deficit/ai.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/entry_sheet.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/table_capture.dart';
import 'package:pure_deficit/table_reading.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

ApiProvider _provider([
  String url = 'https://gateway.invalid/v1',
  String model = 'vision',
]) => ApiProvider.fromRow({
  'id': 'abc',
  'name': '测试接口',
  'base_url': url,
  'model_name': model,
  'is_active': 1,
});

class _Apis extends Fake implements ApiStore {
  ApiProvider? current = _provider();
  String credential = 'fake-only';
  @override
  Future<ApiProvider?> active() async => current;
  @override
  Future<String> keyFor(String id, {String? baseUrl}) async => credential;
}

class _Usage extends Fake implements Database {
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

class _Camera extends TableCamera {
  final calls = <ImageSource>[];
  bool denied = false, cancel = false;
  @override
  Future<XFile?> pick(ImageSource source) async {
    calls.add(source);
    if (denied) throw const FormatException('未授权');
    return cancel ? null : XFile('fake.jpg');
  }

  @override
  Future<XFile?> recover() async => XFile('lost.jpg');
  @override
  Future<Uint8List> prepare(XFile file, bool camera) async {
    onPrepare?.call();
    return _jpeg;
  }

  void Function()? onPrepare;
}

class _Ledger extends Ledger {
  _Ledger(super.store) {
    profile = const Plan({'id': 1});
    date = '2026-12-28';
  }
  TableMeal? saved;
  TableReading? result;
  int completed = 0;
  Uint8List? jpeg;
  @override
  Future<TableMeal?> saveTable({
    required int owner,
    required String day,
    required String meal,
    Uint8List? photo,
    String? captureId,
    bool pending = false,
  }) async {
    jpeg = photo;
    return saved = TableMeal(
      owner: owner,
      day: day,
      meal: meal,
      token: captureId!,
      hasPhoto: photo != null,
      status: pending ? 'pending' : 'local',
    );
  }

  @override
  Future<Uint8List?> tablePhoto(TableMeal meal) async =>
      meal.token == saved?.token ? jpeg : null;
  @override
  Future<TableMeal?> beginTableRetry(TableMeal meal) async => saved = TableMeal(
    owner: meal.owner,
    day: meal.day,
    meal: meal.meal,
    token: 'retry',
    hasPhoto: true,
    status: 'pending',
  );
  @override
  Future<void> finishTable(TableMeal meal, TableReading? reading) async {
    expect(meal.token, saved?.token);
    result = reading;
    saved = TableMeal(
      owner: meal.owner,
      day: meal.day,
      meal: meal.meal,
      token: meal.token,
      hasPhoto: true,
      status: reading == null ? 'failed' : 'ready',
    );
    completed++;
  }
}

class _Store extends Fake implements LocalDb {
  final prefs = <String, String>{};
  @override
  Future<void> setPref(String key, String value) async {
    prefs[key] = value;
  }

  @override
  Future<String?> pref(String key) async => prefs[key];
  @override
  final _Apis apis = _Apis();
  @override
  final _Usage db = _Usage();
}

http.Response _response(String content) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'choices': [
        {
          'message': {'content': content},
        },
      ],
      'usage': {
        'prompt_tokens': 12,
        'completion_tokens': 4,
        'total_tokens': 16,
      },
    }),
  ),
  200,
);
const _valid = {
  'dishes': ['清蒸鱼', '青菜'],
  'confidence': 'high',
  'advice': '先尝清蒸鱼，再配青菜。',
};
final _jpeg = Uint8List.fromList([255, 216, 255, 217]);
void main() {
  late _Store store;
  late AiDestination target;
  setUp(() {
    store = _Store();
    target = AiDestination(_provider());
    SharedPreferences.setMockInitialValues({});
  });
  Future<TableReading> read({
    bool allowed = true,
    Uint8List? photo,
    Duration timeout = const Duration(seconds: 1),
  }) => AiService.readTable(
    store,
    photo ?? _jpeg,
    destination: target,
    stillAllowed: () async => allowed,
    timeout: timeout,
  );

  test('整桌只发一张图片和任务，禁止重定向，逐笔计量', () async {
    final reading = await http.runWithClient(
      () => read(),
      () => MockClient((r) async {
        expect(r.url, target.endpoint);
        expect(r.followRedirects, isFalse);
        expect(r.headers['Authorization'], 'Bearer fake-only');
        final payload = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
        expect(payload.keys, unorderedEquals(['model', 'messages']));
        expect(payload['model'], 'vision');
        expect(payload['messages'], [
          {'role': 'system', 'content': tablePrompt},
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': '识别这桌菜'},
              {
                'type': 'image_url',
                'image_url': {'url': 'data:image/jpeg;base64,/9j/2Q=='},
              },
            ],
          },
        ]);
        expect(
          jsonEncode(payload),
          isNot(matches('体重|步数|账本|档案|状态快照|fake-only')),
        );
        return _response(jsonEncode(_valid));
      }),
    );
    expect(reading.dishes, _valid['dishes']);
    expect(reading.advice, _valid['advice']);
    expect(reading.uncertain, isFalse);
    expect(store.db.rows.single['total_tokens'], 16);
    expect(store.db.rows.single['is_success'], 1);
    expect(store.db.rows.single['request_type'], 'consult');
  });

  test('默认本地，授权绑定角色、完整端点和模型，清除可撤销', () async {
    expect(await TablePermission.allowed(1, target), isFalse);
    await TablePermission.set(1, target);
    expect(await TablePermission.allowed(1, target), isTrue);
    expect(await TablePermission.allowed(2, target), isFalse);
    for (final p in [
      _provider('https://gateway.invalid/v2'),
      _provider('https://gateway.invalid/v1', 'other'),
    ]) {
      expect(await TablePermission.allowed(1, AiDestination(p)), isFalse);
    }
    await TablePermission.set(1, null);
    expect(await TablePermission.allowed(1, target), isFalse);
    await TablePermission.set(1, target);
    await TablePermission.resetAll();
    expect(await TablePermission.allowed(1, target), isFalse);
  });
  test('密钥缺失、未授权、无配置、换接口和过大图片均无请求', () async {
    var calls = 0;
    await http.runWithClient(
      () async {
        await expectLater(read(allowed: false), throwsFormatException);
        await expectLater(
          read(photo: Uint8List(AiService.maxTableBytes + 1)),
          throwsFormatException,
        );
        await expectLater(read(photo: Uint8List(4)), throwsFormatException);
        store.apis.current = _provider('https://another.invalid');
        await expectLater(read(), throwsFormatException);
        store.apis.current = _provider();
        store.apis.credential = '';
        expect(await AiDestination.current(store), isNull);
        await expectLater(read(), throwsFormatException);
        store.apis.current = null;
        await expectLater(read(), throwsFormatException);
      },
      () => MockClient((_) async {
        calls++;
        return _response('{}');
      }),
    );
    expect(calls, 0);
    expect(store.db.rows, isEmpty);
  });

  test('超时、断网、非 JSON、未知菜均失败，不能返回个人热量', () async {
    for (final handler in <Future<http.Response> Function(http.Request)>[
      (_) async => _response('{"dishes":["鱼"]'),
      (_) async => _response('{"items":[{"name":"菜","kcal":0}]}'),
      (_) async => _response('{"dishes":["未知菜","不明","100克"]}'),
      (_) async => _response('{"dishes":[]}'),
      (_) async => http.Response('gateway', 503),
      (_) async => throw http.ClientException('offline'),
      (_) => Completer<http.Response>().future,
    ]) {
      await http.runWithClient(() async {
        await expectLater(
          read(timeout: const Duration(milliseconds: 30)),
          throwsFormatException,
        );
      }, () => MockClient(handler));
    }
    expect(store.db.rows.length, 7);
    expect(store.db.rows.every((r) => r['is_success'] == 0), isTrue);
  });
  test('过滤编造份量、医疗与额度建议，不清楚只给搭配', () {
    for (final suggestion in [
      '清蒸鱼吃200克',
      '青菜可治病',
      '青菜吃半盘',
      '尚余五百大卡',
      '服用降压药',
    ]) {
      final v = parseTableReading({
        ..._valid,
        'confidence': 'low',
        'advice': suggestion,
        'kcal': 500,
      });
      expect(v.uncertain, isTrue);
      expect(v.advice, '先尝尝清蒸鱼，再配青菜。');
    }
  });

  test('个人餐保留合法 kcal，屏蔽旧余额，拒绝无备注整桌', () async {
    final dir = await Directory.systemTemp.createTemp('table-ai-');
    addTearDown(() => dir.delete(recursive: true));
    final photo = await File('${dir.path}/single.jpg').writeAsBytes(_jpeg);
    const item = {'name': '牛肉面', 'kcal': 520};
    var data = <String, dynamic>{
      'items': [item],
      'advice': '还剩 1512 千卡',
    };
    await http.runWithClient(() async {
      final result = await AiService.estimate(
        store,
        'consult',
        {},
        imagePaths: [photo.path],
      );
      expect(result.items.single['kcal'], 520);
      expect(result.advice, isEmpty);
      await expectLater(
        AiService.refreshAdvice(store, {}),
        throwsFormatException,
      );
      for (final response in [
        {
          'shared_table': true,
          'items': [item],
        },
        {
          'items': [item, item, item],
        },
      ]) {
        data = response;
        await expectLater(
          AiService.estimate(
            store,
            'log',
            {},
            imagePaths: [photo.path],
            note: '\n当前选择：晚餐',
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              '引导',
              contains('拍整桌'),
            ),
          ),
        );
      }
    }, () => MockClient((_) async => _response(jsonEncode(data))));
  });

  testWidgets('未配置时可只留本机，个人表单暂留后仍可手工填写', (t) async {
    store.apis.current = null;
    final l = Ledger(store)..profile = const Plan({'id': 1});
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () => captureTable(c),
                    child: const Text('整桌'),
                  ),
                  TextButton(
                    onPressed: () => openComposer(c, consult: true),
                    child: const Text('咨询'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    await tap('整桌');
    expect(find.text('拍照 · 只留本机'), findsOneWidget);
    expect(find.text('不拍照，只留记录'), findsNothing);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tap('咨询');
    await t.enterText(find.byType(TextField), '面条');
    await t.pumpAndSettle();
    await tap('开始 AI 分析');
    expect(find.textContaining('请先在设置中配置接口'), findsOneWidget);
    await tap('暂留输入并退出（本次运行有效）');
    await tap('咨询');
    await tap('继续上次暂留的输入');
    expect(find.text('面条'), findsOneWidget);
    expect(find.text('手动估算'), findsOneWidget);
    expect(l.pendingDraft, isNull);
    expect(store.db.rows, isEmpty);
  });

  testWidgets('一次快门，失败可用同一张重试，先写本机再联网', (t) async {
    final l = _Ledger(store);
    final camera = _Camera();
    var calls = 0;
    final pending = Completer<http.Response>();
    http.Client client() => MockClient((request) async {
      expect(l.saved?.status, 'pending');
      expect(l.jpeg, _jpeg);
      calls++;
      return calls == 1 ? pending.future : _response(jsonEncode(_valid));
    });
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () => http.runWithClient(
                      () => captureTable(c, meal: '晚餐', picker: camera),
                      client,
                    ),
                    child: const Text('整桌'),
                  ),
                  TextButton(
                    onPressed: () => http.runWithClient(
                      () => Future.wait([
                        retryTable(c, l.saved!),
                        retryTable(c, l.saved!),
                      ]),
                      client,
                    ),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    await tap('整桌');
    expect(find.text('拍照 · 只留本机'), findsOneWidget);
    await tap('允许此角色用这个接口识别整桌照');
    await tap('拍照并识别');
    expect(camera.calls, [ImageSource.camera]);
    expect(calls, 1);
    expect(l.completed, 0);
    await tap('重试');
    expect(calls, 1);
    expect(l.saved?.meal, '晚餐');
    expect(l.saved?.owner, 1);
    expect(l.saved?.day, '2026-12-28');
    expect(store.prefs['table_capture'], '');
    pending.complete(_response('{}'));
    await t.pumpAndSettle();
    expect(l.completed, 1);
    expect(l.result, isNull);
    await tap('重试');
    expect(calls, 2);
    expect(l.completed, 2);
    expect(l.result?.dishes, _valid['dishes']);
    expect(camera.calls.length, 1);
    expect(l.saved?.token, 'retry');
  });

  testWidgets('取消不写入，拒权可无图保留，恢复沿用原角色和日期且不上传', (t) async {
    final l = _Ledger(store);
    final camera = _Camera()..cancel = true;
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () =>
                        captureTable(c, meal: '早餐', picker: camera),
                    child: const Text('整桌'),
                  ),
                  TextButton(
                    onPressed: () => recoverTable(c, picker: camera),
                    child: const Text('恢复'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    await tap('整桌');
    await tap('从相册选一张 · 只留本机');
    expect(camera.calls.single, ImageSource.gallery);
    expect(l.saved, isNull);
    camera.denied = true;
    await tap('整桌');
    expect(camera.calls.last, ImageSource.camera);
    expect(find.text('拍照 · 只留本机'), findsNothing);
    expect(find.text('无图留记录'), findsNothing);
    await tap('返回');
    expect(l.saved, isNull);
    await TablePermission.set(2, target);
    store.prefs['table_capture'] = jsonEncode({
      'id': 'old',
      'owner': 2,
      'day': '2026-12-27',
      'meal': '晚餐',
      'camera': true,
    });
    await tap('恢复');
    expect(l.saved?.owner, 2);
    expect(l.saved?.day, '2026-12-27');
    expect(l.saved?.meal, '晚餐');
    expect(l.saved?.token, 'old');
    expect(l.saved?.status, 'local');
    expect(l.saved?.hasPhoto, isTrue);
    expect(store.prefs['table_capture'], '');
    expect(store.db.rows, isEmpty);
  });

  for (final dish in [
    '地三鲜',
    '三杯鸡',
    '四季豆',
    '五花肉',
    '鱼香肉丝',
    '蚂蚁上树',
    '西红柿炒蛋',
    '干煸四季豆',
    '红烧五花肉',
  ]) {
    test('可识别菜名 $dish', () {
      final reading = parseTableReading({
        ..._valid,
        'dishes': [dish],
        'advice': '先尝$dish。',
      });
      expect(reading.dishes, [dish]);
      expect(reading.advice, '先尝$dish。');
      expect(reading.uncertain, isFalse);
    });
  }
  for (final dish in [
    '清蒸鱼几块',
    '青菜能量偏高',
    '鱼肉一百克',
    '五花肉两片',
    '每人吃三杯鸡',
    '半碗地三鲜',
    '四季豆少许',
    '两份蚂蚁上树',
    '西红柿炒蛋200克',
    '吃鱼降血压',
    '鱼肉可治疗疾病',
    '个人热量五百千卡',
    '三杯鸡每人几口',
    '三杯鸡五十克',
    '吃完一整盘鱼',
    '青菜剩余预算',
  ]) {
    test('拒绝菜名夹带用量或诊疗 $dish', () {
      expect(
        () => parseTableReading({
          ..._valid,
          'dishes': [dish],
        }),
        throwsFormatException,
      );
      final result = parseTableReading({
        ..._valid,
        'dishes': ['青菜', dish],
        'advice': '先尝$dish。',
      });
      expect(result.dishes, ['青菜']);
      expect(result.uncertain, isTrue);
      expect(result.advice, isNot(contains(dish)));
    });
  }

  test('单人盖饭或一人多配菜可保留个人餐，多人共享信号优先', () async {
    final dir = await Directory.systemTemp.createTemp('single-');
    addTearDown(() => dir.delete(recursive: true));
    final photo = await File('${dir.path}/meal.jpg').writeAsBytes(_jpeg);
    var data = <String, dynamic>{};
    Future<Estimate> send(String mode, {String note = ''}) =>
        AiService.estimate(
          store,
          mode,
          {},
          imagePaths: [photo.path],
          note: '$note\n当前选择：午餐',
        );
    List<RowData> dishes(String main) => [
      for (final name in [main, '西红柿炒蛋', '四季豆', '豆腐'])
        {'name': name, 'kcal': 110},
    ];
    await http.runWithClient(() async {
      for (final mode in ['consult', 'log']) {
        for (final main in ['鱼香肉丝盖饭', '一人份套餐', '单人餐盘']) {
          data = {'items': dishes(main)};
          expect((await send(mode)).items.length, 4);
        }
        data = {'items': dishes('米饭'), 'shared_table': false};
        expect((await send(mode)).items.length, 4);
        data = {'items': dishes('米饭')};
        expect((await send(mode, note: '我一个人的午餐')).items.length, 4);
        await expectLater(send(mode), throwsFormatException);
        await expectLater(send(mode, note: '晚饭'), throwsFormatException);
        for (final shared in [
          {'items': dishes('一人份套餐'), 'shared_table': true},
          {'items': dishes('盖饭'), 'shared_table': 'TRUE'},
          {'items': dishes('盖饭'), 'comment': '多人合餐'},
          {'items': dishes('米饭'), 'shared_table': false, 'reason': '四人共享一桌'},
          {
            'items': [
              {'name': '四人份套餐', 'kcal': 900},
            ],
          },
        ]) {
          data = shared;
          await expectLater(send(mode), throwsFormatException);
        }
      }
    }, () => MockClient((_) async => _response(jsonEncode(data))));
  });

  testWidgets('已授权直接打开相机，连点一次拍摄只发送一次', (t) async {
    final l = _Ledger(store);
    final camera = _Camera();
    await TablePermission.set(1, target);
    var calls = 0;
    http.Client client() => MockClient((_) async {
      calls++;
      return _response(jsonEncode(_valid));
    });
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                onPressed: () => http.runWithClient(
                  () => Future.wait([
                    for (var i = 0; i < 2; i++)
                      captureTable(c, meal: '午餐', picker: camera),
                  ]),
                  client,
                ),
                child: const Text('拍整桌'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('拍整桌'));
    await t.pumpAndSettle();
    expect(camera.calls, [ImageSource.camera]);
    expect(calls, 1);
    expect(l.completed, 1);
    expect(l.saved?.meal, '午餐');
    expect(find.text('拍照并识别'), findsNothing);
  });

  testWidgets('授权后取消相机可切换到相册并关闭上传', (t) async {
    final l = _Ledger(store);
    final camera = _Camera()..cancel = true;
    await TablePermission.set(1, target);
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                onPressed: () => captureTable(c, meal: '午餐', picker: camera),
                child: const Text('整桌'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    await tap('整桌');
    expect(l.saved, isNull);
    expect(camera.calls, [ImageSource.camera]);
    await tap('相册或仅本机');
    await tap('允许此角色用这个接口识别整桌照');
    camera.cancel = false;
    await tap('从相册选一张 · 只留本机');
    expect(camera.calls, [ImageSource.camera, ImageSource.gallery]);
    expect(l.saved?.status, 'local');
    expect(l.saved?.hasPhoto, isTrue);
    expect(await TablePermission.allowed(1, target), isFalse);
    expect(store.db.rows, isEmpty);
  });

  testWidgets('本机直开和更多选项，换人或换服务不沿用授权', (t) async {
    final l = _Ledger(store);
    final camera = _Camera();
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () =>
                        captureTable(c, meal: '午餐', picker: camera),
                    child: const Text('整桌'),
                  ),
                  TextButton(
                    onPressed: () => captureTable(
                      c,
                      meal: '午餐',
                      picker: camera,
                      showOptions: true,
                    ),
                    child: const Text('更多'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    await tap('整桌');
    expect(camera.calls, isEmpty);
    await tap('拍照 · 只留本机');
    expect(l.saved?.token, startsWith('camera:'));
    expect(await TablePermission.localOnly(1), isTrue);
    expect(await TablePermission.hasGrant(1), isFalse);
    await tap('整桌');
    expect(camera.calls, [ImageSource.camera, ImageSource.camera]);
    expect(l.saved?.status, 'local');
    await tap('更多');
    expect(find.text('从相册选一张 · 只留本机'), findsOneWidget);
    expect(find.text('不拍照，只留记录'), findsNothing);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(l.saved?.token, startsWith('camera:'));
    expect(l.saved?.hasPhoto, isTrue);
    await TablePermission.set(1, target);
    l.profile = const Plan({'id': 2});
    await tap('整桌');
    expect(find.text('拍照 · 只留本机'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    l.profile = const Plan({'id': 1});
    store.apis.current = _provider('https://new.invalid');
    await tap('整桌');
    expect(find.text('拍照 · 只留本机'), findsOneWidget);
    expect(find.text('拍照并识别'), findsNothing);
    expect(camera.calls.length, 2);
    expect(store.db.rows, isEmpty);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  });

  testWidgets('恢复或相机压缩期间旧意图失效，同编号角色不接收照片', (t) async {
    final l = _Ledger(store);
    final camera = _Camera();
    await TablePermission.set(1, target);
    final replacement = jsonEncode({
      'id': 'camera:new',
      'owner': 1,
      'day': l.date,
      'meal': '午餐',
      'camera': true,
    });
    camera.onPrepare = () {
      store.prefs['table_capture'] = replacement;
    };
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () =>
                        captureTable(c, meal: '午餐', picker: camera),
                    child: const Text('整桌'),
                  ),
                  TextButton(
                    onPressed: () => recoverTable(c, picker: camera),
                    child: const Text('恢复'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('整桌'));
    await t.pumpAndSettle();
    expect(l.saved, isNull);
    expect(store.prefs['table_capture'], replacement);
    camera.onPrepare = () {
      store.prefs.clear();
    };
    await t.tap(find.text('恢复'));
    await t.pumpAndSettle();
    expect(l.saved, isNull);
    expect(store.db.rows, isEmpty);
    expect(store.prefs, isEmpty);
  });
}
