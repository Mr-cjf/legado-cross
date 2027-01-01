import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/literal_image_array_rule.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _comicBase = 'https://comic.example/';
const String _chapterUrl = 'https://comic.example/chapter/sample-1';

/// 合成漫画规则，从图片属性取值，再由 `@js:` 拼装图片标签。
const String _imageAttributeRule =
    'class.content@tag.img@data-original\n'
    '@js:\n'
    'result = result.split("\\n");\n'
    "var list = '';\n"
    'for (var i = 0; i < result.length; i++) {\n'
    "  list += '<img src=\"' + result[i] + '\">';\n"
    '}\n'
    'list;';

/// 完全合成的通用 `@js:` 正文规则：按字面量键从页面内联 JSON 取字符串数组，
/// 再拼 `<img>` 输出（不依赖任何站点/名称/域名）。
String _literalArrayRule([String key = 'samplePages']) =>
    '@js:function pick(s){var i=s.indexOf(\'$key\');if(i<0)return[];'
    "var b=s.indexOf('[',i);if(b<0)return[];"
    "var e=s.indexOf(']',b);if(e<b)return[];"
    "var a=s.substring(b+1,e).split(','),r=[];"
    'for(var k=0;k<a.length;k++){r.push(a[k]);}'
    "var o=[];for(var n=0;n<r.length;n++){o.push('<img src='+r[n]+'>');}"
    "o.join('\\n');}";

BookSource _imageSource({
  required String content,
  String? contentBatch,
  String? subContent,
  String? nextContentUrl,
  String? replaceRegex,
  String? sourceRegex,
  String? header,
  String? imageStyle,
  int bookSourceType = 2,
}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': _comicBase,
    'bookSourceName': '示例漫画源',
    'bookSourceType': bookSourceType,
    'header': ?header,
    'ruleContent': <String, dynamic>{
      'content': content,
      'contentBatch': ?contentBatch,
      'subContent': ?subContent,
      'nextContentUrl': ?nextContentUrl,
      'replaceRegex': ?replaceRegex,
      'sourceRegex': ?sourceRegex,
      'imageStyle': ?imageStyle,
    },
  });
}

