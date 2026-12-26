import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

/// 可注入写入失败的存储：用于验证提交失败后的内存与存储回滚。
class FailingStorage implements ReaderStorage {
  final InMemoryReaderStorage inner = InMemoryReaderStorage();
  String? failKey;

  @override
  Future<String?> readString(String key) => inner.readString(key);

  @override
  Future<void> writeString(String key, String value) async {
    if (key == failKey) {
      throw StateError('disk full: $key');
    }
    await inner.writeString(key, value);
  }

  @override
  Future<void> remove(String key) => inner.remove(key);
}

/// 可暂停书源查询的仓库：用于模拟 `commitAddToShelf` 在 await 期间被并发调用。
class _GatedBookSourceRepository implements BookSourceRepository {
  _GatedBookSourceRepository(this.inner);

  final InMemoryBookSourceRepository inner;
  final Completer<void> _gate = Completer<void>();
  int pending = 0;

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<BookSource?> getByUrl(String bookSourceUrl) async {
    pending++;
    await _gate.future;
    return inner.getByUrl(bookSourceUrl);
  }

  @override
  Future<List<BookSource>> getAll() => inner.getAll();

  @override
  Future<void> save(BookSource source) => inner.save(source);

  @override
  Future<bool> deleteByUrl(String bookSourceUrl) =>
      inner.deleteByUrl(bookSourceUrl);

  @override
  Future<ImportResult> importJson(String jsonText) =>
      inner.importJson(jsonText);

  @override
  Future<String> exportJson({Iterable<String>? urls, bool pretty = true}) =>
      inner.exportJson(urls: urls, pretty: pretty);

