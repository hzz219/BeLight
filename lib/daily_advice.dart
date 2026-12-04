import 'dart:convert';
import 'domain.dart';
import 'theme.dart';

String getTimeSlot(DateTime now) => switch (now.toLocal().hour) {
  >= 4 && < 11 => 'morning',
  >= 11 && < 16 => 'noon',
  >= 16 && < 21 => 'evening',
  _ => 'night',
};

List<Object> _planFields(Plan plan, double weight) => [
  plan.budget(weight),
  plan.target,
  plan.days,
  number(plan.row, 'activity'),
  (plan.row['diet'] as String? ?? '').trim(),
  (plan.row['limits'] as String? ?? '').trim(),
];

String advicePlanKey(Plan plan, double weight) =>
    jsonEncode(_planFields(plan, weight));

String adviceDataSignature(List<RowData> entries, Plan plan, double weight) {
  final meals = entries.where((e) => e['category'] != '运动');
  final exercise = entries.where((e) => e['category'] == '运动');
  // All food items saved in a single meal share the same creation timestamp.
  final mealCount = meals
      .map((e) => (e['category'], e['created']))
      .toSet()
      .length;
  // Two food entries can have the same energy while describing different meals.
  final foodItems =
      meals
          .map((e) => jsonEncode([e['category'], e['name'], e['kcal']]))
          .toList()
        ..sort();
  return jsonEncode([
    sumCalories(meals),
    sumCalories(exercise),
    mealCount,
    ..._planFields(plan, weight),
    entries.length,
    foodItems,
  ]);
}

class CachedAdvice {
  final String adviceText, dataSignature, timeSlot;
  const CachedAdvice(this.adviceText, this.dataSignature, this.timeSlot);

  static CachedAdvice? parse(Object? value) {
    if (value case {
      'adviceText': String text,
      'dataSignature': String signature,
      'timeSlot': String slot,
    } when const {'morning', 'noon', 'evening', 'night'}.contains(slot)) {
      return CachedAdvice(text, signature, slot);
    }
    return null;
  }

  bool valid(String data, String slot) =>
      adviceText.trim().isNotEmpty && dataSignature == data && timeSlot == slot;

  RowData toJson() => {
    'adviceText': adviceText,
    'dataSignature': dataSignature,
    'timeSlot': timeSlot,
  };
}

class DailyAdvice {
  final Map<Style, CachedAdvice> byStyle;
  final int planRevision;
  final bool planPending;
  const DailyAdvice([
    this.byStyle = const {},
    this.planRevision = 0,
    this.planPending = false,
  ]);

  factory DailyAdvice.fromRow(RowData row) {
    final decoded =
        jsonDecode(row['adviceByStyleJson'] as String? ?? '{}') as Map;
    // Legacy text-only caches have no provable slot or per-style signature.
    return DailyAdvice(
      {
        for (final style in Style.values)
          if (CachedAdvice.parse(decoded[style.name]) case final cached?)
            style: cached,
      },
      row['planAdviceRevision'] as int? ?? 0,
      row['planAdvicePending'] == 1,
    );
  }

  String textFor(Style style, String data, String slot) {
    final cached = byStyle[style];
    return cached != null && cached.valid(data, slot) ? cached.adviceText : '';
  }

  RowData updated(Style style, CachedAdvice advice) => {
    'adviceByStyleJson': jsonEncode({
      for (final entry in byStyle.entries) entry.key.name: entry.value.toJson(),
      style.name: advice.toJson(),
    }),
    'planAdvicePending': 0,
  };
}
