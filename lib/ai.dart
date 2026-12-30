import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'database.dart';
import 'domain.dart';
import 'table_reading.dart';

class PhotoService {
  static const maxImages = 5;
  static Future<List<XFile>> pick(ImageSource source) async {
    final picker = ImagePicker();
    if (source == ImageSource.gallery) {
      return picker.pickMultiImage(maxWidth: 1024, maxHeight: 1024);
    }
    final image = await picker.pickImage(
      source: source,
      maxWidth: 1024,
      maxHeight: 1024,
    );
    return [if (image != null) image];
  }

  static Future<Uint8List> compress(XFile photo) async {
    if (await photo.length() > 16 * 1024 * 1024) {
      throw const FormatException('图片太大，请换较小的照片');
    }
    final source = await photo.readAsBytes();
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    final descriptor = await ui.ImageDescriptor.encoded(
      buffer,
    ).whenComplete(buffer.dispose);
    final ratio = math.min(
      1.0,
      1024 / math.max(descriptor.width, descriptor.height),
    );
    final width = math.max(1, (descriptor.width * ratio).floor()),
        height = math.max(1, (descriptor.height * ratio).floor());
    descriptor.dispose();

    return FlutterImageCompress.compressWithList(
      source,
      minWidth: width,
      minHeight: height,
      quality: 75,
      format: CompressFormat.jpeg,
      keepExif: false,
    );
  }
}

class ApiConfig {
  static const bigModelBase = 'https://open.bigmodel.cn/api/paas/v4';
  static const bigModelVision = 'glm-4.6v-flash';

  final String base, key, model;
  const ApiConfig(this.base, this.key, this.model);
  Uri get endpoint {
    final u = Uri.tryParse(base.trim());
    if (u == null ||
        u.host.isEmpty ||
        !['http', 'https'].contains(u.scheme) ||
        u.userInfo.isNotEmpty ||
        u.hasFragment ||
        u.hasQuery) {
      throw const FormatException('请输入有效的 API 地址');
    }
    var p = u.path.replaceFirst(RegExp(r'/+$'), '');
    if (!p.endsWith('/chat/completions')) {
      p = '${p.isEmpty ? '/v1' : p}/chat/completions';
    }
    return u.replace(path: p);
  }
}

Map<String, dynamic> decodeReply(String content) {
  final text = content.trim();
  try {
    final obj = jsonDecode(text);
    if (obj is Map<String, dynamic>) {
      return obj;
    }
  } on FormatException {
    /* Some gateways wrap JSON in Markdown. */
  }
  final block = RegExp(r'\{[\s\S]*\}').firstMatch(text)?.group(0);
  if (block != null) {
    // Decode a balanced object, respecting braces and escapes inside strings.
    for (var start = 0; start < block.length; start++) {
      if (block[start] != '{') {
        continue;
      }
      var depth = 0, quoted = false, escape = false;
      for (var i = start; i < block.length; i++) {
        final c = block[i];
        if (quoted) {
          if (escape) {
            escape = false;
          } else if (c == r'\') {
            escape = true;
          } else if (c == '"') {
            quoted = false;
          }
          continue;
        }
        if (c == '"') {
          quoted = true;
        } else if (c == '{') {
          depth++;
        } else if (c == '}' && --depth == 0) {
          try {
            final obj = jsonDecode(block.substring(start, i + 1));
            if (obj is Map<String, dynamic>) {
              return obj;
            }
          } on FormatException {
            break;
          }
        }
      }
    }
  }
  throw const FormatException('模型未返回有效 JSON，可重新估算或手动输入');
}

class ApiUnavailable extends FormatException {
  const ApiUnavailable(super.message);
}

String foodAdvice(String text) {
  final compact = text.replaceAll(RegExp(r'\s+'), '');
  if (RegExp(
    r'预算|额度|余额|剩余|还(能|可|剩)|结余|超标|缺口|千卡|大卡|热量|卡路里|能量|[0-9０-９]|[一二三四五六七八九十百千万]+卡|kcal|calories',
    caseSensitive: false,
  ).hasMatch(compact)) {
    return '';
  }
  return text.trim();
}

