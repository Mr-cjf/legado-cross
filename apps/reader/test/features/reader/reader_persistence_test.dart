import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

import '../../support/modu_tuku_fixture.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  const textSourceUrl = 'https://src.test/text';
  const nextSourceUrl = 'https://src.test/next';
  const replaySourceUrl = 'https://www.tuku.cc/';
  const replayBookUrl = '/offline-sample/comic/tk-g01-1/';

  BookSource tukuSource() => BookSource.fromJson(loadTukuFixture04());

  AppServices makeReplayServices({
    List<BookSource> extra = const <BookSource>[],
  }) {
    return createDefaultAppServices(
      repository: InMemoryBookSourceRepository(
        initialSources: <BookSource>[tukuSource(), ...extra],
      ),
    );
  }

  BookshelfBook networkBook({
    String sourceUrl = textSourceUrl,
    String bookUrl = 'https://src.test/book/1',
    String sourceName = '文字源',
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

  ReadingProgress readingProgress(
    String bookId, {
    int chapterIndex = 0,
    int charOffset = 0,
    int chapterLength = 100,
    int chapterCount = 10,
  }) {
    return ReadingProgress(
      bookId: bookId,
      chapterIndex: chapterIndex,
      charOffset: charOffset,
      chapterLength: chapterLength,
      chapterCount: chapterCount,
      updatedAt: now,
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

  /// 用真实 FileReaderStorage 在探针目录里生成某个 key 对应的文件名，
  /// 避免在测试里复制存储层的私有哈希实现。
  Future<String> fileNameForKey(String key) async {
    final probe = Directory.systemTemp.createTempSync('legado_probe_');
    try {
      final storage = FileReaderStorage(probe);
      await storage.writeString(key, 'probe');
      final files = probe.listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      return files.single.path.split(Platform.pathSeparator).last;
    } finally {
      if (probe.existsSync()) probe.deleteSync(recursive: true);
    }
  }

  /// 在目标文件位置放一个同名目录：新文件无法重命名覆盖该目录，写盘失败；
  /// 仅用于尚无旧文件、失败后不需要保留旧内容的 key。
  Directory blockTargetWrite(Directory dir, String fileName) {
    final blocker = Directory('${dir.path}${Platform.pathSeparator}$fileName');
    blocker.createSync(recursive: true);
    return blocker;
  }

  /// 把当前存储目录整体移走，并在原路径放一个文件，使已打开的
  /// FileReaderStorage 所有写入失败，同时把旧磁盘内容完整保留在 backup。
  Future<Directory> blockStorageDirectory(Directory dir) async {
    final backup = Directory('${dir.path}_backup');
    await dir.rename(backup.path);
    await File(dir.path).writeAsString('blocked');
    return backup;
  }

  Future<void> restoreStorageDirectory(Directory dir, Directory backup) async {
    final blocker = File(dir.path);
    if (await blocker.exists()) await blocker.delete();
    await backup.rename(dir.path);
  }

  group('内存存储：迟到进度与书签防污染', () {
    test('放弃试读后的迟到进度与书签不写入内存或存储，重启不污染继续阅读', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage);
      await controller.load();
      await controller.addDemoBooks(now: now);
      final shelfBook = controller.books.first;
      await controller.saveProgress(
        readingProgress(shelfBook.id, chapterIndex: 1, charOffset: 12),
        immediate: true,
      );
      expect(controller.lastReadBook?.id, shelfBook.id);

      final trialBook = networkBook();
      controller.startTrial(trialBook, chapterIndex: 2, now: now);
      expect(controller.progressForId(trialBook.id)?.chapterIndex, 2);
      controller.discardTrial();
      expect(controller.trialSession, isNull);

      // 放弃试读后才到达的页面销毁/退后台保存。
      await controller.saveProgress(
        readingProgress(trialBook.id, chapterIndex: 7, charOffset: 80),
        immediate: true,
      );
      expect(controller.progressForId(trialBook.id), isNull);
      expect(controller.lastReadBook?.id, shelfBook.id);
      expect(controller.continueReadingBook?.id, shelfBook.id);
      expect(
        storage.snapshot[ReaderController.progressKey] ?? '',
        isNot(contains(trialBook.id)),
      );
      expect(storage.snapshot[ReaderController.lastBookKey], shelfBook.id);

      expect(await controller.toggleBookmark(trialBook.id, 3), isFalse);
      expect(controller.bookmarksFor(trialBook.id), isEmpty);
      expect(
        storage.snapshot[ReaderController.bookmarksKey] ?? '',
        isNot(contains(trialBook.id)),
      );

      controller.dispose();
      final second = makeController(storage);
      await second.load();
      expect(second.books.map((book) => book.id), demoBooks.map((d) => d.id));
      expect(second.progressForId(trialBook.id), isNull);
      expect(second.bookmarksFor(trialBook.id), isEmpty);
      expect(second.lastReadBook?.id, shelfBook.id);
      expect(second.continueReadingBook?.id, shelfBook.id);
      second.dispose();
    });

    test('有效试读的进度只更新试读内存，不覆盖书架的进度与上次阅读', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage);
      await controller.load();
      await controller.addDemoBooks(now: now);
      final shelfBook = controller.books.first;
      await controller.saveProgress(
        readingProgress(shelfBook.id, chapterIndex: 1, charOffset: 10),
        immediate: true,
      );

      final trialBook = networkBook();
      controller.startTrial(trialBook, chapterIndex: 2, now: now);
      await controller.saveProgress(
        readingProgress(trialBook.id, chapterIndex: 4, charOffset: 44),
        immediate: true,
      );
      expect(controller.progressForId(trialBook.id)?.chapterIndex, 4);
      expect(controller.progressForId(trialBook.id), isNotNull);
      expect(controller.lastReadBook?.id, shelfBook.id);
      expect(
        storage.snapshot[ReaderController.progressKey] ?? '',
        isNot(contains(trialBook.id)),
      );
      expect(
        storage.snapshot[ReaderController.progressKey],
        contains(shelfBook.id),
      );
      expect(storage.snapshot[ReaderController.lastBookKey], shelfBook.id);

      expect(await controller.toggleBookmark(trialBook.id, 5), isTrue);
      expect(controller.bookmarksFor(trialBook.id), <int>[5]);
      expect(
        storage.snapshot[ReaderController.bookmarksKey] ?? '',
        isNot(contains(trialBook.id)),
      );

      controller.dispose();
      final second = makeController(storage);
      await second.load();
      expect(second.trialSession, isNull);
      expect(second.progressForId(trialBook.id), isNull);
      expect(second.bookmarksFor(trialBook.id), isEmpty);
      expect(second.progressForId(shelfBook.id)?.chapterIndex, 1);
      expect(second.lastReadBook?.id, shelfBook.id);
      second.dispose();
    });

    test('移出书架后的迟到进度、书签与 markActive 不写回存储', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage);
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      final added = await controller.commitAddToShelf(
        book: book,
        initialProgress: readingProgress(book.id, chapterIndex: 2),
        bookmarks: <int>[1],
      );
      expect(added.added, isTrue);
      expect(controller.lastReadBook?.id, book.id);

      await controller.removeBook(book.id);
      final shelfAfterRemove =
          storage.snapshot[ReaderController.shelfKey] ?? '';
      final progressAfterRemove =
          storage.snapshot[ReaderController.progressKey] ?? '';
      final bookmarksAfterRemove =
          storage.snapshot[ReaderController.bookmarksKey] ?? '';
      final lastAfterRemove =
          storage.snapshot[ReaderController.lastBookKey] ?? '';
      expect(shelfAfterRemove, isNot(contains(book.id)));
      expect(progressAfterRemove, isNot(contains(book.id)));
      expect(bookmarksAfterRemove, isNot(contains(book.id)));
      expect(lastAfterRemove.trim(), isEmpty);

      await controller.saveProgress(
        readingProgress(book.id, chapterIndex: 6, charOffset: 66),
        immediate: true,
      );
      expect(await controller.toggleBookmark(book.id, 2), isFalse);
      await controller.markActive(book.id);

      expect(controller.findBook(book.id), isNull);
      expect(controller.progressForId(book.id), isNull);
      expect(controller.bookmarksFor(book.id), isEmpty);
      expect(controller.lastReadBook, isNull);
      expect(controller.continueReadingBook, isNull);
      expect(
        storage.snapshot[ReaderController.shelfKey] ?? '',
        shelfAfterRemove,
      );
      expect(
        storage.snapshot[ReaderController.progressKey] ?? '',
        progressAfterRemove,
      );
      expect(
        storage.snapshot[ReaderController.bookmarksKey] ?? '',
        bookmarksAfterRemove,
      );
      expect(
        storage.snapshot[ReaderController.lastBookKey] ?? '',
        lastAfterRemove,
      );

      controller.dispose();
      final second = makeController(storage);
      await second.load();
      expect(second.books, isEmpty);
      expect(second.progressForId(book.id), isNull);
      expect(second.bookmarksFor(book.id), isEmpty);
      expect(second.lastReadBook, isNull);
      second.dispose();
    });

    test('在架书（含演示书）的进度、书签与上次阅读正常保存并保留', () async {
      final storage = InMemoryReaderStorage();
      final controller = makeController(storage);
      await controller.load();
      await controller.addDemoBooks(now: now);
      final demo = controller.books.first;

      await controller.saveProgress(
        readingProgress(demo.id, chapterIndex: 1, charOffset: 25),
        immediate: true,
      );
      expect(await controller.toggleBookmark(demo.id, 2), isTrue);
      expect(await controller.toggleBookmark(demo.id, 0), isTrue);
      expect(await controller.toggleBookmark(demo.id, 2), isFalse);
      expect(controller.bookmarksFor(demo.id), <int>[0]);
      expect(controller.lastReadBook?.id, demo.id);

      final shelfBook = networkBook(sourceName: '文字源');
      await controller.commitAddToShelf(book: shelfBook);
      await controller.saveProgress(
        readingProgress(shelfBook.id, chapterIndex: 3, charOffset: 33),
        immediate: true,
      );
      expect(controller.lastReadBook?.id, shelfBook.id);
      expect(controller.continueReadingBook?.id, shelfBook.id);
      await controller.markActive(demo.id);
      expect(controller.lastReadBook?.id, demo.id);

      controller.dispose();
      final second = makeController(storage);
      await second.load();
      expect(second.progressForId(demo.id)?.chapterIndex, 1);
      expect(second.progressForId(demo.id)?.charOffset, 25);
      expect(second.bookmarksFor(demo.id), <int>[0]);
      expect(second.progressForId(shelfBook.id)?.chapterIndex, 3);
      expect(second.lastReadBook?.id, demo.id);
      second.dispose();
    });
  });

  group('真实 FileReaderStorage：写入失败回滚与重启', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('legado_reader_persistence_');
    });

    tearDown(() {
      for (final path in <String>[dir.path, '${dir.path}_backup']) {
        final type = FileSystemEntity.typeSync(path);
        if (type == FileSystemEntityType.directory) {
          Directory(path).deleteSync(recursive: true);
        } else if (type == FileSystemEntityType.file) {
          File(path).deleteSync();
        }
      }
    });

    test('加入书架写入失败时回滚内存与磁盘，重启后不出现半状态', () async {
      final storage = FileReaderStorage(dir);
      final controller = makeController(storage);
      await controller.load();
      await controller.addDemoBooks(now: now);
      final demo = controller.books.first;
      await controller.saveProgress(
        readingProgress(demo.id, chapterIndex: 1, charOffset: 15),
        immediate: true,
      );

      final baseline = FileReaderStorage(dir);
      final oldShelf = await baseline.readString(ReaderController.shelfKey);
      final oldProgress = await baseline.readString(
        ReaderController.progressKey,
      );
      final oldBookmarks = await baseline.readString(
        ReaderController.bookmarksKey,
      );
      final oldLastBook = await baseline.readString(
        ReaderController.lastBookKey,
      );
      expect(oldShelf, isNotNull);
      expect(oldProgress, isNotNull);
      expect(oldBookmarks, isNull);
      expect(oldLastBook, demo.id);

      final book = networkBook(sourceName: '文字源');
      // 书架与进度会先写成功，第三键（书签）写入时失败：
      // 前两键必须由事务回滚恢复为旧磁盘内容。
      final blocker = blockTargetWrite(
        dir,
        await fileNameForKey(ReaderController.bookmarksKey),
      );

      await expectLater(
        controller.commitAddToShelf(
          book: book,
          initialProgress: readingProgress(book.id, chapterIndex: 2),
          bookmarks: <int>[1],
        ),
        throwsA(isA<StateError>()),
      );

      expect(controller.findBook(book.id), isNull);
      expect(controller.books.length, demoBooks.length);
      expect(controller.progressForId(book.id), isNull);
      expect(controller.bookmarksFor(book.id), isEmpty);
      expect(controller.progressForId(demo.id)?.chapterIndex, 1);
      expect(controller.progressForId(demo.id)?.charOffset, 15);
      expect(controller.lastReadBook?.id, demo.id);

      final reopened = FileReaderStorage(dir);
      expect(await reopened.readString(ReaderController.shelfKey), oldShelf);
      expect(
        await reopened.readString(ReaderController.progressKey),
        oldProgress,
      );
      expect(await reopened.readString(ReaderController.bookmarksKey), isNull);
      expect(
        await reopened.readString(ReaderController.lastBookKey),
        oldLastBook,
      );

      final restarted = makeController(FileReaderStorage(dir));
      await restarted.load();
      expect(restarted.findBook(book.id), isNull);
      expect(restarted.books.length, demoBooks.length);
      expect(restarted.progressForId(demo.id)?.chapterIndex, 1);
      expect(restarted.progressForId(book.id), isNull);
      expect(restarted.bookmarksFor(book.id), isEmpty);
      restarted.dispose();

      blocker.deleteSync(recursive: true);
      final retry = await controller.commitAddToShelf(
        book: book,
        initialProgress: readingProgress(book.id, chapterIndex: 2),
        bookmarks: <int>[1],
      );
      expect(retry.added, isTrue);
      final afterRetry = makeController(FileReaderStorage(dir));
      await afterRetry.load();
      expect(afterRetry.findBook(book.id), isNotNull);
      expect(afterRetry.progressForId(book.id)?.chapterIndex, 2);
      expect(afterRetry.bookmarksFor(book.id), <int>[1]);
      expect(afterRetry.progressForId(demo.id)?.chapterIndex, 1);
      afterRetry.dispose();
      controller.dispose();
    });

    test('换源写入失败时回滚书架与磁盘，重启后仍为旧来源', () async {
      final storage = FileReaderStorage(dir);
      final controller = makeController(storage);
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      final added = await controller.commitAddToShelf(
        book: book,
        initialProgress: readingProgress(book.id, chapterIndex: 1),
      );
      expect(added.added, isTrue);

      final baseline = FileReaderStorage(dir);
      final oldShelf = await baseline.readString(ReaderController.shelfKey);
      expect(oldShelf, contains(textSourceUrl));
      expect(oldShelf, isNot(contains(nextSourceUrl)));

      // 存储目录被占位：本次写入失败，旧磁盘内容保留在 backup 目录。
      final backup = await blockStorageDirectory(dir);
      await expectLater(
        controller.switchSource(
          book.id,
          sourceUrl: nextSourceUrl,
          sourceName: '新书源',
          bookUrl: 'https://next.test/book/9',
        ),
        throwsA(isA<StateError>()),
      );
      expect(storage.isDegraded, isTrue);
      expect(controller.findBook(book.id)?.sourceUrl, textSourceUrl);
      expect(controller.findBook(book.id)?.sourceName, '文字源');
      expect(controller.findBook(book.id)?.bookUrl, 'https://src.test/book/1');

      final fromBackup = makeController(FileReaderStorage(backup));
      await fromBackup.load();
      expect(fromBackup.books.single.sourceUrl, textSourceUrl);
      expect(fromBackup.books.single.sourceName, '文字源');
      fromBackup.dispose();

      await restoreStorageDirectory(dir, backup);
      final reopened = makeController(FileReaderStorage(dir));
      await reopened.load();
      expect(reopened.books.single.sourceUrl, textSourceUrl);
      expect(reopened.books.single.sourceName, '文字源');
      reopened.dispose();

      final retry = await controller.switchSource(
        book.id,
        sourceUrl: nextSourceUrl,
        sourceName: '新书源',
        bookUrl: 'https://next.test/book/9',
      );
      expect(retry.status, SwitchSourceStatus.switched);
      expect(storage.isDegraded, isFalse);
      final afterRetry = makeController(FileReaderStorage(dir));
      await afterRetry.load();
      expect(afterRetry.books.single.sourceUrl, nextSourceUrl);
      expect(afterRetry.books.single.sourceName, '新书源');
      afterRetry.dispose();
      controller.dispose();
    });

    test('交错回归：失败键后另一键成功清零全局标记，事务仍按本次结果回滚并可重试', () async {
      final storage = _InterleavingFileReaderStorage(dir);
      final controller = makeController(storage);
      await controller.load();
      await controller.addDemoBooks(now: now);
      final demo = controller.books.first;
      await controller.saveProgress(
        readingProgress(demo.id, chapterIndex: 1, charOffset: 15),
        immediate: true,
      );

      final baseline = FileReaderStorage(dir);
      final oldShelf = await baseline.readString(ReaderController.shelfKey);
      final oldProgress = await baseline.readString(
        ReaderController.progressKey,
      );
      final oldLastBook = await baseline.readString(
        ReaderController.lastBookKey,
      );
      expect(oldShelf, isNotNull);
      expect(oldProgress, isNotNull);
      expect(await baseline.readString(ReaderController.bookmarksKey), isNull);

      const probeKey = 'reader.concurrent.probe';
      final blocker = blockTargetWrite(
        dir,
        await fileNameForKey(ReaderController.bookmarksKey),
      );
      storage.blockedKey = ReaderController.bookmarksKey;
      storage.interleavedKey = probeKey;
      final book = networkBook(sourceName: '文字源');

      await expectLater(
        controller.commitAddToShelf(
          book: book,
          initialProgress: readingProgress(book.id, chapterIndex: 2),
          bookmarks: <int>[1],
        ),
        throwsA(isA<StateError>()),
      );

      expect(storage.interleavedSuccesses, 1);
      // 另一 key 成功落盘后全局 isDegraded 已清零；旧判定会在此误报成功。
      expect(storage.degradedAfterInterleave, isFalse);
      expect(storage.isDegraded, isFalse);
      expect(controller.findBook(book.id), isNull);
      expect(controller.books.length, demoBooks.length);
      expect(controller.progressForId(book.id), isNull);
      expect(controller.bookmarksFor(book.id), isEmpty);
      expect(controller.progressForId(demo.id)?.chapterIndex, 1);
      expect(controller.lastReadBook?.id, demo.id);

      // 当前实例的 memo（含失败键书签）也已回滚到旧值。
      expect(await storage.readString(ReaderController.shelfKey), oldShelf);
      expect(
        await storage.readString(ReaderController.progressKey),
        oldProgress,
      );
      expect(await storage.readString(ReaderController.bookmarksKey), isNull);
      expect(
        await storage.readString(ReaderController.lastBookKey),
        oldLastBook,
      );
      expect(await storage.readString(probeKey), 'interleaved');

      // 重启后实际落盘状态是旧状态，且另一 key 的成功写入真实存在。
      final reopened = FileReaderStorage(dir);
      expect(await reopened.readString(ReaderController.shelfKey), oldShelf);
      expect(
        await reopened.readString(ReaderController.progressKey),
        oldProgress,
      );
      expect(await reopened.readString(ReaderController.bookmarksKey), isNull);
      expect(
        await reopened.readString(ReaderController.lastBookKey),
        oldLastBook,
      );
      expect(await reopened.readString(probeKey), 'interleaved');
      final restarted = makeController(FileReaderStorage(dir));
      await restarted.load();
      expect(restarted.findBook(book.id), isNull);
      expect(restarted.books.length, demoBooks.length);
      expect(restarted.progressForId(demo.id)?.chapterIndex, 1);
      expect(restarted.lastReadBook?.id, demo.id);
      restarted.dispose();

      blocker.deleteSync(recursive: true);
      storage.blockedKey = null;
      storage.interleavedKey = null;
      final retry = await controller.commitAddToShelf(
        book: book,
        initialProgress: readingProgress(book.id, chapterIndex: 2),
        bookmarks: <int>[1],
      );
      expect(retry.added, isTrue);
      final afterRetry = makeController(FileReaderStorage(dir));
      await afterRetry.load();
      expect(afterRetry.findBook(book.id), isNotNull);
      expect(afterRetry.progressForId(book.id)?.chapterIndex, 2);
      expect(afterRetry.bookmarksFor(book.id), <int>[1]);
      afterRetry.dispose();
      controller.dispose();
    });

    test('回滚自身失败时保留原始异常信息并标明恢复不完整', () async {
      final storage = _RollbackFailingStorage();
      final controller = makeController(storage);
      await controller.load();
      await controller.addDemoBooks(now: now);
      final demo = controller.books.first;
      await controller.saveProgress(
        readingProgress(demo.id, chapterIndex: 1),
        immediate: true,
      );
      final oldShelf = storage.inner.snapshot[ReaderController.shelfKey];
      final oldProgress = storage.inner.snapshot[ReaderController.progressKey];
      expect(oldShelf, isNotNull);
      expect(oldProgress, isNotNull);

      final book = networkBook(sourceName: '文字源');
      storage.failNextWriteKey = ReaderController.progressKey;
      storage.failAlwaysWriteKey = ReaderController.progressKey;

      Object? thrown;
      try {
        await controller.commitAddToShelf(
          book: book,
          initialProgress: readingProgress(book.id, chapterIndex: 2),
        );
      } catch (error) {
        thrown = error;
      }

      expect(thrown, isA<StateError>());
      final message = (thrown! as StateError).message;
      expect(message, contains('disk full: ${ReaderController.progressKey}'));
      expect(message, contains('回滚不完整'));
      expect(message, contains(ReaderController.progressKey));
      // 外层事务仍回滚控制器内存，不留下新书半状态。
      expect(controller.findBook(book.id), isNull);
      expect(controller.progressForId(book.id), isNull);
      expect(controller.progressForId(demo.id)?.chapterIndex, 1);
      expect(storage.inner.snapshot[ReaderController.shelfKey], oldShelf);
      expect(storage.inner.snapshot[ReaderController.progressKey], oldProgress);
      controller.dispose();
    });

    test('书签写入失败时回滚内存与磁盘，重启后保留旧书签', () async {
      final storage = FileReaderStorage(dir);
      final controller = makeController(storage);
      await controller.load();
      await controller.addDemoBooks(now: now);
      final book = controller.books.first;
      final bookmarksFile = await fileNameForKey(ReaderController.bookmarksKey);

      // 首次写入失败（无旧书签）：目标路径被目录占位。
      var blocker = blockTargetWrite(dir, bookmarksFile);
      await expectLater(
        controller.toggleBookmark(book.id, 2),
        throwsA(isA<StateError>()),
      );
      expect(controller.bookmarksFor(book.id), isEmpty);
      expect(
        await FileReaderStorage(dir).readString(ReaderController.bookmarksKey),
        isNull,
      );
      blocker.deleteSync(recursive: true);

      expect(await controller.toggleBookmark(book.id, 0), isTrue);
      expect(controller.bookmarksFor(book.id), <int>[0]);

      // 已有书签时写入失败：内存回滚，旧书签仍在磁盘。
      final backup = await blockStorageDirectory(dir);
      await expectLater(
        controller.toggleBookmark(book.id, 2),
        throwsA(isA<StateError>()),
      );
      expect(storage.isDegraded, isTrue);
      expect(controller.bookmarksFor(book.id), <int>[0]);

      final fromBackup = makeController(FileReaderStorage(backup));
      await fromBackup.load();
      expect(fromBackup.bookmarksFor(book.id), <int>[0]);
      fromBackup.dispose();
      await restoreStorageDirectory(dir, backup);

      final reopened = makeController(FileReaderStorage(dir));
      await reopened.load();
      expect(reopened.bookmarksFor(book.id), <int>[0]);
      reopened.dispose();

      expect(await controller.toggleBookmark(book.id, 2), isTrue);
      expect(controller.bookmarksFor(book.id), <int>[0, 2]);
      final afterRetry = makeController(FileReaderStorage(dir));
      await afterRetry.load();
      expect(afterRetry.bookmarksFor(book.id), <int>[0, 2]);
      afterRetry.dispose();
      controller.dispose();
    });

    test('读取损坏旧文件后仍可正常加入并落盘，不误判降级', () async {
      final shelfFile = File(
        '${dir.path}${Platform.pathSeparator}'
        '${await fileNameForKey(ReaderController.shelfKey)}',
      );
      shelfFile.writeAsStringSync('{这不是合法 JSON');

      final storage = FileReaderStorage(dir);
      final controller = makeController(storage);
      await controller.load();
      expect(controller.books, isEmpty);
      expect(controller.loadError, isNull);

      final book = networkBook(sourceName: '文字源');
      final result = await controller.commitAddToShelf(book: book);
      expect(result.added, isTrue);
      expect(storage.isDegraded, isFalse);
      expect(controller.books.single.id, book.id);

      final restarted = makeController(FileReaderStorage(dir));
      await restarted.load();
      expect(restarted.books.single.id, book.id);
      restarted.dispose();
      controller.dispose();
    });

    test('真实文件存储：丢弃试读/移出书架后的迟到进度重启不污染', () async {
      final storage = FileReaderStorage(dir);
      final controller = makeController(storage);
      await controller.load();
      await controller.addDemoBooks(now: now);
      final demo = controller.books.first;
      await controller.saveProgress(
        readingProgress(demo.id, chapterIndex: 1, charOffset: 10),
        immediate: true,
      );

      final trialBook = networkBook();
      controller.startTrial(trialBook, chapterIndex: 2, now: now);
      controller.discardTrial();
      await controller.saveProgress(
        readingProgress(trialBook.id, chapterIndex: 6, charOffset: 60),
        immediate: true,
      );
      expect(await controller.toggleBookmark(trialBook.id, 4), isFalse);
      expect(controller.progressForId(trialBook.id), isNull);
      expect(controller.lastReadBook?.id, demo.id);

      controller.dispose();
      final restarted = makeController(FileReaderStorage(dir));
      await restarted.load();
      expect(restarted.progressForId(trialBook.id), isNull);
      expect(restarted.bookmarksFor(trialBook.id), isEmpty);
      expect(restarted.lastReadBook?.id, demo.id);
      expect(restarted.continueReadingBook?.id, demo.id);

      await restarted.removeBook(demo.id);
      await restarted.saveProgress(
        readingProgress(demo.id, chapterIndex: 4, charOffset: 40),
        immediate: true,
      );
      await restarted.markActive(demo.id);
      expect(restarted.progressForId(demo.id), isNull);
      expect(restarted.lastReadBook?.id, isNot(demo.id));
      restarted.dispose();

      final afterRemove = makeController(FileReaderStorage(dir));
      await afterRemove.load();
      expect(afterRemove.findBook(demo.id), isNull);
      expect(afterRemove.progressForId(demo.id), isNull);
      expect(afterRemove.lastReadBook?.id, isNot(demo.id));
      afterRemove.dispose();
    });
  });

  group('离线回放样本入架与换源收敛（真实 04 夹具）', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('legado_offline_replay_');
    });

    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    BookshelfBook replayBook({
      String bookUrl = replayBookUrl,
      String sourceName = '图库漫画',
    }) {
      return networkBook(
        sourceUrl: replaySourceUrl,
        bookUrl: bookUrl,
        sourceName: sourceName,
      );
    }

    test('真实 04 样本 addBook/commitAddToShelf 被拒绝，书架与重启无污染', () async {
      final controller = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(),
      );
      await controller.load();
      await controller.addDemoBooks(now: now);
      final demo = controller.books.first;
      await controller.saveProgress(
        readingProgress(demo.id, chapterIndex: 1, charOffset: 12),
        immediate: true,
      );

      final book = replayBook();
      await expectLater(
        controller.addBook(book),
        throwsA(
          isA<OfflineReplayTargetException>().having(
            (error) => error.message,
            'message',
            contains('离线回放样本'),
          ),
        ),
      );
      final other = replayBook(bookUrl: '/offline-sample/comic/tk-g02-1/');
      await expectLater(
        controller.commitAddToShelf(
          book: other,
          initialProgress: readingProgress(other.id, chapterIndex: 4),
          bookmarks: <int>[3],
        ),
        throwsA(isA<OfflineReplayTargetException>()),
      );

      expect(controller.books.length, demoBooks.length);
      expect(controller.findBook(book.id), isNull);
      expect(controller.findBook(other.id), isNull);
      expect(controller.progressForId(other.id), isNull);
      expect(controller.bookmarksFor(other.id), isEmpty);
      expect(controller.progressForId(demo.id)?.chapterIndex, 1);
      expect(controller.lastReadBook?.id, demo.id);
      controller.dispose();

      final restarted = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(),
      );
      await restarted.load();
      expect(restarted.findBook(book.id), isNull);
      expect(restarted.findBook(other.id), isNull);
      expect(restarted.progressForId(other.id), isNull);
      expect(restarted.bookmarksFor(other.id), isEmpty);
      expect(restarted.findBook(demo.id), isNotNull);
      expect(restarted.progressForId(demo.id)?.chapterIndex, 1);
      expect(restarted.lastReadBook?.id, demo.id);
      restarted.dispose();
    });

    test('真实 04 试读转正被拒绝但试读仍可用，重启不留下书架与进度污染', () async {
      final controller = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(),
      );
      await controller.load();
      await controller.addDemoBooks(now: now);
      final demo = controller.books.first;
      final book = replayBook();
      expect(controller.startTrial(book, chapterIndex: 2, now: now), isNotNull);
      await controller.saveProgress(
        readingProgress(book.id, chapterIndex: 3, charOffset: 8),
        immediate: true,
      );
      expect(await controller.toggleBookmark(book.id, 5), isTrue);

      await expectLater(
        controller.commitTrialToShelf(),
        throwsA(isA<OfflineReplayTargetException>()),
      );

      expect(controller.trialSession?.bookId, book.id);
      expect(controller.isTrialBook(book.id), isTrue);
      expect(controller.findBook(book.id), isNull);
      expect(controller.progressForId(book.id)?.chapterIndex, 3);
      expect(controller.bookmarksFor(book.id), <int>[5]);
      // 拒绝转正后试读仍可继续保存进度与书签（仅留在内存）。
      await controller.saveProgress(
        readingProgress(book.id, chapterIndex: 4, charOffset: 16),
        immediate: true,
      );
      expect(controller.progressForId(book.id)?.chapterIndex, 4);
      expect(await controller.toggleBookmark(book.id, 6), isTrue);
      expect(controller.bookmarksFor(book.id), <int>[5, 6]);
      controller.dispose();

      final restarted = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(),
      );
      await restarted.load();
      expect(restarted.findBook(book.id), isNull);
      expect(restarted.progressForId(book.id), isNull);
      expect(restarted.bookmarksFor(book.id), isEmpty);
      expect(restarted.trialSession, isNull);
      expect(restarted.books.length, demoBooks.length);
      expect(restarted.findBook(demo.id), isNotNull);
      restarted.dispose();
    });

    test('切源目标命中真实 04 样本时拒绝，书架来源与进度书签保持并可重启', () async {
      final textSource = const BookSource(
        bookSourceUrl: textSourceUrl,
        bookSourceName: '文字源',
      );
      final controller = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(extra: <BookSource>[textSource]),
      );
      await controller.load();
      final book = networkBook(
        sourceName: '文字源',
        tocUrl: 'https://src.test/toc',
      );
      await controller.commitAddToShelf(
        book: book,
        initialProgress: readingProgress(
          book.id,
          chapterIndex: 2,
          charOffset: 20,
        ),
        bookmarks: <int>[1, 3],
      );

      // 显式给出 sourceName 也不能绕过目标书源读取与离线样本识别。
      await expectLater(
        controller.switchSource(
          book.id,
          sourceUrl: replaySourceUrl,
          sourceName: '图库漫画',
          bookUrl: replayBookUrl,
        ),
        throwsA(isA<OfflineReplayTargetException>()),
      );
      // 普通 bookUrl 但目标 tocUrl 落在回放路径内同样拒绝。
      await expectLater(
        controller.switchSource(
          book.id,
          sourceUrl: replaySourceUrl,
          sourceName: '图库漫画',
          bookUrl: 'https://www.tuku.cc/comic/1/',
          tocUrl: replayBookUrl,
        ),
        throwsA(isA<OfflineReplayTargetException>()),
      );

      final current = controller.findBook(book.id)!;
      expect(current.sourceUrl, textSourceUrl);
      expect(current.sourceName, '文字源');
      expect(current.bookUrl, book.bookUrl);
      expect(current.tocUrl, book.tocUrl);
      expect(controller.books.length, 1);
      expect(controller.progressForId(book.id)?.chapterIndex, 2);
      expect(controller.progressForId(book.id)?.charOffset, 20);
      expect(controller.bookmarksFor(book.id), <int>[1, 3]);
      controller.dispose();

      final restarted = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(extra: <BookSource>[textSource]),
      );
      await restarted.load();
      final reloaded = restarted.findBook(book.id)!;
      expect(reloaded.sourceUrl, textSourceUrl);
      expect(reloaded.sourceName, '文字源');
      expect(reloaded.bookUrl, book.bookUrl);
      expect(reloaded.tocUrl, book.tocUrl);
      expect(restarted.progressForId(book.id)?.chapterIndex, 2);
      expect(restarted.bookmarksFor(book.id), <int>[1, 3]);
      restarted.dispose();
    });

    test('试读换源目标命中真实 04 样本时拒绝且试读保持原来源', () async {
      const textSource = BookSource(
        bookSourceUrl: textSourceUrl,
        bookSourceName: '文字源',
      );
      final controller = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(extra: <BookSource>[textSource]),
      );
      await controller.load();
      final book = networkBook(sourceName: '文字源');
      controller.startTrial(book, chapterIndex: 1, now: now);

      await expectLater(
        controller.switchSource(
          book.id,
          sourceUrl: replaySourceUrl,
          bookUrl: replayBookUrl,
        ),
        throwsA(isA<OfflineReplayTargetException>()),
      );

      expect(controller.isTrialBook(book.id), isTrue);
      expect(controller.trialSession?.book.sourceUrl, textSourceUrl);
      expect(controller.trialSession?.book.bookUrl, book.bookUrl);
      expect(controller.progressForId(book.id)?.chapterIndex, 1);
      controller.dispose();

      final restarted = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(extra: <BookSource>[textSource]),
      );
      await restarted.load();
      expect(restarted.findBook(book.id), isNull);
      expect(restarted.progressForId(book.id), isNull);
      expect(restarted.trialSession, isNull);
      restarted.dispose();
    });

    test('边界：同源普通路径、仅注释源、缺失源与演示书按既有契约入架', () async {
      const commentSource = BookSource(
        bookSourceUrl: 'https://comment.test/',
        bookSourceName: '注释源',
        bookSourceComment: 'TUKU-OFFLINE-SAMPLE-v1',
      );
      final controller = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(extra: <BookSource>[commentSource]),
      );
      await controller.load();

      final sameSourceNormal = replayBook(
        bookUrl: '/comic/1/',
        sourceName: '图库漫画',
      );
      expect(await controller.addBook(sameSourceNormal), isTrue);

      final commentOnly = networkBook(
        sourceUrl: 'https://comment.test/',
        bookUrl: '/offline-sample/comic/comment/',
        sourceName: '注释源',
      );
      expect(await controller.addBook(commentOnly), isTrue);

      final missingSource = networkBook(
        sourceUrl: 'https://missing.test/',
        bookUrl: replayBookUrl,
        sourceName: '',
      );
      expect(await controller.addBook(missingSource), isTrue);
      expect(controller.findBook(missingSource.id)?.sourceName, isEmpty);

      await controller.addDemoBooks(now: now);
      expect(controller.hasDemoBooks, isTrue);
      expect(controller.books.length, demoBooks.length + 3);
      controller.dispose();

      final restarted = makeController(
        FileReaderStorage(dir),
        services: makeReplayServices(extra: <BookSource>[commentSource]),
      );
      await restarted.load();
      expect(restarted.findBook(sameSourceNormal.id), isNotNull);
      expect(restarted.findBook(commentOnly.id), isNotNull);
      expect(restarted.findBook(missingSource.id), isNotNull);
      expect(restarted.hasDemoBooks, isTrue);
      restarted.dispose();
    });

    test('边界：无 services 的旧离线书架与演示书继续按既有契约读写', () async {
      final controller = makeController(FileReaderStorage(dir));
      await controller.load();
      await controller.addDemoBooks(now: now);
      final demo = controller.books.first;
      final book = replayBook();
      expect(await controller.addBook(book), isTrue);
      await controller.saveProgress(
        readingProgress(book.id, chapterIndex: 5, charOffset: 50),
        immediate: true,
      );
      expect(await controller.toggleBookmark(book.id, 7), isTrue);
      expect(await controller.toggleBookmark(demo.id, 1), isTrue);
      controller.dispose();

      final restarted = makeController(FileReaderStorage(dir));
      await restarted.load();
      expect(restarted.findBook(book.id), isNotNull);
      expect(restarted.progressForId(book.id)?.chapterIndex, 5);
      expect(restarted.progressForId(book.id)?.charOffset, 50);
      expect(restarted.bookmarksFor(book.id), <int>[7]);
      expect(restarted.findBook(demo.id), isNotNull);
      expect(restarted.bookmarksFor(demo.id), <int>[1]);
      restarted.dispose();
    });
  });
}

