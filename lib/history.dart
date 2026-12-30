import 'dart:convert';
import 'package:flutter/material.dart';
import 'steps.dart';
import 'package:provider/provider.dart';
import 'domain.dart';
import 'ledger.dart';
import 'history_review.dart';
import 'meal_history.dart';

class HistoryPage extends StatefulWidget {
  final bool showWeights;
  const HistoryPage({super.key, this.showWeights = false});
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final Set<String> _expandedDates = {};
  String? selected;
  late bool weights = widget.showWeights;
  late Future<List<RowData>> future;
  (int?, String)? loaded;
  Object? revision;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ledger = context.watch<Ledger>();
    final day = (ledger.profile?.id, ledger.date);
    final next = (ledger.entries, ledger.tableMeals, ledger.kg);
    if (loaded == day && revision == next) return;
    if (loaded != day) {
      _expandedDates.clear();
      selected = null;
    }
    loaded = day;
    revision = next;
    future = ledger.profile == null ? Future.value([]) : read();
  }

  Future<List<RowData>> read() async {
    final l = context.read<Ledger>(), db = l.store.db, id = l.profile!.id;
    final today = l.date;
    final tables = await l.tableHistory(id);
    return db.transaction((tx) async {
      final days = await tx.query(
        'days',
        where: 'profile_id=?',
        whereArgs: [id],
        orderBy: 'logical_date DESC',
      );
      final entries = await tx.query(
        'entries',
        where: 'profile_id=?',
        whereArgs: [id],
        orderBy: 'id ASC',
      );
      final scales = await tx.query(
        'weights',
        where: 'profile_id=?',
        whereArgs: [id],
        orderBy: 'logical_date DESC',
      );
      final grouped = <String, RowData>{};
      RowData group(RowData r) => grouped.putIfAbsent(
        r['logical_date'] as String,
        () => {
          'date': r['logical_date'],
          'items': <RowData>[],
          'tables': <TableMeal>[],
        },
      );
      for (final table in tables) {
        if (table.owner != id || table.day.compareTo(today) > 0) continue;
        final row = group({'logical_date': table.day});
        (row['tables'] as List<TableMeal>).add(table);
      }
      for (final d in days) {
        group(d).addAll(d);
      }
      final snapshots = await tx.query(
        'prefs',
        where: 'key LIKE ?',
        whereArgs: ['walk:$id:%'],
      );
      for (final row in snapshots) {
        final day = (row['key'] as String).split(':').last;
        grouped[day]?['walk'] = jsonDecode(row['value'] as String);
      }
      for (final e in entries) {
        (group(e)['items'] as List<RowData>).add(e);
      }
      for (var i = 0; i < scales.length; i++) {
        final row = scales[i];
        group(row)['kg'] = row['kg'];
        if (i + 1 < scales.length) {
          group(row)['delta'] = number(row, 'kg') - number(scales[i + 1], 'kg');
        }
      }
      return grouped.values
          .where((r) => (r['date'] as String).compareTo(today) <= 0)
          .toList()
        ..sort((a, b) => (b['date'] as String).compareTo(a['date'] as String));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.read<Ledger>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('历史日历'),
        actions: [
          IconButton(
            tooltip: '按日期查看',
            icon: const Icon(Icons.calendar_month),
            onPressed: () async {
              final scope = loaded;
              final day = DateTime.parse(l.date),
                  date = await showDatePicker(
                    context: context,
                    initialDate: DateTime.parse(selected ?? l.date),
                    firstDate: DateTime(1900),
                    lastDate: day,
                  );
              if (date != null && mounted && loaded == scope) {
                setState(() {
                  selected = dayKey(date);
                  _expandedDates.add(selected!);
                });
              }
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('每日记录')),
                        ButtonSegment(value: true, label: Text('体重变化')),
                      ],
                      selected: {weights},
                      onSelectionChanged: (s) =>
                          setState(() => weights = s.first),
                    ),
                  ),
                ],
              ),
            ),
            if (selected != null)
              InputChip(
                label: Text(selected!),
                onDeleted: () => setState(() => selected = null),
              ),
            Expanded(
              child: FutureBuilder<List<RowData>>(
                key: ValueKey(loaded),
                future: future,
                builder: (context, s) {
                  if (s.hasError) {
                    return Center(child: Text('无法读取记录：${s.error}'));
                  }
                  if (!s.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final rows = s.data!
                      .where(
                        (r) =>
                            (selected == null || r['date'] == selected) &&
                            (!weights || r['kg'] != null),
                      )
                      .toList();
                  final showReview = selected == null;
                  final week = showReview
                      ? WeekReview.from(s.data!, l.date)
                      : null;
                  final offset = showReview ? 1 : 0;
                  return ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: offset + (rows.isEmpty ? 1 : rows.length),
                    itemBuilder: (context, i) {
                      if (week != null && i == 0) {
                        return _WeekCard(week, weights);
                      }
                      if (rows.isEmpty) {
                        return Center(
                          child: Text(
                            selected == null && weights
                                ? '还没有称重记录'
                                : '该日期还没有记录',
                          ),
                        );
                      }
                      final row = rows[i - offset],
                          date = row['date'] as String;
                      return _DayCard(
                        key: ValueKey(date),
                        row: row,
                        refresh: () {
                          if (mounted && l.profile != null) {
                            setState(() => future = read());
                          }
                        },
                        weights: weights,
                        expanded: _expandedDates.contains(date),
                        toggle: () => setState(() {
                          if (!_expandedDates.remove(date)) {
                            _expandedDates.add(date);
                          }
                        }),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DayCard extends StatelessWidget {
  final RowData row;
  final bool weights, expanded;
  final VoidCallback toggle, refresh;
  const _DayCard({
    super.key,
    required this.row,
    required this.weights,
    required this.expanded,
    required this.toggle,
    required this.refresh,
  });

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final groups = <String, List<RowData>>{};
    for (final item in row['items'] as List<RowData>) {
      (groups[item['category'] as String] ??= []).add(item);
    }
    final review = DayReview.from(row);
    final intake = review.intake;
    final tables = row['tables'] as List<TableMeal>;
    final burn = sumCalories(groups['运动'] ?? []);
    final base = row['base'] as int?, budget = row['budget'] as int?;
    final ledger = context.watch<Ledger>();
    final current = row['date'] == ledger.date;
    final saved = row['walk'] as Map?;
    final steps = current ? ledger.steps.count : saved?['count'] as int?;
    final manual = current ? ledger.steps.manual : saved?['source'] == 'manual';
    final partial = current
        ? ledger.steps.source == StepSource.sensor && !ledger.steps.mi
        : saved?['source'] == 'sensor';
    final extra = current
        ? ledger.stepKcal
        : netWalking(saved?['credit'] as int? ?? 0, groups['运动'] ?? []);
    final actual = review.canCompare ? base! - intake! + burn + extra : null;
    final scale = row['kg'] as num?, delta = row['delta'] as num?;
    final header = Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  row['date'] as String,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: c.primary,
                  ),
                ),
              ),
              if (scale != null)
                Text(
                  '${scale.toStringAsFixed(1)} kg',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              if (!weights) ...[
                const SizedBox(width: 6),
                AnimatedRotation(
                  turns: expanded ? .5 : 0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  child: const Icon(Icons.expand_more, size: 20),
                ),
              ],
            ],
          ),
          if (weights)
            Text(
              delta == null
                  ? '首次记录'
                  : '较上次 ${delta >= 0 ? '+' : ''}${delta.toStringAsFixed(1)} kg',
            )
          else ...[
            const SizedBox(height: 8),
            Text(
              intake == null
                  ? '暂无正式饮食记录'
                  : '已记录 $intake kcal · 正餐 ${review.slots}/3',
            ),
            if (groups.containsKey('运动')) Text('手记运动 +$burn kcal'),
            for (final table in tables)
              Text(
                '${table.meal}合餐 · ${table.covered
                    ? '不另计热量'
                    : table.amount == TableAmount.recordOnly
                    ? '仅保留记录'
                    : table.kcal == null
                    ? '个人份量未知'
                    : table.recordedKcal > 0
                    ? '整餐暂估约 ${table.kcal} kcal，另计 ${table.additionalKcal} kcal'
                    : '暂估约 ${table.kcal} kcal'}',
                style: TextStyle(color: c.primary),
              ),
            if (steps != null)
              Text(
                '${manual
                    ? "补录"
                    : partial
                    ? "部分"
                    : "记录"} $steps 步 · 净修正 +$extra kcal',
              ),
            if (actual != null && base != null && budget != null)
              Text(
                '账面估算缺口 $actual / 目标 ${base - budget} kcal · ${actual >= base - budget ? '已达成' : '未达成'}',
                style: TextStyle(color: c.primary),
              )
            else
              Text(
                review.complete
                    ? '计划资料不足，暂不比较目标'
                    : review.estimates > 0
                    ? '含暂估 · 全天摄入未知，暂不比较目标'
                    : '全天摄入未知，暂不比较目标',
              ),
          ],
        ],
      ),
    );
    return Card(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (weights)
            header
          else
            Semantics(
              button: true,
              expanded: expanded,
              child: InkWell(onTap: toggle, child: header),
            ),
          if (!weights)
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeInOut,
              alignment: Alignment.topCenter,
              child: expanded && (groups.isNotEmpty || tables.isNotEmpty)
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Column(
                        children: [
                          for (final table in tables)
                            _TableActions(
                              key: ValueKey(table.token),
                              table: table,
                              refresh: refresh,
                            ),
                          for (final category in categories)
                            if (groups.containsKey(category)) ...[
                              _LogGroup(category, groups[category]!),
                              if (mainMealSlots.contains(category) &&
                                  !current &&
                                  calendarDays(
                                        row['date'] as String,
                                        ledger.date,
                                      ) <=
                                      60)
                                for (final candidate in trustedHistory(
                                  groups[category]!,
                                  owner: ledger.profile!.id,
                                  before: ledger.date,
                                  meal: category,
                                  manual: true,
                                ))
                                  _PickBasis(candidate),
                            ],
                        ],
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
        ],
      ),
    );
  }
}

