import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';

import '../contracts/source_http_client.dart';
import 'charset_decoder.dart';

/// 基于 `dart:io HttpClient` 的书源 HTTP 客户端实现。
///
/// 已支持：自定义方法/请求头、文本与二进制请求体、字符集解码（显式 > 响应头 >
/// BOM > meta > UTF-8）、超时、重定向开关、Set-Cookie 收集与 [CookieStore] 注入。
///
/// 暂不支持（TODO）：
/// - `proxy`（HTTP/SOCKS5 代理）
/// - `dnsIp`（指定解析 IP）
/// - 重定向链中间响应的 Set-Cookie（dart:io 自动跟随重定向时仅返回最终响应头，
///   需要时请使用 `followRedirects: false` 自行处理）
class DartIoSourceHttpClient implements SourceHttpClient {
  DartIoSourceHttpClient({HttpClient? httpClient, this.cookieStore})
      : _client = httpClient ?? HttpClient();

  final HttpClient _client;

  /// 可选 Cookie 存储；非空时自动附加 Cookie 请求头并保存响应 Set-Cookie。
  final CookieStore? cookieStore;

  static const Set<String> _restrictedHeaders = <String>{
    'content-length',
    'host',
    'transfer-encoding',
    'connection',
  };

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    final stopwatch = Stopwatch()..start();
    final uri = Uri.parse(request.url);
    HttpClientRequest? httpReq;

    Future<SourceResponse> run() async {
      // TODO: request.proxy / request.dnsIp 暂未实现（需要平台网络能力）
      final req = await _client.openUrl(request.method, uri);
      httpReq = req;
      req.followRedirects = request.followRedirects;
      req.maxRedirects = 5;

      // 请求头
      String? existingCookie;
      for (final entry in request.headers.entries) {
        final name = entry.key;
        final lower = name.toLowerCase();
        if (lower == 'cookie') {
          existingCookie = entry.value;
          continue;
        }
        if (_restrictedHeaders.contains(lower)) continue;
        req.headers.set(name, entry.value, preserveHeaderCase: true);
      }

      // Cookie 注入
      final storeCookie = cookieStore?.getCookieHeader(request.url);
      if (storeCookie != null && storeCookie.isNotEmpty) {
        req.headers.set(
          HttpHeaders.cookieHeader,
          existingCookie != null && existingCookie.isNotEmpty
              ? '$existingCookie; $storeCookie'
              : storeCookie,
        );
      } else if (existingCookie != null && existingCookie.isNotEmpty) {
        req.headers.set(HttpHeaders.cookieHeader, existingCookie);
      }

      // 请求体
      if (request.bodyBytes != null) {
        final bytes = request.bodyBytes!;
        req.contentLength = bytes.length;
        req.add(bytes);
      } else if (request.body != null) {
        final bytes = _encodeBody(request.body!, request.charset);
        req.contentLength = bytes.length;
        req.add(bytes);
        _applyBodyCharset(req, request.charset);
      } else if (_methodAllowsBody(request.method)) {
        req.contentLength = 0;
      }

      final res = await req.close();
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      stopwatch.stop();

      final headers = <String, String>{};
      res.headers.forEach((name, values) {
        if (name.toLowerCase() == 'set-cookie') return;
        headers[name] = values.join(', ');
      });
      final setCookieHeaders = res.headers['set-cookie'] ?? const <String>[];
      final contentType = res.headers.contentType?.toString();
      final decoded = CharsetDecoder.decode(
        bytes,
        explicitCharset: request.charset,
        contentType: contentType,
      );

      final finalUrl = _resolveFinalUrl(request.url, res.redirects);
      if (setCookieHeaders.isNotEmpty) {
        cookieStore?.saveFromResponse(finalUrl, setCookieHeaders);
      }

      return SourceResponse(
        url: finalUrl,
        statusCode: res.statusCode,
        body: decoded.text,
        headers: headers,
        setCookieHeaders: setCookieHeaders,
        contentType: contentType,
        charset: decoded.charset,
        bodyBytes: bytes,
        duration: stopwatch.elapsed,
      );
    }

    try {
      return await run().timeout(request.timeout);
    } on TimeoutException {
      _safeAbort(httpReq);
      final uri = Uri.tryParse(request.url);
      final target = uri == null
          ? request.url
          : '${uri.host}${uri.path.isEmpty ? '/' : uri.path}';
      throw TimeoutException(
        '请求超时（${request.timeout.inMilliseconds}ms）: $target',
      );
    } catch (_) {
      _safeAbort(httpReq);
      rethrow;
    }
  }

  @override
  void close() {
    _client.close(force: true);
  }

  static void _safeAbort(HttpClientRequest? req) {
    if (req == null) return;
    try {
      req.abort();
    } catch (_) {
      // 请求可能已结束，忽略
    }
  }

  static bool _methodAllowsBody(String method) {
    final m = method.toUpperCase();
    return m == 'POST' || m == 'PUT' || m == 'PATCH';
  }

  static List<int> _encodeBody(String body, String? charset) {
    final name = charset?.trim().toLowerCase();
    if (name == null || name.isEmpty || name == 'utf-8' || name == 'utf8') {
      return utf8.encode(body);
    }
    try {
      final encoding = Charset.getByName(name);
      if (encoding != null) return encoding.encode(body);
    } catch (_) {
      // 回退 UTF-8
    }
    return utf8.encode(body);
  }

  static void _applyBodyCharset(HttpClientRequest req, String? charset) {
    if (charset == null || charset.trim().isEmpty) return;
    final contentType = req.headers.contentType;
    if (contentType == null) return;
    if (contentType.parameters.containsKey('charset')) return;
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      '$contentType; charset=${charset.trim()}',
    );
  }

  static String _resolveFinalUrl(String originalUrl, List<RedirectInfo> redirects) {
    var current = originalUrl;
    for (final r in redirects) {
      final base = Uri.tryParse(current);
      final target = r.location;
      if (base == null) continue;
      current = target.isAbsolute
          ? target.toString()
          : base.resolveUri(target).toString();
    }
    return current;
  }
}
