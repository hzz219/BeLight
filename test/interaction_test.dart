import 'package:flutter/material.dart';
import 'package:pure_deficit/ai_draft.dart';
import 'package:pure_deficit/ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/entry_sheet.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/dashboard.dart';
import 'package:pure_deficit/motion.dart';
import 'package:pure_deficit/theme.dart';

class _UnusedDatabase extends Fake implements Database {}

class _TestLedger extends Ledger {
  _TestLedger() : super(LocalDb(_UnusedDatabase())) {
    profile = Plan({
      'id': 1,
      'name': '测试',
      'sex': '男',
      'height': 175,
      'age': 30,
      'start': 75,
      'target': 65,
      'began': '2026-11-01',
      'days': 90,
      'activity': 1.2,
    });
    date = '2026-11-22';
    kg = 71.8;
  }
  void clearSteps() {
    steps.count = null;
    notifyListeners();
  }

  int saves = 0;
  @override
  Future<void> rememberBoard(int page) async => boardPage = page;

  @override
  Future<void> add(
    List<RowData> items,
    String category,
    String comment,
    bool warning, {
    MealConflict? conflict,
  }) async {
    saves++;
    entries = [
      for (final item in items)
        {
          ...item,
          'category': category,
          'warning': warning ? 1 : 0,
          'comment': comment,
        },
    ];
    notifyListeners();
  }
}

