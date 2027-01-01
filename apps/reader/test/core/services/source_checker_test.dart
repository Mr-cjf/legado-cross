import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/impl/in_memory_book_source_repository.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/parser/verify_search_keywords.dart';
import 'package:legado_cross/core/services/services.dart';

import '../parser/parser_test_support.dart';

class _RoutingHttpClient implements SourceHttpClient {
  _RoutingHttpClient(this.handler);

  final Future<SourceResponse> Function(SourceRequest request) handler;
  final List<SourceRequest> requests = <SourceRequest>[];
  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) {
    requests.add(request);
    return handler(request);
  }

  @override
  void close() {
    closed = true;
  }
}

SourceResponse _ok(String url) =>
    SourceResponse(url: url, statusCode: 200, body: '<html>ok</html>');

BookSource _source(
  String url, {
  String? searchUrl,
  String? exploreUrl,
  String? mainJs,
}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': url,
    'bookSourceName': '源-$url',
    'searchUrl': ?searchUrl,
    'ruleSearch': ?(searchUrl == null
        ? null
        : <String, dynamic>{
            'bookList': '.result',
            'name': 'h3@text',
            'bookUrl': 'h3@href',
          }),
    'exploreUrl': ?exploreUrl,
    'ruleExplore': ?(exploreUrl == null
        ? null
        : <String, dynamic>{
            'bookList': '.item',
            'name': '.name@text',
            'bookUrl': '.link@href',
          }),
    'mainJs': ?mainJs,
  });
}

RuleHandler _engineHandler() => keyedRules(<String, Object>{
  '.result': <String>['item-1'],
  'h3@text': '测试书',
  'h3@href': '/book/1',
  '.item': <String>['item-1'],
  '.name@text': '发现书',
  '.link@href': '/book/2',
});

Future<SourceResponse> _handler(SourceRequest request) async {
  final uri = Uri.parse(request.url);
  switch (uri.host) {
    case 'pass.test':
      return _ok(request.url);
    case 'explore.test':
      if (uri.path.startsWith('/list')) return _ok(request.url);
      return SourceResponse(
        url: request.url,
        statusCode: 404,
        body: 'not found',
      );
    case 'fail.test':
      return SourceResponse(
        url: request.url,
        statusCode: 404,
        body: 'not found',
      );
    case 'risk.test':
      return SourceResponse(
        url: request.url,
        statusCode: 403,
        body: 'forbidden',
      );
    case 'timeout.test':
      return Completer<SourceResponse>().future;
    default:
      return SourceResponse(
        url: request.url,
        statusCode: 404,
        body: 'not found',
      );
  }
}

