import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pure_deficit/ai.dart';
import 'package:pure_deficit/database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const base = 'https://open.bigmodel.cn/api/paas/v4';
const model = 'glm-4.6v-flash';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  late LocalDb store;
  late Directory dir;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('api-regression-');
    await databaseFactory.setDatabasesPath(dir.path);
    store = await LocalDb.open();
  });
  tearDown(() async {
    await store.db.close();
    await dir.delete(recursive: true);
  });

  for (final (note, food) in [
    ('吃了两碗面', '鲜虾汤面 2 碗'),
    ('我吃了两碗', '汤面（两小碗）'),
    ('2碗', '手擀面'),
    ('半块饼', '葱油饼'),
    ('三串', '羊肉串'),
    ('一杯半', '拿铁'),
    ('', '单人便当'),
  ]) {
    test('图文仅一次，备注 $note，保留个人 $food', () async {
      await store.apis.save(
        name: '测试',
        baseUrl: base,
        modelName: 'glm-5.3-flash',
        key: 'synthetic',
      );
      final bytes = [255, 216, 1, 255, 217];
      final file = await File('${dir.path}/meal.jpg').writeAsBytes(bytes);
      var calls = 0;
      final result = await http.runWithClient(
        () => AiService.estimate(
          store,
          'log',
          {},
          note: note,
          imagePaths: [file.path],
        ),
        () => MockClient((request) async {
          calls++;
          final body = jsonDecode(utf8.decode(request.bodyBytes));
          final messages = body['messages'];
          final prompt = messages.first['content'];
          expect(prompt, isNot(contains('shared_table')));
          for (final rule in ['覆盖画面', '可见浇头', '不猜配料', '不按人数平分', '两碗合计']) {
            expect(prompt, contains(rule));
          }
          final parts = messages.last['content'];
          expect(parts, hasLength(2));
          expect(jsonDecode(parts.first['text'])['用户输入'], note);
          expect(
            parts.last['image_url']['url'],
            'data:image/jpeg;base64,${base64Encode(bytes)}',
          );
          final data = {
            'shared_table': true,
            'reason': '四人共享一桌',
            'suggested_meal': 'dinner',
            'items': [
              {'name': food, 'kcal': '654'},
              {'name': '邻座的烤肉', 'kcal': 300},
              {'name': '炒菜', 'is_mine': false, 'kcal': 300},
              {'name': '全桌总计', 'kcal': 2000},
              {'name': '未知'},
            ],
          };
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': jsonEncode(data)},
                  },
                ],
              }),
            ),
            200,
          );
        }),
      );
      expect(calls, 1);
      expect(result.category, '晚餐');
      expect(result.items.single, {'name': food, 'kcal': 654});
      expect(await store.db.query('api_usage_logs'), hasLength(1));
    });
  }
  test('保留多菜明细，空结果与纯整桌总量不可入账', () {
    final dishes = [
      {'name': '共享拼盘里的一块鸡肉', 'calories': 85},
      {'name': '凉拌黄瓜', 'kcal': 33},
    ];
    expect(
      Estimate.parse({
        'foods': dishes,
        'shared_table': 'TRUE',
      }, photo: true).items,
      hasLength(2),
    );
    for (final raw in [
      [],
      [
        {'name': '整桌总量', 'kcal': 3000},
      ],
      [
        {'name': '菜'},
      ],
    ]) {
      expect(
        () => Estimate.parse({'items': raw}, photo: true),
        throwsFormatException,
      );
    }
  });
}
