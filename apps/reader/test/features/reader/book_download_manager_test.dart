/// 下载管理器行为测试：单章、整本串行队列、进度、取消、失败重试、删除与持久化。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/content_blocks.dart';
import 'package:legado_cross/features/reader/data/book_download_manager.dart';
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';

/// 假图片缓存：记录落盘调用，不触碰真实磁盘。
class _FakeImageCache extends ReaderImageCache {
  _FakeImageCache(this._dir) : super(rootDir: _dir);

  final Directory _dir;
  final List<Uri> puts = <Uri>[];
  final Map<String, List<int>> stored = <String, List<int>>{};

  @override
  Future<File> put(Uri url, List<int> bytes) async {
    puts.add(url);
    stored[url.toString()] = List<int>.of(bytes);
    return File('${_dir.path}${Platform.pathSeparator}fake_${puts.length}.img');
  }
}

/// 假章节加载器：记录调用顺序并统计并发数。
class _FakeLoader {
  _FakeLoader(this.chapters);

  final Map<int, ChapterText> chapters;
  final List<int> calls = <int>[];
  int _active = 0;
  int maxActive = 0;

  Future<ChapterText> call(BookshelfBook book, int index) async {
    calls.add(index);
    _active++;
    if (_active > maxActive) maxActive = _active;
    try {
      await Future<void>.delayed(Duration.zero);
      final chapter = chapters[index];
      if (chapter == null) {
        throw StateError('章节不存在: $index');
      }
      return chapter;
    } finally {
      _active--;
    }
  }
}

/// 假图片下载器：记录 URL、Referer 与每个 URL 的尝试次数。
class _FakeFetcher {
  _FakeFetcher(this.handler);

  final Future<List<int>?> Function(Uri url, String? referer) handler;
  final List<Uri> urls = <Uri>[];
  final List<String?> referers = <String?>[];
  final Map<String, int> attempts = <String, int>{};

  Future<List<int>?> call(Uri url, {String? referer}) {
    urls.add(url);
    referers.add(referer);
    final key = url.toString();
    attempts[key] = (attempts[key] ?? 0) + 1;
    return handler(url, referer);
  }
}

Future<List<int>?> _okFetcher(Uri url, String? referer) async => <int>[1, 2, 3];

ChapterText _comicChapter(
  String title,
  List<String> imageSources, {
  Map<String, String> referers = const <String, String>{},
}) {
  return ChapterText(
    title: title,
    content: '',
    fromCache: false,
    blocks: <ContentBlock>[
      const ContentBlock(type: ContentBlock.typeText, text: '文字块'),
      for (final src in imageSources)
        ContentBlock(
          type: ContentBlock.typeImage,
          src: src,
          referer: referers[src] ?? '',
        ),
    ],
  );
}

BookshelfBook _book({String id = 'book-1'}) {
  return BookshelfBook(
    id: id,
    title: '测试漫画',
    author: '作者',
    origin: BookOrigin.network,
    sourceUrl: 'https://src.test',
    sourceName: '测试书源',
    bookUrl: 'https://src.test/book/1',
    tocUrl: 'https://src.test/book/1/toc',
  );
}

