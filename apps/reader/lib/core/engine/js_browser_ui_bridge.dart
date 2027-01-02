/// `java.showBrowser(url, title?)` / `java.openUrl(url)` /
/// `java.openVideoPlayer(url)` 的受限异步桥。
///
/// 契约（当前实现策略；与 Legado 原实现的差异在此记录）：
/// - `showBrowser(url, title?)`：1–2 参；`url` 必须为 String 且与书源来源
///   同源（跨源 / 畸形以 `E_PERMISSION_DENIED` / `E_JS_EXCEPTION` 拒绝），
///   `title` 可为 null 或 String（长度 ≤256）。
/// - `openUrl(url)` / `openVideoPlayer(url)`：只接受 1 参；`url` 必须是绝对
///   的公网 http(s) 地址（跨源允许，私网 / 本机 / 非 http(s) 以
///   `E_PERMISSION_DENIED` / `E_JS_EXCEPTION` 拒绝）。
/// - 平台能力：未注入 [SourceBrowserUiHost] 或宿主 `supportsBrowserUi` 为
///   false 时以 `E_CAPABILITY_UNSUPPORTED` 拒绝，不降级、不抛 ReferenceError。
/// - 异常映射：用户取消 → `E_CANCELLED`；超时 → `E_TIMEOUT`；能力不可用 →
///   `E_CAPABILITY_UNSUPPORTED`；其余 → `E_JS_EXCEPTION`。
/// - 诊断脱敏：所有拒绝只上报 `(错误码, 成员名)`，不回显 URL、标题或平台
///   原始异常文本。
library;

import '../contracts/rule_engine.dart';
import '../contracts/source_web_view.dart';
import '../parser/browser_await_target.dart';
import 'js_async_host.dart';

/// 桥自身构造/调用被拒绝时抛出的脱敏异常：只携带固定错误码。
///
/// 实现 [JsAsyncHostCodedError]，`JsAsyncHost` 据此把该码作为 JS Promise
/// 的拒绝错误码。
class JsBrowserUiBridgeException implements Exception, JsAsyncHostCodedError {
  const JsBrowserUiBridgeException(this.code);

  @override
  final String code;

  @override
  String toString() => 'JsBrowserUiBridgeException($code)';
}

/// 把受限的浏览器界面类 `java.*` 调用映射到 [SourceBrowserUiHost]。
class JsBrowserUiBridge {
  JsBrowserUiBridge({
    required this.host,
    required this.sourceUri,
    this.onError,
  }) {
    if (!_isUsableHttpUri(sourceUri)) {
      throw const JsBrowserUiBridgeException('origin_denied');
    }
  }

  /// `java.showBrowser` 的成员名。
  static const String showBrowserMemberName = 'showBrowser';

  /// `java.openUrl` 的成员名。
  static const String openUrlMemberName = 'openUrl';

  /// `java.openVideoPlayer` 的成员名。
  static const String openVideoPlayerMemberName = 'openVideoPlayer';

  /// 标题最大长度（字符）。
  static const int maxTitleLength = 256;

  /// 浏览器界面类宿主；null 表示平台不支持（调用以
  /// `E_CAPABILITY_UNSUPPORTED` 拒绝）。
  final SourceBrowserUiHost? host;

  /// 当前书源来源（`sourceUrl` 解析结果）。
  final Uri sourceUri;

  /// 脱敏诊断回调：只收到 `(错误码, 成员名)`。
  final void Function(String code, String member)? onError;

  bool _closed = false;

  /// 本桥是否已结束（[close] 之后）。
  bool get isClosed => _closed;

  /// 结束本桥：不再发起界面类调用，也不关闭共享宿主。
  void close() {
    _closed = true;
  }

  /// `java.showBrowser(url, title?)` 实现。
  Future<Object?> handleShowBrowser(List<Object?> args) async {
    if (_closed) {
      _reject(RuleDiagnosticCode.cancelled, member: showBrowserMemberName);
    }
    if (args.isEmpty || args.length > 2) {
      _reject(
        RuleDiagnosticCode.capabilityUnsupported,
        member: showBrowserMemberName,
      );
    }
    final urlArg = args[0];
    if (urlArg is! String) {
      _reject(RuleDiagnosticCode.jsException, member: showBrowserMemberName);
    }
    final target = _resolveSameOriginUrl(urlArg, member: showBrowserMemberName);
    final title = _titleArg(
      args.length == 2 ? args[1] : null,
      member: showBrowserMemberName,
    );
    final uiHost = _requireHost(showBrowserMemberName);
    await _invoke(
      showBrowserMemberName,
      () => uiHost.showBrowser(
        SourceBrowserUiRequest(
          action: SourceBrowserUiAction.showBrowser,
          url: target.toString(),
          title: title,
        ),
      ),
    );
    return null;
  }

