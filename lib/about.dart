import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'entry_sheet.dart' show notice;
import 'services/update_service.dart';

class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  @override
  void initState() {
    super.initState();
    run(context.read<UpdateService>().markViewed);
  }

  Future<void> run(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      if (mounted) notice(context, '操作未完成，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<UpdateService>();
    final info = service.installed, latest = service.latest;
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '轻缺口 · BeLight',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          info == null
                              ? '正在读取版本…'
                              : '当前版本 ${info.version}（构建 ${info.buildNumber}）',
                        ),
                        const SizedBox(height: 8),
                        if (service.stepTrial)
                          const Text('步数试用版 · 独立账本，不接收正式版更新')
                        else
                          Text(
                            service.busy
                                ? '正在检查更新…'
                                : service.error ??
                                      (service.available
                                          ? '发现新版本 v${latest!.version}'
                                          : latest == null
                                          ? '尚未检查更新'
                                          : '当前已是最新版本'),
                          ),
                        if (latest != null && latest.notes.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Text(latest.notes),
                          ),
                        if (!service.stepTrial)
                          Wrap(
                            spacing: 8,
                            children: [
                              OutlinedButton.icon(
                                icon: const Icon(Icons.refresh),
                                label: const Text('检查更新'),
                                onPressed: service.busy
                                    ? null
                                    : () => run(() async {
                                        await service.check();
                                        await service.dismiss();
                                      }),
                              ),
                              if (service.available)
                                FilledButton.icon(
                                  icon: const Icon(Icons.download_outlined),
                                  label: const Text('前往下载'),
                                  onPressed: () =>
                                      run(() => service.open(latest!.download)),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.code),
                    title: const Text('GitHub 主页'),
                    subtitle: const Text('hzz219/BeLight'),
                    trailing: const Icon(Icons.open_in_new),
                    onTap: () =>
                        run(() => service.open(Uri.parse(repositoryUrl))),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showUpdatePrompt(
  BuildContext context,
  UpdateService service,
) async {
  final latest = service.latest!;
  await showDialog<void>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text('发现新版本 v${latest.version}'),
      content: SingleChildScrollView(
        child: Text(latest.notes.isEmpty ? '新版本已可下载。' : latest.notes),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            try {
              await service.dismiss();
              if (d.mounted) Navigator.pop(d);
            } catch (_) {
              if (d.mounted) notice(d, '无法保存跳过状态，请重试');
            }
          },
          child: const Text('跳过本次更新'),
        ),
        FilledButton(
          onPressed: () async {
            try {
              await service.open(latest.download);
              if (d.mounted) Navigator.pop(d);
            } catch (_) {
              if (d.mounted) notice(d, '无法打开下载地址，请重试');
            }
          },
          child: const Text('立即下载'),
        ),
      ],
    ),
  );
}
