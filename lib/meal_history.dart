import 'dart:convert';

import 'domain.dart';
import 'food_library.dart';

const mainMealSlots = ['早餐', '午餐', '晚餐'];

String _signature(Iterable<RowData> items) {
  final parts = [
    for (final item in items)
      jsonEncode([foodKey(item['name'] as String), item['kcal']]),
  ]..sort();
  return jsonEncode(parts);
}

// meal_logs has no "complete" flag. A side or refill on its own is not
// evidence of a main meal. Keep snacks available for deliberate reuse.
final _extra = RegExp(r'追加|补录|加饭|加餐|再来|又吃|另加|多吃|加一|补记|续杯|添饭|仅加|额外');
final _side = RegExp(
  r'^(?:一小?碗|半碗|一份|一杯)?(?:米饭|白饭|饭|白米饭|杂粮饭|糙米饭|米|馒头|白粥|青菜|蔬菜|水果|苹果|香蕉|零食|饮料|饮品|水|茶|纯?牛奶|无糖豆浆|豆浆|无糖酸奶|酸奶|奶茶|咖啡|美式咖啡|无糖茶|果汁|啤酒|可乐|酱料|汤|巧克力|薯片|坚果|糖果)$',
);
final _uncertain = RegExp(
  r'暂估|估算占位|待补|未知|未记录|未记全|不完整|只记|没吃|未吃|跳过|^合餐$|整桌|多人份?|[两二三四五六七八九十2-9]人份?|家庭套餐',
);
// Match actual foods, not the character 米 in 米酒 or 饭 in 晚饭.
final _staple = RegExp(
  r'米饭|白饭|杂粮饭|糙米饭|五谷饭|饭团|寿司|面条|面食|拉面|荞麦面|意面|意大利面|米粉|米线|河粉|馒头|花卷|面包|吐司|包子|煎饼|燕麦|小米粥|大米粥|白粥|杂粮粥|红薯|紫薯|玉米|山药|土豆|含主食|配主食',
);
final _withoutStaple = RegExp(
  r'(?:没吃|不吃|不含|没有|不带|不配|不加|去掉|去除|未含|未吃|无|免|不要|去)(?:任何|带|配|加)?(?:饭|米饭|面|主食|碳水|淀粉)|(?:主食|米饭)(?:另计|未计|另算|没吃|未吃|不含|未知)|零碳水',
);
final _snack = RegExp(
  r'零食|小吃|果干|肉干|薯片|薯条|饼干|蛋糕|蛋挞|蛋卷酥|巧克力|糖果|布丁|冰淇淋|雪糕|奶茶|饮料|饮品|咖啡|果汁|酸奶饮|麦片奶|燕麦奶|燕麦饮|玉米汁|玉米油|玉米糖|面包糠|面包屑|米酒|啤酒|奶昔|爆米花|坚果|蛋白粉|鸡尾酒',
);
final _protein = RegExp(
  r'肉|鸡|鸭|鱼|虾|牛排|排骨|猪排|火腿|^蛋$|水煮蛋|煎蛋|蒸蛋|炒蛋|蛋白|豆腐|豆干|豆皮|豆类|豆制品|主菜',
);
final _veg = RegExp(r'青菜|蔬菜|时蔬|西兰花|白菜|菠菜|黄瓜|番茄|西红柿|茄子|芹菜|生菜|油麦菜|菜心|沙拉');
final _milk = RegExp(r'^(?:纯|鲜|脱脂|无糖|低脂|全脂)?(?:牛奶|豆浆|酸奶)$');
final _explicitMeal = RegExp(
  r'^(?:本人|个人|我的|一份|完整|一顿|一人份|单人|家常|正式|已记全的)*(?:正餐|主餐|整餐|完整餐|早餐|午餐|晚餐|早饭|午饭|晚饭|家常饭|整顿饭|一餐)$',
);
final _combinedDish = RegExp(
  r'盖饭|盖浇饭|炒饭|拌饭|煲仔饭|焖饭|三明治|汉堡|饺子|水饺|馄饨|卷饼|煎饼果子|牛肉面|鸡丝面|肉丝面|牛肉粉|鸡蛋面|番茄蛋面|肉酱面|(?:鸡|鸭|肉|鱼|虾|排骨|蛋|豆腐|猪脚|牛腩|猪排)(?:饭|面|粉)$',
);
final _setMeal = RegExp(r'套餐|便当|盒饭');
final _mealDescription = RegExp(
  r'^(?:一人份|单人|个人|完整|家常|工作|标准|早|午|晚|早餐|午餐|晚餐|正餐|主餐|整餐)?(?:套餐|便当|盒饭)$',
);

