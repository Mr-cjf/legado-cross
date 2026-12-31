/// 搜书最近提交词：按同文案去重、最多保留 8 条的本地记录。
///
/// 复用 [ReaderStorage] 键值抽象（书架、进度、设置之外的独立键），写入失败
/// 不影响搜书；读取失败或内容损坏按空历史处理。
library;

import 'dart:convert';

import 'reader_storage.dart';

/// 最近提交词记录。
class SearchHistoryStore {
  SearchHistoryStore(this._storage, {this.maxEntries = defaultMaxEntries});

  /// 独立键，与 `reader.shelf.v1` 等既有键同风格；设计稿 U-11 提案。
  static const String storageKey = 'reader.searchHistory.v1';

  /// 最近提交词上限：与框下联想列表上限 8 条一致。
  static const int defaultMaxEntries = 8;

  final ReaderStorage _storage;
  final int maxEntries;

  /// 读取最近提交词，新词在前；不存在或内容损坏时返回空列表。
  Future<List<String>> load() async {
    final raw = await _storage.readString(storageKey);
    if (raw == null || raw.isEmpty) return const <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <String>[];
      final entries = <String>[];
      for (final item in decoded) {
        if (item is! String) continue;
        final term = item.trim();
        if (term.isEmpty || entries.contains(term)) continue;
        entries.add(term);
        if (entries.length >= maxEntries) break;
      }
      return entries;
    } catch (_) {
      return const <String>[];
    }
  }

  /// 写回最近提交词；超出上限的旧词丢弃。
  Future<void> save(List<String> entries) => _storage.writeString(
    storageKey,
    jsonEncode(entries.take(maxEntries).toList(growable: false)),
  );

  /// 清空最近提交词。
  Future<void> clear() => _storage.remove(storageKey);
}

/// 记入一次提交：同文案去重、新词置顶、超出上限截断。
List<String> recordSearchTerm(
  List<String> entries,
  String term, {
  int maxEntries = SearchHistoryStore.defaultMaxEntries,
}) {
  final keyword = term.trim();
  if (keyword.isEmpty || maxEntries <= 0) return entries;
  return <String>[
    keyword,
    ...entries.where((entry) => entry != keyword),
  ].take(maxEntries).toList(growable: false);
}

/// 最近提交词是否逐项相同，用于跳过无变化的写入。
bool sameSearchTerms(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
