/// 有界动态 URL 模板展开（搜索与发现分类共用，不执行任意 JS）。
///
/// 白名单仅支持：
/// - `{{key}}`：搜索关键词，按 [Uri.encodeComponent] 编码；
/// - `{{page}}`：页码；
/// - 页码算术表达式（如 `{{(page - 1) * 20}}`）：仅支持标识符 `page`、非负
///   十进制常量、`+` `-` `*` 与括号，允许空白；有长度、深度、节点数与数值
///   范围上限，结果必须为非负整数，不执行任意 JS；
/// - `{{source.getBookSourceUrl()}}`：当前书源地址原值（不补斜杠、不 trim）。
/// - `{{baseUrl}}`：搜索真实基址（搜索初始地址即书源基址），与
///   `{{source.getBookSourceUrl()}}` 使用同一受限校验与原值插入规则。
/// - `{{name()}}`：显式传入的本地函数取值（[expandUrlTemplateWithContext] 的
///   `localFunctionValues`），仅支持严格 identifier 的零参形式且必须显式映射。
/// - `{{java.encodeURI(key, '<charset>')}}`：受限的关键词模板编码，仅支持
///   裸 `key` 加单个字符集字符串字面量，字符集限于 [supportedEncodeUriCharsets]
///   （GBK / GB2312 / UTF-8，大小写不敏感）；按字符集字节单次百分号编码，仅保留
///   RFC 3986 非保留字符 `A-Z a-z 0-9 - . _ ~`，其余全部 `%XX`；不执行 JS。
///
/// 其它任何 `{{...}}` 表达式一律拒绝并给出固定安全原因，不猜测取值；展开为
/// 单遍扫描，插入的值不会再次作为模板解释。
library;

import 'dart:convert';

import 'package:charset/charset.dart';

/// 单次展开允许的最大模板长度。
const int maxDynamicUrlTemplateLength = 16384;

/// 单次展开允许的最大动态表达式数量。
const int maxDynamicUrlTemplateCount = 64;

/// 展开结果的长度上限。
const int maxDynamicExpandedLength = 16384;

/// 模板编码操作 `{{java.encodeURI(key, '<charset>')}}` 允许的字符集名
/// （归一化小写后精确匹配）。
///
/// 仅覆盖当前已确认的 GBK / GB2312 写法与 UTF-8 默认编码；其它字符集名一律
/// 拒绝，不回退 UTF-8、不猜测语义。
const Set<String> supportedEncodeUriCharsets = <String>{
  'gbk',
  'gb2312',
  'utf-8',
  'utf8',
};

/// 单个页码算术表达式允许的最大字符数（含空白与括号）。
const int maxPageExpressionLength = 256;

/// 页码算术表达式允许的最大括号嵌套深度。
const int maxPageExpressionDepth = 16;

/// 页码算术表达式允许的最大语法节点数（操作数与运算符之和）。
const int maxPageExpressionNodeCount = 64;

/// 页码算术表达式中十进制常量允许的最大值。
const int maxPageExpressionConstant = 1000000000;

/// 页码算术表达式中间值与最终结果的绝对值上限。
const int maxPageExpressionMagnitude = 1000000000000000;

/// 来源地址占位符用于地址开头却无分界拼接、导致主机改变时的固定原因。
const String _sourceStartHostBoundaryReason = '来源地址占位符用于地址开头时不能直接拼接改变书源主机';

const String _localFunctionValueReason = '本地函数取值无效或包含不允许的字符';

const String _localFunctionHostReason = '本地函数取值不能改变书源地址的主机来源';

const String _invalidPageExpressionReason = '页码表达式格式无效或超出安全范围';

const String _negativePageExpressionReason = '页码表达式结果不能为负数';

const String _invalidEncodeUriExpressionReason = 'java.encodeURI 模板写法不受支持';

const String _unsupportedEncodeUriCharsetReason = 'java.encodeURI 字符集不受支持';

const String _unencodableEncodeUriKeyReason = '搜索关键词无法按指定字符集编码';

