import 'package:flutter_test/flutter_test.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/history_review.dart';
import 'package:pure_deficit/meal_history.dart';

RowData food(
  int id,
  String name,
  int kcal, {
  int owner = 1,
  String day = '2026-12-28',
  String meal = '晚餐',
  String time = '18:00',
}) => {
  'profile_id': owner,
  'logical_date': day,
  'category': meal,
  'created': '${day}T$time',
  'name': name,
  'id': id,
  'kcal': kcal,
};

RowData daily(
  List<RowData> items, {
  int age = 0,
  double? kg,
  List<TableMeal> tables = const [],
}) => {
  'date': dayKey(DateTime(2026, 12, 29 - age)),
  'kg': kg,
  'items': items,
  'tables': tables,
  'base': 2000,
  'budget': 1550,
};

void main() {
  const today = '2026-12-29';
  List<MealLog> samples(List<RowData> rows) =>
      trustedHistory(rows, owner: 1, before: today, meal: '晚餐');
  List<MealLog> reuse(List<RowData> rows) =>
      reusableHistory(rows, owner: 1, before: today, meal: '晚餐');

  test('主餐、追加饭、人工改量合并，分角色日期和餐次，区别去重与学习', () {
    final rows = <RowData>[
      food(1, '清蒸鱼', 330),
      food(2, '米饭 · 150g', 174, time: '18:10'),
      food(1, '清蒸鱼', 300),
      food(3, '别人的', 500, owner: 2),
      food(4, '红烧肉', 400, day: today),
      food(5, '米饭', 200, meal: '午餐'),
      food(6, '米饭', 174, day: '2026-12-27'),
      food(7, '清蒸鱼', 300, day: '2026-12-27'),
    ];
    expect(samples(rows).map((m) => m.totalKcal), [474, 474]);
    final result = reuse(rows).single;
    expect(result.summary, '清蒸鱼、米饭 · 150g');
    expect(result.lastLogicalDate, '2026-12-28');
    expect(result.repeatCount, 2);
    expect(
      reusableHistory(
        rows,
        owner: 1,
        before: today,
        meal: '晚餐',
        latestOnly: true,
      ).single.totalKcal,
      474,
    );
  });

  test('仅追加、未记全、暂估、重复结账均不能推荐为整餐', () {
    for (final rows in [
      [food(1, '米饭', 400)],
      [food(1, '青菜', 40)],
      [food(1, '追加鸡肉', 400)],
      [food(1, '晚餐暂估', 600)],
      [food(1, '未知', 400)],
      [food(1, '鱼肉套餐', 500), food(2, '鱼肉套餐', 500, time: '18:10')],
    ]) {
      expect(samples(rows), isEmpty);
      expect(reuse(rows), isEmpty);
    }
    final vegetarian = [food(1, '米饭', 100), food(2, '青菜', 40, time: '18:30')];
    expect(reuse(vegetarian).single.totalKcal, 140);
    expect(samples(vegetarian), isEmpty);
    expect(samples([food(1, '鸡肉', 270)]), isEmpty);
    expect(
      samples([
        food(1, '鸡肉', 270),
        food(2, '米饭', 160),
        food(3, '米饭', 80, time: '18:40'),
      ]).single.totalKcal,
      510,
    );
    expect(samples([food(1, '鸡肉套餐', 510), food(2, '鸡肉套餐', 510)]), isEmpty);
    expect(samples([food(1, '鱼肉套餐', 500)]).single.totalKcal, 500);
    expect(samples([food(1, '鱼肉套餐', 500)..['note'] = '只记一部分']), isEmpty);
  });

  test('零食、少一餐、无餐、暂估、未知、计划缺失都不比较目标，已替代不重复扣', () {
    const table = TableMeal(
      owner: 1,
      day: today,
      meal: '晚餐',
      token: 'a',
      kcal: 600,
    );
    const unknown = TableMeal(owner: 1, day: today, meal: '晚餐', token: 'b');
    const covered = TableMeal(
      owner: 1,
      day: today,
      meal: '晚餐',
      token: 'c',
      covered: true,
    );
    final snack = food(1, '坚果', 100, meal: '零食');
    final complete = [
      for (final (i, m) in mainMealSlots.indexed)
        food(i, '番茄鸡蛋饭', 410, meal: m),
    ];
    for (final row in [
      daily([]),
      daily([snack]),
      daily(complete.take(2).toList()),
      daily([], tables: [table]),
      daily([snack], tables: [table]),
      daily(complete, tables: [unknown]),
      daily(complete)..remove('base'),
      daily(complete)..['budget'] = 0,
      daily([...complete.take(2), food(7, '米饭', 160)]),
    ]) {
      expect(DayReview.from(row).canCompare, isFalse);
    }
    expect(DayReview.from(daily([], tables: [table])).intake, isNull);
    final review = DayReview.from(daily(complete, tables: [covered]));
    expect(review.canCompare, isTrue);
    expect(review.intake, 1230);
  });

  test('最近七个自然账本日，跨周稀疏不推趋势，足量才比较均值', () {
    final rows = [
      for (final age in [0, 1, 2, 7, 9, 12, 20])
        daily([], age: age, kg: age >= 7 ? 71 : 70),
    ];
    expect(WeekReview.from(rows, today).currentMean, isNull);
    rows.add(daily([], age: 6, kg: 70));
    final week = WeekReview.from(rows, today);
    expect(week.weightText, contains('低 1.0 kg'));
    expect(week.weighIns, 4);
    expect(week.logged, 0);
  });
}
