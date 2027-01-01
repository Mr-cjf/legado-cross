/// DoH 兜底解析集成测试（`DartIoSourceHttpClient` + `DohResolver`）。
///
/// 覆盖：
/// - 直连失败（`SocketException`）→ DoH 解析成功 → 按 `dnsIps` 机制固定 IP
///   重试一次并返回响应，断言拨号 IP、`lastDohFallback` / `lastDohIps`；
/// - DoH 返回空 → 抛原始错误且只查询一次（不无限重试）；
/// - 系统代理实际生效（`PROXY` 指令）时不触发 DoH；
/// - 目标为 IP 字面量时不触发 DoH；
/// - DoH 返回私网 IP 被 `DohResolver` 过滤，不用于固定 IP 重试；
/// - 剩余预算不足（直连已耗尽 `request.timeout`）时不重试并抛原错误；
/// - `lastDohFallback` 状态流转 `none → used → success` / `failed`，
///   以及每次 `send` 开始时重置；
/// - 显式 `dnsIps` 路径不触发 DoH。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/engine/doh_resolver.dart';
import 'package:legado_cross/core/engine/system_proxy_provider.dart';

/// 本地 HTTP 服务：作为「DoH 固定 IP 重试」的目标，验证重试真的拿到了响应。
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

/// 直连路径用的 HttpClient：`connectionFactory` 直接抛 `SocketException`，
/// 模拟「直连连接失败」；可切换为真实直连以验证状态重置。
class _ScriptedDirectHttpClient {
  bool failConnections = true;
  int attempts = 0;

  HttpClient build() => HttpClient()
    ..connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
      attempts++;
      if (failConnections) {
        throw const SocketException('直连连接失败（测试注入）');
      }
      return Socket.startConnect(uri.host, uri.port);
    };
}

/// 永不完成的 HttpClient：`connectionFactory` 挂起，用来耗尽 `request.timeout`。
class _HangingHttpClient {
  final Completer<ConnectionTask<Socket>> _pending =
      Completer<ConnectionTask<Socket>>();

  HttpClient build() => HttpClient()
    ..connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) {
      return _pending.future;
    };

  void release() {
    if (!_pending.isCompleted) {
      _pending.completeError(const SocketException('测试收尾释放'));
    }
  }
}

/// 连接工厂：记录拨号 IP，但真实连接到本地回环服务（模拟「连到 DoH 解析到的
/// IP」——断言拨号地址即可证明固定 IP 生效）。
class _LoopbackConnector {
  _LoopbackConnector(this.port);

  final int port;
  final List<String> dialed = <String>[];

  Future<ConnectionTask<Socket>> call(InternetAddress address, Uri uri) async {
    dialed.add(address.address);
    return Socket.startConnect(InternetAddress.loopbackIPv4, port);
  }
}

/// 假 DoH 解析器：记录查询的 host，并在查询进行中回调以观察 `used` 状态。
class _FakeDohResolver extends DohResolver {
  _FakeDohResolver({this.ips = const <String>[], this.onResolve})
    : super(endpoints: const <DohEndpoint>[]);

  final List<String> ips;
  final void Function()? onResolve;
  final List<String> calls = <String>[];

  @override
  Future<List<String>> resolve(String host, {Duration? timeout}) async {
    calls.add(host);
    onResolve?.call();
    return ips;
  }
}

/// 查询直接抛异常的假 DoH 解析器（模拟 DoH 端点不可用）。
class _ThrowingDohResolver extends DohResolver {
  _ThrowingDohResolver() : super(endpoints: const <DohEndpoint>[]);

  int calls = 0;

  @override
  Future<List<String>> resolve(String host, {Duration? timeout}) async {
    calls++;
    throw StateError('DoH 端点不可用（测试注入）');
  }
}

/// 假系统代理读取器。
class _FakeSystemProxyProvider extends SystemProxyProvider {
  _FakeSystemProxyProvider(this.proxy) : super(reader: const NoopProxyReader());

  final SystemProxyInfo? proxy;
  int calls = 0;

  @override
  Future<SystemProxyReadResult> read() async {
    calls++;
    final value = proxy;
    return value == null
        ? const SystemProxyReadResult.unconfigured()
        : SystemProxyReadResult.configured(value);
  }
}

/// 取一个刚刚释放、确定无人监听的本地端口（用于制造连接被拒绝）。
Future<int> _closedLoopbackPort() async {
  final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = probe.port;
  await probe.close();
  return port;
}

