import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/reader_download/reader_download_models.dart';
import 'package:legado_cross/services/reader_download/reader_download_store.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  const bookId = 'net::book';

  ReaderDownloadProgress progress({
    ReaderDownloadStatus status = ReaderDownloadStatus.running,
  }) {
    return ReaderDownloadProgress(
      bookId: bookId,
      total: 10,
      done: 4,
      currentIndex: 4,
      errorCount: 1,
      status: status,
      updatedAt: now,
    );
  }

  test('存储键格式：reader.download.state.v2.<bookId>', () {
    expect(ReaderDownloadStore.keyPrefix, 'reader.download.state.v2.');
    expect(
      ReaderDownloadStore.keyFor(bookId),
      'reader.download.state.v2.$bookId',
    );
    expect(
      ReaderDownloadStore.keyFor(bookId),
      startsWith('reader.download.state.v2.'),
    );
  });

  test('保存与读取：写入存储键并原样读回', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    final saved = progress();

    await store.save(saved);

    expect(storage.snapshot.keys, <String>['reader.download.state.v2.$bookId']);
    final decoded = jsonDecode(storage.snapshot.values.single) as Map;
    expect(decoded['bookId'], bookId);
    expect(decoded['status'], 'running');

    final loaded = await store.load(bookId);
    expect(loaded, saved);
  });

  test('没有记录时读取返回 null', () async {
    final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
    expect(await store.load(bookId), isNull);
  });

  test('损坏内容视为没有记录，不抛出异常', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);

    await storage.writeString(ReaderDownloadStore.keyFor(bookId), '{坏掉的 JSON');
    expect(await store.load(bookId), isNull);

    await storage.writeString(
      ReaderDownloadStore.keyFor(bookId),
      jsonEncode(<String, dynamic>{'bookId': ''}),
    );
    expect(await store.load(bookId), isNull);

    await storage.writeString(ReaderDownloadStore.keyFor(bookId), '');
    expect(await store.load(bookId), isNull);
  });

  test('内容里的书 id 与键不一致时视为无效', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await storage.writeString(
      ReaderDownloadStore.keyFor('other-book'),
      jsonEncode(progress(status: ReaderDownloadStatus.completed).toJson()),
    );

    expect(await store.load('other-book'), isNull);
  });

  test('未知状态与缺失字段按安全默认值读取', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await storage.writeString(
      ReaderDownloadStore.keyFor(bookId),
      jsonEncode(<String, dynamic>{'bookId': bookId, 'status': '未来版本的状态'}),
    );

    final loaded = await store.load(bookId);
    expect(loaded, isNotNull);
    expect(loaded!.status, ReaderDownloadStatus.idle);
    expect(loaded.total, 0);
    expect(loaded.done, 0);
    expect(loaded.currentIndex, -1);
  });

  test('覆盖写入保留最后一次状态', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);

    await store.save(progress());
    await store.save(progress(status: ReaderDownloadStatus.paused));

    expect((await store.load(bookId))!.status, ReaderDownloadStatus.paused);
    expect(storage.snapshot, hasLength(1));
  });

  test('删除记录后读取返回 null', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await store.save(progress());

    await store.remove(bookId);

    expect(await store.load(bookId), isNull);
    expect(storage.snapshot, isEmpty);
  });

  test('存储写入失败不向外抛出（由 ReaderStorage 兜底）', () async {
    final store = ReaderDownloadStore(storage: _ThrowingStorage());

    await expectLater(store.save(progress()), completes);
    await expectLater(store.load(bookId), completion(isNull));
    await expectLater(store.remove(bookId), completes);
  });

  test('v1 迁移：completed 迁移为 paused（图片未下载），写回 v2 并清理 v1 键', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    final legacy = progress(status: ReaderDownloadStatus.completed);
    await storage.writeString(
      ReaderDownloadStore.legacyKeyFor(bookId),
      jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'bookId': bookId,
        'status': 'completed',
        'total': 10,
        'done': 10,
        'currentIndex': -1,
        'errorCount': 1,
        'updatedAt': now.millisecondsSinceEpoch,
      }),
    );

    final loaded = await store.load(bookId);

    expect(loaded, isNotNull);
    expect(loaded!.status, ReaderDownloadStatus.paused, reason: 'v1 只完成正文，图片待补');
    expect(loaded.done, 10);
    expect(loaded.total, 10);
    expect(loaded.errorCount, 1);
    expect(loaded.imagesTotal, 0);
    expect(loaded.imagesDone, 0);
    expect(loaded.imagesFailed, 0);
    expect(loaded, isNot(equals(legacy)));
    expect(storage.snapshot.keys, isNot(contains(ReaderDownloadStore.legacyKeyFor(bookId))));
    expect(storage.snapshot.keys, contains(ReaderDownloadStore.keyFor(bookId)));
    // 迁移已持久化：再次读取直接命中 v2。
    expect(await store.load(bookId), loaded);
  });

  test('v1 迁移：completedWithErrors 同样转为 paused，其余状态原样保留', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await storage.writeString(
      ReaderDownloadStore.legacyKeyFor(bookId),
      jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'bookId': bookId,
        'status': 'completedWithErrors',
        'total': 4,
        'done': 3,
        'errorCount': 2,
        'updatedAt': now.millisecondsSinceEpoch,
      }),
    );
    final migrated = (await store.load(bookId))!;
    expect(migrated.status, ReaderDownloadStatus.paused);
    expect(migrated.done, 3);
    expect(migrated.errorCount, 2);

    final other = 'another-book';
    await storage.writeString(
      ReaderDownloadStore.legacyKeyFor(other),
      jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'bookId': other,
        'status': 'paused',
        'total': 4,
        'done': 1,
        'updatedAt': now.millisecondsSinceEpoch,
      }),
    );
    final kept = (await store.load(other))!;
    expect(kept.status, ReaderDownloadStatus.paused);
    expect(kept.done, 1);
  });

  test('v2 优先于 v1：存在 v2 时读取 v2；save 后清理 v1 孤儿键', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await storage.writeString(
      ReaderDownloadStore.legacyKeyFor(bookId),
      jsonEncode(<String, dynamic>{
        'bookId': bookId,
        'status': 'completed',
        'total': 10,
        'done': 10,
        'updatedAt': now.millisecondsSinceEpoch,
      }),
    );
    await store.save(progress(status: ReaderDownloadStatus.paused));

    final loaded = (await store.load(bookId))!;
    expect(loaded.status, ReaderDownloadStatus.paused);
    expect(loaded.done, 4);
    expect(
      storage.snapshot.keys,
      isNot(contains(ReaderDownloadStore.legacyKeyFor(bookId))),
      reason: 'v2 写出后清理 v1 旧键，避免遗留过期记录',
    );
    expect(storage.snapshot.keys, contains(ReaderDownloadStore.keyFor(bookId)));
  });

  test('save 清理 v1 旧键：v2 与 v1 并存时只保留 v2', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await storage.writeString(
      ReaderDownloadStore.legacyKeyFor(bookId),
      jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'bookId': bookId,
        'status': 'completed',
      }),
    );

    await store.save(progress(status: ReaderDownloadStatus.paused));

    expect(
      storage.snapshot.keys,
      <String>[ReaderDownloadStore.keyFor(bookId)],
      reason: 'save 后 v1 旧键被清理',
    );
    expect((await store.load(bookId))!.status, ReaderDownloadStatus.paused);
  });

  test('remove 同时清理 v2 与 v1 旧键（孤儿清理）', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await store.save(progress());
    // 模拟迁移写回失败等情况残留的 v1 孤儿键。
    await storage.writeString(
      ReaderDownloadStore.legacyKeyFor(bookId),
      jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'bookId': bookId,
        'status': 'completed',
      }),
    );

    await store.remove(bookId);

    expect(storage.snapshot, isEmpty, reason: 'v2 与 v1 孤儿键一并删除');
    expect(await store.load(bookId), isNull);
  });
}

/// 读写都失败的存储：验证 store 的容错语义。
class _ThrowingStorage implements ReaderStorage {
  @override
  Future<String?> readString(String key) async => throw StateError('读取失败');

  @override
  Future<void> writeString(String key, String value) async =>
      throw StateError('写入失败');

  @override
  Future<void> remove(String key) async => throw StateError('删除失败');
}
