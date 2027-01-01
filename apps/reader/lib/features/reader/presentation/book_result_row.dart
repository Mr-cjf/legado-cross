import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/models/static_source.dart';
import '../../../core/parser/parse_models.dart';
import 'book_cover.dart';
import 'reader_theme.dart';

enum BookResultLayout { discovery, search, detail }

/// 发现、搜书与详情的横向书目。页面负责聚合来源、定位详情及维护书架状态。
class BookResultRow extends StatelessWidget {
  const BookResultRow({
    super.key,
    required this.book,
    this.layout = BookResultLayout.discovery,
    this.workspaceWidth,
    this.rank,
    this.inShelf = false,
    this.sourceName,
    this.sourceCount,
    this.statusLabel,
    this.coverImage,
    this.onOpen,
    this.openFocusNode,
    this.linkFocusNode,
  }) : assert(rank == null || rank > 0),
       assert(sourceCount == null || sourceCount >= 0);

  final SearchBook book;
  final BookResultLayout layout;

  /// §4 的工作区宽度 C。列表可传入工作区宽度，省略时使用行宽。
  final double? workspaceWidth;
  final int? rank;
  final bool inShelf;

  /// 发现的书源名称，缺省取 [SearchBook.originName]。
  final String? sourceName;

  /// 搜书去重后的候选来源数。已知单源且省略计数时显示 1 个来源。
  final int? sourceCount;
  final String? statusLabel;

  /// 可传本地封面或带请求头的图片来源，缺省尝试 [SearchBook.coverUrl]。
  final ImageProvider<Object>? coverImage;

  /// 列表主按钮和详情链接共用的回调。详情布局用作静态书目头部。
  final VoidCallback? onOpen;

