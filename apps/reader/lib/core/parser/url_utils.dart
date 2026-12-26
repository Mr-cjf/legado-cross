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
  'headers',
  'charset',
  'timeout',
  'followRedirects',
  'proxy',
  'dnsIp',
];

/// 规范中存在、但当前版本尚未接入的 URL 尾随选项键。
const List<String> _deferredOptionKeys = <String>['js', 'bodyJs', 'webView'];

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
    this.headers = const <String, String>{},
    this.charset,
    this.timeout,
    this.followRedirects,
    this.proxy,
    this.dnsIp,
  });

  /// 已规范化为大写的 HTTP 方法；null 表示未指定。
  final String? method;

  /// 请求体文本；null 表示未指定。
  final String? body;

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

/// 解析并校验 URL 尾随选项。
///
/// - 互斥键（`body` 与 `bodyJs`、`proxy` 与 `dnsIp`）同时出现时报错；
/// - `js` / `bodyJs` / `webView` 当前版本未接入，出现即报错；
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

  if (raw.containsKey('body') && raw.containsKey('bodyJs')) {
    throw fail('URL 选项 body 与 bodyJs 互斥，不能同时设置');
  }
  if (raw.containsKey('proxy') && raw.containsKey('dnsIp')) {
    throw fail('URL 选项 proxy 与 dnsIp 互斥，不能同时设置');
  }
  for (final key in _deferredOptionKeys) {
    if (raw.containsKey(key)) {
      throw fail('URL 选项 $key 暂未接入，当前版本不支持该能力');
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
  var headers = const <String, String>{};
  if (raw.containsKey('headers')) {
    headers = Map<String, String>.unmodifiable(
      _decodeHeaderMap(
        raw['headers'],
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
  final proxy = raw.containsKey('proxy')
      ? _requireNonEmptyString(raw['proxy'], 'proxy', fail)
      : null;
  final dnsIp = raw.containsKey('dnsIp')
      ? _requireNonEmptyString(raw['dnsIp'], 'dnsIp', fail)
      : null;

  return UrlRequestOptions(
    method: method?.toUpperCase(),
    body: body,
    headers: headers,
    charset: charset,
    timeout: timeout,
    followRedirects: followRedirects,
    proxy: proxy,
    dnsIp: dnsIp,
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

/// 校验 URL 中不含当前版本未接入的模板占位符（如 `{{baseUrl}}` /
/// `{{sourceKey}}` / `{{Url()}}`）；残留的 `{{key}}` / `{{page}}` 允许通过。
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
    while (brace < text.length && (text[brace] == ' ' || text[brace] == '\t')) {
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

bool _hasUnsupportedTemplate(String value) {
  for (final match in _templatePattern.allMatches(value)) {
    final lower = (match.group(1) ?? '').trim().toLowerCase();
    if (lower == 'page' || lower == 'key') continue;
    return true;
  }
  return false;
}

Map<String, dynamic>? _tryDecodeJsonObject(String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } catch (_) {
    // 不是合法 JSON 对象，交由调用方尝试更早的切分点。
  }
  return null;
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
///   `{{source.getBookSourceUrl()}}` 与 URL 尾随选项）；
/// - [bookSourceUrl]：运行时 `BookSource.bookSourceUrl` 原值（不自动补斜杠，
///   不使用内部 sourceKey）；
/// - [key]：搜索关键词（`key` 占位符按 URL 编码插入）；[page]：页码。
///
/// 返回展开并解析后的地址（尾随选项原样保留，交由请求构造阶段拆分）。
/// 失败抛出 [DynamicUrlTemplateException]（固定安全原因，不含原始表达式/地址/
/// 规则/选项）。
String buildSearchUrl({
  required String searchUrl,
  required String bookSourceUrl,
  required String key,
  required int page,
}) {
  return _resolveSearchUrl(
    searchUrl: searchUrl,
    bookSourceUrl: bookSourceUrl,
    key: key,
    page: page,
  ).resolved;
}

/// 搜索地址能力判断：`null` 表示当前版本支持构建该搜索地址，否则返回安全简短的
/// 中文原因（不含原始表达式、地址或规则）。
///
/// 与 [SourceParser.search] 运行时使用同一 URL 构建/校验逻辑；关键词/页码使用
/// 占位样本。
String? searchUrlUnsupportedReason(String searchUrl, String bookSourceUrl) {
  try {
    final built = _resolveSearchUrl(
      searchUrl: searchUrl,
      bookSourceUrl: bookSourceUrl,
      key: 'keyword',
      page: 1,
    );
    parseUrlRequestOptions(built.options, phase: 'search');
    return null;
  } on DynamicUrlTemplateException catch (e) {
    return e.reason;
  } on ParserException {
    return '搜索地址的尾随选项不受支持或格式无效';
  }
}

({String resolved, String url, Map<String, dynamic> options})
_resolveSearchUrl({
  required String searchUrl,
  required String bookSourceUrl,
  required String key,
  required int page,
}) {
  final trimmed = searchUrl.trim();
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
  );
  if (isDynamicScriptUrlTemplate(expanded)) {
    throw const DynamicUrlTemplateException('搜索地址是动态脚本地址，当前版本不支持');
  }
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
