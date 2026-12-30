import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'domain.dart';
import 'ledger.dart';
import 'meal_history.dart';

Future<String?> showTableResult(
  BuildContext context,
  String meal, {
  required Future<void> Function(BuildContext, {String? meal}) capture,
  required Future<void> Function(BuildContext, TableMeal) retry,
}) => _TablePanelState.scopedSheet<String>(
  context,
  Builder(
    builder: (sheet) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TablePanel(
          initialMeal: meal,
          recordsOnly: true,
          capture: capture,
          retry: retry,
          openEntry: (category) => Navigator.pop(sheet, category),
        ),
        TextButton(
          onPressed: () => Navigator.pop(sheet),
          child: const Text('完成'),
        ),
      ],
    ),
  ),
);

/// Keeps only the selected slot locally. Nutrition, photos and pending work
/// belong to the ledger, including when the user leaves the camera.
class TablePanel extends StatefulWidget {
  const TablePanel({
    super.key,
    required this.capture,
    this.captureOptions,
    this.recordsOnly = false,
    this.initialMeal,
    required this.retry,
    required this.openEntry,
  });

  final bool recordsOnly;
  final String? initialMeal;
  final Future<void> Function(BuildContext, {String? meal}) capture;
  final Future<void> Function(BuildContext, {String? meal})? captureOptions;
  final Future<void> Function(BuildContext, TableMeal) retry;
  final ValueChanged<String> openEntry;

  @override
  State<TablePanel> createState() => _TablePanelState();
}

class _TablePanelState extends State<TablePanel> {
  String? selected;
  bool saving = false;
  static const slots = ['早餐', '午餐', '晚餐'];

