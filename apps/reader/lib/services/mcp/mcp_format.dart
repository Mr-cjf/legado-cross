import 'dart:convert';

/// 工具结果默认截断上限（兼容规范：`TRUNCATE_LIMIT = 100000`）。
const int mcpTruncateLimit = 100000;

/// `get_source` / `get_http_log` 结果截断上限（兼容规范：200000 字符）。
const int mcpDetailTruncateLimit = 200000;

/// `eval_js` 脚本大小上限（1 MiB）。
const int mcpEvalJsMaxBytes = 1024 * 1024;

const String _truncateSuffix = '\n…（内容过长，已截断）';

/// 按字符数截断文本；超过 [limit] 时追加截断提示，并保证总长度不超过 [limit]。
String truncateText(String text, int limit) {
  if (limit <= 0) return '';
  if (text.length <= limit) return text;
  if (limit <= _truncateSuffix.length) return _safeSubstring(text, limit);
  final keep = limit - _truncateSuffix.length;
  return '${_safeSubstring(text, keep)}$_truncateSuffix';
}

/// 截取前 [end] 个 code unit；若截断点落在代理对中间则回退一位，避免切断字符。
String _safeSubstring(String text, int end) {
  if (end <= 0) return '';
  if (end >= text.length) return text;
  final unit = text.codeUnitAt(end);
  if (unit >= 0xDC00 && unit <= 0xDFFF) {
    return text.substring(0, end - 1);
  }
  return text.substring(0, end);
}

/// 美化 JSON 输出（两空格缩进）。
String prettyJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);

/// 判断书源原文是否为 JSON（首个非空白非 BOM 字符为 `{` 或 `[`）。
bool looksLikeJsonSource(String text) {
  var start = 0;
  if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) start = 1;
  while (start < text.length) {
    final code = text.codeUnitAt(start);
    if (code != 0x20 && code != 0x09 && code != 0x0A && code != 0x0D) break;
    start++;
  }
  if (start >= text.length) return false;
  final first = text[start];
  return first == '{' || first == '[';
}
