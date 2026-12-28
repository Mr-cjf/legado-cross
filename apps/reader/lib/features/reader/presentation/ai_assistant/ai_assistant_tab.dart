/// 内嵌 AI 助手标签页：在应用内以 WebView 呈现 dsh Web 页面。
///
/// 生命周期：
/// - `agentController.mode == AgentMode.embedded` 时，经
///   [AgentIntegrationController.resolveEmbeddedLaunchConfig] 取得启动配置，
///   创建 [DshWebHost] 并启动，以其返回的本地地址渲染 [AiAssistantWebView]；
/// - 仅支持内嵌 web profile 运行时的平台（Windows）启动宿主；Android 的内嵌
///   运行时只有 sdk-minimal，无法启动 dsh Web，直接展示平台占位文案而不是
///   创建 [DshWebHost]；
/// - 启动中 / 启动失败（可重试）/ 进程异常退出（可重试）/ 未启用内嵌模式 /
///   未注入控制器 / 平台不支持分别给出明确的中文占位界面；
/// - 控制器通知 MCP 令牌轮换后重建宿主，让 Web 页面带新令牌继续访问 MCP；
/// - dispose 或模式切离 embedded 时停止 dsh Web 进程；
/// - 界面、异常文案与日志都不包含完整访问地址或 token（仅做脱敏后的错误说明）。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import '../../../../services/agent_host/agent_host.dart'
    show AgentMode, ResolvedAgentLaunchConfig;
import '../../../../services/agent_host/dsh_web_host.dart';
import '../../application/agent_integration_controller.dart';
import '../reader_theme.dart';
import 'ai_assistant_web_view.dart';

/// 启动失败时的兜底中文文案（不含任何地址或异常细节）。
const String _kDefaultStartError = '启动 AI 助手失败，请稍后重试。';

/// dsh Web 进程异常退出时的中文文案（不含任何地址或异常细节）。
const String _kHostExitedText = 'AI 助手进程已退出，请重试重新连接。';

/// 内嵌 AI 助手标签页。
class AiAssistantTab extends StatefulWidget {
  const AiAssistantTab({super.key, this.agentController});

  /// Agent 接入控制器；为 null 时提示未接入，不尝试启动宿主。
  final AgentIntegrationController? agentController;

  @override
  State<AiAssistantTab> createState() => _AiAssistantTabState();
}

enum _AssistantPhase { idle, starting, ready, failed }

class _AiAssistantTabState extends State<AiAssistantTab> {
  _AssistantPhase _phase = _AssistantPhase.idle;

  /// 最近一次观测到的接入模式，用于过滤控制器的无关通知。
  AgentMode? _observedMode;

  /// 最近一次观测到的 MCP 令牌，变化说明令牌已轮换，需要重建宿主。
  String? _observedMcpToken;

  DshWebHost? _host;
  Uri? _url;
  String? _errorText;

  /// 启动请求序号：模式切换、重试或 dispose 后让旧请求的结果失效。
  int _startSeq = 0;

  /// 退出/解绑触发的停机状态；置位后不再启动新宿主，并等待所有在途停止。
  bool _shuttingDown = false;
  Future<void>? _shutdownFuture;
  final Set<Future<void>> _pendingStops = <Future<void>>{};

  /// 当前平台能否启动内嵌 dsh Web 宿主。
  ///
  /// Android 的内嵌运行时只提供 sdk-minimal（无 `--profile web`），且
  /// [DshWebHost] 默认的 `IoAgentProcessLauncher` 也无法执行 Android 的 JS
  /// 入口：这里直接拦下，不启动宿主，界面给出平台占位文案。其它平台
  /// （Windows / macOS / Linux / iOS）仍走启动链，失败时展示错误与重试。
  static bool get _supportsEmbeddedWebHost => !Platform.isAndroid;

  /// 是否已进入停机（本身或控制器退出流程），此状态下禁止再启动宿主。
  bool get _shutdownRequested =>
      _shuttingDown || (widget.agentController?.webShutdownRequested ?? false);

  @override
  void initState() {
    super.initState();
    final controller = widget.agentController;
    _observedMode = controller?.mode;
    _observedMcpToken = controller?.mcpToken;
    controller?.addListener(_handleControllerChanged);
    final registered = controller?.registerWebCleanup(this, _shutdown) ?? true;
    if (!registered) {
      unawaited(_shutdown());
      return;
    }
    if (_observedMode == AgentMode.embedded) {
      unawaited(_start());
    }
  }

