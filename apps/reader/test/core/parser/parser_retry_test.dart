/// 解析层瞬态错误判定与有限重试的单元测试。
///
/// 覆盖 `isRetryableParserError` 的分类矩阵，以及 `runWithParserRetry` 的
/// 重试次数、不可重试短路、超时转换、竞态守卫与非解析异常透传。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/parser/parser.dart';

ParserException _httpError({int? statusCode}) => ParserException(
  kind: ParserErrorKind.http,
  phase: 'explore',
  message: '网络异常',
  statusCode: statusCode,
);

ParserException _evalError(String code, {Object? cause, String? reasonCode}) =>
    ParserException(
      kind: ParserErrorKind.ruleEvaluation,
      phase: 'explore',
      message: '规则求值失败',
      cause: cause,
      diagnostic: JsDiagnostic(
        code: code,
        message: '规则求值失败',
        reasonCode: reasonCode,
      ),
    );

void main() {
  group('isRetryableParserError', () {
    test('http 归为可重试', () {
      expect(isRetryableParserError(_httpError(statusCode: 503)), isTrue);
    });

    test('瞬态诊断码（E_HTTP/E_TIMEOUT/E_HOST_TIMEOUT）可重试', () {
      expect(
        isRetryableParserError(_evalError(RuleDiagnosticCode.http)),
        isTrue,
      );
      expect(
        isRetryableParserError(_evalError(RuleDiagnosticCode.timeout)),
        isTrue,
      );
      expect(
        isRetryableParserError(_evalError(RuleDiagnosticCode.hostTimeout)),
        isTrue,
      );
    });

    test('cause 为 TimeoutException 可重试', () {
      expect(
        isRetryableParserError(
          _evalError('E_OTHER', cause: TimeoutException('逐源超时')),
        ),
        isTrue,
      );
    });

    test('格式错误、无匹配、缺规则、能力未接入、JS 异常不可重试', () {
      expect(
        isRetryableParserError(
          const ParserException(
            kind: ParserErrorKind.invalidFormat,
            phase: 'explore',
            message: '格式错误',
          ),
        ),
        isFalse,
      );
      expect(
        isRetryableParserError(
          const ParserException(
            kind: ParserErrorKind.emptyResult,
            phase: 'search',
            message: '无匹配',
          ),
        ),
        isFalse,
      );
      expect(
        isRetryableParserError(
          const ParserException(
            kind: ParserErrorKind.ruleMissing,
            phase: 'search',
            message: '缺少规则',
          ),
        ),
        isFalse,
      );
      expect(
        isRetryableParserError(
          _evalError(RuleDiagnosticCode.capabilityUnsupported),
        ),
        isFalse,
      );
      expect(
        isRetryableParserError(_evalError(RuleDiagnosticCode.jsException)),
        isFalse,
      );
      expect(
        isRetryableParserError(_evalError(RuleDiagnosticCode.cancelled)),
        isFalse,
      );
      expect(
        isRetryableParserError(
          _evalError(
            RuleDiagnosticCode.permissionDenied,
            reasonCode: 'private_network_denied',
          ),
        ),
        isFalse,
      );
      expect(
        isRetryableParserError(_evalError(RuleDiagnosticCode.noMatch)),
        isFalse,
      );
    });
  });

  group('runWithParserRetry', () {
    const policy = ParserRetryPolicy(
      timeout: Duration(seconds: 1),
      maxRetries: 2,
      retryDelay: Duration.zero,
    );

    test('首次可重试失败后重试成功并记录重试次数', () async {
      var calls = 0;
      final outcome = await runWithParserRetry<String>(
        () async {
          calls++;
          if (calls == 1) throw _httpError();
          return 'ok';
        },
        policy: policy,
        phase: 'explore',
      );

      expect(outcome.succeeded, isTrue);
      expect(outcome.value, 'ok');
      expect(outcome.retries, 1);
      expect(calls, 2);
    });

    test('不可重试错误不重试', () async {
      var calls = 0;
      final outcome = await runWithParserRetry<String>(
        () async {
          calls++;
          throw const ParserException(
            kind: ParserErrorKind.invalidFormat,
            phase: 'explore',
            message: '格式错误',
          );
        },
        policy: policy,
        phase: 'explore',
      );

      expect(outcome.succeeded, isFalse);
      expect(outcome.error!.kind, ParserErrorKind.invalidFormat);
      expect(outcome.retries, 0);
      expect(calls, 1);
    });

    test('destination_unverified（E_HTTP）重试，权限拒绝 0 次重试', () async {
      var dnsCalls = 0;
      final dnsOutcome = await runWithParserRetry<String>(
        () async {
          dnsCalls++;
          throw _evalError(
            RuleDiagnosticCode.http,
            reasonCode: 'destination_unverified',
          );
        },
        policy: policy,
        phase: 'explore',
      );

      expect(dnsOutcome.succeeded, isFalse);
      expect(dnsOutcome.retries, 2);
      expect(dnsCalls, 3);
      expect(
        dnsOutcome.error!.diagnostic?.reasonCode,
        'destination_unverified',
      );

      var deniedCalls = 0;
      final deniedOutcome = await runWithParserRetry<String>(
        () async {
          deniedCalls++;
          throw _evalError(
            RuleDiagnosticCode.permissionDenied,
            reasonCode: 'private_network_denied',
          );
        },
        policy: policy,
        phase: 'explore',
      );

      expect(deniedOutcome.succeeded, isFalse);
      expect(deniedOutcome.retries, 0);
      expect(deniedCalls, 1);
      expect(
        deniedOutcome.error!.diagnostic?.code,
        RuleDiagnosticCode.permissionDenied,
      );
    });

    test('一直可重试失败时用尽 maxRetries 并保留最后一次错误', () async {
      var calls = 0;
      final outcome = await runWithParserRetry<String>(
        () async {
          calls++;
          throw _httpError(statusCode: 502);
        },
        policy: policy,
        phase: 'explore',
      );

      expect(outcome.succeeded, isFalse);
      expect(outcome.error!.kind, ParserErrorKind.http);
      expect(outcome.error!.statusCode, 502);
      expect(outcome.retries, 2);
      expect(calls, 3);
    });

    test('单次尝试超时被转成可重试的 http 解析异常', () async {
      const short = ParserRetryPolicy(
        timeout: Duration(milliseconds: 20),
        maxRetries: 1,
        retryDelay: Duration.zero,
      );
      var calls = 0;
      final outcome = await runWithParserRetry<String>(
        () async {
          calls++;
          await Completer<void>().future;
          return 'never';
        },
        policy: short,
        phase: 'search',
      );

      expect(calls, 2);
      expect(outcome.retries, 1);
      expect(outcome.error!.kind, ParserErrorKind.http);
      expect(outcome.error!.phase, 'search');
      expect(outcome.error!.cause, isA<TimeoutException>());
    });

    test('shouldRetry 返回 false 时立即停止重试', () async {
      var calls = 0;
      final outcome = await runWithParserRetry<String>(
        () async {
          calls++;
          throw _httpError();
        },
        policy: policy,
        phase: 'explore',
        shouldRetry: () => false,
      );

      expect(calls, 1);
      expect(outcome.retries, 0);
      expect(outcome.succeeded, isFalse);
    });

    test('非解析异常不会被重试也不会被吞掉', () async {
      var calls = 0;
      await expectLater(
        runWithParserRetry<String>(
          () async {
            calls++;
            throw StateError('boom');
          },
          policy: policy,
          phase: 'explore',
        ),
        throwsA(isA<StateError>()),
      );
      expect(calls, 1);
    });
  });
}
