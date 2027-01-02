/// JS worker isolate 协议：求值请求/结果与相关值的纯函数编解码。
///
/// 契约（当前实现策略，M1 只提供协议与快照 API，不改变既有求值行为）：
/// - 本文件只做数据整形：不启动 isolate、不发送端口消息、不依赖
///   `dart:isolate`。所有编解码函数都是纯函数，可在任意 isolate 调用。
/// - 编码产物只包含可跨 isolate 发送的数据：`null`、`bool`、`num`、
///   `String`、`List<Object?>` 与 `Map<String, Object?>`；任何其它对象
///   （闭包、模型对象、`DateTime` 等）经 [normalizeJsWorkerData] 递归归一化：
///   默认转成 `toString()` 文本，`strict: true` 时抛
///   [JsWorkerProtocolException]。
/// - 解码严格校验字段类型：缺失必填字段或类型不符一律抛
///   [JsWorkerProtocolException]；异常消息只含字段名与期望类型，不含脚本、
///   Cookie 值、URL 等原文（脱敏）。未知字段一律忽略（向前兼容）。
/// - 协议版本由 [jsWorkerProtocolVersion] 固定：编码写入 `protocolVersion`，
///   解码缺省按当前版本处理，不等于当前版本时拒绝。
/// - worker 内产生的宿主写入不直接改写宿主状态，而是以 [JsWriteOperation]
///   列表随求值结果回传，由调用方按顺序校验后回放（M2 接线）。
/// - 方案 C 的影子分区回放使用「分区差量」形状（[JsPartitionDelta]）：只承载
///   本次求值真正改写/删除的键，磁盘缓存条目额外携带剩余 TTL
///   （[JsDiskCacheEntry]），因此回放不会整体覆盖主 isolate 同分区的并发更新，
///   也不会把带过期的条目写成永不过期。
library;

import 'dart:typed_data';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import 'in_memory_cookie_store.dart';

/// 当前协议版本号。
const int jsWorkerProtocolVersion = 1;

/// 协议编解码失败（字段缺失、类型不符、版本不支持或值不可发送）。
class JsWorkerProtocolException implements Exception {
  const JsWorkerProtocolException(this.message);

  /// 脱敏说明：只含字段名与期望类型，不含脚本/凭据/URL 原文。
  final String message;

  @override
  String toString() => 'JsWorkerProtocolException($message)';
}

// ----------------------------------------------------------------- 归一化

/// 把任意值递归归一化为可跨 isolate 发送的数据。
///
/// - 原样保留：`null`、`bool`、`num`、`String`；
/// - `List` 或任意 `Iterable` 递归为 `List<Object?>`；
/// - `Map` 递归为 `Map<String, Object?>`（非 `String` 键默认转成文本）；
/// - 其它对象（闭包、模型对象、`DateTime` 等）默认转成 `toString()` 文本；
///   [strict] 为 true 时抛 [JsWorkerProtocolException]（消息只含路径与类型，
///   不含值原文）；
/// - 自引用（循环）结构在非严格模式下替换为 `'[Circular]'` 文本，避免无限
///   递归；严格模式下抛错。
Object? normalizeJsWorkerData(Object? value, {bool strict = false}) =>
    _normalizeJsWorkerData(
      value,
      strict: strict,
      path: r'$',
      seen: Set<Object>.identity(),
    );

Object? _normalizeJsWorkerData(
  Object? value, {
  required bool strict,
  required String path,
  required Set<Object> seen,
}) {
  if (value == null || value is bool || value is num || value is String) {
    return value;
  }
  if (value is Map) {
    if (!seen.add(value)) {
      return _unsupportedData(
        value,
        strict: strict,
        path: path,
        circular: true,
      );
    }
    try {
      final result = <String, Object?>{};
      for (final entry in value.entries) {
        final name = _normalizeMapKey(entry.key, strict: strict, path: path);
        result[name] = _normalizeJsWorkerData(
          entry.value,
          strict: strict,
          path: '$path.$name',
          seen: seen,
        );
      }
      return result;
    } finally {
      seen.remove(value);
    }
  }
  if (value is Iterable) {
    if (!seen.add(value)) {
      return _unsupportedData(
        value,
        strict: strict,
        path: path,
        circular: true,
      );
    }
    try {
      final result = <Object?>[];
      var index = 0;
      for (final item in value) {
        result.add(
          _normalizeJsWorkerData(
            item,
            strict: strict,
            path: '$path[$index]',
            seen: seen,
          ),
        );
        index += 1;
      }
      return result;
    } finally {
      seen.remove(value);
    }
  }
  return _unsupportedData(value, strict: strict, path: path, circular: false);
}

String _normalizeMapKey(
  Object? key, {
  required bool strict,
  required String path,
}) {
  if (key is String) return key;
  if (strict) {
    throw JsWorkerProtocolException('Map 键类型不可发送：path=$path');
  }
  return key == null ? 'null' : key.toString();
}

Object? _unsupportedData(
  Object value, {
  required bool strict,
  required String path,
  required bool circular,
}) {
  if (strict) {
    throw JsWorkerProtocolException(
      circular
          ? '存在循环引用：path=$path'
          : '值类型不可发送：path=$path type=${value.runtimeType}',
    );
  }
  if (circular) return '[Circular]';
  return value.toString();
}

// -------------------------------------------------------------- 诊断编解码

/// 编码 [JsDiagnostic] 为可发送的 Map；值为空的字段省略。
Map<String, Object?> encodeJsDiagnostic(JsDiagnostic diagnostic) {
  final map = <String, Object?>{
    'code': diagnostic.code,
    'message': diagnostic.message,
  };
  void putText(String field, String? value) {
    if (value != null) map[field] = value;
  }

  void putInt(String field, int? value) {
    if (value != null) map[field] = value;
  }

  putText('capability', diagnostic.capability);
  putText('className', diagnostic.className);
  putText('member', diagnostic.member);
  putText('ruleField', diagnostic.ruleField);
  putInt('scriptLine', diagnostic.scriptLine);
  putInt('scriptCol', diagnostic.scriptCol);
  putInt('elapsedMs', diagnostic.elapsedMs);
  putText('errorType', diagnostic.errorType);
  putText('reasonCode', diagnostic.reasonCode);
  final jsStack = diagnostic.jsStack;
  if (jsStack != null) map['jsStack'] = List<Object?>.of(jsStack);
  return map;
}