/// 真实 FileReaderStorage 子类：在指定 key 写失败后、把失败结果返回给
/// controller 之前，确定性地让另一 key 成功落盘，从而复现全局 isDegraded
/// 被跨 key 成功清零的交错时序（不依赖 sleep）。
class _InterleavingFileReaderStorage extends FileReaderStorage {
  _InterleavingFileReaderStorage(super.directory);

  String? blockedKey;
  String? interleavedKey;
  String interleavedValue = 'interleaved';
  int interleavedSuccesses = 0;
  bool? degradedAfterInterleave;

  Future<void> _interleaveAfterFailure(String key) async {
    if (key != blockedKey) return;
    final other = interleavedKey;
    if (other == null) return;
    final ok = await super.tryWriteString(other, interleavedValue);
    if (ok) interleavedSuccesses++;
    degradedAfterInterleave = isDegraded;
  }

  @override
  Future<bool> tryWriteString(String key, String value) async {
    final persisted = await super.tryWriteString(key, value);
    if (!persisted) {
      await _interleaveAfterFailure(key);
    }
    return persisted;
  }

  @override
  Future<void> writeString(String key, String value) async {
    final persisted = await super.tryWriteString(key, value);
    if (!persisted) {
      await _interleaveAfterFailure(key);
    }
  }
}

/// 可控失败存储：首次写指定 key 抛出原始异常，回滚期间对该 key 的写入也失败。
class _RollbackFailingStorage implements ReaderStorage {
  final InMemoryReaderStorage inner = InMemoryReaderStorage();
  String? failNextWriteKey;
  String? failAlwaysWriteKey;

  @override
  Future<String?> readString(String key) => inner.readString(key);

  @override
  Future<void> writeString(String key, String value) async {
    if (failNextWriteKey == key) {
      failNextWriteKey = null;
      throw StateError('disk full: $key');
    }
    if (failAlwaysWriteKey == key) {
      throw StateError('disk unavailable on rollback: $key');
    }
    await inner.writeString(key, value);
  }

  @override
  Future<void> remove(String key) => inner.remove(key);
}
