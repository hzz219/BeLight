import 'domain.dart';
import 'meal_history.dart';

class DayReview {
  final int? intake;
  final int slots, estimates, unknown;
  final bool hasPlan;
  const DayReview._(
    this.intake,
    this.slots,
    this.estimates,
    this.unknown,
    this.hasPlan,
  );

  bool get complete =>
      slots == mainMealSlots.length && estimates == 0 && unknown == 0;
  bool get canCompare => complete && hasPlan;

  factory DayReview.from(RowData row) {
    final items = (row['items'] as List<RowData>).where(
      (i) => meals.contains(i['category']),
    );
    final tables = (row['tables'] as List<TableMeal>).where((t) => !t.covered);
    final slots = mainMealSlots
        .where((m) => hasMainMeal(m, items.where((i) => i['category'] == m)))
        .length;
    final base = row['base'], budget = row['budget'];
    return DayReview._(
      items.isEmpty ? null : sumCalories(items),
      slots,
      tables.where((t) => t.kcal != null).length,
      tables.where((t) => t.kcal == null).length,
      base is int && budget is int && base > 0 && budget > 0 && base > budget,
    );
  }
}

/// A calendar window, not the last seven rows. Missing weigh-ins stay missing.
class WeekReview {
  final int logged, complete, estimates, unknown, weighIns;
  final double? currentMean, priorMean;
  const WeekReview._(
    this.logged,
    this.complete,
    this.estimates,
    this.unknown,
    this.weighIns,
    this.currentMean,
    this.priorMean,
  );

  factory WeekReview.from(Iterable<RowData> rows, String today) {
    final now = <int, double>{}, prior = <int, double>{};
    var logged = 0, complete = 0, estimates = 0, unknown = 0;
    for (final row in rows) {
      final age = calendarDays(row['date'] as String, today);
      if (age < 0 || age >= 14) continue;
      final kg = row['kg'];
      if (kg is num && kg.isFinite && kg > 0) {
        (age < 7 ? now : prior)[age] = kg.toDouble();
      }
      if (age >= 7) continue;
      final review = DayReview.from(row);
      if (review.intake != null) logged++;
      if (review.complete) complete++;
      estimates += review.estimates;
      unknown += review.unknown;
    }
    double? mean(Map<int, double> data) {
      if (data.length < 3) return null;
      final days = data.keys.toList()..sort();
      if (days.last - days.first < 4) return null;
      return data.values.reduce((a, b) => a + b) / data.length;
    }

    return WeekReview._(
      logged,
      complete,
      estimates,
      unknown,
      now.length,
      mean(now),
      mean(prior),
    );
  }

  String get weightText {
    final mean = currentMean, prior = priorMean;
    if (mean == null) return '称重 $weighIns 天 · 数据较少，暂不比较趋势';
    final summary = '称重 $weighIns 天 · 平均 ${mean.toStringAsFixed(1)} kg';
    if (prior == null) return '$summary · 前 7 天数据不足';
    final delta = mean - prior;
    final difference = delta.abs() < 0.05
        ? '基本持平'
        : '${delta > 0 ? '高' : '低'} ${delta.abs().toStringAsFixed(1)} kg';
    return '$summary\n较前 7 天均重$difference';
  }
}
