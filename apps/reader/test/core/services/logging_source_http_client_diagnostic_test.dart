/// LoggingSourceHttpClient 与使用期诊断上下文的 HTTP 线索关联测试。
///
/// 覆盖：
/// - 处于 [SourceDiagnosticContext] Zone 内时，请求完成后追加一条脱敏 HTTP 线索
///   （记录编号、脱敏 URL、状态码、耗时）；
/// - 无诊断上下文时不报错，HTTP 日志行为不变；
/// - HTTP 记录关闭（`recording=false`）时不追加任何 HTTP 元数据；
/// - 内层抛异常但记录开启时仍追加（状态码为 null）；
/// - 并发 Zone 的线索各自归属，不串上下文。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/services/services.dart';
import 'package:legado_cross/core/services/source_diagnostic_context.dart';
import 'package:legado_cross/core/services/source_diagnostic_store.dart';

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

void main() {
  test('上下文内请求完成后追加脱敏 HTTP 线索', () async {
    final httpStore = HttpLogStore();
    final client = LoggingSourceHttpClient(
      inner: _FakeInnerClient(
        (req) async => SourceResponse(
          url: req.url,
          statusCode: 201,
          body: 'ok',
        ),
      ),
      logStore: httpStore,
    );
    final diagnosticStore = SourceDiagnosticStore();
    final context = SourceDiagnosticContext(
      store: diagnosticStore,
      sourceRef: 's1',
      origin: 'user',
    );

    late SourceResponse response;
    await SourceDiagnosticContext.runAsync(context, () async {
      response = await client.send(
        const SourceRequest(
          url: 'https://a.test/book/1?token=secret#frag',
        ),
      );
    });

    expect(response.statusCode, 201);
    final entry = httpStore.list().single;
    expect(entry.id, 1);
    final captured = context.takeRequests();
    expect(captured, hasLength(1));
    final request = captured.single;
    expect(request.httpLogId, entry.id);
    expect(request.safeUrl, 'https://a.test/…/…');
    expect(request.safeUrl, isNot(contains('secret')));
    expect(request.safeUrl, isNot(contains('frag')));
    expect(request.status, 201);
    expect(request.durationMs, isNotNull);
    expect(request.durationMs!, greaterThanOrEqualTo(0));
    expect(request.attempt, isNull);
    expect(request.page, isNull);
    expect(diagnosticStore.length, 0);
  });

  test('无诊断上下文时不报错且 HTTP 日志照常记录', () async {
    final httpStore = HttpLogStore();
    final client = LoggingSourceHttpClient(
      inner: _FakeInnerClient(
        (req) async => SourceResponse(
          url: req.url,
          statusCode: 200,
          body: 'ok',
        ),
      ),
      logStore: httpStore,
    );

    expect(SourceDiagnosticContext.current, isNull);
    final response = await client.send(
      const SourceRequest(url: 'https://a.test/plain'),
    );

    expect(response.statusCode, 200);
    expect(response.body, 'ok');
    expect(httpStore.length, 1);
    expect(httpStore.list().single.url, 'https://a.test/plain');
  });

  test('recording=false 时不向诊断上下文追加 HTTP 线索', () async {
    final httpStore = HttpLogStore(recording: false);
    final client = LoggingSourceHttpClient(
      inner: _FakeInnerClient(
        (req) async => SourceResponse(
          url: req.url,
          statusCode: 200,
          body: 'ok',
        ),
      ),
      logStore: httpStore,
    );
    final context = SourceDiagnosticContext(store: SourceDiagnosticStore());

    late SourceResponse response;
    await SourceDiagnosticContext.runAsync(context, () async {
      response = await client.send(
        const SourceRequest(url: 'https://a.test/closed?token=secret'),
      );
    });

    expect(response.statusCode, 200);
    expect(httpStore.length, 0);
    expect(context.takeRequests(), isEmpty);
  });

  test('内层抛异常且记录开启时仍追加线索（状态码为 null）', () async {
    final httpStore = HttpLogStore();
    final client = LoggingSourceHttpClient(
      inner: _FakeInnerClient((req) async {
        throw StateError('连接失败');
      }),
      logStore: httpStore,
    );
    final context = SourceDiagnosticContext(store: SourceDiagnosticStore());

    await SourceDiagnosticContext.runAsync(context, () async {
      await expectLater(
        client.send(const SourceRequest(url: 'https://a.test/fail?token=secret')),
        throwsA(isA<StateError>()),
      );
    });

    final entry = httpStore.list().single;
    expect(entry.statusCode, isNull);
    final captured = context.takeRequests();
    expect(captured, hasLength(1));
    expect(captured.single.httpLogId, entry.id);
    expect(captured.single.safeUrl, 'https://a.test/…');
    expect(captured.single.status, isNull);
    expect(captured.single.durationMs, isNotNull);
  });

  test('并发诊断上下文的 HTTP 线索各自归属，不串', () async {
    final httpStore = HttpLogStore();
    final gateA = Completer<void>();
    final gateB = Completer<void>();
    late SourceRequest reqA;
    late SourceRequest reqB;
    final client = LoggingSourceHttpClient(
      inner: _FakeInnerClient((request) async {
        if (identical(request, reqA)) {
          await gateA.future;
          return SourceResponse(url: request.url, statusCode: 200, body: 'A');
        }
        await gateB.future;
        return SourceResponse(url: request.url, statusCode: 202, body: 'B');
      }),
      logStore: httpStore,
    );
    reqA = const SourceRequest(url: 'https://a.test/a');
    reqB = const SourceRequest(url: 'https://b.test/b');
    final contextA = SourceDiagnosticContext(
      store: SourceDiagnosticStore(),
      sourceRef: 'sA',
    );
    final contextB = SourceDiagnosticContext(
      store: SourceDiagnosticStore(),
      sourceRef: 'sB',
    );

    final futureA = SourceDiagnosticContext.runAsync(
      contextA,
      () => client.send(reqA),
    );
    final futureB = SourceDiagnosticContext.runAsync(
      contextB,
      () => client.send(reqB),
    );
    await Future<void>.delayed(Duration.zero);
    // B 先完成、A 后完成，验证线索各自跟随自己的请求。
    gateB.complete();
    await futureB;
    gateA.complete();
    await futureA;

    final entryA = httpStore.list().firstWhere((e) => e.url.contains('a.test'));
    final entryB = httpStore.list().firstWhere((e) => e.url.contains('b.test'));
    final capturedA = contextA.takeRequests();
    final capturedB = contextB.takeRequests();
    expect(capturedA, hasLength(1));
    expect(capturedB, hasLength(1));
    expect(capturedA.single.httpLogId, entryA.id);
    expect(capturedA.single.status, 200);
    expect(capturedA.single.safeUrl, 'https://a.test/…');
    expect(capturedB.single.httpLogId, entryB.id);
    expect(capturedB.single.status, 202);
    expect(capturedB.single.safeUrl, 'https://b.test/…');
  });
}
