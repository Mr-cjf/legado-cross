/// LoggingSourceHttpClient 的 `HTTP_COMPLETED` 统一日志投影测试。
///
/// 覆盖：
/// - 成功请求在既有 HTTP 记录成功后投影一条仅含白名单摘要字段的事件；
/// - `requestId` 在请求开始时生成并绑定当前 Zone，`taskId` 取自 LogContext；
/// - 4xx/5xx 记 `warn` + `errorCategory=http`，无响应记 `0` + `error` 并按
///   既有固定类别映射；
/// - 记录关闭（`recording=false`）与未启用（NoopLogger）时不产生事件；
/// - 异常原样抛出，统一日志故障不影响请求结果与原异常；
/// - 事件不含 URL、方法、请求头、正文、异常文本或完整 `HttpLogEntry` 字段。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/logging/app_logger.dart';
import 'package:legado_cross/core/logging/log_context.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/services/http_log_store.dart';
import 'package:legado_cross/core/services/logging_source_http_client.dart';

class _FakeInnerClient implements SourceHttpClient {
  _FakeInnerClient(this.handler);

  final Future<SourceResponse> Function(SourceRequest request) handler;
  final List<SourceRequest> requests = <SourceRequest>[];
  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) {
    requests.add(request);
    return handler(request);
  }

  @override
  void close() {
    closed = true;
  }
}

class _RecordingLogger implements AppLogger {
  final List<LogEvent> events = <LogEvent>[];

