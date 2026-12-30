import 'dart:async' show Completer;
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:pure_deficit/ai.dart';
import 'package:pure_deficit/ai_draft.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/main.dart';
import 'package:pure_deficit/theme.dart';
import 'package:pure_deficit/steps.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  late LocalDb store;
  late Ledger ledger;
  late DateTime now;
  late List<RowData> requests;
  Completer<String>? nextReply;
  late Directory temp;
  Future<void> settled() async {
    for (var i = 0; ledger.adviceBusy && i < 300; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ledger.adviceBusy, isFalse);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('belight-advice');
    await databaseFactory.setDatabasesPath(temp.path);
    store = await LocalDb.open();
    now = DateTime(2026, 12, 2, 12, 30);
    requests = [];
    nextReply = null;
    ledger = Ledger(
      store,
      now: () => now,
      requestAdvice: (_, snapshot) async {
        requests.add(snapshot);
        final reply = nextReply;
        nextReply = null;
        if (reply != null) return reply.future;
        return '建议 ${requests.length}';
      },
    );
    await store.db.insert('profiles', {
      'id': 1,
      'name': '测试',
      'sex': '女',
      'age': 30,
      'height': 165.0,
      'start': 70.0,
      'target': 60.0,
      'activity': 1.2,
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

  Future<void> correct(int? count) async {
    expect(
      await ledger.steps.correct(count, ledger.steps.binding, now),
      isTrue,
    );
  }

  test('活动状态只取已记运动和去重步数，阈值包含边界', () {
    for (final (count, kcal, name, expected) in [
      (0, 0, '走路', Style.calm),
      (4999, 0, '走路', Style.calm),
      (5000, 0, '走路', Style.light),
      (9999, 0, '走路', Style.light),
      (10000, 0, '走路', Style.fire),
      (4000, 120, '步行', Style.calm),
      (4000, 120, '未知', Style.calm),
      (4000, 30, '骑行', Style.light),
      (5000, 150, '游泳', Style.fire),
      (0, 149, '力量', Style.calm),
      (0, 150, '力量', Style.light),
      (0, 299, '力量', Style.light),
      (0, 300, '力量', Style.fire),
    ]) {
      expect(
        activityStyle(count == 0 ? null : count, [
          {'name': name, 'kcal': kcal},
        ]),
        expected,
      );
    }
  });

  test('同热量改运动类型、删除、步数更正和撤销不会额外改变预算', () async {
    final budget = ledger.todayBudget;
    await correct(4000);
    await ledger.add(
      [
        {'name': '骑行', 'kcal': 30},
      ],
      '运动',
      '',
      false,
    );
    await settled();
    expect(ledger.style, Style.light);
    expect(ledger.todayBudget, budget + 30 + ledger.stepKcal);
    await ledger.edit(ledger.forMeal('运动').single, {'name': '跑步', 'kcal': 30});
    await settled();
    expect(ledger.style, Style.calm);
    expect(ledger.visibleAdvice, isEmpty);
    await ledger.checkDate();
    expect(requests.last['今日风格'], Style.calm.label);
    await ledger.edit(ledger.forMeal('运动').single, {'name': '跑步', 'kcal': 300});
    await settled();
    expect(ledger.style, Style.fire);
    expect(ledger.todayBudget, budget + 300);
    await ledger.remove(ledger.forMeal('运动').single);
    await settled();
    expect(ledger.style, Style.calm);
    await correct(10000);
    expect(ledger.style, Style.fire);
    await correct(5000);
    expect(ledger.style, Style.light);
    await correct(null);
    expect(ledger.style, Style.calm);
    expect(ledger.todayBudget, budget);
  });

  test('04:00 跨日、重新启动和新角色按当前活动重算，忽略旧选择', () async {
    SharedPreferences.setMockInitialValues({'last_selected_style': 'fire'});
    await store.db.update('days', {'style': 'fire'});
    await ledger.reload();
    expect(ledger.style, Style.calm);
    await correct(10000);
    expect(ledger.style, Style.fire);
    now = DateTime(2026, 12, 3, 3, 59);
    await ledger.checkDate();
    expect(ledger.date, '2026-12-02');
    expect(ledger.style, Style.fire);
    now = now.add(const Duration(minutes: 1));
    await ledger.checkDate();
    await settled();
    expect(ledger.style, Style.calm);
    await correct(12000);
    expect(ledger.date, '2026-12-03');
    ledger.dispose();
    ledger = Ledger(
      store,
      now: () => now,
      requestAdvice: (_, __) async => '建议',
    );
    await ledger.reload();
    expect(ledger.style, Style.fire);
    final profile = Map<String, Object?>.from(ledger.profile!.row)
      ..remove('id');
    await ledger.saveProfile({...profile, 'name': '第二角色'}, 70);
    await settled();
    expect(ledger.style, Style.calm);
    await ledger.select(1);
    expect(ledger.style, Style.fire);
    await settled();
  });

  test('快捷、历史复用、运动、编辑和删除分别按最终账本刷新；仅改名不请求', () async {
    await ledger.quickAdd({1: 1}, '早餐');
    await settled();
    final initial = ledger.eaten;
    expect(requests.length, 1);
    await ledger.reuseMealLog(
      source: MealLog(
        profileId: 1,
        mealType: '午餐',
        lastLogicalDate: '2026-12-01',
        comment: '',
        warning: false,
        items: [
          {'name': '面', 'kcal': 410},
        ],
      ),
      targetMealType: '午餐',
    );
    await settled();
    expect(requests.length, 2);
    expect(requests.last['今日累计已摄入（千卡）'], initial + 410);
    await ledger.add(
      [
        {'name': '散步', 'kcal': 100},
      ],
      '运动',
      '',
      false,
    );
    await settled();
    expect(requests.length, 3);
    final activity = ledger.forMeal('运动').single;
    await ledger.edit(activity, {...activity, 'kcal': 130});
    await settled();
    expect(requests.length, 4);
    expect(requests.last['今日已记录运动消耗（千卡）'], 130);
    await ledger.edit(activity, {...activity, 'name': '快走', 'kcal': 130});
    await settled();
    expect(requests.length, 4);
    await ledger.remove(activity);
    await settled();
    expect(requests.length, 5);
    expect(requests.last['今日剩余可摄入（千卡）'], ledger.remaining);
    await ledger.add(
      [
        {'name': '水', 'kcal': 0},
      ],
      '运动',
      '',
      false,
    );
    await settled();
    expect(requests.length, 6, reason: '仅条目数变化');
    expect(requests.every((s) => s['今日风格'] == Style.calm.label), isTrue);
    final backup = await store.exportJson();
    await store.importJson(backup);
    await ledger.reload();
    await ledger.checkDate();
    expect(ledger.visibleAdvice, '建议 6');
    expect(requests.length, 6);
  });

  test('同一时段恢复零次、跨时段一次、04:00 新逻辑日一次', () async {
    await ledger.checkDate();
    void resume() {
      ledger.didChangeAppLifecycleState(AppLifecycleState.paused);
      ledger.didChangeAppLifecycleState(AppLifecycleState.resumed);
    }

    now = DateTime(2026, 12, 2, 14);
    resume();
    await settled();
    expect(requests.length, 1);
    now = DateTime(2026, 12, 2, 16, 50);
    resume();
    resume();
    await settled();
    expect(requests.length, 2);
    expect(requests.last['当前时间'], now.toIso8601String());
    now = DateTime(2026, 12, 3, 3, 59);
    await ledger.checkDate();
    expect(ledger.date, '2026-12-02');
    now = DateTime(2026, 12, 3, 4);
    await ledger.checkDate();
    expect(ledger.date, '2026-12-03');
    expect(requests.length, 4);
  });

  test('步数切档和停留均不触发请求，正常刷新按档命中缓存', () async {
    await ledger.checkDate();
    await correct(5000);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await correct(10000);
    expect(ledger.visibleAdvice, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 1700));
    expect(requests.length, 1);
    await ledger.checkDate();
    expect(requests.map((s) => s['今日风格']), [
      Style.calm.label,
      Style.fire.label,
    ]);
    await correct(0);
    expect(ledger.visibleAdvice, '建议 1');
    await ledger.add(
      [
        {'name': '面', 'kcal': 100},
      ],
      '午餐',
      '',
      false,
    );
    await settled();
    expect(requests.length, 3);
    await correct(10000);
    expect(ledger.visibleAdvice, isEmpty);
    expect(requests.length, 3);
    await ledger.checkDate();
    expect(requests.length, 4);
    expect(requests.last['今日风格'], Style.fire.label);
  });

  test('AI 草稿原样确认零次；编辑、恢复、跨时段、缺少建议或旧草稿各一次', () async {
    const estimate = Estimate(
      [
        {'name': '面', 'kcal': 100},
      ],
      '午餐',
      '',
      false,
      '',
      '',
      '下一餐',
    );
    Future<void> book({
      List<RowData>? items,
      String meal = '午餐',
      bool restore = false,
      String advice = '下一餐',
      bool legacy = false,
      bool later = false,
    }) async {
      now = now.add(const Duration(seconds: 1));
      var draft = PendingAiDraft(
        owner: 1,
        createdAt: now,
        mode: 'log',
        noteText: '面',
        selectedMealType: meal,
        adviceContext: legacy ? null : ledger.draftAdviceContext,
        result: Estimate(
          estimate.items,
          estimate.category,
          '',
          false,
          '',
          '',
          advice,
        ),
        items: items ?? estimate.items,
      );
      if (restore) draft = PendingAiDraft.decode(jsonEncode(draft.toJson()));
      if (later) now = now.add(const Duration(hours: 5));
      await ledger.confirmDraft(draft);
      await settled();
      await ledger.confirmDraft(draft);
      await settled();
    }

    await book(restore: true);
    expect(ledger.visibleAdvice, '下一餐');
    expect(requests, isEmpty);
    await book(
      items: [
        {'name': '面', 'kcal': 150},
      ],
      restore: true,
    );
    await book(meal: '晚餐');
    await book(
      items: [
        ...estimate.items,
        {'name': '蛋', 'kcal': 80},
      ],
    );
    await book(advice: ' ');
    await book(later: true);
    await book(legacy: true);
    expect(requests.length, 6);
    expect(ledger.entries.length, 8);
    expect(requests.last['今日剩余可摄入（千卡）'], ledger.remaining);
  });

  test('慢请求不会覆盖新账本；已切走风格的结果只填入对应风格缓存', () async {
    final old = nextReply = Completer<String>();
    final pending = ledger.checkDate();
    await ledger.add(
      [
        {'name': '面', 'kcal': 100},
      ],
      '午餐',
      '',
      false,
    );
    await settled();
    expect(ledger.visibleAdvice, '建议 2');
    old.complete('旧账本建议');
    await pending;
    expect(ledger.visibleAdvice, '建议 2');

    final slowStyle = nextReply = Completer<String>();
    final manual = ledger.refreshAdviceManually();
    await correct(10000);
    expect(ledger.visibleAdvice, isEmpty);
    await ledger.checkDate();
    expect(ledger.visibleAdvice, '建议 4');
    slowStyle.complete('日常专属建议');
    await manual;
    expect(ledger.visibleAdvice, '建议 4');
    await correct(0);
    expect(ledger.visibleAdvice, '日常专属建议');
    expect(requests.length, 4);
  });

  testWidgets('进出设置和历史页，即使缓存无效也不会产生请求', (tester) async {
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
    for (final route in ['设置', '历史日历']) {
      await tester.tap(find.byTooltip(route));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    expect(requests, isEmpty);
  });
}
