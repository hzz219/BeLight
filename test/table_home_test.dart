import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/dashboard.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/theme.dart';
import 'package:sqflite/sqflite.dart';

class _UnusedDb extends Fake implements Database {}

class _Home extends Ledger {
  _Home() : super(LocalDb(_UnusedDb()), now: () => DateTime(2026, 12, 29, 18)) {
    profile = const Plan({
      'id': 1,
      'name': '示例角色',
      'sex': '女',
      'height': 170,
      'age': 30,
      'start': 70,
      'target': 60,
      'began': '2026-11-01',
      'days': 170,
      'activity': 1.35,
    });
    kg = 69;
    entries = [
      {'category': '早餐', 'name': '豆浆与鸡蛋', 'kcal': 500},
      {'category': '运动', 'name': '慢跑', 'kcal': 100, 'duration_minutes': 15},
    ];
  }
  @override
  Future<void> rememberBoard(int page) async {
    boardPage = page;
  }

  TableMeal? data;
  TableBasis? basis;
  @override
  List<TableMeal> get tableMeals => [if (data != null) data!];
  @override
  TableMeal? tableFor(String meal) => data?.meal == meal ? data : null;
  @override
  int get estimatedKcal => data?.kcal ?? 0;
  @override
  int get previewRemaining => remainingKcal - estimatedKcal;
  @override
  Future<List<TableBasis>> tableBases(String meal) async => const [
    TableBasis(id: 'day:2026-12-25', label: '米饭配鱼和青菜', kcal: 523),
    TableBasis(id: 'example', label: '面包鸡蛋', generic: true, kcal: 381),
  ];
  @override
  Future<void> setTableBasis(String meal, TableBasis? value) async {
    basis = value;
    show(kcal: value?.kcal);
  }

  @override
  Future<void> undoTable(TableMeal meal) async {
    data = null;
    notifyListeners();
  }

  @override
  Future<void> adjustTable(TableMeal meal, TableAmount amount) async {
    show(
      kcal: switch (amount) {
        TableAmount.less => 407,
        TableAmount.usual => 543,
        TableAmount.more => 679,
        TableAmount.recordOnly => null,
      },
      amount: amount,
    );
  }

  void show({
    int? kcal,
    String status = 'ready',
    TableAmount amount = TableAmount.usual,
    bool covered = false,
  }) {
    data = TableMeal(
      owner: profile!.id,
      day: date,
      meal: '晚餐',
      token: 't',
      status: status,
      hasPhoto: true,
      advice: '先尝鱼和青菜，主食照常盛。',
      dishes: const ['鱼', '青菜'],
      kcal: kcal,
      low: kcal == null ? null : kcal - 102,
      high: kcal == null ? null : kcal + 125,
      basisId: amount == TableAmount.recordOnly
          ? data!.basisId
          : kcal == null
          ? ''
          : basis?.id ?? 'day:2026-12-25',
      source: amount == TableAmount.recordOnly
          ? data!.source
          : kcal == null
          ? ''
          : '自选整餐 · 米饭配鱼和青菜',
      amount: amount,
      covered: covered,
    );
    notifyListeners();
  }

  void nextDay() {
    date = '2026-12-30';
    data = null;
    notifyListeners();
  }
}

Future<void> _mount(
  WidgetTester t,
  _Home ledger,
  Widget home, {
  double width = 320,
  double scale = 1,
}) async {
  t.view.physicalSize = Size(width, 610);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    ChangeNotifierProvider<Ledger>.value(
      value: ledger,
      child: MaterialApp(
        theme: Style.light.theme,
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(
            disableAnimations: true,
            textScaler: TextScaler.linear(scale),
          ),
          child: child!,
        ),
        home: home,
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String text) async {
  final button = find.text(text).last;
  await t.ensureVisible(button);
  await t.pumpAndSettle();
  await t.tap(button);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  for (final (width, scale) in [
    (320.0, 1.0),
    (390.0, 1.0),
    (320.0, 1.25),
    (320.0, 2.0),
  ]) {
    testWidgets('首页 $width dp × $scale，暂估、个人餐与额外加餐分流', (t) async {
      final l = _Home();
      final routes = <String>[];
      await _mount(
        t,
        l,
        Dashboard(
          settings: () {},
          history: () => routes.add('历史'),
          weight: () => routes.add('体重'),
          refresh: () {},
          details: routes.add,
          openEntry:
              ({bool consult = false, bool photo = false, String? category}) =>
                  routes.add(category ?? '$consult/$photo'),
          advice: '今日建议',
          busy: false,
        ),
        width: width,
        scale: scale,
      );
      expect(find.text('缺口稳健'), findsNothing);
      expect(find.text('今日活动'), findsOneWidget);
      expect(find.text('拍整桌'), findsNothing);
      expect(t.takeException(), isNull);
      l.show(kcal: 543);
      await t.pumpAndSettle();
      expect(find.textContaining('米饭配鱼和青菜'), findsNothing);
      final info = find.byTooltip('预算与暂估明细');
      if (info.hitTestable().evaluate().isEmpty) {
        await t.dragFrom(const Offset(16, 410), const Offset(0, -250));
        await t.pumpAndSettle();
      }
      await t.tap(info);
      await t.pumpAndSettle();
      expect(find.textContaining('米饭配鱼和青菜'), findsOneWidget);
      await _tap(t, '关闭');
      expect(find.text('拍整桌'), findsNothing);
      expect(find.text('体重趋势'), findsNothing);
      expect(find.textContaining('记体重'), findsNothing);
      final board = find.byType(PageView).first;
      await t.ensureVisible(board);
      await t.pumpAndSettle();
      await t.drag(board, const Offset(-300, 0));
      await t.pumpAndSettle();
      await _tap(t, '当前体重');
      await t.ensureVisible(find.byTooltip('历史日历'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('历史日历'));
      await t.pumpAndSettle();
      expect(routes, ['体重', '历史']);
      for (final button in [find.text('拍照').first, find.text('文字').last]) {
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        await t.tap(button);
        await t.pumpAndSettle();
      }
      expect(routes.sublist(2), ['true/true', 'false/false']);
      l.show(covered: true);
      await t.pumpAndSettle();
      l.nextDay();
      await t.pumpAndSettle();
      expect(find.text('拍整桌'), findsNothing);
    });
  }
}
