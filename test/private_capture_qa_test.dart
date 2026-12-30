import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pure_deficit/ai.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/table_capture.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Picker extends TableCamera {
  @override
  bool get privateShutter => true;
  int gallery = 0, legacy = 0, encoded = 0;
  @override
  Future<XFile?> pick(ImageSource source) async {
    expect(source, ImageSource.gallery);
    gallery++;
    return XFile('album.jpg');
  }

  @override
  Future<XFile?> recover() async {
    legacy++;
    return XFile('old.jpg');
  }

  @override
  Future<Uint8List> prepare(XFile file, bool camera) async {
    encoded++;
    return Uint8List.fromList([255, 216, camera ? 1 : 0, 255, 217]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  const channel = MethodChannel('pure_deficit/table_camera');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  late Ledger ledger;
  late LocalDb store;
  late _Picker picker;
  late List<String> calls;
  late String intent;
  late Future<String?> Function(String) snap;
  late DateTime now;
  String photo(String id) => path.join(dir.path, 'table_camera', '$id.jpg');
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('shutter-');
    await databaseFactory.setDatabasesPath(dir.path);
    store = await LocalDb.open();
    now = DateTime(2026, 12, 29, 18);
    for (final id in [1, 2]) {
      await store.db.insert('profiles', {
        'id': id,
        'name': '角色$id',
        'sex': '女',
        'age': 30,
        'height': 165.0,
        'start': 70.0,
        'target': 60.0,
        'activity': 1.2,
        'diet': '',
        'limits': '',
        'began': '2026-11-01',
      });
    }
    ledger = Ledger(store, now: () => now, requestAdvice: (_, _) async => '测试');
    await ledger.reload();
    await TablePermission.set(1, null, session: ledger.session);
    picker = _Picker();
    calls = [];
    intent = '';
    snap = (id) async => photo(id);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'sweep') return null;
      final token = call.arguments['captureToken'] as String;

      if (call.method == 'discard') return null;
      intent = jsonEncode({'token': token});
      return snap(token);
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    ledger.dispose();
    await store.db.close();
    await dir.delete(recursive: true);
  });
  Future<void> mount(WidgetTester t) async {
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: ledger,
        child: MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () =>
                        captureTable(ctx, meal: '晚餐', picker: picker),
                    child: const Text('拍'),
                  ),
                  TextButton(
                    onPressed: () => recoverTable(ctx, picker: picker),
                    child: const Text('恢复'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> tap(WidgetTester t, String name) async {
    await t.tap(find.text(name));
    await t.pumpAndSettle();
  }

  testWidgets('取消重拍再恢复，旧餐原样，不能借旧缓存或相册重记', (t) async {
    await mount(t);
    await tap(t, '拍');
    final original = ledger.tableMeals.single;
    final first = jsonDecode(intent)['token'];
    snap = (_) async => null;
    await tap(t, '拍');
    expect(jsonDecode(intent)['token'], isNot(first));
    expect(await store.pref('table_capture'), '');
    await tap(t, '恢复');
    expect(ledger.tableMeals.single.token, original.token);
    expect(picker.legacy, 0);
    expect(picker.encoded, 1);
    expect(calls, ['capture', 'discard', 'capture', 'discard', 'sweep']);
  });
  for (final event in ['撤销上传', '切人', '恢复备份', '失败后重试']) {
    testWidgets('私有快门等待期间$event，上传数量与归属', (t) async {
      await store.apis.save(
        name: '合成',
        baseUrl: 'https://unit.invalid',
        modelName: 'mock',
        key: 'fake',
      );
      await TablePermission.set(
        1,
        await AiDestination.current(store),
        session: ledger.session,
      );
      await mount(t);
      final c = t.element(find.text('拍'));
      final gate = Completer<String?>();
      final started = Completer<String>();
      snap = (id) {
        started.complete(id);
        return gate.future;
      };
      final bodies = <String>[];
      http.Client client() => MockClient((request) async {
        bodies.add(utf8.decode(request.bodyBytes));
        if (bodies.length == 1) return http.Response('invalid', 200);
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({
                      'confidence': 'high',
                      'dishes': ['清蒸鱼', '青菜'],
                      'advice': '先尝清蒸鱼，再配青菜。',
                    }),
                  },
                },
              ],
            }),
          ),
          200,
        );
      });
      final pending = http.runWithClient(
        () => captureTable(c, meal: '晚餐', picker: picker),
        client,
      );
      await t.pumpAndSettle();
      expect(calls, ['capture']);
      expect(ledger.tableMeals, isEmpty);
      expect(bodies, isEmpty);
      ledger.didChangeAppLifecycleState(AppLifecycleState.paused);
      ledger.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(calls, ['capture']);
      expect(ledger.tableMeals, isEmpty);
      if (event == '撤销上传') {
        await TablePermission.set(1, null, session: ledger.session);
      }
      if (event == '切人') {
        await store.setPref('active', '2');
        await ledger.reload();
      }
      if (event == '恢复备份') {
        await TablePermission.resetAll();
        await store.importJson(await store.exportJson());
        await ledger.reload();
      }
      expect(started.isCompleted, true);
      final token = await started.future;
      expect(token, matches(RegExp(r"^[a-f0-9]{32}$")));
      expect(token, jsonDecode(intent)["token"]);
      gate.complete(photo(token));
      await t.pumpAndSettle();
      await pending;
      await t.pumpAndSettle();
      ledger.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(calls, ['capture', 'discard']);
      expect(picker.legacy, 0);
      if (event == '恢复备份') {
        expect(ledger.tableMeals, isEmpty);
        expect(bodies, isEmpty);
        return;
      }
      if (event == '切人') {
        expect(ledger.tableMeals, isEmpty);
        expect((await ledger.tableHistory(1)).single.status, 'local');
        expect(bodies, isEmpty);
        return;
      }
      final row = ledger.tableMeals.single;
      expect(row.hasPhoto, true);
      if (event == '撤销上传') {
        expect(bodies, isEmpty);
        return;
      }
      expect(bodies, hasLength(1));
      expect(row.status, 'failed');
      expect(row.kcal, isNull);
      await http.runWithClient(
        () => Future.wait([retryTable(c, row), retryTable(c, row)]),
        client,
      );
      await t.pumpAndSettle();
      expect(bodies, hasLength(2));
      expect(bodies.last, bodies.first);
      expect(bodies.first, isNot(contains('今日明细')));
      expect(ledger.tableMeals.single.status, 'ready');
      expect(ledger.tableMeals.single.dishes, contains('清蒸鱼'));
      expect(picker.encoded, 1);
    });
  }
}
