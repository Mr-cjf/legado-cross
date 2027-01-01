/// 内联 JSON 片段正文提取：从被截断/内联下发的 JSON 文本里取出 `content`
/// 字段的字符串值（纯正文）。
///
/// 背景：部分书源接口返回的正文是整段内联 JSON（甚至从中间截断，开头只剩
/// `cle_id":6646,"chapter_id":5259137,"content":"...` 这样的尾巴）。这类
/// 文本直接当正文渲染会把字段名与 JSON 转义原样露出来。本模块只在文本
/// 确实像 JSON 片段时才提取 `content` 值，其余情况一律返回 `null`，由调用
/// 方退回原文，避免误伤普通正文。
library;

import 'dart:convert';

import 'unicode_escapes.dart';

/// 从内联 JSON 片段中提取 `content` 字段的字符串值（纯正文）。
///
/// 识别条件（同时满足）：
/// 1. 存在 `"content"` 字段（`"content":"` 或 `"content": "`，冒号两侧允许
///    空白）；
/// 2. 结构约束：`"content"` 键前一个非空白字符必须是 `{` 或 `,`（或文本
///    从该键处开始），排除普通正文里顺带出现的 `"content"` 字样；
/// 3. 整体像 JSON 片段：去掉前导空白后以 `{` 开头，或伴随其它字段键
///    （`"_id":`、`"chapter_id":`、`"article_id":`、`"book_id":`、
///    `"title":`，冒号前允许空白）或截断尾巴 `\w+_id":`；
/// 4. 占比约束：足够长的文本里，提取出的 `content` 值（去转义后）长度须达到
///    原文（规范化去空白后）的一半以上，否则视为正文里引用的 JSON 字样，
///    返回 `null` 不截断；短文本（规范化去空白后不足 80 字符）改为要求
///    `content` 值两侧（引号之外）不出现散文（见 [_outsideValueIsJsonStructure]）。
///
/// 提取方式：从 `content` 值起始引号扫描到未转义的结束引号，取出字符串
/// 字面量交给 `jsonDecode('"..."')` 解码；若片段被截断、没有结束引号，则
/// 取到文本末尾并按 JSON 转义手动解码（[decodeJsonStringEscapes]；字面
/// `\uXXXX` 由调用方统一解一次，与闭合路径一致）。字面量非法导致
/// `jsonDecode` 抛错时同样退回手动解码。
///
/// 不像 JSON 片段、找不到 `content` 字段、提取失败或结果为空/纯空白时返回
/// `null`。
String? extractJsonContentField(String input) {
  if (input.isEmpty) return null;
  final found = _findContentValueStart(input);
  if (found == null) return null;
  if (!_contentKeyIsStructured(input, found.keyIndex)) return null;
  if (!_looksLikeJsonFragment(input)) return null;
  final literal = _readStringLiteral(input, found.valueStart);
  if (literal == null) return null;
  final decoded = _decodeStringLiteral(literal);
  if (decoded == null || decoded.trim().isEmpty) return null;
  if (!_contentDominatesInput(input, decoded, found.keyIndex, literal.end)) {
    return null;
  }
  return decoded;
}

/// 找到 `"content"` 字段键位置与值起始引号之后的位置；找不到返回 `null`。
({int keyIndex, int valueStart})? _findContentValueStart(String input) {
  var search = 0;
  while (true) {
    final idx = input.indexOf(_contentKey, search);
    if (idx < 0) return null;
    var cursor = idx + _contentKey.length;
    while (cursor < input.length &&
        _isJsonWhitespace(input.codeUnitAt(cursor))) {
      cursor++;
    }
    if (cursor < input.length && input.codeUnitAt(cursor) == _colon) {
      cursor++;
      while (cursor < input.length &&
          _isJsonWhitespace(input.codeUnitAt(cursor))) {
        cursor++;
      }
      if (cursor < input.length && input.codeUnitAt(cursor) == _quoteDouble) {
        return (keyIndex: idx, valueStart: cursor + 1);
      }
    }
    search = idx + 1;
  }
}