  Future<void> run(Future<void> Function() action) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('操作未完成，请查看这餐的记录后重试。')));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  // Bottom sheets live above the dashboard route. Invalidate their contents
  // immediately if the ledger changes person or crosses its 04:00 boundary.
  Future<T?> sheet<T>(Widget body) => scopedSheet<T>(context, body);
  static Future<T?> scopedSheet<T>(BuildContext context, Widget body) {
    final ledger = context.read<Ledger>();
    final owner = ledger.profile!.id;
    final day = ledger.date, session = ledger.session;
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => ListenableBuilder(
        listenable: ledger,
        builder: (context, child) {
          if (ledger.profile?.id != owner ||
              ledger.date != day ||
              ledger.session != session) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (ctx.mounted && ModalRoute.of(ctx)?.isCurrent == true) {
                Navigator.pop(ctx);
              }
            });
            return const SizedBox.shrink();
          }
          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: child,
            ),
          );
        },
        child: body,
      ),
    );
  }

  Future<void> bases(Ledger ledger, TableMeal table) async {
    final result = await sheet<_BasisChoice>(
      _BasisPicker(table, ledger.tableBases(table.meal)),
    );
    if (result == null || !mounted || !current(ledger, table)) return;
    await ledger.setTableBasis(table.meal, result.basis);
  }

  bool current(Ledger ledger, TableMeal table) =>
      ledger.profile?.id == table.owner &&
      ledger.date == table.day &&
      ledger.tableFor(table.meal)?.token == table.token;

  Future<void> manage(Ledger ledger, TableMeal table) async {
    final action = await sheet<Object>(_MealOptions(table));
    if (action == null || !mounted || !current(ledger, table)) return;
    switch (action) {
      case TableAmount amount:
        await ledger.adjustTable(table, amount);
      case _Option.reference:
        await bases(ledger, table);
      case _Option.replace:
        await widget.capture(context, meal: table.meal);
      case _Option.retry:
        await widget.retry(context, table);
      case _Option.undo:
        final confirmed = await sheet<bool>(
          Builder(
            builder: (ctx) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '撤销这桌${table.meal}？',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 10),
                Text('移除这条合餐记录${table.hasPhoto ? '和照片' : ''}，保留个人账目和日常餐设置。'),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('保留这桌'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('确认撤销'),
                ),
              ],
            ),
          ),
        );
        if (confirmed == true && mounted && current(ledger, table)) {
          await ledger.undoTable(table);
        }
      case _Option.record:
        widget.openEntry(table.meal);
      case _Option.extra:
        widget.openEntry('加餐');
    }
  }

  Future<void> chooseSlot(Ledger ledger, String slot) async {
    final owner = ledger.profile!.id;
    final day = ledger.date;
    final result = await sheet<String>(
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '拍整桌 · ${ledger.profile!.name}',
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            const Text('每天凌晨 4 点换日。同一餐换照片会替换原图。'),
            for (final name in slots)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(name),
                subtitle: Text(
                  ledger.tableFor(name) != null
                      ? '查看这桌记录'
                      : hasMainMeal(name, ledger.forMeal(name))
                      ? '已记个人餐，只给建议'
                      : name == ledger.tableSlot
                      ? '当前餐次'
                      : '可拍整桌',
                ),
                trailing: name == slot ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(ctx, name),
              ),
          ],
        ),
      ),
    );
    if (result == null ||
        !mounted ||
        ledger.profile?.id != owner ||
        ledger.date != day) {
      return;
    }
    setState(() => selected = result);
  }

  @override
  Widget build(BuildContext context) {
    final ledger = context.watch<Ledger>();
    final c = Theme.of(context).colorScheme;
    final preferred = selected ?? widget.initialMeal ?? ledger.tableSlot;
    final slot =
        widget.recordsOnly &&
            ledger.tableFor(preferred) == null &&
            ledger.tableMeals.isNotEmpty &&
            widget.initialMeal == null
        ? ledger.tableMeals.first.meal
        : preferred;
    final table = ledger.tableFor(slot);
    if (widget.recordsOnly && table == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context);
        }
      });
      return const SizedBox.shrink();
    }
    final other = ledger.tableMeals.where(
      (row) => row.meal != slot && row.hasPhoto,
    );
    final known = hasMainMeal(slot, ledger.forMeal(slot));
    final slotButton = TextButton(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 10),
      ),
      onPressed: saving ? null : () => run(() => chooseSlot(ledger, slot)),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [Text(slot), const Icon(Icons.expand_more, size: 19)],
      ),
    );
    final capture = FilledButton.icon(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      onPressed: saving
          ? null
          : () => run(() => widget.capture(context, meal: slot)),
      icon: const Icon(Icons.camera_alt_outlined),
      label: Text(
        '拍整桌',
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      ),
    );
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (table == null)
                  Expanded(child: capture)
                else
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        '${ledger.profile!.name} · 已记下',
                        style: TextStyle(
                          color: c.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                if (widget.recordsOnly) Text(slot) else slotButton,
                if (!widget.recordsOnly && widget.captureOptions != null)
                  IconButton(
                    onPressed: saving
                        ? null
                        : () => run(
                            () => widget.captureOptions!(context, meal: slot),
                          ),
                    tooltip: '相册与仅本机选项',
                    icon: const Icon(Icons.photo_library_outlined),
                    color: c.primary,
                  ),
              ],
            ),
            if (table == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 7, 6, 2),
                child: Text(
                  '${ledger.profile!.name} · ${known ? '已记个人$slot，只给建议' : '家人一起吃，拍一次就能开饭'}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              )
            else ...[
              Semantics(liveRegion: true, child: _Summary(table)),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.tonal(
                    onPressed: saving
                        ? null
                        : () => run(() => manage(ledger, table)),
                    child: Text(
                      table.covered
                          ? '管理记录'
                          : table.kcal != null
                          ? '调整整餐'
                          : '这顿怎么记',
                    ),
                  ),
                  if (widget.recordsOnly && !table.covered)
                    TextButton(
                      onPressed: saving ? null : () => widget.openEntry(slot),
                      child: const Text('记录我的份量'),
                    ),
                  if (table.hasPhoto &&
                      (table.status == 'failed' || table.status == 'local'))
                    TextButton(
                      onPressed: saving
                          ? null
                          : () => run(() => widget.retry(context, table)),
                      child: Text(table.status == 'failed' ? '原图重试' : '识别原图'),
                    )
                  else if (!table.covered &&
                      table.kcal == null &&
                      table.status == 'ready' &&
                      table.amount != TableAmount.recordOnly &&
                      table.source.isEmpty)
                    TextButton(
                      onPressed: saving
                          ? null
                          : () => run(() => bases(ledger, table)),
                      child: const Text('选日常餐'),
                    )
                  else if (!widget.recordsOnly)
                    TextButton(
                      onPressed: saving
                          ? null
                          : () =>
                                run(() => widget.capture(context, meal: slot)),
                      child: Text(table.hasPhoto ? '换照片' : '补拍整桌'),
                    ),
                ],
              ),
            ],
            if (other.isNotEmpty)
              Wrap(
                children: [
                  for (final row in other)
                    TextButton(
                      onPressed: saving
                          ? null
                          : () => setState(() => selected = row.meal),
                      child: Text(
                        '${row.meal} · ${row.kcal != null ? '暂估 ${row.kcal} kcal' : '查看记录'}',
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary(this.table);
  final TableMeal table;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final t = table;
    final status = switch (t.status) {
      'pending' => '正在识别，可以先开饭',
      'failed' => t.hasPhoto ? '未能识别，已保留照片' : '未能识别，原图不可用，可补拍',
      'ready' => t.dishes.join('、'),
      _ => t.hasPhoto ? '照片仅保存在本机' : '仅本地记录',
    };
    final portion = switch (t.amount) {
      TableAmount.more => '比平时多 · ',
      TableAmount.less => '比平时少 · ',
      _ => '',
    };
    final explanation = t.covered
        ? '已记个人餐，这桌不重复扣减。'
        : t.amount == TableAmount.recordOnly
        ? '只留记录，未计热量。'
        : t.kcal == null
        ? (t.status == 'ready' && t.source.isNotEmpty
              ? '这桌情况不确定，未计热量。'
              : '个人份量未知，未计热量。')
        : '';
    final basis = t.basisId.startsWith('example:') || t.source.startsWith('通用')
        ? '通用估算'
        : t.basisId == 'auto'
        ? '参考近期${t.meal}'
        : '自选日常餐';
    final accent = TextStyle(color: c.primary, fontWeight: FontWeight.w700);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t.advice,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 17,
              height: 1.4,
            ),
          ),
          if (status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                status,
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          const SizedBox(height: 8),
          if (t.kcal == null)
            Text(explanation, style: accent)
          else ...[
            Wrap(
              spacing: 12,
              children: [
                Text('约 ${t.low}–${t.high}\u00a0kcal', style: accent),
                Text('暂估 ${t.kcal}\u00a0kcal', style: accent),
              ],
            ),
            if (t.recordedKcal > 0) Text(t.creditLabel),
            Text(
              '$portion${t.stapleLabel} · $basis',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

enum _Option { reference, replace, retry, undo, record, extra }

class _MealOptions extends StatelessWidget {
  const _MealOptions(this.table);
  final TableMeal table;
  @override
  Widget build(BuildContext context) {
    final t = table;
    Widget option(Object value, String title, IconData icon, {String? hint}) =>
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(icon),
          title: Text(title),
          subtitle: hint == null ? null : Text(hint),
          selected: t.amount == value,
          trailing: t.amount == value ? const Icon(Icons.check) : null,
          onTap: () => Navigator.pop(context, value),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${t.meal}合餐',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            TextButton.icon(
              icon: const Icon(Icons.undo),
              label: const Text('撤销这桌'),
              onPressed: () => Navigator.pop(context, _Option.undo),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (!t.covered) ...[
          Text(
            t.kcal != null ? '和平常比，这顿吃了多少？只调整本餐暂估。' : '整桌照片无法判断个人份量，可另记自己吃的食物。',
          ),
          if (t.kcal != null ||
              (t.amount == TableAmount.recordOnly && t.canEstimate)) ...[
            if (t.kcal != null)
              option(TableAmount.less, '比平时少', Icons.remove_circle_outline),
            option(
              TableAmount.usual,
              t.kcal == null ? '恢复自动暂估' : '和平时差不多',
              Icons.restaurant_outlined,
              hint: t.kcal == null ? '识别和参考都可靠时才会暂估' : null,
            ),
            if (t.kcal != null)
              option(TableAmount.more, '比平时多', Icons.add_circle_outline),
          ],
          option(
            TableAmount.recordOnly,
            '只留记录',
            Icons.notes_outlined,
            hint: '不计这顿的热量',
          ),
          option(
            _Option.reference,
            '选择或更换日常餐',
            Icons.edit_outlined,
            hint: '作为以后${t.meal}的参考',
          ),
          const Divider(),
          option(
            _Option.record,
            '记录个人餐',
            Icons.person_outline,
            hint: '确认整顿后，取代这餐暂估',
          ),
          option(
            _Option.extra,
            '另记加饭或饮料',
            Icons.local_drink_outlined,
            hint: '记到加餐，只填平常主食以外的部分',
          ),
        ] else
          const Text('已有个人记录。这桌只提供建议，不会再次扣减。'),
        if (t.hasPhoto && t.status != 'pending')
          option(
            _Option.retry,
            t.status == 'local' ? '识别原图' : '原图重试',
            Icons.refresh,
          ),
        option(
          _Option.replace,
          t.hasPhoto ? '换照片' : '补拍整桌',
          Icons.photo_camera_outlined,
          hint: '更新这条合餐记录',
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('返回'),
        ),
      ],
    );
  }
}

class _BasisChoice {
  const _BasisChoice(this.basis);
  final TableBasis? basis;
}

class _BasisPicker extends StatelessWidget {
  const _BasisPicker(this.table, this.future);
  final TableMeal table;
  final Future<List<TableBasis>> future;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('我的日常${table.meal}', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text('选一顿和平时接近、已经记全的餐。用于今天和以后的${table.meal}，随时能换。没认清时仍只留记录。'),
        FutureBuilder<List<TableBasis>>(
          future: future,
          builder: (ctx, snapshot) {
            if (snapshot.hasError) return const Text('暂时读不到参考餐，稍后可再试。');
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final rows = snapshot.requireData;
            final choices = [
              for (final row in rows)
                if (table.meal == '早餐' || row.id != 'example:egg') row,
              if (table.meal != '早餐')
                ...rows.where((row) => row.id == 'example:egg'),
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final generic in [false, true])
                  if (rows.any((r) => r.generic == generic)) ...[
                    const SizedBox(height: 16),
                    Text(
                      generic ? '通用估算 · 误差可能较大' : '从旧账选 · 只选你记全的整餐',
                      style: TextStyle(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    for (final row in choices.where(
                      (r) => r.generic == generic,
                    ))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(switch (row.id) {
                          'example:fish' => '家常饭菜 · 较少',
                          'example:beef' => '家常饭菜 · 适中',
                          'example:chicken' => '家常饭菜 · 较多',
                          'example:egg' => '面包配蛋奶',
                          _ => row.label,
                        }),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (generic && row.id.startsWith('example:'))
                              Text(row.label),
                            Text(
                              '${generic ? '约' : '整餐'} ${row.kcal}\u00a0kcal',
                            ),
                          ],
                        ),
                        selected: table.basisId == row.id,
                        trailing: table.basisId == row.id
                            ? const Icon(Icons.check)
                            : null,
                        onTap: () => Navigator.pop(context, _BasisChoice(row)),
                      ),
                  ],
              ],
            );
          },
        ),
        const Divider(),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('恢复自动参考'),
          subtitle: const Text('取消指定日常餐，个人记录不足时不估算'),
          onTap: () => Navigator.pop(context, const _BasisChoice(null)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('暂不更改'),
        ),
      ],
    );
  }
}

