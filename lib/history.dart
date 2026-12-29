import 'dart:convert';
import 'package:flutter/material.dart';
import 'steps.dart';
import 'package:provider/provider.dart';
import 'domain.dart';
import 'ledger.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final Set<String> _expandedDates = {};
  String? selected;
  bool weights = false;
  late Future<List<RowData>> future;
  (int?, String)? loaded;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ledger = context.watch<Ledger>();
    final day = (ledger.profile?.id, ledger.date);
    if (loaded == day) return;
    loaded = day;
    future = read();
  }

  Future<List<RowData>> read() async {
    final l = context.read<Ledger>(), db = l.store.db, id = l.profile!.id;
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
        () => {'date': r['logical_date'], 'items': <RowData>[]},
      );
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
      return grouped.values.toList()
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
              final day = DateTime.parse(l.date),
                  date = await showDatePicker(
                    context: context,
                    initialDate: DateTime.parse(selected ?? l.date),
                    firstDate: DateTime(1900),
                    lastDate: day,
                  );
              if (date != null && mounted) {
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
                  if (rows.isEmpty) {
                    return const Center(child: Text('该日期还没有记录'));
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: rows.length,
                    itemBuilder: (context, i) {
                      final row = rows[i], date = row['date'] as String;
                      return _DayCard(
                        key: ValueKey(date),
                        row: row,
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
  final VoidCallback toggle;
  const _DayCard({
    super.key,
    required this.row,
    required this.weights,
    required this.expanded,
    required this.toggle,
  });

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final groups = <String, List<RowData>>{};
    for (final item in row['items'] as List<RowData>) {
      (groups[item['category'] as String] ??= []).add(item);
    }
    final intake = meals.fold(
      0,
      (total, meal) => total + sumCalories(groups[meal] ?? []),
    );
    final burn = sumCalories(groups['运动'] ?? []);
    final base = row['base'] as int?, budget = row['budget'] as int?;
    final ledger = context.watch<Ledger>();
    final current = row['date'] == ledger.date;
    final saved = row['walk'] as Map?;
    final steps = current ? ledger.steps.count : saved?['count'] as int?;
    final partial = current
        ? ledger.steps.source == StepSource.sensor
        : saved?['source'] == 'sensor';
    final extra = current
        ? ledger.stepKcal
        : netWalking(saved?['credit'] as int? ?? 0, groups['运动'] ?? []);
    final actual = (base ?? 0) - intake + burn + extra;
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
            Text('摄入 $intake kcal　运动 +$burn kcal'),
            if (steps != null)
              Text('${partial ? "部分" : "记录"} $steps 步 · 净修正 +$extra kcal'),
            if (meals.any(groups.containsKey) && base != null && budget != null)
              Text(
                '估算缺口 $actual / 目标 ${base - budget} kcal · ${actual >= base - budget ? '已达成' : '未达成'}',
                style: TextStyle(color: c.primary),
              )
            else
              const Text('尚无完整的饮食记录，暂不计算达成情况。'),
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
              child: expanded && groups.isNotEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Column(
                        children: [
                          for (final category in categories)
                            if (groups.containsKey(category))
                              _LogGroup(category, groups[category]!),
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
