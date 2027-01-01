import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/models/static_source.dart';
import 'package:legado_cross/core/parser/html_formatter.dart';
import 'package:legado_cross/core/parser/offline_sample.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

import '../../core/parser/parser_test_support.dart';
import '../../support/modu_tuku_fixture.dart';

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
      // 老纯文本缓存没有 blocks 字段：仍可读，块列表为空。
      expect(chapter.blocks, isEmpty);
      expect(chapter.hasBlocks, isFalse);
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

    test('按章清理只删目标章正文，目录缓存与其它章节缓存保留', () async {
      await storage.writeString(
        ReaderContentRepository.chapterKey(networkBook.id, 1),
        jsonEncode(<String, dynamic>{
          'title': '第二章 落雨',
          'content': '第二章缓存正文。',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        ReaderContentRepository.cacheIndexKey(networkBook.id),
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0, 1],
        }),
      );
      final repo = ReaderContentRepository(storage: storage);
      // 先读一次让内存副本生效。
      expect((await repo.loadChapter(networkBook, 0)).fromCache, isTrue);
      expect(await repo.cachedChapterIndexes(networkBook.id), <int>{0, 1});

      await repo.clearChapterContent(networkBook.id, 0);

      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(networkBook.id, 0),
        ),
        isNull,
      );
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(networkBook.id, 1),
        ),
        isNotNull,
        reason: '其它章节正文缓存不受影响',
      );
      expect(await repo.cachedChapterIndexes(networkBook.id), <int>{1});
      expect(
        await storage.readString(ReaderContentRepository.tocKey(networkBook.id)),
        isNotNull,
        reason: '目录缓存不清',
      );
      expect(await repo.loadToc(networkBook), hasLength(2));
      expect(
        (await repo.loadChapter(networkBook, 1)).content,
        contains('第二章缓存正文'),
      );
      // 内存副本失效：目标章需重新联网，无服务时报缓存未命中错误。
      await expectLater(
        repo.loadChapter(networkBook, 0),
        throwsA(isA<ReaderLoadException>()),
      );
    });
  });

  group('章节正文缓存 schema 版本', () {
    // 升级前（v1）的缓存前缀：章节正文存的是原始 HTML。旧 key 不再被读取。
    const legacyChapterPrefix = 'reader.chapter.v1.';
    const legacyCacheIndexPrefix = 'reader.cacheindex.v1.';
    final legacyBook = _networkBookFor(
      _textSource,
      'https://text.test/book/legacy',
    );

    test('章节与索引缓存 key 带 schema 版本，目录缓存 key 不受影响', () {
      expect(ReaderContentRepository.chapterCacheSchemaVersion, 2);
      expect(
        ReaderContentRepository.chapterKey(legacyBook.id, 1),
        'reader.chapter.v2.${legacyBook.id}#1',
      );
      expect(
        ReaderContentRepository.cacheIndexKey(legacyBook.id),
        'reader.cacheindex.v2.${legacyBook.id}',
      );
      expect(
        ReaderContentRepository.tocKey(legacyBook.id),
        'reader.toc.v1.${legacyBook.id}',
        reason: '目录缓存结构未变，不随正文 schema 升级',
      );
    });

    test('旧 key 的原始 HTML 正文与旧索引不再被读取', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        '$legacyChapterPrefix${legacyBook.id}#0',
        jsonEncode(<String, dynamic>{
          'title': '第一章',
          'content': '<p>原始 HTML 正文</p>',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        '$legacyCacheIndexPrefix${legacyBook.id}',
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0],
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      // 旧索引不计入离线章节数（否则会误报「已缓存可离线阅读」）。
      expect(await repo.cachedChapterIndexes(legacyBook.id), isEmpty);
      expect(await repo.cachedChapterCount(legacyBook), 0);
      // 旧正文视为未命中：没有书源服务时走重新下载路径并报错。
      await expectLater(
        repo.loadChapter(legacyBook, 0),
        throwsA(isA<ReaderLoadException>()),
      );
      // 旧文件保留在存储中但不再读取，等清理缓存时一并删除。
      expect(
        await storage.readString('$legacyChapterPrefix${legacyBook.id}#0'),
        isNotNull,
      );
    });

    test('旧缓存失效后重新下载，并按新 schema 写入缓存', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        '$legacyChapterPrefix${legacyBook.id}#0',
        jsonEncode(<String, dynamic>{
          'title': '第一章',
          'content': '<p>原始 HTML 正文</p>',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        '$legacyCacheIndexPrefix${legacyBook.id}',
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0],
        }),
      );
      final built = _buildServices(
        source: _textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(
              index: 0,
              title: '第一章',
              url: 'https://text.test/c/legacy-1',
            ),
          ],
        ),
        onContent: (url) async =>
            const ContentResult(title: '第一章', content: '解析后的正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final chapter = await repo.loadChapter(legacyBook, 0);
      expect(built.parser.contentCalls, 1, reason: '旧缓存未命中，需要重新下载');
      expect(chapter.fromCache, isFalse);
      expect(chapter.content, '解析后的正文');

      final raw = await storage.readString(
        ReaderContentRepository.chapterKey(legacyBook.id, 0),
      );
      expect(raw, isNotNull, reason: '新缓存写入带 schema 版本的 key');
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(
        decoded['schemaVersion'],
        ReaderContentRepository.chapterCacheSchemaVersion,
      );
      expect(decoded['content'], '解析后的正文');
      expect(await repo.cachedChapterIndexes(legacyBook.id), <int>{0});

      // 新实例离线回读命中新 key。
      final offline = await ReaderContentRepository(storage: storage)
          .loadChapter(legacyBook, 0);
      expect(offline.fromCache, isTrue);
      expect(offline.content, '解析后的正文');
      // 旧 HTML 缓存没有被覆盖或当成命中数据。
      expect(
        await storage.readString('$legacyChapterPrefix${legacyBook.id}#0'),
        contains('原始 HTML 正文'),
      );
    });

    test('新 key 下 schemaVersion 不符的正文缓存视为未命中', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderContentRepository.chapterKey(legacyBook.id, 0),
        jsonEncode(<String, dynamic>{
          'schemaVersion': 1,
          'title': '第一章',
          'content': '<p>旧 HTML</p>',
          'cachedAt': 1700000000000,
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      await expectLater(
        repo.loadChapter(legacyBook, 0),
        throwsA(isA<ReaderLoadException>()),
      );
    });

    test('缺失 schemaVersion 的遗留缓存里的原始 HTML 正文在读取时兜底为分段纯文本', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderContentRepository.chapterKey(legacyBook.id, 0),
        jsonEncode(<String, dynamic>{
          'title': '第一章',
          'content': '<div>开场<p>段1</p><p>段2</p></div>',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        ReaderContentRepository.cacheIndexKey(legacyBook.id),
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0],
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      final chapter = await repo.loadChapter(legacyBook, 0);
      expect(chapter.fromCache, isTrue);
      expect(chapter.content, '开场\n段1\n段2');
      expect(chapter.content, isNot(contains('<div')));
      expect(chapter.content, isNot(contains('<p')));
      expect(chapter.paragraphs, <String>['开场', '段1', '段2']);
      expect(HtmlFormatter.looksLikeHtml(chapter.content), isFalse);

      // 幂等：新实例再次读取同一遗留缓存，结果完全一致。
      final again = await ReaderContentRepository(storage: storage)
          .loadChapter(legacyBook, 0);
      expect(again.content, chapter.content);
      // 兜底只发生在读取侧：缓存文件仍保留原始 payload，不被改写。
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(legacyBook.id, 0),
        ),
        contains('<div>开场'),
      );
    });

    test('schemaVersion 正确的 v2 缓存里若含原始 HTML 也在读取时兜底', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderContentRepository.chapterKey(legacyBook.id, 0),
        jsonEncode(<String, dynamic>{
          'schemaVersion': ReaderContentRepository.chapterCacheSchemaVersion,
          'title': '第一章',
          'content': '<div>开场<p>段1</p><p>段2</p></div>',
          'cachedAt': 1700000000000,
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      final chapter = await repo.loadChapter(legacyBook, 0);
      expect(chapter.fromCache, isTrue);
      expect(chapter.content, '开场\n段1\n段2');
      expect(chapter.content, isNot(contains('<div')));
      expect(chapter.content, isNot(contains('<p')));
      expect(chapter.paragraphs, <String>['开场', '段1', '段2']);
    });

    test('正常 v2 纯文本（含 a<b 比较式）不被兜底误转换', () async {
      final storage = InMemoryReaderStorage();
      const plain = '条件 a<b && c>d 时隐藏，1 < 2 && 3 > 2 照常显示。\n第二段保持不变。';
      expect(
        HtmlFormatter.looksLikeHtml(plain),
        isFalse,
        reason: '测试前提：纯文本比较式不应被判为 HTML',
      );
      await storage.writeString(
        ReaderContentRepository.chapterKey(legacyBook.id, 0),
        jsonEncode(<String, dynamic>{
          'schemaVersion': ReaderContentRepository.chapterCacheSchemaVersion,
          'title': '第一章',
          'content': plain,
          'cachedAt': 1700000000000,
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      final chapter = await repo.loadChapter(legacyBook, 0);
      expect(chapter.fromCache, isTrue);
      expect(chapter.content, plain);
      expect(chapter.paragraphs, <String>[
        '条件 a<b && c>d 时隐藏，1 < 2 && 3 > 2 照常显示。',
        '第二段保持不变。',
      ]);
    });

    test('清理缓存同时删除旧 schema 的正文与索引残留', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderContentRepository.chapterKey(legacyBook.id, 0),
        jsonEncode(<String, dynamic>{
          'schemaVersion': ReaderContentRepository.chapterCacheSchemaVersion,
          'title': '第一章',
          'content': '新正文',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        ReaderContentRepository.cacheIndexKey(legacyBook.id),
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0],
        }),
      );
      await storage.writeString(
        '$legacyChapterPrefix${legacyBook.id}#0',
        jsonEncode(<String, dynamic>{
          'title': '第一章',
          'content': '<p>旧 HTML</p>',
          'cachedAt': 1,
        }),
      );
      await storage.writeString(
        '$legacyChapterPrefix${legacyBook.id}#3',
        jsonEncode(<String, dynamic>{
          'title': '第四章',
          'content': '<p>旧 HTML 4</p>',
          'cachedAt': 1,
        }),
      );
      await storage.writeString(
        '$legacyCacheIndexPrefix${legacyBook.id}',
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0, 3],
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      await repo.clearBookCache(legacyBook.id);

      expect(storage.snapshot, isEmpty);
    });
  });

  group('旧缓存里的字面 Unicode 转义读取侧兜底', () {
    test('缓存 content 含字面 \\uXXXX 时读回解码，段落随之正常', () async {
      final storage = InMemoryReaderStorage();
      final rawCache = jsonEncode(<String, dynamic>{
        'schemaVersion': ReaderContentRepository.chapterCacheSchemaVersion,
        'title': '第一章 起风',
        'content':
            r'\u7b2c\u4e00\u6bb5\u3002\u003cbr /\u003e\u7b2c\u4e8c\u6bb5\u3002',
        'cachedAt': 1700000000000,
      });
      await storage.writeString(
        ReaderContentRepository.chapterKey(networkBook.id, 0),
        rawCache,
      );
      final repo = ReaderContentRepository(storage: storage);

      final chapter = await repo.loadChapter(networkBook, 0);

      expect(chapter.fromCache, isTrue);
      expect(chapter.content, '第一段。\n第二段。');
      expect(chapter.content, isNot(contains(r'\u')));
      expect(chapter.content, isNot(contains('<br')));
      expect(chapter.paragraphs, <String>['第一段。', '第二段。']);

      // 幂等：新实例再次读取同一缓存，结果一致；缓存文件本身不被改写。
      final again = await ReaderContentRepository(
        storage: storage,
      ).loadChapter(networkBook, 0);
      expect(again.content, chapter.content);
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(networkBook.id, 0),
        ),
        rawCache,
        reason: '兜底只发生在读取侧，缓存文件本身不被改写',
      );
    });

    test('缓存 blocks 文本块含字面 \\uXXXX 时读回解码，图片块原样保留', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderContentRepository.chapterKey(networkBook.id, 0),
        jsonEncode(<String, dynamic>{
          'schemaVersion': ReaderContentRepository.chapterCacheSchemaVersion,
          'title': '第一章 起风',
          'content': '',
          'blocks': <Map<String, dynamic>>[
            <String, dynamic>{
              'type': ContentBlock.typeText,
              'text': r'\u56fe\u4e0a\u6587\u5b57\u3002',
            },
            <String, dynamic>{
              'type': ContentBlock.typeImage,
              'src': 'https://src.test/1.jpg',
              'source': ContentBlockSources.domHtml,
              'referer': 'https://src.test/',
            },
            <String, dynamic>{
              'type': ContentBlock.typeText,
              'text': r'\u56fe\u4e0b\u6587\u5b57\u3002',
            },
          ],
          'cachedAt': 1700000000000,
        }),
      );
      final repo = ReaderContentRepository(storage: storage);

      final chapter = await repo.loadChapter(networkBook, 0);

      expect(chapter.fromCache, isTrue);
      expect(chapter.hasBlocks, isTrue);
      expect(chapter.blocks.map((block) => block.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
      ]);
      expect(chapter.blocks[0].text, '图上文字。');
      expect(chapter.blocks[1].src, 'https://src.test/1.jpg');
      expect(chapter.blocks[1].source, ContentBlockSources.domHtml);
      expect(chapter.blocks[1].referer, 'https://src.test/');
      expect(chapter.blocks[2].text, '图下文字。');
    });

    test('正常纯文本缓存（无字面转义）读取结果不变', () async {
      final storage = InMemoryReaderStorage();
      const plain = '没有转义的缓存正文。\n第二段。';
      await storage.writeString(
        ReaderContentRepository.chapterKey(networkBook.id, 0),
        jsonEncode(<String, dynamic>{
          'schemaVersion': ReaderContentRepository.chapterCacheSchemaVersion,
          'title': '第一章 起风',
          'content': plain,
          'cachedAt': 1700000000000,
        }),
      );
      final chapter = await ReaderContentRepository(
        storage: storage,
      ).loadChapter(networkBook, 0);
      expect(chapter.content, plain);
    });
  });

  test('目录分页不完整时可返回已解析章节，并在下次加载完整目录', () async {
    final source = BookSource.fromJson({
      'bookSourceUrl': networkBook.sourceUrl,
      'ruleBookInfo': {'name': 'h1@text', 'tocUrl': '.entry'},
      'ruleToc': {
        'chapterList': '.entry',
        'chapterName': 'a@text',
        'chapterUrl': 'a@href',
        'nextTocUrl': '.more@href',
      },
    });
    const next = 'https://src.test/catalog/2';
    final http = FakeSourceHttpClient({
      networkBook.bookUrl: '''
        <h1>示例</h1><div class="entry"><a href="/c/1">第一章</a></div>
        <a class="more" href="/catalog/2">下一页</a>
      ''',
      next: '<main>其他页面</main>',
    });
    final services = createDefaultAppServices(
      initialSources: [source],
      innerHttpClient: http,
    );
    addTearDown(services.close);
    final storage = InMemoryReaderStorage();
    final key = ReaderContentRepository.tocKey(networkBook.id);
    final repo = ReaderContentRepository(storage: storage, services: services);

    expect(await repo.loadToc(networkBook), hasLength(1));
    expect(await storage.readString(key), isNull);

    http.routes[next] = '<div class="entry"><a href="/c/2">第二章</a></div>';
    expect(await repo.loadToc(networkBook), hasLength(2));
    final saved = await storage.readString(key);
    expect(jsonDecode(saved!)['chapters'], hasLength(2));

    http.routes[next] = '<main>其他页面</main>';
    final reopened = ReaderContentRepository(storage: storage, services: services);
    final requestCount = http.requests.length;
    expect(await reopened.loadToc(networkBook), hasLength(2));
    expect(http.requests, hasLength(requestCount));
    expect(await storage.readString(key), saved);
  });

  group('图文块写侧链路（loadChapter → _fetchChapter）', () {
    test('纯图片章节：解析块写入原始缓存，memo 与新实例离线回读保留顺序和字段', () async {
      final book = _networkBookFor(_imageSource, 'https://pictures.test/book/1');
      final built = _buildServices(
        source: _imageSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第 1 话 纯图', url: 'https://pictures.test/c/1'),
          ],
        ),
        onContent: (url) async => const ContentResult(
          title: '第 1 话 纯图',
          content: '',
          blocks: _pureImageBlocks,
        ),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final first = await repo.loadChapter(book, 0);
      expect(built.parser.tocCalls, 1);
      expect(built.parser.contentCalls, 1);
      expect(first.fromCache, isFalse);
      expect(first.title, '第 1 话 纯图');
      expect(first.content, isEmpty);
      expect(first.hasBlocks, isTrue);
      expect(_jsonBlocks(first.blocks), _jsonBlocks(_pureImageBlocks));

      final raw = await storage.readString(
        ReaderContentRepository.chapterKey(book.id, 0),
      );
      expect(raw, isNotNull, reason: '缓存键保持原样，纯图片章节写入存储');
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(decoded['title'], '第 1 话 纯图');
      expect(decoded['content'], '');
      expect(decoded['cachedAt'], isA<int>());
      expect(decoded['blocks'], _jsonBlocks(_pureImageBlocks));
      expect(await repo.cachedChapterIndexes(book.id), contains(0));

      // 内存 memo：再次读取不重新请求解析器。
      final again = await repo.loadChapter(book, 0);
      expect(built.parser.contentCalls, 1);
      expect(again.fromCache, isFalse);
      expect(_jsonBlocks(again.blocks), _jsonBlocks(_pureImageBlocks));

      // 新实例（没有书源服务）只靠原始缓存离线回读。
      final offline =
          await ReaderContentRepository(storage: storage).loadChapter(book, 0);
      expect(offline.fromCache, isTrue);
      expect(offline.title, '第 1 话 纯图');
      expect(offline.content, isEmpty);
      expect(_jsonBlocks(offline.blocks), _jsonBlocks(_pureImageBlocks));
      expect(offline.blocks[0].source, ContentBlockSources.domHtml);
      expect(offline.blocks[0].src, 'https://img.test/1.png');
      expect(offline.blocks[0].referer, 'https://pictures.test/');
      expect(offline.blocks[0].selector, '#chapter img');
      expect(offline.blocks[0].sample, 'S0');
      expect(offline.blocks[0].alt, '第一页');
      expect(offline.blocks[1].source, ContentBlockSources.attrJs);
      expect(offline.blocks[1].encoding, 'base64-data-url');
      expect(
        offline.updatedAt,
        DateTime.fromMillisecondsSinceEpoch(decoded['cachedAt'] as int),
      );
    });

    test('图文混排章节：正文与块顺序完整写入并离线回读', () async {
      final book = _networkBookFor(_imageSource, 'https://pictures.test/book/2');
      final built = _buildServices(
        source: _imageSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第 2 话 混排', url: 'https://pictures.test/c/2'),
          ],
        ),
        onContent: (url) async => const ContentResult(
          title: '第 2 话 混排',
          content: '  开头文字\n中间文字\n',
          blocks: _mixedBlocks,
        ),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final first = await repo.loadChapter(book, 0);
      expect(first.content, '开头文字\n中间文字');
      expect(first.blocks.map((block) => block.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
        ContentBlock.typeImage,
      ]);
      expect(_jsonBlocks(first.blocks), _jsonBlocks(_mixedBlocks));

      final raw = await storage.readString(
        ReaderContentRepository.chapterKey(book.id, 0),
      );
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(decoded['content'], '开头文字\n中间文字');
      expect(decoded['blocks'], _jsonBlocks(_mixedBlocks));

      final offline =
          await ReaderContentRepository(storage: storage).loadChapter(book, 0);
      expect(offline.fromCache, isTrue);
      expect(offline.content, '开头文字\n中间文字');
      expect(_jsonBlocks(offline.blocks), _jsonBlocks(_mixedBlocks));
      expect(offline.blocks.map((block) => block.isImage).toList(), <bool>[
        false,
        true,
        false,
        true,
      ]);
    });

    test('纯文本成功路径：不写 blocks 字段，可离线回读', () async {
      final book = _networkBookFor(_textSource, 'https://text.test/book/1');
      final built = _buildServices(
        source: _textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第一章', url: 'https://text.test/c/1'),
          ],
        ),
        onContent: (url) async => const ContentResult(
          title: '第一章',
          content: ' 第一段\n第二段 ',
        ),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final first = await repo.loadChapter(book, 0);
      expect(first.content, '第一段\n第二段');
      expect(first.blocks, isEmpty);

      final raw = await storage.readString(
        ReaderContentRepository.chapterKey(book.id, 0),
      );
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(decoded['content'], '第一段\n第二段');
      expect(decoded.containsKey('blocks'), isFalse, reason: '纯文本缓存保持旧格式');

      final offline =
          await ReaderContentRepository(storage: storage).loadChapter(book, 0);
      expect(offline.fromCache, isTrue);
      expect(offline.content, '第一段\n第二段');
      expect(offline.blocks, isEmpty);
    });

    test('纯文本书无内容也无块：保留原错误路径且不写章节缓存', () async {
      final book = _networkBookFor(_textSource, 'https://text.test/book/2');
      final built = _buildServices(
        source: _textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '空章', url: 'https://text.test/c/2'),
          ],
        ),
        onContent: (url) async => const ContentResult(title: '空章', content: '  '),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      await expectLater(
        repo.loadChapter(book, 0),
        throwsA(
          isA<ReaderLoadException>()
              .having(
                (error) => error.message,
                'message',
                '这一章暂时没有正文内容，书源规则可能需要调整。',
              )
              .having((error) => error.canRetry, 'canRetry', isTrue),
        ),
      );
      expect(built.parser.contentCalls, 1);
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(book.id, 0),
        ),
        isNull,
      );
      expect(await repo.cachedChapterIndexes(book.id), isEmpty);
    });

    test('文字源正文为空但仅有图片块：仍走原错误路径且不写成功缓存', () async {
      final book = _networkBookFor(_textSource, 'https://text.test/book/3');
      final built = _buildServices(
        source: _textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '只有图片', url: 'https://text.test/c/3'),
          ],
        ),
        onContent: (url) async => const ContentResult(
          title: '只有图片',
          content: '',
          blocks: _pureImageBlocks,
        ),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      await expectLater(
        repo.loadChapter(book, 0),
        throwsA(
          isA<ReaderLoadException>()
              .having(
                (error) => error.message,
                'message',
                '这一章暂时没有正文内容，书源规则可能需要调整。',
              )
              .having((error) => error.canRetry, 'canRetry', isTrue),
        ),
      );
      expect(built.parser.contentCalls, 1);
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(book.id, 0),
        ),
        isNull,
        reason: '文字源纯图片章节不应产生成功缓存',
      );
      expect(await repo.cachedChapterIndexes(book.id), isEmpty);

      // 不是成功结果：再次读取仍走解析并继续报错。
      await expectLater(
        repo.loadChapter(book, 0),
        throwsA(isA<ReaderLoadException>()),
      );
      expect(built.parser.contentCalls, 2);
    });

    test('文字源正文非空并附带图片块：丢弃块保持纯文本，不误改阅读模式', () async {
      final book = _networkBookFor(_textSource, 'https://text.test/book/4');
      final built = _buildServices(
        source: _textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '文字章', url: 'https://text.test/c/4'),
          ],
        ),
        onContent: (url) async => const ContentResult(
          title: '文字章',
          content: '  第一段\n第二段  ',
          blocks: _mixedBlocks,
        ),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final first = await repo.loadChapter(book, 0);
      expect(first.content, '第一段\n第二段');
      expect(first.hasBlocks, isFalse, reason: '文字源不附带块，阅读模式保持文字');
      expect(first.blocks, isEmpty);

      final raw = await storage.readString(
        ReaderContentRepository.chapterKey(book.id, 0),
      );
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(decoded['content'], '第一段\n第二段');
      expect(decoded.containsKey('blocks'), isFalse, reason: '文字源缓存保持纯文本旧格式');

      // 内存 memo 与新实例离线回读都不带块。
      final again = await repo.loadChapter(book, 0);
      expect(built.parser.contentCalls, 1);
      expect(again.hasBlocks, isFalse);
      final offline =
          await ReaderContentRepository(storage: storage).loadChapter(book, 0);
      expect(offline.fromCache, isTrue);
      expect(offline.content, '第一段\n第二段');
      expect(offline.hasBlocks, isFalse);
      expect(offline.blocks, isEmpty);
    });

    test('文字源 ruleContent.imageStyle=FULL 的纯图章节：保留图文块、写缓存、可离线回读', () async {
      final book = _networkBookFor(_textSource, 'https://text.test/book/5');
      final built = _buildServices(
        source: _textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '只有图片', url: 'https://text.test/c/5'),
          ],
        ),
        onContent: (url) async => const ContentResult(
          title: '只有图片',
          content: '',
          imageStyle: ContentImageStyle(
            raw: 'FULL',
            mode: ContentImageMode.full,
          ),
          blocks: _pureImageBlocks,
        ),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final first = await repo.loadChapter(book, 0);
      expect(built.parser.contentCalls, 1);
      expect(first.fromCache, isFalse);
      expect(first.title, '只有图片');
      expect(first.content, isEmpty);
      expect(first.hasBlocks, isTrue, reason: 'imageStyle=FULL 保留 parser 生成的图文块');
      expect(_jsonBlocks(first.blocks), _jsonBlocks(_pureImageBlocks));

      final raw = await storage.readString(
        ReaderContentRepository.chapterKey(book.id, 0),
      );
      expect(raw, isNotNull, reason: 'FULL 纯图章节视为成功结果并写入缓存');
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(decoded['content'], '');
      expect(decoded['blocks'], _jsonBlocks(_pureImageBlocks));
      expect(await repo.cachedChapterIndexes(book.id), contains(0));

      final offline =
          await ReaderContentRepository(storage: storage).loadChapter(book, 0);
      expect(offline.fromCache, isTrue);
      expect(offline.title, '只有图片');
      expect(offline.content, isEmpty);
      expect(offline.hasBlocks, isTrue);
      expect(_jsonBlocks(offline.blocks), _jsonBlocks(_pureImageBlocks));
    });

    test('图文空章：返回空章节供阅读页显示空章态，不写入正文缓存', () async {
      final book = _networkBookFor(_imageSource, 'https://pictures.test/book/4');
      final built = _buildServices(
        source: _imageSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第 13 话 空章', url: 'https://pictures.test/c/13'),
          ],
        ),
        onContent: (url) async => const ContentResult(title: '第 13 话 空章', content: ''),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final chapter = await repo.loadChapter(book, 0);
      expect(chapter.title, '第 13 话 空章');
      expect(chapter.content, isEmpty);
      expect(chapter.hasBlocks, isFalse);
      expect(chapter.fromCache, isFalse);
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(book.id, 0),
        ),
        isNull,
        reason: '空章不写入正文缓存',
      );
      expect(await repo.cachedChapterIndexes(book.id), isEmpty);

      // 空章不是成功缓存：再次读取仍走解析。
      await repo.loadChapter(book, 0);
      expect(built.parser.contentCalls, 2);
    });

    test('瞬时解析失败不写成功缓存，随后重试成功写入并可离线回读', () async {
      final book = _networkBookFor(_imageSource, 'https://pictures.test/book/3');
      var shouldFail = true;
      final built = _buildServices(
        source: _imageSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第 3 话', url: 'https://pictures.test/c/3'),
          ],
        ),
        onContent: (url) async {
          if (shouldFail) {
            throw const ParserException(
              kind: ParserErrorKind.http,
              phase: 'content',
              message: '服务器内部错误',
              url: 'https://pictures.test/c/3',
              statusCode: 500,
            );
          }
          return const ContentResult(
            title: '第 3 话',
            content: '',
            blocks: _pureImageBlocks,
          );
        },
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      await expectLater(
        repo.loadChapter(book, 0),
        throwsA(
          isA<ReaderLoadException>()
              .having((error) => error.message, 'message', contains('HTTP 500'))
              .having((error) => error.canRetry, 'canRetry', isTrue),
        ),
      );
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(book.id, 0),
        ),
        isNull,
        reason: '瞬时失败不写正文缓存',
      );
      expect(await repo.cachedChapterIndexes(book.id), isEmpty);

      shouldFail = false;
      final retried = await repo.loadChapter(book, 0);
      expect(built.parser.contentCalls, 2);
      expect(retried.fromCache, isFalse);
      expect(_jsonBlocks(retried.blocks), _jsonBlocks(_pureImageBlocks));
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(book.id, 0),
        ),
        isNotNull,
      );
      expect(await repo.cachedChapterIndexes(book.id), contains(0));

      final offline =
          await ReaderContentRepository(storage: storage).loadChapter(book, 0);
      expect(offline.fromCache, isTrue);
      expect(_jsonBlocks(offline.blocks), _jsonBlocks(_pureImageBlocks));
    });
  });

  group('静态外部书源阻断（staticExternalSources）', () {
    test('启用开关时静态源在解析前阻断三个入口且零请求', () async {
      expect(isStaticExternalSource(_staticSource), isTrue);
      final book = _networkBookFor(_staticSource, 'https://example.invalid/book/1');
      final built = _buildServices(
        source: _staticSource,
        staticExternalSources: true,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第一章', url: 'https://example.invalid/c/1'),
          ],
        ),
        onContent: (url) async => const ContentResult(title: '第一章', content: '正文'),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      Matcher blocked() => throwsA(
        isA<ReaderLoadException>()
            .having(
              (error) => error.message,
              'message',
              '尚未连接书源，只能阅读已缓存的内容。',
            )
            .having((error) => error.message, 'message', isNot(contains('示例')))
            .having((error) => error.message, 'message', isNot(contains('回放')))
            .having((error) => error.canRetry, 'canRetry', isFalse),
      );

      await expectLater(repo.loadToc(book), blocked());
      await expectLater(repo.loadChapter(book, 0), blocked());
      await expectLater(
        repo.loadBookInfoFor(ContentBookRef.fromShelfBook(book)),
        blocked(),
      );

      expect(built.parser.bookInfoCalls, 0);
      expect(built.parser.tocCalls, 0);
      expect(built.parser.contentCalls, 0);
      expect(
        await storage.readString(ReaderContentRepository.tocKey(book.id)),
        isNull,
      );
      expect(
        await storage.readString(
          ReaderContentRepository.chapterKey(book.id, 0),
        ),
        isNull,
      );
      expect(await repo.cachedChapterIndexes(book.id), isEmpty);
    });

    test('启用开关时静态源的已有缓存仍可离线回读，不触发解析', () async {
      final book = _networkBookFor(_staticSource, 'https://example.invalid/book/2');
      final built = _buildServices(
        source: _staticSource,
        staticExternalSources: true,
        toc: const TocResult(chapters: <Chapter>[]),
        onContent: (url) async =>
            const ContentResult(title: '不应请求', content: '不应请求'),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderContentRepository.tocKey(book.id),
        jsonEncode(<String, dynamic>{
          'version': 1,
          'chapters': <Map<String, dynamic>>[
            const ChapterInfo(
              title: '第 1 章',
              url: 'https://example.invalid/c/1',
            ).toJson(),
          ],
        }),
      );
      await storage.writeString(
        ReaderContentRepository.chapterKey(book.id, 0),
        jsonEncode(<String, dynamic>{
          'title': '第 1 章',
          'content': '历史缓存的正文。',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        ReaderContentRepository.cacheIndexKey(book.id),
        jsonEncode(<String, dynamic>{
          'chapters': <int>[0],
        }),
      );
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final toc = await repo.loadToc(book);
      expect(toc.single.title, '第 1 章');
      final chapter = await repo.loadChapter(book, 0);
      expect(chapter.fromCache, isTrue);
      expect(chapter.content, '历史缓存的正文。');
      expect(chapter.hasBlocks, isFalse);
      expect(await repo.cachedChapterCount(book), 1);
      expect(built.parser.bookInfoCalls, 0);
      expect(built.parser.tocCalls, 0);
      expect(built.parser.contentCalls, 0);
    });

    test('关闭开关（默认）时静态源不阻断，保持原有解析行为', () async {
      final book = _networkBookFor(_staticSource, 'https://example.invalid/book/3');
      final built = _buildServices(
        source: _staticSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第一章', url: 'https://example.invalid/c/1'),
          ],
        ),
        onContent: (url) async => const ContentResult(title: '第一章', content: '正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      expect(built.services.staticExternalSources, isFalse);
      final info = await repo.loadBookInfoFor(
        ContentBookRef.fromShelfBook(book),
      );
      expect(info?.name, '静态详情');
      final toc = await repo.loadToc(book);
      expect(toc.single.title, '第一章');
      final chapter = await repo.loadChapter(book, 0);
      expect(chapter.content, '正文');
      // 详情快照在来源键、书籍地址、书源配置与目录输入一致时由目录阶段复用，
      // 不再二次解析详情规则；开关默认关闭时静态源仍不阻断的语义不变。
      expect(built.parser.bookInfoCalls, 1, reason: '详情一次，目录阶段复用同一成功详情快照');
      expect(built.parser.tocCalls, 1);
      expect(built.parser.contentCalls, 1);
    });

    test('真实域名离线回放源在启用开关时不被拦截，照常解析', () async {
      expect(isStaticExternalSource(_replayStaticSource), isFalse);
      final book = _networkBookFor(
        _replayStaticSource,
        'https://replay.test/book/1',
      );
      final built = _buildServices(
        source: _replayStaticSource,
        staticExternalSources: true,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '回放章', url: 'https://replay.test/c/1'),
          ],
        ),
        onContent: (url) async => const ContentResult(title: '回放章', content: '回放正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      final toc = await repo.loadToc(book);
      expect(toc.single.title, '回放章');
      final chapter = await repo.loadChapter(book, 0);
      expect(chapter.content, '回放正文');
      expect(built.parser.tocCalls, 1);
      expect(built.parser.contentCalls, 1);
    });
  });

  group('真实 04 离线回放样本（夹具 04 + 真实 SourceParser，零网络）', () {
    final fixture = loadTukuFixture04();
    final sample = fixture['offlineSample'] as Map<String, dynamic>;
    final detail = sample['detail'] as Map<String, dynamic>;
    final detailChapters = detail['chapters'] as List<dynamic>;
    final realSource = BookSource.fromJson(fixture);
    const bookPath = '/offline-sample/comic/tk-g02-1/';

    ({AppServices services, ReplayNetworkGuard http, ReplayRuleGuard rules})
    replayServices(BookSource source) {
      final http = ReplayNetworkGuard();
      final rules = ReplayRuleGuard();
      final services = createDefaultAppServices(
        initialSources: <BookSource>[source],
        innerHttpClient: http,
        ruleEngine: rules,
      );
      return (services: services, http: http, rules: rules);
    }

    BookshelfBook fixtureBook(BookSource source, {String bookUrl = bookPath}) {
      return BookshelfBook(
        id: BookshelfBook.networkId(source.bookSourceUrl, bookUrl),
        title: '和青梅竹马之间不会有恋爱喜剧',
        author: '',
        origin: BookOrigin.network,
        sourceUrl: source.bookSourceUrl,
        sourceName: source.bookSourceName,
        bookUrl: bookUrl,
        addedAt: _fixedNow,
      );
    }

    test('夹具前提：ruleBookInfo.name 为空且带真实离线样本标记', () {
      expect((realSource.ruleBookInfo.name ?? '').trim(), isEmpty);
      expect(realSource.bookSourceUrl, 'https://www.tuku.cc/');
      expect(realSource.bookSourceType, bookSourceTypeImage);
      expect(sample['marker'], 'TUKU-OFFLINE-SAMPLE-v1');
      expect(detailChapters, hasLength(12));
      expect(detail['author'], '青叶遥（演示）');
      expect(detail['status'], '连载中');
    });

    test('loadBookInfoFor/loadToc/loadChapter 走真实 parser：作者/简介/状态/12话/正文均存在且 0 HTTP', () async {
      final built = replayServices(realSource);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      final book = fixtureBook(realSource);
      final ref = ContentBookRef.fromShelfBook(book);

      final info = await repo.loadBookInfoFor(ref);
      expect(info, isNotNull, reason: '离线样本命中路径时即使 ruleBookInfo.name 为空也应读取详情');
      final detailInfo = info!;
      expect(detailInfo.name, detail['name']);
      expect(detailInfo.author, detail['author']);
      expect(detailInfo.intro, detail['intro']);
      expect(detailInfo.status, detail['status']);
      expect(detailInfo.tocUrl, isNotEmpty);

      final toc = await repo.loadTocFor(ref);
      expect(toc, hasLength(12));
      expect(toc.first.title, detailChapters.first['title']);
      expect(toc.last.title, detailChapters.last['title']);

      final chapter = await repo.loadChapterFor(ref, 0);
      expect(chapter.fromCache, isFalse);
      expect(chapter.title, detailChapters.first['title']);
      expect(chapter.content, contains('（演示旁白）青梅竹马的早晨'));
      final firstBlocks = detailChapters.first['blocks'] as List<dynamic>;
      expect(chapter.blocks, hasLength(firstBlocks.length));
      expect(chapter.blocks.where((block) => block.isImage), isNotEmpty);

      expect(built.http.attempts, isEmpty, reason: '离线样本应完全不发起 HTTP 请求');
      expect(built.rules.attempts, isEmpty, reason: '离线样本不应触发规则/JS 求值');
    });

    test('清理缓存作废详情快照与目录缓存，再次加载即为强制重拉', () async {
      final built = replayServices(realSource);
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );
      final book = fixtureBook(realSource);
      final ref = ContentBookRef.fromShelfBook(book);

      expect(await repo.loadBookInfoFor(ref), isNotNull);
      expect(await repo.loadTocFor(ref), hasLength(12));
      expect(repo.peekBookInfoFor(ref), isNotNull);
      expect(
        await storage.readString(ReaderContentRepository.tocKey(book.id)),
        isNotNull,
      );

      await repo.clearBookCache(book.id);

      expect(repo.peekBookInfoFor(ref), isNull, reason: '清理须作废详情快照');
      expect(
        await storage.readString(ReaderContentRepository.tocKey(book.id)),
        isNull,
      );

      // 清理后重拉：详情与目录都重新解析成功，且仍不触网。
      expect(await repo.loadBookInfoFor(ref), isNotNull);
      expect(await repo.loadTocFor(ref), hasLength(12));
      expect(repo.peekBookInfoFor(ref), isNotNull);
      expect(built.http.attempts, isEmpty, reason: '离线样本重拉不发起 HTTP 请求');
    });

    test('越界书籍路径不发 HTTP：详情返回 null，目录抛加载错误', () async {
      final built = replayServices(realSource);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      final outside = fixtureBook(
        realSource,
        bookUrl: 'https://www.tuku.cc/elsewhere/book/1/',
      );
      final outsideRef = ContentBookRef.fromShelfBook(outside);

      expect(await repo.loadBookInfoFor(outsideRef), isNull);
      await expectLater(
        repo.loadTocFor(outsideRef),
        throwsA(isA<ReaderLoadException>()),
      );
      expect(built.http.attempts, isEmpty, reason: '越界路径不得回退网络');
      expect(built.rules.attempts, isEmpty);
    });

    test('ruleBookInfo.name 非空的离线样本源请求越界路径时由样本报错，不回退网络', () async {
      final withRule = Map<String, dynamic>.from(fixture)
        ..['ruleBookInfo'] = <String, dynamic>{'name': 'h1@text'};
      final source = BookSource.fromJson(withRule);
      final built = replayServices(source);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      final outside = fixtureBook(
        source,
        bookUrl: 'https://www.tuku.cc/elsewhere/book/1/',
      );

      await expectLater(
        repo.loadBookInfoFor(ContentBookRef.fromShelfBook(outside)),
        throwsA(isA<ReaderLoadException>()),
      );
      expect(built.http.attempts, isEmpty, reason: '越界路径不得回退网络');
      expect(built.rules.attempts, isEmpty);
    });

    test('样本缺少 detail 数据时报错，不回退网络', () async {
      final data = jsonDecode(jsonEncode(fixture)) as Map<String, dynamic>;
      final offline = data['offlineSample'] as Map<String, dynamic>;
      offline.remove('detail');
      final source = BookSource.fromJson(data);
      expect(OfflineSample.tryParse(source), isNotNull, reason: '仍有书籍回放数据，仍按离线样本处理');
      final built = replayServices(source);
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      final ref = ContentBookRef.fromShelfBook(fixtureBook(source));

      await expectLater(
        repo.loadBookInfoFor(ref),
        throwsA(isA<ReaderLoadException>()),
      );
      await expectLater(
        repo.loadTocFor(ref),
        throwsA(isA<ReaderLoadException>()),
      );
      expect(built.http.attempts, isEmpty, reason: '缺少详情数据不得回退网络');
      expect(built.rules.attempts, isEmpty);
    });

    test('普通源 ruleBookInfo.name 为空时 loadBookInfoFor 仍返回 null（既有条件不变）', () async {
      final plain = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': 'https://plain.test',
        'bookSourceName': '普通源',
        'ruleBookInfo': <String, dynamic>{},
      });
      final built = _buildServices(
        source: plain,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第一章', url: 'https://plain.test/c/1'),
          ],
        ),
        onContent: (url) async => const ContentResult(title: '第一章', content: '正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      final book = _networkBookFor(plain, 'https://plain.test/book/1');

      expect(await repo.loadBookInfoFor(ContentBookRef.fromShelfBook(book)), isNull);
      expect(built.parser.bookInfoCalls, 0);
    });
  });

  group('后台预加载 prefetchAfter', () {
    final prefetchBook = _networkBookFor(
      _textSource,
      'https://text.test/book/1',
    );
    final prefetchRef = ContentBookRef.fromShelfBook(prefetchBook);

    ({AppServices services, _FakeParser parser}) buildText({
      required Future<ContentResult> Function(String chapterUrl) onContent,
    }) {
      return _buildServices(
        source: _textSource,
        toc: TocResult(
          chapters: <Chapter>[
            for (var index = 0; index < 4; index++)
              Chapter(
                index: index,
                title: '第 ${index + 1} 章',
                url: 'https://text.test/c/$index',
              ),
          ],
        ),
        onContent: onContent,
      );
    }

    test('count <= 0 或当前章序号为负时直接返回，不发起任何抓取', () async {
      final built = buildText(
        onContent: (url) async => ContentResult(title: '章', content: '正文:$url'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      await repo.prefetchAfter(prefetchRef, 0, count: 0);
      await repo.prefetchAfter(prefetchRef, 0, count: -3);
      await repo.prefetchAfter(prefetchRef, -1, count: 3);

      expect(built.parser.contentCalls, 0);
      expect(built.parser.tocCalls, 0);
      expect(await repo.cachedChapterIndexes(prefetchRef.id), isEmpty);
    });

    test('演示书籍（正文内置）不预取', () async {
      final repo = ReaderContentRepository(storage: InMemoryReaderStorage());

      await repo.prefetchAfter(
        ContentBookRef.fromShelfBook(demoBook),
        0,
        count: 3,
      );

      expect(await repo.cachedChapterIndexes(demoBook.id), isEmpty);
    });

    test('按 count 预取后续章节写入章节缓存，新实例可离线回读', () async {
      final built = buildText(
        onContent: (url) async => ContentResult(title: '章', content: '正文:$url'),
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      await repo.prefetchAfter(prefetchRef, 0, count: 2);

      expect(built.parser.contentCalls, 2);
      expect(await repo.cachedChapterIndexes(prefetchRef.id), <int>{1, 2});
      expect(
        await repo.cachedChapterIndexes(prefetchRef.id),
        isNot(contains(0)),
        reason: '只预取当前章之后的章节，不重复抓取当前章',
      );

      // 缓存键与读回路径与前台加载一致：新实例无服务也能离线读。
      final offline = ReaderContentRepository(storage: storage);
      final chapter = await offline.loadChapterFor(prefetchRef, 2);
      expect(chapter.fromCache, isTrue);
      expect(chapter.title, '第 3 章');
      expect(chapter.content, '正文:https://text.test/c/2');
    });

    test('已缓存章节直接跳过，不重复抓取', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderContentRepository.chapterKey(prefetchRef.id, 1),
        jsonEncode(<String, dynamic>{
          'schemaVersion': ReaderContentRepository.chapterCacheSchemaVersion,
          'title': '第 2 章',
          'content': '已缓存正文',
          'cachedAt': 1700000000000,
        }),
      );
      await storage.writeString(
        ReaderContentRepository.cacheIndexKey(prefetchRef.id),
        jsonEncode(<String, dynamic>{
          'chapters': <int>[1],
        }),
      );
      final fetched = <String>[];
      final built = buildText(
        onContent: (url) async {
          fetched.add(url);
          return ContentResult(title: '章', content: '正文:$url');
        },
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      await repo.prefetchAfter(prefetchRef, 0, count: 3);

      expect(fetched, <String>[
        'https://text.test/c/2',
        'https://text.test/c/3',
      ]);
      expect(await repo.cachedChapterIndexes(prefetchRef.id), <int>{1, 2, 3});
    });

    test('并发重复请求同一批章节只抓取一次；已缓存后不再抓取', () async {
      final gate = Completer<void>();
      final fetched = <String>[];
      final built = buildText(
        onContent: (url) async {
          fetched.add(url);
          await gate.future;
          return ContentResult(title: '章', content: '正文:$url');
        },
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      final first = repo.prefetchAfter(prefetchRef, 0, count: 2);
      final second = repo.prefetchAfter(prefetchRef, 0, count: 2);
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      await Future.wait(<Future<void>>[first, second]);

      expect(fetched, hasLength(2));
      expect(fetched.toSet(), hasLength(2));
      expect(await repo.cachedChapterIndexes(prefetchRef.id), <int>{1, 2});

      await repo.prefetchAfter(prefetchRef, 0, count: 2);
      expect(fetched, hasLength(2), reason: '已缓存章节不再发起抓取');
    });

    test('同一本书的预取任务按 bookId 串行，不会并发抓取', () async {
      var active = 0;
      var maxActive = 0;
      final built = buildText(
        onContent: (url) async {
          active += 1;
          if (active > maxActive) maxActive = active;
          await Future<void>.delayed(Duration.zero);
          active -= 1;
          return ContentResult(title: '章', content: '正文:$url');
        },
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      await Future.wait(<Future<void>>[
        repo.prefetchAfter(prefetchRef, 0, count: 1),
        repo.prefetchAfter(prefetchRef, 1, count: 1),
        repo.prefetchAfter(prefetchRef, 2, count: 1),
      ]);

      expect(maxActive, 1);
      expect(built.parser.contentCalls, 3);
      expect(await repo.cachedChapterIndexes(prefetchRef.id), <int>{1, 2, 3});
    });

    test('单章失败静默跳过并继续后续章节，不向外抛出', () async {
      final fetched = <String>[];
      final built = buildText(
        onContent: (url) async {
          fetched.add(url);
          if (url.endsWith('/c/2')) {
            throw StateError('抓取失败');
          }
          return ContentResult(title: '章', content: '正文:$url');
        },
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      await repo.prefetchAfter(prefetchRef, 0, count: 3);

      expect(fetched, hasLength(3), reason: '失败章节之后的章节仍继续预取');
      expect(await repo.cachedChapterIndexes(prefetchRef.id), <int>{1, 3});
    });

    test('整本下载运行中跳过预取（S3 互斥预留）', () async {
      final built = buildText(
        onContent: (url) async => ContentResult(title: '章', content: '正文:$url'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      repo.isDownloadingBook = (bookId) => bookId == prefetchRef.id;

      await repo.prefetchAfter(prefetchRef, 0, count: 2);

      expect(built.parser.contentCalls, 0);
      expect(await repo.cachedChapterIndexes(prefetchRef.id), isEmpty);
    });

    test('下载任务中途接管后立即让出剩余章节', () async {
      var downloading = false;
      final fetched = <String>[];
      final built = buildText(
        onContent: (url) async {
          fetched.add(url);
          // 第一章抓取期间下载任务启动。
          downloading = true;
          return ContentResult(title: '章', content: '正文:$url');
        },
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      repo.isDownloadingBook = (bookId) => downloading;

      await repo.prefetchAfter(prefetchRef, 0, count: 3);

      expect(fetched, hasLength(1));
      expect(await repo.cachedChapterIndexes(prefetchRef.id), <int>{1});
    });

    test('预取与前台加载同一章共享在途抓取，只发一次请求', () async {
      final gate = Completer<void>();
      final fetched = <String>[];
      final built = buildText(
        onContent: (url) async {
          fetched.add(url);
          await gate.future;
          return ContentResult(title: '章', content: '正文:$url');
        },
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      final front = repo.loadChapterFor(prefetchRef, 1);
      final prefetch = repo.prefetchAfter(prefetchRef, 0, count: 1);
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      final chapter = await front;
      await prefetch;

      expect(fetched, <String>['https://text.test/c/1']);
      expect(chapter.content, '正文:https://text.test/c/1');
      expect(await repo.cachedChapterIndexes(prefetchRef.id), contains(1));
    });

    test('索引读取期间清理缓存：过期章节不会被重新登记进索引', () async {
      // 构造竞态窗口：正文抓取成功、`stillFresh()` 已通过，但登记索引前的
      // `cachedChapterIndexes` 读盘被挂起；此时清理缓存推进版本号。
      final storage = _GatedIndexStorage();
      final contentGate = Completer<void>();
      final built = buildText(
        onContent: (url) async {
          await contentGate.future;
          return ContentResult(title: '章', content: '正文:$url');
        },
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final loading = repo.loadChapterFor(prefetchRef, 1);
      contentGate.complete();
      for (var i = 0; i < 200 && storage.indexReads < 1; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(storage.indexReads, 1, reason: '登记索引前的首次索引读取已挂起');

      await repo.clearBookCache(prefetchRef.id);
      storage.indexGate.complete();
      await loading;

      expect(
        await repo.cachedChapterIndexes(prefetchRef.id),
        isEmpty,
        reason: '清理后过期章节不得复活进内存索引',
      );
      expect(
        storage.snapshot.containsKey(
          ReaderContentRepository.cacheIndexKey(prefetchRef.id),
        ),
        isFalse,
        reason: '清理后不再写回过期索引',
      );
    });

    test('按章清理只取消该章的过期回写，不影响同书其它章节', () async {
      final gate = Completer<void>();
      final fetched = <String>[];
      final built = buildText(
        onContent: (url) async {
          fetched.add(url);
          if (url.endsWith('/c/1')) await gate.future;
          return ContentResult(title: '章', content: '正文:$url');
        },
      );
      addTearDown(built.services.close);
      final storage = InMemoryReaderStorage();
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final prefetch = repo.prefetchAfter(prefetchRef, 0, count: 2);
      // 等第 1 章抓取挂起。
      for (var i = 0; i < 200 && fetched.isEmpty; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(fetched, <String>['https://text.test/c/1']);

      await repo.clearChapterContent(prefetchRef.id, 1);
      gate.complete();
      await prefetch;

      expect(
        fetched,
        <String>['https://text.test/c/1', 'https://text.test/c/2'],
        reason: '按章清理不应取消其它章节的预取',
      );
      expect(
        storage.snapshot.containsKey(
          ReaderContentRepository.chapterKey(prefetchRef.id, 1),
        ),
        isFalse,
        reason: '清理前发起的抓取不得把第 1 章写回缓存',
      );
      expect(
        await repo.cachedChapterIndexes(prefetchRef.id),
        <int>{2},
        reason: '只清理第 1 章，第 2 章仍正常登记',
      );
    });

    test('读盘期间按章清理：过期读盘结果不回写内存副本', () async {
      final targetKey = ReaderContentRepository.chapterKey(networkBook.id, 0);
      final storage = _GatedChapterStorage(targetKey);
      await storage.writeString(
        targetKey,
        jsonEncode(<String, dynamic>{
          'schemaVersion': ReaderContentRepository.chapterCacheSchemaVersion,
          'title': '第一章 灯塔',
          'content': '磁盘缓存正文。',
          'cachedAt': 1700000000000,
        }),
      );
      final repo = ReaderContentRepository(storage: storage);
      final loading = repo.loadChapterFor(
        ContentBookRef.fromShelfBook(networkBook),
        0,
      );
      for (var i = 0; i < 200 && storage.chapterReads < 1; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(storage.chapterReads, 1, reason: '首次章节读盘已挂起');

      // 读盘挂起期间按章清理：版本推进、磁盘章节删除、内存副本移除。
      await repo.clearChapterContent(networkBook.id, 0);
      storage.chapterGate.complete();
      final loaded = await loading;
      expect(loaded.content, contains('磁盘缓存正文'), reason: '当次在途调用仍返回读到的正文');

      // 若旧读盘结果被回写内存副本，这次调用会命中过期副本而不是报缓存未命中。
      await expectLater(
        repo.loadChapterFor(ContentBookRef.fromShelfBook(networkBook), 0),
        throwsA(isA<ReaderLoadException>()),
        reason: '过期读盘结果不得回写内存副本',
      );
    });

    test('索引写盘期间按章清理：清理串行排在其后，旧序号不会复活', () async {
      final indexKey = ReaderContentRepository.cacheIndexKey(prefetchRef.id);
      final storage = _GatedIndexWriteStorage(indexKey);
      final built = buildText(
        onContent: (url) async => ContentResult(title: '章', content: '正文:$url'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: storage,
        services: built.services,
      );

      final loading = repo.loadChapterFor(prefetchRef, 0);
      for (var i = 0; i < 200 && storage.indexWrites < 1; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(storage.indexWrites, 1, reason: '登记索引的首次写盘已挂起');

      // 写盘挂起期间按章清理：清理的索引写盘必须排在登记之后，最终磁盘
      // 索引不得包含刚清理掉的序号。
      final clearing = repo.clearChapterContent(prefetchRef.id, 0);
      storage.indexWriteGate.complete();
      await clearing;
      await loading;

      expect(
        await repo.cachedChapterIndexes(prefetchRef.id),
        isEmpty,
        reason: '清理后内存索引不含已清理章节',
      );
      expect(
        await ReaderContentRepository(
          storage: storage,
        ).cachedChapterIndexes(prefetchRef.id),
        isEmpty,
        reason: '清理后磁盘索引不得被旧登记写回（序号复活）',
      );
      expect(
        storage.snapshot.containsKey(
          ReaderContentRepository.chapterKey(prefetchRef.id, 0),
        ),
        isFalse,
        reason: '按章清理已删除章节正文缓存',
      );
    });
  });
}

/// 首次读取缓存索引键时挂起的存储：用于构造「索引读取期间清理缓存」的竞态。
class _GatedIndexStorage extends InMemoryReaderStorage {
  final Completer<void> indexGate = Completer<void>();
  int indexReads = 0;

  @override
  Future<String?> readString(String key) async {
    if (key.startsWith('reader.cacheindex.')) {
      indexReads += 1;
      if (indexReads == 1) await indexGate.future;
    }
    return super.readString(key);
  }
}

/// 首次读取目标章节键时挂起的存储：用于构造「章节读盘期间按章清理」的竞态。
class _GatedChapterStorage extends InMemoryReaderStorage {
  _GatedChapterStorage(this.targetKey);

  final String targetKey;
  final Completer<void> chapterGate = Completer<void>();
  int chapterReads = 0;

  @override
  Future<String?> readString(String key) async {
    // 先取到值再挂起：模拟「值已读出、尚未回写 memo」的窗口。
    final value = await super.readString(key);
    if (key == targetKey) {
      chapterReads += 1;
      if (chapterReads == 1) await chapterGate.future;
    }
    return value;
  }
}

/// 首次写入缓存索引键时挂起的存储：用于构造「索引写盘期间按章清理」的竞态。
class _GatedIndexWriteStorage extends InMemoryReaderStorage {
  _GatedIndexWriteStorage(this.targetKey);

  final String targetKey;
  final Completer<void> indexWriteGate = Completer<void>();
  int indexWrites = 0;

  @override
  Future<void> writeString(String key, String value) async {
    if (key == targetKey) {
      indexWrites += 1;
      if (indexWrites == 1) await indexWriteGate.future;
    }
    await super.writeString(key, value);
  }
}

final DateTime _fixedNow = DateTime.fromMillisecondsSinceEpoch(1700000000000);

const BookSource _imageSource = BookSource(
  bookSourceUrl: 'https://pictures.test',
  bookSourceName: '图库源',
  bookSourceType: bookSourceTypeImage,
);

const BookSource _textSource = BookSource(
  bookSourceUrl: 'https://text.test',
  bookSourceName: '文字源',
);

final BookSource _staticSource = BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': 'https://example.invalid',
  'bookSourceName': '静态示例源',
  'ruleBookInfo': <String, dynamic>{'name': 'h1@text'},
});

final BookSource _replayStaticSource = BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': 'https://replay.test',
  'bookSourceName': '离线回放源',
  'ruleBookInfo': <String, dynamic>{'name': 'h1@text'},
  'offlineSample': true,
});

const List<ContentBlock> _pureImageBlocks = <ContentBlock>[
  ContentBlock(
    type: ContentBlock.typeImage,
    src: 'https://img.test/1.png',
    source: ContentBlockSources.domHtml,
    selector: '#chapter img',
    sample: 'S0',
    referer: 'https://pictures.test/',
    alt: '第一页',
  ),
  ContentBlock(
    type: ContentBlock.typeImage,
    src: 'data:image/png;base64,AA==',
    source: ContentBlockSources.attrJs,
    referer: 'https://pictures.test/',
    encoding: 'base64-data-url',
    alt: '第二页',
  ),
];

const List<ContentBlock> _mixedBlocks = <ContentBlock>[
  ContentBlock(type: ContentBlock.typeText, text: '开头文字'),
  ContentBlock(
    type: ContentBlock.typeImage,
    src: 'https://img.test/a.png',
    source: ContentBlockSources.domHtml,
    selector: '#content img',
    sample: 'S1',
    referer: 'https://pictures.test/',
  ),
  ContentBlock(type: ContentBlock.typeText, text: '中间文字'),
  ContentBlock(
    type: ContentBlock.typeImage,
    src: 'https://img.test/b.png',
    source: ContentBlockSources.apiJson,
    referer: 'https://pictures.test/',
    encoding: 'plain',
  ),
];

BookshelfBook _networkBookFor(BookSource source, String bookUrl) {
  return BookshelfBook(
    id: BookshelfBook.networkId(source.bookSourceUrl, bookUrl),
    title: '图文书',
    author: '作者',
    origin: BookOrigin.network,
    sourceUrl: source.bookSourceUrl,
    bookUrl: bookUrl,
    addedAt: _fixedNow,
  );
}

List<Map<String, dynamic>> _jsonBlocks(List<ContentBlock> blocks) =>
    blocks.map((block) => block.toJson()).toList();

class _FakeParser extends SourceParser {
  _FakeParser({
    required super.ruleEngine,
    required super.httpClient,
    required this.tocResult,
    required this.onContent,
  });

  final TocResult tocResult;
  final Future<ContentResult> Function(String chapterUrl) onContent;
  int bookInfoCalls = 0;
  int tocCalls = 0;
  int contentCalls = 0;

  @override
  Future<BookInfo> bookInfo(
    BookSource source,
    String bookUrl, {
    String? fallbackName,
    Map<String, dynamic>? book,
  }) async {
    bookInfoCalls += 1;
    return BookInfo(name: '静态详情', author: '作者', bookUrl: bookUrl);
  }

  @override
  Future<TocResult> toc(
    BookSource source,
    String tocUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    tocCalls += 1;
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

({AppServices services, _FakeParser parser}) _buildServices({
  required BookSource source,
  required TocResult toc,
  required Future<ContentResult> Function(String chapterUrl) onContent,
  bool staticExternalSources = false,
}) {
  final parser = _FakeParser(
    ruleEngine: FakeRuleEngine(keyedRules(const <String, Object>{})),
    httpClient: FakeSourceHttpClient(const <String, Object>{}),
    tocResult: toc,
    onContent: onContent,
  );
  final seed = createDefaultAppServices(
    initialSources: <BookSource>[source],
    innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
    staticExternalSources: staticExternalSources,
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
      staticExternalSources: staticExternalSources,
    ),
    parser: parser,
  );
}
