/// 调试 WebSocket 服务（兼容规范第 3 节）。
///
/// 基于 `dart:io` [HttpServer] + [WebSocketTransformer]，默认监听
/// `127.0.0.1:1235`，提供 `/bookSourceDebug`、`/rssSourceDebug`、`/searchBook`
/// 三个路由；书源调试通道互斥由 [SourceDebugger] 负责。
library;

import 'dart:async';
import 'dart:io';

import '../../core/legado_core.dart';
import '../shared/local_access_policy.dart';
import 'debug_ws_config.dart';
import 'ws_protocol.dart';
import 'ws_sessions.dart';

/// 调试 WebSocket Server。
class DebugWsServer {
  DebugWsServer({
    required this.services,
    this.config = const DebugWsConfig(),
  }) : assert(config.authTimeout > Duration.zero, 'authTimeout 必须大于 0'),
       assert(
         config.heartbeatInterval > Duration.zero,
         'heartbeatInterval 必须大于 0',
       ),
       assert(
         config.searchSourceTimeout > Duration.zero,
         'searchSourceTimeout 必须大于 0',
       );

  final AppServices services;
  final DebugWsConfig config;

  late final LocalAccessPolicy _policy = LocalAccessPolicy(
    bindHost: config.host,
    extraAllowedHosts: config.extraAllowedHosts,
  );

  HttpServer? _server;
  final Set<WebSocket> _sockets = <WebSocket>{};

  /// 正在升级中的连接数（已占位、尚未登记为活动连接）。
  int _pendingUpgrades = 0;

  /// 是否正在停止：停止期间拒绝新连接，已完成的升级立即以 1001 关闭。
  bool _stopping = false;

  /// 是否已启动监听。
  bool get isRunning => _server != null;

  /// 实际监听端口（[DebugWsConfig.port] 为 0 时为系统分配的临时端口）；未启动为 null。
  int? get port => _server?.port;

  /// 实际监听地址；未启动为 null。
  String? get host => _server?.address.address;

  int get _connectionCount => _sockets.length + _pendingUpgrades;

  /// 进行中的启动 Future，用于并发启动保护。
  Future<void>? _starting;

  /// 启动监听；重复或并发启动抛出 [StateError]。
  Future<void> start() {
    if (_server != null || _starting != null) {
      return Future<void>.error(StateError('DebugWsServer 已启动'));
    }
    final future = _start();
    _starting = future;
    return future.whenComplete(() {
      if (identical(_starting, future)) _starting = null;
    });
  }

  Future<void> _start() async {
    _stopping = false;
    final server = await HttpServer.bind(config.host, config.port);
    _server = server;
    server.listen(_handleRequest, onError: (Object _) {});
  }

  /// 停止监听并关闭全部活动连接（正在进行的调试会话随之中断并释放通道）。
  Future<void> stop() async {
    final server = _server;
    _server = null;
    _stopping = true;
    // 并行以 1001 优雅关闭活动连接（含调试会话），每个连接带短超时。
    final sockets = _sockets.toList(growable: false);
    _sockets.clear();
    await Future.wait<void>(
      sockets.map((socket) async {
        try {
          await socket
              .close(WebSocketStatus.goingAway, wsCloseReasonServerStopped)
              .timeout(const Duration(seconds: 2), onTimeout: () {});
        } catch (_) {
          // 忽略已关闭连接。
        }
      }),
    );
    if (server != null) {
      await server.close(force: true);
    }
    _stopping = false;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (!WsRoutes.all.contains(path)) {
        await _respondText(
          request,
          HttpStatus.notFound,
          wsRouteNotFoundBody,
          extraHeaders: const <String, String>{
            'x-content-type-options': 'nosniff',
          },
        );
        return;
      }
      if (!_policy.allowsHost(request.headers.host) ||
          !_policy.allowsOriginValues(request.headers['origin'])) {
        await _respondText(
          request,
          HttpStatus.forbidden,
          wsAccessForbiddenBody,
          extraHeaders: const <String, String>{
            'cache-control': 'no-store',
            'x-content-type-options': 'nosniff',
          },
        );
        return;
      }
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        await _respondText(
          request,
          HttpStatus.badRequest,
          'WebSocket upgrade required',
          extraHeaders: const <String, String>{
            'x-content-type-options': 'nosniff',
          },
        );
        return;
      }
      final protocolHeader = request.headers['sec-websocket-protocol']?.join(
        ',',
      );
      if (!hasValidWsProtocol(
        protocolHeader,
        accessToken: config.accessToken,
        tokenRequired: config.tokenRequired,
      )) {
        await _respondText(
          request,
          HttpStatus.forbidden,
          wsTokenInvalidBody,
          extraHeaders: const <String, String>{
            'cache-control': 'no-store',
            'x-content-type-options': 'nosniff',
          },
        );
        return;
      }
      if (_stopping || _connectionCount >= config.maxConnections) {
        await _respondText(
          request,
          HttpStatus.serviceUnavailable,
          wsTooManyConnectionsBody,
          extraHeaders: const <String, String>{
            'cache-control': 'no-store',
            'x-content-type-options': 'nosniff',
          },
        );
        return;
      }
      // 在升级的 await 前同步占位，避免并发升级突破连接上限。
      _pendingUpgrades++;
      WebSocket? socket;
      try {
        socket = await WebSocketTransformer.upgrade(
          request,
          protocolSelector: (List<String> protocols) => wsLegadoProtocol,
        );
      } catch (_) {
        // 升级失败（如客户端中途断开）；请求由 dart:io 收尾。
        return;
      } finally {
        _pendingUpgrades--;
      }
      if (_stopping) {
        // 停机期间完成升级：立即以 1001 关闭。
        try {
          await socket.close(
            WebSocketStatus.goingAway,
            wsCloseReasonServerStopped,
          );
        } catch (_) {
          // 忽略已关闭连接。
        }
        return;
      }
      _track(socket);
      if (path == WsRoutes.bookSourceDebug) {
        BookSourceDebugSession(
          socket: socket,
          config: config,
          services: services,
        );
      } else if (path == WsRoutes.rssSourceDebug) {
        RssSourceDebugSession(socket: socket, config: config);
      } else if (path == WsRoutes.searchBook) {
        BookSearchSession(
          socket: socket,
          config: config,
          services: services,
        );
      }
    } catch (_) {
      // 握手阶段异常：确保响应关闭，避免悬挂连接。
      try {
        await request.response.close();
      } catch (_) {
        // 响应可能已关闭。
      }
    }
  }

  void _track(WebSocket socket) {
    _sockets.add(socket);
    socket.done.then<void>(
      (_) => _sockets.remove(socket),
      onError: (Object _) => _sockets.remove(socket),
    );
  }

  Future<void> _respondText(
    HttpRequest request,
    int statusCode,
    String body, {
    Map<String, String> extraHeaders = const <String, String>{},
  }) async {
    final response = request.response;
    response.statusCode = statusCode;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/plain; charset=utf-8',
    );
    extraHeaders.forEach((name, value) => response.headers.set(name, value));
    response.write(body);
    try {
      await response.close();
    } catch (_) {
      // 客户端可能已断开。
    }
  }
}