/// 解码 [JsDiagnostic]；字段缺失或类型非法时抛 [JsWorkerProtocolException]。
JsDiagnostic decodeJsDiagnostic(Map<String, Object?> map) {
  const context = 'JsDiagnostic';
  return JsDiagnostic(
    code: _requiredString(map, 'code', context),
    message: _requiredString(map, 'message', context),
    capability: _optionalString(map, 'capability', context),
    className: _optionalString(map, 'className', context),
    member: _optionalString(map, 'member', context),
    ruleField: _optionalString(map, 'ruleField', context),
    scriptLine: _optionalInt(map, 'scriptLine', context),
    scriptCol: _optionalInt(map, 'scriptCol', context),
    elapsedMs: _optionalInt(map, 'elapsedMs', context),
    jsStack: _optionalStringList(map, 'jsStack', context),
    errorType: _optionalString(map, 'errorType', context),
    reasonCode: _optionalString(map, 'reasonCode', context),
  );
}

// -------------------------------------------------- SourceRequest / Response

/// 编码 [SourceRequest] 的关键字段；值为空的字段省略。
Map<String, Object?> encodeSourceRequest(SourceRequest request) {
  final map = <String, Object?>{
    'url': request.url,
    'method': request.method,
    'headers': <String, Object?>{...request.headers},
    'timeoutMs': request.timeout.inMilliseconds,
    'followRedirects': request.followRedirects,
    'enabledCookieJar': request.enabledCookieJar,
  };
  final body = request.body;
  if (body != null) map['body'] = body;
  final bodyBytes = request.bodyBytes;
  if (bodyBytes != null) map['bodyBytes'] = List<Object?>.of(bodyBytes);
  final charset = request.charset;
  if (charset != null) map['charset'] = charset;
  final proxy = request.proxy;
  if (proxy != null) map['proxy'] = proxy;
  final dnsIp = request.dnsIp;
  if (dnsIp != null) map['dnsIp'] = dnsIp;
  final dnsIps = request.dnsIps;
  if (dnsIps != null) map['dnsIps'] = List<Object?>.of(dnsIps);
  final maxResponseBytes = request.maxResponseBytes;
  if (maxResponseBytes != null) map['maxResponseBytes'] = maxResponseBytes;
  return map;
}

/// 解码 [SourceRequest]；缺失字段使用 [SourceRequest] 自身的默认值。
SourceRequest decodeSourceRequest(Map<String, Object?> map) {
  const context = 'SourceRequest';
  final timeoutMs =
      _optionalInt(map, 'timeoutMs', context) ??
      SourceRequest.defaultTimeout.inMilliseconds;
  if (timeoutMs < 0) _fail(context, 'timeoutMs', '非负 int');
  final maxResponseBytes = _optionalInt(map, 'maxResponseBytes', context);
  if (maxResponseBytes != null && maxResponseBytes <= 0) {
    _fail(context, 'maxResponseBytes', '正整数');
  }
  return SourceRequest(
    url: _requiredString(map, 'url', context),
    method:
        _optionalString(map, 'method', context) ?? SourceRequest.defaultMethod,
    headers:
        _optionalStringMap(map, 'headers', context) ?? const <String, String>{},
    body: _optionalString(map, 'body', context),
    bodyBytes: _optionalIntList(map, 'bodyBytes', context),
    charset: _optionalString(map, 'charset', context),
    timeout: Duration(milliseconds: timeoutMs),
    followRedirects:
        _optionalBool(map, 'followRedirects', context) ??
        SourceRequest.defaultFollowRedirects,
    proxy: _optionalString(map, 'proxy', context),
    dnsIp: _optionalString(map, 'dnsIp', context),
    dnsIps: _optionalStringList(map, 'dnsIps', context),
    enabledCookieJar:
        _optionalBool(map, 'enabledCookieJar', context) ??
        SourceRequest.defaultEnabledCookieJar,
    maxResponseBytes: maxResponseBytes,
  );
}

/// 编码 [SourceResponse] 的关键字段；值为空的字段省略。
Map<String, Object?> encodeSourceResponse(SourceResponse response) {
  final map = <String, Object?>{
    'url': response.url,
    'statusCode': response.statusCode,
    'body': response.body,
    'headers': <String, Object?>{...response.headers},
    'setCookieHeaders': List<Object?>.of(response.setCookieHeaders),
    'durationMs': response.duration.inMilliseconds,
  };
  final contentType = response.contentType;
  if (contentType != null) map['contentType'] = contentType;
  final charset = response.charset;
  if (charset != null) map['charset'] = charset;
  final bodyBytes = response.bodyBytes;
  if (bodyBytes != null) map['bodyBytes'] = List<Object?>.of(bodyBytes);
  return map;
}

/// 解码 [SourceResponse]；`bodyBytes` 转为 [Uint8List]。
SourceResponse decodeSourceResponse(Map<String, Object?> map) {
  const context = 'SourceResponse';
  final durationMs = _optionalInt(map, 'durationMs', context) ?? 0;
  if (durationMs < 0) _fail(context, 'durationMs', '非负 int');
  final bodyBytes = _optionalIntList(map, 'bodyBytes', context);
  return SourceResponse(
    url: _requiredString(map, 'url', context),
    statusCode: _requiredInt(map, 'statusCode', context),
    body: _requiredString(map, 'body', context),
    headers:
        _optionalStringMap(map, 'headers', context) ?? const <String, String>{},
    setCookieHeaders:
        _optionalStringList(map, 'setCookieHeaders', context) ??
        const <String>[],
    contentType: _optionalString(map, 'contentType', context),
    charset: _optionalString(map, 'charset', context),
    bodyBytes: bodyBytes == null ? null : Uint8List.fromList(bodyBytes),
    duration: Duration(milliseconds: durationMs),
  );
}

// ------------------------------------------------------- StoredCookie 编解码

/// 编码 [StoredCookie] 为可发送的 Map；`expiresAt` 为毫秒时间戳。
Map<String, Object?> encodeStoredCookie(StoredCookie cookie) {
  final map = <String, Object?>{
    'name': cookie.name,
    'value': cookie.value,
    'domain': cookie.domain,
    'path': cookie.path,
    'secure': cookie.secure,
    'expired': cookie.expired,
  };
  final expires = cookie.expires;
  if (expires != null) map['expiresAt'] = expires.millisecondsSinceEpoch;
  return map;
}

/// 解码 [StoredCookie]；`expiresAt` 按 UTC 绝对毫秒时间还原。
StoredCookie decodeStoredCookie(Map<String, Object?> map) {
  const context = 'StoredCookie';
  final expiresAt = _optionalInt(map, 'expiresAt', context);
  DateTime? expires;
  if (expiresAt != null) {
    if (expiresAt < _minCookieExpiresAt || expiresAt > _maxCookieExpiresAt) {
      _fail(context, 'expiresAt', '1601-01-01 至 9999-12-31 的毫秒时间戳');
    }
    expires = DateTime.fromMillisecondsSinceEpoch(expiresAt, isUtc: true);
  }
  return StoredCookie(
    name: _requiredString(map, 'name', context),
    value: _requiredString(map, 'value', context),
    domain: _requiredString(map, 'domain', context),
    path: _requiredString(map, 'path', context),
    secure: _optionalBool(map, 'secure', context) ?? false,
    expires: expires,
    expired: _optionalBool(map, 'expired', context) ?? false,
  );
}