void main() {
  group('SourceParser.content 图文块（静态提取）', () {
    test('纯图正文：attr-js 规则含 @js 后处理时只按静态选择器提取，不执行 JS', () async {
      const html =
          '<html><body><div class="content">'
          '<img data-original="images/01.jpg">'
          '<img data-original="/comics/02.png">'
          '<img data-original="https://cdn.example/03.webp?x=1">'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final engine = DefaultRuleEngine();
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = _imageSource(
        content: _imageAttributeRule,
        header:
            '{"User-Agent":"TestUA","Referer":"https://comic.example/",'
            '"Cookie":"sid=secret-cookie","Authorization":"Bearer secret-token"}',
      );

      final result = await parser.content(source, _chapterUrl);

      expect(result.pages, <String>[_chapterUrl]);
      expect(result.content, '');
      expect(result.hasBlocks, isTrue);
      expect(result.blocks, hasLength(3));
      expect(result.blocks.every((b) => b.isImage), isTrue);
      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://comic.example/chapter/images/01.jpg',
        'https://comic.example/comics/02.png',
        'https://cdn.example/03.webp?x=1',
      ]);
      for (final block in result.blocks) {
        expect(block.source, ContentBlockSources.attrJs);
        expect(block.selector, 'class.content@tag.img@data-original');
        expect(block.referer, 'https://comic.example/');
        expect(block.encoding, isEmpty);
      }
      // `@js` 后处理仅静态提示：给出 capabilityUnsupported 诊断。
      expect(
        result.diagnostics.any(
          (d) =>
              d.code == RuleDiagnosticCode.capabilityUnsupported &&
              d.capability == 'js' &&
              d.ruleField == 'ruleContent.content',
        ),
        isTrue,
      );
      // 敏感请求头绝不进入任何块字段。
      final serialized = result.blocks
          .map((b) => b.toJson().toString())
          .join('\n');
      expect(serialized, isNot(contains('secret-cookie')));
      expect(serialized, isNot(contains('secret-token')));
      expect(serialized, isNot(contains('Cookie')));
      expect(serialized, isNot(contains('Authorization')));
    });

    test('组合规则传给引擎的是静态选择器（不含 @js 代码）', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: '<html><body><div class="c"></div></body></html>',
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == 'class.content@tag.img@data-original') {
          return many(<String>['/p/1.jpg', '/p/2.jpg']);
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.content(
        _imageSource(content: _imageAttributeRule),
        _chapterUrl,
      );

      expect(
        engine.requests.any((r) => r.rule.contains('@js:')),
        isFalse,
        reason: '动态规则不得交由引擎求值',
      );
      expect(
        engine.requestsFor('class.content@tag.img@data-original'),
        hasLength(1),
      );
      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://comic.example/p/1.jpg',
        'https://comic.example/p/2.jpg',
      ]);
      expect(result.blocks.first.source, ContentBlockSources.attrJs);
    });

    test('纯图正文：dom-html 规则按文档顺序取图，处理懒加载属性与 amp-img，并去重', () async {
      const html =
          '<html><body><div class="gallery">'
          '<img src="/images/a.jpg" alt="第一张">'
          '<img data-src="/images/fallback-b.jpg" data-original="/images/real-b.jpg">'
          '<amp-img data-src="/images/c.webp"></amp-img>'
          '<img src="/images/a.jpg">'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: 'class.gallery@html'),
        _chapterUrl,
      );

      expect(result.content, '');
      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://comic.example/images/a.jpg',
        'https://comic.example/images/real-b.jpg',
        'https://comic.example/images/c.webp',
      ]);
      expect(result.blocks[0].alt, '第一张');
      for (final block in result.blocks) {
        expect(block.source, ContentBlockSources.domHtml);
        expect(block.selector, 'class.gallery@html');
        // 无 header 时 Referer 回退到页面 origin。
        expect(block.referer, 'https://comic.example/');
      }
    });

    test('img@html：多个图片元素按序产出图片块', () async {
      const html =
          '<html><body><div class="p">'
          '<img src="p1.jpg"><img src="p2.jpg">'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: 'img@html'),
        _chapterUrl,
      );

      expect(result.content, '');
      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://comic.example/chapter/p1.jpg',
        'https://comic.example/chapter/p2.jpg',
      ]);
      expect(result.blocks.every((b) => b.selector == 'img@html'), isTrue);
    });

    test('文字源图文混排：文本块与图片块保序，replaceRegex 作用于文本块', () async {
      const html =
          '<html><body><div id="content">'
          '<p>第一段广告内容</p>'
          '<img src="/pic/1.jpg" alt="插图">'
          '<p>第二段 <b>加粗</b>文字</p>'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(
          content: '#content@html',
          replaceRegex: '##广告##',
          header:
              '{"Referer":"https://ref.example/path?token=secret-token",'
              '"Cookie":"sid=secret-cookie"}',
        ),
        _chapterUrl,
      );

      expect(result.hasBlocks, isTrue);
      expect(result.blocks.map((b) => b.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
      ]);
      expect(result.blocks[0].text, '第一段内容');
      expect(result.blocks[1].src, 'https://comic.example/pic/1.jpg');
      expect(result.blocks[1].alt, '插图');
      expect(result.blocks[1].source, ContentBlockSources.domHtml);
      expect(result.blocks[1].selector, '#content@html');
      // Referer 只保留 scheme://host/path，查询串中的 token 被剥离。
      expect(result.blocks[1].referer, 'https://ref.example/path');
      expect(result.blocks[2].text, '第二段 加粗文字');
      expect(result.content, '第一段内容\n第二段 加粗文字');
      final serialized = result.blocks
          .map((b) => b.toJson().toString())
          .join('\n');
      expect(serialized, isNot(contains('secret-token')));
      expect(serialized, isNot(contains('secret-cookie')));
    });

    test('图文块文本里的字面 \\uXXXX 转义被解码，replaceRegex 作用于解码后文本', () async {
      const html =
          '<html><body><div id="content">'
          '<p>\\u7b2c\\u4e00\\u6bb5\\u5e7f\\u544a\\u3002</p>'
          '<img src="/pic/1.jpg">'
          '<p>\\u7b2c\\u4e8c\\u6bb5\\u3002</p>'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: '#content@html', replaceRegex: '##广告##'),
        _chapterUrl,
      );

      expect(result.blocks.map((b) => b.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
      ]);
      expect(result.blocks[0].text, '第一段。');
      expect(result.blocks[2].text, '第二段。');
      expect(result.content, '第一段。\n第二段。');
      expect(result.content, isNot(contains(r'\u')));
    });

    test('跨页图文：页内与跨页顺序、相对路径按所在页 URL 解析、跨页去重', () async {
      const page1Url = 'https://comic.example/chapter/1';
      const page2Url = 'https://comic.example/chapter/2';
      const page1Html =
          '<html><body><div class="p"><img src="images/p1.jpg"></div>'
          '<a class="next" href="/chapter/2">下一页</a></body></html>';
      const page2Html =
          '<html><body><div class="p">'
          '<img src="../images/p2.jpg"><img src="/chapter/images/p1.jpg">'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{
        page1Url: page1Html,
        page2Url: page2Html,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: 'class.p@html', nextContentUrl: 'a.next@href'),
        page1Url,
      );

      expect(result.pages, <String>[page1Url, page2Url]);
      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://comic.example/chapter/images/p1.jpg',
        'https://comic.example/images/p2.jpg',
      ]);
      expect(result.blocks.every((b) => b.referer == _comicBase), isTrue);
      expect(result.content, '');
    });

    test('页面外围无关图片（站点 logo / 广告 / 页脚）不进入章节', () async {
      const html =
          '<html><body>'
          '<img src="/logo.png">'
          '<div class="ad"><img src="/ad.jpg"></div>'
          '<div id="content"><p>正文文字</p></div>'
          '<div class="footer"><img src="/footer.jpg"></div>'
          '</body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: '#content@html'),
        _chapterUrl,
      );

      expect(result.blocks, isEmpty);
      expect(result.hasBlocks, isFalse);
      expect(result.content, contains('正文文字'));
      expect(result.content, isNot(contains('logo')));
      expect(result.content, isNot(contains('ad.jpg')));
      expect(result.content, isNot(contains('footer')));
    });

    test('data URL 原样保留并标记 encoding；header 无 Referer 时回退 origin 且不泄露 Cookie', () async {
      const dataUrl = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUg==';
      const html =
          '<html><body><div class="x"><img src="$dataUrl"></div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{
        'https://site.example/ch/1': html,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(
          content: 'img@html',
          header: '{"User-Agent":"UA","Cookie":"sid=secret-cookie"}',
        ),
        'https://site.example/ch/1',
      );

      expect(result.blocks, hasLength(1));
      final block = result.blocks.single;
      expect(block.src, dataUrl);
      expect(block.encoding, 'base64-data-url');
      expect(block.referer, 'https://site.example/');
      expect(block.source, ContentBlockSources.domHtml);
      expect(result.content, '');
      expect(block.toJson().toString(), isNot(contains('secret-cookie')));
    });

    test('同一图片在 content 与 subContent 重复出现时只输出一次', () async {
      const html =
          '<html><body><div class="p"><img src="/dup.jpg"></div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: 'img@html', subContent: 'img@html'),
        _chapterUrl,
      );

      expect(result.blocks.where((b) => b.isImage), hasLength(1));
      expect(result.blocks.single.src, 'https://comic.example/dup.jpg');
    });

    test('@json 图片数组规则记为 api-json 来源', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl:
            '{"data":{"pages":["/j/1.jpg","https://cdn.example/j/2.png"]}}',
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == r'@json:$.data.pages') {
          return many(<String>['/j/1.jpg', 'https://cdn.example/j/2.png']);
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.content(
        _imageSource(content: r'@json:$.data.pages'),
        _chapterUrl,
      );

      expect(result.content, '');
      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://comic.example/j/1.jpg',
        'https://cdn.example/j/2.png',
      ]);
      expect(
        result.blocks.every((b) => b.source == ContentBlockSources.apiJson),
        isTrue,
      );
    });

    test('纯文本不生成 blocks：保留原有 content 文本/换行/替换语义', () async {
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: 'page'});
      final engine = FakeRuleEngine((request) {
        if (request.rule == '#content@html') {
          return many(<String>['第一段广告内容', '第二段']);
        }
        if (request.rule == '.sub@html') return one('附言');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.content(
        _imageSource(
          content: '#content@html',
          subContent: '.sub@html',
          replaceRegex: '##广告##',
        ),
        _chapterUrl,
      );

      expect(result.blocks, isEmpty);
      expect(result.hasBlocks, isFalse);
      expect(result.content, '第一段内容\n第二段\n附言');
    });

    test('ContentResult.blocks 默认空列表（向后兼容命名构造）', () {
      const result = ContentResult(title: '标题', content: '正文');
      expect(result.blocks, isEmpty);
      expect(result.hasBlocks, isFalse);
      expect(result.pages, isEmpty);
      expect(result.resources, isEmpty);
    });

    test('type=0 文字源 @html 含内嵌表情/广告图不切图文模式，保留文本替换路径', () async {
      const html =
          '<html><body><div id="content">'
          '<p>正文第一段😀</p>'
          '<img src="/emoji.png" alt="表情">'
          '<p>第二段广告内容</p>'
          '<img src="/ad.jpg" alt="广告图">'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(
          content: '#content@html',
          replaceRegex: '##<img[^>]*>|广告##',
          bookSourceType: 0,
        ),
        _chapterUrl,
      );

      expect(result.blocks, isEmpty);
      expect(result.hasBlocks, isFalse);
      expect(result.content, contains('正文第一段'));
      expect(result.content, contains('第二段内容'));
      expect(result.content, isNot(contains('<img')));
      expect(result.content, isNot(contains('emoji.png')));
      expect(result.content, isNot(contains('ad.jpg')));
    });

    test('type=0 文字源 imageStyle=FULL 且正文含 img 标签时切图文模式并保留图片块', () async {
      const html =
          '<html><body><div id="content">'
          '<p>第一段内容</p>'
          '<img data-original="/comic/01.jpg" alt="插图一">'
          '<p>第二段内容</p>'
          '<img data-original="/comic/02.jpg">'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(
          content: '#content@html',
          imageStyle: 'FULL',
          bookSourceType: 0,
        ),
        _chapterUrl,
      );

      expect(result.imageStyle?.mode, ContentImageMode.full);
      expect(result.hasBlocks, isTrue);
      expect(result.blocks.map((b) => b.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
        ContentBlock.typeImage,
      ]);
      // 页面图片只有 data-original（无 src），仍按懒加载属性提取。
      expect(
        result.blocks.where((b) => b.isImage).map((b) => b.src).toList(),
        <String>[
          'https://comic.example/comic/01.jpg',
          'https://comic.example/comic/02.jpg',
        ],
      );
      expect(
        result.blocks.firstWhere((b) => b.isImage).alt,
        '插图一',
      );
      // 图片标签改由图片块承载，正文文本不再包含 <img。
      expect(result.content, isNot(contains('<img')));
      expect(result.content, contains('第一段内容'));
      expect(result.content, contains('第二段内容'));
    });

    test('type=0 文字源 imageStyle=FULL 但正文不含 img 标签时仍走文本路径', () async {
      const html =
          '<html><body><div id="content"><p>纯文本正文</p></div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(
          content: '#content@html',
          imageStyle: 'FULL',
          bookSourceType: 0,
        ),
        _chapterUrl,
      );

      expect(result.imageStyle?.mode, ContentImageMode.full);
      expect(result.blocks, isEmpty);
      expect(result.hasBlocks, isFalse);
      expect(result.content, contains('纯文本正文'));
    });

    test('type=0 文字源 imageStyle=FULL 时大写 IMG 标签同样进入图文块路径', () async {
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: 'page'});
      final engine = FakeRuleEngine((request) {
        if (request.rule == '#content@html') {
          return one('<p>第一段正文</p><IMG DATA-ORIGINAL="/comic/01.jpg">');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.content(
        _imageSource(
          content: '#content@html',
          imageStyle: 'FULL',
          bookSourceType: 0,
        ),
        _chapterUrl,
      );

      expect(result.hasBlocks, isTrue);
      expect(result.blocks.map((b) => b.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
      ]);
      expect(
        result.blocks.where((b) => b.isImage).map((b) => b.src).toList(),
        <String>['https://comic.example/comic/01.jpg'],
      );
      expect(result.content, '第一段正文');
    });

    test('type=2 漫画源保留图文顺序和图片替代文本', () async {
      const html =
          '<html><body><div id="content">'
          '<p>第一段</p><img src="/pic/1.jpg" alt="插图"><p>第二段</p>'
          '</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: '#content@html', bookSourceType: 2),
        _chapterUrl,
      );

      expect(result.hasBlocks, isTrue);
      expect(result.blocks.map((b) => b.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
      ]);
      expect(result.blocks[1].src, 'https://comic.example/pic/1.jpg');
      expect(result.blocks[1].alt, '插图');
    });

    test('后续分页无匹配时视为分页结束，保留先前文本与图文', () async {
      const page1Url = 'https://comic.example/chapter/1';
      const page2Url = 'https://comic.example/chapter/2';
      const page1Html =
          '<html><body><div class="p"><p>第一页正文</p>'
          '<img src="images/1.jpg"><a class="next" href="/chapter/2">下一页</a>'
          '</div></body></html>';
      const page2Html =
          '<html><body><div class="other">没有匹配正文</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{
        page1Url: page1Html,
        page2Url: page2Html,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: 'class.p@html', nextContentUrl: 'a.next@href'),
        page1Url,
      );

      expect(result.pages, <String>[page1Url]);
      expect(result.content, contains('第一页正文'));
      expect(result.blocks.map((b) => b.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
      ]);
      expect(result.blocks[0].text, contains('第一页正文'));
      expect(result.blocks[1].src, 'https://comic.example/chapter/images/1.jpg');
      expect(http.requests.map((r) => r.url).toList(), <String>[
        page1Url,
        page2Url,
      ]);
    });

    test('首页 HTTP 正常但正文无匹配仍抛 emptyResult（不放宽首页空匹配）', () async {
      const html = '<html><body><div class="other">没有匹配正文</div></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      await expectLater(
        parser.content(_imageSource(content: 'class.p@html'), _chapterUrl),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.emptyResult)
              .having((e) => e.field, 'field', 'ruleContent.content')
              .having((e) => e.url, 'url', _chapterUrl),
        ),
      );
    });

    test('静态识别的 @js 字面量图片数组：按原顺序产出图片块', () async {
      const html =
          '<html><body><script>'
          'fixture.load({"samplePages":["https://img.example/1.webp?sig=a",'
          '"https://img.example/2.webp?sig=b"]'
          ',"other":["https://img.example/x.webp"]});'
          '</script></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final rule = _literalArrayRule();
      final result = await parser.content(
        _imageSource(content: rule),
        _chapterUrl,
      );

      expect(result.hasBlocks, isTrue);
      expect(result.content, '');
      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://img.example/1.webp?sig=a',
        'https://img.example/2.webp?sig=b',
      ]);
      expect(result.blocks.every((b) => b.isImage), isTrue);
      expect(
        result.blocks.every(
          (b) => b.source == ContentBlockSources.literalArray,
        ),
        isTrue,
      );
      expect(result.blocks.every((b) => b.selector == rule), isTrue);
      expect(result.blocks.first.referer, 'https://comic.example/');
    });

    test('静态识别的 @js 字面量图片数组：只读识别出的键，其它数组/页面 img 不算正文', () async {
      const html =
          '<html><body>'
          '<img src="https://comic.example/site-banner.png">'
          '<script>var x=["https://evil.example/a.jpg"];</script>'
          '<script>fixture.load({"other":["https://evil.example/b.jpg"],'
          '"samplePages":["https://img.example/1.webp"]});</script>'
          '</body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: _literalArrayRule()),
        _chapterUrl,
      );

      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://img.example/1.webp',
      ]);
    });

    test('静态图片数组按单条 URL 产出图片块，允许无扩展名并保留图文顺序', () async {
      const endpoint = 'https://img.example/render?id=1,2&crop=[3]';
      const file = 'https://img.example/02.webp?sig=a%2Fb';
      final html = jsonEncode(<String, Object>{
        'samplePages': <String>[endpoint, file, endpoint],
      });
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine((request) {
          if (request.rule == '.caption@text') return one('广告附言');
          return const RuleResponse();
        }),
        httpClient: FakeSourceHttpClient(<String, Object>{_chapterUrl: html}),
      );

      final result = await parser.content(
        _imageSource(
          content: _literalArrayRule(),
          subContent: '.caption@text',
          replaceRegex: '##广告##',
        ),
        _chapterUrl,
      );

      expect(result.content, '附言');
      expect(result.blocks.map((b) => b.type), <String>[
        ContentBlock.typeImage,
        ContentBlock.typeImage,
        ContentBlock.typeText,
      ]);
      expect(result.blocks.take(2).map((b) => b.src), <String>[endpoint, file]);
    });

    test('普通图片规则的批量正文回退保留相对地址解析和清洗', () async {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine((request) {
          if (request.rule == '.backup@html') {
            return one('<p>广告附言</p><img src="images/01.jpg">');
          }
          return const RuleResponse();
        }),
        httpClient: FakeSourceHttpClient(<String, Object>{_chapterUrl: 'page'}),
      );
      final result = await parser.content(
        _imageSource(
          content: '.missing@html',
          contentBatch: '.backup@html',
          replaceRegex: '##广告##',
        ),
        _chapterUrl,
      );

      expect(result.content, '附言');
      expect(result.blocks.map((b) => b.type), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
      ]);
      expect(
        result.blocks.last.src,
        'https://comic.example/chapter/images/01.jpg',
      );
    });

    test('静态识别的 @js 字面量图片数组：非法协议条目被拒绝，不产出图片块', () async {
      const html =
          '<html><body><script>'
          'fixture.load({"samplePages":["https://ok.example/1.webp",'
          '"javascript:alert(1)","data:image/png;base64,AAAA","file:///etc/passwd"]});'
          '</script></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final result = await parser.content(
        _imageSource(content: _literalArrayRule()),
        _chapterUrl,
      );

      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://ok.example/1.webp',
      ]);
      expect(
        result.diagnostics.any(
          (d) =>
              d.code == RuleDiagnosticCode.noMatch &&
              d.message.contains('丢弃了 3 条非法条目'),
        ),
        isTrue,
      );
    });

    test('静态识别的 @js 字面量图片数组：键不存在时抛 emptyResult', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: '<html><body><script>var a=1;</script></body></html>',
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      await expectLater(
        parser.content(_imageSource(content: _literalArrayRule()), _chapterUrl),
        throwsA(
          isA<ParserException>().having(
            (e) => e.kind,
            'kind',
            ParserErrorKind.emptyResult,
          ),
        ),
      );
    });

    test('静态识别的 @js 字面量图片数组：条数超限时抛 resourceLimit 诊断', () async {
      final items = List<String>.generate(
        LiteralImageArrayRule.maxItems + 1,
        (i) => 'https://x.example/$i.jpg',
      );
      final html =
          '<html><body><script>fixture.load({"samplePages":'
          '${jsonEncode(items)}});</script></body></html>';
      final http = FakeSourceHttpClient(<String, Object>{_chapterUrl: html});
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      await expectLater(
        parser.content(_imageSource(content: _literalArrayRule()), _chapterUrl),
        throwsA(
          isA<ParserException>()
              .having(
                (e) => e.diagnostic?.code,
                'diagnostic.code',
                RuleDiagnosticCode.resourceLimit,
              )
              .having((e) => e.kind, 'kind', ParserErrorKind.ruleEvaluation),
        ),
      );
    });
  });
}