/// 原始 TCP 代理服务：按连接直接返回 200，用于验证显式代理路径。
class _RawProxyServer {
  _RawProxyServer(this._server);

  final ServerSocket _server;
  int hits = 0;

  int get port => _server.port;

  static Future<_RawProxyServer> start() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _RawProxyServer(server);
    server.listen((socket) {
      proxy.hits++;
      var responded = false;
      socket.listen(
        (_) {
          if (responded) return;
          responded = true;
          socket.write(
            'HTTP/1.1 200 OK\r\nContent-Length: 2\r\n'
            'Connection: close\r\n\r\nok',
          );
          socket.close();
        },
        onError: (_) => socket.destroy(),
      );
    });
    return proxy;
  }

  Future<void> close() => _server.close();
}

/// 可放行的假 DoH 解析器：用于制造两个请求在 DoH 查询期间的交错。
class _GatedDohResolver extends DohResolver {
  _GatedDohResolver({
    required this.ips,
    required this.started,
    required this.release,
  }) : super(endpoints: const <DohEndpoint>[]);

  final List<String> ips;
  final Completer<void> started;
  final Completer<void> release;
  final List<String> calls = <String>[];

  @override
  Future<List<String>> resolve(String host, {Duration? timeout}) async {
    calls.add(host);
    if (!started.isCompleted) started.complete();
    await release.future;
    return ips;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test 默认用 mock HttpClient 阻断真实网络；本文件需要真实 socket
  // （本地回环服务 + 连接失败），显式恢复真实 HttpClient。
  HttpOverrides.global = null;

  group('DoH 兜底重试', () {
    test('直连失败 → DoH 解析成功 → 固定 IP 重试一次并返回响应', () async {
      final server = await _LocalHttpServer.start('doh-ok');
      addTearDown(server.close);
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(server.port);
      final resolver = _FakeDohResolver(
        ips: const <String>['93.184.216.34', '93.184.216.35'],
      );
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(
          url: 'http://doh-target.example/hello',
          timeout: const Duration(seconds: 10),
        ),
      );

      expect(res.statusCode, 200);
      expect(res.body, 'doh-ok');
      expect(server.hits, 1);
      // 直连只尝试一次（失败即交给 DoH，不做系统 DNS 重试）。
      expect(direct.attempts, 1);
      // DoH 只查询目标域名一次。
      expect(resolver.calls, <String>['doh-target.example']);
      // 固定 IP 重试：首个 DoH 公网 IP 即成功。
      expect(connector.dialed, <String>['93.184.216.34']);
      expect(client.lastDohFallback, 'success');
      expect(client.lastDohIps, 2);
      expect(client.lastSuccessAttempt, 1);
      expect(client.lastAttempts.single.address, '93.184.216.34');
      expect(client.lastAttempts.single.succeeded, isTrue);
      // 重试仍走直连，没有引入代理来源。
      expect(client.lastProxySource, 'none');
    });

    test('DoH 返回空：抛原始 SocketException 且只查询一次', () async {
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(0);
      final resolver = _FakeDohResolver(ips: const <String>[]);
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      await expectLater(
        client.send(
          SourceRequest(
            url: 'http://doh-empty.example/x',
            timeout: const Duration(seconds: 10),
          ),
        ),
        throwsA(
          isA<SocketException>().having(
            (e) => e.message,
            'message',
            contains('直连连接失败'),
          ),
        ),
      );

      // 只解析一次，不递归重试；解析为空时不会拨号。
      expect(resolver.calls, <String>['doh-empty.example']);
      expect(connector.dialed, isEmpty);
      expect(client.lastDohFallback, 'failed');
      expect(client.lastDohIps, 0);
      expect(client.lastAttempts, isEmpty);
    });

    test('DoH 解析成功但固定 IP 重试失败：抛原始错误并记录 failed', () async {
      final closedPort = await _closedLoopbackPort();
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(closedPort);
      final resolver = _FakeDohResolver(ips: const <String>['93.184.216.34']);
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      await expectLater(
        client.send(
          SourceRequest(
            url: 'http://doh-retry-fail.example/x',
            timeout: const Duration(seconds: 10),
          ),
        ),
        throwsA(
          isA<SocketException>().having(
            (e) => e.message,
            'message',
            contains('直连连接失败'),
          ),
        ),
      );

      // 重试确实按 DoH 结果拨号，但连接被拒绝 → 状态 failed，IP 数已记录。
      expect(connector.dialed, <String>['93.184.216.34']);
      expect(resolver.calls, hasLength(1));
      expect(client.lastDohFallback, 'failed');
      expect(client.lastDohIps, 1);
    });
  });

