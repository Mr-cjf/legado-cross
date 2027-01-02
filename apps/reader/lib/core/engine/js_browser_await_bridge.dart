/// `java.startBrowserAwait(url, title)` 的受限异步桥。
///
/// 契约（当前实现策略；与 Legado 原实现的差异在此记录）：
/// - 弹出原生浏览器窗口让用户完成人机验证；验证成功后把返回的 Cookie 头
///   拆成多条 Set-Cookie 行写入 [CookieStore]，不把 Cookie 内容回传给脚本，
///   调用成功返回 null。
/// - 只接受 2 参签名：`url` 必须为 String 且与书源来源同源（跨源/畸形以
///   `E_PERMISSION_DENIED` / `E_JS_EXCEPTION` 拒绝）；`title` 可为 null 或
///   String（长度 ≤256），类型非法按 `E_JS_EXCEPTION` 拒绝，超限以
///   `E_RESOURCE_LIMIT` 拒绝；非 2 参签名按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
/// - 平台能力：未注入 [SourceBrowserAwaitHost]、宿主不支持或原生插件缺失时
///   以 `E_CAPABILITY_UNSUPPORTED` 拒绝，不降级、不抛 ReferenceError。
/// - 异常映射：用户取消 → `E_CANCELLED`；超时 → `E_TIMEOUT`；能力不可用 →
///   `E_CAPABILITY_UNSUPPORTED`；其余 → `E_JS_EXCEPTION`。
/// - 诊断脱敏：所有拒绝只上报 `(错误码, 'startBrowserAwait')`，不回显 URL、
///   标题、Cookie 或平台原始异常文本。
/// - `java.startBrowser(url, title?)`：复用同一宿主（[SourceBrowserAwaitHost]）
///   打开浏览器窗口但不等待用户操作，调用立即返回 null；参数校验、同源 /
///   公网与能力判定与 `startBrowserAwait` 相同（无宿主时
///   `E_CAPABILITY_UNSUPPORTED`）。打开失败只上报脱敏诊断，不把错误抛给
///   脚本（脚本未等待该窗口）。
library;

import 'dart:async';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../contracts/source_web_view.dart';
import 'js_async_host.dart';

/// 桥自身构造/调用被拒绝时抛出的脱敏异常：只携带固定错误码。
///
/// 实现 [JsAsyncHostCodedError]，`JsAsyncHost` 据此把该码作为 JS Promise
/// 的拒绝错误码。
class JsBrowserAwaitBridgeException
    implements Exception, JsAsyncHostCodedError {
  const JsBrowserAwaitBridgeException(this.code);

  @override
  final String code;

  @override
  String toString() => 'JsBrowserAwaitBridgeException($code)';
}

/// 把受限的 `java.startBrowserAwait(url, title)` 映射到
/// [SourceBrowserAwaitHost.openBrowserAwait]。
class JsBrowserAwaitBridge {
  JsBrowserAwaitBridge({
    required this.host,
    required this.sourceUri,
    this.cookieStore,
    this.timeout = defaultAwaitTimeout,
    this.onError,
  }) {
    if (!_isUsableHttpUri(sourceUri)) {
      throw const JsBrowserAwaitBridgeException('origin_denied');
    }
    if (timeout <= Duration.zero) {
      throw const JsBrowserAwaitBridgeException('invalid_timeout');
    }
  }

  /// JS 侧成员名；诊断只上报该静态名，不含参数。
  static const String memberName = 'startBrowserAwait';

  /// `java.startBrowser` 的成员名。
  static const String startBrowserMemberName = 'startBrowser';

  /// 单次等待的默认超时（沿用 WebView 契约的默认值）。
  static const Duration defaultAwaitTimeout =
      SourceWebViewLimits.defaultTimeout;

  /// 宿主超时相对等待超时的宽限：让原生侧先返回自己的超时错误。
  static const Duration hostTimeoutGrace = Duration(milliseconds: 500);

  /// 标题最大长度（字符）。
  static const int maxTitleLength = 256;

  /// 浏览器人机验证宿主；null 表示平台不支持（调用以
  /// `E_CAPABILITY_UNSUPPORTED` 拒绝）。
  final SourceBrowserAwaitHost? host;

