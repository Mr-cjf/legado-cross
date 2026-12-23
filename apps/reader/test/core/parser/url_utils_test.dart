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
}
