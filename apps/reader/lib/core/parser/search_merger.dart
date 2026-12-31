/// 跨源搜索同书归并：按归一化书名 + 作者合并，并按 `origin` 去重来源。
///
/// 已定决策（交接稿需求文档）：
/// - 同书归并按**去首尾空白并折叠连续空白后的书名 + 作者**合并；
/// - 作者缺失（含仅空白）时保守保留各来源条目，不跨缺失作者合并。
library;

import 'parse_models.dart';

/// 跨源搜索归并后的同书分组。
///
/// [entries] 为该书在各来源的条目（按来源去重、保序），首条为 [primary]。
class SearchBookGroup {
  const SearchBookGroup({required this.entries});

  /// 组内条目（每个条目仍保留自己的 `origin` / `originName` / `bookUrl`）。
  final List<SearchBook> entries;

  /// 首次出现的条目（UI 展示书名/作者/封面等默认取该条）。
  SearchBook get primary => entries.first;

  String get name => primary.name;

  String get author => primary.author;

  /// 组内来源数（每条即一个来源条目）。
  int get sourceCount => entries.length;

  /// 组内去重后的来源键（`SearchBook.origin`，旧书源为 `bookSourceUrl`，
  /// 同址异名书源为各自的 `sourceKey`；忽略空白项，保序）。
  List<String> get origins => _uniqueNonEmpty(entries.map((e) => e.origin));

  /// 组内去重后的来源书源名称（忽略空白项，保序）。
  List<String> get originNames =>
      _uniqueNonEmpty(entries.map((e) => e.originName));
}

List<String> _uniqueNonEmpty(Iterable<String> values) {
  final seen = <String>{};
  final result = <String>[];
  for (final value in values) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) continue;
    if (seen.add(trimmed)) result.add(trimmed);
  }
  return result;
}

/// 归一化归并键片段：去首尾空白并把连续空白折叠为单个空格。
String normalizeSearchKeyPart(String value) =>
    value.trim().replaceAll(RegExp(r'\s+'), ' ');

/// 跨源同书归并，返回按首次出现顺序排列的分组。
///
/// - 书名或作者归一化后为空的条目保守处理：不与其他条目合并，各自单独成组；
/// - 同一合并组内按 `origin`（书源 `sourceKey`，旧书源即 `bookSourceUrl`）去重：
///   已出现过的非空来源仅保留首个条目；同址异名书源 `origin` 不同，视为独立
///   来源各自保留；`origin` 为空时无法判定来源，保留条目不丢弃；
/// - 组顺序按首条出现顺序，组内条目按输入顺序。
List<SearchBookGroup> mergeSearchResults(Iterable<SearchBook> books) {
  final mergedEntries = <String, List<SearchBook>>{};
  final orderedGroups = <SearchBookGroup>[];

  for (final book in books) {
    final name = normalizeSearchKeyPart(book.name);
    final author = normalizeSearchKeyPart(book.author);
    if (name.isEmpty || author.isEmpty) {
      orderedGroups.add(SearchBookGroup(entries: <SearchBook>[book]));
      continue;
    }
    final key = '$name\u0000$author';
    final existing = mergedEntries[key];
    if (existing == null) {
      final entries = <SearchBook>[book];
      mergedEntries[key] = entries;
      orderedGroups.add(SearchBookGroup(entries: entries));
      continue;
    }
    if (_shouldAdd(existing, book)) existing.add(book);
  }

  return <SearchBookGroup>[
    for (final group in orderedGroups)
      SearchBookGroup(entries: List<SearchBook>.unmodifiable(group.entries)),
  ];
}

bool _shouldAdd(List<SearchBook> existing, SearchBook candidate) {
  final origin = candidate.origin.trim();
  if (origin.isEmpty) return true;
  for (final entry in existing) {
    if (entry.origin.trim() == origin) return false;
  }
  return true;
}
