import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/content_block_extractor.dart';
import 'package:legado_cross/core/parser/parser.dart';

import '../../support/modu_fixtures.dart';

Map<String, dynamic> _readFixture() {
  final file = moduFixtureFile('04-tuku-comic.json');
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  group('ContentBlock', () {
    test('fromJson 解析文本块与图片块（含可选字段）', () {
      final text = ContentBlock.fromJson(<String, dynamic>{
        'type': 'text',
        'text': '（演示旁白）第一段',
        'note': '说明',
      });
      expect(text.isText, isTrue);
      expect(text.isImage, isFalse);
      expect(text.text, '（演示旁白）第一段');
      expect(text.src, '');
      expect(text.note, '说明');

      final image = ContentBlock.fromJson(<String, dynamic>{
        'type': 'image',
        'src': 'https://img.test/1.jpg',
        'source': ContentBlockSources.domHtml,
        'selector': 'class.content@tag.img@data-original',
        'sample': 'S0',
        'referer': 'https://www.tuku.cc/',
        'encoding': 'base64-data-url',
        'note': '首图',
        'alt': '封面',
        'intendedError': true,
      });
      expect(image.isImage, isTrue);
      expect(image.src, 'https://img.test/1.jpg');
      expect(image.source, ContentBlockSources.domHtml);
      expect(image.selector, 'class.content@tag.img@data-original');
      expect(image.sample, 'S0');
      expect(image.referer, 'https://www.tuku.cc/');
      expect(image.encoding, 'base64-data-url');
      expect(image.note, '首图');
      expect(image.alt, '封面');
      expect(image.intendedError, isTrue);
    });

    test('missing type 按 src 推断；intendedError 只有为 true 才成立', () {
      final inferredImage = ContentBlock.fromJson(<String, dynamic>{
        'src': 'a.jpg',
        'intendedError': 'yes',
      });
      expect(inferredImage.type, ContentBlock.typeImage);
      expect(inferredImage.intendedError, isFalse);

      final inferredText = ContentBlock.fromJson(<String, dynamic>{
        'text': '只有文字',
      });
      expect(inferredText.type, ContentBlock.typeText);
    });

    test('toJson 往返保留块内容与顺序字段', () {
      final image = ContentBlock.fromJson(<String, dynamic>{
        'type': 'image',
        'src': 'a.jpg',
        'source': ContentBlockSources.attrJs,
        'selector': 'tag.img@data-original',
        'sample': 'S1',
        'referer': 'https://ref.test/',
        'note': '带备注',
        'intendedError': true,
      });
      final json = image.toJson();
      final roundTrip = ContentBlock.fromJson(json);
      expect(roundTrip.type, ContentBlock.typeImage);
      expect(roundTrip.src, 'a.jpg');
      expect(roundTrip.source, ContentBlockSources.attrJs);
      expect(roundTrip.selector, 'tag.img@data-original');
      expect(roundTrip.sample, 'S1');
      expect(roundTrip.referer, 'https://ref.test/');
      expect(roundTrip.note, '带备注');
      expect(roundTrip.intendedError, isTrue);

      final text = const ContentBlock(type: ContentBlock.typeText, text: '正文');
      expect(text.toJson(), <String, dynamic>{'type': 'text', 'text': '正文'});
    });

    test('parseContentBlocks：非 List 返回空，跳过非 Map 项，保序且不可变', () {
      expect(parseContentBlocks(null), isEmpty);
      expect(parseContentBlocks('not-a-list'), isEmpty);
      final blocks = parseContentBlocks(<Object?>[
        <String, dynamic>{'type': 'text', 'text': '第一段'},
        'skip-me',
        42,
        <String, dynamic>{'type': 'image', 'src': 'b.png'},
        <String, dynamic>{'type': 'text', 'text': '第二段'},
      ]);
      expect(blocks, hasLength(3));
      expect(blocks.map((b) => b.type).toList(), <String>[
        'text',
        'image',
        'text',
      ]);
      expect(blocks[0].text, '第一段');
      expect(blocks[1].src, 'b.png');
      expect(blocks[2].text, '第二段');
      expect(
        () => blocks.add(const ContentBlock(type: 'text')),
        throwsUnsupportedError,
      );
    });
  });

  group('夹具 04 图文块契约对齐', () {
    test('detail 各章 blocks 解析后数量与类型顺序一致，首块为文本', () {
      final fixture = _readFixture();
      final offline = fixture['offlineSample'] as Map<String, dynamic>;
      final detail = offline['detail'] as Map<String, dynamic>;
      final chapters = detail['chapters'] as List;

      expect(chapters, isNotEmpty);
      for (var c = 0; c < chapters.length; c++) {
        final chapter = chapters[c] as Map<String, dynamic>;
        final rawBlocks = chapter['blocks'] as List;
        final blocks = parseContentBlocks(rawBlocks);
        expect(blocks, hasLength(rawBlocks.length), reason: 'chapter=$c');
        for (var i = 0; i < rawBlocks.length; i++) {
          expect(
            blocks[i].type,
            (rawBlocks[i] as Map<String, dynamic>)['type'],
            reason: 'chapter=$c block=$i',
          );
        }
        final images = blocks.where((b) => b.isImage).toList();
        for (final image in images) {
          expect(image.src, isNotEmpty, reason: 'chapter=$c');
          expect(image.source, isNotEmpty, reason: 'chapter=$c');
        }
      }

      final firstChapterBlocks = parseContentBlocks(
        (chapters.first as Map<String, dynamic>)['blocks'] as List,
      );
      expect(firstChapterBlocks.first.isText, isTrue);
      expect(firstChapterBlocks.first.text, isNotEmpty);
      expect(firstChapterBlocks.any((b) => b.isImage), isTrue);
    });

    test('variants：空章 blocks 为空；坏图章含 intendedError 图片块', () {
      final fixture = _readFixture();
      final offline = fixture['offlineSample'] as Map<String, dynamic>;
      final variants = offline['variants'] as Map<String, dynamic>;

      Map<String, dynamic> findVariant(
        bool Function(Map<String, dynamic>) test,
      ) {
        for (final raw in variants.values) {
          final variant = raw as Map<String, dynamic>;
          if (test(variant)) return variant;
        }
        fail('夹具中未找到目标变体');
      }

      final emptyChapter = findVariant(
        (v) => (v['blocks'] as List?)?.isEmpty ?? false,
      );
      expect(emptyChapter['title'], isNotEmpty);
      expect(parseContentBlocks(emptyChapter['blocks'] as List), isEmpty);

      final brokenChapter = findVariant((v) {
        final blocks = v['blocks'] as List?;
        if (blocks == null) return false;
        return blocks.any((b) => b is Map && b['intendedError'] == true);
      });
      final brokenBlocks = parseContentBlocks(brokenChapter['blocks'] as List);
      final broken = brokenBlocks.where((b) => b.intendedError).toList();
      expect(broken, hasLength(1));
      expect(broken.single.isImage, isTrue);
      expect(broken.single.src, isNotEmpty);
    });
  });

  group('buildPageContentBlocks 文本块字面 Unicode 转义', () {
    List<ContentBlock> build(List<String> values) => buildPageContentBlocks(
      values: values,
      pageUrl: 'https://comic.test/c/1',
      referer: 'https://comic.test/',
      selector: '#content@html',
      imageSourceHint: ContentBlockSources.domHtml,
      seenImageSrcs: <String>{},
    );

    test('普通文本值里的字面 \\uXXXX 解码，其它转义原样保留', () {
      final blocks = build(const <String>[
        r'\u53ea\u3002\n\u7b2c\u4e8c\u6bb5\u3002',
      ]);
      expect(blocks, hasLength(1));
      expect(blocks.single.isText, isTrue);
      expect(blocks.single.text, r'只。\n第二段。');
    });

    test('HTML 片段里的文本节点含字面 \\uXXXX 时同样解码', () {
      final blocks = build(const <String>[
        r'<p>\u7b2c\u4e00\u6bb5\u3002</p>'
            r'<img src="https://img.test/1.jpg">'
            r'<p>\u7b2c\u4e8c\u6bb5\u3002</p>',
      ]);
      expect(blocks.map((block) => block.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
      ]);
      expect(blocks[0].text, '第一段。');
      expect(blocks[1].src, 'https://img.test/1.jpg');
      expect(blocks[2].text, '第二段。');
    });

    test('已解码文本与双反斜杠文本保持幂等', () {
      final blocks = build(const <String>['正常正文。', r'\\u0041']);
      expect(blocks, hasLength(1), reason: '相邻文本块合并为一个文本块');
      expect(blocks.single.text, '正常正文。\n\\\\u0041');
    });
  });
}