bool _fullSet(String name) =>
    _setMeal.hasMatch(name) &&
    (_protein.hasMatch(name) ||
        _mealDescription.hasMatch(name) ||
        _staple.hasMatch(name));

/// Use only the person's recorded foods. This says nothing about what is
/// visible on the shared table or how much of it the person actually ate.
bool hasStapleEvidence(String name) {
  final n = foodKey(name);
  if (_withoutStaple.hasMatch(n) ||
      _snack.hasMatch(n) ||
      _uncertain.hasMatch(n)) {
    return false;
  }
  return _staple.hasMatch(n) || _combinedDish.hasMatch(n) || _fullSet(n);
}

String _name(RowData row) => foodKey(row['name'] as String);

bool _whole(String n) =>
    _explicitMeal.hasMatch(n) ||
    _fullSet(n) ||
    _combinedDish.hasMatch(n) ||
    _protein.hasMatch(n) && _staple.hasMatch(n);

/// The caller supplies a single owner's formal rows for one day and slot.
/// A lone side, drink, snack, or arbitrary positive number is not a meal.
bool hasMainMeal(String meal, Iterable<RowData> items) {
  if (!mainMealSlots.contains(meal)) return false;
  final names = <String>{};
  for (final row in items) {
    if (row['name'] is! String ||
        row['kcal'] is! num ||
        !(row['kcal'] as num).isFinite ||
        (row['kcal'] as num) <= 0) {
      continue;
    }
    final n = _name(row);
    if (_uncertain.hasMatch(n) ||
        _uncertain.hasMatch('${row['note'] ?? ''}') ||
        row['estimated'] == true ||
        row['source'] == 'table') {
      return false;
    }
    if (n.isNotEmpty && !_snack.hasMatch(n)) names.add(n);
  }
  final base = names.where((n) => !_extra.hasMatch(n));
  if (base.any(_whole)) return true;
  if (names.length < 2 || base.isEmpty) return false;
  final main = base.where(_protein.hasMatch);
  return main.any(
        (dish) => names.any(
          (n) => n != dish && (hasStapleEvidence(n) || _veg.hasMatch(n)),
        ),
      ) ||
      meal == '早餐' && base.any(_milk.hasMatch) && names.any(hasStapleEvidence);
}

