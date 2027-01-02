/// URL 模板展开、尾随选项解析、请求头合并与相对地址解析工具。
library;

import 'dart:convert';

import 'dynamic_url_template.dart';
import 'parser_exception.dart';

export 'dynamic_url_template.dart';

final RegExp _pagePattern = RegExp(r'\{\{\s*page\s*\}\}');
final RegExp _keyPattern = RegExp(r'\{\{\s*key\s*\}\}');
final RegExp _templatePattern = RegExp(r'\{\{\s*([^{}]*?)\s*\}\}');

/// 当前版本支持的 URL 尾随选项键。
const List<String> _supportedOptionKeys = <String>[
  'method',
  'body',
  'bodyJs',
  'headers',
  'charset',
  'timeout',
  'followRedirects',
  'proxy',
  'dnsIp',
  'webView',
];

/// 规范中存在、但当前版本尚未接入的 URL 尾随选项键（脚本型选项）。
///
/// `webView` 已按布尔开关接入（见 [parseUrlRequestOptions]），不在其中。
const List<String> _deferredOptionKeys = <String>['js'];

/// 展开书源 URL 模板：支持 `{{key}}`（URL 编码）与 `{{page}}`。
String expandUrlTemplate(
  String template, {
  String? key,
  int? page,
  bool encodeKey = true,
}) {
  var result = template;
  if (page != null) {
    result = result.replaceAll(_pagePattern, '$page');
  }
  if (key != null) {
    final encoded = encodeKey ? Uri.encodeComponent(key) : key;
    result = result.replaceAll(_keyPattern, encoded);
  }
  return result;
}

/// URL 尾随选项（`,{...}`）解析结果，尚未与书源级 `header` 合并。
class UrlRequestOptions {
  const UrlRequestOptions({
    this.method,
    this.body,
    this.bodyJs,
    this.headers = const <String, String>{},
    this.charset,
    this.timeout,
    this.followRedirects,
    this.proxy,
    this.dnsIp,
    this.webView,
  });

  /// 已规范化为大写的 HTTP 方法；null 表示未指定。
  final String? method;

  /// 请求体文本；null 表示未指定。
  final String? body;

  /// 请求选项中的响应体二次处理脚本，由 SourceParser 在响应解码后执行；null 表示未指定。
  final String? bodyJs;

  /// 请求级请求头（原始键名保留，合并时大小写不敏感）。
  final Map<String, String> headers;

  /// 响应解码字符集；null 表示未指定。
  final String? charset;

  /// 请求超时；null 表示未指定。
  final Duration? timeout;

  /// 是否跟随重定向；null 表示未指定。
  final bool? followRedirects;

  /// 代理地址；null 表示未指定。
  final String? proxy;

  /// 指定 DNS 解析 IP；null 表示未指定。
  final String? dnsIp;

  /// 是否对已获取的页面 HTML 做离屏 WebView 渲染；null 表示未指定，
  /// false 与未指定等价（严格保留普通行为）。
  final bool? webView;
}

/// 拆分书源 URL 与其尾随 JSON 选项对象：`<url>,{...}`。
///
/// URL 本身可能含 `,`（如查询串），因此从右向左扫描每个 `,{` 候选，取
/// 最后一个可解析为 JSON 对象的切分点。结尾为 `}` 且存在 `,{` 候选但都
/// 不是合法 JSON 对象时抛 [ParserException]（不静默忽略）。
({String url, Map<String, dynamic> options}) splitUrlOptions(
  String raw, {
  required String phase,
  String? field,
}) {
  final text = raw.trim();
  if (!text.endsWith('}')) {
    return (url: text, options: const <String, dynamic>{});
  }
  final scan = _scanOptionStart(text);
  if (scan.comma < 0) {
    if (scan.sawCandidate) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: 'URL 尾随选项不是合法的 JSON 对象',
        field: field,
        rule: text,
      );
    }
    return (url: text, options: const <String, dynamic>{});
  }
  final urlPart = text.substring(0, scan.comma).trim();
  if (urlPart.isEmpty) {
    throw ParserException(
      kind: ParserErrorKind.invalidFormat,
      phase: phase,
      message: 'URL 尾随选项前缺少 URL 地址',
      field: field,
      rule: text,
    );
  }
  final options = _tryDecodeJsonObject(text.substring(scan.brace));
  if (options == null) {
    throw ParserException(
      kind: ParserErrorKind.invalidFormat,
      phase: phase,
      message: 'URL 尾随选项不是合法的 JSON 对象',
      field: field,
      rule: text,
    );
  }
  return (url: urlPart, options: options);
}

/// 去掉 URL 尾部可解析的 JSON 选项（若有），只返回请求地址部分。
String stripUrlOptions(String raw) {
  final text = raw.trim();
  final scan = _scanOptionStart(text);
  if (scan.comma < 0) return text;
  return text.substring(0, scan.comma).trim();
}

