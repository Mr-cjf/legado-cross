/// 正文里字面 Unicode 转义序列（`\uXXXX` / `\u{...}`）的有界解码。
///
/// 部分书源接口把正文以 JSON 字符串二次下发（或转义未还原），客户端拿到的
/// 正文字面上就是 `\u53ea\u3002`、`\u003cbr\u003e` 这类**字面**转义序列。
/// 本模块只把它们还原成字符，不做完整的 JSON 解码，也不改动其它反斜杠
/// 转义，因此对正常正文是恒等变换、可安全地重复调用。
///
/// 处理范围（仅这两类）：
/// - `\uXXXX`：4 位十六进制（大小写不限）。高/低代理对（如
///   `\uD83D\uDE00`）合并为一个码点；孤立代理（单独的高代理或低代理）
///   原样保留，不替换为 U+FFFD；
/// - `\u{1-6 位十六进制}`：码点写法（如 `\u{1F600}` → 😀）；超出 Unicode
///   范围或落在代理区的原样保留。
///
/// 不处理（原样保留）：
/// - `\n`、`\r`、`\t`、`\"`、`\'`、`\b`、`\f` 等其它转义；
/// - 成对反斜杠 `\\`：`\\u0041` 整个保持原样（`\\` 是被转义的反斜杠，
///   后面的 `u0041` 不是转义序列的起点）。
///
/// Dart 源码里的字面写法：本文档与实现中的 `\uXXXX` 都是「反斜杠 + u」两个
/// 字符。测试与调用处要写 raw string（`r'\u0041'`）或普通字符串的
/// `'\\u0041'`；写成 `'\u0041'` 会在编译期就变成字符 `A`，测不到解码。
/// 本实现统一用字符码（`0x5C` 等）与 raw string 比较，不把反斜杠写进
/// 普通字符串字面量里。
///
/// 有界与幂等：解码可能产生新的字面序列（如 `\u005cu0041` 第一轮得到
/// `\u0041`，第二轮得到 `A`），所以最多迭代 [maxPasses] 轮（默认 2）；
/// 某一轮输出与输入一致时立即停止。对同一输入再次调用结果不变。
library;

/// 把正文中的字面 `\uXXXX` / `\u{...}` 序列解码为对应字符，其余文本原样保留。
///
/// [maxPasses] 为最多解码轮次（默认 2，`<= 0` 时不处理）。无字面 `\u`
/// 序列时直接返回 [input] 本身（不分配、不扫描）。
String decodeUnicodeEscapes(String input, {int maxPasses = 2}) {
  if (input.isEmpty || maxPasses <= 0) return input;
  if (!input.contains(_literalUnicodePrefix)) return input;
  var current = input;
  for (var pass = 0; pass < maxPasses; pass++) {
    final next = _decodePass(current);
    if (identical(next, current)) break;
    current = next;
  }
  return current;
}

/// 单轮扫描：只替换可解码的 `\uXXXX` / `\u{...}`；一轮无变化时返回 [input]
/// 本身（调用方用 [identical] 判断是否继续下一轮）。
String _decodePass(String input) {
  final out = StringBuffer();
  var cursor = 0;
  var changed = false;
  while (cursor < input.length) {
    final slash = input.indexOf(_literalBackslash, cursor);
    if (slash < 0) {
      out.write(input.substring(cursor));
      break;
    }
    if (slash > cursor) out.write(input.substring(cursor, slash));
    // 成对反斜杠 `\\`：整体原样保留并跳过，不把第二个反斜杠当成转义起点。
    if (slash + 1 < input.length &&
        input.codeUnitAt(slash + 1) == _backslash) {
      out.write(_literalDoubleBackslash);
      cursor = slash + 2;
      continue;
    }
    final decoded = _decodeAt(input, slash);
    if (decoded == null) {
      // 不是可解码序列：原样输出这一个反斜杠，从下一个字符继续扫描
      // （后面的 `\uXXXX` 仍可独立解码）。
      out.write(_literalBackslash);
      cursor = slash + 1;
      continue;
    }
    out.write(decoded.text);
    cursor = decoded.end;
    changed = true;
  }
  return changed ? out.toString() : input;
}

