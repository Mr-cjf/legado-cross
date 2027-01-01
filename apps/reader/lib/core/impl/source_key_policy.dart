import '../models/book_source.dart';

/// 批量导入用的可变索引：按（地址, 去空白名称）登记已有书源并维护已占用键。
///
/// 构建一次后每条书源只做常数次哈希查找，批量导入整体为线性；行为与逐条调用
/// [resolveImportedSourceKey] 完全一致：同 url 已有同名（trim 后相等）条目时
/// 沿用其 sourceKey，否则按 [BookSource.allocateSourceKeyInto] 分配新键并立即
/// 登记为已占用。
class ImportedSourceKeyIndex {
  ImportedSourceKeyIndex(Iterable<BookSource> existingSources) {
    for (final source in existingSources) {
      register(source);
    }
  }

  /// （地址, 去空白名称）→ 该对条目的 sourceKey。
  final Map<String, String> _sameNameByPair = <String, String>{};
  final Set<String> _occupiedKeys = <String>{};

  /// 登记一个已存在的书源；同址同名时主键条目（sourceKey == bookSourceUrl）
  /// 优先，与原逐条扫描的选择结果一致。
  void register(BookSource source) {
    _occupiedKeys.add(source.sourceKey);
    final pair = _pairKey(source.bookSourceUrl, source.bookSourceName);
    final current = _sameNameByPair[pair];
    if (current == null || source.sourceKey == source.bookSourceUrl) {
      _sameNameByPair[pair] = source.sourceKey;
    }
  }

  /// 解析应写入的 sourceKey；分配出新键时同步登记为已占用，并登记为该
  /// （地址, 名称）对应的键，使同一索引再次解析同一对时返回同一个键
  /// （同址同名应更新同一条，而不是第二次换成异名键）。
  String resolve({required String canonicalUrl, required String name}) {
    final pair = _pairKey(canonicalUrl, name);
    final sameNameKey = _sameNameByPair[pair];
    if (sameNameKey != null) return sameNameKey;
    final allocated = BookSource.allocateSourceKeyInto(
      canonicalUrl,
      name,
      _occupiedKeys,
    );
    _sameNameByPair[pair] = allocated;
    return allocated;
  }

  static String _pairKey(String url, String name) => '$url\u0000${name.trim()}';
}

/// 按导入条目解析应写入的 sourceKey。
///
/// 规则（确定性，不依赖遍历顺序以外的状态）：
/// - 同 url 已有同名（trim 后相等）条目：更新该条目，保留其 sourceKey；
/// - 否则按 [BookSource.allocateSourceKey] 使用 [canonicalUrl] 或同址异名键，
///   避开已占用键（含已改名兄弟书源保留的旧键）。
///
/// 每条调用都会构建一次索引（O(N)）；批量导入请改用 [ImportedSourceKeyIndex]。
String resolveImportedSourceKey({
  required String canonicalUrl,
  required String name,
  required Iterable<BookSource> existingSources,
}) =>
    ImportedSourceKeyIndex(existingSources)
        .resolve(canonicalUrl: canonicalUrl, name: name);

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
