import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

/// 全合成虚构 HTML：无文本的图片卡片，属性只挂在条目根元素上。
const String _cardListHtml = '''
<html><body>
<div class="book-card" title="星海-初章" href="/book/1"><img data-card-cover="/covers/starlight.webp"></div>
<div class="book-card" title="晨光-末章" href="/book/2"><img data-card-cover="/covers/daybreak.webp"></div>
</body></html>
''';

const String _namedCardHtml =
    '<html><body><div class="book-card"><span class="book-title">星海-初章</span></div>'
    '<div class="book-card"><span class="book-title">晨光-末章</span></div>'
    '</body></html>';

void main() {
  final engine = DefaultRuleEngine();

  Future<RuleResponse> run(
    String rule, {
    Object? content = _cardListHtml,
    RuleResultMode mode = RuleResultMode.all,
    RuleContext context = const RuleContext(),
  }) {
    return engine.evaluate(
      RuleRequest(rule: rule, content: content, mode: mode, context: context),
    );
  }

  group('CSS 默认规则：容器上下文保留元素 outerHtml', () {
    test('无文本条目：普通 all 文本取值为空，容器上下文返回全部元素 HTML', () async {
      final plain = await run('class.book-card');
      expect(plain.values, isEmpty);

      final kept = await run(
        'class.book-card',
        context: const RuleContext(cssElementAsHtml: true),
      );
      expect(kept.values, hasLength(2));
      expect(kept.values.first, contains('class="book-card"'));
      expect(
        kept.values.first,
        contains('data-card-cover="/covers/starlight.webp"'),
      );
      expect(kept.values.first, contains('title="星海-初章"'));
    });

    test('显式 @text 仍取文本，@outerHtml 与显式属性不受影响', () async {
      expect(
        (await run(
          'class.book-card@text',
          context: const RuleContext(cssElementAsHtml: true),
        )).values,
        isEmpty,
      );
      expect(
        (await run(
          'class.book-card@outerHtml',
          context: const RuleContext(cssElementAsHtml: true),
        )).values,
        hasLength(2),
      );
      expect((await run('@css:.book-card@title')).values, <String>[
        '星海-初章',
        '晨光-末章',
      ]);
      expect(
        (await run(
          '@css:.book-card',
          context: const RuleContext(cssElementAsHtml: true),
        )).values,
        hasLength(2),
      );
    });

    test('标量字段上下文不保留元素：普通取文本行为不变', () async {
      final res = await run('class.book-card', mode: RuleResultMode.first);
      expect(res.values, isEmpty, reason: '无文本条目默认文本为空');
      final named = await run(
        'class.book-card',
        content: _namedCardHtml,
        context: const RuleContext(),
      );
      expect(named.values, <String>['星海-初章', '晨光-末章']);
    });
  });

  group('CSS 默认规则：条目根属性', () {
    test('单段 title / href 在条目根上下文读根元素属性', () async {
      final kept = await run(
        'class.book-card',
        context: const RuleContext(cssElementAsHtml: true),
      );
      final item = kept.values.first;
      final ctx = const RuleContext(rootElementAttributes: true);
      expect(
        (await run(
          'title',
          content: item,
          mode: RuleResultMode.first,
          context: ctx,
        )).values,
        <String>['星海-初章'],
      );
      expect(
        (await run(
          'href',
          content: item,
          mode: RuleResultMode.first,
          context: ctx,
        )).values,
        <String>['/book/1'],
      );
      expect(
        (await run(
          'tag.img@data-card-cover',
          content: item,
          context: ctx,
        )).values,
        <String>['/covers/starlight.webp'],
      );
    });

    test('未开启条目根上下文时不改变原有选择器语义', () async {
      final kept = await run(
        'class.book-card',
        context: const RuleContext(cssElementAsHtml: true),
      );
      expect(
        (await run(
          'title',
          content: kept.values.first,
          mode: RuleResultMode.first,
        )).values,
        isEmpty,
      );
    });
  });

  group('SourceParser：CSS 默认规则列表上下文', () {
    test('发现 bookList（无文本条目）经根属性取 name/bookUrl/coverUrl', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/list/1.html': _cardListHtml,
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = exploreSource(
        ruleExplore: <String, dynamic>{
          'bookList': 'class.book-card',
          'name': 'title',
          'bookUrl': 'href',
          'coverUrl': 'tag.img@data-card-cover',
        },
      );
      final books = await parser.exploreBooks(
        source,
        const ExploreCategory(title: '分类', url: '/list/{{page}}.html'),
      );
      expect(books, hasLength(2));
      expect(books[0].name, '星海-初章');
      expect(books[0].bookUrl, 'https://example.test/book/1');
      expect(books[0].coverUrl, 'https://example.test/covers/starlight.webp');
      expect(books[1].name, '晨光-末章');
      expect(books[1].bookUrl, 'https://example.test/book/2');
    });

    test('详情 init 为 CSS 默认容器时保留 DOM 上下文供子规则解析', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/book/1': _cardListHtml,
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = bookInfoSource(
        ruleBookInfo: <String, dynamic>{
          'init': 'class.book-card',
          'name': 'title',
          'coverUrl': 'tag.img@data-card-cover',
        },
      );
      final info = await parser.bookInfo(source, 'https://example.test/book/1');
      expect(info.name, '星海-初章');
      expect(info.coverUrl, 'https://example.test/covers/starlight.webp');
    });

    test('目录 chapterList 为 CSS 默认容器时保留 DOM 上下文', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/toc': _cardListHtml,
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = tocSource(
        ruleToc: <String, dynamic>{
          'chapterList': 'class.book-card',
          'chapterName': 'title',
          'chapterUrl': 'href',
        },
      );
      final result = await parser.toc(source, 'https://example.test/toc');
      expect(result.chapters, hasLength(2));
      expect(result.chapters[0].title, '星海-初章');
      expect(result.chapters[0].url, 'https://example.test/book/1');
    });
  });
}
