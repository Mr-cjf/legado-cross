/// 整本下载面板：展示书名、状态、已缓存章节数、进度条与失败章节数，并提供
/// 开始 / 暂停 / 继续 / 取消操作。
///
/// 面板只通过 [ReaderDownloadManager] 读取进度并触发操作；用 [ListenableBuilder]
/// 监听管理器变化实时刷新，不自行保存任务状态。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/reader_download/reader_download_manager.dart';
import '../../../services/reader_download/reader_download_models.dart';
import '../data/reader_models.dart';
import 'reader_theme.dart';

/// 打开整本下载面板（底部弹层）。
Future<void> showReaderDownloadSheet(
  BuildContext context, {
  required ReaderDownloadManager manager,
  required BookshelfBook book,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: ModuPalette.of(context).surface,
    barrierColor: ModuPalette.dialogScrim,
    barrierLabel: '关闭下载面板',
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    clipBehavior: Clip.antiAlias,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (_) => ReaderDownloadSheet(manager: manager, book: book),
  );
}

/// 单本书的整本下载控制面板。
class ReaderDownloadSheet extends StatelessWidget {
  const ReaderDownloadSheet({
    super.key,
    required this.manager,
    required this.book,
  });

  final ReaderDownloadManager manager;
  final BookshelfBook book;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: manager,
        builder: (context, _) {
          final progress = manager.progressFor(book.id);
          final status = progress?.status ?? ReaderDownloadStatus.idle;
          final total = progress?.total ?? 0;
          final done = progress?.done ?? 0;
          final errorCount = progress?.errorCount ?? 0;
          final currentIndex = progress?.currentIndex ?? -1;
          final fraction = progress?.fraction ?? 0;
          final canStart =
              status == ReaderDownloadStatus.idle ||
              status == ReaderDownloadStatus.completed ||
              status == ReaderDownloadStatus.completedWithErrors ||
              status == ReaderDownloadStatus.cancelled;
          final canPause = status == ReaderDownloadStatus.running;
          final canResume =
              status == ReaderDownloadStatus.paused ||
              status == ReaderDownloadStatus.failed;
          final canCancel =
              status == ReaderDownloadStatus.running ||
              status == ReaderDownloadStatus.paused ||
              status == ReaderDownloadStatus.failed;
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              key: const ValueKey<String>('reader-download-sheet'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '整本下载',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: palette.ink,
                    fontFamilyFallback: kReaderSerifFallback,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  book.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _statusLabel(status),
                        key: const ValueKey<String>('reader-download-status'),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: palette.text,
                        ),
                      ),
                    ),
                    Text(
                      '${progress?.percent ?? 0}%',
                      key: const ValueKey<String>('reader-download-percent'),
                      style: TextStyle(fontSize: 13, color: palette.muted),
                    ),
                  ],
                ),
                if (status == ReaderDownloadStatus.running && currentIndex >= 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '正在缓存第 ${currentIndex + 1} 章',
                      key: const ValueKey<String>('reader-download-current'),
                      style: TextStyle(fontSize: 12, color: palette.muted),
                    ),
                  ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    key: const ValueKey<String>('reader-download-progress'),
                    value: fraction,
                    minHeight: 6,
                    backgroundColor: palette.line,
                    color: palette.accent,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '已缓存 $done/$total 章',
                  key: const ValueKey<String>('reader-download-cached'),
                  style: TextStyle(fontSize: 13, color: palette.text),
                ),
                const SizedBox(height: 4),
                Text(
                  '失败章节：$errorCount',
                  key: const ValueKey<String>('reader-download-errors'),
                  style: TextStyle(
                    fontSize: 13,
                    color: errorCount > 0 ? palette.errorInk : palette.muted,
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton(
                      key: const ValueKey<String>('reader-download-start'),
                      onPressed: canStart
                          ? () => _fire(() => manager.start(book))
                          : null,
                      child: const Text('开始'),
                    ),
                    OutlinedButton(
                      key: const ValueKey<String>('reader-download-pause'),
                      onPressed: canPause
                          ? () => _fire(() => manager.pause(book.id))
                          : null,
                      child: const Text('暂停'),
                    ),
                    OutlinedButton(
                      key: const ValueKey<String>('reader-download-resume'),
                      onPressed: canResume
                          ? () => _fire(() => manager.resume(book.id))
                          : null,
                      child: const Text('继续'),
                    ),
                    TextButton(
                      key: const ValueKey<String>('reader-download-cancel'),
                      onPressed: canCancel
                          ? () => _fire(() => manager.cancel(book.id))
                          : null,
                      child: const Text('取消'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 触发管理器操作并吞掉异常：面板按钮是 fire-and-forget，异常不应冒泡成
  /// 框架错误（下载状态本身由管理器维护，异常只记日志即可）。
  void _fire(Future<void> Function() action) {
    unawaited(
      action().catchError((Object error, StackTrace stackTrace) {
        debugPrint('整本下载操作失败：$error');
      }),
    );
  }

  static String _statusLabel(ReaderDownloadStatus status) {
    switch (status) {
      case ReaderDownloadStatus.idle:
        return '未开始';
      case ReaderDownloadStatus.running:
        return '下载中';
      case ReaderDownloadStatus.paused:
        return '已暂停';
      case ReaderDownloadStatus.completed:
        return '下载完成';
      case ReaderDownloadStatus.completedWithErrors:
        return '下载完成（有失败章节）';
      case ReaderDownloadStatus.cancelled:
        return '已取消';
      case ReaderDownloadStatus.failed:
        return '下载失败';
    }
  }
}
