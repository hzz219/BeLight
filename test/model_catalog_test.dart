import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pure_deficit/model_catalog.dart';

const secret = 'synthetic-offline-secret';

void main() {
  for (final (label, path) in [
    ('OpenAI', '/v1/models'),
    ('智谱', '/api/paas/v4/models'),
    ('DeepSeek', '/models'),
    ('通义千问', '/api/v1/models'),
    ('Gemini', '/v1beta/models'),
    (
      'https://api.openai.com.example:8443/private/v3/chat/completions/',
      '/private/v3/models',
    ),
    ('https://gateway.example', '/v1/models'),
  ]) {
    test('精确路由、鉴权、分页、元数据 $label', () async {
      final endpoint = chatEndpoint(presets[label] ?? label)!;
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        expect(r.url.origin, endpoint.origin);
        expect(r.url.path, path);
        expect(r.method, 'GET');
        expect(r.followRedirects, isFalse);
        expect(r.url.toString(), isNot(contains(secret)));
        expect(r.body, isEmpty);
        final gemini = label == 'Gemini';
        expect(r.headers['Authorization'], gemini ? null : 'Bearer $secret');
        expect(r.headers['x-goog-api-key'], gemini ? secret : null);
        final q = r.url.queryParameters;
        final first = calls == 1;
        final id = first ? 'Next.Model-V1' : 'only_text';
        if (label == '通义千问') expect(q['page_no'], '$calls');
        if (!first && label != '通义千问') {
          expect(q[gemini ? 'pageToken' : 'after'], 'next');
        }
        final result = switch (label) {
          'Gemini' => {
            'models': [
              {
                'name': 'models/$id',
                'supportedGenerationMethods': ['generateContent'],
              },
              {
                'name': 'models/skip',
                'supportedGenerationMethods': ['embedContent'],
              },
            ],
            if (first) 'nextPageToken': 'next',
          },
          '通义千问' => {
            'output': {
              'total': 2,
              'models': [
                {
                  'model': id,
                  'name': 'display',
                  'capabilities': [first ? 'VU' : 'TG'],
                },
              ],
            },
          },
          _ => {
            'data': [
              null,
              {'id': secret},
              {'id': 'bad id'},
              {
                'id': id,
                'input_modalities': ['text', if (first) 'image'],
              },
            ],
            'has_more': first,
            'last_id': 'next',
          },
        };
        return http.Response(jsonEncode(result), 200);
      });
      final models = await fetchModels(client, endpoint, secret);
      expect(calls, 2);
      expect(models.keys, ['Next.Model-V1', 'only_text']);
      if (label != 'Gemini') {
        expect(models.values, [ModelInput.vision, ModelInput.text]);
      }
    });
  }
  test('实机网络客户端仅访问本机假网关，拒绝 302 跳转', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = http.Client();
    addTearDown(() async {
      client.close();
      await server.close(force: true);
    });
    final paths = <String>[];
    server.listen((r) async {
      paths.add(r.uri.path);
      expect(r.headers.value('Authorization'), 'Bearer $secret');
      if (paths.length == 1) {
        await r.response.redirect(
          Uri.parse('http://127.0.0.1:${server.port}/wrong'),
        );
      } else {
        r.response.write('{"data":[{"id":"Exact.53"}]}');
        await r.response.close();
      }
    });
    final url = chatEndpoint('http://127.0.0.1:${server.port}/v1')!;
    await expectLater(
      fetchModels(client, url, secret),
      throwsA(isA<CatalogError>()),
    );
    expect((await fetchModels(client, url, secret)).keys, ['Exact.53']);
    expect(paths, ['/v1/models', '/v1/models']);
  });
  test('作废慢响应，不再发出下一页，错误不含凭据', () async {
    final slow = Completer<http.Response>();
    var calls = 0;
    final catalog = ModelCatalog(
      () => MockClient((r) async {
        calls++;
        if (calls == 1) return slow.future;
        return http.Response(secret, 401);
      }),
    );
    final uri = chatEndpoint(presets['智谱']!)!;
    catalog.load(uri, secret);
    await Future<void>.delayed(Duration.zero);
    catalog.load(uri, 'another-fake-key');
    await Future<void>.delayed(Duration.zero);
    slow.complete(
      http.Response(
        '{"data":[{"id":"old"}],"has_more":true,"last_id":"old"}',
        200,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(calls, 2);
    expect(catalog.error, '请检查密钥和访问权限');
    expect(catalog.models, isEmpty);
    catalog.dispose();
  });
  test('模糊分隔和能力提示', () {
    for (final term in ['53', 'glm53', 'GlM _ 5.3', 'GLM-5/3']) {
      expect(searchKey('glm-5.3-flash'), contains(searchKey(term)));
    }
    expect(modelInput('glm-5.3'), ModelInput.text);
    expect(modelInput('glm-5.3-flash'), ModelInput.vision);
    expect(modelInput('deepseek-flash'), ModelInput.vision);
    expect(modelInput('glm-unknown'), ModelInput.unknown);
    expect(modelInput('text-embedding'), ModelInput.other);
  });
}