class _LogGroup extends StatelessWidget {
  final String category;
  final List<RowData> items;
  const _LogGroup(this.category, this.items);

  @override
  Widget build(BuildContext context) {
    final exercise = category == '运动';
    final sign = exercise ? '-' : '';
    return Column(
      children: [
        Container(
          margin: const EdgeInsets.only(top: 4, bottom: 3),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: const Color(0xfff0f4f8),
            borderRadius: BorderRadius.circular(8),
          ),
          child: DefaultTextStyle.merge(
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
            child: Row(
              children: [
                Expanded(child: Text(category)),
                Text('$sign${sumCalories(items)} kcal'),
              ],
            ),
          ),
        ),
        if (latestMealComment(items).isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Text(latestMealComment(items)),
          ),
        for (final item in items)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Row(
              children: [
                Expanded(child: Text(_description(item, exercise))),
                const SizedBox(width: 8),
                Text(
                  '$sign${item['kcal']} kcal',
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  String _description(RowData item, bool exercise) {
    final name = item['name'] as String, duration = item['duration_minutes'];
    return exercise && duration != null && minutesIn(name) != duration
        ? '$name · $duration 分钟'
        : name;
  }
}

class _WeekCard extends StatelessWidget {
  final WeekReview week;
  final bool weights;
  const _WeekCard(this.week, this.weights);

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Card(
      color: c.primaryContainer.withValues(alpha: .45),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '近 7 天 · 含今天',
              style: TextStyle(color: c.primary, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            if (!weights) ...[
              Text('正式饮食 ${week.logged} 天 · 三餐有记录 ${week.complete} 天'),
              Text('暂估 ${week.estimates} 餐 · 份量未知 ${week.unknown} 餐'),
            ],
            Text(week.weightText),
            const SizedBox(height: 6),
            Text(
              weights
                  ? '每周至少称重 3 天，首尾相隔至少 4 天才比较均重。体重变化不调整餐量。'
                  : '早午晚均有正餐记录且没有未确定的合餐，才比较账面目标。跳餐无需补填。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _TableActions extends StatefulWidget {
  final TableMeal table;
  final VoidCallback refresh;
  const _TableActions({super.key, required this.table, required this.refresh});

  @override
  State<_TableActions> createState() => _TableActionsState();
}

class _TableActionsState extends State<_TableActions> {
  bool busy = false;

  Future<void> change(TableAmount? amount) async {
    if (busy) return;
    final ledger = context.read<Ledger>(), t = widget.table, day = ledger.date;
    setState(() => busy = true);
    try {
      if (amount == null &&
          await showDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: Text('撤销 ${t.day} 的${t.meal}合餐？'),
                  content: const Text('将移除这笔合餐和随附照片，正式饮食记录会保留。'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(d, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(d, true),
                      child: const Text('撤销'),
                    ),
                  ],
                ),
              ) !=
              true) {
        return;
      }
      if (!mounted ||
          ledger.profile?.id != t.owner ||
          ledger.date != day ||
          widget.table.token != t.token) {
        return;
      }
      if (amount == null) {
        await ledger.undoTable(t);
      } else {
        await ledger.adjustTable(t, amount);
      }
      if (mounted) widget.refresh();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('合餐更新失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.table;
    final adjustable =
        !t.covered &&
        (t.kcal != null || t.amount == TableAmount.recordOnly && t.canEstimate);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: const Color(0xfff0f6ff),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${t.meal}合餐 · ${t.covered
                ? '不另计热量'
                : t.kcal == null
                ? '只留记录'
                : '暂估 ${t.low}–${t.high} kcal'}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          if (t.dishes.isNotEmpty) Text(t.dishes.join('、')),
          if (t.kcal != null) ...[
            if (t.source.isNotEmpty) Text('参考依据 · ${t.source}'),
            Text(
              t.includesStaple && t.source.isNotEmpty
                  ? '参考餐有主食记录，实际份量未核实。'
                  : '参考餐未注明主食，不另加主食热量。',
            ),
            if (t.recordedKcal > 0) Text(t.creditLabel),
          ],
          if (t.status == 'failed') const Text('未能识别照片'),
          if (t.status == 'pending') const Text('正在识别'),
          if (t.kcal == null &&
              !t.covered &&
              t.status == 'ready' &&
              t.amount != TableAmount.recordOnly)
            const Text('没有可靠的个人份量，暂不计入。'),
          if (adjustable)
            Wrap(
              spacing: 6,
              children: [
                for (final (choice, label) in const [
                  (TableAmount.less, '比平时少'),
                  (TableAmount.usual, '和平时一样'),
                  (TableAmount.more, '比平时多'),
                  (TableAmount.recordOnly, '只留记录'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: t.amount == choice,
                    onSelected: busy
                        ? null
                        : (selected) {
                            if (selected) change(choice);
                          },
                  ),
              ],
            ),
          TextButton(
            onPressed: busy ? null : () => change(null),
            child: const Text('撤销合餐'),
          ),
        ],
      ),
    );
  }
}

class _PickBasis extends StatelessWidget {
  final MealLog meal;
  const _PickBasis(this.meal);

  Future<void> choose(BuildContext context) async {
    final ledger = context.read<Ledger>(), day = ledger.date;
    final includesStaple = meal.items.any(
      (item) => hasStapleEvidence(item['name'] as String),
    );
    final coverage = includesStaple
        ? '只按清单中的整餐份量参考，不另加主食。'
        : '清单里没有明确的主食记录。若这就是整餐，可按这份清单参考，不会额外算入主食。';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        scrollable: true,
        title: Text('用这顿作为常吃的${meal.mealType}？'),
        content: Text(
          '${meal.lastLogicalDate} · ${meal.summary}\n共 ${meal.totalKcal} kcal\n\n$coverage\n确认记全后，今天和以后同餐次的暂估会参考这顿。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: const Text('已记全，设为参考'),
          ),
        ],
      ),
    );
    if (accepted != true ||
        !context.mounted ||
        ledger.profile?.id != meal.profileId ||
        ledger.date != day) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ledger.setTableBasis(
        meal.mealType,
        TableBasis(
          id: 'day:${meal.lastLogicalDate}',
          label: '${meal.lastLogicalDate} · ${meal.summary}',
          kcal: meal.totalKcal,
          includesStaple: includesStaple,
        ),
      );
      if (context.mounted && ledger.profile?.id == meal.profileId) {
        messenger.showSnackBar(
          SnackBar(content: Text('已设为常吃的${meal.mealType}')),
        );
      }
    } catch (_) {
      if (context.mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('参考餐未更新，请重新选择')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.bookmark_add_outlined, size: 18),
    label: Text('设为常吃的${meal.mealType}'),
    onPressed: () => choose(context),
  );
}
