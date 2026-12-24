/// 内嵌 dsh 运行时更新区：当前版本/基线、检查更新、下载并更新、进度、
/// 回退（二次确认）与更新策略。
///
/// 只负责呈现与交互；状态与动作由外部（Agent 接入面板 / 测试）提供。
/// [DshRuntimeUpdateSection.supported] 为 false 时不占位，保持不支持更新的
/// 旧注入面板原样。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/agent_host/agent_host.dart'
    show AgentRuntimeInstallPhase, AgentRuntimeInstallProgress;
import '../../../services/agent_host/runtime_update_backend.dart'
    show RuntimeUpdatePolicy;
import 'reader_theme.dart';

/// 运行时更新包大小文案（例如 `87 MB`）。
String formatRuntimeBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const int kb = 1024;
  const int mb = 1024 * kb;
  const int gb = 1024 * mb;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) {
    final value = bytes / mb;
    return value >= 10
        ? '${value.round()} MB'
        : '${value.toStringAsFixed(1)} MB';
  }
  if (bytes >= kb) return '${(bytes / kb).ceil()} KB';
  return '$bytes B';
}

typedef _PolicyOptionData = ({
  RuntimeUpdatePolicy policy,
  String title,
  String description,
});

/// 三档更新策略的展示顺序与文案（默认档位排在最前）。
///
/// [androidEmbedded] 为 true 时使用 Android 本机表述：运行时来自 npm，
/// 下载大小随版本不同（可能未知），不写死桌面 wheel 的估算大小。
List<_PolicyOptionData> _policyOptionsFor(bool androidEmbedded) => [
  (
    policy: RuntimeUpdatePolicy.notify,
    title: '每日检查，仅提示',
    description: '默认。每天检查一次新版本；有更新时只在这里提示，不自动下载。',
  ),
  (
    policy: RuntimeUpdatePolicy.manual,
    title: '手动检查',
    description: '不自动检查；只有点击「检查更新」时才查询新版本。',
  ),
  (
    policy: RuntimeUpdatePolicy.automatic,
    title: '自动下载并更新',
    description: androidEmbedded
        ? '发现新版本后自动从 npm 下载并在空闲时切换；更新包大小随版本不同，手机流量下请注意。'
        : '发现新版本后自动下载并在空闲时切换；每次可能下载约 100 MB，手机流量下请注意。',
  ),
];

