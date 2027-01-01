import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_cache_stats.dart';
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';
import 'package:legado_cross/features/reader/data/reader_image_offline_store.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('legado_cache_stats_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Directory subDir(String name) =>
      Directory('${tempDir.path}${Platform.pathSeparator}$name');

  ReaderCacheStatsService serviceFor(ReaderStorage storage) {
    return ReaderCacheStatsService(
      imageCache: ReaderImageCache(rootDir: subDir('image_cache')),
      offlineStore: ReaderImageOfflineStore(rootDir: subDir('pinned')),
      storage: storage,
    );
  }

  /// 按「读取存储文件内容里的完整存储键 k」统计章节文件字节数，作为期望值。
  int expectedBytes(FileReaderStorage storage, {String? keyPrefix}) {
    var total = 0;
    for (final entity in storage.directory.listSync()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!name.startsWith(ReaderCacheStatsService.chapterKeyPrefix) ||
          !name.endsWith('.json')) {
        continue;
      }
      final decoded = jsonDecode(entity.readAsStringSync());
      if (decoded is! Map) continue;
      final key = decoded['k'];
      if (key is! String) continue;
      if (keyPrefix != null && !key.startsWith(keyPrefix)) continue;
      total += entity.lengthSync();
    }
    return total;
  }

  group('ReaderCacheStatsService', () {
    test('空目录与内存存储：三项占用均为 0', () async {
      final storage = FileReaderStorage(subDir('reader_store'));
      final service = serviceFor(storage);

      final empty = await service.snapshot();
      expect(empty.evictableImageBytes, 0);
      expect(empty.pinnedImageBytes, 0);
      expect(empty.chapterBodyBytes, 0);
      expect(empty.totalBytes, 0);
      expect(await service.evictableImageBytes(), 0);
      expect(await service.pinnedImageBytes(), 0);
      expect(await service.chapterBodyBytes(), 0);
      expect(await service.chapterBodyBytesForBook('book-a'), 0);

      // 内存存储没有磁盘文件：章节正文口径记为 0。
      final memory = await serviceFor(InMemoryReaderStorage()).snapshot();
      expect(memory, isA<ReaderCacheStats>());
      expect(memory.totalBytes, 0);
      expect(ReaderCacheStats.zero.totalBytes, 0);
    });

    test('分别统计可淘汰图片层 / 离线固定层 / 章节正文占用', () async {
      final storage = FileReaderStorage(subDir('reader_store'));
      final service = serviceFor(storage);

      // 可淘汰图片层：两个 URL 各 6 字节，共 12 字节。
      final urlA = Uri.parse('https://img.example.com/a.jpg');
      final urlB = Uri.parse('https://img.example.com/b.jpg');
      await service.imageCache.put(urlA, List<int>.filled(6, 1));
      await service.imageCache.put(urlB, List<int>.filled(6, 2));

      // 离线固定层：一本书一张 4 字节图。
      expect(
        await service.offlineStore.pin(
          'bookHashA',
          urlA,
          List<int>.filled(4, 3),
        ),
        isTrue,
      );

      // 章节正文缓存：book-a 两章、book-b 一章；另写非章节键与 v1 旧键干扰。
      await storage.writeString(
        'reader.chapter.v2.book-a#0',
        jsonEncode(<String, Object?>{'title': '第一章', 'content': '正文一'}),
      );
      await storage.writeString(
        'reader.chapter.v2.book-a#1',
        jsonEncode(<String, Object?>{'title': '第二章', 'content': '正文二'}),
      );
      await storage.writeString(
        'reader.chapter.v2.book-b#0',
        jsonEncode(<String, Object?>{'title': '第一章', 'content': '正文'}),
      );
      await storage.writeString('reader.settings.v1', '{}');
      await storage.writeString('reader.chapter.v1.book-a#0', 'legacy');

      final expectedChapter = expectedBytes(storage);
      expect(expectedChapter, greaterThan(0));

      final stats = await service.snapshot();
      expect(stats.evictableImageBytes, 12);
      expect(stats.pinnedImageBytes, 4);
      expect(stats.chapterBodyBytes, expectedChapter);
      expect(stats.totalBytes, 12 + 4 + expectedChapter);

      // 三个分项接口与快照一致。
      expect(await service.evictableImageBytes(), 12);
      expect(await service.pinnedImageBytes(), 4);
      expect(await service.chapterBodyBytes(), expectedChapter);

      // 按书统计：只算指定书的章节缓存（book-a 两章），与 v1 旧键无关。
      final expectedBookA = expectedBytes(
        storage,
        keyPrefix: 'reader.chapter.v2.book-a#',
      );
      final bookA = await service.chapterBodyBytesForBook('book-a');
      final bookB = await service.chapterBodyBytesForBook('book-b');
      expect(bookA, expectedBookA);
      expect(bookA, greaterThan(0));
      expect(bookB, greaterThan(0));
      expect(await service.chapterBodyBytesForBook('book-c'), 0);
      expect(bookA + bookB, expectedChapter);

      // 统计只读：不修改已有存储与图片缓存。
      expect(
        await storage.readString('reader.chapter.v2.book-a#0'),
        isNotNull,
      );
      expect(await service.imageCache.totalBytes(), 12);
      expect(await service.offlineStore.downloadedBytes(), 4);
      expect(await service.chapterBodyBytes(), expectedChapter);
    });
  });
}