/// 尝试解码 `input[start]` 起的 `\uXXXX` 或 `\u{...}`；不是可解码序列
/// （含孤立代理）时返回 `null`。
({String text, int end})? _decodeAt(String input, int start) {
  // 调用方已保证 input[start] 是单独的反斜杠（不是 `\\` 的一部分）。
  if (start + 1 >= input.length) return null;
  if (input.codeUnitAt(start + 1) != _lowerU) return null;
  final digitsStart = start + 2;
  if (digitsStart < input.length &&
      input.codeUnitAt(digitsStart) == _openBrace) {
    return _decodeBraced(input, digitsStart);
  }
  final first = _parseHexDigits(input, digitsStart, 4);
  if (first == null) return null;
  final end = digitsStart + 4;
  if (first >= _highSurrogateStart && first <= _highSurrogateEnd) {
    // 高代理：必须紧跟一个低代理才能合并；否则是孤立代理，原样保留。
    final low = _readLowSurrogate(input, end);
    if (low == null) return null;
    final combined =
        _planarCodePointBase +
        ((first - _highSurrogateStart) << 10) +
        (low.value - _lowSurrogateStart);
    return (text: String.fromCharCode(combined), end: low.end);
  }
  if (first >= _lowSurrogateStart && first <= _lowSurrogateEnd) {
    // 孤立低代理：原样保留，不生成非法字符。
    return null;
  }
  return (text: String.fromCharCode(first), end: end);
}

/// 解码 `input[braceIndex]` 为 `{` 的 `\u{1-6 位十六进制}` 写法。
({String text, int end})? _decodeBraced(String input, int braceIndex) {
  final close = input.indexOf(_literalCloseBrace, braceIndex + 1);
  if (close < 0) return null;
  final count = close - braceIndex - 1;
  if (count < 1 || count > _maxBracedHexDigits) return null;
  final codePoint = _parseHexDigits(input, braceIndex + 1, count);
  if (codePoint == null || codePoint > _maxCodePoint) return null;
  if (codePoint >= _surrogateStart && codePoint <= _surrogateEnd) return null;
  return (text: String.fromCharCode(codePoint), end: close + 1);
}

/// 读取 `input[at]` 起的低代理 `\uXXXX`（`0xDC00-0xDFFF`）；不成立返回 null。
({int value, int end})? _readLowSurrogate(String input, int at) {
  if (at + 1 >= input.length) return null;
  if (input.codeUnitAt(at) != _backslash ||
      input.codeUnitAt(at + 1) != _lowerU) {
    return null;
  }
  final value = _parseHexDigits(input, at + 2, 4);
  if (value == null) return null;
  if (value < _lowSurrogateStart || value > _lowSurrogateEnd) return null;
  return (value: value, end: at + 6);
}

/// 解析恰好 [count] 位十六进制数字（只接受 `0-9`、`a-f`、`A-F`）；
/// 位数不足或含非法字符时返回 `null`。
int? _parseHexDigits(String input, int start, int count) {
  if (start < 0 || count < 0 || start + count > input.length) return null;
  var value = 0;
  for (var i = 0; i < count; i++) {
    final digit = _hexDigitValue(input.codeUnitAt(start + i));
    if (digit < 0) return null;
    value = (value << 4) | digit;
  }
  return value;
}

/// 单个十六进制字符的数值（大小写均接受）；非法字符返回 `-1`。
int _hexDigitValue(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
  if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
  if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
  return -1;
}

/// 字面反斜杠（raw string：`r'\'`）。
const String _literalBackslash = r'\';

/// 字面双反斜杠（raw string：`r'\\'`）。
const String _literalDoubleBackslash = r'\\';

/// 字面 `\u` 前缀（raw string：`r'\u'`）。
const String _literalUnicodePrefix = r'\u';

/// 字面 `}`（用于 `\u{...}` 收尾查找）。
const String _literalCloseBrace = '}';

const int _backslash = 0x5C;
const int _lowerU = 0x75;
const int _openBrace = 0x7B;
const int _maxCodePoint = 0x10FFFF;
const int _planarCodePointBase = 0x10000;
const int _maxBracedHexDigits = 6;

const int _surrogateStart = 0xD800;
const int _surrogateEnd = 0xDFFF;
const int _highSurrogateStart = 0xD800;
const int _highSurrogateEnd = 0xDBFF;
const int _lowSurrogateStart = 0xDC00;
const int _lowSurrogateEnd = 0xDFFF;
