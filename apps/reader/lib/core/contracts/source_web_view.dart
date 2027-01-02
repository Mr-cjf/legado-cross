/// 书源 WebView 渲染能力契约（纯 Dart，不依赖 Flutter）。
///
/// 调用方必须先用现有传输层取得页面 HTML，再构造 [SourceWebViewRequest] 交给
/// [SourceWebView]；实现不得自行发起网络请求，也不得把 HTML 当作 URL 加载。
library;

import 'dart:convert';

/// WebView 渲染能力的稳定错误码。
///
/// 调用方按错误码判断失败类型，不要匹配 [SourceWebViewException.message] 文案。
abstract final class SourceWebViewErrorCode {
  /// 当前平台不支持或原生插件缺失（能力不可用）。
  static const String capabilityUnavailable = 'E_WEBVIEW_UNAVAILABLE';

  /// 请求参数不合法（HTML/baseUrl 缺失、baseUrl 非 http(s)、超时无效等）。
  static const String invalidRequest = 'E_WEBVIEW_INVALID_REQUEST';

  /// 输入或输出超过体积上限。
  static const String payloadTooLarge = 'E_WEBVIEW_PAYLOAD_TOO_LARGE';

  /// 渲染或脚本执行超时。
  static const String timeout = 'E_WEBVIEW_TIMEOUT';

  /// 平台渲染失败（脚本异常、WebView 异常等）。
  static const String renderFailed = 'E_WEBVIEW_RENDER_FAILED';

  /// 平台返回值不符合约定（缺少 `html` 等）。
  static const String invalidResponse = 'E_WEBVIEW_INVALID_RESPONSE';

  /// 浏览器人机验证被用户取消或窗口关闭。
  static const String browserCancelled = 'E_WEBVIEW_BROWSER_CANCELLED';

  /// 浏览器人机验证超时（用户未在时限内完成验证）。
  static const String browserTimeout = 'E_WEBVIEW_BROWSER_TIMEOUT';

  /// 浏览器人机验证能力不可用（平台缺失、通道缺失或已有验证在进行）。
  static const String browserUnavailable = 'E_WEBVIEW_BROWSER_UNAVAILABLE';
}

/// WebView 渲染脱敏异常。
///
/// 只携带稳定错误码与固定中文消息，不包含 HTML、脚本、URL、平台原始异常
/// 文案或本地路径。
class SourceWebViewException implements Exception {
  const SourceWebViewException(this.code, this.message);

  /// [SourceWebViewErrorCode] 中的稳定错误码。
  final String code;

  /// 面向用户与诊断的固定中文消息。
  final String message;

  @override
  String toString() => 'SourceWebViewException($code): $message';
}

/// WebView 渲染的体积与超时限制。
abstract final class SourceWebViewLimits {
  /// 输入与输出 HTML 的最大 UTF-8 字节数（2 MiB）。
  static const int maxHtmlBytes = 2 * 1024 * 1024;

  /// 可选脚本的最大 UTF-8 字节数（128 KiB）。
  static const int maxScriptBytes = 128 * 1024;

  /// 脚本结果字符串的最大 UTF-8 字节数（512 KiB）。
  static const int maxResultBytes = 512 * 1024;

  /// 默认超时时间。
  static const Duration defaultTimeout = Duration(seconds: 15);

  /// 允许的最小超时时间。
  static const Duration minTimeout = Duration(milliseconds: 100);

  /// 允许的最大超时时间。
  static const Duration maxTimeout = Duration(seconds: 60);
}

/// WebView 渲染请求。
///
/// [html] 必须由调用方经现有传输层预先获取；实现不另行联网。
class SourceWebViewRequest {
  const SourceWebViewRequest({
    required this.html,
    required this.baseUrl,
    this.script,
    this.timeout = SourceWebViewLimits.defaultTimeout,
  });

  /// 待渲染的页面 HTML（传输层已获取）。
  final String html;