/// 动态 URL 模板展开失败；[reason] 为可展示给界面的固定安全原因。
class DynamicUrlTemplateException implements Exception {
  const DynamicUrlTemplateException(this.reason);

  final String reason;

  @override
  String toString() => 'DynamicUrlTemplateException: $reason';
}

final RegExp _bookSourceUrlMethodPattern = RegExp(
  r'^source\s*\.\s*getBookSourceUrl\s*\(\s*\)$',
);

/// 书源基址占位符的两种等价写法：`source.getBookSourceUrl()` 与 `baseUrl`。
bool _isBookSourceUrlPlaceholder(String inner) =>
    inner == 'baseUrl' || _bookSourceUrlMethodPattern.hasMatch(inner);

/// 本地函数零参调用：函数名必须是严格 identifier，且只能为空参数列表。
final RegExp _localFunctionCallPattern = RegExp(
  r'^([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)$',
);

/// 受限模板编码调用：`java.encodeURI(key, '<charset>')`。
///
/// 第一参数必须为裸 `key`；第二参数必须是单个字符串字面量（单引号或双引号
/// 成对匹配），字符集名仅允许字母、数字、`.`、`_`、`-` 且长度不超过 32。
final RegExp _keyEncodeUriCallPattern = RegExp(
  r'''^java\s*\.\s*encodeURI\s*\(\s*key\s*,\s*(['"])([A-Za-z0-9._-]{1,32})\1\s*\)$''',
);

/// 任何 `java.encodeURI(...)` 调用形态，用于对未支持变体给出固定原因。
final RegExp _keyEncodeUriShapePattern = RegExp(r'^java\s*\.\s*encodeURI\s*\(');

final RegExp _dynamicScriptUrlPattern = RegExp(
  r'^\s*(?:@js:|<js>|javascript:)',
  caseSensitive: false,
);

/// [value] 是否为已知的脚本地址前缀（`@js:` / `<js>` / `javascript:`）。
bool isDynamicScriptUrlTemplate(String value) =>
    _dynamicScriptUrlPattern.hasMatch(value);

