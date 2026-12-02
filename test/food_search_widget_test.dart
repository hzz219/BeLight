import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/food_library.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/quick_food_sheet.dart';
import 'package:sqflite/sqflite.dart';

class _FoodDb extends Fake implements Database {
  @override
  Future<List<RowData>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    expect(table, 'food_library');
    return [
      for (final (i, name) in ['米饭', '水煮蛋', '香蕉', '豆浆'].indexed)
        {
          'id': i + 1,
          'name': name,
          'category': foodGroups[i],
          'kcal_per_unit': 80,
          'unit_label': '份',
          'default_step': 1,
          'use_count': 0,
        },
    ];
  }
}

class _SearchLedger extends Ledger {
  _SearchLedger() : super(LocalDb(_FoodDb())) {
    profile = const Plan({'id': 1});
    date = '2026-12-02';
  }

  @override
  Future<MealLog?> getLatestSameMeal({
    required int profileId,
    required String mealType,
    required String currentLogicalDate,
  }) async => null;

  @override
  Future<List<MealLog>> getRecentReusableMeals({
    required int profileId,
    String? mealType,
    int days = 30,
  }) async => [
    for (final names in [
      ['番茄鸡蛋饭'],
      ['吐司', '水煮蛋 · 1个'],
      ['香蕉'],
    ])
      MealLog(
        profileId: profileId,
        mealType: '午餐',
        lastLogicalDate: '2026-12-01',
        comment: '',
        warning: false,
        items: [
          for (final name in names) {'name': name, 'kcal': 80},
        ],
      ),
  ];
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.pumpWidget(
    ChangeNotifierProvider<Ledger>(
      create: (_) => _SearchLedger(),
      child: MaterialApp(
        home: Scaffold(
          body: QuickFoodSheet(
            initialMeal: '午餐',
            ai: const SizedBox.shrink(),
            editMeal: (_, _) async => false,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('任意分类均能搜出水煮蛋，清空恢复原选中分类', (tester) async {
    await _openSheet(tester);
    final field = find.byType(TextField);
    for (final group in ['常用', ...foodGroups]) {
      final chip = find.widgetWithText(ChoiceChip, group);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      await tester.enterText(field, '鸡蛋');
      await tester.pumpAndSettle();
      expect(find.text('水煮蛋'), findsOneWidget, reason: group);
      expect(find.text('米饭'), findsNothing);
      await tester.enterText(field, '   ');
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
      expect(
        find.text('水煮蛋'),
        group == '常用' || group == '蛋奶肉' ? findsOneWidget : findsNothing,
      );
      expect(
        find.text('米饭'),
        group == '常用' || group == '主食' ? findsOneWidget : findsNothing,
      );
    }
  });

  testWidgets('历史同款按单项别名排序，支持跨餐内食物的多关键词', (tester) async {
    await _openSheet(tester);
    await tester.tap(find.text('历史同款'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final eggMeal = find.text('吐司、水煮蛋 · 1个');
    final riceMeal = find.text('番茄鸡蛋饭');
    await tester.enterText(field, '鸡蛋');
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(eggMeal).dy,
      lessThan(tester.getTopLeft(riceMeal).dy),
    );
    expect(find.text('香蕉'), findsNothing);
    await tester.enterText(field, '面包 鸡蛋');
    await tester.pumpAndSettle();
    expect(eggMeal, findsOneWidget);
    expect(riceMeal, findsNothing);
    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(riceMeal).dy,
      lessThan(tester.getTopLeft(eggMeal).dy),
    );
    expect(find.text('香蕉'), findsOneWidget);
  });
}
