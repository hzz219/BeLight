import 'package:http/http.dart' as http;

const repositoryUrl = 'https://github.com/hzz219/BeLight';
final _version = RegExp(r'^\d+\.\d+\.\d+$');

String apkUrl(String tag) =>
    '$repositoryUrl/releases/download/$tag/BeLight.apk';

List<int> _parts(String version) {
  if (!_version.hasMatch(version)) throw const FormatException('无法识别版本号');
  return version.split('.').map(int.parse).toList();
}

/// The repository publishes stable tags as vMAJOR.MINOR.PATCH.
/// Read the latest-release redirect without consuming the anonymous API quota.
Future<String?> checkForUpdate(http.Client client, String installed) async {
  Future<http.StreamedResponse> head(String url) async {
    final request = http.Request('HEAD', Uri.parse(url))
      ..followRedirects = false;
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 15));
    await response.stream.drain<void>().timeout(const Duration(seconds: 15));
    return response;
  }

  final latest = await head('$repositoryUrl/releases/latest');
  const prefix = '$repositoryUrl/releases/tag/v';
  final location = latest.headers['location'] ?? '';
  if (!latest.isRedirect || !location.startsWith(prefix)) {
    throw const FormatException('无法读取 GitHub 最新正式版');
  }
  final version = location.substring(prefix.length);
  final remote = _parts(version), local = _parts(installed);
  for (var i = 0; i < local.length; i++) {
    if (remote[i] < local[i]) return null;
    if (remote[i] > local[i]) {
      final tag = 'v$version';
      final asset = await head(apkUrl(tag));
      if (asset.statusCode != 200 && !asset.isRedirect) {
        throw const FormatException('该版本的 APK 暂不可下载，请稍后重试');
      }
      return tag;
    }
  }
  return null;
}
