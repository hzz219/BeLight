import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/main.dart';
import 'package:pure_deficit/services/update_service.dart';

class EmptyStore extends Fake implements LocalDb {
  @override
  Future<String?> pref(String key) async => null;
  @override
  Future<Map<String, String>> photoReceipts() async => {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: '轻缺口',
      packageName: 'com.local.pure_deficit',
      version: '1.1.9',
      buildNumber: '8',
      buildSignature: '',
    );
  });

  test('独立步数试用包不访问正式版更新源', () async {
    PackageInfo.setMockInitialValues(
      appName: '轻缺口·步数试用',
      packageName: 'com.local.pure_deficit.steptrial',
      version: '2.3.0',
      buildNumber: '9',
      buildSignature: '',
    );
    var attempted = false;
    final service = UpdateService(
      createClient: () {
        attempted = true;
        throw StateError('unexpected update check');
      },
    );
    await service.check();
    expect(service.stepTrial, isTrue);
    expect(attempted, isFalse);
    expect(service.unread, isFalse);
    expect(service.error, isNull);
  });

  test('独立正式包检查同一发布源，同版静默，后续版本提示更新', () async {
    PackageInfo.setMockInitialValues(
      appName: '轻缺口',
      packageName: 'io.github.hzz219.belight',
      version: '2.4.3',
      buildNumber: '24',
      buildSignature: '',
    );
    var version = '2.4.3';
    final service = UpdateService(
      createClient: () => MockClient((request) async {
        expect(request.url.toString(), kUpdateCheckUrl);
        return http.Response(
          jsonEncode({
            'version': version,
            'downloadUrl':
                '$repositoryUrl/releases/download/v$version/BeLight.apk',
          }),
          200,
        );
      }),
    );
    await service.check();
    expect(service.stepTrial, isFalse);
    expect(service.latest!.version.toString(), version);
    expect(service.available, isFalse);
    version = '2.4.4';
    await service.check();
    expect(service.unread, isTrue);
    expect(service.latest!.download.path, endsWith('/v2.4.4/BeLight.apk'));
    PackageInfo.setMockInitialValues(
      appName: '轻缺口',
      packageName: 'io.github.hzz219.belight',
      version: '2.4.4',
      buildNumber: '25',
      buildSignature: '',
    );
    await service.check();
    expect(service.available, isFalse);
    expect(service.unread, isFalse);
  });

  test('静态 JSON、GitHub 回退链接和 SemVer 优先级', () async {
    var version = 'v1.2.0-rc.1';
    final service = UpdateService(
      createClient: () => MockClient(
        (_) async => http.Response(
          jsonEncode({
            'version': version,
            'releaseNotes': 'notes',
            'downloadUrl': 'https://example.org/app.apk',
          }),
          200,
        ),
      ),
    );
    await service.check();
    expect(service.unread, isTrue);
    await service.dismiss();
    version = '1.2.0';
    await service.check();
    expect(service.unread, isTrue);
    version = '1.1.9+123';
    await service.check();
    expect(service.available, isFalse);
    expect(
      AppRelease.parse({
        'tag_name': 'v1.2.0',
        'html_url': repositoryUrl,
        'assets': [],
      }).download.toString(),
      repositoryUrl,
    );
  });

  for (final skip in [true, false]) {
    testWidgets(skip ? '跳过版本后重启不再提示' : '关于红点、下载及查看后跨启动消除', (t) async {
      final opened = <Uri>[];
      var offline = false;
      Future<void> mount() async {
        await t.pumpWidget(const SizedBox());
        final updates = UpdateService(
          open: (url) async {
            opened.add(url);
          },
          createClient: () => MockClient((r) async {
            expect(r.url.toString(), kUpdateCheckUrl);
            if (offline) throw http.ClientException('offline');
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'tag_name': 'v1.2.0',
                  'body': '本次更新说明',
                  'assets': [
                    {'browser_download_url': 'https://example.org/app.apk'},
                  ],
                }),
              ),
              200,
            );
          }),
        );
        await t.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: Ledger(EmptyStore())),
              ChangeNotifierProvider.value(value: updates),
            ],
            child: const MaterialApp(home: Landing()),
          ),
        );
        await t.pumpAndSettle();
      }

      await mount();
      expect(find.text('本次更新说明'), findsOneWidget);
      await t.tap(find.text(skip ? '跳过本次更新' : '立即下载'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('设置与恢复备份'));
      await t.pumpAndSettle();
      expect(find.byType(Badge), skip ? findsNothing : findsOneWidget);
      if (!skip) {
        expect(opened.single.toString(), 'https://example.org/app.apk');
        expect(t.widget<Badge>(find.byType(Badge)).smallSize, 8);
        await t.tap(find.text('关于'));
        await t.pumpAndSettle();
        expect(find.text('当前版本 1.1.9（构建 8）'), findsOneWidget);
        await t.tap(find.text('前往下载'));
        await t.pumpAndSettle();
        expect(opened, hasLength(2));
        offline = true;
        await t.tap(find.text('检查更新'));
        await t.pumpAndSettle();
        expect(find.textContaining('请检查网络'), findsOneWidget);
        offline = false;
        await t.tap(find.text('检查更新'));
        await t.pumpAndSettle();
        await t.pageBack();
        await t.pumpAndSettle();
        expect(find.byType(Badge), findsNothing);
      }
      expect(
        (await SharedPreferences.getInstance()).getString(
          'dismissed_update_version',
        ),
        '1.2.0',
      );
      await mount();
      expect(find.text('跳过本次更新'), findsNothing);
      await t.tap(find.byTooltip('设置与恢复备份'));
      await t.pumpAndSettle();
      expect(find.byType(Badge), findsNothing);
    });
  }
}
