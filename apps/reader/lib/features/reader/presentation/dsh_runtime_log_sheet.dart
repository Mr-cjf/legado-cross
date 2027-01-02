/// DSH 运行日志 sheet：查看摘要 / 原文、复制全部、导出 `.txt`、刷新与清空。
///
/// 只读取已脱敏的运行时日志（[RuntimeLogEntry]），不重新发起任何请求；
/// 复制与导出走同一份脱敏文本，sheet 内固定显示脱敏说明。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../../../services/agent_host/runtime_log.dart';
import 'dsh_runtime_update_section.dart' show formatRuntimeBytes;
import 'reader_theme.dart';

/// 日志导出保存签名（注入点，便于测试替换系统保存对话框）。
typedef RuntimeLogSaveFile = Future<Uri?> Function({
  required String fileName,
  required Uint8List bytes,
  required String mimeType,
});

/// 默认保存实现：`file_picker.saveFile`（用户取消返回 null）。
Future<Uri?> saveRuntimeLogWithPicker({
  required String fileName,
  required Uint8List bytes,
  required String mimeType,
}) {
  return FilePicker.saveFile(
    fileName: fileName,
    bytes: bytes,
    mimeType: mimeType,
    dialogTitle: '导出 DSH 运行日志',
  );
}

/// 导出的默认文件名。
const String kRuntimeLogExportFileName = 'dsh-runtime-log.txt';

/// 脱敏说明（复制与导出同样脱敏）。
const String kRuntimeLogRedactionNote =
    '已脱敏：API Key、访问令牌等密钥，以及 URL 中的用户信息与查询参数值已替换为 ***；'
    '主机、端口与文件路径保留以便排障。复制和导出的内容同样脱敏。';

/// 单条日志的展示文本：`[yyyy-MM-dd HH:mm:ss] stdout 文本`。
String formatRuntimeLogLine(RuntimeLogEntry entry) {
  final at = entry.at;
  String two(int value) => value.toString().padLeft(2, '0');
  final stamp =
      '${at.year.toString().padLeft(4, '0')}-${two(at.month)}-${two(at.day)} '
      '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  return '[$stamp] ${entry.source.name} ${entry.text}';
}

/// 全部日志行（时间升序）。
List<String> runtimeLogLines(List<RuntimeLogEntry> entries) =>
    List<String>.unmodifiable(entries.map(formatRuntimeLogLine));

/// 摘要：只保留首尾各 [head] / [tail] 行，中间以省略行代替。
List<String> summarizeRuntimeLogLines(
  List<String> lines, {
  int head = 6,
  int tail = 6,
}) {
  if (lines.length <= head + tail) return lines;
  return List<String>.unmodifiable(<String>[
    ...lines.take(head),
    '… 省略 ${lines.length - head - tail} 行 …',
    ...lines.skip(lines.length - tail),
  ]);
}

/// 保留日志的 UTF-8 文本总字节数。
int runtimeLogBytes(List<RuntimeLogEntry> entries) {
  var bytes = 0;
  for (final entry in entries) {
    bytes += utf8.encode(entry.text).length;
  }
  return bytes;
}

/// 按当前形态打开 DSH 运行日志 sheet（底部弹出，平板/桌面居中限宽）。
Future<void> showDshRuntimeLogSheet(
  BuildContext context, {
  required Listenable listenable,
  required List<RuntimeLogEntry> Function() entries,
  int Function()? bytes,
  Future<void> Function()? onClear,
  RuntimeLogSaveFile? saveFile,
}) async {
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: ShelfPalette.surface,
    barrierColor: Colors.black54,
    barrierLabel: '关闭日志',
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    clipBehavior: Clip.antiAlias,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.86,
      child: DshRuntimeLogSheet(
        listenable: listenable,
        entries: entries,
        bytes: bytes,
        onClear: onClear,
        saveFile: saveFile,
      ),
    ),
  );
}