/// 以白名单方式展开动态 URL 模板。
///
/// 已知占位符：
/// - `{{key}}`（要求 [key] 非空）；
/// - `{{page}}`（要求 [page] 非空）；
/// - 页码算术表达式（如 `{{(page - 1) * 20}}`，要求 [page] 非空），仅支持
///   `page`、非负十进制常量、`+` `-` `*`、括号与空白，结果必须为非负整数；
/// - `{{source.getBookSourceUrl()}}`（要求 [bookSourceUrl] 为合法来源地址）。
/// - `{{baseUrl}}`：与 `{{source.getBookSourceUrl()}}` 同义，取搜索真实基址
///   （搜索初始地址为书源基址），同样要求 [bookSourceUrl] 为合法来源地址。
/// - `{{name()}}`（零参、函数名为严格 identifier）：仅当 [localFunctionValues]
///   显式包含该函数名时替换为其取值；取值受长度限制，且拒绝模板符号回注、
///   引号、换行与控制字符；一旦使用本地函数，展开结果的 scheme/host/port 必须
///   与 [bookSourceUrl] 同源，否则拒绝。
/// - `{{java.encodeURI(key, '<charset>')}}`（要求 [key] 非空）：仅支持
///   [supportedEncodeUriCharsets] 中的字符集（GBK / GB2312 / UTF-8），按该
///   字符集的字节做单次 `%XX` 百分号编码（仅保留 RFC 3986 非保留字符
///   `A-Z a-z 0-9 - . _ ~`，其余全部转义），不执行 JS、不保留任何可改变主机、
///   查询/片段或 `,{...}` 选项结构的字符；未知写法、其它字符集以及无法按该
///   字符集表示的字符（含孤立代理码元）一律拒绝，不替换猜测。
///
/// 未知表达式抛出 [DynamicUrlTemplateException]；插入的来源地址值本身会被
/// 校验（http/https、无 userInfo、无控制字符、不含 `,` 与花括号、无首尾空白），
/// 防止其被当作尾随选项或注入内容。
///
/// 来源地址占位符位于地址开头（之前仅有空白）时，若展开后会改变书源原主机
/// （例如来源 `https://example.test` 无尾斜线却直接拼接 `search`），拒绝并
/// 给出固定安全原因；不自动补斜杠、不限制正常的分界拼接。
String expandUrlTemplateWithContext(
  String template, {
  String? key,
  int? page,
  String? bookSourceUrl,
  Map<String, String> localFunctionValues = const {},
}) {
  if (template.length > maxDynamicUrlTemplateLength) {
    throw const DynamicUrlTemplateException('地址模板过长');
  }
  final output = StringBuffer();
  var count = 0;
  var cursor = 0;
  var sourceAtStart = false;
  var sourceAtStartHost = '';
  var usedLocalFunction = false;
  while (cursor < template.length) {
    final open = template.indexOf('{{', cursor);
    if (open < 0) {
      output.write(template.substring(cursor));
      break;
    }
    final literal = template.substring(cursor, open);
    output.write(literal);
    final close = template.indexOf('}}', open + 2);
    if (close < 0) {
      throw const DynamicUrlTemplateException('地址模板含未闭合的动态表达式');
    }
    final inner = template.substring(open + 2, close).trim();
    count++;
    if (count > maxDynamicUrlTemplateCount) {
      throw const DynamicUrlTemplateException('地址模板的动态表达式数量过多');
    }
    final expanded = _expandPlaceholder(
      inner,
      key: key,
      page: page,
      bookSourceUrl: bookSourceUrl,
      localFunctionValues: localFunctionValues,
    );
    final expandedValue = expanded.value;
    if (expanded.usedLocalFunction) {
      usedLocalFunction = true;
    }
    if (!sourceAtStart &&
        _isBookSourceUrlPlaceholder(inner) &&
        template.substring(0, open).trim().isEmpty) {
      sourceAtStart = true;
      sourceAtStartHost = Uri.tryParse(expandedValue)?.host.toLowerCase() ?? '';
    }
    output.write(expandedValue);
    if (output.length > maxDynamicExpandedLength) {
      throw const DynamicUrlTemplateException('地址模板展开结果过长');
    }
    cursor = close + 2;
  }
  if (output.length > maxDynamicExpandedLength) {
    throw const DynamicUrlTemplateException('地址模板展开结果过长');
  }
  final result = output.toString();
  if (result.contains('{{')) {
    throw const DynamicUrlTemplateException('地址模板展开后仍包含未展开的占位符');
  }
  if (sourceAtStart && _changesSourceHost(result.trim(), sourceAtStartHost)) {
    throw const DynamicUrlTemplateException(_sourceStartHostBoundaryReason);
  }
  if (usedLocalFunction &&
      _changesFunctionSourceOrigin(result.trim(), bookSourceUrl)) {
    throw const DynamicUrlTemplateException(_localFunctionHostReason);
  }
  return result;
}

/// 使用本地函数后，展开结果与书源地址是否不再同源（scheme/host/port 任一不同、
/// 含 userInfo 或任一方无法解析时都视为不同源）。
///
/// 展开结果末尾的 `,{...}` 尾随选项先按与 `splitUrlOptions` 相同的候选扫描
/// 剥离，只比较实际地址段的 scheme/host/port，避免选项 JSON 被并进 authority。
/// 仅当尾部选项是严格 JSON 对象时才剥离；JSON 无效时保留原文，不因此放宽。
bool _changesFunctionSourceOrigin(String expanded, String? bookSourceUrl) {
  final base = bookSourceUrl == null ? null : Uri.tryParse(bookSourceUrl);
  if (base == null) return true;
  final baseScheme = base.scheme.toLowerCase();
  if ((baseScheme != 'http' && baseScheme != 'https') ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty) {
    return true;
  }
  final target = Uri.tryParse(_stripTrailingJsonOptions(expanded));
  if (target == null) return true;
  if (target.scheme.toLowerCase() != baseScheme) return true;
  if (target.host.toLowerCase() != base.host.toLowerCase()) return true;
  if (target.userInfo.isNotEmpty) return true;
  return target.port != base.port;
}