class AiDestination {
  final String id, name, model;
  final Uri endpoint;
  AiDestination(ApiProvider p)
    : id = p.id,
      name = p.name,
      model = p.modelName.trim(),
      endpoint = ApiConfig(p.baseUrl, '', p.modelName).endpoint;
  // Distinguish routes at one host without printing potentially sensitive paths.
  String get routeCode => endpoint.path.codeUnits
      .fold<int>(0, (a, c) => (a * 31 + c) & 0xffffff)
      .toRadixString(16)
      .padLeft(6, '0');
  String get label =>
      '$name · ${endpoint.origin} · 路线 $routeCode · $model${endpoint.scheme == "http" ? "（未加密）" : ""}';
  String get binding => jsonEncode([id, endpoint.toString(), model]);
  bool matches(ApiProvider p) =>
      id == p.id &&
      model == p.modelName.trim() &&
      endpoint == ApiConfig(p.baseUrl, '', p.modelName).endpoint;
  static Future<AiDestination?> current(LocalDb store) async {
    try {
      final p = await store.apis.active();
      if (p == null ||
          p.modelName.trim().isEmpty ||
          (await store.apis.keyFor(p.id, baseUrl: p.baseUrl)).trim().isEmpty) {
        return null;
      }
      return AiDestination(p);
    } catch (_) {
      return null;
    }
  }
}

// Older gateways sometimes omit shared_table. Look for explicit sharing
// before treating multiple items as the components of one person's plate.
bool _possibleSharedMeal(Map<String, dynamic> data, String note) {
  final flag = data['shared_table']?.toString().trim().toLowerCase();
  if (const {'true', '1', '是', '共享', '多人'}.contains(flag)) return true;
  final items = data['items'];
  final names = items is List
      ? items.whereType<Map>().map((v) => v['name']).join('、')
      : '';
  final evidence = [
    names,
    data['scene'],
    data['comment'],
    data['reason'],
  ].whereType<String>().join('，').replaceAll(RegExp(r'\s+'), '');
  final sharedScene = RegExp(
    r'整桌|全桌|一桌|合餐|多人|共享|共餐|分食|均分|平分|家庭聚餐|家庭套餐|(?:[两二三四五六七八九十几多双2-9]|[1-9]\d+)人',
  );
  if (sharedScene.hasMatch(evidence)) return true;
  final description = note.split('\n当前选择：').first.trim();
  if (description.isNotEmpty &&
      !RegExp(
        r'^(今天|我的|今日)?(早餐|午餐|晚餐|早饭|午饭|晚饭|这顿|这餐)$',
      ).hasMatch(description)) {
    // An explicit personal portion may clarify a shared meal.
    return sharedScene.hasMatch(description) &&
        !RegExp(r'我(?:只|自己)?(?:吃|夹|喝)|我的份量|本人吃').hasMatch(description);
  }
  if (flag == 'false' || items is! List || items.length < 3) return false;
  return !RegExp(r'盖饭|盖浇饭|单人|一人份|一人多配菜|个人餐盘|单份便当').hasMatch(evidence);
}

class AiService {
  static const maxTableBytes = 1024 * 1024;
  static Future<TableReading> readTable(
    LocalDb store,
    Uint8List jpeg, {
    required AiDestination destination,
    required Future<bool> Function() stillAllowed,
    Duration timeout = const Duration(seconds: 50),
  }) async {
    if (jpeg.length > maxTableBytes ||
        jpeg.length < 4 ||
        jpeg[0] != 255 ||
        jpeg[1] != 216 ||
        jpeg[jpeg.length - 2] != 255 ||
        jpeg.last != 217) {
      throw const FormatException('照片太大或无法读取');
    }
    return (await _send(
      store,
      'table',
      const {},
      parseTableReading,
      jpeg: jpeg,
      destination: destination,
      stillAllowed: stillAllowed,
      timeout: timeout,
    )).value;
  }

