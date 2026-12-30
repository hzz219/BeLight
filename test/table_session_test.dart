import 'package:pure_deficit/settings.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/ai.dart';
import 'package:pure_deficit/table_capture.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/ai_draft.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  late LocalDb store;
  late Ledger l;
  late DateTime now;
  late Directory dir;
  const dinner = '晚餐';
  final bytes = Uint8List.fromList([17, 89, 42]);
  const day = '2026-12-29';
  TableMeal current() => l.tableFor(dinner)!;
  Ledger create() =>
      Ledger(store, now: () => now, requestAdvice: (_, _) async => '本地测试');
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('table-ledger');
    await databaseFactory.setDatabasesPath(dir.path);
    store = await LocalDb.open();
    now = DateTime(2026, 12, 29, 18);
    for (final id in [1, 2]) {
      await store.db.insert('profiles', {
        'id': id,
        'name': '测试$id',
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
    l = create();
    await l.reload();
  });
  tearDown(() async {
    l.dispose();
    await store.db.close();
    await dir.delete(recursive: true);
  });
  Future<TableMeal> capture({String? id, bool pending = true}) async =>
      (await l.saveTable(
        owner: 1,
        day: day,
        meal: dinner,
        photo: bytes,
        pending: pending,
        captureId: id,
      ))!;
  Future<void> replace(WidgetTester t) async {
    final data = jsonDecode(await store.exportJson());
    data['profiles'][0]['name'] = '新人';
    const files = MethodChannel('pure_deficit/documents');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      files,
      (call) async => call.method == 'import' ? jsonEncode(data) : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(files, null));
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await t.pumpAndSettle();
    final button = find.text('导入备份');
    await t.scrollUntilVisible(
      button,
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
    await t.tap(find.text('恢复'));
    await t.pumpAndSettle();
    expect(l.profile!.name, '新人');
  }

  Future<Cam> start(
    WidgetTester t, {
    bool send = false,
    http.Client Function()? client,
  }) async {
    final cam = Cam();
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                onPressed: () {
                  Future<void> open() =>
                      captureTable(c, meal: dinner, picker: cam);
                  if (client == null) {
                    open();
                  } else {
                    http.runWithClient(open, client);
                  }
                },
                child: Text('整桌'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('整桌'));
    await t.pumpAndSettle();
    if (!cam.started) {
      await t.tap(find.text(send ? '拍照并识别' : '拍照 · 只留本机'));
    }
    await t.pumpAndSettle();
    expect(cam.started, true);
    return cam;
  }

  testWidgets('恢复同编号的其他角色后不接收旧建议', (t) async {
    l.dispose();
    final gate = Completer<String>();
    l = Ledger(
      store,
      now: () => now,
      requestAdvice: (_, s) async => gate.future,
    );
    await l.reload();
    final old = l.checkDate();
    await replace(t);
    gate.complete('旧人专属建议');
    await old;
    expect(l.visibleAdvice, isNot('旧人专属建议'));
  });
  testWidgets('撤销旧餐使未完成的重拍失效', (t) async {
    final orig = await capture(pending: false);
    final cam = await start(t);
    await l.undoTable(orig);
    expect(l.tableMeals, isEmpty);
    cam.gate.complete(bytes);
    await t.pumpAndSettle();
    expect(l.tableMeals, isEmpty);
  });
  testWidgets('恢复同编号的其他角色后不接收旧照片', (t) async {
    final cam = await start(t);
    await replace(t);
    cam.gate.complete(bytes);
    await t.pumpAndSettle();
    expect(await l.tableHistory(1), isEmpty);
  });
  testWidgets('恢复同编号的其他角色后不展示旧个人草稿', (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      DraftStorage.channel,
      (call) async => call.method == 'directory' ? dir.path : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(DraftStorage.channel, null),
    );
    final items = <RowData>[
      {'name': '旧餐', 'kcal': 555},
    ];
    await t.runAsync(
      () => l.keepDraft(
        PendingAiDraft(
          owner: 1,
          session: l.session,
          createdAt: now,
          mode: 'log',
          noteText: '旧人隐私',
          selectedMealType: dinner,
          imagePaths: ['private.jpg'],
          result: Estimate(items, dinner, '', false, '', '', ''),
          items: items,
        ),
      ),
    );
    expect(l.pendingDraft, isNotNull);
    await replace(t);
    expect(l.pendingDraft, isNull);
  });
  for (final mode in [
    '常规回前台',
    '本地无生命周期切换',
    '本地回前台',
    '授权回前台',
    '授权无生命周期切换',
    '授权后撤回再返回',
  ]) {
    testWidgets('无有效顾问缓存 · $mode', (t) async {
      final send = mode.startsWith('授权');
      await store.apis.save(
        name: 'test',
        baseUrl: 'https://example.invalid',
        modelName: 'mock',
        key: 'synthetic',
      );
      if (send) {
        await TablePermission.set(1, await AiDestination.current(store));
      }
      l.dispose();
      l = Ledger(store, now: () => now);
      await l.reload();
      final requests = <String>[];
      http.Client client() => MockClient((r) async {
        final body = utf8.decode(r.bodyBytes);
        final photo = body.contains('data:image');
        final ledger = body.contains('今日明细');
        requests.add(
          photo && !ledger
              ? '照片'
              : ledger && !photo
              ? '快照'
              : '异常',
        );
        return http.Response('{}', 500);
      });
      final normal = mode == '常规回前台';
      final revoke = mode.contains('撤回');
      final cam = normal ? null : await start(t, send: send, client: client);
      if (revoke) await TablePermission.set(1, null);
      if (!mode.contains('无生命周期')) {
        http.runWithClient(
          () => l.didChangeAppLifecycleState(AppLifecycleState.resumed),
          client,
        );
      }
      cam?.gate.complete(Uint8List.fromList([255, 216, 255, 217]));
      await t.pumpAndSettle();
      l.didChangeAppLifecycleState(AppLifecycleState.paused);
      debugPrint('MOCK $mode $requests');
      if (!normal) {
        expect(current().hasPhoto, true);
        expect(current().status, send ? 'failed' : 'local');
      }
      expect(requests, [if (normal) '快照', if (send && !revoke) '照片']);
    });
  }
}

class Cam extends TableCamera {
  bool started = false;
  final gate = Completer<Uint8List>();
  @override
  Future<XFile?> pick(ImageSource s) async => XFile('fake.jpg');
  @override
  Future<Uint8List> prepare(XFile f, bool c) {
    started = true;
    return gate.future;
  }
}