Iterable<MealLog> _grouped(
  List<RowData> rows,
  int owner,
  String before,
  String? meal, {
  required bool trusted,
  bool manual = false,
}) sync* {
  final groups = <(String, String), List<RowData>>{};
  final seenIds = <int>{};
  // Read live rows, not saved checkout summaries. Later versions of the
  // same id replace earlier values when fixtures supply multiple revisions.
  for (final row in rows.reversed) {
    final day = row['logical_date'], slot = row['category'];
    if (row['profile_id'] != owner ||
        day is! String ||
        day.compareTo(before) >= 0 ||
        slot is! String ||
        !meals.contains(slot) ||
        (meal != null && meal != slot)) {
      continue;
    }
    final id = row['id'];
    if (id is int && !seenIds.add(id)) continue;
    (groups[(day, slot)] ??= []).add(row);
  }
  final ordered = groups.entries.toList()
    ..sort((a, b) => b.key.$1.compareTo(a.key.$1));
  for (final entry in ordered) {
    final (day, slot) = entry.key;
    final rows = entry.value
      ..sort((a, b) {
        final byTime = (a['created'] as String? ?? '').compareTo(
          b['created'] as String? ?? '',
        );
        return byTime != 0
            ? byTime
            : (a['id'] as int? ?? 0).compareTo(b['id'] as int? ?? 0);
      });
    if (rows.any(
      (r) =>
          r['name'] is! String ||
          _name(r).isEmpty ||
          r['kcal'] is! int ||
          (r['kcal'] as int) < 0 ||
          r['estimated'] == true ||
          r['source'] == 'table' ||
          _uncertain.hasMatch(_name(r)),
    )) {
      continue;
    }
    final main = mainMealSlots.contains(slot);
    if (main && !hasMainMeal(slot, rows)) {
      // An explicit choice to reuse a staple and vegetables is valid even
      // though it cannot tell us how much a typical full meal contains.
      final names = rows
          .where((r) => (r['kcal'] as int) > 0)
          .map(_name)
          .toSet();
      if (trusted ||
          !names.any(RegExp(r'^(米饭|杂粮饭|白饭|糙米饭|馒头)$').hasMatch) ||
          !names.any(RegExp(r'^(青菜|蔬菜)$').hasMatch)) {
        continue;
      }
    }
    final batches = <Object?, List<RowData>>{};
    for (final row in rows) {
      (batches[row['created']] ??= []).add(row);
    }
    // Equal submissions could be real refills or a double tap. Don't guess
    // a quantity for them. Their original entries stay visible in history.
    if (main &&
        (batches.values.map(_signature).toSet().length != batches.length ||
            batches.values.any(
              (batch) =>
                  batch.map((r) => (_name(r), r['kcal'])).toSet().length !=
                  batch.length,
            ))) {
      continue;
    }
    if (trusted) {
      final total = sumCalories(rows);
      final positive = rows.where((r) => (r['kcal'] as int) > 0);
      final names = positive.map(_name).toSet();
      // Distinct quantities of rice are common. Multiple versions of the
      // same main dish, however, may be corrections, not a second serving.
      final mains = positive
          .map(_name)
          .where((n) => !_side.hasMatch(n) && !_extra.hasMatch(n));
      if (!main ||
          total < (slot == '早餐' ? 150 : 250) ||
          total > 1600 ||
          rows.any((r) => DateTime.tryParse('${r['created']}') == null) ||
          positive.map((r) => (_name(r), r['kcal'])).toSet().length !=
              positive.length ||
          mains.toSet().length != mains.length ||
          !manual &&
              (!names.any(hasStapleEvidence) ||
                  rows.any(
                    (r) =>
                        _withoutStaple.hasMatch(_name(r)) ||
                        _withoutStaple.hasMatch('${r['note'] ?? ''}'),
                  ))) {
        continue;
      }
    }
    yield MealLog(
      profileId: owner,
      lastLogicalDate: day,
      mealType: slot,
      comment: latestMealComment(rows),
      warning: rows.any((r) => r['warning'] == 1),
      imagePath:
          (rows.first['local_image'] ?? rows.first['image_path']) as String?,
      items: [
        for (final row in rows)
          {
            'name': row['name'],
            'kcal': row['kcal'],
            if ((row['note'] as String? ?? '').isNotEmpty) 'note': row['note'],
          },
      ],
    );
  }
}

/// Pass scoped, date-bounded meal_logs rows, never table photos or estimates.
/// Keep distinct days even when meals were identical. manual is for an
/// explicit user choice only, never for calculating the automatic median.
List<MealLog> trustedHistory(
  List<RowData> rows, {
  required int owner,
  required String before,
  required String meal,
  bool manual = false,
}) =>
    _grouped(rows, owner, before, meal, trusted: true, manual: manual).toList();

List<MealLog> reusableHistory(
  List<RowData> rows, {
  required int owner,
  required String before,
  String? meal,
  bool latestOnly = false,
}) {
  final results = _grouped(
    rows,
    owner,
    before,
    meal == null || meal.trim().isEmpty ? null : meal.trim(),
    trusted: false,
  );
  if (latestOnly) return results.take(1).toList();
  final latest = <String, MealLog>{};
  final counts = <String, int>{};
  for (final result in results) {
    final key = _signature(result.items);
    latest.putIfAbsent(key, () => result);
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return [
    for (final entry in latest.entries)
      MealLog(
        profileId: owner,
        mealType: entry.value.mealType,
        lastLogicalDate: entry.value.lastLogicalDate,
        comment: entry.value.comment,
        warning: entry.value.warning,
        imagePath: entry.value.imagePath,
        items: entry.value.items,
        repeatCount: counts[entry.key]!,
      ),
  ];
}
