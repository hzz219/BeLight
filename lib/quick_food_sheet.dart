import 'package:flutter/services.dart' show HapticFeedback;
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';
import 'domain.dart';
import 'ledger.dart';
import 'meal_history.dart';
import 'food_library.dart';
import 'reusable_meals.dart';
import 'services/food_search_service.dart';

/// Every entry path uses the same choice when a table estimate could overlap.
/// The ledger repeats the completeness check inside the transaction.
Future<({String category, MealConflict? conflict})?> resolveTableConflict(
  BuildContext context,
  String meal,
  List<RowData> items,
) async {
  final l = context.read<Ledger>();
  final table = l.estimatedTableFor(meal);
  final rows = l.forMeal(meal);
  final overlap = rows.isNotEmpty && hasMainMeal(meal, items);
  if (table == null) {
    return (category: meal, conflict: null);
  }
  final generation = l.session;
  final complete = hasMainMeal(meal, [...rows, ...items]);
  final kcal = sumCalories(items);
  final combined = sumCalories(rows) + kcal;
  final choice = await showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: Text('$meal已有合餐记录'),
      content: Text(
        overlap
            ? '已记 ${rows.map((r) => "${r['name']} ${r['kcal']} 千卡").join("、")}\n'
                  '整餐已包含 → 替换旧明细，共 $kcal 千卡\n'
                  '只补新菜 → 保留旧明细，共 $combined 千卡\n'
                  '部分重复时，取消后再改清单。'
            : complete
            ? '记下这顿后，不再扣合餐暂估。额外吃的请另记加餐。'
            : '计入这顿后，暂估只补差额，不会扣两次。多加的饭或饮料请另记加餐。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialog, '加餐'),
          child: const Text('另记加餐'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, meal),
          child: Text(
            overlap
                ? '只补新菜'
                : complete
                ? '整餐替换暂估'
                : '计入这顿',
          ),
        ),
        if (overlap)
          TextButton(
            onPressed: () => Navigator.pop(dialog, 'replace'),
            child: const Text('整餐含已记，替换明细'),
          ),
      ],
    ),
  );
  if (l.session != generation ||
      l.profile?.id != table.owner ||
      l.date != table.day ||
      l.estimatedTableFor(meal)?.token != table.token) {
    return null;
  }
  if (choice == null) return null;
  return (
    category: choice == 'replace' ? meal : choice,
    conflict: MealConflict(
      table,
      generation,
      rows,
      replace: choice == 'replace',
    ),
  );
}

class QuickFoodSheet extends StatefulWidget {
  final String? initialMeal;
  final Widget ai;
  final Future<bool?> Function(MealLog, String) editMeal;
  const QuickFoodSheet({
    super.key,
    this.initialMeal,
    required this.ai,
    required this.editMeal,
  });
  @override
  State<QuickFoodSheet> createState() => _QuickFoodSheetState();
}

class _QuickFoodSheetState extends State<QuickFoodSheet> {
  late final int owner, generation;
  late final String openedOn;
  bool get valid {
    if (!mounted) return false;
    final ledger = context.read<Ledger>();
    return ledger.profile?.id == owner &&
        ledger.date == openedOn &&
        ledger.session == generation;
  }