/// 规范化 URL 模板 / 地址中尾随 `,{...}` JSON 选项的结构空白。
///
/// 真实书源常在尾随选项内部用换行排版，这些空白位于 JSON 记号之间（字符串
/// 字面量之外），对选项语义没有影响，却会让「模板含控制字符」的前置校验拒绝
/// 整条地址。本函数只修正这类结构空白：
///
/// - 用与 [splitUrlOptions] 相同的候选扫描把地址与选项原文分开；
/// - 仅当选项段是**严格 JSON 对象**时生效：删除 JSON 字符串字面量之外的结构
///   空白（换行 / 回车 / 制表 / 空格），得到 `<地址>,<紧凑 JSON>`；随后以
///   「紧凑文本重新解析并编码的结果与原文一致」自检，保证键、值、顺序与数值
///   语义都不变，字符串内部的字符与转义原样保留；
/// - 结构空白也覆盖 `,` 与 `{` 之间的换行/回车（真实书源把选项整体换行到
///   下一行时就是这种写法），此时紧凑结果里的这处空白同样被删除；
/// - 地址段仍含控制字符（`< 0x20` 或 DEL）时返回 null：这类控制字符不属于
///   选项排版，交由调用方既有校验路径拒绝；
/// - 无尾随选项，或选项不是严格 JSON（例如真实书源常见的单引号 JS 字面量）
///   时原样返回（已去首尾空白），不扩大可接受的选项语法。
///
/// 返回 null 只表示「不能安全规范化」，调用方应回退到原文继续既有校验。
String? normalizeUrlOptionWhitespace(String raw) {
  final text = raw.trim();
  if (!text.endsWith('}')) return text;
  final scan = _scanOptionStart(text);
  if (scan.comma < 0) return text;
  final address = text.substring(0, scan.comma);
  if (_containsControlCharacter(address)) return null;
  final jsonText = text.substring(scan.brace);
  // 整条文本没有控制字符时无需规范化：空格不会触发控制字符校验。此处按整条
  // 判定（而非只看选项段），让 `,` 与 `{` 之间的换行也进入下面的紧凑路径；
  // 地址段已在上面确认不含控制字符。
  if (!_containsControlCharacter(text)) return text;
  final Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } catch (_) {
    // 非严格 JSON（单引号/无引号键等）保持原文，走既有的 JS 字面量路径。
    return text;
  }
  if (decoded is! Map) return text;
  final compact = _stripJsonStructuralWhitespace(jsonText);
  if (_containsControlCharacter(compact)) return text;
  final Object? reDecoded;
  try {
    reDecoded = jsonDecode(compact);
  } catch (_) {
    return text;
  }
  if (jsonEncode(reDecoded) != jsonEncode(decoded)) return text;
  return '$address,$compact';
}

/// 删除 JSON 文本中字符串字面量之外的结构空白；字符串内的字符与转义原样保留。
String _stripJsonStructuralWhitespace(String json) {
  final out = StringBuffer();
  var inString = false;
  var escaped = false;
  for (var index = 0; index < json.length; index++) {
    final unit = json.codeUnitAt(index);
    if (inString) {
      out.writeCharCode(unit);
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
      out.writeCharCode(unit);
      continue;
    }
    if (unit == 0x0a || unit == 0x0d || unit == 0x09 || unit == 0x20) continue;
    out.writeCharCode(unit);
  }
  return out.toString();
}

