import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:legado_cross/core/services/source_operation_log.dart'
    show SourceOperationLog;

import 'reader_theme.dart';

export 'package:legado_cross/core/services/source_operation_log.dart'
    show SourceOperationLog;

/// 只查看当前日志实例提供的脱敏快照，不读取书源或触发业务操作。
class SourceLogButton extends StatelessWidget {
  const SourceLogButton({
    super.key,
    required this.log,
    this.filter,
    this.compact = false,
  });

  final SourceOperationLog log;
  final String? filter;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return IconButton(
        tooltip: '查看日志',
        onPressed: () => showSourceLogs(context, log, filter: filter),
        icon: const Icon(Icons.receipt_long_outlined),
      );
    }
    return TextButton.icon(
      onPressed: () => showSourceLogs(context, log, filter: filter),
      icon: const Icon(Icons.receipt_long_outlined, size: 18),
      label: const Text('查看日志'),
    );
  }
}

Future<void> showSourceLogs(
  BuildContext context,
  SourceOperationLog log, {
  String? filter,
}) async {
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: ModuPalette.of(context).surface,
    barrierColor: ModuPalette.dialogScrim,
    barrierLabel: '关闭日志',
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    clipBehavior: Clip.antiAlias,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.86,
      child: _SourceLogSheet(log: log, filter: filter),
    ),
  );
}

class _SourceLogSheet extends StatefulWidget {
  const _SourceLogSheet({required this.log, this.filter});

  final SourceOperationLog log;
  final String? filter;

  @override
  State<_SourceLogSheet> createState() => _SourceLogSheetState();
}

class _SourceLogSheetState extends State<_SourceLogSheet> {
  bool _showAll = false;
  bool _copying = false;
  String? _message;

  Future<void> _copy(List<String> displayedLines) async {
    if (_copying || displayedLines.isEmpty) return;
    // 在等待剪贴板前固定当前显示内容；不重新查询日志或扩大筛选范围。
    final text = displayedLines.join('\n');
    final route = ModalRoute.of(context);
    setState(() {
      _copying = true;
      _message = null;
    });
    var message = '已复制当前显示的脱敏日志';
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {
      message = '复制未完成，请选择日志文字后手动复制';
    }
    if (!mounted) return;
    // 即使面板被其它路由覆盖也要复位复制状态；提示只在当前路由展示。
    final isCurrent = (ModalRoute.of(context) ?? route)?.isCurrent == true;
    setState(() {
      _copying = false;
      if (isCurrent) _message = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final filter = widget.filter;
    final hasFilter = filter != null && filter.isNotEmpty;
    final activeFilter = hasFilter && !_showAll ? filter : null;
    return SafeArea(
      top: false,
      child: StreamBuilder<void>(
        stream: widget.log.changes,
        builder: (context, _) {
          final lines = List<String>.unmodifiable(
            widget.log.lines(filter: activeFilter),
          );
          return Scrollbar(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
              children: [
                Row(
                  children: [
                    Container(
                      width: 4,
                      height: 20,
                      decoration: BoxDecoration(
                        color: palette.accent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '操作日志',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: palette.ink,
                          fontFamilyFallback: kReaderSerifFallback,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭日志',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '仅在本地查看 · 内容已脱敏 · 不会重新发起请求',
                  style: TextStyle(color: palette.muted, height: 1.5),
                ),
                const SizedBox(height: 16),
                Text(
                  activeFilter == null ? '当前筛选：本页全部' : '当前筛选：$activeFilter',
                  style: TextStyle(color: palette.text, height: 1.5),
                ),
                if (hasFilter) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('当前筛选'),
                        selected: !_showAll,
                        onSelected: (_) => setState(() {
                          _showAll = false;
                          _message = null;
                        }),
                      ),
                      ChoiceChip(
                        label: const Text('本页全部'),
                        selected: _showAll,
                        onSelected: (_) => setState(() {
                          _showAll = true;
                          _message = null;
                        }),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${lines.length} 条',
                      style: TextStyle(color: palette.muted),
                    ),
                    TextButton.icon(
                      onPressed: () => setState(() => _message = '已刷新本地日志'),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('刷新'),
                    ),
                    TextButton.icon(
                      onPressed: lines.isEmpty || _copying
                          ? null
                          : () => _copy(lines),
                      icon: const Icon(Icons.copy_outlined, size: 18),
                      label: Text(_copying ? '正在复制…' : '复制脱敏日志'),
                    ),
                  ],
                ),
                if (_message != null)
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        _message!,
                        style: TextStyle(color: palette.green),
                      ),
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: palette.soft,
                    border: Border.all(color: palette.line),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: lines.isEmpty
                      ? Column(
                          children: [
                            Icon(
                              Icons.receipt_long_outlined,
                              size: 32,
                              color: palette.muted,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '当前未记录',
                              style: TextStyle(
                                color: palette.ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '建议先进行操作，再回来查看日志。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: palette.muted,
                                height: 1.5,
                              ),
                            ),
                          ],
                        )
                      : SelectableText(
                          lines.join('\n'),
                          style: TextStyle(
                            color: palette.text,
                            fontSize: 13,
                            height: 1.7,
                            fontFamilyFallback: kShelfSansFallback,
                          ),
                        ),
                ),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('关闭'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