  static Future<Estimate> estimate(
    LocalDb store,
    String mode,
    RowData snapshot, {
    String note = '',
    List<String> imagePaths = const [],
    AiDestination? destination,
  }) async {
    if (mode != 'log' && mode != 'consult') {
      throw ArgumentError.value(mode, 'mode');
    }
    final reply = await _send(
      store,
      mode,
      snapshot,
      (data) {
        if (imagePaths.isNotEmpty && _possibleSharedMeal(data, note)) {
          throw const FormatException(
            '像是共享餐桌。请从「我吃了 / 做了」点「拍照 → 拍整桌」，或补充自己吃了哪些、吃了多少。',
          );
        }
        return Estimate.parse(data, logging: mode == 'log');
      },
      destination: destination,
      note: note,
      imagePaths: imagePaths,
    );
    return reply.value;
  }

  static Future<String> refreshAdvice(LocalDb store, RowData snapshot) async {
    final reply = await _send(store, 'refresh_advice', snapshot, (data) {
      final text = data['advice'];
      if (text is! String || text.trim().isEmpty) {
        throw const FormatException('模型未返回建议');
      }
      final safe = foodAdvice(text);
      if (safe.isEmpty) throw const FormatException('请以首页的本地额度为准');
      return safe;
    });
    return reply.value;
  }

  static Future<int> testProvider(LocalDb store, String providerId) async {
    final reply = await _send(store, 'test', {}, (data) {
      if (data['ok'] != true) {
        throw const FormatException('模型未按约定返回确认结果');
      }
      return true;
    }, testProviderId: providerId);
    return reply.latencyMs;
  }

