/// 整本下载面板：展示书名、当前阶段、章节 / 图片进度、当前未完成口径的
/// 失败项与下载范围分段，并提供开始 / 暂停 / 继续 / 取消操作。
///
/// 面板只通过 [ReaderDownloadManager] 读取进度并触发操作；用 [ListenableBuilder]
/// 监听管理器变化实时刷新，不自行保存任务状态。下载范围（是否包含图片）来自
/// 注入的 [ReaderSettings]（与设置分区「整本下载包含图片」共用
/// `downloadIncludeImages` 字段），切换通过 [onDownloadIncludeImagesChanged]
/// 写回并持久化。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/reader_download/reader_download_manager.dart';
import '../../../services/reader_download/reader_download_models.dart';
import '../data/reader_models.dart';
import '../data/reader_settings.dart';
import 'reader_theme.dart';

/// 打开整本下载面板（底部弹层）。
///
/// [settings] 与 [onDownloadIncludeImagesChanged] 为可选参数：不传时面板按
/// 默认范围（正文+图片）展示，切换只改面板内本次会话的显示，不持久化（兼容
/// 既有调用与测试）；壳层传入 `controller.settings` 与保存回调后切换即写入
/// `ReaderSettings.downloadIncludeImages` 并记忆。
Future<void> showReaderDownloadSheet(
  BuildContext context, {
  required ReaderDownloadManager manager,
  required BookshelfBook book,
  ReaderSettings? settings,
  ValueChanged<bool>? onDownloadIncludeImagesChanged,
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
    builder: (_) => ReaderDownloadSheet(
      manager: manager,
      book: book,
      settings: settings,
      onDownloadIncludeImagesChanged: onDownloadIncludeImagesChanged,
    ),
  );
}

/// 单本书的整本下载控制面板。
class ReaderDownloadSheet extends StatefulWidget {
  const ReaderDownloadSheet({
    super.key,
    required this.manager,
    required this.book,
    this.settings,
    this.onDownloadIncludeImagesChanged,
  });

  final ReaderDownloadManager manager;
  final BookshelfBook book;

  /// 当前设置快照：下载范围取 `downloadIncludeImages`；为 null 时按默认值
  /// （正文+图片）展示。
  final ReaderSettings? settings;

  /// 下载范围切换回调：面板切换「正文+图片 / 仅正文」时回调新值，由调用方
  /// 写回 `ReaderSettings.downloadIncludeImages` 并持久化。
  final ValueChanged<bool>? onDownloadIncludeImagesChanged;

  @override
  State<ReaderDownloadSheet> createState() => _ReaderDownloadSheetState();
}

class _ReaderDownloadSheetState extends State<ReaderDownloadSheet> {
  /// 当前面板展示的下载范围（true = 正文+图片，false = 仅正文）。
  late bool _includeImages;

  @override
  void initState() {
    super.initState();
    _includeImages =
        widget.settings?.downloadIncludeImages ??
        ReaderSettings.defaultDownloadIncludeImages;
  }

  @override
  void didUpdateWidget(covariant ReaderDownloadSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.settings?.downloadIncludeImages;
    if (next != null && next != oldWidget.settings?.downloadIncludeImages) {
      _includeImages = next;
    }
  }

