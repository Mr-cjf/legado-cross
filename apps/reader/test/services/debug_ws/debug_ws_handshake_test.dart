import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';

import '../../core/parser/parser_test_support.dart';
import 'debug_ws_test_support.dart';

void main() {
  group('服务启动与停止', () {
    test('port=0 临时端口：默认仅监听 127.0.0.1', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = DebugWsServer(
        services: services,
        config: const DebugWsConfig(port: 0, accessToken: wsTestToken),
      );
      expect(server.isRunning, isFalse);
      expect(server.port, isNull);
      expect(server.host, isNull);

      await server.start();
      expect(server.isRunning, isTrue);
      expect(server.host, '127.0.0.1');
      expect(server.port, isNotNull);
      expect(server.port, greaterThan(0));

      await expectLater(server.start(), throwsStateError);

      await server.stop();
      expect(server.isRunning, isFalse);
      expect(server.port, isNull);
      await server.stop(); // 幂等
    });

    test('并发 start 仅一个成功，端口正常且不泄漏 HttpServer', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = DebugWsServer(
        services: services,
        config: const DebugWsConfig(port: 0, accessToken: wsTestToken),
      );

      final first = server.start();
      final second = server.start();
      await expectLater(second, throwsStateError);
      await first;
      expect(server.isRunning, isTrue);
      expect(server.host, '127.0.0.1');
      expect(server.port, greaterThan(0));

      await server.stop();
      expect(server.isRunning, isFalse);
      expect(server.port, isNull);
    });
  });

  group('握手令牌校验（Sec-WebSocket-Protocol）', () {
    test('合法协议头 legado + legado.token.<令牌> 完成握手', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(server.port!);
      expect(client.socket.readyState, WebSocket.open);
      expect(client.socket.protocol, wsLegadoProtocol);
      await client.close();
      await client.waitClosed();
    });

    test('缺少协议头 / 仅 legado / 错误令牌 / 顺序颠倒 / 多余项均被拒绝', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);
      final url = 'ws://127.0.0.1:${server.port}/bookSourceDebug';

      Future<void> expectRejected(List<String>? protocols) {
        return expectLater(
          protocols == null
              ? WebSocket.connect(url)
              : WebSocket.connect(url, protocols: protocols),
          throwsA(isA<WebSocketException>()),
        );
      }

      await expectRejected(null);
      await expectRejected(const <String>['legado']);
      await expectRejected(<String>['legado', buildWsTokenProtocol('wrong')!]);
      await expectRejected(<String>[
        buildWsTokenProtocol(wsTestToken)!,
        'legado',
      ]);
      await expectRejected(<String>[
        'legado',
        buildWsTokenProtocol(wsTestToken)!,
        'extra',
      ]);
    });

    test('拒绝时返回 403 与说明正文，不泄露令牌', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final wrongToken = buildWsTokenProtocol('wrong-token')!;
      final raw = await rawHttpRequest(
        server.port!,
        path: '/bookSourceDebug',
        headers: wsUpgradeHeaders(protocols: 'legado, $wrongToken'),
      );
      expect(raw.statusCode, HttpStatus.forbidden);
      expect(raw.body, 'Web 书源访问令牌未配置或不正确');
      expect(raw.headers.value('cache-control'), 'no-store');
      expect(raw.headers.value('x-content-type-options'), 'nosniff');
      expect(raw.body, isNot(contains(wrongToken)));
      expect(raw.body, isNot(contains('wrong-token')));
    });

    test('启用令牌保护但未配置令牌：一律拒绝', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services, accessToken: null);

      await expectLater(
        openWsClient(server.port!),
        throwsA(isA<WebSocketException>()),
      );
      final raw = await rawHttpRequest(
        server.port!,
        path: '/bookSourceDebug',
        headers: wsUpgradeHeaders(protocols: 'legado'),
      );
      expect(raw.statusCode, HttpStatus.forbidden);
      expect(raw.body, 'Web 书源访问令牌未配置或不正确');
    });

    test('关闭令牌保护：仅需 legado；非 legado 开头仍拒绝', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(
        services,
        accessToken: null,
        tokenRequired: false,
      );

      final client = await openWsClient(server.port!, tokenRequired: false);
      expect(client.socket.readyState, WebSocket.open);
      await client.close();
      await client.waitClosed();

      await expectLater(
        connectWs(
          server.port!,
          protocols: <String>[buildWsTokenProtocol(wsTestToken)!],
        ),
        throwsA(isA<WebSocketException>()),
      );
    });
  });

  group('路由与升级请求', () {
    test('未知路由返回 404 WebSocket route not found', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);
      final port = server.port!;

      final plain = await rawHttpRequest(port, path: '/unknown');
      expect(plain.statusCode, HttpStatus.notFound);
      expect(plain.body, 'WebSocket route not found');

      final upgrade = await rawHttpRequest(
        port,
        path: '/bookSourceDebug/extra',
        headers: wsUpgradeHeaders(
          protocols: 'legado, ${buildWsTokenProtocol(wsTestToken)}',
        ),
      );
      expect(upgrade.statusCode, HttpStatus.notFound);
      expect(upgrade.body, 'WebSocket route not found');

      await expectLater(
        WebSocket.connect('ws://127.0.0.1:$port/unknown'),
        throwsA(isA<WebSocketException>()),
      );
    });

    test('已知路由的普通 HTTP 请求返回 400（要求 WebSocket 升级）', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      for (final path in WsRoutes.all) {
        final raw = await rawHttpRequest(server.port!, path: path);
        expect(raw.statusCode, HttpStatus.badRequest, reason: path);
        expect(raw.body, 'WebSocket upgrade required');
      }
    });
  });

  group('Host / Origin 校验', () {
    String validProtocols() =>
        'legado, ${buildWsTokenProtocol(wsTestToken)!}';

    test('伪造 Host（127.0.0.1.evil.com）握手前返回 403，不泄露细节', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final raw = await rawHttpRequest(
        server.port!,
        path: '/bookSourceDebug',
        headers: <String, String>{
          ...wsUpgradeHeaders(protocols: validProtocols()),
          'host': '127.0.0.1.evil.com:1235',
        },
      );
      expect(raw.statusCode, HttpStatus.forbidden);
      expect(raw.body, wsAccessForbiddenBody);
      expect(raw.headers.value('cache-control'), 'no-store');
      expect(raw.body, isNot(contains('evil')));
    });

    test('Origin 为外部站点：握手前返回 403', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);
      final port = server.port!;

      final raw = await rawHttpRequest(
        port,
        path: '/bookSourceDebug',
        headers: <String, String>{
          ...wsUpgradeHeaders(protocols: validProtocols()),
          'origin': 'http://evil.example',
        },
      );
      expect(raw.statusCode, HttpStatus.forbidden);
      expect(raw.body, wsAccessForbiddenBody);
      expect(raw.headers.value('cache-control'), 'no-store');
      expect(raw.body, isNot(contains('evil')));

      await expectLater(
        WebSocket.connect(
          'ws://127.0.0.1:$port/bookSourceDebug',
          protocols: <String>[
            wsLegadoProtocol,
            buildWsTokenProtocol(wsTestToken)!,
          ],
          headers: <String, String>{'origin': 'http://evil.example'},
        ),
        throwsA(isA<WebSocketException>()),
      );
    });

    test('Origin 为回环地址放行；无 Origin 放行', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);
      final port = server.port!;
      final protocols = <String>[
        wsLegadoProtocol,
        buildWsTokenProtocol(wsTestToken)!,
      ];

      final withOrigin = await WebSocket.connect(
        'ws://127.0.0.1:$port/bookSourceDebug',
        protocols: protocols,
        headers: <String, String>{'origin': 'http://127.0.0.1:$port'},
      );
      expect(withOrigin.readyState, WebSocket.open);
      await withOrigin.close();
      await withOrigin.done;

      final noOrigin = await WebSocket.connect(
        'ws://127.0.0.1:$port/bookSourceDebug',
        protocols: protocols,
      );
      expect(noOrigin.readyState, WebSocket.open);
      await noOrigin.close();
      await noOrigin.done;
    });

    test('重复 Origin 头视为非法：握手前返回 403', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final raw = await rawHttpRequest(
        server.port!,
        path: '/bookSourceDebug',
        headers: wsUpgradeHeaders(protocols: validProtocols()),
        addedHeaders: const <MapEntry<String, String>>[
          MapEntry<String, String>('origin', 'http://127.0.0.1:1235'),
          MapEntry<String, String>('origin', 'http://127.0.0.1:1236'),
        ],
      );
      expect(raw.statusCode, HttpStatus.forbidden);
      expect(raw.body, wsAccessForbiddenBody);
    });
  });

  group('连接数上限', () {
    test('超过 maxConnections：握手前返回 503 且 cache-control: no-store', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services, maxConnections: 2);
      final port = server.port!;

      final first = await openWsClient(port, path: WsRoutes.searchBook);
      final second = await openWsClient(port, path: WsRoutes.searchBook);

      final raw = await rawHttpRequest(
        port,
        path: WsRoutes.searchBook,
        headers: wsUpgradeHeaders(
          protocols: 'legado, ${buildWsTokenProtocol(wsTestToken)}',
        ),
      );
      expect(raw.statusCode, HttpStatus.serviceUnavailable);
      expect(raw.body, wsTooManyConnectionsBody);
      expect(raw.headers.value('cache-control'), 'no-store');

      // 关闭一个连接释放名额后可重新握手。
      await first.close();
      await first.waitClosed();
      WebSocket? reopened;
      final stopwatch = Stopwatch()..start();
      while (stopwatch.elapsed < const Duration(seconds: 5)) {
        try {
          reopened = await connectWs(
            port,
            path: WsRoutes.searchBook,
            protocols: <String>[
              wsLegadoProtocol,
              buildWsTokenProtocol(wsTestToken)!,
            ],
          );
          break;
        } on WebSocketException {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
      expect(reopened, isNotNull);
      await reopened!.close();
      await reopened.done;
      await second.close();
      await second.waitClosed();
    });
  });

  group('消息大小上限', () {
    test('首消息超过 maxMessageBytes：close 1009 消息过大', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services, maxMessageBytes: 32);

      final client = await openWsClient(server.port!);
      client.sendText('{"key":"${'a' * 64}","tag":"$wsTestSourceUrl"}');
      await client.waitClosed();

      expect(client.messages, isEmpty);
      expect(client.closeCode, WebSocketStatus.messageTooBig);
      expect(client.closeReason, '消息过大');
    });

    test('认证后后续帧超过上限：close 1009 消息过大并释放调试通道', () async {
      final gated = GatedHttpClient(FakeSourceHttpClient(wsTestRoutes()));
      final services = buildWsTestServices(httpClient: gated);
      addTearDown(services.close);
      final server = await startTestServer(services, maxMessageBytes: 64);

      final client = await openWsClient(server.port!);
      client.sendJson(<String, Object?>{'key': 'abc', 'tag': wsTestSourceUrl});
      await waitUntil(
        () => services.debugger.isBusy && client.messages.isNotEmpty,
        reason: '调试开始',
      );
      client.sendText('x' * 128);
      await client.waitClosed();

      expect(client.closeCode, WebSocketStatus.messageTooBig);
      expect(client.closeReason, '消息过大');
      await waitUntil(() => !services.debugger.isBusy, reason: '释放调试通道');
      gated.gate.complete();
    });
  });
}