/// 解析并校验 URL 尾随选项。
///
/// - 互斥键（`proxy` 与 `dnsIp`）同时出现时报错；
/// - `body` 与 `bodyJs` 可共存：`body` 作为请求体，`bodyJs` 作为响应体二次
///   处理脚本原样保留；
/// - `js`（脚本选项）当前版本未接入，出现即报错；
/// - `webView` 仅支持布尔开关：`true` 表示把传输层已获取的 HTML 交给平台
///   离屏渲染后供原有规则解析（不另发请求），`false` 严格保留普通行为；
///   非布尔值（如脚本字符串）报错，不做隐式转换；
/// - 未知键报错；
/// - 值类型不符合预期时报错。
UrlRequestOptions parseUrlRequestOptions(
  Map<String, dynamic> raw, {
  required String phase,
  String? url,
}) {
  ParserException fail(String message) => ParserException(
    kind: ParserErrorKind.invalidFormat,
    phase: phase,
    message: message,
    url: url,
  );

  if (raw.containsKey('proxy') && raw.containsKey('dnsIp')) {
    throw fail('URL 选项 proxy 与 dnsIp 互斥，不能同时设置');
  }
  for (final key in _deferredOptionKeys) {
    if (raw.containsKey(key)) {
      throw fail('URL 选项 $key（脚本选项）暂未接入，当前版本不支持该能力');
    }
  }
  for (final key in raw.keys) {
    if (!_supportedOptionKeys.contains(key)) {
      throw fail('URL 选项含未知键 "$key"（支持: ${_supportedOptionKeys.join(' / ')}）');
    }
  }

  final method = raw.containsKey('method')
      ? _requireNonEmptyString(raw['method'], 'method', fail)
      : null;
  String? body;
  if (raw.containsKey('body')) {
    final value = raw['body'];
    if (value is! String) {
      throw fail('URL 选项 body 必须是字符串');
    }
    body = value;
  }
  String? bodyJs;
  if (raw.containsKey('bodyJs')) {
    final value = raw['bodyJs'];
    if (value is! String) {
      throw fail('URL 选项 bodyJs 必须是字符串');
    }
    // 原样保留脚本文本，不做 trim 或转义还原，交由后续执行阶段处理。
    bodyJs = value;
  }
  var headers = const <String, String>{};
  if (raw.containsKey('headers')) {
    final rawHeaders = raw['headers'];
    final decodedHeaders = rawHeaders is String
        ? _tryDecodeJsonObject(rawHeaders)
        : rawHeaders;
    headers = Map<String, String>.unmodifiable(
      _decodeHeaderMap(
        decodedHeaders,
        'URL 选项 headers',
        (message) => fail(message),
      ),
    );
  }
  final charset = raw.containsKey('charset')
      ? _requireNonEmptyString(raw['charset'], 'charset', fail)
      : null;
  Duration? timeout;
  if (raw.containsKey('timeout')) {
    final value = raw['timeout'];
    if (value is! int || value <= 0) {
      throw fail('URL 选项 timeout 必须是正整数毫秒');
    }
    timeout = Duration(milliseconds: value);
  }
  bool? followRedirects;
  if (raw.containsKey('followRedirects')) {
    final value = raw['followRedirects'];
    if (value is! bool) {
      throw fail('URL 选项 followRedirects 必须是布尔值');
    }
    followRedirects = value;
  }
  bool? webView;
  if (raw.containsKey('webView')) {
    final value = raw['webView'];
    if (value is! bool) {
      throw fail('URL 选项 webView 必须是布尔值（脚本形式 webView 暂不支持）');
    }
    webView = value;
  }
  final proxy = raw.containsKey('proxy')
      ? _requireNonEmptyString(raw['proxy'], 'proxy', fail)
      : null;
  final dnsIp = raw.containsKey('dnsIp')
      ? _requireNonEmptyString(raw['dnsIp'], 'dnsIp', fail)
      : null;

  return UrlRequestOptions(
    method: method?.toUpperCase(),
    body: body,
    bodyJs: bodyJs,
    headers: headers,
    charset: charset,
    timeout: timeout,
    followRedirects: followRedirects,
    proxy: proxy,
    dnsIp: dnsIp,
    webView: webView,
  );
}

/// 解析书源顶层 `header`（JSON 对象文本）为请求头映射；空值返回空映射。
Map<String, String> parseSourceHeaders(String? raw, {required String phase}) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return const <String, String>{};
  ParserException fail(String message, {Object? cause}) => ParserException(
    kind: ParserErrorKind.invalidFormat,
    phase: phase,
    message: message,
    field: 'header',
    rule: raw,
    cause: cause,
  );
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (e) {
    throw fail('书源 header 不是合法 JSON: $e', cause: e);
  }
  return Map<String, String>.unmodifiable(
    _decodeHeaderMap(decoded, '书源 header', (message) => fail(message)),
  );
}

/// 大小写不敏感合并请求头：请求级 [requestHeaders] 覆盖书源级
/// [sourceHeaders]，被覆盖的旧键名不再出现在结果中。
Map<String, String> mergeRequestHeaders({
  required Map<String, String> sourceHeaders,
  required Map<String, String> requestHeaders,
}) {
  final result = <String, String>{};
  final keyByLowerCase = <String, String>{};
  void putAll(Map<String, String> headers) {
    for (final entry in headers.entries) {
      final lower = entry.key.toLowerCase();
      final existing = keyByLowerCase[lower];
      if (existing != null) result.remove(existing);
      result[entry.key] = entry.value;
      keyByLowerCase[lower] = entry.key;
    }
  }

  putAll(sourceHeaders);
  putAll(requestHeaders);
  return Map<String, String>.unmodifiable(result);
}

/// 校验 URL 中不含当前版本未接入的模板占位符（如 `{{sourceKey}}` /
/// `{{Url()}}`）；残留的 `{{key}}` / `{{page}}` 允许通过。
///
/// `{{baseUrl}}` 与 `{{source.getBookSourceUrl()}}` 已在搜索 / 发现地址的白名单
/// 展开（[expandUrlTemplateWithContext]）与规则模板子集（`RuleContext.baseUrl`）
/// 中展开；只有在这些层都未展开时（例如 JS 规则把模板符号当字面量返回）才会
/// 残留到这里，此时仍按未接入拒绝并给出固定安全文案，避免把带花括号的地址交给
/// 网络层。
void assertNoUnsupportedUrlTemplates(String url, {required String phase}) {
  for (final match in _templatePattern.allMatches(url)) {
    final expr = (match.group(1) ?? '').trim();
    final lower = expr.toLowerCase();
    if (lower == 'page' || lower == 'key') continue;
    throw ParserException(
      kind: ParserErrorKind.invalidFormat,
      phase: phase,
      message: 'URL 模板占位符 {{$expr}} 暂未接入，当前版本不支持',
      rule: url,
    );
  }
}

