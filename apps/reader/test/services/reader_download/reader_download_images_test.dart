import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/content_blocks.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';
import 'package:legado_cross/features/reader/data/reader_image_headers.dart';
import 'package:legado_cross/features/reader/data/reader_image_offline_store.dart';
import 'package:legado_cross/features/reader/data/reader_image_service.dart';
import 'package:legado_cross/features/reader/data/reader_image_uri.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/reader_download/reader_download_bridge.dart';
import 'package:legado_cross/services/reader_download/reader_download_manager.dart';
import 'package:legado_cross/services/reader_download/reader_download_models.dart';
import 'package:legado_cross/services/reader_download/reader_download_store.dart';

// M2：整本下载吸收图片下载（离线固定层 / 状态 v2 / 并发 / 补图判定）。
// 使用真实 ReaderImageService + 临时目录离线层，仅替换网络 fetcher 与内容仓库。

final DateTime now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
final List<int> pngBytes = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  1,
  2,
  3,
  4,
];
const String pageUrl = 'https://book.test/ch/0';
const String imageUrl = 'https://img.test/a.png';

final BookshelfBook book = BookshelfBook(
  id: 'net::https://book.test::https://book.test/book/1',
  title: '图文书',
  author: '作者',
  origin: BookOrigin.network,
  sourceUrl: 'https://book.test',
  bookUrl: 'https://book.test/book/1',
);

ContentBlock imageBlock(String src, {String referer = 'https://book.test/ch/0'}) {
  return ContentBlock(
    type: ContentBlock.typeImage,
    src: src,
    referer: referer,
  );
}