  @override
  void emit(LogEvent event) {
    events.add(event);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

class _ThrowingLogger implements AppLogger {
  @override
  void emit(LogEvent event) {
    throw StateError('统一日志故障（测试注入）');
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

/// 记录 emit 调用的 NoopLogger 子类：用于确认未启用时不会投影事件。
class _CountingNoopLogger extends NoopLogger {
  int emitCalls = 0;

  @override
  void emit(LogEvent event) {
    emitCalls++;
  }
}

const Set<String> _httpCompletedAllowedKeys = <String>{
  'schemaVersion',
  'timestamp',
  'level',
  'module',
  'code',
  'requestId',
  'taskId',
  'statusCode',
  'upstreamCode',
  'durationMs',
  'retryCount',
  'errorCategory',
};

void main() {
  group('LoggingSourceHttpClient HTTP_COMPLETED 投影', () {
    test('成功请求在 HTTP 记录成功后投影一条摘要事件', () async {
      final store = HttpLogStore();
      final logger = _RecordingLogger();
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient(
          (req) async =>
              SourceResponse(url: req.url, statusCode: 200, body: 'ok'),
        ),
        logStore: store,
        logger: logger,
      );

      final response = await client.send(
        const SourceRequest(url: 'https://a.test/book/1?token=secret'),
      );

      expect(response.statusCode, 200);
      expect(store.length, 1);
      expect(logger.events, hasLength(1));
      final event = logger.events.single;
      expect(event.code, LogCode.httpCompleted);
      expect(event.module, LogModule.http);
      expect(event.level, LogLevel.info);
      expect(event.statusCode, 200);
      expect(event.durationMs, isNotNull);
      expect(event.durationMs!, greaterThanOrEqualTo(0));
      expect(event.requestId, matches(RegExp(r'^r-[0-9a-z]{8,32}$')));
      expect(event.taskId, isNull);
      expect(event.errorCategory, isNull);
      expect(event.upstreamCode, isNull);
      expect(event.retryCount, isNull);
    });

    test('requestId 在请求开始时生成并贯穿上下文，taskId 取自 LogContext', () async {
      final store = HttpLogStore();
      final logger = _RecordingLogger();
      final seenRequestIds = <String?>[];
      final seenTaskIds = <String?>[];
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient((req) async {
          seenRequestIds.add(LogContext.current?.requestId);
          seenTaskIds.add(LogContext.current?.taskId);
          return SourceResponse(url: req.url, statusCode: 200, body: 'ok');
        }),
        logStore: store,
        logger: logger,
      );

      await LogContext.run(
        LogContext(taskId: 'op-12'),
        () => client.send(const SourceRequest(url: 'https://a.test/one')),
      );
      await LogContext.run(
        LogContext(taskId: 'op-12'),
        () => client.send(const SourceRequest(url: 'https://a.test/two')),
      );

      expect(logger.events, hasLength(2));
      expect(seenRequestIds, hasLength(2));
      expect(seenTaskIds, <String?>['op-12', 'op-12']);
      final first = logger.events[0];
      final second = logger.events[1];
      expect(first.taskId, 'op-12');
      expect(second.taskId, 'op-12');
      expect(seenRequestIds[0], isNotNull);
      expect(first.requestId, seenRequestIds[0]);
      expect(second.requestId, seenRequestIds[1]);
      expect(first.requestId, isNot(equals(second.requestId)));
    });

    test('4xx/5xx 响应记 warn 且 errorCategory=http', () async {
      for (final status in <int>[404, 503]) {
        final store = HttpLogStore();
        final logger = _RecordingLogger();
        final client = LoggingSourceHttpClient(
          inner: _FakeInnerClient(
            (req) async =>
                SourceResponse(url: req.url, statusCode: status, body: 'fail'),
          ),
          logStore: store,
          logger: logger,
        );

        await client.send(const SourceRequest(url: 'https://a.test/status'));

        final event = logger.events.single;
        expect(event.level, LogLevel.warn, reason: 'status=$status');
        expect(event.statusCode, status);
        expect(event.errorCategory, LogErrorCategory.http);
        expect(event.requestId, isNotNull);
      }
    });

    test('异常原样抛出，同时投影 statusCode=0 的 error 事件', () async {
      final store = HttpLogStore();
      final logger = _RecordingLogger();
      final failure = StateError(
        'sentinel-exception-text https://sentinel-host.example/sentinel-path',
      );
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient((req) async => throw failure),
        logStore: store,
        logger: logger,
      );

      Object? caught;
      StackTrace? caughtStack;
      try {
        await client.send(
          const SourceRequest(url: 'https://a.test/fail?token=sentinel-url'),
        );
        fail('应当原样抛出内层异常');
      } catch (error, stackTrace) {
        caught = error;
        caughtStack = stackTrace;
      }

      expect(identical(caught, failure), isTrue);
      expect(caughtStack, isNotNull);
      expect(store.length, 1);
      final event = logger.events.single;
      expect(event.level, LogLevel.error);
      expect(event.statusCode, 0);
      expect(event.errorCategory, LogErrorCategory.unknown);
      expect(event.requestId, isNotNull);
      final serialized = event.toJson().toString();
      expect(serialized, isNot(contains('sentinel')));
    });

    test('错误类别按既有固定类别映射，异常文本不进入事件', () async {
      final cases = <Object, LogErrorCategory>{
        TimeoutException('sentinel-timeout-text'): LogErrorCategory.timeout,
        SocketException('connection refused sentinel-socket-text'):
            LogErrorCategory.refused,
        SocketException('Failed host lookup: sentinel-host'):
            LogErrorCategory.dns,
        HttpException('connection closed sentinel-http-text'):
            LogErrorCategory.interrupted,
      };
      for (final entry in cases.entries) {
        final store = HttpLogStore();
        final logger = _RecordingLogger();
        final client = LoggingSourceHttpClient(
          inner: _FakeInnerClient((req) async => throw entry.key),
          logStore: store,
          logger: logger,
        );

        Object? caught;
        try {
          await client.send(const SourceRequest(url: 'https://a.test/x'));
        } catch (error) {
          caught = error;
        }

        expect(identical(caught, entry.key), isTrue);
        final event = logger.events.single;
        expect(event.level, LogLevel.error);
        expect(event.statusCode, 0);
        expect(
          event.errorCategory,
          entry.value,
          reason: '${entry.key.runtimeType}',
        );
        expect(event.toJson().toString(), isNot(contains('sentinel')));
      }
    });

    test('记录关闭（recording=false）时不产生事件', () async {
      final store = HttpLogStore(recording: false);
      final logger = _RecordingLogger();
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient(
          (req) async =>
              SourceResponse(url: req.url, statusCode: 200, body: 'ok'),
        ),
        logStore: store,
        logger: logger,
      );

      final response = await client.send(
        const SourceRequest(url: 'https://a.test/closed'),
      );

      expect(response.statusCode, 200);
      expect(store.length, 0);
      expect(logger.events, isEmpty);
    });

    test('未启用（NoopLogger）时不产生事件，请求与 HTTP 记录照常', () async {
      final store = HttpLogStore();
      final logger = _CountingNoopLogger();
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient(
          (req) async =>
              SourceResponse(url: req.url, statusCode: 200, body: 'ok'),
        ),
        logStore: store,
        logger: logger,
      );

      final response = await client.send(
        const SourceRequest(url: 'https://a.test/noop'),
      );

      expect(response.statusCode, 200);
      expect(store.length, 1);
      expect(logger.emitCalls, 0);
    });

    test('默认构造（未注入 AppLogger）保持既有行为且不产生事件', () async {
      final store = HttpLogStore();
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient(
          (req) async =>
              SourceResponse(url: req.url, statusCode: 200, body: 'ok'),
        ),
        logStore: store,
      );

      final response = await client.send(
        const SourceRequest(url: 'https://a.test/default'),
      );

      expect(response.statusCode, 200);
      expect(store.length, 1);
      expect(client.logger, same(NoopLogger.instance));
    });

