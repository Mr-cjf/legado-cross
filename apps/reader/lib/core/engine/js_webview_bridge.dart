/// `java.webView(html, url, js)` 的受限异步桥。
///
/// 契约（当前实现策略；与 Legado 原实现的差异在此记录）：
/// - 只接受**调用方已经加载好的**页面 HTML：支持 `webView(html, url)` 与
///   `webView(html, url, js)` 两种签名，`html` 必须是类型为 `String` 的非空白
///   文本。第一参为 `null` / `undefined`（Legado 里表示"按 URL 联网加载"）时
///   一律拒绝：本桥不发起任何网络请求，也不返回伪造的页面冒充渲染成功。
/// - `url` 是渲染用的页面基准地址，允许绝对 http(s) 地址或相对路径；解析后
///   必须与当前书源来源（[sourceUri]）同 scheme / 规范化 host / 有效端口，
///   且不得含 userinfo 或控制字符。跨源或畸形地址按
///   `E_PERMISSION_DENIED` / `E_JS_EXCEPTION` 拒绝。
/// - `js` 可省略、为 `null` 或空白：此时只渲染页面并返回渲染后的 HTML；
///   `js` 非空时在同一渲染过程中执行该脚本并返回其字符串结果，脚本没有
///   返回值时返回 `null`（不伪造空串，也不把空页面当成功）。
/// - 体积上限沿用 [SourceWebViewLimits]：输入 HTML 2 MiB、脚本 128 KiB、
///   脚本结果 512 KiB；超限以 `E_RESOURCE_LIMIT` 拒绝，不截断。
/// - 平台能力：未注入 [SourceWebView]、平台 `isSupported` 为 false 或原生
///   插件缺失时以 `E_CAPABILITY_UNSUPPORTED` 拒绝，不降级为无校验实现。
/// - 每次 JS 调用最多执行一次 [SourceWebView.render]：失败只拒绝 Promise，
///   不重试、不重放脚本。单次求值的渲染次数上限为
///   [maxRendersPerEvaluation]，超出以 `E_RESOURCE_LIMIT` 拒绝。
/// - 本桥不关闭共享的 [SourceWebView]，也不销毁原生 WebView：[close] 只把
///   本桥标记为结束（此后调用直接 `E_CANCELLED`），适配器生命周期由上层持有，
///   因此单个脚本结束不会影响其他求值或调试会话。
/// - 诊断脱敏：所有拒绝都只上报 `(错误码, 'webView')`，不包含 HTML、脚本、
///   URL、平台原始异常文本或堆栈。
library;

import 'dart:async';
import '../contracts/rule_engine.dart';
import '../contracts/source_web_view.dart';

/// 桥自身构造/调用被拒绝时抛出的脱敏异常：只携带固定错误码。
///
/// 不参与 JS 可见文案：异常对象由 `JsAsyncHost` 统一转换为固定的
/// `E_JS_EXCEPTION` 拒绝值，[code] 仅用于诊断上报。
class JsWebViewBridgeException implements Exception {
  const JsWebViewBridgeException(this.code);

  /// 固定错误码（取自 [RuleDiagnosticCode] 或本类内部码）。
  final String code;

  @override
  String toString() => 'JsWebViewBridgeException($code)';
}

/// 把受限的 `java.webView(html, url, js)` 调用映射到 [SourceWebView.render]。
class JsWebViewBridge {
  JsWebViewBridge({
    required this.webView,
    required this.sourceUri,
    this.timeout = defaultRenderTimeout,
    this.maxRendersPerEvaluation = defaultMaxRendersPerEvaluation,
    this.onError,
  }) {
    if (!_isUsableHttpUri(sourceUri)) {
      throw const JsWebViewBridgeException('origin_denied');
    }
    if (timeout <= Duration.zero) {
      throw const JsWebViewBridgeException('invalid_timeout');
    }
    if (maxRendersPerEvaluation <= 0) {
      throw const JsWebViewBridgeException('invalid_limit');
    }
  }

  /// JS 侧成员名；诊断只上报该静态名，不含参数。
  static const String memberName = 'webView';

  /// 单次渲染的默认超时（沿用 WebView 契约的默认值）。
  static const Duration defaultRenderTimeout =
      SourceWebViewLimits.defaultTimeout;

  /// 宿主超时相对渲染超时的宽限：让原生侧先返回自己的超时错误。
  static const Duration hostTimeoutGrace = Duration(milliseconds: 500);

  /// 单次求值允许的最大渲染次数（WebView 渲染成本高且独占原生实例）。
  static const int defaultMaxRendersPerEvaluation = 2;

  /// 共享的渲染能力；本桥不负责关闭它。
  final SourceWebView webView;

  /// 当前书源来源（`sourceUrl` / `sourceKey` / `baseUrl` 依次回退）。
  final Uri sourceUri;

  /// 单次渲染超时。
  final Duration timeout;

  /// 单次求值的渲染次数上限。
  final int maxRendersPerEvaluation;

  /// 脱敏诊断回调：只收到 `(错误码, 'webView')`。
  final void Function(String code, String member)? onError;

  int _renders = 0;
  bool _closed = false;

  /// 本桥是否已结束（[close] 之后）。
  bool get isClosed => _closed;

  /// 本次求值已执行的渲染次数。
  int get rendersUsed => _renders;

