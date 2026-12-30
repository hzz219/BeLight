import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'domain.dart';
import 'ledger.dart';
import 'services/food_search_service.dart';

class ReusableMeals extends StatefulWidget {
  final String meal;
  final bool banner, busy;
  final void Function(MealLog, {required bool edit}) onReuse;

  const ReusableMeals({
    super.key,
    required this.meal,
    this.banner = false,
    required this.busy,
    required this.onReuse,
  });

  @override
  State<ReusableMeals> createState() => _ReusableMealsState();
}

class _ReusableMealsState extends State<ReusableMeals> {
  bool allMeals = false;
  String keyword = '';
  (int, String, String?)? loaded;
  late Future<List<MealLog>> records;

  Future<List<MealLog>> read(
    Ledger ledger,
    int owner,
    String day,
    String? filter,
  ) async {
    if (widget.banner) {
      final latest = await ledger.getLatestSameMeal(
        profileId: owner,
        mealType: widget.meal,
        currentLogicalDate: day,
      );
      return [if (latest != null) latest];
    }
    return ledger.getRecentReusableMeals(profileId: owner, mealType: filter);
  }

  @override
  Widget build(BuildContext context) {
    final (owner, day) = context.select((Ledger l) => (l.profile?.id, l.date));
    if (owner == null) return const SizedBox.shrink();
    final filter = allMeals ? null : widget.meal;
    final key = (owner, day, filter);
    if (loaded != key) {
      loaded = key;
      records = read(context.read<Ledger>(), owner, day, filter);
    }
    final results = FutureBuilder<List<MealLog>>(
      future: records,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return widget.banner
              ? const SizedBox.shrink()
              : const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return TextButton(
            onPressed: () => setState(() => loaded = null),
            child: const Text('历史记录读取失败，点击重试'),
          );
        }
        final rows = snapshot.requireData
            .where(
              (r) =>
                  r.profileId == owner && r.lastLogicalDate.compareTo(day) < 0,
            )
            .toList();
        if (widget.banner) {
          return rows.isEmpty ? const SizedBox.shrink() : card(rows.first, day);
        }
        final matches = keyword.isEmpty
            ? rows
            : FoodSearchService(keyword).rank(
                rows,
                namesOf: (row) => [
                  row.summary,
                  for (final item in row.items)
                    (item['name'] as String).split(' · ').first,
                ],
                useCountOf: (row) => row.repeatCount,
              );
        if (matches.isEmpty) {
          return Center(
            child: Text(keyword.isEmpty ? '近 30 天暂无可复用记录' : '没有匹配的食物'),
          );
        }
        return ListView.builder(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.only(bottom: 12),
          itemCount: matches.length,
          itemBuilder: (_, index) => card(matches[index], day),
        );
      },
    );
    if (widget.banner) return results;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '同日同餐已合并 · 点清单可微调，复用记入${widget.meal}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Wrap(
                spacing: 8,
                children: [
                  for (final all in [false, true])
                    ChoiceChip(
                      label: Text(all ? '全部餐次' : '仅看${widget.meal}'),
                      selected: allMeals == all,
                      showCheckmark: false,
                      shape: const StadiumBorder(),
                      visualDensity: VisualDensity.compact,
                      onSelected: widget.busy
                          ? null
                          : (_) => setState(() => allMeals = all),
                    ),
                ],
              ),
              TextField(
                onChanged: (s) => setState(() => keyword = s.trim()),
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 18),
                  hintText: '搜索历史食物',
                ),
              ),
            ],
          ),
        ),
        Expanded(child: results),
      ],
    );
  }

  Widget card(MealLog row, String day) {
    final c = Theme.of(context).colorScheme;
    final date = row.relativeDate(day);
    final energy = Text(
      '${row.totalKcal} kcal',
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.bold,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Material(
        color: widget.banner
            ? c.primaryContainer.withValues(alpha: .48)
            : const Color(0xfff5f7fa),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: widget.busy
                      ? null
                      : () => widget.onReuse(row, edit: true),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                widget.banner
                                    ? '$date${row.mealType}：${row.summary}'
                                    : row.summary,
                                maxLines: widget.banner ? 1 : 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                            const SizedBox(width: 6),
                            energy,
                          ],
                        ),
                        if (!widget.banner) ...[
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '$date · ${row.mealType}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.onSurfaceVariant,
                                ),
                              ),
                              if (row.repeatCount >= 2)
                                DecoratedBox(
                                  decoration: ShapeDecoration(
                                    shape: const StadiumBorder(),
                                    color: c.primaryContainer,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    child: Text(
                                      '吃过 ${row.repeatCount} 次',
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: c.onPrimaryContainer,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(48, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: widget.busy
                    ? null
                    : () => widget.onReuse(row, edit: false),
                child: const Text('复用'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
