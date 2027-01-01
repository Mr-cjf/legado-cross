/// Android Wi-Fi 系统代理适配测试。
///
/// 覆盖：
/// - SystemProxyProvider：默认 Noop 读取器返回 null 且不调用通道；注入
///   AndroidChannelProxyReader 解析原生 Map、缓存 30 秒；通道缺失/平台异常/
///   非法返回值返回 null；
/// - SystemProxyInfo：排除列表匹配与 findProxy 指令；
/// - DartIoSourceHttpClient：有系统代理走代理；无代理直连并记录
///   `platform_capability_unconfigured`；排除列表命中直连；PAC 降级直连并
///   记录；显式 SourceRequest.proxy 优先于系统代理。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/platform_diagnostic.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/engine/system_proxy_provider.dart';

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

/// 本地 HTTP 服务（直连目标）。
class _HttpProbeServer {
  _HttpProbeServer(this._server, this.tag);

  final HttpServer _server;
  final String tag;
  int hits = 0;

  String get url => 'http://${_server.address.address}:${_server.port}';

  static Future<_HttpProbeServer> start(String tag) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final probe = _HttpProbeServer(server, tag);
    server.listen((request) async {
      probe.hits++;
      request.response.statusCode = 200;
      request.response.headers.contentType =
          ContentType('text', 'plain', charset: 'utf-8');
      request.response.write(tag);
      await request.response.close();
    });
    return probe;
  }

  Future<void> close() => _server.close(force: true);
}