    test('统一日志抛错不影响成功响应与原有 HTTP 记录', () async {
      final store = HttpLogStore();
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient(
          (req) async =>
              SourceResponse(url: req.url, statusCode: 200, body: 'ok'),
        ),
        logStore: store,
        logger: _ThrowingLogger(),
      );

      final response = await client.send(
        const SourceRequest(url: 'https://a.test/throw'),
      );

      expect(response.statusCode, 200);
      expect(response.body, 'ok');
      expect(store.length, 1);
    });

    test('统一日志抛错时异常仍原样抛出', () async {
      final store = HttpLogStore();
      final failure = StateError('inner-failure');
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient((req) async => throw failure),
        logStore: store,
        logger: _ThrowingLogger(),
      );

      Object? caught;
      try {
        await client.send(const SourceRequest(url: 'https://a.test/fail'));
      } catch (error) {
        caught = error;
      }

      expect(identical(caught, failure), isTrue);
      expect(store.length, 1);
    });

    test('投影只含白名单摘要字段，不携带 URL/头/正文/完整 HttpLogEntry', () async {
      final store = HttpLogStore();
      final logger = _RecordingLogger();
      const requestUrl =
          'https://sentinel-user:sentinel-pass@sentinel-host.example/sentinel-path?token=sentinel-token#sentinel-frag';
      const requestHeaders = <String, String>{
        'Authorization': 'Bearer sentinel-bearer',
        'Cookie': 'session=sentinel-cookie',
      };
      const requestBody = 'sentinel-request-body';
      const responseHeaders = <String, String>{
        'Set-Cookie': 'token=sentinel-response-cookie',
      };
      const responseBody = 'sentinel-response-body';
      final client = LoggingSourceHttpClient(
        inner: _FakeInnerClient(
          (req) async => SourceResponse(
            url: req.url,
            statusCode: 200,
            body: responseBody,
            headers: responseHeaders,
          ),
        ),
        logStore: store,
        logger: logger,
      );

      final response = await client.send(
        const SourceRequest(
          url: requestUrl,
          method: 'POST',
          headers: requestHeaders,
          body: requestBody,
        ),
      );

      expect(response.body, responseBody);
      // 既有 HTTP 内存日志照常保存完整（已脱敏）entry，不被本次投影改变。
      final entry = store.list().single;
      expect(entry.method, 'POST');
      expect(entry.statusCode, 200);

      final event = logger.events.single;
      final json = event.toJson();
      expect(json.keys.toSet(), <String>{
        'schemaVersion',
        'timestamp',
        'level',
        'module',
        'code',
        'requestId',
        'statusCode',
        'durationMs',
      });
      expect(json.keys.every(_httpCompletedAllowedKeys.contains), isTrue);

      final serialized = json.toString();
      for (final sentinel in <String>[
        'sentinel-user',
        'sentinel-pass',
        'sentinel-host',
        'sentinel-path',
        'sentinel-token',
        'sentinel-frag',
        'sentinel-bearer',
        'sentinel-cookie',
        'sentinel-request-body',
        'sentinel-response-body',
      ]) {
        expect(serialized, isNot(contains(sentinel)), reason: sentinel);
      }

      for (final forbiddenKey in <String>[
        'message',
        'extra',
        'detail',
        'metadata',
        'url',
        'method',
        'headers',
        'requestHeaders',
        'responseHeaders',
        'requestBody',
        'responseBody',
        'body',
        'cookie',
        'authorization',
        'error',
        'errorMessage',
        'stackTrace',
        'exception',
        'id',
        'time',
      ]) {
        expect(
          json.containsKey(forbiddenKey),
          isFalse,
          reason: '禁止字段 $forbiddenKey',
        );
      }
    });
  });
}