  /// 交给 `JsAsyncHost.bind` 的宿主超时：略大于渲染超时，避免宿主先超时。
  Duration get hostTimeout => timeout + hostTimeoutGrace;

  /// 结束本桥：不再发起渲染，也不关闭共享的 [webView]。
  ///
  /// 幂等；已在进行中的渲染不中断（其迟到结果由 `JsAsyncHost` 丢弃）。
  void close() {
    _closed = true;
  }

  /// `JsAsyncHandler` 实现：一次调用最多渲染一次，失败只拒绝 Promise。
  Future<Object?> handle(List<Object?> args) async {
    if (_closed) {
      _reject(RuleDiagnosticCode.cancelled);
    }
    // 只支持 2 参与 3 参；0/1 参（没有已加载 HTML）与 4 参以上属于未支持签名。
    if (args.length < 2 || args.length > 3) {
      _reject(RuleDiagnosticCode.capabilityUnsupported);
    }
    if (!webView.isSupported) {
      _reject(RuleDiagnosticCode.capabilityUnsupported);
    }
    if (_renders >= maxRendersPerEvaluation) {
      _reject(RuleDiagnosticCode.resourceLimit);
    }

    final htmlArg = args[0];
    if (htmlArg is! String || htmlArg.trim().isEmpty) {
      // 含 Legado 的 `webView(null, url, js)` 形态：需要联网加载页面，不提供。
      _reject(RuleDiagnosticCode.jsException);
    }
    if (sourceWebViewUtf8Bytes(htmlArg) > SourceWebViewLimits.maxHtmlBytes) {
      _reject(RuleDiagnosticCode.resourceLimit);
    }
    final urlArg = args[1];
    if (urlArg is! String) {
      _reject(RuleDiagnosticCode.jsException);
    }
    final baseUrl = _resolveBaseUrl(urlArg);
    final script = _scriptArg(args.length == 3 ? args[2] : null);

    _renders++;
    final SourceWebViewResult result;
    try {
      result = await webView.render(
        SourceWebViewRequest(
          html: htmlArg,
          baseUrl: baseUrl.toString(),
          script: script,
          timeout: timeout,
        ),
      );
    } on SourceWebViewException catch (error) {
      _reject(_mapWebViewErrorCode(error.code));
    } catch (_) {
      // 平台原始异常文本一律不外传。
      _reject(RuleDiagnosticCode.jsException);
    }

    if (script == null) {
      final rendered = result.html;
      if (rendered.trim().isEmpty) {
        _reject(RuleDiagnosticCode.jsException);
      }
      if (sourceWebViewUtf8Bytes(rendered) > SourceWebViewLimits.maxHtmlBytes) {
        _reject(RuleDiagnosticCode.resourceLimit);
      }
      return rendered;
    }
    final scriptResult = result.result;
    if (scriptResult == null) return null;
    if (sourceWebViewUtf8Bytes(scriptResult) >
        SourceWebViewLimits.maxResultBytes) {
      _reject(RuleDiagnosticCode.resourceLimit);
    }
    return scriptResult;
  }

  /// 上报脱敏诊断并以固定异常终止本次调用（不泄露任何输入片段）。
  Never _reject(String code) {
    final callback = onError;
    if (callback != null) {
      try {
        callback(code, memberName);
      } catch (_) {
        // 诊断回调异常不影响拒绝结果。
      }
    }
    throw JsWebViewBridgeException(code);
  }

  /// 解析并校验渲染基准地址：与书源来源同源，禁止 userinfo 与控制字符。
  Uri _resolveBaseUrl(String raw) {
    final text = raw.trim();
    if (text.isEmpty || _hasControlCharacters(text)) {
      _reject(RuleDiagnosticCode.jsException);
    }
    final parsed = Uri.tryParse(text);
    if (parsed == null || parsed.userInfo.isNotEmpty) {
      _reject(RuleDiagnosticCode.jsException);
    }
    final Uri target;
    try {
      target = sourceUri.resolveUri(parsed);
    } catch (_) {
      _reject(RuleDiagnosticCode.jsException);
    }
    if (!_isUsableHttpUri(target) || !_sameOrigin(target, sourceUri)) {
      _reject(RuleDiagnosticCode.permissionDenied);
    }
    return target;
  }

  /// 规范化脚本实参：`null` / 空白视为无脚本；类型非法或超限直接拒绝。
  String? _scriptArg(Object? value) {
    if (value == null) return null;
    if (value is! String) {
      _reject(RuleDiagnosticCode.jsException);
    }
    if (value.trim().isEmpty) return null;
    if (sourceWebViewUtf8Bytes(value) > SourceWebViewLimits.maxScriptBytes) {
      _reject(RuleDiagnosticCode.resourceLimit);
    }
    return value;
  }

  /// 平台错误码映射为稳定诊断码（按码判别，不匹配文案）。
  static String _mapWebViewErrorCode(String code) {
    switch (code) {
      case SourceWebViewErrorCode.timeout:
        return RuleDiagnosticCode.timeout;
      case SourceWebViewErrorCode.payloadTooLarge:
        return RuleDiagnosticCode.resourceLimit;
      case SourceWebViewErrorCode.capabilityUnavailable:
        return RuleDiagnosticCode.capabilityUnsupported;
      case SourceWebViewErrorCode.invalidRequest:
      case SourceWebViewErrorCode.renderFailed:
      case SourceWebViewErrorCode.invalidResponse:
        return RuleDiagnosticCode.jsException;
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
