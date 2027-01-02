/// 浏览器工具核心服务（Phase 0）。
///
/// 职责：
/// - 页面导航/快照/JS 执行的安全边界（URL 校验、超时、取消、用户接管暂停）；
/// - 浏览器 → DSH 的待处理请求队列（上限 20 条，满时丢最旧）；
/// - Cookie 双向同步接口（由 UI/平台层实现 [BrowserCookieSyncAdapter]）。
///
/// 本文件不依赖任何 WebView 插件：具体页面由 UI 层实现 [BrowserPageController]
/// 后通过 [BrowserService.attachController] 接入。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show InternetAddress;

import 'package:flutter/foundation.dart' show ChangeNotifier;

import 'browser_bridge.dart';
import 'browser_models.dart';
import '../mcp/page_probe_service.dart' show PageProbeAddressPolicy;

export 'browser_models.dart';

/// 浏览器核心错误码。
enum BrowserErrorCode {
  invalidUrl,
  invalidArgument,
  controllerUnavailable,
  aiPaused,
  cancelled,
  timeout,
  requestNotFound,
  requestAlreadyClaimed,
  closed,
  controllerFailure,
}

/// 浏览器服务基础异常。
class BrowserException implements Exception {
  const BrowserException(this.code, this.message, {this.cause});

  final BrowserErrorCode code;
  final String message;
  final Object? cause;

  @override
  String toString() =>
      'BrowserException(${code.name}): $message${cause == null ? '' : ' (cause: $cause)'}';
}

/// 页面导航、快照或 JS 执行超时。
final class BrowserTimeoutException extends BrowserException {
  BrowserTimeoutException({required this.operation, required this.timeout})
    : super(
        BrowserErrorCode.timeout,
        '浏览器操作 "$operation" 超时（${timeout.inMilliseconds} ms）',
      );

  final String operation;
  final Duration timeout;
}

/// 操作被取消（调用方取消令牌、用户接管、释放服务或取消在途操作）。
final class BrowserCancelledException extends BrowserException {
  BrowserCancelledException(this.operation)
    : super(BrowserErrorCode.cancelled, '浏览器操作 "$operation" 已取消');

  final String operation;
}

/// 门禁 URL 校验失败（非 http/https、回环/私网/链路本地/保留地址等）。
final class BrowserInvalidUrlException extends BrowserException {
  BrowserInvalidUrlException(this.url, String reason)
    : super(BrowserErrorCode.invalidUrl, '地址不允许打开: $reason');

  /// 原始入参（用于诊断；message 中不回显，避免泄漏令牌型查询串）。
  final String url;
}

/// 待处理请求不存在（id 未知或已被丢弃）。
final class BrowserRequestNotFoundException extends BrowserException {
  BrowserRequestNotFoundException(this.id)
    : super(BrowserErrorCode.requestNotFound, '待处理请求不存在或已被丢弃: $id');

  final String id;
}

/// 待处理请求已被认领。
final class BrowserRequestAlreadyClaimedException extends BrowserException {
  BrowserRequestAlreadyClaimedException(this.id)
    : super(BrowserErrorCode.requestAlreadyClaimed, '待处理请求已被认领: $id');

  final String id;
}

/// 浏览器操作取消令牌（与 MCP 的取消令牌解耦，便于服务层独立复用）。
class BrowserCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  /// 取消并通知全部监听者（幂等）。
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List<void Function()>.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  /// 注册取消监听；已取消时立即回调。
  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// Cookie 双向同步适配器。
///
/// 由 UI/平台层用 InAppWebView 的 CookieManager 与 App 的 CookieStore 实现；
/// 本服务不依赖具体实现。导航时的同步失败会被忽略且不记录细节（避免 Cookie 泄漏），
/// 显式调用 [BrowserService.syncCookies] 时异常原样上抛。
abstract class BrowserCookieSyncAdapter {
  /// App CookieStore → WebView（导航前调用）。
  Future<void> syncAppCookiesToWebView(String url);

  /// WebView → App CookieStore（页面加载后调用）。
  Future<void> syncWebViewCookiesToApp(String url);
}

/// 页面控制器抽象：由 UI 层用 InAppWebView 等实现。
abstract class BrowserPageController {
  /// 导航到已校验的 [url]；实现应在主文档加载完成后完成。
  Future<void> loadUrl(String url);

