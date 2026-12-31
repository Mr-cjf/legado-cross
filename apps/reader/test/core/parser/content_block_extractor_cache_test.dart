/// `buildPageContentBlocks` 对 `HtmlDocumentCache.parseFragment` 的复用与
/// 驱逐测试。
///
/// 覆盖：
/// - 同一 HTML 片段重复提取复用缓存实例，`debugFragmentParseCount` 不增加；
/// - 片段缓存命中会刷新最近使用顺序，超出容量时驱逐最久未使用的片段，
///   被驱逐的片段再次提取时重新解析。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/html_document_cache.dart';
import 'package:legado_cross/core/parser/content_block_extractor.dart';
import 'package:legado_cross/core/parser/content_blocks.dart';

const String _pageUrl = 'https://comic.test/chapter/1';
const String _referer = 'https://comic.test/';

List<ContentBlock> _build(List<String> values) {
  return buildPageContentBlocks(
    values: values,
    pageUrl: _pageUrl,
    referer: _referer,
    selector: 'class.content@html',
    imageSourceHint: ContentBlockSources.domHtml,
    seenImageSrcs: <String>{},
  );
}

void main() {
  setUp(HtmlDocumentCache.clear);
  tearDown(HtmlDocumentCache.clear);

  group('buildPageContentBlocks 片段缓存', () {
    test('同一 HTML 片段重复提取复用同一解析结果，只解析一次', () {
      const fragment = '<p>正文<img src="https://img.test/1.jpg"></p>';

      final first = _build(<String>[fragment]);
      expect(HtmlDocumentCache.debugFragmentParseCount, 1);
      expect(HtmlDocumentCache.debugFragmentCount, 1);
      expect(
        first.where((block) => block.isImage).single.src,
        'https://img.test/1.jpg',
      );
      expect(first.where((block) => block.isText).single.text, '正文');

      final second = _build(<String>[fragment]);
      expect(HtmlDocumentCache.debugFragmentParseCount, 1);
      expect(HtmlDocumentCache.debugFragmentCount, 1);
      expect(identical(first, second), isFalse);
      expect(
        second.map((block) => block.type).toList(),
        first.map((block) => block.type).toList(),
      );
      expect(
        second.where((block) => block.isImage).single.src,
        'https://img.test/1.jpg',
      );
      expect(second.where((block) => block.isText).single.text, '正文');
    });

    test('超出容量驱逐最旧片段：被驱逐片段再次提取会重新解析', () {
      final capacity = HtmlDocumentCache.maxEntries;
      expect(capacity, greaterThanOrEqualTo(2));
      final fragments = <String>[
        for (var i = 0; i <= capacity; i++)
          '<p>片段$i</p><img src="https://img.test/$i.jpg">',
      ];

      for (var i = 0; i < capacity; i++) {
        _build(<String>[fragments[i]]);
      }
      expect(HtmlDocumentCache.debugFragmentParseCount, capacity);
      expect(HtmlDocumentCache.debugFragmentCount, capacity);

      // 命中条目 0（原本最旧）：刷新为最近使用，不重新解析。
      _build(<String>[fragments[0]]);
      expect(HtmlDocumentCache.debugFragmentParseCount, capacity);

      // 新片段入缓存：被驱逐的是条目 1，而不是刚命中的条目 0。
      _build(<String>[fragments[capacity]]);
      expect(HtmlDocumentCache.debugFragmentParseCount, capacity + 1);
      expect(HtmlDocumentCache.debugFragmentCount, capacity);

      _build(<String>[fragments[0]]);
      expect(HtmlDocumentCache.debugFragmentParseCount, capacity + 1);

      // 条目 1 已被驱逐：再次提取会重新解析。
      _build(<String>[fragments[1]]);
      expect(HtmlDocumentCache.debugFragmentParseCount, capacity + 2);
    });
  });
}
