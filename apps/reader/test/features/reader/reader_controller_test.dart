import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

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
}
