import 'dart:math' as math;

import 'package:intl/intl.dart';

typedef RowData = Map<String, Object?>;
typedef MealItem = RowData;

class MealLog {
  final int profileId, repeatCount;
  final String mealType, lastLogicalDate, comment;
  final String? imagePath;
  final bool warning;
  final List<MealItem> items;

  MealLog({
    required this.profileId,
    required this.mealType,
    required this.lastLogicalDate,
    required this.comment,
    required this.warning,
    required List<MealItem> items,
    this.imagePath,
    this.repeatCount = 1,
  }) : items = List.unmodifiable(items.map(Map<String, Object?>.unmodifiable));

  int get totalKcal => sumCalories(items);
  String get summary => items.map((item) => item['name']).join('、');

  String relativeDate(String today) =>
      switch (calendarDays(lastLogicalDate, today)) {
        1 => '昨天',
        2 => '前天',
        final days => '$days天前',
      };
}

const regularMeals = ['早餐', '午餐', '晚餐', '加餐'];
const meals = [...regularMeals, '零食'];
const categories = [...meals, '运动'];
final _dateFormat = DateFormat('yyyy-MM-dd', 'en_US');

String dayKey(DateTime date) => _dateFormat.format(date);
String logicalDate([DateTime? instant]) {
  final t = (instant ?? DateTime.now()).toLocal();
  return dayKey(DateTime(t.year, t.month, t.day - (t.hour < 4 ? 1 : 0)));
}

int calendarDays(String a, String b) => DateTime.parse(
  '${b}T00:00:00Z',
).difference(DateTime.parse('${a}T00:00:00Z')).inDays;
String defaultMeal(int hour) => hour >= 4 && hour < 10
    ? '早餐'
    : hour >= 10 && hour < 15
    ? '午餐'
    : hour >= 17 && hour < 22
    ? '晚餐'
    : '加餐';
double number(RowData row, String key) => (row[key] as num).toDouble();
int autoDays(double start, double target) =>
    math.max(1, ((start - target) * 7700 / 450).ceil());
int dailyTargetDeficit(double start, double target, int days) =>
    ((start - target) * 7700 / days).round();
int sumCalories(Iterable<RowData> rows) =>
    rows.fold(0, (total, row) => total + (row['kcal'] as int));

String latestMealComment(Iterable<RowData> items) =>
    items
        .map((row) => (row['comment'] as String? ?? '').trim())
        .where((s) => s.isNotEmpty)
        .lastOrNull ??
    '';

class Plan {
  final RowData row;
  const Plan(this.row);
  int get id => row['id'] as int;
  String get name => row['name'] as String;
  double get start => number(row, 'start');
  double get target => number(row, 'target');
  String get began => row['began'] as String;
  int get days => row['days'] as int? ?? autoDays(start, target);
  int get deficit => dailyTargetDeficit(start, target, days);
  double bmr(double kg) =>
      10 * kg +
      6.25 * number(row, 'height') -
      5 * number(row, 'age') +
      (row['sex'] == '男' ? 5 : -161);
  double base(double kg) => bmr(kg) * number(row, 'activity');
  int baseTdee(double kg) => base(kg).round();
  // Historical day rows retain the pre-exercise difference to recover the target.
  int budget(double kg) => baseTdee(kg) - deficit;
}

int? minutesIn(String name) {
  final match = RegExp(
    r'(\d+)\s*(?:分钟|分鐘|min(?:utes?)?\b)',
    caseSensitive: false,
  ).firstMatch(name);
  final minutes = int.tryParse(match?.group(1) ?? '');
  return minutes != null && minutes > 0 ? minutes : null;
}

String logTable(String category) =>
    category == '运动' ? 'exercise_logs' : 'meal_logs';
