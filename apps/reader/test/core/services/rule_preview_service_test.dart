import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/rule_preview_service.dart';

const String _html = '''
<div class="book">
  <h1 class="title">斗破苍穹</h1>
  <p class="author">天蚕土豆</p>
  <ul class="list">
    <li class="item">甲</li>
    <li class="item">乙</li>
  </ul>
</div>
''';

void main() {
  const service = RulePreviewService();

  group('RulePreviewResult 基础结构', () {
    test('公开常量符合约定', () {
      expect(RulePreviewService.maxHtmlBytes, 256 * 1024);
      expect(RulePreviewService.maxRuleLength, 8 * 1024);
      expect(RulePreviewService.previewTimeout, const Duration(seconds: 2));
      expect(RulePreviewService.errorInvalidArgument, 'E_INVALID_ARGUMENT');
      expect(RulePreviewService.errorInputTooLarge, 'E_INPUT_TOO_LARGE');
      expect(RulePreviewService.errorJsNotSupported, 'E_JS_NOT_SUPPORTED');
      expect(RulePreviewService.errorTimeout, 'E_TIMEOUT');
      expect(RulePreviewService.errorPreviewFailed, 'E_PREVIEW_FAILED');
    });

    test('默认构造与 toJson 字段完整', () {
      const result = RulePreviewResult(ok: true);
      expect(result.count, 0);
      expect(result.matchType, 'empty');
      expect(result.length, 0);
      expect(result.valuesPreview, isEmpty);
      expect(result.diagnostics, isEmpty);
      final json = result.toJson();
      expect(
        json.keys.toSet(),
        <String>{
          'ok',
          'errorCode',
          'message',
          'count',
          'matchType',
          'length',
          'valuesPreview',
          'diagnostics',
        },
      );
      expect(json['ok'], true);
      expect(json['errorCode'], isNull);
      expect(json['message'], isNull);
    });

    test('诊断条目 toJson 只含 code/field/message', () {
      const diagnostic = RulePreviewDiagnostic(
        code: RuleDiagnosticCodeForTest.noMatch,
        field: 'name',
        message: '无匹配',
      );
      expect(diagnostic.toJson(), <String, Object?>{
        'code': 'E_NO_MATCH',
        'field': 'name',
        'message': '无匹配',
      });
    });
  });

  group('RulePreviewService.preview', () {
    test('CSS 默认规则命中返回单值预览', () async {
      final result = await service.preview(
        rule: '.title@text',
        field: 'name',
        html: _html,
        baseUrl: 'https://example.com/book/1',
      );
      expect(result.ok, isTrue);
      expect(result.errorCode, isNull);
      expect(result.message, isNull);
      expect(result.count, 1);
      expect(result.matchType, 'string');
      expect(result.length, 4);
      expect(result.valuesPreview, <String>['斗破苍穹']);
      expect(result.diagnostics, isEmpty);
      final json = result.toJson();
      expect(json['ok'], true);
      expect(json['matchType'], 'string');
      expect(json['valuesPreview'], <String>['斗破苍穹']);
      expect(json['count'], 1);
    });

    test('@css: 显式前缀与 mode=all 返回列表预览', () async {
      final result = await service.preview(
        rule: '@css:.item@text',
        field: 'bookList',
        html: _html,
        mode: 'all',
      );
      expect(result.ok, isTrue);
      expect(result.errorCode, isNull);
      expect(result.count, 2);
      expect(result.matchType, 'list');
      expect(result.valuesPreview, <String>['甲', '乙']);
      expect(result.length, 2);
      expect(result.toJson()['matchType'], 'list');
    });

    test('无匹配返回空结果且不算错误', () async {
      final result = await service.preview(
        rule: '.missing@text',
        field: 'name',
        html: _html,
      );
      expect(result.ok, isTrue);
      expect(result.errorCode, isNull);
      expect(result.count, 0);
      expect(result.matchType, 'empty');
      expect(result.length, 0);
      expect(result.valuesPreview, isEmpty);
    });

    test('含 JS 标记的规则一律拒绝且不执行', () async {
      final rules = <String>[
        '@js:result',
        '<js>result</js>',
        '{{baseUrl}}',
        '.title@text\n@js:result',
      ];
      for (final rule in rules) {
        final result = await service.preview(
          rule: rule,
          field: 'content',
          html: _html,
        );
        expect(result.ok, isFalse, reason: rule);
        expect(result.errorCode, 'E_JS_NOT_SUPPORTED', reason: rule);
        expect(result.count, 0, reason: rule);
        expect(result.matchType, 'empty', reason: rule);
        expect(result.length, 0, reason: rule);
        expect(result.valuesPreview, isEmpty, reason: rule);
        expect(result.diagnostics, hasLength(1), reason: rule);
        expect(
          result.diagnostics.single.code,
          'E_JS_NOT_SUPPORTED',
          reason: rule,
        );
        expect(result.diagnostics.single.field, 'content', reason: rule);
      }
    });

    test('HTML 超过 256 KiB 拒绝', () async {
      final html = 'a' * (RulePreviewService.maxHtmlBytes + 1);
      final result = await service.preview(
        rule: '.title@text',
        field: 'name',
        html: html,
      );
      expect(result.ok, isFalse);
      expect(result.errorCode, 'E_INPUT_TOO_LARGE');
      expect(result.count, 0);
      expect(result.matchType, 'empty');
      expect(result.diagnostics.single.code, 'E_INPUT_TOO_LARGE');
    });

    test('HTML 恰好 256 KiB 可以试跑', () async {
      final html = 'a' * RulePreviewService.maxHtmlBytes;
      final result = await service.preview(
        rule: 'p@text',
        field: 'content',
        html: html,
      );
      expect(result.ok, isTrue);
      expect(result.errorCode, isNull);
      expect(result.count, 0);
      expect(result.matchType, 'empty');
    });

    test('规则超过 8 KiB 拒绝', () async {
      final rule = 'a' * (RulePreviewService.maxRuleLength + 1);
      final result = await service.preview(
        rule: rule,
        field: 'name',
        html: _html,
      );
      expect(result.ok, isFalse);
      expect(result.errorCode, 'E_INVALID_ARGUMENT');
      expect(result.diagnostics.single.code, 'E_INVALID_ARGUMENT');
    });

    test('空规则或空内容拒绝', () async {
      final emptyRule = await service.preview(
        rule: '',
        field: 'name',
        html: _html,
      );
      expect(emptyRule.ok, isFalse);
      expect(emptyRule.errorCode, 'E_INVALID_ARGUMENT');
      expect(emptyRule.count, 0);

      final blankRule = await service.preview(
        rule: '   ',
        field: 'name',
        html: _html,
      );
      expect(blankRule.ok, isFalse);
      expect(blankRule.errorCode, 'E_INVALID_ARGUMENT');

      final emptyHtml = await service.preview(
        rule: '.title@text',
        field: 'name',
        html: '',
      );
      expect(emptyHtml.ok, isFalse);
      expect(emptyHtml.errorCode, 'E_INVALID_ARGUMENT');
      expect(emptyHtml.diagnostics.single.field, 'name');
    });

    test('非法 mode 返回 E_INVALID_ARGUMENT', () async {
      final result = await service.preview(
        rule: '.title@text',
        field: 'name',
        html: _html,
        mode: 'unknown',
      );
      expect(result.ok, isFalse);
      expect(result.errorCode, 'E_INVALID_ARGUMENT');
    });

    test('预览截断到 200 字符且 length 保留原始总长', () async {
      final long = 'x' * 500;
      final result = await service.preview(
        rule: 'p@text',
        field: 'content',
        html: '<p>$long</p>',
        mode: 'all',
      );
      expect(result.ok, isTrue);
      expect(result.count, 1);
      expect(result.matchType, 'list');
      expect(result.length, 500);
      expect(result.valuesPreview.single.length, 200);
      expect(result.valuesPreview.single.endsWith('…'), isTrue);
      expect(result.valuesPreview.single.startsWith('x' * 199), isTrue);
    });

    test('不返回页面正文、规则原文或原始异常信息', () async {
      const marker = 'SECRET_BODY_MARKER_9f3a';
      final noMatch = await service.preview(
        rule: '.missing@text',
        field: 'name',
        html: '<div>$marker</div>',
      );
      final noMatchJson = noMatch.toJson().toString();
      expect(noMatchJson.contains(marker), isFalse);
      expect(noMatchJson.contains('.missing@text'), isFalse);

      final jsRejected = await service.preview(
        rule: '@js:$marker',
        field: 'content',
        html: '<div>$marker</div>',
      );
      final jsJson = jsRejected.toJson().toString();
      expect(jsJson.contains(marker), isFalse);
      expect(jsJson.contains('@js:'), isFalse);
    });

    test('字段名按白名单过滤', () async {
      final result = await service.preview(
        rule: '',
        field: r'bad field<$(x)>',
        html: _html,
      );
      expect(result.ok, isFalse);
      expect(result.diagnostics.single.field, 'badfieldx');
      expect(result.toJson().toString().contains(r'<$('), isFalse);
    });
  });
}

/// 测试内使用的错误码字面量（避免依赖内部常量命名）。
abstract final class RuleDiagnosticCodeForTest {
  static const String noMatch = 'E_NO_MATCH';
}
