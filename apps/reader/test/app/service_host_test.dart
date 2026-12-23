import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/service_host.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

ServiceHost buildHost({int mcpPort = 0, int debugWsPort = 0}) {
  return ServiceHost(
    services: createDefaultAppServices(),
    mcpConfig: McpServerConfig(port: mcpPort),
    debugWsConfig: DebugWsConfig(port: debugWsPort, tokenRequired: false),
  );
}

Future<Map<String, dynamic>> postMcpPing(String endpoint) async {
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.postUrl(Uri.parse(endpoint));
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode(<String, Object>{'jsonrpc': '2.0', 'id': 1, 'method': 'ping'}),
    );
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    expect(response.statusCode, HttpStatus.ok, reason: body);
    return Map<String, dynamic>.from(jsonDecode(body) as Map);
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('ServiceHost 启动/停止', () {
    test('start 启动两个服务，mcpEndpoint 可访问（ping 返回 JSON-RPC）', () async {
      final host = buildHost();
      addTearDown(host.close);
      expect(host.mcpRunning, isFalse);
      expect(host.debugWsRunning, isFalse);

      await host.start();
      expect(host.mcpRunning, isTrue);
      expect(host.debugWsRunning, isTrue);
      expect(host.mcpError, isNull);
      expect(host.debugWsError, isNull);
      expect(host.mcpPort, greaterThan(0));
      expect(host.debugWsPort, greaterThan(0));
      expect(host.mcpEndpoint, 'http://127.0.0.1:${host.mcpPort}/mcp');

      final json = await postMcpPing(host.mcpEndpoint);
      expect(json['jsonrpc'], '2.0');
      expect(json['id'], 1);
      expect(json['result'], isA<Map>());
      expect(json.containsKey('error'), isFalse);
    });

    test('调试 WS 可完成握手（tokenRequired: false，协议首项 legado）', () async {
      final host = buildHost();
      addTearDown(host.close);
      await host.start();

      final socket = await WebSocket.connect(
        'ws://127.0.0.1:${host.debugWsPort}/bookSourceDebug',
        protocols: const <String>[wsLegadoProtocol],
      );
      expect(socket.readyState, WebSocket.open);
      expect(socket.protocol, wsLegadoProtocol);
      await socket.close();
      await socket.done;
    });

    test('stop 后停止监听并释放端口，可重复 start/stop', () async {
      final host = buildHost();
      addTearDown(host.close);
      await host.start();
      final mcpPort = host.mcpPort;
      final wsPort = host.debugWsPort!;

      // 重复 start 幂等：不抛错、端口不变。
      await host.start();
      expect(host.mcpPort, mcpPort);
      expect(host.debugWsPort, wsPort);

      await host.stop();
      expect(host.mcpRunning, isFalse);
      expect(host.debugWsRunning, isFalse);
      expect(host.debugWsPort, isNull);

      // 端口已释放：可重新绑定。
      final probeMcp = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        mcpPort,
      );
      await probeMcp.close();
      final probeWs = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        wsPort,
      );
      await probeWs.close();

      // 重复 stop 幂等。
      await host.stop();

      // 停止后可再次启动。
      await host.start();
      expect(host.mcpRunning, isTrue);
      expect(host.debugWsRunning, isTrue);
      await host.stop();
    });

    test('未启动时 stop/close 不抛错', () async {
      final host = buildHost();
      await host.stop();
      await host.close();
      await host.close(); // 重复 close 安全
      expect(host.mcpRunning, isFalse);
      expect(host.debugWsRunning, isFalse);
    });

    test('close 后 updateConfigs 抛 StateError', () async {
      final host = buildHost();
      await host.close();

      expect(
        () => host.updateConfigs(
          mcpConfig: const McpServerConfig(port: 0),
          debugWsConfig: const DebugWsConfig(port: 0, tokenRequired: false),
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('ServiceHost 启动失败隔离', () {
    test('MCP 端口被占用：记录 mcpError 不抛出，调试 WS 仍启动', () async {
      final occupied = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(occupied.close);
      final host = buildHost(mcpPort: occupied.port);
      addTearDown(host.close);

      await host.start();
      expect(host.mcpError, isNotNull);
      expect(host.mcpRunning, isFalse);
      expect(host.debugWsError, isNull);
      expect(host.debugWsRunning, isTrue);

      // 释放占用后可重试成功。
      await occupied.close();
      await host.start();
      expect(host.mcpRunning, isTrue);
      expect(host.mcpError, isNull);
    });

    test('调试 WS 端口被占用：记录 debugWsError 不抛出，MCP 仍启动', () async {
      final occupied = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(occupied.close);
      final host = buildHost(debugWsPort: occupied.port);
      addTearDown(host.close);

      await host.start();
      expect(host.debugWsError, isNotNull);
      expect(host.debugWsRunning, isFalse);
      expect(host.mcpError, isNull);
      expect(host.mcpRunning, isTrue);
    });

    test('两个端口都被占用：两者错误均被记录且不抛出', () async {
      final occupiedMcp = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(occupiedMcp.close);
      final occupiedWs = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(occupiedWs.close);
      final host = buildHost(
        mcpPort: occupiedMcp.port,
        debugWsPort: occupiedWs.port,
      );
      addTearDown(host.close);

      await host.start();
      expect(host.mcpError, isNotNull);
      expect(host.debugWsError, isNotNull);
      expect(host.mcpRunning, isFalse);
      expect(host.debugWsRunning, isFalse);
      await host.stop();
    });
  });

  group('默认配置', () {
    test('默认 MCP 127.0.0.1:1236/mcp 无令牌；调试 WS 127.0.0.1:1235 不要求令牌', () {
      final host = ServiceHost(services: createDefaultAppServices());
      addTearDown(host.close);
      expect(host.mcpServer.config.host, '127.0.0.1');
      expect(host.mcpServer.config.port, 1236);
      expect(host.mcpServer.config.path, '/mcp');
      expect(host.mcpServer.config.tokenRequired, isFalse);
      expect(host.debugWsServer.config.host, '127.0.0.1');
      expect(host.debugWsServer.config.port, 1235);
      expect(host.debugWsServer.config.tokenRequired, isFalse);
    });
  });

  group('ServiceHost 并发与活动注入', () {
    test('并发 start 串行执行：只启动一次且端口唯一', () async {
      final host = buildHost();
      addTearDown(host.close);

      await Future.wait(<Future<void>>[
        host.start(),
        host.start(),
        host.start(),
      ]);
      expect(host.isRunning, isTrue);
      final mcpPort = host.mcpPort;
      final wsPort = host.debugWsPort;
      expect(mcpPort, greaterThan(0));
      expect(wsPort, greaterThan(0));

      await host.start();
      expect(host.mcpPort, mcpPort);
      expect(host.debugWsPort, wsPort);
    });

    test('并发 start/stop 按调用顺序排队：最终为已停止且可再次启动', () async {
      final host = buildHost();
      addTearDown(host.close);

      await Future.wait(<Future<void>>[host.start(), host.stop()]);
      expect(host.isRunning, isFalse);
      expect(host.mcpError, isNull);
      expect(host.debugWsError, isNull);

      await host.start();
      expect(host.isRunning, isTrue);
      await host.stop();
      expect(host.isRunning, isFalse);
    });

    test('注入 McpActivityTracker 后与服务共享同一实例', () async {
      final tracker = McpActivityTracker();
      final host = ServiceHost(
        services: createDefaultAppServices(),
        mcpConfig: McpServerConfig(port: 0),
        debugWsConfig: DebugWsConfig(port: 0, tokenRequired: false),
        activity: tracker,
      );
      addTearDown(host.close);

      expect(host.activity, same(tracker));
      expect(host.mcpServer.activity, same(tracker));
      await host.start();
      expect(host.mcpServer.activity, same(tracker));

      final defaultHost = ServiceHost(services: createDefaultAppServices());
      addTearDown(defaultHost.close);
      expect(defaultHost.activity, isNull);
    });
  });
}
