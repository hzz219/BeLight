import 'dart:convert';
import 'domain.dart';
import 'theme.dart';

enum AdviceTrigger { profile, style, clock, manual, planChange }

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
  return jsonEncode([
    sumCalories(meals),
    sumCalories(exercise),
    mealCount,
    ..._planFields(plan, weight),
  ]);
}

final _oldSignature = RegExp(r'^([0-9]+)\|([0-9]+)\|([0-9]+)$');

String? upgradeAdviceSignature(String? stored, Plan plan, double weight) {
  if (stored == null) return null;
  final match = _oldSignature.firstMatch(stored);
  if (match == null) return stored;
  final counts = [for (var i = 1; i <= 3; i++) int.tryParse(match[i]!)];
  if (counts.contains(null)) return stored;
  // Preserve the last advised totals, even if the ledger has changed since.
  return jsonEncode([...counts, ..._planFields(plan, weight)]);
}

class DailyAdvice {
  static const cooldown = Duration(minutes: 20);
  final Map<String, String> byStyle;
  final int? lastRefresh;
  final String? signature;
  final int planRevision;
  final bool planPending;

  const DailyAdvice([
    this.byStyle = const {},
    this.lastRefresh,
    this.signature,
    this.planRevision = 0,
    this.planPending = false,
  ]);

  factory DailyAdvice.fromRow(RowData row) {
    final decoded =
        jsonDecode(row['adviceByStyleJson'] as String? ?? '{}') as Map;
    return DailyAdvice(
      {
        for (final entry in decoded.entries)
          if (Style.values.any((s) => s.name == entry.key) &&
              entry.value is String &&
              (entry.value as String).trim().isNotEmpty)
            entry.key as String: entry.value as String,
      },
      row['lastAutoRefreshAt'] as int?,
      row['lastAdviceDataSignature'] as String?,
      row['planAdviceRevision'] as int? ?? 0,
      row['planAdvicePending'] == 1,
    );
  }

  bool allows(AdviceTrigger trigger, Style style, String data, DateTime now) {
    if (planPending) {
      return trigger == AdviceTrigger.planChange ||
          trigger == AdviceTrigger.manual;
    }
    if (trigger != AdviceTrigger.manual &&
        lastRefresh != null &&
        now.millisecondsSinceEpoch - lastRefresh! < cooldown.inMilliseconds) {
      return false;
    }
    return switch (trigger) {
      AdviceTrigger.profile => byStyle.isEmpty,
      AdviceTrigger.style => !byStyle.containsKey(style.name),
      AdviceTrigger.clock => byStyle.isEmpty || data != signature,
      AdviceTrigger.manual => true,
      AdviceTrigger.planChange => false,
    };
  }

  RowData updated(Style style, String text, String data, DateTime now) {
    // Put the newest entry last so an uncached style has a fallback on restart.
    final cache = Map.of(byStyle)..remove(style.name);
    cache[style.name] = text;
    return {
      'adviceByStyleJson': jsonEncode(cache),
      'lastAutoRefreshAt': now.millisecondsSinceEpoch,
      'lastAdviceDataSignature': data,
      'planAdvicePending': 0,
    };
  }
}
