/// 内嵌 AI 助手的 WebView 渲染层：按平台选择具体 WebView 实现。
///
/// - Windows：使用 `webview_windows`（WebView2）；
/// - Android / iOS / macOS：使用 `webview_flutter`；
/// - 其他平台（Linux / Harmony 等）：显示中文占位提示。
///
/// 安全约定：本文件绝不把完整 URL（可能带访问 token）写进日志、异常文本或
/// 错误提示；错误文案只使用固定中文描述，至多附带主机名。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart';

import '../../../../core/platform/platform_capabilities.dart';
import '../../../../core/platform/platform_id.dart';

/// 通用加载失败文案（不含 URL 细节）。
const String _kLoadFailedText = '页面加载失败，请检查网络后重试';

/// 内嵌 WebView 的实现种类（实现选择不属能力矩阵，见设计 §3.2）。
enum _AiWebViewImpl { windows, mobile }

/// 按平台渲染 AI 助手页面的 WebView 容器。
///
/// 负责加载态、失败态与「重试」按钮；具体 WebView 实现见
/// [_WindowsAiWebView]（Windows）与 [_MobileAiWebView]（Android/iOS/macOS）。
class AiAssistantWebView extends StatefulWidget {
  const AiAssistantWebView({super.key, required this.url, this.onLoadError});

  /// 要加载的页面地址；其中可能带有访问 token，禁止记录到日志。
  final Uri url;

  /// 加载失败回调，参数为可直接展示给用户的中文文案（不含 URL）。
  final ValueChanged<String>? onLoadError;

  @override
  State<AiAssistantWebView> createState() => _AiAssistantWebViewState();
}

class _AiAssistantWebViewState extends State<AiAssistantWebView> {
  bool _loading = true;
  String? _errorText;

  /// 单调递增的重试计数：变化时用新 key 重建子 WebView，等于彻底重载。
  int _attempt = 0;

  /// 支持判断读能力矩阵（判定源 `current` = `dart:io` `Platform`）。
  bool get _supported =>
      PlatformCapabilities.current.aiAssistantWebView.isAvailable;

  /// 实现选择按平台标识分叉：Windows 用 `webview_windows`，Android / iOS /
  /// macOS 用 `webview_flutter`，其它平台不支持。
  _AiWebViewImpl? get _impl => switch (platformIdForCurrent()) {
    PlatformId.windows => _AiWebViewImpl.windows,
    PlatformId.android ||
    PlatformId.ios ||
    PlatformId.macos => _AiWebViewImpl.mobile,
    PlatformId.linux || PlatformId.ohos || PlatformId.unknown => null,
  };

  void _handleLoading() {
    if (!mounted || (_loading && _errorText == null)) {
      return;
    }
    setState(() {
      _loading = true;
      _errorText = null;
    });
  }

  void _handleLoaded() {
    if (!mounted || (!_loading && _errorText == null)) {
      return;
    }
    setState(() {
      _loading = false;
      _errorText = null;
    });
  }

  void _handleError(String message) {
    if (!mounted) {
      return;
    }
    final text = message.isEmpty ? _kLoadFailedText : message;
    setState(() {
      _loading = false;
      _errorText = text;
    });
    widget.onLoadError?.call(text);
  }

  void _retry() {
    if (!mounted) {
      return;
    }
    setState(() {
      _attempt += 1;
      _loading = true;
      _errorText = null;
    });
  }

  @override
  void didUpdateWidget(covariant AiAssistantWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url) {
      // URL 变化时在父级重置状态并用新 key 重建子 WebView，避免子级在
      // build 阶段同步回调 onLoading 触发祖先 setState，也避免旧页错误覆盖。
      _attempt += 1;
      _loading = true;
      _errorText = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final impl = _impl;
    if (!_supported || impl == null) {
      return _UnsupportedPlaceholder(host: widget.url.host);
    }

    final key = ValueKey<int>(_attempt);
    final Widget view = impl == _AiWebViewImpl.windows
        ? _WindowsAiWebView(
            key: key,
            url: widget.url,
            onLoading: _handleLoading,
            onLoaded: _handleLoaded,
            onError: _handleError,
          )
        : _MobileAiWebView(
            key: key,
            url: widget.url,
            onLoading: _handleLoading,
            onLoaded: _handleLoaded,
            onError: _handleError,
          );

    return Stack(
      children: <Widget>[
        Positioned.fill(child: view),
        if (_loading || _errorText != null)
          Positioned.fill(
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surface,
              child: Center(
                child: _errorText != null
                    ? _LoadErrorView(message: _errorText!, onRetry: _retry)
                    : const _LoadingView(),
              ),
            ),
          ),
      ],
    );
  }
}

/// 加载中占位。
class _LoadingView extends StatelessWidget {
  const _LoadingView();

  @override
  Widget build(BuildContext context) {
    return const Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        CircularProgressIndicator(),
        SizedBox(height: 12),
        Text('正在加载 AI 助手…'),
      ],
    );
  }
}

/// 加载失败占位，带「重试」按钮。
class _LoadErrorView extends StatelessWidget {
  const _LoadErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.cloud_off_outlined,
            size: 40,
            color: theme.colorScheme.error,
          ),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

