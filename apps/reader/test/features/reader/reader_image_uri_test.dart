import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/content_blocks.dart';
import 'package:legado_cross/features/reader/data/reader_image_uri.dart';

void main() {
  ContentBlock img(
    String src, {
    String encoding = '',
    String referer = '',
    bool intendedError = false,
  }) => ContentBlock(
    type: ContentBlock.typeImage,
    src: src,
    encoding: encoding,
    referer: referer,
    intendedError: intendedError,
  );

  group('cacheableImageUri', () {
    test('绝对 http(s) 地址原样返回', () {
      expect(
        cacheableImageUri(
          img('https://img.example.com/a.jpg'),
          'https://book.example.com/c/1',
        ).toString(),
        'https://img.example.com/a.jpg',
      );
      expect(
        cacheableImageUri(img('http://img.example.com/a.jpg'), '').toString(),
        'http://img.example.com/a.jpg',
      );
    });

    test('相对地址按 chapterUrl 解析', () {
      expect(
        cacheableImageUri(
          img('../img/a.png'),
          'https://book.example.com/comic/ch1/index.html',
        ).toString(),
        'https://book.example.com/comic/img/a.png',
      );
      expect(
        cacheableImageUri(
          img('/a.png'),
          'https://book.example.com/comic/ch1/',
        ).toString(),
        'https://book.example.com/a.png',
      );
      expect(
        cacheableImageUri(
          img('a.png'),
          'https://book.example.com/comic/ch1',
        ).toString(),
        'https://book.example.com/comic/a.png',
      );
      // 协议相对地址随 chapterUrl 的 scheme 解析。
      expect(
        cacheableImageUri(
          img('//img.example.com/a.jpg'),
          'https://book.example.com/comic/',
        ).toString(),
        'https://img.example.com/a.jpg',
      );
    });

    test('data: 与非 http(s) scheme 返回 null', () {
      expect(
        cacheableImageUri(
          img('data:image/png;base64,iVBORw0KGgo='),
          'https://book.example.com/',
        ),
        isNull,
      );
      expect(
        cacheableImageUri(
          img('ftp://img.example.com/a.jpg'),
          'https://book.example.com/',
        ),
        isNull,
      );
      expect(
        cacheableImageUri(
          img('file:///tmp/a.png'),
          'https://book.example.com/',
        ),
        isNull,
      );
      expect(
        cacheableImageUri(
          img('javascript:alert(1)'),
          'https://book.example.com/',
        ),
        isNull,
      );
    });

    test('base64 编码的相对地址返回 null，绝对 http 地址仍可缓存', () {
      expect(
        cacheableImageUri(img('aGVsbG8=', encoding: 'base64'), 'https://book.example.com/'),
        isNull,
      );
      expect(cacheableImageUri(img('aGVsbG8=', encoding: 'base64'), ''), isNull);
      expect(
        cacheableImageUri(img('aGVsbG8=', encoding: 'BASE64'), 'https://book.example.com/'),
        isNull,
      );
      expect(
        cacheableImageUri(
          img('https://img.example.com/a.jpg', encoding: 'base64'),
          '',
        ).toString(),
        'https://img.example.com/a.jpg',
      );
    });

    test('空/无效地址、intendedError、无效章节地址返回 null', () {
      expect(cacheableImageUri(img('   '), 'https://book.example.com/'), isNull);
      expect(
        cacheableImageUri(
          img('https://img.example.com/a.jpg', intendedError: true),
          'https://book.example.com/',
        ),
        isNull,
      );
      expect(cacheableImageUri(img('https://'), ''), isNull);
      expect(cacheableImageUri(img('http://[::1'), ''), isNull);
      // 相对地址但 chapterUrl 为空或不可解析为绝对地址 → null。
      expect(cacheableImageUri(img('a.png'), ''), isNull);
      expect(cacheableImageUri(img('a.png'), '   '), isNull);
      expect(cacheableImageUri(img('a.png'), 'not a url'), isNull);
    });

    test('src 首尾空白被裁剪', () {
      expect(
        cacheableImageUri(
          img('  https://img.example.com/a.jpg  '),
          'https://book.example.com/',
        ).toString(),
        'https://img.example.com/a.jpg',
      );
    });
  });

  group('bookHashOf', () {
    test('稳定：等于 SHA-256(bookId) 前 16 位十六进制', () {
      final first = bookHashOf('book-1');
      final second = bookHashOf('book-1');
      expect(first, second);
      expect(first, hasLength(16));
      expect(RegExp(r'^[0-9a-f]{16}$').hasMatch(first), isTrue);
      expect(
        first,
        sha256.convert(utf8.encode('book-1')).toString().substring(0, 16),
      );
    });

    test('不同 bookId 相互隔离', () {
      expect(bookHashOf('book-1'), isNot(bookHashOf('book-2')));
      expect(bookHashOf(''), isNot(bookHashOf(' ')));
      expect(bookHashOf('book-1'), isNot(bookHashOf('book-10')));
      expect(bookHashOf('book-1'), isNot(bookHashOf(' book-1')));
    });

    test('不可逆：哈希结果不含 bookId 原文', () {
      final hash = bookHashOf('secret-book-id');
      expect(hash.contains('secret'), isFalse);
      expect(hash.length, lessThan('secret-book-id'.length + 5));
    });

    test('空字符串也稳定产出 16 位哈希', () {
      expect(bookHashOf(''), hasLength(16));
      expect(bookHashOf(''), bookHashOf(''));
    });
  });
}
