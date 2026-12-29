import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'about.dart';
import 'services/update_service.dart';
import 'ai.dart';
import 'api_provider_form.dart';
import 'api_stats_screen.dart';
import 'database.dart';
import 'entry_sheet.dart';
import 'ledger.dart';
import 'profiles.dart';
import 'steps.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const files = MethodChannel('pure_deficit/documents');
  List<ApiProvider> providers = [];
  ApiStats? stats;
  final testResults = <String, String>{};
  String? testing, error;
  bool busy = false;
  LocalDb get store => context.read<Ledger>().store;

  @override
  void initState() {
    super.initState();
    run(load);
  }

  Future<void> load() async {
    final apis = store.apis;
    final saved = await apis.list(), usage = await apis.stats();
    if (mounted) {
      setState(() {
        providers = saved;
        stats = usage;
      });
    }
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await operation();
    } catch (e) {
      if (mounted) setState(() => error = friendly(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // A slow sensor must not prevent switching profiles or disabling steps.
  Future<void> selectSteps(StepSource? source) async {
    try {
      await context.read<Ledger>().steps.select(source);
    } catch (e) {
      if (mounted) notice(context, friendly(e));
    }
  }

  Future<void> edit([ApiProvider? provider]) async {
    final db = store;
    final key = provider == null ? '' : await db.apis.keyFor(provider.id);
    if (!mounted) return;
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ApiProviderForm(store: db, provider: provider, initialKey: key),
      ),
    );
    if (mounted && changed == true) {
      testResults.remove(provider?.id);
      await load();
    }
  }

  Future<void> activateProvider(ApiProvider p) async {
    await store.apis.activate(p.id);
    if (mounted) await load();
  }

  Future<void> remove(ApiProvider p) async {
    var message = '删除「${p.name}」及其保存在本机的密钥。';
    if (p.isActive) {
      final next = providers
          .where((provider) => provider.id != p.id)
          .firstOrNull;
      message += next == null ? '删除后可添加新的 AI 接口。' : '「${next.name}」将成为当前启用的接口。';
    }
    if (!await confirm(context, '删除 API？', message, '删除')) return;
    if (!mounted) return;
    await store.apis.remove(p.id);
    if (mounted) {
      testResults.remove(p.id);
      await load();
    }
  }

  Future<void> test(ApiProvider p) async {
    setState(() => testing = p.id);
    final elapsed = Stopwatch()..start();
    try {
      final ms = await AiService.testProvider(store, p.id);
      testResults[p.id] = '连接成功 · $ms ms';
    } catch (e) {
      testResults[p.id] =
          '连接失败 · ${elapsed.elapsedMilliseconds} ms\n${friendly(e)}';
    } finally {
      if (mounted) {
        setState(() => testing = null);
        await load();
      }
    }
  }

  Future<void> openStats() async {
    final db = store;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ApiStatsScreen(store: db)),
    );
    if (mounted) await load();
  }

  Future<void> export() async {
    final result = await files.invokeMethod<bool>('export', {
      'text': await store.exportJson(),
    });
    if (result == true && mounted) notice(context, '已导出 JSON 备份');
  }

  Future<void> restore() async {
    final ledger = context.read<Ledger>();
    final raw = await files.invokeMethod<String>('import');
    if (raw == null || !mounted) return;
    if (!await confirm(context, '恢复本地备份', '恢复后，备份中的角色、体重和记录将替换当前数据。', '恢复')) {
      return;
    }
    await ledger.store.importJson(raw);
    ledger.steps.reset();
    await ledger.reload();
    if (mounted) {
      await load();
      if (mounted) notice(context, '备份已恢复');
    }
  }

  Widget group(String title, List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(24),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        for (final child in children) ...[const SizedBox(height: 12), child],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final ledger = context.watch<Ledger>();
    final theme = Theme.of(context), colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('设置'),
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AboutPage()),
            ),
            icon: const Icon(Icons.info_outline),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('关于'),
                if (context.watch<UpdateService?>()?.unread == true) ...[
                  const SizedBox(width: 5),
                  const Badge(
                    smallSize: 8,
                    backgroundColor: Colors.red,
                    label: null,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: RefreshIndicator(
              onRefresh: () => run(load),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  if (error != null)
                    ListTile(
                      title: Text(
                        '读取或更新设置失败：$error',
                        style: TextStyle(color: colors.error),
                      ),
                      trailing: TextButton(
                        onPressed: busy ? null : () => run(load),
                        child: const Text('重新加载'),
                      ),
                    ),
                  if (ledger.profile != null)
                    group('当前角色', [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.person_outline),
                        title: Text(ledger.profile!.name),
                        trailing: const Icon(Icons.chevron_right),
                        subtitle: const Text('切换、创建或编辑角色'),
                        onTap: busy
                            ? null
                            : () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => const ProfileList(),
                                ),
                              ),
                      ),
                    ]),
                  if (ledger.profile != null)
                    group('步数与热量', [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        secondary: const Icon(Icons.directions_walk),
                        title: const Text('按步数调整热量'),
                        subtitle: Text(
                          ledger.steps.source == null
                              ? '仅当前角色。开启后从 Health Connect 读取步数，仅保存在本机。'
                              : '本角色 · 仅存本机\n每天 04:00 换日',
                        ),
                        value: ledger.steps.source != null,
                        onChanged: busy
                            ? null
                            : (v) => selectSteps(v ? StepSource.health : null),
                      ),
                      if (ledger.steps.source != null) ...[
                        SegmentedButton<StepSource>(
                          segments: const [
                            ButtonSegment(
                              value: StepSource.health,
                              label: Text('Health Connect'),
                            ),
                            ButtonSegment(
                              value: StepSource.sensor,
                              label: Text('手机计步器'),
                            ),
                          ],
                          selected: {ledger.steps.source!},
                          onSelectionChanged: busy
                              ? null
                              : (s) => selectSteps(s.single),
                        ),
                        if (ledger.steps.connected)
                          Text(
                            ledger.steps.source == StepSource.sensor
                                ? '已连接手机计步器'
                                : '已连接 Health Connect',
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: colors.primary,
                            ),
                          ),
                        Text(
                          ledger.steps.summary(
                            ledger.profile!,
                            ledger.stepKcal,
                          ),
                          style: theme.textTheme.titleSmall,
                        ),
                        if (ledger.steps.source == StepSource.sensor)
                          const Text('仅统计同日两次读数间的差值，可能少计。换日或重启后重新计步。'),
                        Text(
                          '日常活动已含 ${formatSteps(includedSteps(ledger.profile!))} 步。超出部分扣除可能重叠的手记运动后，每天最多计入 450 kcal。',
                        ),
                        const Text('关闭会清除当日步数。可在系统设置中撤销权限。'),
                        TextButton.icon(
                          onPressed: ledger.steps.busy
                              ? null
                              : () => ledger.steps.refresh(ask: true),
                          icon: const Icon(Icons.refresh),
                          label: Text(
                            ledger.steps.needsPermission ? '重新授权' : '刷新步数',
                          ),
                        ),
                      ],
                    ]),
                  Card(
                    color: colors.primaryContainer,
                    elevation: 0,
                    margin: const EdgeInsets.only(bottom: 12),
                    child: ListTile(
                      leading: Icon(
                        Icons.bar_chart_rounded,
                        color: colors.primary,
                      ),
                      title: const Text('API 流量统计'),
                      subtitle: Text(
                        stats == null
                            ? '正在读取用量…'
                            : '全平台今日消耗 ${compactTokens(stats!.todayTokens)} tokens',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: busy ? null : () => run(openStats),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'AI 接口管理',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: busy ? null : () => run(edit),
                        icon: const Icon(Icons.add),
                        label: const Text('添加 API'),
                      ),
                    ],
                  ),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text(
                      'AI 分析会将本次描述、所选照片和当日状态发给当前启用的接口。',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                  if (busy && stats == null) const LinearProgressIndicator(),
                  if (stats != null && providers.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 16),
                      child: Text('尚未添加 API。手动记账可离线使用。'),
                    ),
                  for (final p in providers)
                    providerCard(
                      p,
                      stats?.providers
                          .where((usage) => usage.id == p.id)
                          .firstOrNull,
                    ),
                  group('本地备份', [
                    const Text(
                      'JSON 备份包含所有角色和记录。API Key 单独保存在设备安全存储中。',
                      style: TextStyle(fontSize: 13),
                    ),
                    Wrap(
                      alignment: WrapAlignment.spaceEvenly,
                      spacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: busy ? null : () => run(export),
                          icon: const Icon(Icons.file_upload_outlined),
                          label: const Text('导出备份'),
                        ),
                        OutlinedButton.icon(
                          onPressed: busy ? null : () => run(restore),
                          icon: const Icon(Icons.file_download_outlined),
                          label: const Text('导入备份'),
                        ),
                      ],
                    ),
                  ]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget providerCard(ApiProvider p, ApiProviderUsage? usage) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final switchProvider = p.isActive || busy
        ? null
        : () => run(() => activateProvider(p));
    return Card(
      key: ValueKey(p.id),
      elevation: 0,
      color: colors.surface,
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: p.isActive ? colors.primary : colors.outlineVariant,
          width: p.isActive ? 1.6 : 1,
        ),
      ),
      child: InkWell(
        onTap: switchProvider,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      p.name,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (p.isActive)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        '当前启用',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.primary,
                        ),
                      ),
                    )
                  else
                    TextButton(
                      onPressed: switchProvider,
                      child: const Text('启用'),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(p.modelName, style: theme.textTheme.bodyMedium),
              Text(_maskedBase(p.baseUrl), style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: colors.primaryContainer.withValues(alpha: .55),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  children: [
                    Text(
                      '今日消耗 ${compactTokens(usage?.todayTokens ?? 0)} tokens',
                      style: theme.textTheme.labelMedium,
                    ),
                    Text(
                      '累计消耗 ${compactTokens(usage?.totalTokens ?? 0)} tokens',
                      style: theme.textTheme.labelMedium,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 4,
                children: [
                  TextButton.icon(
                    onPressed: busy ? null : () => run(() => test(p)),
                    icon: const Icon(Icons.bolt_outlined, size: 16),
                    label: Text(testing == p.id ? '测试中…' : '测试连接'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => run(() => edit(p)),
                    child: const Text('编辑'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => run(() => remove(p)),
                    child: Text('删除', style: TextStyle(color: colors.error)),
                  ),
                ],
              ),
              if (testResults.containsKey(p.id) && testing != p.id)
                Text(testResults[p.id]!, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}

String _maskedBase(String base) {
  final uri = Uri.tryParse(base), host = uri?.host ?? '';
  if (uri == null || host.isEmpty) return '•••';
  final labels = host.split('.');
  final first = labels.first;
  final prefix = first.substring(0, first.length.clamp(0, 3));
  final suffix = labels.length > 1 ? '.${labels.last}' : '';
  return '${uri.scheme}://$prefix•••$suffix${uri.path.isEmpty ? '' : '/…'}';
}
