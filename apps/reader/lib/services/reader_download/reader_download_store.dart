/// 整本下载状态持久化：每本书一个键 `reader.download.state.v1.<bookId>`，
/// 写入 [ReaderStorage]（与书籍、进度、章节缓存共用同一存储实现）。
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
  static const String keyPrefix = 'reader.download.state.v1.';

  /// [bookId] 对应的存储键。
  static String keyFor(String bookId) => '$keyPrefix$bookId';

  /// 读取某本书的下载状态；缺失或损坏时返回 null。
  Future<ReaderDownloadProgress?> load(String bookId) async {
    try {
      final raw = await _storage.readString(keyFor(bookId));
      if (raw == null || raw.trim().isEmpty) return null;
      final progress = ReaderDownloadProgress.tryFromJson(jsonDecode(raw));
      if (progress == null) return null;
      // 键里的书籍 id 为准：内容里的 id 不一致时视为损坏，避免张冠李戴。
      if (progress.bookId != bookId) return null;
      return progress;
    } catch (_) {
      // 读取或解析失败按「没有下载状态」处理，不影响启动。
      return null;
    }
  }

  /// 保存下载状态（写入失败不抛出）。
  Future<void> save(ReaderDownloadProgress progress) async {
    try {
      await _storage.writeString(
        keyFor(progress.bookId),
        jsonEncode(progress.toJson()),
      );
    } catch (_) {
      // 写入失败不影响内存中的下载进度与任务本身。
    }
  }

  /// 删除某本书的下载状态（取消后彻底清理时使用）。
  Future<void> remove(String bookId) async {
    try {
      await _storage.remove(keyFor(bookId));
    } catch (_) {
      // 删除失败不抛出。
    }
  }
}
