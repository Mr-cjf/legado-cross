import 'dart:convert';

/// HTTP 日志脱敏与截断工具。
///
/// 对应兼容规范第 2 节 `get_http_log`：日志已脱敏，请求/响应体各 ≤8 KiB。
class HttpLogSanitizer {
  HttpLogSanitizer._();

  /// 脱敏替换文本。
  static const String redacted = '***';

  /// 单条日志请求/响应体上限（8 KiB）。
  static const int maxBodyBytes = 8 * 1024;

  static const String _truncatedSuffix = '\n…[已截断]';

  static const Set<String> _sensitiveHeaderNames = <String>{
    'authorization',
    'proxy-authorization',
    'cookie',
    'set-cookie',
    'x-api-key',
    'api-key',
    'x-auth-token',
    'x-access-token',
    'x-legado-token',
    'auth',
    'session_id',
    'session-id',
  };

  /// 归一化（小写、去除 `_`/`-`/空白、解码百分号编码）后的敏感字段名。
  static const Set<String> _sensitiveNames = <String>{
    'password',
    'passwd',
    'pwd',
    'pass',
    'token',
    'accesstoken',
    'refreshtoken',
    'idtoken',
    'secret',
    'clientsecret',
    'secretkey',
    'accesskey',
    'apikey',
    'authorization',
    'auth',
    'cookie',
    'session',
    'sessionid',
    'sid',
    'sign',
    'ticket',
  };

  /// JSON 字段：字符串值或数字/布尔/null 等裸值均替换为 `"***"`。
  static final RegExp _jsonField = RegExp(
    r'("((?:[^"\\]|\\.)*)"\s*:\s*)(?:"(?:[^"\\]|\\.)*"|[^"{\[\s,}][^,}\s]*)',
  );

  /// 表单 / 查询串 / `key=value` 文本字段。
  static final RegExp _keyValueField = RegExp(
    r'''([A-Za-z0-9_.%+\-]+)=([^&\s"'<>]+)''',
  );

  /// `key: value` 文本字段。
  static final RegExp _colonField = RegExp(
    r'''([A-Za-z][A-Za-z0-9_.\-]*)(\s*:\s*)(?!\*\*\*)([^\r\n,;}"']+)''',
  );

  /// 归一化时移除的分隔符：`_`、`-` 与空白。
  static final RegExp _separators = RegExp(r'[_\-\s]');

  /// 归一化字段名：解码 query 百分号编码（非法编码容错保留原文），转小写并去除
  /// `_`、`-` 与空白，使 `access_token` / `accessToken` / `access-token` 等价。
  static String _normalizeName(String name) {
    var decoded = name;
    try {
      decoded = Uri.decodeQueryComponent(name);
    } catch (_) {
      // 非法百分号编码：按原文归一化。
    }
    return decoded.trim().toLowerCase().replaceAll(_separators, '');
  }

  /// 归一化是否会改写字段名：纯小写字母数字时归一化结果与原串一致。
  static bool _needsNormalization(String name) {
    for (var i = 0; i < name.length; i++) {
      final unit = name.codeUnitAt(i);
      final isLower = unit >= 0x61 && unit <= 0x7A;
      final isDigit = unit >= 0x30 && unit <= 0x39;
      if (!isLower && !isDigit) return true;
    }
    return false;
  }

  /// 便宜剪枝：纯小写字母数字字段名直接查表，其余再走百分号解码与归一化。
  static bool _isSensitiveName(String name) {
    if (name.isEmpty) return false;
    if (!_needsNormalization(name)) return _sensitiveNames.contains(name);
    return _sensitiveNames.contains(_normalizeName(name));
  }

  /// 脱敏请求/响应头：敏感头值替换为 [redacted]，键名保持原样。
  static Map<String, String> sanitizeHeaders(Map<String, String> headers) {
    if (headers.isEmpty) return const <String, String>{};
    final result = <String, String>{};
    for (final entry in headers.entries) {
      result[entry.key] = isSensitiveHeader(entry.key)
          ? redacted
          : entry.value;
    }
    return result;
  }

  /// 判断请求/响应头是否属于敏感头。
  static bool isSensitiveHeader(String name) {
    final lower = name.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (_sensitiveHeaderNames.contains(lower)) return true;
    return lower.contains('token') ||
        lower.contains('secret') ||
        lower.contains('api-key') ||
        lower.contains('apikey') ||
        lower.contains('password');
  }

  /// 脱敏并截断请求/响应体（UTF-8 字节数 ≤ [maxBodyBytes]）。
  ///
  /// 先截断再脱敏：正则只扫描有界前缀，避免超大响应体（如 1MB HTML）长时间
  /// 阻塞 UI 线程；超出 [maxBodyBytes] 的后缀本就会被截掉，不影响脱敏结果。
  static String? sanitizeBody(String? body) {
    if (body == null) return null;
    final bounded = truncateUtf8(body, maxBodyBytes * 4);
    return truncateUtf8(redactBody(bounded), maxBodyBytes);
  }

  /// 脱敏 URL 查询串中的敏感参数值（如 `token=secret` → `token=***`）。
  static String sanitizeUrl(String url) {
    if (url.isEmpty) return url;
    return _redactKeyValueFields(url);
  }

  /// 仅脱敏（不截断）：支持 JSON 字段、表单/查询串、`key: value` 文本。
  static String redactBody(String body) {
    if (body.isEmpty) return body;
    var result = body.replaceAllMapped(_jsonField, (match) {
      if (!_isSensitiveName(match[2]!)) return match[0]!;
      return '${match[1]}"$redacted"';
    });
    result = _redactKeyValueFields(result);
    result = result.replaceAllMapped(_colonField, (match) {
      if (!_isSensitiveName(match[1]!)) return match[0]!;
      return '${match[1]}${match[2]}$redacted';
    });
    return result;
  }

  static String _redactKeyValueFields(String text) {
    return text.replaceAllMapped(_keyValueField, (match) {
      if (!_isSensitiveName(match[1]!)) return match[0]!;
      return '${match[1]}=$redacted';
    });
  }

  /// 按 UTF-8 字节截断到不超过 [maxBytes]，保证不截断多字节字符。
  static String truncateUtf8(String text, int maxBytes) {
    if (maxBytes <= 0) return '';
    final bytes = utf8.encode(text);
    if (bytes.length <= maxBytes) return text;
    final suffixBytes = utf8.encode(_truncatedSuffix).length;
    final suffix = maxBytes > suffixBytes ? _truncatedSuffix : '';
    final limit = maxBytes - utf8.encode(suffix).length;
    var end = limit;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return '${utf8.decode(bytes.sublist(0, end), allowMalformed: false)}$suffix';
  }
}
