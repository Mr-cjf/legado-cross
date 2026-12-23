import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/services/services.dart';

import '../parser/parser_test_support.dart';

BookSource _source() => BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': testSourceUrl,
  'bookSourceName': '集成源',
  'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
  'ruleSearch': <String, dynamic>{
    'bookList': '.result',
    'name': 'h3@text',
    'bookUrl': 'h3@href',
  },
});

void main() {
  test('createDefaultAppServices 组装全部默认服务', () async {
    final services = createDefaultAppServices();
    addTearDown(services.close);

    expect(services.repository, isNotNull);
    expect(services.validator, isNotNull);
    expect(services.ruleEngine, isNotNull);
    expect(services.cookieStore, isNotNull);
    expect(services.httpLogStore, isNotNull);
    expect(services.httpClient, isA<LoggingSourceHttpClient>());
    expect(services.parser, isNotNull);
    expect(services.debugger, isNotNull);
    expect(services.checker, isNotNull);
    expect(await services.repository.getAll(), isEmpty);
  });

  test('可传入配置、初始书源与注入的 HTTP 客户端 / 规则引擎', () async {
    final http = FakeSourceHttpClient(<String, Object>{
      'https://example.test/search?q=abc&page=1': '<html>search</html>',
    });
    final engine = FakeRuleEngine(
      keyedRules(<String, Object>{
        '.result': <String>['item-1'],
        'h3@text': '集成书籍',
        'h3@href': '/book/1',
      }),
    );
    final services = createDefaultAppServices(
      config: const AppServicesConfig(
        httpLogCapacity: 5,
        httpLogRecording: true,
        checkerSearchKeyword: 'abc',
      ),
      initialSources: <BookSource>[_source()],
      innerHttpClient: http,
      ruleEngine: engine,
    );
    addTearDown(services.close);

    expect(services.httpLogStore.maxEntries, 5);
    expect(services.httpLogStore.recording, isTrue);
    final source = await services.repository.getByUrl(testSourceUrl);
    expect(source, isNotNull);

    final books = await services.parser.search(source!, 'abc');
    expect(books.single.name, '集成书籍');
    expect(services.httpLogStore.length, 1);

    final debug = await services.debugger.run(
      bookSourceUrl: testSourceUrl,
      key: 'abc',
    );
    expect(debug.state, SourceDebugger.stateDone);
    expect(debug.text, contains('集成书籍'));

    final report = await services.checker.check(<String>[testSourceUrl]);
    expect(report.passed.single.bookSourceUrl, testSourceUrl);

    expect(services.httpLogStore.length, 3);
    expect(
      services.httpLogStore.list().first.url,
      'https://example.test/search?q=abc&page=1',
    );
  });

  test('httpLogRecording=false 时装饰器不记录日志', () async {
    final http = FakeSourceHttpClient(<String, Object>{});
    final services = createDefaultAppServices(
      config: const AppServicesConfig(httpLogRecording: false),
      innerHttpClient: http,
    );
    addTearDown(services.close);

    await services.httpClient.send(
      const SourceRequest(url: 'https://example.test/x'),
    );
    expect(services.httpLogStore.length, 0);
  });
}