/// 将 [ref] 解析为绝对 URL；[baseUrl] 无法解析为绝对地址时原样返回 [ref]。
String resolveUrl(String baseUrl, String ref) {
  final value = ref.trim();
  if (value.isEmpty) return baseUrl;
  final lower = value.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return value;
  }
  final base = Uri.tryParse(baseUrl.trim());
  if (base == null || !base.hasScheme) return value;
  // 含当前版本未接入的模板占位符时原样返回，避免 Uri.resolve 将其百分号
  // 编码后无法被下游识别，交由请求构造阶段报明确异常。
  if (_hasUnsupportedTemplate(value)) return value;
  final scan = _scanOptionStart(value);
  if (scan.comma < 0) return base.resolve(value).toString();
  // 尾随 JSON 选项原样保留，只对地址部分做相对解析，避免 `{`、`"` 被
  // Uri.resolve 做百分号编码。
  final address = value.substring(0, scan.comma);
  final suffix = value.substring(scan.comma);
  return '${base.resolve(address).toString()}$suffix';
}

/// 从右向左扫描尾随选项起点：仅当 `,{` 候选之后的文本能解析为 JSON 对象时
/// 才返回该候选的 `comma`（`,` 位置）与 `brace`（`{` 位置）。
({int comma, int brace, bool sawCandidate}) _scanOptionStart(String text) {
  if (!text.endsWith('}')) {
    return (comma: -1, brace: -1, sawCandidate: false);
  }
  var sawCandidate = false;
  var searchFrom = text.length - 1;
  while (searchFrom >= 0) {
    final comma = text.lastIndexOf(',', searchFrom);
    if (comma < 0) break;
    var brace = comma + 1;
    // `,` 与 `{` 之间允许 JSON 结构空白（空格 / 制表 / 换行 / 回车）：
    // 真实书源常把选项整体换行排版，这处空白不改变选项归属。
    while (brace < text.length &&
        _isStructuralJsonWhitespace(text.codeUnitAt(brace))) {
      brace++;
    }
    if (brace < text.length && text[brace] == '{') {
      sawCandidate = true;
      if (_tryDecodeJsonObject(text.substring(brace)) != null) {
        return (comma: comma, brace: brace, sawCandidate: true);
      }
    }
    searchFrom = comma - 1;
  }
  return (comma: -1, brace: -1, sawCandidate: sawCandidate);
}

/// 是否为 JSON 结构空白（`0x20` / `0x09` / `0x0a` / `0x0d`）。
///
/// 严格限定为 JSON 规范允许的四个空白码位：垂直制表、换页等其它控制字符
/// 不视为排版空白，仍交由调用方的控制字符校验拒绝。
bool _isStructuralJsonWhitespace(int unit) =>
    unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d;

/// 是否残留未在模板展开层处理掉的占位符（`{{key}}` / `{{page}}` 除外）。
///
/// 用于 [resolveUrl] 原样返回含占位符的引用，避免 `Uri.resolve` 将其百分号
/// 编码；`{{baseUrl}}` 若未在 [expandUrlTemplateWithContext] 中展开而残留到
/// 这里，同样按占位符处理，交由 [assertNoUnsupportedUrlTemplates] 报明确异常。
bool _hasUnsupportedTemplate(String value) {
  for (final match in _templatePattern.allMatches(value)) {
    final lower = (match.group(1) ?? '').trim().toLowerCase();
    if (lower == 'page' || lower == 'key') continue;
    return true;
  }
  return false;
}

Map<String, dynamic>? _tryDecodeJsonObject(String text) {
  final decoded = _tryDecodeJsonOrJsLiteral(text);
  if (decoded is Map) {
    return Map<String, dynamic>.from(decoded);
  }
  return null;
}

/// 先按 JSON 解析，失败后回退到受限 JS 字面量解析。
///
/// 仅用于 URL 尾随选项这类数据字面量：支持单引号字符串、无引号键、嵌套对象
/// 与数组、数字、布尔、null；不支持表达式、函数调用、模板字符串或未加引号的
/// 标识符取值，避免把书源脚本语法误当作配置解析。
Object? _tryDecodeJsonOrJsLiteral(String text) {
  try {
    return jsonDecode(text);
  } catch (_) {
    // JSON 解析失败，继续尝试真实书源常见的 JS 字面量写法。
  }
  try {
    return _JsLiteralParser(text).parse();
  } catch (_) {
    return null;
  }
}