final int _minCookieExpiresAt = DateTime.utc(1601, 1, 1).millisecondsSinceEpoch;
final int _maxCookieExpiresAt = DateTime.utc(
  9999,
  12,
  31,
).millisecondsSinceEpoch;

// ----------------------------------------------------------- 能力与选项

/// 宿主注入能力开关：worker 侧据此决定注入哪些宿主桥。
///
/// 只声明“是否注入”，不携带凭据；对应桥的初值数据在
/// [JsWorkerSnapshots] / [JsWorkerContext] 中传递。
class JsHostCapabilities {
  const JsHostCapabilities({
    this.cookieStore = false,
    this.hostCache = false,
    this.diskCache = false,
    this.ruleVariables = false,
    this.variableStore = false,
    this.loginStore = false,
    this.bookVariableStore = false,
    this.httpClient = false,
    this.webView = false,
    this.webViewLoad = false,
    this.browserUi = false,
    this.sourceFormToast = false,
    this.localFiles = false,
    this.copyText = false,
    this.startBrowserDp = false,
    this.refreshHost = false,
    this.reGetBook = false,
    this.refreshTocUrl = false,
  });

  /// 是否注入 `cookie.*` 桥。
  final bool cookieStore;

  /// 是否注入 `cache.getFromMemory` / `putMemory` / `deleteMemory` 桥。
  final bool hostCache;

  /// 是否注入 `cache.get` / `put` / `delete` 磁盘桥。
  final bool diskCache;

  /// 是否注入共享的 `java.get` / `java.put` 规则临时变量表。
  final bool ruleVariables;

  /// 是否注入 `source.setVariable` 写回。
  final bool variableStore;

  /// 是否注入 `source` 登录态写回（`putLoginHeader` / `removeLoginHeader` /
  /// `putLoginInfo` / `removeLoginInfo`）。
  final bool loginStore;

  /// 是否注入书级变量写回（`book.putVariable` / `book.variableMap` 的持久
  /// 分区）。
  final bool bookVariableStore;

  /// 是否注入 `java.ajax` / `java.connect` / `java.get` / `java.post` 桥。
  final bool httpClient;

  /// 是否注入 `java.webView` 桥。
  final bool webView;

  /// 是否注入 `java.webViewGetSource` / `java.webViewGetOverrideUrl` 与
  /// `java.webView(null, url, ...)` 的联网加载（主 isolate 适配器实现
  /// `SourceWebViewUrlLoader`）。
  final bool webViewLoad;

  /// 是否注入 `java.showBrowser` / `java.openUrl` / `java.openVideoPlayer`
  /// 的浏览器界面类桥。
  final bool browserUi;

  /// 是否注入表单本地求值会话的受限 `java.toast` 桥。
  final bool sourceFormToast;

  /// 是否开放本地文件 / 解压桥（需白名单根目录非空，见
  /// [JsWorkerContext.jsLocalDirectories]）。
  ///
  /// worker 与主 isolate 共享文件系统：白名单根目录随请求快照传到 worker 后
  /// 直接复用同一受限路径沙盒（`js_local_path_sandbox.dart`），单次读写不经
  /// RPC 代理。
  final bool localFiles;

  /// 是否注入 `java.copyText(text)` 的宿主回调（主 isolate 侧已有
  /// `onCopyText`）。
  ///
  /// 回调无返回值：worker 侧经无回复 RPC 通知主 isolate 执行，诊断不变。
  final bool copyText;

  /// 是否注入 `java.startBrowserDp(url[, title])` 的宿主回调（主 isolate 侧
  /// 已有 `onStartBrowserDp`）。
  final bool startBrowserDp;

  /// 是否注入 `java.refreshBookInfo` / `refreshToc` / `refreshContent` /
  /// `refreshBookUrl` 的宿主刷新回调（主 isolate 侧已有 `refreshHost`）。
  final bool refreshHost;

  /// 是否注入 `java.reGetBook()` 的宿主回调（主 isolate 侧已有 `onReGetBook`）。
  final bool reGetBook;

  /// 是否注入 `java.refreshTocUrl()` 的宿主回调（主 isolate 侧已有
  /// `onRefreshTocUrl`）。
  final bool refreshTocUrl;

  /// 编码为可发送的 Map（全部字段都写出，缺失按 false 解码）。
  Map<String, Object?> encode() => <String, Object?>{
    'cookieStore': cookieStore,
    'hostCache': hostCache,
    'diskCache': diskCache,
    'ruleVariables': ruleVariables,
    'variableStore': variableStore,
    'loginStore': loginStore,
    'bookVariableStore': bookVariableStore,
    'httpClient': httpClient,
    'webView': webView,
    'webViewLoad': webViewLoad,
    'browserUi': browserUi,
    'sourceFormToast': sourceFormToast,
    'localFiles': localFiles,
    'copyText': copyText,
    'startBrowserDp': startBrowserDp,
    'refreshHost': refreshHost,
    'reGetBook': reGetBook,
    'refreshTocUrl': refreshTocUrl,
  };

  /// 解码；缺失字段按 false 处理。
  factory JsHostCapabilities.fromMap(Map<String, Object?> map) {
    const context = 'JsHostCapabilities';
    bool read(String field) => _optionalBool(map, field, context) ?? false;
    return JsHostCapabilities(
      cookieStore: read('cookieStore'),
      hostCache: read('hostCache'),
      diskCache: read('diskCache'),
      ruleVariables: read('ruleVariables'),
      variableStore: read('variableStore'),
      loginStore: read('loginStore'),
      bookVariableStore: read('bookVariableStore'),
      httpClient: read('httpClient'),
      webView: read('webView'),
      webViewLoad: read('webViewLoad'),
      browserUi: read('browserUi'),
      sourceFormToast: read('sourceFormToast'),
      localFiles: read('localFiles'),
      copyText: read('copyText'),
      startBrowserDp: read('startBrowserDp'),
      refreshHost: read('refreshHost'),
      reGetBook: read('reGetBook'),
      refreshTocUrl: read('refreshTocUrl'),
    );
  }
}

/// 求值器选项：与 `JsInterpreterEvaluator` 的构造开关一一对应。
class JsWorkerOptions {
  const JsWorkerOptions({this.enableToast = false, this.enableJsoup = false});

  /// 是否注入 no-op 的 `java.toast` / `java.longToast` 桥。
  final bool enableToast;

  /// 是否注入 `org.jsoup.Jsoup` 桥。
  final bool enableJsoup;

  /// 编码为可发送的 Map。
  Map<String, Object?> encode() => <String, Object?>{
    'enableToast': enableToast,
    'enableJsoup': enableJsoup,
  };