/// DSH 运行日志 sheet 内容。
class DshRuntimeLogSheet extends StatefulWidget {
  const DshRuntimeLogSheet({
    super.key,
    required this.listenable,
    required this.entries,
    this.bytes,
    this.onClear,
    this.saveFile,
  });

  /// 日志变化的通知源（控制器）。
  final Listenable listenable;

  /// 读取当前保留日志（已脱敏）。
  final List<RuntimeLogEntry> Function() entries;

  /// 读取当前保留日志的 UTF-8 总字节数；为 null 时按 [entries] 逐条计算。
  final int Function()? bytes;

  /// 清空日志；为 null 时不提供清空动作。
  final Future<void> Function()? onClear;

  /// 导出保存实现；缺省走系统保存对话框。
  final RuntimeLogSaveFile? saveFile;

  @override
  State<DshRuntimeLogSheet> createState() => _DshRuntimeLogSheetState();
}

class _DshRuntimeLogSheetState extends State<DshRuntimeLogSheet> {
  bool _showRaw = false;
  bool _busy = false;
  String? _message;

  void _say(String message) => setState(() => _message = message);

  Future<void> _copy(List<String> lines) async {
    if (_busy || lines.isEmpty) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    var message = '已复制 ${lines.length} 行（已脱敏）';
    try {
      await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    } catch (_) {
      message = '复制未完成，请选择日志文字后手动复制';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = message;
    });
  }

  Future<void> _export(List<String> lines) async {
    if (_busy || lines.isEmpty) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    final save = widget.saveFile ?? saveRuntimeLogWithPicker;
    var message = '已导出 $kRuntimeLogExportFileName（已脱敏）';
    try {
      final saved = await save(
        fileName: kRuntimeLogExportFileName,
        bytes: Uint8List.fromList(utf8.encode(lines.join('\n'))),
        mimeType: 'text/plain',
      );
      if (saved == null) message = '已取消导出';
    } catch (_) {
      message = '导出失败，请重试';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = message;
    });
  }

  Future<void> _clear() async {
    final clear = widget.onClear;
    if (_busy || clear == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey<String>('dsh-runtime-log-clear-confirm'),
        title: const Text('清空运行日志？'),
        content: const Text('只清空本机保留的已脱敏日志，不影响正在运行的宿主。'),
        actions: [
          TextButton(
            key: const ValueKey<String>('dsh-runtime-log-clear-cancel'),
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey<String>('dsh-runtime-log-clear-accept'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: ShelfPalette.danger),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    var cleared = true;
    try {
      await clear();
    } catch (_) {
      // 清空失败不抛给界面；保留原有日志并如实提示。
      cleared = false;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (cleared) _showRaw = false;
      _message = cleared ? '已清空本机保留的运行日志' : '清空未完成，已保留原有日志，请重试';
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: widget.listenable,
        builder: (context, _) {
          final entries = widget.entries();
          final lines = runtimeLogLines(entries);
          final bytes = widget.bytes?.call() ?? runtimeLogBytes(entries);
          final empty = lines.isEmpty;
          return Column(
            key: const ValueKey<String>('dsh-runtime-log-sheet'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 8, 0),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'DSH 运行日志',
                        style: TextStyle(
                          color: ShelfPalette.text,
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          fontFamilyFallback: kReaderSerifFallback,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: ShelfPalette.bgDeep,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: ShelfPalette.line),
                      ),
                      child: const Text(
                        '已脱敏',
                        style: TextStyle(
                          color: ShelfPalette.muted,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey<String>('dsh-runtime-log-close'),
                      tooltip: '关闭日志',
                      onPressed: () => Navigator.of(context).pop(),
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
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton.icon(
                      key: const ValueKey<String>('dsh-runtime-log-refresh'),
                      onPressed: _busy
                          ? null
                          : () => _say(
                              empty ? '暂无运行日志' : '已刷新：${lines.length} 行',
                            ),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('刷新'),
                    ),
                    TextButton.icon(
                      key: const ValueKey<String>('dsh-runtime-log-copy'),
                      onPressed: _busy || empty
                          ? null
                          : () => unawaited(_copy(lines)),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                      ),
                      icon: const Icon(Icons.copy_outlined, size: 18),
                      label: const Text('复制全部'),
                    ),
                    TextButton.icon(
                      key: const ValueKey<String>('dsh-runtime-log-export'),
                      onPressed: _busy || empty
                          ? null
                          : () => unawaited(_export(lines)),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                      ),
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: const Text('导出'),
                    ),
                    if (widget.onClear != null)
                      TextButton.icon(
                        key: const ValueKey<String>('dsh-runtime-log-clear'),
                        onPressed: _busy || empty
                            ? null
                            : () => unawaited(_clear()),
                        style: TextButton.styleFrom(
                          foregroundColor: ShelfPalette.danger,
                          minimumSize: const Size(44, 44),
                        ),
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: const Text('清空'),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Text(
                  kRuntimeLogRedactionNote,
                  key: const ValueKey<String>('dsh-runtime-log-redaction-note'),
                  style: const TextStyle(
                    color: ShelfPalette.faint,
                    fontSize: 11.5,
                    height: 1.5,
                  ),
                ),
              ),
              if (_message != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: Text(
                      _message!,
                      key: const ValueKey<String>('dsh-runtime-log-message'),
                      style: const TextStyle(
                        color: ShelfPalette.celadon,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: empty
                    ? _EmptyState(
                        onRefresh: () => _say('暂无运行日志'),
                      )
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '共 ${lines.length} 行 · '
                                  '${formatRuntimeBytes(bytes)}'
                                  '（只保留最近 '
                                  '${RuntimeLogBuffer.defaultMaxEntries} 行 / '
                                  '${formatRuntimeBytes(RuntimeLogBuffer.defaultMaxBytes)}，'
                                  '更早的自动丢弃）',
                                  key: const ValueKey<String>(
                                    'dsh-runtime-log-summary',
                                  ),
                                  style: const TextStyle(
                                    color: ShelfPalette.muted,
                                    fontSize: 12,
                                    height: 1.5,
                                  ),
                                ),
                              ),
                              TextButton(
                                key: const ValueKey<String>(
                                  'dsh-runtime-log-toggle-raw',
                                ),
                                onPressed: () =>
                                    setState(() => _showRaw = !_showRaw),
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(44, 44),
                                ),
                                child: Text(_showRaw ? '收起原文' : '展开原文'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Container(
                            key: const ValueKey<String>('dsh-runtime-log-body'),
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: ShelfPalette.bgDeep,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: ShelfPalette.line),
                            ),
                            child: SelectableText(
                              (_showRaw
                                      ? lines
                                      : summarizeRuntimeLogLines(lines))
                                  .join('\n'),
                              style: const TextStyle(
                                color: ShelfPalette.text,
                                fontSize: 12,
                                height: 1.65,
                                fontFamily: 'monospace',
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onRefresh});

  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return Center(
      key: const ValueKey<String>('dsh-runtime-log-empty'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.receipt_long_outlined,
              size: 32,
              color: ShelfPalette.muted,
            ),
            const SizedBox(height: 12),
            const Text(
              '暂无运行日志',
              style: TextStyle(
                color: ShelfPalette.text,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                fontFamilyFallback: kReaderSerifFallback,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '运行时还没有启动过，或日志已被清空。启动一次 AI 助手后这里会出现记录。',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ShelfPalette.muted,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const ValueKey<String>('dsh-runtime-log-empty-refresh'),
              onPressed: onRefresh,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 44),
                foregroundColor: ShelfPalette.text,
                side: const BorderSide(color: ShelfPalette.line),
              ),
              child: const Text('刷新'),
            ),
          ],
        ),
      ),
    );
  }
}
