/// OpenAI 兼容的 `/audio/speech`（TTS）HTTP 客户端。
///
/// 只负责一次请求：拼装 URL / 请求头 / JSON 请求体，返回 MP3 字节；
/// 状态码非 200、空响应、超时或缺少 API Key 都抛出 [OpenAiTtsException]。
/// 异常消息只包含状态码与截断后的简短响应片段，绝不包含 API Key 或用户正文。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 可注入的 HTTP 请求描述（便于单测离线验证请求内容）。
class OpenAiTtsHttpRequest {
  const OpenAiTtsHttpRequest({
    required this.uri,
    required this.headers,
    required this.body,
  });

  final Uri uri;
  final Map<String, String> headers;
  final String body;
}

/// 可注入的 HTTP 响应描述。
class OpenAiTtsHttpResponse {
  const OpenAiTtsHttpResponse({
    required this.statusCode,
    required this.body,
  });

  final int statusCode;
  final List<int> body;
}

/// 可注入的 HTTP 发送器：默认实现基于 `dart:io` 的 [HttpClient]。
typedef OpenAiTtsSender =
    Future<OpenAiTtsHttpResponse> Function(OpenAiTtsHttpRequest request);

/// OpenAI 兼容 TTS 调用失败。
class OpenAiTtsException implements Exception {
  const OpenAiTtsException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// OpenAI 兼容语音合成客户端。
///
/// - `POST {baseUrl}/audio/speech`
/// - 请求头：`Authorization: Bearer <key>`、`content-type: application/json`
/// - 请求体：`{model, input, voice, response_format: 'mp3'}`
/// - 仅 200 视为成功，返回音频字节。
class OpenAiTtsClient {
  OpenAiTtsClient({
    required String baseUrl,
    Future<String> Function()? apiKeyProvider,
    String? apiKey,
    String model = 'tts-1',
    OpenAiTtsSender? sender,
    this.timeout = const Duration(seconds: 30),
  }) : baseUrl = baseUrl.trim(),
       model = model.trim().isEmpty ? 'tts-1' : model.trim(),
       _apiKeyProvider = apiKeyProvider ??
           (apiKey != null ? () async => apiKey : null),
       _sender = sender ?? _defaultSender;

  /// 服务基址，例如 `https://api.openai.com/v1`。
  final String baseUrl;

  /// 模型名，默认 `tts-1`。
  final String model;

  /// 单次请求超时。
  final Duration timeout;

  final Future<String> Function()? _apiKeyProvider;
  final OpenAiTtsSender _sender;

  /// 规范化音色：去掉 `openai:` 前缀；空值回退 `alloy`；其他值原样。
  static String normalizeVoice(String? voiceId) {
    var value = (voiceId ?? '').trim();
    if (value.toLowerCase().startsWith('openai:')) {
      value = value.substring('openai:'.length).trim();
    }
    if (value.isEmpty) return 'alloy';
    return value;
  }

  /// 合成 [text] 为 MP3 字节；[voiceId] 支持 `openai:` 前缀与中文池 id 映射后的值。
  Future<List<int>> synthesize({
    required String text,
    String? voiceId,
  }) async {
    final trimmedBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    if (trimmedBase.isEmpty) {
      throw const OpenAiTtsException('OpenAI TTS 未配置 Base URL');
    }
    final key = (await _readApiKey())?.trim() ?? '';
    if (key.isEmpty) {
      throw const OpenAiTtsException('OpenAI TTS 未配置 API Key');
    }
    final Uri uri;
    try {
      uri = Uri.parse('$trimmedBase/audio/speech');
    } catch (_) {
      throw const OpenAiTtsException('OpenAI TTS Base URL 无效');
    }
    final voice = normalizeVoice(voiceId);
    final body = jsonEncode(<String, Object?>{
      'model': model,
      'input': text,
      'voice': voice,
      'response_format': 'mp3',
    });
    final request = OpenAiTtsHttpRequest(
      uri: uri,
      headers: <String, String>{
        'Authorization': 'Bearer $key',
        'content-type': 'application/json',
        'accept': 'audio/mpeg',
      },
      body: body,
    );
    OpenAiTtsHttpResponse response;
    try {
      response = await _sender(request).timeout(timeout);
    } on TimeoutException {
      throw OpenAiTtsException(
        'OpenAI TTS 请求超时（${timeout.inSeconds}s）',
      );
    } on OpenAiTtsException {
      rethrow;
    } catch (e) {
      // 不把异常文本里的 URL 查询参数或请求细节带出去，只给简短类型描述。
      throw OpenAiTtsException('OpenAI TTS 请求失败：${e.runtimeType}');
    }
    if (response.statusCode != 200) {
      final snippet = _shortSnippet(response.body);
      throw OpenAiTtsException(
        'OpenAI TTS 请求失败（HTTP ${response.statusCode}）'
        '${snippet.isEmpty ? '' : '：$snippet'}',
      );
    }
    if (response.body.isEmpty) {
      throw const OpenAiTtsException('OpenAI TTS 返回了空音频');
    }
    return response.body;
  }

  Future<String?> _readApiKey() async {
    final provider = _apiKeyProvider;
    if (provider == null) return null;
    try {
      return await provider();
    } catch (_) {
      return null;
    }
  }

  /// 截断响应片段并去掉控制字符，避免把长响应或换行带进提示。
  static String _shortSnippet(List<int> bytes) {
    if (bytes.isEmpty) return '';
    String text;
    try {
      text = utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return '';
    }
    final oneLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (oneLine.length <= 120) return oneLine;
    return '${oneLine.substring(0, 120)}…';
  }

  static Future<OpenAiTtsHttpResponse> _defaultSender(
    OpenAiTtsHttpRequest request,
  ) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(request.uri);
      request.headers.forEach((name, value) {
        req.headers.set(name, value);
      });
      final payload = utf8.encode(request.body);
      req.contentLength = payload.length;
      req.add(payload);
      final res = await req.close();
      final bytes = <int>[];
      await for (final chunk in res) {
        bytes.addAll(chunk);
      }
      return OpenAiTtsHttpResponse(statusCode: res.statusCode, body: bytes);
    } finally {
      client.close(force: true);
    }
  }
}