  List<Food> foods = [];
  final picks = <int, double>{};
  late String meal = meals.contains(widget.initialMeal)
      ? widget.initialMeal!
      : defaultMeal(DateTime.now().hour);
  final search = TextEditingController();
  String group = '常用', error = '';
  static const tabs = ['快捷点选', '历史同款', 'AI 识别'];
  int activeTab = 0;
  bool busy = false, loading = true;
  @override
  void initState() {
    super.initState();
    final ledger = context.read<Ledger>();
    owner = ledger.profile!.id;
    generation = ledger.session;
    openedOn = ledger.date;
    load();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final rows = await FoodLibrary.forOwner(
        context.read<Ledger>().store.db,
        owner,
      );
      if (valid) {
        setState(() {
          foods = rows;
          loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          loading = false;
          error = '读取食物库失败';
        });
      }
    }
  }

  void quantity(Food food, double next) {
    if (!next.isFinite || next > 10000) return;
    HapticFeedback.lightImpact();
    setState(() {
      if (next <= 0) {
        picks.remove(food.id);
      } else {
        picks[food.id] = double.parse(next.toStringAsFixed(5));
      }
    });
  }

  Future<void> inputQuantity(Food f) async {
    final key = GlobalKey<FormState>();
    var value = amount((picks[f.id] ?? 1) * f.factor);
    final result = await showDialog<double>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(f.name),
        content: Form(
          key: key,
          child: TextFormField(
            autofocus: true,
            initialValue: value,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: '实际摄入量',
              suffixText: f.displayedUnit,
            ),
            onChanged: (s) => value = s.trim(),
            validator: (_) {
              final n = double.tryParse(value);
              return n == null || !n.isFinite || n < 0 || n / f.factor > 10000
                  ? '请输入有效份量'
                  : null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (key.currentState!.validate()) {
                Navigator.pop(d, double.parse(value) / f.factor);
              }
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (result != null && mounted) quantity(f, result);
  }

  Future<void> custom() async {
    final data = await showDialog<RowData>(
      context: context,
      builder: (_) => const _CustomFood(),
    );
    if (data == null || !mounted || !valid) return;
    final name = data['name'] as String;
    if (foods.any((f) => foodKey(f.name) == foodKey(name))) {
      setState(() => error = '食物库已有同名食物，请搜索后点选');
      return;
    }
    data['name_key'] = FoodLibrary.personalKey(owner, name);
    try {
      final id = await context.read<Ledger>().store.db.insert(
        'food_library',
        data,
      );
      await load();
      if (mounted) {
        search.clear();
        setState(() {
          group = '常用';
          picks[id] = 1;
          error = '';
        });
      }
    } on DatabaseException catch (e) {
      if (mounted) {
        setState(
          () => error = e.isUniqueConstraintError()
              ? '食物库已有同名食物，请搜索后点选'
              : '保存食物失败',
        );
      }
    }
  }

  Future<void> checkout() async {
    if (!valid || busy || picks.isEmpty) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final target = await resolveTableConflict(context, meal, [
        for (final f in foods)
          if (picks.containsKey(f.id))
            {'name': f.name, 'kcal': f.calories(picks[f.id]!)},
      ]);
      if (target == null || !mounted || !valid) {
        if (mounted) setState(() => busy = false);
        return;
      }
      await context.read<Ledger>().quickAdd(
        picks,
        target.category,
        conflict: target.conflict,
      );
      HapticFeedback.lightImpact();
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = '入账失败，已保留所选食物';
        });
      }
    }
  }

  Future<void> reuse(MealLog source, {required bool edit}) async {
    if (!valid || source.profileId != owner || busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      busy = true;
      error = '';
    });
    try {
      if (edit) {
        if (await widget.editMeal(source, meal) != true) {
          if (mounted) setState(() => busy = false);
          return;
        }
      } else {
        final target = await resolveTableConflict(context, meal, source.items);
        if (target == null || !mounted || !valid) {
          if (mounted) setState(() => busy = false);
          return;
        }
        await context.read<Ledger>().reuseMealLog(
          source: source,
          targetMealType: target.category,
          conflict: target.conflict,
        );
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          error = '复用失败，请重试';
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final scope = context.select(
      (Ledger l) =>
          (l.profile?.id, l.date, l.estimatedTableFor(meal) != null, l.session),
    );
    if (scope.$1 != owner || scope.$2 != openedOn || scope.$4 != generation) {
      return SafeArea(
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('角色或日期已变更，关闭后重新选择'),
        ),
      );
    }
    final query = search.text.trim();
    final filtered = query.isEmpty
        ? foods
              .where((f) => group == '常用' || f.row['category'] == group)
              .toList()
        : FoodSearchService(query).rank(
            foods,
            namesOf: (f) => [f.name],
            useCountOf: (f) => f.row['use_count'] as int,
          );
    final sum = foods.fold<int>(0, (s, f) => s + f.calories(picks[f.id] ?? 0));
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (ctx, box) {
          final usable = math.max(0.0, box.maxHeight - keyboard);
          return Padding(
            padding: EdgeInsets.only(bottom: keyboard),
            child: SizedBox(
              height: math.min(595, usable),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                              color: const Color(0xfff0f4f8),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Row(
                              children: [
                                for (var tab = 0; tab < tabs.length; tab++)
                                  Expanded(
                                    child: Material(
                                      color: tab == activeTab
                                          ? c.primary
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(99),
                                      child: InkWell(
                                        onTap: busy
                                            ? null
                                            : () => setState(
                                                () => activeTab = tab,
                                              ),
                                        borderRadius: BorderRadius.circular(99),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 8,
                                          ),
                                          child: Center(
                                            child: Text(
                                              tabs[tab],
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color: activeTab == tab
                                                    ? Colors.white
                                                    : c.onSurface,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: busy ? null : () => Navigator.pop(context),
                          icon: const Icon(Icons.close, size: 18),
                        ),
                      ],
                    ),
                  ),
                  if (scope.$3 && activeTab != 2)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        '整餐替换暂估，单项只抵差额。额外吃的可另记加餐。',
                        style: TextStyle(fontSize: 12, color: c.primary),
                      ),
                    ),
                  if (error.isNotEmpty && activeTab != 2)
                    Text(error, style: TextStyle(color: c.error)),
                  Expanded(
                    child: IndexedStack(
                      index: activeTab,
                      children: [
                        Column(
                          children: [
                            Expanded(
                              child: CustomScrollView(
                                slivers: [
                                  SliverToBoxAdapter(
                                    child: ReusableMeals(
                                      meal: meal,
                                      banner: true,
                                      busy: busy,
                                      onReuse: reuse,
                                    ),
                                  ),
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        8,
                                        16,
                                        4,
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: TextField(
                                              controller: search,
                                              onChanged: (_) => setState(() {}),
                                              decoration: InputDecoration(
                                                isDense: true,
                                                hintText: '搜索食物，如鸡蛋、米饭…',
                                                prefixIcon: const Icon(
                                                  Icons.search,
                                                  size: 18,
                                                ),
                                                border: OutlineInputBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(99),
                                                  borderSide: BorderSide.none,
                                                ),
                                              ),
                                            ),
                                          ),
                                          TextButton(
                                            onPressed: busy ? null : custom,
                                            child: const Text('+ 自定义'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  SliverToBoxAdapter(
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                      ),
                                      child: Row(
                                        children: [
                                          for (final g in ['常用', ...foodGroups])
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: 5,
                                              ),
                                              child: ChoiceChip(
                                                label: Text(g),
                                                selected: g == group,
                                                showCheckmark: false,
                                                visualDensity:
                                                    VisualDensity.compact,
                                                shape: const StadiumBorder(),
                                                side: BorderSide.none,
                                                selectedColor: c.primary,
                                                labelStyle: TextStyle(
                                                  fontSize: 12,
                                                  color: g == group
                                                      ? Colors.white
                                                      : c.onSurface,
                                                ),
                                                onSelected: (_) =>
                                                    setState(() => group = g),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (filtered.isEmpty)
                                    SliverToBoxAdapter(
                                      child: Padding(
                                        padding: const EdgeInsets.all(18),
                                        child: Center(
                                          child: Text(
                                            loading ? '正在读取食物库…' : '没有匹配的食物',
                                          ),
                                        ),
                                      ),
                                    ),
                                  SliverList.builder(
                                    itemCount: filtered.length,
                                    itemBuilder: (_, i) {
                                      final f = filtered[i],
                                          qty = picks[f.id] ?? 0;
                                      return Container(
                                        margin: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 7,
                                        ),
                                        decoration: const BoxDecoration(
                                          border: Border(
                                            bottom: BorderSide(
                                              color: Color(0xffeaeef2),
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Wrap(
                                                    crossAxisAlignment:
                                                        WrapCrossAlignment
                                                            .center,
                                                    spacing: 4,
                                                    children: [
                                                      Text(
                                                        f.name,
                                                        style: const TextStyle(
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          fontSize: 15,
                                                        ),
                                                      ),
                                                      if (f.row['source'] ==
                                                          'ai_promoted')
                                                        Container(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 6,
                                                                vertical: 1,
                                                              ),
                                                          decoration: BoxDecoration(
                                                            color: c
                                                                .primaryContainer,
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  9,
                                                                ),
                                                          ),
                                                          child: Text(
                                                            'AI常吃',
                                                            style: TextStyle(
                                                              fontSize: 10,
                                                              color: c.primary,
                                                            ),
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                  Text(
                                                    '${amount(f.kcal)} kcal/${f.unit}',
                                                    style: const TextStyle(
                                                      fontSize: 12,
                                                      color: Color(0xff717783),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            _Step(
                                              Icons.remove,
                                              qty <= 0 || busy
                                                  ? null
                                                  : () => quantity(
                                                      f,
                                                      qty - f.step,
                                                    ),
                                              '减少${f.name}',
                                            ),
                                            InkWell(
                                              onTap: busy
                                                  ? null
                                                  : () => inputQuantity(f),
                                              child: Container(
                                                alignment: Alignment.center,
                                                constraints:
                                                    const BoxConstraints(
                                                      minWidth: 42,
                                                    ),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      vertical: 8,
                                                    ),
                                                child: Text(
                                                  qty == 0
                                                      ? '0'
                                                      : f.measure != null
                                                      ? f.portion(qty)
                                                      : amount(qty),
                                                  style: TextStyle(
                                                    color: c.primary,
                                                    fontWeight: FontWeight.bold,
                                                    fontFeatures: const [
                                                      FontFeature.tabularFigures(),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                            _Step(
                                              Icons.add,
                                              busy
                                                  ? null
                                                  : () => quantity(
                                                      f,
                                                      qty + f.step,
                                                    ),
                                              '增加${f.name}',
                                              filled: true,
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                border: Border(
                                  top: BorderSide(color: Color(0xffeaeef2)),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '已选 ${picks.length} 项 · 共 $sum kcal',
                                          style: TextStyle(
                                            color: c.primary,
                                            fontWeight: FontWeight.w700,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                        Wrap(
                                          spacing: 2,
                                          children: [
                                            for (final m
                                                in widget.initialMeal == null
                                                    ? meals
                                                    : [meal])
                                              TextButton(
                                                style: TextButton.styleFrom(
                                                  minimumSize: const Size(
                                                    30,
                                                    28,
                                                  ),
                                                  tapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 6,
                                                      ),
                                                  backgroundColor: meal == m
                                                      ? c.primary
                                                      : const Color(0xfff0f4f8),
                                                  foregroundColor: meal == m
                                                      ? Colors.white
                                                      : c.onSurface,
                                                ),
                                                onPressed: () =>
                                                    setState(() => meal = m),
                                                child: Text(
                                                  m,
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  FilledButton(
                                    onPressed: busy || picks.isEmpty
                                        ? null
                                        : checkout,
                                    child: const Text('直接入账'),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        ReusableMeals(meal: meal, busy: busy, onReuse: reuse),
                        MediaQuery.removeViewInsets(
                          context: context,
                          removeBottom: true,
                          child: widget.ai,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final IconData icon;
  final VoidCallback? tap;
  final String hint;
  final bool filled;
  const _Step(this.icon, this.tap, this.hint, {this.filled = false});
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: hint,
      onPressed: tap,
      visualDensity: VisualDensity.compact,
      style: IconButton.styleFrom(
        backgroundColor: filled ? c.primary : Colors.white,
        foregroundColor: filled ? Colors.white : c.primary,
        side: filled ? null : BorderSide(color: c.primaryContainer),
        minimumSize: const Size(32, 32),
      ),
      icon: Icon(icon, size: 17),
    );
  }
}

class _CustomFood extends StatefulWidget {
  const _CustomFood();
  @override
  State<_CustomFood> createState() => _CustomFoodState();
}

class _CustomFoodState extends State<_CustomFood> {
  final form = GlobalKey<FormState>();
  String name = '', unit = '份', kcal = '', category = foodGroups.first;
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('自定义食物'),
    content: SingleChildScrollView(
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              autofocus: true,
              decoration: const InputDecoration(labelText: '名称'),
              onChanged: (v) => name = v.trim(),
              validator: (_) => foodKey(name).isEmpty ? '请填写食物名称' : null,
            ),
            DropdownButtonFormField<String>(
              value: category,
              items: foodGroups
                  .map((g) => DropdownMenuItem(value: g, child: Text(g)))
                  .toList(),
              onChanged: (g) => setState(() => category = g!),
            ),
            TextFormField(
              initialValue: unit,
              decoration: const InputDecoration(labelText: '每单位，如 100g、片、份'),
              onChanged: (v) => unit = v.trim(),
              validator: (_) =>
                  unit.isEmpty ||
                      RegExp(r'^0+(?:\.0+)?(?:g|ml|克|毫升)$').hasMatch(unit)
                  ? '请输入有效单位'
                  : null,
            ),
            TextFormField(
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: '每单位热量',
                suffixText: 'kcal',
              ),
              onChanged: (v) => kcal = v.trim(),
              validator: (_) {
                final n = double.tryParse(kcal);
                return n == null || !n.isFinite || n < 0 || n > 100000
                    ? '请输入有效热量'
                    : null;
              },
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(context, {
              'name': name,
              'name_key': foodKey(name),
              'category': category,
              'unit_label': unit,
              'kcal_per_unit': double.parse(kcal),
              'default_step': 1,
              'source': 'custom',
            });
          }
        },
        child: const Text('添加'),
      ),
    ],
  );
}
