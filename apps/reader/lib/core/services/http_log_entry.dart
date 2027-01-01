import 'http_log_sanitizer.dart';

/// 单条 HTTP 日志（已脱敏，请求/响应体各 ≤8 KiB）。
class HttpLogEntry {
  /// 构造时统一脱敏：URL 查询串、请求/响应头、请求/响应体与错误文本。
  HttpLogEntry({
    required this.id,
    required this.time,
    required this.method,
    required String url,
    required this.statusCode,
    required this.durationMs,
    Map<String, String> requestHeaders = const <String, String>{},
    String? requestBody,
    Map<String, String> responseHeaders = const <String, String>{},
    String? responseBody,
    String? error,
    Map<String, String> metadata = const <String, String>{},
  }) : url = HttpLogSanitizer.sanitizeUrl(url),
       requestHeaders = HttpLogSanitizer.sanitizeHeaders(requestHeaders),
       requestBody = HttpLogSanitizer.sanitizeBody(requestBody),
       responseHeaders = HttpLogSanitizer.sanitizeHeaders(responseHeaders),
       responseBody = HttpLogSanitizer.sanitizeBody(responseBody),
       error = _sanitizeError(error),
       metadata = HttpLogSanitizer.sanitizeHeaders(metadata);

  static String? _sanitizeError(String? error) {
    if (error == null) return null;
    // 先截断到有界前缀再脱敏，避免超长错误文本的正则扫描拖慢日志构造。
    final bounded = HttpLogSanitizer.truncateUtf8(
      error,
      HttpLogSanitizer.maxBodyBytes * 4,
    );
    return HttpLogSanitizer.truncateUtf8(
      HttpLogSanitizer.sanitizeUrl(HttpLogSanitizer.redactBody(bounded)),
      HttpLogSanitizer.maxBodyBytes,
    );
  }

  /// 单条日志请求/响应体上限（8 KiB）。
  static const int maxBodyBytes = HttpLogSanitizer.maxBodyBytes;

  final int id;
  final DateTime time;
  final String method;
  final String url;

  /// HTTP 状态码；网络异常等无响应场景为 null。
  final int? statusCode;
  final int durationMs;
  final Map<String, String> requestHeaders;
  final String? requestBody;
  final Map<String, String> responseHeaders;
  final String? responseBody;
  final String? error;

  /// 固定诊断 metadata（仅枚举/计数等非敏感字段；未提供时为空）。
  final Map<String, String> metadata;

  /// 摘要行：`#<id> <时间> <方法> <url> -> <statusCode> <duration>ms`。
  String get summaryLine {
    final status = statusCode?.toString() ?? 'ERR';
    return '#$id ${formatTime(time)} $method $url -> $status ${durationMs}ms';
  }

  /// 单条详情文本（已脱敏，供 MCP `get_http_log` 等复用）。
  String formatDetail() {
    final buffer = StringBuffer()
      ..writeln('id: $id')
      ..writeln('time: ${formatTime(time)}')
      ..writeln('method: $method')
      ..writeln('url: $url')
      ..writeln('statusCode: ${statusCode ?? '-'}')
      ..writeln('durationMs: $durationMs');
    if (error != null) {
      buffer.writeln('error: $error');
    }
    if (metadata.isNotEmpty) {
      buffer.writeln('--- metadata ---');
      for (final entry in metadata.entries) {
        buffer.writeln('${entry.key}: ${entry.value}');
      }
    }
    buffer.writeln('--- request headers ---');
    _writeHeaders(buffer, requestHeaders);
    buffer.writeln('--- request body ---');
    buffer.writeln(requestBody ?? '(无)');
    buffer.writeln('--- response headers ---');
    _writeHeaders(buffer, responseHeaders);
    buffer.writeln('--- response body ---');
    buffer.writeln(responseBody ?? '(无)');
    return buffer.toString();
  }

  static void _writeHeaders(StringBuffer buffer, Map<String, String> headers) {
    if (headers.isEmpty) {
      buffer.writeln('(无)');
      return;
    }
    for (final entry in headers.entries) {
      buffer.writeln('${entry.key}: ${entry.value}');
    }
  }

  /// 格式化为 `yyyy-MM-dd HH:mm:ss`（本地时间）。
  static String formatTime(DateTime time) {
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }
}
