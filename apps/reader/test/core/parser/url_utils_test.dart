import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/parser.dart';

void main() {
  group('expandUrlTemplate', () {
    test('展开 {{key}}（URL 编码）与 {{page}}', () {
      final url = expandUrlTemplate(
        'https://example.test/search?q={{key}}&page={{page}}',
        key: '示例 书',
        page: 2,
      );
      expect(
        url,
        'https://example.test/search?q=%E7%A4%BA%E4%BE%8B%20%E4%B9%A6&page=2',
      );
    });

    test('支持模板内空白写法 {{ page }}', () {
      expect(
        expandUrlTemplate('https://example.test/list/{{ page }}.html', page: 3),
        'https://example.test/list/3.html',
      );
    });

    test('未提供的占位符保持原样', () {
      expect(
        expandUrlTemplate('https://example.test/s?q={{key}}', key: 'abc'),
        'https://example.test/s?q=abc',
      );
      expect(
        expandUrlTemplate('https://example.test/s?page={{page}}'),
        'https://example.test/s?page={{page}}',
      );
    });

    test('encodeKey=false 时原样替换关键词', () {
      expect(
        expandUrlTemplate(
          'https://example.test/s?q={{key}}',
          key: 'a/b',
          encodeKey: false,
        ),
        'https://example.test/s?q=a/b',
      );
    });
  });

  group('resolveUrl', () {
    const base = 'https://example.test/search?q=1';

    test('绝对地址原样返回', () {
      expect(
        resolveUrl(base, 'https://other.example.test/book/2'),
        'https://other.example.test/book/2',
      );
      expect(
        resolveUrl(base, 'http://other.example.test/book/2'),
        'http://other.example.test/book/2',
      );
    });

    test('根相对路径按源站解析', () {
      expect(resolveUrl(base, '/book/1'), 'https://example.test/book/1');
    });

    test('相对路径按当前目录解析', () {
      expect(
        resolveUrl('https://example.test/book/detail', 'chapter/1'),
        'https://example.test/book/chapter/1',
      );
      expect(
        resolveUrl('https://example.test/book/detail', '../cover/1.jpg'),
        'https://example.test/cover/1.jpg',
      );
    });

    test('协议相对地址补齐协议', () {
      expect(
        resolveUrl(base, '//cdn.example.test/1.jpg'),
        'https://cdn.example.test/1.jpg',
      );
    });

    test('空引用返回 baseUrl', () {
      expect(resolveUrl(base, '   '), base);
    });

    test('baseUrl 非绝对地址时原样返回引用', () {
      expect(resolveUrl('', '/book/1'), '/book/1');
      expect(resolveUrl('not a url', '/book/1'), '/book/1');
    });
  });

  group('ExploreCategory', () {
    test('pageUrl 展开 {{page}}', () {
      const category = ExploreCategory(
        title: '玄幻',
        url: '/list/xuanhuan/{{page}}.html',
      );
      expect(category.pageUrl(4), '/list/xuanhuan/4.html');
    });
  });

  group('URL 尾随选项单引号 JS 字面量（真实书源样本）', () {
    test('拆分并解析含单引号 headers 字符串的真实 searchUrl', () {
      // 201 条附件样本 idx 98「📃游湖小说网手机版」searchUrl 原文。
      const raw =
          "/search.asp?word={{key}},{\n"
          "'charset': 'gbk', 'headers': \"{'User-Agent':"
          "'Mozilla/5.0 (iPhone; CPU iPhone OS 13_2_3 like Mac OS X) "
          'AppleWebKit/605.1.15 (KHTML, like Gecko) '
          "Version/13.0.3 Mobile/15E148 Safari/604.1'}\"\n"
          '}';
      final split = splitUrlOptions(raw, phase: 'search');
      expect(split.url, '/search.asp?word={{key}}');
      expect(split.options['charset'], 'gbk');
      expect(split.options['headers'], isA<String>());

      final options = parseUrlRequestOptions(split.options, phase: 'search');
      expect(options.charset, 'gbk');
      expect(
        options.headers['User-Agent'],
        'Mozilla/5.0 (iPhone; CPU iPhone OS 13_2_3 like Mac OS X) '
        'AppleWebKit/605.1.15 (KHTML, like Gecko) '
        'Version/13.0.3 Mobile/15E148 Safari/604.1',
      );
    });

    test('拆分并解析单引号 method/body/charset 的真实 searchUrl', () {
      // 201 条附件样本 idx 54「🔞永远的神小说🪜」searchUrl 原文。
      const raw =
          'http://www.yydsxs.com/searchok.html,{\n'
          "'charset': 'utf-8',\n"
          "'method': 'POST',\n"
          "'body': 'token=&searchkey={{key}}&action=login&submit='\n"
          '}';
      final split = splitUrlOptions(raw, phase: 'search');
      expect(split.url, 'http://www.yydsxs.com/searchok.html');

      final options = parseUrlRequestOptions(split.options, phase: 'search');
      expect(options.charset, 'utf-8');
      expect(options.method, 'POST');
      expect(options.body, 'token=&searchkey={{key}}&action=login&submit=');
    });

    test('stripUrlOptions 与 resolveUrl 保留单引号选项后缀', () {
      // 201 条附件样本 idx 95「PO18全本」searchUrl 原文。
      const raw =
          '/modules/article/search.php,{\n'
          "'charset':'utf-8',\n"
          "'method':'POST',\n"
          "'body':'searchkey={{key}}'\n"
          '}';
      expect(stripUrlOptions(raw), '/modules/article/search.php');
      final resolved = resolveUrl('https://example.test/', raw);
      expect(
        resolved,
        startsWith('https://example.test/modules/article/search.php,{'),
      );
      final split = splitUrlOptions(resolved, phase: 'search');
      expect(split.url, 'https://example.test/modules/article/search.php');
      expect(
        parseUrlRequestOptions(split.options, phase: 'search').method,
        'POST',
      );
    });

    test('不执行表达式：选项值含未加引号标识符时仍判为非法格式', () {
      const raw = "https://example.test/s,{headers:{'User-Agent': ua}}";
      expect(
        () => splitUrlOptions(raw, phase: 'search'),
        throwsA(isA<ParserException>()),
      );
    });

    test('拒绝带正负号的 \\u / \\x 转义', () {
      expect(
        () => splitUrlOptions(
          r"https://example.test/s,{'body':'\u+041'}",
          phase: 'search',
        ),
        throwsA(isA<ParserException>()),
      );
      expect(
        () => splitUrlOptions(
          r"https://example.test/s,{'body':'\x+1'}",
          phase: 'search',
        ),
        throwsA(isA<ParserException>()),
      );
    });

    test('合法固定长度 \\u / \\x hex 转义仍通过', () {
      final unicode = splitUrlOptions(
        r"https://example.test/s,{'body':'\u0041'}",
        phase: 'search',
      );
      expect(unicode.options['body'], 'A');
      final hex = splitUrlOptions(
        r"https://example.test/s,{'body':'\x41'}",
        phase: 'search',
      );
      expect(hex.options['body'], 'A');
    });

    test('支持 \\v（U+000B）与 \\0（U+0000）转义', () {
      final verticalTab = splitUrlOptions(
        r"https://example.test/s,{'body':'a\vb'}",
        phase: 'search',
      );
      final vtBody = verticalTab.options['body'] as String;
      expect(vtBody.length, 3);
      expect(vtBody.codeUnitAt(1), 0x0b);

      final nul = splitUrlOptions(
        r"https://example.test/s,{'body':'a\0b'}",
        phase: 'search',
      );
      final nulBody = nul.options['body'] as String;
      expect(nulBody.length, 3);
      expect(nulBody.codeUnitAt(1), 0x00);
    });

    test('拒绝 \\0 后跟数字的 legacy octal 写法', () {
      expect(
        () => splitUrlOptions(
          r"https://example.test/s,{'body':'\01'}",
          phase: 'search',
        ),
        throwsA(isA<ParserException>()),
      );
      expect(
        () => splitUrlOptions(
          r"https://example.test/s,{'body':'\08'}",
          phase: 'search',
        ),
        throwsA(isA<ParserException>()),
      );
    });

    test('拒绝超长 options（输入长度上限）', () {
      final body = 'x' * (64 * 1024 + 1);
      final raw = "https://example.test/s,{'body':'$body'}";
      expect(
        () => splitUrlOptions(raw, phase: 'search'),
        throwsA(isA<ParserException>()),
      );
    });

    test('拒绝深层嵌套的对象/数组（嵌套深度上限）', () {
      final deepObject = '${"{'a':" * 100}1${'}' * 100}';
      expect(
        () => splitUrlOptions(
          'https://example.test/s,$deepObject',
          phase: 'search',
        ),
        throwsA(isA<ParserException>()),
      );
      // 用单引号键让 JSON 解析失败，强制走 JS 字面量解析器的嵌套深度检查。
      final deepArray = "${'[' * 100}1${']' * 100}";
      expect(
        () => splitUrlOptions(
          "https://example.test/s,{'a':$deepArray}",
          phase: 'search',
        ),
        throwsA(isA<ParserException>()),
      );
    });

    test('64 层以内嵌套对象仍可解析（JS 字面量路径）', () {
      // 单引号键使 jsonDecode 失败，确保走到 _JsLiteralParser 的深度计数。
      final nested = "${"{'a':" * 64}1${'}' * 64}";
      final split = splitUrlOptions(
        'https://example.test/s,$nested',
        phase: 'search',
      );
      Object? current = split.options;
      for (var i = 0; i < 64; i++) {
        expect(current, isA<Map>());
        current = (current as Map)['a'];
      }
      expect(current, 1);
    });
  });

  group('URL 尾随选项 bodyJs', () {
    test('合法 bodyJs 可解析并保留原脚本文本', () {
      const script =
          'result = result.replace(/<div[^>]*>/g, "");\n'
          'if (result.includes("\\u4e2d")) { result = result.trim(); }\n'
          'result';
      final raw = <String, dynamic>{'method': 'GET', 'bodyJs': script};
      final options = parseUrlRequestOptions(raw, phase: 'search');
      expect(options.bodyJs, script);
      expect(options.method, 'GET');
      expect(options.body, isNull);
    });

    test('从 URL 尾随 JSON 选项拆分出 bodyJs（原样保留不 trim）', () {
      const script = '  @js: result.split("</p>").join("\\n")  ';
      final raw =
          'https://example.test/book/1,'
          '{"bodyJs":${jsonEncode(script)}}';
      final split = splitUrlOptions(raw, phase: 'search');
      expect(split.url, 'https://example.test/book/1');
      final options = parseUrlRequestOptions(split.options, phase: 'search');
      expect(options.bodyJs, script);
    });

    test('单引号 JS 字面量写法中的 bodyJs 同样可解析', () {
      const raw =
          r"""https://example.test/book/1,{'bodyJs':'result = result.replace(/\\s+/g, " ");'}""";
      final split = splitUrlOptions(raw, phase: 'search');
      final options = parseUrlRequestOptions(split.options, phase: 'search');
      expect(options.bodyJs, 'result = result.replace(/\\s+/g, " ");');
    });

    test('bodyJs 非字符串时按 invalidFormat 报错', () {
      for (final value in <Object?>[
        1,
        true,
        null,
        <String, dynamic>{},
        <dynamic>[1],
      ]) {
        expect(
          () => parseUrlRequestOptions(<String, dynamic>{
            'bodyJs': value,
          }, phase: 'search'),
          throwsA(
            isA<ParserException>().having(
              (e) => e.kind,
              'kind',
              ParserErrorKind.invalidFormat,
            ),
          ),
          reason: 'bodyJs=$value 应报 invalidFormat',
        );
      }
    });

    test('POST 请求中 body 与 bodyJs 可共存，body 内容与 bodyJs 脚本都保留', () {
      const body = 'token=&searchkey={{key}}&action=login&submit=';
      const script = 'result = result.replace(/<div[^>]*>/g, "");\nresult';
      final options = parseUrlRequestOptions(<String, dynamic>{
        'method': 'POST',
        'body': body,
        'bodyJs': script,
      }, phase: 'search');
      expect(options.method, 'POST');
      expect(options.body, body);
      expect(options.bodyJs, script);
    });

    test('URL 尾随选项同时含 POST/body/bodyJs 时可拆分并都保留', () {
      const body = 'token=&searchkey={{key}}&action=login&submit=';
      const script = '  result.trim()  ';
      final raw =
          'https://example.test/search,'
          '${jsonEncode(<String, String>{'method': 'POST', 'body': body, 'bodyJs': script})}';
      final split = splitUrlOptions(raw, phase: 'search');
      expect(split.url, 'https://example.test/search');
      final options = parseUrlRequestOptions(split.options, phase: 'search');
      expect(options.method, 'POST');
      expect(options.body, body);
      expect(options.bodyJs, script);
    });

    test('未实现的 js 与 webView 仍被拒绝', () {
      for (final key in <String>['js', 'webView']) {
        expect(
          () => parseUrlRequestOptions(<String, dynamic>{
            key: 'result',
          }, phase: 'search'),
          throwsA(
            isA<ParserException>().having(
              (e) => e.kind,
              'kind',
              ParserErrorKind.invalidFormat,
            ),
          ),
          reason: '$key 应继续被拒绝',
        );
      }
    });
  });
}