  /// 在页面内执行 JS，返回平台原始结果（字符串/数字/布尔/Map/List/null）。
  Future<Object?> evaluateJavascript(String js);

  /// 尽力停止当前加载（可选覆盖；默认无操作）。
  Future<void> stopLoading() => Future<void>.value();

  /// 采集页面快照。
  ///
  /// 默认实现执行 [SNAPSHOT_JS] 并解析返回值；实现方须确保返回的文本不含 Cookie，
  /// 也不包含表单控件值。
  Future<BrowserSnapshot> snapshot({
    int maxChars = BrowserLimits.defaultMaxChars,
  }) async {
    final raw = await evaluateJavascript(SNAPSHOT_JS);
    try {
      return parseBrowserSnapshot(raw, maxChars: maxChars);
    } on FormatException catch (error) {
      throw BrowserException(
        BrowserErrorCode.controllerFailure,
        '页面快照解析失败: ${error.message}',
      );
    }
  }
}

/// 校验浏览器可导航 URL：仅 http/https，拒绝空主机、回环/私网/链路本地/保留地址。
///
/// 通过时返回解析后的 [Uri]；否则抛 [BrowserInvalidUrlException]。
///
/// 说明：这里只校验入参；页面发生重定向后的目标地址应由 UI 控制器在导航策略
/// （如 shouldOverrideUrlLoading）里再次调用本函数校验。
Uri validateBrowserUrl(String raw) {
  final input = raw.trim();
  if (input.isEmpty) {
    throw BrowserInvalidUrlException(raw, '地址不能为空');
  }
  if (input.contains('\\') || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(input)) {
    throw BrowserInvalidUrlException(raw, '地址包含非法空白、控制字符或反斜杠');
  }
  final uri = Uri.tryParse(input);
  if (uri == null || !uri.hasScheme) {
    throw BrowserInvalidUrlException(raw, '不是合法的绝对 URL');
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    throw BrowserInvalidUrlException(raw, '仅支持 http/https，收到的协议为 "$scheme"');
  }
  if (!uri.hasAuthority || uri.host.isEmpty) {
    throw BrowserInvalidUrlException(raw, '缺少主机名');
  }
  if (_isBlockedBrowserHost(uri.host)) {
    throw BrowserInvalidUrlException(raw, '禁止访问回环、私网、链路本地或保留地址');
  }
  return uri;
}

/// 浏览器域名解析函数（返回主机的全部地址；测试可注入，不联网）。
typedef BrowserHostResolver = Future<List<InternetAddress>> Function(String host);