void main() {
  testWidgets('手动咨询先预估，转为记录并确认后才写账', (tester) async {
    final l = _TestLedger();
    await tester.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => openComposer(c, consult: true),
                  child: const Text('咨询'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('咨询'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('手动估算'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), '小米粥');
    await tester.enterText(fields.at(1), '120');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('合计 120 kcal'), findsOneWidget);
    expect(l.saves, 0);
    await tester.tap(find.text('还是决定吃 / 做了 → 转为记录'));
    await tester.pumpAndSettle();
    expect(l.saves, 0);
    await tester.tap(find.text('早餐'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认入账'));
    await tester.pumpAndSettle();
    expect(l.saves, 1);
    expect(l.eaten, 120);
    expect(l.burned, 0);
    expect(l.remaining, l.budget - 120);
  });
  testWidgets('首页草稿显示最新合计，继续和清除均不请求 AI', (t) async {
    final l = _TestLedger();
    final prefs = <String, String>{};
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(DraftStorage.channel, (call) async {
      if (call.method == 'write') {
        final key = call.arguments['key'] as String;
        final value = call.arguments['value'] as String?;
        if (value == null) {
          prefs.remove(key);
        } else {
          prefs[key] = value;
        }
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(DraftStorage.channel, null),
    );
    final draft = PendingAiDraft(
      owner: 1,
      createdAt: DateTime.now(),
      mode: 'log',
      noteText: '半份',
      selectedMealType: '午餐',
      items: [
        {'name': '牛肉面', 'kcal': 321},
      ],
      result: const Estimate([], '午餐', '清淡', false, '推荐', '', '下一餐补充蔬菜'),
    );
    await l.keepDraft(draft);
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          builder: (c, w) => MediaQuery(
            data: MediaQuery.of(c).copyWith(disableAnimations: true),
            child: w!,
          ),
          home: Dashboard(
            settings: () {},
            history: () {},
            weight: () {},
            refresh: () {},
            details: (_) {},
            openEntry:
                ({
                  bool consult = false,
                  bool photo = false,
                  String? category,
                }) {},
            advice: '今日建议',
            busy: false,
          ),
        ),
      ),
    );
    expect(find.text('待确认草稿：午餐 · 牛肉面 · 321 kcal'), findsOneWidget);
    await t.tap(find.text('继续'));
    await t.pumpAndSettle();
    expect(find.text('半份'), findsOneWidget);
    expect(find.text('合计 321 kcal'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('清除草稿'));
    await t.pumpAndSettle();
    expect(l.pendingDraft, isNull);
    expect(prefs, isEmpty);
    expect(find.text('继续'), findsNothing);
  });
  testWidgets('320 像素窄屏固定操作栏与三套风格', (tester) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final l = _TestLedger();
    for (final mode in Style.values) {
      l.steps.count = mode.index * 5000;
      l.entries = [
        {
          'category': '早餐',
          'name': '水煮蛋、牛奶',
          'kcal': 380,
          'comment': '蛋白很足',
          'warning': 0,
        },
        {
          'category': '午餐',
          'name': '猪脚饭',
          'kcal': 650,
          'comment': '油脂略高',
          'warning': 1,
        },
      ];
      await tester.pumpWidget(
        ChangeNotifierProvider<Ledger>.value(
          value: l,
          child: MaterialApp(
            theme: mode.theme,
            home: Dashboard(
              settings: () {},
              history: () {},
              weight: () {},
              refresh: () {},
              details: (_) {},
              openEntry:
                  ({
                    bool consult = false,
                    bool photo = false,
                    String? category,
                  }) {},
              advice: '剩余热量会随当天记录更新。',
              busy: false,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text(mode.label), findsOneWidget);
      expect(find.text('今日活动'), findsOneWidget);
      expect(find.textContaining(RegExp('舒缓控卡|缺口稳健|高燃充能')), findsNothing);
      expect(
        tester.getCenter(find.text('剩余可吃')).dx,
        lessThan(tester.getCenter(find.text('kcal').first).dx),
      );
      expect(find.text('拍照').hitTestable(), findsNWidgets(2));
      expect(l.remaining, l.budget + l.stepKcal - 1030);
    }
    l.clearSteps();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    final board = find.byType(PageView).first;
    final firstHeight = tester.getSize(board).height;
    final zero = find.descendant(of: board, matching: find.text('0'));
    final end = find.text('1144 kcal');
    final total = find.text('今日总消耗  2000 kcal');
    final deficit = find.text('目标缺口  856 kcal');
    final bar = tester.getRect(find.byType(AnimatedCalorieBar));
    final scaleStart = tester.getRect(zero);
    final scaleEnd = tester.getRect(end);
    final leftDetail = tester.getRect(total);
    final rightDetail = tester.getRect(deficit);
    expect(scaleStart.top, closeTo(bar.bottom, 0.01));
    expect(leftDetail.left, closeTo(scaleStart.left, 0.01));
    expect(rightDetail.right, closeTo(scaleEnd.right, 0.01));
    expect(leftDetail.top, closeTo(rightDetail.top, 0.01));
    expect(leftDetail.top - scaleStart.bottom, inInclusiveRange(4, 6));
    expect(leftDetail.right, lessThan(rightDetail.left));
    final scaleStyle = tester.widget<Text>(zero).style!;
    expect(
      scaleStyle.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
    for (final text in [end, total, deficit]) {
      expect(tester.widget<Text>(text).style, scaleStyle);
    }
    await tester.tap(total);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('基准消耗 2000 + 运动消耗 0 = 2000 kcal'), findsOneWidget);
    await tester.tap(deficit);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('当前周期 90 天，日均目标缺口为 856 kcal。'), findsOneWidget);

    await l.add(
      [
        {'name': '散步', 'kcal': 250},
      ],
      '运动',
      '',
      false,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('1394 kcal'), findsOneWidget);
    expect(find.text('今日总消耗  2250 kcal'), findsOneWidget);
    await tester.drag(board, const Offset(-280, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(l.boardPage, 1);
    expect(find.text('当前体重').hitTestable(), findsOneWidget);
    expect(tester.getSize(board).height, lessThanOrEqualTo(firstHeight));
    expect(
      tester.getBottomLeft(find.text('第 1 天')).dy,
      lessThanOrEqualTo(tester.getBottomLeft(board).dy),
    );
    await tester.drag(board, const Offset(280, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(l.boardPage, 0);
    expect(tester.getSize(board).height, closeTo(firstHeight, 2));
    expect(tester.takeException(), isNull);
  });
}
