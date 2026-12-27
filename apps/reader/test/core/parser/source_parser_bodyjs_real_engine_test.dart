import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

/// 把原始 JSON 响应文本转换为 HTML 的 bodyJs 脚本。
///
/// 脚本通过 `result` 读取原始 response text，借助 `JSON.parse` 转换响应，
/// 返回供后续 CSS 规则解析的 HTML 字符串。
const String _jsonToHtmlBodyJs = '''
var data = JSON.parse(result);
'<div class="result"><h3><a href="' + data.href + '">' + data.name + '</a></h3>'
  + '<span class="author">' + data.author + '</span></div>';
''';

const String _jsonToTocBodyJs = '''
var data = JSON.parse(result);
var out = '';
for (var i = 0; i < data.chapters.length; i++) {
  var c = data.chapters[i];
  out += '<li class="chapter"><a href="' + c.url + '">' + c.title + '</a></li>';
}
out;
''';

void main() {
  group('SourceParser bodyJs（真实 JsInterpreterEvaluator 执行）', () {
    test('search：脚本收到原始响应文本并转换为 HTML，再由 CSS 规则解析字段', () async {
      const searchUrl =
          'https://example.test/search?q={{key}}&page={{page}},'
          '{"bodyJs":';
      final url = '$searchUrl${jsonEncode(_jsonToHtmlBodyJs)}}';
      const rawResponse = '{"name":"真实引擎书名","author":"作者甲","href":"/book/1"}';
      const requestUrl = 'https://example.test/search?q=abc&page=1';
      final http = FakeSourceHttpClient(<String, Object>{
        requestUrl: rawResponse,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(
          jsEvaluator: const JsInterpreterEvaluator(),
        ),
        httpClient: http,
        jsEvaluator: const JsInterpreterEvaluator(),
      );
      final source = searchSource(
        searchUrl: url,
        ruleSearch: <String, dynamic>{
          'bookList': '.result',
          'name': 'h3 a@text',
          'author': '.author@text',
          'bookUrl': 'h3 a@href',
        },
      );

      final books = await parser.search(source, 'abc');

      expect(books.single.name, '真实引擎书名');
      expect(books.single.author, '作者甲');
      expect(books.single.bookUrl, 'https://example.test/book/1');
      final request = http.requests.single;
      expect(request.url, requestUrl);
      expect(request.body, isNull);
    });

    test('toc：脚本收到原始响应文本并转换为章节列表，再由 CSS 规则解析', () async {
      const tocUrl =
          'https://example.test/toc,'
          '{"bodyJs":';
      final url = '$tocUrl${jsonEncode(_jsonToTocBodyJs)}}';
      const rawResponse =
          '{"chapters":[{"title":"第一章","url":"/chapter/1"},'
          '{"title":"第二章","url":"/chapter/2"}]}';
      const requestUrl = 'https://example.test/toc';
      final http = FakeSourceHttpClient(<String, Object>{
        requestUrl: rawResponse,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(
          jsEvaluator: const JsInterpreterEvaluator(),
        ),
        httpClient: http,
        jsEvaluator: const JsInterpreterEvaluator(),
      );

      final result = await parser.toc(tocSource(), url);

      expect(result.chapters.map((chapter) => chapter.title).toList(), <String>[
        '第一章',
        '第二章',
      ]);
      expect(result.chapters.map((chapter) => chapter.url).toList(), <String>[
        'https://example.test/chapter/1',
        'https://example.test/chapter/2',
      ]);
      final request = http.requests.single;
      expect(request.url, requestUrl);
      expect(request.body, isNull);
    });
  });
}