  /// 解码；缺失字段按 false 处理。
  factory JsWorkerOptions.fromMap(Map<String, Object?> map) {
    const context = 'JsWorkerOptions';
    return JsWorkerOptions(
      enableToast: _optionalBool(map, 'enableToast', context) ?? false,
      enableJsoup: _optionalBool(map, 'enableJsoup', context) ?? false,
    );
  }
}

/// 各宿主桥的分区快照初值（只携带当前内部 `sourceKey` 一份分区）。
///
/// 字段为 null 表示调用方未提供初值：注入与否由 [JsHostCapabilities]
/// 决定，缺失初值按空分区/空快照处理。
class JsWorkerSnapshots {
  const JsWorkerSnapshots({this.ruleVariables, this.hostCache, this.cookies});

  /// `java.get` / `java.put` 共享表的按源分区快照。
  final Map<String, String>? ruleVariables;

  /// `cache.getFromMemory` / `putMemory` 的按源分区快照。
  final Map<String, Object?>? hostCache;

  /// Cookie 存储快照（含会话 Cookie；`expiresAt` 为毫秒时间戳）。
  final List<StoredCookie>? cookies;

  /// 编码为可发送的 Map；null 字段省略。
  Map<String, Object?> encode() {
    final map = <String, Object?>{};
    final ruleVariablesValue = ruleVariables;
    if (ruleVariablesValue != null) {
      map['ruleVariables'] = <String, Object?>{
        for (final entry in ruleVariablesValue.entries) entry.key: entry.value,
      };
    }
    final hostCacheValue = hostCache;
    if (hostCacheValue != null) {
      map['hostCache'] = normalizeJsWorkerData(hostCacheValue);
    }
    final cookiesValue = cookies;
    if (cookiesValue != null) {
      map['cookies'] = <Object?>[
        for (final cookie in cookiesValue) encodeStoredCookie(cookie),
      ];
    }
    return map;
  }

  /// 解码；必须字段缺失时按 null 处理。
  factory JsWorkerSnapshots.fromMap(Map<String, Object?> map) {
    const context = 'JsWorkerSnapshots';
    return JsWorkerSnapshots(
      ruleVariables: _optionalStringMap(map, 'ruleVariables', context),
      hostCache: _optionalHostCache(map, 'hostCache', context),
      cookies: _optionalCookies(map, 'cookies', context),
    );
  }
}

// -------------------------------------------------------- 分区差量与 TTL

/// 一条磁盘缓存写回条目：值 + 剩余 TTL（毫秒；null 表示不过期）。
///
/// 值与 `JsDiskCache` 的存储值约束一致：只接受 `String`、`bool` 或有限 `num`。
class JsDiskCacheEntry {
  const JsDiskCacheEntry({required this.value, this.ttlMs});

  /// 缓存值。
  final Object value;

  /// 剩余过期毫秒数；null 表示不过期。
  final int? ttlMs;

  /// 编码为可发送的 Map。
  Map<String, Object?> encode() => <String, Object?>{
    'value': value,
    'ttlMs': ttlMs,
  };

  /// 解码；值类型非法或 `ttlMs` 类型非法时抛 [JsWorkerProtocolException]。
  factory JsDiskCacheEntry.fromMap(Map<String, Object?> map) {
    const context = 'JsDiskCacheEntry';
    final value = map['value'];
    if (value == null || !_isHostCacheValue(value)) {
      _fail(context, 'value', 'String/bool/有限 num');
    }
    final ttlMs = _optionalInt(map, 'ttlMs', context);
    return JsDiskCacheEntry(value: value, ttlMs: ttlMs);
  }
}

/// 编码磁盘缓存条目表：`key -> {'value': v, 'ttlMs': t?}`。
Map<String, Object?> encodeJsDiskCacheEntries(
  Map<String, JsDiskCacheEntry> entries,
) => <String, Object?>{
  for (final entry in entries.entries) entry.key: entry.value.encode(),
};

/// 解码磁盘缓存条目表；形状非法时抛 [JsWorkerProtocolException]。
Map<String, JsDiskCacheEntry> decodeJsDiskCacheEntries(Object? raw) {
  const context = 'JsDiskCacheEntries';
  if (raw == null) return const <String, JsDiskCacheEntry>{};
  if (raw is! Map) _fail(context, 'entries', 'Map<String, Map>');
  final result = <String, JsDiskCacheEntry>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String) _fail(context, 'entries', 'Map<String, Map>');
    if (value is! Map) _fail(context, 'entries', 'Map<String, Map>');
    result[key] = JsDiskCacheEntry.fromMap(
      _toObjectMap(value, context, 'entries'),
    );
  }
  return result;
}

/// 分区差量：只包含本次求值真正改写（[set]）与删除（[deleted]）的键。
///
/// 差分回放契约：主 isolate 只按差量应用写操作，绝不整体覆盖分区，因此
/// 求值/排队期间主侧在同一分区的新写入不会被旧的整分区快照回滚，磁盘缓存
/// 也不会删除主侧新增的键。
class JsPartitionDelta {
  const JsPartitionDelta({
    this.set = const <String, Object?>{},
    this.deleted = const <String>[],
  });

  /// 需要写入/覆盖的键值；磁盘缓存分区为 `key -> JsDiskCacheEntry.<encoded>`。
  final Map<String, Object?> set;

  /// 需要删除的键（只含求值前已存在、本次被脚本删除的键）。
  final List<String> deleted;

  /// 差量为空（无需回放任何写操作）。
  bool get isEmpty => set.isEmpty && deleted.isEmpty;

  /// 编码为可发送的 Map。
  Map<String, Object?> encode() => <String, Object?>{
    'set': normalizeJsWorkerData(set),
    'delete': <Object?>[...deleted],
  };

  /// 解码；字段类型非法时抛 [JsWorkerProtocolException]。
  factory JsPartitionDelta.fromMap(Map<String, Object?> map) {
    const context = 'JsPartitionDelta';
    return JsPartitionDelta(
      set: _optionalDataMap(map, 'set', context) ?? const <String, Object?>{},
      deleted: _optionalStringList(map, 'delete', context) ?? const <String>[],
    );
  }
}

/// 一次求值的环境快照（[RuleContext] 的可发送子集）。
class JsWorkerContext {
  const JsWorkerContext({
    this.baseUrl = '',
    this.sourceKey,
    this.sourceUrl,
    this.sourceVariable,
    this.bookKey,
    this.bookVariable,
    this.sourceName,
    this.sourceLoginUrl,
    this.sourceLoginHeader,
    this.sourceLoginInfo,
    this.jsLib,
    this.sourceHeaders = const <String, String>{},
    this.sourceEnabledCookieJar = false,
    this.book,
    this.chapter,
    this.variables = const <String, Object?>{},
    this.title,
    this.src,
    this.nextChapterUrl,
    this.chapters = const <Map<String, Object?>>[],
    this.rssArticle = false,
    this.fromBookInfo = false,
    this.paraIndex = 0,
    this.paraData,
    this.jsLocalDirectories = const <String>[],
    this.readBookConfig,
    this.themeConfig,
    this.themeMode,
    this.deviceId = '',
  });

