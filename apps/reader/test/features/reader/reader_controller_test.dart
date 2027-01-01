import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

import '../../core/parser/parser_test_support.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  ReaderController makeController(ReaderStorage storage) {
    return ReaderController(
      storage: storage,
      progressSaveDebounce: Duration.zero,
    );
  }

  test('新存储加载后为空书架且使用默认样式', () async {
    final controller = makeController(InMemoryReaderStorage());
    expect(controller.isLoaded, isFalse);

    await controller.load();

    expect(controller.isLoaded, isTrue);
    expect(controller.loadError, isNull);
    expect(controller.books, isEmpty);
    expect(controller.hasBooks, isFalse);
    expect(controller.hasDemoBooks, isFalse);
    expect(controller.lastReadBook, isNull);
    expect(controller.continueReadingBook, isNull);
    expect(controller.settings, ReaderSettings.moduDefaults);
    expect(controller.settings.fontSize, 20);
    expect(controller.settings.lineHeight, closeTo(1.95, 1e-9));
    controller.dispose();
  });

  test('加入演示书籍是幂等的', () async {
    final controller = makeController(InMemoryReaderStorage());
    await controller.load();

    expect(await controller.addDemoBooks(now: now), demoBooks.length);
    expect(controller.books.length, demoBooks.length);
    expect(controller.hasBooks, isTrue);
    expect(controller.hasDemoBooks, isTrue);

    expect(await controller.addDemoBooks(now: now), 0);
    expect(controller.books.length, demoBooks.length);
    controller.dispose();
  });

  test('书架重新加载后仍保留（持久化）', () async {
    final storage = InMemoryReaderStorage();
    final first = makeController(storage);
    await first.load();
    await first.addDemoBooks(now: now);
    first.dispose();

    final second = makeController(storage);
    await second.load();

    expect(
      second.books.map((book) => book.id).toList(),
      demoBooks.map((book) => book.id).toList(),
    );
    expect(second.books.first.title, demoBooks.first.title);
    second.dispose();
  });

  test('同一本书不会重复加入书架', () async {
    final controller = makeController(InMemoryReaderStorage());
    await controller.load();
    final book = demoBooks.first.toShelfBook(now: now);

    expect(await controller.addBook(book), isTrue);
    expect(await controller.addBook(book), isFalse);
    expect(controller.books.length, 1);
    controller.dispose();
  });

  test('阅读进度与上次阅读在重启后恢复', () async {
    final storage = InMemoryReaderStorage();
    final first = makeController(storage);
    await first.load();
    await first.addDemoBooks(now: now);
    final book = first.books.last;
    await first.saveProgress(
      ReadingProgress(
        bookId: book.id,
        chapterIndex: 1,
        charOffset: 120,
        chapterLength: 600,
        chapterCount: 3,
        updatedAt: now,
      ),
      immediate: true,
    );
    expect(first.progressFor(book)?.chapterIndex, 1);
    first.dispose();

    final second = makeController(storage);
    await second.load();

    expect(second.lastReadBook?.id, book.id);
    expect(second.continueReadingBook?.id, book.id);
    final restored = second.progressForId(book.id);
    expect(restored, isNotNull);
    expect(restored!.chapterIndex, 1);
    expect(restored.charOffset, 120);
    expect(restored.chapterLength, 600);
    expect(restored.chapterCount, 3);
    second.dispose();
  });

  test('去抖保存：flush 后写入存储', () async {
    final storage = InMemoryReaderStorage();
    final first = makeController(storage);
    await first.load();
    await first.addDemoBooks(now: now);
    final book = first.books.first;

    await first.saveProgress(
      ReadingProgress(
        bookId: book.id,
        chapterIndex: 0,
        charOffset: 30,
        chapterLength: 300,
        chapterCount: 3,
        updatedAt: now,
      ),
    );
    await first.flush();
    first.dispose();

    final second = makeController(storage);
    await second.load();
    expect(second.progressForId(book.id)?.charOffset, 30);
    second.dispose();
  });

  test('在读与已读完的筛选和统计', () async {
    final controller = makeController(InMemoryReaderStorage());
    await controller.load();
    await controller.addDemoBooks(now: now);
    final reading = controller.books[0];
    final finished = controller.books[1];

    await controller.saveProgress(
      ReadingProgress(
        bookId: reading.id,
        chapterIndex: 0,
        charOffset: 5,
        chapterLength: 100,
        chapterCount: 3,
        updatedAt: now,
      ),
      immediate: true,
    );
    await controller.saveProgress(
      ReadingProgress(
        bookId: finished.id,
        chapterIndex: 2,
        charOffset: 100,
        chapterLength: 100,
        chapterCount: 3,
        updatedAt: now,
      ),
      immediate: true,
    );

    expect(
      controller.booksFor(ShelfFilter.reading).map((book) => book.id).toList(),
      [reading.id],
    );
    expect(
      controller.booksFor(ShelfFilter.finished).map((book) => book.id).toList(),
      [finished.id],
    );
    expect(controller.countFor(ShelfFilter.all), 2);
    expect(controller.countFor(ShelfFilter.reading), 1);
    expect(controller.countFor(ShelfFilter.finished), 1);
    controller.dispose();
  });

  test('markActive 切换继续阅读的目标', () async {
    final controller = makeController(InMemoryReaderStorage());
    await controller.load();
    await controller.addDemoBooks(now: now);
    final first = controller.books[0];
    final second = controller.books[1];

    await controller.saveProgress(
      ReadingProgress(
        bookId: first.id,
        chapterIndex: 1,
        charOffset: 5,
        chapterLength: 100,
        chapterCount: 3,
        updatedAt: now,
      ),
      immediate: true,
    );
    expect(controller.continueReadingBook?.id, first.id);

    await controller.markActive(second.id);
    expect(controller.continueReadingBook?.id, second.id);
    controller.dispose();
  });

  test('离线章节数包含演示书籍的全部章节', () async {
    final controller = makeController(InMemoryReaderStorage());
    await controller.load();
    expect(await controller.offlineChapterCount(), 0);

    await controller.addDemoBooks(now: now);
    final expected = demoBooks.fold<int>(
      0,
      (sum, book) => sum + book.chapters.length,
    );
    expect(await controller.offlineChapterCount(), expected);
    controller.dispose();
  });

  test('样式设置立即持久化并在重启后恢复', () async {
    final storage = InMemoryReaderStorage();
    final first = makeController(storage);
    await first.load();

    final next = first.settings.copyWith(
      fontSize: 24,
      lineHeight: 1.8,
      themeId: ReaderThemeId.night,
      pageMode: ReaderPageMode.scroll,
    );
    await first.updateSettings(next);
    expect(first.settings, next);
    first.dispose();

    final second = makeController(storage);
    await second.load();
    expect(second.settings, next);
    second.dispose();
  });

  test('移除书籍会清理进度与缓存', () async {
    final storage = InMemoryReaderStorage();
    final controller = makeController(storage);
    await controller.load();
    await controller.addDemoBooks(now: now);
    final book = controller.books.first;

    await controller.saveProgress(
      ReadingProgress(
        bookId: book.id,
        chapterIndex: 1,
        charOffset: 10,
        chapterLength: 100,
        chapterCount: 3,
        updatedAt: now,
      ),
      immediate: true,
    );
    await storage.writeString(
      ReaderContentRepository.cacheIndexKey(book.id),
      jsonEncode(<String, dynamic>{
        'chapters': <int>[0],
      }),
    );
    await storage.writeString(
      ReaderContentRepository.chapterKey(book.id, 0),
      jsonEncode(<String, dynamic>{
        'title': '第一章',
        'content': '正文',
        'cachedAt': 1,
      }),
    );

    await controller.removeBook(book.id);

    expect(controller.findBook(book.id), isNull);
    expect(controller.books.length, demoBooks.length - 1);
    expect(controller.progressForId(book.id), isNull);
    expect(controller.lastReadBook?.id, isNot(book.id));
    expect(controller.continueReadingBook?.id, isNot(book.id));
    expect(
      await storage.readString(ReaderContentRepository.chapterKey(book.id, 0)),
      isNull,
    );
    expect(
      await storage.readString(ReaderContentRepository.cacheIndexKey(book.id)),
      isNull,
    );
    controller.dispose();
  });

  test('存储内容损坏时不抛异常并正常完成加载', () async {
    final storage = InMemoryReaderStorage();
    for (final key in <String>[
      'reader.shelf.v1',
      'reader.progress.v1',
      'reader.settings.v1',
      'reader.lastBook.v1',
    ]) {
      await storage.writeString(key, '{损坏的数据');
    }

    final controller = makeController(storage);
    await controller.load();

    expect(controller.isLoaded, isTrue);
    expect(controller.loadError, isNull);
    expect(controller.books, isEmpty);
    expect(controller.settings, ReaderSettings.defaults);
    expect(controller.lastReadBook, isNull);
    expect(controller.continueReadingBook, isNull);
    expect(controller.findBook('missing'), isNull);
    expect(controller.booksFor(ShelfFilter.all), isEmpty);
    expect(controller.countFor(ShelfFilter.reading), 0);
    controller.dispose();
  });

  group('章节预加载', () {
    final networkBook = BookshelfBook(
      id: BookshelfBook.networkId(
        'https://text.test',
        'https://text.test/book/1',
      ),
      title: '网络书',
      author: '作者',
      intro: '简介',
      origin: BookOrigin.network,
      sourceUrl: 'https://text.test',
      bookUrl: 'https://text.test/book/1',
      addedAt: now,
    );

    ({AppServices services, _CountingParser parser}) buildServices() {
      final parser = _CountingParser(
        ruleEngine: FakeRuleEngine(keyedRules(const <String, Object>{})),
        httpClient: FakeSourceHttpClient(const <String, Object>{}),
        tocResult: TocResult(
          chapters: <Chapter>[
            for (var index = 0; index < 8; index++)
              Chapter(
                index: index,
                title: '第 ${index + 1} 章',
                url: 'https://text.test/c/$index',
              ),
          ],
        ),
      );
      final seed = createDefaultAppServices(
        initialSources: <BookSource>[_prefetchSource],
        innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
      );
      return (
        services: AppServices(
          repository: seed.repository,
          validator: seed.validator,
          ruleEngine: seed.ruleEngine,
          cookieStore: seed.cookieStore,
          httpLogStore: seed.httpLogStore,
          httpClient: seed.httpClient,
          parser: parser,
          debugger: seed.debugger,
          checker: seed.checker,
          staticExternalSources: false,
        ),
        parser: parser,
      );
    }

    test('默认预加载下一章（设置默认 1 章）', () async {
      final built = buildServices();
      addTearDown(built.services.close);
      final controller = ReaderController(
        storage: InMemoryReaderStorage(),
        services: built.services,
        progressSaveDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.settings.preloadChapterCount, 1);

      await controller.prefetchAfter(networkBook, 0);

      expect(built.parser.contentCalls, 1);
      expect(
        await controller.content.cachedChapterIndexes(networkBook.id),
        <int>{1},
      );
    });

    test('设置改为 0 章（关闭）后不再预取任何章节', () async {
      final built = buildServices();
      addTearDown(built.services.close);
      final controller = ReaderController(
        storage: InMemoryReaderStorage(),
        services: built.services,
        progressSaveDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);
      await controller.load();
      await controller.updateSettings(
        controller.settings.copyWith(preloadChapterCount: 0),
      );
      expect(controller.settings.preloadChapterCount, 0);

      await controller.prefetchAfter(networkBook, 0);

      expect(built.parser.contentCalls, 0);
      expect(
        await controller.content.cachedChapterIndexes(networkBook.id),
        isEmpty,
      );
    });

    test('设置改为 5 章后按新值预取后续章节', () async {
      final built = buildServices();
      addTearDown(built.services.close);
      final controller = ReaderController(
        storage: InMemoryReaderStorage(),
        services: built.services,
        progressSaveDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);
      await controller.load();
      await controller.updateSettings(
        controller.settings.copyWith(preloadChapterCount: 5),
      );

      await controller.prefetchAfter(networkBook, 0);

      expect(built.parser.contentCalls, 5);
      expect(
        await controller.content.cachedChapterIndexes(networkBook.id),
        <int>{1, 2, 3, 4, 5},
      );
    });

    test('整本下载运行中跳过预取（S3 互斥预留）', () async {
      final built = buildServices();
      addTearDown(built.services.close);
      final controller = ReaderController(
        storage: InMemoryReaderStorage(),
        services: built.services,
        progressSaveDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);
      await controller.load();
      controller.downloadRunning = (bookId) => bookId == networkBook.id;

      await controller.prefetchAfter(networkBook, 0);

      expect(built.parser.contentCalls, 0);
      expect(
        await controller.content.cachedChapterIndexes(networkBook.id),
        isEmpty,
      );
    });

    test('预加载章数设置立即持久化并在重启后恢复', () async {
      final storage = InMemoryReaderStorage();
      final first = makeController(storage);
      await first.load();
      await first.updateSettings(
        first.settings.copyWith(preloadChapterCount: 5),
      );
      expect(first.settings.preloadChapterCount, 5);
      first.dispose();

      final second = makeController(storage);
      await second.load();
      expect(second.settings.preloadChapterCount, 5);
      second.dispose();
    });
  });
}

const BookSource _prefetchSource = BookSource(
  bookSourceUrl: 'https://text.test',
  bookSourceName: '文字源',
);

/// 只实现目录与正文的 parser 替身：记录正文抓取次数，供预取用例断言。
class _CountingParser extends SourceParser {
  _CountingParser({
    required super.ruleEngine,
    required super.httpClient,
    required this.tocResult,
  });

  final TocResult tocResult;
  final List<String> contentUrls = <String>[];
  int contentCalls = 0;

  @override
  Future<TocResult> toc(
    BookSource source,
    String tocUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    return tocResult;
  }

  @override
  Future<ContentResult> content(
    BookSource source,
    String chapterUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    contentCalls += 1;
    contentUrls.add(chapterUrl);
    return ContentResult(title: '章', content: '正文:$chapterUrl');
  }
}