/// 剥离展开结果尾部严格 JSON 对象选项（`,{...}`），返回实际地址段。
///
/// 候选扫描与 `splitUrlOptions` 同口径：从右向左找 `,` 后允许结构空白再跟
/// `{` 的切分点，且从 `{` 到结尾必须整体是合法 JSON 对象；找到最右的合法
/// 选项才返回其前的地址。没有选项、候选不是严格 JSON（如无效 JSON 或 JS
/// 字面量）时原样返回，交由 URI 同源比较保守判定，避免因选项无效而放宽。
String _stripTrailingJsonOptions(String expanded) {
  if (!expanded.endsWith('}')) return expanded;
  var searchFrom = expanded.length - 1;
  while (searchFrom >= 0) {
    final comma = expanded.lastIndexOf(',', searchFrom);
    if (comma < 0) break;
    var brace = comma + 1;
    while (brace < expanded.length &&
        _isJsonStructuralWhitespace(expanded.codeUnitAt(brace))) {
      brace++;
    }
    if (brace < expanded.length && expanded.codeUnitAt(brace) == 0x7b) {
      if (_isStrictJsonObject(expanded.substring(brace))) {
        return expanded.substring(0, comma).trim();
      }
    }
    searchFrom = comma - 1;
  }
  return expanded;
}

bool _isJsonStructuralWhitespace(int unit) =>
    unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d;

bool _isStrictJsonObject(String text) {
  if (!_hasSafeJsonNesting(text)) return false;
  try {
    return jsonDecode(text) is Map;
  } catch (_) {
    return false;
  }
}

/// 预检 JSON 嵌套深度，避免深层嵌套让 jsonDecode 递归过深；超过上限按非法
/// 处理（与尾随选项 JS 字面量解析器的 64 层上限保持一致）。
bool _hasSafeJsonNesting(String text) {
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (final unit in text.codeUnits) {
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (unit == 0x5c) {
        escaped = true;
      } else if (unit == 0x22) {
        inString = false;
      }
      continue;
    }
    if (unit == 0x22) {
      inString = true;
    } else if (unit == 0x7b || unit == 0x5b) {
      depth++;
      if (depth > 64) return false;
    } else if (unit == 0x7d || unit == 0x5d) {
      depth--;
      if (depth < 0) return false;
    }
  }
  return true;
}

/// 展开结果的主机（不含端口）是否与来源原主机不同；解析失败或无法取到
/// 主机时视为已改变，避免无分界拼接把路径字符并入主机名。
bool _changesSourceHost(String expanded, String sourceHost) {
  const schemeMark = '://';
  final mark = expanded.indexOf(schemeMark);
  if (mark < 0) return true;
  final authorityStart = mark + schemeMark.length;
  var authorityEnd = authorityStart;
  while (authorityEnd < expanded.length) {
    final unit = expanded.codeUnitAt(authorityEnd);
    // 遇到路径、查询、片段、尾随选项或空白即结束 authority 段。
    if (unit == 0x2f || // /
        unit == 0x3f || // ?
        unit == 0x23 || // #
        unit == 0x2c || // ,
        unit <= 0x20 ||
        unit == 0x7f) {
      break;
    }
    authorityEnd++;
  }
  final authority = expanded.substring(authorityStart, authorityEnd);
  if (authority.isEmpty) return true;
  final host = Uri.tryParse('http://$authority')?.host.toLowerCase();
  return host == null || host.isEmpty || host != sourceHost;
}

class _ExpandedPlaceholder {
  const _ExpandedPlaceholder(this.value, {this.usedLocalFunction = false});

  final String value;
  final bool usedLocalFunction;
}

