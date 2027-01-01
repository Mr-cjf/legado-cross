/// 代理 / PAC / DoH 诊断快照接入 HTTP 日志的测试。
///
/// 覆盖：
/// - 正常请求把固定诊断枚举/计数写入 `HttpLogEntry.metadata` 与操作日志详情；
/// - `proxyStatus` 追加在 metadata 尾部；空/未设置/非法值时不输出该字段；
/// - 并发请求的日志归属正确（各自诊断不串）；
/// - `recording=false` 时不输出任何诊断 metadata；
/// - 内层抛异常时失败日志仍带诊断 metadata；
/// - 真实 `DartIoSourceHttpClient` + `LoggingSourceHttpClient` 的 DoH 诊断接线。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/engine/doh_resolver.dart';
import 'package:legado_cross/core/engine/system_proxy_provider.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/core/platform/platform_id.dart';
import 'package:legado_cross/core/services/services.dart';
import 'package:legado_cross/core/services/source_operation_log.dart';

/// 可注入诊断快照的假内层客户端（按请求对象身份保存快照）。
class _DiagnosticsFakeInnerClient
    implements SourceHttpClient, SourceRequestDiagnosticsProvider {
  _DiagnosticsFakeInnerClient(this.handler);

  final Future<SourceResponse> Function(SourceRequest request) handler;
  final Map<SourceRequest, SourceRequestDiagnostics> _snapshots =
      Map<SourceRequest, SourceRequestDiagnostics>.identity();
  final List<SourceRequest> requests = <SourceRequest>[];
  bool closed = false;

  void putDiagnostics(
    SourceRequest request,
    SourceRequestDiagnostics diagnostics,
  ) {
    _snapshots[request] = diagnostics;
  }

  @override
  Future<SourceResponse> send(SourceRequest request) {
    requests.add(request);
    return handler(request);
  }

  @override
  SourceRequestDiagnostics? diagnosticsFor(SourceRequest request) =>
      _snapshots[request];

  @override
  SourceRequestDiagnostics? takeDiagnostics(SourceRequest request) =>
      _snapshots.remove(request);

  @override
  void close() {
    closed = true;
  }
}

/// 本地 HTTP 服务：作为 DoH 固定 IP 重试的目标。
class _LocalHttpServer {
  _LocalHttpServer(this._server, this.tag);

  final HttpServer _server;
  final String tag;
  int hits = 0;

  int get port => _server.port;

  static Future<_LocalHttpServer> start(String tag) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final probe = _LocalHttpServer(server, tag);
    server.listen((request) async {
      probe.hits++;
      request.response.statusCode = 200;
      request.response.headers.contentType = ContentType(
        'text',
        'plain',
        charset: 'utf-8',
      );
      request.response.write(tag);
      await request.response.close();
    });
    return probe;
  }

  Future<void> close() => _server.close(force: true);
}

/// 直连 HttpClient：连接阶段直接抛 `SocketException`，触发 DoH 兜底。
class _ScriptedDirectHttpClient {
  HttpClient build() => HttpClient()
    ..connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
      throw const SocketException('直连连接失败（测试注入）');
    };
}

/// 连接工厂：记录拨号 IP，真实连接到本地回环服务。
class _LoopbackConnector {
  _LoopbackConnector(this.port);

  final int port;
  final List<String> dialed = <String>[];

  Future<ConnectionTask<Socket>> call(InternetAddress address, Uri uri) async {
    dialed.add(address.address);
    return Socket.startConnect(InternetAddress.loopbackIPv4, port);
  }
}

/// 假 DoH 解析器：固定返回给定 IP 列表。
class _FakeDohResolver extends DohResolver {
  _FakeDohResolver({required this.ips})
    : super(endpoints: const <DohEndpoint>[]);

  final List<String> ips;
  final List<String> calls = <String>[];

  @override
  Future<List<String>> resolve(String host, {Duration? timeout}) async {
    calls.add(host);
    return ips;
  }
}

/// 假系统代理读取器：始终返回给定配置。
class _FakeSystemProxyProvider extends SystemProxyProvider {
  _FakeSystemProxyProvider(this.proxy) : super(reader: const NoopProxyReader());

  final SystemProxyInfo? proxy;

