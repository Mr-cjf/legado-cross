/// 一次性迁移旧版阅读页内置下载器的遗留记录 `book_downloads.json`。
///
/// 旧版阅读页内置下载器把「已下载章节序号」按书籍 id 写入
/// `<应用支持目录>/book_download/book_downloads.json`（书 id → 章节序号数组，
/// 也兼容旧版本可能写出的 `{"books": {...}}` 外层包装）。M2 起整本下载统一
/// 由 `ReaderDownloadManager` + `ReaderDownloadStore` 管理，本迁移在应用启动
/// 恢复下载状态前运行，把旧记录转成 v2 状态：
///
/// * 旧数据只有章节序号、没有目录总数与图片进度：转成 `paused` 状态，
///   `done` = 去重后的有效序号数，`total` = 0，`currentIndex` = -1，图片计数
///   为 0；用户点「继续 / 开始」后由下载循环按目录重扫并补齐总数与图片。
/// * 已有 v2 状态的书跳过，不覆盖新状态。
/// * 旧章节正文与图片留在共享缓存里，无需搬运。
/// * 全部记录迁移成功后删除旧文件；坏 JSON / 读失败不抛出、不阻塞启动，
///   旧文件保留（数据不丢，下次启动再试）。
///
/// 所有失败一律不向调用方抛出，与 [ReaderDownloadStore] 的兜底语义一致。
library;

import 'dart:convert';
import 'dart:io';

import '../../features/reader/data/reader_models.dart'
    show jsonInt, jsonList, jsonMap;
import 'reader_download_models.dart';
import 'reader_download_store.dart';

/// 旧版下载记录所在的子目录名（位于应用支持目录下）。
const String legacyBookDownloadDirName = 'book_download';

/// 旧版下载记录文件名。
const String legacyBookDownloadFileName = 'book_downloads.json';

/// 旧版下载记录文件：[supportDir]/book_download/book_downloads.json。
File legacyBookDownloadFile(Directory supportDir) {
  return File(
    '${supportDir.path}${Platform.pathSeparator}$legacyBookDownloadDirName'
    '${Platform.pathSeparator}$legacyBookDownloadFileName',
  );
}

/// 一次迁移的结果摘要（用于日志与测试断言）。
class LegacyBookDownloadMigrationResult {
  const LegacyBookDownloadMigrationResult({
    this.migrated = const <String>[],
    this.skipped = const <String>[],
    this.failed = const <String>[],
    this.legacyFileFound = false,
    this.legacyFileRemoved = false,
  });

  /// 本次新建了 v2 状态并校验通过的书 id（按旧文件中的顺序）。
  final List<String> migrated;

  /// 已有 v2 状态、被跳过（不覆盖）的书 id。
  final List<String> skipped;

  /// 写入后读回校验失败、保留旧文件的书 id。
  final List<String> failed;

  /// 是否找到旧文件。
  final bool legacyFileFound;

  /// 是否已删除旧文件（仅全部记录迁移成功时为 true）。
  final bool legacyFileRemoved;
}

/// 把旧版 `book_downloads.json` 迁移为 v2 下载状态。
///
/// 读取 [supportDir] 下的 [legacyBookDownloadFileName]；对每本书，若
/// [store] 还没有 v2 状态，则写入一个 `paused` 状态（`done` = 旧章节序号数，
/// `total` = 0，等待用户继续后重扫补齐）。全部记录处理成功后删除旧文件。
/// 不抛出异常：旧文件不存在 / 坏 JSON / 读写失败都只返回结果摘要。
Future<LegacyBookDownloadMigrationResult> migrateLegacyBookDownloads({
  required Directory supportDir,
  required ReaderDownloadStore store,
  DateTime? now,
}) async {
  final file = legacyBookDownloadFile(supportDir);
  bool exists;
  try {
    exists = await file.exists();
  } catch (_) {
    return const LegacyBookDownloadMigrationResult();
  }
  if (!exists) return const LegacyBookDownloadMigrationResult();

  final Map<String, List<int>> legacy;
  try {
    final raw = await file.readAsString();
    legacy = _parseLegacy(raw);
  } catch (_) {
    // 坏 JSON / 读取失败：不写任何状态、不删旧文件，也不抛出（不阻塞启动）。
    return const LegacyBookDownloadMigrationResult(legacyFileFound: true);
  }

  final migrated = <String>[];
  final skipped = <String>[];
  final failed = <String>[];
  final timestamp = now ?? DateTime.now();
  for (final entry in legacy.entries) {
    final bookId = entry.key;
    ReaderDownloadProgress? existing;
    try {
      existing = await store.load(bookId);
    } catch (_) {
      existing = null;
    }
    if (existing != null) {
      skipped.add(bookId);
      continue;
    }
    final progress = ReaderDownloadProgress(
      bookId: bookId,
      total: 0,
      done: entry.value.length,
      currentIndex: -1,
      status: ReaderDownloadStatus.paused,
      updatedAt: timestamp,
    );
    // save 内部吞掉写入异常，写后读回校验以决定能否安全删除旧文件。
    await store.save(progress);
    final verified = await _loadQuietly(store, bookId);
    if (verified == null || verified.done != progress.done) {
      failed.add(bookId);
      continue;
    }
    migrated.add(bookId);
  }

  var removed = false;
  if (failed.isEmpty) {
    try {
      await file.delete();
      removed = true;
    } catch (_) {
      // 删除失败保留旧文件；下次启动时已存在的 v2 状态会被跳过，不会覆盖。
      removed = false;
    }
  }
  return LegacyBookDownloadMigrationResult(
    migrated: migrated,
    skipped: skipped,
    failed: failed,
    legacyFileFound: true,
    legacyFileRemoved: removed,
  );
}

Future<ReaderDownloadProgress?> _loadQuietly(
  ReaderDownloadStore store,
  String bookId,
) async {
  try {
    return await store.load(bookId);
  } catch (_) {
    return null;
  }
}

/// 解析旧文件：`{bookId: [章节序号...]}`，兼容 `{"books": {...}}` 包装。
///
/// 根节点不是 JSON 对象时抛出 [FormatException]（按坏 JSON 处理）；单本书
/// 的值不是列表或序号全部非法时跳过该书。
Map<String, List<int>> _parseLegacy(String raw) {
  final decoded = jsonDecode(raw);
  final root = jsonMap(decoded);
  if (root == null) {
    throw const FormatException('book_downloads.json 根节点不是对象');
  }
  final books = jsonMap(root['books']) ?? root;
  final result = <String, List<int>>{};
  for (final entry in books.entries) {
    final bookId = entry.key.toString().trim();
    if (bookId.isEmpty) continue;
    final indices = <int>{};
    for (final item in jsonList(entry.value)) {
      final index = jsonInt(item, fallback: -1);
      if (index >= 0) indices.add(index);
    }
    if (indices.isEmpty) continue;
    result[bookId] = indices.toList()..sort();
  }
  return result;
}