Future<void> pumpUntil(bool Function() condition, {int maxTries = 2000}) async {
  for (var i = 0; i < maxTries; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('条件未在预期内满足');
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('reader_download_images_');
  });

  tearDown(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {
      // 临时目录清理失败不影响测试结论。
    }
  });

  ReaderImageOfflineStore makeOfflineStore() {
    return ReaderImageOfflineStore(
      rootDir: Directory('${tempDir.path}/pinned'),
    );
  }

  ReaderImageService makeService({
    required Future<ImageFetchResponse> Function(Uri uri) fetch,
    ReaderImageOfflineStore? offlineStore,
    void Function(Uri uri, ImageRequestHeaders headers)? onHeaders,
  }) {
    return ReaderImageService(
      evictableCache: ReaderImageCache(
        rootDir: Directory('${tempDir.path}/evictable'),
      ),
      offlineStore: offlineStore ?? makeOfflineStore(),
      fetcher: (uri, headers) {
        onHeaders?.call(uri, headers);
        return fetch(uri);
      },
      sleep: (_) async {},
      clock: () => now,
    );
  }

  ReaderDownloadManager makeManager({
    required _ImageFakeContent content,
    required ReaderDownloadStore store,
    ReaderImageService? imageService,
    ReaderSettings settings = const ReaderSettings(),
  }) {
    return ReaderDownloadManager(
      content: content,
      store: store,
      bridge: ReaderDownloadBridge(platform: TargetPlatform.linux),
      clock: () => now,
      imageService: imageService,
      settings: settings,
    );
  }

  test('图片下载计数与并发：并发数受设置限制，全部成功后 completed', () async {
    final content = _ImageFakeContent(
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[
          for (var i = 0; i < 5; i++)
            imageBlock('https://img.test/$i.png'),
        ],
      },
    );
    final pending = <Completer<ImageFetchResponse>>[];
    var active = 0;
    var maxActive = 0;
    final service = makeService(
      fetch: (uri) {
        active += 1;
        if (active > maxActive) maxActive = active;
        final gate = Completer<ImageFetchResponse>();
        pending.add(gate);
        return gate.future.then((value) {
          active -= 1;
          return value;
        });
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
      settings: const ReaderSettings(downloadImageConcurrency: 2),
    );
    addTearDown(manager.dispose);

    final running = manager.start(book);
    await pumpUntil(() => pending.length == 2);
    expect(maxActive, 2);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(pending.length, 2, reason: '并发上限 2：不得提前发起第 3 张图片');

    pending[0].complete(ImageFetchResponse.ok(pngBytes));
    pending[1].complete(ImageFetchResponse.ok(pngBytes));
    await pumpUntil(() => pending.length == 4);
    expect(maxActive, 2);

    pending[2].complete(ImageFetchResponse.ok(pngBytes));
    pending[3].complete(ImageFetchResponse.ok(pngBytes));
    await pumpUntil(() => pending.length == 5);
    pending[4].complete(ImageFetchResponse.ok(pngBytes));
    await running;

    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completed);
    expect(progress.errorCount, 0);
    expect(progress.imagesTotal, 5);
    expect(progress.imagesDone, 5);
    expect(progress.imagesFailed, 0);
    expect(progress.done, 4);
    expect(maxActive, 2);
    expect(pending.length, 5);
  });

  test('includeImages=false：只下正文，不触碰图片', () async {
    var fetches = 0;
    final content = _ImageFakeContent(
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(imageUrl)],
      },
    );
    final service = makeService(
      fetch: (uri) async {
        fetches += 1;
        return ImageFetchResponse.ok(pngBytes);
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
      settings: const ReaderSettings(downloadIncludeImages: false),
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    expect(fetches, 0);
    expect(content.networkLoads, <int>[0, 1, 2, 3]);
    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completed);
    expect(progress.imagesTotal, 0);
    expect(progress.imagesDone, 0);
    expect(progress.imagesFailed, 0);
  });

  test('已缓存正文但图片未齐：只补图片，不重抓正文；data: 图片跳过', () async {
    final fetched = <Uri>[];
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        1: <ContentBlock>[
          imageBlock('data:image/png;base64,AAAA'),
          imageBlock('/img/b.png'),
        ],
      },
    );
    final service = makeService(
      fetch: (uri) async {
        fetched.add(uri);
        return ImageFetchResponse.ok(pngBytes);
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    expect(content.networkLoads, isEmpty, reason: '已缓存正文的章节不重抓正文');
    expect(content.cacheReads, <int>[0, 1, 2, 3], reason: '缓存读取图文块');
    // 相对地址按章节页 URL 解析为绝对地址；data: 图片被跳过。
    expect(fetched, <Uri>[Uri.parse('https://book.test/img/b.png')]);
    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completed);
    expect(progress.done, 4);
    expect(progress.imagesTotal, 1);
    expect(progress.imagesDone, 1);
    expect(progress.imagesFailed, 0);
    expect(progress.errorCount, 0);
  });

  test('图片已离线固定：直接跳过，不发起 ensure/网络请求', () async {
    var fetches = 0;
    final uri = Uri.parse(imageUrl);
    final offline = makeOfflineStore();
    await offline.pin(bookHashOf(book.id), uri, pngBytes);
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(imageUrl)],
      },
    );
    final service = makeService(
      offlineStore: offline,
      fetch: (uri) async {
        fetches += 1;
        return ImageFetchResponse.ok(pngBytes);
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    expect(fetches, 0);
    expect(content.networkLoads, isEmpty);
    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completed);
    expect(progress.imagesTotal, 1);
    expect(progress.imagesDone, 1);
    expect(progress.imagesFailed, 0);
  });

  test('图片下载失败：不中断整本，completedWithErrors / imagesFailed / errorCount', () async {
    var fetches = 0;
    final content = _ImageFakeContent(
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(imageUrl)],
      },
    );
    final service = makeService(
      fetch: (uri) async {
        fetches += 1;
        return ImageFetchResponse.http(404, 'Not Found');
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    expect(fetches, 1, reason: '404 不重试');
    expect(content.networkLoads, <int>[0, 1, 2, 3], reason: '失败图片不影响后续章节');
    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completedWithErrors);
    expect(progress.done, 4);
    expect(progress.imagesTotal, 1);
    expect(progress.imagesDone, 0);
    expect(progress.imagesFailed, 1);
    expect(progress.errorCount, 1);
  });

  test('暂停在图片边界生效：当前图片完成后不再取下一张；继续后补齐', () async {
    var fetches = 0;
    final pending = <Completer<ImageFetchResponse>>[];
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[
          imageBlock('https://img.test/1.png'),
          imageBlock('https://img.test/2.png'),
        ],
      },
    );
    final service = makeService(
      fetch: (uri) async {
        fetches += 1;
        if (fetches == 1) {
          final gate = Completer<ImageFetchResponse>();
          pending.add(gate);
          return gate.future;
        }
        return ImageFetchResponse.ok(pngBytes);
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
      settings: const ReaderSettings(downloadImageConcurrency: 1),
    );
    addTearDown(manager.dispose);

    final running = manager.start(book);
    await pumpUntil(() => pending.length == 1);
    await manager.pause();
    pending.first.complete(ImageFetchResponse.ok(pngBytes));
    await running;

    var progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.paused);
    expect(fetches, 1, reason: '暂停后不再取下一张图片');
    expect(progress.imagesTotal, 2);
    expect(progress.imagesDone, 1);
    expect(progress.imagesFailed, 0);

    await manager.resume();

    progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completed);
    expect(fetches, 2, reason: '继续后只补未固定的那一张（已固定的先查离线层跳过）');
    expect(progress.imagesTotal, 2);
    expect(progress.imagesDone, 2);
    expect(progress.imagesFailed, 0);
  });

  test('取消在图片边界生效：状态 cancelled，后续图片不再下载', () async {
    var fetches = 0;
    final pending = <Completer<ImageFetchResponse>>[];
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[
          imageBlock('https://img.test/1.png'),
          imageBlock('https://img.test/2.png'),
        ],
      },
    );
    final service = makeService(
      fetch: (uri) async {
        fetches += 1;
        final gate = Completer<ImageFetchResponse>();
        pending.add(gate);
        return gate.future;
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
      settings: const ReaderSettings(downloadImageConcurrency: 1),
    );
    addTearDown(manager.dispose);

    final running = manager.start(book);
    await pumpUntil(() => pending.length == 1);
    await manager.cancel();
    pending.first.complete(ImageFetchResponse.ok(pngBytes));
    await running;

    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.cancelled);
    expect(fetches, 1);
    expect(progress.imagesTotal, 2);
    expect(progress.imagesDone, 1);
    expect(progress.imagesFailed, 0);
    expect(manager.isDownloading(book.id), isFalse);
  });

  test('图片请求头：书源 header（User-Agent）+ 图片块 Referer 生效', () async {
    final captured = <ImageRequestHeaders>[];
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(imageUrl)],
      },
    )..source = const BookSource(
      bookSourceUrl: 'https://book.test',
      header:
          '{"User-Agent":"UA/1","Referer":"https://ref.test/source","Cookie":"sid=1"}',
    );
    final service = makeService(
      fetch: (uri) async => ImageFetchResponse.ok(pngBytes),
      onHeaders: (uri, headers) => captured.add(headers),
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    expect(captured, hasLength(1));
    expect(captured.single['User-Agent'], 'UA/1');
    expect(captured.single['Referer'], 'https://book.test/ch/0');
    expect(
      captured.single['Cookie'],
      isNull,
      reason: '图片与书源/章节页不同源，不附带 Cookie',
    );
  });

  test('v1 状态恢复：completed 迁移为 paused，继续时仅补图并完成', () async {
    final storage = InMemoryReaderStorage();
    final store = ReaderDownloadStore(storage: storage);
    await storage.writeString(
      ReaderDownloadStore.legacyKeyFor(book.id),
      '{"schemaVersion":1,"bookId":"${book.id}","status":"completed",'
      '"total":4,"done":4,"currentIndex":-1,"errorCount":0,"updatedAt":1700000000000}',
    );
    var fetches = 0;
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        2: <ContentBlock>[imageBlock(imageUrl)],
      },
    );
    final service = makeService(
      fetch: (uri) async {
        fetches += 1;
        return ImageFetchResponse.ok(pngBytes);
      },
    );
    final manager = makeManager(
      content: content,
      store: store,
      imageService: service,
    );
    addTearDown(manager.dispose);

    await manager.restore(<BookshelfBook>[book]);
    var progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.paused);
    expect(progress.done, 4);
    expect(progress.imagesTotal, 0);
    expect(content.networkLoads, isEmpty, reason: '恢复不自动联网');

    await manager.resume();

    progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completed);
    expect(fetches, 1);
    expect(content.networkLoads, isEmpty, reason: '继续只补图，不重抓正文');
    expect(progress.imagesTotal, 1);
    expect(progress.imagesDone, 1);
    expect(
      (await store.load(book.id))!.status,
      ReaderDownloadStatus.completed,
    );
  });

  test('pin 超配额（warning）：不计坏图；imagesUnpinned + errorCount 累计、终态 completedWithErrors', () async {
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(imageUrl)],
      },
    );
    // 离线固定层配额仅 4 字节，pngBytes 超配额 → pin 返回 false。
    final offline = ReaderImageOfflineStore(
      rootDir: Directory('${tempDir.path}/pinned-full'),
      maxBytes: 4,
    );
    var fetches = 0;
    final service = makeService(
      offlineStore: offline,
      fetch: (uri) async {
        fetches += 1;
        return ImageFetchResponse.ok(pngBytes);
      },
    );
    final store = ReaderDownloadStore(storage: InMemoryReaderStorage());
    final manager = makeManager(
      content: content,
      store: store,
      imageService: service,
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    expect(fetches, 1, reason: '字节取回成功，仅离线固定失败');
    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completedWithErrors);
    expect(progress.done, 4);
    expect(progress.imagesTotal, 1);
    expect(progress.imagesDone, 0);
    expect(progress.imagesFailed, 0, reason: '未固定不是坏图');
    expect(progress.imagesUnpinned, 1);
    expect(progress.errorCount, 1, reason: '未固定仍计一次失败');
    expect(
      await offline.lookup(bookHashOf(book.id), Uri.parse(imageUrl)),
      isNull,
    );

    // 持久化往返保留 imagesUnpinned，不与 imagesFailed 混淆。
    final stored = (await store.load(book.id))!;
    expect(stored.imagesUnpinned, 1);
    expect(stored.imagesFailed, 0);
  });

  test('图片失败后重新 start：补齐后转 completed，errorCount 与图片计数清零重算', () async {
    var failing = true;
    var fetches = 0;
    final offline = makeOfflineStore();
    final content = _ImageFakeContent(
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(imageUrl)],
      },
    );
    final service = makeService(
      offlineStore: offline,
      fetch: (uri) async {
        fetches += 1;
        return failing
            ? ImageFetchResponse.http(503, 'Service Unavailable')
            : ImageFetchResponse.ok(pngBytes);
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
    );
    addTearDown(manager.dispose);

    await manager.start(book);
    var progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completedWithErrors);
    expect(progress.done, 4);
    expect(progress.errorCount, 1);
    expect(progress.imagesTotal, 1);
    expect(progress.imagesFailed, 1);
    expect(progress.imagesUnpinned, 0);
    expect(fetches, 3, reason: '503 可重试，耗尽 3 次尝试');

    failing = false;
    await manager.start(book);

    progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completed);
    expect(progress.errorCount, 0, reason: '重新开始清零累计失败');
    expect(progress.imagesTotal, 1);
    expect(progress.imagesDone, 1);
    expect(progress.imagesFailed, 0);
    expect(progress.imagesUnpinned, 0);
    expect(fetches, 4, reason: '重新开始只补失败的那张（已缓存章节补图）');
    expect(
      await offline.lookup(bookHashOf(book.id), Uri.parse(imageUrl)),
      isNotNull,
    );
  });

  test('同章部分图片失败：不阻断其余图片，坏图与成功图分别计数', () async {
    const badUrl = 'https://img.test/bad.png';
    const goodUrl = 'https://img.test/good.png';
    final offline = makeOfflineStore();
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(badUrl), imageBlock(goodUrl)],
      },
    );
    final service = makeService(
      offlineStore: offline,
      fetch: (uri) async => uri.toString().contains('bad')
          ? ImageFetchResponse.http(404, 'Not Found')
          : ImageFetchResponse.ok(pngBytes),
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
      settings: const ReaderSettings(downloadImageConcurrency: 1),
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completedWithErrors);
    expect(progress.imagesTotal, 2);
    expect(progress.imagesDone, 1, reason: '坏图之后的 good.png 仍被下载并固定');
    expect(progress.imagesFailed, 1);
    expect(progress.imagesUnpinned, 0);
    expect(progress.errorCount, 1);
    expect(
      await offline.lookup(bookHashOf(book.id), Uri.parse(goodUrl)),
      isNotNull,
    );
    expect(
      await offline.lookup(bookHashOf(book.id), Uri.parse(badUrl)),
      isNull,
    );
  });

  test('已缓存章节读取异常：不静默跳过，计图片失败并终态 completedWithErrors', () async {
    final offline = makeOfflineStore();
    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      throwOnCachedRead: <int>{1},
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(imageUrl)],
      },
    );
    var fetches = 0;
    final service = makeService(
      offlineStore: offline,
      fetch: (uri) async {
        fetches += 1;
        return ImageFetchResponse.ok(pngBytes);
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    expect(content.networkLoads, isEmpty);
    expect(fetches, 1, reason: '异常章之后的章节图片仍继续补');
    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completedWithErrors);
    expect(progress.done, 4);
    expect(progress.imagesTotal, 1);
    expect(progress.imagesDone, 1);
    expect(progress.imagesFailed, 1, reason: '读取异常的章节计一次图片失败');
    expect(progress.imagesUnpinned, 0);
    expect(progress.errorCount, 1);
  });

  test('离线层空/损坏文件：回退 ensure(evictable) 取图并 pin 覆盖修复', () async {
    const badUrl = 'https://img.test/corrupt.png';
    const emptyUrl = 'https://img.test/empty.png';
    final offline = makeOfflineStore();
    final bookHash = bookHashOf(book.id);
    // 损坏：非空但 magic bytes 非法；空：先写入合法字节再清空成 0 字节。
    expect(
      await offline.pin(bookHash, Uri.parse(badUrl), <int>[9, 9, 9, 9]),
      isTrue,
    );
    expect(await offline.pin(bookHash, Uri.parse(emptyUrl), pngBytes), isTrue);
    final emptyFile = await offline.lookup(bookHash, Uri.parse(emptyUrl));
    await emptyFile!.writeAsBytes(const <int>[], flush: true);

    final content = _ImageFakeContent(
      cached: <int>{0, 1, 2, 3},
      chapterBlocks: <int, List<ContentBlock>>{
        0: <ContentBlock>[imageBlock(badUrl), imageBlock(emptyUrl)],
      },
    );
    var fetches = 0;
    final service = makeService(
      offlineStore: offline,
      fetch: (uri) async {
        fetches += 1;
        return ImageFetchResponse.ok(pngBytes);
      },
    );
    final manager = makeManager(
      content: content,
      store: ReaderDownloadStore(storage: InMemoryReaderStorage()),
      imageService: service,
      settings: const ReaderSettings(downloadImageConcurrency: 1),
    );
    addTearDown(manager.dispose);

    await manager.start(book);

    expect(fetches, 2, reason: '空/损坏文件不算命中，必须回退取图修复');
    final progress = manager.progressFor(book.id)!;
    expect(progress.status, ReaderDownloadStatus.completed);
    expect(progress.imagesTotal, 2);
    expect(progress.imagesDone, 2);
    expect(progress.imagesFailed, 0);
    expect(progress.imagesUnpinned, 0);
    expect(progress.errorCount, 0);
    for (final url in <String>[badUrl, emptyUrl]) {
      final file = await offline.lookup(bookHash, Uri.parse(url));
      expect(file, isNotNull);
      final bytes = await file!.readAsBytes();
      expect(bytes, equals(pngBytes), reason: '损坏/空文件被合法字节覆盖修复');
      expect(isSupportedImageBytes(bytes), isTrue);
    }
  });
}

