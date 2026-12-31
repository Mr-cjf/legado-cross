import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../parser/parse_models.dart';
import '../parser/source_parser.dart';
import '../persistence/atomic_json_store.dart';

/// 发现目录缓存中的单个书源条目：解析指纹、保存时间与分类列表。
class DiscoverCatalogEntry {
  const DiscoverCatalogEntry({
    required this.sourceKey,
    required this.exploreUrlFingerprint,
    required this.savedAtMs,
    required this.entries,
  });

  /// 书源身份键（`BookSource.sourceKey`）。
  final String sourceKey;

  /// 保存时 `exploreUrl` 的指纹（见 [DiscoverCatalogCache.fingerprintOf]）。
  final String exploreUrlFingerprint;

  /// 保存时间（Unix 毫秒）。
  final int savedAtMs;

  /// 解析后的发现分类（可直接交给发现页展示）。
  final List<ExploreCategory> entries;
}

/// 发现分类（`exploreUrl` 解析结果）持久化缓存。
///
/// 本地优先：发现页先读本缓存直接展示分类，只有缓存缺失或 `exploreUrl`
/// 指纹变化时才联网解析；用户显式刷新时强制联网并覆盖缓存。
///
/// 存储格式（顶层 JSON 对象，由 [AtomicJsonStore] 原子落盘）：
/// ```json
/// {
///   "schemaVersion": 1,
///   "sources": {
///     "<sourceKey>": {
///       "exploreUrlFingerprint": "<sha256>",
///       "savedAtMs": 1700000000000,
///       "entries": [{"title": "...", "url": "...", "type": "link", ...}]
///     }
///   }
/// }
/// ```
/// 所有读写走同一条串行队列，避免并发读改写丢更新。
class DiscoverCatalogCache {
  DiscoverCatalogCache(this._store, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// 当前存储格式版本。
  static const int schemaVersion = 1;

  static const String _sourcesField = 'sources';

  final AtomicJsonStore _store;
  final DateTime Function() _clock;
  Future<void> _queue = Future<void>.value();

  /// 计算 `exploreUrl` 的稳定指纹（SHA-256 十六进制；null 视为空串）。
  static String fingerprintOf(String? exploreUrl) =>
      sha256.convert(utf8.encode(exploreUrl ?? '')).toString();

  /// 读取全部缓存条目（按 sourceKey 索引）。
  ///
  /// 主文件/备份均损坏或格式不符时返回空表（缓存是纯优化，不阻断发现页）。
  Future<Map<String, DiscoverCatalogEntry>> load() {
    return _serialized(() async {
      final value = await _readValue();
      return _decode(value);
    });
  }

  /// 写入单个书源的分类缓存（覆盖同 sourceKey 旧条目，保留其他源）。
  Future<void> save(
    String sourceKey,
    String fingerprint,
    List<ExploreCategory> entries,
  ) {
    return _serialized(() async {
      final value = await _readValue();
      final sources = _sourcesOf(value);
      sources[sourceKey] = <String, Object?>{
        'exploreUrlFingerprint': fingerprint,
        'savedAtMs': _clock().millisecondsSinceEpoch,
        'entries': <Object?>[
          for (final entry in entries) _encodeEntry(entry),
        ],
      };
      await _writeSources(sources);
    });
  }

  /// 删除不在 [existingKeys] 中的孤儿缓存（书源被删或关闭发现时清理）。
  Future<void> removeMissing(Set<String> existingKeys) {
    return _serialized(() async {
      final value = await _readValue();
      final sources = _sourcesOf(value);
      final stale = sources.keys
          .where((key) => !existingKeys.contains(key))
          .toList(growable: false);
      if (stale.isEmpty) return;
      for (final key in stale) {
        sources.remove(key);
      }
      await _writeSources(sources);
    });
  }

  /// 清空全部发现目录缓存。
  Future<void> clear() {
    return _serialized(() async {
      await _writeSources(<String, Object?>{});
    });
  }

  /// 串行化本实例上的所有读写，保证读-改-写原子性。
  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<Map<String, Object?>> _readValue() async {
    try {
      final stored = await _store.read();
      return stored.value;
    } on AtomicStoreCorruptException {
      return <String, Object?>{};
    }
  }

  Future<void> _writeSources(Map<String, Object?> sources) {
    return _store.write(<String, Object?>{
      'schemaVersion': schemaVersion,
      _sourcesField: sources,
    });
  }

  /// 取顶层 `sources` 对象；版本或结构不符时视为无缓存（写回时重置为当前版本）。
  Map<String, Object?> _sourcesOf(Map<String, Object?> value) {
    if (value['schemaVersion'] != schemaVersion) return <String, Object?>{};
    final raw = value[_sourcesField];
    if (raw is! Map) return <String, Object?>{};
    return Map<String, Object?>.from(raw);
  }

  Map<String, DiscoverCatalogEntry> _decode(Map<String, Object?> value) {
    final sources = _sourcesOf(value);
    final result = <String, DiscoverCatalogEntry>{};
    for (final item in sources.entries) {
      final raw = item.value;
      if (raw is! Map) continue;
      final fingerprint = raw['exploreUrlFingerprint'];
      final savedAt = raw['savedAtMs'];
      final rawEntries = raw['entries'];
      if (fingerprint is! String || rawEntries is! List) continue;
      final entries = <ExploreCategory>[];
      for (final rawEntry in rawEntries) {
        final category = _decodeEntry(rawEntry);
        if (category != null) entries.add(category);
      }
      if (entries.isEmpty) continue;
      result[item.key] = DiscoverCatalogEntry(
        sourceKey: item.key,
        exploreUrlFingerprint: fingerprint,
        savedAtMs: savedAt is int ? savedAt : 0,
        entries: entries,
      );
    }
    return result;
  }

  Map<String, Object?> _encodeEntry(ExploreCategory entry) {
    return <String, Object?>{
      'title': entry.title,
      'url': entry.url,
      'type': entry.type.name,
      if (entry.action.isNotEmpty) 'action': entry.action,
      if (entry.style != null) 'style': entry.style,
      if (entry.infoMap != null) 'infoMap': entry.infoMap,
    };
  }

  ExploreCategory? _decodeEntry(Object? raw) {
    if (raw is! Map) return null;
    final title = raw['title'];
    final url = raw['url'];
    if (title is! String || url is! String) return null;
    final style = raw['style'];
    final infoMap = raw['infoMap'];
    final action = raw['action'];
    return ExploreCategory(
      title: title,
      url: url,
      type: _decodeType(raw['type'], title: title, url: url),
      action: action is String ? action : '',
      style: style,
      infoMap: infoMap,
      layout: SourceParser.parseExploreLayout(style),
      infoFields: SourceParser.parseExploreInfoFields(infoMap),
    );
  }

  ExploreEntryType _decodeType(
    Object? rawType, {
    required String title,
    required String url,
  }) {
    switch (rawType) {
      case 'button':
        return ExploreEntryType.button;
      case 'title':
        return ExploreEntryType.title;
      case 'link':
        return ExploreEntryType.link;
    }
    if (url.trim().isEmpty && title.trim().isNotEmpty) {
      return ExploreEntryType.title;
    }
    return ExploreEntryType.link;
  }
}
