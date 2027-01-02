/// JS 宿主 `source` 只读快照桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado `BookSource` 的差异在此记录）：
/// - 由 [buildJsSourceBridge] 返回 `Map<String, dynamic>`，供 JS 宿主注入为
///   `source` 全局对象；全部成员都是只读快照，不发起任何 IO/网络。
/// - `getKey()` 与 `bookSourceUrl` 返回**真实书源 URL**（`BookSource` 的
///   `bookSourceUrl` 持久字段），不是内部 `sourceKey`；页面 `baseUrl` 与内部
///   `sourceKey` 各自独立字段，互不替代。
/// - `key` 是 Legado `BookSource.getKey()` 的 JS 属性别名（Rhino 会把
///   `source.key` 解析到 `getKey()`）：取值与 `getKey()` 完全相同，即真实
///   书源 URL（书源脚本常用 `var su = source.key` 拼地址）。`sourceKey`
///   字段仍是内部键，两者缺省时取值相同、同址异名时不同。
/// - `loginUrl` 是书源持久字段 `loginUrl` 的原样快照（登录脚本/登录地址）；
///   书源未配置时为 null（键仍存在，脚本读取不抛 ReferenceError）。
/// - `enabledCookieJar` 是书源持久字段 `enabledCookieJar` 的布尔快照。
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
/// - 只读：不保留入参 `headers` 的可变引用，构造后修改入参不影响桥内容。
/// - 显式传入 [JsSourceVariableStore] 时额外注入唯一写入成员
///   `setVariable(value)`（对应 Legado `source.setVariable`）：只写当前内部
///   `sourceKey` 的书源变量一个位，不提供写任意字段或跨源能力。写入即时
///   更新内存，同一脚本内后续 `getVariable()` 可读；持久化由 store 异步合并
///   落盘，`variable` 属性仍是构造期快照。`value` 接受 null（清除覆盖）、
///   字符串、有限数字与布尔（转字符串）；其余类型或内部键为空按
///   `E_JS_EXCEPTION` 上报，超长/分区数超限按 `E_RESOURCE_LIMIT` 上报。
///   未传 store 时保持纯只读快照（成员集合与既有契约一致）。
/// - Legado 书源变量键值别名（仅在注入 [JsSourceVariableStore] 时提供）：
///   - `get(key)` 读取当前书源变量（JSON 对象文本）中 `key` 的原始值，缺失时
///     返回 null；变量不是 JSON 对象时返回 null。
///   - `put(key, value)` 把 `key` 写入书源变量映射并整串写回 store（`value`
///     规范同 `setVariable`，null 删除该键）；变量原文非 JSON 对象或写入被
///     拒绝时按 `E_JS_EXCEPTION` / `E_RESOURCE_LIMIT` 上报且不覆盖原值。
/// - `getBookSourceUrl()` 是 Legado `BookSource.getBookSourceUrl()` 的同值
///   别名，恒等价于 `getKey()` / `bookSourceUrl`（真实书源 URL）。
/// - `getKey()` / `getVariable()` 忽略多余实参（Legado 同名方法无参）。
/// - 登录态成员（对应 Legado `source` 登录系列）：
///   - `getLoginHeader()` / `getLoginInfo()` 返回当前内部 `sourceKey` 的登录
///     请求头 / 登录信息文本（可为 null）；初始读取优先 [JsSourceLoginStore]
///     的覆盖条目，无覆盖时回退 [loginHeader] / [loginInfo] 快照。
///   - `putLoginHeader(value)` / `putLoginInfo(value)` 与 `removeLoginHeader()` /
///     `removeLoginInfo()` 写回当前内部 `sourceKey`（`value` 为 null 等价清除
///     覆盖）；同一脚本内后续 `getLoginHeader()` / `getLoginInfo()` /
///     `getHeaderMap()` 立即可读。写入即时改内存、持久化由 store 异步合并落盘；
///     未注入 store 时写入按 `E_CAPABILITY_UNSUPPORTED` 上报（不静默吞掉）。
///   - `getHeaderMap(includeLogin)` 返回当前请求头映射：基础是构造期过滤后的
///     公开头快照，`includeLogin` 非 false 时合并当前登录请求头（JSON 对象
///     文本）中的字符串键值；非法 JSON 登录头不参与合并，不回显、不抛错。
///   - `getTag()` 返回书源名称（[sourceName]），未提供时为空串。
///   - `login()` 的登录管线与宿主通道尚未接入：始终按
///     `E_CAPABILITY_UNSUPPORTED` 上报并返回 null，不发起任何登录流程。
///   - `refreshJSLib()` 重新加载书源 `jsLib`：显式注入 [onRefreshJsLib] 时
///     调用该回调（由求值器剔除当前解释器缓存条目，下次求值重新预检 / 拉取
///     库源码）并返回 null；未注入回调时按 `E_CAPABILITY_UNSUPPORTED` 上报，
///     不静默吞掉。本成员本身不执行脚本、不联网、不读写任何存储。
library;

