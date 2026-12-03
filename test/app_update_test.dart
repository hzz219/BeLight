import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pure_deficit/about.dart';
import 'package:pure_deficit/services/app_update.dart';

http.Response redirect(String url) =>
    http.Response('', 302, headers: {'location': url}, isRedirect: true);

void main() {
  test('相同和较旧的正式版不触发下载，异常标签和缺失 APK 可以重试', () async {
    var tag = 'v2.2.0';
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/latest')) {
        return redirect('$repositoryUrl/releases/tag/$tag');
      }
      return http.Response('', 404);
    });
    expect(await checkForUpdate(client, '2.2.0'), isNull);
    expect(await checkForUpdate(client, '2.10.0'), isNull);
    tag = 'v2.10.0';
    await expectLater(checkForUpdate(client, '2.2.0'), throwsFormatException);
    tag = 'v2.2.1-beta';
    await expectLater(checkForUpdate(client, '2.2.0'), throwsFormatException);
  });

  testWidgets('关于页显示安装版本，从网络错误恢复后可下载指定版本并访问主页', (t) async {
    const channel = MethodChannel('pure_deficit/updates');
    final calls = <MethodCall>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'version') return {'name': '2.2.0', 'build': '8'};
      if (call.method == 'download') return '已开始下载';
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var offline = true;
    final client = MockClient((request) async {
      expect(request.method, 'HEAD');
      expect(request.followRedirects, isFalse);
      if (offline) throw http.ClientException('offline');
      if (request.url.toString() == '$repositoryUrl/releases/latest') {
        return redirect('$repositoryUrl/releases/tag/v2.10.0');
      }
      expect(
        request.url.toString(),
        '$repositoryUrl/releases/download/v2.10.0/BeLight.apk',
      );
      return redirect('https://release-assets.githubusercontent.com/asset');
    });
    await t.pumpWidget(
      MaterialApp(home: AboutPage(createClient: () => client)),
    );
    await t.pumpAndSettle();
    expect(find.text('当前版本 2.2.0（构建 8）'), findsOneWidget);
    await t.tap(find.text('检查更新'));
    await t.pumpAndSettle();
    expect(find.textContaining('请检查网络'), findsOneWidget);
    offline = false;
    await t.tap(find.text('检查更新'));
    await t.pumpAndSettle();
    await t.tap(find.text('下载 v2.10.0'));
    await t.pumpAndSettle();
    expect(calls.last.method, 'download');
    expect(calls.last.arguments['url'], apkUrl('v2.10.0'));
    expect(find.text('已开始下载'), findsOneWidget);
    await t.tap(find.text('通过浏览器下载'));
    await t.pumpAndSettle();
    expect(calls.last.method, 'open');
    expect(calls.last.arguments, apkUrl('v2.10.0'));
    await t.tap(find.text('GitHub 主页'));
    await t.pumpAndSettle();
    expect(calls.last.method, 'open');
    expect(calls.last.arguments, repositoryUrl);
  });
}