/// 不支持的平台占位。
class _UnsupportedPlaceholder extends StatelessWidget {
  const _UnsupportedPlaceholder({required this.host});

  final String host;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.desktop_access_disabled_outlined,
              size: 40,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 12),
            const Text('当前平台暂不支持内嵌 WebView', textAlign: TextAlign.center),
            if (host.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '可在系统浏览器中打开 $host',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Windows 实现：webview_windows（WebView2）。
class _WindowsAiWebView extends StatefulWidget {
  const _WindowsAiWebView({
    super.key,
    required this.url,
    required this.onLoading,
    required this.onLoaded,
    required this.onError,
  });

  final Uri url;
  final VoidCallback onLoading;
  final VoidCallback onLoaded;
  final ValueChanged<String> onError;

  @override
  State<_WindowsAiWebView> createState() => _WindowsAiWebViewState();
}

class _WindowsAiWebViewState extends State<_WindowsAiWebView> {
  final WebviewController _controller = WebviewController();
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];

  bool _initialized = false;
  bool _disposed = false;
  Future<void>? _disposeFuture;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    try {
      await _controller.initialize();
      if (!mounted || _disposed) {
        await _disposeController();
        return;
      }
      _subscriptions.add(
        _controller.loadingState.listen((state) {
          if (!mounted || _disposed) {
            return;
          }
          switch (state) {
            case LoadingState.loading:
              widget.onLoading();
            case LoadingState.navigationCompleted:
              widget.onLoaded();
            case LoadingState.none:
              break;
          }
        }),
      );
      _subscriptions.add(
        _controller.onLoadError.listen((_) {
          if (!mounted || _disposed) {
            return;
          }
          widget.onError(_kLoadFailedText);
        }),
      );
      if (!mounted || _disposed) {
        await _disposeController();
        return;
      }
      setState(() => _initialized = true);
      widget.onLoading();
      await _controller.loadUrl(widget.url.toString());
    } catch (_) {
      // 故意不把 URL 或底层异常文本透出，避免 token 泄漏。
      if (!mounted || _disposed) {
        await _disposeController();
        return;
      }
      widget.onError('Windows WebView 初始化失败，请确认已安装 WebView2 运行时');
    }
  }

  /// 释放底层控制器：只执行一次，并吞掉初始化失败时 dispose 重新抛出的异常。
  Future<void> _disposeController() {
    final existing = _disposeFuture;
    if (existing != null) {
      return existing;
    }
    final future = _doDisposeController();
    _disposeFuture = future;
    return future;
  }

  Future<void> _doDisposeController() async {
    try {
      await _controller.dispose();
    } catch (_) {
      // webview_windows 0.4.0 的 dispose 会等待初始化 future；初始化失败时
      // 该 future 已带错误，这里统一捕获，既不外抛也不记录细节。
    }
  }

  Future<void> _cancelQuietly(StreamSubscription<dynamic> subscription) async {
    try {
      await subscription.cancel();
    } catch (_) {
      // 取消订阅的异常同样不泄露任何 URL 或底层细节。
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final subscriptions = List<StreamSubscription<dynamic>>.of(_subscriptions);
    _subscriptions.clear();
    for (final subscription in subscriptions) {
      unawaited(_cancelQuietly(subscription));
    }
    unawaited(_disposeController());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_initialized) {
      return const SizedBox.shrink();
    }
    return Webview(_controller);
  }
}

/// Android / iOS / macOS 实现：webview_flutter。
class _MobileAiWebView extends StatefulWidget {
  const _MobileAiWebView({
    super.key,
    required this.url,
    required this.onLoading,
    required this.onLoaded,
    required this.onError,
  });

  final Uri url;
  final VoidCallback onLoading;
  final VoidCallback onLoaded;
  final ValueChanged<String> onError;

  @override
  State<_MobileAiWebView> createState() => _MobileAiWebViewState();
}

class _MobileAiWebViewState extends State<_MobileAiWebView> {
  late final WebViewController _controller;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    unawaited(_bootstrap());
  }

  /// 初始化并首次加载；异步调用统一包 try/catch，失败只展示固定文案。
  Future<void> _bootstrap() async {
    try {
      await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _controller.setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) {
              widget.onLoading();
            }
          },
          onPageFinished: (_) {
            if (mounted) {
              widget.onLoaded();
            }
          },
          onWebResourceError: (WebResourceError error) {
            // 子资源（图片/脚本）失败不打断主文档，只有主文档失败才算加载失败。
            if (error.isForMainFrame == false || !mounted) {
              return;
            }
            widget.onError(_kLoadFailedText);
          },
        ),
      );
      if (!mounted) {
        return;
      }
      await _controller.loadRequest(widget.url);
    } catch (_) {
      // 故意不把 URL 或底层异常文本透出，避免 token 泄漏。
      if (!mounted) {
        return;
      }
      widget.onError(_kLoadFailedText);
    }
  }

  @override
  Widget build(BuildContext context) {
    return WebViewWidget(controller: _controller);
  }
}