class _JsLiteralParser {
  _JsLiteralParser(this._source);

  /// JS 字面量输入长度上限（UTF-16 码元数，64KiB）：超限时直接判为非法字面量，
  /// 避免解析器在超长选项上耗时。
  static const int _maxLength = 64 * 1024;

  /// 对象/数组嵌套深度上限：超限时直接判为非法字面量，避免深层递归栈溢出。
  static const int _maxDepth = 64;

  final String _source;
  int _pos = 0;
  int _depth = 0;

  Object? parse() {
    if (_source.length > _maxLength) {
      throw const FormatException('JS literal exceeds maximum length');
    }
    _skipWhitespace();
    final value = _parseValue();
    _skipWhitespace();
    if (_pos != _source.length) {
      throw const FormatException('Unexpected trailing characters');
    }
    return value;
  }

  Object? _parseValue() {
    _skipWhitespace();
    if (_pos >= _source.length) {
      throw const FormatException('Unexpected end of JS literal');
    }
    final char = _source.codeUnitAt(_pos);
    if (char == 0x7b) return _parseObject();
    if (char == 0x5b) return _parseArray();
    if (char == 0x27 || char == 0x22) return _parseString(_source[_pos]);
    if (char == 0x2d || _isDigit(char)) return _parseNumber();
    final identifier = _tryParseIdentifier();
    if (identifier == 'true') return true;
    if (identifier == 'false') return false;
    if (identifier == 'null') return null;
    throw FormatException('Unsupported JS literal at $_pos');
  }

  Map<String, dynamic> _parseObject() {
    _enterContainer();
    try {
      _pos++;
      final result = <String, dynamic>{};
      _skipWhitespace();
      if (_peekChar() == '}') {
        _pos++;
        return result;
      }
      while (true) {
        _skipWhitespace();
        final key = _parseKey();
        _skipWhitespace();
        if (_peekChar() != ':') {
          throw const FormatException('Expected ":" after object key');
        }
        _pos++;
        result[key] = _parseValue();
        _skipWhitespace();
        final next = _peekChar();
        if (next == ',') {
          _pos++;
          _skipWhitespace();
          if (_peekChar() == '}') {
            _pos++;
            return result;
          }
          continue;
        }
        if (next == '}') {
          _pos++;
          return result;
        }
        throw const FormatException('Expected "," or "}" in object');
      }
    } finally {
      _depth--;
    }
  }

  List<dynamic> _parseArray() {
    _enterContainer();
    try {
      _pos++;
      final result = <dynamic>[];
      _skipWhitespace();
      if (_peekChar() == ']') {
        _pos++;
        return result;
      }
      while (true) {
        result.add(_parseValue());
        _skipWhitespace();
        final next = _peekChar();
        if (next == ',') {
          _pos++;
          _skipWhitespace();
          if (_peekChar() == ']') {
            _pos++;
            return result;
          }
          continue;
        }
        if (next == ']') {
          _pos++;
          return result;
        }
        throw const FormatException('Expected "," or "]" in array');
      }
    } finally {
      _depth--;
    }
  }

  void _enterContainer() {
    if (_depth >= _maxDepth) {
      throw const FormatException('JS literal exceeds maximum nesting depth');
    }
    _depth++;
  }

  String _parseKey() {
    _skipWhitespace();
    final char = _peekChar();
    if (char == "'" || char == '"') return _parseString(char);
    final identifier = _tryParseIdentifier();
    if (identifier == null) {
      throw const FormatException('Expected object key');
    }
    return identifier;
  }

  String _parseString(String quote) {
    _pos++;
    final buffer = StringBuffer();
    while (_pos < _source.length) {
      final char = _source[_pos++];
      if (char == quote) return buffer.toString();
      if (char == '\\') {
        if (_pos >= _source.length) {
          throw const FormatException('Unterminated escape in string');
        }
        final escaped = _source[_pos++];
        if (escaped == "'") {
          buffer.write("'");
        } else if (escaped == '"') {
          buffer.write('"');
        } else if (escaped == '\\') {
          buffer.write('\\');
        } else if (escaped == '/') {
          buffer.write('/');
        } else if (escaped == 'b') {
          buffer.write('\b');
        } else if (escaped == 'f') {
          buffer.write('\f');
        } else if (escaped == 'n') {
          buffer.write('\n');
        } else if (escaped == 'r') {
          buffer.write('\r');
        } else if (escaped == 't') {
          buffer.write('\t');
        } else if (escaped == 'v') {
          buffer.writeCharCode(0x0b);
        } else if (escaped == '0') {
          // `\0` 后跟数字属于 legacy octal 转义，语义存在歧义，直接拒绝。
          if (_pos < _source.length && _isDigit(_source.codeUnitAt(_pos))) {
            throw const FormatException('Legacy octal escape is not supported');
          }
          buffer.writeCharCode(0x00);
        } else if (escaped == 'u') {
          buffer.writeCharCode(_parseHexEscape(4, 'Invalid unicode escape'));
        } else if (escaped == 'x') {
          buffer.writeCharCode(_parseHexEscape(2, 'Invalid hex escape'));
        } else if (escaped == '\n') {
          // JS 行续接：忽略反斜杠与换行。
        } else if (escaped == '\r') {
          if (_pos < _source.length && _source[_pos] == '\n') _pos++;
        } else {
          buffer.write(escaped);
        }
        continue;
      }
      if (char == '\n' || char == '\r') {
        throw const FormatException('Unterminated string');
      }
      buffer.write(char);
    }
    throw const FormatException('Unterminated string');
  }

