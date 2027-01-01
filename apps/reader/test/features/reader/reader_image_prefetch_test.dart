/// M3 图片预取后端：正文预取（prefetchAfter）成功后低优先级预取章节图片到
/// 可淘汰层（ImageTier.evictable）的验证。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';
import 'package:legado_cross/features/reader/data/reader_image_headers.dart';
import 'package:legado_cross/features/reader/data/reader_image_offline_store.dart';
import 'package:legado_cross/features/reader/data/reader_image_service.dart';
import 'package:legado_cross/features/reader/data/reader_image_uri.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

import '../../core/parser/parser_test_support.dart';

final Uint8List _png = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00,
]);

const BookSource _imageSource = BookSource(
  bookSourceUrl: 'https://pictures.test',
  bookSourceName: '图库源',
  bookSourceType: bookSourceTypeImage,
  header:
      '{"Referer":"https://pictures.test/source","User-Agent":"PrefetchUA","Cookie":"sid=1"}',
);

final DateTime _fixedNow = DateTime.fromMillisecondsSinceEpoch(1700000000000);

final BookshelfBook _book = BookshelfBook(
  id: BookshelfBook.networkId(
    'https://pictures.test',
    'https://pictures.test/book/1',
  ),
  title: '图文书',
  author: '作者',
  origin: BookOrigin.network,
  sourceUrl: 'https://pictures.test',
  bookUrl: 'https://pictures.test/book/1',
  addedAt: _fixedNow,
);

final ContentBookRef _ref = ContentBookRef.fromShelfBook(_book);

/// 每章 3 张可缓存图片（两张绝对地址 + 一张相对地址）、一张重复地址与一张
/// data: 内联图（应被 [cacheableImageUri] 过滤）。
List<ContentBlock> _blocksFor(int index) => <ContentBlock>[
  ContentBlock(
    type: ContentBlock.typeImage,
    src: 'https://img.test/$index-1.png',
    referer: 'https://pictures.test/page',
  ),
  ContentBlock(
    type: ContentBlock.typeImage,
    src: 'https://img.test/$index-2.png',
    referer: 'https://pictures.test/page',
  ),
  ContentBlock(
    type: ContentBlock.typeImage,
    src: '../img/ch$index-rel.png',
    referer: 'https://pictures.test/page',
  ),
  ContentBlock(
    type: ContentBlock.typeImage,
    src: 'https://img.test/$index-1.png',
    referer: 'https://pictures.test/page',
  ),
  const ContentBlock(
    type: ContentBlock.typeImage,
    src: 'data:image/png;base64,AA==',
    referer: 'https://pictures.test/page',
  ),
];

/// 记录取图地址与请求头的 fetcher 替身；可挂起（[gate]）或返回 404（[fail]）。
class _RecordingFetcher {
  final List<Uri> uris = <Uri>[];
  final List<ImageRequestHeaders> headers = <ImageRequestHeaders>[];
  Completer<void>? gate;
  bool fail = false;

  Future<ImageFetchResponse> call(Uri uri, ImageRequestHeaders requestHeaders) async {
    uris.add(uri);
    headers.add(requestHeaders);
    final pending = gate;
    if (pending != null) await pending.future;
    if (fail) return ImageFetchResponse.http(404, 'Not Found');
    return ImageFetchResponse.ok(_png);
  }

  ImageRequestHeaders? headersFor(String uri) {
    for (var i = 0; i < uris.length; i++) {
      if (uris[i].toString() == uri) return headers[i];
    }
    return null;
  }
}