  /// 关闭详情时，页面可用触发入口对应的焦点节点归还焦点。
  final FocusNode? openFocusNode;
  final FocusNode? linkFocusNode;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final viewport = MediaQuery.maybeSizeOf(context)?.width;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : workspaceWidth ?? viewport ?? 760.0;
        return SizedBox(
          width: width,
          child: _buildRow(palette, width, viewport ?? width),
        );
      },
    );
  }

  Widget _buildRow(ModuPalette palette, double width, double viewport) {
    final compact = viewport < 600;
    final detail = layout == BookResultLayout.detail;
    final discovery = layout == BookResultLayout.discovery;
    final currentRank = detail ? null : rank;
    final open = detail ? null : onOpen;
    final workspace = workspaceWidth ?? width;
    final coverWidth = switch (layout) {
      BookResultLayout.detail => compact ? 96.0 : 112.0,
      _ when compact => currentRank == null ? 70.0 : 61.0,
      _ when workspace <= 760 => 84.0,
      _ when workspace <= 990 => 69.0,
      BookResultLayout.search => 84.0,
      _ => width * 0.21,
    };
    final gap = switch (layout) {
      BookResultLayout.detail => compact ? 22.0 : 25.0,
      _ when compact => currentRank == null ? 15.0 : 10.0,
      _ when workspace <= 760 => 20.0,
      _ when workspace <= 990 => 14.0,
      _ => 18.0,
    };
    final titleSize = switch (layout) {
      BookResultLayout.detail when viewport < 360 => 20.0,
      BookResultLayout.detail => compact ? 22.0 : 24.0,
      _ when compact => 18.0,
      _ when workspace <= 760 => 20.0,
      _ when workspace <= 990 => 17.0,
      _ => 19.0,
    };
    final author = book.author.trim();
    final kind = book.kind.trim();
    final status = statusLabel?.trim() ?? '';
    final wordCount = detail ? '' : book.wordCount.trim();
    final intro = book.intro.trim();
    final byline = [
      if (!detail && author.isNotEmpty) discovery ? '作者：$author' : author,
      if (layout == BookResultLayout.search && kind.isNotEmpty) kind,
    ].join(' · ');
    final overview = intro.isEmpty ? '暂无简介' : intro;
    final description = discovery ? '简介：$overview' : overview;
    final source = (sourceName ?? book.originName).trim();
    final count =
        sourceCount ??
        (source.isNotEmpty || book.origin.trim().isNotEmpty ? 1 : null);
    final sourceLabel = switch (layout) {
      BookResultLayout.discovery when source.isNotEmpty => source,
      BookResultLayout.search when count != null => '$count 个来源',
      _ => null,
    };
    final shelfLabel = inShelf ? '已在书架' : (open == null ? null : '翻开看看');
    final url = book.bookUrl.trim();
    final linkLabel = '详情链接 · $url';
    final muted = TextStyle(
      color: palette.muted,
      fontFamily: kShelfSansFallback.first,
      fontFamilyFallback: kShelfSansFallback,
      fontSize: compact ? 9 : 10,
    );

    Widget tag(String label, {bool isWordCount = false}) => Container(
      decoration: BoxDecoration(
        color: isWordCount ? palette.accentSoft : palette.soft,
        borderRadius: BorderRadius.circular(4),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Text(
        label,
        semanticsLabel: isWordCount ? '字数，$label' : null,
        maxLines: isWordCount ? 1 : null,
        overflow: isWordCount ? TextOverflow.ellipsis : null,
        style: muted.copyWith(
          fontSize: 9,
          height: 1.5,
          color: isWordCount ? palette.ink : palette.muted,
          fontWeight: isWordCount ? FontWeight.w600 : null,
        ),
      ),
    );

    final metadata = [
      if (byline.isNotEmpty) Text(byline, style: muted),
      if (detail && kind.isNotEmpty) tag(kind),
      if (status.isNotEmpty) tag(status),
      if (wordCount.isNotEmpty) tag(wordCount, isWordCount: true),
    ];

    final content = Padding(
      padding: detail
          ? EdgeInsets.only(top: compact ? 8 : 6, bottom: 25)
          : EdgeInsets.symmetric(vertical: compact ? 20 : 21),
      child: Row(
        crossAxisAlignment: detail
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          if (currentRank != null) ...[
            SizedBox(
              width: compact ? 17 : 22,
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  currentRank.toString().padLeft(2, '0'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: currentRank > 3 ? palette.accent : palette.muted,
                    fontFamily: kModuNumberFallback.first,
                    fontFamilyFallback: kModuNumberFallback,
                    fontSize: compact ? 20 : 23,
                    height: 1.2,
                  ),
                ),
              ),
            ),
            SizedBox(width: gap),
          ],
          _ResultCover(
            book: book,
            image: coverImage,
            width: math.min(coverWidth, width * 0.4),
          ),
          SizedBox(width: gap),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    book.name,
                    style: TextStyle(
                      color: palette.ink,
                      fontFamily: kReaderSerifFallback.first,
                      fontFamilyFallback: kReaderSerifFallback,
                      fontSize: titleSize,
                      fontWeight: FontWeight.w600,
                      height: detail ? 1.6 : 1.5,
                      letterSpacing: compact ? 0.5 : 1,
                    ),
                  ),
                  if (metadata.isNotEmpty) ...[
                    SizedBox(height: detail ? 14 : 5),
                    Wrap(
                      spacing: detail || compact ? 6 : 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: metadata,
                    ),
                  ],
                  if (!detail) ...[
                    SizedBox(height: compact ? 10 : 12),
                    Text(
                      description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: muted.copyWith(
                        fontSize: compact ? 10 : 11,
                        height: 1.9,
                      ),
                    ),
                  ],
                  if (sourceLabel != null || shelfLabel != null) ...[
                    SizedBox(height: detail ? 15 : (compact ? 10 : 11)),
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 7,
                        runSpacing: 4,
                        children: [
                          if (sourceLabel != null)
                            Text(
                              sourceLabel,
                              style: muted.copyWith(fontSize: 9),
                            ),
                          if (shelfLabel != null)
                            Wrap(
                              spacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (inShelf)
                                  Icon(
                                    Icons.check,
                                    color: palette.green,
                                    size: 13,
                                  ),
                                Text(
                                  shelfLabel,
                                  style: muted.copyWith(
                                    fontSize: 9,
                                    color: inShelf && !detail
                                        ? palette.muted
                                        : palette.green,
                                  ),
                                ),
                                if (!inShelf)
                                  Icon(
                                    Icons.arrow_forward,
                                    color: palette.green,
                                    size: 13,
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        border: detail ? null : Border(top: BorderSide(color: palette.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (open == null)
            content
          else
            ModuAction(
              focusNode: openFocusNode,
              label: [
                if (currentRank != null) '第 $currentRank 名',
                book.name,
                if (byline.isNotEmpty) byline,
                if (status.isNotEmpty) status,
                if (wordCount.isNotEmpty) '字数，$wordCount',
                description,
                ?sourceLabel,
                ?shelfLabel,
              ].join('，'),
              onPressed: open,
              child: content,
            ),
          if (open != null && url.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: ModuAction(
                focusNode: linkFocusNode,
                label: linkLabel,
                link: true,
                onPressed: open,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      linkLabel,
                      style: muted.copyWith(
                        color: palette.green,
                        fontSize: 10,
                        decoration: TextDecoration.underline,
                        decorationColor: palette.green,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ResultCover extends StatelessWidget {
  const _ResultCover({
    required this.book,
    required this.image,
    required this.width,
  });

  final SearchBook book;
  final ImageProvider<Object>? image;
  final double width;

  ImageProvider<Object>? _networkCover() {
    final raw = book.coverUrl.trim();
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    // 保留域 `.invalid` 的封面地址不指向真实服务，直接走排版封面回退。
    if (isReservedInvalidUrl(raw)) {
      return null;
    }
    return NetworkImage(uri.toString());
  }

  @override
  Widget build(BuildContext context) {
    const radius = BorderRadius.horizontal(
      left: Radius.circular(2),
      right: Radius.circular(5),
    );
    final height = width * 430 / 300;
    final fallback = BookCover(
      title: book.name,
      subtitle: book.author,
      width: width,
      height: height,
      radius: 0,
    );
    final provider = image ?? _networkCover();

    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: const BoxDecoration(
          borderRadius: radius,
          boxShadow: [
            BoxShadow(
              color: Color(0x26233C24),
              offset: Offset(2, 5),
              blurRadius: 7,
            ),
            BoxShadow(
              color: Color(0x22000000),
              offset: Offset(0, 1),
              blurRadius: 2,
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: provider == null
              ? fallback
              : Image(
                  image: provider,
                  width: width,
                  height: height,
                  fit: BoxFit.cover,
                  frameBuilder: (context, child, frame, synchronouslyLoaded) =>
                      frame == null ? fallback : child,
                  errorBuilder: (context, error, stackTrace) => fallback,
                ),
        ),
      ),
    );
  }
}