  /// 当前书源来源（`sourceUrl` 解析结果）。
  final Uri sourceUri;

  /// 验证 Cookie 写入的存储；null 时不写 Cookie。
  final CookieStore? cookieStore;

  /// 单次等待超时。
  final Duration timeout;

  /// 脱敏诊断回调：只收到 `(错误码, 'startBrowserAwait')`。
  final void Function(String code, String member)? onError;

  bool _closed = false;

  /// 本桥是否已结束（[close] 之后）。
  bool get isClosed => _closed;

  /// 交给 `JsAsyncHost.bind` 的宿主超时：略大于等待超时，避免宿主先超时。
  Duration get hostTimeout => timeout + hostTimeoutGrace;

  /// 结束本桥：不再发起验证，也不取消共享宿主。
  ///
  /// 幂等；已在进行中的验证不中断（其迟到结果由 `JsAsyncHost` 丢弃）。
  void close() {
    _closed = true;
  }

  /// `JsAsyncHandler` 实现：一次调用最多等待一次，失败只拒绝 Promise。
  Future<Object?> handle(List<Object?> args) async {
    if (_closed) {
      _reject(RuleDiagnosticCode.cancelled);
    }
    if (args.length != 2) {
      _reject(RuleDiagnosticCode.capabilityUnsupported);
    }
    final awaitHost = host;
    if (awaitHost == null || !awaitHost.supportsBrowserAwait) {
      _reject(RuleDiagnosticCode.capabilityUnsupported);
    }
    final urlArg = args[0];
    if (urlArg is! String) {
      _reject(RuleDiagnosticCode.jsException);
    }
    final target = _resolveTargetUrl(urlArg);
    final title = _titleArg(args[1]);

    final SourceBrowserAwaitResult result;
    try {
      result = await awaitHost.openBrowserAwait(
        SourceBrowserAwaitRequest(
          url: target.toString(),
          title: title,
          timeout: timeout,
        ),
      );
    } on SourceWebViewException catch (error) {
      _reject(_mapAwaitErrorCode(error.code));
    } catch (_) {
      // 平台原始异常文本一律不外传。
      _reject(RuleDiagnosticCode.jsException);
    }

    final cookieHeader = result.cookieHeader;
    if (cookieHeader != null && cookieHeader.trim().isNotEmpty) {
      final store = cookieStore;
      if (store != null) {
        store.saveFromResponse(
          target.toString(),
          _cookieLines(cookieHeader, target),
        );
      }
    }
    return null;
  }

  /// `java.startBrowser(url, title?)` 实现：复用宿主打开浏览器窗口，不等待
  /// 用户操作，立即返回 null。
  Future<Object?> handleStartBrowser(List<Object?> args) async {
    if (_closed) {
      _reject(RuleDiagnosticCode.cancelled, member: startBrowserMemberName);
    }
    if (args.isEmpty || args.length > 2) {
      _reject(
        RuleDiagnosticCode.capabilityUnsupported,
        member: startBrowserMemberName,
      );
    }
    final awaitHost = host;
    if (awaitHost == null || !awaitHost.supportsBrowserAwait) {
      _reject(
        RuleDiagnosticCode.capabilityUnsupported,
        member: startBrowserMemberName,
      );
    }
    final urlArg = args[0];
    if (urlArg is! String) {
      _reject(RuleDiagnosticCode.jsException, member: startBrowserMemberName);
    }
    final target = _resolveTargetUrl(urlArg, member: startBrowserMemberName);
    final title = _titleArg(
      args.length == 2 ? args[1] : null,
      member: startBrowserMemberName,
    );
    // 不等待结果：打开浏览器窗口后立即返回；失败只上报脱敏诊断。
    unawaited(
      awaitHost
          .openBrowserAwait(
            SourceBrowserAwaitRequest(
              url: target.toString(),
              title: title,
              timeout: timeout,
            ),
          )
          .then<void>(
            (_) {},
            onError: (Object error) {
              final code = error is SourceWebViewException
                  ? _mapAwaitErrorCode(error.code)
                  : RuleDiagnosticCode.jsException;
              _reportFailure(code);
            },
          ),
    );
    return null;
  }

