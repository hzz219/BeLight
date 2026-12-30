import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'ai.dart';

const presets = {
  'OpenAI': 'https://api.openai.com/v1',
  'DeepSeek': 'https://api.deepseek.com/v1',
  '智谱': ApiConfig.bigModelBase,
  '通义千问': 'https://dashscope.aliyuncs.com/compatible-mode/v1',
  'Gemini': 'https://generativelanguage.googleapis.com/v1beta/openai',
};

const commonModels = {
  '智谱': [
    'glm-5.3-flash',
    'glm-5.3-flashx',
    'glm-5.3',
    ApiConfig.bigModelVision,
    'glm-4.6v',
  ],
  '通义千问': ['qwen3.7-plus', 'qwen4-max', 'qwen3-vl-plus'],
  'DeepSeek': ['deepseek-flash', 'deepseek-v4-pro'],
  'OpenAI': ['gpt-4.1-mini', 'gpt-4o-mini', 'gpt-4.1'],
  'Gemini': ['gemini-helium', 'gemini-4-hydrogen'],
};

Uri? chatEndpoint(String base) {
  try {
    return ApiConfig(base, '', '').endpoint;
  } on FormatException {
    return null;
  }
}

String? presetFor(Uri? endpoint) => presets.entries
    .where((entry) => chatEndpoint(entry.value) == endpoint)
    .firstOrNull
    ?.key;