_ExpandedPlaceholder _expandPlaceholder(
  String inner, {
  String? key,
  int? page,
  String? bookSourceUrl,
  required Map<String, String> localFunctionValues,
}) {
  if (inner == 'key') {
    if (key == null) {
      throw const DynamicUrlTemplateException('当前上下文不能展开搜索关键词占位符');
    }
    // 编码后的长度不小于原文；先拦截超大关键词，避免在编码阶段做无谓分配。
    if (key.length > maxDynamicExpandedLength) {
      throw const DynamicUrlTemplateException('地址模板展开结果过长');
    }
    return _ExpandedPlaceholder(Uri.encodeComponent(key));
  }
  if (inner == 'page') {
    if (page == null) {
      throw const DynamicUrlTemplateException('当前上下文不能展开页码占位符');
    }
    return _ExpandedPlaceholder('$page');
  }
  if (_isBookSourceUrlPlaceholder(inner)) {
    return _ExpandedPlaceholder(_bookSourceUrlValue(bookSourceUrl));
  }
  if (_keyEncodeUriShapePattern.hasMatch(inner)) {
    return _ExpandedPlaceholder(_expandKeyEncodeUri(inner, key));
  }
  final pageExpression = _expandPageExpression(inner, page);
  if (pageExpression != null) {
    return _ExpandedPlaceholder(pageExpression);
  }
  final localFunctionValue = _localFunctionValue(inner, localFunctionValues);
  if (localFunctionValue != null) {
    return _ExpandedPlaceholder(localFunctionValue, usedLocalFunction: true);
  }
  throw const DynamicUrlTemplateException('地址模板含暂不支持的占位符');
}

/// 展开受限模板编码 `java.encodeURI(key, '<charset>')`。
///
/// 只支持裸 `key` 与 [supportedEncodeUriCharsets]；字符集解析复用现有
/// `charset` 包（与请求体 / 响应体字符集处理同源），GBK 与 GB2312 按 GBK
/// 编码器编码。ASCII 仅保留 RFC 3986 非保留字符 `A-Z a-z 0-9 - . _ ~`，其余
/// ASCII 与所有非 ASCII 字符按指定字符集的字节输出为大写 `%XX`（空格为
/// `%20`，`%` 为 `%25`，不发生二次编码；输出不含引号、反斜杠、大括号、逗号、
/// `&`、`=`、`#`、`/`、`@`、`:`、`?`、空白或控制字符，避免主机或选项注入）。
/// 无法按指定字符集表示的字符（含孤立代理码元）与编码后往返不一致时拒绝，
/// 不做替换或回退猜测。
String _expandKeyEncodeUri(String inner, String? key) {
  final match = _keyEncodeUriCallPattern.firstMatch(inner);
  if (match == null) {
    throw const DynamicUrlTemplateException(_invalidEncodeUriExpressionReason);
  }
  if (key == null) {
    throw const DynamicUrlTemplateException('当前上下文不能展开搜索关键词占位符');
  }
  if (key.length > maxDynamicExpandedLength) {
    throw const DynamicUrlTemplateException('地址模板展开结果过长');
  }
  final charset = match.group(2)!.toLowerCase();
  final encoding = _encodeUriCharset(codecName: charset);
  if (encoding == null) {
    throw const DynamicUrlTemplateException(_unsupportedEncodeUriCharsetReason);
  }
  final output = StringBuffer();
  for (final rune in key.runes) {
    if (rune < 0x80) {
      if (_isUriUnreserved(rune)) {
        output.writeCharCode(rune);
      } else {
        output.write('%');
        output.write(rune.toRadixString(16).toUpperCase().padLeft(2, '0'));
      }
    } else {
      final character = String.fromCharCode(rune);
      final List<int> bytes;
      try {
        bytes = encoding.encode(character);
        if (encoding.decode(bytes) != character) {
          throw const DynamicUrlTemplateException(
            _unencodableEncodeUriKeyReason,
          );
        }
      } on DynamicUrlTemplateException {
        rethrow;
      } catch (_) {
        throw const DynamicUrlTemplateException(_unencodableEncodeUriKeyReason);
      }
      for (final byte in bytes) {
        output.write('%');
        output.write(byte.toRadixString(16).toUpperCase().padLeft(2, '0'));
      }
    }
    if (output.length > maxDynamicExpandedLength) {
      throw const DynamicUrlTemplateException('地址模板展开结果过长');
    }
  }
  return output.toString();
}

