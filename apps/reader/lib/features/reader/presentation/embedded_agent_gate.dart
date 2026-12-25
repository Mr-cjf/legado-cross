/// 内嵌 Agent 会话门：把 7G 会话视图与 7H 的接入状态（运行时安装进度、
/// 宿主错误与重试、API Key 提示）接在一起。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/agent_host/agent_host.dart'
    show
        AgentHostState,
        AgentMode,
        AgentRuntimeInstallPhase,
        AgentRuntimeInstallProgress;
import '../application/agent_chat_controller.dart';
import '../application/agent_integration_controller.dart';
import 'agent_chat/agent_chat_page.dart';
import 'agent_chat/model_config_dialog.dart';
import 'dsh_runtime_update_section.dart' show formatRuntimeBytes;
import 'reader_theme.dart';

/// 可嵌入的内嵌 Agent 页面：顶部按需显示状态横幅，主体为 [AgentChatView]。
///
/// - 运行时安装中：显示进度条与中文阶段文案；
/// - 启动/重启失败：显示 `embeddedError` 与「重试」（调用 [retryEmbedded]）；
/// - 宿主未就绪：提示当前宿主状态；
/// - 未配置模型 API Key：温和提示，可打开模型配置（不阻塞浏览与会话）。
class EmbeddedAgentGate extends StatefulWidget {
  const EmbeddedAgentGate({
    super.key,
    required this.chatController,
    required this.integrationController,
    this.onBack,
    this.onOpenModelConfig,
  });

  final AgentChatController chatController;
  final AgentIntegrationController integrationController;

  /// 返回回调（提供时在会话顶栏显示返回按钮）。
  final VoidCallback? onBack;

  /// 接管「模型配置」入口；为 null 时使用 7G 内嵌的模型配置对话框。
  final VoidCallback? onOpenModelConfig;

  @override
  State<EmbeddedAgentGate> createState() => _EmbeddedAgentGateState();
}

class _EmbeddedAgentGateState extends State<EmbeddedAgentGate> {
  bool? _apiKeyConfigured;
  bool _checkingApiKey = false;
  String? _lastApiKeyCheckSignature;
  String? _lastEmbeddedError;
  bool _pendingHostErrorCleanup = false;

  AgentIntegrationController get _integration => widget.integrationController;

  @override
  void initState() {
    super.initState();
    _integration.addListener(_onIntegrationChanged);
    _lastEmbeddedError = _integration.embeddedError;
    _scheduleApiKeyCheck();
  }

