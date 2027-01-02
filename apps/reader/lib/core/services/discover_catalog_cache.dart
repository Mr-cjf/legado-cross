import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

/// [DiscoverCatalogCache.saveAll] 一次批量写入中的单个书源内容。
///
/// 同一批次的多个书源会被合并进同一次整文件写入，避免逐源「读全文件 →
/// 改一个键 → 写回」造成的重复整文件 I/O。
class DiscoverCacheWrite {
  const DiscoverCacheWrite({
    required this.sourceKey,
    required this.fingerprint,
    required this.entries,
  });

  /// 书源身份键（`BookSource.sourceKey`）。
  final String sourceKey;

  /// 保存时 `exploreUrl` 的指纹（见 [DiscoverCatalogCache.fingerprintOf]）。
  final String fingerprint;

  /// 解析后的发现分类列表。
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
/// 所有读写走同一条串行队列，避免并发读改写丢更新；同一批次的多个书源
/// 用 [saveAll] 合并为一次写盘。读取支持只反序列化单个书源（[loadOne]），
/// 发现页在用户展开某个书源时才按需取用。
class DiscoverCatalogCache {
  DiscoverCatalogCache(this._store, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// 当前存储格式版本。
  static const int schemaVersion = 1;

  static const String _sourcesField = 'sources';

  final AtomicJsonStore _store;
  final DateTime Function() _clock;
  Future<void> _queue = Future<void>.value();

  /// 最近一次成功读取或写入后的顶层缓存值及其主文件磁盘指纹。
  ///
  /// 命中且主文件指纹未变时，[load]/[loadOne] 直接复用内存值，避免按需
  /// 展开多个书源时反复读盘并全量 JSON 解码；写入失败不会更新快照，快照
  /// 继续对应磁盘上的旧内容。主文件被外部改动（大小或修改时间变化）时
  /// 自动回退为重新读取，保持缺失/损坏的读取语义。
  _Snapshot? _snapshot;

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

  /// 读取并反序列化单个书源的分类缓存（按需读取）。
  ///
  /// 指纹不匹配、源不存在、条目解码后为空，或缓存文件缺失/损坏/版本不符时
  /// 返回 null；命中时只把目标源的 `entries` 反序列化为 [ExploreCategory]
  /// 列表，不解析其他书源。
  Future<List<ExploreCategory>?> loadOne(
    String sourceKey, {
    required String fingerprint,
  }) {
    return _serialized(() async {
      final value = await _readValue();
      return _decodeOne(value, sourceKey, fingerprint);
    });
  }

  /// 写入单个书源的分类缓存（覆盖同 sourceKey 旧条目，保留其他源）。
  ///
  /// 等价于 [saveAll] 传入单个 [DiscoverCacheWrite]。
  Future<void> save(
    String sourceKey,
    String fingerprint,
    List<ExploreCategory> entries,
  ) {
    return saveAll(<DiscoverCacheWrite>[
      DiscoverCacheWrite(
        sourceKey: sourceKey,
        fingerprint: fingerprint,
        entries: entries,
      ),
    ]);
  }

  /// 批量写入多个书源的分类缓存：同一批次只读一次、只落盘一次。
  ///
  /// 读全文件 → 在内存中合并所有键（同一 sourceKey 后者覆盖前者，其余源
  /// 保留）→ 一次写回；[writes] 为空时直接返回，不读取也不写盘。写失败
  /// 按原语义上抛，由调用方 catch。
  Future<void> saveAll(Iterable<DiscoverCacheWrite> writes) {
    final pending = writes.toList(growable: false);
    if (pending.isEmpty) return Future<void>.value();
    return _serialized(() async {
      final value = await _readValue();
      final sources = _sourcesOf(value);
      for (final write in pending) {
        sources[write.sourceKey] = <String, Object?>{
          'exploreUrlFingerprint': write.fingerprint,
          'savedAtMs': _clock().millisecondsSinceEpoch,
          'entries': <Object?>[
            for (final entry in write.entries) _encodeEntry(entry),
          ],
        };
      }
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
    final snapshot = _snapshot;
    if (snapshot != null && await _matchesDisk(snapshot)) {
      return snapshot.value;
    }
    Map<String, Object?> value;
    try {
      final stored = await _store.read();
      value = stored.value;
    } on AtomicStoreCorruptException {
      value = <String, Object?>{};
    }
    _snapshot = await _captureSnapshot(value);
    return value;
  }

  Future<void> _writeSources(Map<String, Object?> sources) async {
    final value = <String, Object?>{
      'schemaVersion': schemaVersion,
      _sourcesField: sources,
    };
    await _store.write(value);
    // 仅在本批次写入成功后同步快照；写失败时快照保持为磁盘上的旧内容。
    _snapshot = await _captureSnapshot(value);
  }

  /// 记录当前主文件的大小与修改时间；取不到时返回 null（不启用快照）。
  Future<_Snapshot?> _captureSnapshot(Map<String, Object?> value) async {
    try {
      final stat = await File(_store.path).stat();
      if (stat.type != FileSystemEntityType.file) return null;
      return _Snapshot(value: value, size: stat.size, modified: stat.modified);
    } catch (_) {
      return null;
    }
  }

  /// 快照对应的磁盘指纹是否仍与主文件一致。
  Future<bool> _matchesDisk(_Snapshot snapshot) async {
    try {
      final stat = await File(_store.path).stat();
      return stat.type == FileSystemEntityType.file &&
          stat.size == snapshot.size &&
          stat.modified == snapshot.modified;
    } catch (_) {
      return false;
    }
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
      final entries = _decodeEntries(rawEntries);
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

  /// 只解码目标书源；指纹不匹配、源不存在或条目为空时返回 null。
  List<ExploreCategory>? _decodeOne(
    Map<String, Object?> value,
    String sourceKey,
    String fingerprint,
  ) {
    final raw = _sourcesOf(value)[sourceKey];
    if (raw is! Map) return null;
    if (raw['exploreUrlFingerprint'] != fingerprint) return null;
    final rawEntries = raw['entries'];
    if (rawEntries is! List) return null;
    final entries = _decodeEntries(rawEntries);
    if (entries.isEmpty) return null;
    return entries;
  }

  List<ExploreCategory> _decodeEntries(List<Object?> rawEntries) {
    final entries = <ExploreCategory>[];
    for (final rawEntry in rawEntries) {
      final category = _decodeEntry(rawEntry);
      if (category != null) entries.add(category);
    }
    return entries;
  }

  Map<String, Object?> _encodeEntry(ExploreCategory entry) {
    return <String, Object?>{
      'title': entry.title,
      'url': entry.url,
      'type': entry.type.name,
      if (entry.action.isNotEmpty) 'action': entry.action,
      if (entry.style != null) 'style': _copyJsonValue(entry.style),
      if (entry.infoMap != null) 'infoMap': _copyJsonValue(entry.infoMap),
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
      style: _copyJsonValue(style),
      infoMap: _copyJsonValue(infoMap),
      layout: SourceParser.parseExploreLayout(style),
      infoFields: SourceParser.parseExploreInfoFields(infoMap),
    );
  }

  /// 深拷贝缓存中的 JSON 值（Map / List），避免调用方修改返回的分类内容
  /// 反向污染内存快照。
  Object? _copyJsonValue(Object? raw) {
    if (raw is Map) {
      return <String, Object?>{
        for (final item in raw.entries)
          '${item.key}': _copyJsonValue(item.value),
      };
    }
    if (raw is List) {
      return <Object?>[
        for (final item in raw) _copyJsonValue(item),
      ];
    }
    return raw;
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

/// 顶层缓存值及其对应主文件的磁盘指纹（大小、修改时间）。
class _Snapshot {
  const _Snapshot({
    required this.value,
    required this.size,
    required this.modified,
  });

  final Map<String, Object?> value;
  final int size;
  final DateTime modified;
}
