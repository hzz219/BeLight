import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

  Future<void> add() => store.apis.save(
    name: '智谱',
    baseUrl: base,
    modelName: model,
    key: 'synthetic',
  );

  test('旧备份忽略接口地址和模型，新机无密钥，本机保留已有配置和启用状态', () async {
    final backup = jsonDecode(await store.exportJson());
    backup['prefs'].addAll([
      {'key': 'url', 'value': 'https://untrusted.invalid'},
      {'key': 'model', 'value': 'other'},
    ]);
    final raw = jsonEncode(backup);
    await store.importJson(raw);
    expect(await store.pref('url'), isNull);
    expect(await store.pref('model'), isNull);
    expect(await store.apis.list(), isEmpty);
    await add();
    final first = (await store.apis.active())!;
    await store.apis.save(
      name: '备用',
      baseUrl: 'https://example.invalid',
      modelName: 'second',
      key: 'secondary',
    );
    expect((await store.apis.active())!.id, first.id);
    final other = (await store.apis.list()).singleWhere((p) => !p.isActive);
    await store.apis.activate(other.id);
    await store.setPref('url', 'https://local.invalid');
    final exported = await store.exportJson();
    expect(
      exported,
      isNot(
        matches(
          'local.invalid|open.bigmodel.cn|synthetic|secondary|api_key|api_providers',
        ),
      ),
    );
    for (final data in [raw, exported]) {
      await store.importJson(data);
      await store.db.close();
      store = await LocalDb.open();
      expect((await store.apis.list()).length, 2);
      expect((await store.apis.active())!.id, other.id);
      expect((await store.apis.find(first.id))!.baseUrl, base);
      expect((await store.apis.find(first.id))!.modelName, model);
      expect(await store.apis.keyFor(first.id), 'synthetic');
      expect(await store.apis.keyFor(other.id), 'secondary');
      expect(
        await store.apis.keyFor(first.id, baseUrl: 'https://untrusted.invalid'),
        isEmpty,
      );
    }
  });

  test('智谱连接、文字、个人照片、多图和整桌按实际请求解析响应', () async {
    for (final url in [base, '$base/', '$base/chat/completions/']) {
      expect(
        ApiConfig(url, '', model).endpoint.toString(),
        '$base/chat/completions',
      );
    }
    await add();
    final target = (await AiDestination.current(store))!;
    final images = [
      for (int i = 0; i < 2; i++) Uint8List.fromList([255, 216, i, 255, 217]),
    ];
    final paths = [
      for (int i = 0; i < 2; i++)
        (await File('${dir.path}/$i.jpg').writeAsBytes(images[i])).path,
    ];
    var calls = 0;
    await http.runWithClient(
      () async {
        await AiService.testProvider(store, target.id);
        for (int count = 0; count <= 2; count++) {
          final result = await AiService.estimate(
            store,
            'log',
            {'sample': true},
            note: '米饭',
            imagePaths: paths.take(count).toList(),
            destination: target,
          );
          expect(result.items.single['kcal'], 120);
        }
        final table = await AiService.readTable(
          store,
          images.first,
          destination: target,
          stillAllowed: () async => true,
        );
        expect(table.dishes, ['米饭']);
      },
      () => MockClient((r) async {
        final call = calls++;
        expect(r.method, 'POST');
        expect(r.url.toString(), '$base/chat/completions');
        expect(r.headers['Authorization'], 'Bearer synthetic');
        expect(r.followRedirects, isFalse);
        final body = jsonDecode(utf8.decode(r.bodyBytes));
        expect(body['model'], model);
        expect(body['thinking'], {'type': 'disabled'});
        final user = body['messages'].last;
        expect(user['role'], 'user');
        final content = user['content'];
        if (call < 2) {
          expect(content, contains(call == 0 ? '测试连接' : '米饭'));
        } else {
          final count = call == 3 ? 2 : 1;
          expect(content.length, count + 1);
          expect(content.first['type'], 'text');
          expect(content.first['text'], contains(call == 4 ? '识别这桌菜' : '米饭'));
          for (int i = 0; i < count; i++) {
            expect(content[i + 1], {
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/jpeg;base64,${base64Encode(images[i])}',
              },
            });
          }
        }
        final data = switch (call) {
          0 => {'ok': true},
          4 => {
            'dishes': ['米饭'],
            'confidence': 'high',
            'advice': '搭配青菜',
          },
          _ => {
            'items': [
              {'name': '米饭', 'kcal': 120},
            ],
            'category': '午餐',
            'shared_table': false,
          },
        };
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'reasoning_content': 'ignored',
                    'content': jsonEncode(data),
                  },
                },
              ],
            }),
          ),
          200,
        );
      }),
    );
    expect(calls, 5);
    expect(
      jsonEncode(await store.db.query('api_usage_logs')),
      isNot(matches('synthetic|米饭|base64|sample')),
    );
  });
}