  @override
  void didUpdateWidget(covariant EmbeddedAgentGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.integrationController != widget.integrationController) {
      oldWidget.integrationController.removeListener(_onIntegrationChanged);
      widget.integrationController.addListener(_onIntegrationChanged);
      _apiKeyConfigured = null;
      _lastApiKeyCheckSignature = null;
      _lastEmbeddedError = widget.integrationController.embeddedError;
      _pendingHostErrorCleanup = false;
      _scheduleApiKeyCheck();
    }
  }

  @override
  void dispose() {
    _integration.removeListener(_onIntegrationChanged);
    super.dispose();
  }

  /// 仅在与 API Key 判定相关的状态变化时读盘，避免每次 notify 都读配置与凭证。
  String get _apiKeyCheckSignature =>
      '${_integration.mode.name}|${_integration.embeddedHostState}|'
      '${_integration.embeddedError != null}|${_integration.busy}';

  void _onIntegrationChanged() {
    // 宿主错误从有到无（重试/重新保存配置成功）后，清掉聊天侧同源的残留错误条；
    // 等 busy 结束再清，避免重试刚开始就误清后被再次写回。
    final nextError = _integration.embeddedError;
    final previousError = _lastEmbeddedError;
    _lastEmbeddedError = nextError;
    if (previousError != null && nextError == null) {
      _pendingHostErrorCleanup = true;
    }
    if (!_integration.busy) {
      if (nextError != null) {
        _pendingHostErrorCleanup = false;
      } else if (_pendingHostErrorCleanup &&
          _integration.mode == AgentMode.embedded) {
        _pendingHostErrorCleanup = false;
        final text = widget.chatController.errorText;
        if (text != null && _looksLikeHostError(text)) {
          widget.chatController.clearErrorText();
        }
      }
    }
    if (_integration.mode == AgentMode.embedded) {
      _scheduleApiKeyCheck();
    }
  }

  /// 聊天侧错误条文案是否属于内嵌宿主重启/停止失败类（与 gate 横幅同源）。
  static bool _looksLikeHostError(String message) {
    return message.startsWith('停止并重启失败') || message.contains('重启内嵌 Agent 失败');
  }

  void _scheduleApiKeyCheck() {
    if (_checkingApiKey) return;
    final signature = _apiKeyCheckSignature;
    if (signature == _lastApiKeyCheckSignature) return;
    _lastApiKeyCheckSignature = signature;
    unawaited(_checkApiKey());
  }

  /// 读取当前模型配置与凭证，判断是否已配置 API Key（失败时不下结论）。
  Future<void> _checkApiKey() async {
    if (_checkingApiKey) return;
    _checkingApiKey = true;
    try {
      final configStore = _integration.agentHostConfigStore;
      final credentialsStore = _integration.modelCredentialsStore;
      if (configStore == null || credentialsStore == null) return;
      final config = await configStore.read();
      final entry = await credentialsStore.read(
        config.activeCredentialStorageRef,
      );
      final configured = entry != null && entry.value.trim().isNotEmpty;
      if (!mounted || configured == _apiKeyConfigured) return;
      setState(() => _apiKeyConfigured = configured);
    } catch (_) {
      // 仅用于温和提示，读取失败时保持原状。
    } finally {
      _checkingApiKey = false;
    }
    // 读盘期间相关状态若又变化（例如启动完成），按最新签名补查一次。
    if (mounted) _scheduleApiKeyCheck();
  }

  /// 缺 API Key 横幅上的「去配置」：外部未接管时打开内嵌模型配置对话框。
  Future<void> _openModelConfig() async {
    final external = widget.onOpenModelConfig;
    if (external != null) {
      external();
      return;
    }
    final saved = await showModelConfigDialog(
      context,
      controller: widget.chatController,
      androidEmbedded: _integration.embeddedAndroid,
    );
    if (!mounted || saved != true) return;
    _lastApiKeyCheckSignature = null;
    _scheduleApiKeyCheck();
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          widget.chatController.onModelConfigSaved != null &&
                  widget.chatController.lastHostConfigRestarted
              ? '已保存，正在重启内嵌 Agent…'
              : '模型配置已保存',
          style: const TextStyle(color: ShelfPalette.text, fontSize: 13.5),
        ),
        backgroundColor: ShelfPalette.surfaceHighest,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  /// 重启/启动失败时聊天侧错误条与 gate 错误横幅同源：以 gate 横幅为准，避免同屏双显。
  bool _isDuplicateHostError(String message) {
    final hostError = _integration.embeddedError;
    if (hostError == null) return false;
    return message == hostError ||
        message.startsWith('停止并重启失败') ||
        message.contains('重启内嵌 Agent 失败');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _integration,
      builder: (context, _) {
        final controller = _integration;
        final banners = <Widget>[
          if (controller.mode != AgentMode.embedded)
            _GateBanner(
              key: const ValueKey<String>('embedded-gate-mode-banner'),
              color: ShelfPalette.faint,
              icon: Icons.info_outline_rounded,
              textColor: ShelfPalette.text,
              message: '当前未启用内嵌 dsh 模式，请在 Agent 接入中切换为「内嵌 dsh」。',
            ),
          if (controller.mode == AgentMode.embedded &&
              controller.runtimeInstallProgress != null)
            _ProgressBanner(
              progress: controller.runtimeInstallProgress!,
              androidEmbedded: controller.embeddedAndroid,
            ),
          if (controller.mode == AgentMode.embedded &&
              controller.embeddedError != null)
            _ErrorBanner(
              message: controller.embeddedError!,
              busy: controller.busy,
              retryLabel:
                  controller.embeddedAndroid &&
                      _isInstallError(controller.embeddedError!)
                  ? '重试安装'
                  : '重试',
              onRetry: () => unawaited(controller.retryEmbedded()),
            ),
          if (controller.mode == AgentMode.embedded &&
              controller.runtimeInstallProgress == null &&
              controller.embeddedError == null &&
              _showsStartupBanner(controller.embeddedHostState))
            _GateBanner(
              key: const ValueKey<String>('embedded-gate-state-banner'),
              color: ShelfPalette.accent,
              icon: Icons.sync_rounded,
              textColor: ShelfPalette.text,
              message: switch (controller.embeddedHostState) {
                AgentHostState.restarting => '内嵌 Agent 正在重启…',
                AgentHostState.closing => '内嵌 Agent 正在关闭…',
                _ => '内嵌 Agent 正在启动…',
              },
            ),
          if (controller.mode == AgentMode.embedded &&
              _apiKeyConfigured == false)
            _GateBanner(
              key: const ValueKey<String>('embedded-gate-api-key-banner'),
              color: ShelfPalette.accent,
              icon: Icons.key_outlined,
              textColor: ShelfPalette.text,
              message: '尚未配置模型 API Key，可在「模型配置」中填写后直接对话。',
              action: TextButton(
                key: const ValueKey<String>('embedded-gate-open-model-config'),
                onPressed: () => unawaited(_openModelConfig()),
                style: TextButton.styleFrom(
                  foregroundColor: ShelfPalette.accent,
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  textStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('去配置'),
              ),
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...banners,
            Expanded(
              child: AgentChatView(
                controller: widget.chatController,
                onBack: widget.onBack,
                // Android 本机模式即使是聊天侧「模型配置」入口也打开带本机说明的对话框；
                // 其余形态保持原有行为（外部未接管时不额外显示入口）。
                onOpenModelConfig:
                    widget.onOpenModelConfig ??
                    (_integration.embeddedAndroid
                        ? () => unawaited(_openModelConfig())
                        : null),
                isDuplicateError: _isDuplicateHostError,
              ),
            ),
          ],
        );
      },
    );
  }

  /// 仅启动/重启/关闭的过渡态显示过程横幅；stopped 由顶栏 chip 与输入区原因承担。
  static bool _showsStartupBanner(AgentHostState state) =>
      state == AgentHostState.starting ||
      state == AgentHostState.restarting ||
      state == AgentHostState.closing;

  /// 安装/下载/校验类错误（Android 本机模式下按钮改为「重试安装」）。
  static bool _isInstallError(String message) =>
      message.contains('安装') ||
      message.contains('下载') ||
      message.contains('校验');
}