String searchKey(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[\s._/:\-–—]+'), '');

enum ModelInput {
  vision('支持拍照'),
  text('仅文字'),
  unknown('能力待确认'),
  other('可能不适合对话');

  const ModelInput(this.label);
  final String label;
}

ModelInput modelInput(String id) {
  final name = id.toLowerCase();
  if (RegExp(
    r'embed|tts|whisper|image|audio|rerank|transcrib|dall-e|video|realtime|moderation|imagen|veo-|speech|music',
  ).hasMatch(name)) {
    return ModelInput.other;
  }
  if (const {
    'glm-5.3-flash',
    'glm-5.3-flashx',
    'deepseek-flash',
    'qwen3.7-plus',
    'qwen4-max',
    'gemini-helium',
    'gemini-4-hydrogen',
  }.contains(name)) {
    return ModelInput.vision;
  }
  if (name == 'glm-5.3') return ModelInput.text;
  if (RegExp(
    r'^(glm-4\.6v|qwen[0-9.]*-vl|gpt-4o(-mini)?$|gpt-4\.1(-mini|-nano)?$|gemini-2\.5-(flash|pro)$)',
  ).hasMatch(name)) {
    return ModelInput.vision;
  }
  if (RegExp(r'^deepseek-(chat|reasoner|v4-pro)$').hasMatch(name)) {
    return ModelInput.text;
  }
  return ModelInput.unknown;
}

ModelInput _inputFor(String id, Map item, bool aliyun) {
  final inputs = item['input_modalities'];
  if (inputs is List) {
    if (inputs.contains('image')) return ModelInput.vision;
    if (inputs.length == 1 && inputs.single == 'text') return ModelInput.text;
  }
  final caps = item['capabilities'];
  if (aliyun && caps is List) {
    if (caps.contains('VU')) return ModelInput.vision;
    if (caps.contains('TG')) return ModelInput.text;
    if (caps.contains('IG')) return ModelInput.other;
  }
  return modelInput(id);
}

class CatalogError implements Exception {
  final String message;
  const CatalogError(this.message);
}

Future<Map> _page(http.Client client, Uri uri, String key, bool gemini) async {
  final request = http.Request('GET', uri)..followRedirects = false;
  if (gemini) {
    request.headers['x-goog-api-key'] = key;
  } else {
    request.headers['Authorization'] = 'Bearer $key';
  }
  final response = await client.send(request);
  if (response.statusCode == 401 || response.statusCode == 403) {
    throw const CatalogError('请检查密钥和访问权限');
  }
  if (response.statusCode != 200) {
    throw const CatalogError('服务未提供模型列表');
  }
  final bytes = <int>[];
  await for (final part in response.stream) {
    if (bytes.length + part.length > 2 * 1024 * 1024) {
      throw const CatalogError('模型列表过大');
    }
    bytes.addAll(part);
  }
  final data = jsonDecode(utf8.decode(bytes));
  if (data is! Map) throw const CatalogError('未识别模型列表');
  return data;
}

Future<Map<String, ModelInput>> fetchModels(
  http.Client client,
  Uri endpoint,
  String key, {
  bool Function()? cancelled,
}) async {
  final preset = presetFor(endpoint);
  final gemini = preset == 'Gemini', aliyun = preset == '通义千问';
  // Only exact official chat endpoints may use a different path on the same origin.
  final path = switch (preset) {
    'Gemini' => '/v1beta/models',
    '通义千问' => '/api/v1/models',
    'DeepSeek' => '/models',
    _ => endpoint.path.replaceFirst(RegExp(r'/chat/completions$'), '/models'),
  };
  final ids = <String, ModelInput>{};
  final cursors = <String>{};
  String? cursor;
  var received = 0;
  for (var page = 1; page <= 20; page++) {
    if (cancelled?.call() == true) break;
    final params = <String, String>{
      if (aliyun) ...{'page_no': '$page', 'page_size': '100'},
      if (gemini) 'pageSize': '100',
      if (cursor != null) (gemini ? 'pageToken' : 'after'): cursor,
    };
    final uri = endpoint.replace(
      path: path,
      queryParameters: params.isEmpty ? null : params,
    );
    final data = await _page(client, uri, key, gemini);
    final output = aliyun ? data['output'] : data;
    if (output is! Map) break;
    final items = output[aliyun || gemini ? 'models' : 'data'];
    if (items is! List || items.isEmpty) break;
    received += items.length;
    for (final item in items) {
      if (item is! Map) continue;
      final methods = item['supportedGenerationMethods'];
      if (gemini && methods is List && !methods.contains('generateContent')) {
        continue;
      }
      final raw =
          item[gemini
              ? 'name'
              : aliyun
              ? 'model'
              : 'id'];
      if (raw is! String) continue;
      final id = gemini ? raw.replaceFirst(RegExp(r'^models/'), '') : raw;
      if (id.isNotEmpty &&
          id.length <= 256 &&
          !id.contains(key) &&
          !RegExp(
            r'[\s\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]',
          ).hasMatch(id)) {
        ids[id] = _inputFor(id, item, aliyun);
      }
    }
    if (aliyun) {
      final total = output['total'];
      if (total is! num || received >= total) break;
      continue;
    }
    final next = gemini
        ? data['nextPageToken']
        : data['has_more'] == true
        ? data['last_id']
        : null;
    if (next is! String ||
        next.isEmpty ||
        next.length > 2048 ||
        next.contains(key) ||
        !cursors.add(next)) {
      break;
    }
    cursor = next;
  }
  if (ids.isEmpty) throw const CatalogError('未找到可用模型');
  return ids;
}

// Each request owns its client. Closing it alone cannot invalidate a buffered reply.
class ModelCatalog extends ChangeNotifier {
  final http.Client Function() createClient;
  ModelCatalog(this.createClient);
  http.Client? _client;
  Timer? _timer;
  int _generation = 0;
  Map<String, ModelInput> models = const {};
  String? error;
  bool get loading => _client != null || _timer != null;

  void _cancel() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _client?.close();
    _client = null;
  }

  void reset() {
    _cancel();
    models = const {};
    error = null;
    notifyListeners();
  }

  void load(Uri endpoint, String key, {bool debounce = false}) {
    reset();
    if (debounce) {
      _timer = Timer(const Duration(milliseconds: 750), () {
        _timer = null;
        _request(endpoint, key);
      });
      notifyListeners();
    } else {
      _request(endpoint, key);
    }
  }

  Future<void> _request(Uri endpoint, String key) async {
    final generation = _generation;
    final client = _client = createClient();
    notifyListeners();
    try {
      final result = await fetchModels(
        client,
        endpoint,
        key,
        cancelled: () => generation != _generation,
      ).timeout(const Duration(seconds: 10));
      if (generation == _generation) models = result;
    } catch (e) {
      if (generation == _generation) {
        error = e is CatalogError ? e.message : '获取失败，请检查网络和地址';
      }
    } finally {
      if (generation == _generation) {
        _cancel();
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }
}
