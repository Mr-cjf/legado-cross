import 'package:material_ui/material_ui.dart';

import '../data/reader_models.dart';
import 'reader_theme.dart';

/// 联想列表的语义标识：输入框用 `controlsNodes` 指向它（对应 aria-controls）。
const String kSearchSuggestionListId = 'book-search-suggestions';

/// 建议来源：本地书库书名、作者与最近提交词。
enum SearchSuggestionKind { book, author, history }

extension SearchSuggestionKindText on SearchSuggestionKind {
  /// 行尾来源标签，同时用于读屏文案。
  String get label => switch (this) {
    SearchSuggestionKind.book => '书名',
    SearchSuggestionKind.author => '作者',
    SearchSuggestionKind.history => '最近搜索',
  };

  IconData get icon => switch (this) {
    SearchSuggestionKind.book => Icons.menu_book_outlined,
    SearchSuggestionKind.author => Icons.person_outline_rounded,
    SearchSuggestionKind.history => Icons.history_rounded,
  };
}

/// 一条联想建议。[label] 是可见文案，也是提交时的搜索词；同文案只出现一次。
@immutable
class SearchSuggestion {
  const SearchSuggestion({required this.label, required this.kind});

  final String label;
  final SearchSuggestionKind kind;

  @override
  bool operator ==(Object other) =>
      other is SearchSuggestion &&
      other.label == label &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(label, kind);

  @override
  String toString() => 'SearchSuggestion($label, ${kind.name})';
}

/// 按设计稿顺序生成联想（§16.3「匹配与去重」）：
/// 书名前缀（至多 2 条）→ 作者 → 最近搜索 → 其余书名；同文案去重，最多 [limit] 条。
///
/// 只取本地书库与最近提交词，搜索范围不参与过滤（设计稿 U-09 建议口径）；
/// 空词只返回最近搜索，没有历史时返回空列表，由调用方决定不展开。
List<SearchSuggestion> buildSearchSuggestions({
  required String query,
  required List<BookshelfBook> books,
  required List<String> history,
  int limit = 8,
}) {
  final needle = query.trim();
  final items = <SearchSuggestion>[];
  final seen = <String>{};

  void add(String raw, SearchSuggestionKind kind) {
    if (items.length >= limit) return;
    final label = raw.trim();
    if (label.isEmpty || seen.contains(label)) return;
    if (!label.contains(needle)) return;
    items.add(SearchSuggestion(label: label, kind: kind));
    seen.add(label);
  }

  final titles = <String>[for (final book in books) book.title.trim()];
  final authors = <String>[for (final book in books) book.author.trim()];

  if (needle.isNotEmpty) {
    var prefixes = 0;
    for (final title in titles) {
      if (prefixes >= 2 || items.length >= limit) break;
      if (!title.startsWith(needle) || seen.contains(title)) continue;
      add(title, SearchSuggestionKind.book);
      prefixes++;
    }
    for (final author in authors) {
      add(author, SearchSuggestionKind.author);
    }
  }
  for (final term in history) {
    add(term, SearchSuggestionKind.history);
  }
  if (needle.isNotEmpty) {
    for (final title in titles) {
      add(title, SearchSuggestionKind.book);
    }
  }
  return items;
}

/// 框下联想面板：`surface` 底、`line` 1px 描边、圆角 12、内边距 5（§16.3）。
class SearchSuggestionPanel extends StatelessWidget {
  const SearchSuggestionPanel({
    super.key,
    required this.items,
    required this.activeIndex,
    required this.loading,
    required this.query,
    required this.maxHeight,
    required this.reduceMotion,
    required this.scrollController,
    required this.onSelected,
    required this.onHover,
  });

  /// 行高：整行可点，52px，满足 ≥44px 触控下限。
  static const double rowHeight = 52;

  /// 面板内边距与描边，换算列表可视高度与最小可展开高度时计入。
  static const double panelPadding = 5;
  static const double panelBorder = 1;

  /// 面板最小可展开高度：一行加内边距与描边（设计稿 `max(64, available)`）。
  static const double minHeight = rowHeight + (panelPadding + panelBorder) * 2;

  final List<SearchSuggestion> items;
  final int activeIndex;
  final bool loading;
  final String query;
  final double maxHeight;
  final bool reduceMotion;
  final ScrollController scrollController;
  final ValueChanged<SearchSuggestion> onSelected;
  final ValueChanged<int> onHover;

  /// 读屏播报：加载、建议条数或空态（与列表项分开，不混进选项）。
  String get announcement {
    if (loading) return '正在查找建议…';
    if (items.isEmpty) return '没有匹配的建议，仍可直接搜书';
    final prefix = query.trim().isEmpty ? '最近搜索' : '搜索建议';
    return '$prefix共 ${items.length} 条，可用上下键选择';
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final innerHeight =
        (maxHeight - (panelPadding + panelBorder) * 2).clamp(0.0, double.infinity);
    final content = loading || items.isEmpty
        ? _SuggestionStatus(loading: loading, reduceMotion: reduceMotion)
        : ConstrainedBox(
            constraints: BoxConstraints(maxHeight: innerHeight),
            child: ListView.builder(
              controller: scrollController,
              primary: false,
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemExtent: rowHeight,
              itemCount: items.length,
              itemBuilder: (context, index) {
                final suggestion = items[index];
                return SearchSuggestionRow(
                  suggestion: suggestion,
                  index: index,
                  total: items.length,
                  active: index == activeIndex,
                  query: query,
                  onSelected: () => onSelected(suggestion),
                  onHover: () => onHover(index),
                );
              },
            ),
          );

    return Semantics(
      container: true,
      liveRegion: true,
      identifier: kSearchSuggestionListId,
      label: announcement,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.surface,
          border: Border.all(color: palette.line, width: panelBorder),
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: dark ? const Color(0x55000000) : const Color(0x1A233A29),
              offset: const Offset(0, 12),
              blurRadius: 32,
            ),
            BoxShadow(
              color: dark ? const Color(0x22000000) : const Color(0x08233A29),
              offset: const Offset(0, 2),
              blurRadius: 6,
            ),
          ],
        ),
        child: Padding(
          // 描边占内边距：外沿到内容 6（5 内边距 + 1 描边），总高随设计 220/272。
          padding: const EdgeInsets.all(panelPadding + panelBorder),
          child: content,
        ),
      ),
    );
  }
}

