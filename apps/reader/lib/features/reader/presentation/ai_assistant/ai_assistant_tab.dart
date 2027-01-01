/// 内嵌 AI 助手标签页：仅呈现控制器管理的官方 dsh Web 页面。
///
/// 运行时、Web 宿主及重试由接入控制器统一管理；标签不创建或停止进程。
/// 地址变化交给同一个 [AiAssistantWebView] 处理，不以地址作为 Widget key。
///
/// 设置快捷入口（settings-module）：
/// - [onOpenSettings] 由外壳注入，统一指向设置页的「Agent 与运行时」分组；
///   未注入时保持原行为（打开内置 Agent 接入面板）；
/// - 模型设置遵守当前 Web 宿主能力：内嵌助手就是 dsh 官方 Web UI，模型设置由
///   该宿主自身承载；本页不创建第二个宿主，也不打开旧 SDK 的模型配置对话框；
/// - 紧凑（手机，W < 600）宽度下在右上角提供菜单（注入任一回调时），桌面与
///   平板沿用外壳侧栏的设置入口。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../core/platform/platform_capabilities.dart';
import '../../../../services/agent_host/agent_host.dart'
    show AgentMode, AgentRuntimeInstallPhase, AgentRuntimeInstallProgress;
import '../../application/agent_integration_controller.dart';
import '../agent_integration_panel.dart';
import '../reader_theme.dart';
import 'ai_assistant_web_view.dart';

const String _kDefaultStartError = '启动 AI 助手失败，请稍后重试。';

/// 紧凑宽度断点：与设置页 `settingsShellFor` 的手机档一致（W < 600）。
const double _kCompactWidth = 600;

/// 内嵌 AI 助手标签页。
class AiAssistantTab extends StatelessWidget {
  const AiAssistantTab({
    super.key,
    this.agentController,
    this.onOpenSettings,
    this.onOpenModelSettings,
  });

  final AgentIntegrationController? agentController;

  /// 设置快捷入口回调：外壳把它路由到统一设置页的「Agent 与运行时」分组
  /// （`#profile/agent`）。为 null 时保持原行为，打开内置 Agent 接入面板。
  final VoidCallback? onOpenSettings;

  /// 模型设置快捷入口回调：仅由外壳按当前 Web 宿主能力提供（内嵌 dsh 的模型
  /// 设置由 dsh 官方 Web UI 或统一设置页的模型配置行承载）。为 null 时菜单项
  /// 回退 [onOpenSettings]；本页不创建第二个宿主。
  final VoidCallback? onOpenModelSettings;

  /// 与渲染层一致：读能力矩阵（判定源 `current` = `dart:io` `Platform`）。
  static bool get _supportsEmbeddedWebView =>
      PlatformCapabilities.current.aiAssistantWebView.isAvailable;

  @override
  Widget build(BuildContext context) {
    return _wrapWithMobileMenu(context, _buildTab(context));
  }

