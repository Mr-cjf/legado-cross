import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _tukuBase = 'https://www.tuku.cc/';
const String _chapterUrl = 'https://www.tuku.cc/chapter/9';

/// tuku-comic 夹具中真实存在的组合规则文本（选择器 + `@js:` 后处理）。
const String _tukuContentRule =
    'class.content@tag.img@data-original\n'
    '@js:\n'
    'result = result.split("\\n");\n'
    "var list = '';\n"
    'for (var i = 0; i < result.length; i++) {\n'
    "  list += '<img src=\"' + result[i] + '\">';\n"
    '}\n'
    'list;';

BookSource _imageSource({
  required String content,
  String? subContent,
  String? nextContentUrl,
  String? replaceRegex,
  String? sourceRegex,
  String? header,
  int bookSourceType = 2,
}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': _tukuBase,
    'bookSourceName': '图文源',
    'bookSourceType': bookSourceType,
    'header': ?header,
    'ruleContent': <String, dynamic>{
      'content': content,
      'subContent': ?subContent,
      'nextContentUrl': ?nextContentUrl,
      'replaceRegex': ?replaceRegex,
      'sourceRegex': ?sourceRegex,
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
        content: _tukuContentRule,
        header:
            '{"User-Agent":"TestUA","Referer":"https://www.tuku.cc/",'
            '"Cookie":"sid=secret-cookie","Authorization":"Bearer secret-token"}',
      );

      final result = await parser.content(source, _chapterUrl);

      expect(result.pages, <String>[_chapterUrl]);
      expect(result.content, '');
      expect(result.hasBlocks, isTrue);
      expect(result.blocks, hasLength(3));
      expect(result.blocks.every((b) => b.isImage), isTrue);
      expect(result.blocks.map((b) => b.src).toList(), <String>[
        'https://www.tuku.cc/chapter/images/01.jpg',
        'https://www.tuku.cc/comics/02.png',
        'https://cdn.example/03.webp?x=1',
      ]);
      for (final block in result.blocks) {
        expect(block.source, ContentBlockSources.attrJs);
        expect(block.selector, 'class.content@tag.img@data-original');
        expect(block.referer, 'https://www.tuku.cc/');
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
        _imageSource(content: _tukuContentRule),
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
        'https://www.tuku.cc/p/1.jpg',
        'https://www.tuku.cc/p/2.jpg',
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
        'https://www.tuku.cc/images/a.jpg',
        'https://www.tuku.cc/images/real-b.jpg',
        'https://www.tuku.cc/images/c.webp',
      ]);
      expect(result.blocks[0].alt, '第一张');
      for (final block in result.blocks) {
        expect(block.source, ContentBlockSources.domHtml);
        expect(block.selector, 'class.gallery@html');
        // 无 header 时 Referer 回退到页面 origin。
        expect(block.referer, 'https://www.tuku.cc/');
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
        'https://www.tuku.cc/chapter/p1.jpg',
        'https://www.tuku.cc/chapter/p2.jpg',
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
      expect(result.blocks[1].src, 'https://www.tuku.cc/pic/1.jpg');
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

    test('跨页图文：页内与跨页顺序、相对路径按所在页 URL 解析、跨页去重', () async {
      const page1Url = 'https://www.tuku.cc/chapter/1';
      const page2Url = 'https://www.tuku.cc/chapter/2';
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
        'https://www.tuku.cc/chapter/images/p1.jpg',
        'https://www.tuku.cc/images/p2.jpg',
      ]);
      expect(result.blocks.every((b) => b.referer == _tukuBase), isTrue);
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
      expect(result.blocks.single.src, 'https://www.tuku.cc/dup.jpg');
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
        'https://www.tuku.cc/j/1.jpg',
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

    test('type=2 图文源混排仍输出有序文本/图片块', () async {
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
      expect(result.blocks[1].src, 'https://www.tuku.cc/pic/1.jpg');
      expect(result.blocks[1].alt, '插图');
    });

    test('后续分页无匹配时视为分页结束，保留先前文本与图文', () async {
      const page1Url = 'https://www.tuku.cc/chapter/1';
      const page2Url = 'https://www.tuku.cc/chapter/2';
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
      expect(result.blocks[1].src, 'https://www.tuku.cc/chapter/images/1.jpg');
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
  });
}