  /// 只上报脱敏诊断（不抛错）：用于不等待结果的 [handleStartBrowser]。
  void _reportFailure(String code) {
    final callback = onError;
    if (callback == null) return;
    try {
      callback(code, startBrowserMemberName);
    } catch (_) {
      // 诊断回调异常不影响结果。
    }
  }

  /// 上报脱敏诊断并以固定异常终止本次调用（不泄露任何输入片段）。
  Never _reject(String code, {String member = memberName}) {
    final callback = onError;
    if (callback != null) {
      try {
        callback(code, member);
      } catch (_) {
        // 诊断回调异常不影响拒绝结果。
      }
    }
    throw JsBrowserAwaitBridgeException(code);
  }

  /// 解析并校验验证目标地址：与书源来源同源，禁止 userinfo 与控制字符。
  Uri _resolveTargetUrl(String raw, {String member = memberName}) {
    final text = raw.trim();
    if (text.isEmpty || _hasControlCharacters(text)) {
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
    final parsed = Uri.tryParse(text);
    if (parsed == null || parsed.userInfo.isNotEmpty) {
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
    final Uri target;
    try {
      target = sourceUri.resolveUri(parsed);
    } catch (_) {
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
    if (!_isUsableHttpUri(target) || !_sameOrigin(target, sourceUri)) {
      _reject(RuleDiagnosticCode.permissionDenied, member: member);
    }
    return target;
  }

  /// 规范化标题实参：null 视为空标题；类型非法或超限直接拒绝。
  String _titleArg(Object? value, {String member = memberName}) {
    if (value == null) return '';
    if (value is! String) {
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
    final text = value.trim();
    if (text.length > maxTitleLength) {
      _reject(RuleDiagnosticCode.resourceLimit, member: member);
    }
    return text;
  }

  /// 把 `a=b; c=d` 形态的 Cookie 头拆成多条 Set-Cookie 行（补 `Path=/`，
  /// https 目标补 `Secure`），交给 [CookieStore.saveFromResponse]。
  static List<String> _cookieLines(String header, Uri target) {
    final secureSuffix = target.scheme.toLowerCase() == 'https'
        ? '; Secure'
        : '';
    final lines = <String>[];
    for (final part in header.split(';')) {
      final text = part.trim();
      if (text.isEmpty) continue;
      final eq = text.indexOf('=');
      if (eq <= 0) continue;
      final name = text.substring(0, eq).trim();
      final value = text.substring(eq + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      lines.add('$name=$value; Path=/$secureSuffix');
    }
    return lines;
  }

  /// 平台错误码映射为稳定诊断码（按码判别，不匹配文案）。
  static String _mapAwaitErrorCode(String code) {
    switch (code) {
      case SourceWebViewErrorCode.browserCancelled:
        return RuleDiagnosticCode.cancelled;
      case SourceWebViewErrorCode.browserTimeout:
      case SourceWebViewErrorCode.timeout:
        return RuleDiagnosticCode.timeout;
      case SourceWebViewErrorCode.browserUnavailable:
      case SourceWebViewErrorCode.capabilityUnavailable:
        return RuleDiagnosticCode.capabilityUnsupported;
      default:
        return RuleDiagnosticCode.jsException;
    }
  }

  /// 是否为可用的 http(s) 绝对地址（无 userinfo、端口有效、host 非空）。
  static bool _isUsableHttpUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;
    return true;
  }

  /// 同 scheme / 规范化 host / 有效端口判定。
  static bool _sameOrigin(Uri a, Uri b) {
    if (a.scheme.toLowerCase() != b.scheme.toLowerCase()) return false;
    if (_normalizeHost(a.host) != _normalizeHost(b.host)) return false;
    return _effectivePort(a) == _effectivePort(b);
  }

  static int _effectivePort(Uri uri) {
    if (uri.hasPort) return uri.port;
    return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  static String _normalizeHost(String rawHost) {
    var host = rawHost.trim().toLowerCase();
    if (host.length > 2 && host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    return host;
  }

  static bool _hasControlCharacters(String value) {
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }
}