/// 可控内容仓库替身：固定 4 章目录，章节图文块由测试指定；区分网络抓取与缓存读取。
class _ImageFakeContent extends ReaderContentRepository {
  _ImageFakeContent({
    this.chapterBlocks = const <int, List<ContentBlock>>{},
    Set<int> cached = const <int>{},
    Set<int>? throwOnCachedRead,
  }) : _cachedNow = <int>{...cached},
       throwOnCachedRead = throwOnCachedRead ?? <int>{},
       super(storage: InMemoryReaderStorage());

  final Map<int, List<ContentBlock>> chapterBlocks;
  final Set<int> _cachedNow;

  /// 读取缓存章节时抛出异常的章节序号（模拟缓存损坏 / 读取失败）。
  final Set<int> throwOnCachedRead;

  /// 书源（findSource 返回）；为 null 表示找不到书源。
  BookSource? source;

  final List<int> networkLoads = <int>[];
  final List<int> cacheReads = <int>[];

  @override
  Future<BookSource?> findSource(String sourceUrl) async {
    final value = source;
    if (value == null) return null;
    return value.bookSourceUrl == sourceUrl.trim() ? value : null;
  }

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async {
    return <ChapterInfo>[
      for (var index = 0; index < 4; index++)
        ChapterInfo(
          title: '第 ${index + 1} 章',
          url: 'https://book.test/ch/$index',
        ),
    ];
  }

  @override
  Future<Set<int>> cachedChapterIndexes(String bookId) async =>
      Set<int>.of(_cachedNow);

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    final blocks = chapterBlocks[index] ?? const <ContentBlock>[];
    if (_cachedNow.contains(index)) {
      cacheReads.add(index);
      if (throwOnCachedRead.contains(index)) {
        throw StateError('缓存章节读取失败');
      }
      return ChapterText(
        title: '第 ${index + 1} 章',
        content: '正文：第 ${index + 1} 章',
        blocks: blocks,
        fromCache: true,
      );
    }
    networkLoads.add(index);
    _cachedNow.add(index);
    return ChapterText(
      title: '第 ${index + 1} 章',
      content: '正文：第 ${index + 1} 章',
      blocks: blocks,
      fromCache: false,
    );
  }
}
