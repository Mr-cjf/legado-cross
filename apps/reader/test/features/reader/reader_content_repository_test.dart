import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  final demoBook = demoBooks.first.toShelfBook(now: now);
  final networkBook = BookshelfBook(
    id: BookshelfBook.networkId('https://src.test', 'https://src.test/book/1'),
    title: '网络书',
    author: '作者',
    intro: '简介',
    origin: BookOrigin.network,
    sourceUrl: 'https://src.test',
    bookUrl: 'https://src.test/book/1',
    addedAt: now,
  );

  group('演示书籍离线可读', () {
    test('目录来自内置数据', () async {
      final repo = ReaderContentRepository(storage: InMemoryReaderStorage());
      final toc = await repo.loadToc(demoBook);
      final demo = findDemoBook(demoBook.id)!;

      expect(toc.length, demo.chapters.length);
      for (var i = 0; i < toc.length; i++) {
        expect(toc[i].title, demo.chapters[i].title);
        expect(toc[i].url, isNotEmpty);
      }
    });

    test('正文来自内置数据，不需要任何书源服务', () async {
      final repo = ReaderContentRepository(storage: InMemoryReaderStorage());
      final chapter = await repo.loadChapter(demoBook, 0);
      final demo = findDemoBook(demoBook.id)!;

      expect(chapter.title, demo.chapters[0].title);
      expect(chapter.content, demo.chapters[0].content);
      expect(chapter.fromCache, isTrue);
      expect(chapter.paragraphs, isNotEmpty);
    });

    test('越界与负序号抛出不可重试的加载错误', () async {
      final repo = ReaderContentRepository(storage: InMemoryReaderStorage());
      final demo = findDemoBook(demoBook.id)!;

      await expectLater(
        repo.loadChapter(demoBook, demo.chapters.length),
        throwsA(
          isA<ReaderLoadException>().having(
            (error) => error.canRetry,
            'canRetry',
            isFalse,
          ),
        ),
      );
      await expectLater(
        repo.loadChapter(demoBook, -1),
        throwsA(isA<ReaderLoadException>()),
      );
    });

    test('数据缺失的演示书籍给出明确提示', () async {
      final repo = ReaderContentRepository(storage: InMemoryReaderStorage());
      const missing = BookshelfBook(id: 'demo:missing', title: '缺失', author: '佚名');

      await expectLater(
        repo.loadToc(missing),
        throwsA(
          isA<ReaderLoadException>().having(
            (error) => error.canRetry,
            'canRetry',
            isFalse,
          ),
        ),
      );
    });

    test('演示书籍的所有章节都计入离线章节数', () async {
      final repo = ReaderContentRepository(storage: InMemoryReaderStorage());
      final demo = findDemoBook(demoBook.id)!;
      expect(await repo.cachedChapterCount(demoBook), demo.chapters.length);
    });
  });

  group('网络书籍本地缓存', () {
    late InMemoryReaderStorage storage;

    setUp(() async {
      storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderContentRepository.tocKey(networkBook.id),
        jsonEncode(<String, dynamic>{
          'version': 1,
          'chapters': <Map<String, dynamic>>[
            ChapterInfo(
              title: '第一章 起风',
              url: 'https://src.test/c/1',
            ).toJson(),
            ChapterInfo(
              title: '第二章 落雨',
              url: 'https://src.test/c/2',
            ).toJson(),
          ],
        }),
      );
      await storage.writeString(
        ReaderContentRepository.chapterKey(networkBook.id, 0),
        jsonEncode(<String, dynamic>{
          'title': '第一章 起风',
          'content': '缓存里的正文第一段。\n缓存里的正文第二段。',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        ReaderContentRepository.cacheIndexKey(networkBook.id),
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0],
        }),
      );
    });

    test('离线（没有书源服务）也能从缓存读目录', () async {
      final repo = ReaderContentRepository(storage: storage);
      final toc = await repo.loadToc(networkBook);
      expect(toc.map((chapter) => chapter.title).toList(), [
        '第一章 起风',
        '第二章 落雨',
      ]);
    });

    test('离线直接命中章节缓存，不发起网络请求', () async {
      final repo = ReaderContentRepository(storage: storage);
      final chapter = await repo.loadChapter(networkBook, 0);

      expect(chapter.fromCache, isTrue);
      expect(chapter.title, '第一章 起风');
      expect(chapter.content, '缓存里的正文第一段。\n缓存里的正文第二段。');
      expect(chapter.updatedAt, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      expect(chapter.paragraphs, ['缓存里的正文第一段。', '缓存里的正文第二段。']);
    });

    test('缓存未命中且没有可用服务时给出友好错误', () async {
      final repo = ReaderContentRepository(storage: storage);
      await expectLater(
        repo.loadChapter(networkBook, 1),
        throwsA(
          isA<ReaderLoadException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('书源服务')),
        ),
      );
    });

    test('没有缓存且没有可用服务时目录也给出友好错误', () async {
      final empty = InMemoryReaderStorage();
      final repo = ReaderContentRepository(storage: empty);
      await expectLater(
        repo.loadToc(networkBook),
        throwsA(
          isA<ReaderLoadException>().having(
            (error) => error.canRetry,
            'canRetry',
            isFalse,
          ),
        ),
      );
    });

    test('缓存索引与离线章节数', () async {
      final repo = ReaderContentRepository(storage: storage);
      expect(await repo.cachedChapterIndexes(networkBook.id), <int>{0});
      expect(await repo.cachedChapterCount(networkBook), 1);
    });

    test('清理缓存后目录与正文都需要重新加载', () async {
      final repo = ReaderContentRepository(storage: storage);
      // 先读一次，让内存副本生效。
      expect((await repo.loadChapter(networkBook, 0)).fromCache, isTrue);
      expect(await repo.loadToc(networkBook), hasLength(2));

      await repo.clearBookCache(networkBook.id);

      expect(
        await storage.readString(ReaderContentRepository.chapterKey(networkBook.id, 0)),
        isNull,
      );
      expect(
        await storage.readString(ReaderContentRepository.tocKey(networkBook.id)),
        isNull,
      );
      expect(
        await storage.readString(ReaderContentRepository.cacheIndexKey(networkBook.id)),
        isNull,
      );
      await expectLater(
        repo.loadChapter(networkBook, 0),
        throwsA(isA<ReaderLoadException>()),
      );
      await expectLater(
        repo.loadToc(networkBook),
        throwsA(isA<ReaderLoadException>()),
      );
      expect(await repo.cachedChapterIndexes(networkBook.id), isEmpty);
    });

    test('损坏的缓存索引不影响正文阅读', () async {
      await storage.writeString(
        ReaderContentRepository.cacheIndexKey(networkBook.id),
        '{坏掉的索引',
      );
      final repo = ReaderContentRepository(storage: storage);
      expect(await repo.cachedChapterIndexes(networkBook.id), isEmpty);
      expect((await repo.loadChapter(networkBook, 0)).content, isNotEmpty);
    });

    test('损坏的章节缓存视为未命中', () async {
      await storage.writeString(
        ReaderContentRepository.chapterKey(networkBook.id, 0),
        '这不是 JSON',
      );
      final repo = ReaderContentRepository(storage: storage);
      await expectLater(
        repo.loadChapter(networkBook, 0),
        throwsA(isA<ReaderLoadException>()),
      );
    });
  });
}