  /// 读取固定长度的 hex 转义并返回码点；只接受 0-9/a-f/A-F，拒绝正负号等。
  int _parseHexEscape(int length, String message) {
    if (_pos + length > _source.length) {
      throw FormatException(message);
    }
    for (var i = 0; i < length; i++) {
      if (!_isHexDigit(_source.codeUnitAt(_pos + i))) {
        throw FormatException(message);
      }
    }
    final code = int.parse(_source.substring(_pos, _pos + length), radix: 16);
    _pos += length;
    return code;
  }

  num _parseNumber() {
    final start = _pos;
    if (_peekChar() == '-') _pos++;
    final integerStart = _pos;
    while (_pos < _source.length && _isDigit(_source.codeUnitAt(_pos))) {
      _pos++;
    }
    if (_pos == integerStart) {
      throw const FormatException('Invalid number');
    }
    if (_peekChar() == '.') {
      _pos++;
      final fractionStart = _pos;
      while (_pos < _source.length && _isDigit(_source.codeUnitAt(_pos))) {
        _pos++;
      }
      if (_pos == fractionStart) {
        throw const FormatException('Invalid number');
      }
    }
    final exponent = _peekChar();
    if (exponent == 'e' || exponent == 'E') {
      _pos++;
      final sign = _peekChar();
      if (sign == '+' || sign == '-') _pos++;
      final exponentStart = _pos;
      while (_pos < _source.length && _isDigit(_source.codeUnitAt(_pos))) {
        _pos++;
      }
      if (_pos == exponentStart) {
        throw const FormatException('Invalid number');
      }
    }
    final number = num.tryParse(_source.substring(start, _pos));
    if (number == null) {
      throw const FormatException('Invalid number');
    }
    return number;
  }

  String? _tryParseIdentifier() {
    if (_pos >= _source.length) return null;
    final first = _source.codeUnitAt(_pos);
    if (!_isIdentifierStart(first)) return null;
    final start = _pos++;
    while (_pos < _source.length &&
        _isIdentifierPart(_source.codeUnitAt(_pos))) {
      _pos++;
    }
    return _source.substring(start, _pos);
  }

  String _peekChar() => _pos < _source.length ? _source[_pos] : '';

  void _skipWhitespace() {
    while (_pos < _source.length) {
      final char = _source.codeUnitAt(_pos);
      if (char == 0x20 ||
          char == 0x09 ||
          char == 0x0a ||
          char == 0x0d ||
          char == 0x0b ||
          char == 0x0c ||
          char == 0xa0 ||
          char == 0xfeff) {
        _pos++;
      } else {
        break;
      }
    }
  }

  static bool _isDigit(int char) => char >= 0x30 && char <= 0x39;

  static bool _isHexDigit(int char) =>
      _isDigit(char) ||
      (char >= 0x41 && char <= 0x46) ||
      (char >= 0x61 && char <= 0x66);

  static bool _isIdentifierStart(int char) =>
      (char >= 0x41 && char <= 0x5a) ||
      (char >= 0x61 && char <= 0x7a) ||
      char == 0x5f ||
      char == 0x24;

  static bool _isIdentifierPart(int char) =>
      _isIdentifierStart(char) || _isDigit(char);
}

Map<String, String> _decodeHeaderMap(
  Object? value,
  String label,
  ParserException Function(String message) fail,
) {
  if (value is! Map) {
    throw fail('$label 必须是 JSON 对象');
  }
  final result = <String, String>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String || key.trim().isEmpty) {
      throw fail('$label 的键必须是非空字符串');
    }
    final headerValue = entry.value;
    if (headerValue is! String && headerValue is! num && headerValue is! bool) {
      throw fail('$label.$key 必须是字符串');
    }
    result[key.trim()] = headerValue.toString();
  }
  return result;
}

String _requireNonEmptyString(
  Object? value,
  String key,
  ParserException Function(String message) fail,
) {
  if (value is! String || value.trim().isEmpty) {
    throw fail('URL 选项 $key 必须是非空字符串');
  }
  return value.trim();
}