import 'dart:convert';

import '../contracts/rule_engine.dart';
import 'js_source_login_store.dart';
import 'js_source_variable_store.dart';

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
/// - [loginUrl]：书源 `loginUrl` 快照，`loginUrl` 原样返回（可为 null）。
/// - [enabledCookieJar]：书源 `enabledCookieJar` 布尔快照。
/// - [variable]：真实可空书源变量，`getVariable()` / `variable` 原样返回。
/// - [baseUrl]：当前页面 URL（默认空串），与书源 URL 相互独立。
/// - [sourceKey]：内部书源主键；为 null 或空串时回退 [bookSourceUrl]。
/// - [headers]：书源公开请求头快照；敏感头在构造期剔除，入参不会被保留。
/// - [variableStore]：书源变量持久存储；为 null 时不注入 `setVariable`。
/// - [sourceName]：书源名称快照，`getTag()` 原样返回（null 时返回空串）。
/// - [loginHeader] / [loginInfo]：登录态初始快照（可为 null）。
/// - [loginStore]：登录态持久存储；为 null 时登录态保持只读（写入按
///   `E_CAPABILITY_UNSUPPORTED` 上报）。
/// - [onRefreshJsLib]：`refreshJSLib()` 的缓存失效回调（由求值器注入）；
///   为 null 时该成员按 `E_CAPABILITY_UNSUPPORTED` 上报。
/// - [onHostError]：桥拒绝调用时的脱敏诊断回调：`(错误码, 成员名)`；
///   成员名只固定为 `setVariable` / `putLoginHeader` / `removeLoginHeader` /
///   `putLoginInfo` / `removeLoginInfo` / `login` / `refreshJSLib`。
Map<String, dynamic> buildJsSourceBridge({
  required String bookSourceUrl,
  String? variable,
  String? loginUrl,
  String? sourceName,
  String? loginHeader,
  String? loginInfo,
  String baseUrl = '',
  String? sourceKey,
  bool enabledCookieJar = false,
  Map<String, String> headers = const <String, String>{},
  JsSourceVariableStore? variableStore,
  JsSourceLoginStore? loginStore,
  void Function()? onRefreshJsLib,
  void Function(String code, String member)? onHostError,
}) {
  final resolvedKey = (sourceKey == null || sourceKey.isEmpty)
      ? bookSourceUrl
      : sourceKey;
  // 构造期一次性过滤并编码：不保留 headers 的可变引用，也不暴露可变容器。
  final sanitizedHeaders = _sanitizeHeaders(headers);
  final headerText = jsonEncode(sanitizedHeaders);

  dynamic getKey([dynamic unused]) => bookSourceUrl;
  // 初始读取兼容书源快照（BookSource.extra['variable']）：store 有覆盖条目
  // 时优先读覆盖值，否则回退 [variable] 原样快照。
  dynamic currentVariable = variableStore == null
      ? variable
      : variableStore.variableFor(resolvedKey, initialSourceVariable: variable);
  dynamic getVariable([dynamic unused]) => currentVariable;

  dynamic setVariable([dynamic value]) {
    final store = variableStore;
    if (store == null || resolvedKey.trim().isEmpty) {
      onHostError?.call(RuleDiagnosticCode.jsException, 'setVariable');
      return null;
    }
    final normalized = _normalizeVariableValue(value);
    if (identical(normalized, _invalidVariableValue)) {
      onHostError?.call(RuleDiagnosticCode.jsException, 'setVariable');
      return null;
    }
    final result = store.write(resolvedKey, normalized as String?);
    switch (result) {
      case JsSourceVariableWriteResult.written:
        // 同脚本可读：写入/清除后立即可见；清除只移除覆盖条目，同脚本读 null，
        // 重启后由读方回退到书源快照值。
        currentVariable = normalized;
      case JsSourceVariableWriteResult.tooLong:
      case JsSourceVariableWriteResult.tooManySources:
        onHostError?.call(RuleDiagnosticCode.resourceLimit, 'setVariable');
      case JsSourceVariableWriteResult.invalidSourceKey:
        onHostError?.call(RuleDiagnosticCode.jsException, 'setVariable');
    }
    return null;
  }

  /// 解析当前书源变量为 JSON 对象映射。
  ///
  /// 返回 null 表示原文非空但不是 JSON 对象（`put` 拒绝覆盖，避免破坏原值）；
  /// 空值 / 空串按空映射处理。
  Map<String, dynamic>? decodeVariableMap() {
    final raw = currentVariable;
    if (raw == null) return <String, dynamic>{};
    if (raw is! String) return null;
    if (raw.trim().isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, dynamic>{
          for (final entry in decoded.entries)
            entry.key.toString(): entry.value,
        };
      }
    } catch (_) {
      // 非 JSON 变量文本。
    }
    return null;
  }

  /// Legado `source.get(key)`：读取书源变量映射的原始值。
  dynamic getVariableEntry([dynamic key]) {
    if (key == null) return null;
    final map = decodeVariableMap();
    if (map == null) return null;
    return map[key.toString()];
  }

  /// Legado `source.put(key, value)`：更新书源变量映射并整串写回 store。
  dynamic putVariableEntry([dynamic key, dynamic value]) {
    final store = variableStore;
    if (store == null ||
        resolvedKey.trim().isEmpty ||
        key == null ||
        key.toString().isEmpty) {
      onHostError?.call(RuleDiagnosticCode.jsException, 'put');
      return null;
    }
    final normalized = _normalizeVariableValue(value);
    if (identical(normalized, _invalidVariableValue)) {
      onHostError?.call(RuleDiagnosticCode.jsException, 'put');
      return null;
    }
    final map = decodeVariableMap();
    if (map == null) {
      // 原变量不是 JSON 对象：拒绝覆盖以免破坏书源既有变量文本。
      onHostError?.call(RuleDiagnosticCode.jsException, 'put');
      return null;
    }
    final name = key.toString();
    if (normalized == null) {
      map.remove(name);
    } else {
      map[name] = normalized;
    }
    final text = jsonEncode(map);
    final writeResult = store.write(resolvedKey, text);
    switch (writeResult) {
      case JsSourceVariableWriteResult.written:
        currentVariable = text;
      case JsSourceVariableWriteResult.tooLong:
      case JsSourceVariableWriteResult.tooManySources:
        onHostError?.call(RuleDiagnosticCode.resourceLimit, 'put');
      case JsSourceVariableWriteResult.invalidSourceKey:
        onHostError?.call(RuleDiagnosticCode.jsException, 'put');
    }
    return null;
  }

  dynamic getTag([dynamic unused]) => sourceName ?? '';

  // 登录态初始读取：store 有覆盖条目时优先读覆盖值，否则回退快照。
  dynamic currentLoginHeader = loginStore == null
      ? loginHeader
      : loginStore.getLoginHeader(resolvedKey, initialLoginHeader: loginHeader);
  dynamic currentLoginInfo = loginStore == null
      ? loginInfo
      : loginStore.getLoginInfo(resolvedKey, initialLoginInfo: loginInfo);
  dynamic getLoginHeader([dynamic unused]) => currentLoginHeader;
  dynamic getLoginInfo([dynamic unused]) => currentLoginInfo;

  void reportLoginWrite(JsSourceLoginWriteResult result, String member) {
    switch (result) {
      case JsSourceLoginWriteResult.written:
        break;
      case JsSourceLoginWriteResult.tooLong:
      case JsSourceLoginWriteResult.tooManySources:
        onHostError?.call(RuleDiagnosticCode.resourceLimit, member);
      case JsSourceLoginWriteResult.invalidSourceKey:
        onHostError?.call(RuleDiagnosticCode.jsException, member);
    }
  }

  /// 登录态写入公共路径：规范化入参（null 清除覆盖）、写回 store 并同步内存。
  dynamic writeLogin(
    dynamic value, {
    required bool header,
    required String member,
  }) {
    final store = loginStore;
    if (store == null) {
      onHostError?.call(RuleDiagnosticCode.capabilityUnsupported, member);
      return null;
    }
    if (resolvedKey.trim().isEmpty) {
      onHostError?.call(RuleDiagnosticCode.jsException, member);
      return null;
    }
    final normalized = _normalizeVariableValue(value);
    if (identical(normalized, _invalidVariableValue)) {
      onHostError?.call(RuleDiagnosticCode.jsException, member);
      return null;
    }
    final text = normalized as String?;
    final result = header
        ? store.putLoginHeader(resolvedKey, text)
        : store.putLoginInfo(resolvedKey, text);
    reportLoginWrite(result, member);
    if (result == JsSourceLoginWriteResult.written) {
      if (header) {
        currentLoginHeader = text;
      } else {
        currentLoginInfo = text;
      }
    }
    return null;
  }

  dynamic putLoginHeader([dynamic value]) =>
      writeLogin(value, header: true, member: 'putLoginHeader');
  dynamic removeLoginHeader([dynamic unused]) =>
      writeLogin(null, header: true, member: 'removeLoginHeader');
  dynamic putLoginInfo([dynamic value]) =>
      writeLogin(value, header: false, member: 'putLoginInfo');
  dynamic removeLoginInfo([dynamic unused]) =>
      writeLogin(null, header: false, member: 'removeLoginInfo');

  /// 当前请求头映射：公开头快照 + 可选登录头合并（JSON 对象字符串）。
  dynamic getHeaderMap([dynamic includeLoginArg]) {
    final includeLogin = includeLoginArg is bool ? includeLoginArg : true;
    final map = <String, String>{...sanitizedHeaders};
    if (includeLogin) {
      final header = currentLoginHeader;
      if (header is String && header.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(header);
          if (decoded is Map) {
            for (final entry in decoded.entries) {
              final name = entry.key;
              final value = entry.value;
              if (name is String && name.trim().isNotEmpty && value is String) {
                map[name] = value;
              }
            }
          }
        } catch (_) {
          // 非法 JSON 登录头不参与合并：返回基础公开头，不回显原文。
        }
      }
    }
    return map;
  }

  dynamic login([dynamic unused]) {
    onHostError?.call(RuleDiagnosticCode.capabilityUnsupported, 'login');
    return null;
  }

  /// `source.refreshJSLib()`：通知求值器剔除解释器缓存条目，下次求值重新
  /// 预检 / 拉取书源 `jsLib`。回调异常被吞掉（只上报脱敏诊断），不回显文本。
  dynamic refreshJSLib([dynamic unused]) {
    final callback = onRefreshJsLib;
    if (callback == null) {
      onHostError?.call(RuleDiagnosticCode.capabilityUnsupported, 'refreshJSLib');
      return null;
    }
    try {
      callback();
    } catch (_) {
      onHostError?.call(RuleDiagnosticCode.jsException, 'refreshJSLib');
    }
    return null;
  }

  final bridge = <String, dynamic>{
    'getKey': getKey,
    // Legado `BookSource.getBookSourceUrl()`：与 `getKey()` 同值。
    'getBookSourceUrl': getKey,
    // Legado `BookSource.getKey()` 的 Rhino 属性别名；与 `getKey()` 同值。
    'key': bookSourceUrl,
    'bookSourceUrl': bookSourceUrl,
    'loginUrl': loginUrl,
    'enabledCookieJar': enabledCookieJar,
    'getVariable': getVariable,
    'variable': currentVariable,
    'baseUrl': baseUrl,
    'sourceKey': resolvedKey,
    'header': headerText,
    'getTag': getTag,
    'getLoginHeader': getLoginHeader,
    'getLoginInfo': getLoginInfo,
    'putLoginHeader': putLoginHeader,
    'removeLoginHeader': removeLoginHeader,
    'putLoginInfo': putLoginInfo,
    'removeLoginInfo': removeLoginInfo,
    'getHeaderMap': getHeaderMap,
    'login': login,
    'refreshJSLib': refreshJSLib,
  };
  if (variableStore != null) {
    bridge['setVariable'] = setVariable;
    // Legado 书源变量键值别名：`source.get(key)` / `source.put(key, value)`。
    bridge['get'] = getVariableEntry;
    bridge['put'] = putVariableEntry;
  }
  return bridge;
}

/// 非法 JS 参数哨兵（`null` 表示清除覆盖，不能复用）。
const Object _invalidVariableValue = Object();

/// 规范化 `setVariable` 入参：null 透传（清除覆盖）、字符串原样、有限数字
/// 与布尔转字符串；其余类型返回 [_invalidVariableValue]。
Object? _normalizeVariableValue(dynamic value) {
  if (value == null) return null;
  if (value is String) return value;
  if (value is bool) return value ? 'true' : 'false';
  if (value is num) {
    if (!value.isFinite) return _invalidVariableValue;
    if (value == value.truncateToDouble()) {
      return value.toInt().toString();
    }
    return value.toString();
  }
  return _invalidVariableValue;
}