  /// 页面基准地址，仅用于解析相对资源与 `document.baseURI`，须为 http(s)。
  final String baseUrl;

  /// 渲染完成后在页面上下文执行的可选脚本。
  final String? script;

  /// 本次渲染超时；实现将其限制在 [SourceWebViewLimits.minTimeout] 与
  /// [SourceWebViewLimits.maxTimeout] 之间。
  final Duration timeout;
}

/// WebView 渲染结果。
class SourceWebViewResult {
  const SourceWebViewResult({required this.html, this.result});

  /// 渲染或脚本执行后的页面 HTML。
  final String html;

  /// 脚本返回值；未提供脚本或无返回值时为 null。
  final String? result;
}

/// 书源 WebView 渲染能力。
///
/// 实现负责参数校验、超时、体积上限与错误脱敏；失败时抛出
/// [SourceWebViewException]，不得以原始 HTML 或空结果冒充渲染成功。
abstract interface class SourceWebView {
  /// 平台是否声明支持该能力；原生插件是否注册只能在 [render] 时发现。
  bool get isSupported;

  /// 渲染 [request] 中的 HTML，并按需执行 [SourceWebViewRequest.script]。
  Future<SourceWebViewResult> render(SourceWebViewRequest request);

  /// 释放底层资源；无状态实现可为空操作。
  void close();
}

/// 计算字符串的 UTF-8 字节数，供体积上限校验复用。
int sourceWebViewUtf8Bytes(String value) => utf8.encode(value).length;

/// 浏览器人机验证请求。
///
/// [url] 是需要人机验证的页面地址，须为 http(s)；实现不自行发起网络请求。
/// [userAgent] 与 [preloadCookieHeader] 是可选的兼容性扩展字段，缺省均为
/// null，不传时实现保持原有行为。
class SourceBrowserAwaitRequest {
  const SourceBrowserAwaitRequest({
    required this.url,
    required this.title,
    this.timeout = SourceWebViewLimits.defaultTimeout,
    this.userAgent,
    this.preloadCookieHeader,
  });

  /// 需要人机验证的页面地址（http(s)）。
  final String url;

  /// 展示给用户的窗口标题。
  final String title;

  /// 本次等待超时；实现将其限制在 [SourceWebViewLimits.minTimeout] 与
  /// [SourceWebViewLimits.maxTimeout] 之间。
  final Duration timeout;

  /// 验证窗口使用的 User-Agent；实现应让 WebView 与触发验证的 HTTP 请求
  /// 保持同一 UA，便于站点放行。
  ///
  /// 为 null 或空白时实现使用平台默认 UA。上限 512 UTF-8 字节；超限时实现
  /// 忽略该值（按 null 处理），不抛错、不阻断验证。
  final String? userAgent;

  /// 打开验证窗口前预置的 Cookie 请求头文本（`a=b; c=d` 形态），通常来自已
  /// 有会话，供站点在验证页直接识别同一会话。
  ///
  /// 为 null 或空白时实现不预置 Cookie。上限 4096 UTF-8 字节；超限时实现忽
  /// 略该值（按 null 处理），不抛错、不阻断验证。内容不得进入日志或回传脚本。
  final String? preloadCookieHeader;
}

/// 浏览器人机验证结果。
class SourceBrowserAwaitResult {
  const SourceBrowserAwaitResult({this.cookieHeader});

  /// 验证完成后回写的 Cookie 请求头文本（`a=b; c=d` 形态）；无 Cookie 时
  /// 为 null。内容不回传给脚本，只供 CookieStore 写入。
  final String? cookieHeader;
}

/// 浏览器人机验证能力。
///
/// 实现负责参数校验、超时与错误脱敏；失败时抛出 [SourceWebViewException]，
/// 不以空结果冒充验证成功。
abstract interface class SourceBrowserAwaitHost {
  /// 平台是否声明支持该能力；原生插件是否注册只能在 [openBrowserAwait]
  /// 时发现。
  bool get supportsBrowserAwait;

