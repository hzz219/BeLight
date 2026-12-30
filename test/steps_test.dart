import 'dart:async' show Completer;
import 'package:pure_deficit/steps.dart';
import 'package:pure_deficit/step_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    const sourceChannel = MethodChannel('pure_deficit/steps');
    final bridge =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bridge.setMockMethodCallHandler(
      sourceChannel,
      (method) async => {'health': 'available'},
    );
    addTearDown(() => bridge.setMockMethodCallHandler(sourceChannel, null));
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

  RowData counter(int raw, {String boot = '1', int elapsed = 500}) => {
    'status': 'ok',
    'count': raw,
    'boot': boot,
    'elapsed': elapsed,
    'zone': 'A',
  };

  Future<bool> correct(int? n, {bool track = false}) =>
      ledger.steps.correct(n, ledger.steps.binding, now, track: track);

  test('重复、暂停、时钟漂移和短暂计数回退不能捏造零步或抹除已有差值', () async {
    final steps = ledger.steps;
    response = counter(15000);
    await steps.select(StepSource.sensor);
    await steps.refresh();
    expect(steps.status, 'unchanged');
    expect(steps.count, isNull);
    expect(await store.pref(steps.key), isNull);
    response = counter(15018);
    await steps.refresh();
    for (final event in [
      {'status': 'empty'},
      counter(15018),
      counter(3),
      counter(16000, elapsed: 1),
    ]) {
      response = event;
      await steps.refresh();
      expect(steps.count, 18);
    }
    now = now.subtract(const Duration(minutes: 2));
    response = counter(18000);
    await steps.refresh();
    expect(steps.status, 'clock');
    now = now.add(const Duration(minutes: 3));
    response = counter(15030);
    await steps.refresh();
    expect(steps.count, 30);
    steps.reset();
    response = {'status': 'empty'};
    await ledger.reload();
    await settled();
    expect(steps.count, 30);
  });

  test('校准单独取基准，新增、重启、回退、撤销、冷启动和覆盖不重复', () async {
    final steps = ledger.steps;
    response = counter(30000);
    await steps.select(StepSource.sensor);
    response = counter(31000);
    expect(await correct(5229, track: true), isTrue);
    await settled();
    expect(steps.count, 5229);
    response = counter(31120);
    await steps.refresh();
    await steps.refresh();
    expect(steps.count, 5349);
    steps.reset();
    await ledger.reload();
    await settled();
    expect(steps.count, 5349);
    response = counter(1);
    await steps.refresh();
    expect(steps.count, 5349);
    response = counter(100, boot: '2');
    await steps.refresh();
    expect(steps.count, 5349);
    response = counter(123, boot: '2');
    await steps.refresh();
    expect(steps.count, 5372);
    await correct(6023);
    await steps.refresh();
    expect(steps.count, 6023);
    await correct(null);
    await settled();
    expect(steps.manual, isFalse);
    expect(steps.count, 1143);
  });

  test('拒权仍可补录。过期回调、午夜与跨日、同编号和隐私边界', () async {
    final steps = ledger.steps;
    response = {'status': 'denied'};
    await steps.select(StepSource.health);
    final before = ledger.snapshot();
    pending = Completer<RowData>();
    final lateRead = steps.refresh();
    await correct(8000);
    pending!.complete({'status': 'ok', 'count': 9999});
    await lateRead;
    pending = null;
    expect(ledger.stepKcal, 71);
    expect(ledger.snapshot(), {...before, '今日风格': '活跃'});
    expect(await store.exportJson(), isNot(contains('walk:')));
    final opened = now;
    now = DateTime(2026, 12, 3, 1);
    expect(await steps.correct(200, steps.binding, opened), isFalse);
    expect(steps.count, 8000);
    final old = steps.binding;
    now = DateTime(2026, 12, 3, 4);
    await ledger.reload();
    await settled();
    expect(steps.manual, isFalse);
    expect(steps.count, isNull);
    expect(await steps.correct(300, old, now), isFalse);
    await steps.select(null);
    await correct(5229);
    steps.reset();
    await ledger.reload();
    expect(steps.count, 5229);
    await correct(null);
    expect(steps.active, isFalse);
  });

  test('小米批次整日覆盖，同日临时回退保持可靠快照', () async {
    final steps = ledger.steps;
    response = {'status': 'ok', 'mi': true, 'count': 5229};
    await steps.select(StepSource.sensor);
    await steps.refresh();
    expect(steps.mi, isTrue);
    expect(steps.count, 5229);
    response = counter(32000);
    await steps.refresh();
    expect(steps.status, 'miPending');
    expect(steps.count, 5229);
    response = {'status': 'ok', 'mi': true, 'count': 6280};
    await steps.refresh();
    expect(steps.count, 6280);
    await steps.select(null);
    expect(steps.mi, isFalse);
  });

  test('外部步数覆盖期间保留已开启的服务，撤销与次日恢复不重复', () async {
    final steps = ledger.steps;
    const channel = MethodChannel('pure_deficit/continuous');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var raw = 30000, stops = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'prepare') return {'status': 'granted'};
      if (call.method == 'stop') {
        stops++;
        return null;
      }
      return {
        ...counter(raw),
        'status': 'running',
        'day': steps.day,
        'raw': raw,
        'count': raw - 30000,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    response = counter(raw);
    await steps.select(StepSource.sensor);
    await steps.setContinuous(true);
    await settled();
    await correct(5229);
    raw += 120;
    await steps.refresh();
    expect(steps.continuous, isTrue);
    expect(steps.count, 5229);
    expect(stops, 0);
    await correct(null);
    await settled();
    expect(steps.count, 120);
    await correct(6210);
    now = DateTime(2026, 12, 3, 4, 1);
    raw = 30040;
    await ledger.reload();
    await settled();
    expect(steps.count, 40);
    expect(steps.manual, isFalse);
    await steps.select(null);
    expect(stops, 1);
  });

  group('运动通知', () {
    const channel = MethodChannel('pure_deficit/step_notifications');
    const app = StepNotifications('com.huawei.health', '华为运动健康');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late RowData event;
    late List<String> methods;
    setUp(() {
      methods = [];
      event = {
        'status': 'ok',
        'package': app.package,
        'count': 5229,
        'time': now.millisecondsSinceEpoch,
      };
      messenger.setMockMethodCallHandler(channel, (call) async {
        methods.add(call.method);
        if (call.method == 'cancel') return null;
        if (call.method == 'status') return {'status': 'ok'};
        if (call.method == 'apps') {
          return {'other': '无关', app.package: app.name};
        }
        expect(call.arguments['package'], app.package);
        return pending == null ? event : await pending!.future;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    testWidgets('窄屏先选应用并确认，授权只能手动打开，取消不改变原来源', (t) async {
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
      Future<void> tap(String label) async {
        final item = find.text(label);
        await t.ensureVisible(item);
        await t.pumpAndSettle();
        await t.tap(item);
        await t.pumpAndSettle();
      }

      await tap('外接设备');
      await tap('选择运动通知');
      expect(find.text('无关'), findsNothing);
      await tap('取消');
      expect(ledger.steps.active, isFalse);
      await tap('外接设备');
      await tap('选择运动通知');
      await tap(app.name);
      expect(methods, ['apps', 'apps']);
      event = {'status': 'denied'};
      await tap('确认选择');
      expect(ledger.steps.active, isFalse);
      expect(methods, isNot(contains('openSettings')));
      expect(find.text('前往设置'), findsOneWidget);
      await tap('取消');
      expect(ledger.steps.active, isFalse);
      expect(t.takeException(), isNull);
    });

    test('通知关闭和切换角色阻止晚到结果，手动覆盖不再读取，撤权后不恢复旧值', () async {
      final steps = ledger.steps;
      await steps.select(StepSource.notification, app: app);
      await correct(8700);
      final n = methods.where((m) => m == 'read').length;
      await steps.refresh();
      expect(methods.where((m) => m == 'read').length, n);
      expect(steps.count, 8700);
      event = {'status': 'denied'};
      await correct(null);
      await settled();
      expect(steps.count, isNull);
      await store.db.insert('profiles', {
        ...ledger.profile!.row,
        'id': 2,
        'name': '乙',
      });
      pending = Completer<RowData>();
      final old = steps.refresh();
      await ledger.select(2);
      pending!.complete({
        'status': 'ok',
        'package': app.package,
        'count': 6500,
        'time': now.millisecondsSinceEpoch,
      });
      await old;
      expect(steps.notifications, isNull);
      expect(steps.count, isNull);
      expect(await store.pref('steps:2'), isNull);
    });

    test('通知只接受六小时内同一账本日的时间，并显示发布时间', () async {
      final steps = ledger.steps;
      final sent = now.subtract(const Duration(hours: 6));
      event['time'] = sent.millisecondsSinceEpoch - 1;
      await steps.select(StepSource.notification, app: app);
      expect(steps.count, isNull);
      event['time'] = sent.millisecondsSinceEpoch;
      await steps.refresh();
      expect(steps.time, sent);
      expect(
        steps.summary(ledger.profile!, ledger.stepKcal),
        contains('06:30'),
      );
      now = now.add(const Duration(minutes: 10));
      await steps.refresh();
      expect(steps.count, 5229);
      expect(steps.status, 'stale');
      expect(steps.time, sent);
    });

    test('默认不读，白名单、重复、临时无值、拒权和关闭', () async {
      final steps = ledger.steps;
      await steps.refresh();
      expect(methods, isEmpty);
      expect(await StepNotifications.apps(), {app.package: app.name});
      await steps.select(StepSource.notification, app: app);
      expect(steps.count, 5229);
      await steps.refresh();
      expect(steps.count, 5229);
      event = {'status': 'empty'};
      await steps.refresh();
      expect(steps.count, 5229);
      expect(await store.exportJson(), isNot(contains(app.package)));
      event = {'status': 'denied'};
      await steps.refresh();
      expect(steps.count, isNull);
      expect(steps.needsPermission, isTrue);
      await steps.select(null);
      expect(await store.pref('steps:1'), isNull);
      expect(await store.pref(steps.key), isNull);
    });
    test('旧通知、不同应用、午夜、换日和后台回调', () async {
      final steps = ledger.steps;
      await steps.select(StepSource.notification, app: app);
      event = {...event, 'count': 9000, 'package': 'com.vivo.health'};
      await steps.refresh();
      expect(steps.status, 'stale');
      event = {
        ...event,
        'package': app.package,
        'time': now.millisecondsSinceEpoch - 1,
      };
      await steps.refresh();
      expect(steps.count, 5229);
      pending = Completer<RowData>();
      final reading = steps.refresh();
      steps.setForeground(false);
      pending!.complete({...event, 'time': now.millisecondsSinceEpoch});
      await reading;
      pending = null;
      expect(steps.count, 5229);
      steps.setForeground(true);
      now = DateTime(2026, 12, 3, 2);
      await steps.refresh();
      expect(methods.last, 'status');
      expect(steps.count, 5229);
      now = DateTime(2026, 12, 3, 5);
      await ledger.reload();
      await settled();
      expect(steps.count, isNull);
    });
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
    expect(find.textContaining('全天摄入未知'), findsWidgets);
    expect(find.textContaining('估算缺口'), findsNothing);
    expect(find.textContaining('500 步 · 净修正 +0 kcal'), findsOneWidget);
  });

  test('默认关闭，覆盖重复、增加与系统更正，预算和剩余联动，AI 快照仅档位变化', () async {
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
    expect(ledger.snapshot(), {...before, '今日风格': '活跃'});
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
    expect(ledger.steps.count, 12000);
    expect(ledger.stepKcal, 67);
    response['count'] = 3000;
    await ledger.steps.refresh();
    expect(ledger.stepKcal, 0);
  });

  test('授权后读取，冷启动和回前台不再申请，暂时空读保留快照，拒权回到原预算', () async {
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
    expect(asks, [true, false]);
    expect(ledger.steps.count, 12000);
    response = {'status': 'denied'};
    await ledger.steps.refresh();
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
    await t.tap(find.text('外接设备').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Health Connect'));
    await t.pumpAndSettle();
    expect(ledger.steps.connecting, isTrue);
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
    await t.tap(find.text('外接设备').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Health Connect'));
    await t.pumpAndSettle();
    expect(find.textContaining('未获授权'), findsOneWidget);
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
    expect(ledger.steps.count, 3000);
    await ledger.steps.select(null);
    await ledger.steps.select(StepSource.health);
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
    expect(summary(), contains('上次记录'));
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
    await tester.tap(find.text('外接设备'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Health Connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未获授权'), findsOneWidget);
    expect(find.textContaining('已计入'), findsNothing);
    response = {'status': 'ok', 'count': 12000};
    await tester.tap(find.text('外接设备'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Health Connect'));
    await tester.pumpAndSettle();
    expect(find.text('已读取 Health Connect 汇总'), findsOneWidget);
    expect(find.text('刷新步数'), findsOneWidget);
    expect(find.text('重新授权'), findsNothing);
    expect(find.textContaining('日常活动已含 5,000 步'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('今日12000步'), findsOneWidget);
    expect(find.text('手记运动'), findsOneWidget);
    expect(find.text('运动消耗'), findsNothing);
    expect(find.text('全天预计总消耗  2127 kcal'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });
}
