/// `HtmlDocumentCache` 的 LRU 行为测试。
///
/// 覆盖：
/// - 同内容两次 parse 返回同一实例，真实解析只增 1 次（debugParseCount）；
/// - 不同内容互不串用；
/// - 超出容量驱逐最久未使用的条目，驱逐后再次解析会计数并得到新实例；
/// - 命中会刷新最近使用顺序（LRU 而非 FIFO）；
/// - `clear()` 清空缓存并归零统计；
/// - 空内容不缓存；单条超过 maxEntryLength 不缓存；总字符数超
///   maxTotalLength 时驱逐最旧条目；
/// - 片段缓存（parseFragment）同策略复用同一实例、独立容量与驱逐，且与
///   文档缓存互不干扰。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/html_document_cache.dart';

/// 生成长度恰好为 [length] 的 HTML，标签 id 带唯一标记 [marker]。
String _htmlOfLength(int length, String marker) {
  final head = '<div id="m$marker">';
  const tail = '</div>';
  final padding = length - head.length - tail.length;
  expect(padding, greaterThan(0));
  return '$head${'x' * padding}$tail';
}

void main() {
  setUp(HtmlDocumentCache.clear);
  tearDown(HtmlDocumentCache.clear);

  group('HtmlDocumentCache 文档缓存', () {
    test('同内容两次 parse 返回同一实例，真实解析只增 1 次', () {
      const html = '<html><body><p class="title">同名内容</p></body></html>';

      final first = HtmlDocumentCache.parse(html);
      final second = HtmlDocumentCache.parse(html);

      expect(identical(first, second), isTrue);
      expect(HtmlDocumentCache.debugParseCount, 1);
      expect(HtmlDocumentCache.debugDocumentCount, 1);
      expect(first.querySelector('p.title')?.text, '同名内容');
    });

    test('不同内容互不串用', () {
      final a = HtmlDocumentCache.parse('<div id="a">甲</div>');
      final b = HtmlDocumentCache.parse('<div id="b">乙</div>');

      expect(identical(a, b), isFalse);
      expect(HtmlDocumentCache.debugParseCount, 2);
      expect(HtmlDocumentCache.debugDocumentCount, 2);
      expect(a.querySelector('#a')?.text, '甲');
      expect(a.querySelector('#b'), isNull);
      expect(b.querySelector('#b')?.text, '乙');
      expect(b.querySelector('#a'), isNull);
    });

    test('超出容量驱逐最旧条目，再次解析旧内容会计数并得到新实例', () {
      final capacity = HtmlDocumentCache.maxEntries;
      expect(capacity, greaterThanOrEqualTo(2));
      final contents = <String>[
        for (var i = 0; i < capacity; i++) '<p>条目$i</p>',
      ];
      final oldest = HtmlDocumentCache.parse(contents.first);
      for (var i = 1; i < capacity; i++) {
        HtmlDocumentCache.parse(contents[i]);
      }
      expect(HtmlDocumentCache.debugParseCount, capacity);
      expect(HtmlDocumentCache.debugDocumentCount, capacity);

      // 第 capacity+1 条不同内容：驱逐最旧的条目 0。
      HtmlDocumentCache.parse('<p>新条目</p>');
      expect(HtmlDocumentCache.debugParseCount, capacity + 1);
      expect(HtmlDocumentCache.debugDocumentCount, capacity);

      // 条目 0 已被驱逐：重新解析，计数继续增加且不是原实例。
      final oldestAgain = HtmlDocumentCache.parse(contents.first);
      expect(HtmlDocumentCache.debugParseCount, capacity + 2);
      expect(identical(oldestAgain, oldest), isFalse);
      expect(oldestAgain.querySelector('p')?.text, '条目0');
    });

    test('命中会刷新最近使用顺序（LRU 而非 FIFO）', () {
      final capacity = HtmlDocumentCache.maxEntries;
      final contents = <String>[
        for (var i = 0; i <= capacity; i++) '<p>最近$i</p>',
      ];
      final zero = HtmlDocumentCache.parse(contents[0]);
      for (var i = 1; i < capacity; i++) {
        HtmlDocumentCache.parse(contents[i]);
      }
      expect(HtmlDocumentCache.debugParseCount, capacity);

      // 命中条目 0（原本最旧）：刷新为最近使用，不计数。
      expect(identical(HtmlDocumentCache.parse(contents[0]), zero), isTrue);
      expect(HtmlDocumentCache.debugParseCount, capacity);

      // 解析第 capacity+1 条时被驱逐的是条目 1，而不是刚命中的条目 0。
      HtmlDocumentCache.parse(contents[capacity]);
      expect(HtmlDocumentCache.debugParseCount, capacity + 1);
      expect(HtmlDocumentCache.debugDocumentCount, capacity);

      expect(identical(HtmlDocumentCache.parse(contents[0]), zero), isTrue);
      expect(HtmlDocumentCache.debugParseCount, capacity + 1);

      final oneAgain = HtmlDocumentCache.parse(contents[1]);
      expect(HtmlDocumentCache.debugParseCount, capacity + 2);
      expect(oneAgain.querySelector('p')?.text, '最近1');
    });

    test('clear 清空缓存并归零统计', () {
      const html = '<p>清空前</p>';
      final before = HtmlDocumentCache.parse(html);
      expect(HtmlDocumentCache.debugParseCount, 1);
      expect(HtmlDocumentCache.debugDocumentCount, 1);

      HtmlDocumentCache.clear();

      expect(HtmlDocumentCache.debugParseCount, 0);
      expect(HtmlDocumentCache.debugDocumentCount, 0);
      expect(HtmlDocumentCache.debugFragmentParseCount, 0);
      expect(HtmlDocumentCache.debugFragmentCount, 0);

      final after = HtmlDocumentCache.parse(html);
      expect(HtmlDocumentCache.debugParseCount, 1);
      expect(identical(after, before), isFalse);
      expect(after.querySelector('p')?.text, '清空前');
    });

    test('空内容不写入缓存：每次调用都真正解析', () {
      final first = HtmlDocumentCache.parse('');
      final second = HtmlDocumentCache.parse('');

      expect(identical(first, second), isFalse);
      expect(HtmlDocumentCache.debugParseCount, 2);
      expect(HtmlDocumentCache.debugDocumentCount, 0);
      expect(HtmlDocumentCache.debugDocumentCharCount, 0);
    });

    test('单条内容超过 maxEntryLength 不写入缓存但仍正常解析', () {
      final tooLong = _htmlOfLength(
        HtmlDocumentCache.maxEntryLength + 1,
        'oversized',
      );

      final first = HtmlDocumentCache.parse(tooLong);
      expect(first.querySelector('#moversized'), isNotNull);
      expect(HtmlDocumentCache.debugParseCount, 1);
      expect(HtmlDocumentCache.debugDocumentCount, 0);
      expect(HtmlDocumentCache.debugDocumentCharCount, 0);

      final second = HtmlDocumentCache.parse(tooLong);
      expect(identical(first, second), isFalse);
      expect(HtmlDocumentCache.debugParseCount, 2);
      expect(HtmlDocumentCache.debugDocumentCount, 0);
    });

    test('总缓存字符超 maxTotalLength 时驱逐最久使用的条目', () {
      // 每条超过总预算的三分之一：3 条若都缓存必然超出总预算。
      final entryLength = HtmlDocumentCache.maxTotalLength ~/ 3 + 1;
      expect(entryLength, lessThanOrEqualTo(HtmlDocumentCache.maxEntryLength));
      final contents = <String>[
        for (var i = 0; i < 3; i++) _htmlOfLength(entryLength, 'total$i'),
      ];

      final first = HtmlDocumentCache.parse(contents[0]);
      HtmlDocumentCache.parse(contents[1]);
      expect(HtmlDocumentCache.debugDocumentCount, 2);
      expect(HtmlDocumentCache.debugDocumentCharCount, entryLength * 2);

      // 第 3 条写入后总字符超预算：驱逐最旧的条目 0。
      HtmlDocumentCache.parse(contents[2]);
      expect(HtmlDocumentCache.debugParseCount, 3);
      expect(HtmlDocumentCache.debugDocumentCount, 2);
      expect(HtmlDocumentCache.debugDocumentCharCount, entryLength * 2);

      // 条目 0 已被驱逐：再次解析得到新实例并重新计数。
      final firstAgain = HtmlDocumentCache.parse(contents[0]);
      expect(HtmlDocumentCache.debugParseCount, 4);
      expect(identical(firstAgain, first), isFalse);
      expect(firstAgain.querySelector('#mtotal0'), isNotNull);
      expect(
        HtmlDocumentCache.debugDocumentCharCount,
        lessThanOrEqualTo(HtmlDocumentCache.maxTotalLength),
      );
    });
  });

  group('HtmlDocumentCache 片段缓存', () {
    test('同内容片段两次 parseFragment 返回同一实例，只解析一次', () {
      const html = '<p>图文片段<img src="https://img.test/1.jpg"></p>';

      final first = HtmlDocumentCache.parseFragment(html);
      final second = HtmlDocumentCache.parseFragment(html);

      expect(identical(first, second), isTrue);
      expect(HtmlDocumentCache.debugFragmentParseCount, 1);
      expect(HtmlDocumentCache.debugFragmentCount, 1);
      expect(
        first.querySelector('img')?.attributes['src'],
        'https://img.test/1.jpg',
      );
    });

    test('片段缓存与文档缓存互不干扰', () {
      const html = '<p>同一段文本</p>';
      final document = HtmlDocumentCache.parse(html);
      final fragment = HtmlDocumentCache.parseFragment(html);

      expect(identical(document, fragment), isFalse);
      expect(HtmlDocumentCache.debugParseCount, 1);
      expect(HtmlDocumentCache.debugFragmentParseCount, 1);

      // 片段再次命中不增加文档解析计数。
      expect(
        identical(HtmlDocumentCache.parseFragment(html), fragment),
        isTrue,
      );
      expect(HtmlDocumentCache.debugParseCount, 1);
    });

    test('片段缓存超出容量驱逐最旧条目，再次解析会计数并得到新实例', () {
      final capacity = HtmlDocumentCache.maxEntries;
      final contents = <String>[
        for (var i = 0; i < capacity; i++) '<p>片段$i</p>',
      ];
      final oldest = HtmlDocumentCache.parseFragment(contents.first);
      for (var i = 1; i < capacity; i++) {
        HtmlDocumentCache.parseFragment(contents[i]);
      }
      expect(HtmlDocumentCache.debugFragmentParseCount, capacity);
      expect(HtmlDocumentCache.debugFragmentCount, capacity);

      HtmlDocumentCache.parseFragment('<p>新片段</p>');
      expect(HtmlDocumentCache.debugFragmentParseCount, capacity + 1);
      expect(HtmlDocumentCache.debugFragmentCount, capacity);

      final oldestAgain = HtmlDocumentCache.parseFragment(contents.first);
      expect(HtmlDocumentCache.debugFragmentParseCount, capacity + 2);
      expect(identical(oldestAgain, oldest), isFalse);
      expect(oldestAgain.querySelector('p')?.text, '片段0');
    });

    test('片段空内容不写入缓存，单条超长不写入缓存', () {
      final emptyFirst = HtmlDocumentCache.parseFragment('');
      final emptySecond = HtmlDocumentCache.parseFragment('');
      expect(identical(emptyFirst, emptySecond), isFalse);
      expect(HtmlDocumentCache.debugFragmentParseCount, 2);
      expect(HtmlDocumentCache.debugFragmentCount, 0);
      expect(HtmlDocumentCache.debugFragmentCharCount, 0);

      final tooLong = _htmlOfLength(
        HtmlDocumentCache.maxEntryLength + 1,
        'fragmentOversized',
      );
      final first = HtmlDocumentCache.parseFragment(tooLong);
      expect(first.querySelector('#mfragmentOversized'), isNotNull);
      final second = HtmlDocumentCache.parseFragment(tooLong);
      expect(identical(first, second), isFalse);
      expect(HtmlDocumentCache.debugFragmentParseCount, 4);
      expect(HtmlDocumentCache.debugFragmentCount, 0);
      expect(HtmlDocumentCache.debugFragmentCharCount, 0);
    });
  });
}