  /// `java.openUrl(url)` 实现：打开外部地址（跨源允许，仅公网 http(s)）。
  Future<Object?> handleOpenUrl(List<Object?> args) async {
    return _handlePublicUrlMember(openUrlMemberName, args);
  }

  /// `java.openVideoPlayer(url)` 实现：打开视频播放器（跨源允许，仅公网
  /// http(s)）。
  Future<Object?> handleOpenVideoPlayer(List<Object?> args) async {
    return _handlePublicUrlMember(openVideoPlayerMemberName, args);
  }

  Future<Object?> _handlePublicUrlMember(
    String member,
    List<Object?> args,
  ) async {
    if (_closed) {
      _reject(RuleDiagnosticCode.cancelled, member: member);
    }
    if (args.length != 1) {
      _reject(RuleDiagnosticCode.capabilityUnsupported, member: member);
    }
    final urlArg = args[0];
    if (urlArg is! String) {
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
    final target = _resolvePublicUrl(urlArg, member: member);
    final uiHost = _requireHost(member);
    if (member == openUrlMemberName) {
      await _invoke(
        member,
        () => uiHost.openUrl(
          SourceBrowserUiRequest(
            action: SourceBrowserUiAction.openUrl,
            url: target.toString(),
          ),
        ),
      );
    } else {
      await _invoke(
        member,
        () => uiHost.openVideoPlayer(
          SourceBrowserUiRequest(
            action: SourceBrowserUiAction.openVideoPlayer,
            url: target.toString(),
          ),
        ),
      );
    }
    return null;
  }

  /// 取可用宿主；未注入或不支持时以 `E_CAPABILITY_UNSUPPORTED` 拒绝。
  SourceBrowserUiHost _requireHost(String member) {
    final uiHost = host;
    if (uiHost == null || !uiHost.supportsBrowserUi) {
      _reject(RuleDiagnosticCode.capabilityUnsupported, member: member);
    }
    return uiHost;
  }

  /// 调用宿主并把平台异常映射为稳定诊断码。
  Future<void> _invoke(String member, Future<void> Function() action) async {
    try {
      await action();
    } on SourceWebViewException catch (error) {
      _reject(_mapUiErrorCode(error.code), member: member);
    } catch (_) {
      // 平台原始异常文本一律不外传。
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
  }

  /// 上报脱敏诊断并以固定异常终止本次调用（不泄露任何输入片段）。
  Never _reject(String code, {required String member}) {
    final callback = onError;
    if (callback != null) {
      try {
        callback(code, member);
      } catch (_) {
        // 诊断回调异常不影响拒绝结果。
      }
    }
    throw JsBrowserUiBridgeException(code);
  }

  /// 解析并校验同源目标地址：与书源来源同 scheme / host / 端口，禁止
  /// userinfo 与控制字符。
  Uri _resolveSameOriginUrl(String raw, {required String member}) {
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

  /// 解析并校验公网目标地址：必须是绝对 http(s) 地址且主机属于公网。
  Uri _resolvePublicUrl(String raw, {required String member}) {
    final text = raw.trim();
    if (text.isEmpty || _hasControlCharacters(text)) {
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
    final parsed = Uri.tryParse(text);
    if (parsed == null || !parsed.hasScheme || parsed.userInfo.isNotEmpty) {
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
    if (!_isUsableHttpUri(parsed)) {
      _reject(RuleDiagnosticCode.jsException, member: member);
    }
    if (!isPublicBrowserAwaitHost(parsed)) {
      _reject(RuleDiagnosticCode.permissionDenied, member: member);
    }
    return parsed;
  }

  /// 规范化标题实参：null 视为空标题；类型非法或超限直接拒绝。
  String _titleArg(Object? value, {required String member}) {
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

  /// 平台错误码映射为稳定诊断码（按码判别，不匹配文案）。
  static String _mapUiErrorCode(String code) {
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
