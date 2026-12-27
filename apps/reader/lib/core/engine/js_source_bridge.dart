/// JS 宿主 `source` 只读快照桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado `BookSource` 的差异在此记录）：
/// - 由 [buildJsSourceBridge] 返回 `Map<String, dynamic>`，供 JS 宿主注入为
///   `source` 全局对象；全部成员都是只读快照，不发起任何 IO/网络。
/// - `getKey()` 与 `bookSourceUrl` 返回**真实书源 URL**（`BookSource` 的
///   `bookSourceUrl` 持久字段），不是内部 `sourceKey`；页面 `baseUrl` 与内部
///   `sourceKey` 各自独立字段，互不替代。
/// - `getVariable()` 与 `variable` 返回**真实可空书源变量**（书源 `variable`
///   持久字段）：书源未配置时为 null；空串保持空串，不做 trim，也不填充默认值。
/// - `header` 是过滤后的书源公开请求头 JSON 文本（对齐 Legado `BookSource.header`
///   的字符串形态）；空映射编码为 `{}`。
/// - 敏感头过滤：头名规范化（小写、去掉 `-` 与 `_`）后命中精确集合
///   （`cookie` / `setcookie` / `authorization` / `proxyauthorization` /
///   `wwwauthenticate` / `proxyauthenticate`）或子串集合（`apikey` /
///   `accesstoken` / `authtoken` / `refreshtoken` / `idtoken` / `secretkey` /
///   `privatekey` / `accesskey` / `password` / `passwd` / `credential` /
///   `sessionid` / `token` / `secret`）的头一律不进入快照；过滤静默进行，
///   不回显头名与头值，也不产生诊断。
/// - 只读：不提供 `setVariable` / `putVariable` / `set` / `put` / `write`
///   等任何写入成员；输入 `headers` 只在构造期一次性过滤并编码为字符串，
///   不保留其可变引用，构造后修改入参不影响桥内容。
/// - `getKey()` / `getVariable()` 忽略多余实参（Legado 同名方法无参）。
library;

import 'dart:convert';

/// 敏感请求头名称（规范化后：小写、去掉 `-` 与 `_`）精确匹配集合。
const Set<String> _sensitiveHeaderNames = <String>{
  'cookie',
  'setcookie',
  'authorization',
  'proxyauthorization',
  'wwwauthenticate',
  'proxyauthenticate',
};

/// 敏感请求头名称（规范化后）子串匹配集合：命中任一即过滤。
const Set<String> _sensitiveHeaderFragments = <String>{
  'apikey',
  'accesstoken',
  'authtoken',
  'refreshtoken',
  'idtoken',
  'secretkey',
  'privatekey',
  'accesskey',
  'password',
  'passwd',
  'credential',
  'sessionid',
  'token',
  'secret',
};

/// 头名规范化：小写并去掉 `-` 与 `_`，使 `X-API-Key` / `x_api_key` 等价。
String _normalizeHeaderName(String name) =>
    name.toLowerCase().replaceAll('-', '').replaceAll('_', '');

/// 是否为敏感请求头（命中精确集合或子串集合）。
bool _isSensitiveHeader(String name) {
  final normalized = _normalizeHeaderName(name);
  if (_sensitiveHeaderNames.contains(normalized)) return true;
  for (final fragment in _sensitiveHeaderFragments) {
    if (normalized.contains(fragment)) return true;
  }
  return false;
}

/// 过滤敏感请求头，返回新映射；不修改入参，不保留入参引用。
Map<String, String> _sanitizeHeaders(Map<String, String> headers) {
  final sanitized = <String, String>{};
  headers.forEach((name, value) {
    if (_isSensitiveHeader(name)) return;
    sanitized[name] = value;
  });
  return sanitized;
}

/// 构造只读 `source` 快照桥。
///
/// - [bookSourceUrl]：真实书源 URL，`getKey()` / `bookSourceUrl` 原样返回。
/// - [variable]：真实可空书源变量，`getVariable()` / `variable` 原样返回。
/// - [baseUrl]：当前页面 URL（默认空串），与书源 URL 相互独立。
/// - [sourceKey]：内部书源主键；为 null 或空串时回退 [bookSourceUrl]。
/// - [headers]：书源公开请求头快照；敏感头在构造期剔除，入参不会被保留。
Map<String, dynamic> buildJsSourceBridge({
  required String bookSourceUrl,
  String? variable,
  String baseUrl = '',
  String? sourceKey,
  Map<String, String> headers = const <String, String>{},
}) {
  final resolvedKey =
      (sourceKey == null || sourceKey.isEmpty) ? bookSourceUrl : sourceKey;
  // 构造期一次性过滤并编码：不保留 headers 的可变引用，也不暴露可变容器。
  final headerText = jsonEncode(_sanitizeHeaders(headers));

  dynamic getKey([dynamic unused]) => bookSourceUrl;
  dynamic getVariable([dynamic unused]) => variable;

  return <String, dynamic>{
    'getKey': getKey,
    'bookSourceUrl': bookSourceUrl,
    'getVariable': getVariable,
    'variable': variable,
    'baseUrl': baseUrl,
    'sourceKey': resolvedKey,
    'header': headerText,
  };
}
