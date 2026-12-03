import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'services/app_update.dart';

class AboutPage extends StatefulWidget {
  final http.Client Function() createClient;
  const AboutPage({super.key, this.createClient = http.Client.new});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  static const platform = MethodChannel('pure_deficit/updates');
  late final client = widget.createClient();
  String? version, buildNumber, update;
  String message = '';
  bool busy = false, downloadRequested = false;

  @override
  void initState() {
    super.initState();
    run(readVersion);
  }

  @override
  void dispose() {
    client.close();
    super.dispose();
  }

  Future<void> readVersion() async {
    final info = await platform.invokeMapMethod<String, String>('version');
    if (info?['name'] == null) throw const FormatException('无法读取已安装版本');
    if (!mounted) return;
    setState(() {
      version = info!['name'];
      buildNumber = info['build'];
    });
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(
          () => message = switch (error) {
            FormatException e => e.message,
            PlatformException e => e.message ?? '系统操作失败，请重试',
            _ => '无法连接 GitHub，请检查网络后重试',
          },
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> check() async {
    setState(() {
      update = null;
      downloadRequested = false;
    });
    if (version == null) await readVersion();
    if (!mounted) return;
    final tag = await checkForUpdate(client, version!);
    if (!mounted) return;
    setState(() {
      update = tag;
      message = tag == null ? '当前已是最新版本' : '发现新版本 $tag';
    });
  }

  Future<void> download() async {
    final tag = update!;
    setState(() => downloadRequested = true);
    final result = await platform.invokeMethod<String>('download', {
      'url': apkUrl(tag),
      'filename': 'BeLight-$tag.apk',
    });
    if (mounted) setState(() => message = result!);
  }

  @override
  Widget build(BuildContext context) {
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
                        const SizedBox(height: 6),
                        Text(
                          version == null
                              ? (busy ? '正在读取版本…' : '版本信息暂不可用')
                              : '当前版本 $version（构建 $buildNumber）',
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: busy ? null : () => run(check),
                              icon: const Icon(Icons.refresh),
                              label: const Text('检查更新'),
                            ),
                            if (update != null)
                              FilledButton.icon(
                                onPressed: busy ? null : () => run(download),
                                icon: const Icon(Icons.download_outlined),
                                label: Text('下载 $update'),
                              ),
                          ],
                        ),
                        if (busy)
                          const Padding(
                            padding: EdgeInsets.only(top: 12),
                            child: LinearProgressIndicator(),
                          ),
                        if (message.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(message),
                            ),
                          ),
                        if (downloadRequested && update != null)
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => run(
                                    () => platform.invokeMethod<void>(
                                      'open',
                                      apkUrl(update!),
                                    ),
                                  ),
                            child: const Text('通过浏览器下载'),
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
                    onTap: busy
                        ? null
                        : () => run(
                            () => platform.invokeMethod<void>(
                              'open',
                              repositoryUrl,
                            ),
                          ),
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
