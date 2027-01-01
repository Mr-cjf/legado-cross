/// 系统代理能力诊断映射测试（`DartIoSourceHttpClient` + `SystemProxyProvider.read()`）。
///
/// 覆盖能力矩阵与读取器三态到诊断码 / `proxyStatus` 的映射（不依赖真实系统
/// 环境、不联网）：
/// - `systemProxyRead` 为 planned → `platform_capability_planned`，不调用读取器；
/// - `systemProxyRead` 为 unavailable → `platform_capability_unavailable`，
///   不调用读取器；
/// - 能力可用 + 读取器 unconfigured → `platform_capability_unconfigured`；
/// - 能力可用 + 读取器 unsupported → `platform_capability_unavailable`（fallback）；
/// - 能力可用 + 读取器 configured → `proxyStatus=configured`，代理路径语义不变。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/platform_diagnostic.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/engine/system_proxy_provider.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/core/platform/platform_id.dart';

/// 假系统代理读取器：返回固定三态结果并统计调用次数。
class _FakeSystemProxyReader implements SystemProxyReader {
  _FakeSystemProxyReader(this.result);

  final SystemProxyReadResult result;
  int calls = 0;

  @override
  Future<SystemProxyReadResult> read() async {
    calls++;
    return result;
  }
}

/// 本地 HTTP 服务：直连目标（127.0.0.1 字面量，不触发 DoH）。
class _DirectProbeServer {
  _DirectProbeServer(this._server, this.tag);

  final HttpServer _server;
  final String tag;

  String get url => 'http://${_server.address.address}:${_server.port}';

