import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/parser/parser_exception.dart';
import 'package:legado_cross/core/services/source_operation_log.dart';

void main() {
  group('SourceOperationLog 详情与堆栈', () {
    test('事件行下方输出详情与堆栈摘要，并脱敏、限制帧数', () async {
      final log = SourceOperationLog();
      final stack = List.generate(
        9,
        (index) => '#$index main (package:app/a.dart:$index:1)',
      ).join('\n');
      await log.run('发现', () async {
        log.note(
          '发现分类',
          code: '失败',
          field: '#1 测试源',
          count: 0,
          error: const ParserException(
            kind: ParserErrorKind.http,
            phase: 'explore',
            message: 'HTTP 状态码 500',
          ),
          detail:
              'kind=http phase=explore msg=password=hunter2 '
              'url=https://example.test/path?token=abc',
          stack: stack,
        );
      });
      final text = log.lines().join('\n');
      expect(text, contains('错误:解析失败(网络)'));
      expect(text, contains('↳ 详情:'));
      expect(text, contains('kind=http phase=explore'));
      expect(text, contains('password=***'));
      expect(text, isNot(contains('hunter2')));
      expect(text, contains('https://example.test/…'));
      expect(text, isNot(contains('/path')));
      expect(text, isNot(contains('token=abc')));
      expect(text, contains('↳ 堆栈:'));
      expect(text, contains('#5 main'));
      expect(text, isNot(contains('#6 main')));
      log.dispose();
    });

    test('detail 过长时截断到 400 字以内且不影响主行', () async {
      final log = SourceOperationLog();
      final longDetail = '原因' * 300;
      await log.run('发现', () async {
        log.note('发现分类', code: '失败', detail: longDetail);
      });
      final lines = log.lines();
      expect(lines.any((line) => line.contains('↳ 详情:')), isTrue);
      final detailLine = lines.firstWhere((line) => line.contains('↳ 详情:'));
      expect(detailLine.length, lessThanOrEqualTo(430));
      expect(detailLine, endsWith('…'));
      log.dispose();
    });

    test('mark 在操作 Zone 内同样记录详情与堆栈', () async {
      final log = SourceOperationLog();
      await log.run('搜索', () async {
        SourceOperationLog.mark(
          '搜索失败',
          code: '失败',
          field: '测试源',
          detail: 'phase=search cookie=session-1',
          stack: '#0 parse\n#1 search',
        );
      });
      final text = log.lines().join('\n');
      expect(text, contains('↳ 详情: phase=search cookie=***'));
      expect(text, contains('↳ 堆栈: #0 parse | #1 search'));
      log.dispose();
    });

    test('ParserException 分类按 kind / outcome / 诊断码细分', () async {
      final cases = <(ParserException, String)>[
        (
          const ParserException(
            kind: ParserErrorKind.http,
            phase: 'search',
            message: 'HTTP 状态码 500',
          ),
          '解析失败(网络)',
        ),
        (
          ParserException(
            kind: ParserErrorKind.http,
            phase: 'search',
            message: 'HTTP 状态码 500',
            cause: TimeoutException('slow'),
          ),
          '解析失败(超时)',
        ),
        (
          ParserException.fromDiagnostic(
            diagnostic: const JsDiagnostic(
              code: RuleDiagnosticCode.riskControl,
              message: 'HTTP 状态码 403',
              reasonCode: RuleDiagnosticCode.riskControlReason,
            ),
            phase: 'search',
            statusCode: 403,
          ),
          '解析失败(风控)',
        ),
        (
          ParserException.fromDiagnostic(
            diagnostic: const JsDiagnostic(
              code: RuleDiagnosticCode.riskControl,
              message: '站点要求人机验证，当前请求被拦截',
              reasonCode: RuleDiagnosticCode.riskControlChallengeReason,
            ),
            phase: 'search',
            statusCode: 403,
          ),
          '解析失败(风控)',
        ),
        (
          const ParserException(
            kind: ParserErrorKind.http,
            phase: 'search',
            message: 'HTTP 状态码 429',
            statusCode: 429,
          ),
          '解析失败(风控)',
        ),
        (
          const ParserException(
            kind: ParserErrorKind.ruleEvaluation,
            phase: 'explore',
            message: '规则求值异常',
          ),
          '解析失败(JS异常)',
        ),
        (
          const ParserException(
            kind: ParserErrorKind.invalidFormat,
            phase: 'explore',
            message: 'exploreUrl 不是合法 JSON',
          ),
          '解析失败(格式错误)',
        ),
        (
          const ParserException(
            kind: ParserErrorKind.ruleMissing,
            phase: 'search',
            message: '缺少规则字段',
          ),
          '解析失败(规则缺失)',
        ),
        (
          const ParserException(
            kind: ParserErrorKind.emptyResult,
            phase: 'explore',
            message: '未匹配到结果',
          ),
          '解析失败(无匹配)',
        ),
        (
          ParserException.fromDiagnostic(
            diagnostic: const JsDiagnostic(
              code: RuleDiagnosticCode.capabilityUnsupported,
              message: '能力未接入',
            ),
            phase: 'explore',
          ),
          '解析失败(能力缺失)',
        ),
        (
          ParserException.fromDiagnostic(
            diagnostic: const JsDiagnostic(
              code: RuleDiagnosticCode.jsException,
              message: '脚本异常',
            ),
            phase: 'explore',
          ),
          '解析失败(JS异常)',
        ),
        (
          ParserException.fromDiagnostic(
            diagnostic: const JsDiagnostic(
              code: RuleDiagnosticCode.timeout,
              message: '超时',
            ),
            phase: 'explore',
          ),
          '解析失败(超时)',
        ),
        (
          ParserException.fromDiagnostic(
            diagnostic: const JsDiagnostic(
              code: RuleDiagnosticCode.ruleMissing,
              message: '缺规则',
            ),
            phase: 'explore',
          ),
          '解析失败(规则缺失)',
        ),
      ];
      for (final (error, expected) in cases) {
        final log = SourceOperationLog();
        try {
          await log.run('测试', () async => throw error);
        } catch (_) {
          // run 原样 rethrow。
        }
        expect(
          log.lines().join('\n'),
          contains('错误:$expected'),
          reason: '${error.kind.name}/${error.phase} 应归类为 $expected',
        );
        log.dispose();
      }
    });

    test('describeError 只输出结构化字段，不含 url / rule 原文', () {
      const error = ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: 'search',
        message: '缺少规则字段 ruleSearch.bookList',
        field: 'ruleSearch.bookList',
        rule: 'private rule body',
        url: 'https://example.test/secret?token=abc',
        statusCode: 500,
      );
      final detail = SourceOperationLog.describeError(error, prefix: '#1 测试源');
      expect(detail, contains('#1 测试源'));
      expect(detail, contains('kind=ruleMissing'));
      expect(detail, contains('phase=search'));
      expect(detail, contains('field=ruleSearch.bookList'));
      expect(detail, contains('status=500'));
      expect(detail, isNot(contains('private rule body')));
      expect(detail, isNot(contains('token=abc')));
    });

    test('describeError 输出白名单化的 reason 码，未知原因归 unknown', () {
      final known = ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.permissionDenied,
          message: '权限拒绝',
          reasonCode: 'private_network_denied',
        ),
        phase: 'explore',
        field: 'exploreUrl',
      );
      final knownDetail = SourceOperationLog.describeError(known);
      expect(knownDetail, contains('code=E_PERMISSION_DENIED'));
      expect(knownDetail, contains('reason=private_network_denied'));

      final risk = ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.riskControl,
          message: 'HTTP 状态码 403',
          reasonCode: RuleDiagnosticCode.riskControlReason,
        ),
        phase: 'search',
        statusCode: 403,
      );
      final riskDetail = SourceOperationLog.describeError(risk);
      expect(riskDetail, contains('code=E_RISK_CONTROL'));
      expect(riskDetail, contains('reason=risk_control'));
      expect(riskDetail, contains('status=403'));

      final challenge = ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.riskControl,
          message: '站点要求人机验证，当前请求被拦截',
          reasonCode: RuleDiagnosticCode.riskControlChallengeReason,
        ),
        phase: 'search',
        statusCode: 403,
      );
      final challengeDetail = SourceOperationLog.describeError(challenge);
      expect(challengeDetail, contains('code=E_RISK_CONTROL'));
      expect(challengeDetail, contains('reason=challenge'));
      expect(challengeDetail, contains('status=403'));
      expect(challengeDetail, isNot(contains('reason=unknown')));

      final unknown = ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.jsException,
          message: '失败',
          reasonCode: 'https://secret.example/?token=abc',
        ),
        phase: 'explore',
      );
      final unknownDetail = SourceOperationLog.describeError(unknown);
      expect(unknownDetail, contains('reason=unknown'));
      expect(unknownDetail, isNot(contains('secret.example')));
      expect(unknownDetail, isNot(contains('token=abc')));

      // 没有 reasonCode 时不输出 reason 字段。
      const noReason = ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: 'search',
        message: '缺少规则',
      );
      expect(
        SourceOperationLog.describeError(noReason),
        isNot(contains('reason=')),
      );
    });
  });
}
