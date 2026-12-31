import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pure_deficit/ai.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/history.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/main.dart';
import 'package:pure_deficit/steps.dart';
import 'package:pure_deficit/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const reader = MethodChannel('pure_deficit/steps');
  const service = MethodChannel('pure_deficit/continuous');
  const capture = MethodChannel('pure_deficit/step_capture');
  late Directory dir;
  late LocalDb db;
  late Ledger l;
  late StepSync s;
  late DateTime now;
  late RowData reply;
  late List<Map> reads;
  late int advice;
  late List<String> calls;
  Completer<RowData>? pending;
  RowData raw(int n, [String boot = 'a']) => {
    'status': 'ok',
    'count': n,
    'boot': boot,
    'zone': 'Asia/Shanghai',
    'elapsed': now.millisecondsSinceEpoch,
  };
  Future<void> settle() async {
    for (var i = 0; i < 200 && s.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(s.busy, isFalse);
  }

  Future<void> edit(int? n, {bool track = false}) async {
    expect(await s.correct(n, s.binding, now, track: track), isTrue);
    await settle();
  }

  Future<void> read(RowData data) async {
    now = now.add(const Duration(minutes: 1));
    reply = data;
    await s.refresh();
  }

  Future<void> profile(int id) async {
    await db.db.insert('profiles', {
      'id': id,
      'name': 'QA$id',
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
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('step-flow-');
    await databaseFactory.setDatabasesPath(dir.path);
    db = await LocalDb.open();
    now = DateTime(2026, 12, 2, 12, 30);
    advice = 0;
    reads = [];
    calls = [];
    pending = null;
    reply = raw(50000);
    messenger.setMockMethodCallHandler(reader, (c) async {
      if (c.method == 'access') return true;
      if (c.method == 'sources') return {'health': 'available'};
      reads.add(c.arguments as Map);
      return pending == null ? reply : await pending!.future;
    });
    messenger.setMockMethodCallHandler(service, (c) async {
      calls.add(c.method);
      return null;
    });
    await profile(1);
    l = Ledger(
      db,
      now: () => now,
      requestAdvice: (_, _) async {
        advice++;
        return '本地';
      },
    );
    s = l.steps;
    await l.reload();
  });
  tearDown(() async {
    for (var i = 0; i < 100 && l.adviceRequestInFlight; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    l.dispose();
    for (final c in [reader, service, capture]) {
      messenger.setMockMethodCallHandler(c, null);
    }
    await db.db.close();
    await dir.delete(recursive: true);
  });

  test('自动读取一分钟去重，冷启动也保留 2497 步，手动可跳过', () async {
    await s.select(StepSource.sensor);
    await read(raw(52497));
    final stamp = s.time;
    expect(s.summary(l.profile!, l.stepKcal), contains('2,497 步'));
    expect(l.stepKcal, 0);
    now = now.add(const Duration(seconds: 59));
    await l.checkDate(refreshAdvice: false);
    await settle();
    s.reset();
    await l.reload();
    await settle();
    expect(reads.length, 2);
    expect(s.time, stamp);
    now = now.add(const Duration(seconds: 1));
    await l.checkDate(refreshAdvice: false);
    await settle();
    expect(reads.length, 3);
    expect(s.time, stamp);
    await s.refresh();
    expect(reads.length, 4);
  });

  test('已有步数自动读取时显示不变，空读失败也节流', () async {
    await s.select(StepSource.health);
    final before = s.summary(l.profile!, l.stepKcal);
    for (final state in ['empty', 'failed']) {
      now = now.add(const Duration(minutes: 1));
      final p = pending = Completer<RowData>();
      await l.checkDate(refreshAdvice: false);
      final visible = s.summary(l.profile!, l.stepKcal);
      p.complete({'status': state});
      pending = null;
      await settle();
      expect(visible, before);
      expect(s.summary(l.profile!, l.stepKcal), before);
      final n = reads.length;
      await l.checkDate(refreshAdvice: false);
      await settle();
      expect(reads.length, n);
    }
  });

  test('升级旧手机设置与零值，重复回前台不请求授权或开启服务', () async {
    await db.setPref('steps:1', 'sensor');
    await db.setPref(
      s.key,
      jsonEncode({
        'count': 0,
        'time': now.millisecondsSinceEpoch,
        'credit': 0,
        'source': 'sensor',
      }),
    );
    await l.reload();
    await settle();
    expect(s.count, isNull);
    expect(s.status, 'baseline');
    await read(raw(58000));
    final before = l.remaining;
    for (var i = 0; i < 3; i++) {
      l.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await settle();
    }
    expect(s.count, 8000);
    expect(l.remaining, before);
    expect(reads.map((r) => r['ask']), everyElement(false));
    expect(calls, isEmpty);
    await read({'status': 'empty'});
    expect(s.count, 8000);
    expect(s.summary(l.profile!, l.stepKcal), contains('上次记录'));
    await read(raw(15, 'b'));
    expect(s.count, 8000);
    await read(raw(135, 'b'));
    expect(s.count, 8120);
  });

  test('同机跟进和重新校准，手表覆盖后不再跟进', () async {
    await s.select(StepSource.sensor);
    final original = l.remaining;
    await edit(5229, track: true);
    expect(reads.last['counterOnly'], isTrue);
    await read(raw(50120));
    expect(s.count, 5349);
    expect(l.remaining, original + 8);
    await edit(6000, track: true);
    await s.refresh();
    expect(s.count, 6000);
    await read(raw(50140));
    expect(s.count, 6020);
    await read({'status': 'denied'});
    expect(s.count, 6020);
    await edit(5229);
    final n = reads.length;
    await read(raw(60140));
    expect(reads.length, n);
    expect(s.count, 5229);
    expect(l.remaining, original + 5);
    await edit(null);
    expect(s.count, 10140);
    await s.select(null);
    expect(l.remaining, original);
    expect(await db.pref('counter:1'), isNull);
  });

  test('撤销覆盖时手机超时仍能看到补录前已确认的步数', () async {
    await s.select(StepSource.sensor);
    await read(raw(62000));
    expect(l.stepKcal, 167);
    await edit(5229);
    reply = {'status': 'empty'};
    await edit(null);
    final afterUndo = [s.count, l.stepKcal];
    await read(raw(62000));
    expect([s.count, l.stepKcal], [12000, 167]);
    expect(afterUndo, [12000, 167]);
  });

  test('健康服务暂时空读保留已确认值并显示非实时状态', () async {
    reply = {'status': 'ok', 'count': 12000};
    await s.select(StepSource.health);
    expect(l.stepKcal, 167);
    await read({'status': 'empty'});
    expect(
      [s.count, l.stepKcal, await db.pref(s.key) != null],
      [12000, 167, true],
    );
    expect(s.summary(l.profile!, l.stepKcal), contains('上次记录'));
  });

  test('小米系统总数后撤权，仍有重新授权入口', () async {
    reply = {'status': 'ok', 'count': 12000, 'mi': true};
    await s.select(StepSource.sensor);
    await read(raw(90000));
    expect(s.count, 12000);
    await read({'status': 'denied'});
    expect(s.needsPermission, isTrue, reason: s.diagnosis);
  });

  test('同一手机撤权后重新授权，原计数器没有被重复累加', () async {
    await s.select(StepSource.sensor);
    await read(raw(62000));
    await read({'status': 'denied'});
    expect(s.needsPermission, isTrue);
    reply = raw(62120);
    await s.refresh(ask: true);
    expect(s.count, 12120);
  });

  Future<void> home(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 800);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: l,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: const Landing(),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('旧版增量用户点一次本机读取，失败保留，成功替换不相加', (t) async {
    await s.select(StepSource.sensor);
    await read(raw(62000));
    final old = l.remaining;
    await home(t);
    messenger.setMockMethodCallHandler(reader, (c) async {
      if (c.method == 'sources') return {'vivo': true, 'health': 'unavailable'};
      if (c.method == 'access') return true;
      expect(c.arguments['recordsOnly'], true);
      expect(c.arguments['vivo'], true);
      reads.add(c.arguments as Map);
      return reply;
    });
    reply = {'status': 'empty'};
    await t.tap(find.text('今日12000步'));
    await t.pumpAndSettle();
    final button = find.text('手机步数');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
    expect([s.source, s.count, l.remaining], [StepSource.sensor, 12000, old]);
    reply = {'status': 'ok', 'vivo': true, 'count': 2497};
    await t.tap(button);
    await t.pumpAndSettle();
    expect([s.source, s.count, l.stepKcal], [StepSource.vivo, 2497, 0]);
    expect(find.textContaining('2,497 步'), findsOneWidget);
    expect(await db.pref('steps:1'), 'vivo');
    expect(await db.pref('counter:1'), isNull);
    final n = reads.length;
    s.reset();
    await l.reload();
    await t.pumpAndSettle();
    expect([s.count, reads.length], [2497, n]);
    now = DateTime(2026, 12, 3, 1);
    await l.checkDate(refreshAdvice: false);
    await t.pumpAndSettle();
    expect([s.count, reads.length], [2497, n]);
    now = DateTime(2026, 12, 3, 4);
    reply = {'status': 'empty'};
    await l.checkDate(refreshAdvice: false);
    await t.pumpAndSettle();
    expect([s.count, reads.length], [null, n + 1]);
    expect(calls, isEmpty);
  });

  testWidgets('vivo 跨 04 点读空，短暂离开后到期自动补读，零步也持续刷新', (t) async {
    now = DateTime(2026, 12, 3, 3, 59, 59);
    await db.setPref('steps:1', 'vivo');
    await l.reload();
    l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    Future<void> advance(int seconds) async {
      final elapsed = Duration(seconds: seconds);
      now = now.add(elapsed);
      await t.pump(elapsed);
    }

    try {
      reply = {'status': 'empty'};
      await advance(0);
      expect(reads, isEmpty);
      await advance(1);
      expect(reads, hasLength(1));
      expect(s.count, isNull);
      l.didChangeAppLifecycleState(AppLifecycleState.paused);
      await advance(35);
      s.reset();
      await l.reload();
      l.didChangeAppLifecycleState(AppLifecycleState.resumed);
      reply = {'status': 'ok', 'vivo': true, 'count': 0, 'verifiedZero': true};
      await advance(24);
      expect(reads, hasLength(1));
      await advance(1);
      expect(s.count, 0);
      reply = {'status': 'ok', 'vivo': true, 'count': 12000};
      await advance(60);
      expect(s.count, 12000);
      expect(
        reads.every((r) => r['ask'] == false && r['vivo'] == true),
        isTrue,
      );
      final budget = l.remaining;
      await advance(60);
      expect(l.remaining, budget);
      await s.select(null);
      await advance(120);
      expect(reads, hasLength(4));
    } finally {
      l.didChangeAppLifecycleState(AppLifecycleState.paused);
    }
  });

  testWidgets('系统忙每分钟只试一次，撤权等待恢复，离开前台不重试', (t) async {
    var access = true;
    messenger.setMockMethodCallHandler(reader, (call) async {
      if (call.method == 'access') return access;
      reads.add(call.arguments as Map);
      return reply;
    });
    Future<void> advance(int seconds) async {
      final elapsed = Duration(seconds: seconds);
      now = now.add(elapsed);
      await t.pump(elapsed);
    }

    void resume() => l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    void pause() => l.didChangeAppLifecycleState(AppLifecycleState.paused);
    try {
      reply = {'status': 'busy'};
      await db.setPref('steps:1', 'vivo');
      await l.reload();
      resume();
      await advance(59);
      expect(reads, hasLength(1));
      await advance(1);
      expect(reads, hasLength(2));
      pause();
      await advance(180);
      expect(reads, hasLength(2));
      access = false;
      reply = {'status': 'denied'};
      resume();
      await advance(0);
      expect(s.needsPermission, isTrue);
      for (var i = 0; i < 3; i++) {
        pause();
        resume();
        await advance(1);
      }
      expect(reads, hasLength(3));
      access = true;
      reply = {'status': 'ok', 'vivo': true, 'count': 12000};
      pause();
      resume();
      await advance(0);
      expect(s.count, 12000);
      expect(reads, hasLength(4));
      expect(reads.every((r) => r['ask'] == false), isTrue);
    } finally {
      pause();
    }
  });

  test('切源探测成功但落库排队时离开前台，弃用旧结果并保留原选择', () async {
    reply = {'status': 'ok', 'count': 9000};
    await s.select(StepSource.health);
    final entered = Completer<void>(), release = Completer<void>();
    final queue = db.db.transaction((tx) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    reply = {'status': 'ok', 'vivo': true, 'count': 14000};
    final switchSource = s.connect(StepSource.vivo);
    await Future<void>.delayed(Duration.zero);
    l.didChangeAppLifecycleState(AppLifecycleState.paused);
    l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    release.complete();
    await queue;
    expect(await switchSource, 'cancelled');
    await settle();
    expect(await db.pref('steps:1'), 'health');
    expect(jsonDecode((await db.pref(s.key))!)['count'], 9000);
    expect(s.count, 9000);
  });

  test('本机零步需明确验证，已知正数不可被清零', () async {
    reply = {'status': 'ok', 'vivo': true, 'count': 0};
    expect(await s.connect(StepSource.vivo), 'empty');
    expect(s.count, isNull);
    final verified = {
      'status': 'ok',
      'vivo': true,
      'count': 0,
      'verifiedZero': true,
    };
    reply = verified;
    expect(await s.connect(StepSource.vivo), 'ok');
    expect(s.count, 0);
    s.reset();
    await l.reload();
    await settle();
    expect(s.count, 0);
    await read({'status': 'ok', 'vivo': true, 'count': 12000});
    final budget = l.remaining;
    await read(verified);
    expect([s.count, l.remaining], [12000, budget]);
    reply = {'status': 'ok', 'count': 0};
    expect(await s.connect(StepSource.health), 'empty');
    expect([s.count, l.remaining], [12000, budget]);
  });

  test('换来源时权限失败保留手填，可信小米记录不退回传感器', () async {
    await edit(8000);
    reply = {'status': 'denied'};
    expect(await s.connect(StepSource.health), 'denied');
    expect(s.count, 8000);
    reply = raw(90000);
    expect(await s.connect(StepSource.system), 'empty');
    expect(s.count, 8000);
    reply = {'status': 'ok', 'count': 2497, 'mi': true};
    expect(await s.connect(StepSource.system), 'ok');
    expect([s.count, s.mi, s.manual], [2497, true, false]);
    await read(raw(90001));
    expect(s.count, 2497);
    expect(reads.last['recordsOnly'], true);
  });

  testWidgets('首页和设置保留低于日常档位的 2497 步，自动刷新不闪烁', (t) async {
    await s.select(StepSource.sensor);
    await read(raw(52497));
    final budget = l.remaining;
    await home(t);
    expect(find.text('今日2497步'), findsOneWidget);
    for (final settings in [false, true]) {
      if (settings) {
        await t.pumpWidget(
          ChangeNotifierProvider.value(
            value: l,
            child: const MaterialApp(home: SettingsPage()),
          ),
        );
        await t.pumpAndSettle();
      }
      now = now.add(const Duration(minutes: 1));
      final p = pending = Completer<RowData>();
      await l.checkDate(refreshAdvice: false);
      await t.pump();
      expect(
        find.textContaining(settings ? '2,497 步' : '今日2497步'),
        findsOneWidget,
      );
      expect(find.textContaining('正在读取步数'), findsNothing);
      p.complete(raw(52497));
      pending = null;
      await t.pumpAndSettle();
      expect(
        find.textContaining('已含在日常活动中'),
        settings ? findsOneWidget : findsNothing,
      );
      expect(l.remaining, budget);
    }
  });

  test('节流期只核验权限，撤销后清除缓存和预算', () async {
    await s.select(StepSource.health);
    messenger.setMockMethodCallHandler(reader, (c) async {
      expect(c.method, 'access');
      return false;
    });
    await l.checkDate(refreshAdvice: false);
    await settle();
    expect(s.count, isNull);
    expect(s.needsPermission, isTrue);
    expect(await db.pref(s.key), isNull);
    expect(l.stepKcal, 0);
  });

  Future<void> tapText(WidgetTester t, String text) async {
    final button = find.text(text);
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
  }

  for (final input in [
    '5,229',
    '5，229',
    '5,229 / 8,000',
    '5.2千',
    '-100',
    '200001',
    '1.2万',
    '12:30',
  ]) {
    testWidgets('首页无权限粘贴 $input 不可静默改成其他数', (t) async {
      await home(t);
      await t.tap(find.byTooltip('设置'));
      await t.pumpAndSettle();
      await tapText(t, '补录步数 · 手填或选截图');
      await t.enterText(find.byType(TextField), input);
      await tapText(t, '确认总数');
      expect(reads, isEmpty);
      if (['5,229', '5，229'].contains(input)) {
        expect(s.count, 5229);
        expect(find.textContaining('5,229 步'), findsOneWidget);
      } else {
        expect(s.count, isNull);
        expect(await db.pref(s.key), isNull);
        expect(find.byType(TextField), findsOneWidget);
      }
    });
  }

  testWidgets('取消或无效截图保留输入，候选不入账，返回触发的旧读取不能覆盖确认值', (t) async {
    await s.select(StepSource.sensor);
    await home(t);
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    await tapText(t, '补录步数 · 手填或选截图');
    await t.enterText(find.byType(TextField), '3200');
    final pick = Completer<int?>();
    messenger.setMockMethodCallHandler(capture, (c) => pick.future);
    await tapText(t, '从截图填入（离线）');
    final before = advice;
    now = now.add(const Duration(minutes: 1));
    final old = pending = Completer<RowData>();
    l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await t.pump();
    expect(s.busy, isTrue);
    pick.complete(null);
    await t.pumpAndSettle();
    expect(find.text('3200'), findsOneWidget);
    for (final n in [200001, 5229]) {
      messenger.setMockMethodCallHandler(capture, (c) async => n);
      await tapText(t, '从截图填入（离线）');
      expect(find.text(n == 5229 ? '5229' : '3200'), findsOneWidget);
      expect(s.count, isNull);
    }
    await tapText(t, '确认总数');
    old.complete(raw(88000));
    await t.pumpAndSettle();
    expect(s.count, 5229);
    expect(jsonDecode((await db.pref(s.key))!)['count'], 5229);
    expect(advice, before);
    l.didChangeAppLifecycleState(AppLifecycleState.paused);
  });

  test('原始部分、跟进、切档重载、撤销和换来源各自独立', () async {
    await profile(2);
    await s.select(StepSource.sensor);
    await read(raw(58000));
    final baseline = await db.pref('counter:1');
    await edit(5229, track: true);
    await read(raw(58120));
    expect(s.count, 5349);
    await l.select(2);
    expect(s.count, isNull);
    await edit(17000);
    await l.select(1);
    await settle();
    expect(s.count, 5349);
    expect(await db.pref('counter:1'), baseline);
    await edit(null);
    expect(s.count, 8120);
    await read(raw(58240));
    expect(s.count, 8240);
    await edit(15000, track: true);
    reply = {'status': 'ok', 'count': 7600};
    await s.select(StepSource.health);
    expect(s.count, 7600);
    expect(await db.pref('counter:1'), isNull);
    reply = raw(70000);
    await s.select(StepSource.sensor);
    expect(s.count, isNull);
    await read(raw(70042));
    expect(s.count, 42);
    await l.select(2);
    expect(s.count, 17000);
  });

  test('跟进期间手机重启，撤销后仍保有原始部分且新读数仅计一次', () async {
    await s.select(StepSource.sensor);
    await read(raw(58000));
    await edit(5229, track: true);
    await read(raw(58120));
    await read(raw(40, 'b'));
    await read(raw(140, 'b'));
    expect(s.count, 5449);
    await edit(null);
    final restored = s.count;
    await read(raw(180, 'b'));
    expect([restored, s.count], [8220, 8260]);
    expect(s.count, restored! + 40);
  });

  test('午夜拒绝旧弹窗，04点拒绝晚到读数，前一天存档不变', () async {
    now = DateTime(2026, 12, 2, 23, 59);
    await s.select(StepSource.sensor);
    await edit(5229, track: true);
    final opened = now, scope = s.binding, key = s.key;
    now = DateTime(2026, 12, 3, 0, 1);
    expect(await s.correct(9999, scope, opened), isFalse);
    await read(raw(50120));
    expect(s.count, 5349);
    now = DateTime(2026, 12, 3, 3, 59);
    final old = pending = Completer<RowData>();
    final task = s.refresh();
    await Future<void>.delayed(Duration.zero);
    now = DateTime(2026, 12, 3, 4);
    pending = null;
    reply = raw(58000);
    await l.checkDate(refreshAdvice: false);
    await settle();
    old.complete(raw(90000));
    await task;
    expect(s.count, isNull);
    expect(s.follow, isFalse);
    expect(jsonDecode((await db.pref(key))!)['count'], 5349);
    await read(raw(58060));
    expect(s.count, 60);
    expect(
      reads.last['start'],
      DateTime(2026, 12, 3, 4).millisecondsSinceEpoch,
    );
  });

  for (final scenario in ['关闭', '切档', '恢复同ID']) {
    test('$scenario 后旧授权回调不能重新读写', () async {
      await profile(2);
      final backup = await db.exportJson();
      final old = pending = Completer<RowData>();
      final task = s.select(StepSource.health);
      for (var i = 0; i < 100 && reads.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(reads.single['ask'], isTrue);
      final key = s.key;
      if (scenario == '关闭') {
        await s.select(null);
      } else if (scenario == '切档') {
        await l.select(2);
      } else {
        await s.stopContinuous();
        await db.importJson(backup);
        s.reset();
        await l.reload();
      }
      pending = null;
      old.complete({'status': 'granted'});
      await task;
      expect(reads, hasLength(1));
      expect(s.active, isFalse);
      expect(await db.pref(key), isNull);
    });
  }

  testWidgets('跑步去重、上限及换日归档与首页热量明细一致', (t) async {
    await db.db.insert('exercise_logs', {
      'profile_id': 1,
      'logical_date': l.date,
      'category': '运动',
      'name': '跑步',
      'kcal': 100,
      'comment': '',
      'warning': 0,
      'created': now.toIso8601String(),
    });
    await l.reload();
    final remaining = l.remaining;
    await edit(5229);
    expect(l.remaining, remaining);
    await edit(40000);
    expect(l.stepKcal, 350);
    expect(l.remaining, remaining + 350);
    await home(t);
    await tapText(t, '全天预计总消耗  ${l.todayTotalBurned} kcal');
    expect(find.textContaining('步数额外消耗 350'), findsOneWidget);
    expect(find.text('今日40000步'), findsOneWidget);
    now = DateTime(2026, 12, 3, 4);
    await l.reload();
    expect(l.stepKcal, 0);
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: l,
        child: const MaterialApp(home: HistoryPage()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('40000 步 · 净修正 +350 kcal'), findsOneWidget);
  });

  test('连续服务停止回退，顾问实际请求与备份均不含原始读数、补录、令牌', () async {
    final before = l.snapshot();
    var running = true;
    messenger.setMockMethodCallHandler(service, (c) async {
      calls.add(c.method);
      if (c.method == 'prepare') return {'status': 'granted'};
      if (c.method == 'start') return {'status': 'running'};
      if (c.method == 'status') {
        return running
            ? {
                ...raw(50120),
                'status': 'running',
                'day': s.day,
                'raw': 50120,
                'count': 120,
              }
            : {'status': 'stopped'};
      }
      return null;
    });
    await s.select(StepSource.sensor);
    await edit(15229, track: true);
    await s.setContinuous(true);
    await settle();
    expect(s.count, 15349);
    expect(s.continuous, isTrue);
    final token = (await db.pref('continuous:1'))!;
    expect(l.snapshot(), {...before, '今日风格': '高度活跃'});
    final backup = await db.exportJson();
    await db.apis.save(
      name: 'QA',
      baseUrl: 'https://qa.invalid/v1',
      modelName: 'synthetic',
      key: 'fake-only',
    );
    var payload = '';
    await http.runWithClient(
      () => AiService.refreshAdvice(db, l.snapshot()),
      () => MockClient((r) async {
        payload = utf8.decode(r.bodyBytes);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({'advice': 'try salad'}),
                },
              },
            ],
          }),
          200,
        );
      }),
    );
    expect(payload, isNotEmpty);
    for (final data in [backup, payload]) {
      for (final secret in [
        token,
        'continuous:',
        'counter:',
        'steps:',
        'walk:',
        'anchor',
        '50120',
        '15229',
        '15349',
      ]) {
        expect(data, isNot(contains(secret)));
      }
    }
    running = false;
    await s.refresh();
    expect(s.continuous, isFalse);
    expect(s.count, 15349);
    expect(await db.pref('continuous:1'), isNull);
    await read(raw(50200));
    expect(s.count, 15429);
  });

  test('晚到的连续授权不能替新档案启动服务', () async {
    await profile(2);
    await s.select(StepSource.sensor);
    final p = Completer<RowData>();
    messenger.setMockMethodCallHandler(service, (c) async {
      calls.add(c.method);
      if (c.method == 'prepare') return p.future;
      return null;
    });
    final task = s.setContinuous(true);
    await l.select(2);
    p.complete({'status': 'granted'});
    await task;
    expect(calls, isNot(contains('start')));
    expect(await db.pref('continuous:1'), isNull);
    expect(await db.pref('continuous:2'), isNull);
    expect(s.active, isFalse);
  });

  test('切换到乙后手机走的步数不应同时增加甲的跟进值', () async {
    await profile(2);
    await s.select(StepSource.sensor);
    await edit(5229, track: true);
    await read(raw(50120));
    expect(s.count, 5349);
    await l.select(2);
    await s.select(StepSource.sensor);
    await read(raw(58120));
    expect(s.count, 8000);
    await l.select(1);
    await settle();
    expect(s.count, 5349);
  });

  testWidgets('选图跨午夜，确认昨日候选不得入账', (t) async {
    now = DateTime(2026, 12, 2, 23, 59);
    await home(t);
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    await tapText(t, '补录步数 · 手填或选截图');
    final pick = Completer<int?>();
    messenger.setMockMethodCallHandler(capture, (c) => pick.future);
    await tapText(t, '从截图填入（离线）');
    now = DateTime(2026, 12, 3, 0, 1);
    pick.complete(5229);
    await t.pumpAndSettle();
    if (find.text('确认总数').evaluate().isNotEmpty) await tapText(t, '确认总数');
    expect(s.count, isNull);
    expect(await db.pref(s.key), isNull);
  });

  test('Health Connect 超时 failed 与明确撤权应区别处理', () async {
    reply = {'status': 'ok', 'count': 12000};
    await s.select(StepSource.health);
    await read({'status': 'failed'});
    final timeout = [s.count, l.stepKcal, await db.pref(s.key) != null];
    await read({'status': 'ok', 'count': 12000});
    await read({'status': 'denied'});
    expect(s.count, isNull);
    expect(await db.pref(s.key), isNull);
    expect(s.needsPermission, isTrue);
    expect(timeout, [12000, 167, true]);
  });

  test('关闭跟进清空快照和计数器，重启后不再请求任何权限', () async {
    await s.select(StepSource.sensor);
    await read(raw(62000));
    await edit(5229, track: true);
    await read(raw(62120));
    expect(s.count, 5349);
    await s.select(null);
    final n = reads.length;
    s.reset();
    await l.reload();
    await settle();
    expect(s.active, isFalse);
    expect(reads.length, n);
    for (final key in ['counter:1', 'steps:1', 'continuous:1', s.key]) {
      expect(await db.pref(key), isNull);
    }
  });

  test('同ID恢复前存在手机基准和补录，旧自动读取不能复写新账本', () async {
    await s.select(StepSource.sensor);
    await read(raw(62000));
    await edit(5229, track: true);
    final backup = await db.exportJson();
    final old = pending = Completer<RowData>();
    final task = s.refresh();
    await Future<void>.delayed(Duration.zero);
    await s.stopContinuous();
    await db.importJson(backup);
    s.reset();
    await l.reload();
    pending = null;
    old.complete(raw(68120));
    await task;
    expect(s.active, isFalse);
    for (final key in ['counter:1', 'steps:1', 'continuous:1', s.key]) {
      expect(await db.pref(key), isNull);
    }
  });

  test('仅有基准时补录跟进，乙走动后切回甲再撤销也必须隔离', () async {
    await profile(2);
    await s.select(StepSource.sensor);
    expect(s.count, isNull);
    await edit(5229, track: true);
    await l.select(2);
    await s.select(StepSource.sensor);
    await read(raw(58000));
    expect(s.count, 8000);
    await l.select(1);
    await settle();
    expect(s.count, 5229);
    await read(raw(58120));
    expect(s.count, 5349);
    await edit(null);
    expect(s.count, 120);
  });

  testWidgets('正式设置中拒权再授权和关闭后不再读取', (t) async {
    await home(t);
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    reply = {'status': 'denied'};
    await tapText(t, '外接设备');
    await tapText(t, 'Health Connect');
    expect(s.active, isFalse);
    expect(await db.pref('steps:1'), isNull);
    reply = {'status': 'ok', 'count': 12000};
    await tapText(t, '外接设备');
    await tapText(t, 'Health Connect');
    expect(l.stepKcal, 167);
    await read({'status': 'denied'});
    await t.pumpAndSettle();
    expect(find.text('重新授权'), findsOneWidget);
    expect(l.stepKcal, 0);
    await tapText(t, '按步数调整热量');
    expect(s.active, isFalse);
    final n = reads.length;
    await l.checkDate(refreshAdvice: false);
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    expect(reads.length, n);
    expect(await db.pref(s.key), isNull);
  });

  test('普通手机切档后若首次超时，冷启动也必须跳过另一人走动', () async {
    await profile(2);
    await s.select(StepSource.sensor);
    await read(raw(58000));
    await l.select(2);
    await s.select(StepSource.sensor);
    await read(raw(66000));
    reply = {'status': 'empty'};
    await l.select(1);
    await settle();
    expect(s.count, 8000);
    s.reset();
    reply = raw(66000);
    await l.reload();
    await settle();
    expect(s.count, 8000);
    await read(raw(66120));
    expect(s.count, 8120);
  });

  test('正式补录写入等待 SQLite 时，同日回前台不能抢走确认权', () async {
    await s.select(StepSource.sensor);
    await read(raw(58000));
    final entered = Completer<void>(), release = Completer<void>();
    final blocker = db.db.transaction((tx) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final save = s.correct(5229, s.binding, now);
    l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    release.complete();
    await blocker;
    final saved = await save;
    await settle();
    expect([saved, s.count, s.manual], [true, 5229, true]);
    expect(jsonDecode((await db.pref(s.key))!)['count'], 5229);
  });

  test('健康服务已有正数后意外归零或暂时空读重启均保留', () async {
    reply = {'status': 'ok', 'count': 12000};
    await s.select(StepSource.health);
    s.reset();
    reply = {'status': 'empty'};
    await l.reload();
    await settle();
    expect(s.count, 12000);
    expect(l.stepKcal, 167);
    await read({'status': 'ok', 'count': 0});
    expect(s.count, 12000);
    expect(l.stepKcal, 167);
  });

  for (final prior in [0, 8000]) {
    test('合成 v6 手机基准和 $prior 步升级后保留选择，不额外授权', () async {
      // Recreate the v6 schema boundary in the disposable database only.
      await db.db.execute('DROP TABLE table_meals');
      await db.db.execute('DROP TRIGGER IF EXISTS forget_table_profile');
      await db.db.execute('DROP TRIGGER IF EXISTS forget_step_counter');
      await db.db.setVersion(6);
      final stamp = now.millisecondsSinceEpoch;
      await db.setPref('steps:1', 'sensor');
      await db.setPref(
        'counter:1',
        jsonEncode({
          'epoch': jsonEncode([
            stepStart(now).millisecondsSinceEpoch,
            now.timeZoneOffset.inMinutes,
            'Asia/Shanghai',
            'a',
          ]),
          'first': 50000,
          'last': 50000 + prior,
          'elapsed': 1000,
          'time': stamp,
        }),
      );
      await db.setPref(
        s.key,
        jsonEncode({
          'count': prior,
          'time': stamp,
          'credit': prior == 0 ? 0 : 71,
          'source': 'sensor',
        }),
      );
      await db.db.close();
      db = await LocalDb.open();
      l.dispose();
      l = Ledger(db, now: () => now, requestAdvice: (_, _) async => '本地');
      s = l.steps;
      reply = raw(50000 + prior);
      await l.reload();
      await settle();
      expect(await db.db.getVersion(), LocalDb.version);
      expect(s.source, StepSource.sensor);
      expect(s.count, prior == 0 ? null : prior);
      await read(raw(50120 + prior));
      expect(s.count, prior + 120);
      expect(reads.map((r) => r['ask']), everyElement(false));
      expect(calls, isEmpty);
    });
  }

  test('连续计步从未获准时不写令牌，明确停止时丢弃在途状态', () async {
    await s.select(StepSource.sensor);
    await read(raw(58000));
    final status = Completer<RowData>();
    var granted = false;
    messenger.setMockMethodCallHandler(service, (c) async {
      calls.add(c.method);
      if (c.method == 'prepare') {
        return {'status': granted ? 'granted' : 'denied'};
      }
      if (c.method == 'start') return {'status': 'running'};
      if (c.method == 'status') return status.future;
      return null;
    });
    await s.setContinuous(true);
    expect(calls, isNot(contains('start')));
    expect(await db.pref('continuous:1'), isNull);
    granted = true;
    await s.setContinuous(true);
    expect(s.continuous, isTrue);
    expect(calls, contains('status'));
    await s.setContinuous(false);
    status.complete({
      ...raw(68000),
      'status': 'running',
      'day': s.day,
      'raw': 68000,
      'count': 10000,
    });
    await Future<void>.delayed(Duration.zero);
    expect(s.count, 8000);
    expect(await db.pref('continuous:1'), isNull);
    expect(s.continuous, isFalse);
    await read(raw(58120));
    expect(s.count, 8120);
  });

  test('补录等待落盘时明确关闭仍能取消写入', () async {
    await s.select(StepSource.sensor);
    await read(raw(58000));
    final entered = Completer<void>(), release = Completer<void>();
    final blocker = db.db.transaction((tx) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final save = s.correct(5229, s.binding, now);
    final off = s.select(null);
    release.complete();
    await blocker;
    await off;
    expect(await save, isFalse);
    expect(s.active, isFalse);
    expect(await db.pref(s.key), isNull);
    expect(await db.pref('steps:1'), isNull);
  });

  test('连续两次回前台只发一次读取，手动刷新可以替换旧请求', () async {
    await s.select(StepSource.sensor);
    now = now.add(const Duration(minutes: 1));
    final old = pending = Completer<RowData>();
    l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    l.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(reads, hasLength(2));
    pending = null;
    reply = raw(58000);
    await s.refresh();
    old.complete(raw(52000));
    await Future<void>.delayed(Duration.zero);
    expect(s.count, 8000);
    expect(jsonDecode((await db.pref(s.key))!)['count'], 8000);
    expect(reads.map((r) => r['ask']), [true, false, false]);
  });
  group('连续服务运行中使用手表当日总数', () {
    late bool running;
    late int counter, serviceTotal;
    late String token;
    late int baseRemaining;
    setUp(() async {
      running = false;
      counter = 58000;
      serviceTotal = 0;
      baseRemaining = l.remaining;
      messenger.setMockMethodCallHandler(service, (call) async {
        calls.add(call.method);
        final value = call.arguments['token'] as String;
        switch (call.method) {
          case 'prepare':
            token = value;
            return {'status': 'granted'};
          case 'start':
            expect(value, token);
            running = true;
            return {'status': 'running'};
          case 'status':
            if (!running || value != token) return {'status': 'stopped'};
            return {
              ...raw(counter),
              'status': 'running',
              'day': logicalDate(now),
              'raw': counter,
              'count': serviceTotal,
            };
          case 'stop':
            if (value == token) running = false;
            return null;
          default:
            throw StateError(call.method);
        }
      });
      await s.select(StepSource.sensor);
      await read(raw(counter));
      await s.setContinuous(true);
      await settle();
      expect(s.continuous, isTrue);
      expect(s.count, 8000);
      expect(await db.pref('continuous:1'), token);
      await edit(5229);
      counter += 120;
      serviceTotal = 120;
      await l.checkDate(refreshAdvice: false);
      await settle();
      expect([s.count, l.stepKcal, l.remaining], [5229, 5, baseRemaining + 5]);
    });

    void singleStart() {
      expect(calls.where((c) => c == 'prepare'), hasLength(1));
      expect(calls.where((c) => c == 'start'), hasLength(1));
    }

    test('当天只计手表，撤销恢复手机原始部分加新增', () async {
      expect(running, isTrue);
      expect(await db.pref('continuous:1'), token);
      await edit(null);
      expect([s.count, l.stepKcal], [8120, 74]);
      expect(s.continuous, isTrue);
      expect(calls, isNot(contains('stop')));
      singleStart();
    });

    test('冷启动仍覆盖，当日结束自动使用次日服务增量', () async {
      s.reset();
      await l.reload();
      await settle();
      expect(s.count, 5229);
      now = DateTime(2026, 12, 3, 4, 20);
      counter += 160;
      serviceTotal = 160;
      await l.checkDate(refreshAdvice: false);
      await settle();
      expect([s.count, s.manual, s.continuous], [160, false, true]);
      expect(l.stepKcal, 0);
      expect(calls, isNot(contains('stop')));
      singleStart();
    });

    testWidgets('设置可主动停止，撤销及次日都不自行启动', (t) async {
      await home(t);
      await t.tap(find.byTooltip('设置'));
      await t.pumpAndSettle();
      expect(running, isTrue);
      await tapText(t, '连续计步');
      expect(running, isFalse);
      expect(await db.pref('continuous:1'), isNull);
      expect(s.count, 5229);
      reply = raw(counter);
      await tapText(t, '更新或撤销补录');
      await tapText(t, '撤销补录，恢复原设置');
      await t.pumpAndSettle();
      expect(s.count, 8120);
      now = DateTime(2026, 12, 3, 5);
      await l.reload();
      await t.pumpAndSettle();
      expect(s.continuous, isFalse);
      singleStart();
    });

    for (final action in ['关闭', '切档']) {
      test('$action 必须停止且清除原令牌', () async {
        expect(running, isTrue);
        if (action == '关闭') {
          await s.select(null);
        } else {
          await profile(2);
          await l.select(2);
        }
        expect(running, isFalse);
        expect(await db.pref('continuous:1'), isNull);
        expect(s.continuous, isFalse);
        expect(s.count, isNull);
        singleStart();
      });
    }
    test('从通知停止后回前台只保留手表总数，不重新授权', () async {
      expect(running, isTrue);
      running = false;
      await l.checkDate(refreshAdvice: false);
      // The status-only check does not put the ledger in a loading state.
      for (var i = 0; i < 100 && await db.pref('continuous:1') != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(s.continuous, isFalse);
      expect(await db.pref('continuous:1'), isNull);
      expect([s.count, l.stepKcal], [5229, 5]);
      reply = raw(counter);
      await edit(null);
      expect(s.count, 8120);
      expect(s.continuous, isFalse);
      singleStart();
    });
  });
  for (final deduction in ['229', '5230', '-1', '取消扣除', '换截图']) {
    testWidgets('凌晨同源扣除 $deduction', (t) async {
      await home(t);
      await t.tap(find.byTooltip('设置'));
      await t.pumpAndSettle();
      await tapText(t, '补录步数 · 手填或选截图');
      await t.enterText(find.byType(TextField), '5,229');
      await tapText(t, '凌晨 4 点前走过？');
      await t.enterText(
        find.byType(TextField).last,
        ['取消扣除', '换截图'].contains(deduction) ? '229' : deduction,
      );
      await t.pumpAndSettle();
      final invalid = ['5230', '-1'].contains(deduction);
      if (!invalid) {
        expect(find.text('本次计入 5,000 步'), findsOneWidget);
      }
      if (deduction == '取消扣除') {
        await tapText(t, '取消扣除凌晨步数');
        expect(find.byType(TextField), findsOneWidget);
      } else if (deduction == '换截图') {
        messenger.setMockMethodCallHandler(capture, (c) async => 6000);
        await tapText(t, '从截图填入（离线）');
        expect(find.byType(TextField), findsOneWidget);
        expect(s.count, isNull);
      }
      await tapText(t, '确认总数');
      if (invalid) {
        expect(s.count, isNull);
        expect(await db.pref(s.key), isNull);
        expect(find.byType(TextField), findsNWidgets(2));
      } else {
        final expected = deduction == '229'
            ? 5000
            : deduction == '换截图'
            ? 6000
            : 5229;
        expect(s.count, expected);
        expect(jsonDecode((await db.pref(s.key))!)['count'], expected);
        expect(
          l.stepKcal,
          deduction == '229'
              ? 0
              : deduction == '换截图'
              ? 24
              : 5,
        );
      }
    });
  }
}