  Widget _buildTab(BuildContext context) {
    final controller = agentController;
    if (controller == null) {
      final openSettings = onOpenSettings;
      return _AssistantNotice(
        key: const ValueKey<String>('ai-assistant-no-controller'),
        icon: Icons.smart_toy_outlined,
        title: 'AI 助手暂不可用',
        message: '当前没有接入 Agent 控制器，无法启动内嵌 AI 助手。',
        actions: <Widget>[
          if (openSettings != null) _settingsButton(openSettings),
        ],
      );
    }

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        void openIntegration() => unawaited(
          showAgentIntegrationPanel(
            context,
            controller: controller,
            formFactor: formFactorFor(MediaQuery.sizeOf(context).width),
          ),
        );

        final openSettings = onOpenSettings;
        // 注入设置快捷入口后，助手页的入口统一指向设置页的「Agent 与运行时」
        // 分组；未注入时保持原行为（打开内置 Agent 接入面板）。
        final Widget integrationAction = openSettings != null
            ? _settingsButton(openSettings)
            : TextButton.icon(
                key: const ValueKey<String>('ai-assistant-open-integration'),
                onPressed: openIntegration,
                icon: const Icon(Icons.settings_outlined),
                label: const Text('Agent 接入'),
              );
        final entryLabel = openSettings != null ? '设置 → Agent 与运行时' : 'Agent 接入';

        if (controller.mode != AgentMode.embedded) {
          return _AssistantNotice(
            key: const ValueKey<String>('ai-assistant-not-embedded'),
            icon: Icons.smart_toy_outlined,
            title: '尚未启用内嵌 AI 助手',
            message: controller.mode == AgentMode.external
                ? '当前使用「外接 dsh」，请在外部 dsh 中对话；也可在「$entryLabel」中切换为「内嵌 dsh」。'
                : '请在「$entryLabel」中把接入模式切换为「内嵌 dsh」，即可在这里使用 AI 助手。',
            actions: <Widget>[integrationAction],
          );
        }

        if (!_supportsEmbeddedWebView) {
          return _AssistantNotice(
            key: const ValueKey<String>('ai-assistant-unsupported-platform'),
            icon: Icons.desktop_access_disabled_outlined,
            title: '当前平台暂不支持内嵌 dsh 界面',
            message: '当前平台尚无可用的内嵌网页组件。可在「$entryLabel」中切换为「外接 dsh」，并在外部 dsh 中使用。',
            actions: <Widget>[integrationAction],
          );
        }

        final url = controller.embeddedWebUri;
        if (controller.embeddedReady && url != null) {
          // 不添加标题或工具栏；键盘避让交给外层 Scaffold，避免重复扣除高度。
          return SafeArea(
            child: SizedBox.expand(
              child: AiAssistantWebView(
                key: const ValueKey<String>('ai-assistant-web-view'),
                url: url,
              ),
            ),
          );
        }

        final busy = controller.busy;
        final retryAction = FilledButton.icon(
          key: const ValueKey<String>('ai-assistant-retry'),
          onPressed: busy ? null : () => unawaited(controller.retryEmbedded()),
          icon: const Icon(Icons.refresh),
          label: const Text('重试'),
        );

        if (controller.embeddedError != null) {
          // 控制器错误只用于判断状态，不把内部异常或带令牌的地址带到界面。
          return _AssistantNotice(
            key: const ValueKey<String>('ai-assistant-start-error'),
            icon: Icons.cloud_off_outlined,
            title: 'AI 助手连接失败',
            message: _kDefaultStartError,
            isError: true,
            actions: <Widget>[retryAction, integrationAction],
          );
        }

        if (busy) {
          final progress = controller.runtimeInstallProgress;
          return _AssistantNotice(
            key: const ValueKey<String>('ai-assistant-starting'),
            icon: Icons.smart_toy_outlined,
            title: progress == null ? '正在启动 AI 助手…' : '正在准备 AI 助手…',
            message: progress == null
                ? '连接就绪后会自动显示页面。'
                : _installMessage(progress),
            progress: progress?.fraction?.clamp(0.0, 1.0),
            showProgress: true,
          );
        }

        // 未启动、已停止或缺少页面地址不是「正在加载」；提供可执行的恢复入口。
        return _AssistantNotice(
          key: const ValueKey<String>('ai-assistant-idle'),
          icon: Icons.smart_toy_outlined,
          title: 'AI 助手尚未就绪',
          message: '可重试连接，或前往「$entryLabel」检查设置。',
          actions: <Widget>[retryAction, integrationAction],
        );
      },
    );
  }

  /// 紧凑（手机）宽度下叠加右上角菜单；未注入任何设置回调时保持原样。
  Widget _wrapWithMobileMenu(BuildContext context, Widget child) {
    final openSettings = onOpenSettings;
    // 模型设置遵守当前 Web 宿主能力：外壳未单独提供时，回退到统一的设置入口
    // （设置页的「模型配置」行按当前宿主能力呈现），不在这里创建第二个宿主。
    final openModelSettings = onOpenModelSettings ?? openSettings;
    if (openSettings == null && openModelSettings == null) return child;
    if (MediaQuery.sizeOf(context).width >= _kCompactWidth) return child;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        child,
        Positioned(
          top: 0,
          right: 0,
          child: SafeArea(
            minimum: const EdgeInsets.all(8),
            child: _AssistantMenuButton(
              onOpenSettings: openSettings,
              onOpenModelSettings: openModelSettings,
            ),
          ),
        ),
      ],
    );
  }

  static String _installMessage(AgentRuntimeInstallProgress progress) =>
      switch (progress.phase) {
        AgentRuntimeInstallPhase.downloading => '正在下载运行时，首次准备可能需要一些时间。',
        AgentRuntimeInstallPhase.verifyingArtifact => '正在校验下载文件…',
        AgentRuntimeInstallPhase.extracting => '正在安装运行时…',
        AgentRuntimeInstallPhase.verifyingPayload => '正在检查运行时…',
        AgentRuntimeInstallPhase.completed => '运行时已准备好，正在连接…',
      };
}

