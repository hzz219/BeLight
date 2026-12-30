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
      expect(token, matches(RegExp(r'^[a-f0-9]{32}$')));
      if (call.method == 'discard') return null;
      intent = (await store.pref('table_capture'))!;
      final pending = jsonDecode(intent);
      expect(pending['transport'], 'private-v1');
      expect(pending['token'], token);
      expect(pending['id'], 'camera:$token');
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

  testWidgets('取消后再次拍照成功不再提示未保存', (t) async {
    await mount(t);
    snap = (_) async => null;
    await tap(t, '拍');
    expect(find.text('未保存照片'), findsOneWidget);
    snap = (id) async => photo(id);
    await tap(t, '拍');
    expect(ledger.tableMeals.single.status, 'local');
    expect(find.text('未保存照片'), findsNothing);
  });

  for (final complete in [true, false]) {
    testWidgets('按下快门后切后台，完整文件只留本机，否则明确提示 $complete', (t) async {
      snap = (id) async {
        if (calls.last == 'capture') {
          throw PlatformException(code: 'INTERRUPTED');
        }
        return complete ? photo(id) : null;
      };
      await mount(t);
      await tap(t, '拍');
      if (complete) {
        expect(ledger.tableMeals.single.status, 'local');
      } else {
        expect(find.textContaining('拍摄中断'), findsOneWidget);
        expect(ledger.tableMeals, isEmpty);
        await tap(t, '返回');
      }
      expect(calls, ['capture', 'recover', 'discard']);
    });
  }

  testWidgets('仅本机快门一次，连点、重复恢复不重记，撤销后不复活', (t) async {
    final wait = Completer<String?>();
    snap = (_) => wait.future;
    await mount(t);
    await tap(t, '拍');
    await tap(t, '拍');
    expect(calls, ['capture']);
    wait.complete(photo(jsonDecode(intent)['token']));
    await t.pumpAndSettle();
    final row = ledger.tableMeals.single;
    expect(row.status, 'local');
    expect(await ledger.tablePhoto(row), [255, 216, 1, 255, 217]);
    expect(calls, ['capture', 'discard']);
    await ledger.undoTable(row);
    snap = (id) async => photo(id);
    await store.setPref('table_capture', intent);
    await tap(t, '恢复');
    expect(ledger.tableMeals, isEmpty);
    expect(picker.legacy, 0);
  });
  testWidgets('已落盘照片跨日跨角色恢复，仅原角色原日一份，恢复不上传', (t) async {
    await mount(t);
    snap = (_) async => null;
    await tap(t, '拍');
    expect(ledger.tableMeals, isEmpty);
    await store.setPref('table_capture', intent);
    now = DateTime(2026, 12, 30, 4);
    await store.setPref('active', '2');
    await ledger.reload();
    snap = (id) async => photo(id);
    await tap(t, '恢复');
    expect(ledger.tableMeals, isEmpty);
    final saved = (await ledger.tableHistory(1)).single;
    expect(saved.day, '2026-12-29');
    expect(saved.status, 'local');
    expect(saved.hasPhoto, isTrue);
    expect(picker.legacy, 0);
    expect(calls, ['capture', 'discard', 'recover', 'discard']);
  });
  testWidgets('拒权可以直接改相册，失败不覆盖原照片', (t) async {
    await mount(t);
    snap = (_) async => throw PlatformException(code: 'CAMERA');
    await tap(t, '拍');
    await tap(t, '从相册选一张');
    expect(picker.gallery, 1);
    expect(await ledger.tablePhoto(ledger.tableMeals.single), [
      255,
      216,
      0,
      255,
      217,
    ]);
    await tap(t, '拍');
    expect(find.text('无图留记录'), findsNothing);
    await tap(t, '返回');
    expect(ledger.tableMeals.single.hasPhoto, isTrue);
    expect(calls, ['capture', 'discard', 'capture', 'discard']);
  });
  testWidgets('错路径或错标记不能读图，原生恢复绝不消耗个人 picker', (t) async {
    await mount(t);
    snap = (id) async => path.join(dir.path, 'album', '$id.jpg');
    await tap(t, '拍');
    await tap(t, '返回');
    final broken = jsonDecode(intent)..['token'] = '../album';
    await store.setPref('table_capture', jsonEncode(broken));
    await tap(t, '恢复');
    expect(picker.encoded, 0);
    expect(picker.legacy, 0);
    expect(ledger.tableMeals, isEmpty);
    expect(calls, ['capture', 'discard', 'sweep']);
    final missing = jsonDecode(intent)
      ..remove('token')
      ..remove('transport');
    await store.setPref('table_capture', jsonEncode(missing));
    await tap(t, '恢复');
    expect(picker.legacy, 0);
    expect(ledger.tableMeals, isEmpty);
  });
  testWidgets('尚未写完的原生照片不恢复，旧相册意图仍可恢复', (t) async {
    await mount(t);
    snap = (_) async => null;
    await tap(t, '拍');
    await store.setPref('table_capture', intent);
    await tap(t, '恢复');
    expect(ledger.tableMeals, isEmpty);
    expect(picker.legacy, 0);
    final old = jsonDecode(intent)
      ..remove('transport')
      ..remove('token')
      ..['camera'] = false
      ..['id'] = 'camera:legacy-1';
    await store.setPref('table_capture', jsonEncode(old));
    await tap(t, '恢复');
    expect(picker.legacy, 1);
    expect(ledger.tableMeals.single.status, 'local');
  });
  testWidgets('拍摄期间撤销原餐，迟到结果丢弃并清理', (t) async {
    await mount(t);
    final old = await ledger.saveTable(owner: 1, day: ledger.date, meal: '晚餐');
    final wait = Completer<String?>();
    snap = (_) => wait.future;
    await tap(t, '拍');
    await ledger.undoTable(old!);
    wait.complete(photo(jsonDecode(intent)['token']));
    await t.pumpAndSettle();
    expect(ledger.tableMeals, isEmpty);
    expect(picker.encoded, 0);
    expect(calls, ['capture', 'discard']);
  });
}
