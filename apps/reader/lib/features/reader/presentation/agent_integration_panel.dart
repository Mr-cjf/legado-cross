/// Agent 接入面板：开关、本地服务状态、令牌管理与书源草案确认。
///
/// 三档外壳（[showAgentIntegrationPanel]）：
/// - compact（<600）：底部弹出 sheet（高约 88%，顶圆角 22）；
/// - medium（600–1023）：居中对话框（maxWidth 640，高约 86%）；
/// - expanded（≥1024）：右侧滑出面板（宽 420，全高，滑入动画）。
library;

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../../../core/legado_core.dart';
import '../../../core/logging/log_sanitizer.dart';
import '../../../services/agent/source_draft_models.dart';
import '../../../services/agent_host/agent_host.dart'
    show
        AgentHostState,
        AgentMode,
        AgentRuntimeInstallPhase,
        AgentRuntimeInstallProgress;
import '../application/agent_chat_controller.dart';
import '../application/agent_integration_controller.dart';
import 'draft_review_dialog.dart';
import 'dsh_licenses_page.dart';
import 'dsh_runtime_log_sheet.dart';
import 'dsh_runtime_update_section.dart';
import 'mobile_companion_section.dart';
import 'reader_theme.dart';
import 'source_log_sheet.dart';

/// 令牌遮蔽圆点数量。
const String kTokenMask = '••••••••••••';

/// 诊断包默认文件名。
const String kDshDiagnosticsFileName = 'dsh-diagnostics.txt';

/// 诊断包文本（已脱敏）：接入模式、版本、宿主状态、最近错误与最近运行日志。
///
/// 只读取控制器已脱敏的字段与 [AgentIntegrationController.runtimeLogs]，
/// 不写入访问令牌、API Key、配对码或书源内容。
String buildDshDiagnosticsText(
  AgentIntegrationController controller, {
  DateTime? now,
}) {
  final generatedAt = (now ?? DateTime.now()).toUtc().toIso8601String();
  final entries = controller.runtimeLogs;
  final recent = entries.length > 50
      ? entries.sublist(entries.length - 50)
      : entries;
  final buffer = StringBuffer()
    ..writeln('墨读 · DSH 诊断包（已脱敏）')
    ..writeln('生成时间：$generatedAt')
    ..writeln('接入模式：${_agentModeLabel(controller.mode)}')
    ..writeln('已安装版本：${controller.currentRuntimeVersion ?? '未知'}')
    ..writeln(
      '基线版本：${controller.runtimeManifest?.runtimeVersion ?? '未知'}',
    )
    ..writeln(
      '宿主状态：'
      '${AgentChatController.hostStateLabel(controller.embeddedHostState)}',
    )
    ..writeln('本地服务：MCP ${controller.mcpRunning ? '运行中' : '未运行'} · '
        '调试 WS ${controller.debugWsRunning ? '运行中' : '未运行'}')
    ..writeln('最近错误：${controller.embeddedError ?? '无'}')
    ..writeln('更新消息：${controller.runtimeUpdateMessage ?? '无'}')
    ..writeln('动作错误：${controller.actionError ?? '无'}')
    ..writeln('—— 最近运行日志（${recent.length} 行）——');
  for (final line in runtimeLogLines(recent)) {
    buffer.writeln(line);
  }
  // 整段再经兜底脱敏：嵌入的错误/更新/动作文案可能含下载 URL、含用户名的路径。
  return LogSanitizer.instance.sanitizeText(
    buffer.toString(),
    maxBytes: _diagnosticsMaxBytes,
  );
}

/// 诊断包整段脱敏的输出上限（足够覆盖 50 行日志与头部信息）。
const int _diagnosticsMaxBytes = 512 * 1024;

/// 接入模式的中文标签。
String _agentModeLabel(AgentMode mode) => switch (mode) {
  AgentMode.off => '关闭',
  AgentMode.external => '外接 dsh',
  AgentMode.embedded => '内嵌 dsh',
};

/// 相对时间文案（用于日志入口行）。
String _relativeTimeLabel(DateTime at) {
  final diff = DateTime.now().difference(at);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
  if (diff.inDays < 1) return '${diff.inHours} 小时前';
  return '${diff.inDays} 天前';
}

/// 查看令牌后自动回遮的时长。
const Duration kTokenRevealDuration = Duration(seconds: 5);

/// 按当前形态打开 Agent 接入面板。
Future<void> showAgentIntegrationPanel(
  BuildContext context, {
  required AgentIntegrationController controller,
  required ReaderFormFactor formFactor,
}) {
  if (formFactor.isCompact) return _showCompact(context, controller);
  if (formFactor.isMedium) return _showMedium(context, controller);
  return _showExpanded(context, controller);
}

Future<void> _showCompact(
  BuildContext context,
  AgentIntegrationController controller,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      final height = MediaQuery.sizeOf(sheetContext).height * 0.88;
      return SizedBox(
        height: height,
        child: Container(
          decoration: const BoxDecoration(
            color: ShelfPalette.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          ),
          clipBehavior: Clip.antiAlias,
          child: _PanelScaffold(
            child: AgentIntegrationPanel(
              controller: controller,
              onClose: () => Navigator.of(sheetContext).pop(),
            ),
          ),
        ),
      );
    },
  );
}

Future<void> _showMedium(
  BuildContext context,
  AgentIntegrationController controller,
) {
  return showDialog<void>(
    context: context,
    barrierLabel: '关闭 Agent 接入',
    builder: (dialogContext) {
      final height = MediaQuery.sizeOf(dialogContext).height * 0.86;
      return Dialog(
        backgroundColor: ShelfPalette.surface,
        insetPadding: const EdgeInsets.all(24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: SizedBox(
            width: double.infinity,
            height: height,
            child: _PanelScaffold(
              child: AgentIntegrationPanel(
                controller: controller,
                onClose: () => Navigator.of(dialogContext).pop(),
              ),
            ),
          ),
        ),
      );
    },
  );
}

Future<void> _showExpanded(
  BuildContext context,
  AgentIntegrationController controller,
) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭 Agent 接入',
    barrierColor: Colors.black54,
    transitionDuration: ReaderMotion.medium,
    pageBuilder: (dialogContext, _, _) {
      return Material(
        color: Colors.transparent,
        child: Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: 420,
            height: double.infinity,
            decoration: const BoxDecoration(
              color: ShelfPalette.surface,
              border: Border(left: BorderSide(color: ShelfPalette.line)),
            ),
            clipBehavior: Clip.antiAlias,
            child: SafeArea(
              top: true,
              bottom: false,
              child: _PanelScaffold(
                child: AgentIntegrationPanel(
                  controller: controller,
                  onClose: () => Navigator.of(dialogContext).pop(),
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: ReaderMotion.enter,
      );
      return SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      );
    },
  );
}