  group('DoH 不触发条件', () {
    test('系统代理实际生效（PROXY）时不触发 DoH', () async {
      final closedPort = await _closedLoopbackPort();
      final direct = _ScriptedDirectHttpClient();
      final resolver = _FakeDohResolver(ips: const <String>['93.184.216.34']);
      final provider = _FakeSystemProxyProvider(
        SystemProxyInfo(host: '127.0.0.1', port: closedPort),
      );
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        systemProxyProvider: provider,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      final request = SourceRequest(
        url: 'http://system-proxy-target.example/hello',
        timeout: const Duration(seconds: 10),
      );
      await expectLater(
        client.send(request),
        throwsA(isA<SocketException>()),
      );

      // 走了 PROXY 指令 → 不做 DoH 兜底。
      expect(provider.calls, 1);
      expect(client.lastProxySource, 'system');
      expect(resolver.calls, isEmpty);
      expect(client.lastDohFallback, 'none');
      expect(client.lastDohIps, 0);
      // 直连 HttpClient 未被使用（请求交给了代理路径的临时 client）。
      expect(direct.attempts, 0);
      final snapshot = client.takeDiagnostics(request);
      expect(snapshot, isNotNull);
      expect(snapshot!.proxySource, 'system');
      expect(snapshot.pacFallback, isFalse);
      expect(snapshot.dohFallback, 'none');
      expect(snapshot.dohIps, 0);
    });

    test('目标为 IP 字面量时不触发 DoH', () async {
      final direct = _ScriptedDirectHttpClient();
      final resolver = _FakeDohResolver(ips: const <String>['93.184.216.34']);
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: _LoopbackConnector(0).call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      await expectLater(
        client.send(
          SourceRequest(
            url: 'http://127.0.0.1/hello',
            timeout: const Duration(seconds: 10),
          ),
        ),
        throwsA(isA<SocketException>()),
      );

      expect(resolver.calls, isEmpty);
      expect(client.lastDohFallback, 'none');
      expect(client.lastDohIps, 0);
    });

    test('显式 dnsIps 路径不触发 DoH', () async {
      final closedPort = await _closedLoopbackPort();
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(closedPort);
      final resolver = _FakeDohResolver(ips: const <String>['93.184.216.34']);
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      await expectLater(
        client.send(
          SourceRequest(
            url: 'http://explicit-dns.example/x',
            dnsIps: const <String>['93.184.216.34'],
            timeout: const Duration(seconds: 10),
          ),
        ),
        throwsA(isA<SocketException>()),
      );

      // 调用方已给出固定 IP，走 dnsIps 机制，不触发 DoH。
      expect(connector.dialed, <String>['93.184.216.34']);
      expect(resolver.calls, isEmpty);
      expect(client.lastDohFallback, 'none');
      expect(client.lastDohIps, 0);
      // 直连 HttpClient 同样未被使用。
      expect(direct.attempts, 0);
    });

    test('剩余预算不足（直连已耗尽 request.timeout）时不重试并抛原错误', () async {
      final hanging = _HangingHttpClient();
      addTearDown(hanging.release);
      final resolver = _FakeDohResolver(ips: const <String>['93.184.216.34']);
      final connector = _LoopbackConnector(0);
      final client = DartIoSourceHttpClient(
        httpClient: hanging.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      await expectLater(
        client.send(
          SourceRequest(
            url: 'http://budget.example/x',
            timeout: const Duration(milliseconds: 120),
          ),
        ),
        throwsA(
          isA<TimeoutException>().having(
            (e) => e.message,
            'message',
            contains('请求超时'),
          ),
        ),
      );

      // 预算已耗尽 → 不再发起 DoH 查询，也不拨号。
      expect(resolver.calls, isEmpty);
      expect(connector.dialed, isEmpty);
      expect(client.lastDohFallback, 'none');
      expect(client.lastDohIps, 0);
    });
  });

  group('DoH 返回私网 IP', () {
    test('私网 IP 被 DohResolver 过滤：不用于固定 IP 重试并抛原错误', () async {
      // 使用真实 DohResolver + 注入的 sender，验证过滤后的结果不会被用于重试。
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://doh.example/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          return '{"Answer":['
              '{"type":1,"data":"10.0.0.5"},'
              '{"type":1,"data":"192.168.1.7"},'
              '{"type":1,"data":"127.0.0.1"},'
              '{"type":1,"data":"169.254.1.1"}'
              ']}';
        },
      );
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(0);
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      await expectLater(
        client.send(
          SourceRequest(
            url: 'http://private-doh.example/x',
            timeout: const Duration(seconds: 10),
          ),
        ),
        throwsA(
          isA<SocketException>().having(
            (e) => e.message,
            'message',
            contains('直连连接失败'),
          ),
        ),
      );

      // 解析结果全被拒绝（空列表）→ 不拨号、状态 failed。
      expect(connector.dialed, isEmpty);
      expect(client.lastDohFallback, 'failed');
      expect(client.lastDohIps, 0);
      expect(client.lastAttempts, isEmpty);
    });

    test('公私网混合结果只拨公网 IP：私网项不会被用于固定 IP 重试', () async {
      final server = await _LocalHttpServer.start('doh-mixed');
      addTearDown(server.close);
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://doh.example/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          return '{"Answer":['
              '{"type":1,"data":"10.0.0.5"},'
              '{"type":1,"data":"93.184.216.34"},'
              '{"type":1,"data":"172.16.9.9"}'
              ']}';
        },
      );
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(server.port);
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(
          url: 'http://mixed-doh.example/x',
          timeout: const Duration(seconds: 10),
        ),
      );