/// 异步校验浏览器可导航 URL：在 [validateBrowserUrl] 的静态校验之上，对主机做 DNS
/// 解析，并对解析出的**每一个** IP 复用 [PageProbeAddressPolicy] 校验（防 DNS 解析
/// 到内网/回环/链路本地/保留地址绕过静态主机名判断）。
///
/// 静态校验已拒绝 IP 字面量与内网主机名；这里再解析域名。解析失败、超时、结果为空
/// 或任一地址被策略拒绝，一律抛 [BrowserInvalidUrlException]（fail-closed）。
///
/// [resolver] 缺省为 [InternetAddress.lookup]；[timeout] 为 DNS 解析预算。
Future<Uri> validateBrowserUrlResolved(
  String raw, {
  BrowserHostResolver? resolver,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final uri = validateBrowserUrl(raw);
  final host = uri.host;
  final lookup = resolver ?? InternetAddress.lookup;
  final literal = InternetAddress.tryParse(host);
  if (literal != null) {
    if (PageProbeAddressPolicy.isBlocked(literal)) {
      throw BrowserInvalidUrlException(raw, '禁止访问回环、私网、链路本地或保留地址');
    }
    return uri;
  }
  final List<InternetAddress> addresses;
  try {
    addresses = await lookup(host).timeout(timeout);
  } on TimeoutException {
    throw BrowserInvalidUrlException(raw, '域名解析超时，无法确认目标地址');
  } catch (_) {
    throw BrowserInvalidUrlException(raw, '域名解析失败，无法确认目标地址');
  }
  if (addresses.isEmpty) {
    throw BrowserInvalidUrlException(raw, '域名解析结果为空，无法确认目标地址');
  }
  for (final address in addresses) {
    if (PageProbeAddressPolicy.isBlocked(address)) {
      throw BrowserInvalidUrlException(raw, '域名解析到回环、私网、链路本地或保留地址');
    }
  }
  return uri;
}

/// `browser_eval_js` 的轻量拒绝表：页面 JS 仅允许只读取证，禁止读取 Cookie / Web
/// Storage 或发起网络请求（否则可读出凭据后经 `fetch_page` POST 外传）。
///
/// 这是服务层的纵深防御；SOP 红线文案由 Agent 侧负责。命中任意一条即以
/// [BrowserErrorCode.invalidArgument] 拒绝，且不回显脚本文本。
final List<RegExp> browserEvalJsDeniedPatterns = <RegExp>[
  RegExp(r'document\s*\.\s*cookie\b', caseSensitive: false),
  RegExp(r'''document\s*\[\s*['"]cookie['"]\s*\]''', caseSensitive: false),
  RegExp(r'\b(localstorage|sessionstorage|indexeddb)\b', caseSensitive: false),
  RegExp(r'(^|[^a-z0-9_$])fetch\s*\(', caseSensitive: false),
  RegExp(r'\bxmlhttprequest\b', caseSensitive: false),
  RegExp(r'\bwebsocket\b', caseSensitive: false),
  RegExp(r'\beventsource\b', caseSensitive: false),
  RegExp(r'\bsendbeacon\b', caseSensitive: false),
  RegExp(r'\bwindow\s*\.\s*open\b', caseSensitive: false),
  RegExp(r'\blocation\s*=(?!=)', caseSensitive: false),
  RegExp(r'\blocation\s*\.\s*(href|assign|replace)\b', caseSensitive: false),
  RegExp(r'\bdocument\s*\.\s*domain\b', caseSensitive: false),
];

/// 返回 JS 命中的拒绝表条目（未命中返回 null）。
String? findDeniedBrowserEvalJsPattern(String js) {
  for (final pattern in browserEvalJsDeniedPatterns) {
    if (pattern.hasMatch(js)) return pattern.pattern;
  }
  return null;
}

bool _isBlockedBrowserHost(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty) return true;
  if (host.contains(':')) {
    return _isBlockedIpv6(host);
  }
  if (host == 'localhost' || host.endsWith('.localhost')) return true;
  if (host == 'local' || host.endsWith('.local')) return true;
  if (host.split('.').any((label) => label.isEmpty)) return true;
  if (_looksLikeNumericIpv4(host)) {
    final octets = _parseStrictIpv4(host);
    // 数字主机名若不符合严格四段十进制（八进制/十六进制/短写/超长），
    // 浏览器与 Dart 的解析结果可能分歧，一律拒绝。
    if (octets == null) return true;
    return _isBlockedIpv4(octets);
  }
  // 单标签主机名会走局域网 DNS 搜索域，无法静态判定归属，一律拒绝。
  if (!host.contains('.')) return true;
  return false;
}

bool _looksLikeNumericIpv4(String host) {
  final labels = host.split('.');
  for (final label in labels) {
    if (label.isEmpty) return false;
    if (_isDecimalText(label)) continue;
    if (label.startsWith('0x') &&
        label.length > 2 &&
        _isHexText(label.substring(2))) {
      continue;
    }
    return false;
  }
  return true;
}

bool _isDecimalText(String value) {
  if (value.isEmpty) return false;
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code < 0x30 || code > 0x39) return false;
  }
  return true;
}

bool _isHexText(String value) {
  if (value.isEmpty) return false;
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    final isDigit = code >= 0x30 && code <= 0x39;
    final isLower = code >= 0x61 && code <= 0x66;
    final isUpper = code >= 0x41 && code <= 0x46;
    if (!isDigit && !isLower && !isUpper) return false;
  }
  return true;
}

List<int>? _parseStrictIpv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return null;
  final octets = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3 || !_isDecimalText(part)) return null;
    // 前导零（如 0177）在浏览器中可能是八进制，拒绝。
    if (part.length > 1 && part.startsWith('0')) return null;
    final value = int.tryParse(part);
    if (value == null || value > 255) return null;
    octets.add(value);
  }
  return octets;
}