/// 运行时安装进度横幅。
class _ProgressBanner extends StatelessWidget {
  const _ProgressBanner({
    required this.progress,
    required this.androidEmbedded,
  });

  final AgentRuntimeInstallProgress progress;
  final bool androidEmbedded;

  @override
  Widget build(BuildContext context) {
    final phaseLabel = switch (progress.phase) {
      AgentRuntimeInstallPhase.downloading =>
        androidEmbedded ? '正在从 npm 下载内嵌 Agent 运行时' : '正在下载内嵌 Agent 运行时',
      AgentRuntimeInstallPhase.verifyingArtifact => '正在校验运行时安装包',
      AgentRuntimeInstallPhase.extracting => '正在解压运行时',
      AgentRuntimeInstallPhase.verifyingPayload => '正在校验运行时文件',
      AgentRuntimeInstallPhase.completed => '运行时安装完成',
    };
    final message = progress.message?.trim() ?? '';
    final fraction = progress.fraction;
    // Android 首装先下载主包再装依赖，百分比仅代表主包下载，须标明。
    final mainPackageOnly =
        androidEmbedded &&
        progress.phase == AgentRuntimeInstallPhase.downloading;
    final percent = fraction == null
        ? null
        : '${mainPackageOnly ? '主包 ' : ''}${(fraction.clamp(0.0, 1.0) * 100).round()}%';
    String? bytes;
    final received = progress.receivedBytes;
    final total = progress.totalBytes;
    // 总大小未知（null/0）时不显示字节；进度未知时由不定进度条表达。
    if (progress.phase == AgentRuntimeInstallPhase.downloading &&
        received != null &&
        total != null &&
        total > 0) {
      bytes =
          '已下载 ${formatRuntimeBytes(received)} / ${formatRuntimeBytes(total)}';
    }
    final text = <String>[
      message.isEmpty ? phaseLabel : message,
      ?percent,
      ?bytes,
    ].join(' · ');
    return Container(
      key: const ValueKey<String>('embedded-gate-progress-banner'),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: const BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        border: Border(bottom: BorderSide(color: ShelfPalette.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 6,
              backgroundColor: ShelfPalette.bgDeep,
              color: ShelfPalette.accent,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            text,
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

/// 内嵌 Agent 错误横幅 + 重试。
class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.message,
    required this.busy,
    required this.onRetry,
    this.retryLabel = '重试',
  });

  final String message;
  final bool busy;
  final VoidCallback onRetry;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey<String>('embedded-gate-error-banner'),
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(
        color: ShelfPalette.danger.withValues(alpha: 0.12),
        border: Border(
          bottom: BorderSide(
            color: ShelfPalette.danger.withValues(alpha: 0.35),
          ),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: ShelfPalette.danger,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: ShelfPalette.danger,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ),
          TextButton.icon(
            key: const ValueKey<String>('embedded-gate-retry'),
            onPressed: busy ? null : onRetry,
            style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: Text(retryLabel),
          ),
        ],
      ),
    );
  }
}

class _GateBanner extends StatelessWidget {
  const _GateBanner({
    super.key,
    required this.color,
    required this.icon,
    required this.textColor,
    required this.message,
    this.action,
  });

  final Color color;
  final IconData icon;
  final Color textColor;
  final String message;

  /// 可选操作（例如缺 API Key 时的「去配置」）。
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(14, 8, action == null ? 14 : 6, 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border(bottom: BorderSide(color: color.withValues(alpha: 0.3))),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: textColor, fontSize: 12.5, height: 1.4),
            ),
          ),
          if (action != null) ...[const SizedBox(width: 8), action!],
        ],
      ),
    );
  }
}