/// 结构约束：`"content"` 键前一个非空白字符必须是 `{` 或 `,`，或文本从该键
/// 处开始（前面只有空白）。普通正文里 `他说"content":"..."` 这类引用不满足。
bool _contentKeyIsStructured(String input, int keyIndex) {
  var cursor = keyIndex - 1;
  while (cursor >= 0 && _isJsonWhitespace(input.codeUnitAt(cursor))) {
    cursor--;
  }
  if (cursor < 0) return true;
  final c = input.codeUnitAt(cursor);
  return c == _openBrace || c == _comma;
}

/// 占比约束：
/// - 长文本（规范化去空白后的原文长度达到 [_ratioCheckMinLength]）：要求
///   提取值长度至少占一半；
/// - 短文本：完整小 JSON 片段的 `content` 本来就短（`{"content":"正文"}` 的
///   值只占约 12%），占比判定不稳定，改用「片段外无散文」约束（见
///   [_outsideValueIsJsonStructure]）。
bool _contentDominatesInput(
  String input,
  String decoded,
  int keyIndex,
  int literalEnd,
) {
  final compactInput = _stripWhitespace(input);
  final compactNormalized = _stripWhitespace(normalizeEscapedBody(input));
  // 转义（`\uXXXX` 等）会让原文比解义后膨胀，取两者较小值作为分母。
  final baseLength = compactNormalized.length < compactInput.length
      ? compactNormalized.length
      : compactInput.length;
  if (baseLength < _ratioCheckMinLength) {
    return _outsideValueIsJsonStructure(input, keyIndex, literalEnd);
  }
  return decoded.length * 2 >= baseLength;
}

/// 短文本的补充约束：`content` 值两侧（键之前与字面量之后）在 JSON 字符串
/// 字面量**之外**只能是 ASCII 的 JSON 结构字符。
///
/// 引号内的其它字段值照常允许（如 `"title":"第一章 起风"` 里的中文标题），
/// 引号外的非 ASCII 字符（散文叙述与中文标点）说明整段文本是正文里引用的
/// JSON 字样，返回 `false` 不截断：短文本里的
/// `作者举了个例子{"title":"示例","content":"引用"}，然后继续叙述。`
/// 不会只截出 `引用`。
///
/// 已知取舍：
/// - 误拒面：切口落在中文里的头部截断片段（如 `第一章","content":"正文"`）
///   前区含非 ASCII 字符（中文），会被判为非结构区、返回 `false`（提取结果
///   为 null），JSON 残留可能显示；
/// - 误接受面：ASCII 字母被当作结构字符（见 [_isJsonStructureChar]），
///   纯 ASCII 的英文散文里引用 JSON 片段仍可能被当作片段而截断（短文本
///   没有占比约束兜底）。
bool _outsideValueIsJsonStructure(String input, int keyIndex, int literalEnd) {
  return _isJsonStructureRegion(input.substring(0, keyIndex)) &&
      _isJsonStructureRegion(input.substring(literalEnd));
}

/// 区域内引号外的字符只能是 JSON 结构字符；引号内（含转义）的任意字符允许。
bool _isJsonStructureRegion(String region) {
  var inString = false;
  for (var i = 0; i < region.length; i++) {
    final c = region.codeUnitAt(i);
    if (inString) {
      if (c == _backslash) {
        i += 1; // 跳过被转义的下一个字符
        continue;
      }
      if (c == _quoteDouble) inString = false;
      continue;
    }
    if (c == _quoteDouble) {
      inString = true;
      continue;
    }
    if (!_isJsonStructureChar(c)) return false;
  }
  return true;
}

/// 引号外的 JSON 结构字符：空白、结构标点、数字、ASCII 字母与键名常用符号
/// （`_`、`-`、`.`，覆盖 `chapter_id`、`r_id":` 这类截断键尾巴）。
bool _isJsonStructureChar(int codeUnit) {
  if (_isJsonWhitespace(codeUnit)) return true;
  if (codeUnit == _openBrace ||
      codeUnit == _closeBrace ||
      codeUnit == _openBracket ||
      codeUnit == _closeBracket ||
      codeUnit == _comma ||
      codeUnit == _colon) {
    return true;
  }
  if (codeUnit >= 0x30 && codeUnit <= 0x39) return true; // 0-9
  if (codeUnit >= 0x41 && codeUnit <= 0x5A) return true; // A-Z
  if (codeUnit >= 0x61 && codeUnit <= 0x7A) return true; // a-z
  return codeUnit == _underscore || codeUnit == _hyphen || codeUnit == _dot;
}

