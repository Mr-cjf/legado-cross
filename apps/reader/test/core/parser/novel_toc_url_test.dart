import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';

import 'parser_test_support.dart';

const _detail = 'https://example.test/novel/';
const _next = 'https://example.test/novel/index.html';
const _chapter = 'https://example.test/novel/first.html';
const _detailHtml = '''
  <h1>示例小说</h1>
  <article class="entry"><h2><a href="first.html">第一章</a></h2>
    <span class="subtitle">章节说明</span></article>
  <a class="more" href="index.html">后续目录</a>
''';

BookSource _source(String tocUrl, String chapterUrl, {String? nextTocUrl}) =>
    BookSource.fromJson({
      'bookSourceUrl': 'https://example.test',
      'ruleBookInfo': {'name': 'h1@text', 'tocUrl': tocUrl},
      'ruleToc': {
        'chapterList': '.entry',
        'chapterName': 'h2@text',
        'chapterUrl': chapterUrl,
        'nextTocUrl': ?nextTocUrl,
      },
      'ruleContent': {'content': 'main@text'},
    });

void main() {
  test('目录地址中的单独元素选择器不将章节文本用作链接', () async {
    final http = FakeSourceHttpClient({
      _detail: _detailHtml,
      _chapter: '<main>这里是合成章节正文。</main>',
    });
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: http,
    );
    final source = _source('.entry', 'h2@a@href&&class.subtitle');

    final info = await parser.bookInfo(source, _detail);
    expect(info.tocUrl, _detail);
    final toc = await parser.toc(source, info.tocUrl);
    expect(toc.chapters.single.url, _chapter);
    expect((await parser.content(source, _chapter)).content, '这里是合成章节正文。');
  });

  test('显式提取的目录地址和章节地址仍按规则解析', () async {
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({
        _detail: _detailHtml,
        _next: _detailHtml,
      }),
    );
    final source = _source('.more@href', 'h2@a@href');
    final info = await parser.bookInfo(source, _detail);
    expect(info.tocUrl, _next);
    expect(
      (await parser.toc(source, info.tocUrl)).chapters.single.url,
      _chapter,
    );
  });

  test('默认选择器命中的目录地址文本仍按重定向后的详情页解析', () async {
    const requested = 'https://example.test/old';
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({
        requested: const SourceResponse(
          url: _detail,
          statusCode: 200,
          body: '$_detailHtml<span class="address">./index.html</span>',
        ),
      }),
    );

    final info = await parser.bookInfo(
      _source('.address', 'h2@a@href'),
      requested,
    );
    expect(info.tocUrl, _next);
  });

  test('显式目录地址保留无扩展名的相对路径和请求选项', () async {
    const options = ',{"method":"POST","body":"one two"}';
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({
        _detail: '''$_detailHtml<a class="api" href='toc$options'>目录</a>''',
      }),
    );
    final info = await parser.bookInfo(
      _source('.api@href', 'h2@a@href'),
      _detail,
    );
    expect(info.tocUrl, 'https://example.test/novel/toc$options');
  });

  for (final rule in ['@css:.entry h2', '//article/h2']) {
    test('目录地址规则 $rule 命中章节标题时回落到详情页', () async {
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: FakeSourceHttpClient({_detail: _detailHtml}),
      );

      final info = await parser.bookInfo(_source(rule, 'h2@a@href'), _detail);
      expect(info.tocUrl, _detail);
    });
  }

  test('默认目录地址选择器的能力错误仍抛出', () async {
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({_detail: _detailHtml}),
    );

    final error = await captureParserException(
      () => parser.bookInfo(_source('.entry:has(a)', 'h2@a@href'), _detail),
    );
    expect(error.field, 'ruleBookInfo.tocUrl');
    expect(error.outcome, RuleOutcome.capabilityUnsupported);
  });

  test('章节地址无匹配继续返回原来的字段与错误码', () async {
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({_detail: _detailHtml}),
    );
    final error = await captureParserException(
      () => parser.toc(_source('', 'class.subtitle'), _detail),
    );
    expect(error.field, 'ruleToc.chapterUrl');
    expect(error.diagnostic?.code, RuleDiagnosticCode.noMatch);
  });

  test('后续目录页的章节列表无匹配时保留首页章节并标记不完整', () async {
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({
        _detail: _detailHtml,
        _next: '<main>其他页面</main>',
      }),
    );
    final source = _source('.entry', 'h2@a@href', nextTocUrl: '.more@href');

    final info = await parser.bookInfo(source, _detail);
    expect(info.tocUrl, _detail);
    final result = await parser.toc(source, info.tocUrl);
    expect(result.chapters.single.url, _chapter);
    expect(result.pages, [_detail, _next]);
    expect(result.isComplete, isFalse);
    expect(result.diagnostics.single.code, RuleDiagnosticCode.noMatch);
    expect(result.diagnostics.single.ruleField, 'ruleToc.chapterList');
  });

  test('目录首页无匹配仍抛出章节列表错误', () async {
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({_detail: '<main>其他页面</main>'}),
    );
    final error = await captureParserException(
      () => parser.toc(_source('', 'h2@a@href'), _detail),
    );
    expect(error.field, 'ruleToc.chapterList');
    expect(error.outcome, RuleOutcome.noMatch);
  });

  test('详情目录地址及下一页规则的能力错误原样抛出', () async {
    const unsupported = "@js:java.ajax('https://example.test/')";
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({_detail: _detailHtml}),
    );
    final source = _source(unsupported, 'h2@a@href', nextTocUrl: unsupported);
    final detailError = await captureParserException(
      () => parser.bookInfo(source, _detail),
    );
    expect(detailError.field, 'ruleBookInfo.tocUrl');
    expect(detailError.outcome, RuleOutcome.capabilityUnsupported);
    final nextError = await captureParserException(
      () => parser.toc(source, _detail),
    );
    expect(nextError.field, 'ruleToc.nextTocUrl');
    expect(nextError.outcome, RuleOutcome.capabilityUnsupported);
  });

  test('后续目录页的能力错误仍抛出', () async {
    const errorResponse = RuleResponse(
      diagnostics: [
        JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '示例能力不可用',
        ),
      ],
    );
    final parser = SourceParser(
      ruleEngine: FakeRuleEngine((request) {
        if (request.rule == '.entry') {
          return request.context.baseUrl == _detail
              ? one('entry')
              : errorResponse;
        }
        return keyedRules({
          'h2@text': '第一章',
          'h2@a@href': _chapter,
          '.more@href': _next,
        })(request);
      }),
      httpClient: FakeSourceHttpClient({
        _detail: _detailHtml,
        _next: '<main/>',
      }),
    );
    final source = _source('', 'h2@a@href', nextTocUrl: '.more@href');
    final error = await captureParserException(
      () => parser.toc(source, _detail),
    );
    expect(error.field, 'ruleToc.chapterList');
    expect(error.outcome, RuleOutcome.capabilityUnsupported);
  });

  for (final response in <Object>[
    const SourceResponse(url: _next, statusCode: 403, body: ''),
    Exception('示例网络失败'),
  ]) {
    test('后续目录请求失败仍抛出 HTTP 错误（${response.runtimeType}）', () async {
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: FakeSourceHttpClient({
          _detail: _detailHtml,
          _next: response,
        }),
      );
      final source = _source('', 'h2@a@href', nextTocUrl: '.more@href');
      final error = await captureParserException(
        () => parser.toc(source, _detail),
      );
      expect(error.kind, ParserErrorKind.http);
      expect(error.url, _next);
      expect(error.statusCode, response is SourceResponse ? 403 : null);
    });
  }
}
