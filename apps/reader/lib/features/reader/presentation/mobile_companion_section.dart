/// Android 本机伴侣（实验性）：入口卡片与配对 / 解除绑定对话框。
///
/// Android 暂无官方原生发行包，dsh 运行时需由本机 Termux + Ubuntu 下的
/// `scripts/dsh/mobile_bridge.py` 提供，并与可信环境配对。配对码只在对话框
/// 内隐藏输入、不回显、不记录，关闭后即销毁。
///
/// "已保存配对"只表示本机保存了配对记录，不代表本机伴侣当前正在运行或能够
/// 连接；解除绑定只清除本机保存的记录，伴侣未运行 / 离线时也能操作。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'reader_theme.dart';

/// 本机伴侣入口卡片：展示绑定状态，点击后由外部打开配对对话框。
class MobileCompanionEntryCard extends StatelessWidget {
  const MobileCompanionEntryCard({
    super.key,
    required this.paired,
    required this.onOpen,
  });

  /// 本机是否已保存与本机伴侣的配对记录（不代表伴侣当前在线或能够连接）。
  final bool paired;

  /// 打开配对 / 解除绑定对话框。
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final (String statusLabel, Color statusColor) = paired
        ? ('已保存配对', ShelfPalette.celadon)
        : ('未配对', ShelfPalette.faint);
    return Container(
      key: const ValueKey<String>('mobile-companion-entry'),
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
                  '本机伴侣（实验性）',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              _CompanionPill(
                key: const ValueKey<String>('mobile-companion-entry-status'),
                label: statusLabel,
                color: statusColor,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            paired
                ? '本机已保存配对记录，但不代表本机伴侣正在运行或能够连接。内嵌 dsh 需要伴侣在前台运行；可随时解除绑定后重新配对。'
                : 'Android 暂无官方原生发行包。通过本机 Termux + Ubuntu 运行 dsh 运行时，需要与可信环境配对。',
            key: const ValueKey<String>('mobile-companion-entry-summary'),
            style: const TextStyle(
              color: ShelfPalette.faint,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey<String>('mobile-companion-open-button'),
              onPressed: onOpen,
              style: OutlinedButton.styleFrom(
                foregroundColor: ShelfPalette.text,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                side: const BorderSide(color: ShelfPalette.line),
                textStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.phonelink_lock_rounded, size: 16),
              label: Text(paired ? '管理与解除绑定' : '查看说明并配对'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 打开本机伴侣对话框。
///
/// [listenable] 变化时重建对话框内容（绑定状态 / 忙碌状态）；回调由外部
/// （面板 / 测试）提供：成功返回 null，失败返回可展示的错误说明。
Future<void> showMobileCompanionDialog(
  BuildContext context, {
  required Listenable listenable,
  required bool Function() isPaired,
  required bool Function() isBusy,
  required Future<String?> Function(String code) onPair,
  required Future<String?> Function() onUnpair,
}) {
  return showDialog<void>(
    context: context,
    barrierLabel: '关闭本机伴侣',
    builder: (dialogContext) => ListenableBuilder(
      listenable: listenable,
      builder: (_, _) => MobileCompanionDialog(
        paired: isPaired(),
        busy: isBusy(),
        onPair: onPair,
        onUnpair: onUnpair,
      ),
    ),
  );
}

/// 本机伴侣说明与配对对话框。
class MobileCompanionDialog extends StatefulWidget {
  const MobileCompanionDialog({
    super.key,
    required this.paired,
    required this.busy,
    required this.onPair,
    required this.onUnpair,
  });

  /// 本机是否已保存配对记录（不代表本机伴侣当前在线或能够连接）。
  final bool paired;

  /// 外部忙碌状态（例如运行时更新进行中）；只禁用动作，不隐藏说明。
  final bool busy;

  /// 提交配对码：成功返回 null，失败返回可展示的错误说明。
  final Future<String?> Function(String code) onPair;

  /// 解除绑定：成功返回 null，失败返回可展示的错误说明。
  final Future<String?> Function() onUnpair;

  @override
  State<MobileCompanionDialog> createState() => _MobileCompanionDialogState();
}

class _MobileCompanionDialogState extends State<MobileCompanionDialog> {
  final TextEditingController _codeController = TextEditingController();
  String? _error;
  bool _pairing = false;
  bool _unpairing = false;

  bool get _working => _pairing || _unpairing || widget.busy;

  @override
  void dispose() {
    // 关闭即销毁配对码：先清空缓冲再释放控制器，不留在内存或任何状态里。
    _codeController.clear();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _submitPair() async {
    if (_working) return;
    final code = _codeController.text.trim();
    if (code.isEmpty) {
      setState(() => _error = '请输入配对码');
      return;
    }
    setState(() {
      _pairing = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onPair(code);
    } catch (_) {
      error = '配对失败，请确认本机伴侣已在前台运行后重试';
    }
    if (!mounted) return;
    // 无论成败都立即清空输入：配对码不保留在界面或内存输入缓冲中。
    _codeController.clear();
    setState(() {
      _pairing = false;
      _error = error;
    });
  }

  Future<void> _requestUnpair() async {
    if (_working) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('解除本机伴侣绑定？'),
        content: const Text(
          '将清除本机保存的配对记录并停止内嵌 Agent。伴侣未运行或离线时也可解除；'
          '之后在本机伴侣前台运行时重新输入配对码即可恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: ShelfPalette.danger),
            child: const Text('解除绑定'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _unpairing = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onUnpair();
    } catch (_) {
      error = '解除绑定失败，请稍后重试';
    }
    if (!mounted) return;
    setState(() {
      _unpairing = false;
      _error = error;
    });
  }

  static ButtonStyle _primaryButtonStyle() => FilledButton.styleFrom(
    backgroundColor: ShelfPalette.accent,
    foregroundColor: ShelfPalette.onAccent,
    disabledBackgroundColor: ShelfPalette.bgDeep,
    disabledForegroundColor: ShelfPalette.faint,
    minimumSize: const Size(44, 44),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );

  @override
  Widget build(BuildContext context) {
    final paired = widget.paired;
    final working = _working;
    final (String statusLabel, Color statusColor) = paired
        ? ('已保存配对', ShelfPalette.celadon)
        : ('未配对', ShelfPalette.faint);
    final error = _error;
    return Dialog(
      key: const ValueKey<String>('mobile-companion-dialog'),
      backgroundColor: ShelfPalette.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 14, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '本机伴侣（实验性）',
                      style: TextStyle(
                        color: ShelfPalette.text,
                        fontFamilyFallback: kReaderSerifFallback,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey<String>(
                      'mobile-companion-close-button',
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: '关闭',
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: ShelfPalette.muted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const Text(
                    '本地配对',
                    style: TextStyle(color: ShelfPalette.faint, fontSize: 12),
                  ),
                  const SizedBox(width: 8),
                  _CompanionPill(
                    key: const ValueKey<String>('mobile-companion-status'),
                    label: statusLabel,
                    color: statusColor,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: ShelfPalette.accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: ShelfPalette.accent.withValues(alpha: 0.35),
                  ),
                ),
                child: const Text(
                  'Android 暂无官方原生发行包，本机伴侣为实验性功能；dsh 运行时需要你在本机另行启动。',
                  key: ValueKey<String>('mobile-companion-notice'),
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              for (final note in _companionNotes) ...[
                _CompanionNote(note),
                const SizedBox(height: 6),
              ],
              const SizedBox(height: 4),
              if (error != null) ...[
                Container(
                  key: const ValueKey<String>('mobile-companion-error'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: ShelfPalette.danger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    error,
                    style: const TextStyle(
                      color: ShelfPalette.danger,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              if (paired) ..._buildPaired(working) else ..._buildUnpaired(working),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildUnpaired(bool working) {
    return [
      const Text(
        '输入配对码以绑定本机伴侣：',
        style: TextStyle(
          color: ShelfPalette.text,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 8),
      TextField(
        key: const ValueKey<String>('mobile-companion-pairing-code-field'),
        controller: _codeController,
        enabled: !working,
        obscureText: true,
        enableSuggestions: false,
        autocorrect: false,
        autofillHints: const <String>[],
        keyboardType: TextInputType.visiblePassword,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => unawaited(_submitPair()),
        style: const TextStyle(
          color: ShelfPalette.text,
          fontSize: 13.5,
          letterSpacing: 1.2,
        ),
        decoration: const InputDecoration(
          labelText: '配对码',
          hintText: '输入本机伴侣提供的配对码',
          helperText: '输入时隐藏且不回显；不会记录或保存，关闭本窗口后即清除。',
          helperMaxLines: 3,
          prefixIcon: Icon(
            Icons.key_rounded,
            size: 18,
            color: ShelfPalette.faint,
          ),
        ),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            key: const ValueKey<String>('mobile-companion-pair-button'),
            onPressed: working ? null : () => unawaited(_submitPair()),
            style: _primaryButtonStyle(),
            icon: const Icon(Icons.link_rounded, size: 16),
            label: Text(_pairing ? '配对中…' : '配对'),
          ),
          TextButton(
            key: const ValueKey<String>('mobile-companion-cancel-button'),
            onPressed: () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(
              foregroundColor: ShelfPalette.muted,
              minimumSize: const Size(44, 44),
            ),
            child: const Text('关闭'),
          ),
        ],
      ),
      const SizedBox(height: 10),
      const Text(
        '解除绑定后要恢复或重新配对：在本机伴侣（Termux + Ubuntu）前台运行时，输入新的配对码即可。',
        key: ValueKey<String>('mobile-companion-repair-hint'),
        style: TextStyle(
          color: ShelfPalette.muted,
          fontSize: 12,
          height: 1.5,
        ),
      ),
    ];
  }

  List<Widget> _buildPaired(bool working) {
    return [
      const Text(
        '本机已保存与本机伴侣的配对记录。它只表示曾经配对成功，不代表本机伴侣当前正在运行或能够连接；只有本机伴侣在前台运行时，内嵌 dsh 才能连接到它。',
        key: ValueKey<String>('mobile-companion-paired-summary'),
        style: TextStyle(
          color: ShelfPalette.muted,
          fontSize: 12,
          height: 1.5,
        ),
      ),
      const SizedBox(height: 6),
      const Text(
        '伴侣已停止、配对码已失效或想更换环境时，可直接在本机解除绑定（伴侣未运行或离线时也能操作）；解除后在本机伴侣前台运行时输入新的配对码，即可重新配对恢复。',
        key: ValueKey<String>('mobile-companion-unpair-recovery-hint'),
        style: TextStyle(
          color: ShelfPalette.muted,
          fontSize: 12,
          height: 1.5,
        ),
      ),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          key: const ValueKey<String>('mobile-companion-unpair-button'),
          onPressed: working ? null : () => unawaited(_requestUnpair()),
          style: OutlinedButton.styleFrom(
            foregroundColor: ShelfPalette.danger,
            disabledForegroundColor: ShelfPalette.faint,
            minimumSize: const Size(44, 44),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            side: BorderSide(color: ShelfPalette.danger.withValues(alpha: 0.55)),
            textStyle: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: const Icon(Icons.link_off_rounded, size: 16),
          label: Text(_unpairing ? '正在解除…' : '解除绑定'),
        ),
      ),
    ];
  }
}

const List<String> _companionNotes = <String>[
  '初次使用需自行在手机上安装 Termux + Ubuntu（PRoot）并准备运行环境；应用不会代你安装。',
  '在 Termux 的 Ubuntu 中运行仓库提供的 scripts/dsh/mobile_bridge.py，使用期间请保持它在前台。完整说明见仓库文档 docs/android-dsh.md。',
  '只与可信的本机环境配对：配对后，运行时会接收模型 API Key 和本机 MCP 授权。',
  'PRoot 不隔离同一用户的数据，请勿在他人设备或不可信环境中使用。',
];

class _CompanionNote extends StatelessWidget {
  const _CompanionNote(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Icon(Icons.circle, size: 5, color: ShelfPalette.accent),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12,
              height: 1.55,
            ),
          ),
        ),
      ],
    );
  }
}

class _CompanionPill extends StatelessWidget {
  const _CompanionPill({
    super.key,
    required this.label,
    required this.color,
  });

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