  static Future<({T value, int latencyMs})> _send<T>(
    LocalDb store,
    String mode,
    RowData snapshot,
    T Function(Map<String, dynamic>) parse, {
    String note = '',
    List<String> imagePaths = const [],
    String? testProviderId,
    AiDestination? destination,
    Uint8List? jpeg,
    Future<bool> Function()? stillAllowed,
    Duration timeout = const Duration(seconds: 50),
  }) async {
    final provider = testProviderId == null
        ? await store.apis.active()
        : await store.apis.find(testProviderId);
    if (provider == null) {
      throw const ApiUnavailable('请先在设置中添加并启用 AI 接口');
    }
    if (destination != null && !destination.matches(provider)) {
      throw const ApiUnavailable('接口已变更，请重新确认');
    }
    final cfg = ApiConfig(
      provider.baseUrl,
      await store.apis.keyFor(provider.id, baseUrl: provider.baseUrl),
      provider.modelName,
    );
    if (cfg.key.trim().isEmpty || cfg.model.trim().isEmpty) {
      throw const ApiUnavailable('请先在设置中填写 API Key 和模型');
    }
    final endpoint = cfg.endpoint;
    final schema = switch (mode) {
      'refresh_advice' => '{"advice":"结合食物搭配和饮食偏好给出两三句建议。如提及活动，单独说明。"}',
      'log' =>
        '{"items":[{"name":"食物名称与份量或运动名称","kcal":整数,"duration_minutes":运动分钟数或null}],"category":"早餐/午餐/晚餐/加餐/零食/运动","comment":"15字内简评","warning":布尔值,"next_meal_advice":"结合本次入账与今日风格给出下一餐建议"}',
      _ =>
        '{"items":[{"name":"食物名称与份量或运动名称","kcal":整数,"duration_minutes":运动分钟数或null}],"category":"早餐/午餐/晚餐/加餐/零食/运动","comment":"15字内简评","warning":布尔值,"rating":"推荐/谨慎/不建议","reason":"原因","advice":"简短建议"}',
    };
    final instruction = jpeg != null
        ? tablePrompt
        : mode == 'test'
        ? '只回复 JSON 对象 {"ok":true}。'
        : '你是中文饮食和运动记录助手。模式 $mode。只输出一个 JSON 对象，结构为 $schema。'
              '记录运动消耗会增加剩余额度，但快照不含设备修正。禁止计算或复述余额、缺口、预算、累计和目标值，所有简评、原因和建议不要出现任何数字或额度判断。仅明细允许估算食物热量与运动。'
              '今日风格仅代表当前活动档位，不能据此推断具体训练或另计运动消耗。快照明细只含已入账记录。'
              '按今日活动给出策略：日常侧重均衡用餐；活跃兼顾规律用餐和轻活动；高度活跃可结合实际训练安排补水和训练前后用餐。活动档位不额外增加预算。'
              '只建议当前时段接下来可做的事，已经记录的餐次可回顾。log 模式的下一餐建议仅根据食物搭配生成。'
              '按用户实际摄入份量或运动估算，不虚构未提供的食物或运动。不同菜品的多张图片请合并识别并逐项列出。若图片呈现餐前全貌和餐后剩余，或备注说明有剩余，请根据前后图和说明扣除剩余，估算实际摄入量及热量，同一份食物切勿重复累计。图片请额外返回布尔字段 shared_table。疑似多人共享、整桌菜或无法区分个人份量且用户未说明本人所吃内容时，必须返回 shared_table 为 true、items 为空，不可按全部吃完或平均分配。明确单人盖饭、便当或一人多配菜时返回 shared_table 为 false，正常逐项估算。结合当前时间推断餐次。咨询仅估算。不要鼓励跳餐、过度限制或补偿运动。';
    final input = jpeg != null
        ? '识别这桌菜'
        : mode == 'test'
        ? '测试连接'
        : jsonEncode({'状态快照': snapshot, '用户输入': note});
    final payload = {
      'model': cfg.model.trim(),
      if (endpoint.toString() == '${ApiConfig.bigModelBase}/chat/completions' &&
          cfg.model.trim() == ApiConfig.bigModelVision)
        'thinking': {'type': 'disabled'},
      'messages': [
        {'role': 'system', 'content': instruction},
        {
          'role': 'user',
          'content': imagePaths.isEmpty && jpeg == null
              ? input
              : [
                  {'type': 'text', 'text': input},
                  if (jpeg != null)
                    {
                      'type': 'image_url',
                      'image_url': {
                        'url': 'data:image/jpeg;base64,${base64Encode(jpeg)}',
                      },
                    },
                  for (final path in imagePaths)
                    {
                      'type': 'image_url',
                      'image_url': {
                        'url':
                            'data:image/jpeg;base64,${base64Encode(await File(path).readAsBytes())}',
                      },
                    },
                ],
        },
      ],
    };
    final body = jsonEncode(payload);
    if (stillAllowed != null && !await stillAllowed()) {
      throw const ApiUnavailable('未允许发送照片');
    }
    final client = http.Client();
    final started = DateTime.now(), elapsed = Stopwatch()..start();
    Object? usage;
    var output = '', success = false;
    try {
      final request = http.Request('POST', endpoint)
        ..followRedirects = false
        ..headers.addAll({
          'Content-Type': 'application/json',
          'Authorization': 'Bearer ${cfg.key.trim()}',
        })
        ..bodyBytes = utf8.encode(body);
      final res = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
      elapsed.stop();
      final raw = utf8.decode(res.bodyBytes, allowMalformed: true);
      Map? envelope;
      try {
        final json = jsonDecode(raw);
        if (json is Map) envelope = json;
      } on FormatException {
        // A gateway error may contain plain text instead of a JSON envelope.
      }
      usage = envelope?['usage'];
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw FormatException('服务返回 ${res.statusCode}，请检查接口或稍后重试');
      }
      final choices = envelope?['choices'];
      final first = choices is List ? choices.firstOrNull : null;
      final message = first is Map ? first['message'] : null;
      final content = message is Map ? message['content'] : null;
      if (content is! String) {
        throw const FormatException('响应缺少消息正文');
      }
      output = content;
      if (content.length > 32768) throw const FormatException('响应过长');
      final value = parse(
        jpeg == null ? decodeReply(content) : _strictObject(content),
      );
      success = true;
      return (value: value, latencyMs: elapsed.elapsedMilliseconds);
    } on http.ClientException {
      throw const FormatException('无法连接服务，请检查网络或稍后重试');
    } on TimeoutException {
      throw const FormatException('请求超时，请检查网络和模型地址');
    } finally {
      elapsed.stop();
      client.close();
      final counts = _tokenCounts(
        usage,
        instruction,
        input,
        imagePaths.length + (jpeg == null ? 0 : 1),
        output,
      );
      await store.db.insert('api_usage_logs', {
        'provider_id': provider.id,
        'logical_date': logicalDate(started),
        // Existing SQLite CHECK accepts only consult, log, refresh_advice, test.
        'request_type': jpeg != null ? 'consult' : mode,
        'model_name': cfg.model,
        ...counts,
        'latency_ms': elapsed.elapsedMilliseconds,
        'is_success': success ? 1 : 0,
        'created_at': started.millisecondsSinceEpoch,
      });
      if (kDebugMode) {
        debugPrint(
          'AI $mode · ${success ? "成功" : "失败"} · ${elapsed.elapsedMilliseconds} ms',
        );
      }
    }
  }

  static Map<String, dynamic> _strictObject(String content) {
    final text = content.trim();
    final fenced = RegExp(
      r'^```(?:json)?\s*([\s\S]+?)\s*```$',
      caseSensitive: false,
    ).firstMatch(text);
    final obj = jsonDecode(fenced?.group(1) ?? text);
    if (obj is! Map<String, dynamic>) throw const FormatException('未识别到菜品');
    return obj;
  }

  static Map<String, int> _tokenCounts(
    Object? usage,
    String instruction,
    String input,
    int imageCount,
    String output,
  ) {
    int? reported(String key) {
      final value = usage is Map ? usage[key] : null;
      return value is int && value >= 0 ? value : null;
    }

    int estimateText(String text) {
      var ascii = 0, other = 0;
      for (final rune in text.runes) {
        if (rune <= 127) {
          ascii++;
        } else {
          other++;
        }
      }
      return (ascii + 3) ~/ 4 + other;
    }

    final prompt = reported('prompt_tokens'),
        completion = reported('completion_tokens');
    final total = reported('total_tokens');
    final inputEstimate =
        prompt ??
        (total != null && completion != null
            ? math.max(0, total - completion)
            : estimateText(instruction) +
                  estimateText(input) +
                  300 * imageCount);
    final usedPrompt = prompt == null && total != null
        ? math.min(total, inputEstimate)
        : inputEstimate;
    final usedCompletion =
        completion ??
        (total == null
            ? estimateText(output)
            : math.max(0, total - usedPrompt));
    return {
      'prompt_tokens': usedPrompt,
      'completion_tokens': usedCompletion,
      'total_tokens': total ?? usedPrompt + usedCompletion,
      'is_estimated': [prompt, completion, total].whereType<int>().length < 2
          ? 1
          : 0,
    };
  }
}