String _stripWhitespace(String input) {
  final out = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    final c = input.codeUnitAt(i);
    if (!_isJsonWhitespace(c)) out.writeCharCode(c);
  }
  return out.toString();
}

/// 文本是否像 JSON 片段：以 `{` 开头，或伴随其它已知字段键/截断字段键尾巴。
/// 文本从 `"content"` 键处开始（前面只有空白）同样视为片段。
bool _looksLikeJsonFragment(String input) {
  final trimmed = input.trimLeft();
  if (trimmed.startsWith('{') || trimmed.startsWith(_contentKey)) return true;
  return _fragmentKeyPattern.hasMatch(input) ||
      _truncatedFieldKeyPattern.hasMatch(input);
}

/// 从 [start] 起读取 JSON 字符串字面量（不含两侧引号）；返回 `null` 表示
/// 起始位置已经越界。扫描到未转义的结束引号即停；没有结束引号（片段被
/// 截断）时取到文本末尾。`end` 为字面量之后的第一个字符下标（闭合时是
/// 结束引号之后，截断时是文本末尾）。
({String literal, bool closed, int end})? _readStringLiteral(
  String input,
  int start,
) {
  if (start > input.length) return null;
  var cursor = start;
  while (cursor < input.length) {
    final c = input.codeUnitAt(cursor);
    if (c == _backslash) {
      // 跳过反斜杠及其后一个字符：`\"` 不是结束引号，`\\` 后的引号才是。
      cursor += 2;
      continue;
    }
    if (c == _quoteDouble) {
      return (literal: input.substring(start, cursor), closed: true, end: cursor + 1);
    }
    cursor++;
  }
  return (literal: input.substring(start), closed: false, end: input.length);
}

/// 解码字符串字面量：完整闭合时优先 `jsonDecode`，截断或解码失败时按 JSON
/// 转义手动解码（只解 JSON 字符串转义，`\uXXXX` 交给调用方统一解一次，
/// 避免截断路径比闭合/未提取路径多解一轮）。
String? _decodeStringLiteral(({String literal, bool closed, int end}) literal) {
  if (literal.closed) {
    try {
      final decoded = jsonDecode('"${literal.literal}"');
      if (decoded is String) return decoded;
    } on FormatException {
      // 非法 JSON 转义（如 `\x`）：退回手动解码，保留未知转义。
    }
  }
  return decodeJsonStringEscapes(literal.literal);
}

const String _contentKey = '"content"';
const int _quoteDouble = 0x22;
const int _backslash = 0x5C;
const int _colon = 0x3A;
const int _openBrace = 0x7B;
const int _closeBrace = 0x7D;
const int _openBracket = 0x5B;
const int _closeBracket = 0x5D;
const int _comma = 0x2C;
const int _hyphen = 0x2D;
const int _dot = 0x2E;
const int _underscore = 0x5F;

/// 启用占比约束的最小原文长度（规范化去空白后）。短文本改走「片段外无
/// 散文」约束（完整小 JSON 片段与截断片段仍提取）；长正文里顺带出现的
/// JSON 字样会被占比约束拒绝。
const int _ratioCheckMinLength = 80;

/// 伴随字段键（冒号前允许空白）：证明整段文本是 JSON 片段而非普通正文。
final RegExp _fragmentKeyPattern = RegExp(
  r'"(?:_id|chapter_id|article_id|book_id|title)"\s*:',
);

/// 截断后的字段键尾巴（如 `cle_id":`、`r_id":`、`apter_id":`）：任意
/// `\w+_id"\s*:`；调用方已保证文本里存在 `"content"` 字段，两者同时出现才
/// 视为 JSON 片段。
final RegExp _truncatedFieldKeyPattern = RegExp(r'\w+_id"\s*:');

bool _isJsonWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D;