/// 构建搜索请求地址（白名单模板展开、相对地址按 [bookSourceUrl] 解析与 HTTP(S) 校验）。
///
/// - [searchUrl]：书源原始搜索地址模板（可含 `{{key}}` / `{{page}}` /
///   `{{source.getBookSourceUrl()}}` / `{{baseUrl}}` 与 URL 尾随选项）；
/// - [bookSourceUrl]：运行时 `BookSource.bookSourceUrl` 原值（不自动补斜杠，
///   不使用内部 sourceKey）；
/// - [key]：搜索关键词（`key` 占位符按 URL 编码插入）；[page]：页码；
/// - [localFunctionValues]：已解析的本地函数模板取值映射；默认空映射时
///   含本地函数占位符的模板仍按原受限逻辑拒绝。
///
/// 返回展开并解析后的地址（尾随选项原样保留，交由请求构造阶段拆分）。
/// 失败抛出 [DynamicUrlTemplateException]（固定安全原因，不含原始表达式/地址/
/// 规则/选项）。
String buildSearchUrl({
  required String searchUrl,
  required String bookSourceUrl,
  required String key,
  required int page,
  Map<String, String> localFunctionValues = const {},
}) {
  return _resolveSearchUrl(
    searchUrl: searchUrl,
    bookSourceUrl: bookSourceUrl,
    key: key,
    page: page,
    localFunctionValues: localFunctionValues,
  ).resolved;
}

/// 搜索地址能力判断：`null` 表示当前版本支持构建该搜索地址，否则返回安全简短的
/// 中文原因（不含原始表达式、地址或规则）。
///
/// 与 [SourceParser.search] 运行时使用同一 URL 构建/校验逻辑；关键词/页码使用
/// 占位样本。
///
/// [localFunctionValues] 为预检用的可选明确映射；本函数保持静态，不执行
/// 任何真实脚本，也不访问网络。
String? searchUrlUnsupportedReason(
  String searchUrl,
  String bookSourceUrl, {
  Map<String, String> localFunctionValues = const {},
}) {
  // 动态脚本地址（`<js>` / `@js:` / `javascript:`）由运行时 JS 求值构造真实
  // 地址，静态预检不能执行脚本，这里按「可支持」放行，真实失败留到搜索执行
  // 时给出诊断。必须在模板规范化之前判断：脚本正文不属于 URL 模板。
  if (isDynamicScriptUrlTemplate(searchUrl.trim())) return null;
  try {
    final built = _resolveSearchUrl(
      searchUrl: searchUrl,
      bookSourceUrl: bookSourceUrl,
      key: 'keyword',
      page: 1,
      localFunctionValues: localFunctionValues,
    );
    parseUrlRequestOptions(built.options, phase: 'search');
    return null;
  } on DynamicUrlTemplateException catch (e) {
    return e.reason;
  } on ParserException {
    return '搜索地址的尾随选项不受支持或格式无效';
  }
}

/// 用动态脚本（`<js>` / `@js:` / `javascript:`）的求值结果构建搜索地址。
///
/// [evaluated] 是 JS 求值器返回的字符串（由调用方求值，本函数不执行脚本）。
/// 支持两种返回形态：
/// - 以 `{` 开头：JSON 请求对象，`url` 字段必填（可含白名单模板），其余字段
///   （`method` / `body` / `headers` / `charset` / `timeout` 等）作为 URL
///   尾随选项，沿用 [parseUrlRequestOptions] 的键白名单与类型校验；值为
///   `null` 的键视为未设置，非字符串 `body` 按 Legado 语义序列化为 JSON 文本；
/// - 其它：URL 字符串（允许 Legado 的 `url,{options}` 尾随选项写法）。
///
/// 两种形态随后与 [buildSearchUrl] 走同一套收尾流程：尾随选项结构空白规范化、
/// 白名单模板展开（`{{key}}` / `{{page}}` / `{{source.getBookSourceUrl()}}` /
/// `{{baseUrl}}` / 本地函数取值）、相对地址解析、尾随选项拆分，以及控制字符 /
/// 花括号 / HTTP(S) / host / userInfo 校验。失败抛出
/// [DynamicUrlTemplateException]（固定安全原因，不含原始表达式/地址/规则/选项）。
String buildEvaluatedSearchUrl({
  required String evaluated,
  required String bookSourceUrl,
  required String key,
  required int page,
  Map<String, String> localFunctionValues = const {},
}) {
  final text = evaluated.trim();
  if (text.isEmpty) {
    throw const DynamicUrlTemplateException('搜索地址动态脚本未返回内容');
  }
  final String candidate;
  if (text.startsWith('{')) {
    // 先尝试解析 JSON 请求对象；解析失败（例如脚本返回 `{{key}}` 开头的模板
    // 串，或带选项的 `{` 开头字面量）回退到 URL 字符串路径，继续走模板展开与
    // 花括号校验，不把模板串误报为 JSON 错误。
    final jsonCandidate = _evaluatedJsonUrlCandidate(text);
    candidate = jsonCandidate ?? text;
  } else {
    candidate = text;
  }
  final normalized = normalizeUrlOptionWhitespace(candidate) ?? candidate;
  final expanded = expandUrlTemplateWithContext(
    normalized,
    key: key,
    page: page,
    bookSourceUrl: bookSourceUrl,
    localFunctionValues: localFunctionValues,
  );
  return _finalizeSearchUrl(expanded, bookSourceUrl).resolved;
}

