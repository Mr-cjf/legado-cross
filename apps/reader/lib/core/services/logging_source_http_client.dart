import '../contracts/source_http_client.dart';
import 'http_log_store.dart';

/// 带日志记录的 [SourceHttpClient] 装饰器。
///
/// 包装任意内层客户端，每次 [send] 结束时（含异常）向 [logStore] 记录一条日志，
/// 脱敏与截断由 [HttpLogStore] 完成。
class LoggingSourceHttpClient implements SourceHttpClient {
  LoggingSourceHttpClient({required this.inner, required this.logStore});

  final SourceHttpClient inner;
  final HttpLogStore logStore;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    final stopwatch = Stopwatch()..start();
    try {
      final response = await inner.send(request);
      stopwatch.stop();
      logStore.record(
        method: request.method,
        url: request.url,
        statusCode: response.statusCode,
        durationMs: stopwatch.elapsedMilliseconds,
        requestHeaders: request.headers,
        requestBody: _requestBody(request),
        responseHeaders: response.headers,
        responseBody: _responseBody(response),
      );
      return response;
    } catch (error) {
      stopwatch.stop();
      logStore.record(
        method: request.method,
        url: request.url,
        statusCode: null,
        durationMs: stopwatch.elapsedMilliseconds,
        requestHeaders: request.headers,
        requestBody: _requestBody(request),
        error: error.toString(),
      );
      rethrow;
    }
  }

  @override
  void close() => inner.close();

  static String? _requestBody(SourceRequest request) {
    final bytes = request.bodyBytes;
    if (bytes != null) return '<二进制 ${bytes.length} 字节>';
    return request.body;
  }

  static String? _responseBody(SourceResponse response) {
    if (response.body.isNotEmpty) return response.body;
    final bytes = response.bodyBytes;
    if (bytes != null && bytes.isNotEmpty) {
      return '<二进制 ${bytes.length} 字节>';
    }
    return response.body;
  }
}
