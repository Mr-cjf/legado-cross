/// 缓存占用统计：图片可淘汰层、离线固定层、整本下载章节正文三个口径。
///
/// 只读统计，不修改任何缓存内容，供缓存管理页展示（后续按书清理也复用这里
/// 的定位方式）：
/// - 可淘汰图片层：委托 [ReaderImageCache.totalBytes]（缓存目录下 `.img`
///   文件总字节数），上限见设置项 `imageCacheMaxBytes`；
/// - 离线固定层：委托 [ReaderImageOfflineStore.downloadedBytes]（`pinned/`
///   下全部 `.img` 文件总字节数），上限见设置项 `imagePinnedMaxBytes`；
/// - 章节正文：扫描存储的文件实现目录（`reader_store/`）里文件名为
///   `reader.chapter.v2.*.json` 的章节缓存存储文件，按文件字节数（含存储
///   封装）累加；内存实现没有磁盘文件，该口径记为 0。
///
/// 按书定位：存储文件名由「键的安全前缀截断 + 双哈希」组成，仅凭文件名无法
/// 可靠区分同前缀的不同书，因此 [ReaderCacheStatsService.chapterBodyBytesForBook]
/// 读取文件内容里的 `k`（完整存储键 `reader.chapter.v2.<bookId>#<index>`）精确
/// 匹配；本期不做按书清理，只提供统计与定位依据。
library;

import 'dart:convert';
import 'dart:io';

import 'reader_image_cache.dart';
import 'reader_image_offline_store.dart';
import 'reader_storage.dart';

/// 缓存占用快照（单位：字节）。
class ReaderCacheStats {
  const ReaderCacheStats({
    required this.evictableImageBytes,
    required this.pinnedImageBytes,
    required this.chapterBodyBytes,
  });

  /// 无任何占用（未注入统计服务时的兜底）。
  static const ReaderCacheStats zero = ReaderCacheStats(
    evictableImageBytes: 0,
    pinnedImageBytes: 0,
    chapterBodyBytes: 0,
  );

  /// 可淘汰图片缓存占用（LRU 层，配额见 `imageCacheMaxBytes`）。
  final int evictableImageBytes;

  /// 离线固定层图片占用（按 bookHash 固定保存，配额见 `imagePinnedMaxBytes`）。
  final int pinnedImageBytes;

  /// 整本下载 / 预取的章节正文缓存占用（`reader.chapter.v2.*`）。
  final int chapterBodyBytes;

  /// 三项之和。
  int get totalBytes =>
      evictableImageBytes + pinnedImageBytes + chapterBodyBytes;
}

/// 缓存占用统计服务：三个量化接口 + 快照 + 按书章节占用。
class ReaderCacheStatsService {
  const ReaderCacheStatsService({
    required this.imageCache,
    required this.offlineStore,
    required this.storage,
  });

  final ReaderImageCache imageCache;
  final ReaderImageOfflineStore offlineStore;
  final ReaderStorage storage;

  /// 章节正文缓存的存储键前缀（与 `ReaderContentRepository.chapterKey` 一致，
  /// 当前章节缓存 schema 版本为 v2）。
  static const String chapterKeyPrefix = 'reader.chapter.v2.';

  /// 可淘汰图片缓存当前占用（字节）。
  Future<int> evictableImageBytes() => imageCache.totalBytes();

  /// 离线固定层当前占用（字节）。
  Future<int> pinnedImageBytes() => offlineStore.downloadedBytes();

  /// 整本下载 / 预取的章节正文缓存当前占用（字节）。
  ///
  /// 只统计 [storage] 为 [FileReaderStorage] 时的磁盘文件；其它实现（如
  /// 内存存储）没有磁盘占用，返回 0。
  Future<int> chapterBodyBytes() async {
    final dir = _storeDirectory();
    if (dir == null) return 0;
    return _sumChapterFiles(dir, keyPrefixFilter: null);
  }

  /// 指定书 [bookId] 的章节正文缓存占用（字节）；没有章节缓存时返回 0。
  ///
  /// 为后续「按书清理章节缓存」留口：按存储文件内容里的完整存储键
  /// `reader.chapter.v2.<bookId>#<index>` 精确匹配，避免仅凭被截断 + 哈希的
  /// 文件名误判到同前缀的其它书。
  Future<int> chapterBodyBytesForBook(String bookId) async {
    final dir = _storeDirectory();
    if (dir == null) return 0;
    return _sumChapterFiles(
      dir,
      keyPrefixFilter: '$chapterKeyPrefix$bookId#',
    );
  }

  /// 三项占用快照（一次取齐，供缓存管理页展示与总量计算）。
  Future<ReaderCacheStats> snapshot() async {
    final evictable = await evictableImageBytes();
    final pinned = await pinnedImageBytes();
    final chapter = await chapterBodyBytes();
    return ReaderCacheStats(
      evictableImageBytes: evictable,
      pinnedImageBytes: pinned,
      chapterBodyBytes: chapter,
    );
  }

  Directory? _storeDirectory() {
    final current = storage;
    if (current is FileReaderStorage) return current.directory;
    return null;
  }

  /// 累加目录内章节缓存存储文件的字节数；[keyPrefixFilter] 非空时只统计
  /// 存储键以该前缀开头的章节。
  Future<int> _sumChapterFiles(
    Directory dir, {
    required String? keyPrefixFilter,
  }) async {
    var total = 0;
    try {
      if (!await dir.exists()) return 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (!name.startsWith(chapterKeyPrefix) || !name.endsWith('.json')) {
          continue;
        }
        if (keyPrefixFilter != null &&
            !await _keyStartsWith(entity, keyPrefixFilter)) {
          continue;
        }
        try {
          total += await entity.length();
        } on FileSystemException {
          // 统计期间文件被删除：跳过该项。
          continue;
        }
      }
    } on FileSystemException {
      // 目录不可读：按已统计到的部分返回，不向调用方抛出。
    }
    return total;
  }

  /// 读取存储文件内容（`{"k": key, "v": value}`），判断完整存储键是否以
  /// [prefix] 开头；读取或解析失败返回 false。
  Future<bool> _keyStartsWith(File file, String prefix) async {
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return false;
      final key = decoded['k'];
      return key is String && key.startsWith(prefix);
    } catch (_) {
      return false;
    }
  }
}