/// 设置快捷入口按钮（统一指向设置页的「Agent 与运行时」分组）。
Widget _settingsButton(VoidCallback onPressed) {
  return TextButton.icon(
    key: const ValueKey<String>('ai-assistant-open-settings'),
    onPressed: onPressed,
    icon: const Icon(Icons.settings_outlined),
    label: const Text('设置'),
  );
}

/// 紧凑（手机）宽度下的助手页菜单：设置与模型设置快捷入口。
///
/// 菜单项回调全部由外壳注入：模型设置遵守当前 Web 宿主能力，不在这里创建或
/// 切换宿主，也不打开旧 SDK 的模型配置对话框。
class _AssistantMenuButton extends StatelessWidget {
  const _AssistantMenuButton({
    required this.onOpenSettings,
    required this.onOpenModelSettings,
  });

  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenModelSettings;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Material(
      color: palette.paper.withValues(alpha: 0.92),
      shape: const CircleBorder(),
      elevation: 2,
      clipBehavior: Clip.antiAlias,
      child: PopupMenuButton<_AssistantMenuAction>(
        key: const ValueKey<String>('ai-assistant-menu'),
        tooltip: '更多设置',
        padding: EdgeInsets.zero,
        icon: Icon(Icons.more_vert_rounded, color: palette.ink),
        onSelected: (action) {
          if (action == _AssistantMenuAction.settings) {
            onOpenSettings?.call();
          } else if (action == _AssistantMenuAction.modelSettings) {
            onOpenModelSettings?.call();
          }
        },
        itemBuilder: (context) => <PopupMenuEntry<_AssistantMenuAction>>[
          if (onOpenSettings != null)
            const PopupMenuItem<_AssistantMenuAction>(
              key: ValueKey<String>('ai-assistant-menu-settings'),
              value: _AssistantMenuAction.settings,
              child: Text('设置'),
            ),
          if (onOpenModelSettings != null)
            const PopupMenuItem<_AssistantMenuAction>(
              key: ValueKey<String>('ai-assistant-menu-model-settings'),
              value: _AssistantMenuAction.modelSettings,
              child: Text('模型设置'),
            ),
        ],
      ),
    );
  }
}

enum _AssistantMenuAction { settings, modelSettings }

/// 所有非网页状态共享可滚动、安全区内的提示，兼容窄屏、大字与软键盘。
class _AssistantNotice extends StatelessWidget {
  const _AssistantNotice({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actions = const <Widget>[],
    this.isError = false,
    this.showProgress = false,
    this.progress,
  });

  final IconData icon;
  final String title;
  final String message;
  final List<Widget> actions;
  final bool isError;
  final bool showProgress;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return SizedBox.expand(
      child: ColoredBox(
        color: palette.paper,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (showProgress)
                      CircularProgressIndicator(
                        value: progress,
                        semanticsLabel: title,
                      )
                    else
                      Icon(
                        icon,
                        size: 40,
                        color: isError
                            ? Theme.of(context).colorScheme.error
                            : palette.muted,
                      ),
                    const SizedBox(height: 16),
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
                    if (actions.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 20),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        runSpacing: 8,
                        children: actions,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