bool _isBlockedIpv4(List<int> octets) {
  final a = octets[0];
  final b = octets[1];
  final c = octets[2];
  if (a == 0) return true; // 0.0.0.0/8 本网络/未指定
  if (a == 10) return true; // RFC1918
  if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 CGNAT
  if (a == 127) return true; // 回环
  if (a == 169 && b == 254) return true; // 链路本地
  if (a == 172 && b >= 16 && b <= 31) return true; // RFC1918
  if (a == 192 && b == 0 && (c == 0 || c == 2)) return true; // 协议分配/TEST-NET-1
  if (a == 192 && b == 88 && c == 99) return true; // 6to4 中继（已弃用）
  if (a == 192 && b == 168) return true; // RFC1918
  if (a == 198 && (b == 18 || b == 19)) return true; // 198.18.0.0/15 基准测试
  if (a == 198 && b == 51 && c == 100) return true; // TEST-NET-2
  if (a == 203 && b == 0 && c == 113) return true; // TEST-NET-3
  if (a >= 224) return true; // 组播 224/4 与保留 240/4
  return false;
}

bool _isBlockedIpv6(String rawHost) {
  var host = rawHost;
  final zoneIndex = host.indexOf('%');
  if (zoneIndex >= 0) {
    host = host.substring(0, zoneIndex);
  }
  final groups = _parseIpv6Groups(host);
  if (groups == null) return true; // 无法解析的 IPv6 字面量一律拒绝
  final first = groups[0];

  var leadingZero = true;
  for (var i = 0; i < 7; i++) {
    if (groups[i] != 0) {
      leadingZero = false;
      break;
    }
  }
  if (leadingZero && (groups[7] == 0 || groups[7] == 1)) {
    return true; // :: 未指定 / ::1 回环
  }

  // IPv4-mapped（::ffff:a.b.c.d）与 IPv4-compatible（::a.b.c.d）。
  if (groups[0] == 0 &&
      groups[1] == 0 &&
      groups[2] == 0 &&
      groups[3] == 0 &&
      groups[4] == 0 &&
      (groups[5] == 0 || groups[5] == 0xffff)) {
    return _isBlockedIpv4(_embeddedIpv4(groups[6], groups[7]));
  }
  // IPv4-translated（::ffff:0:a.b.c.d，RFC 2765 SIIT）内嵌 IPv4。
  if (groups[0] == 0 &&
      groups[1] == 0 &&
      groups[2] == 0 &&
      groups[3] == 0 &&
      groups[4] == 0xffff &&
      groups[5] == 0) {
    return _isBlockedIpv4(_embeddedIpv4(groups[6], groups[7]));
  }
  // NAT64 64:ff9b::/96 内嵌 IPv4。
  if (first == 0x0064 &&
      groups[1] == 0xff9b &&
      groups[2] == 0 &&
      groups[3] == 0 &&
      groups[4] == 0 &&
      groups[5] == 0) {
    return _isBlockedIpv4(_embeddedIpv4(groups[6], groups[7]));
  }
  // 6to4 2002::/16 内嵌 IPv4。
  if (first == 0x2002) {
    if (_isBlockedIpv4(_embeddedIpv4(groups[1], groups[2]))) return true;
  }
  if (first == 0x2001 && groups[1] == 0) return true; // Teredo 2001:0::/32
  if ((first & 0xff00) == 0xff00) return true; // 组播 ff00::/8
  if ((first & 0xfe00) == 0xfc00) return true; // 唯一本地 fc00::/7
  if ((first & 0xffc0) == 0xfe80) return true; // 链路本地 fe80::/10
  if ((first & 0xffc0) == 0xfec0) return true; // 站点本地（已弃用）fec0::/10
  if (first == 0x2001 && groups[1] == 0x0db8) return true; // 文档 2001:db8::/32
  return false;
}

List<int> _embeddedIpv4(int high, int low) => <int>[
  (high >> 8) & 0xff,
  high & 0xff,
  (low >> 8) & 0xff,
  low & 0xff,
];

