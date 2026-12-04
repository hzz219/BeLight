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
    final source = await photo.readAsBytes();
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final ratio = math.min(
      1.0,
      1024 / math.max(descriptor.width, descriptor.height),
    );
    final width = math.max(1, (descriptor.width * ratio).floor()),
        height = math.max(1, (descriptor.height * ratio).floor());
    descriptor.dispose();
    buffer.dispose();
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

class AiService {
  static Future<Estimate> estimate(
    LocalDb store,
    String mode,
    RowData snapshot, {
    String note = '',
    List<String> imagePaths = const [],
  }) async {
    if (mode != 'log' && mode != 'consult') {
      throw ArgumentError.value(mode, 'mode');
    }
    final reply = await _send(
      store,
      mode,
      snapshot,
      (data) => Estimate.parse(data, logging: mode == 'log'),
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
      return text.trim();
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
  }) async {
    final provider = testProviderId == null
        ? await store.apis.active()
        : await store.apis.find(testProviderId);
    if (provider == null) {
      throw const ApiUnavailable('请先在设置中添加并启用 AI 接口');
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
      'refresh_advice' => '{"advice":"结合剩余可摄入额度和饮食限制给出两三句建议。如提及活动，单独说明。"}',
      'log' =>
        '{"items":[{"name":"食物名称与份量或运动名称","kcal":整数,"duration_minutes":运动分钟数或null}],"category":"早餐/午餐/晚餐/加餐/零食/运动","comment":"15字内简评","warning":布尔值,"next_meal_advice":"结合本次入账与今日风格给出下一餐建议"}',
      _ =>
        '{"items":[{"name":"食物名称与份量或运动名称","kcal":整数,"duration_minutes":运动分钟数或null}],"category":"早餐/午餐/晚餐/加餐/零食/运动","comment":"15字内简评","warning":布尔值,"rating":"推荐/谨慎/不建议","reason":"原因","advice":"简短建议"}',
    };
    final instruction = mode == 'test'
        ? '只回复 JSON 对象 {"ok":true}。'
        : '你是中文饮食和运动记录助手。模式 $mode。只输出一个 JSON 对象，结构为 $schema。'
              '今日累计已摄入是各餐合计，单餐摄入只统计该餐。摄入进度条以今日动态预算为终点。'
              '今日动态预算已计入运动消耗，最低为零。剩余可摄入 = 今日动态预算 − 累计已摄入。正数表示还可吃多少，负数表示已超出多少。'
              '记录饮食会减少剩余额度，记录运动消耗会增加剩余额度。不要建议用运动消耗剩余额度，也无需凑满额度。'
              '今日风格只是偏好，不能算作已完成运动。快照只含已入账记录。'
              '按今日风格分别给出策略：不运动侧重日常均衡用餐；轻量运动兼顾规律用餐和轻活动；超级运动可结合实际训练安排补水和训练前后用餐。'
              '只建议当前时段接下来可做的事，已经记录的餐次可回顾。log 模式的下一餐建议须按快照加上本次估算后的额度生成。'
              '按用户实际摄入份量或运动估算，不虚构未提供的食物或运动。不同菜品的多张图片请合并识别并逐项列出。若图片呈现餐前全貌和餐后剩余，或备注说明有剩余，请根据前后图和说明扣除剩余，估算实际摄入量及热量，同一份食物切勿重复累计。其余图片无备注时默认全吃。结合当前时间推断餐次。咨询仅估算。不要鼓励跳餐、过度限制或补偿运动。';
    final input = mode == 'test'
        ? '测试连接'
        : jsonEncode({'状态快照': snapshot, '用户输入': note});
    final payload = {
      'model': cfg.model.trim(),
      'messages': [
        {'role': 'system', 'content': instruction},
        {
          'role': 'user',
          'content': imagePaths.isEmpty
              ? input
              : [
                  {'type': 'text', 'text': input},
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
    final client = http.Client();
    final started = DateTime.now(), elapsed = Stopwatch()..start();
    Object? usage;
    var output = '', success = false;
    try {
      final res = await client
          .post(
            endpoint,
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${cfg.key.trim()}',
            },
            body: body,
          )
          .timeout(const Duration(seconds: 50));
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
        final error = envelope?['error'];
        final detail =
            (error is Map ? error['message']?.toString() ?? raw : raw)
                .replaceAll(cfg.key.trim(), '••••');
        throw FormatException(
          '服务返回 ${res.statusCode} · ${String.fromCharCodes(detail.runes.take(200))}',
        );
      }
      final choices = envelope?['choices'];
      final first = choices is List ? choices.firstOrNull : null;
      final message = first is Map ? first['message'] : null;
      final content = message is Map ? message['content'] : null;
      if (content is! String) {
        throw const FormatException('响应缺少消息正文');
      }
      output = content;
      final value = parse(decodeReply(content));
      success = true;
      return (value: value, latencyMs: elapsed.elapsedMilliseconds);
    } on TimeoutException {
      throw const FormatException('请求超时，请检查网络和模型地址');
    } finally {
      elapsed.stop();
      client.close();
      final counts = _tokenCounts(
        usage,
        instruction,
        input,
        imagePaths.length,
        output,
      );
      await store.db.insert('api_usage_logs', {
        'provider_id': provider.id,
        'logical_date': logicalDate(started),
        'request_type': mode,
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
      String.fromCharCodes(str('comment').runes.take(15)),
      data['warning'] == true,
      ['推荐', '谨慎', '不建议'].contains(rating) ? rating : '谨慎',
      str('reason'),
      logging || str('next_meal_advice').isNotEmpty
          ? str('next_meal_advice')
          : str('advice'),
    );
  }
}