  /// 当前页面 URL（相对 URL 解析基准）。
  final String baseUrl;

  /// 所属书源的内部唯一键。
  final String? sourceKey;

  /// 书源持久字段 `bookSourceUrl`（真实书源 URL）。
  final String? sourceUrl;

  /// 书源持久字段 `variable`（书源级变量脚本文本）。
  final String? sourceVariable;

  /// 书级变量分区键（`<内部 sourceKey>|<bookUrl>`）；null 表示无书籍。
  final String? bookKey;

  /// 书级变量初始快照（书籍持久列 `variable` 的 JSON 文本）；null 表示
  /// 书籍未配置。
  final String? bookVariable;

  /// 书源名称（`bookSourceName`），供 `source.getTag()` 读取。
  final String? sourceName;

  /// 书源持久字段 `loginUrl`（登录地址 / 登录脚本文本）。
  ///
  /// 供 `source.loginUrl` 读取：登录脚本与部分规则脚本依赖它判断 / 拼接
  /// 登录流程；必须随快照传到 worker，否则 worker 内该字段恒为 null。
  final String? sourceLoginUrl;

  /// 登录请求头初始快照（`source.getLoginHeader()` 的回退值）。
  final String? sourceLoginHeader;

  /// 登录信息初始快照（`source.getLoginInfo()` 的回退值）。
  final String? sourceLoginInfo;

  /// 书源内联库脚本文本（`jsLib`）；null 表示未配置。
  ///
  /// 必须随快照传到 worker：worker 内的 `JsInterpreterEvaluator` 只在
  /// `RuleContext.jsLib` 非空时把书源内联库注入 JS 全局作用域。
  final String? jsLib;

  /// 书源公开请求头快照（敏感头不进入快照）。
  final Map<String, String> sourceHeaders;

  /// 书源持久字段 `enabledCookieJar`。
  final bool sourceEnabledCookieJar;

  /// 归一化后的 `book` 投影；null 表示未提供。
  final Map<String, Object?>? book;

  /// 归一化后的 `chapter` 投影；null 表示未提供。
  final Map<String, Object?>? chapter;

  /// 规则求值上下文里的临时变量（`RuleContext.variables` 的可发送子集）。
  ///
  /// 搜索 / 发现阶段的 `key`（关键词）与 `page`（页码）从这里传到 worker，
  /// 由 worker 内求值器注入同名 JS 全局；不包含书源持久字段 `variable`。
  final Map<String, Object?> variables;

  /// Legado 全局 `title` 的可发送快照；null 表示未提供。
  final String? title;

  /// Legado 全局 `src` 的可发送快照；null 表示未提供。
  final String? src;

  /// Legado 全局 `nextChapterUrl` 的可发送快照；null 表示未提供。
  final String? nextChapterUrl;

  /// Legado 全局 `chapters` 的只读投影数组（仅公开字段，默认空列表）。
  final List<Map<String, Object?>> chapters;

  /// Legado 全局 `rssArticle` 的布尔快照（默认 false）。
  final bool rssArticle;

  /// Legado 全局 `fromBookInfo` 的布尔快照（默认 false）。
  final bool fromBookInfo;

  /// Legado 全局 `paraIndex` 的序号快照（默认 0）。
  final int paraIndex;

  /// Legado 全局 `paraData` 的文本快照；null 表示未提供。
  final String? paraData;

  /// 本地文件 / 解压桥白名单根目录（主 isolate 注入的原样快照）。
  ///
  /// 默认空：worker 内文件 / 解压桥保持关闭态（成员存在，调用按
  /// `E_CAPABILITY_UNSUPPORTED` 拒绝）。worker 与主 isolate 共享文件系统，
  /// 非空时 worker 内求值器直接以同一组根目录做受限路径沙盒校验。
  final List<String> jsLocalDirectories;

  /// `java.getReadBookConfig(Map)` 的只读投影快照。
  ///
  /// 由调用方脱敏后注入（本层与 worker 均不读设置文件、不访问存储或网络）；
  /// null 表示无投影数据，对应成员返回 null。每次求值按快照重建，脚本写入
  /// 只作用于本次调用副本。
  final Map<String, Object?>? readBookConfig;

  /// `java.getThemeConfig(Map)` 的只读投影快照（注入约束同
  /// [readBookConfig]）。
  final Map<String, Object?>? themeConfig;

  /// `java.getThemeMode()` 的返回值快照；null 表示未提供（桥按默认值返回）。
  final Object? themeMode;

  /// `java.deviceID()` 的返回文本（主 isolate 注入的脱敏快照）。
  ///
  /// 默认空串：未注入时不伪造设备标识。
  final String deviceId;

  /// 编码为可发送的 Map；null 字段省略。
  Map<String, Object?> encode() {
    final map = <String, Object?>{
      'baseUrl': baseUrl,
      'sourceHeaders': <String, Object?>{...sourceHeaders},
      'sourceEnabledCookieJar': sourceEnabledCookieJar,
    };
    final sourceKeyValue = sourceKey;
    if (sourceKeyValue != null) map['sourceKey'] = sourceKeyValue;
    final sourceUrlValue = sourceUrl;
    if (sourceUrlValue != null) map['sourceUrl'] = sourceUrlValue;
    final sourceVariableValue = sourceVariable;
    if (sourceVariableValue != null) {
      map['sourceVariable'] = sourceVariableValue;
    }
    final bookKeyValue = bookKey;
    if (bookKeyValue != null) map['bookKey'] = bookKeyValue;
    final bookVariableValue = bookVariable;
    if (bookVariableValue != null) map['bookVariable'] = bookVariableValue;
    final sourceNameValue = sourceName;
    if (sourceNameValue != null) map['sourceName'] = sourceNameValue;
    final sourceLoginUrlValue = sourceLoginUrl;
    if (sourceLoginUrlValue != null) {
      map['sourceLoginUrl'] = sourceLoginUrlValue;
    }
    final sourceLoginHeaderValue = sourceLoginHeader;
    if (sourceLoginHeaderValue != null) {
      map['sourceLoginHeader'] = sourceLoginHeaderValue;
    }
    final sourceLoginInfoValue = sourceLoginInfo;
    if (sourceLoginInfoValue != null) {
      map['sourceLoginInfo'] = sourceLoginInfoValue;
    }
    final jsLibValue = jsLib;
    if (jsLibValue != null) map['jsLib'] = jsLibValue;
    final bookValue = book;
    if (bookValue != null) map['book'] = normalizeJsWorkerData(bookValue);
    final chapterValue = chapter;
    if (chapterValue != null) {
      map['chapter'] = normalizeJsWorkerData(chapterValue);
    }
    final variablesValue = variables;
    if (variablesValue.isNotEmpty) {
      map['variables'] = normalizeJsWorkerData(variablesValue);
    }
    final titleValue = title;
    if (titleValue != null) map['title'] = titleValue;
    final srcValue = src;
    if (srcValue != null) map['src'] = srcValue;
    final nextChapterUrlValue = nextChapterUrl;
    if (nextChapterUrlValue != null) {
      map['nextChapterUrl'] = nextChapterUrlValue;
    }
    final chaptersValue = chapters;
    if (chaptersValue.isNotEmpty) {
      map['chapters'] = normalizeJsWorkerData(chaptersValue);
    }
    if (rssArticle) map['rssArticle'] = true;
    if (fromBookInfo) map['fromBookInfo'] = true;
    if (paraIndex != 0) map['paraIndex'] = paraIndex;
    final paraDataValue = paraData;
    if (paraDataValue != null) map['paraData'] = paraDataValue;
    final localDirectories = jsLocalDirectories;
    if (localDirectories.isNotEmpty) {
      map['jsLocalDirectories'] = <Object?>[...localDirectories];
    }
    final readConfigValue = readBookConfig;
    if (readConfigValue != null) {
      map['readBookConfig'] = normalizeJsWorkerData(readConfigValue);
    }
    final themeConfigValue = themeConfig;
    if (themeConfigValue != null) {
      map['themeConfig'] = normalizeJsWorkerData(themeConfigValue);
    }
    final themeModeValue = themeMode;
    if (themeModeValue != null) {
      map['themeMode'] = normalizeJsWorkerData(themeModeValue);
    }
    if (deviceId.isNotEmpty) map['deviceId'] = deviceId;
    return map;
  }