      expect(res.statusCode, 200);
      expect(res.body, 'doh-mixed');
      // 只有公网 IP 进入拨号名单。
      expect(connector.dialed, <String>['93.184.216.34']);
      expect(client.lastDohFallback, 'success');
      expect(client.lastDohIps, 1);
    });

    test('DoH 查询抛异常：状态记为 failed 且抛原始错误', () async {
      final resolver = _ThrowingDohResolver();
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(0);
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      await expectLater(
        client.send(
          SourceRequest(
            url: 'http://doh-throw.example/x',
            timeout: const Duration(seconds: 10),
          ),
        ),
        throwsA(
          isA<SocketException>().having(
            (e) => e.message,
            'message',
            contains('直连连接失败'),
          ),
        ),
      );

      expect(resolver.calls, 1);
      expect(connector.dialed, isEmpty);
      expect(client.lastDohFallback, 'failed');
      expect(client.lastDohIps, 0);
    });
  });

  group('lastDohFallback / lastDohIps 状态流转', () {
    test('none → used → success，并记录解析到的 IP 数量', () async {
      final server = await _LocalHttpServer.start('doh-state');
      addTearDown(server.close);
      final connector = _LoopbackConnector(server.port);
      final direct = _ScriptedDirectHttpClient();
      late DartIoSourceHttpClient client;
      String? stateDuringResolve;
      int? ipsDuringResolve;
      final resolver = _FakeDohResolver(
        ips: const <String>['93.184.216.34', '93.184.216.35'],
        onResolve: () {
          stateDuringResolve = client.lastDohFallback;
          ipsDuringResolve = client.lastDohIps;
        },
      );
      client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      // 请求前：初始状态。
      expect(client.lastDohFallback, 'none');
      expect(client.lastDohIps, 0);

      final res = await client.send(
        SourceRequest(
          url: 'http://state-success.example/a',
          timeout: const Duration(seconds: 10),
        ),
      );

      expect(res.body, 'doh-state');
      // 查询进行中：used，此时尚未写入 IP 数量。
      expect(stateDuringResolve, 'used');
      expect(ipsDuringResolve, 0);
      // 重试成功后：success 且记录 IP 数量。
      expect(client.lastDohFallback, 'success');
      expect(client.lastDohIps, 2);
    });

    test('none → used → failed（解析为空）', () async {
      final direct = _ScriptedDirectHttpClient();
      late DartIoSourceHttpClient client;
      String? stateDuringResolve;
      final resolver = _FakeDohResolver(
        ips: const <String>[],
        onResolve: () => stateDuringResolve = client.lastDohFallback,
      );
      client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: _LoopbackConnector(0).call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      expect(client.lastDohFallback, 'none');
      expect(client.lastDohIps, 0);

      await expectLater(
        client.send(
          SourceRequest(
            url: 'http://state-failed.example/a',
            timeout: const Duration(seconds: 10),
          ),
        ),
        throwsA(isA<SocketException>()),
      );

      expect(stateDuringResolve, 'used');
      expect(client.lastDohFallback, 'failed');
      expect(client.lastDohIps, 0);
    });

    test('每次 send 开始时重置状态：DoH 成功后直连成功回到 none/0', () async {
      final server = await _LocalHttpServer.start('doh-reset');
      addTearDown(server.close);
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(server.port);
      final resolver = _FakeDohResolver(ips: const <String>['93.184.216.34']);
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      // 第一次：直连失败 → DoH 成功。
      final first = await client.send(
        SourceRequest(
          url: 'http://state-reset.example/a',
          timeout: const Duration(seconds: 10),
        ),
      );
      expect(first.body, 'doh-reset');
      expect(client.lastDohFallback, 'success');
      expect(client.lastDohIps, 1);

      // 第二次：直连可用（IP 字面量 + 直连放行），状态重置为 none/0。
      direct.failConnections = false;
      final second = await client.send(
        SourceRequest(
          url: 'http://127.0.0.1:${server.port}/b',
          timeout: const Duration(seconds: 10),
        ),
      );
      expect(second.statusCode, 200);
      expect(second.body, 'doh-reset');
      expect(client.lastDohFallback, 'none');
      expect(client.lastDohIps, 0);
      // 第二次没有触发 DoH。
      expect(resolver.calls, <String>['state-reset.example']);
    });
  });

  group('请求级诊断快照', () {
    test('并发请求各自快照不串，takeDiagnostics 消费后清除', () async {
      final server = await _LocalHttpServer.start('diag-concurrent');
      addTearDown(server.close);
      final rawProxy = await _RawProxyServer.start();
      addTearDown(rawProxy.close);
      final direct = _ScriptedDirectHttpClient();
      final connector = _LoopbackConnector(server.port);
      final started = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final resolver = _GatedDohResolver(
        ips: const <String>['93.184.216.34', '93.184.216.35'],
        started: started,
        release: release,
      );
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        connector: connector.call,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      final proxyRequest = SourceRequest(
        url: 'http://proxy-target.example/a',
        proxy: 'http://127.0.0.1:${rawProxy.port}',
        timeout: const Duration(seconds: 10),
      );
      final dohRequest = SourceRequest(
        url: 'http://doh-target.example/b',
        timeout: const Duration(seconds: 10),
      );

      // B 先进入 DoH 查询并挂起；A 在 B 查询期间走显式代理完成，再放行 B。
      final futureB = client.send(dohRequest);
      await started.future;
      final responseA = await client.send(proxyRequest);
      expect(responseA.statusCode, 200);
      release.complete();
      final responseB = await futureB;
      expect(responseB.statusCode, 200);
      expect(responseB.body, 'diag-concurrent');

      final snapshotA = client.takeDiagnostics(proxyRequest);
      final snapshotB = client.takeDiagnostics(dohRequest);
      expect(snapshotA, isNotNull);
      expect(snapshotA!.proxySource, 'explicit');
      expect(snapshotA.pacFallback, isFalse);
      expect(snapshotA.dohFallback, 'none');
      expect(snapshotA.dohIps, 0);

      expect(snapshotB, isNotNull);
      expect(snapshotB!.proxySource, 'none');
      expect(snapshotB.pacFallback, isFalse);
      expect(snapshotB.dohFallback, 'success');
      expect(snapshotB.dohIps, 2);

      // 快照按请求对象身份绑定；取出后清除，不会残留给复用的请求对象。
      expect(client.diagnosticsFor(proxyRequest), isNull);
      expect(client.diagnosticsFor(dohRequest), isNull);
      expect(client.takeDiagnostics(proxyRequest), isNull);
    });

    test('PAC 降级直连在快照中记录 pacFallback', () async {
      final direct = _ScriptedDirectHttpClient();
      final resolver = _FakeDohResolver(ips: const <String>[]);
      final provider = _FakeSystemProxyProvider(
        const SystemProxyInfo(
          host: '',
          port: 0,
          pacUrl: 'https://pac.example/proxy.pac',
        ),
      );
      final client = DartIoSourceHttpClient(
        httpClient: direct.build(),
        systemProxyProvider: provider,
        dohResolver: resolver,
        wait: (_) async {},
        randomInt: (_) => 0,
      );
      addTearDown(client.close);

      final request = SourceRequest(
        url: 'http://pac-target.example/x',
        timeout: const Duration(seconds: 10),
      );
      await expectLater(
        client.send(request),
        throwsA(isA<SocketException>()),
      );

      expect(client.lastProxyDiagnostic, 'pac_unsupported_fallback_direct');
      final snapshot = client.takeDiagnostics(request);
      expect(snapshot, isNotNull);
      expect(snapshot!.proxySource, 'none');
      expect(snapshot.pacFallback, isTrue);
      expect(snapshot.dohFallback, 'failed');
      expect(snapshot.dohIps, 0);
    });
  });
}
