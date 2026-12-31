import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/impl/in_memory_book_source_repository.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/parser/parser_exception.dart';
import 'package:legado_cross/core/parser/parser_retry.dart';
import 'package:legado_cross/core/parser/source_parser.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/core/services/discover_catalog_cache.dart';
import 'package:legado_cross/features/reader/presentation/discover_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';

BookSource _source(String name, String url, String explore) =>
    BookSource.fromJson({
      'bookSourceName': name,
      'bookSourceUrl': url,
      'bookSourceGroup': '测试',
      'enabled': true,
      'enabledExplore': true,
      'searchUrl': '/search?q={{key}}',
      'ruleSearch': {'bookList': 'rows'},
      'exploreUrl': explore,
      'ruleExplore': {
        'bookList': 'rows',
        'name': 'name',
        'author': 'author',
        'intro': 'intro',
        'lastChapter': 'last',
        'bookUrl': 'url',
      },
    });

/// 记录发现分类解析与书单调用次数的 fake 解析器。
class _CountingParser extends SourceParser {
  _CountingParser()
    : super(
        ruleEngine: FakeRuleEngine((request) => const RuleResponse()),
        httpClient: FakeSourceHttpClient(const <String, Object>{}),
      );

  int exploreUrlCalls = 0;
  int exploreBooksCalls = 0;
  final List<ExploreCategory> bookCategories = <ExploreCategory>[];
  final List<int> bookPages = <int>[];
  List<ExploreCategory> exploreResult = const <ExploreCategory>[
    ExploreCategory(title: '玄幻', url: '/cat/1'),
  ];
  ParserException? exploreError;

  @override
  Future<List<ExploreCategory>> parseExploreUrlAsync(
    BookSource source, {
    String phase = 'explore',
  }) async {
    exploreUrlCalls++;
    final error = exploreError;
    if (error != null) throw error;
    return exploreResult;
  }

  @override
  Future<List<SearchBook>> exploreBooks(
    BookSource source,
    ExploreCategory category, {
    int page = 1,
  }) async {
    exploreBooksCalls++;
    bookCategories.add(category);
    bookPages.add(page);
    return const <SearchBook>[
      SearchBook(name: '发现的书', author: '测试作者', bookUrl: '/books/1'),
    ];
  }
}

class _CacheEnv {
  _CacheEnv(this.cache, this.store);

  final DiscoverCatalogCache cache;
  final AtomicJsonStore store;
}

_CacheEnv _newCacheEnv() {
  final dir = Directory.systemTemp.createTempSync('discover_catalog_cache_');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final store = AtomicJsonStore(
    '${dir.path}${Platform.pathSeparator}discover_catalog.v1.json',
  );
  return _CacheEnv(DiscoverCatalogCache(store), store);
}

Future<void> _pumpDiscoverPage(
  WidgetTester tester, {
  required InMemoryBookSourceRepository repository,
  required SourceParser parser,
  required DiscoverCatalogCache cache,
  String? initialSourceUrl,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 1050);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: DiscoverPage(
          repository: repository,
          parser: parser,
          catalogCache: cache,
          initialSourceUrl: initialSourceUrl,
          exploreRetryPolicy: const ParserRetryPolicy(
            timeout: Duration(seconds: 5),
          ),
          onOpenBook: (_, _) {},
        ),
      ),
    ),
  );
  await _settleWithIo(tester);
}

/// 交替让真实事件循环（文件 I/O）与 fakeAsync 微任务队列推进，直到页面稳定。
///
/// `testWidgets` 的测试体运行在 FakeAsync 区域里：真实文件 I/O 完成后的回调会
/// 排入 fakeAsync 微任务队列，只有 pump 才会 flush。因此必须交替 runAsync 与
/// pump，让「发起 I/O → 完成 → 继续下一段」逐段推进。
Future<void> _settleWithIo(WidgetTester tester) async {
  const loadingText = '正在读取发现书源…';
  var quietRounds = 0;
  for (var i = 0; i < 200; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await tester.pump();
    if (find.text(loadingText).evaluate().isNotEmpty) {
      quietRounds = 0;
    } else if (++quietRounds >= 2) {
      break;
    }
  }
  await tester.pumpAndSettle();
}

Finder _choice(String name) => find.widgetWithText(OutlinedButton, name);

Finder _refreshButton() => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == '刷新发现目录',
);

