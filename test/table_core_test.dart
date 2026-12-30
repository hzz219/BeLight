import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:pure_deficit/ai.dart';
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
  const visible = TableReading(advice: '先尝鱼和青菜。', dishes: ['清蒸鱼', '青菜']);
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
  Future<void> typical(int d, int total, {int owner = 1}) async {
    for (final (name, kcal, minute) in [
      ('清蒸鱼', total - 220, 0),
      ('青菜', 100, 0),
      ('米饭', 120, 30),
    ]) {
      await store.db.insert('meal_logs', {
        'profile_id': owner,
        'logical_date': '2026-12-$d',
        'category': dinner,
        'name': name,
        'kcal': kcal,
        'comment': '',
        'warning': 0,
        'created': DateTime(2026, 12, d, 18, minute).toIso8601String(),
      });
    }
  }

  Future<void> choose() async =>
      l.setTableBasis(dinner, (await l.tableBases(dinner)).first);
  Future<void> add(String meal, int kcal) async {
    await l.add(
      [
        {'name': '个人正餐', 'kcal': kcal},
      ],
      meal,
      '',
      false,
    );
    while (l.adviceBusy) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
  }

  test('未知、仅本地、失败和不确定都不扣减，通用示例须主动选择', () async {
    final initial = l.remaining;
    final m = await capture();
    await l.finishTable(m, visible);
    expect(current().kcal, isNull);
    final examples = await l.tableBases(dinner);
    expect(examples.every((b) => b.generic), isTrue);
    await choose();
    expect(current().kcal, examples.first.kcal);
    expect(current().source, contains('通用'));
    await l.setTableBasis(dinner, null);
    expect(current().kcal, isNull);
    await capture(pending: false);
    await choose();
    expect(l.previewRemaining, initial);
    final retry = (await l.beginTableRetry(current()))!;
    expect(current().status, 'pending');
    expect(current().kcal, isNull);
    await l.finishTable(retry, null);
    expect(current().status, 'failed');
    expect(current().kcal, isNull);
    final second = (await l.beginTableRetry(current()))!;
    await l.finishTable(retry, visible);
    expect(current().status, 'pending');
    await l.finishTable(
      second,
      const TableReading(advice: '按平时吃。', dishes: ['菜'], uncertain: true),
    );
    expect(current().kcal, isNull);
    await l.finishTable(await capture(), visible);
    expect(l.previewRemaining, initial - examples.first.kcal);
    expect(l.entries, isEmpty);
  });

  test('本人同餐日合计含加饭，三天中位数不随菜数变化，油炸仅放宽上限', () async {
    await typical(26, 600);
    await typical(27, 650);
    await typical(28, 950, owner: 2);
    await l.finishTable(await capture(), visible);
    expect(l.estimatedKcal, 0);
    await choose();
    expect(current().kcal, 650);
    await l.setTableBasis(dinner, null);
    await typical(28, 540);
    await l.finishTable(await capture(), visible);
    expect(current().kcal, 600);
    final high = current().high!;
    await l.finishTable(
      await capture(),
      const TableReading(
        advice: '先尝蔬菜。',
        dishes: ['红烧肉', '鱼', '油炸鸡块', '蛋', '青菜', '豆腐'],
      ),
    );
    expect(current().kcal, 600);
    expect(current().high, greaterThan(high));
    expect((await l.tableBases(dinner)).where((b) => !b.generic).length, 3);
    expect(await l.getRecentReusableMeals(profileId: 1), hasLength(3));
    expect(l.snapshot().toString(), isNot(contains('油炸鸡块')));
  });

  test('步数、加餐和暂估仅在本地预览汇合，正式取代后删除不复活', () async {
    await store.db.update('profiles', {
      'sex': '男',
      'target': 60.02,
      'days': 196,
    }, where: 'id=1');
    await l.reload();
    expect(l.todayBudget, 1512);
    await typical(28, 600);
    await choose();
    await add('早餐', 500);
    final original = l.remaining;
    final snapshot = l.snapshot();
    l.steps.count = 10230;
    final net = l.stepKcal;
    expect(net, 167);
    await l.finishTable(await capture(), visible);
    expect(l.eaten, 500);
    expect(l.remaining, original + net);
    expect(l.previewRemaining, 579);
    expect(l.snapshot(), {...snapshot, '今日风格': '高度活跃'});
    await l.adjustTable(current(), TableAmount.more);
    expect(l.estimatedKcal, 750);
    expect(l.previewRemaining, 429);
    await l.adjustTable(current(), TableAmount.less);
    expect(l.estimatedKcal, 450);
    await l.adjustTable(current(), TableAmount.recordOnly);
    expect(l.estimatedKcal, 0);
    await l.adjustTable(current(), TableAmount.usual);
    await add('加餐', 80);
    expect(l.previewRemaining, original + net - 680);
    await l.remove(l.forMeal('加餐').single);
    await add(dinner, 650);
    expect(current().covered, isTrue);
    expect(l.eaten, 1150);
    expect(l.previewRemaining, 529);
    await l.remove(l.forMeal(dinner).single);
    expect(l.estimatedKcal, 0);
    await l.finishTable(await capture(), visible);
    expect(l.estimatedKcal, 0);
  });

  test('已有正式同餐，迟到结果、过期撤销与同一捕获恢复均不能多记', () async {
    await choose();
    await add(dinner, 400);
    final stale = await capture(id: 'old');
    final fresh = await capture(id: 'new');
    await l.undoTable(stale);
    await l.finishTable(stale, visible);
    expect(current().token, fresh.token);
    expect(await l.tablePhoto(stale), isNull);
    await l.finishTable(fresh, visible);
    expect(l.estimatedKcal, 0);
    await l.undoTable(fresh);
    await l.finishTable(fresh, visible);
    expect(await l.tablePhoto(fresh), isNull);
    expect(
      await l.saveTable(owner: 1, day: day, meal: dinner, captureId: 'new'),
      isNull,
    );
    expect(l.tableMeals, isEmpty);
    expect(l.eaten, 400);
  });

  test('跨角色和 04:00 迟到只写原餐，七个账本日后释放图片', () async {
    await choose();
    final old = await capture();
    await l.select(2);
    expect(l.tableMeals, isEmpty);
    expect(await l.tablePhoto(old), isNull);
    await l.finishTable(old, visible);
    expect(l.tableMeals, isEmpty);
    final other = (await l.saveTable(
      owner: 2,
      day: day,
      meal: dinner,
      pending: true,
    ))!;
    await l.finishTable(other, visible);
    expect(current().kcal, isNull);
    now = DateTime(2026, 12, 30, 3, 59);
    await l.select(1);
    expect(l.tableSlot, dinner);
    expect(current().kcal, isNotNull);
    final pending = await capture();
    now = now.add(const Duration(minutes: 1));
    await l.reload();
    await l.finishTable(pending, visible);
    expect(l.tableMeals, isEmpty);
    expect((await l.tableHistory(1, day: day)).single.kcal, isNotNull);
    expect(await l.tablePhoto(pending), bytes);
    now = now.add(const Duration(days: 6));
    await l.reload();
    expect(await l.tablePhoto(pending), isNull);
    expect((await l.tableHistory(1)).single.kcal, isNotNull);
  });

  test('备份恢复保留参考和暂估，排除照片、授权及请求身份，拒绝注入', () async {
    await choose();
    final t = await capture(id: 'capture-private');
    await l.finishTable(t, visible);
    final kcal = current().kcal;
    await store.setPref('table_capture', 'private-intent');
    final raw = await store.exportJson();
    for (final secret in [
      'private-intent',
      'capture-private',
      t.token,
      '"photo"',
    ]) {
      expect(raw, isNot(contains(secret)));
    }
    await store.importJson(raw);
    await l.reload();
    expect(current().kcal, kcal);
    expect(current().hasPhoto, isFalse);
    expect(current().token, isNot(t.token));
    await l.undoTable(t);
    expect(current().kcal, kcal);
    final data = jsonDecode(raw);
    data['table_meals'][0]['photo'] = 'invalid';
    await expectLater(
      store.importJson(jsonEncode(data)),
      throwsFormatException,
    );
    expect((await l.tableHistory(1)).single.kcal, kcal);
    data.remove('table_meals');
    data['version'] = 6;
    await store.importJson(jsonEncode(data));
    await l.reload();
    expect(l.tableMeals, isEmpty);
  });

  test('SQLite v6 升级与重复运行不丢备注、旧账、角色或个人偏好', () async {
    await typical(28, 600);
    await store.db.update('meal_logs', {'note': '旧库原备注'});
    final old = await store.db.query('meal_logs', orderBy: 'id');
    await store.db.execute('DROP TRIGGER IF EXISTS cover_table_meal');
    await store.db.execute('DROP TRIGGER forget_table_profile');
    await store.db.execute('DROP TABLE table_meals');
    await store.db.setVersion(6);
    await store.db.close();
    store = await LocalDb.open();
    await LocalDb.upgrade(store.db, 1, LocalDb.version);
    expect(await store.db.query('meal_logs', orderBy: 'id'), old);
    expect(await store.db.query('profiles'), hasLength(2));
    expect(await store.db.query('table_meals'), isEmpty);
    expect(await store.db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    l.dispose();
    l = create();
    await l.reload();
    await choose();
    await l.finishTable(await capture(), visible);
    expect(current().kcal, 600);
    await store.db.delete('profiles', where: 'id=1');
    expect(await l.tableHistory(1), isEmpty);
    expect(await store.pref('table_basis:1:晚餐'), isNull);
  });

  test('进程中断后重新打开只保留失败状态，允许重试原图，旧请求失效', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final drafts = await Directory('${dir.path}/drafts').create();
    messenger.setMockMethodCallHandler(
      DraftStorage.channel,
      (call) async => switch (call.method) {
        'directory' => drafts.path,
        'read' => <String, String>{},
        _ => null,
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(DraftStorage.channel, null),
    );
    await choose();
    final prior = await capture(id: 'interrupted');
    l.dispose();
    await store.db.close();
    store = await LocalDb.open();
    l = create();
    await l.init();
    expect(current().status, 'failed');
    expect(current().kcal, isNull);
    expect(await l.tablePhoto(current()), bytes);
    await l.finishTable(prior, visible);
    expect(current().status, 'failed');
    final retry = (await l.beginTableRetry(current()))!;
    expect(retry.token, isNot(prior.token));
    await l.finishTable(retry, visible);
    expect(current().kcal, isNotNull);
    expect(l.tableMeals, hasLength(1));
  });

  test('备份同编号替换：旧顾问、个人草稿和延迟相机都不能进入新角色', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      DraftStorage.channel,
      (call) async => null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(DraftStorage.channel, null),
    );
    l.dispose();
    final advice = Completer<String>();
    l = Ledger(store, now: () => now, requestAdvice: (_, _) => advice.future);
    await l.reload();
    final pending = l.refreshAdviceManually();
    const items = [
      {'name': '旧角色个人记录', 'kcal': 450},
    ];
    final draft = PendingAiDraft(
      owner: 1,
      createdAt: now,
      mode: 'log',
      noteText: '旧草稿',
      selectedMealType: dinner,
      result: const Estimate(items, dinner, '', false, '', '', ''),
      items: items,
    );
    await l.keepDraft(draft);
    expect(l.pendingDraft, isNotNull);
    const id = 'camera:old';
    await store.setPref(
      'table_capture',
      jsonEncode({'id': id, 'owner': 1, 'day': day, 'meal': dinner}),
    );
    final data = jsonDecode(await store.exportJson());
    data['profiles'][0]['name'] = '新角色';
    await store.importJson(jsonEncode(data));
    await l.reload();
    await l.draftSaved;
    expect(l.pendingDraft, isNull);
    await l.keepDraft(draft);
    expect(l.pendingDraft, isNull);
    await expectLater(l.confirmDraft(draft), throwsFormatException);
    advice.complete('旧建议');
    await pending;
    expect(l.visibleAdvice, isEmpty);
    await l.reload();
    expect(l.visibleAdvice, isEmpty);
    expect(
      await l.saveTable(
        owner: 1,
        day: day,
        meal: dinner,
        captureId: id,
        photo: bytes,
      ),
      isNull,
    );
    expect(l.tableMeals, isEmpty);
    await store.setPref(
      'table_capture',
      jsonEncode({'id': 'camera:new', 'owner': 1, 'day': day, 'meal': dinner}),
    );
    expect(
      await l.saveTable(
        owner: 1,
        day: day,
        meal: '早餐',
        captureId: 'camera:new',
        photo: bytes,
      ),
      isNull,
    );
    expect(
      await l.saveTable(
        owner: 1,
        day: day,
        meal: dinner,
        captureId: 'camera:new',
        photo: bytes,
      ),
      isNotNull,
    );
  });

  test('本机拍照回前台不自动发送顾问快照，主动刷新仍可用', () async {
    l.dispose();
    var calls = 0;
    l = Ledger(
      store,
      now: () => now,
      requestAdvice: (_, _) async {
        calls++;
        return '清淡搭配';
      },
    );
    await l.reload();
    l.beginLocalCapture();
    l.didChangeAppLifecycleState(AppLifecycleState.paused);
    now = DateTime(2026, 12, 30, 4);
    l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await l.reload();
    await capture(pending: false);
    l.endLocalCapture();
    l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await l.reload();
    expect(calls, 0);
    await l.refreshAdviceManually();
    expect(calls, 1);
  });

  test('快捷单项、AI 草稿、删除和恢复均按整餐差额扣减', () async {
    await typical(28, 600);
    await choose();
    await l.finishTable(await capture(), visible);
    final before = l.remaining;
    final rice = (await store.db.query(
      'food_library',
      where: "name='米饭'",
    )).single;
    await l.quickAdd({rice['id'] as int: 1.0}, dinner);
    expect(l.eaten, 116);
    expect(l.estimatedKcal, 484);
    expect(l.previewRemaining, before - 600);
    const items = [
      {'name': '无糖豆浆', 'kcal': 78, 'ai': true},
    ];
    final draft = PendingAiDraft(
      owner: 1,
      createdAt: now,
      mode: 'log',
      noteText: '',
      selectedMealType: dinner,
      result: const Estimate(items, dinner, '', false, '', '', ''),
      items: items,
    );
    await l.confirmDraft(draft);
    await l.confirmDraft(draft);
    expect(l.eaten, 194);
    expect(l.estimatedKcal, 406);
    expect(l.previewRemaining, before - 600);
    while (l.adviceBusy) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    await store.importJson(await store.exportJson());
    await l.reload();
    expect(l.estimatedKcal, 406);
    await l.remove(l.forMeal(dinner).first);
    expect(l.estimatedKcal, 522);
    await add(dinner, 650);
    expect(current().covered, isTrue);
    expect(l.estimatedKcal, 0);
  });
  test('手选未记主食的完整历史可用，但不会在参考失效后参与自动估算', () async {
    for (final d in [26, 27, 28]) {
      await typical(d, 600);
    }
    await store.db.delete('meal_logs', where: "name='米饭'");
    await l.finishTable(await capture(), visible);
    expect(current().kcal, isNull);
    await choose();
    expect(current().kcal, 480);
    expect(current().includesStaple, isFalse);
    expect(current().stapleLabel, isNot(contains('已含')));
    await store.db.delete('meal_logs', where: "logical_date='2026-12-28'");
    await l.finishTable(await capture(), visible);
    expect(current().kcal, isNull);
    expect(current().basisId, isEmpty);
  });
}
