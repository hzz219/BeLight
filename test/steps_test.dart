import 'dart:async' show Completer;
import 'package:pure_deficit/steps.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/history.dart';
import 'package:pure_deficit/main.dart';
import 'package:pure_deficit/settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  late LocalDb store;
  late Ledger ledger;
  late DateTime now;
  late RowData response;
  late List<bool> asks;
  late int requests;
  Completer<RowData>? pending;
  late Directory temp;
  Future<void> settled() async {
    for (var i = 0; i < 100 && ledger.steps.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ledger.steps.busy, isFalse);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('belight-steps');
    await databaseFactory.setDatabasesPath(temp.path);
    store = await LocalDb.open();
    now = DateTime(2026, 12, 2, 12, 30);
    requests = 0;
    asks = [];
    pending = null;
    response = {'status': 'ok', 'count': 8000};
    ledger = Ledger(
      store,
      now: () => now,
      readSteps: (source, ask, start, end) async {
        asks.add(ask);
        expect(start, DateTime.parse('${ledger.date}T04:00'));
        return pending == null ? response : await pending!.future;
      },
      requestAdvice: (_, snapshot) async {
        requests++;
        return '建议';
      },
    );
    await store.db.insert('profiles', {
      'id': 1,
      'name': '测试',
      'sex': '女',
      'age': 30,
      'height': 170.0,
      'start': 70.0,
      'target': 60.0,
      'activity': 1.35,
      'diet': '',
      'limits': '',
      'began': logicalDate(now),
    });
    await ledger.reload();
  });
  tearDown(() async {
    ledger.dispose();
    await store.db.close();
    await temp.delete(recursive: true);
  });

  test('首次授权后重新读取，预算不因清晨低步数降低', () async {
    final replies = <RowData>[
      {'status': 'granted'},
      {'status': 'ok', 'count': 3000},
      {'status': 'ok', 'count': 80000},
      {'status': 'unavailable'},
      {'status': 'failed'},
    ];
    final sync = StepSync(
      store,
      () => now,
      (_, ask, _, _) async {
        asks.add(ask);
        return replies.removeAt(0);
      },
      () {},
      (n) => walkingCredit(ledger.profile!, 70, n),
    );
    sync.bind(1, ledger.date, null);
    await sync.select(StepSource.health);
    expect(asks, [true, false]);
    expect(sync.credit(sync.count!), 0);
    await sync.refresh();
    expect(sync.credit(sync.count!), 450);
    for (final status in ['unavailable', 'failed']) {
      await sync.refresh();
      expect(sync.status, status);
      expect(sync.count, isNull);
    }
  });

  testWidgets('历史按归档步数和手记运动计算，切日后不使用新日步数', (tester) async {
    final base = ledger.baseTdee;
    for (final meal in [true, false]) {
      await store.db.insert(meal ? 'meal_logs' : 'exercise_logs', {
        'profile_id': 1,
        'logical_date': ledger.date,
        'category': meal ? '早餐' : '运动',
        'name': meal ? '牛奶' : '步行',
        'kcal': meal ? 200 : 40,
        'comment': '',
        'warning': 0,
        'created': now.toIso8601String(),
      });
    }
    await ledger.steps.select(StepSource.health);
    now = DateTime(2026, 12, 3, 5);
    response['count'] = 500;
    await ledger.reload();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ledger,
        child: const MaterialApp(home: HistoryPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('8000 步 · 净修正 +31 kcal'), findsOneWidget);
    expect(find.textContaining('估算缺口 ${base - 200 + 71} /'), findsOneWidget);
    expect(find.textContaining('500 步 · 净修正 +0 kcal'), findsOneWidget);
  });

  test('默认关闭，覆盖重复、增加与系统更正，预算和剩余联动，AI 不变', () async {
    expect(asks, isEmpty);
    ledger.entries = [
      {'category': '早餐', 'kcal': 320},
    ];
    final before = ledger.snapshot();
    final original = ledger.remaining;
    await ledger.steps.select(StepSource.health);
    expect(ledger.stepKcal, 71);
    expect(ledger.todayTotalBurned, ledger.baseTdee + 71);
    expect(ledger.remaining, original + 71);
    expect(ledger.todayBudget, ledger.todayTotalBurned - ledger.targetDeficit);
    expect(ledger.snapshot(), before);
    await ledger.steps.refresh();
    expect(ledger.stepKcal, 71);
    response['count'] = 12000;
    await ledger.steps.refresh();
    expect(ledger.remaining, original + 167);
    expect(asks, [true, false, false]);
    expect(requests, 0);
    expect(await store.exportJson(), isNot(contains('walk:')));
    ledger.entries.addAll([
      {'category': '运动', 'name': '跑步', 'kcal': 100},
      {'category': '运动', 'name': '骑行', 'kcal': 200},
      {'category': '运动', 'name': '力量训练', 'kcal': 50},
    ]);
    expect(ledger.stepKcal, 67);
    expect(ledger.todayTotalBurned, ledger.baseTdee + 417);
    response['count'] = 0;
    await ledger.steps.refresh();
    expect(ledger.steps.count, 0);
    expect(ledger.stepKcal, 0);
  });

  test('授权后读取，冷启动和回前台不再申请，缺失和拒权回到原预算', () async {
    response = {'status': 'denied'};
    await ledger.steps.select(StepSource.health);
    expect(ledger.steps.status, 'denied');
    ledger.steps.reset();
    response = {'status': 'ok', 'count': 12000};
    await ledger.reload();
    await settled();
    expect(ledger.stepKcal, 167);
    response = {'status': 'empty'};
    ledger.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await settled();
    expect(asks, [true, false, false]);
    expect(ledger.steps.count, isNull);
    expect(ledger.todayTotalBurned, ledger.baseTdee);
    expect(await store.pref(ledger.steps.key), isNull);
  });

  test('传感器基线、回拨、重启、时区和 04:00 跨日', () async {
    response = {
      'status': 'ok',
      'count': 30000,
      'boot': '1',
      'elapsed': 500,
      'zone': 'A',
    };
    await ledger.steps.select(StepSource.sensor);
    expect(ledger.steps.status, 'baseline');
    expect(ledger.steps.count, isNull);
    response['count'] = 38000;
    now = DateTime(2026, 12, 3, 3, 59);
    await ledger.steps.refresh();
    expect(ledger.steps.count, 8000);
    final yesterday = ledger.steps.key;
    now = DateTime(2026, 12, 3, 4);
    await ledger.reload();
    await settled();
    expect(await store.pref(yesterday), contains('8000'));
    expect(ledger.steps.count, isNull);
    for (final change in [
      {'count': 3},
      {'boot': '2', 'count': 12000},
      {'zone': 'B'},
    ]) {
      response.addAll(change);
      await ledger.steps.refresh();
      expect(ledger.steps.status, 'baseline');
    }
    response = {'status': 'ok', 'count': 8000};
    await ledger.steps.select(StepSource.health);
    expect(ledger.stepKcal, 71);
    await ledger.steps.select(null);
    expect(ledger.stepKcal, 0);
    expect(await store.pref('counter:1'), isNull);
  });

  test('读取中切换角色，不把前一角色的计步写入新账本', () async {
    await store.db.insert('profiles', {
      ...ledger.profile!.row,
      'id': 2,
      'name': '另一角色',
    });
    await ledger.steps.select(StepSource.health);
    pending = Completer<RowData>();
    final read = ledger.steps.refresh();
    await ledger.select(2);
    pending!.complete({'status': 'ok', 'count': 12000});
    await read;
    expect(ledger.steps.source, isNull);
    expect(ledger.stepKcal, 0);
    expect(await store.pref(ledger.steps.key), isNull);
    expect(await store.pref('walk:1:${ledger.date}'), contains('8000'));
  });

  testWidgets('320 宽设置页在慢读取时可关闭，拒绝授权后也可关闭', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: ledger,
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await t.pumpAndSettle();
    final toggle = find.text('按步数调整热量');
    pending = Completer<RowData>();
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(ledger.steps.busy, isTrue);
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(ledger.steps.source, isNull);
    pending!.complete(response);
    await t.pumpAndSettle();
    expect(ledger.stepKcal, 0);
    pending = null;
    response = {'status': 'denied'};
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(find.textContaining('尚未授权'), findsOneWidget);
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(ledger.steps.source, isNull);
    expect(t.takeException(), isNull);
  });

  test('关闭和换日丢弃过期回调', () async {
    await ledger.steps.select(StepSource.health);
    pending = Completer<RowData>();
    final read = ledger.steps.refresh();
    await ledger.steps.select(null);
    pending!.complete(response);
    await read;
    expect(ledger.steps.count, isNull);
    expect(await store.pref(ledger.steps.key), isNull);
    pending = null;
    await ledger.steps.select(StepSource.health);
    pending = Completer<RowData>();
    final stale = ledger.steps.refresh();
    now = DateTime(2026, 12, 3, 4);
    final old = pending!;
    pending = null;
    response = {'status': 'ok', 'count': 3000};
    await ledger.reload();
    old.complete({'status': 'ok', 'count': 15000});
    await stale;
    await settled();
    expect(ledger.steps.count, 3000);
    expect(ledger.stepKcal, 0);
  });

  test('步数提示区分日常预留、手记重叠、零步和缺数据', () async {
    String summary() => ledger.steps.summary(ledger.profile!, ledger.stepKcal);
    response['count'] = 3000;
    await ledger.steps.select(StepSource.health);
    expect(summary(), '今日 3,000 步 · 已含在日常活动中 · 12:30\u00a0同步');
    response['count'] = 0;
    await ledger.steps.refresh();
    expect(summary(), contains('暂无额外消耗'));
    response['count'] = 8000;
    ledger.entries = [
      {'category': '运动', 'name': '跑步', 'kcal': 200},
    ];
    await ledger.steps.refresh();
    expect(summary(), contains('与手记运动重叠'));
    response = {'status': 'empty'};
    await ledger.steps.refresh();
    expect(summary(), contains('暂无读数'));
    expect(summary(), isNot(contains('已计入')));
  });

  testWidgets('320 宽设置授权取消后重试，首页区分手记和步数消耗', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    response = {'status': 'cancelled'};

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ledger,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: const Landing(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('运动消耗'), findsOneWidget);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按步数调整热量'));
    await tester.pumpAndSettle();
    expect(find.textContaining('授权已取消'), findsOneWidget);
    expect(find.textContaining('已计入'), findsNothing);
    response = {'status': 'ok', 'count': 12000};
    final retry = find.text('重新授权');
    await tester.scrollUntilVisible(
      retry,
      180,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('已连接 Health Connect'), findsOneWidget);
    expect(find.text('刷新步数'), findsOneWidget);
    expect(find.text('重新授权'), findsNothing);
    expect(find.textContaining('日常活动已含 5,000 步'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      find.text('今日 12,000 步 · 已计入 +167 kcal · 12:30\u00a0同步'),
      findsOneWidget,
    );
    expect(find.text('手记运动'), findsOneWidget);
    expect(find.text('运动消耗'), findsNothing);
    expect(find.text('全天预计总消耗  2127 kcal'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