  /// 解码；缺失可选字段按空值处理。
  factory JsWorkerContext.fromMap(Map<String, Object?> map) {
    const context = 'JsWorkerContext';
    return JsWorkerContext(
      baseUrl: _optionalString(map, 'baseUrl', context) ?? '',
      sourceKey: _optionalString(map, 'sourceKey', context),
      sourceUrl: _optionalString(map, 'sourceUrl', context),
      sourceVariable: _optionalString(map, 'sourceVariable', context),
      bookKey: _optionalString(map, 'bookKey', context),
      bookVariable: _optionalString(map, 'bookVariable', context),
      sourceName: _optionalString(map, 'sourceName', context),
      sourceLoginUrl: _optionalString(map, 'sourceLoginUrl', context),
      sourceLoginHeader: _optionalString(map, 'sourceLoginHeader', context),
      sourceLoginInfo: _optionalString(map, 'sourceLoginInfo', context),
      jsLib: _optionalString(map, 'jsLib', context),
      sourceHeaders:
          _optionalStringMap(map, 'sourceHeaders', context) ??
          const <String, String>{},
      sourceEnabledCookieJar:
          _optionalBool(map, 'sourceEnabledCookieJar', context) ?? false,
      book: _optionalDataMap(map, 'book', context),
      chapter: _optionalDataMap(map, 'chapter', context),
      variables:
          _optionalDataMap(map, 'variables', context) ??
          const <String, Object?>{},
      title: _optionalString(map, 'title', context),
      src: _optionalString(map, 'src', context),
      nextChapterUrl: _optionalString(map, 'nextChapterUrl', context),
      chapters:
          _optionalDataList(map, 'chapters', context) ??
          const <Map<String, Object?>>[],
      rssArticle: _optionalBool(map, 'rssArticle', context) ?? false,
      fromBookInfo: _optionalBool(map, 'fromBookInfo', context) ?? false,
      paraIndex: _optionalInt(map, 'paraIndex', context) ?? 0,
      paraData: _optionalString(map, 'paraData', context),
      jsLocalDirectories:
          _optionalStringList(map, 'jsLocalDirectories', context) ??
          const <String>[],
      readBookConfig: _optionalDataMap(map, 'readBookConfig', context),
      themeConfig: _optionalDataMap(map, 'themeConfig', context),
      themeMode: _optionalData(map, 'themeMode', context),
      deviceId: _optionalString(map, 'deviceId', context) ?? '',
    );
  }
}

// ------------------------------------------------------------ 求值请求协议

/// worker 求值请求。
class JsEvalRequest {
  const JsEvalRequest({
    required this.evalId,
    required this.script,
    this.asTemplate = false,
    this.contentText,
    this.contentData,
    this.context = const JsWorkerContext(),
    this.budgetMs = defaultBudgetMs,
    this.options = const JsWorkerOptions(),
    this.snapshots = const JsWorkerSnapshots(),
    this.capabilities = const JsHostCapabilities(),
  });

  /// 未显式提供 [budgetMs] 时的默认预算（毫秒）。
  static const int defaultBudgetMs = 30000;

  /// 调用方分配的单次求值标识（与宿主侧请求一一对应）。
  final String evalId;

  /// 待执行脚本（`@js:` / `<js>` 正文或模板插值表达式）。
  final String script;

  /// 是否按 `{{表达式}}` 模板模式求值。
  final bool asTemplate;

  /// 规则内容文本（原始 `content` 为字符串时使用）。
  final String? contentText;

  /// 归一化后的规则内容（原始 `content` 不是字符串时使用）。
  final Object? contentData;

  /// 环境快照。
  final JsWorkerContext context;

  /// 执行预算（毫秒）。
  final int budgetMs;

  /// 求值器选项。
  final JsWorkerOptions options;

  /// 宿主桥分区快照初值。
  final JsWorkerSnapshots snapshots;

  /// 宿主注入能力开关。
  final JsHostCapabilities capabilities;

  /// 规则内容：字符串走 [contentText]，其它类型走 [contentData]。
  Object? get content => contentText ?? contentData;

  /// 编码为可发送的 Map。
  Map<String, Object?> encode() {
    final map = <String, Object?>{
      'protocolVersion': jsWorkerProtocolVersion,
      'evalId': evalId,
      'script': script,
      'asTemplate': asTemplate,
      'context': context.encode(),
      'budgetMs': budgetMs,
      'options': options.encode(),
      'snapshots': snapshots.encode(),
      'capabilities': capabilities.encode(),
    };
    final text = contentText;
    if (text != null) map['contentText'] = text;
    final data = contentData;
    if (data != null) map['contentData'] = normalizeJsWorkerData(data);
    return map;
  }

