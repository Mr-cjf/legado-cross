import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/offline_sample.dart';
import 'package:legado_cross/core/parser/parser.dart';

import '../../support/modu_fixtures.dart';
import 'parser_test_support.dart';

const String _prefix = '/offline-sample/';
const String _targetBookPath = '/offline-sample/comic/tk-g02-1/';
const String _targetName = '和青梅竹马之间不会有恋爱喜剧';

Map<String, dynamic> _fixtureJson() {
  final file = moduFixtureFile('04-tuku-comic.json');
  final decoded = jsonDecode(file.readAsStringSync());
  return Map<String, dynamic>.from(decoded as Map);
}

BookSource _fixtureSource({
  bool includeSample = true,
  void Function(Map<String, dynamic> json)? mutate,
}) {
  final json = _fixtureJson();
  if (!includeSample) {
    json.remove('offlineSample');
  }
  mutate?.call(json);
  return BookSource.fromJson(json);
}

BookSource _flatSource({
  Map<String, dynamic>? search,
  Object? books,
  Object? categoryResults,
  Map<String, dynamic>? detail,
}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': 'https://flat.example/',
    'bookSourceName': '扁平回放',
    'bookSourceType': 2,
    'searchUrl': 'search?title={{key}}',
    'exploreUrl': '[{"title":"分类","url":"/comics-r1-p{{page}}/"}]',
    'ruleSearch': <String, dynamic>{
      'bookList': 'ignored',
      'checkKeyWord': _targetName,
    },
    'ruleExplore': <String, dynamic>{'bookList': 'ignored'},
    'ruleBookInfo': <String, dynamic>{},
    'offlineSample': true,
    'sampleMarker': OfflineSample.supportedMarker,
    'replayPathPrefix': _prefix,
    'search': ?search,
    'books': ?books,
    'categoryResults': ?categoryResults,
    'detail': ?detail,
  });
}

BookSource _ordinarySameSiteSource() {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': 'https://www.tuku.cc/',
    'bookSourceName': '同址普通源',
    'bookSourceType': 2,
    'searchUrl': 'https://www.tuku.cc/search?title={{key}}',
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'author': '.author@text',
      'bookUrl': 'h3@href',
      'coverUrl': 'img@src',
    },
    'ruleExplore': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'bookUrl': 'h3@href',
    },
    'ruleBookInfo': <String, dynamic>{'name': 'h1@text'},
    'ruleToc': <String, dynamic>{
      'chapterList': 'li',
      'chapterName': 'a@text',
      'chapterUrl': 'a@href',
    },
    'ruleContent': <String, dynamic>{'content': '.content@text'},
    'bookSourceComment':
        '注释里提到 TUKU-OFFLINE-SAMPLE-v1 '
        '/offline-sample/ 和 replayPathPrefix，但不是结构化标记',
  });
}

