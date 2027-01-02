/// 「浏览器」tab 的 InAppWebView 封装（Phase 0）。
///
/// 一个 [BrowserWebViewController] 同时实现：
/// - [BrowserPageController]：供 [BrowserService] 的 AI 工具（open/snapshot/evalJs）
///   驱动页面，并等待主文档加载完成 / 失败；
/// - [BrowserCookieSyncAdapter]：App CookieStore ↔ WebView CookieManager 双向同步。
///
/// Windows 上显式创建共享的 [WebViewEnvironment]（userDataFolder 指向应用数据目录
/// 子目录），并同时传给 `InAppWebView(webViewEnvironment:)` 与
/// `CookieManager.instance(webViewEnvironment:)`，保证 CookieManager 与页面使用同
/// 一个 WebView2 用户数据目录。
///
/// 导航策略：`shouldOverrideUrlLoading` 用 [validateBrowserUrl] 校验，拒绝回环、
/// 私网、链路本地/保留地址与非 http(s) 协议；被拒的导航直接取消，不改动当前页。
library;

import 'dart:async';
import 'dart:io' show Directory, HttpDate, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../core/contracts/source_http_client.dart';
import '../core/persistence/file_cookie_store.dart' show PersistableCookieStore;
import '../services/browser/browser_bridge.dart' show SNAPSHOT_JS;
import '../services/browser/browser_service.dart';

/// Windows WebView2 用户数据目录在应用数据目录下的子目录名。
const String kBrowserWebViewUserDataFolder = 'browser_webview';

/// 页面加载阶段（UI 状态机的唯一事实来源）。
enum BrowserLoadPhase {
  /// 尚未打开过网页。
  idle,

  /// 主文档加载中。
  loading,

  /// 主文档加载成功。
  loaded,

  /// 主文档加载失败（网络错误或 HTTP >= 400）。
  failed,
}

/// 一次主文档加载失败。
@immutable
class BrowserLoadFailure {
  const BrowserLoadFailure({
    required this.url,
    required this.code,
    this.description = '',
    this.httpStatusCode,
  });

  final String url;

  /// 错误码（如 `ERR_NAME_NOT_RESOLVED`）或 `HTTP 404`。
  final String code;

  /// 平台原始描述（仅诊断用，可能为空）。
  final String description;

  /// HTTP 状态码；网络层错误时为 null。
  final int? httpStatusCode;

  /// 失败主机名（用于错误面板展示）。
  String get host {
    final uri = Uri.tryParse(url);
    return uri?.host ?? '';
  }

  /// 错误面板详情行：「错误码 · 主机名」。
  String get detail {
    final codeText = httpStatusCode != null ? 'HTTP $httpStatusCode' : code;
    final h = host;
    return h.isEmpty ? codeText : '$codeText · $h';
  }
}

/// 创建 Windows 共享 WebViewEnvironment（userDataFolder 指向应用数据目录子目录）。
Future<WebViewEnvironment> createBrowserWindowsWebViewEnvironment({
  String folderName = kBrowserWebViewUserDataFolder,
}) async {
  final support = await getApplicationSupportDirectory();
  final folder = Directory(
    '${support.path}${Platform.pathSeparator}$folderName',
  );
  if (!await folder.exists()) {
    await folder.create(recursive: true);
  }
  return WebViewEnvironment.create(
    settings: WebViewEnvironmentSettings(userDataFolder: folder.path),
  );
}