/// 回退确认对话框；返回 true 表示确认回退。
Future<bool> showDshRollbackConfirmDialog(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('回退 DSH 运行时？'),
      content: const Text('将切回上一个已安装的运行时版本；之后启动的内嵌 dsh 会使用该版本。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          style: TextButton.styleFrom(foregroundColor: ShelfPalette.danger),
          child: const Text('回退'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// 内嵌 dsh 运行时更新区。
class DshRuntimeUpdateSection extends StatefulWidget {
  const DshRuntimeUpdateSection({
    super.key,
    this.supported = true,
    this.currentVersion,
    this.baselineVersion,
    this.availableVersion,
    this.policy = RuntimeUpdatePolicy.notify,
    this.updateBusy = false,
    this.updateAvailable = false,
    this.rollbackAvailable = false,
    this.actionsLocked = false,
    this.downloadBytes,
    this.progress,
    this.message,
    this.androidEmbedded = false,
    required this.onCheckUpdate,
    required this.onApplyUpdate,
    required this.onRollback,
    required this.onPolicyChanged,
  });

  /// 当前平台/后端是否支持运行时更新；false 时整个区域不渲染。
  final bool supported;

  /// 当前生效的运行时版本（未检测到时为 null）。
  final String? currentVersion;

  /// 内置清单的基线运行时版本（无当前版本时的比较基准）。
  final String? baselineVersion;

  /// 已发现的可更新版本；无更新时为 null。
  final String? availableVersion;

  /// 更新策略（默认每日检查仅提示）。
  final RuntimeUpdatePolicy policy;

  /// 更新/检查/回退动作进行中（由控制器提供）。
  final bool updateBusy;

  /// 是否已发现可更新版本。
  final bool updateAvailable;

  /// 是否可回退到上一版本。
  final bool rollbackAvailable;

  /// 外部锁定（例如正在切换接入模式）；只禁用动作，不隐藏任何信息。
  final bool actionsLocked;

  /// 更新包下载字节数；未知时为 null。
  final int? downloadBytes;

  /// 更新进度；不在更新/下载时为 null。
  final AgentRuntimeInstallProgress? progress;

  /// 控制器给出的检查结果 / 错误说明。
  final String? message;

  /// 是否为 Android 单 APK 本机内嵌（运行时由 App 从 npm 下载并校验）；
  /// 为 true 时展示本机模式说明，不出现伴侣或桌面包大小文案。
  final bool androidEmbedded;

  final Future<void> Function() onCheckUpdate;
  final Future<void> Function() onApplyUpdate;
  final Future<void> Function() onRollback;
  final Future<void> Function(RuntimeUpdatePolicy policy) onPolicyChanged;

  @override
  State<DshRuntimeUpdateSection> createState() =>
      _DshRuntimeUpdateSectionState();
}

enum _SectionAction { check, apply, rollback, policy }

class _DshRuntimeUpdateSectionState extends State<DshRuntimeUpdateSection> {
  _SectionAction? _running;

  bool get _locked => widget.actionsLocked || widget.updateBusy;

  /// 串行执行一次动作：等待期间禁用本区所有动作，结束后恢复。
  ///
  /// 动作失败的原因由控制器经 [DshRuntimeUpdateSection.message] 呈现，
  /// 这里只恢复按钮状态，不吞掉界面。
  Future<void> _run(_SectionAction action, Future<void> Function() body) async {
    if (_locked || _running != null) return;
    setState(() => _running = action);
    try {
      await body();
    } catch (_) {
      // 说明由控制器提供；保持界面可继续操作。
    } finally {
      if (mounted) setState(() => _running = null);
    }
  }

  Future<void> _requestRollback() async {
    if (_locked || _running != null) return;
    final confirmed = await showDshRollbackConfirmDialog(context);
    if (!confirmed || !mounted) return;
    await _run(_SectionAction.rollback, widget.onRollback);
  }

  Future<void> _selectPolicy(RuntimeUpdatePolicy policy) async {
    if (policy == widget.policy) return;
    await _run(_SectionAction.policy, () => widget.onPolicyChanged(policy));
  }

  (String, Color)? _statusPill() {
    final local = switch (_running) {
      _SectionAction.check => '检查中',
      _SectionAction.apply => '更新中',
      _SectionAction.rollback => '回退中',
      _SectionAction.policy => null,
      null => null,
    };
    if (local != null) return (local, ShelfPalette.accent);
    if (widget.updateBusy) {
      return (widget.progress != null ? '更新中' : '处理中', ShelfPalette.accent);
    }
    if (widget.updateAvailable) return ('有新版本', ShelfPalette.accent);
    return null;
  }

  static String _displayVersion(String? value, {String fallback = '未知'}) {
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? fallback : trimmed;
  }

  static String _progressText(
    AgentRuntimeInstallProgress progress, {
    bool androidEmbedded = false,
  }) {
    final phaseLabel = switch (progress.phase) {
      AgentRuntimeInstallPhase.downloading =>
        androidEmbedded ? '正在从 npm 下载运行时更新' : '正在下载运行时更新',
      AgentRuntimeInstallPhase.verifyingArtifact => '正在校验更新包',
      AgentRuntimeInstallPhase.extracting => '正在解压运行时更新',
      AgentRuntimeInstallPhase.verifyingPayload => '正在校验运行时文件',
      AgentRuntimeInstallPhase.completed => '运行时更新已下载',
    };
    final message = progress.message?.trim() ?? '';
    final fraction = progress.fraction;
    // Android 更新先下载主包再装依赖，百分比仅代表主包下载，须标明。
    final mainPackageOnly = androidEmbedded &&
        progress.phase == AgentRuntimeInstallPhase.downloading;
    final percent = fraction == null
        ? null
        : '${mainPackageOnly ? '主包 ' : ''}${(fraction.clamp(0.0, 1.0) * 100).round()}%';
    String? bytes;
    final received = progress.receivedBytes;
    final total = progress.totalBytes;
    // 总量未知（0/null）时不显示字节，避免出现「0 B」；此时也只用不定进度条。
    if (progress.phase == AgentRuntimeInstallPhase.downloading &&
        received != null &&
        total != null &&
        total > 0) {
      bytes = '${formatRuntimeBytes(received)} / ${formatRuntimeBytes(total)}';
    }
    final parts = <String>[message.isEmpty ? phaseLabel : message, ?percent, ?bytes];
    return parts.join(' · ');
  }

  static ButtonStyle _secondaryButtonStyle() => OutlinedButton.styleFrom(
    foregroundColor: ShelfPalette.text,
    disabledForegroundColor: ShelfPalette.faint,
    minimumSize: const Size(44, 44),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    side: const BorderSide(color: ShelfPalette.line),
    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );

  @override
  Widget build(BuildContext context) {
    if (!widget.supported) return const SizedBox.shrink();

    final pill = _statusPill();
    final locked = _locked || _running != null;
    final available = widget.availableVersion?.trim() ?? '';
    final message = widget.message?.trim() ?? '';
    final progress = widget.progress;
    final downloadBytes = widget.downloadBytes;
    final policyOptions = _policyOptionsFor(widget.androidEmbedded);
    // 包大小未知（null 或 0）时只写「下载并更新」，不显示「0 B」或估算值；
    // 进度显示期间 downloadBytes 可能是已下载字节，不当作包大小展示。
    final applyLabel = (progress == null && downloadBytes != null && downloadBytes > 0)
        ? '下载并更新（约 ${formatRuntimeBytes(downloadBytes)}）'
        : '下载并更新';
    // 下载/校验/安装失败后仍可原地重试；Android 本机模式下明确标为「重试更新」。
    final applyFailed = message.contains('失败');
    final applyText = _running == _SectionAction.apply
        ? '正在更新…'
        : (widget.androidEmbedded && applyFailed ? '重试更新' : applyLabel);

    return Container(
      key: const ValueKey<String>('dsh-runtime-section'),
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
                  'DSH 运行时',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (pill != null)
                _StatusPill(
                  key: const ValueKey<String>('dsh-runtime-status-label'),
                  label: pill.$1,
                  color: pill.$2,
                ),
            ],
          ),
          if (widget.androidEmbedded) ...[
            const SizedBox(height: 6),
            const Text(
              'Android 本机运行时无需另装应用：首次使用会联网从 npm 下载并校验，之后可在这里独立更新。',
              key: ValueKey<String>('dsh-runtime-android-note'),
              style: TextStyle(
                color: ShelfPalette.muted,
                fontSize: 11.5,
                height: 1.45,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _VersionChip(
                key: const ValueKey<String>('dsh-runtime-current-version'),
                label: '当前',
                value: _displayVersion(widget.currentVersion),
              ),
              _VersionChip(
                key: const ValueKey<String>('dsh-runtime-baseline-version'),
                label: '基线',
                value: _displayVersion(widget.baselineVersion, fallback: '—'),
              ),
              if (available.isNotEmpty)
                _VersionChip(
                  key: const ValueKey<String>('dsh-runtime-available-version'),
                  label: '可更新至',
                  value: available,
                  highlight: true,
                ),
            ],
          ),
          if (message.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: ShelfPalette.bgDeep,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ShelfPalette.line),
              ),
              child: Text(
                message,
                key: const ValueKey<String>('dsh-runtime-message'),
                style: const TextStyle(
                  color: ShelfPalette.muted,
                  fontSize: 11.5,
                  height: 1.45,
                ),
              ),
            ),
          ],
          if (progress != null) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                key: const ValueKey<String>('dsh-runtime-update-progress'),
                value: progress.fraction,
                minHeight: 6,
                backgroundColor: ShelfPalette.bgDeep,
                color: ShelfPalette.accent,
                semanticsLabel: 'DSH 运行时更新进度',
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _progressText(progress, androidEmbedded: widget.androidEmbedded),
              key: const ValueKey<String>('dsh-runtime-update-progress-text'),
              style: const TextStyle(
                color: ShelfPalette.muted,
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const ValueKey<String>('dsh-runtime-check-button'),
                onPressed: locked
                    ? null
                    : () => unawaited(
                        _run(_SectionAction.check, widget.onCheckUpdate),
                      ),
                style: _secondaryButtonStyle(),
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: Text(_running == _SectionAction.check ? '检查中…' : '检查更新'),
              ),
              if (widget.updateAvailable)
                FilledButton(
                  key: const ValueKey<String>('dsh-runtime-apply-button'),
                  onPressed: locked
                      ? null
                      : () => unawaited(
                          _run(_SectionAction.apply, widget.onApplyUpdate),
                        ),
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
                  child: Text(applyText),
                ),
              if (widget.rollbackAvailable)
                OutlinedButton.icon(
                  key: const ValueKey<String>('dsh-runtime-rollback-button'),
                  onPressed: locked ? null : () => unawaited(_requestRollback()),
                  style: _secondaryButtonStyle(),
                  icon: const Icon(Icons.undo_rounded, size: 16),
                  label: Text(
                    _running == _SectionAction.rollback ? '正在回退…' : '回退到上一版本',
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '更新会在内嵌 dsh 空闲时切换运行时；正在回复时请先等回复结束，以免被打断。',
            key: ValueKey<String>('dsh-runtime-idle-note'),
            style: TextStyle(
              color: ShelfPalette.faint,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, thickness: 1, color: ShelfPalette.line),
          ),
          const Text(
            '更新策略',
            style: TextStyle(
              color: ShelfPalette.text,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          const Text(
            '仅影响内嵌 dsh 的运行时更新。',
            style: TextStyle(
              color: ShelfPalette.faint,
              fontSize: 11.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < policyOptions.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _PolicyOption(
              key: ValueKey<String>(
                'dsh-runtime-policy-${policyOptions[i].policy.name}',
              ),
              title: policyOptions[i].title,
              description: policyOptions[i].description,
              selected: widget.policy == policyOptions[i].policy,
              enabled: !locked,
              onTap: () => unawaited(_selectPolicy(policyOptions[i].policy)),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: ShelfPalette.bgDeep,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700),
      ),
    );
  }
}

class _VersionChip extends StatelessWidget {
  const _VersionChip({
    super.key,
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: highlight
            ? ShelfPalette.accent.withValues(alpha: 0.12)
            : ShelfPalette.bgDeep,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: highlight
              ? ShelfPalette.accent.withValues(alpha: 0.55)
              : ShelfPalette.line,
        ),
      ),
      child: Text.rich(
        TextSpan(
          style: const TextStyle(fontSize: 11.5, height: 1.35),
          children: [
            TextSpan(
              text: '$label ',
              style: const TextStyle(
                color: ShelfPalette.faint,
                fontWeight: FontWeight.w600,
              ),
            ),
            TextSpan(
              text: value,
              style: TextStyle(
                color: highlight ? ShelfPalette.accent : ShelfPalette.text,
                fontWeight: FontWeight.w700,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PolicyOption extends StatelessWidget {
  const _PolicyOption({
    super.key,
    required this.title,
    required this.description,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String title;
  final String description;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? ShelfPalette.bgDeep : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected
                ? ShelfPalette.accent.withValues(alpha: 0.7)
                : ShelfPalette.line,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 18,
                    color: selected ? ShelfPalette.accent : ShelfPalette.faint,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: enabled ? ShelfPalette.text : ShelfPalette.faint,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        description,
                        style: const TextStyle(
                          color: ShelfPalette.muted,
                          fontSize: 11.5,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
