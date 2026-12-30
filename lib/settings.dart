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
import 'step_sources.dart';
import 'step_entry.dart';
import 'table_capture.dart';

class SettingsPage extends StatefulWidget {
  final bool stepsOnly;
  const SettingsPage({super.key, this.stepsOnly = false});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const files = MethodChannel('pure_deficit/documents');
  List<ApiProvider> providers = [];
  ApiStats? stats;
  AiDestination? tableDest;
  int? permissionOwner;
  int permissionSession = 0;
  bool tableEnabled = false, oldGrant = false;
  final testResults = <String, String>{};
  String? testing, error;
  bool busy = false;
  LocalDb get store => context.read<Ledger>().store;

  @override
  void initState() {
    super.initState();
    if (!widget.stepsOnly) run(load);
  }

  Future<void> load() async {
    final owner = context.read<Ledger>().profile?.id,
        session = context.read<Ledger>().session;
    final db = store;
    final apis = db.apis;
    final saved = await apis.list(), usage = await apis.stats();
    final dest = owner == null ? null : await AiDestination.current(db);
    final enabled =
        dest != null &&
        await TablePermission.allowed(owner!, dest, session: session);
    final stale =
        owner != null &&
        !enabled &&
        await TablePermission.hasGrant(owner, session: session);
    if (mounted) {
      setState(() {
        oldGrant = stale;
        permissionOwner = owner;
        permissionSession = session;
        tableEnabled = enabled;
        tableDest = dest;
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
    final key = provider == null
        ? ''
        : await db.apis.keyFor(provider.id, baseUrl: provider.baseUrl);
    if (!mounted) return;
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ApiProviderForm(
          store: db,
          provider: provider,
          initialKey: key,
          firstProvider: provider == null && providers.isEmpty,
        ),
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
    if (result == true && mounted) notice(context, '已导出 JSON 备份，不含 API Key');
  }

  Future<void> restore() async {
    final ledger = context.read<Ledger>();
    final raw = await files.invokeMethod<String>('import');
    if (raw == null || !mounted) return;
    if (!await confirm(
      context,
      '恢复本地备份',
      '角色、体重和记录将被替换。本机 API 配置和密钥保留，新设备需重新填写 API Key。',
      '恢复',
    )) {
      return;
    }
    await TablePermission.resetAll();
    await ledger.steps.stopContinuous();
    await ledger.store.importJson(raw);
    clearComposerInputs(ledger);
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

  Widget stepGroup(
    Ledger ledger,
    ThemeData theme,
    ColorScheme colors,
  ) => group('步数与热量', [
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      secondary: const Icon(Icons.directions_walk),
      title: const Text('按步数调整热量'),
      subtitle: Text(
        ledger.steps.manual
            ? '本角色 · 补录至次日 04:00，关闭将清除当日步数'
            : ledger.steps.source == null
            ? '仅当前角色。选择来源后，打开轻缺口时读取已有记录。'
            : '仅本角色 · 04:00 换日\n关闭清除本日步数',
      ),
      value: ledger.steps.active || ledger.steps.connecting,
      onChanged: busy
          ? null
          : (v) => v ? chooseRecords(context, ledger) : selectSteps(null),
    ),
    if (ledger.steps.connecting) const Text('正在读取，关闭可取消'),
    for (final external in [false, true])
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(external ? Icons.watch_outlined : Icons.phone_android),
        title: Text(external ? '外接设备' : '手机步数'),
        subtitle: Text(external ? '手表或手环 · 通过配套应用同步' : '读取本机已有记录'),
        trailing: Icon(
          ledger.steps.source != null &&
                  !ledger.steps.manual &&
                  external ==
                      (ledger.steps.source == StepSource.health ||
                          ledger.steps.source == StepSource.notification)
              ? Icons.check_circle
              : Icons.chevron_right,
        ),
        onTap: busy || ledger.steps.connecting
            ? null
            : () => chooseRecords(context, ledger, external: external),
      ),
    TextButton.icon(
      onPressed: busy ? null : () => editStepTotal(context, ledger),
      icon: const Icon(Icons.edit_outlined),
      label: Text(ledger.steps.manual ? '更新或撤销补录' : '补录步数 · 手填或选截图'),
    ),
    if (ledger.steps.notifications != null) ...[
      const Text('仅在前台查看所选应用的步数通知。关闭后请另行撤销系统授权。'),
      TextButton(
        onPressed: () => manageNotificationAccess(context),
        child: Text(ledger.steps.needsPermission ? '前往授权通知使用权' : '管理或撤销通知使用权'),
      ),
    ],
    if (ledger.steps.source != null) ...[
      if (ledger.steps.manual) const Text('读到新来源总数后才会替换补录。'),
      if (ledger.steps.legacy) const Text('旧版手机计步器只显示起点后的增量，无法还原全天步数。'),
      if (ledger.steps.continuous || ledger.steps.starting)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('连续计步'),
          subtitle: const Text('旧版计步正在运行，可在此停止。'),
          value: true,
          onChanged: (_) => ledger.steps.setContinuous(false),
        ),
      if (ledger.steps.serviceNote != null) Text(ledger.steps.serviceNote!),
    ],
    if (ledger.steps.active) ...[
      if (ledger.steps.connected && !ledger.steps.manual)
        Text(
          (ledger.steps.source == StepSource.sensor ||
                  ledger.steps.source == StepSource.system)
              ? ledger.steps.mi
                    ? '已连接小米系统计步'
                    : '手机增量 · 非全天总数'
              : ledger.steps.notifications != null
              ? '已读取${ledger.steps.notifications!.name}通知'
              : ledger.steps.source == StepSource.vivo
              ? '已读取 vivo 手机步数'
              : '已读取 Health Connect 汇总',
          style: theme.textTheme.titleSmall?.copyWith(color: colors.primary),
        ),
      Text(
        ledger.steps.summary(ledger.profile!, ledger.stepKcal),
        style: theme.textTheme.titleSmall,
      ),
      if (!ledger.steps.manual)
        Text(
          (ledger.steps.source == StepSource.sensor ||
                  ledger.steps.source == StepSource.system)
              ? ledger.steps.mi
                    ? '本机系统提供的步行、跑步批次可能延迟，未必包含手表。'
                    : '可改用手机已有记录，无需保持轻缺口运行。'
              : ledger.steps.notifications != null
              ? '${ledger.steps.notifications!.package == "com.huawei.health" ? "华为运动健康 → 我的 → 设置 → 消息管理 → 系统通知 → 通知栏实时显示步数。" : "请在所选应用开启实时步数通知。桌面卡片不一定会发通知。"}通知从午夜起算，可能多计凌晨活动。00:00–04:00 暂停读取。可补录并扣除同源凌晨步数。'
              : ledger.steps.source == StepSource.vivo
              ? '手机从零点起算，可能包含凌晨活动。00:00–04:00 暂停读取。'
              : '手表请先同步到配套应用，并确认它能向 Health Connect 写入步数。没有这个选项时请直接补录。',
        ),
      Text(
        '日常活动已含 ${formatSteps(includedSteps(ledger.profile!))} 步。超出部分扣除可能重叠的手记运动后，每天最多计入 450 kcal。',
      ),
      if (!ledger.steps.manual &&
          ledger.steps.notifications == null &&
          ledger.steps.status != 'unavailable' &&
          (ledger.steps.source == StepSource.health ||
              ledger.steps.needsPermission ||
              ledger.steps.serviceNote != null))
        TextButton.icon(
          icon: const Icon(Icons.open_in_new),
          onPressed: () async {
            final steps = ledger.steps;
            final action = ['install', 'update'].contains(steps.status)
                ? steps.status
                : steps.source!.name;
            final ok = await openStepSettings(action);
            if (!ok && mounted) {
              notice(context, '未找到对应入口。请检查系统设置，或直接补录步数。');
            }
          },
          label: Text(switch (ledger.steps.status) {
            'install' => '安装或更新 Health Connect',
            'update' => '打开设置检查系统更新',
            _ =>
              ledger.steps.source == StepSource.health
                  ? '打开 Health Connect'
                  : '打开应用权限设置',
          }),
        ),
      if (!ledger.steps.manual || ledger.steps.follow)
        TextButton.icon(
          onPressed: ledger.steps.showLoading
              ? null
              : () => ledger.steps.refresh(ask: ledger.steps.needsPermission),
          icon: const Icon(Icons.refresh),
          label: Text(
            ledger.steps.needsPermission && ledger.steps.notifications == null
                ? '重新授权'
                : '刷新步数',
          ),
        ),
    ],
  ]);

  @override
  Widget build(BuildContext context) {
    final ledger = context.watch<Ledger>();
    final theme = Theme.of(context), colors = theme.colorScheme;
    if (widget.stepsOnly) {
      return Scaffold(
        appBar: AppBar(title: const Text('步数设置')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (ledger.profile != null) stepGroup(ledger, theme, colors),
            ],
          ),
        ),
      );
    }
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
                  if (ledger.profile != null) stepGroup(ledger, theme, colors),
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
                      '个人 AI 分析会发送描述、所选照片和当日状态（含档案、体重、今日明细与活动档位）。顾问刷新可能自动发送当日状态。切换活动档位不会触发请求，步数读数、来源和通知内容不发送。',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                  if (permissionOwner != null &&
                      permissionOwner == ledger.profile?.id &&
                      permissionSession == ledger.session)
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      value: tableEnabled,
                      title: const Text('允许当前角色发送整桌照'),
                      subtitle: Text(
                        '${tableDisclosure(tableDest)} 关闭后停止后续发送，已发出的请求无法撤回。',
                      ),
                      onChanged: busy || tableDest == null
                          ? null
                          : (value) => run(() async {
                              await TablePermission.set(
                                permissionOwner!,
                                value ? tableDest : null,
                                session: permissionSession,
                              );
                              await load();
                            }),
                    ),
                  if (oldGrant &&
                      permissionOwner != null &&
                      permissionOwner == ledger.profile?.id &&
                      permissionSession == ledger.session)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              await TablePermission.set(
                                permissionOwner!,
                                null,
                                session: permissionSession,
                              );
                              await load();
                            }),
                      child: const Text('清除该角色在旧接口的发送许可'),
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
                      'JSON 包含所有角色和记录，不含 API Key。导入保留本机 API 配置和密钥，新设备需重新填写。',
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
