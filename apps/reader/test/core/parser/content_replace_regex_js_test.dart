import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _chapterUrl = 'https://example.test/chapter/1';
const String _chapterHtml =
    '<html><body><h1>第一章</h1><div id="content">正文</div></body></html>';

/// 合成正文书源：`replaceRegex` 为待测规则，其余字段保持最小。
BookSource _replaceSource(String replaceRegex) => contentSource(
  ruleContent: <String, dynamic>{
    'content': '#content@html',
    'replaceRegex': replaceRegex,
  },
);

/// 图文混排合成书源（`bookSourceType: 2` 走文本块路径）。
BookSource _imageReplaceSource(String replaceRegex) =>
    BookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': testSourceUrl,
      'bookSourceName': '合成漫画源',
      'bookSourceType': 2,
      'ruleContent': <String, dynamic>{
        'content': '#content@html',
        'replaceRegex': replaceRegex,
      },
    });

void main() {
  group('正文 replaceRegex 接线 RegexRule.applyReplaceRule', () {
    Future<String> runWith(
      String replaceRegex, {
      List<String> paragraphs = const <String>['第一段', '第二段'],
      bool withJsEvaluator = true,
    }) async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: _chapterHtml,
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == '#content@html') return many(paragraphs);
        return const RuleResponse();
      });
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: withJsEvaluator ? const JsInterpreterEvaluator() : null,
      );
      final result = await parser.content(
        _replaceSource(replaceRegex),
        _chapterUrl,
      );
      return result.content;
    }

    test('@js: 脚本以当前正文为 result，返回字符串即替换后正文', () async {
      expect(
        await runWith(
          '@js:\nresult.replace(/更新不易.+?看最新章节！/g, "")',
          paragraphs: const <String>['正文开始。更新不易，速读谷看最新章节！正文结束。'],
        ),
        '正文开始。正文结束。',
      );
    });

    test('<js> 包裹形态同样走脚本替换', () async {
      expect(
        await runWith(
          '<js>result.replace(/广告/g, "")</js>',
          paragraphs: const <String>['第一段广告', '第二段广告'],
        ),
        '第一段\n第二段',
      );
    });

    test('@js: 脚本拿到的上下文带章节页面地址（baseUrl）', () async {
      expect(
        await runWith('@js: baseUrl', paragraphs: const <String>['正文']),
        _chapterUrl,
      );
    });

    test('脚本明确返回空串时接受空串（正文被全部过滤）', () async {
      expect(await runWith('@js: ""', paragraphs: const <String>['正文']), '');
    });

    test('脚本抛错时降级保留原文，不中断正文解析', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: _chapterHtml,
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == '#content@html') {
          return many(<String>['正文 广告', '第二段']);
        }
        return const RuleResponse();
      });
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: const JsInterpreterEvaluator(),
      );

      final result = await parser.content(
        _replaceSource('@js: boom()'),
        _chapterUrl,
      );

      expect(result.content, '正文 广告\n第二段');
    });

    test('未注入 JS 求值器时 @js: 保留原文（按降级处理）', () async {
      expect(
        await runWith(
          '@js: result.replace(/广告/g, "")',
          paragraphs: const <String>['正文 广告'],
          withJsEvaluator: false,
        ),
        '正文 广告',
      );
    });

    test('##pattern##replacement 形式替换（回归）', () async {
      expect(
        await runWith('##foo##bar', paragraphs: const <String>['foo1 foo']),
        'bar1 bar',
      );
    });

    test('##pattern## 形式删除匹配（回归）', () async {
      expect(
        await runWith('##广告##', paragraphs: const <String>['含广告文本']),
        '含文本',
      );
    });

    test('/pattern/flags 形态：i 忽略大小写、s 让点跨行（回归）', () async {
      expect(
        await runWith('/abc/i', paragraphs: const <String>['xABCy']),
        'xy',
      );
      expect(
        await runWith('/甲.广告/s', paragraphs: const <String>['甲\n广告\n乙']),
        // 匹配到的「甲\n广告」被删除后剩下「\n乙」，正文收尾统一 trim 成「乙」。
        '乙',
      );
    });

    test('非法正则仍抛 invalidFormat（含规则原文）', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: _chapterHtml,
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == '#content@html') return one('正文');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.content(_replaceSource('##[##'), _chapterUrl),
      );

      expect(error.kind, ParserErrorKind.invalidFormat);
      expect(error.phase, 'content');
      expect(error.field, 'ruleContent.replaceRegex');
      expect(error.rule, '##[##');
    });

    test('图文块路径：文本块逐块执行 @js: 替换，图片块原样保留', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: _chapterHtml,
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == '#content@html') {
          return one('<p>第一段广告</p><img src="/pic/1.jpg"><p>第二段广告</p>');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: const JsInterpreterEvaluator(),
      );

      final result = await parser.content(
        _imageReplaceSource('@js: result.replace(/广告/g, "")'),
        _chapterUrl,
      );

      expect(result.hasBlocks, isTrue);
      expect(result.blocks.map((b) => b.type).toList(), <String>[
        ContentBlock.typeText,
        ContentBlock.typeImage,
        ContentBlock.typeText,
      ]);
      expect(result.blocks[0].text, '第一段');
      expect(result.blocks[1].src, 'https://example.test/pic/1.jpg');
      expect(result.blocks[2].text, '第二段');
      expect(result.content, '第一段\n第二段');
    });
  });
}
