import 'package:pure_deficit/settings.dart';
import 'package:pure_deficit/entry_sheet.dart';
import 'package:pure_deficit/history.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/ai.dart';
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
  Future<void> history(WidgetTester t) async {
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: const MaterialApp(home: HistoryPage()),
      ),
    );
    await t.pumpAndSettle();
  }

  for (final ambiguous in [false, true]) {
    testWidgets('旧回执恢复中断不串到个人记录，双回执 $ambiguous', (t) async {
      await store.setPref('table_capture', 'legacy');
      if (ambiguous) {
        await store.setPref(
          'pending_photo',
          jsonEncode({'id': 1, 'consult': false, 'category': dinner}),
        );
      }
      await history(t);
      const picker = MethodChannel('plugins.flutter.io/image_picker');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(picker, (call) async {
        expect(call.method, 'retrieve');
        throw PlatformException(code: 'INTERRUPTED');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
      await recoverComposer(t.element(find.byType(HistoryPage)));
      await t.pumpAndSettle();
      expect(await store.photoReceipts(), isEmpty);
      expect(find.byType(EntrySheet), findsNothing);
      expect(await store.db.query('api_usage_logs'), isEmpty);
      expect(l.entries, isEmpty);
    });
  }

  for (final source in ImageSource.values) {
    testWidgets('旧恢复迟到不删除新的个人回执 ${source.name}', (t) async {
      await store.setPref('table_capture', 'legacy');
      await store.setPref('pending_photo', 'old');
      await history(t);
      const picker = MethodChannel('plugins.flutter.io/image_picker');
      final messenger = t.binding.defaultBinaryMessenger;
      final oldStarted = Completer<void>(), newStarted = Completer<void>();
      final finishOld = Completer<void>(), finishNew = Completer<void>();
      messenger.setMockMethodCallHandler(picker, (call) async {
        if (call.method == 'retrieve') {
          oldStarted.complete();
          await finishOld.future;
        } else {
          newStarted.complete();
          await finishNew.future;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
      final recovery = recoverComposer(t.element(find.byType(HistoryPage)));
      await oldStarted.future;
      final current = pickForComposer(l, source, false, '午餐');
      await newStarted.future;
      final fresh = await store.pref('pending_photo');
      finishOld.complete();
      await recovery;
      expect(await store.pref('table_capture'), isNull);
      expect(jsonDecode(fresh!)['category'], '午餐');
      expect(await store.pref('pending_photo'), fresh);
      finishNew.complete();
      expect(await current, isEmpty);
      expect(await store.photoReceipts(), isEmpty);
      expect(await store.db.query('api_usage_logs'), isEmpty);
    });
  }

  testWidgets('过去日期原图仅本地查看，主动复用标注实际入账日与餐次', (t) async {
    final original = await l.saveTable(
      owner: 1,
      day: l.date,
      meal: dinner,
      photo: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR42mMAAQAABQABDQottAAAAABJRU5ErkJggg==',
      ),
    );
    now = DateTime(2026, 12, 30, 4);
    await l.reload();
    await history(t);
    Future<void> press(String text) async {
      final target = find.text(text);
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await press(original!.day);
    await press('查看照片');
    expect(find.text('用这张图记录 · 2026-12-30 晚餐'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await press('关闭');
    expect(await l.tablePhoto(original), isNotNull);
    expect(await store.db.query('api_usage_logs'), isEmpty);
    expect(l.pendingDraft, isNull);
    expect(l.entries, isEmpty);
  });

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
}
