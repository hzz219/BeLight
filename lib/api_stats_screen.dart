import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'database.dart';
import 'entry_sheet.dart' show confirm, friendly, notice;

final _integers = NumberFormat.decimalPattern('en_US');

String compactTokens(int count) {
  if (count < 1000) return count.toString();
  final million = count >= 999950;
  final value = (count / (million ? 1000000 : 1000)).toStringAsFixed(1);
  return '${value.replaceFirst(RegExp(r'\.0$'), '')}${million ? 'M' : 'k'}';
}

class ApiStatsScreen extends StatefulWidget {
  final LocalDb store;
  const ApiStatsScreen({super.key, required this.store});

  @override
  State<ApiStatsScreen> createState() => _ApiStatsScreenState();
}

class _ApiStatsScreenState extends State<ApiStatsScreen> {
  late Future<ApiStats> data = widget.store.apis.stats();
  bool cumulative = false, clearing = false;

  Future<void> refresh() async {
    final future = widget.store.apis.stats();
    setState(() => data = future);
    // FutureBuilder displays any read failure with a retry button.
    try {
      await future;
    } catch (_) {}
  }

  Future<void> clear() async {
    if (clearing ||
        !await confirm(
          context,
          '清空统计记录？',
          '清除所有接口的请求与 Token 用量记录。接口配置和记账历史会保留。',
          '清空记录',
        )) {
      return;
    }
    if (!mounted) return;
    setState(() => clearing = true);
    try {
      await widget.store.apis.clearUsage();
      if (mounted) await refresh();
    } catch (e) {
      if (mounted) notice(context, '清空失败：${friendly(e)}');
    } finally {
      if (mounted) setState(() => clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('API 流量统计')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: FutureBuilder<ApiStats>(
              future: data,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('读取用量失败：${friendly(snapshot.error!)}'),
                      OutlinedButton(
                        onPressed: refresh,
                        child: const Text('重试'),
                      ),
                    ],
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final stats = snapshot.requireData;
                int amount(ApiProviderUsage provider) =>
                    cumulative ? provider.totalTokens : provider.todayTokens;
                final ranked = [...stats.providers]
                  ..sort((a, b) {
                    final cmp = amount(b).compareTo(amount(a));
                    return cmp == 0 ? a.name.compareTo(b.name) : cmp;
                  });
                final total = cumulative
                    ? stats.totalTokens
                    : stats.todayTokens;
                return RefreshIndicator(
                  onRefresh: refresh,
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('今日总消耗 · tokens'),
                            Text(
                              _integers.format(stats.todayTokens),
                              style: theme.textTheme.headlineMedium?.copyWith(
                                color: theme.colorScheme.primary,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const Divider(height: 24),
                            Wrap(
                              spacing: 20,
                              runSpacing: 6,
                              children: [
                                Text(
                                  '历史累计 ${_integers.format(stats.totalTokens)} tokens',
                                ),
                                Text('今日请求 ${stats.todayRequests} 次'),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      _DailyChart(days: stats.days),
                      const SizedBox(height: 20),
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        runSpacing: 6,
                        children: [
                          Text(
                            '各 API 用量排行',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          SegmentedButton<bool>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment(value: false, label: Text('今日')),
                              ButtonSegment(value: true, label: Text('累计')),
                            ],
                            selected: {cumulative},
                            onSelectionChanged: (s) =>
                                setState(() => cumulative = s.first),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (ranked.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text('暂无 API 用量记录'),
                        ),
                      for (final p in ranked)
                        Card(
                          elevation: 0,
                          color: theme.colorScheme.surface,
                          margin: const EdgeInsets.only(bottom: 10),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  p.name,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                Text(
                                  p.modelName,
                                  style: theme.textTheme.bodySmall,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  '${cumulative ? '累计' : '今日'}用量占比 ${total == 0 ? 0 : (amount(p) * 100 / total).round()}%',
                                ),
                                const SizedBox(height: 6),
                                LinearProgressIndicator(
                                  value: total == 0 ? 0 : amount(p) / total,
                                  borderRadius: BorderRadius.circular(4),
                                  minHeight: 6,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  '今日 ${_integers.format(p.todayTokens)} tokens · ${p.todayRequests} 次请求',
                                ),
                                Text(
                                  '输入 ${_integers.format(p.todayPrompt)}  /  输出 ${_integers.format(p.todayCompletion)}',
                                  style: theme.textTheme.bodySmall,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '累计 ${_integers.format(p.totalTokens)} tokens · ${p.totalRequests} 次请求',
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: 8),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                        onPressed: clearing ? null : clear,
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('清空统计记录'),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _DailyChart extends StatefulWidget {
  final Map<String, int> days;
  const _DailyChart({required this.days});
  @override
  State<_DailyChart> createState() => _DailyChartState();
}

class _DailyChartState extends State<_DailyChart> {
  String? selected;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), days = widget.days;
    final active = days.containsKey(selected) ? selected! : days.keys.last;
    final peak = days.values.fold(1, math.max);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '近 7 天用量',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '$active · ${_integers.format(days[active])} tokens',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (final day in days.entries)
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: active == day.key,
                    label: '${day.key}，${day.value} tokens',
                    child: InkWell(
                      onTap: () => setState(() => selected = day.key),
                      child: ExcludeSemantics(
                        child: Column(
                          children: [
                            SizedBox(
                              height: 80,
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: Container(
                                  width: 16,
                                  height: day.value == 0
                                      ? 1
                                      : math.max(3, 80 * day.value / peak),
                                  decoration: BoxDecoration(
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(5),
                                    ),
                                    color: theme.colorScheme.primary.withValues(
                                      alpha: day.key == active ? 1 : .36,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                day.key.substring(5).replaceFirst('-', '/'),
                                style: theme.textTheme.labelSmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