  static Future<_DirectProbeServer> start(String tag) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final probe = _DirectProbeServer(server, tag);
    server.listen((request) async {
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

/// 原始 TCP 代理服务：不解析绝对 URI，按连接直接返回 200。
class _RawProxyServer {
  _RawProxyServer(this._server, this.tag);

  final ServerSocket _server;
  final String tag;
  int hits = 0;

  int get port => _server.port;

  static Future<_RawProxyServer> start(String tag) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _RawProxyServer(server, tag);
    server.listen((socket) {
      proxy.hits++;
      var responded = false;
      socket.listen(
        (_) {
          if (responded) return;
          responded = true;
          try {
            final body = utf8.encode(tag);
            socket.add(
              utf8.encode(
                'HTTP/1.1 200 OK\r\n'
                'Content-Type: text/plain; charset=utf-8\r\n'
                'Content-Length: ${body.length}\r\n'
                'Connection: close\r\n'
                '\r\n',
              ),
            );
            socket.add(body);
            unawaited(socket.close());
          } catch (_) {
            // 对端提前关闭时忽略，避免测试进程出现未捕获异步异常。
          }
        },
        onError: (Object _) {},
      );
    });
    return proxy;
  }

  Future<void> close() => _server.close();
}

/// 构造带注入能力矩阵与假读取器的客户端（TTL=0，避免跨请求缓存）。
DartIoSourceHttpClient _buildClient({
  required _FakeSystemProxyReader reader,
  required PlatformId platform,
}) {
  return DartIoSourceHttpClient(
    systemProxyProvider: SystemProxyProvider(
      reader: reader,
      cacheTtl: Duration.zero,
    ),
    platformCapabilities: PlatformCapabilities.forPlatform(platform),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test 默认用 mock HttpClient 阻断真实网络；本文件需要本地回环服务
  // 验证代理/直连路由，显式恢复真实 HttpClient。
  HttpOverrides.global = null;

  group('系统代理能力诊断映射', () {
    test('planned：不调用读取器，记 platform_capability_planned', () async {
      final server = await _DirectProbeServer.start('planned-direct');
      addTearDown(server.close);
      final reader = _FakeSystemProxyReader(
        const SystemProxyReadResult.configured(
          SystemProxyInfo(host: '127.0.0.1', port: 1),
        ),
      );
      final client = _buildClient(reader: reader, platform: PlatformId.ohos);
      addTearDown(client.close);
      final request = SourceRequest(url: '${server.url}/planned');

      final res = await client.send(request);

      expect(res.statusCode, 200);
      expect(reader.calls, 0);
      expect(client.lastProxySource, 'none');
      expect(
        client.lastProxyDiagnostic,
        PlatformDiagnosticCode.platformCapabilityPlanned,
      );
      final snapshot = client.takeDiagnostics(request);
      expect(snapshot, isNotNull);
      expect(snapshot!.proxyStatus, 'planned');
      expect(snapshot.proxySource, 'none');
      expect(snapshot.pacFallback, isFalse);
    });

    test('unavailable：不调用读取器，记 platform_capability_unavailable', () async {
      final server = await _DirectProbeServer.start('unavailable-direct');
      addTearDown(server.close);
      final reader = _FakeSystemProxyReader(
        const SystemProxyReadResult.configured(
          SystemProxyInfo(host: '127.0.0.1', port: 1),
        ),
      );
      final client = _buildClient(reader: reader, platform: PlatformId.ios);
      addTearDown(client.close);
      final request = SourceRequest(url: '${server.url}/unavailable');

      final res = await client.send(request);

      expect(res.statusCode, 200);
      expect(reader.calls, 0);
      expect(client.lastProxySource, 'none');
      expect(
        client.lastProxyDiagnostic,
        PlatformDiagnosticCode.platformCapabilityUnavailable,
      );
      final snapshot = client.takeDiagnostics(request);
      expect(snapshot, isNotNull);
      expect(snapshot!.proxyStatus, 'unavailable');
    });

    test('available + unconfigured：记 platform_capability_unconfigured', () async {
      final server = await _DirectProbeServer.start('unconfigured-direct');
      addTearDown(server.close);
      final reader = _FakeSystemProxyReader(
        const SystemProxyReadResult.unconfigured(),
      );
      final client = _buildClient(reader: reader, platform: PlatformId.android);
      addTearDown(client.close);
      final request = SourceRequest(url: '${server.url}/unconfigured');

      final res = await client.send(request);

      expect(res.statusCode, 200);
      expect(reader.calls, 1);
      expect(client.lastProxySource, 'none');
      expect(
        client.lastProxyDiagnostic,
        PlatformDiagnosticCode.platformCapabilityUnconfigured,
      );
      final snapshot = client.takeDiagnostics(request);
      expect(snapshot, isNotNull);
      expect(snapshot!.proxyStatus, 'unconfigured');
      expect(snapshot.proxySource, 'none');
      expect(snapshot.pacFallback, isFalse);
    });

    test('available + unsupported：按 fallback 记 platform_capability_unavailable', () async {
      final server = await _DirectProbeServer.start('unsupported-direct');
      addTearDown(server.close);
      final reader = _FakeSystemProxyReader(
        const SystemProxyReadResult.unsupported(),
      );
      final client = _buildClient(reader: reader, platform: PlatformId.linux);
      addTearDown(client.close);
      final request = SourceRequest(url: '${server.url}/unsupported');

      final res = await client.send(request);

      expect(res.statusCode, 200);
      expect(reader.calls, 1);
      expect(client.lastProxySource, 'none');
      expect(
        client.lastProxyDiagnostic,
        PlatformDiagnosticCode.platformCapabilityUnavailable,
      );
      final snapshot = client.takeDiagnostics(request);
      expect(snapshot, isNotNull);
      expect(snapshot!.proxyStatus, 'unavailable');
    });

    test('available + configured：proxyStatus=configured 且经系统代理发送', () async {
      final proxyServer = await _RawProxyServer.start('system-proxy');
      addTearDown(proxyServer.close);
      final reader = _FakeSystemProxyReader(
        SystemProxyReadResult.configured(
          SystemProxyInfo(host: '127.0.0.1', port: proxyServer.port),
        ),
      );
      final client = _buildClient(reader: reader, platform: PlatformId.linux);
      addTearDown(client.close);
      final request = SourceRequest(
        url: 'http://system-proxy-target.invalid/ok',
      );

      final res = await client.send(request);

      expect(res.statusCode, 200);
      expect(res.body, 'system-proxy');
      expect(proxyServer.hits, 1);
      expect(reader.calls, 1);
      expect(client.lastProxySource, 'system');
      expect(client.lastProxyDiagnostic, isNull);
      final snapshot = client.takeDiagnostics(request);
      expect(snapshot, isNotNull);
      expect(snapshot!.proxyStatus, 'configured');
      expect(snapshot.proxySource, 'system');
      expect(snapshot.pacFallback, isFalse);
    });
  });
}