void main() {
  test('四段汇总：失败 / 通过 / 无法校验 / 未完成', () async {
    final sources = <BookSource>[
      _source(
        'https://pass.test',
        searchUrl: 'https://pass.test/search?q={{key}}&page={{page}}',
      ),
      _source(
        'https://explore.test',
        searchUrl: 'https://explore.test/search?q={{key}}',
        exploreUrl: '[{"title":"分类","url":"/list/1.html"}]',
      ),
      _source(
        'https://fail.test',
        searchUrl: 'https://fail.test/search?q={{key}}',
      ),
      _source('https://plain.test'),
      _source('https://js.test', mainJs: 'function search() {}'),
      _source(
        'https://timeout.test',
        searchUrl: 'https://timeout.test/search?q={{key}}',
      ),
    ];
    final repository = InMemoryBookSourceRepository(initialSources: sources);
    final parser = SourceParser(
      ruleEngine: FakeRuleEngine(_engineHandler()),
      httpClient: _RoutingHttpClient(_handler),
    );
    final checker = SourceChecker(
      repository: repository,
      parser: parser,
      // 单源超时只用于把 timeout.test（请求永不返回）判成「未完成」；给足
      // 余量，避免 pass.test / explore.test 在负载高时被极紧的预算误判为超时。
      perSourceTimeout: const Duration(milliseconds: 500),
      searchKeyword: 'abc',
    );

    final report = await checker.check(<String>[
      'https://pass.test',
      'https://explore.test',
      'https://fail.test',
      'https://plain.test',
      'https://js.test',
      'https://missing.test',
      'https://timeout.test',
    ]);

    expect(report.passed.map((o) => o.bookSourceUrl).toSet(), <String>{
      'https://pass.test',
      'https://explore.test',
    });
    expect(report.failed.map((o) => o.bookSourceUrl).toSet(), <String>{
      'https://fail.test',
    });
    expect(report.unverifiable.map((o) => o.bookSourceUrl).toSet(), <String>{
      'https://plain.test',
      'https://js.test',
      'https://missing.test',
    });
    expect(report.unfinished.map((o) => o.bookSourceUrl).toSet(), <String>{
      'https://timeout.test',
    });

    final text = report.summaryText;
    expect(text, contains('失败（1）：'));
    expect(text, contains('通过（2）：'));
    expect(text, contains('无法校验（3）：'));
    expect(text, contains('未完成（1）：'));
    expect(text, contains('- https://fail.test：搜索校验失败'));
    expect(text, contains('- https://pass.test'));
    expect(text, contains('- https://explore.test'));
    expect(text, contains('- https://plain.test：未配置搜索或发现地址，无法校验'));
    expect(text, contains('- https://js.test：纯 JS 书源暂不支持校验'));
    expect(text, contains('- https://missing.test：书源不存在'));
    expect(text, contains('- https://timeout.test：搜索校验超时'));
  });

  test('超过 maxUrls 的地址归入未完成', () async {
    final repository = InMemoryBookSourceRepository(
      initialSources: <BookSource>[
        _source(
          'https://pass.test',
          searchUrl: 'https://pass.test/search?q={{key}}',
        ),
      ],
    );
    final parser = SourceParser(
      ruleEngine: FakeRuleEngine(_engineHandler()),
      httpClient: _RoutingHttpClient(_handler),
    );
    final checker = SourceChecker(
      repository: repository,
      parser: parser,
      maxUrls: 1,
      searchKeyword: 'abc',
    );

    final report = await checker.check(<String>[
      'https://pass.test',
      'https://overflow1.test',
      'https://overflow2.test',
    ]);

    expect(report.passed, hasLength(1));
    expect(
      report.unfinished.map((o) => o.bookSourceUrl).toList(),
      <String>['https://overflow1.test', 'https://overflow2.test'],
    );
    for (final outcome in report.unfinished) {
      expect(outcome.reason, contains('超过单次校验上限'));
    }
  });

  test('check 通过 onOutcome / onLog 报告进度，isCancelled 标记未完成', () async {
    final repository = InMemoryBookSourceRepository(
      initialSources: <BookSource>[
        _source(
          'https://pass.test',
          searchUrl: 'https://pass.test/search?q={{key}}',
        ),
      ],
    );
    final parser = SourceParser(
      ruleEngine: FakeRuleEngine(_engineHandler()),
      httpClient: _RoutingHttpClient(_handler),
    );
    final checker = SourceChecker(
      repository: repository,
      parser: parser,
      searchKeyword: 'abc',
    );

    final outcomes = <SourceCheckOutcome>[];
    final lines = <String>[];
    final report = await checker.check(
      <String>['https://pass.test', 'https://pass.test'],
      onOutcome: outcomes.add,
      onLog: lines.add,
      isCancelled: () => outcomes.isNotEmpty,
    );

    expect(outcomes, hasLength(2));
    expect(outcomes.first.status, SourceCheckStatus.passed);
    expect(outcomes.last.status, SourceCheckStatus.unfinished);
    expect(outcomes.last.reason, '校验已取消');
    expect(lines.first, contains('https://pass.test -> 通过'));
    expect(lines.last, contains('未完成：校验已取消'));
    expect(report.unfinished, hasLength(1));
  });

  test('风控状态码在失败原因中标注（风控：403）', () async {
    final repository = InMemoryBookSourceRepository(
      initialSources: <BookSource>[
        _source(
          'https://risk.test',
          searchUrl: 'https://risk.test/search?q={{key}}',
        ),
      ],
    );
    final parser = SourceParser(
      ruleEngine: FakeRuleEngine(_engineHandler()),
      httpClient: _RoutingHttpClient(_handler),
    );
    final checker = SourceChecker(
      repository: repository,
      parser: parser,
      searchKeyword: 'abc',
    );

    final report = await checker.check(<String>['https://risk.test']);

    expect(report.failed, hasLength(1));
    expect(report.failed.single.reason, contains('HTTP 状态码 403（风控：403）'));
    expect(
      report.summaryText,
      contains('- https://risk.test：搜索校验失败: HTTP 状态码 403（风控：403）'),
    );
  });

  test('未显式配置搜索关键词时从词表取词并在请求中使用', () async {
    final client = _RoutingHttpClient(_handler);
    final parser = SourceParser(
      ruleEngine: FakeRuleEngine(_engineHandler()),
      httpClient: client,
    );
    final checker = SourceChecker(
      repository: InMemoryBookSourceRepository(
        initialSources: <BookSource>[
          _source(
            'https://pass.test',
            searchUrl: 'https://pass.test/search?q={{key}}&page={{page}}',
          ),
        ],
      ),
      parser: parser,
    );

    expect(kVerifySearchKeywords, contains(checker.searchKeyword));

    final report = await checker.check(<String>['https://pass.test']);
    expect(report.passed, hasLength(1));
    final uri = Uri.parse(client.requests.single.url);
    expect(uri.queryParameters['q'], checker.searchKeyword);
  });
}