Future<void> showTableBudget(
  BuildContext context,
  Ledger ledger,
) => _TablePanelState.scopedSheet<void>(
  context,
  ListenableBuilder(
    listenable: ledger,
    builder: (ctx, _) {
      final theme = Theme.of(ctx);
      if (ledger.profile == null) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('预算与暂估明细', style: theme.textTheme.titleLarge),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            children: [
              Text('今日预算 ${ledger.todayBudget}\u00a0kcal'),
              Text('已记录 ${ledger.eaten}\u00a0kcal'),
            ],
          ),
          Text('未计暂估时余额 ${ledger.remainingKcal}\u00a0kcal'),
          for (final row in ledger.tableMeals.where((t) => t.kcal != null)) ...[
            const Divider(height: 24),
            Text(
              '${row.meal}暂估 ${row.kcal}\u00a0kcal',
              style: theme.textTheme.titleMedium,
            ),
            if (row.dishes.isNotEmpty) Text(row.dishes.join('、')),
            Text('${row.stapleLabel} · ${row.source}'),
            if (row.recordedKcal > 0) Text(row.creditLabel),
          ],
          const Divider(height: 24),
          if (ledger.tableMeals.where((row) => row.kcal != null).length > 1)
            Text('暂估合计 ${ledger.estimatedKcal}\u00a0kcal'),
          Text(
            '含暂估${ledger.previewRemaining < 0 ? '超出' : '剩余'}约 ${ledger.previewRemaining.abs()}\u00a0kcal',
            style: theme.textTheme.titleMedium,
          ),
          const Text('暂估不会自动转为正式摄入。'),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  ),
);
