import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';

import 'parser_test_support.dart';

void main() {
  const requestedDetail = 'https://example.test/old/book';
  const finalDetail = 'https://example.test/books/one/detail?view=all';
  const catalogLink = 'https://example.test/books/one/toc';
  const finalCatalog = 'https://example.test/books/one/parts/index';
  const detailHtml = '''
<section class="details">
  <h1>示例书</h1>
  <a class="toc" href="toc">章节列表</a>
  <div class="chapter"><a href="first">第一章</a></div>
</section>
''';
  const separateCatalog = '<div class="chapter"><a href="first">第一章</a></div>';

  for (final (rule, expectedCatalog, catalogPage, expectedChapter) in [
    (
      '.chapter',
      finalDetail,
      finalDetail,
      'https://example.test/books/one/first',
    ),
    (
      'a.toc@href',
      catalogLink,
      finalCatalog,
      'https://example.test/books/one/parts/first',
    ),
  ]) {
    test('详情规则 $rule 经重定向读取同一本书的目录和正文', () async {
      final source = BookSource.fromJson({
        'bookSourceUrl': testSourceUrl,
        'bookSourceName': '合成书源',
        'ruleBookInfo': {'init': '.details', 'name': 'h1@text', 'tocUrl': rule},
        'ruleToc': {
          'chapterList': '.chapter',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {'content': '#body@text'},
      });
      final http = FakeSourceHttpClient({
        requestedDetail: const SourceResponse(
          url: finalDetail,
          statusCode: 200,
          body: detailHtml,
        ),
        finalDetail: detailHtml,
        catalogLink: const SourceResponse(
          url: finalCatalog,
          statusCode: 200,
          body: separateCatalog,
        ),
        expectedChapter: '<article id="body">合成正文</article>',
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final detail = await parser.bookInfo(source, requestedDetail);
      expect(detail.bookUrl, finalDetail);
      expect(detail.tocUrl, expectedCatalog);

      final toc = await parser.toc(source, detail.tocUrl);
      expect(toc.pages, [catalogPage]);
      expect(toc.chapters.single.title, '第一章');
      expect(toc.chapters.single.url, expectedChapter);

      final content = await parser.content(source, toc.chapters.single.url);
      expect(content.content, contains('合成正文'));
      expect(http.requests.map((request) => request.url), [
        requestedDetail,
        expectedCatalog,
        expectedChapter,
      ]);
    });
  }
}
