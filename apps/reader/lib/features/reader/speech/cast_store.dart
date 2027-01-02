/// 角色文档 [CastDocument] 的本地持久化：按书 id 存一份 JSON。
///
/// 读取失败或 JSON 损坏时返回空文档并吞掉异常；写入失败由底层存储兜底，
/// 本层同样不向调用方抛出，避免角色数据问题中断阅读流程。
library;

import 'dart:convert';

import '../data/reader_storage.dart';
import 'cast_models.dart';

/// 角色文档存储：key 为 `reader.cast.v1.<bookId>`（bookId 原样拼接）。
class CastStore {
  CastStore(this._storage);

  final ReaderStorage _storage;

  /// 存储键前缀。
  static const String keyPrefix = 'reader.cast.v1.';

  /// 指定书 id 对应的存储键。
  String keyFor(String bookId) => '$keyPrefix$bookId';

  /// 读取角色文档；无数据、损坏或读取异常时返回 [CastDocument.empty]。
  Future<CastDocument> load(String bookId) async {
    try {
      final raw = await _storage.readString(keyFor(bookId));
      if (raw == null || raw.trim().isEmpty) {
        return CastDocument.empty(bookId);
      }
      final doc = CastDocument.fromJson(jsonDecode(raw));
      // 键即归属：存储内 bookId 与请求不一致（复制 / 旧数据污染）时仍归属请求的 bookId。
      return doc.copyWith(bookId: bookId);
    } catch (_) {
      return CastDocument.empty(bookId);
    }
  }

  /// 保存角色文档（含 `updatedAt` 时间戳）；异常吞掉不抛出。
  Future<void> save(CastDocument doc) async {
    try {
      await _storage.writeString(keyFor(doc.bookId), jsonEncode(doc.toJson()));
    } catch (_) {
      // 写入失败不向调用方抛出：阅读流程不因角色数据落盘失败而中断。
    }
  }
}
