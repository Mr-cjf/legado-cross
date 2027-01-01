import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/regex_rule.dart';

/// `replaceRegex` 的 `@js:` 形态：脚本以当前正文为 `result`，返回的字符串
/// 即替换后的正文；脚本失败时保留原文（不破坏正文展示）。
void main() {
  group('replaceRegex 的 @js: 形态', () {
    test('@js: 脚本以当前正文为 result，返回字符串即替换后正文', () async {
      const input = '正文开始。更新不易，速读谷看最新章节！正文结束。';
      const rule = '@js:\nresult.replace(/更新不易.+?看最新章节！/g, "")';
      final logs = <String>[];
      String? seenScript;
      String? seenResult;
      final outcome = await RegexRule.applyReplaceRule(
        input,
        rule,
        logs: logs,
        runJs: (script, result) async {
          seenScript = script;
          seenResult = result;
          return result.replaceAll(RegExp('更新不易.+?看最新章节！'), '');
        },
      );
      expect(seenScript, contains('result.replace'));
      expect(seenScript, contains('看最新章节'));
      expect(seenResult, input);
      expect(outcome.text, '正文开始。正文结束。');
      expect(outcome.degraded, isFalse);
      expect(outcome.error, isNull);
      expect(logs, isEmpty);
    });

    test('jsScriptOf 提取 @js: 与 <js> 脚本；非 JS 形态返回 null', () {
      expect(
        RegexRule.jsScriptOf(r'@js: result.replace(/广告/g, "")')?.trim(),
        r'result.replace(/广告/g, "")',
      );
      expect(
        RegexRule.jsScriptOf('  @js:\nresult.replace(/广告/g, "")'),
        '\nresult.replace(/广告/g, "")',
      );
      expect(
        RegexRule.jsScriptOf('<js>result.replace(/广告/g, "")</js>'),
        'result.replace(/广告/g, "")',
      );
      expect(RegexRule.jsScriptOf('##广告##'), isNull);
      expect(RegexRule.jsScriptOf('/广告/g'), isNull);
      expect(RegexRule.jsScriptOf('广告'), isNull);
    });

    test('<js>...</js> 形态同样走 JS 执行', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        '正文 广告 正文',
        '<js>result.replace(/广告/g, "")</js>',
        logs: logs,
        runJs: (script, result) async => result.replaceAll('广告', ''),
      );
      expect(outcome.text, '正文  正文');
      expect(outcome.degraded, isFalse);
      expect(outcome.error, isNull);
    });

    test('脚本返回空串时接受空串（正文被全部过滤），不降级为原文', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        '正文',
        r'@js: result.replace(/正文/g, "")',
        logs: logs,
        runJs: (script, result) async => '',
      );
      expect(outcome.text, '');
      expect(outcome.degraded, isFalse);
      expect(outcome.error, isNull);
      expect(logs, isEmpty);
    });

    test('未注入 JS 求值器时保留原文、记日志并标记 degraded', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        '正文 广告',
        r'@js: result.replace(/广告/g, "")',
        logs: logs,
      );
      expect(outcome.text, '正文 广告');
      expect(outcome.degraded, isTrue);
      expect(outcome.error, isNull);
      expect(logs.single, contains('未注入 JS 求值器'));
    });

    test('脚本抛错时保留原文、记日志并标记 degraded', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        '正文 广告',
        '@js: boom()',
        logs: logs,
        runJs: (script, result) async => throw StateError('Boom'),
      );
      expect(outcome.text, '正文 广告');
      expect(outcome.degraded, isTrue);
      expect(outcome.error, isNull);
      expect(logs.single, contains('保留原文'));
      expect(logs.single, contains('Boom'));
    });

    test('脚本结果不可用（返回 null）时保留原文', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        '正文 广告',
        '@js: result',
        logs: logs,
        runJs: (script, result) async => null,
      );
      expect(outcome.text, '正文 广告');
      expect(outcome.degraded, isTrue);
      expect(outcome.error, isNull);
      expect(logs.single, contains('保留原文'));
    });
  });

  group('replaceRegex 既有形态回归', () {
    test('##pattern##replacement 全量字面量替换', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        '广告甲 广告乙',
        '##广告##删',
        logs: logs,
      );
      expect(outcome.text, '删甲 删乙');
      expect(outcome.degraded, isFalse);
      expect(outcome.error, isNull);
      expect(logs, isEmpty);
    });

    test('##pattern## 删除全部匹配', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        '含广告文本',
        '##广告##',
        logs: logs,
      );
      expect(outcome.text, '含文本');
      expect(outcome.error, isNull);
    });

    test('/pattern/flags 形态：i 忽略大小写、s 让点跨行', () async {
      final logs = <String>[];
      expect(
        (await RegexRule.applyReplaceRule('xABCy', '/abc/i', logs: logs)).text,
        'xy',
      );
      expect(
        (await RegexRule.applyReplaceRule(
          '甲\n广告\n乙',
          '/甲.广告/s',
          logs: logs,
        )).text,
        '\n乙',
      );
      expect(
        (await RegexRule.applyReplaceRule('甲广告乙', '/广告/d', logs: logs)).text,
        '甲乙',
      );
      expect(logs, isEmpty);
    });

    test('裸正则形态删除匹配', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        'a1b2',
        r'\d',
        logs: logs,
      );
      expect(outcome.text, 'ab');
    });

    test('非法正则保留原文并把异常放进 error（调用方按 invalidFormat 报错）', () async {
      final logs = <String>[];
      final outcome = await RegexRule.applyReplaceRule(
        '正文',
        '##[##',
        logs: logs,
      );
      expect(outcome.text, '正文');
      expect(outcome.degraded, isFalse);
      expect(outcome.error, isNotNull);
      expect(logs.single, contains('正则语法错误'));
    });

    test('原有 RegexRule.replace 捕获组展开行为不变', () {
      final logs = <String>[];
      expect(
        RegexRule.replace('a1', r'(\d)', r'[$1]', replaceAll: true, logs: logs),
        'a[1]',
      );
      expect(logs, isEmpty);
    });
  });
}