  @override
  void didUpdateWidget(covariant AiAssistantTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.agentController, widget.agentController)) {
      return;
    }
    final oldController = oldWidget.agentController;
    oldController?.removeListener(_handleControllerChanged);
    oldController?.unregisterWebCleanup(this);
    final controller = widget.agentController;
    controller?.addListener(_handleControllerChanged);
    _observedMode = controller?.mode;
    _observedMcpToken = controller?.mcpToken;
    final registered = controller?.registerWebCleanup(this, _shutdown) ?? true;
    if (!registered) {
      unawaited(_shutdown());
      return;
    }
    if (_shuttingDown) {
      controller?.unregisterWebCleanup(this);
      return;
    }
    if (_observedMode == AgentMode.embedded) {
      unawaited(_start());
    } else {
      unawaited(_reset());
    }
  }

  @override
  void dispose() {
    _startSeq++;
    final controller = widget.agentController;
    controller?.removeListener(_handleControllerChanged);
    final shutdown = _shutdown();
    unawaited(shutdown);
    if (controller != null) {
      unawaited(
        shutdown.then<void>(
          (_) => controller.unregisterWebCleanup(this),
          onError: (Object _, StackTrace _) =>
              controller.unregisterWebCleanup(this),
        ),
      );
    }
    super.dispose();
  }

  /// 控制器变化：仅在 mode 或 MCP 令牌真正变化时启停宿主，其余通知不重建页面。
  void _handleControllerChanged() {
    if (!mounted) return;
    final controller = widget.agentController;
    final mode = controller?.mode;
    final mcpToken = controller?.mcpToken;
    final modeChanged = mode != _observedMode;
    final tokenChanged = mcpToken != _observedMcpToken;
    _observedMode = mode;
    _observedMcpToken = mcpToken;
    if (!modeChanged && !tokenChanged) return;
    if (mode == AgentMode.embedded) {
      // 切到内嵌模式，或 MCP 令牌轮换后按新令牌重建宿主（不重建则 Web 页面
      // 仍持旧令牌，MCP 调用会被拒绝）。
      unawaited(_start());
    } else if (modeChanged) {
      unawaited(_reset());
    }
  }

  /// 停止宿主并等待所有在途启动/停止操作；幂等且可由退出流程重复调用。
  Future<void> _shutdown() {
    _shuttingDown = true;
    _startSeq++;
    return _shutdownFuture ??= _shutdownInternal();
  }

  Future<void> _shutdownInternal() async {
    await _stopCurrentHost();
    while (_pendingStops.isNotEmpty) {
      final pending = List<Future<void>>.of(_pendingStops);
      try {
        await Future.wait<void>(pending);
      } catch (_) {
        // 单个后台停止的异常不阻断其余宿主停止。
      }
      _pendingStops.removeAll(pending);
    }
  }

  /// 启动 dsh Web 宿主并拿到本地 Web 地址。
  Future<void> _start() async {
    final controller = widget.agentController;
    if (controller == null) return;
    // 平台不支持内嵌 dsh 界面（Android）：不创建 / 不启动宿主。
    if (!_supportsEmbeddedWebHost) return;
    if (_shutdownRequested) return;
    final seq = ++_startSeq;
    await _stopCurrentHost();
    if (!mounted || seq != _startSeq || _shutdownRequested) return;
    setState(() {
      _phase = _AssistantPhase.starting;
      _errorText = null;
    });

    DshWebHost? host;
    try {
      final ResolvedAgentLaunchConfig config = await controller
          .resolveEmbeddedLaunchConfig();
      if (!mounted || seq != _startSeq || _shutdownRequested) return;
      late final DshWebHost created;
      created = DshWebHost(
        launchConfig: config,
        onUnexpectedExit: (_) => _handleUnexpectedExit(created),
      );
      host = created;
      _host = created;
      final uri = await created.start();
      // 序号变化、停机或被异常退出回调接管：丢弃本次结果并回收宿主。
      if (!mounted ||
          seq != _startSeq ||
          _shutdownRequested ||
          !identical(_host, created)) {
        if (identical(_host, created)) _host = null;
        await _stopQuietly(created);
        return;
      }
      setState(() {
        _url = uri;
        _phase = _AssistantPhase.ready;
      });
    } catch (error) {
      if (host != null) {
        if (identical(_host, host)) _host = null;
        await _stopQuietly(host);
      }
      if (!mounted || seq != _startSeq || _shutdownRequested) return;
      setState(() {
        _phase = _AssistantPhase.failed;
        _errorText = _safeErrorText(error);
      });
    }
  }

  /// dsh Web 进程在成功启动后异常退出（非主动 stop）：切失败态并提供「重试」。
  void _handleUnexpectedExit(DshWebHost host) {
    if (!mounted || !identical(_host, host)) return;
    _host = null;
    _url = null;
    // 让在途启动的结果失效，避免把已退出的宿主再置为 ready。
    _startSeq++;
    unawaited(_stopQuietly(host));
    setState(() {
      _phase = _AssistantPhase.failed;
      _errorText = _kHostExitedText;
    });
  }

  /// 离开内嵌模式：让在途启动失效并停止已有宿主。
  Future<void> _reset() async {
    if (_shutdownRequested) return;
    final seq = ++_startSeq;
    await _stopCurrentHost();
    // 停止期间可能已开始新的启动：旧 reset 不得把新状态改回 idle。
    if (!mounted || seq != _startSeq || _shutdownRequested) return;
    setState(() {
      _phase = _AssistantPhase.idle;
      _errorText = null;
    });
  }

  Future<void> _stopCurrentHost() async {
    final host = _host;
    _host = null;
    _url = null;
    if (host != null) await _stopQuietly(host);
  }

  Future<void> _stopQuietly(DshWebHost host) {
    final future = _stopHost(host);
    _pendingStops.add(future);
    unawaited(
      future.then<void>(
        (_) => _pendingStops.remove(future),
        onError: (Object _, StackTrace _) {
          _pendingStops.remove(future);
        },
      ),
    );
    return future;
  }

  Future<void> _stopHost(DshWebHost host) async {
    try {
      await host.stop();
    } catch (_) {
      // 停止失败不影响界面；下次启动会重新创建宿主。
    }
  }

  /// 生成可展示的错误文案：去异常前缀、压空白，并抹掉任何 `token=` 值。
  static String _safeErrorText(Object error) {
    var text = error
        .toString()
        .replaceFirst(RegExp(r'^\w*Exception:?\s*'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    text = text.replaceAllMapped(
      RegExp(r'''(token=)[^\s&"'<>]+''', caseSensitive: false),
      (match) => '${match.group(1)}***',
    );
    return text.isEmpty ? _kDefaultStartError : text;
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.agentController;
    if (controller == null) {
      return const _AssistantNotice(
        key: ValueKey<String>('ai-assistant-no-controller'),
        icon: Icons.smart_toy_outlined,
        title: 'AI 助手暂不可用',
        message: '当前没有接入 Agent 控制器，无法启动内嵌 AI 助手。',
      );
    }
    if (controller.mode != AgentMode.embedded) {
      return const _AssistantNotice(
        key: ValueKey<String>('ai-assistant-not-embedded'),
        icon: Icons.smart_toy_outlined,
        title: '尚未启用内嵌 AI 助手',
        message: '请在「Agent 接入」中把接入模式切换为「内嵌 dsh」，即可在这里使用 AI 助手。',
      );
    }
    if (!_supportsEmbeddedWebHost) {
      return const _AssistantNotice(
        key: ValueKey<String>('ai-assistant-unsupported-platform'),
        icon: Icons.desktop_access_disabled_outlined,
        title: '当前平台暂不支持内嵌 dsh 界面',
        message: '内嵌 dsh 界面目前仅在 Windows 桌面端提供；当前平台可将接入模式切换为'
            '「外接 dsh」后再使用。',
      );
    }
    if (_phase == _AssistantPhase.ready) {
      final url = _url;
      if (url != null) {
        return AiAssistantWebView(
          key: const ValueKey<String>('ai-assistant-web-view'),
          url: url,
        );
      }
    }
    if (_phase == _AssistantPhase.failed) {
      return _AssistantStartError(
        message: _errorText ?? _kDefaultStartError,
        onRetry: () => unawaited(_start()),
      );
    }
    return const _AssistantStarting();
  }
}

/// 启动中占位：转圈 + 文案。
class _AssistantStarting extends StatelessWidget {
  const _AssistantStarting();

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return SizedBox.expand(
      key: const ValueKey<String>('ai-assistant-starting'),
      child: ColoredBox(
        color: palette.paper,
        child: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('正在启动 AI 助手…', textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}

/// 启动失败占位：错误文案 +「重试」按钮。
class _AssistantStartError extends StatelessWidget {
  const _AssistantStartError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return SizedBox.expand(
      key: const ValueKey<String>('ai-assistant-start-error'),
      child: ColoredBox(
        color: palette.paper,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.cloud_off_outlined,
                    size: 40,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(message, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey<String>('ai-assistant-retry'),
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh),
                    label: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 未启用 / 未接入等友好提示占位。
class _AssistantNotice extends StatelessWidget {
  const _AssistantNotice({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return SizedBox.expand(
      child: ColoredBox(
        color: palette.paper,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(icon, size: 40, color: palette.muted),
                  const SizedBox(height: 12),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: palette.ink,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: palette.muted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
