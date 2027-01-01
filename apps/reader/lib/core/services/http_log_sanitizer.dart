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

  /// 截断标记的 UTF-8 字节数（预计算常量，避免每次截断都重新编码标记）。
  static final int _truncatedSuffixBytes = utf8.encode(_truncatedSuffix).length;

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

  // 表单 / 查询串 `key=value` 与 `key: value` 的字段识别改为手写线性扫描，
  // 字符类与原正则逐一对齐（见 _redactKeyValueFields / _redactColonFields）：
  //   `([A-Za-z0-9_.%+\-]+)=([^&\s"'<>]+)`
  //   `([A-Za-z][A-Za-z0-9_.\-]*)(\s*:\s*)(?!\*\*\*)([^\r\n,;}"']+)`
  // 原因：这两条正则的 key 量词在每个起点都会重扫到串尾，32KiB 连续 token
  // （base64 / hex 等超长 `[A-Za-z0-9_.%+\-]` 串）上退化成 O(n²)，单段文本
  // 就要数秒，直接卡住 UI 线程。

  static bool _isAsciiAlpha(int c) =>
      (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

  static bool _isAsciiDigit(int c) => c >= 0x30 && c <= 0x39;

  /// `[A-Za-z0-9_.%+\-]`：`key=value` 的 key 字符。
  static bool _isKeyValueKeyChar(int c) =>
      _isAsciiAlpha(c) ||
      _isAsciiDigit(c) ||
      c == 0x5F || // _
      c == 0x2E || // .
      c == 0x25 || // %
      c == 0x2B || // +
      c == 0x2D; // -

  /// `[A-Za-z0-9_.\-]`：`key: value` 的 key 续字符（首字符另要求字母）。
  static bool _isColonKeyChar(int c) =>
      _isAsciiAlpha(c) ||
      _isAsciiDigit(c) ||
      c == 0x5F || // _
      c == 0x2E || // .
      c == 0x2D; // -

  /// Dart `RegExp` 的 `\s` 语义：ECMAScript WhiteSpace + LineTerminator。
  static bool _isSpace(int c) {
    if (c == 0x20 || (c >= 0x09 && c <= 0x0D)) return true;
    if (c == 0xA0 || c == 0xFEFF || c == 0x1680) return true;
    if (c >= 0x2000 && c <= 0x200A) return true;
    return c == 0x2028 ||
        c == 0x2029 ||
        c == 0x202F ||
        c == 0x205F ||
        c == 0x3000;
  }

  /// `[^&\s"'<>]`：`key=value` 的 value 字符。
  static bool _isKeyValueValueChar(int c) =>
      c != 0x26 && // &
      c != 0x22 && // "
      c != 0x27 && // '
      c != 0x3C && // <
      c != 0x3E && // >
      !_isSpace(c);

  /// `[^\r\n,;}"']`：`key: value` 的 value 字符。
  static bool _isColonValueChar(int c) =>
      c != 0x0D && // \r
      c != 0x0A && // \n
      c != 0x2C && // ,
      c != 0x3B && // ;
      c != 0x7D && // }
      c != 0x22 && // "
      c != 0x27; // '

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
    result = _redactColonFields(result);
    return result;
  }

  /// 脱敏 `key=value` 字段，等价于
  /// `text.replaceAllMapped(/([A-Za-z0-9_.%+\-]+)=([^&\s"'<>]+)/, ...)` 的
  /// 最左匹配 + 非重叠消费语义，但只做一次线性扫描。
  static String _redactKeyValueFields(String text) {
    final length = text.length;
    if (!text.contains('=')) return text;
    final out = StringBuffer();
    var copied = 0; // text[0..copied) 已写入 out（或确定原样保留）
    var i = 0;
    while (i < length) {
      if (!_isKeyValueKeyChar(text.codeUnitAt(i))) {
        i++;
        continue;
      }
      var keyEnd = i;
      while (keyEnd < length && _isKeyValueKeyChar(text.codeUnitAt(keyEnd))) {
        keyEnd++;
      }
      // key 贪婪吃满整段：若段尾不是 `=`，或 `=` 后的 value 为空，则段内任何
      // 起点都会同样失败，整段跳到段尾即可（原正则在此处逐起点重扫）。
      if (keyEnd < length && text.codeUnitAt(keyEnd) == 0x3D) {
        final valueStart = keyEnd + 1;
        var valueEnd = valueStart;
        while (valueEnd < length &&
            _isKeyValueValueChar(text.codeUnitAt(valueEnd))) {
          valueEnd++;
        }
        if (valueEnd > valueStart) {
          final key = text.substring(i, keyEnd);
          if (_isSensitiveName(key)) {
            out.write(text.substring(copied, i));
            out.write(key);
            out.write('=$redacted');
            copied = valueEnd;
          }
          // 无论是否敏感都吃掉整个 value：value 内部不再作为新的 key=value
          // 匹配（与 replaceAllMapped 的非重叠消费一致）。
          i = valueEnd;
          continue;
        }
      }
      i = keyEnd;
    }
    if (copied == 0) return text;
    out.write(text.substring(copied));
    return out.toString();
  }

  /// 脱敏 `key: value` 字段，等价于
  /// `text.replaceAllMapped(/([A-Za-z][A-Za-z0-9_.\-]*)(\s*:\s*)(?!\*\*\*)([^\r\n,;}"']+)/, ...)`
  /// 的最左匹配 + 非重叠消费语义，但只做一次线性扫描。
  static String _redactColonFields(String text) {
    final length = text.length;
    if (!text.contains(':')) return text;
    final out = StringBuffer();
    var copied = 0;
    var i = 0;
    while (i < length) {
      if (!_isAsciiAlpha(text.codeUnitAt(i))) {
        i++;
        continue;
      }
      var keyEnd = i;
      while (keyEnd < length && _isColonKeyChar(text.codeUnitAt(keyEnd))) {
        keyEnd++;
      }
      // 同 key=value：key 停下的位置决定后续 `\s*:`，段内更短的 key 都到不了
      // 冒号，因此失败时整段跳过。
      var colon = keyEnd;
      while (colon < length && _isSpace(text.codeUnitAt(colon))) {
        colon++;
      }
      if (colon < length && text.codeUnitAt(colon) == 0x3A) {
        // `(\s*:\s*)` 的第二段空白贪婪吃满后回溯，等价于在
        // [colon + 1, 空白段末尾] 内取最大的合法 value 起点。
        var wsEnd = colon + 1;
        while (wsEnd < length && _isSpace(text.codeUnitAt(wsEnd))) {
          wsEnd++;
        }
        var valueStart = -1;
        for (var t = wsEnd; t > colon; t--) {
          if (t >= length) continue;
          if (!_isColonValueChar(text.codeUnitAt(t))) continue;
          if (text.startsWith('***', t)) continue; // (?!\*\*\*)
          valueStart = t;
          break;
        }
        if (valueStart > colon) {
          var valueEnd = valueStart;
          while (valueEnd < length &&
              _isColonValueChar(text.codeUnitAt(valueEnd))) {
            valueEnd++;
          }
          final key = text.substring(i, keyEnd);
          if (_isSensitiveName(key)) {
            out.write(text.substring(copied, i));
            out.write(key);
            out.write(text.substring(keyEnd, valueStart)); // `\s*:\s*`
            out.write(redacted);
            copied = valueEnd;
          }
          i = valueEnd;
          continue;
        }
      }
      i = keyEnd;
    }
    if (copied == 0) return text;
    out.write(text.substring(copied));
    return out.toString();
  }

  /// 按 UTF-8 字节截断到不超过 [maxBytes]，保证不截断多字节字符。
  ///
  /// 不对整个 [text] 做 `utf8.encode`：UTF-8 字节数恒不小于 UTF-16 码元数，
  /// 码元数超过预算即必然截断，且满足预算的前缀最多只有 [maxBytes] 个码元，
  /// 因此只编码这段有界前缀，再按字节预算回退到字符边界。
  static String truncateUtf8(String text, int maxBytes) {
    if (maxBytes <= 0) return '';
    // 只有码元数未超预算（文本本身有界）时才允许全文编码判定是否超预算。
    if (text.length <= maxBytes && utf8.encode(text).length <= maxBytes) {
      return text;
    }
    final suffix = maxBytes > _truncatedSuffixBytes ? _truncatedSuffix : '';
    final limit = maxBytes - (suffix.isEmpty ? 0 : _truncatedSuffixBytes);
    // 满足字节预算的前缀最多 limit 个码元；不切断代理对（孤立高代理编码后
    // 会变成 U+FFFD，语义不等价）。
    var headEnd = limit < text.length ? limit : text.length;
    if (headEnd < text.length && headEnd > 0) {
      final unit = text.codeUnitAt(headEnd - 1);
      if (unit >= 0xD800 && unit <= 0xDBFF) headEnd -= 1;
    }
    final headBytes = utf8.encode(text.substring(0, headEnd));
    var end = headBytes.length < limit ? headBytes.length : limit;
    while (end > 0 && end < headBytes.length && (headBytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return '${utf8.decode(headBytes.sublist(0, end))}$suffix';
  }
}
