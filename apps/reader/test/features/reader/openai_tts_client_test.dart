import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/openai_tts_client.dart';

void main() {
  test('synthesize 发送正确 URL / 请求头 / 请求体并返回 200 音频字节', () async {
    OpenAiTtsHttpRequest? seen;
    final client = OpenAiTtsClient(
      baseUrl: 'https://tts.example.com/v1/',
      apiKey: 'sk-secret-key',
      model: 'tts-1-hd',
      sender: (request) async {
        seen = request;
        return const OpenAiTtsHttpResponse(
          statusCode: 200,
          body: <int>[1, 2, 3, 4],
        );
      },
    );
    final bytes = await client.synthesize(text: '你好世界', voiceId: 'openai:nova');
    expect(bytes, <int>[1, 2, 3, 4]);
    expect(seen, isNotNull);
    expect(seen!.uri.toString(), 'https://tts.example.com/v1/audio/speech');
    expect(seen!.headers['Authorization'], 'Bearer sk-secret-key');
    expect(seen!.headers['content-type'], 'application/json');
    final body = jsonDecode(seen!.body) as Map<String, dynamic>;
    expect(body['model'], 'tts-1-hd');
    expect(body['input'], '你好世界');
    expect(body['voice'], 'nova');
    expect(body['response_format'], 'mp3');
  });

  test('voice 规范化：openai: 前缀剥离、空值回退 alloy、其他原样', () async {
    final voices = <String>[];
    final client = OpenAiTtsClient(
      baseUrl: 'https://tts.example.com/v1',
      apiKeyProvider: () async => 'k',
      sender: (request) async {
        voices.add(
          (jsonDecode(request.body) as Map<String, dynamic>)['voice']
              as String,
        );
        return const OpenAiTtsHttpResponse(statusCode: 200, body: <int>[9]);
      },
    );
    await client.synthesize(text: 'a', voiceId: 'openai:alloy');
    await client.synthesize(text: 'a', voiceId: 'shimmer');
    await client.synthesize(text: 'a', voiceId: '  ');
    await client.synthesize(text: 'a', voiceId: null);
    expect(voices, <String>['alloy', 'shimmer', 'alloy', 'alloy']);
    expect(OpenAiTtsClient.normalizeVoice('openai:'), 'alloy');
    expect(OpenAiTtsClient.normalizeVoice('OPENAI:echo'), 'echo');
  });

  test('apiKeyProvider 在请求时读取；缺失 key 抛异常且不发请求', () async {
    var calls = 0;
    final client = OpenAiTtsClient(
      baseUrl: 'https://tts.example.com/v1',
      apiKeyProvider: () async {
        calls++;
        return '';
      },
      sender: (request) async {
        fail('缺少 key 不应发起请求');
      },
    );
    await expectLater(
      client.synthesize(text: '正文不应出现在错误里'),
      throwsA(
        isA<OpenAiTtsException>().having(
          (e) => e.message,
          'message',
          contains('API Key'),
        ),
      ),
    );
    expect(calls, 1);

    final noProvider = OpenAiTtsClient(
      baseUrl: 'https://tts.example.com/v1',
      sender: (request) async => fail('缺少 key 不应发起请求'),
    );
    await expectLater(
      noProvider.synthesize(text: 'x'),
      throwsA(isA<OpenAiTtsException>()),
    );
  });

  test('非 200 抛异常：含状态码与简短响应，不含 key / 正文', () async {
    const secretInput = '用户私密正文ABC';
    final client = OpenAiTtsClient(
      baseUrl: 'https://tts.example.com/v1',
      apiKey: 'sk-top-secret',
      sender: (request) async => OpenAiTtsHttpResponse(
        statusCode: 401,
        body: utf8.encode('{"error":{"message":"Incorrect API key provided"}}'),
      ),
    );
    try {
      await client.synthesize(text: secretInput, voiceId: 'alloy');
      fail('应抛出异常');
    } on OpenAiTtsException catch (e) {
      expect(e.message, contains('401'));
      expect(e.message, contains('Incorrect API key provided'));
      expect(e.message, isNot(contains('sk-top-secret')));
      expect(e.message, isNot(contains(secretInput)));
    }
    // 响应过长时截断。
    final longClient = OpenAiTtsClient(
      baseUrl: 'https://tts.example.com/v1',
      apiKey: 'k',
      sender: (request) async => OpenAiTtsHttpResponse(
        statusCode: 500,
        body: utf8.encode('e' * 1000),
      ),
    );
    try {
      await longClient.synthesize(text: 'x');
      fail('应抛出异常');
    } on OpenAiTtsException catch (e) {
      expect(e.message.length, lessThan(200));
      expect(e.message, contains('500'));
    }
  });

  test('200 空响应视为失败；超时抛异常', () async {
    final emptyClient = OpenAiTtsClient(
      baseUrl: 'https://tts.example.com/v1',
      apiKey: 'k',
      sender: (request) async =>
          const OpenAiTtsHttpResponse(statusCode: 200, body: <int>[]),
    );
    await expectLater(
      emptyClient.synthesize(text: 'x'),
      throwsA(isA<OpenAiTtsException>()),
    );

    final never = Completer<OpenAiTtsHttpResponse>();
    final slowClient = OpenAiTtsClient(
      baseUrl: 'https://tts.example.com/v1',
      apiKey: 'k',
      timeout: const Duration(milliseconds: 20),
      sender: (request) => never.future,
    );
    await expectLater(
      slowClient.synthesize(text: 'x'),
      throwsA(
        isA<OpenAiTtsException>().having(
          (e) => e.message,
          'message',
          contains('超时'),
        ),
      ),
    );
  });
}