/// 尝试把动态脚本返回的 `{...}` 文本解析为 JSON 请求对象，并转换为
/// `地址,{选项}` 的尾随选项文本。
///
/// 返回 null 表示文本不是合法的 JSON 对象（例如脚本返回 `{{key}}` 开头的
/// 模板串），调用方应回退到 URL 字符串路径；是 JSON 对象但缺少 `url` 字段
/// 时抛固定原因，避免把请求对象本身当作地址使用。
String? _evaluatedJsonUrlCandidate(String text) {
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final rawUrl = decoded['url'];
  if (rawUrl is! String || rawUrl.trim().isEmpty) {
    throw const DynamicUrlTemplateException('搜索地址动态脚本返回的请求对象缺少 url 字段');
  }
  final options = <String, dynamic>{};
  for (final entry in decoded.entries) {
    final key = entry.key;
    if (key is! String || key == 'url') continue;
    final value = entry.value;
    // 值为 null 的键视为未设置。
    if (value == null) continue;
    // Legado 语义：非字符串 body（对象 / 数组 / 数字等）序列化为 JSON 文本，
    // 与 parseUrlRequestOptions 的「body 必须是字符串」口径对齐。
    options[key] =
        (key == 'body' && value is! String) ? jsonEncode(value) : value;
  }
  final url = rawUrl.trim();
  if (options.isEmpty) return url;
  return '$url,${jsonEncode(options)}';
}

({String resolved, String url, Map<String, dynamic> options})
_resolveSearchUrl({
  required String searchUrl,
  required String bookSourceUrl,
  required String key,
  required int page,
  Map<String, String> localFunctionValues = const {},
}) {
  // 先规范化尾随 JSON 选项内字符串之外的结构空白，使预检与运行时对同一个
  // 值继续做动态模板展开与选项解析（地址段控制字符由后续校验拒绝）。
  final trimmed = (normalizeUrlOptionWhitespace(searchUrl) ?? searchUrl).trim();
  if (trimmed.isEmpty) {
    throw const DynamicUrlTemplateException('书源未配置搜索地址');
  }
  if (isDynamicScriptUrlTemplate(trimmed)) {
    throw const DynamicUrlTemplateException('搜索地址是动态脚本地址，当前版本不支持');
  }
  final expanded = expandUrlTemplateWithContext(
    trimmed,
    key: key,
    page: page,
    bookSourceUrl: bookSourceUrl,
    localFunctionValues: localFunctionValues,
  );
  if (isDynamicScriptUrlTemplate(expanded)) {
    throw const DynamicUrlTemplateException('搜索地址是动态脚本地址，当前版本不支持');
  }
  return _finalizeSearchUrl(expanded, bookSourceUrl);
}

/// 搜索地址收尾校验（静态模板与动态脚本求值结果共用）：
/// 相对地址解析、尾随选项拆分、控制字符 / 花括号 / HTTP(S) / host / userInfo 校验。
({String resolved, String url, Map<String, dynamic> options})
_finalizeSearchUrl(String expanded, String bookSourceUrl) {
  final String resolved;
  try {
    resolved = resolveUrl(bookSourceUrl, expanded);
  } catch (_) {
    throw const DynamicUrlTemplateException('搜索地址无法解析');
  }
  final ({String url, Map<String, dynamic> options}) split;
  try {
    split = splitUrlOptions(resolved, phase: 'search');
  } on ParserException {
    throw const DynamicUrlTemplateException('搜索地址的尾随选项格式无效');
  } catch (_) {
    throw const DynamicUrlTemplateException('搜索地址无法解析');
  }
  if (_containsControlCharacter(split.url) ||
      split.url.contains('{') ||
      split.url.contains('}')) {
    throw const DynamicUrlTemplateException('搜索地址格式无效');
  }
  final uri = Uri.tryParse(split.url);
  final scheme = uri?.scheme.toLowerCase();
  if (uri == null ||
      (scheme != 'http' && scheme != 'https') ||
      uri.host.isEmpty) {
    throw const DynamicUrlTemplateException('搜索地址不是有效的 HTTP(S) 地址');
  }
  if (uri.userInfo.isNotEmpty) {
    throw const DynamicUrlTemplateException('搜索地址不能包含用户名或密码');
  }
  return (resolved: resolved, url: split.url, options: split.options);
}

bool _containsControlCharacter(String value) {
  for (final code in value.codeUnits) {
    if (code < 0x20 || code == 0x7f) return true;
  }
  return false;
}