  /// 解码；字段缺失或类型非法时抛 [JsWorkerProtocolException]。
  factory JsEvalRequest.fromMap(Map<String, Object?> map) {
    const context = 'JsEvalRequest';
    _checkProtocolVersion(map, context);
    final evalId = _requiredString(map, 'evalId', context);
    if (evalId.trim().isEmpty) _fail(context, 'evalId', '非空白 String');
    final budgetMs = _optionalInt(map, 'budgetMs', context) ?? defaultBudgetMs;
    if (budgetMs < 0) _fail(context, 'budgetMs', '非负 int');
    final contentDataRaw = map['contentData'];
    return JsEvalRequest(
      evalId: evalId,
      script: _requiredString(map, 'script', context),
      asTemplate: _optionalBool(map, 'asTemplate', context) ?? false,
      contentText: _optionalString(map, 'contentText', context),
      contentData: contentDataRaw == null
          ? null
          : normalizeJsWorkerData(contentDataRaw),
      context: JsWorkerContext.fromMap(
        _optionalObjectMap(map, 'context', context) ??
            const <String, Object?>{},
      ),
      budgetMs: budgetMs,
      options: JsWorkerOptions.fromMap(
        _optionalObjectMap(map, 'options', context) ??
            const <String, Object?>{},
      ),
      snapshots: JsWorkerSnapshots.fromMap(
        _optionalObjectMap(map, 'snapshots', context) ??
            const <String, Object?>{},
      ),
      capabilities: JsHostCapabilities.fromMap(
        _optionalObjectMap(map, 'capabilities', context) ??
            const <String, Object?>{},
      ),
    );
  }
}

// ------------------------------------------------------------ 求值结果协议

/// worker 内产生的宿主写操作种类（M1 只定义协议，不执行回放）。
enum JsWriteOperationKind {
  /// `java.put(key, value)` 写入规则临时变量。
  ruleVariablePut('ruleVariable.put'),

  /// `cache.putMemory(key, value)` 写入内存缓存。
  hostCachePut('hostCache.put'),

  /// `cache.deleteMemory(key)` 删除内存缓存条目。
  hostCacheDelete('hostCache.delete'),

  /// `source.setVariable(value)` 写回书源变量。
  sourceVariableWrite('sourceVariable.write'),

  /// `cookie.setCookie(url, value)` 写入 Cookie。
  cookieSet('cookie.set'),

  /// `cookie.removeCookie(url)` 清理 Cookie。
  cookieRemove('cookie.remove');

  const JsWriteOperationKind(this.wireName);

  /// 传输用的稳定名字。
  final String wireName;

  /// 解析传输名字；未知或类型不符时返回 null。
  static JsWriteOperationKind? fromWireName(Object? raw) {
    if (raw is! String) return null;
    for (final kind in values) {
      if (kind.wireName == raw) return kind;
    }
    return null;
  }
}

/// 一条宿主写操作：`kind` 决定 `payload` 的字段。
///
/// `payload` 只携带写操作自身的参数（如键、值、目标 URL），均为可发送数据；
/// 调用方校验后再回放到宿主存储，不得因回放失败而回滚 worker 结果。
class JsWriteOperation {
  const JsWriteOperation({
    required this.kind,
    this.payload = const <String, Object?>{},
  });

  final JsWriteOperationKind kind;

  /// 写操作参数（可发送数据）。
  final Map<String, Object?> payload;

  /// 编码为可发送的 Map。
  Map<String, Object?> encode() => <String, Object?>{
    'kind': kind.wireName,
    'payload': normalizeJsWorkerData(payload),
  };

  /// 解码；`kind` 未知或 `payload` 类型非法时抛
  /// [JsWorkerProtocolException]。
  factory JsWriteOperation.fromMap(Map<String, Object?> map) {
    const context = 'JsWriteOperation';
    final kind = JsWriteOperationKind.fromWireName(map['kind']);
    if (kind == null) _fail(context, 'kind', '已知操作种类');
    final rawPayload = map['payload'];
    var payload = const <String, Object?>{};
    if (rawPayload != null) {
      if (rawPayload is! Map) _fail(context, 'payload', 'Map<String, Object?>');
      final normalized = normalizeJsWorkerData(rawPayload);
      if (normalized is! Map) {
        _fail(context, 'payload', 'Map<String, Object?>');
      }
      payload = Map<String, Object?>.unmodifiable(
        _toObjectMap(normalized, context, 'payload'),
      );
    }
    return JsWriteOperation(kind: kind, payload: payload);
  }
}

/// 一条 JS 侧 toast 消息（`java.toast` / `java.longToast`）。
class JsToastMessage {
  const JsToastMessage({required this.message, this.long = false});

  /// 消息文本。
  final String message;

  /// 是否长提示（`java.longToast` 为 true，`java.toast` 为 false）。
  final bool long;

  /// 编码为可发送的 Map。
  Map<String, Object?> encode() => <String, Object?>{
    'message': message,
    'long': long,
  };

  /// 解码；`message` 缺失或类型非法时抛 [JsWorkerProtocolException]。
  factory JsToastMessage.fromMap(Map<String, Object?> map) {
    const context = 'JsToastMessage';
    return JsToastMessage(
      message: _requiredString(map, 'message', context),
      long: _optionalBool(map, 'long', context) ?? false,
    );
  }
}

/// worker 求值结果。
class JsEvalResult {
  const JsEvalResult({
    this.values = const <String>[],
    this.logs = const <String>[],
    this.diagnostics = const <JsDiagnostic>[],
    this.writes = const <JsWriteOperation>[],
    this.toasts = const <JsToastMessage>[],
  });

  /// 字符串结果列表。
  final List<String> values;

  /// `java.log` 等日志。
  final List<String> logs;

  /// 结构化诊断。
  final List<JsDiagnostic> diagnostics;

  /// 宿主写操作（按产生顺序；由调用方校验后回放）。
  final List<JsWriteOperation> writes;

  /// toast 消息（按产生顺序）。
  final List<JsToastMessage> toasts;

  /// 编码为可发送的 Map（`diagnostics` 编码为 `List<Map>`）。
  Map<String, Object?> encode() => <String, Object?>{
    'protocolVersion': jsWorkerProtocolVersion,
    'values': List<Object?>.of(values),
    'logs': List<Object?>.of(logs),
    'diagnostics': <Object?>[
      for (final diagnostic in diagnostics) encodeJsDiagnostic(diagnostic),
    ],
    'writes': <Object?>[for (final write in writes) write.encode()],
    'toasts': <Object?>[for (final toast in toasts) toast.encode()],
  };

  /// 解码；字段缺失或类型非法时抛 [JsWorkerProtocolException]。
  factory JsEvalResult.fromMap(Map<String, Object?> map) {
    const context = 'JsEvalResult';
    _checkProtocolVersion(map, context);
    return JsEvalResult(
      values: _optionalStringList(map, 'values', context) ?? const <String>[],
      logs: _optionalStringList(map, 'logs', context) ?? const <String>[],
      diagnostics: _decodeDiagnostics(map['diagnostics'], context),
      writes: _decodeWrites(map['writes'], context),
      toasts: _decodeToasts(map['toasts'], context),
    );
  }
}