  @override
  Future<SystemProxyReadResult> read() async {
    final value = proxy;
    return value == null
        ? const SystemProxyReadResult.unconfigured()
        : SystemProxyReadResult.configured(value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test 默认用 mock HttpClient 阻断真实网络；本文件需要真实 socket
  // （本地回环服务 + 连接失败），显式恢复真实 HttpClient。
  HttpOverrides.global = null;

  group('LoggingSourceHttpClient 诊断 metadata', () {
    test('正常请求把固定诊断字段写入 HTTP 日志 metadata 与操作日志详情', () async {
      final store = HttpLogStore();
      final request = SourceRequest(url: 'https://a.test/api?token=secret');
      late final _DiagnosticsFakeInnerClient inner;
      inner = _DiagnosticsFakeInnerClient((req) async {
        inner.putDiagnostics(
          req,
          const SourceRequestDiagnostics(
            proxySource: 'system',
            pacFallback: false,
            dohFallback: 'none',
            dohIps: 0,
            proxyStatus: 'configured',
          ),
        );
        return SourceResponse(url: req.url, statusCode: 200, body: 'ok');
      });
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);
      final log = SourceOperationLog();
      addTearDown(log.dispose);

      late SourceResponse response;
      await log.run('发现', () async {
        response = await client.send(request);
      });

      expect(response.body, 'ok');
      final entry = store.list().single;
      expect(entry.metadata, <String, String>{
        'proxySource': 'system',
        'pacFallback': 'false',
        'dohFallback': 'none',
        'dohIps': '0',
        'proxyStatus': 'configured',
      });
      final detail = entry.formatDetail();
      expect(detail, contains('--- metadata ---'));
      expect(detail, contains('proxySource: system'));
      expect(detail, contains('dohFallback: none'));
      expect(detail, contains('proxyStatus: configured'));
      expect(detail, isNot(contains('secret')));

      final logText = log.lines().join('\n');
      expect(
        logText,
        contains('proxySource=system pacFallback=false dohFallback=none dohIps=0'),
      );
      expect(logText, contains('dohIps=0 proxyStatus=configured'));
      expect(logText, isNot(contains('secret')));
    });

    test('proxyStatus 为空/未设置/非法时不输出该字段', () async {
      for (final status in <String?>[null, '', 'bogus']) {
        final store = HttpLogStore();
        final request = SourceRequest(url: 'https://a.test/no-proxy-status');
        late final _DiagnosticsFakeInnerClient inner;
        inner = _DiagnosticsFakeInnerClient((req) async {
          inner.putDiagnostics(
            req,
            SourceRequestDiagnostics(
              proxySource: 'system',
              pacFallback: false,
              dohFallback: 'none',
              dohIps: 0,
              proxyStatus: status,
            ),
          );
          return SourceResponse(url: req.url, statusCode: 200, body: 'ok');
        });
        final client = LoggingSourceHttpClient(inner: inner, logStore: store);
        final log = SourceOperationLog();
        addTearDown(log.dispose);

        await log.run('无状态', () async {
          await client.send(request);
        });

        final entry = store.list().single;
        expect(entry.metadata, <String, String>{
          'proxySource': 'system',
          'pacFallback': 'false',
          'dohFallback': 'none',
          'dohIps': '0',
        });
        expect(entry.metadata.containsKey('proxyStatus'), isFalse);
        expect(log.lines().join('\n'), isNot(contains('proxyStatus')));
      }
    });

    test('并发请求的诊断日志按请求归属，互不串', () async {
      final store = HttpLogStore();
      final gateA = Completer<void>();
      final gateB = Completer<void>();
      late SourceRequest reqA;
      late SourceRequest reqB;
      late final _DiagnosticsFakeInnerClient inner;
      inner = _DiagnosticsFakeInnerClient((request) async {
        if (identical(request, reqA)) {
          await gateA.future;
          inner.putDiagnostics(
            request,
            const SourceRequestDiagnostics(
              proxySource: 'system',
              pacFallback: false,
              dohFallback: 'none',
              dohIps: 0,
              proxyStatus: 'configured',
            ),
          );
          return SourceResponse(url: request.url, statusCode: 200, body: 'A');
        }
        await gateB.future;
        inner.putDiagnostics(
          request,
            const SourceRequestDiagnostics(
              proxySource: 'none',
              pacFallback: true,
              dohFallback: 'success',
              dohIps: 2,
              proxyStatus: 'planned',
            ),
          );
        return SourceResponse(url: request.url, statusCode: 201, body: 'B');
      });
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);
      reqA = SourceRequest(url: 'https://a.test/a');
      reqB = SourceRequest(url: 'https://b.test/b');
      final log = SourceOperationLog();
      addTearDown(log.dispose);

      final futureA = log.run('操作A', () async {
        await client.send(reqA);
      });
      final futureB = log.run('操作B', () async {
        await client.send(reqB);
      });
      await Future<void>.delayed(Duration.zero);
      // B 先完成、A 后完成，验证日志各自跟随自己的请求对象。
      gateB.complete();
      await futureB;
      gateA.complete();
      await futureA;

      final entryA = store.list().firstWhere((e) => e.url.contains('a.test'));
      final entryB = store.list().firstWhere((e) => e.url.contains('b.test'));
      expect(entryA.metadata['proxySource'], 'system');
      expect(entryA.metadata['pacFallback'], 'false');
      expect(entryA.metadata['dohFallback'], 'none');
      expect(entryA.metadata['dohIps'], '0');
      expect(entryA.metadata['proxyStatus'], 'configured');
      expect(entryB.metadata['proxySource'], 'none');
      expect(entryB.metadata['pacFallback'], 'true');
      expect(entryB.metadata['dohFallback'], 'success');
      expect(entryB.metadata['dohIps'], '2');
      expect(entryB.metadata['proxyStatus'], 'planned');

      final textA = log.lines(filter: '操作A').join('\n');
      final textB = log.lines(filter: '操作B').join('\n');
      expect(
        textA,
        contains('proxySource=system pacFallback=false dohFallback=none dohIps=0'),
      );
      expect(textA, isNot(contains('dohFallback=success')));
      expect(
        textB,
        contains('proxySource=none pacFallback=true dohFallback=success dohIps=2'),
      );
      expect(textA, contains('dohIps=0 proxyStatus=configured'));
      expect(textA, isNot(contains('proxyStatus=planned')));
      expect(textB, contains('dohIps=2 proxyStatus=planned'));
      expect(textB, isNot(contains('proxyStatus=configured')));
      expect(textB, isNot(contains('proxySource=system')));
    });

    test('recording=false 时不输出任何诊断 metadata', () async {
      final store = HttpLogStore(recording: false);
      final request = SourceRequest(url: 'https://a.test/closed');
      late final _DiagnosticsFakeInnerClient inner;
      inner = _DiagnosticsFakeInnerClient((req) async {
        inner.putDiagnostics(
          req,
          const SourceRequestDiagnostics(
            proxySource: 'system',
            pacFallback: true,
            dohFallback: 'success',
            dohIps: 3,
            proxyStatus: 'configured',
          ),
        );
        return SourceResponse(url: req.url, statusCode: 200, body: 'ok');
      });
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);
      final log = SourceOperationLog();
      addTearDown(log.dispose);

      await log.run('关闭记录', () async {
        await client.send(request);
      });

      expect(store.length, 0);
      final text = log.lines().join('\n');
      expect(text, contains('HTTP 记录关闭'));
      expect(text, isNot(contains('proxySource')));
      expect(text, isNot(contains('pacFallback')));
      expect(text, isNot(contains('dohFallback')));
      expect(text, isNot(contains('dohIps')));
      expect(text, isNot(contains('proxyStatus')));
      expect(text, isNot(contains('system')));
      expect(text, isNot(contains('a.test')));
    });

    test('inner 抛异常时失败日志仍带诊断 metadata', () async {
      final store = HttpLogStore();
      final request = SourceRequest(url: 'https://a.test/fail');
      late final _DiagnosticsFakeInnerClient inner;
      inner = _DiagnosticsFakeInnerClient((req) async {
        inner.putDiagnostics(
          req,
          const SourceRequestDiagnostics(
            proxySource: 'none',
            pacFallback: false,
            dohFallback: 'failed',
            dohIps: 0,
            proxyStatus: 'unavailable',
          ),
        );
        throw StateError('连接失败');
      });
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);

      await expectLater(client.send(request), throwsA(isA<StateError>()));

      final entry = store.list().single;
      expect(entry.statusCode, isNull);
      expect(entry.metadata['proxySource'], 'none');
      expect(entry.metadata['dohFallback'], 'failed');
      expect(entry.metadata['proxyStatus'], 'unavailable');
    });
  });

  group('诊断快照接入真实客户端', () {
    test('DartIoSourceHttpClient 的 DoH 诊断写入日志 metadata 与操作日志', () async {
      final server = await _LocalHttpServer.start('real-diag');
      addTearDown(server.close);
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(server.port);
      final resolver = _FakeDohResolver(
        ips: const <String>['93.184.216.34', '93.184.216.35'],
      );
      final inner = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        systemProxyProvider: _FakeSystemProxyProvider(null),
        platformCapabilities: PlatformCapabilities.forPlatform(
          PlatformId.android,
        ),
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(inner.close);
      final store = HttpLogStore();
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);
      final log = SourceOperationLog();
      addTearDown(log.dispose);
      const request = SourceRequest(
        url: 'http://real-doh.example/hello',
        timeout: Duration(seconds: 10),
      );

      late SourceResponse response;
      await log.run('发现', () async {
        response = await client.send(request);
      });

      expect(response.statusCode, 200);
      expect(response.body, 'real-diag');
      final entry = store.list().single;
      expect(entry.metadata, <String, String>{
        'proxySource': 'none',
        'pacFallback': 'false',
        'dohFallback': 'success',
        'dohIps': '2',
        'proxyStatus': 'unconfigured',
      });
      final logText = log.lines().join('\n');
      expect(
        logText,
        contains('proxySource=none pacFallback=false dohFallback=success dohIps=2'),
      );
      expect(logText, contains('dohIps=2 proxyStatus=unconfigured'));
      // 快照被日志装饰器消费后清除，不残留旧诊断。
      expect(inner.diagnosticsFor(request), isNull);
    });
  });
}