List<int>? _parseIpv6Groups(String raw) {
  var input = raw;
  final lastColon = input.lastIndexOf(':');
  if (lastColon < 0) return null;
  final tail = input.substring(lastColon + 1);
  if (tail.contains('.')) {
    final octets = _parseStrictIpv4(tail);
    if (octets == null) return null;
    final high = (octets[0] << 8) | octets[1];
    final low = (octets[2] << 8) | octets[3];
    input =
        '${input.substring(0, lastColon + 1)}'
        '${high.toRadixString(16)}:${low.toRadixString(16)}';
  }

  List<int>? parseSide(String text) {
    if (text.isEmpty) return <int>[];
    final result = <int>[];
    for (final segment in text.split(':')) {
      if (segment.isEmpty || segment.length > 4) return null;
      final value = int.tryParse(segment, radix: 16);
      if (value == null) return null;
      result.add(value);
    }
    return result;
  }

  final parts = input.split('::');
  if (parts.length > 2) return null;
  if (parts.length == 1) {
    final groups = parseSide(parts[0]);
    if (groups == null || groups.length != 8) return null;
    return groups;
  }
  final head = parseSide(parts[0]);
  final tailGroups = parseSide(parts[1]);
  if (head == null || tailGroups == null) return null;
  final missing = 8 - head.length - tailGroups.length;
  if (missing < 1) return null;
  return <int>[...head, ...List<int>.filled(missing, 0), ...tailGroups];
}

class _InFlightOperation {
  _InFlightOperation(this.name);

  final String name;
  final BrowserCancelToken token = BrowserCancelToken();
}

/// 浏览器工具长生命周期服务（ChangeNotifier）。
class BrowserService extends ChangeNotifier {
  BrowserService({
    BrowserPageController? controller,
    BrowserCookieSyncAdapter? cookieSync,
    BrowserHostResolver? hostResolver,
    DateTime Function()? clock,
  }) : _controller = controller, // ignore: prefer_initializing_formals
       // ignore: prefer_initializing_formals
       _cookieSync = cookieSync,
       _hostResolver = hostResolver ?? InternetAddress.lookup,
       _clock = clock ?? DateTime.now;

  BrowserPageController? _controller;
  BrowserCookieSyncAdapter? _cookieSync;
  final BrowserHostResolver _hostResolver;
  final DateTime Function() _clock;

  final List<PendingBrowserRequest> _pending = <PendingBrowserRequest>[];
  final Set<_InFlightOperation> _inFlight = <_InFlightOperation>{};

  bool _aiPaused = false;
  bool _agentBusy = false;
  bool _disposed = false;
  int _requestSequence = 0;

  /// 用户已接管浏览器：为 true 时所有 AI 发起的操作立即以 aiPaused 失败。
  bool get aiPaused => _aiPaused;

  /// 是否有在途的浏览器操作（open/snapshot/evalJs）。
  bool get agentBusy => _agentBusy;

  /// 是否已接入页面控制器。
  bool get isAttached => _controller != null;

  /// 域名解析函数（供 MCP 工具层复用同一解析器做 DNS 校验；测试注入）。
  BrowserHostResolver get hostResolver => _hostResolver;

  /// 当前接入的 Cookie 同步适配器；未接入时为 null。
  BrowserCookieSyncAdapter? get cookieSync => _cookieSync;

  // ---------------------------------------------------------------------------
  // 控制器接入 / 状态
  // ---------------------------------------------------------------------------

  /// 接入（或替换）UI 层创建的页面控制器。
  void attachController(BrowserPageController controller) {
    if (_disposed) {
      throw const BrowserException(BrowserErrorCode.closed, 'BrowserService 已释放');
    }
    if (identical(_controller, controller)) return;
    _controller = controller;
    _notify();
  }

  /// 解除页面控制器并取消在途操作。
  void detachController() {
    if (_disposed || _controller == null) return;
    cancelActiveOperations();
    _controller = null;
    _notify();
  }

  /// 接入（或替换）Cookie 同步适配器（与 [attachController] 对称）。
  ///
  /// UI 层通常用同一个 WebView 控制器同时实现 [BrowserPageController] 与
  /// [BrowserCookieSyncAdapter]，在接入页面控制器后调用本方法即可让导航、
  /// [syncCookies] 生效。
  void attachCookieSync(BrowserCookieSyncAdapter adapter) {
    if (_disposed) {
      throw const BrowserException(BrowserErrorCode.closed, 'BrowserService 已释放');
    }
    if (identical(_cookieSync, adapter)) return;
    _cookieSync = adapter;
    _notify();
  }