/// 一行建议：整行可点，当前项用 `greenSoft` 底与左侧 3px 竖线标出。
class SearchSuggestionRow extends StatelessWidget {
  const SearchSuggestionRow({
    super.key,
    required this.suggestion,
    required this.index,
    required this.total,
    required this.active,
    required this.query,
    required this.onSelected,
    required this.onHover,
  });

  final SearchSuggestion suggestion;
  final int index;
  final int total;
  final bool active;
  final String query;
  final VoidCallback onSelected;
  final VoidCallback onHover;

  /// 匹配片段：暖色文字 + `accentSoft` 底（设计稿 `mark`）。
  static Color matchColor(Brightness brightness) =>
      brightness == Brightness.dark
      ? const Color(0xFFFFCA92)
      : const Color(0xFF804B23);

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final brightness = Theme.of(context).brightness;
    final labelStyle = TextStyle(
      color: palette.ink,
      fontFamily: kShelfSansFallback.first,
      fontFamilyFallback: kShelfSansFallback,
      fontSize: 15,
      height: 1.4,
    );
    final kindStyle = TextStyle(
      color: palette.muted,
      fontFamily: kShelfSansFallback.first,
      fontFamilyFallback: kShelfSansFallback,
      fontSize: 12,
    );
    final matchStyle = labelStyle.copyWith(
      color: matchColor(brightness),
      backgroundColor: palette.accentSoft,
      fontWeight: FontWeight.w600,
    );

    return Semantics(
      container: true,
      selected: active,
      identifier: 'book-search-suggestion-$index',
      label:
          '${suggestion.label}，${suggestion.kind.label}，'
          '第 ${index + 1} 项，共 $total 项',
      onTap: onSelected,
      child: ExcludeSemantics(
        child: MouseRegion(
          onEnter: (_) => onHover(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSelected,
            child: SizedBox(
              height: SearchSuggestionPanel.rowHeight,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: ColoredBox(
                  color: active ? palette.greenSoft : palette.surface,
                  child: Stack(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          children: [
                            Icon(
                              suggestion.kind.icon,
                              size: 18,
                              color: palette.green,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text.rich(
                                TextSpan(
                                  children: highlightSuggestion(
                                    suggestion.label,
                                    query,
                                    matchStyle,
                                  ),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: labelStyle,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(suggestion.kind.label, style: kindStyle),
                            SizedBox(
                              width: 16,
                              child: active
                                  ? Icon(
                                      Icons.keyboard_return_rounded,
                                      size: 16,
                                      color: palette.green,
                                    )
                                  : null,
                            ),
                          ],
                        ),
                      ),
                      if (active)
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          width: 3,
                          child: ColoredBox(color: palette.green),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 把 [query] 的首次出现位置标成高亮片段；未命中时整段原样返回。
List<InlineSpan> highlightSuggestion(
  String label,
  String query,
  TextStyle matchStyle,
) {
  final needle = query.trim();
  final start = needle.isEmpty ? -1 : label.indexOf(needle);
  if (start < 0) return <InlineSpan>[TextSpan(text: label)];
  final end = start + needle.length;
  return <InlineSpan>[
    if (start > 0) TextSpan(text: label.substring(0, start)),
    TextSpan(text: label.substring(start, end), style: matchStyle),
    if (end < label.length) TextSpan(text: label.substring(end)),
  ];
}

/// 加载与空态文字：独立于列表项（设计稿 §13.3），最小高 58。
class _SuggestionStatus extends StatelessWidget {
  const _SuggestionStatus({required this.loading, required this.reduceMotion});

  final bool loading;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final style = TextStyle(
      color: palette.muted,
      fontFamily: kShelfSansFallback.first,
      fontFamilyFallback: kShelfSansFallback,
      fontSize: 13,
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 58),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        // 文字已由 liveRegion 播报，这里排除以免重复朗读。
        child: ExcludeSemantics(
          child: Row(
            children: [
              if (loading)
              // 减少动效时取消旋转，只留静态圆环与文字。
              reduceMotion
                  ? SizedBox(
                      width: 17,
                      height: 17,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: palette.line, width: 2),
                        ),
                      ),
                    )
                  : SizedBox(
                      width: 17,
                      height: 17,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: palette.green,
                        backgroundColor: palette.line,
                      ),
                    )
            else
              Icon(Icons.search_rounded, size: 18, color: palette.muted),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                loading ? '正在查找建议…' : '没有匹配的建议，仍可直接搜书',
                style: style,
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }
}