Future<void> _waitUntil(bool Function() condition) async {
  for (var i = 0; i < 1000 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  late Directory tempDir;
  late ReaderImageCache cache;
  late ReaderImageOfflineStore offline;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('legado_image_prefetch_');
    cache = ReaderImageCache(
      rootDir: Directory('${tempDir.path}${Platform.pathSeparator}evictable'),
      maxBytes: 4 * 1024 * 1024,
    );
    offline = ReaderImageOfflineStore(
      rootDir: Directory('${tempDir.path}${Platform.pathSeparator}pinned'),
      maxBytes: 4 * 1024 * 1024,
    );
  });

  tearDown(() async {
    // 后台图片预取可能还有收尾写盘：清理临时目录时容忍短暂占用并重试。
    for (var i = 0; i < 50 && tempDir.existsSync(); i++) {
      try {
        tempDir.deleteSync(recursive: true);
        break;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
  });

  ReaderImageService serviceWith(_RecordingFetcher fetcher) =>
      ReaderImageService(
        evictableCache: cache,
        offlineStore: offline,
        fetcher: fetcher.call,
        sleep: (Duration duration) async {},
      );

  ({AppServices services, _FakeParser parser}) buildServices({
    required Future<ContentResult> Function(String chapterUrl) onContent,
  }) {
    final parser = _FakeParser(
      ruleEngine: FakeRuleEngine(keyedRules(const <String, Object>{})),
      httpClient: FakeSourceHttpClient(const <String, Object>{}),
      tocResult: TocResult(
        chapters: <Chapter>[
          for (var index = 0; index < 4; index++)
            Chapter(
              index: index,
              title: '第 ${index + 1} 章',
              url: 'https://pictures.test/c/$index',
            ),
        ],
      ),
      onContent: onContent,
    );
    final seed = createDefaultAppServices(
      initialSources: <BookSource>[_imageSource],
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

  Future<ContentResult> imageContent(String url) async {
    final index = int.parse(url.split('/').last);
    return ContentResult(
      title: '第 ${index + 1} 章',
      content: '',
      blocks: _blocksFor(index),
    );
  }

  group('ReaderContentRepository 图片预取', () {
    test('正文预取成功后预取本章图片到可淘汰层；离线固定层已命中则跳过', () async {
      final fetcher = _RecordingFetcher();
      final service = serviceWith(fetcher);
      final bookHash = bookHashOf(_ref.id);
      // 模拟整本下载已固定保存第二张图：预取应跳过它（阅读页会命中固定层）。
      expect(
        await offline.pin(
          bookHash,
          Uri.parse('https://img.test/1-2.png'),
          _png,
        ),
        isTrue,
      );
      final built = buildServices(onContent: imageContent);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
        imageService: service,
      );

      // count=1、imageCount=2：有效图片章数 = min(2, 1) = 1（仅第 1 章）。
      await repo.prefetchAfter(_ref, 0, count: 1, imageCount: 2);
      await _waitUntil(() => fetcher.uris.length >= 2);
      // 等待第 3 张（相对地址）也处理完，确认没有多余请求。
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(built.parser.contentCalls, 1);
      expect(await repo.cachedChapterIndexes(_ref.id), <int>{1});
      expect(
        fetcher.uris.map((uri) => uri.toString()).toSet(),
        <String>{
          'https://img.test/1-1.png',
          'https://pictures.test/img/ch1-rel.png',
        },
        reason: '相对地址按章节 URL 解析；离线固定层已命中的 1-2 与 data: 图不取',
      );
      // 写入可淘汰层，不写离线固定层。
      expect(
        await cache.lookup(Uri.parse('https://img.test/1-1.png')),
        isNotNull,
      );
      expect(
        await offline.lookup(bookHash, Uri.parse('https://img.test/1-1.png')),
        isNull,
      );
      final headers = fetcher.headersFor('https://img.test/1-1.png');
      expect(headers, isNotNull);
      expect(
        headers!['Referer'],
        'https://pictures.test/page',
        reason: '图片块 referer 优先于书源 header',
      );
      expect(headers['User-Agent'], 'PrefetchUA');
      expect(
        headers['Cookie'],
        isNull,
        reason: '目标图床与书源/页面不同源，不附带 Cookie',
      );
    });

    test('imageCount=0（preloadImageCount=0）不预取图片', () async {
      final fetcher = _RecordingFetcher();
      final built = buildServices(onContent: imageContent);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
        imageService: serviceWith(fetcher),
      );

      await repo.prefetchAfter(_ref, 0, count: 2, imageCount: 0);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(built.parser.contentCalls, 2);
      expect(await repo.cachedChapterIndexes(_ref.id), <int>{1, 2});
      expect(fetcher.uris, isEmpty);
    });

    test('章节预取 2 章、图片预取 2 章：两章图片都预取，不越界到第 3 章', () async {
      final fetcher = _RecordingFetcher();
      final built = buildServices(onContent: imageContent);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
        imageService: serviceWith(fetcher),
      );

      await repo.prefetchAfter(_ref, 0, count: 2, imageCount: 2);
      await _waitUntil(() => fetcher.uris.length >= 6);
      // 等待后台图片任务把可淘汰层写盘完成，避免与测试清理竞态。
      for (var i = 0; i < 1000; i++) {
        if (await cache.lookup(Uri.parse('https://img.test/2-2.png')) !=
            null) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      final requested = fetcher.uris.map((uri) => uri.toString()).toSet();
      expect(requested, <String>{
        'https://img.test/1-1.png',
        'https://img.test/1-2.png',
        'https://pictures.test/img/ch1-rel.png',
        'https://img.test/2-1.png',
        'https://img.test/2-2.png',
        'https://pictures.test/img/ch2-rel.png',
      });
      expect(
        requested.any((uri) => uri.contains('/3-') || uri.contains('ch3-')),
        isFalse,
        reason: '不预取本次章节范围之外的图片',
      );
    });

    test('imageCount 小于 count 时按 imageCount 封顶（只预取前 imageCount 章）', () async {
      final fetcher = _RecordingFetcher();
      final built = buildServices(onContent: imageContent);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
        imageService: serviceWith(fetcher),
      );

      await repo.prefetchAfter(_ref, 0, count: 3, imageCount: 1);
      await _waitUntil(() => fetcher.uris.length >= 3);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(built.parser.contentCalls, 3);
      expect(await repo.cachedChapterIndexes(_ref.id), <int>{1, 2, 3});
      expect(
        fetcher.uris.map((uri) => uri.toString()).toSet(),
        <String>{
          'https://img.test/1-1.png',
          'https://img.test/1-2.png',
          'https://pictures.test/img/ch1-rel.png',
        },
        reason: '有效图片预取章数 = min(imageCount=1, count=3) = 1',
      );
    });

    test('整本下载运行中（正文抓取期间接管）跳过图片预取并让出剩余章节', () async {
      var downloading = false;
      final fetcher = _RecordingFetcher();
      final built = buildServices(
        onContent: (url) async {
          // 正文抓取期间整本下载启动。
          downloading = true;
          return imageContent(url);
        },
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
        imageService: serviceWith(fetcher),
      );
      repo.isDownloadingBook = (bookId) => downloading;

      await repo.prefetchAfter(_ref, 0, count: 2, imageCount: 2);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(built.parser.contentCalls, 1);
      expect(await repo.cachedChapterIndexes(_ref.id), <int>{1});
      expect(fetcher.uris, isEmpty, reason: '整本下载运行中不预取图片');
    });

    test('图片取图失败不影响正文预取，也不写坏图缓存', () async {
      final fetcher = _RecordingFetcher()..fail = true;
      final built = buildServices(onContent: imageContent);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
        imageService: serviceWith(fetcher),
      );

      await repo.prefetchAfter(_ref, 0, count: 1, imageCount: 1);
      await _waitUntil(() => fetcher.uris.length >= 3);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(await repo.cachedChapterIndexes(_ref.id), <int>{1});
      expect(fetcher.uris, hasLength(3), reason: '404 不重试，三张图各试一次');
      expect(
        await cache.lookup(Uri.parse('https://img.test/1-1.png')),
        isNull,
      );
      final chapter = await repo.loadChapterFor(_ref, 1);
      expect(chapter.blocks, isNotEmpty);
    });

    test('清理缓存后在途图片预取立即放弃剩余图片，不写回章节缓存', () async {
      final gate = Completer<void>();
      final fetcher = _RecordingFetcher()..gate = gate;
      final built = buildServices(onContent: imageContent);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
        imageService: serviceWith(fetcher),
      );

      final prefetch = repo.prefetchAfter(_ref, 0, count: 1, imageCount: 1);
      // 并发 2：两张图都挂在 gate 上时清理缓存。
      await _waitUntil(() => fetcher.uris.length >= 2);
      expect(fetcher.uris, hasLength(2));
      await repo.clearBookCache(_ref.id);
      gate.complete();
      await prefetch;
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(
        fetcher.uris,
        hasLength(2),
        reason: '清理后（队列版本递增）不再发起剩余图片预取',
      );
      expect(await repo.cachedChapterIndexes(_ref.id), isEmpty);
    });

    test('未注入 imageService 时不预取图片（兼容现有嵌入场景）', () async {
      final built = buildServices(onContent: imageContent);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      await repo.prefetchAfter(_ref, 0, count: 2, imageCount: 2);

      expect(built.parser.contentCalls, 2);
      expect(await repo.cachedChapterIndexes(_ref.id), <int>{1, 2});
    });
  });

  group('ReaderController 图片预取接入', () {
    test('读取 preloadImageCount 传入仓库；preloadChapterCount=0 不触发', () async {
      final storage = InMemoryReaderStorage();
      final repository = _RecordingContentRepository(storage);
      final controller = _RecordingController(
        storage: storage,
        repository: repository,
      );
      addTearDown(controller.dispose);
      await controller.load();

      await controller.prefetchAfter(_book, 0);
      expect(
        repository.calls.last,
        (count: 1, imageCount: 2),
        reason: '默认 preloadChapterCount=1、preloadImageCount=2（仓库按 min 封顶为 1 章）',
      );

      await controller.updateSettings(
        controller.settings.copyWith(
          preloadChapterCount: 3,
          preloadImageCount: 4,
        ),
      );
      await controller.prefetchAfter(_book, 0);
      expect(repository.calls.last, (count: 3, imageCount: 4));

      await controller.updateSettings(
        controller.settings.copyWith(preloadImageCount: 0),
      );
      await controller.prefetchAfter(_book, 0);
      expect(repository.calls.last, (count: 3, imageCount: 0));

      final before = repository.calls.length;
      await controller.updateSettings(
        controller.settings.copyWith(preloadChapterCount: 0),
      );
      await controller.prefetchAfter(_book, 0);
      expect(repository.calls.length, before, reason: '章节预取关闭时不触发');
    });
  });
}

class _RecordingContentRepository extends ReaderContentRepository {
  _RecordingContentRepository(ReaderStorage storage) : super(storage: storage);

  final List<({int count, int imageCount})> calls =
      <({int count, int imageCount})>[];

  @override
  Future<void> prefetchAfter(
    ContentBookRef ref,
    int currentIndex, {
    required int count,
    int imageCount = 0,
  }) async {
    calls.add((count: count, imageCount: imageCount));
  }
}

class _RecordingController extends ReaderController {
  _RecordingController({
    required super.storage,
    required this.repository,
  });

  final _RecordingContentRepository repository;

  @override
  ReaderContentRepository get content => repository;
}

class _FakeParser extends SourceParser {
  _FakeParser({
    required super.ruleEngine,
    required super.httpClient,
    required this.tocResult,
    required this.onContent,
  });

  final TocResult tocResult;
  final Future<ContentResult> Function(String chapterUrl) onContent;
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
    return onContent(chapterUrl);
  }
}
