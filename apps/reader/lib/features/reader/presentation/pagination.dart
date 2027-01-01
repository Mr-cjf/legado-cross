/// 章节正文分页：用 [TextPainter] 按页面尺寸逐段测量并切分，保证渲染时不溢出。
///
/// 进度真源是「章节内字符偏移」：分页只在排版时计算页面边界，页面边界同样
/// 用原文字符偏移记录，因此可以随时由偏移恢复页码、或由页码得到偏移。
library;

import 'package:material_ui/material_ui.dart';

import '../data/reader_models.dart';
import '../data/reader_settings.dart';
import 'reader_theme.dart';

/// 分页中的一个内容块：整段、段落的切分片段，或章节标题。
class PageBlock {
  const PageBlock({
    required this.text,
    required this.height,
    required this.isParagraphStart,
    required this.startOffset,
    required this.endOffset,
    this.isTitle = false,
  });

  /// 实际渲染的文本（段落首块含首行缩进前缀）。
  final String text;

  /// 文本自身高度（像素，不含段间距与标题留白）。
  final double height;

  /// 是否为某一段落的第一个块。
  final bool isParagraphStart;

  /// 是否为章节标题块（仅出现在第一页）。
  final bool isTitle;

  /// 在规范化正文（段落以换行连接）中的起始字符偏移。
  final int startOffset;

  /// 在规范化正文中的结束字符偏移（不含）。
  final int endOffset;

  int get length => endOffset - startOffset;
}

/// 分页后的一页。
class PageSlice {
  const PageSlice({
    required this.blocks,
    required this.startOffset,
    required this.endOffset,
  });

  final List<PageBlock> blocks;

  /// 本页在规范化正文中的起始字符偏移。
  final int startOffset;

  /// 本页结束时的字符偏移（不含）。
  final int endOffset;

  /// 本页是否只有标题没有正文。
  bool get hasBody => blocks.any((block) => !block.isTitle);
}

/// 一章的分页结果。
class ChapterPagination {
  const ChapterPagination({
    required this.pages,
    required this.totalChars,
    required this.maxWidth,
    required this.maxHeight,
    required this.titleStyleSignature,
  });

  final List<PageSlice> pages;

  /// 规范化正文总字符数。
  final int totalChars;

  /// 分页时的内容区宽度与页框高度（渲染时复用同一尺寸）。
  ///
  /// 页内块的实际可用高度还要再扣掉 [readerPageBottomSafety]：`maxHeight` 始终
  /// 等于渲染页框高度，页底留白只体现在「可放下的内容」少一点。
  final double maxWidth;
  final double maxHeight;

  /// 影响分页结果的设置为签名；设置变化时签名不同 → 需要重新分页。
  final String titleStyleSignature;

  int get pageCount => pages.length;

  /// 给定字符偏移，返回它所在的页码（超出末尾时返回最后一页）。
  int pageIndexForOffset(int offset) {
    if (pages.isEmpty) return 0;
    var result = 0;
    for (var i = 0; i < pages.length; i++) {
      if (pages[i].startOffset <= offset) {
        result = i;
      } else {
        break;
      }
    }
    return result;
  }

  /// 给定页码，返回该页对应的字符偏移（越界时收敛到有效范围）。
  int offsetForPage(int pageIndex) {
    if (pages.isEmpty) return 0;
    final index = pageIndex.clamp(0, pages.length - 1);
    return pages[index].startOffset;
  }

  /// 页码对应的章节内比例（用于进度条预览）。
  double fractionForPage(int pageIndex) {
    if (pages.isEmpty || totalChars <= 0) return 0;
    return (offsetForPage(pageIndex) / totalChars).clamp(0.0, 1.0).toDouble();
  }
}

/// 标题与正文之间的留白（像素）。
double readerTitleGap(ReaderSettings settings) => settings.fontSize * 0.9;

/// 页底安全余量（像素）：分页给最后一行的字形下缘（descent）与行距取整留白。
///
/// 行距设到 [ReaderSettings.minLineHeight]（1.2）时，行框比中文衬线字族的自然
/// 行高更矮，字形下缘会溢出最后一行行框；页底若零余量直排，这截下缘就会被页框
/// 裁掉。预留半个字号即可覆盖常见字族的下缘溢出。
double readerPageBottomSafety(ReaderSettings settings) => settings.fontSize * 0.5;

/// 判定「放得下」时允许的浮点噪声（像素），远小于页底安全余量。
const double _fitEpsilon = 0.01;