  /// 切换下载范围：先更新面板内显示，再回调调用方写回设置。
  void _setIncludeImages(bool value) {
    if (_includeImages == value) return;
    setState(() => _includeImages = value);
    widget.onDownloadIncludeImagesChanged?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final manager = widget.manager;
    final book = widget.book;
    final includeImages = _includeImages;
    return SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: manager,
        builder: (context, _) {
          final progress = manager.progressFor(book.id);
          final status = progress?.status ?? ReaderDownloadStatus.idle;
          final total = progress?.total ?? 0;
          final done = progress?.done ?? 0;
          final currentIndex = progress?.currentIndex ?? -1;
          final fraction = progress?.fraction ?? 0;
          final imagesTotal = progress?.imagesTotal ?? 0;
          final imagesDone = progress?.imagesDone ?? 0;
          final imagesFailed = progress?.imagesFailed ?? 0;
          final imagesUnpinned = progress?.imagesUnpinned ?? 0;
          // 失败口径改为「当前未完成」：errorCount 是累计值（只增不减），不展示。
          // 章节失败 = 目录中当前仍未缓存的章节数，只在任务以
          // completedWithErrors 收尾时计为失败项；运行 / 暂停 / 取消中的未缓存
          // 章节是正常的待下载进度，不算失败。
          final chaptersFailed =
              status == ReaderDownloadStatus.completedWithErrors &&
                  total > done
              ? total - done
              : 0;
          // 仅正文模式下不统计图片失败与未固定（失败汇总只含章节）。
          final imageFailures = includeImages ? imagesFailed : 0;
          final unpinnedCount = includeImages ? imagesUnpinned : 0;
          final failTotal = chaptersFailed + imageFailures;
          // 旧版下载记录迁移后的暂停态：done>0 但 total 未知（等待继续 / 开始
          // 重扫目录补齐），不能显示成「尚未开始」的 0% 进度。
          final migratedPending = total == 0 && done > 0;
          final hasImageCounts =
              imagesTotal > 0 ||
              imagesDone > 0 ||
              imagesFailed > 0 ||
              imagesUnpinned > 0;
          final chaptersText = total == 0
              ? (migratedPending
                    ? '章节：已缓存 $done 章（旧记录，目录总数待重扫）'
                    : '章节：开始后读取目录')
              : '已缓存 $done/$total 章'
                    '${chaptersFailed > 0 ? ' · 失败 $chaptersFailed' : ''}';
          final imagesText =
              '图片：已离线 $imagesDone/$imagesTotal'
              '${imageFailures > 0 ? ' · 失败 $imageFailures' : ''}'
              '${unpinnedCount > 0 ? ' · 未固定 $unpinnedCount' : ''}';
          final scopeLocked =
              status == ReaderDownloadStatus.running ||
              status == ReaderDownloadStatus.paused;
          final reason = _reasonText(
            status: status,
            includeImages: includeImages,
            chaptersFailed: chaptersFailed,
            imageFailures: imageFailures,
            unpinnedCount: unpinnedCount,
          );
          // 「未固定」是配额注意项、不计失败项：仅因未固定（无章节 / 图片失败）
          // 收尾时原因行不用错误红，改用普通提示色。
          final onlyUnpinned =
              status == ReaderDownloadStatus.completedWithErrors &&
              chaptersFailed == 0 &&
              imageFailures == 0 &&
              unpinnedCount > 0;
          final reasonColor =
              status == ReaderDownloadStatus.failed ||
                  (status == ReaderDownloadStatus.completedWithErrors &&
                      !onlyUnpinned)
              ? palette.errorInk
              : palette.muted;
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
                          color: status == ReaderDownloadStatus.failed
                              ? palette.errorInk
                              : palette.text,
                        ),
                      ),
                    ),
                    Text(
                      migratedPending ? '待重扫' : '${progress?.percent ?? 0}%',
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
                    // 旧记录迁移态的总章数未知：用不确定进度条，不画成 0%。
                    value: migratedPending ? null : fraction,
                    minHeight: 6,
                    backgroundColor: palette.line,
                    color: palette.accent,
                    semanticsLabel: migratedPending
                        ? '章节缓存进度：旧记录已缓存 $done 章，等待重扫目录'
                        : (total == 0
                              ? '章节缓存进度：尚未开始'
                              : '章节缓存进度：已缓存 $done/$total 章'),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  chaptersText,
                  key: const ValueKey<String>('reader-download-cached'),
                  style: TextStyle(fontSize: 13, color: palette.text),
                ),
                if (migratedPending) ...[
                  const SizedBox(height: 4),
                  Text(
                    '已迁移旧下载记录，点「继续」重扫补齐目录与进度；已缓存章节不会重抓',
                    key: const ValueKey<String>('reader-download-migrated'),
                    style: TextStyle(fontSize: 13, color: palette.muted),
                  ),
                ],
                if (!includeImages) ...[
                  const SizedBox(height: 4),
                  Text(
                    '仅正文：不下载图片，离线阅读时图片按需加载',
                    key: const ValueKey<String>(
                      'reader-download-only-text',
                    ),
                    style: TextStyle(fontSize: 13, color: palette.muted),
                  ),
                ] else if (hasImageCounts) ...[
                  const SizedBox(height: 4),
                  Text(
                    imagesText,
                    key: const ValueKey<String>('reader-download-images'),
                    style: TextStyle(fontSize: 13, color: palette.text),
                  ),
                ],
                if (failTotal > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    '失败项 $failTotal：章节 $chaptersFailed · 图片 $imageFailures',
                    key: const ValueKey<String>('reader-download-errors'),
                    style: TextStyle(fontSize: 13, color: palette.errorInk),
                  ),
                ],
                if (unpinnedCount > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    '未固定 $unpinnedCount 张：固定保留图片配额已满（不计入失败项）',
                    key: const ValueKey<String>('reader-download-unpinned'),
                    // 注意色而非错误红：未固定不计入失败项（设计稿注意色）。
                    style: TextStyle(fontSize: 13, color: palette.muted),
                  ),
                ],
                if (reason.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    reason,
                    key: const ValueKey<String>('reader-download-reason'),
                    style: TextStyle(fontSize: 13, color: reasonColor),
                  ),
                ],
                const SizedBox(height: 14),
                Text(
                  '下载范围',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 6),
                SegmentedButton<bool>(
                  key: const ValueKey<String>('reader-download-scope'),
                  segments: const <ButtonSegment<bool>>[
                    ButtonSegment<bool>(value: true, label: Text('正文+图片')),
                    ButtonSegment<bool>(value: false, label: Text('仅正文')),
                  ],
                  selected: <bool>{includeImages},
                  showSelectedIcon: false,
                  expandedInsets: EdgeInsets.zero,
                  onSelectionChanged: scopeLocked
                      ? null
                      : (selection) {
                          if (selection.isNotEmpty) {
                            _setIncludeImages(selection.first);
                          }
                        },
                  style: ButtonStyle(
                    backgroundColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.selected)
                          ? palette.accent
                          : palette.soft,
                    ),
                    foregroundColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.selected)
                          ? ShelfPalette.onAccent
                          : palette.text,
                    ),
                    side: WidgetStatePropertyAll<BorderSide>(
                      BorderSide(color: palette.line),
                    ),
                    textStyle: WidgetStatePropertyAll<TextStyle>(
                      TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        fontFamilyFallback: kShelfSansFallback,
                      ),
                    ),
                    shape: WidgetStatePropertyAll<OutlinedBorder>(
                      RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    minimumSize: const WidgetStatePropertyAll<Size>(
                      Size(0, kModuMinTapTarget),
                    ),
                    padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                      EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  scopeLocked
                      ? '当前任务进行中，切换将在下次开始生效'
                      : '与设置「整本下载包含图片」共用同一项并记忆；切换立即保存',
                  key: const ValueKey<String>('reader-download-scope-hint'),
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
                const SizedBox(height: 14),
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
                      child: Text(_startLabel(status)),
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
                      child: Text(_resumeLabel(status)),
                    ),
                    if (status == ReaderDownloadStatus.completedWithErrors)
                      OutlinedButton(
                        key: const ValueKey<String>(
                          'reader-download-retry-failed',
                        ),
                        onPressed: () => _fire(() => manager.start(book)),
                        child: const Text('重试失败项'),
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

  /// 原因 / 提示行：按状态给出副文案；completedWithErrors 按原因组合。
  static String _reasonText({
    required ReaderDownloadStatus status,
    required bool includeImages,
    required int chaptersFailed,
    required int imageFailures,
    required int unpinnedCount,
  }) {
    switch (status) {
      case ReaderDownloadStatus.idle:
        return '按当前下载范围保存到本机，可离线阅读';
      case ReaderDownloadStatus.running:
        return '可随时暂停或取消；已缓存内容保留';
      case ReaderDownloadStatus.paused:
        return '已暂停，已缓存内容保留';
      case ReaderDownloadStatus.completed:
        return includeImages ? '正文与图片均可离线阅读' : '正文已可离线阅读';
      case ReaderDownloadStatus.completedWithErrors:
        final parts = <String>[];
        if (chaptersFailed > 0) parts.add('还有 $chaptersFailed 章未缓存');
        if (imageFailures > 0) parts.add('图片失败 $imageFailures 张');
        if (unpinnedCount > 0) {
          parts.add('未固定 $unpinnedCount 张图片（固定保留配额已满）');
        }
        if (parts.isEmpty) return '已缓存内容保留，可补齐';
        return '${parts.join('；')}。已缓存内容保留，可补齐';
      case ReaderDownloadStatus.cancelled:
        return '已缓存内容保留，可继续下载';
      case ReaderDownloadStatus.failed:
        return '目录加载失败，请检查网络或书源后重试。已缓存内容保留';
    }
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
        return '部分完成';
      case ReaderDownloadStatus.cancelled:
        return '已取消';
      case ReaderDownloadStatus.failed:
        return '下载失败';
    }
  }

  /// 主按钮文案：开始 / 重新下载 / 补齐未完成项 / 继续下载（均复用 start）。
  static String _startLabel(ReaderDownloadStatus status) {
    switch (status) {
      case ReaderDownloadStatus.completed:
        return '重新下载';
      case ReaderDownloadStatus.completedWithErrors:
        return '补齐未完成项';
      case ReaderDownloadStatus.cancelled:
        return '继续下载';
      default:
        return '开始';
    }
  }

  /// 继续按钮文案：暂停态「继续」、失败态「重试」（均复用 resume）。
  static String _resumeLabel(ReaderDownloadStatus status) {
    return status == ReaderDownloadStatus.failed ? '重试' : '继续';
  }
}