/// 字符集名解析：仅接受 [supportedEncodeUriCharsets]，其它返回 null（不猜测、
/// 不回退）。GBK / GB2312 复用 `charset` 包现有编码器，UTF-8 用 `dart:convert`。
Encoding? _encodeUriCharset({required String codecName}) {
  if (!supportedEncodeUriCharsets.contains(codecName)) {
    return null;
  }
  if (codecName == 'utf-8' || codecName == 'utf8') {
    return utf8;
  }
  return Charset.getByName(codecName);
}

/// RFC 3986 非保留字符：`A-Z a-z 0-9 - . _ ~`。
bool _isUriUnreserved(int rune) {
  return (rune >= 0x41 && rune <= 0x5A) ||
      (rune >= 0x61 && rune <= 0x7A) ||
      (rune >= 0x30 && rune <= 0x39) ||
      rune == 0x2D ||
      rune == 0x2E ||
      rune == 0x5F ||
      rune == 0x7E;
}

/// 展开本地函数占位符；不是零参 `name()` 形式或没有显式映射时返回 null。
String? _localFunctionValue(String inner, Map<String, String> values) {
  final match = _localFunctionCallPattern.firstMatch(inner);
  if (match == null) {
    return null;
  }
  final name = match.group(1)!;
  if (!values.containsKey(name)) {
    return null;
  }
  final value = values[name]!;
  if (value.length > maxDynamicExpandedLength ||
      value.contains('{{') ||
      value.contains('}}') ||
      value.contains('"') ||
      value.contains("'") ||
      value.contains('`') ||
      value.contains('\n') ||
      value.contains('\r') ||
      _hasControlCharacter(value)) {
    throw const DynamicUrlTemplateException(_localFunctionValueReason);
  }
  return value;
}

/// 展开页码算术表达式；不是页码表达式时返回 null。
String? _expandPageExpression(String inner, int? page) {
  if (!_containsPageIdentifier(inner)) {
    return null;
  }
  if (page == null) {
    throw const DynamicUrlTemplateException('当前上下文不能展开页码占位符');
  }
  if (inner.length > maxPageExpressionLength) {
    throw const DynamicUrlTemplateException(_invalidPageExpressionReason);
  }
  final value = _PageExpressionParser(inner, page).parse();
  if (value < 0) {
    throw const DynamicUrlTemplateException(_negativePageExpressionReason);
  }
  return '$value';
}

/// 表达式是否含独立标识符 `page`（前后不是标识符字符）。
bool _containsPageIdentifier(String value) {
  const word = 'page';
  var index = value.indexOf(word);
  while (index >= 0) {
    final before = index == 0 ? -1 : value.codeUnitAt(index - 1);
    final afterIndex = index + word.length;
    final after = afterIndex >= value.length
        ? -1
        : value.codeUnitAt(afterIndex);
    if (!_isIdentifierPart(before) && !_isIdentifierPart(after)) {
      return true;
    }
    index = value.indexOf(word, index + 1);
  }
  return false;
}

bool _isIdentifierPart(int unit) {
  return (unit >= 0x30 && unit <= 0x39) ||
      (unit >= 0x41 && unit <= 0x5a) ||
      (unit >= 0x61 && unit <= 0x7a) ||
      unit == 0x5f ||
      unit == 0x24;
}

/// 有界递归下降的页码算术解析器：仅 `page`、非负十进制常量、`+` `-` `*`、
/// 括号与空白；不执行任意 JS，所有中间结果与结果都受范围限制。
class _PageExpressionParser {
  _PageExpressionParser(this._source, this._page);

  final String _source;
  final int _page;
  int _index = 0;
  int _depth = 0;
  int _nodes = 0;

  int parse() {
    final value = _parseSum();
    _skipWhitespace();
    if (_index != _source.length) {
      _fail();
    }
    return value;
  }

  int _parseSum() {
    var value = _parseProduct();
    while (true) {
      _skipWhitespace();
      if (_consume('+')) {
        _countNode();
        value = _add(value, _parseProduct());
      } else if (_consume('-')) {
        _countNode();
        value = _subtract(value, _parseProduct());
      } else {
        return value;
      }
    }
  }