void main() {
  group('DiscoverCatalogCache', () {
    test('save/load 往返保留分类字段、布局与指纹', () async {
      final env = _newCacheEnv();
      const entries = <ExploreCategory>[
        ExploreCategory(title: '分组', url: '', type: ExploreEntryType.title),
        ExploreCategory(
          title: '玄幻',
          url: '/cat/1?page={{page}}',
          style: <String, Object?>{'layout_flexBasisPercent': 0.25},
          infoMap: <String, Object?>{'rank': 'true'},
        ),
        ExploreCategory(
          title: '维护',
          url: '',
          type: ExploreEntryType.button,
          action: 'js:clear()',
        ),
      ];
      final fingerprint = DiscoverCatalogCache.fingerprintOf('/explore');
      await env.cache.save('https://a.test', fingerprint, entries);

      final loaded = await env.cache.load();
      final entry = loaded['https://a.test']!;
      expect(entry.sourceKey, 'https://a.test');
      expect(entry.exploreUrlFingerprint, fingerprint);
      expect(entry.savedAtMs, greaterThan(0));
      expect(entry.entries, hasLength(3));
      expect(entry.entries[0].type, ExploreEntryType.title);
      expect(entry.entries[1].title, '玄幻');
      expect(entry.entries[1].url, '/cat/1?page={{page}}');
      expect(entry.entries[1].layout.flexBasisPercent, 0.25);
      expect(entry.entries[1].infoFields['rank'], 'true');
      expect(entry.entries[2].type, ExploreEntryType.button);
      expect(entry.entries[2].action, 'js:clear()');

      // 新实例从同一文件读取，验证持久化而非内存缓存。
      final reopened = DiscoverCatalogCache(
        AtomicJsonStore(env.store.path),
      );
      final again = await reopened.load();
      expect(again['https://a.test']!.entries[1].title, '玄幻');
    });

    test('removeMissing 清理孤儿，clear 清空', () async {
      final env = _newCacheEnv();
      const entries = <ExploreCategory>[
        ExploreCategory(title: '玄幻', url: '/cat/1'),
      ];
      await env.cache.save('a', 'fp-a', entries);
      await env.cache.save('b', 'fp-b', entries);
      await env.cache.removeMissing({'a'});
      final afterRemove = await env.cache.load();
      expect(afterRemove.keys, ['a']);

      await env.cache.clear();
      expect(await env.cache.load(), isEmpty);
    });

    test('指纹随 exploreUrl 变化', () {
      expect(
        DiscoverCatalogCache.fingerprintOf('/a'),
        DiscoverCatalogCache.fingerprintOf('/a'),
      );
      expect(
        DiscoverCatalogCache.fingerprintOf('/a'),
        isNot(DiscoverCatalogCache.fingerprintOf('/b')),
      );
    });
  });

  group('DiscoverPage 本地优先加载', () {
    testWidgets('缓存命中时不调用 parseExploreUrlAsync', (tester) async {
      final source = _source('缓存源', 'https://cache.test', '/explore');
      final repository = InMemoryBookSourceRepository(
        initialSources: [source],
      );
      final env = _newCacheEnv();
      await tester.runAsync(
        () => env.cache.save(
          source.sourceKey,
          DiscoverCatalogCache.fingerprintOf(source.exploreUrl),
          const <ExploreCategory>[
            ExploreCategory(title: '玄幻', url: '/cat/1'),
            ExploreCategory(title: '都市', url: '/cat/2'),
          ],
        ),
      );
      final parser = _CountingParser();
      await _pumpDiscoverPage(
        tester,
        repository: repository,
        parser: parser,
        cache: env.cache,
      );

      expect(parser.exploreUrlCalls, 0);
      expect(_choice('玄幻'), findsOneWidget);
      expect(_choice('都市'), findsOneWidget);
    });

    testWidgets('未命中时联网一次并写入缓存，再次进入直接命中', (tester) async {
      final source = _source('联网源', 'https://net.test', '/explore');
      final repository = InMemoryBookSourceRepository(
        initialSources: [source],
      );
      final env = _newCacheEnv();
      final parser = _CountingParser();
      parser.exploreResult = const <ExploreCategory>[
        ExploreCategory(title: '玄幻', url: '/cat/1'),
      ];
      await _pumpDiscoverPage(
        tester,
        repository: repository,
        parser: parser,
        cache: env.cache,
      );

      expect(parser.exploreUrlCalls, 1);
      expect(_choice('玄幻'), findsOneWidget);
      final saved = (await tester.runAsync(env.cache.load))!;
      expect(
        saved[source.sourceKey]!.exploreUrlFingerprint,
        DiscoverCatalogCache.fingerprintOf(source.exploreUrl),
      );
      expect(saved[source.sourceKey]!.entries.single.title, '玄幻');

      // 重新进入发现页：缓存命中，不再联网。
      await tester.pumpWidget(const SizedBox());
      final secondParser = _CountingParser();
      await _pumpDiscoverPage(
        tester,
        repository: repository,
        parser: secondParser,
        cache: env.cache,
      );
      expect(secondParser.exploreUrlCalls, 0);
      expect(_choice('玄幻'), findsOneWidget);
    });

    testWidgets('exploreUrl 变更导致指纹不匹配时重新联网', (tester) async {
      final source = _source('变更源', 'https://change.test', '/explore-new');
      final repository = InMemoryBookSourceRepository(
        initialSources: [source],
      );
      final env = _newCacheEnv();
      await tester.runAsync(
        () => env.cache.save(
          source.sourceKey,
          DiscoverCatalogCache.fingerprintOf('/explore-old'),
          const <ExploreCategory>[
            ExploreCategory(title: '旧分类', url: '/old'),
          ],
        ),
      );
      final parser = _CountingParser();
      parser.exploreResult = const <ExploreCategory>[
        ExploreCategory(title: '新分类', url: '/new'),
      ];
      await _pumpDiscoverPage(
        tester,
        repository: repository,
        parser: parser,
        cache: env.cache,
      );

      expect(parser.exploreUrlCalls, 1);
      expect(_choice('新分类'), findsOneWidget);
      expect(_choice('旧分类'), findsNothing);
      final saved = (await tester.runAsync(env.cache.load))!;
      expect(
        saved[source.sourceKey]!.exploreUrlFingerprint,
        DiscoverCatalogCache.fingerprintOf('/explore-new'),
      );
      expect(saved[source.sourceKey]!.entries.single.title, '新分类');
    });

    testWidgets('联网失败且存在旧缓存时保留旧目录并提示', (tester) async {
      final source = _source('失败源', 'https://fail.test', '/explore-new');
      final repository = InMemoryBookSourceRepository(
        initialSources: [source],
      );
      final env = _newCacheEnv();
      await tester.runAsync(
        () => env.cache.save(
          source.sourceKey,
          DiscoverCatalogCache.fingerprintOf('/explore-old'),
          const <ExploreCategory>[
            ExploreCategory(title: '旧分类', url: '/old'),
          ],
        ),
      );
      final parser = _CountingParser();
      parser.exploreError = const ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: 'explore',
        message: '网络不可用',
      );
      await _pumpDiscoverPage(
        tester,
        repository: repository,
        parser: parser,
        cache: env.cache,
      );

      expect(parser.exploreUrlCalls, 1);
      expect(_choice('旧分类'), findsOneWidget);
      expect(find.text('部分书源刷新失败，显示的是缓存'), findsOneWidget);
      expect(find.textContaining('显示的是缓存，刷新失败'), findsWidgets);
      expect(find.textContaining('msg=网络不可用'), findsWidgets);
      // 旧缓存保留在磁盘上，未被失败的刷新覆盖。
      final saved = (await tester.runAsync(env.cache.load))!;
      expect(saved[source.sourceKey]!.entries.single.title, '旧分类');
    });

    testWidgets('点击刷新强制联网重拉并覆盖缓存', (tester) async {
      final source = _source('刷新源', 'https://refresh.test', '/explore');
      final repository = InMemoryBookSourceRepository(
        initialSources: [source],
      );
      final env = _newCacheEnv();
      await tester.runAsync(
        () => env.cache.save(
          source.sourceKey,
          DiscoverCatalogCache.fingerprintOf(source.exploreUrl),
          const <ExploreCategory>[
            ExploreCategory(title: '旧分类', url: '/old'),
          ],
        ),
      );
      final parser = _CountingParser();
      parser.exploreResult = const <ExploreCategory>[
        ExploreCategory(title: '新分类', url: '/new'),
      ];
      await _pumpDiscoverPage(
        tester,
        repository: repository,
        parser: parser,
        cache: env.cache,
      );
      expect(parser.exploreUrlCalls, 0);
      expect(_choice('旧分类'), findsOneWidget);

      await tester.tap(_refreshButton());
      await _settleWithIo(tester);

      expect(parser.exploreUrlCalls, 1);
      expect(_choice('新分类'), findsOneWidget);
      expect(_choice('旧分类'), findsNothing);
      final saved = (await tester.runAsync(env.cache.load))!;
      expect(saved[source.sourceKey]!.entries.single.title, '新分类');
    });

    testWidgets('缓存反序列化的分类点击后以正确参数调用 exploreBooks', (tester) async {
      final source = _source('点击源', 'https://click.test', '/explore');
      final repository = InMemoryBookSourceRepository(
        initialSources: [source],
      );
      final env = _newCacheEnv();
      await tester.runAsync(
        () => env.cache.save(
          source.sourceKey,
          DiscoverCatalogCache.fingerprintOf(source.exploreUrl),
          const <ExploreCategory>[
            ExploreCategory(title: '玄幻', url: '/cat/1?page={{page}}'),
          ],
        ),
      );
      final parser = _CountingParser();
      await _pumpDiscoverPage(
        tester,
        repository: repository,
        parser: parser,
        cache: env.cache,
      );
      expect(parser.exploreUrlCalls, 0);
      expect(_choice('玄幻'), findsOneWidget);

      await tester.tap(_choice('玄幻'));
      await _settleWithIo(tester);

      expect(parser.exploreBooksCalls, 1);
      expect(parser.bookCategories.single.title, '玄幻');
      expect(parser.bookCategories.single.url, '/cat/1?page={{page}}');
      expect(parser.bookPages.single, 1);
    });
  });
}