/// 浏览器页面控制器 + Cookie 同步适配器。
///
/// 由 `BrowserWebView` 在 WebView 创建后 [attachWebView]；页面事件经
/// `report*` 方法回写状态并通知监听者（BrowserTab 与 BrowserService 共用）。
class BrowserWebViewController extends ChangeNotifier
    implements BrowserPageController, BrowserCookieSyncAdapter {
  BrowserWebViewController({
    required this.cookieStore,
    CookieManager? cookieManager,
    this.loadTimeout = const Duration(seconds: 30),
  }) :
       // ignore: prefer_initializing_formals
       _cookieManager = cookieManager;

  /// App 侧 Cookie 存储（双向同步）。
  final CookieStore cookieStore;

  /// 主文档加载超时（UI 主动导航没有 BrowserService 的超时保护）。
  final Duration loadTimeout;

  /// 用户手动操作（点按 / 滚动网页）回调；由 BrowserTab 注入用于暂停 AI。
  void Function()? onUserInteraction;

  CookieManager? _cookieManager;
  InAppWebViewController? _webView;
  WebViewEnvironment? _environment;
  Timer? _loadTimer;
  Completer<void>? _pendingLoad;
  bool _mainFrameFailed = false;

  /// 当前阶段。
  BrowserLoadPhase phase = BrowserLoadPhase.idle;

  /// 当前（或最近一次请求的）URL。
  String url = '';

  /// 页面标题；加载中为「正在加载…」，失败为「无法打开网页」。
  String title = '';

  /// 最近一次失败详情；成功/加载中为 null。
  BrowserLoadFailure? failure;

  /// 加载进度 0.0–1.0。
  double progress = 0;

  String? _lastGoodUrl;
  String? _lastGoodTitle;

  /// 是否已接入 InAppWebView 控制器。
  bool get isAttached => _webView != null;

  bool get isLoading => phase == BrowserLoadPhase.loading;
  bool get isLoaded => phase == BrowserLoadPhase.loaded;

  /// 当前页是否可交给 DSH（成功加载且 URL 非空）。
  bool get canHandoff => phase == BrowserLoadPhase.loaded && url.isNotEmpty;

  /// 当前页主机名。
  String get host {
    final uri = Uri.tryParse(url);
    return uri?.host ?? '';
  }

  // ---------------------------------------------------------------------------
  // 接入
  // ---------------------------------------------------------------------------

  /// 绑定 InAppWebView 控制器（`onWebViewCreated` 回调）。
  void attachWebView(InAppWebViewController controller) {
    _webView = controller;
    notifyListeners();
  }

  /// 绑定 Windows 共享环境：CookieManager 必须与 InAppWebView 使用同一环境。
  void attachWebViewEnvironment(WebViewEnvironment environment) {
    _environment = environment;
    _cookieManager = CookieManager.instance(webViewEnvironment: environment);
    notifyListeners();
  }

  /// 直接注入 CookieManager（非 Windows 默认实例或测试）。
  void attachCookieManager(CookieManager manager) {
    _cookieManager = manager;
  }

  /// 当前绑定的 WebViewEnvironment（Windows 才有）。
  WebViewEnvironment? get webViewEnvironment => _environment;

  // ---------------------------------------------------------------------------
  // BrowserPageController
  // ---------------------------------------------------------------------------

  @override
  Future<void> loadUrl(String rawUrl) async {
    final uri = validateBrowserUrl(rawUrl);
    final target = uri.toString();
    final controller = _webView;
    if (controller == null) {
      throw const BrowserException(
        BrowserErrorCode.controllerUnavailable,
        '浏览器页面尚未就绪',
      );
    }
    _cancelPendingLoad();
    _mainFrameFailed = false;
    _beginLoad(target);

    final completer = Completer<void>();
    _pendingLoad = completer;
    _loadTimer?.cancel();
    _loadTimer = Timer(loadTimeout, () {
      if (!identical(_pendingLoad, completer) || completer.isCompleted) return;
      _pendingLoad = null;
      _mainFrameFailed = true;
      phase = BrowserLoadPhase.failed;
      failure = BrowserLoadFailure(
        url: target,
        code: 'ERR_TIMEOUT',
        description: '页面加载超时',
      );
      title = '无法打开网页';
      progress = 0;
      notifyListeners();
      completer.completeError(
        const BrowserException(BrowserErrorCode.controllerFailure, '页面加载超时'),
      );
    });

    try {
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri(target)));
    } catch (error) {
      _loadTimer?.cancel();
      if (identical(_pendingLoad, completer)) _pendingLoad = null;
      if (!completer.isCompleted) {
        _mainFrameFailed = true;
        phase = BrowserLoadPhase.failed;
        failure = BrowserLoadFailure(
          url: target,
          code: 'ERR_LOAD_FAILED',
          description: '$error',
        );
        title = '无法打开网页';
        progress = 0;
        notifyListeners();
        completer.completeError(
          BrowserException(
            BrowserErrorCode.controllerFailure,
            '页面加载失败',
            cause: error,
          ),
        );
      }
    }
    return completer.future;
  }

  @override
  Future<Object?> evaluateJavascript(String js) async {
    final controller = _webView;
    if (controller == null) {
      throw const BrowserException(
        BrowserErrorCode.controllerUnavailable,
        '浏览器页面尚未就绪',
      );
    }
    return controller.evaluateJavascript(source: js);
  }

  /// 采集页面快照：执行 [SNAPSHOT_JS] 并解析返回值（不含 Cookie / 表单值）。
  @override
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

  /// 停止加载：取消在途 `loadUrl`，页面状态回到上一成功页（无则空态）。
  @override
  Future<void> stopLoading() async {
    _failPendingLoad(BrowserCancelledException('loadUrl'));
    final controller = _webView;
    if (controller != null) {
      try {
        await controller.stopLoading();
      } catch (_) {
        // 停止加载只是尽力而为。
      }
    }
    if (phase == BrowserLoadPhase.loading) {
      final lastUrl = _lastGoodUrl;
      phase = lastUrl == null ? BrowserLoadPhase.idle : BrowserLoadPhase.loaded;
      url = lastUrl ?? '';
      title = lastUrl == null ? '' : (_lastGoodTitle ?? _hostOf(lastUrl));
      failure = null;
      progress = 0;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // 页面事件（由 BrowserWebView 调用）
  // ---------------------------------------------------------------------------

  /// 主文档开始加载（`onLoadStart`）。
  void reportLoadStarted(String startedUrl) {
    _mainFrameFailed = false;
    _beginLoad(startedUrl);
  }

  /// 加载进度（`onProgressChanged`，0–100 换算为 0–1）。
  void reportProgress(double value) {
    if (phase != BrowserLoadPhase.loading) return;
    final clamped = value.clamp(0.0, 1.0);
    if ((clamped - progress).abs() < 0.005) return;
    progress = clamped;
    notifyListeners();
  }

  /// 页面标题变化（`onTitleChanged`）。
  void reportTitleChanged(String? value) {
    final next = value?.trim() ?? '';
    if (next.isEmpty || next == title) return;
    if (phase != BrowserLoadPhase.loading && phase != BrowserLoadPhase.loaded) {
      return;
    }
    title = next;
    if (phase == BrowserLoadPhase.loaded) _lastGoodTitle = next;
    notifyListeners();
  }

  /// 主文档加载成功（`onLoadStop`，且此前未收到主文档错误）。
  void reportLoadStop(String? loadedUrl, {String? pageTitle}) {
    if (_mainFrameFailed) return;
    final target = (loadedUrl == null || loadedUrl.trim().isEmpty)
        ? url
        : loadedUrl.trim();
    phase = BrowserLoadPhase.loaded;
    url = target;
    progress = 1;
    failure = null;
    final nextTitle = pageTitle?.trim() ?? '';
    if (nextTitle.isNotEmpty) {
      title = nextTitle;
    } else if (title.isEmpty || title == '正在加载…') {
      title = _hostOf(target);
    }
    _lastGoodUrl = url;
    _lastGoodTitle = title;
    notifyListeners();
    final pending = _pendingLoad;
    _pendingLoad = null;
    _loadTimer?.cancel();
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  /// 主文档加载失败（`onReceivedError` / `onReceivedHttpError` >= 400）。
  void reportLoadFailed(BrowserLoadFailure failed) {
    _mainFrameFailed = true;
    phase = BrowserLoadPhase.failed;
    failure = failed;
    url = failed.url.isEmpty ? url : failed.url;
    title = '无法打开网页';
    progress = 0;
    notifyListeners();
    _failPendingLoad(
      BrowserException(
        BrowserErrorCode.controllerFailure,
        '页面加载失败: ${failed.detail}',
      ),
    );
  }

  /// 用户手动操作网页（点按 / 滚动）。
  void reportUserInteraction() {
    onUserInteraction?.call();
  }

  // ---------------------------------------------------------------------------
  // BrowserCookieSyncAdapter
  // ---------------------------------------------------------------------------

  /// App CookieStore → WebView（导航前调用）。
  @override
  Future<void> syncAppCookiesToWebView(String url) async {
    final header = cookieStore.getCookieHeader(url);
    if (header == null || header.trim().isEmpty) return;
    final manager = _cookieManager;
    if (manager == null) return;
    final target = WebUri(url);
    final isSecure = (Uri.tryParse(url)?.scheme ?? '').toLowerCase() == 'https';
    for (final piece in header.split(';')) {
      final index = piece.indexOf('=');
      if (index <= 0) continue;
      final name = piece.substring(0, index).trim();
      final value = piece.substring(index + 1).trim();
      if (!_isUsableCookieName(name) || !_isUsableCookieValue(value)) continue;
      try {
        await manager.setCookie(
          url: target,
          name: name,
          value: value,
          path: '/',
          isSecure: isSecure,
        );
      } catch (_) {
        // 单条写入失败不阻断其余 Cookie 与导航。
      }
    }
  }

  /// WebView → App CookieStore（页面加载后调用），并尽力落盘。
  @override
  Future<void> syncWebViewCookiesToApp(String url) async {
    final manager = _cookieManager;
    if (manager == null) return;
    final cookies = await manager.getCookies(url: WebUri(url));
    final lines = <String>[];
    for (final cookie in cookies) {
      final name = cookie.name;
      final value = cookie.value?.toString() ?? '';
      if (!_isUsableCookieName(name) || !_isUsableCookieValue(value)) continue;
      final buffer = StringBuffer('$name=$value');
      final path = cookie.path;
      if (path != null && path.isNotEmpty) buffer.write('; Path=$path');
      final domain = cookie.domain;
      if (domain != null && domain.isNotEmpty) buffer.write('; Domain=$domain');
      if (cookie.isSecure == true) buffer.write('; Secure');
      if (cookie.isHttpOnly == true) buffer.write('; HttpOnly');
      final expires = cookie.expiresDate;
      if (expires != null && expires > 0) {
        try {
          buffer.write(
            '; Expires=${HttpDate.format(DateTime.fromMillisecondsSinceEpoch(expires, isUtc: true))}',
          );
        } catch (_) {
          // 非法过期时间忽略，按会话 Cookie 写入。
        }
      }
      lines.add(buffer.toString());
    }
    if (lines.isNotEmpty) {
      cookieStore.saveFromResponse(url, lines);
    }
    final store = cookieStore;
    if (store is PersistableCookieStore) {
      try {
        await store.flush();
      } catch (_) {
        // 落盘失败不阻断页面加载。
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 内部
  // ---------------------------------------------------------------------------

  void _beginLoad(String target) {
    phase = BrowserLoadPhase.loading;
    url = target;
    title = '正在加载…';
    failure = null;
    progress = 0;
    notifyListeners();
  }

  void _cancelPendingLoad() {
    _failPendingLoad(BrowserCancelledException('loadUrl'));
  }

  void _failPendingLoad(Object error) {
    final pending = _pendingLoad;
    _pendingLoad = null;
    _loadTimer?.cancel();
    if (pending != null && !pending.isCompleted) {
      pending.completeError(error);
    }
  }

  static String _hostOf(String target) {
    final uri = Uri.tryParse(target);
    final h = uri?.host ?? '';
    return h.isEmpty ? target : h;
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    _failPendingLoad(BrowserCancelledException('loadUrl'));
    _webView = null;
    super.dispose();
  }
}

bool _isUsableCookieName(String name) {
  if (name.isEmpty) return false;
  for (final code in name.codeUnits) {
    if (code <= 0x20 || code == 0x7f) return false;
    if (code == 0x3b || code == 0x2c || code == 0x3d) return false;
  }
  return true;
}

bool _isUsableCookieValue(String value) {
  if (value.isEmpty) return false;
  for (final code in value.codeUnits) {
    if (code < 0x20 || code == 0x7f) return false;
    if (code == 0x3b) return false;
  }
  return true;
}

/// 内嵌浏览器 WebView 组件。
///
/// Windows 上先创建共享 [WebViewEnvironment]（`environmentFactory` 可覆盖，测试
/// 注入返回 null 即走默认环境），再挂载 `InAppWebView`；非 Windows 直接用默认
/// CookieManager。
class BrowserWebView extends StatefulWidget {
  const BrowserWebView({
    super.key,
    required this.controller,
    this.initialUrl,
    this.environmentFactory,
  });

  final BrowserWebViewController controller;

  /// 首屏地址；为空则不自动加载。
  final String? initialUrl;

  /// Windows 环境创建器覆盖（测试用）；省略时用
  /// [createBrowserWindowsWebViewEnvironment]。
  final Future<WebViewEnvironment?> Function()? environmentFactory;

  @override
  State<BrowserWebView> createState() => _BrowserWebViewState();
}

class _BrowserWebViewState extends State<BrowserWebView> {
  WebViewEnvironment? _environment;
  bool _ready = false;

  bool get _needsWindowsEnvironment => !kIsWeb && Platform.isWindows;

  @override
  void initState() {
    super.initState();
    unawaited(_prepareEnvironment());
  }

  Future<void> _prepareEnvironment() async {
    if (!_needsWindowsEnvironment) {
      widget.controller.attachCookieManager(CookieManager.instance());
      if (mounted) setState(() => _ready = true);
      return;
    }
    try {
      final environment = await (widget.environmentFactory ??
          createBrowserWindowsWebViewEnvironment)();
      if (!mounted) return;
      if (environment != null) {
        widget.controller.attachWebViewEnvironment(environment);
      } else {
        widget.controller.attachCookieManager(CookieManager.instance());
      }
      setState(() {
        _environment = environment;
        _ready = true;
      });
    } catch (_) {
      if (!mounted) return;
      // 环境创建失败时退回默认 WebView2 环境，页面仍可用（Cookie 与 App 可能不同目录）。
      widget.controller.attachCookieManager(CookieManager.instance());
      setState(() => _ready = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    final initial = widget.initialUrl;
    final initialRequest = (initial == null || initial.trim().isEmpty)
        ? null
        : URLRequest(url: WebUri(initial.trim()));
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => widget.controller.reportUserInteraction(),
      child: InAppWebView(
        key: const ValueKey<String>('browser-inapp-webview'),
        webViewEnvironment: _environment,
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          useShouldOverrideUrlLoading: true,
          isInspectable: false,
          supportZoom: false,
          transparentBackground: false,
          allowsBackForwardNavigationGestures: false,
          mediaPlaybackRequiresUserGesture: true,
        ),
        initialUrlRequest: initialRequest,
        onWebViewCreated: widget.controller.attachWebView,
        shouldOverrideUrlLoading: (controller, action) async {
          final raw = action.request.url?.toString() ?? '';
          try {
            validateBrowserUrl(raw);
            return NavigationActionPolicy.ALLOW;
          } catch (_) {
            // 拒回环/私网/非 http(s)：取消导航，保留当前网页。
            return NavigationActionPolicy.CANCEL;
          }
        },
        onLoadStart: (controller, uri) {
          if (uri != null) widget.controller.reportLoadStarted(uri.toString());
        },
        onLoadStop: (controller, uri) {
          widget.controller.reportLoadStop(uri?.toString());
        },
        onReceivedError: (controller, request, error) {
          if (request.isForMainFrame == false) return;
          widget.controller.reportLoadFailed(
            BrowserLoadFailure(
              url: request.url.toString(),
              code: error.type.toString(),
              description: error.description,
            ),
          );
        },
        onReceivedHttpError: (controller, request, response) {
          if (request.isForMainFrame == false) return;
          final status = response.statusCode ?? 0;
          if (status < 400) return;
          widget.controller.reportLoadFailed(
            BrowserLoadFailure(
              url: request.url.toString(),
              code: 'HTTP $status',
              description: response.reasonPhrase ?? '',
              httpStatusCode: status,
            ),
          );
        },
        onTitleChanged: (controller, title) {
          widget.controller.reportTitleChanged(title);
        },
        onProgressChanged: (controller, progress) {
          widget.controller.reportProgress(progress / 100);
        },
        onScrollChanged: (controller, x, y) {
          widget.controller.reportUserInteraction();
        },
      ),
    );
  }
}
