import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

// 可替换为 GitHub Releases API 或包含 version、releaseNotes、downloadUrl 的 JSON 地址。
const kUpdateCheckUrl =
    'https://github.com/hzz219/BeLight/releases/latest/download/update.json';
const repositoryUrl = 'https://github.com/hzz219/BeLight';

Version _version(String raw) => Version.parse(
  raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first,
);

class AppRelease {
  final Version version;
  final String notes;
  final Uri download;
  const AppRelease(this.version, this.notes, this.download);

  factory AppRelease.parse(Map<String, dynamic> data) {
    final assets = data['assets'];
    final first = assets is List ? assets.firstOrNull : null;
    final links = [
      data['downloadUrl'],
      if (first is Map) first['browser_download_url'],
      data['html_url'],
    ];
    final download = links
        .whereType<String>()
        .map(Uri.tryParse)
        .whereType<Uri>()
        .where((u) => u.host.isNotEmpty && ['https', 'http'].contains(u.scheme))
        .firstOrNull;
    if (download == null) throw const FormatException('缺少下载地址');
    return AppRelease(
      _version((data['version'] ?? data['tag_name']) as String),
      (data['releaseNotes'] ?? data['body'] ?? '') as String,
      download,
    );
  }
}

Future<void> openExternal(Uri url) async {
  if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
    throw const FormatException('无法打开浏览器');
  }
}

class UpdateService extends ChangeNotifier {
  final http.Client Function() createClient;
  final Future<void> Function(Uri) open;
  UpdateService({
    this.createClient = http.Client.new,
    this.open = openExternal,
  });

  PackageInfo? installed;
  bool get stepTrial =>
      installed?.packageName == 'com.local.pure_deficit.steptrial';
  AppRelease? latest;
  String? _dismissed;
  String? error;
  bool busy = false;
  Future<void>? _checking;
  bool get available =>
      latest != null &&
      installed != null &&
      latest!.version > _version(installed!.version);
  bool get unread => available && _dismissed != latest!.version.toString();

  Future<void> check() =>
      _checking ??= _fetch().whenComplete(() => _checking = null);

  Future<void> _fetch() async {
    busy = true;
    error = null;
    notifyListeners();
    http.Client? client;
    try {
      installed = await PackageInfo.fromPlatform();
      if (stepTrial) return;
      client = createClient();
      final prefs = await SharedPreferences.getInstance();
      final response = await client
          .get(
            Uri.parse(kUpdateCheckUrl),
            headers: {'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) throw const FormatException();
      latest = AppRelease.parse(
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
      _dismissed = prefs.getString('dismissed_update_version');
    } catch (_) {
      error = '检查更新失败，请检查网络后重试';
    } finally {
      client?.close();
      busy = false;
      notifyListeners();
    }
  }

  Future<void> dismiss() async {
    if (!unread) return;
    final version = latest!.version.toString();
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString('dismissed_update_version', version)) {
      throw const FormatException('无法保存更新提示状态');
    }
    _dismissed = version;
    notifyListeners();
  }

  Future<void> markViewed() async {
    await _checking;
    await dismiss();
  }
}