  /// 解除 Cookie 同步适配器。
  void detachCookieSync() {
    if (_disposed || _cookieSync == null) return;
    _cookieSync = null;
    _notify();
  }

  /// 用户接管：暂停 AI 操作，取消在途操作并尽力停止页面加载。
  void takeOver() {
    if (_disposed || _aiPaused) return;
    _aiPaused = true;
    final hadInFlight = _inFlight.isNotEmpty;
    for (final entry in List<_InFlightOperation>.of(_inFlight)) {
      entry.token.cancel();
    }
    if (!hadInFlight) {
      _requestStopLoading();
    }
    _notify();
  }

  /// 恢复 AI 操作（解除用户接管）。
  void resumeAi() {
    if (_disposed || !_aiPaused) return;
    _aiPaused = false;
    _notify();
  }

  /// 取消全部在途操作（不暂停 AI）。
  void cancelActiveOperations() {
    if (_inFlight.isEmpty) return;
    for (final entry in List<_InFlightOperation>.of(_inFlight)) {
      entry.token.cancel();
    }
  }

  // ---------------------------------------------------------------------------
  // 页面操作
  // ---------------------------------------------------------------------------

  /// 导航到 [url]：仅 http/https，拒绝回环/私网/链路本地/保留地址。
  ///
  /// 接入 Cookie 同步适配器时：导航前 App → WebView、加载后 WebView → App；
  /// 同步失败不阻断导航。可在 [timeout] 覆盖默认导航超时；[cancelToken] 可取消。
  Future<void> open(
    String url, {
    Duration? timeout,
    BrowserCancelToken? cancelToken,
  }) async {
    await _run<void>(
      operation: 'open',
      timeout: timeout ?? BrowserLimits.defaultOpenTimeout,
      cancelToken: cancelToken,
      action: () async {
        // 先确认控制器可用（未接入时无需做 DNS）；再做静态 + DNS 解析后的逐 IP 校验。
        final controller = _requireController();
        final uri = await validateBrowserUrlResolved(
          url,
          resolver: _hostResolver,
        );
        final target = uri.toString();
        final sync = _cookieSync;
        if (sync != null) {
          await _ignoreFailure(() => sync.syncAppCookiesToWebView(target));
        }
        await controller.loadUrl(target);
        if (sync != null) {
          await _ignoreFailure(() => sync.syncWebViewCookiesToApp(target));
        }
      },
    );
  }

  /// 采集页面快照，文本按 [maxChars]（默认 8000，按 Unicode rune 计）截断，
  /// 并收敛 forms/links/字段数量上限；快照不包含 Cookie。
  Future<BrowserSnapshot> snapshot({
    int maxChars = BrowserLimits.defaultMaxChars,
    Duration? timeout,
    BrowserCancelToken? cancelToken,
  }) async {
    final limit = maxChars <= 0
        ? 0
        : (maxChars > BrowserLimits.maxSnapshotChars
              ? BrowserLimits.maxSnapshotChars
              : maxChars);
    return _run<BrowserSnapshot>(
      operation: 'snapshot',
      timeout: timeout ?? BrowserLimits.defaultSnapshotTimeout,
      cancelToken: cancelToken,
      action: () async {
        final controller = _requireController();
        final raw = await controller.snapshot(maxChars: limit);
        return raw.limited(maxChars: limit);
      },
    );
  }

