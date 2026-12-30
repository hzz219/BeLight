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
import 'package:pure_deficit/step_notifications.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/main.dart';
import 'package:pure_deficit/steps.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  const channel = MethodChannel('pure_deficit/step_notifications');
  const huawei = StepNotifications('com.huawei.health', '华为运动健康');
  const vivo = StepNotifications('com.vivo.health', 'vivo 健康');
  const apps = {
    'com.huawei.health': '华为运动健康',
    'com.vivo.health': 'vivo 健康',
    'com.hihonor.health': '荣耀运动健康',
    'com.sec.android.app.shealth': '三星健康',
    'com.tencent.mm': '微信',
    'qa.other': '未支持',
  };
  late Directory dir;
  late LocalDb db;
  late Ledger l;
  late StepSync s;
  late DateTime now;
  late RowData reply;
  late List<MethodCall> calls;
  Completer<RowData>? pending;
  List<MethodCall> getReads() =>
      calls.where((c) => c.method == 'read').toList();
  RowData total(int n, {StepNotifications app = huawei, DateTime? at}) => {
    'status': 'ok',
    'package': app.package,
    'count': n,
    'time': (at ?? now).millisecondsSinceEpoch,
  };
  Future<void> choose([StepNotifications app = huawei]) =>
      s.select(StepSource.notification, app: app);
  void lifecycle(AppLifecycleState state) =>
      l.didChangeAppLifecycleState(state);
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
    dir = await Directory.systemTemp.createTemp('notify-');
    await databaseFactory.setDatabasesPath(dir.path);
    db = await LocalDb.open();

    now = DateTime(2026, 12, 2, 12, 30);
    calls = [];
    pending = null;
    reply = total(5229);
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      switch (c.method) {
        case 'apps':
          return apps;
        case 'openSettings':
          return true;
        case 'status':
          return {
            'status': ['denied', 'missing'].contains(reply['status'])
                ? reply['status']
                : 'ok',
          };
        case 'read':
          return pending == null ? reply : await pending!.future;
        case 'cancel':
          return null;
        default:
          throw StateError(c.method);
      }
    });
    await profile(1);
    l = Ledger(
      db,
      now: () => now,
      readSteps: (_, _, _, _) async => {'status': 'empty'},
      requestAdvice: (_, _) async => '本地',
    );
    s = l.steps;
    await l.reload();
  });
  tearDown(() async {
    for (var i = 0; i < 100 && l.adviceRequestInFlight; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    l.dispose();
    for (final c in [channel]) {
      messenger.setMockMethodCallHandler(c, null);
    }
    await db.db.close();
    await dir.delete(recursive: true);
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

  Future<void> tapText(WidgetTester t, String text) async {
    final button = find.text(text);
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
  }

  Future<void> settings(WidgetTester t) async {
    await home(t);
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
  }

  testWidgets('系统已授权仍需选择和二次确认，拒绝微信和未知包，关闭不再读取', (t) async {
    await settings(t);
    expect(calls, isEmpty);
    for (final action in ['取消列表', '取消确认', '确定']) {
      await tapText(t, '外接设备');
      await tapText(t, '选择运动通知');
      for (final app in apps.entries) {
        expect(
          find.text(app.value),
          ['微信', '未支持'].contains(app.value) ? findsNothing : findsOneWidget,
        );
      }
      expect(getReads(), isEmpty);
      if (action == '取消列表') {
        await tapText(t, '取消');
        continue;
      }
      await tapText(t, '华为运动健康');
      expect(getReads(), isEmpty);
      await tapText(t, action == '确定' ? '确认选择' : '取消');
    }
    expect(getReads(), hasLength(1));
    expect(s.count, 5229);
    expect(find.textContaining('5,229 步'), findsOneWidget);
    await tapText(t, '按步数调整热量');
    expect(s.active, isFalse);
    expect(await db.pref('steps:1'), isNull);
    await l.checkDate(refreshAdvice: false);
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    expect(getReads(), hasLength(1));
  });
  testWidgets('拒绝后仅点击授权跳系统，回到前台更新再撤权', (t) async {
    reply = {'status': 'denied'};
    await settings(t);
    for (final text in ['外接设备', '选择运动通知', 'vivo 健康', '确认选择']) {
      await tapText(t, text);
    }
    expect(calls.map((c) => c.method), isNot(contains('openSettings')));
    expect(s.count, isNull);
    expect(s.active, isFalse);
    await tapText(t, '前往设置');
    expect(calls.last.method, 'openSettings');
    lifecycle(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    reply = total(5229, app: vivo);
    lifecycle(AppLifecycleState.resumed);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(s.count, 5229);
    reply = {'status': 'denied'};
    await tapText(t, '刷新步数');
    expect(s.count, isNull);
    expect(await db.pref(s.key), isNull);
    expect(l.stepKcal, 0);
    lifecycle(AppLifecycleState.paused);
  });
  test('同一日总数只覆盖，延迟旧读数不能覆盖新值', () async {
    final start = l.remaining;
    await choose();
    expect(getReads().single.arguments, {
      'package': huawei.package,
      'start': stepStart(now).millisecondsSinceEpoch,
      'end': now.millisecondsSinceEpoch,
    });
    expect([s.count, l.remaining], [5229, start + 5]);
    final first = now;
    now = now.add(const Duration(minutes: 5));
    reply = total(5349);
    await s.refresh();
    await s.refresh();
    expect([s.count, l.remaining], [5349, start + 8]);
    reply = total(18200, at: first);
    await s.refresh();
    expect([s.count, l.remaining], [5349, start + 8]);
  });
  test('默认、健康、手机、无效选择均不访问通知', () async {
    for (final src in [null, StepSource.health, StepSource.sensor, null]) {
      await s.select(src);
      lifecycle(AppLifecycleState.resumed);
      await settle();
      lifecycle(AppLifecycleState.paused);
    }
    lifecycle(AppLifecycleState.resumed);
    await choose(const StepNotifications('com.tencent.mm', '微信'));
    await s.select(StepSource.notification);
    expect(calls, isEmpty);
  });
  test('首次返回当日已过近十八小时的通知不能作新读数', () async {
    now = DateTime(2026, 12, 2, 22);
    reply = total(16000, at: DateTime(2026, 12, 2, 4, 1));
    await choose();
    expect(s.count, isNull);
  });
  test('手动覆盖时取消仍在进行的通知读取', () async {
    await choose();
    final p = pending = Completer<RowData>();
    final task = s.refresh();
    await Future<void>.delayed(Duration.zero);
    final index = calls.length;
    await edit(7000);
    p.complete(total(16000));
    await task;
    expect(s.count, 7000);
    expect(calls.skip(index).map((c) => c.method), contains('cancel'));
  });

  test('不接受错误应用、过期、跨日、未来、缺失或错误类型的通知', () async {
    reply = {'status': 'empty'};
    await choose();
    for (final bad in <RowData>[
      total(16000, app: vivo),
      {...total(16000), 'package': 'com.tencent.mm'},
      {...total(16000), 'package': 'unknown'},
      {...total(16000), 'count': '16000'},
      {...total(16000), 'time': null},
      total(0),
      total(-5),
      total(200001),
      total(16000, at: stepStart(now).subtract(const Duration(seconds: 1))),
      total(16000, at: now.add(const Duration(seconds: 1))),
      for (final code in [
        'empty',
        'missing',
        'failed',
        'unavailable',
        'denied',
        'stale',
      ])
        {...total(16000), 'status': code},
    ]) {
      reply = bad;
      await s.refresh();
      expect(s.count, isNull, reason: '$bad');
      expect(l.stepKcal, 0);
      expect(await db.pref(s.key), isNull);
    }
  });

  test('退至后台取消在途，后台不读，回前台读取当前应用一次', () async {
    await choose();
    final p = pending = Completer<RowData>();
    final task = s.refresh();
    await Future<void>.delayed(Duration.zero);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.paused);
    expect(calls.last.method, 'cancel');
    pending = null;
    p.complete(total(16000));
    await task;
    final n = getReads().length;
    await s.refresh();
    await l.checkDate(refreshAdvice: false);
    expect(getReads().length, n);
    expect(s.count, 5229);
    now = now.add(const Duration(minutes: 1));
    reply = total(5349);
    lifecycle(AppLifecycleState.resumed);
    await settle();
    expect(getReads().length, n + 1);
    expect(s.count, 5349);
  });

  for (final action in ['切人', '同ID恢复', '关闭', '切手机', '切vivo']) {
    test('$action 取消旧应用读数且不串权限和数据', () async {
      await profile(2);
      await choose();
      final backup = await db.exportJson();
      final p = pending = Completer<RowData>();
      final task = s.refresh();
      await Future<void>.delayed(Duration.zero);
      pending = null;
      final n = getReads().length;
      switch (action) {
        case '切人':
          await l.select(2);
          break;
        case '同ID恢复':
          await s.stopContinuous();
          await db.importJson(backup);
          s.reset();
          await l.reload();
          break;
        case '关闭':
          await s.select(null);
          break;
        case '切手机':
          await s.select(StepSource.sensor);
          break;
        case '切vivo':
          reply = total(5349, app: vivo);
          await choose(vivo);
          break;
      }
      p.complete(total(19000));
      await task;
      expect(calls.map((c) => c.method), contains('cancel'));
      await l.checkDate(refreshAdvice: false);
      await settle();
      if (action == '切vivo') {
        expect(s.count, 5349);
        expect(
          getReads().skip(n).map((c) => c.arguments['package']),
          everyElement(vivo.package),
        );
      } else {
        expect(s.notifications, isNull);
        expect(s.count, isNull);
        expect(await db.pref(s.key), isNull);
        expect(getReads().length, n);
      }
    });
  }

  test('午夜拒绝晚到结果，凌晨只查状态，04点之后拒绝旧通知再收新总数', () async {
    now = DateTime(2026, 12, 2, 23, 59);
    reply = total(5229);
    await choose();
    final yesterday = s.key;
    final p = pending = Completer<RowData>();
    final task = s.refresh();
    await Future<void>.delayed(Duration.zero);
    final last = total(11000);
    now = DateTime(2026, 12, 3, 0, 1);
    pending = null;
    p.complete(last);
    await task;
    expect(s.count, 5229);
    reply = total(40);
    await s.refresh();
    expect(calls.last.method, 'status');
    expect(s.count, 5229);
    now = DateTime(2026, 12, 3, 4);
    await l.checkDate(refreshAdvice: false);
    await settle();
    expect(s.count, isNull);
    expect(jsonDecode((await db.pref(yesterday))!)['count'], 5229);
    now = now.add(const Duration(minutes: 5));
    reply = total(120);
    await s.refresh();
    expect(s.count, 120);
    expect(l.stepKcal, 0);
  });

  test('手填期间撤权只删通知，撤销时空读不复活旧值', () async {
    await choose();
    final reads = getReads().length;
    await edit(7000);
    reply = {'status': 'denied'};
    await s.refresh();
    expect(s.count, 7000);
    expect(getReads().length, reads);
    expect(await db.pref(s.key), isNot(contains(huawei.package)));
    reply = {'status': 'empty'};
    await edit(null);
    expect(s.count, isNull);
  });

  test('手填后仅状态查询，撤销恢复当前通知', () async {
    await choose();
    final n = getReads().length;
    await edit(8000);
    now = now.add(const Duration(minutes: 2));
    reply = total(5349);
    await s.refresh();
    expect(getReads().length, n);
    expect(s.count, 8000);
    await edit(null);
    expect(s.count, 5349);
    expect(l.stepKcal, 8);
  });

  test('备份及顾问真实序列化不含包名、通知原文、步数及修正', () async {
    final before = l.snapshot();
    reply = {...total(15349), 'text': 'qa-sensitive-notification'};
    await choose();
    expect(l.stepKcal, greaterThan(0));
    expect(l.snapshot(), {...before, '今日风格': '高度活跃'});
    expect(await db.pref(s.key), isNot(contains('qa-sensitive-notification')));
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
    for (final body in [backup, payload]) {
      for (final secret in [
        'qa-sensitive-notification',
        huawei.name,
        huawei.package,
        '15349',
        'walk:',
        'steps:',
        'notification|',
      ]) {
        expect(body, isNot(contains(secret)));
      }
    }
    final injected = jsonDecode(backup) as Map;
    (injected['prefs'] as List).add({
      'key': 'steps:1',
      'value': huawei.preference,
    });
    await expectLater(
      db.importJson(jsonEncode(injected)),
      throwsFormatException,
    );
  });

  test('应用初始化时已在后台，恢复前不调通知读取', () async {
    const drafts = MethodChannel('pure_deficit/ai_drafts');
    messenger.setMockMethodCallHandler(
      drafts,
      (c) async => c.method == 'directory'
          ? '${dir.path}/empty-drafts'
          : <String, String>{},
    );
    final binding = WidgetsBinding.instance;
    final original = binding.lifecycleState;
    await db.setPref('steps:1', huawei.preference);
    try {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      l.dispose();
      l = Ledger(db, now: () => now, requestAdvice: (_, _) async => '本地');
      s = l.steps;
      await l.init();
      await Future<void>.delayed(Duration.zero);
      final background = getReads().length;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle();
      expect(s.count, 5229);
      expect(background, 0);
    } finally {
      binding.handleAppLifecycleStateChanged(
        original ?? AppLifecycleState.resumed,
      );
      messenger.setMockMethodCallHandler(drafts, null);
    }
  });

  test('回前台暂失焦重试，离开前台后取消下一轮', () async {
    await choose();
    reply = {'status': 'failed'};
    final task = s.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    reply = total(5349);
    await task;
    expect(s.count, 5349);
    reply = {'status': 'busy'};
    final busy = s.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    lifecycle(AppLifecycleState.paused);
    final n = getReads().length;
    await busy;
    expect(getReads().length, n);
    expect(s.count, 5349);
  });

  testWidgets('切人后上一个人的通知应用确认弹窗失效', (t) async {
    await profile(2);
    await settings(t);
    await tapText(t, '外接设备');
    await tapText(t, '选择运动通知');
    await tapText(t, '华为运动健康');
    await l.select(2);
    await t.pumpAndSettle();
    await tapText(t, '确认选择');
    expect(l.profile!.id, 2);
    expect(await db.pref('steps:2'), isNull);
    expect(getReads(), isEmpty);
  });

  test('重新打开时只读此前明确确认的应用，损坏或未知偏好不自动开启', () async {
    for (final value in [
      'notification',
      'notification|com.tencent.mm|微信',
      'notification|com.vivo.health|',
    ]) {
      await db.setPref('steps:1', value);
      s.reset();
      await l.reload();
      expect(s.active, isFalse);
    }
    expect(getReads(), isEmpty);
    reply = total(5349, app: vivo);
    await choose(vivo);
    s.reset();
    await l.reload();
    await settle();
    expect(s.count, 5349);
    expect(getReads(), hasLength(1));
    now = now.add(const Duration(seconds: 60));
    await l.checkDate(refreshAdvice: false);
    await settle();
    expect(getReads().map((c) => c.arguments['package']), [
      vivo.package,
      vivo.package,
    ]);
  });

  test('通知已过期或空读时保留当天有效记录并标示上次时间', () async {
    await choose();
    final stamp = s.time;
    now = now.add(const Duration(minutes: 5));
    for (final code in ['empty', 'stale']) {
      reply = {...total(15000), 'status': code};
      await s.refresh();
      expect(s.count, 5229);
      expect(s.time, stamp);
      expect(s.summary(l.profile!, l.stepKcal), contains('上次记录'));
    }
  });

  test('发布时间恰好六小时有效，超出一毫秒则首次和后续均不计', () async {
    final boundary = now.subtract(const Duration(hours: 6));
    reply = total(
      18000,
      at: boundary.subtract(const Duration(milliseconds: 1)),
    );
    await choose();
    final first = s.count;
    reply = total(5229, at: boundary);
    await s.refresh();
    expect([s.count, s.time], [5229, boundary]);
    expect(s.summary(l.profile!, l.stepKcal), contains('06:30'));
    now = now.add(const Duration(minutes: 20));
    reply = total(17000, at: boundary.add(const Duration(minutes: 1)));
    await s.refresh();
    expect([first, s.count, s.time], [null, 5229, boundary]);
    expect(s.summary(l.profile!, l.stepKcal), contains('上次记录'));
  });

  testWidgets('首页只显示总数，设置显示原发布时间和冷启动过期状态', (t) async {
    final posted = now.subtract(const Duration(minutes: 17));
    reply = total(5229, at: posted);
    await choose();
    await home(t);
    expect(find.textContaining('12:13'), findsNothing);
    await tapText(t, '今日5229步');
    expect(find.textContaining('12:13'), findsOneWidget);
    now = now.add(const Duration(hours: 7));
    reply = {'status': 'stale'};
    s.reset();
    await l.reload();
    await t.pumpAndSettle();
    expect(s.count, 5229);
    expect(find.textContaining('12:13'), findsOneWidget);
    expect(find.textContaining('上次记录'), findsOneWidget);
    expect(find.textContaining('19:30'), findsNothing);
    await t.pump(const Duration(seconds: 2));
  });

  test('凌晨保留前日账本最近有效值，明确撤权立即清除', () async {
    now = DateTime(2026, 12, 2, 23, 58);
    reply = total(5349);
    await choose();
    now = DateTime(2026, 12, 3, 3, 59);
    reply = {'status': 'stale'};
    await s.refresh();
    expect(s.count, 5349);
    expect(s.summary(l.profile!, l.stepKcal), contains('23:58'));
    expect(s.status, 'night');
    reply = {'status': 'denied'};
    await s.refresh();
    expect(getReads(), hasLength(1));
    expect(s.count, isNull);
    expect(await db.pref(s.key), isNull);
  });

  test('04点边界前一毫秒拒绝，当日04点整接受，慢读取过界不覆盖', () async {
    now = DateTime(2026, 12, 2, 4, 5);
    final start = stepStart(now);
    reply = total(16000, at: start.subtract(const Duration(milliseconds: 1)));
    await choose();
    expect(s.count, isNull);
    reply = total(5229, at: start);
    await s.refresh();
    expect(s.count, 5229);
    expect(s.time, start);
    final p = pending = Completer<RowData>();
    final task = s.refresh();
    await Future<void>.delayed(Duration.zero);
    final delayed = total(16000);
    now = now.add(const Duration(days: 1));
    reply = {'status': 'empty'};
    pending = null;
    await l.checkDate(refreshAdvice: false);
    await settle();
    p.complete(delayed);
    await task;
    expect(s.count, isNull);
    expect(await db.pref(s.key), isNull);
  });

  testWidgets('无支持应用时不引导读取，管理系统授权本身不选来源', (t) async {
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      if (c.method == 'apps') return {'com.tencent.mm': '微信'};
      if (c.method == 'openSettings') return true;
      return null;
    });
    await settings(t);
    await tapText(t, '外接设备');
    await tapText(t, '选择运动通知');
    expect(find.textContaining('未发现支持'), findsOneWidget);
    expect(find.text('微信'), findsNothing);
    await tapText(t, '管理或撤销通知使用权');
    lifecycle(AppLifecycleState.paused);
    lifecycle(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(s.source, isNull);
    expect(calls.map((c) => c.method), ['apps', 'openSettings']);
    lifecycle(AppLifecycleState.paused);
  });

  testWidgets('从华为尝试切换至无数据的健康服务时保留原通知', (t) async {
    await settings(t);
    for (final text in ['外接设备', '选择运动通知', '华为运动健康', '确认选择']) {
      await tapText(t, text);
    }
    expect(s.count, 5229);
    await tapText(t, '外接设备');
    await tapText(t, 'Health Connect');
    expect(s.source, StepSource.notification);
    expect(s.count, 5229);
    expect(getReads(), hasLength(1));
    expect(await db.pref('steps:1'), huawei.preference);
  });

  test('同日切换应用后旧包回传不能恢复原快照', () async {
    await choose();
    await choose(vivo);
    expect(s.count, isNull);
    expect(await db.pref(s.key), isNull);
    reply = total(5349, app: vivo);
    await s.refresh();
    expect(s.count, 5349);
    now = now.add(const Duration(minutes: 2));
    reply = total(16000);
    await s.refresh();
    expect(s.count, 5349);
    expect(jsonDecode((await db.pref(s.key))!)['package'], vivo.package);
  });

  testWidgets('尚未授予使用权时仅查询状态，授权后才发读取请求', (t) async {
    reply = {'status': 'denied'};
    await settings(t);
    for (final text in ['外接设备', '选择运动通知', '华为运动健康', '确认选择']) {
      await tapText(t, text);
    }
    final before = calls.map((c) => c.method).toList();
    await tapText(t, '取消');
    expect(s.count, isNull);
    lifecycle(AppLifecycleState.paused);
    reply = total(5229);
    lifecycle(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    lifecycle(AppLifecycleState.paused);
    expect(s.count, isNull);
    expect(before, ['apps', 'status']);
    expect(getReads(), isEmpty);
  });

  for (final event in ['后台', '关闭', '换来源', '切人', '午夜']) {
    test('权限查询晚到且已$event 不得启动通知内容读取', () async {
      await profile(2);
      now = DateTime(2026, 12, 2, 23, 59);
      final started = Completer<void>();
      final gate = Completer<RowData>();
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        if (c.method == 'status') {
          if (!started.isCompleted) started.complete();
          return gate.future;
        }
        if (c.method == 'read') return total(5229);
        return null;
      });
      final task = choose();
      await started.future.timeout(const Duration(seconds: 2));
      switch (event) {
        case '后台':
          lifecycle(AppLifecycleState.paused);
          break;
        case '关闭':
          await s.select(null);
          break;
        case '换来源':
          await s.select(StepSource.health);
          break;
        case '切人':
          await l.select(2);
          break;
        case '午夜':
          now = DateTime(2026, 12, 3);
          break;
      }
      gate.complete({'status': 'ok'});
      await task;
      expect(getReads(), isEmpty);
      expect(s.count, isNull);
    });
  }
}