void main() {
  group('OfflineSample 识别（真实 04 与拒绝误触发）', () {
    test('真实 04 夹具被识别为离线样本并保留本地回放元数据', () {
      final source = _fixtureSource();
      final sample = OfflineSample.tryParse(source);

      expect(sample, isNotNull);
      expect(OfflineSample.isReplay(source), isTrue);
      expect(sample!.marker, OfflineSample.supportedMarker);
      expect(sample.replayPathPrefix, _prefix);
      expect(sample.sourceUrl, 'https://www.tuku.cc/');
      expect(sample.data['offlineSample'], isNull);
      expect((sample.data['books'] as List), isNotEmpty);
      expect((sample.data['categoryResults'] as Map), isNotEmpty);
      expect((sample.data['detail'] as Map), isNotEmpty);
    });

    test('containsPath 严格限制本地回放前缀、穿越与同源', () {
      final sample = OfflineSample.tryParse(_fixtureSource())!;

      expect(sample.containsPath(_targetBookPath), isTrue);
      expect(
        sample.containsPath('https://www.tuku.cc$_targetBookPath'),
        isTrue,
      );
      expect(
        sample.containsPath('https://www.tuku.cc/offline-sample/comic/'),
        isTrue,
      );
      expect(sample.containsPath(_prefix), isFalse);
      expect(sample.containsPath(''), isFalse);
      expect(sample.containsPath('/other/comic/tk-g02-1/'), isFalse);
      expect(
        sample.containsPath('https://evil.example/offline-sample/x/'),
        isFalse,
      );
      expect(
        sample.containsPath('https://www.tuku.cc:444/offline-sample/x/'),
        isFalse,
      );
      expect(
        sample.containsPath('http://www.tuku.cc/offline-sample/x/'),
        isFalse,
      );
      expect(sample.containsPath('/offline-sample/../secret/'), isFalse);
      expect(sample.containsPath('/offline-sample/%2e%2e/secret/'), isFalse);
      expect(sample.containsPath('//evil.example/offline-sample/x/'), isFalse);
      expect(sample.containsPath('file:///offline-sample/x/'), isFalse);
    });

    test('同址普通源（无标记或仅注释）不会识别为离线样本', () {
      final withoutSample = _fixtureSource(includeSample: false);
      expect(OfflineSample.tryParse(withoutSample), isNull);
      expect(OfflineSample.isReplay(withoutSample), isFalse);

      final commentOnly = _ordinarySameSiteSource();
      expect(OfflineSample.tryParse(commentOnly), isNull);
      expect(OfflineSample.isReplay(commentOnly), isFalse);
    });

    test('不完整标记、无数据布尔标记与非法前缀均不识别', () {
      BookSource withSample(Object? offlineSample) {
        return _fixtureSource(
          mutate: (json) => json['offlineSample'] = offlineSample,
        );
      }

      expect(OfflineSample.tryParse(withSample(null)), isNull);
      expect(OfflineSample.tryParse(withSample(<String, dynamic>{})), isNull);
      expect(
        OfflineSample.tryParse(
          withSample(<String, dynamic>{
            'replayPathPrefix': _prefix,
            'books': <Object>[
              <String, dynamic>{'id': 'b'},
            ],
          }),
        ),
        isNull,
        reason: '缺少结构化 marker',
      );
      expect(
        OfflineSample.tryParse(
          withSample(<String, dynamic>{
            'marker': 'TUKU-OFFLINE-SAMPLE-v2',
            'replayPathPrefix': _prefix,
            'books': <Object>[
              <String, dynamic>{'id': 'b'},
            ],
          }),
        ),
        isNull,
        reason: 'marker 不精确',
      );
      expect(
        OfflineSample.tryParse(
          withSample(<String, dynamic>{
            'marker': OfflineSample.supportedMarker,
            'replayPathPrefix': 'offline-sample',
            'books': <Object>[
              <String, dynamic>{'id': 'b'},
            ],
          }),
        ),
        isNull,
        reason: '前缀不是合法根路径',
      );
      expect(
        OfflineSample.tryParse(
          withSample(<String, dynamic>{
            'marker': OfflineSample.supportedMarker,
            'replayPathPrefix': '/offline-sample/../',
            'books': <Object>[
              <String, dynamic>{'id': 'b'},
            ],
          }),
        ),
        isNull,
        reason: '前缀含穿越段',
      );

      final boolOnly = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': 'https://www.tuku.cc/',
        'bookSourceName': '仅布尔',
        'offlineSample': true,
      });
      expect(OfflineSample.tryParse(boolOnly), isNull);
    });

    test('扁平标记形态（offlineSample=true + 顶层数据）可识别并读取', () {
      final source = _flatSource(
        books: <Object>[
          <String, dynamic>{
            'id': 'b1',
            'name': '扁平书',
            'coverUrl': 'art/03.svg',
            'bookUrl': '/offline-sample/comic/b1/',
          },
        ],
        categoryResults: <String, dynamic>{
          'r1': <String, dynamic>{
            'page1': <String>['b1'],
          },
        },
        detail: <String, dynamic>{
          'id': 'b1',
          'name': '扁平书',
          'author': '甲',
          'chapters': <Object>[
            <String, dynamic>{
              'title': '第1话',
              'chapterUrl': '/offline-sample/comic/b1/1/',
              'blocks': <Object>[
                <String, dynamic>{'type': 'image', 'src': 'art/03.svg'},
              ],
            },
          ],
        },
      );
      final sample = OfflineSample.tryParse(source);

      expect(sample, isNotNull);
      expect(sample!.replayPathPrefix, _prefix);
      expect(sample.data['books'], isA<List>());
      final info = sample.bookInfo(source, '/offline-sample/comic/b1/');
      expect(info.name, '扁平书');
      expect(info.coverUrl, 'art/03.svg');
      final toc = sample.toc(source, '/offline-sample/comic/b1/');
      expect(toc.chapters.single.url, '/offline-sample/comic/b1/1/');
    });
  });

  group('SourceParser 接入 04 本地回放（拒绝所有请求的 fake client）', () {
    late FakeSourceHttpClient http;
    late FakeRuleEngine engine;
    late SourceParser parser;
    late BookSource source;

    setUp(() {
      http = FakeSourceHttpClient(const <String, Object>{});
      engine = FakeRuleEngine((_) => const RuleResponse());
      parser = SourceParser(ruleEngine: engine, httpClient: http);
      source = _fixtureSource();
    });

    test('search：命中真实书名返回本地结果，空结果不联网', () async {
      final hit = await parser.search(source, _targetName);
      expect(hit, hasLength(1));
      expect(hit.single.name, _targetName);
      expect(hit.single.coverUrl, 'art/09.svg');
      expect(hit.single.bookUrl, _targetBookPath);
      expect(hit.single.origin, 'https://www.tuku.cc/');
      expect(hit.single.originName, source.bookSourceName);

      final miss = await parser.search(source, '不存在的漫画');
      expect(miss, isEmpty);
      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });

    test('parseExploreUrl 保持真实 04 静态 JSON 分类与页模板', () {
      final categories = parser.parseExploreUrl(source);
      expect(categories, hasLength(132));
      final target = categories.firstWhere(
        (c) => c.url == '/comics-region2-tag2-status1-p{{page}}/',
      );
      expect(target.title, '恋爱-日本');
      expect(target.layout.flexBasisPercent, 0.25);
      expect(target.pageUrl(2), '/comics-region2-tag2-status1-p2/');
      expect(http.requests, isEmpty);
    });

    test('exploreBooks：第 1/2 页按实际 categoryResults 顺序返回，越界为空', () async {
      final categories = parser.parseExploreUrl(source);
      final category = categories.firstWhere(
        (c) => c.url == '/comics-region2-tag2-status1-p{{page}}/',
      );

      final page1 = await parser.exploreBooks(source, category);
      expect(page1.map((b) => b.bookUrl).toList(), <String>[
        '/offline-sample/comic/tk-g02-2/',
        '/offline-sample/comic/tk-g02-3/',
        '/offline-sample/comic/tk-g02-4/',
      ]);
      expect(page1.every((b) => b.coverUrl.startsWith('art/')), isTrue);
      expect(page1.every((b) => b.origin == 'https://www.tuku.cc/'), isTrue);

      final page2 = await parser.exploreBooks(source, category, page: 2);
      expect(page2.map((b) => b.bookUrl).toList(), <String>[
        '/offline-sample/comic/tk-g02-5/',
        '/offline-sample/comic/tk-g02-6/',
        _targetBookPath,
      ]);

      final page3 = await parser.exploreBooks(source, category, page: 3);
      expect(page3, isEmpty);
      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });

    test('bookInfo：仅目标书返回真实 detail，不伪造其它详情', () async {
      final info = await parser.bookInfo(source, _targetBookPath);
      expect(info.name, _targetName);
      expect(info.author, '青叶遥（演示）');
      expect(info.status, '连载中');
      expect(info.intro, contains('青梅竹马'));
      expect(info.coverUrl, 'art/09.svg');
      expect(info.bookUrl, _targetBookPath);
      expect(info.tocUrl, _targetBookPath);

      final absolute = await parser.bookInfo(
        source,
        'https://www.tuku.cc$_targetBookPath',
      );
      expect(absolute.name, _targetName);
      expect(absolute.bookUrl, 'https://www.tuku.cc$_targetBookPath');

      final other = await captureParserException(() async {
        await parser.bookInfo(source, '/offline-sample/comic/tk-g02-5/');
      });
      expect(other.kind, ParserErrorKind.emptyResult);
      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });

    test('toc：返回 12 话真实章节与相对回放路径', () async {
      final toc = await parser.toc(source, _targetBookPath);
      expect(toc.chapters, hasLength(12));
      expect(toc.chapters.first.index, 0);
      expect(toc.chapters.first.title, '第1话 一起长大的早晨');
      expect(
        toc.chapters.first.url,
        '/offline-sample/comic/tk-g02-1/chapter-1/',
      );
      expect(toc.chapters.last.index, 11);
      expect(toc.chapters.last.title, '第12话 恋人未满');
      expect(toc.pages, <String>[_targetBookPath]);
      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });

    test('content：第 1/2 话保留图文顺序、相对地址与块元信息', () async {
      const chapter1 = '/offline-sample/comic/tk-g02-1/chapter-1/';
      final result1 = await parser.content(source, chapter1);
      expect(result1.title, '第1话 一起长大的早晨');
      expect(result1.pages, <String>[chapter1]);
      expect(result1.blocks, hasLength(7));
      expect(result1.blocks.first.isText, isTrue);
      expect(result1.blocks.first.text, contains('青梅竹马'));
      expect(result1.blocks[1].isImage, isTrue);
      expect(result1.blocks[1].src, 'art/03.svg');
      expect(result1.blocks[1].source, 'dom-html');
      expect(result1.blocks[1].selector, 'img@html');
      expect(result1.blocks[1].sample, 'S3');
      expect(result1.blocks[1].referer, 'https://www.tuku.cc/');
      expect(result1.blocks.skip(1).map((b) => b.src).toList(), <String>[
        'art/03.svg',
        'art/04.svg',
        'art/05.svg',
        'art/06.svg',
        'art/07.svg',
        'art/08.svg',
      ]);
      expect(result1.blocks[4].encoding, 'base64-data-url');
      expect(
        result1.blocks
            .where((b) => b.isImage)
            .every((b) => !b.src.startsWith('http')),
        isTrue,
      );
      expect(result1.content, contains('青梅竹马'));

      const chapter2 = '/offline-sample/comic/tk-g02-1/chapter-2/';
      final result2 = await parser.content(source, chapter2);
      expect(result2.blocks, hasLength(3));
      expect(result2.blocks.map((b) => b.src).toList(), <String>[
        'art/09.svg',
        'art/10.svg',
        'art/11.svg',
      ]);
      expect(result2.content, isEmpty);
      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });

    test('content：variants 空章与破损图块来自本地数据，不联网', () async {
      const emptyUrl = '/offline-sample/comic/tk-g02-1/chapter-13/';
      final empty = await parser.content(source, emptyUrl);
      expect(empty.title, '第13话 休刊号（空章·演示）');
      expect(empty.blocks, isEmpty);
      expect(empty.content, isEmpty);

      const brokenUrl = '/offline-sample/comic/tk-g02-1/chapter-14/';
      final broken = await parser.content(source, brokenUrl);
      expect(broken.blocks, hasLength(3));
      expect(broken.blocks[1].isImage, isTrue);
      expect(broken.blocks[1].src, 'art/99-missing.svg');
      expect(broken.blocks[1].intendedError, isTrue);
      expect(broken.blocks[1].note, isNotEmpty);
      expect(broken.blocks[2].src, 'art/04.svg');
      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });

    test('同址普通源与仅注释源正常委派网络，不获得离线样例', () async {
      final ordinary = _ordinarySameSiteSource();
      final http2 = FakeSourceHttpClient(<String, Object>{
        'https://www.tuku.cc/search?title=${Uri.encodeComponent(_targetName)}': '<div class="result"><h3><a href="/book/real/">真实源结果</a></h3></div>',
      });
      final engine2 = FakeRuleEngine(
        keyedRules(<String, Object>{
          '.result': one('1'),
          'h3@text': one('真实源结果'),
          'h3@href': one('/book/real/'),
        }),
      );
      final parser2 = SourceParser(ruleEngine: engine2, httpClient: http2);

      final result = await parser2.search(ordinary, _targetName);
      expect(http2.requests, hasLength(1));
      expect(result, hasLength(1));
      expect(result.single.name, '真实源结果');
      expect(result.single.bookUrl, 'https://www.tuku.cc/book/real/');

      // 仅注释提到 marker 的真实同址源同样不会触发本地回放。
      final commentSource = _fixtureSource(
        includeSample: false,
        mutate: (json) {
          json['searchUrl'] = 'https://www.tuku.cc/search?title={{key}}';
          json['bookSourceComment'] =
              '注释只提到 TUKU-OFFLINE-SAMPLE-v1 /offline-sample/ replayPathPrefix';
          json['ruleSearch'] = <String, dynamic>{
            'bookList': '.result',
            'name': 'h3@text',
            'bookUrl': 'h3@href',
          };
        },
      );
      final http3 = FakeSourceHttpClient(<String, Object>{
        'https://www.tuku.cc/search?title=${Uri.encodeComponent(_targetName)}': '<div class="result"><h3><a href="/book/comment/">注释源真实结果</a></h3></div>',
      });
      final parser3 = SourceParser(
        ruleEngine: FakeRuleEngine(
          keyedRules(<String, Object>{
            '.result': one('1'),
            'h3@text': one('注释源真实结果'),
            'h3@href': one('/book/comment/'),
          }),
        ),
        httpClient: http3,
      );
      final commentResult = await parser3.search(commentSource, _targetName);
      expect(commentResult, hasLength(1));
      expect(commentResult.single.name, '注释源真实结果');
      expect(http3.requests, hasLength(1));
      expect(
        http2.requests.every((r) => r.url.startsWith('https://www.tuku.cc/')),
        isTrue,
      );
    });

    test('越出回放前缀、损坏数据与缺失数据均抛明确 ParserException 且不联网', () async {
      final outsideInfo = await captureParserException(() async {
        await parser.bookInfo(source, 'https://www.tuku.cc/comic/tk-g02-1/');
      });
      expect(outsideInfo.kind, ParserErrorKind.invalidFormat);

      final outsideToc = await captureParserException(() async {
        await parser.toc(
          source,
          'https://evil.example/offline-sample/comic/tk-g02-1/',
        );
      });
      expect(outsideToc.kind, ParserErrorKind.invalidFormat);

      final outsideContent = await captureParserException(() async {
        await parser.content(source, 'https://www.tuku.cc/chapter/1');
      });
      expect(outsideContent.kind, ParserErrorKind.invalidFormat);

      final missingChapter = await captureParserException(() async {
        await parser.content(
          source,
          '/offline-sample/comic/tk-g02-1/chapter-99/',
        );
      });
      expect(missingChapter.kind, ParserErrorKind.emptyResult);

      final brokenChapters = _fixtureSource(
        mutate: (json) {
          final data = Map<String, dynamic>.from(json['offlineSample'] as Map);
          final detail = Map<String, dynamic>.from(data['detail'] as Map);
          detail['chapters'] = 'broken';
          data['detail'] = detail;
          json['offlineSample'] = data;
        },
      );
      final brokenInfo = await parser.bookInfo(brokenChapters, _targetBookPath);
      expect(brokenInfo.name, _targetName);
      final brokenToc = await captureParserException(() async {
        await parser.toc(brokenChapters, _targetBookPath);
      });
      expect(brokenToc.kind, ParserErrorKind.invalidFormat);

      final brokenBlocks = _fixtureSource(
        mutate: (json) {
          final data = Map<String, dynamic>.from(json['offlineSample'] as Map);
          final detail = Map<String, dynamic>.from(data['detail'] as Map);
          final chapters = List<dynamic>.from(detail['chapters'] as List);
          final first = Map<String, dynamic>.from(chapters.first as Map);
          first['blocks'] = 'broken';
          chapters[0] = first;
          detail['chapters'] = chapters;
          data['detail'] = detail;
          json['offlineSample'] = data;
        },
      );
      final brokenContent = await captureParserException(() async {
        await parser.content(
          brokenBlocks,
          '/offline-sample/comic/tk-g02-1/chapter-1/',
        );
      });
      expect(brokenContent.kind, ParserErrorKind.invalidFormat);

      final noDetail = _fixtureSource(
        mutate: (json) {
          final data = Map<String, dynamic>.from(json['offlineSample'] as Map);
          data.remove('detail');
          json['offlineSample'] = data;
        },
      );
      final missingDetail = await captureParserException(() async {
        await parser.bookInfo(noDetail, _targetBookPath);
      });
      expect(missingDetail.kind, ParserErrorKind.emptyResult);

      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });
  });
}