  /// 在页面内执行 JS。
  ///
  /// [timeoutSec] 收敛到 5–15 秒（默认 10 秒）；结果按 UTF-8 16 KiB 截断：
  /// 字符串直接截断为合法 UTF-8 前缀，超出上限的非字符串结果转为截断后的
  /// JSON 字符串，未超限的非字符串结果原样返回。
  Future<Object?> evalJs(
    String js, {
    int? timeoutSec,
    BrowserCancelToken? cancelToken,
  }) async {
    if (js.trim().isEmpty) {
      throw const BrowserException(BrowserErrorCode.invalidArgument, 'js 不能为空');
    }
    if (findDeniedBrowserEvalJsPattern(js) != null) {
      throw const BrowserException(
        BrowserErrorCode.invalidArgument,
        'JS 被拒绝：browser_eval_js 仅允许只读取证，禁止读取 Cookie/Web Storage、'
        '打开窗口或发起网络请求',
      );
    }
    final seconds = BrowserLimits.evalTimeoutSeconds(timeoutSec);
    return _run<Object?>(
      operation: 'evalJs',
      timeout: Duration(seconds: seconds),
      cancelToken: cancelToken,
      action: () async {
        final controller = _requireController();
        final raw = await controller.evaluateJavascript(js);
        return _limitEvalResult(raw);
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Cookie 同步
  // ---------------------------------------------------------------------------

  /// 显式双向同步 [url] 的 Cookie（App → WebView，再 WebView → App）。
  ///
  /// 未接入 [BrowserCookieSyncAdapter] 时为空操作；同步异常原样上抛。
  Future<void> syncCookies(String url) async {
    final uri = validateBrowserUrl(url);
    final adapter = _cookieSync;
    if (adapter == null) return;
    final target = uri.toString();
    await adapter.syncAppCookiesToWebView(target);
    await adapter.syncWebViewCookiesToApp(target);
  }

  // ---------------------------------------------------------------------------
  // 浏览器 → DSH 待处理请求队列
  // ---------------------------------------------------------------------------

  /// 提交一条待处理请求到队列；超过 [BrowserLimits.maxPending] 时丢最旧。
  PendingBrowserRequest submitToDsh({
    required PendingBrowserRequestKind kind,
    required String url,
    String title = '',
    String text = '',
    String? selection,
  }) {
    if (_disposed) {
      throw const BrowserException(BrowserErrorCode.closed, 'BrowserService 已释放');
    }
    final normalizedUrl = url.trim();
    if (normalizedUrl.isEmpty) {
      throw const BrowserException(BrowserErrorCode.invalidArgument, 'url 不能为空');
    }
    final now = _clock();
    final normalizedTitle = truncateBrowserText(
      title.trim(),
      BrowserLimits.maxPendingTitleChars,
    );
    final normalizedText = truncateBrowserText(
      text,
      BrowserLimits.maxPendingTextChars,
    );
    final normalizedSelection = selection == null || selection.trim().isEmpty
        ? null
        : truncateBrowserText(selection, BrowserLimits.maxPendingSelectionChars);
    final request = PendingBrowserRequest(
      id: 'pending-${now.microsecondsSinceEpoch}-${++_requestSequence}',
      kind: kind,
      url: truncateBrowserText(
        normalizedUrl,
        BrowserLimits.maxPendingUrlChars,
      ),
      title: normalizedTitle,
      text: normalizedText,
      selection: normalizedSelection,
      ts: now,
    );
    _pending.add(request);
    while (_pending.length > BrowserLimits.maxPending) {
      _pending.removeAt(0);
    }
    _notify();
    return request;
  }

  /// 列出全部待处理请求（旧 → 新，返回只读副本）。
  List<PendingBrowserRequest> listPendingRequests() {
    return List<PendingBrowserRequest>.unmodifiable(_pending);
  }

  /// 认领指定请求：状态改为 claimed 并返回新对象。
  ///
  /// 不存在抛 [BrowserRequestNotFoundException]；已认领抛
  /// [BrowserRequestAlreadyClaimedException]。
  PendingBrowserRequest claimPendingRequest(String id) {
    if (_disposed) {
      throw const BrowserException(BrowserErrorCode.closed, 'BrowserService 已释放');
    }
    final index = _pending.indexWhere((request) => request.id == id);
    if (index < 0) {
      throw BrowserRequestNotFoundException(id);
    }
    final existing = _pending[index];
    if (existing.status != PendingBrowserRequestStatus.pending) {
      throw BrowserRequestAlreadyClaimedException(id);
    }
    final claimed = existing.copyWith(status: PendingBrowserRequestStatus.claimed);
    _pending[index] = claimed;
    _notify();
    return claimed;
  }

  // ---------------------------------------------------------------------------
  // 生命周期
  // ---------------------------------------------------------------------------

  /// 释放服务：取消在途操作、尽力停止加载、清空队列。
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final hadInFlight = _inFlight.isNotEmpty;
    for (final entry in List<_InFlightOperation>.of(_inFlight)) {
      entry.token.cancel();
    }
    if (!hadInFlight) {
      _requestStopLoading();
    }
    _controller = null;
    _pending.clear();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  BrowserPageController _requireController() {
    final controller = _controller;
    if (controller == null) {
      throw const BrowserException(
        BrowserErrorCode.controllerUnavailable,
        '浏览器页面控制器尚未接入（需要 UI 层实现 BrowserPageController）',
      );
    }
    return controller;
  }

  Future<T> _run<T>({
    required String operation,
    required Duration timeout,
    required BrowserCancelToken? cancelToken,
    required Future<T> Function() action,
  }) {
    if (_disposed) {
      return Future<T>.error(
        const BrowserException(BrowserErrorCode.closed, 'BrowserService 已释放'),
      );
    }
    if (_aiPaused) {
      return Future<T>.error(
        const BrowserException(
          BrowserErrorCode.aiPaused,
          '用户已接管浏览器，AI 操作已暂停',
        ),
      );
    }
    if (cancelToken?.isCancelled ?? false) {
      return Future<T>.error(BrowserCancelledException(operation));
    }

    final completer = Completer<T>();
    final entry = _InFlightOperation(operation);
    _inFlight.add(entry);
    _syncAgentBusy();

    Timer? timer;
    var settled = false;
    late final void Function() onExternalCancel;
    late final void Function() onInternalCancel;

    void cleanup() {
      timer?.cancel();
      cancelToken?.removeListener(onExternalCancel);
      entry.token.removeListener(onInternalCancel);
      _inFlight.remove(entry);
      _syncAgentBusy();
    }

    void completeError(Object error, [StackTrace? stackTrace]) {
      if (settled) return;
      settled = true;
      cleanup();
      // 取消与超时都要尽力停止页面加载，避免超时后页面继续在后台跑。
      if (error is BrowserCancelledException ||
          error is BrowserTimeoutException) {
        _requestStopLoading();
      }
      completer.completeError(error, stackTrace);
    }

    void completeValue(T value) {
      if (settled) return;
      settled = true;
      cleanup();
      completer.complete(value);
    }

    onExternalCancel = () {
      entry.token.cancel();
    };

    onInternalCancel = () {
      completeError(BrowserCancelledException(operation));
    };

    entry.token.addListener(onInternalCancel);
    cancelToken?.addListener(onExternalCancel);
    timer = Timer(timeout, () {
      completeError(
        BrowserTimeoutException(operation: operation, timeout: timeout),
      );
    });

    Future<T>.sync(action).then(
      (value) {
        if (settled) return;
        completeValue(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (settled) return;
        if (error is BrowserException) {
          completeError(error, stackTrace);
        } else {
          // 原始 error 可能含 URL 查询串/Cookie 等敏感内容，不回显到消息中；
          // 细节只保留在 cause（诊断用），不进入 MCP 响应。
          completeError(
            BrowserException(
              BrowserErrorCode.controllerFailure,
              '页面控制器执行失败',
              cause: error,
            ),
            stackTrace,
          );
        }
      },
    );

    return completer.future;
  }

  void _syncAgentBusy() {
    final busy = _inFlight.isNotEmpty;
    if (busy == _agentBusy) return;
    _agentBusy = busy;
    _notify();
  }

  void _requestStopLoading() {
    final controller = _controller;
    if (controller == null) return;
    unawaited(_stopLoadingSafely(controller));
  }

  Future<void> _stopLoadingSafely(BrowserPageController controller) async {
    try {
      await controller.stopLoading();
    } catch (_) {
      // 停止加载只是尽力而为，失败不影响取消/接管状态。
    }
  }

  Future<void> _ignoreFailure(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      // Cookie 同步失败不阻断导航，也不记录可能包含凭据的错误细节。
    }
  }

  Object? _limitEvalResult(Object? result) {
    const limit = BrowserLimits.evalResultMaxBytes;
    if (result == null || result is num || result is bool) return result;
    if (result is String) return truncateUtf8Text(result, limit);
    String encoded;
    try {
      encoded = jsonEncode(result);
    } catch (_) {
      return truncateUtf8Text(result.toString(), limit);
    }
    if (utf8.encode(encoded).length <= limit) return result;
    return truncateUtf8Text(encoded, limit);
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }
}