class Estimate {
  final List<RowData> items;
  final String category, comment, rating, reason, advice;
  final bool warning;
  const Estimate(
    this.items,
    this.category,
    this.comment,
    this.warning,
    this.rating,
    this.reason,
    this.advice,
  );
  factory Estimate.parse(Map<String, dynamic> data, {bool logging = false}) {
    final raw = data['items'];
    if (raw is! List || raw.isEmpty) {
      throw const FormatException('未识别到食物或运动，请补充描述');
    }
    final items = <RowData>[];
    for (final item in raw) {
      final n = item is Map ? item['name'] : null;
      final kcal = item is Map ? double.tryParse('${item['kcal']}') : null;
      if (n is! String ||
          n.trim().isEmpty ||
          kcal == null ||
          !kcal.isFinite ||
          kcal < 0 ||
          kcal > 100000) {
        throw const FormatException('识别明细缺少名称或有效热量');
      }
      final minutes = int.tryParse('${item['duration_minutes']}');
      items.add({
        'name': n.trim(),
        'kcal': kcal.round(),
        if (minutes != null && minutes > 0) 'duration_minutes': minutes,
      });
    }
    String str(String key) =>
        data[key] is String ? (data[key] as String).trim() : '';
    final rating = str('rating');
    const aliases = {
      'breakfast': '早餐',
      'lunch': '午餐',
      'dinner': '晚餐',
      'snack': '零食',
      'exercise': '运动',
    };
    final suggested = [
      str('category'),
      str('suggested_meal'),
    ].map((s) => aliases[s] ?? s).where(categories.contains).firstOrNull;
    return Estimate(
      items,
      suggested ?? defaultMeal(DateTime.now().hour),
      String.fromCharCodes(foodAdvice(str('comment')).runes.take(15)),
      data['warning'] == true,
      ['推荐', '谨慎', '不建议'].contains(rating) ? rating : '谨慎',
      foodAdvice(str('reason')),
      logging || str('next_meal_advice').isNotEmpty
          ? foodAdvice(str('next_meal_advice'))
          : foodAdvice(str('advice')),
    );
  }
}
