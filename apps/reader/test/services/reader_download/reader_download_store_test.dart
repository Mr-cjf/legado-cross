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

  test('存储键格式：reader.download.state.v1.<bookId>', () {
    expect(ReaderDownloadStore.keyPrefix, 'reader.download.state.v1.');
    expect(
      ReaderDownloadStore.keyFor(bookId),
      'reader.download.state.v1.$bookId',
    );
    expect(
      ReaderDownloadStore.keyFor(bookId),
      startsWith('reader.download.state.v1.'),
    );
  });

  test('保存与读取：写入存储键并原样读回', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    final saved = progress();

    await store.save(saved);

    expect(storage.snapshot.keys, <String>['reader.download.state.v1.$bookId']);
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
