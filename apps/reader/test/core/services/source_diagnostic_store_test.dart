import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/app_logger.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';
import 'package:legado_cross/core/services/source_diagnostic_store.dart';

SourceDiagnosticRecord _record(
  String id, {
  String? sourceRef,
  String stage = 'search',
  String? bookSourceUrl,
  SourceDiagnosticStatus status = SourceDiagnosticStatus.success,
  String? reasonCode,
  String? errorCode,
  int durationMs = 1,
  DateTime? at,
}) => SourceDiagnosticRecord(
  id: id,
  traceId: 't',
  sourceRef: sourceRef,
  bookSourceUrl: bookSourceUrl,
  stage: stage,
  origin: 'user',
  at: at ?? DateTime.utc(2027, 1, 2),
  durationMs: durationMs,
  parse: SourceDiagnosticParse(reasonCode: reasonCode, errorCode: errorCode),
  status: status,
);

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
  test('record + query 过滤与分页', () {
    final store = SourceDiagnosticStore();
    store.record(_record('1', sourceRef: 's1', stage: 'search'));
    store.record(
      _record(
        '2',
        sourceRef: 's1',
        stage: 'toc',
        status: SourceDiagnosticStatus.failure,
        reasonCode: 'empty',
      ),
    );
    store.record(_record('3', sourceRef: 's2', stage: 'content'));
    expect(store.length, 3);
    expect(store.byId('2')?.id, '2');
    final page = store.query(sourceRef: 's1');
    expect(page.records.map((r) => r.id).toList(), ['2', '1']);
    final page2 = store.query(
      stage: 'toc',
      outcome: SourceDiagnosticStatus.failure,
    );
    expect(page2.records.map((r) => r.id).toList(), ['2']);
    final limited = store.query(limit: 1);
    expect(limited.records.length, 1);
    expect(limited.nextCursor, '1');
    final next = store.query(limit: 1, cursor: limited.nextCursor);
    expect(next.records.length, 1);
  });

  test('容量淘汰与每源上限', () {
    final store = SourceDiagnosticStore(maxTotal: 3, maxPerSource: 2);
    store.record(_record('a1', sourceRef: 'a'));
    store.record(_record('a2', sourceRef: 'a'));
    store.record(_record('a3', sourceRef: 'a'));
    expect(store.byId('a1'), isNull);
    expect(store.byId('a3')?.id, 'a3');
    store.record(_record('b1', sourceRef: 'b'));
    store.record(_record('b2', sourceRef: 'b'));
    expect(store.length, 3);
    expect(store.byId('a2'), isNull);
  });

  test('聚合按源+阶段', () {
    final store = SourceDiagnosticStore();
    store.record(_record('1', sourceRef: 's1', stage: 'search'));
    store.record(_record('2', sourceRef: 's1', stage: 'search', status: SourceDiagnosticStatus.failure, reasonCode: 'no_match', at: DateTime.utc(2027, 1, 3)));
    store.record(_record('3', sourceRef: 's1', stage: 'toc'));
    final agg = store.aggregate(sourceRef: 's1');
    final search = agg.buckets.firstWhere((b) => b.stage == 'search');
    expect(search.total, 2);
    expect(search.failures, 1);
    expect(search.successes, 1);
    expect(search.lastFailureReasonCode, 'no_match');
    expect(agg.buckets.length, 2);
  });

  test('关闭后不记录', () {
    final store = SourceDiagnosticStore();
    store.enabled = false;
    expect(store.record(_record('1')), isNull);
    expect(store.length, 0);
  });

  group('SourceDiagnosticStore 统一日志投影', () {
    test('注入 logger 的实例把失败阶段摘要投影为 PARSE_FAILED，只带白名单字段', () {
      final logger = _RecordingLogger();
      final store = SourceDiagnosticStore(logger: logger);
      final fitted = store.record(
        SourceDiagnosticRecord(
          id: 'sentinel-id',
          traceId: 'trace-sentinel',
          sourceRef: 'sentinel-ref',
          bookSourceUrl: 'https://sentinel.example/secret?token=abc',
          stage: 'search',
          origin: 'user',
          at: DateTime.utc(2027, 1, 2),
          durationMs: 42,
          parse: const SourceDiagnosticParse(
            field: 'ruleSearch.bookList',
            errorCode: 'E_RULE_MISSING',
            reasonCode: 'risk_control',
            safeMessage: 'sentinel-safe-message',
            hints: <String>['sentinel-hint'],
          ),
          status: SourceDiagnosticStatus.failure,
        ),
      );
      expect(fitted, isNotNull);
      // 记录本身不被改动（只读消费）。
      expect(fitted!.parse.field, 'ruleSearch.bookList');
      expect(fitted.parse.safeMessage, 'sentinel-safe-message');
      expect(fitted.bookSourceUrl, contains('sentinel.example'));
      expect(store.length, 1);
      expect(logger.events, hasLength(1));
      final event = logger.events.single;
      expect(event.code, LogCode.parseFailed);
      expect(event.module, LogModule.parser);
      expect(event.level, LogLevel.error);
      expect(event.errorCategory, LogErrorCategory.parse);
      expect(event.upstreamCode, LogUpstreamCode.ruleMissing);
      expect(event.durationMs, 42);
      expect(isValidLogTaskId(event.taskId!), isTrue);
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
        'sentinel',
        'ruleSearch',
        'risk_control',
        'https://',
        'trace-',
      ]) {
        expect(line, isNot(contains(sentinel)));
      }
    });

    test('白名单固定错误码 → errorCategory / 事件码映射（契约 §6.2）', () {
      final cases = <(String, LogCode, LogErrorCategory, LogUpstreamCode?)>[
        (
          'E_JS_EXCEPTION',
          LogCode.jsFailed,
          LogErrorCategory.js,
          LogUpstreamCode.jsException,
        ),
        (
          'E_TIMEOUT',
          LogCode.parseFailed,
          LogErrorCategory.timeout,
          LogUpstreamCode.timeout,
        ),
        (
          'E_BUDGET_EXCEEDED',
          LogCode.parseFailed,
          LogErrorCategory.timeout,
          LogUpstreamCode.budgetExceeded,
        ),
        (
          'E_WEBVIEW_TIMEOUT',
          LogCode.parseFailed,
          LogErrorCategory.timeout,
          LogUpstreamCode.webViewTimeout,
        ),
        (
          'E_CANCELLED',
          LogCode.parseFailed,
          LogErrorCategory.cancelled,
          LogUpstreamCode.cancelled,
        ),
        (
          'E_PERMISSION_DENIED',
          LogCode.parseFailed,
          LogErrorCategory.permission,
          LogUpstreamCode.permissionDenied,
        ),
        (
          'E_HTTP',
          LogCode.parseFailed,
          LogErrorCategory.http,
          LogUpstreamCode.http,
        ),
        (
          'E_RISK_CONTROL',
          LogCode.parseFailed,
          LogErrorCategory.risk,
          LogUpstreamCode.riskControl,
        ),
        (
          'E_CRYPTO',
          LogCode.parseFailed,
          LogErrorCategory.crypto,
          LogUpstreamCode.crypto,
        ),
        (
          'E_STORAGE',
          LogCode.parseFailed,
          LogErrorCategory.storage,
          LogUpstreamCode.storage,
        ),
        (
          'E_NO_MATCH',
          LogCode.parseFailed,
          LogErrorCategory.parse,
          LogUpstreamCode.noMatch,
        ),
        (
          'E_CAPABILITY_UNSUPPORTED',
          LogCode.parseFailed,
          LogErrorCategory.capability,
          LogUpstreamCode.capabilityUnsupported,
        ),
        (
          'E_WEBVIEW_BROWSER_UNAVAILABLE',
          LogCode.parseFailed,
          LogErrorCategory.capability,
          LogUpstreamCode.webViewBrowserUnavailable,
        ),
        (
          'E_RESOURCE_LIMIT',
          LogCode.parseFailed,
          LogErrorCategory.unknown,
          LogUpstreamCode.resourceLimit,
        ),
        (
          'E_WEBVIEW_BROWSER_CANCELLED',
          LogCode.parseFailed,
          LogErrorCategory.cancelled,
          LogUpstreamCode.webViewBrowserCancelled,
        ),
      ];
      for (final (code, expectedCode, expectedCategory, expectedUpstream)
          in cases) {
        final logger = _RecordingLogger();
        final store = SourceDiagnosticStore(logger: logger);
        store.record(
          _record(
            'failure',
            status: SourceDiagnosticStatus.failure,
            errorCode: code,
          ),
        );
        final event = logger.events.single;
        expect(event.code, expectedCode, reason: code);
        expect(event.level, LogLevel.error, reason: code);
        expect(event.errorCategory, expectedCategory, reason: code);
        expect(event.upstreamCode, expectedUpstream, reason: code);
      }
    });

    test('非白名单错误码回退 unknown 且不写 upstreamCode；取消状态归 cancelled', () {
      final logger = _RecordingLogger();
      final store = SourceDiagnosticStore(logger: logger);
      store.record(
        _record(
          'empty-result',
          status: SourceDiagnosticStatus.failure,
          errorCode: 'E_EMPTY_RESULT',
        ),
      );
      store.record(
        _record(
          'kind-name',
          status: SourceDiagnosticStatus.failure,
          errorCode: 'ruleEvaluation',
        ),
      );
      store.record(
        _record('cancelled', status: SourceDiagnosticStatus.cancelled),
      );
      expect(logger.events, hasLength(3));
      expect(logger.events[0].errorCategory, LogErrorCategory.unknown);
      expect(logger.events[0].upstreamCode, isNull);
      expect(logger.events[0].level, LogLevel.error);
      expect(logger.events[1].errorCategory, LogErrorCategory.unknown);
      expect(logger.events[1].upstreamCode, isNull);
      expect(logger.events[2].errorCategory, LogErrorCategory.cancelled);
      expect(logger.events[2].upstreamCode, isNull);
      expect(logger.events[2].level, LogLevel.warn);
      expect(logger.events[2].code, LogCode.parseFailed);
      for (final event in logger.events) {
        final line = event.toJsonLine();
        expect(line, isNot(contains('E_EMPTY_RESULT')));
        expect(line, isNot(contains('ruleEvaluation')));
      }
    });

    test('成功与空结果不产生事件；部分失败为 warn；关闭后记录与投影都不产生', () {
      final logger = _RecordingLogger();
      final store = SourceDiagnosticStore(logger: logger);
      store.record(_record('s', status: SourceDiagnosticStatus.success));
      store.record(
        _record(
          'e',
          status: SourceDiagnosticStatus.empty,
          errorCode: 'E_NO_MATCH',
        ),
      );
      expect(logger.events, isEmpty);
      store.record(
        _record(
          'p',
          status: SourceDiagnosticStatus.partial,
          errorCode: 'E_TIMEOUT',
        ),
      );
      expect(logger.events, hasLength(1));
      expect(logger.events.single.level, LogLevel.warn);
      expect(logger.events.single.code, LogCode.parseFailed);
      expect(logger.events.single.errorCategory, LogErrorCategory.timeout);
      store.record(
        _record(
          'c',
          status: SourceDiagnosticStatus.cancelled,
          errorCode: 'E_CANCELLED',
        ),
      );
      expect(logger.events, hasLength(2));
      expect(logger.events.last.level, LogLevel.warn);
      expect(logger.events.last.errorCategory, LogErrorCategory.cancelled);
      expect(store.length, 4);
      store.enabled = false;
      expect(
        store.record(
          _record(
            'f',
            status: SourceDiagnosticStatus.failure,
            errorCode: 'E_HTTP',
          ),
        ),
        isNull,
      );
      expect(logger.events, hasLength(2));
      expect(store.length, 4);
    });

    test('暂存实例（默认构造）不接入投影；只有显式注入记录器的实例产生事件', () {
      final logger = _RecordingLogger();
      // 暂存实例：解析期归并用，默认构造不注入记录器。
      final staging = SourceDiagnosticStore();
      expect(identical(staging.logger, NoopLogger.instance), isTrue);
      staging.record(
        _record(
          'staged',
          status: SourceDiagnosticStatus.failure,
          errorCode: 'E_HTTP',
        ),
      );
      expect(logger.events, isEmpty);
      expect(staging.length, 1);
      // 正式全局实例：装配处显式注入记录器，每条记录只投影一次。
      final global = SourceDiagnosticStore(logger: logger);
      expect(identical(global.logger, logger), isTrue);
      global.record(
        _record(
          'global',
          status: SourceDiagnosticStatus.failure,
          errorCode: 'E_HTTP',
        ),
      );
      expect(logger.events, hasLength(1));
      global.record(
        _record(
          'global2',
          status: SourceDiagnosticStatus.failure,
          errorCode: 'E_TIMEOUT',
        ),
      );
      expect(logger.events, hasLength(2));
    });

    test('logger 抛错不影响记录、容量淘汰与查询回归', () {
      final logger = _RecordingLogger()..throwOnEmit = true;
      final store = SourceDiagnosticStore(
        maxTotal: 3,
        maxPerSource: 2,
        logger: logger,
      );
      final r1 = store.record(
        _record(
          'a1',
          sourceRef: 'a',
          status: SourceDiagnosticStatus.failure,
          errorCode: 'E_TIMEOUT',
        ),
      );
      expect(r1, isNotNull);
      expect(r1!.id, 'a1');
      expect(store.length, 1);
      expect(store.byId('a1'), same(r1));
      store.record(_record('a2', sourceRef: 'a'));
      store.record(_record('a3', sourceRef: 'a'));
      expect(store.byId('a1'), isNull);
      store.record(_record('b1', sourceRef: 'b'));
      expect(store.length, 3);
      expect(store.query(sourceRef: 'a').records.map((r) => r.id).toList(), [
        'a3',
        'a2',
      ]);
      final agg = store.aggregate(sourceRef: 'a');
      expect(agg.buckets.single.total, 2);
      expect(logger.events, hasLength(1));
    });

    test('durationMs 越界由事件层截断，不改动存储记录本身', () {
      final logger = _RecordingLogger();
      final store = SourceDiagnosticStore(logger: logger);
      store.record(
        _record(
          'slow',
          status: SourceDiagnosticStatus.failure,
          errorCode: 'E_TIMEOUT',
          durationMs: 4000000,
        ),
      );
      expect(logger.events.single.durationMs, logMaxDurationMs);
      expect(store.byId('slow')?.durationMs, 4000000);
      expect(store.length, 1);
    });
  });
}