List<ChapterInfo> _toc(int count) {
  return <ChapterInfo>[
    for (var i = 0; i < count; i++)
      ChapterInfo(title: '第 ${i + 1} 话', url: 'https://src.test/c/$i'),
  ];
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('legado_book_download_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  BookDownloadManager managerOf({
    required _FakeLoader loader,
    required _FakeFetcher fetcher,
    required _FakeImageCache cache,
    List<ChapterInfo>? toc,
  }) {
    final manager = BookDownloadManager(
      loader: loader.call,
      imageFetcher: fetcher.call,
      imageCache: cache,
      tocLoader: toc == null ? null : (book) async => toc,
      rootDir: tempDir,
    );
    addTearDown(manager.dispose);
    return manager;
  }

  File storeFile() => File(
    '${tempDir.path}${Platform.pathSeparator}'
    '${BookDownloadManager.storeFileName}',
  );

  Map<String, dynamic> readStore() {
    return jsonDecode(storeFile().readAsStringSync()) as Map<String, dynamic>;
  }

  test('单章下载：只下载 http(s) 图片并落盘、记录状态与持久化', () async {
    final cache = _FakeImageCache(tempDir);
    final fetcher = _FakeFetcher(_okFetcher);
    final loader = _FakeLoader(<int, ChapterText>{
      0: _comicChapter(
        '第一话',
        <String>[
          'https://img.test/a.png',
          'relative/local.png',
          'data:image/png;base64,xxx',
          'https://img.test/b.png',
        ],
        referers: <String, String>{
          'https://img.test/a.png': 'https://ref.test/p',
        },
      ),
    });
    final manager = managerOf(loader: loader, fetcher: fetcher, cache: cache);
    final book = _book();

    await manager.downloadChapter(book, 0);

    expect(loader.calls, <int>[0]);
    expect(fetcher.urls.map((uri) => uri.toString()).toList(), <String>[
      'https://img.test/a.png',
      'https://img.test/b.png',
    ]);
    expect(fetcher.referers, <String?>['https://ref.test/p', null]);
    expect(cache.puts.length, 2);
    expect(cache.puts.first.toString(), 'https://img.test/a.png');

    final state = manager.stateOf(book.id, 0);
    expect(state, isNotNull);
    expect(state!.status, BookDownloadStatus.done);
    expect(state.completedImages, 2);
    expect(state.totalImages, 2);
    expect(state.error, isNull);
    expect(state.fraction, 1);
    expect(manager.isChapterDownloaded(book.id, 0), isTrue);
    expect(await manager.downloadedChapterCount(book.id), 1);
    expect(manager.stateOf(book.id, 1), isNull);
    expect(manager.progress.value?.status, BookDownloadStatus.done);
    expect(manager.progress.value?.completedImages, 2);

    expect(storeFile().existsSync(), isTrue);
    expect(readStore()[book.id], <int>[0]);
  });

  test('整本队列：按目录顺序串行下载，重复调用跳过已下载章节', () async {
    final cache = _FakeImageCache(tempDir);
    final fetcher = _FakeFetcher(_okFetcher);
    final loader = _FakeLoader(<int, ChapterText>{
      0: _comicChapter('第 1 话', <String>['https://img.test/0a.png']),
      1: _comicChapter('第 2 话', <String>[
        'https://img.test/1a.png',
        'https://img.test/1b.png',
      ]),
      2: _comicChapter('第 3 话', <String>[]),
    });
    final manager = managerOf(
      loader: loader,
      fetcher: fetcher,
      cache: cache,
      toc: _toc(3),
    );
    final book = _book();

    await manager.downloadBook(book);

    expect(loader.calls, <int>[0, 1, 2]);
    expect(loader.maxActive, 1);
    expect(fetcher.urls.length, 3);
    for (var i = 0; i < 3; i++) {
      expect(manager.stateOf(book.id, i)?.status, BookDownloadStatus.done);
      expect(manager.isChapterDownloaded(book.id, i), isTrue);
    }
    expect(await manager.downloadedChapterCount(book.id), 3);
    expect(readStore()[book.id], <int>[0, 1, 2]);

    final loaderCalls = List<int>.of(loader.calls);
    final fetchCount = fetcher.urls.length;
    await manager.downloadBook(book);
    expect(loader.calls, loaderCalls);
    expect(fetcher.urls.length, fetchCount);
    expect(cache.puts.length, 3);
  });

  test('进度：按图片数发出 ValueListenable 变化', () async {
    final cache = _FakeImageCache(tempDir);
    final fetcher = _FakeFetcher(_okFetcher);
    final loader = _FakeLoader(<int, ChapterText>{
      0: _comicChapter('第 1 话', <String>[
        'https://img.test/p1.png',
        'https://img.test/p2.png',
      ]),
    });
    final manager = managerOf(loader: loader, fetcher: fetcher, cache: cache);
    final events = <BookDownloadProgress>[];
    manager.progress.addListener(() {
      final value = manager.progress.value;
      if (value != null) events.add(value);
    });

    await manager.downloadChapter(_book(), 0);

    final downloading = events
        .where((event) => event.status == BookDownloadStatus.downloading)
        .toList();
    expect(
      downloading.any(
        (event) => event.completedImages == 0 && event.totalImages == 2,
      ),
      isTrue,
    );
    expect(
      downloading.any(
        (event) => event.completedImages == 1 && event.totalImages == 2,
      ),
      isTrue,
    );
    final last = events.last;
    expect(last.status, BookDownloadStatus.done);
    expect(last.completedImages, 2);
    expect(last.totalImages, 2);
    expect(last.fraction, 1);
  });

  test('取消：停止当前章节与后续队列，取消后仍可重新下载', () async {
    final fetchStarted = Completer<void>();
    final release = Completer<List<int>?>();
    var blocked = false;
    final cache = _FakeImageCache(tempDir);
    final fetcher = _FakeFetcher((Uri url, String? referer) async {
      if (url.path.endsWith('blocked.png') && !blocked) {
        blocked = true;
        fetchStarted.complete();
        return release.future;
      }
      return <int>[7, 8];
    });
    final loader = _FakeLoader(<int, ChapterText>{
      0: _comicChapter('第 1 话', <String>['https://img.test/blocked.png']),
      1: _comicChapter('第 2 话', <String>['https://img.test/ok1.png']),
      2: _comicChapter('第 3 话', <String>['https://img.test/ok2.png']),
      3: _comicChapter('第 4 话', <String>['https://img.test/ok3.png']),
    });
    final manager = managerOf(
      loader: loader,
      fetcher: fetcher,
      cache: cache,
      toc: _toc(4),
    );
    final book = _book();

    final future = manager.downloadBook(book);
    await fetchStarted.future;
    manager.cancel();
    release.complete(<int>[1, 2, 3]);
    await future;

    expect(loader.calls, <int>[0]);
    expect(fetcher.urls.length, 1);
    expect(cache.puts, isEmpty);
    expect(manager.isChapterDownloaded(book.id, 0), isFalse);
    expect(await manager.downloadedChapterCount(book.id), 0);
    for (var i = 0; i < 4; i++) {
      expect(
        manager.stateOf(book.id, i)?.status,
        isNot(BookDownloadStatus.done),
      );
    }
    expect(manager.stateOf(book.id, 0)?.status, BookDownloadStatus.none);
    expect(manager.stateOf(book.id, 1)?.status, BookDownloadStatus.none);

    await manager.downloadChapter(book, 1);
    expect(manager.isChapterDownloaded(book.id, 1), isTrue);
    expect(loader.calls, <int>[0, 1]);
    expect(await manager.downloadedChapterCount(book.id), 1);
  });

  test('失败重试：单图重试一次后记失败，不阻塞后续图片与章节', () async {
    final seen = <String, int>{};
    final cache = _FakeImageCache(tempDir);
    final fetcher = _FakeFetcher((Uri url, String? referer) async {
      final key = url.toString();
      final count = (seen[key] ?? 0) + 1;
      seen[key] = count;
      if (url.path.endsWith('flaky.png')) {
        return count >= 2 ? <int>[1, 2] : null;
      }
      if (url.path.endsWith('broken.png')) {
        throw StateError('图片下载失败');
      }
      return <int>[3, 4];
    });
    final loader = _FakeLoader(<int, ChapterText>{
      0: _comicChapter('第 1 话', <String>[
        'https://img.test/flaky.png',
        'https://img.test/broken.png',
        'https://img.test/good.png',
      ]),
      1: _comicChapter('第 2 话', <String>['https://img.test/next.png']),
    });
    final manager = managerOf(
      loader: loader,
      fetcher: fetcher,
      cache: cache,
      toc: _toc(2),
    );
    final book = _book();

    await manager.downloadBook(book);

    expect(loader.calls, <int>[0, 1]);
    expect(fetcher.attempts['https://img.test/flaky.png'], 2);
    expect(fetcher.attempts['https://img.test/broken.png'], 2);
    expect(fetcher.attempts['https://img.test/good.png'], 1);
    expect(fetcher.attempts['https://img.test/next.png'], 1);
    expect(cache.puts.map((uri) => uri.toString()).toList(), <String>[
      'https://img.test/flaky.png',
      'https://img.test/good.png',
      'https://img.test/next.png',
    ]);

    final failed = manager.stateOf(book.id, 0);
    expect(failed, isNotNull);
    expect(failed!.status, BookDownloadStatus.failed);
    expect(failed.completedImages, 2);
    expect(failed.totalImages, 3);
    expect(failed.error, isNotNull);
    expect(manager.isChapterDownloaded(book.id, 0), isFalse);

    final next = manager.stateOf(book.id, 1);
    expect(next?.status, BookDownloadStatus.done);
    expect(manager.isChapterDownloaded(book.id, 1), isTrue);
    expect(await manager.downloadedChapterCount(book.id), 1);
    expect(readStore()[book.id], <int>[1]);
  });

  test('章节加载失败：标记 failed 并继续后续章节', () async {
    final cache = _FakeImageCache(tempDir);
    final fetcher = _FakeFetcher(_okFetcher);
    final loader = _FakeLoader(<int, ChapterText>{
      1: _comicChapter('第 2 话', <String>['https://img.test/ok.png']),
    });
    final manager = managerOf(
      loader: loader,
      fetcher: fetcher,
      cache: cache,
      toc: _toc(2),
    );
    final book = _book();

    await manager.downloadBook(book);

    expect(loader.calls, <int>[0, 1]);
    final failed = manager.stateOf(book.id, 0);
    expect(failed?.status, BookDownloadStatus.failed);
    expect(failed?.error, isNotNull);
    expect(manager.isChapterDownloaded(book.id, 0), isFalse);
    expect(manager.stateOf(book.id, 1)?.status, BookDownloadStatus.done);
    expect(await manager.downloadedChapterCount(book.id), 1);
  });

  test('removeBook：清除状态与持久化记录，重载后仍为空', () async {
    final cache = _FakeImageCache(tempDir);
    final fetcher = _FakeFetcher(_okFetcher);
    final loader = _FakeLoader(<int, ChapterText>{
      0: _comicChapter('第 1 话', <String>['https://img.test/a.png']),
      1: _comicChapter('第 2 话', <String>['https://img.test/b.png']),
    });
    final manager = managerOf(
      loader: loader,
      fetcher: fetcher,
      cache: cache,
      toc: _toc(2),
    );
    final book = _book();
    await manager.downloadBook(book);
    expect(await manager.downloadedChapterCount(book.id), 2);

    await manager.removeBook(book.id);

    expect(await manager.downloadedChapterCount(book.id), 0);
    expect(manager.isChapterDownloaded(book.id, 0), isFalse);
    expect(manager.isChapterDownloaded(book.id, 1), isFalse);
    expect(manager.stateOf(book.id, 0), isNull);
    expect(readStore().containsKey(book.id), isFalse);

    final reloaded = BookDownloadManager(
      loader: _FakeLoader(const <int, ChapterText>{}).call,
      imageFetcher: _FakeFetcher(_okFetcher).call,
      imageCache: _FakeImageCache(tempDir),
      rootDir: tempDir,
    );
    addTearDown(reloaded.dispose);
    expect(reloaded.isChapterDownloaded(book.id, 0), isFalse);
    expect(await reloaded.downloadedChapterCount(book.id), 0);
  });

  test('持久化重载：已下载章节索引与状态保持，重复下载跳过', () async {
    final cache = _FakeImageCache(tempDir);
    final fetcher = _FakeFetcher(_okFetcher);
    final loader = _FakeLoader(<int, ChapterText>{
      0: _comicChapter('第 1 话', <String>['https://img.test/a.png']),
      1: _comicChapter('第 2 话', <String>['https://img.test/b.png']),
      2: _comicChapter('第 3 话', <String>['https://img.test/c.png']),
    });
    final manager = managerOf(loader: loader, fetcher: fetcher, cache: cache);
    final book = _book();

    await manager.downloadChapter(book, 0);
    await manager.downloadChapter(book, 2);
    expect(readStore()[book.id], <int>[0, 2]);

    final loader2 = _FakeLoader(<int, ChapterText>{
      0: _comicChapter('第 1 话', <String>['https://img.test/a.png']),
      1: _comicChapter('第 2 话', <String>['https://img.test/b.png']),
      2: _comicChapter('第 3 话', <String>['https://img.test/c.png']),
    });
    final fetcher2 = _FakeFetcher(_okFetcher);
    final reloaded = BookDownloadManager(
      loader: loader2.call,
      imageFetcher: fetcher2.call,
      imageCache: _FakeImageCache(tempDir),
      tocLoader: (book) async => _toc(3),
      rootDir: tempDir,
    );
    addTearDown(reloaded.dispose);

    expect(reloaded.isChapterDownloaded(book.id, 0), isTrue);
    expect(reloaded.isChapterDownloaded(book.id, 1), isFalse);
    expect(reloaded.isChapterDownloaded(book.id, 2), isTrue);
    expect(await reloaded.downloadedChapterCount(book.id), 2);
    expect(reloaded.stateOf(book.id, 0)?.status, BookDownloadStatus.done);
    expect(reloaded.stateOf(book.id, 1), isNull);
    expect(reloaded.stateOf(book.id, 2)?.status, BookDownloadStatus.done);

    await reloaded.downloadChapter(book, 0);
    expect(loader2.calls, isEmpty);
    expect(fetcher2.urls, isEmpty);
    expect(reloaded.stateOf(book.id, 0)?.status, BookDownloadStatus.done);

    await reloaded.downloadChapter(book, 1);
    expect(loader2.calls, <int>[1]);
    expect(reloaded.isChapterDownloaded(book.id, 1), isTrue);
    expect(await reloaded.downloadedChapterCount(book.id), 3);
  });
}
