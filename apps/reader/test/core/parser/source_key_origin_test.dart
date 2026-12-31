import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/offline_sample.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _sameUrl = 'https://same.test';
const String _keyA = 'legado-internal://same.test/a';
const String _keyB = 'legado-internal://same.test/b';
const String _replayPrefix = '/offline-sample/';

BookSource _networkSource({required String name, String? sourceKey}) {
  final source = BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': _sameUrl,
    'bookSourceName': name,
    'searchUrl': '$_sameUrl/search?q={{key}}&page={{page}}',
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'author': '.author@text',
      'bookUrl': 'h3@href',
    },
  });
  return sourceKey == null ? source : source.copyWith(sourceKey: sourceKey);
}

BookSource _offlineSource({
  required String name,
  String? sourceKey,
  bool withSample = true,
}) {
  final source = BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': _sameUrl,
    'bookSourceName': name,
    'searchUrl': 'search?title={{key}}',
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'bookUrl': 'h3@href',
      'checkKeyWord': '目标书',
    },
    if (withSample) ...<String, dynamic>{
      'offlineSample': true,
      'sampleMarker': OfflineSample.supportedMarker,
      'replayPathPrefix': _replayPrefix,
      'search': <String, dynamic>{
        'checkKeyWord': '目标书',
        'cases': <Object>[
          <String, dynamic>{
            'match': 'checkKeyWord-hit',
            'results': <Object>[
              <String, dynamic>{
                'name': '目标书',
                'author': '作者乙',
                'bookUrl': '/offline-sample/comic/b1/',
              },
            ],
          },
        ],
      },
    },
  });
  return sourceKey == null ? source : source.copyWith(sourceKey: sourceKey);
}

void main() {
  group('同址异名书源 origin 使用 sourceKey', () {
    test('两条同 bookSourceUrl 来源独立解析并以不同 origin 聚合', () async {
      final sourceA = _networkSource(name: '同址源A', sourceKey: _keyA);
      final sourceB = _networkSource(name: '同址源B', sourceKey: _keyB);
      expect(sourceA.bookSourceUrl, _sameUrl);
      expect(sourceB.bookSourceUrl, _sameUrl);

      const requestUrl = '$_sameUrl/search?q=%E7%A4%BA%E4%BE%8B&page=1';
      final http = FakeSourceHttpClient(<String, Object>{
        requestUrl: '<html><body><div class="result">item</div></body></html>',
      });
      final engine = FakeRuleEngine(
        keyedRules(<String, Object>{
          '.result': <String>['item'],
          'h3@text': '同名书',
          '.author@text': '作者甲',
          'h3@href': '/book/1',
        }),
      );
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final booksA = await parser.search(sourceA, '示例');
      final booksB = await parser.search(sourceB, '示例');

      // 请求地址仍使用真实 bookSourceUrl；规则上下文携带内部唯一键，便于同址异名隔离。
      expect(http.requests.map((r) => r.url).toList(), <String>[
        requestUrl,
        requestUrl,
      ]);
      expect(
        engine.requestsFor('.result').map((r) => r.context.sourceKey).toSet(),
        <String>{_keyA, _keyB},
      );
      expect(
        engine.requestsFor('.result').map((r) => r.context.sourceUrl).toSet(),
        <String>{_sameUrl},
      );

      expect(booksA.single.origin, _keyA);
      expect(booksA.single.originName, '同址源A');
      expect(booksB.single.origin, _keyB);
      expect(booksB.single.originName, '同址源B');

      final groups = mergeSearchResults(<SearchBook>[...booksA, ...booksB]);
      expect(groups, hasLength(1));
      expect(groups.single.sourceCount, 2);
      expect(groups.single.origins, <String>[_keyA, _keyB]);
      expect(groups.single.originNames, <String>['同址源A', '同址源B']);
    });

    test('同 sourceKey 的条目在归并分组内仍按来源去重', () {
      final groups = mergeSearchResults(<SearchBook>[
        const SearchBook(
          name: '同名书',
          author: '作者甲',
          bookUrl: '/book/1',
          origin: _keyA,
          originName: '同址源A',
        ),
        const SearchBook(
          name: '同名书',
          author: '作者甲',
          bookUrl: '/book/2',
          origin: _keyA,
          originName: '同址源A',
        ),
        const SearchBook(
          name: '同名书',
          author: '作者甲',
          bookUrl: '/book/3',
          origin: _keyB,
          originName: '同址源B',
        ),
      ]);

      expect(groups, hasLength(1));
      expect(groups.single.sourceCount, 2);
      expect(groups.single.origins, <String>[_keyA, _keyB]);
    });

    test('离线回放 origin 用 sourceKey，基地址校验仍用真实 bookSourceUrl', () async {
      final source = _offlineSource(name: '离线同址源', sourceKey: _keyB);
      final sample = OfflineSample.tryParse(source);
      expect(sample, isNotNull);

      // 离线回放基地址与同源校验保持 ordinary URL 语义，不混入内部键。
      expect(sample!.sourceUrl, _sameUrl);
      expect(sample.containsPath('$_sameUrl/offline-sample/comic/b1/'), isTrue);
      expect(sample.containsPath('$_keyB/offline-sample/comic/b1/'), isFalse);

      final http = FakeSourceHttpClient(const <String, Object>{});
      final engine = FakeRuleEngine((_) => const RuleResponse());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final books = await parser.search(source, '目标书');
      expect(books, hasLength(1));
      expect(books.single.origin, _keyB);
      expect(books.single.originName, '离线同址源');
      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });

    test('同址另一条普通源不会被离线回放样本误识别', () {
      final offline = _offlineSource(name: '离线同址源', sourceKey: _keyB);
      final ordinary = _offlineSource(
        name: '同址普通源',
        sourceKey: _keyA,
        withSample: false,
      );

      expect(OfflineSample.tryParse(offline), isNotNull);
      expect(OfflineSample.tryParse(ordinary), isNull);
      expect(ordinary.bookSourceUrl, _sameUrl);
    });
  });
}