// ---------------------------------------------------------------- 私有辅助

void _checkProtocolVersion(Map<String, Object?> map, String context) {
  final raw = map['protocolVersion'];
  if (raw == null) return;
  if (raw is! int) _fail(context, 'protocolVersion', 'int');
  if (raw != jsWorkerProtocolVersion) {
    throw JsWorkerProtocolException(
      '$context 协议版本不受支持（当前仅支持 $jsWorkerProtocolVersion）',
    );
  }
}

Never _fail(String context, String field, String expected) {
  throw JsWorkerProtocolException('$context 字段 $field 缺失或类型非法（期望 $expected）');
}

String _requiredString(Map<String, Object?> map, String field, String context) {
  final value = map[field];
  if (value is String) return value;
  _fail(context, field, 'String');
}

String? _optionalString(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final value = map[field];
  if (value == null) return null;
  if (value is String) return value;
  _fail(context, field, 'String?');
}

int _requiredInt(Map<String, Object?> map, String field, String context) {
  final value = map[field];
  if (value is int) return value;
  _fail(context, field, 'int');
}

int? _optionalInt(Map<String, Object?> map, String field, String context) {
  final value = map[field];
  if (value == null) return null;
  if (value is int) return value;
  _fail(context, field, 'int?');
}

bool? _optionalBool(Map<String, Object?> map, String field, String context) {
  final value = map[field];
  if (value == null) return null;
  if (value is bool) return value;
  _fail(context, field, 'bool?');
}

Map<String, String>? _optionalStringMap(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final raw = map[field];
  if (raw == null) return null;
  if (raw is! Map) _fail(context, field, 'Map<String, String>');
  final result = <String, String>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final item = entry.value;
    if (key is! String) _fail(context, field, 'Map<String, String>');
    if (item is! String) _fail(context, field, 'Map<String, String>');
    result[key] = item;
  }
  return result;
}

List<String>? _optionalStringList(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final raw = map[field];
  if (raw == null) return null;
  if (raw is! List) _fail(context, field, 'List<String>');
  final result = <String>[];
  for (final item in raw) {
    if (item is! String) _fail(context, field, 'List<String>');
    result.add(item);
  }
  return result;
}

List<int>? _optionalIntList(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final raw = map[field];
  if (raw == null) return null;
  if (raw is! List) _fail(context, field, 'List<int>');
  final result = <int>[];
  for (final item in raw) {
    if (item is! int) _fail(context, field, 'List<int>');
    result.add(item);
  }
  return result;
}

bool _isHostCacheValue(Object? value) {
  if (value is String || value is bool) return true;
  return value is num && value.isFinite;
}

Map<String, Object>? _optionalHostCache(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final raw = map[field];
  if (raw == null) return null;
  if (raw is! Map) _fail(context, field, 'Map<String, Object>');
  final result = <String, Object>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final item = entry.value;
    if (key is! String) _fail(context, field, 'Map<String, Object>');
    if (!_isHostCacheValue(item)) {
      _fail(context, field, 'Map<String, Object>（值为 String/bool/有限 num）');
    }
    result[key] = item as Object;
  }
  return result;
}

List<StoredCookie>? _optionalCookies(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final raw = map[field];
  if (raw == null) return null;
  if (raw is! List) _fail(context, field, 'List<Map>');
  final result = <StoredCookie>[];
  for (final item in raw) {
    if (item is! Map) _fail(context, field, 'List<Map>');
    result.add(decodeStoredCookie(_toObjectMap(item, context, field)));
  }
  return result;
}

Map<String, Object?>? _optionalObjectMap(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final raw = map[field];
  if (raw == null) return null;
  if (raw is! Map) _fail(context, field, 'Map<String, Object?>');
  return _toObjectMap(raw, context, field);
}

/// 读取归一化后的任意可发送数据字段（如 `themeMode`）。
Object? _optionalData(Map<String, Object?> map, String field, String context) {
  final raw = map[field];
  if (raw == null) return null;
  return normalizeJsWorkerData(raw);
}

/// 读取归一化后的 Map 数据字段（如 `book` / `chapter`）。
Map<String, Object?>? _optionalDataMap(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final raw = map[field];
  if (raw == null) return null;
  if (raw is! Map) _fail(context, field, 'Map<String, Object?>');
  final normalized = normalizeJsWorkerData(raw);
  if (normalized is! Map) _fail(context, field, 'Map<String, Object?>');
  return _toObjectMap(normalized, context, field);
}

/// 读取归一化后的 List<Map> 数据字段（如 `chapters`）。
List<Map<String, Object?>>? _optionalDataList(
  Map<String, Object?> map,
  String field,
  String context,
) {
  final raw = map[field];
  if (raw == null) return null;
  if (raw is! List) _fail(context, field, 'List<Map<String, Object?>>');
  final normalized = normalizeJsWorkerData(raw);
  if (normalized is! List) {
    _fail(context, field, 'List<Map<String, Object?>>');
  }
  final result = <Map<String, Object?>>[];
  for (final item in normalized) {
    if (item is! Map) _fail(context, field, 'List<Map<String, Object?>>');
    result.add(_toObjectMap(item, context, field));
  }
  return result;
}

Map<String, Object?> _toObjectMap(Map raw, String context, String field) {
  final result = <String, Object?>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    if (key is! String) _fail(context, field, 'Map<String, Object?>');
    result[key] = entry.value;
  }
  return result;
}

List<JsDiagnostic> _decodeDiagnostics(Object? raw, String context) {
  if (raw == null) return const <JsDiagnostic>[];
  if (raw is! List) _fail(context, 'diagnostics', 'List<Map>');
  final result = <JsDiagnostic>[];
  for (final item in raw) {
    if (item is! Map) _fail(context, 'diagnostics', 'List<Map>');
    result.add(decodeJsDiagnostic(_toObjectMap(item, context, 'diagnostics')));
  }
  return result;
}

List<JsWriteOperation> _decodeWrites(Object? raw, String context) {
  if (raw == null) return const <JsWriteOperation>[];
  if (raw is! List) _fail(context, 'writes', 'List<Map>');
  final result = <JsWriteOperation>[];
  for (final item in raw) {
    if (item is! Map) _fail(context, 'writes', 'List<Map>');
    result.add(JsWriteOperation.fromMap(_toObjectMap(item, context, 'writes')));
  }
  return result;
}

List<JsToastMessage> _decodeToasts(Object? raw, String context) {
  if (raw == null) return const <JsToastMessage>[];
  if (raw is! List) _fail(context, 'toasts', 'List<Map>');
  final result = <JsToastMessage>[];
  for (final item in raw) {
    if (item is! Map) _fail(context, 'toasts', 'List<Map>');
    result.add(JsToastMessage.fromMap(_toObjectMap(item, context, 'toasts')));
  }
  return result;
}