/// 面板局部 [ScaffoldMessenger]：让面板内的 SnackBar 渲染在 modal 外壳内部，
/// 不被 bottom sheet / dialog / expanded 面板遮挡。
class _PanelScaffold extends StatelessWidget {
  const _PanelScaffold({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ScaffoldMessenger(
      child: Builder(
        builder: (panelContext) =>
            Scaffold(backgroundColor: Colors.transparent, body: child),
      ),
    );
  }
}

/// 打开本机伴侣说明 / 配对 / 解除绑定对话框。
///
/// 面板与可嵌入的 [SettingsAgentSection] 共用；配对与解除都交给控制器，
/// 失败说明由 [AgentIntegrationController.runtimeUpdateMessage] 提供（已脱敏，
/// 不含配对码）。配对码只存在于对话框的隐藏输入框，关闭即销毁。
Future<void> _openMobileCompanionDialog(
  BuildContext context,
  AgentIntegrationController controller,
) async {
  await showMobileCompanionDialog(
    context,
    listenable: controller,
    isPaired: () => controller.mobilePaired,
    isBusy: () => controller.updateBusy,
    onPair: (code) async {
      await controller.pairMobileRuntime(code);
      if (controller.mobilePaired) return null;
      final message = controller.runtimeUpdateMessage;
      if (message != null && message.startsWith('配对失败')) return message;
      return '配对失败：无法连接本机伴侣，请确认已在本机 Termux + Ubuntu 中启动并保持前台';
    },
    onUnpair: () async {
      // 解除绑定只清除本机保存的配对记录，不要求本机伴侣在线。
      await controller.unpairMobileRuntime();
      if (!controller.mobilePaired) return null;
      final message = controller.runtimeUpdateMessage;
      if (message != null &&
          (message.startsWith('解除配对失败') || message.startsWith('更新操作进行中'))) {
        return message;
      }
      return '解除绑定失败：请稍后重试';
    },
  );
}

/// 设置 →「Agent 与运行时」分组中可嵌入的内容。
///
/// 自上而下：接入模式卡（三档分段，切换期间锁定）→ 内嵌运行时状态卡
/// （状态徽标、版本、宿主状态、重试 / 查看日志 / 导出诊断包）→ DSH 运行日志
/// 入口行 → 首装确认入口 → 运行时更新卡 → 高级维护（默认折叠）。
/// 进入该分组不会触发下载或安装，首装必须由用户在 [DshInstallSection] 里确认
/// 「下载并安装」。关闭 / 外接模式下不显示内嵌的更新与维护区。
class SettingsAgentSection extends StatefulWidget {
  const SettingsAgentSection({
    super.key,
    required this.controller,
    this.logSaveFile,
    this.diagnosticsSaveFile,
  });

  final AgentIntegrationController controller;

  /// 日志 sheet 的导出保存实现（测试注入点）。
  final RuntimeLogSaveFile? logSaveFile;

  /// 诊断包导出保存实现（测试注入点）。
  final RuntimeLogSaveFile? diagnosticsSaveFile;

  @override
  State<SettingsAgentSection> createState() => _SettingsAgentSectionState();
}

class _SettingsAgentSectionState extends State<SettingsAgentSection> {
  AgentIntegrationController get _controller => widget.controller;

  /// 正在切换到的目标模式（切换期间锁定分段控件与其它动作）。
  AgentMode? _switchingTo;

  /// 高级维护折叠区是否展开（默认折叠）。
  bool _advancedOpen = false;

  bool _exporting = false;
  String? _maintenanceMessage;

  void _say(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: const TextStyle(color: ShelfPalette.text, fontSize: 13.5),
        ),
        backgroundColor: ShelfPalette.surfaceHighest,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _switchMode(AgentMode mode) async {
    if (_switchingTo != null || _controller.busy) return;
    if (mode == _controller.mode) return;
    setState(() => _switchingTo = mode);
    var failed = false;
    String? detail;
    try {
      await _controller.setMode(mode);
      detail = _controller.actionError ?? _controller.embeddedError;
      failed =
          _controller.mode != mode ||
          (detail != null && detail.trim().isNotEmpty);
    } catch (error) {
      failed = true;
      detail = _controller.actionError ?? '$error';
    } finally {
      if (mounted) setState(() => _switchingTo = null);
    }
    if (!mounted) return;
    if (!failed) {
      _say('已切换到「${_agentModeLabel(mode)}」');
    } else if (detail != null && detail.trim().isNotEmpty) {
      _say('切换到「${_agentModeLabel(mode)}」失败：$detail');
    } else {
      _say('切换到「${_agentModeLabel(mode)}」未生效，请稍后重试');
    }
  }

  Future<void> _openLogs() {
    return showDshRuntimeLogSheet(
      context,
      listenable: _controller,
      entries: () => _controller.runtimeLogs,
      bytes: () => _controller.runtimeLogByteCount,
      onClear: () async => _controller.clearRuntimeLogs(),
      saveFile: widget.logSaveFile,
    );
  }

