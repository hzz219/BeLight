import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'ledger.dart';

Future<T?> scopedSheet<T>(BuildContext context, Widget body) {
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

Future<void> showTableBudget(
  BuildContext context,
  Ledger ledger,
) => scopedSheet<void>(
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