/// 构造分页签名：任一影响排版的设置变化都会改变签名。
///
/// 宽高保留三位小数：视口出现亚像素变化（如分隔条、系统栏高度微调）时也必须
/// 重新分页，否则旧分页配新页高，末行会被页底裁掉。
String readerLayoutSignature({
  required ReaderSettings settings,
  required double maxWidth,
  required double maxHeight,
  required bool showTitle,
  Locale? locale,
}) {
  return <Object>[
    settings.fontSize.toStringAsFixed(2),
    settings.lineHeight.toStringAsFixed(3),
    settings.paragraphSpacing.toStringAsFixed(3),
    settings.firstLineIndent ? 1 : 0,
    settings.align.name,
    settings.fontFamily.name,
    settings.marginLevel,
    maxWidth.toStringAsFixed(3),
    maxHeight.toStringAsFixed(3),
    showTitle ? 1 : 0,
    locale?.toLanguageTag() ?? '',
  ].join('|');
}

/// 把一章内容分页。
///
/// - [title] 章节标题（[showTitle] 为 true 时作为第一页头部块）。
/// - [paragraphs] 已拆分的段落；规范化正文 = 段落以单个换行连接，
///   与 [ChapterText.normalizedContent] 的偏移一致。
/// - [maxWidth]/[maxHeight] 内容区可用尺寸（必须与渲染时完全一致）。
/// - [locale] 断行与字形回退用的语言环境，必须与渲染的 `Text.locale` 一致。
///
/// 测量用 [TextPainter] 与渲染的 `Text` 共用同一份完整文字样式
/// （[readerBodyTextStyle] / [readerPageTitleStyle]，带 `inherit: false`）、
/// 同一对齐方式、同一 [TextScaler.noScaling] 与同一 locale；排版后每页正文之外
/// 还留出 [readerPageBottomSafety] 的页底余量。
ChapterPagination paginateChapter({
  required String title,
  required List<String> paragraphs,
  required ReaderSettings settings,
  required double maxWidth,
  required double maxHeight,
  bool showTitle = true,
  Locale? locale,
}) {
  final safeWidth = maxWidth <= 1 ? 1.0 : maxWidth;
  final safeHeight = maxHeight <= 1 ? 1.0 : maxHeight;
  final bodyStyle = readerBodyTextStyle(settings);
  final titleStyle = readerPageTitleStyle(settings);
  final align = readerTextAlignFor(settings.align);
  final paragraphGap = settings.paragraphGapPixels();
  final titleGap = readerTitleGap(settings);
  final indentPrefix = settings.firstLineIndent ? ReaderSettings.indentPrefix : '';
  final minLineHeight = settings.fontSize * settings.lineHeight;
  final bottomSafety = readerPageBottomSafety(settings);
  // 分页可用的实际高度：页高先扣掉页底安全余量（页高本身仍等于渲染页框）。
  final fitHeight = safeHeight - bottomSafety <= 1
      ? 1.0
      : safeHeight - bottomSafety;

  final pages = <PageSlice>[];
  var blocks = <PageBlock>[];
  var used = 0.0;

  double measureHeight(String text, TextStyle style, TextAlign textAlign) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textAlign: textAlign,
      textScaler: TextScaler.noScaling,
      locale: locale,
      maxLines: null,
    )..layout(maxWidth: safeWidth);
    final height = painter.height;
    painter.dispose();
    return height;
  }

  void flush() {
    if (blocks.isEmpty) return;
    var start = 0;
    var end = 0;
    var found = false;
    for (final block in blocks) {
      if (block.isTitle) continue;
      if (!found) {
        start = block.startOffset;
        found = true;
      }
      end = block.endOffset;
    }
    if (!found) {
      // 只有标题（极端小视口）：用 0 偏移占位。
      start = 0;
      end = 0;
    }
    pages.add(
      PageSlice(
        blocks: List<PageBlock>.unmodifiable(blocks),
        startOffset: start,
        endOffset: end,
      ),
    );
    blocks = <PageBlock>[];
    used = 0;
  }

  // 标题块
  final trimmedTitle = title.trim();
  if (showTitle && trimmedTitle.isNotEmpty) {
    final titleHeight = measureHeight(trimmedTitle, titleStyle, TextAlign.start);
    if (titleHeight + titleGap + minLineHeight > fitHeight) {
      // 视口极小：标题单独一页。
      blocks.add(
        PageBlock(
          text: trimmedTitle,
          height: titleHeight,
          isParagraphStart: false,
          isTitle: true,
          startOffset: 0,
          endOffset: 0,
        ),
      );
      flush();
    } else {
      blocks.add(
        PageBlock(
          text: trimmedTitle,
          height: titleHeight,
          isParagraphStart: false,
          isTitle: true,
          startOffset: 0,
          endOffset: 0,
        ),
      );
      used = titleHeight + titleGap;
    }
  }

  var offsetBase = 0;
  for (final paragraph in paragraphs) {
    final paragraphLength = paragraph.length;
    if (paragraph.isEmpty) {
      offsetBase += 1;
      continue;
    }
    var rest = paragraph;
    var consumedInParagraph = 0;
    var firstChunk = true;

    while (rest.isNotEmpty) {
      final prefix = firstChunk ? indentPrefix : '';
      final display = '$prefix$rest';
      final gap = blocks.isEmpty ? 0.0 : paragraphGap;

      // 页面剩余空间不足一行时先换页（避免页末只剩半行高度）。
      if (blocks.isNotEmpty && fitHeight - used - gap < minLineHeight) {
        flush();
        continue;
      }

      final available = fitHeight - used - gap;
      final displayHeight = measureHeight(display, bodyStyle, align);
      if (displayHeight <= available + _fitEpsilon) {
        // 整段（或剩余部分）可以完整放入本页。
        blocks.add(
          PageBlock(
            text: display,
            height: displayHeight,
            isParagraphStart: firstChunk,
            startOffset: offsetBase + consumedInParagraph,
            endOffset: offsetBase + consumedInParagraph + rest.length,
          ),
        );
        used += gap + displayHeight;
        firstChunk = false;
        rest = '';
      } else {
        // 二分查找本页能容纳的最大前缀（不切开代理对）。
        var lo = 1;
        var hi = display.length;
        var best = 0;
        while (lo <= hi) {
          final mid = (lo + hi) >> 1;
          final cut = _safeCut(display, mid);
          if (cut <= 0) {
            hi = mid - 1;
            continue;
          }
          final height = measureHeight(
            display.substring(0, cut),
            bodyStyle,
            align,
          );
          if (height <= available + _fitEpsilon) {
            best = cut;
            lo = mid + 1;
          } else {
            hi = mid - 1;
          }
        }

        final minimumCut = prefix.length + _firstRuneLength(rest);
        if (best < minimumCut) {
          if (blocks.isNotEmpty) {
            flush();
            continue;
          }
          // 视口比一行还矮（异常情况）：强制整段放入并立刻换页，避免死循环。
          final forcedHeight = measureHeight(display, bodyStyle, align);
          blocks.add(
            PageBlock(
              text: display,
              height: forcedHeight,
              isParagraphStart: firstChunk,
              startOffset: offsetBase + consumedInParagraph,
              endOffset: offsetBase + consumedInParagraph + rest.length,
            ),
          );
          used += gap + forcedHeight;
          firstChunk = false;
          rest = '';
          flush();
          continue;
        }

        final chunk = display.substring(0, best);
        final originalLength = (chunk.length - prefix.length).clamp(0, rest.length);
        final height = measureHeight(chunk, bodyStyle, align);
        blocks.add(
          PageBlock(
            text: chunk,
            height: height,
            isParagraphStart: firstChunk,
            startOffset: offsetBase + consumedInParagraph,
            endOffset: offsetBase + consumedInParagraph + originalLength,
          ),
        );
        used += gap + height;
        consumedInParagraph += originalLength;
        rest = rest.substring(originalLength);
        firstChunk = false;
        flush(); // 本页已满，剩余部分从新页开始
      }
    }
    // 段落之间的换行符占 1 个字符偏移。
    offsetBase += paragraphLength + 1;
  }
  flush();

  final normalizedLength = paragraphs.isEmpty
      ? 0
      : paragraphs.join('\n').length;
  if (pages.isEmpty) {
    pages.add(
      const PageSlice(blocks: <PageBlock>[], startOffset: 0, endOffset: 0),
    );
  }

  return ChapterPagination(
    pages: List<PageSlice>.unmodifiable(pages),
    totalChars: normalizedLength,
    maxWidth: safeWidth,
    maxHeight: safeHeight,
    titleStyleSignature: readerLayoutSignature(
      settings: settings,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      showTitle: showTitle,
      locale: locale,
    ),
  );
}

/// 保证切点不落在 UTF-16 代理对中间。
int _safeCut(String text, int index) {
  if (index >= text.length) return text.length;
  if (index <= 0) return 0;
  final unit = text.codeUnitAt(index);
  if (unit >= 0xDC00 && unit <= 0xDFFF) {
    // 低位代理：退到高位代理之前。
    return index - 1;
  }
  return index;
}

/// 第一个码元（rune）的 UTF-16 长度。
int _firstRuneLength(String text) {
  if (text.isEmpty) return 0;
  final unit = text.codeUnitAt(0);
  if (unit >= 0xD800 && unit <= 0xDBFF && text.length >= 2) {
    final next = text.codeUnitAt(1);
    if (next >= 0xDC00 && next <= 0xDFFF) return 2;
  }
  return 1;
}