  Future<void> _exportDiagnostics() async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _maintenanceMessage = null;
    });
    final text = buildDshDiagnosticsText(_controller);
    final save = widget.diagnosticsSaveFile ?? saveRuntimeLogWithPicker;
    var message = '已导出 $kDshDiagnosticsFileName（已脱敏）';
    try {
      final saved = await save(
        fileName: kDshDiagnosticsFileName,
        bytes: Uint8List.fromList(utf8.encode(text)),
        mimeType: 'text/plain',
      );
      if (saved == null) message = '已取消导出';
    } catch (_) {
      message = '导出失败，请重试';
    }
    if (!mounted) return;
    setState(() {
      _exporting = false;
      _maintenanceMessage = message;
    });
  }

  Future<void> _reinstallEngine() async {
    final condition = _controller.installCondition;
    final installed =
        (_controller.currentRuntimeVersion?.trim().isNotEmpty ?? false) ||
        condition?.status == AgentInstallStatus.installed ||
        (condition?.installedVersion?.trim().isNotEmpty ?? false);
    if (installed) {
      setState(
        () => _maintenanceMessage =
            '当前已安装的引擎层已是最新，无需重装；如需更换版本请使用更新卡更新或回退',
      );
      return;
    }
    final canInstall =
        _controller.installNeedsConfirmation || (condition?.canInstall ?? false);
    if (!canInstall || _controller.busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey<String>('settings-agent-reinstall-confirm'),
        title: const Text('重装引擎层？'),
        content: const Text('保留模型凭据、会话记录与配置，只重新安装运行时文件。'),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey<String>('settings-agent-reinstall-accept'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('重装'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _controller.confirmEmbeddedInstall();
    if (!mounted) return;
    final error = _controller.actionError ?? _controller.embeddedError;
    final installedNow =
        (_controller.currentRuntimeVersion?.trim().isNotEmpty ?? false) ||
        _controller.installCondition?.status == AgentInstallStatus.installed ||
        _controller.embeddedHostState == AgentHostState.ready;
    setState(() {
      if (error != null && error.trim().isNotEmpty) {
        _maintenanceMessage = '安装引擎层失败：$error';
      } else if (!installedNow) {
        _maintenanceMessage = '安装引擎层未完成，请稍后重试';
      } else {
        _maintenanceMessage = '已重新安装引擎层，配置与凭据保留';
      }
    });
  }

  (String, Color, bool) _statusOf(AgentIntegrationController controller) {
    final error = controller.embeddedError;
    if (controller.updateBusy) return ('更新中', ShelfPalette.accent, true);
    if (error != null) {
      final interrupted = error.contains('连接已中断');
      return (interrupted ? '连接中断' : '启动失败', ShelfPalette.danger, false);
    }
    return switch (controller.embeddedHostState) {
      AgentHostState.ready => ('已就绪', ShelfPalette.celadon, false),
      AgentHostState.starting ||
      AgentHostState.restarting ||
      AgentHostState.closing => ('启动中', ShelfPalette.accent, true),
      AgentHostState.closed => ('已关闭', ShelfPalette.faint, false),
      _ => ('已停止', ShelfPalette.faint, false),
    };
  }

  static ButtonStyle _secondaryStyle() => OutlinedButton.styleFrom(
    foregroundColor: ShelfPalette.text,
    disabledForegroundColor: ShelfPalette.faint,
    minimumSize: const Size(44, 44),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    side: const BorderSide(color: ShelfPalette.line),
    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );

  Widget _buildModeCard(AgentIntegrationController controller) {
    final locked =
        !controller.initialized || controller.busy || _switchingTo != null;
    final switchingTo = _switchingTo;
    return Container(
      key: const ValueKey<String>('settings-agent-mode-card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '接入模式',
            style: TextStyle(
              color: ShelfPalette.text,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            switch (controller.mode) {
              AgentMode.off => '已关闭：AI 助手不启动任何宿主。已安装的运行时、令牌与模型配置都保留，重新打开即可继续用。',
              AgentMode.external => '外接 dsh 使用你自己启动的 dsh；应用只连接本机回环地址上的 MCP 与调试 WS，并校验访问令牌。',
              AgentMode.embedded => '内嵌 dsh 由应用安装并管理运行时；启用后仅在本机回环地址监听 MCP 与调试 WS，并校验访问令牌。',
            },
            key: const ValueKey<String>('settings-agent-mode-note'),
            style: const TextStyle(
              color: ShelfPalette.faint,
              fontSize: 11.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 10),
          SegmentedButton<AgentMode>(
            key: const ValueKey<String>('settings-agent-mode-selector'),
            segments: const <ButtonSegment<AgentMode>>[
              ButtonSegment<AgentMode>(
                value: AgentMode.off,
                label: Text('关闭', maxLines: 1),
              ),
              ButtonSegment<AgentMode>(
                value: AgentMode.external,
                label: Text('外接 dsh', maxLines: 1),
              ),
              ButtonSegment<AgentMode>(
                value: AgentMode.embedded,
                label: Text('内嵌 dsh', maxLines: 1),
              ),
            ],
            selected: <AgentMode>{controller.mode},
            showSelectedIcon: false,
            expandedInsets: EdgeInsets.zero,
            onSelectionChanged: locked
                ? null
                : (selection) {
                    if (selection.isEmpty) return;
                    unawaited(_switchMode(selection.first));
                  },
            style: ButtonStyle(
              minimumSize: const WidgetStatePropertyAll<Size>(Size(44, 44)),
              tapTargetSize: MaterialTapTargetSize.padded,
              backgroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return ShelfPalette.bgDeep;
                }
                return states.contains(WidgetState.selected)
                    ? ShelfPalette.accent
                    : ShelfPalette.bgDeep;
              }),
              foregroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return ShelfPalette.faint;
                }
                return states.contains(WidgetState.selected)
                    ? ShelfPalette.onAccent
                    : ShelfPalette.text;
              }),
              side: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return BorderSide(
                    color: states.contains(WidgetState.selected)
                        ? ShelfPalette.faint.withValues(alpha: 0.55)
                        : ShelfPalette.line,
                  );
                }
                return const BorderSide(color: ShelfPalette.line);
              }),
              textStyle: const WidgetStatePropertyAll<TextStyle>(
                TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              shape: WidgetStatePropertyAll<OutlinedBorder>(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              ),
            ),
          ),
          if (switchingTo != null) ...[
            const SizedBox(height: 10),
            Semantics(
              liveRegion: true,
              child: Row(
                key: const ValueKey<String>('settings-agent-mode-switching'),
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: ShelfPalette.accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '正在切换到${_agentModeLabel(switchingTo)}：先停止当前宿主，再启动新的宿主。'
                      '切换期间其它操作暂时锁定。',
                      style: const TextStyle(
                        color: ShelfPalette.muted,
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildKeyValue(String label, String value, {String? key}) {
    return Padding(
      key: key == null ? null : ValueKey<String>(key),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(color: ShelfPalette.faint, fontSize: 12),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(color: ShelfPalette.text, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  /// 上次退出文案：退出码（信号）· 非预期/预期停止 · 时间。
  static String _embeddedExitText(EmbeddedHostExitInfo exit) {
    final code = exit.exitCode;
    final codeText = code == null ? '退出码未知' : '退出码 $code';
    final signal = exit.signal;
    final codeWithSignal = (signal == null || signal.isEmpty)
        ? codeText
        : '$codeText（$signal）';
    final at = exit.at.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    final time =
        '${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
    return '$codeWithSignal · ${exit.unexpected ? '非预期' : '预期停止'} · $time';
  }

  /// 自动重启文案：10 分钟内第 N 次 · X 秒后重试 / 已达上限等待手动重试。
  static String _embeddedAutoRestartText(
    AgentIntegrationController controller,
  ) {
    final attempts = controller.embeddedRestartAttempts;
    final window = controller.embeddedRestartWindow;
    final windowText = window.inMinutes >= 1
        ? '${window.inMinutes} 分钟'
        : '${window.inSeconds} 秒';
    final buffer = StringBuffer('$windowText内第 $attempts 次');
    final nextRetryAt = controller.embeddedNextRetryAt;
    if (nextRetryAt != null) {
      final remainingMs = nextRetryAt.difference(DateTime.now()).inMilliseconds;
      final seconds = remainingMs <= 0 ? 0 : (remainingMs + 999) ~/ 1000;
      buffer.write(' · $seconds 秒后重试');
    } else if (controller.embeddedAutoRestartExhausted) {
      buffer.write(' · 已达上限，等待手动重试');
    }
    return buffer.toString();
  }

  Widget _buildStatusCard(AgentIntegrationController controller) {
    final status = _statusOf(controller);
    final error = controller.embeddedError;
    final busy = controller.busy || controller.updateBusy;
    final version =
        controller.currentRuntimeVersion ??
        controller.installCondition?.installedVersion;
    return Container(
      key: const ValueKey<String>('settings-agent-status-card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '内嵌 Agent 运行时',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Semantics(
                liveRegion: true,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: ShelfPalette.bgDeep,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: status.$2.withValues(alpha: 0.55),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (status.$3) ...[
                        const SizedBox(
                          width: 10,
                          height: 10,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: ShelfPalette.accent,
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Text(
                        status.$1,
                        key: const ValueKey<String>(
                          'settings-agent-status-label',
                        ),
                        style: TextStyle(
                          color: status.$2,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _buildKeyValue(
            '已安装版本',
            (version?.trim().isEmpty ?? true) ? '未知' : version!.trim(),
            key: 'settings-agent-installed-version',
          ),
          _buildKeyValue(
            '宿主状态',
            AgentChatController.hostStateLabel(controller.embeddedHostState),
            key: 'settings-agent-host-state',
          ),
          if (controller.embeddedLastExit != null)
            _buildKeyValue(
              '上次退出',
              _embeddedExitText(controller.embeddedLastExit!),
              key: 'settings-agent-last-exit',
            ),
          if (controller.embeddedRestartAttempts > 0 ||
              controller.embeddedNextRetryAt != null)
            _buildKeyValue(
              '自动重启',
              _embeddedAutoRestartText(controller),
              key: 'settings-agent-auto-restart',
            ),
          if (error != null) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: ShelfPalette.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                error,
                key: const ValueKey<String>('settings-agent-error'),
                style: const TextStyle(
                  color: ShelfPalette.danger,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const ValueKey<String>('settings-agent-retry-button'),
                onPressed: busy
                    ? null
                    : () => unawaited(_controller.retryEmbedded()),
                style: FilledButton.styleFrom(
                  backgroundColor: ShelfPalette.accent,
                  foregroundColor: ShelfPalette.onAccent,
                  disabledBackgroundColor: ShelfPalette.bgDeep,
                  disabledForegroundColor: ShelfPalette.faint,
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重试启动'),
              ),
              OutlinedButton.icon(
                key: const ValueKey<String>('settings-agent-open-log-button'),
                onPressed: () => unawaited(_openLogs()),
                style: _secondaryStyle(),
                icon: const Icon(Icons.receipt_long_outlined, size: 16),
                label: const Text('查看日志'),
              ),
              OutlinedButton.icon(
                key: const ValueKey<String>(
                  'settings-agent-export-diagnostics-button',
                ),
                onPressed: _exporting
                    ? null
                    : () => unawaited(_exportDiagnostics()),
                style: _secondaryStyle(),
                icon: const Icon(Icons.download_outlined, size: 16),
                label: const Text('导出诊断包'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildExternalCard(AgentIntegrationController controller) {
    final connected = controller.mcpRunning && controller.debugWsRunning;
    final error = controller.mcpError ?? controller.debugWsError;
    final (String label, Color color) = connected
        ? ('已连接', ShelfPalette.celadon)
        : (error != null ? '连接失败' : '连接中', ShelfPalette.danger);
    return Container(
      key: const ValueKey<String>('settings-agent-external-card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '外接 dsh 连接',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: ShelfPalette.bgDeep,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: color.withValues(alpha: 0.55)),
                ),
                child: Text(
                  label,
                  key: const ValueKey<String>('settings-agent-external-label'),
                  style: TextStyle(
                    color: color,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _buildKeyValue('MCP 地址', controller.mcpEndpoint),
          _buildKeyValue('调试 WS', controller.debugWsEndpoint),
          if (error != null) ...[
            const SizedBox(height: 6),
            Text(
              error,
              style: const TextStyle(
                color: ShelfPalette.danger,
                fontSize: 12,
                height: 1.45,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                key: const ValueKey<String>('settings-agent-external-retry'),
                onPressed: controller.busy
                    ? null
                    : () => unawaited(_controller.retry()),
                style: _secondaryStyle(),
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重试连接'),
              ),
              OutlinedButton.icon(
                key: const ValueKey<String>('settings-agent-external-log'),
                onPressed: () => unawaited(_openLogs()),
                style: _secondaryStyle(),
                icon: const Icon(Icons.receipt_long_outlined, size: 16),
                label: const Text('查看日志'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLogRow(AgentIntegrationController controller) {
    final entries = controller.runtimeLogs;
    final meta = entries.isEmpty
        ? '暂无日志 · 已脱敏'
        : '${entries.length} 行 · '
              '${formatRuntimeBytes(controller.runtimeLogByteCount)}'
              ' · 已脱敏 · ${_relativeTimeLabel(entries.last.at)}更新';
    return Container(
      key: const ValueKey<String>('settings-agent-log-row'),
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'DSH 运行日志',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  meta,
                  key: const ValueKey<String>('settings-agent-log-row-meta'),
                  style: const TextStyle(
                    color: ShelfPalette.muted,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          OutlinedButton(
            key: const ValueKey<String>('settings-agent-log-row-open'),
            onPressed: () => unawaited(_openLogs()),
            style: _secondaryStyle(),
            child: const Text('查看'),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancedItem({
    required String priority,
    required String title,
    required String description,
    required String actionLabel,
    required String buttonKey,
    VoidCallback? onPressed,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: ShelfPalette.bgDeep,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: ShelfPalette.line),
            ),
            child: Text(
              priority,
              style: const TextStyle(
                color: ShelfPalette.muted,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  description,
                  style: const TextStyle(
                    color: ShelfPalette.muted,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          OutlinedButton(
            key: ValueKey<String>(buttonKey),
            onPressed: onPressed,
            style: _secondaryStyle(),
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvanced(AgentIntegrationController controller) {
    final condition = controller.installCondition;
    final installed =
        (controller.currentRuntimeVersion?.trim().isNotEmpty ?? false) ||
        condition?.status == AgentInstallStatus.installed ||
        (condition?.installedVersion?.trim().isNotEmpty ?? false);
    final canReinstall =
        !installed &&
        (controller.installNeedsConfirmation || (condition?.canInstall ?? false));
    return Container(
      key: const ValueKey<String>('settings-agent-advanced'),
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey<String>('settings-agent-advanced-toggle'),
            onTap: () => setState(() => _advancedOpen = !_advancedOpen),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '高级维护',
                      style: TextStyle(
                        color: ShelfPalette.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    _advancedOpen ? '收起' : '展开',
                    style: const TextStyle(
                      color: ShelfPalette.muted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_advancedOpen) ...[
            const Divider(height: 1, thickness: 1, color: ShelfPalette.line),
            _buildAdvancedItem(
              priority: 'P0',
              title: '导出诊断包（脱敏文本）',
              description: '包含版本、宿主状态、最近错误与最近运行日志；不含访问令牌、'
                  'API Key 与书源内容。反馈问题时附上它。',
              actionLabel: '导出',
              buttonKey: 'settings-agent-advanced-diagnostics',
              onPressed: _exporting
                  ? null
                  : () => unawaited(_exportDiagnostics()),
            ),
            const Divider(height: 1, thickness: 1, color: ShelfPalette.line),
            _buildAdvancedItem(
              priority: 'P0',
              title: '仅重装引擎层',
              description: installed
                  ? '当前引擎层已安装且为最新，无需重装；如需更换版本请使用更新卡更新或回退到上一版本。'
                  : (canReinstall
                        ? '尚未安装运行时：保留模型凭据、会话记录与配置，只安装运行时文件。'
                        : '当前没有可用的独立安装/重装入口；可先在更新卡回退到上一版本。'),
              actionLabel: '重装',
              buttonKey: 'settings-agent-advanced-reinstall',
              onPressed: canReinstall && !controller.busy
                  ? () => unawaited(_reinstallEngine())
                  : null,
            ),
            const Divider(height: 1, thickness: 1, color: ShelfPalette.line),
            _buildAdvancedItem(
              priority: 'P1',
              title: '清理运行时缓存',
              description: '暂未接入安全的缓存清理入口，本轮不可用。',
              actionLabel: '清理',
              buttonKey: 'settings-agent-advanced-cache',
            ),
            const Divider(height: 1, thickness: 1, color: ShelfPalette.line),
            _buildAdvancedItem(
              priority: 'P1',
              title: '重置 Agent 配置',
              description: '暂未接入安全的配置重置入口，本轮不可用。',
              actionLabel: '重置',
              buttonKey: 'settings-agent-advanced-reset',
            ),
            if (_maintenanceMessage != null)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 6),
                  child: Text(
                    _maintenanceMessage!,
                    key: const ValueKey<String>(
                      'settings-agent-maintenance-message',
                    ),
                    style: const TextStyle(
                      color: ShelfPalette.celadon,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final controller = _controller;
        final embedded = controller.mode == AgentMode.embedded;
        final external = controller.mode == AgentMode.external;
        return Column(
          key: const ValueKey<String>('settings-agent-section'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildModeCard(controller),
            const SizedBox(height: 14),
            if (!embedded) ...[
              const Text(
                '切到内嵌 dsh 后，这里才会显示运行时安装与更新。',
                key: ValueKey<String>('settings-agent-idle-note'),
                style: TextStyle(
                  color: ShelfPalette.muted,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 14),
            ],
            if (external) ...[
              _buildExternalCard(controller),
              const SizedBox(height: 14),
            ],
            if (embedded) ...[
              _buildStatusCard(controller),
              const SizedBox(height: 14),
              _buildLogRow(controller),
              const SizedBox(height: 14),
              DshInstallSection(controller: controller),
              const SizedBox(height: 14),
            ],
            if (controller.mobileRuntime) ...[
              MobileCompanionEntryCard(
                paired: controller.mobilePaired,
                onOpen: () =>
                    unawaited(_openMobileCompanionDialog(context, controller)),
              ),
              const SizedBox(height: 14),
            ],
            if (embedded && controller.runtimeUpdatesSupported)
              DshRuntimeUpdateSection(
                currentVersion: controller.currentRuntimeVersion,
                baselineVersion: controller.runtimeManifest?.runtimeVersion,
                availableVersion: controller.availableRuntimeVersion,
                policy: controller.runtimeUpdatePolicy,
                updateBusy: controller.updateBusy,
                updateAvailable: controller.runtimeUpdateAvailable,
                rollbackAvailable: controller.runtimeRollbackAvailable,
                actionsLocked: controller.busy,
                downloadBytes: controller.runtimeDownloadBytes,
                progress: controller.updateProgress,
                message: controller.runtimeUpdateMessage,
                androidEmbedded: controller.embeddedAndroid,
                runtimeReady:
                    controller.embeddedHostState == AgentHostState.ready,
                onCheckUpdate: controller.checkRuntimeUpdate,
                onApplyUpdate: controller.applyRuntimeUpdate,
                onRollback: controller.rollbackRuntimeUpdate,
                onPolicyChanged: controller.setRuntimeUpdatePolicy,
              ),
            if (embedded) ...[
              const SizedBox(height: 14),
              _buildAdvanced(controller),
            ],
          ],
        );
      },
    );
  }
}

/// 面板主体：可在任意外壳内复用。
class AgentIntegrationPanel extends StatefulWidget {
  const AgentIntegrationPanel({
    super.key,
    required this.controller,
    required this.onClose,
  });

  final AgentIntegrationController controller;
  final VoidCallback onClose;

  @override
  State<AgentIntegrationPanel> createState() => _AgentIntegrationPanelState();
}

class _AgentIntegrationPanelState extends State<AgentIntegrationPanel> {
  bool _mcpRevealed = false;
  bool _wsRevealed = false;
  Timer? _mcpRevealTimer;
  Timer? _wsRevealTimer;
  bool _mcpErrorExpanded = false;
  bool _wsErrorExpanded = false;

  /// 按草案 id 隔离的操作日志：每个草案只持有自己的日志，避免跨草案串记录。
  final Map<String, SourceOperationLog> _draftLogs =
      <String, SourceOperationLog>{};

  AgentIntegrationController get _controller => widget.controller;

  SourceOperationLog _logFor(String draftId) =>
      _draftLogs.putIfAbsent(draftId, SourceOperationLog.new);

  @override
  void initState() {
    super.initState();
    // 打开面板即刷新草案（首次 notify 发生在 build 之后，监听者已挂载；控制器已初始化）。
    unawaited(_controller.refreshDrafts());
  }

  @override
  void dispose() {
    _mcpRevealTimer?.cancel();
    _wsRevealTimer?.cancel();
    for (final log in _draftLogs.values) {
      log.dispose();
    }
    _draftLogs.clear();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // 交互
  // -------------------------------------------------------------------------

  void _showSnack(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: const TextStyle(color: ShelfPalette.text, fontSize: 13.5),
        ),
        backgroundColor: ShelfPalette.surfaceHighest,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _runAndToast(
    Future<void> Function() action, {
    VoidCallback? onSuccess,
  }) async {
    final beforeSeq = _controller.successSeq;
    await action();
    if (!mounted) return;
    final success = _controller.lastSuccessMessage;
    final error = _controller.actionError;
    // 错误优先于成功提示：例如轮换成功但重启失败时只提示错误。
    if (error != null) {
      _showSnack(error);
    } else if (success != null && _controller.successSeq != beforeSeq) {
      onSuccess?.call();
      _showSnack(success);
    }
  }

  /// 重置令牌显露状态并取消旧回遮计时器。
  void _resetReveal({required bool mcp}) {
    if (mcp) {
      _mcpRevealTimer?.cancel();
      _mcpRevealTimer = null;
      _mcpRevealed = false;
    } else {
      _wsRevealTimer?.cancel();
      _wsRevealTimer = null;
      _wsRevealed = false;
    }
  }

  void _toggleReveal({required bool mcp}) {
    setState(() {
      if (mcp) {
        _mcpRevealed = !_mcpRevealed;
        _mcpRevealTimer?.cancel();
        if (_mcpRevealed) {
          _mcpRevealTimer = Timer(kTokenRevealDuration, () {
            if (mounted) setState(() => _mcpRevealed = false);
          });
        }
      } else {
        _wsRevealed = !_wsRevealed;
        _wsRevealTimer?.cancel();
        if (_wsRevealed) {
          _wsRevealTimer = Timer(kTokenRevealDuration, () {
            if (mounted) setState(() => _wsRevealed = false);
          });
        }
      }
    });
  }

  Future<void> _copyToken(String token) async {
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: token));
      copied = true;
    } catch (_) {
      copied = false;
    }
    if (!mounted) return;
    _showSnack(copied ? '已复制' : '复制失败，请先查看令牌后手动复制');
  }

  Future<void> _rotate({required bool mcp}) async {
    final label = mcp ? 'MCP Token' : '调试 WS Token';
    final confirmed = await showRotateTokenDialog(context, label: label);
    if (!confirmed || !mounted) return;
    // 发起轮换前先回遮：即使轮换成功但重启失败走 error 分支，新令牌也不保持明文展示。
    setState(() => _resetReveal(mcp: mcp));
    await _runAndToast(
      () => mcp ? _controller.rotateMcpToken() : _controller.rotateWsToken(),
    );
  }

  Future<void> _confirmDraft(SourceDraft draft) async {
    BookSource? existing;
    try {
      existing = await _controller.findExistingSource(draft.bookSourceUrl);
    } catch (_) {
      // findExistingSource 已写入 actionError；读取失败时中止确认，不弹覆盖/删除确认，
      // 并在点击处给出 SnackBar 反馈（顶部状态卡在紧凑 sheet 下可能在屏外）。
      if (!mounted) return;
      _showSnack(_controller.actionError ?? '读取书源库失败，请重试');
      return;
    }
    if (!mounted) return;
    if (draft.operation == DraftOperation.upsert) {
      if (existing != null) {
        final existingName = existing.bookSourceName.trim();
        final name = existingName.isEmpty
            ? (draft.name.trim().isEmpty
                  ? draft.bookSourceUrl
                  : draft.name.trim())
            : existing.bookSourceName;
        final ok = await showOverwriteSourceDialog(
          context,
          name: name,
          url: draft.bookSourceUrl,
        );
        if (!ok || !mounted) return;
      }
    } else {
      final draftName = draft.name.trim();
      final name = draftName.isNotEmpty
          ? draftName
          : ((existing != null && existing.bookSourceName.trim().isNotEmpty)
                ? existing.bookSourceName
                : draft.bookSourceUrl);
      final ok = await showConfirmDeleteSourceDialog(
        context,
        name: name,
        url: draft.bookSourceUrl,
      );
      if (!ok || !mounted) return;
    }
    await _runAndToast(() => _controller.confirmDraft(draft));
  }

  Future<void> _cancelDraft(SourceDraft draft) async {
    final ok = await showCancelDraftDialog(context, draft: draft);
    if (!ok || !mounted) return;
    await _runAndToast(() => _controller.cancelDraft(draft.id));
  }

  Future<void> _verifyDraft(SourceDraft draft) {
    // 每次验证都写入该草案专属日志：只记固定阶段名、成败短码与阶段数量，
    // 不写入 VerificationStage.message、正文、脚本或任何身份信息。
    final log = _logFor(draft.id);
    return _runAndToast(() async {
      await log.run('书源调试', () async {
        try {
          await _controller.verifyDraft(draft.id);
        } catch (error) {
          log.note('书源调试', code: 'fail', error: error);
          rethrow;
        }
        final current = _controller.drafts.firstWhere(
          (item) => item.id == draft.id,
          orElse: () => draft,
        );
        // 只采信本轮产生的新验证快照：控制器正常返回但未产生新结果时
        // （忙碌直接返回、刷新失败或仍沿用上一轮快照）不能当作本轮成功。
        final verification = current.verification;
        final fresh =
            verification != null &&
                !identical(verification, draft.verification) &&
                (draft.verification == null ||
                    verification.checkedAt.isAfter(
                      draft.verification!.checkedAt,
                    ))
            ? verification
            : null;
        final failed =
            _controller.actionError != null ||
            current.status != DraftStatus.verified ||
            (current.lastError?.trim().isNotEmpty ?? false) ||
            fresh == null ||
            !fresh.verified ||
            fresh.stages.any((stage) => !stage.ok);
        log.note(
          '书源调试',
          code: failed ? 'fail' : 'ok',
          count: fresh?.stages.length ?? 0,
        );
        if (fresh == null) return;
        for (final stage in fresh.stages) {
          log.note(
            _verificationStageLabel(stage.stage),
            code: stage.ok ? 'ok' : 'fail',
          );
        }
      });
    });
  }

  /// 验证阶段名到固定中文标签的映射：未知阶段统一为「验证阶段」，
  /// 避免把任意字符串写入日志。
  static String _verificationStageLabel(String stage) => switch (stage) {
    'search' => '搜索',
    'explore' => '发现',
    'bookInfo' => '详情',
    'toc' => '目录',
    'content' => '正文',
    _ => '验证阶段',
  };

  /// 打开本机伴侣说明 / 配对 / 解除绑定对话框。
  ///
  /// 配对与解除都交给控制器完成；失败说明由 [AgentIntegrationController.runtimeUpdateMessage]
  /// 提供（已脱敏，不含配对码）。配对码只存在于对话框的隐藏输入框，关闭即销毁。
  Future<void> _openMobileCompanion() async {
    await _openMobileCompanionDialog(context, _controller);
  }

  // -------------------------------------------------------------------------
  // 构建
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final controller = _controller;
        return SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(controller),
              const Divider(height: 1, thickness: 1, color: ShelfPalette.line),
              Expanded(
                child: ListView(
                  // 底部留白 72：避免局部 ScaffoldMessenger 的浮动 SnackBar 盖住「确认保存」。
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 72),
                  children: [
                    _buildModeRow(controller),
                    const SizedBox(height: 14),
                    if (controller.mobileRuntime) ...[
                      MobileCompanionEntryCard(
                        paired: controller.mobilePaired,
                        onOpen: () => unawaited(_openMobileCompanion()),
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (controller.mode == AgentMode.embedded &&
                        controller.runtimeUpdatesSupported) ...[
                      DshRuntimeUpdateSection(
                        currentVersion: controller.currentRuntimeVersion,
                        baselineVersion:
                            controller.runtimeManifest?.runtimeVersion,
                        availableVersion: controller.availableRuntimeVersion,
                        policy: controller.runtimeUpdatePolicy,
                        updateBusy: controller.updateBusy,
                        updateAvailable: controller.runtimeUpdateAvailable,
                        rollbackAvailable: controller.runtimeRollbackAvailable,
                        actionsLocked: controller.busy,
                        downloadBytes: controller.runtimeDownloadBytes,
                        progress: controller.updateProgress,
                        message: controller.runtimeUpdateMessage,
                        androidEmbedded: controller.embeddedAndroid,
                        runtimeReady:
                            controller.embeddedHostState ==
                            AgentHostState.ready,
                        onCheckUpdate: controller.checkRuntimeUpdate,
                        onApplyUpdate: controller.applyRuntimeUpdate,
                        onRollback: controller.rollbackRuntimeUpdate,
                        onPolicyChanged: controller.setRuntimeUpdatePolicy,
                      ),
                      const SizedBox(height: 14),
                    ],
                    _buildStatusCard(controller),
                    const SizedBox(height: 18),
                    _buildSectionTitle('访问令牌'),
                    const SizedBox(height: 8),
                    _TokenBlock(
                      label: 'MCP Token',
                      token: controller.mcpToken,
                      revealed: _mcpRevealed,
                      busy: controller.busy,
                      onToggleReveal: () => _toggleReveal(mcp: true),
                      onCopy: () => _copyToken(controller.mcpToken),
                      onRotate: () => _rotate(mcp: true),
                    ),
                    const SizedBox(height: 10),
                    _TokenBlock(
                      label: '调试 WS Token',
                      token: controller.wsToken,
                      revealed: _wsRevealed,
                      busy: controller.busy,
                      onToggleReveal: () => _toggleReveal(mcp: false),
                      onCopy: () => _copyToken(controller.wsToken),
                      onRotate: () => _rotate(mcp: false),
                    ),
                    const SizedBox(height: 18),
                    _buildSectionTitle('书源草案'),
                    const SizedBox(height: 8),
                    ..._buildDrafts(controller),
                    ..._buildLicensesEntry(controller),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeader(AgentIntegrationController controller) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              'Agent 接入',
              style: TextStyle(
                color: ShelfPalette.text,
                fontFamilyFallback: kReaderSerifFallback,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
              ),
            ),
          ),
          if (controller.runtimeUpdateAvailable) ...[
            _buildRuntimeUpdateBadge(),
            const SizedBox(width: 2),
          ],
          IconButton(
            onPressed: controller.busy
                ? null
                : () => unawaited(controller.refreshDrafts()),
            tooltip: '刷新草案',
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: const Icon(Icons.refresh_rounded, color: ShelfPalette.muted),
          ),
          IconButton(
            onPressed: widget.onClose,
            tooltip: '关闭',
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: const Icon(Icons.close_rounded, color: ShelfPalette.muted),
          ),
        ],
      ),
    );
  }

  /// 标题旁的小标记：自动或手动检查发现新的 DSH 运行时版本时显示，
  /// 不占用配置、错误与草案区域；点开内嵌模式即可查看详情。
  Widget _buildRuntimeUpdateBadge() {
    return Tooltip(
      message: 'DSH 运行时发现新版本',
      child: Container(
        key: const ValueKey<String>('agent-runtime-update-badge'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: ShelfPalette.accent.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: ShelfPalette.accent.withValues(alpha: 0.45),
          ),
        ),
        child: const Text(
          '有新版本',
          style: TextStyle(
            color: ShelfPalette.accent,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildModeRow(AgentIntegrationController controller) {
    final locked = !controller.initialized || controller.busy;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '接入模式',
            style: TextStyle(
              color: ShelfPalette.text,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            controller.embeddedAndroid
                ? '外接 dsh 使用你自行启动的 dsh；内嵌 dsh 已内置在本 App 中。'
                      '启用后仅在本机回环地址监听 MCP 与调试 WS，并校验访问令牌。'
                : '外接 dsh 使用你自行启动的 dsh；内嵌 dsh 由应用自动安装运行时并在本机对话。'
                      '启用后仅在本机回环地址监听 MCP 与调试 WS，并校验访问令牌。',
            key: const ValueKey<String>('agent-mode-note'),
            style: const TextStyle(
              color: ShelfPalette.faint,
              fontSize: 11.5,
              height: 1.4,
            ),
          ),
          if (controller.embeddedAndroid) ...[
            const SizedBox(height: 4),
            const Text(
              'Android 本机内嵌无需另装应用：首次启用会联网从 npm 下载并校验运行时，之后可独立更新；'
              '本机模式仍需联网调用模型，模型配置（仅 DEEPSEEK_API_KEY）保存在 App 内。',
              key: ValueKey<String>('agent-android-mode-note'),
              style: TextStyle(
                color: ShelfPalette.muted,
                fontSize: 11.5,
                height: 1.45,
              ),
            ),
          ],
          const SizedBox(height: 10),
          SegmentedButton<AgentMode>(
            key: const ValueKey<String>('agent-mode-selector'),
            segments: const <ButtonSegment<AgentMode>>[
              ButtonSegment<AgentMode>(
                value: AgentMode.off,
                label: Text('关闭', maxLines: 1),
              ),
              ButtonSegment<AgentMode>(
                value: AgentMode.external,
                label: Text('外接 dsh', maxLines: 1),
              ),
              ButtonSegment<AgentMode>(
                value: AgentMode.embedded,
                label: Text('内嵌 dsh', maxLines: 1),
              ),
            ],
            selected: <AgentMode>{controller.mode},
            showSelectedIcon: false,
            expandedInsets: EdgeInsets.zero,
            onSelectionChanged: locked
                ? null
                : (selection) {
                    if (selection.isEmpty) return;
                    final mode = selection.first;
                    if (mode == controller.mode) return;
                    unawaited(_runAndToast(() => controller.setMode(mode)));
                  },
            style: ButtonStyle(
              minimumSize: const WidgetStatePropertyAll<Size>(Size(44, 44)),
              tapTargetSize: MaterialTapTargetSize.padded,
              backgroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return ShelfPalette.bgDeep;
                }
                return states.contains(WidgetState.selected)
                    ? ShelfPalette.accent
                    : ShelfPalette.bgDeep;
              }),
              foregroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return ShelfPalette.faint;
                }
                return states.contains(WidgetState.selected)
                    ? ShelfPalette.onAccent
                    : ShelfPalette.text;
              }),
              side: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return BorderSide(
                    color: states.contains(WidgetState.selected)
                        ? ShelfPalette.faint.withValues(alpha: 0.55)
                        : ShelfPalette.line,
                  );
                }
                return const BorderSide(color: ShelfPalette.line);
              }),
              textStyle: const WidgetStatePropertyAll<TextStyle>(
                TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              shape: WidgetStatePropertyAll<OutlinedBorder>(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              ),
            ),
          ),
          if (controller.mode == AgentMode.embedded) ...[
            const SizedBox(height: 12),
            _buildEmbeddedStatus(controller),
            ..._buildInstallSection(controller),
          ],
        ],
      ),
    );
  }

  /// 首装确认入口：仅在已检查出可安装、或当前平台不支持时出现。
  ///
  /// 进入面板或切换模式都不触发下载；用户在 [DshInstallSection] 中点击
  /// 「下载并安装」并确认后才走 [AgentIntegrationController.confirmEmbeddedInstall]。
  /// 安装进度与错误仍由 [_buildEmbeddedStatus] 呈现，这里不重复展示。
  List<Widget> _buildInstallSection(AgentIntegrationController controller) {
    final condition = controller.installCondition;
    final canInstall =
        controller.installNeedsConfirmation || (condition?.canInstall ?? false);
    final unsupported =
        condition?.status == AgentInstallStatus.unsupportedPlatform;
    if (!canInstall && !unsupported) return const <Widget>[];
    return [
      const SizedBox(height: 10),
      DshInstallSection(
        controller: controller,
        showProgress: false,
        showError: false,
      ),
    ];
  }

  /// 内嵌 dsh 状态行：宿主状态、运行时安装进度、错误与重试。
  Widget _buildEmbeddedStatus(AgentIntegrationController controller) {
    final progress = controller.runtimeInstallProgress;
    final error = controller.embeddedError;
    final state = controller.embeddedHostState;
    final (String stateLabel, Color stateColor) = switch (state) {
      AgentHostState.ready => (
        AgentChatController.hostStateLabel(state),
        ShelfPalette.celadon,
      ),
      AgentHostState.starting ||
      AgentHostState.restarting ||
      AgentHostState.closing => (
        AgentChatController.hostStateLabel(state),
        ShelfPalette.accent,
      ),
      AgentHostState.closed => (
        AgentChatController.hostStateLabel(state),
        ShelfPalette.danger,
      ),
      _ => (
        error != null ? '错误' : AgentChatController.hostStateLabel(state),
        error != null ? ShelfPalette.danger : ShelfPalette.faint,
      ),
    };
    final androidEmbedded = controller.embeddedAndroid;
    final progressText = _embeddedProgressText(
      progress,
      androidEmbedded: androidEmbedded,
    );
    // Android 本机安装/下载/校验失败时明确为「重试安装」，其余失败仍为「重试」。
    final installError =
        error != null &&
        (error.contains('安装') || error.contains('下载') || error.contains('校验'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '内嵌 dsh',
                style: TextStyle(
                  color: ShelfPalette.text,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: ShelfPalette.bgDeep,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: stateColor.withValues(alpha: 0.55)),
              ),
              child: Text(
                stateLabel,
                key: const ValueKey<String>('embedded-state-label'),
                style: TextStyle(
                  color: stateColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        if (progress != null) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              key: const ValueKey<String>('embedded-install-progress'),
              value: progress.fraction,
              minHeight: 6,
              backgroundColor: ShelfPalette.bgDeep,
              color: ShelfPalette.accent,
            ),
          ),
          if (progressText != null) ...[
            const SizedBox(height: 6),
            Text(
              progressText,
              key: const ValueKey<String>('embedded-install-progress-text'),
              style: const TextStyle(
                color: ShelfPalette.muted,
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
          ],
        ],
        if (error != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.fromLTRB(10, 4, 4, 6),
            decoration: BoxDecoration(
              color: ShelfPalette.danger.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  error,
                  key: const ValueKey<String>('embedded-error-text'),
                  style: const TextStyle(
                    color: ShelfPalette.danger,
                    fontSize: 12,
                    height: 1.45,
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey<String>('embedded-retry'),
                  onPressed: controller.busy
                      ? null
                      : () => unawaited(_runAndToast(controller.retryEmbedded)),
                  style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(androidEmbedded && installError ? '重试安装' : '重试'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// 安装进度文案：阶段说明 + 百分比 + 已下载字节（总量已知且大于 0 时）。
  ///
  /// 进度未知（fraction 为 null）时不显示百分比，由不定进度条表达；
  /// 总大小未知（null/0）时不显示字节，避免出现「0 B」。
  static String? _embeddedProgressText(
    AgentRuntimeInstallProgress? progress, {
    bool androidEmbedded = false,
  }) {
    if (progress == null) return null;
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
    if (progress.phase == AgentRuntimeInstallPhase.downloading &&
        received != null &&
        total != null &&
        total > 0) {
      bytes =
          '已下载 ${formatRuntimeBytes(received)} / ${formatRuntimeBytes(total)}';
    }
    final parts = <String>[
      message.isEmpty ? phaseLabel : message,
      ?percent,
      ?bytes,
    ];
    return parts.join(' · ');
  }

  Widget _buildStatusCard(AgentIntegrationController controller) {
    final mcpStatus = _statusOf(
      enabled: controller.enabled,
      running: controller.mcpRunning,
      error: controller.mcpError,
    );
    final wsStatus = _statusOf(
      enabled: controller.enabled,
      running: controller.debugWsRunning,
      error: controller.debugWsError,
    );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ServiceRow(
            name: 'MCP',
            endpoint: controller.mcpEndpoint,
            statusLabel: mcpStatus.$1,
            statusColor: mcpStatus.$2,
            error: controller.mcpError,
            errorExpanded: _mcpErrorExpanded,
            onToggleError: () =>
                setState(() => _mcpErrorExpanded = !_mcpErrorExpanded),
            onRetry: controller.enabled && !controller.busy
                ? () => unawaited(_runAndToast(controller.retry))
                : null,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, thickness: 1, color: ShelfPalette.line),
          ),
          _ServiceRow(
            name: '调试 WS',
            endpoint: controller.debugWsEndpoint,
            statusLabel: wsStatus.$1,
            statusColor: wsStatus.$2,
            error: controller.debugWsError,
            errorExpanded: _wsErrorExpanded,
            onToggleError: () =>
                setState(() => _wsErrorExpanded = !_wsErrorExpanded),
            onRetry: controller.enabled && !controller.busy
                ? () => unawaited(_runAndToast(controller.retry))
                : null,
          ),
          if (controller.actionError != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 4, 4, 6),
              decoration: BoxDecoration(
                color: ShelfPalette.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          controller.actionError!,
                          style: const TextStyle(
                            color: ShelfPalette.danger,
                            fontSize: 12,
                            height: 1.45,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: controller.clearActionError,
                        tooltip: '关闭提示',
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: ShelfPalette.danger,
                        ),
                      ),
                    ],
                  ),
                  if (_canRetry(controller))
                    Padding(
                      padding: const EdgeInsets.only(left: 2, bottom: 2),
                      child: TextButton.icon(
                        onPressed: () =>
                            unawaited(_runAndToast(controller.retry)),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(44, 44),
                        ),
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('重试'),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 出错且服务可能未正常运行时提供「重试」（复用 [AgentIntegrationController.retry]）。
  static bool _canRetry(AgentIntegrationController controller) {
    if (!controller.enabled || controller.busy) return false;
    return !controller.mcpRunning ||
        !controller.debugWsRunning ||
        controller.mcpError != null ||
        controller.debugWsError != null;
  }

  static (String, Color) _statusOf({
    required bool enabled,
    required bool running,
    required String? error,
  }) {
    if (!enabled) return ('已停止', ShelfPalette.faint);
    if (running) return ('运行中', ShelfPalette.celadon);
    if (error != null) return ('错误', ShelfPalette.danger);
    return ('已停止', ShelfPalette.faint);
  }

  Widget _buildSectionTitle(String text) {
    return Text(
      text,
      style: const TextStyle(
        color: ShelfPalette.faint,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.6,
      ),
    );
  }

  /// 滚动区底部「组件来源与开源许可」入口：Android 单 APK 内嵌后端即可见
  /// （无需先安装 dsh）；Windows 桌面内嵌运行时显示 PyPI 来源与官方地址。
  List<Widget> _buildLicensesEntry(AgentIntegrationController controller) {
    final androidEmbedded = showAndroidDshLicensesEntry(
      embeddedAndroid: controller.embeddedAndroid,
    );
    final windowsDesktop = showWindowsDshLicensesEntry(
      embeddedAndroid: controller.embeddedAndroid,
      runtimeUpdatesSupported: controller.runtimeUpdatesSupported,
      mobileRuntime: controller.mobileRuntime,
    );
    if (!androidEmbedded && !windowsDesktop) return const <Widget>[];
    return [
      const SizedBox(height: 18),
      DshLicensesEntryCard(
        androidEmbedded: androidEmbedded,
        windowsDesktop: windowsDesktop,
        onOpen: () => _openDshLicenses(
          androidEmbedded: androidEmbedded,
          windowsDesktop: windowsDesktop,
        ),
      ),
    ];
  }

  void _openDshLicenses({
    required bool androidEmbedded,
    required bool windowsDesktop,
  }) {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DshLicensesPage(
            androidEmbedded: androidEmbedded,
            windowsDesktop: windowsDesktop,
          ),
        ),
      ),
    );
  }

  List<Widget> _buildDrafts(AgentIntegrationController controller) {
    final drafts = controller.drafts;
    if (drafts.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            '暂无草案。让 dsh Agent 通过 MCP 创建或调试书源后，在此确认保存。',
            style: TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12.5,
              height: 1.6,
            ),
          ),
        ),
      ];
    }
    return [
      for (final draft in drafts) ...[
        DraftCard(
          controller: controller,
          draft: draft,
          log: _logFor(draft.id),
          onConfirm: () => unawaited(_confirmDraft(draft)),
          onVerify: () => unawaited(_verifyDraft(draft)),
          onCancel: () => unawaited(_cancelDraft(draft)),
        ),
        const SizedBox(height: 10),
      ],
    ];
  }
}

class _ServiceRow extends StatelessWidget {
  const _ServiceRow({
    required this.name,
    required this.endpoint,
    required this.statusLabel,
    required this.statusColor,
    required this.error,
    required this.errorExpanded,
    required this.onToggleError,
    required this.onRetry,
  });

  final String name;
  final String endpoint;
  final String statusLabel;
  final Color statusColor;
  final String? error;
  final bool errorExpanded;
  final VoidCallback onToggleError;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                name,
                style: const TextStyle(
                  color: ShelfPalette.text,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                // 实色深底：避免半透明叠底，药丸小字对比度在 faint/celadon/danger 下均 ≥4.5:1。
                color: ShelfPalette.bgDeep,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: statusColor.withValues(alpha: 0.55)),
              ),
              child: Text(
                statusLabel,
                style: TextStyle(
                  color: statusColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        SelectableText(
          endpoint,
          style: const TextStyle(
            color: ShelfPalette.muted,
            fontSize: 12,
            fontFamily: 'monospace',
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: onToggleError,
                style: TextButton.styleFrom(
                  foregroundColor: ShelfPalette.danger,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(44, 44),
                ),
                child: Text(errorExpanded ? '收起错误' : '展开错误'),
              ),
              if (onRetry != null)
                TextButton(
                  onPressed: onRetry,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(44, 44),
                  ),
                  child: const Text('重试'),
                ),
            ],
          ),
          if (errorExpanded)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ShelfPalette.bgDeep,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ShelfPalette.line),
              ),
              child: SelectableText(
                error!,
                style: const TextStyle(
                  color: ShelfPalette.danger,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _TokenBlock extends StatelessWidget {
  const _TokenBlock({
    required this.label,
    required this.token,
    required this.revealed,
    required this.busy,
    required this.onToggleReveal,
    required this.onCopy,
    required this.onRotate,
  });

  final String label;
  final String token;
  final bool revealed;
  final bool busy;
  final VoidCallback onToggleReveal;
  final VoidCallback onCopy;
  final VoidCallback onRotate;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: ShelfPalette.bgDeep,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: ShelfPalette.line),
            ),
            child: revealed
                ? SelectableText(
                    token,
                    key: ValueKey<String>('token-value-$label'),
                    style: const TextStyle(
                      color: ShelfPalette.text,
                      fontSize: 12,
                      fontFamily: 'monospace',
                    ),
                  )
                : Text(
                    kTokenMask,
                    key: ValueKey<String>('token-mask-$label'),
                    style: const TextStyle(
                      color: ShelfPalette.muted,
                      fontSize: 13,
                      letterSpacing: 1.5,
                      fontFamily: 'monospace',
                    ),
                  ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            children: [
              TextButton(
                onPressed: onToggleReveal,
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: Text(revealed ? '隐藏' : '查看'),
              ),
              TextButton(
                onPressed: onCopy,
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: const Text('复制'),
              ),
              TextButton(
                onPressed: busy ? null : onRotate,
                style: TextButton.styleFrom(
                  foregroundColor: ShelfPalette.celadon,
                  minimumSize: const Size(44, 44),
                ),
                child: const Text('轮换'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