  @override
  Future<ValidationResult> validate(BookSource source) =>
      inner.validate(source);
}

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  const textSourceUrl = 'https://src.test/text';
  const imageSourceUrl = 'https://src.test/image';
  const nextSourceUrl = 'https://src.test/next';

  final textSource = const BookSource(
    bookSourceUrl: textSourceUrl,
    bookSourceName: '文字源',
    bookSourceType: 0,
  );
  final imageSource = const BookSource(
    bookSourceUrl: imageSourceUrl,
    bookSourceName: '图库源',
    bookSourceType: 2,
  );
  final nextSource = const BookSource(
    bookSourceUrl: nextSourceUrl,
    bookSourceName: '新书源',
    bookSourceType: 0,
  );

  AppServices makeServices() {
    return createDefaultAppServices(
      repository: InMemoryBookSourceRepository(
        initialSources: <BookSource>[textSource, imageSource, nextSource],
      ),
    );
  }

  BookshelfBook networkBook({
    String sourceUrl = textSourceUrl,
    String bookUrl = 'https://src.test/book/1',
    String sourceName = '',
    String tocUrl = '',
  }) {
    return BookshelfBook(
      id: BookshelfBook.networkId(sourceUrl, bookUrl),
      title: '网络书',
      author: '作者',
      intro: '简介',
      origin: BookOrigin.network,
      sourceUrl: sourceUrl,
      sourceName: sourceName,
      bookUrl: bookUrl,
      tocUrl: tocUrl,
      addedAt: now,
    );
  }

  ReaderController makeController(
    ReaderStorage storage, {
    AppServices? services,
  }) {
    return ReaderController(
      storage: storage,
      services: services,
      progressSaveDebounce: Duration.zero,
    );
  }

  group('试读会话', () {
    test('未入架的书可开始试读，进度只留在内存', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage);
      await controller.load();
      final book = networkBook(sourceName: '文字源');

      final session = controller.startTrial(
        book,
        chapterIndex: 2,
        charOffset: 10,
        chapterLength: 100,
        chapterCount: 10,
        now: now,
      );
      expect(session, isNotNull);
      expect(controller.trialSession?.bookId, book.id);
      expect(controller.isTrialBook(book.id), isTrue);
      expect(controller.isInShelf(book.id), isFalse);
      expect(controller.progressForId(book.id)?.chapterIndex, 2);
      expect(controller.books, isEmpty);
      expect(controller.lastReadBook, isNull);

      await controller.saveProgress(
        ReadingProgress(
          bookId: book.id,
          chapterIndex: 3,
          charOffset: 20,
          chapterLength: 100,
          chapterCount: 10,
          updatedAt: now,
        ),
        immediate: true,
      );
      await controller.flush();
      expect(controller.progressForId(book.id)?.chapterIndex, 3);
      expect(controller.lastReadBook, isNull);
      expect(controller.continueReadingBook, isNull);
      // 书架仍为空，正式进度与上次阅读未写入试读数据
      expect(storage.snapshot[ReaderController.shelfKey], '[]');
      expect(storage.snapshot[ReaderController.progressKey], isNull);
      expect(
        (storage.snapshot[ReaderController.lastBookKey] ?? '').trim(),
        isEmpty,
      );
      controller.dispose();
    });

    test('已在书架的书不能再试读', () async {
      final controller = makeController(InMemoryReaderStorage());
      await controller.load();
      await controller.addDemoBooks(now: now);
      final book = controller.books.first;

      expect(controller.startTrial(book), isNull);
      expect(controller.trialSession, isNull);
      controller.dispose();
    });

    test('放弃试读后状态清空', () async {
      final controller = makeController(InMemoryReaderStorage());
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      controller.startTrial(book, chapterIndex: 1, now: now);
      await controller.toggleBookmark(book.id, 1);

      controller.discardTrial();

      expect(controller.trialSession, isNull);
      expect(controller.progressForId(book.id), isNull);
      expect(controller.bookmarksFor(book.id), isEmpty);
      controller.dispose();
    });

    test('加入书架会把试读进度与临时书签一并转入正式状态', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage);
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      controller.startTrial(
        book,
        chapterIndex: 2,
        charOffset: 15,
        chapterLength: 120,
        chapterCount: 10,
        now: now,
      );
      await controller.toggleBookmark(book.id, 2);
      await controller.toggleBookmark(book.id, 0);

      final result = await controller.commitTrialToShelf();

      expect(result.status, AddToShelfStatus.added);
      expect(result.book?.id, book.id);
      expect(controller.trialSession, isNull);
      expect(controller.books.single.id, book.id);
      expect(controller.progressForId(book.id)?.chapterIndex, 2);
      expect(controller.progressForId(book.id)?.charOffset, 15);
      expect(controller.bookmarksFor(book.id), <int>[0, 2]);

      // 重新加载后正式进度与书签都在
      controller.dispose();
      final second = makeController(storage);
      await second.load();
      expect(second.books.single.id, book.id);
      expect(second.progressForId(book.id)?.chapterIndex, 2);
      expect(second.bookmarksFor(book.id), <int>[0, 2]);
      second.dispose();
    });

    test('没有试读时 commitTrialToShelf 返回 notFound', () async {
      final controller = makeController(InMemoryReaderStorage());
      await controller.load();
      final result = await controller.commitTrialToShelf();
      expect(result.status, AddToShelfStatus.notFound);
      expect(result.notFound, isTrue);
      controller.dispose();
    });

    test('同 id 再次 startTrial 保留已有进度与书签', () async {
      final controller = makeController(InMemoryReaderStorage());
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      controller.startTrial(
        book,
        chapterIndex: 4,
        charOffset: 30,
        chapterCount: 8,
        now: now,
      );
      await controller.toggleBookmark(book.id, 4);

      final updated = controller.startTrial(
        book.copyWith(title: '改了名'),
        now: now,
      );

      expect(updated?.book.title, '改了名');
      expect(updated?.progress.chapterIndex, 4);
      expect(updated?.progress.charOffset, 30);
      expect(updated?.bookmarks, <int>[4]);
      controller.dispose();
    });
  });

  group('加架原子提交', () {
    test('加入书架同时写入初始进度与书签并补齐来源名', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage, services: makeServices());
      await controller.load();
      final book = networkBook();

      final result = await controller.commitAddToShelf(
        book: book,
        initialProgress: ReadingProgress(
          bookId: book.id,
          chapterIndex: 1,
          charOffset: 12,
          chapterLength: 100,
          chapterCount: 10,
          updatedAt: now,
        ),
        bookmarks: <int>[3, 1, 3, -1],
      );

      expect(result.status, AddToShelfStatus.added);
      expect(controller.books.single.sourceName, '文字源');
      expect(controller.progressForId(book.id)?.chapterIndex, 1);
      expect(controller.bookmarksFor(book.id), <int>[1, 3]);
      expect(storage.snapshot[ReaderController.shelfKey], contains('文字源'));
      expect(storage.snapshot[ReaderController.progressKey], contains(book.id));
      expect(
        storage.snapshot[ReaderController.bookmarksKey],
        contains(book.id),
      );
      controller.dispose();
    });

    test('同 id 或同来源同书籍地址重复加入不覆盖已有数据', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      final first = await controller.commitAddToShelf(
        book: book,
        initialProgress: ReadingProgress(
          bookId: book.id,
          chapterIndex: 2,
          updatedAt: now,
        ),
      );
      expect(first.added, isTrue);

      final sameId = await controller.commitAddToShelf(book: book);
      expect(sameId.status, AddToShelfStatus.alreadyPresent);
      expect(controller.progressForId(book.id)?.chapterIndex, 2);

      // 同来源同 bookUrl 但换了 id 构造的情况也视为同一本
      final otherId = book.copyWith();
      final sameBook = BookshelfBook(
        id: 'net::different-id',
        title: '网络书',
        author: '作者',
        origin: BookOrigin.network,
        sourceUrl: textSourceUrl,
        bookUrl: 'https://src.test/book/1',
      );
      expect(otherId.id, book.id);
      final dup = await controller.commitAddToShelf(book: sameBook);
      expect(dup.status, AddToShelfStatus.alreadyPresent);
      expect(dup.book?.id, book.id);
      expect(controller.books.length, 1);
      controller.dispose();
    });

    test('写入中途失败时回滚内存与存储，不留下半状态', () async {
      final storage = FailingStorage();
      final controller = makeController(storage, services: makeServices());
      await controller.load();
      await controller.addDemoBooks(now: now);
      final shelfBefore = storage.inner.snapshot[ReaderController.shelfKey];
      final countBefore = controller.books.length;

      // 书架写成功、进度写失败 → 书架写入必须被回滚
      storage.failKey = ReaderController.progressKey;
      final book = networkBook();
      await expectLater(
        controller.commitAddToShelf(
          book: book,
          initialProgress: ReadingProgress(
            bookId: book.id,
            chapterIndex: 1,
            updatedAt: now,
          ),
          bookmarks: <int>[1],
        ),
        throwsA(isA<StateError>()),
      );

      expect(controller.books.length, countBefore);
      expect(controller.findBook(book.id), isNull);
      expect(controller.progressForId(book.id), isNull);
      expect(controller.bookmarksFor(book.id), isEmpty);
      expect(storage.inner.snapshot[ReaderController.shelfKey], shelfBefore);
      expect(storage.inner.snapshot[ReaderController.progressKey], isNull);
      expect(storage.inner.snapshot[ReaderController.bookmarksKey], isNull);
      // 失败后仍可正常重新加入
      storage.failKey = null;
      final retry = await controller.commitAddToShelf(book: book);
      expect(retry.status, AddToShelfStatus.added);
      expect(controller.books.length, countBefore + 1);
      controller.dispose();
    });

    test('addBook 复用原子提交语义', () async {
      final controller = makeController(InMemoryReaderStorage());
      await controller.load();
      final book = demoBooks.first.toShelfBook(now: now);
      expect(await controller.addBook(book), isTrue);
      expect(await controller.addBook(book), isFalse);
      expect(controller.books.length, 1);
      controller.dispose();
    });

    test('promoteTrial:false 加入书架时保留试读会话', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      controller.startTrial(
        book,
        chapterIndex: 2,
        charOffset: 10,
        chapterLength: 100,
        chapterCount: 10,
        now: now,
      );

      final result = await controller.commitAddToShelf(
        book: book,
        promoteTrial: false,
      );

      expect(result.status, AddToShelfStatus.added);
      expect(controller.books.single.id, book.id);
      // 试读会话未被清除，进度仍是试读进度
      expect(controller.trialSession, isNotNull);
      expect(controller.trialSession?.bookId, book.id);
      // 书已在书架后不再视为试读书（试读会话本身仍保留）
      expect(controller.isTrialBook(book.id), isFalse);
      expect(controller.progressForId(book.id)?.chapterIndex, 2);
      controller.dispose();
    });

    test('commitAddToShelf 命中书架已有同书时清除匹配的试读会话', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();
      final existing = BookshelfBook(
        id: 'net::different-id',
        title: '网络书',
        author: '作者',
        origin: BookOrigin.network,
        sourceUrl: textSourceUrl,
        sourceName: '文字源',
        bookUrl: 'https://src.test/book/1',
        addedAt: now,
      );
      await controller.commitAddToShelf(book: existing);

      // 与书架条目同源同 bookUrl、id 不同的书开始试读
      final book = networkBook(sourceName: '文字源');
      controller.startTrial(book, chapterIndex: 3, now: now);
      expect(controller.isTrialBook(book.id), isTrue);

      final result = await controller.commitAddToShelf(book: book);

      expect(result.status, AddToShelfStatus.alreadyPresent);
      expect(result.book?.id, existing.id);
      expect(controller.books.length, 1);
      expect(controller.trialSession, isNull);
      expect(controller.isTrialBook(book.id), isFalse);
      controller.dispose();
    });

    test('并发 commitAddToShelf 在 await 后重新去重，书架只保留一条', () async {
      final repo = _GatedBookSourceRepository(
        InMemoryBookSourceRepository(
          initialSources: <BookSource>[textSource, imageSource, nextSource],
        ),
      );
      final controller = makeController(
        InMemoryReaderStorage(),
        services: createDefaultAppServices(repository: repo),
      );
      await controller.load();
      // sourceName 为空 → 提交会 await 书源名解析，形成交错窗口
      final book = networkBook();

      final first = controller.commitAddToShelf(book: book);
      final second = controller.commitAddToShelf(book: book);
      await Future<void>.delayed(Duration.zero);
      expect(repo.pending, 2);
      repo.release();

      final results = await Future.wait(<Future<AddToShelfResult>>[
        first,
        second,
      ]);

      expect(controller.books.length, 1);
      expect(results.where((r) => r.added).length, 1);
      expect(results.where((r) => r.alreadyPresent).length, 1);
      expect(controller.books.single.sourceName, '文字源');
      controller.dispose();
    });
  });

  group('换源保持书架 ID', () {
    test('书架书换源后 id 不变、来源字段更新、旧目录/正文缓存清理', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage, services: makeServices());
      await controller.load();
      final book = networkBook(
        sourceName: '文字源',
        tocUrl: 'https://src.test/toc',
      );
      await controller.commitAddToShelf(
        book: book,
        initialProgress: ReadingProgress(
          bookId: book.id,
          chapterIndex: 2,
          charOffset: 5,
          chapterLength: 100,
          chapterCount: 10,
          updatedAt: now,
        ),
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
          'title': '旧章',
          'content': '旧正文',
          'cachedAt': 1,
        }),
      );

      final result = await controller.switchSource(
        book.id,
        sourceUrl: nextSourceUrl,
        bookUrl: 'https://next.test/book/9',
      );

      expect(result.status, SwitchSourceStatus.switched);
      expect(result.book?.id, book.id);
      expect(result.book?.sourceUrl, nextSourceUrl);
      expect(result.book?.sourceName, '新书源');
      expect(result.book?.bookUrl, 'https://next.test/book/9');
      expect(result.book?.tocUrl, '');
      expect(controller.books.single.id, book.id);
      expect(controller.books.single.sourceUrl, nextSourceUrl);
      // 进度保留
      expect(controller.progressForId(book.id)?.chapterIndex, 2);
      expect(
        storage.snapshot[ReaderContentRepository.cacheIndexKey(book.id)],
        isNull,
      );
      expect(
        storage.snapshot[ReaderContentRepository.chapterKey(book.id, 0)],
        isNull,
      );
      // 持久化后的来源字段正确
      final reloaded = makeController(storage, services: makeServices());
      await reloaded.load();
      expect(reloaded.books.single.sourceUrl, nextSourceUrl);
      expect(reloaded.books.single.sourceName, '新书源');
      reloaded.dispose();
      controller.dispose();
    });

    test('目标来源与另一书架条目同书时返回 conflict 且不变更', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();
      final first = networkBook(
        bookUrl: 'https://src.test/book/1',
        sourceName: '文字源',
      );
      final second = networkBook(
        sourceUrl: imageSourceUrl,
        bookUrl: 'https://src.test/book/2',
        sourceName: '图库源',
      );
      await controller.commitAddToShelf(book: first);
      await controller.commitAddToShelf(book: second);

      final result = await controller.switchSource(
        first.id,
        sourceUrl: imageSourceUrl,
        bookUrl: 'https://src.test/book/2',
      );

      expect(result.status, SwitchSourceStatus.conflict);
      expect(result.conflictBook?.id, second.id);
      expect(controller.findBook(first.id)?.sourceUrl, textSourceUrl);
      controller.dispose();
    });

    test('目标来源与当前一致时返回 unchanged', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      await controller.commitAddToShelf(book: book);

      final result = await controller.switchSource(
        book.id,
        sourceUrl: textSourceUrl,
      );

      expect(result.status, SwitchSourceStatus.unchanged);
      expect(result.book?.id, book.id);
      controller.dispose();
    });

    test('不存在的书返回 notFound，空书源地址抛错', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();

      final missing = await controller.switchSource(
        'missing',
        sourceUrl: nextSourceUrl,
      );
      expect(missing.status, SwitchSourceStatus.notFound);
      await expectLater(
        controller.switchSource('missing', sourceUrl: '   '),
        throwsA(isA<ArgumentError>()),
      );
      controller.dispose();
    });

    test('试读书换源保持 id 并更新来源字段', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();
      final book = networkBook(
        sourceName: '文字源',
        tocUrl: 'https://src.test/toc',
      );
      controller.startTrial(book, chapterIndex: 1, now: now);

      final result = await controller.switchSource(
        book.id,
        sourceUrl: nextSourceUrl,
        sourceName: '新书源',
        bookUrl: 'https://next.test/book/9',
      );

      expect(result.status, SwitchSourceStatus.trialSwitched);
      expect(controller.trialSession?.bookId, book.id);
      expect(controller.trialSession?.sourceUrl, nextSourceUrl);
      expect(controller.trialSession?.sourceName, '新书源');
      expect(controller.trialSession?.book.tocUrl, '');
      expect(controller.trialSession?.progress.chapterIndex, 1);
      expect(controller.books, isEmpty);
      controller.dispose();
    });

    test('试读换源与书架条目同源同址时返回 conflict 且不改试读会话', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();
      final shelf = networkBook(sourceName: '文字源');
      await controller.commitAddToShelf(book: shelf);

      final trialBook = networkBook(
        sourceUrl: nextSourceUrl,
        bookUrl: 'https://src.test/book/2',
        sourceName: '新书源',
      );
      controller.startTrial(trialBook, chapterIndex: 2, now: now);

      final result = await controller.switchSource(
        trialBook.id,
        sourceUrl: textSourceUrl,
        sourceName: '文字源',
        bookUrl: shelf.bookUrl,
      );

      expect(result.status, SwitchSourceStatus.conflict);
      expect(result.conflictBook?.id, shelf.id);
      expect(controller.trialSession?.bookId, trialBook.id);
      expect(controller.trialSession?.sourceUrl, nextSourceUrl);
      expect(controller.trialSession?.book.bookUrl, 'https://src.test/book/2');
      expect(controller.trialSession?.progress.chapterIndex, 2);
      controller.dispose();
    });

    test('试读换源后 commitTrialToShelf 命中已有同书时合并进度与书签', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage, services: makeServices());
      await controller.load();
      final trialBook = networkBook(
        sourceUrl: nextSourceUrl,
        bookUrl: 'https://src.test/book/2',
        sourceName: '新书源',
      );
      controller.startTrial(
        trialBook,
        chapterIndex: 5,
        charOffset: 8,
        chapterLength: 100,
        chapterCount: 10,
        now: now.add(const Duration(hours: 1)),
      );
      await controller.toggleBookmark(trialBook.id, 3);
      final switched = await controller.switchSource(
        trialBook.id,
        sourceUrl: textSourceUrl,
        sourceName: '文字源',
        bookUrl: 'https://src.test/book/1',
      );
      expect(switched.status, SwitchSourceStatus.trialSwitched);

      // 另有一个 id 不同、同源同址的书架条目（进度较旧，已有书签）
      final existing = BookshelfBook(
        id: 'net::different-id',
        title: '网络书',
        author: '作者',
        origin: BookOrigin.network,
        sourceUrl: textSourceUrl,
        sourceName: '文字源',
        bookUrl: 'https://src.test/book/1',
        addedAt: now,
      );
      await controller.commitAddToShelf(
        book: existing,
        initialProgress: ReadingProgress(
          bookId: existing.id,
          chapterIndex: 1,
          updatedAt: now,
        ),
        bookmarks: <int>[1],
      );

      final result = await controller.commitTrialToShelf();

      expect(result.status, AddToShelfStatus.alreadyPresent);
      expect(result.book?.id, existing.id);
      expect(controller.trialSession, isNull);
      expect(controller.books.length, 1);
      expect(controller.books.single.id, existing.id);
      // 试读进度较新 → 合并进既有条目；书签合并去重
      expect(controller.progressForId(existing.id)?.chapterIndex, 5);
      expect(controller.progressForId(existing.id)?.charOffset, 8);
      expect(controller.bookmarksFor(existing.id), <int>[1, 3]);
      expect(
        storage.snapshot[ReaderController.progressKey],
        contains(existing.id),
      );
      expect(
        storage.snapshot[ReaderController.bookmarksKey],
        contains(existing.id),
      );

      final reloaded = makeController(storage, services: makeServices());
      await reloaded.load();
      expect(reloaded.books.length, 1);
      expect(reloaded.progressForId(existing.id)?.chapterIndex, 5);
      expect(reloaded.bookmarksFor(existing.id), <int>[1, 3]);
      reloaded.dispose();
      controller.dispose();
    });
  });

  group('书签与阅读形态', () {
    test('书架书书签持久化，移除书籍时清理', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage);
      await controller.load();
      final book = demoBooks.first.toShelfBook(now: now);
      await controller.addBook(book);

      expect(await controller.toggleBookmark(book.id, 2), isTrue);
      expect(await controller.toggleBookmark(book.id, 0), isTrue);
      expect(controller.bookmarksFor(book.id), <int>[0, 2]);
      expect(await controller.toggleBookmark(book.id, 2), isFalse);
      expect(controller.bookmarksFor(book.id), <int>[0]);

      await controller.removeBook(book.id);
      expect(controller.bookmarksFor(book.id), isEmpty);

      final reloaded = makeController(storage);
      await reloaded.load();
      expect(reloaded.bookmarksFor(book.id), isEmpty);
      reloaded.dispose();
      controller.dispose();
    });

    test('阅读形态按 bookSourceType 分派，缺失书源回退文字排版', () async {
      final controller = makeController(
        InMemoryReaderStorage(),
        services: makeServices(),
      );
      await controller.load();
      final textBook = networkBook(
        sourceUrl: textSourceUrl,
        bookUrl: 'https://src.test/book/t',
        sourceName: '文字源',
      );
      final imageBook = networkBook(
        sourceUrl: imageSourceUrl,
        bookUrl: 'https://src.test/book/i',
        sourceName: '图库源',
      );
      await controller.commitAddToShelf(book: textBook);
      await controller.commitAddToShelf(book: imageBook);

      expect(
        controller.readingKindOfSource(textSource),
        SourceReadingKind.text,
      );
      expect(
        controller.readingKindOfSource(imageSource),
        SourceReadingKind.image,
      );
      expect(await controller.readingKindFor(textBook), SourceReadingKind.text);
      expect(
        await controller.readingKindFor(imageBook),
        SourceReadingKind.image,
      );
      expect(
        await controller.readingKindForId(imageBook.id),
        SourceReadingKind.image,
      );
      expect(
        await controller.readingKindForId('missing'),
        SourceReadingKind.text,
      );
      expect(
        await controller.readingKindFor(demoBooks.first.toShelfBook(now: now)),
        SourceReadingKind.text,
      );
      expect(
        await controller.readingKindFor(
          networkBook(
            sourceUrl: 'https://deleted.test',
            bookUrl: 'https://deleted.test/b',
          ),
        ),
        SourceReadingKind.text,
      );
      controller.dispose();
    });
  });

  group('内容仓库扩口（SearchBook / ContentBookRef / 图文块）', () {
    test('ContentBookRef.fromSearchBook 用条目来源与网络 id', () {
      const search = SearchBook(
        name: '搜索书',
        author: '作者',
        bookUrl: 'https://src.test/book/1',
        origin: textSourceUrl,
        originName: '文字源',
      );
      final ref = ContentBookRef.fromSearchBook(search);

      expect(
        ref.id,
        BookshelfBook.networkId(textSourceUrl, 'https://src.test/book/1'),
      );
      expect(ref.sourceUrl, textSourceUrl);
      expect(ref.bookUrl, 'https://src.test/book/1');
      expect(ref.isDemo, isFalse);
    });

    test('搜索条目可直接加载缓存目录与正文，并复用加架 id', () async {
      final storage = InMemoryReaderStorage();
      const search = SearchBook(
        name: '搜索书',
        author: '作者',
        bookUrl: 'https://src.test/book/1',
        origin: textSourceUrl,
      );
      final id = BookshelfBook.networkId(
        textSourceUrl,
        'https://src.test/book/1',
      );
      await storage.writeString(
        ReaderContentRepository.tocKey(id),
        jsonEncode(<String, dynamic>{
          'version': 1,
          'chapters': <Map<String, dynamic>>[
            const ChapterInfo(
              title: '第一章',
              url: 'https://src.test/c/1',
            ).toJson(),
          ],
        }),
      );
      await storage.writeString(
        ReaderContentRepository.chapterKey(id, 0),
        jsonEncode(<String, dynamic>{
          'title': '第一章',
          'content': '第一章正文。',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        ReaderContentRepository.cacheIndexKey(id),
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0],
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      final toc = await repo.loadTocFromSearch(search);
      expect(toc.single.title, '第一章');
      final chapter = await repo.loadChapterFromSearch(search, 0);
      expect(chapter.title, '第一章');
      expect(chapter.content, '第一章正文。');
      expect(chapter.fromCache, isTrue);
      expect(chapter.hasBlocks, isFalse);
      // 与书架书同 id，加架后直接共享缓存
      final shelfBook = BookshelfBook(
        id: id,
        title: '搜索书',
        author: '作者',
        origin: BookOrigin.network,
        sourceUrl: textSourceUrl,
        bookUrl: 'https://src.test/book/1',
      );
      expect((await repo.loadChapter(shelfBook, 0)).content, '第一章正文。');
      expect(
        await repo.cachedChapterCountFor(ContentBookRef.fromSearchBook(search)),
        1,
      );
    });

    test('缓存中的图文章节可读出有序图文块（content 可为空）', () async {
      final storage = InMemoryReaderStorage();
      const search = SearchBook(
        name: '漫画',
        author: '作者',
        bookUrl: 'https://img.test/comic/1',
        origin: imageSourceUrl,
      );
      final ref = ContentBookRef.fromSearchBook(search);
      await storage.writeString(
        ReaderContentRepository.tocKey(ref.id),
        jsonEncode(<String, dynamic>{
          'version': 1,
          'chapters': <Map<String, dynamic>>[
            const ChapterInfo(
              title: '第 1 话',
              url: 'https://img.test/c/1',
            ).toJson(),
          ],
        }),
      );
      await storage.writeString(
        ReaderContentRepository.chapterKey(ref.id, 0),
        jsonEncode(<String, dynamic>{
          'title': '第 1 话',
          'content': '',
          'cachedAt': 1700000000000,
          'blocks': <Map<String, dynamic>>[
            const ContentBlock(
              type: 'image',
              src: 'art/p1.png',
              source: 'dom-html',
            ).toJson(),
            const ContentBlock(type: 'text', text: '说明文字').toJson(),
          ],
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      final chapter = await repo.loadChapterFor(ref, 0);
      expect(chapter.content, isEmpty);
      expect(chapter.hasBlocks, isTrue);
      expect(chapter.blocks.length, 2);
      expect(chapter.blocks[0].isImage, isTrue);
      expect(chapter.blocks[0].src, 'art/p1.png');
      expect(chapter.blocks[1].isText, isTrue);
      expect(chapter.blocks[1].text, '说明文字');
      expect(chapter.fromCache, isTrue);
    });

    test('详情加载：演示书与缺少详情规则的书源返回 null', () async {
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: makeServices(),
      );
      final demo = demoBooks.first.toShelfBook(now: now);
      expect(
        await repo.loadBookInfoFor(ContentBookRef.fromShelfBook(demo)),
        isNull,
      );

      final ref = ContentBookRef.fromSearchBook(
        const SearchBook(
          name: '无详情书',
          author: '作者',
          bookUrl: 'https://src.test/book/1',
          origin: textSourceUrl,
        ),
      );
      // textSource 未配置 ruleBookInfo.name → 不发起解析，返回 null
      expect(await repo.loadBookInfoFor(ref), isNull);
      expect(repo.readingKindOfSource(imageSource), SourceReadingKind.image);
      expect(repo.readingKindOfSource(textSource), SourceReadingKind.text);
      expect(await repo.readingKindForRef(ref), SourceReadingKind.text);
      expect(await repo.sourceNameFor(imageSourceUrl), '图库源');
      expect(await repo.sourceNameFor('https://missing.test'), '');
      expect(await repo.findSource('https://missing.test'), isNull);
    });
  });
}
