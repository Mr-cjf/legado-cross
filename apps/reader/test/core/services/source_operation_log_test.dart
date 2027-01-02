import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/logging/app_logger.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/parser/parser_exception.dart';
import 'package:legado_cross/core/services/source_operation_log.dart';

class _RecordingLogger implements AppLogger {
  final List<LogEvent> events = <LogEvent>[];
  bool throwOnEmit = false;

  @override
  void emit(LogEvent event) {
    events.add(event);
    if (throwOnEmit) throw StateError('logger boom');
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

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

  group('SourceOperationLog 统一日志投影', () {
    test('完成的操作不产生事件，文本行格式与返回值保持不变', () async {
      final logger = _RecordingLogger();
      final log = SourceOperationLog(logger: logger);
      final value = await log.run('搜索', () async {
        log.note('搜索', code: '完成', count: 3);
        return 42;
      });
      expect(value, 42);
      expect(logger.events, isEmpty);
      final lines = log.lines();
      expect(lines.first, contains('#1 [开始] 搜索'));
      expect(lines.last, contains('#1 [完成] 搜索'));
      expect(lines.join('\n'), isNot(contains('op-1')));
      log.dispose();
    });

    test('异常操作投影为 SOURCE_FAILED，带耗时与固定类别，不带异常原文', () async {
      final logger = _RecordingLogger();
      final log = SourceOperationLog(logger: logger);
      await expectLater(
        log.run('搜索', () async {
          throw TimeoutException('token=sentinel-secret');
        }),
        throwsA(isA<TimeoutException>()),
      );
      expect(logger.events, hasLength(1));
      final event = logger.events.single;
      expect(event.code, LogCode.sourceFailed);
      expect(event.module, LogModule.source);
      expect(event.level, LogLevel.error);
      expect(event.taskId, 'op-1');
      expect(event.errorCategory, LogErrorCategory.timeout);
      expect(event.upstreamCode, isNull);
      expect(event.durationMs, isNotNull);
      expect(event.durationMs!, greaterThanOrEqualTo(0));
      expect(event.durationMs!, lessThanOrEqualTo(logMaxDurationMs));
      expect(event.toJsonLine(), isNot(contains('sentinel')));
      log.dispose();
    });

    test('解析与 JS 异常分别投影 PARSE_FAILED / JS_FAILED，仅带白名单 upstreamCode', () async {
      final logger = _RecordingLogger();
      final log = SourceOperationLog(logger: logger);
      await expectLater(
        log.run(
          '目录',
          () async => throw ParserException.fromDiagnostic(
            diagnostic: const JsDiagnostic(
              code: RuleDiagnosticCode.ruleMissing,
              message: '缺少规则 ruleToc.list 与正文 sentinel-message',
            ),
            phase: 'toc',
          ),
        ),
        throwsA(isA<ParserException>()),
      );
      await expectLater(
        log.run(
          '正文',
          () async => throw ParserException.fromDiagnostic(
            diagnostic: const JsDiagnostic(
              code: RuleDiagnosticCode.jsException,
              message: '脚本异常 token=sentinel-token',
            ),
            phase: 'content',
          ),
        ),
        throwsA(isA<ParserException>()),
      );
      await expectLater(
        log.run(
          '发现',
          () async => throw const ParserException(
            kind: ParserErrorKind.http,
            phase: 'explore',
            message: 'HTTP 状态码 500 sentinel-http',
          ),
        ),
        throwsA(isA<ParserException>()),
      );
      expect(logger.events, hasLength(3));
      final first = logger.events[0];
      expect(first.code, LogCode.parseFailed);
      expect(first.module, LogModule.parser);
      expect(first.level, LogLevel.error);
      expect(first.taskId, 'op-1');
      expect(first.errorCategory, LogErrorCategory.parse);
      expect(first.upstreamCode, LogUpstreamCode.ruleMissing);
      final second = logger.events[1];
      expect(second.code, LogCode.jsFailed);
      expect(second.module, LogModule.js);
      expect(second.level, LogLevel.error);
      expect(second.taskId, 'op-2');
      expect(second.errorCategory, LogErrorCategory.js);
      expect(second.upstreamCode, LogUpstreamCode.jsException);
      final third = logger.events[2];
      expect(third.code, LogCode.parseFailed);
      expect(third.taskId, 'op-3');
      expect(third.errorCategory, LogErrorCategory.http);
      expect(third.upstreamCode, isNull);
      for (final event in logger.events) {
        final line = event.toJsonLine();
        expect(line, isNot(contains('sentinel')));
        expect(line, isNot(contains('token')));
        expect(line, isNot(contains('ruleToc')));
      }
      log.dispose();
    });

    test('note 记录的失败/部分失败/取消在 run 边界各投影一条事件', () async {
      final logger = _RecordingLogger();
      final log = SourceOperationLog(logger: logger);
      await log.run('搜索', () async {
        log.note(
          '搜索失败',
          code: 'fail',
          error: TimeoutException('slow'),
          detail: 'sentinel-detail password=hunter2',
          stack: '#0 sentinelFrame',
        );
      });
      await log.run('发现', () async {
        log.note('发现分类', code: '部分失败');
      });
      await log.run('正文', () async {
        log.note('正文取消', code: '取消');
      });
      expect(
        logger.events
            .map((e) => (e.code, e.level, e.errorCategory, e.taskId))
            .toList(),
        [
          (
            LogCode.sourceFailed,
            LogLevel.error,
            LogErrorCategory.timeout,
            'op-1',
          ),
          (
            LogCode.sourceFailed,
            LogLevel.warn,
            LogErrorCategory.unknown,
            'op-2',
          ),
          (
            LogCode.sourceFailed,
            LogLevel.warn,
            LogErrorCategory.cancelled,
            'op-3',
          ),
        ],
      );
      for (final event in logger.events) {
        expect(event.durationMs, isNotNull);
        final line = event.toJsonLine();
        expect(line, isNot(contains('sentinel')));
        expect(line, isNot(contains('hunter2')));
      }
      log.dispose();
    });

    test('投影事件可被严格解析，只含契约允许字段，不复制详情与堆栈', () async {
      final logger = _RecordingLogger();
      final log = SourceOperationLog(logger: logger);
      await log.run('搜索', () async {
        log.note(
          '搜索失败',
          code: 'fail',
          error: TimeoutException('timeout'),
          detail:
              'sentinel-detail password=hunter2 '
              'https://secret.example/p?token=abc',
          stack: '#0 sentinelFrame (file:///C:/sentinel/path.dart:1:1)',
        );
      });
      final event = logger.events.single;
      final line = event.toJsonLine();
      final decoded = jsonDecode(line) as Map<String, Object?>;
      expect(LogEvent.fromJson(decoded), event);
      final allowed = <String>{
        'schemaVersion',
        'timestamp',
        'level',
        'module',
        'code',
        for (final field in event.code.allowedFields) field.name,
      };
      expect(decoded.keys.toSet().difference(allowed), isEmpty);
      for (final sentinel in <String>[
        'sentinel-detail',
        'hunter2',
        'secret.example',
        'sentinelFrame',
        'sentinel/path',
        '↳',
        '详情',
        '堆栈',
      ]) {
        expect(line, isNot(contains(sentinel)));
      }
      log.dispose();
    });

    test('taskId 按操作号会话内派生（op-n），跨实例不关联、不写回文本行', () async {
      final logger1 = _RecordingLogger();
      final log1 = SourceOperationLog(logger: logger1);
      await log1.run('搜索', () async {
        log1.note('搜索失败', code: 'fail');
      });
      await log1.run('搜索', () async {
        log1.note('搜索失败', code: 'fail');
      });
      expect(logger1.events.map((e) => e.taskId).toList(), ['op-1', 'op-2']);
      expect(log1.lines().join('\n'), isNot(contains('op-1')));
      final logger2 = _RecordingLogger();
      final log2 = SourceOperationLog(logger: logger2);
      await log2.run('搜索', () async {
        log2.note('搜索失败', code: 'fail');
      });
      expect(logger2.events.single.taskId, 'op-1');
      log1.dispose();
      log2.dispose();
    });

    test('页面隔离：各自注入的记录器互不串线，晚到异步 note 不产生新事件', () async {
      final loggerA = _RecordingLogger();
      final loggerB = _RecordingLogger();
      final logA = SourceOperationLog(logger: loggerA);
      final logB = SourceOperationLog(logger: loggerB);
      await logA.run('搜索', () async {
        logB.note('独立事件', code: '失败');
        logA.note('搜索失败', code: 'fail', error: TimeoutException('slow'));
      });
      expect(loggerA.events, hasLength(1));
      expect(loggerA.events.single.taskId, 'op-1');
      expect(loggerB.events, isEmpty);
      expect(logB.lines().join('\n'), isNot(contains('搜索失败')));
      expect(logB.lines().join('\n'), contains('独立事件'));
      await logB.run('目录', () async {
        logB.note('目录失败', code: 'fail', error: const SocketException('x'));
      });
      expect(loggerB.events, hasLength(1));
      expect(loggerB.events.single.taskId, 'op-1');
      expect(loggerA.events, hasLength(1));
      expect(logA.lines().join('\n'), isNot(contains('目录失败')));
      late void Function() lateNote;
      await logA.run('延迟', () async {
        lateNote = () => logA.note('迟到事件', code: '失败');
      });
      lateNote();
      expect(loggerA.events, hasLength(1));
      expect(logA.lines().join('\n'), contains('迟到事件'));
      logA.dispose();
      logB.dispose();
    });

    test('dispose 后不产生事件；未注入时走 NoopLogger，既有行为不变', () async {
      final logger = _RecordingLogger();
      final log = SourceOperationLog(logger: logger);
      log.dispose();
      final value = await log.run('搜索', () async => 'ok');
      expect(value, 'ok');
      expect(logger.events, isEmpty);
      final plain = SourceOperationLog();
      expect(identical(plain.logger, NoopLogger.instance), isTrue);
      final result = await plain.run('搜索', () async => 7);
      expect(result, 7);
      expect(plain.lines().last, contains('[完成] 搜索'));
      plain.dispose();
    });

    test('logger 抛错不影响业务返回值与原异常传播', () async {
      final logger = _RecordingLogger()..throwOnEmit = true;
      final log = SourceOperationLog(logger: logger);
      final value = await log.run('搜索', () async {
        log.note('搜索失败', code: 'fail');
        return 'ok';
      });
      expect(value, 'ok');
      expect(logger.events, hasLength(1));
      final logger2 = _RecordingLogger()..throwOnEmit = true;
      final log2 = SourceOperationLog(logger: logger2);
      await expectLater(
        log2.run('搜索', () async => throw StateError('business sentinel')),
        throwsA(isA<StateError>()),
      );
      expect(logger2.events, hasLength(1));
      log.dispose();
      log2.dispose();
    });
  });
}
