import '../models/book_source.dart';

/// 按导入条目解析应写入的 sourceKey。
///
/// 规则（确定性，不依赖遍历顺序以外的状态）：
/// - 同 url 已有同名（trim 后相等）条目：更新该条目，保留其 sourceKey；
/// - 否则按 [BookSource.allocateSourceKey] 使用 [canonicalUrl] 或同址异名键，
///   避开已占用键（含已改名兄弟书源保留的旧键）。
String resolveImportedSourceKey({
  required String canonicalUrl,
  required String name,
  required Iterable<BookSource> existingSources,
}) {
  final normalizedName = name.trim();
  BookSource? sameName;
  for (final source in existingSources) {
    if (source.bookSourceUrl != canonicalUrl) continue;
    if (source.bookSourceName.trim() != normalizedName) continue;
    if (sameName == null || source.sourceKey == source.bookSourceUrl) {
      sameName = source;
    }
  }
  if (sameName != null) return sameName.sourceKey;
  return BookSource.allocateSourceKey(
    canonicalUrl,
    name,
    existingSources.map((source) => source.sourceKey),
  );
}

/// 兼容选择器解析：先 sourceKey 精确匹配，再回退首个同 bookSourceUrl 条目。
String? resolveSourceSelectorKey(
  Iterable<BookSource> sources,
  String selector,
) {
  for (final source in sources) {
    if (source.sourceKey == selector) return source.sourceKey;
  }
  for (final source in sources) {
    if (source.bookSourceUrl == selector) return source.sourceKey;
  }
  return null;
}

/// 单条保存的目标键解析。
///
/// 正常情况直接使用 `source.sourceKey`；仅当对象未携带独立键
/// （sourceKey == bookSourceUrl）且同址存在同名条目、而 url 主键槽位名称不一致时，
/// 路由到已存在的同名条目，避免 `toJson`→`fromJson` 往返丢键后误覆盖主条目。
String resolveSaveTargetKey(
  Map<String, BookSource> sources,
  BookSource source,
) {
  final key = source.sourceKey;
  if (key != source.bookSourceUrl) return key;
  final atKey = sources[key];
  final incomingName = source.bookSourceName.trim();
  if (atKey != null && atKey.bookSourceName.trim() == incomingName) {
    return key;
  }
  for (final existing in sources.values) {
    if (existing.bookSourceUrl != source.bookSourceUrl) continue;
    if (existing.bookSourceName.trim() != incomingName) continue;
    if (existing.sourceKey == key) continue;
    return existing.sourceKey;
  }
  return key;
}