  /// 打开浏览器窗口等待用户完成人机验证；失败抛 [SourceWebViewException]。
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  );

  /// 取消进行中的验证窗口；无进行中验证时为空操作。
  void cancelBrowserAwait();
}

/// WebView 联网加载请求（`java.webView(null, url, js, cacheFirst)`、
/// `java.webViewGetSource`、`java.webViewGetOverrideUrl` 使用）。
///
/// 与 [SourceWebViewRequest] 不同：这里由实现侧发起网络加载（可执行页面
/// 脚本），调用方只负责同源 / 公网 / 预算校验。
class SourceWebViewLoadRequest {
  const SourceWebViewLoadRequest({
    required this.url,
    this.script,
    this.cacheFirst = true,
    this.timeout = SourceWebViewLimits.defaultTimeout,
  });

  /// 目标地址，须为 http(s) 公网地址。
  final String url;

  /// 加载完成后在页面上下文执行的可选脚本。
  final String? script;

  /// 是否优先使用缓存；实现可忽略该提示（无缓存时直接联网加载）。
  final bool cacheFirst;

  /// 本次加载超时；实现将其限制在 [SourceWebViewLimits.minTimeout] 与
  /// [SourceWebViewLimits.maxTimeout] 之间。
  final Duration timeout;
}

/// WebView 联网加载结果。
class SourceWebViewLoadResult {
  const SourceWebViewLoadResult({
    required this.html,
    this.overrideUrl,
    this.result,
  });

  /// 加载并（按需）执行脚本后的页面 HTML。
  final String html;

  /// 加载过程中被拦截 / 重定向到的最终 URL；无重定向时为 null。
  final String? overrideUrl;

  /// 脚本返回值；未提供脚本或无返回值时为 null。
  final String? result;
}

/// 书源 WebView 联网加载与 URL 观测能力。
///
/// 与 [SourceWebView] 分离：只实现离屏 HTML 渲染的适配器可以不实现本接口，
/// 调用方按 `E_CAPABILITY_UNSUPPORTED` 拒绝联网形态。
abstract interface class SourceWebViewUrlLoader {
  /// 平台是否声明支持联网加载。
  bool get supportsUrlLoad;

  /// 加载 [request] 中的 URL（可执行脚本），返回页面 HTML、脚本结果与
  /// 观测到的重定向 URL；失败抛 [SourceWebViewException]。
  Future<SourceWebViewLoadResult> loadUrl(SourceWebViewLoadRequest request);
}

/// 书源 JS 浏览器界面类调用的动作。
enum SourceBrowserUiAction { showBrowser, openUrl, openVideoPlayer }

/// 书源 JS 浏览器界面类调用请求。
class SourceBrowserUiRequest {
  const SourceBrowserUiRequest({
    required this.action,
    required this.url,
    this.title = '',
  });

  /// 动作类型（内置浏览器 / 打开外部地址 / 打开视频播放器）。
  final SourceBrowserUiAction action;

  /// 目标地址（http(s) 公网地址）。
  final String url;

  /// 展示标题；空串表示使用实现默认标题。
  final String title;
}

/// 书源 JS 浏览器界面类宿主（`java.showBrowser` / `java.openUrl` /
/// `java.openVideoPlayer`）。
///
/// 实现只负责打开界面 / 播放器，不等待用户操作完成；无能力时抛
/// [SourceWebViewException]（调用方按 `E_CAPABILITY_UNSUPPORTED` 拒绝）。
abstract interface class SourceBrowserUiHost {
  /// 平台是否声明支持浏览器界面类调用。
  bool get supportsBrowserUi;

  /// 打开内置浏览器界面展示 [request] 的地址。
  Future<void> showBrowser(SourceBrowserUiRequest request);

  /// 用系统浏览器 / 应用打开 [request] 的地址。
  Future<void> openUrl(SourceBrowserUiRequest request);

  /// 打开视频播放器播放 [request] 的地址。
  Future<void> openVideoPlayer(SourceBrowserUiRequest request);
}