  int _parseProduct() {
    var value = _parsePrimary();
    while (true) {
      _skipWhitespace();
      if (_consume('*')) {
        _countNode();
        value = _multiply(value, _parsePrimary());
      } else {
        return value;
      }
    }
  }

  int _parsePrimary() {
    _skipWhitespace();
    if (_index >= _source.length) {
      _fail();
    }
    final unit = _source.codeUnitAt(_index);
    if (unit == 0x28) {
      _depth++;
      if (_depth > maxPageExpressionDepth) {
        _fail();
      }
      _index++;
      final value = _parseSum();
      _skipWhitespace();
      if (!_consume(')')) {
        _fail();
      }
      _depth--;
      return value;
    }
    if (unit >= 0x30 && unit <= 0x39) {
      return _parseNumber();
    }
    if (_startsWithPageIdentifier()) {
      _index += 4;
      _countNode();
      _checkRange(_page);
      return _page;
    }
    _fail();
  }

  int _parseNumber() {
    var value = 0;
    final start = _index;
    while (_index < _source.length) {
      final unit = _source.codeUnitAt(_index);
      if (unit < 0x30 || unit > 0x39) {
        break;
      }
      final digit = unit - 0x30;
      if (value > (maxPageExpressionConstant - digit) ~/ 10) {
        _fail();
      }
      value = value * 10 + digit;
      _index++;
    }
    if (_index == start) {
      _fail();
    }
    _countNode();
    return value;
  }

  bool _startsWithPageIdentifier() {
    if (!_source.startsWith('page', _index)) {
      return false;
    }
    final afterIndex = _index + 4;
    if (afterIndex >= _source.length) {
      return true;
    }
    return !_isIdentifierPart(_source.codeUnitAt(afterIndex));
  }

  void _skipWhitespace() {
    while (_index < _source.length) {
      final unit = _source.codeUnitAt(_index);
      if (unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d) {
        _index++;
      } else {
        break;
      }
    }
  }

  bool _consume(String token) {
    if (_source.startsWith(token, _index)) {
      _index += token.length;
      return true;
    }
    return false;
  }

  void _countNode() {
    _nodes++;
    if (_nodes > maxPageExpressionNodeCount) {
      _fail();
    }
  }

  int _add(int a, int b) {
    _checkRange(a);
    _checkRange(b);
    final result = a + b;
    _checkRange(result);
    return result;
  }

  int _subtract(int a, int b) {
    _checkRange(a);
    _checkRange(b);
    final result = a - b;
    _checkRange(result);
    return result;
  }

  int _multiply(int a, int b) {
    _checkRange(a);
    _checkRange(b);
    if (a != 0) {
      final limit = maxPageExpressionMagnitude ~/ a.abs();
      if (b > limit || b < -limit) {
        _fail();
      }
    }
    final result = a * b;
    _checkRange(result);
    return result;
  }

  void _checkRange(int value) {
    if (value > maxPageExpressionMagnitude ||
        value < -maxPageExpressionMagnitude) {
      _fail();
    }
  }

  Never _fail() {
    throw const DynamicUrlTemplateException(_invalidPageExpressionReason);
  }
}

String _bookSourceUrlValue(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    throw const DynamicUrlTemplateException('缺少书源地址，无法展开来源地址占位符');
  }
  if (raw != raw.trim() ||
      raw.contains(',') ||
      raw.contains('{') ||
      raw.contains('}') ||
      _hasControlCharacter(raw)) {
    throw const DynamicUrlTemplateException('书源地址无效，无法展开来源地址占位符');
  }
  final uri = Uri.tryParse(raw);
  final scheme = uri?.scheme.toLowerCase();
  if (uri == null ||
      (scheme != 'http' && scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const DynamicUrlTemplateException('书源地址无效，无法展开来源地址占位符');
  }
  return raw;
}

bool _hasControlCharacter(String value) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) {
      return true;
    }
  }
  return false;
}
