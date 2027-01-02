/// 整本下载状态持久化：每本书一个键 `reader.download.state.v2.<bookId>`，
/// 写入 [ReaderStorage]（与书籍、进度、章节缓存共用同一存储实现）。
///
/// 读取时优先读 v2；v2 不存在或损坏时回退读取 v1
/// （`reader.download.state.v1.<bookId>`），按 [ReaderDownloadProgress.migratedFromV1]
/// 迁移为 v2 并尽力写回、清理 v1 旧键。
///
/// 写入（[save]）成功后会清理同一本书的 v1 旧键，删除（[remove]）同时清理
/// v2 与 v1：避免 v2 写出或删除后仍遗留 v1 孤儿记录，被后续迁移 / 回退读到
/// 过期状态。
///
/// 读取失败（缺失、损坏、类型不符）一律返回 null，不向调用方抛出；写入失败
/// 同样不抛出（与 [ReaderStorage] 的兜底语义一致），下载任务本身不受影响。
library;

import 'dart:convert';

import '../../features/reader/data/reader_storage.dart';
import 'reader_download_models.dart';

/// 整本下载状态存储。
class ReaderDownloadStore {
  ReaderDownloadStore({required this._storage});

  final ReaderStorage _storage;

  /// 存储键前缀（随后直接拼书籍 id）。
  static const String keyPrefix = 'reader.download.state.v2.';

  /// v1 旧键前缀：仅用于读取迁移与清理。
  static const String legacyKeyPrefix = 'reader.download.state.v1.';

  /// [bookId] 对应的存储键。
  static String keyFor(String bookId) => '$keyPrefix$bookId';

  /// [bookId] 对应的 v1 旧存储键。
  static String legacyKeyFor(String bookId) => '$legacyKeyPrefix$bookId';

  /// 读取某本书的下载状态；缺失或损坏时返回 null。
  ///
  /// v2 不存在 / 损坏时回退 v1 并迁移；迁移结果尽力写回 v2 并删除 v1 键，
  /// 写回失败不影响本次返回的迁移结果。
  Future<ReaderDownloadProgress?> load(String bookId) async {
    final current = await _read(keyFor(bookId), bookId);
    if (current != null) return current;
    final legacy = await _read(legacyKeyFor(bookId), bookId);
    if (legacy == null) return null;
    final migrated = legacy.migratedFromV1();
    try {
      await _storage.writeString(
        keyFor(bookId),
        jsonEncode(migrated.toJson()),
      );
      await _storage.remove(legacyKeyFor(bookId));
    } catch (_) {
      // 迁移写回失败只影响下次恢复的迁移时机，本次仍返回迁移后的状态。
    }
    return migrated;
  }

  Future<ReaderDownloadProgress?> _read(String key, String bookId) async {
    try {
      final raw = await _storage.readString(key);
      if (raw == null || raw.trim().isEmpty) return null;
      final progress = ReaderDownloadProgress.tryFromJson(jsonDecode(raw));
      if (progress == null) return null;
      // 键里的书籍 id 为准：内容里的 id 不一致时视为损坏，避免张冠李戴。
      if (progress.bookId != bookId) return null;
      return progress;
    } catch (_) {
      // 读取或解析失败按「没有记录」处理，不影响启动。
      return null;
    }
  }

  /// 保存下载状态（写入失败不抛出）；v2 写成功后清理同一本书的 v1 旧键。
  Future<void> save(ReaderDownloadProgress progress) async {
    try {
      await _storage.writeString(
        keyFor(progress.bookId),
        jsonEncode(progress.toJson()),
      );
    } catch (_) {
      // 写入失败不影响内存中的下载进度与任务本身；保留 v1 旧键作为兜底。
      return;
    }
    // v2 已落盘，尽力清理 v1 孤儿键；清理失败不影响本次保存（下次 save /
    // remove / load 迁移时会再清理）。
    try {
      await _storage.remove(legacyKeyFor(progress.bookId));
    } catch (_) {
      // 旧键清理失败不抛出。
    }
  }

  /// 删除某本书的下载状态（取消后彻底清理时使用）；同时清理 v1 旧键。
  Future<void> remove(String bookId) async {
    try {
      await _storage.remove(keyFor(bookId));
    } catch (_) {
      // 删除失败不抛出。
    }
    // v1 旧键可能作为孤儿残留（旧版本写入 / 迁移写回失败），一并清理。
    try {
      await _storage.remove(legacyKeyFor(bookId));
    } catch (_) {
      // 旧键删除失败不抛出。
    }
  }
}
