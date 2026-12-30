import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

/// 两个列表容器：容器 a 3 项、容器 b 2 项（对齐 Icu 小说/漫画双容器场景）。
const String _multiContainerHtml = '''
<html><body>
<div class="container-a">
  <div class="grid-item"><a class="name" href="/book/a1">A1</a></div>
  <div class="grid-item"><a class="name" href="/book/a2">A2</a></div>
  <div class="grid-item"><a class="name" href="/book/a3">A3</a></div>
</div>
<div class="container-b">
  <div class="grid-item"><a class="name" href="/book/b1">B1</a></div>
  <div class="grid-item"><a class="name" href="/book/b2">B2</a></div>
</div>
</body></html>
''';

void main() {
  test('搜索 bookList 的 && 双容器按分支顺序追加（3+2 → 5 条）', () async {
    const url = 'https://example.test/search?q=key&page=1';
    final http = FakeSourceHttpClient(<String, Object>{
      url: _multiContainerHtml,
    });
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: http,
    );
    final source = searchSource(
      searchUrl: 'https://example.test/search?q={{key}}&page={{page}}',
      ruleSearch: <String, dynamic>{
        'bookList': '.container-a .grid-item&&.container-b .grid-item',
        'name': '.name@text',
        'bookUrl': '.name@href',
      },
    );

    final books = await parser.search(source, 'key');

    expect(books.map((b) => b.name).toList(), <String>[
      'A1',
      'A2',
      'A3',
      'B1',
      'B2',
    ]);
    expect(books.map((b) => b.bookUrl).toList(), <String>[
      'https://example.test/book/a1',
      'https://example.test/book/a2',
      'https://example.test/book/a3',
      'https://example.test/book/b1',
      'https://example.test/book/b2',
    ]);
  });
}