/// 原始 TCP 代理服务：不依赖 HttpServer 对绝对 URI 的解析，按连接应答。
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
          final body = utf8.encode(tag);
          try {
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

  Future<void> close() async {
    await _server.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test 默认用 mock HttpClient 阻断真实网络；本文件需要访问本地
  // 回环服务验证代理路由，显式恢复真实 HttpClient。
  HttpOverrides.global = null;

  group('SystemProxyProvider', () {
    test('默认读取器（非 Android）返回 unsupported 且不调用通道', () async {
      const channel = MethodChannel('legado/system_proxy_test_non_android');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var invoked = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        invoked++;
        return <String, Object?>{
          'host': '10.0.0.1',
          'port': 8080,
          'exclusionList': <String>[],
          'pacUrl': null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final provider = SystemProxyProvider();
      final result = await provider.read();
      expect(result.status, SystemProxyReadStatus.unsupported);
      expect(await provider.getProxy(), isNull);
      expect(invoked, 0);
    });

    test('Android 读取并解析系统代理，30 秒内使用缓存', () async {
      const channel = MethodChannel('legado/system_proxy_test_cache');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var invoked = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        invoked++;
        expect(call.method, kSystemProxyGetProxyMethod);
        return <String, Object?>{
          'host': '192.168.1.10',
          'port': 8888,
          'exclusionList': <String>['localhost', '*.example.com'],
          'pacUrl': null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var now = DateTime(2026, 1, 1, 12);
      final provider = SystemProxyProvider(
        reader: AndroidChannelProxyReader(channel: channel),
        now: () => now,
      );
      final first = await provider.getProxy();
      expect(first, isNotNull);
      expect(first!.host, '192.168.1.10');
      expect(first.port, 8888);
      expect(first.exclusionList, <String>['localhost', '*.example.com']);
      expect(first.pacUrl, isNull);
      expect(first.hasPac, isFalse);
      expect(first.hasHostProxy, isTrue);
      expect(invoked, 1);

      expect(await provider.getProxy(), same(first));
      expect(invoked, 1);

      now = now.add(const Duration(seconds: 29));
      await provider.getProxy();
      expect(invoked, 1);

      now = now.add(const Duration(seconds: 2));
      await provider.getProxy();
      expect(invoked, 2);

      provider.invalidateCache();
      await provider.getProxy();
      expect(invoked, 3);
    });

    test('缓存无代理结果，30 秒后重新查询', () async {
      const channel = MethodChannel('legado/system_proxy_test_null_cache');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var invoked = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        invoked++;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var now = DateTime(2026, 1, 1);
      final provider = SystemProxyProvider(
        reader: AndroidChannelProxyReader(channel: channel),
        now: () => now,
      );
      expect(await provider.getProxy(), isNull);
      expect(await provider.getProxy(), isNull);
      expect(invoked, 1);
      now = now.add(const Duration(seconds: 31));
      expect(await provider.getProxy(), isNull);
      expect(invoked, 2);
    });

    test('通道缺失、平台异常与非法返回值均返回 null', () async {
      const channel = MethodChannel('legado/system_proxy_test_errors');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final provider = SystemProxyProvider(
        reader: AndroidChannelProxyReader(channel: channel),
      );

      // 未注册处理器：MissingPluginException 被吞掉，按直连处理。
      expect(await provider.getProxy(), isNull);
      provider.invalidateCache();

      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'denied');
      });
      expect(await provider.getProxy(), isNull);
      provider.invalidateCache();

      messenger.setMockMethodCallHandler(channel, (call) async => 'not-a-map');
      expect(await provider.getProxy(), isNull);
      provider.invalidateCache();

      messenger.setMockMethodCallHandler(
        channel,
        (call) async => <String, Object?>{
          'host': '',
          'port': 0,
          'exclusionList': <String>[],
          'pacUrl': null,
        },
      );
      expect(await provider.getProxy(), isNull);
    });

    test('PAC-only 返回结构保留 pacUrl，指令降级为 DIRECT', () async {
      const channel = MethodChannel('legado/system_proxy_test_pac');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => <String, Object?>{
          'host': '',
          'port': 0,
          'exclusionList': <String>[],
          'pacUrl': 'http://192.168.1.10/proxy.pac',
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final provider = SystemProxyProvider(
        reader: AndroidChannelProxyReader(channel: channel),
      );
      final info = await provider.getProxy();
      expect(info, isNotNull);
      expect(info!.hasPac, isTrue);
      expect(info.pacUrl, 'http://192.168.1.10/proxy.pac');
      expect(info.hasHostProxy, isFalse);
      expect(info.directiveForHost('example.com'), 'DIRECT');
    });
  });

  group('SystemProxyInfo 指令与排除列表', () {
    test('生成 PROXY 指令，排除列表命中返回 DIRECT', () {
      const info = SystemProxyInfo(
        host: '192.168.1.10',
        port: 8888,
        exclusionList: <String>[
          'localhost',
          '*.internal.example',
          '.corp.test',
          '127.0.0.1',
        ],
      );
      expect(info.directiveForHost('example.com'), 'PROXY 192.168.1.10:8888');
      expect(info.directiveForHost('localhost'), 'DIRECT');
      expect(info.directiveForHost('api.internal.example'), 'DIRECT');
      expect(info.directiveForHost('internal.example'), 'DIRECT');
      expect(info.directiveForHost('corp.test'), 'DIRECT');
      expect(info.directiveForHost('x.corp.test'), 'DIRECT');
      expect(info.directiveForHost('127.0.0.1'), 'DIRECT');
      expect(info.directiveForHost('LOCALHOST.'), 'DIRECT');
      expect(
        info.directiveForHost('not-excluded.example'),
        'PROXY 192.168.1.10:8888',
      );
    });

    test('IPv6 代理主机加方括号，PAC 配置优先返回 DIRECT', () {
      const info = SystemProxyInfo(host: 'fe80::1', port: 8080);
      expect(info.directiveForHost('example.com'), 'PROXY [fe80::1]:8080');
      const pac = SystemProxyInfo(
        host: '192.168.1.10',
        port: 8888,
        pacUrl: 'http://192.168.1.10/proxy.pac',
      );
      expect(pac.hasPac, isTrue);
      expect(pac.directiveForHost('example.com'), 'DIRECT');
    });

    test('IP 排除项只做精确匹配', () {
      const info = SystemProxyInfo(
        host: '192.168.1.10',
        port: 8888,
        exclusionList: <String>['127.0.0.1'],
      );
      expect(info.isExcludedForHost('127.0.0.1'), isTrue);
      expect(info.isExcludedForHost('127.0.0.2'), isFalse);
      expect(info.isExcludedForHost('127.0.0.10'), isFalse);
    });
  });

  group('DartIoSourceHttpClient 系统代理', () {
    test('存在系统代理时请求经代理发送', () async {
      final proxyServer = await _RawProxyServer.start('proxy');
      addTearDown(proxyServer.close);
      final provider = _FakeSystemProxyProvider(
        SystemProxyInfo(host: '127.0.0.1', port: proxyServer.port),
      );
      final client = DartIoSourceHttpClient(systemProxyProvider: provider);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(url: 'http://system-proxy-target.invalid/hello'),
      );
      expect(res.statusCode, 200);
      expect(res.body, 'proxy');
      expect(proxyServer.hits, 1);
      expect(provider.calls, 1);
      expect(client.lastProxySource, 'system');
      expect(client.lastProxyDiagnostic, isNull);
    });

    test('无系统代理时直连', () async {
      final directServer = await _HttpProbeServer.start('direct');
      addTearDown(directServer.close);
      final provider = _FakeSystemProxyProvider(null);
      final client = DartIoSourceHttpClient(systemProxyProvider: provider);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(url: '${directServer.url}/hello'),
      );
      expect(res.statusCode, 200);
      expect(res.body, 'direct');
      expect(directServer.hits, 1);
      expect(provider.calls, 1);
      expect(client.lastProxySource, 'none');
      // 能力可用但读取器返回 unconfigured：记平台能力未配置诊断，走直连。
      expect(
        client.lastProxyDiagnostic,
        PlatformDiagnosticCode.platformCapabilityUnconfigured,
      );
    });

    test('目标命中 exclusionList 时直连', () async {
      final proxyServer = await _RawProxyServer.start('proxy');
      final directServer = await _HttpProbeServer.start('direct');
      addTearDown(proxyServer.close);
      addTearDown(directServer.close);
      final provider = _FakeSystemProxyProvider(
        SystemProxyInfo(
          host: '127.0.0.1',
          port: proxyServer.port,
          exclusionList: const <String>['127.0.0.1'],
        ),
      );
      final client = DartIoSourceHttpClient(systemProxyProvider: provider);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(url: '${directServer.url}/ok'),
      );
      expect(res.body, 'direct');
      expect(directServer.hits, 1);
      expect(proxyServer.hits, 0);
      expect(client.lastProxySource, 'system');
    });

    test('pacUrl 非空时降级直连并记录诊断', () async {
      final proxyServer = await _RawProxyServer.start('proxy');
      final directServer = await _HttpProbeServer.start('direct');
      addTearDown(proxyServer.close);
      addTearDown(directServer.close);
      final provider = _FakeSystemProxyProvider(
        SystemProxyInfo(
          host: '127.0.0.1',
          port: proxyServer.port,
          pacUrl: 'http://127.0.0.1/proxy.pac',
        ),
      );
      final client = DartIoSourceHttpClient(systemProxyProvider: provider);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(url: '${directServer.url}/pac'),
      );
      expect(res.body, 'direct');
      expect(directServer.hits, 1);
      expect(proxyServer.hits, 0);
      expect(client.lastProxySource, 'none');
      expect(client.lastProxyDiagnostic, 'pac_unsupported_fallback_direct');
    });

    test('显式 SourceRequest.proxy 优先于系统代理', () async {
      final explicitProxy = await _RawProxyServer.start('explicit');
      final systemProxy = await _RawProxyServer.start('system');
      addTearDown(explicitProxy.close);
      addTearDown(systemProxy.close);
      final provider = _FakeSystemProxyProvider(
        SystemProxyInfo(host: '127.0.0.1', port: systemProxy.port),
      );
      final client = DartIoSourceHttpClient(systemProxyProvider: provider);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(
          url: 'http://explicit-target.invalid/x',
          proxy: 'http://127.0.0.1:${explicitProxy.port}',
        ),
      );
      expect(res.body, 'explicit');
      expect(explicitProxy.hits, 1);
      expect(systemProxy.hits, 0);
      expect(provider.calls, 0);
      expect(client.lastProxySource, 'explicit');
    });
  });
}
