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
  });
}
