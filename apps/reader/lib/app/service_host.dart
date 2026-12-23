import 'dart:async';

import '../core/services/app_services.dart';
import '../services/debug_ws/debug_ws.dart';
import '../services/mcp/mcp.dart';

/// 本地服务宿主（Wave 4 集成）：统一装配并管理 MCP Server 与调试 WebSocket。
///
/// - 默认监听 `127.0.0.1:1236/mcp`（无令牌，回环匿名可访问）与 `127.0.0.1:1235`
///   （`tokenRequired: false`，握手仍要求 `Sec-WebSocket-Protocol` 首项 `legado`）；
/// - 启动失败（如端口被占用）只记录到 [mcpError] / [debugWsError]，不抛出，
///   另一个服务仍会启动；
/// - [start] / [stop] 通过同一串行队列执行：并发调用按调用顺序排队，
///   stop 执行期间不会产生新的监听；
/// - 持有 [services]，[close] 时停止服务并释放底层 HTTP 资源。
class ServiceHost {
  ServiceHost({
    required this.services,
    McpServerConfig mcpConfig = const McpServerConfig(),
    DebugWsConfig debugWsConfig = const DebugWsConfig(tokenRequired: false),
    McpActivityTracker? activity,
  }) : _mcpConfig = mcpConfig,
       _debugWsConfig = debugWsConfig,
       _activity = activity,
       _mcpServer = McpServer(
         services: services,
         config: mcpConfig,
         activity: activity,
       ),
       _debugWsServer = DebugWsServer(services: services, config: debugWsConfig);

  final AppServices services;
  McpServerConfig _mcpConfig;
  DebugWsConfig _debugWsConfig;
  final McpActivityTracker? _activity;
  McpServer _mcpServer;
  DebugWsServer _debugWsServer;

  Future<void> _tail = Future<void>.value();
  Object? _mcpError;
  Object? _debugWsError;
  bool _closed = false;

  /// MCP Server 实例（配置更新后由 [updateConfigs] 重建）。
  McpServer get mcpServer => _mcpServer;

  /// 调试 WebSocket 实例（配置更新后由 [updateConfigs] 重建）。
  DebugWsServer get debugWsServer => _debugWsServer;

  /// 当前 MCP 配置。
  McpServerConfig get mcpConfig => _mcpConfig;

  /// 当前调试 WebSocket 配置。
  DebugWsConfig get debugWsConfig => _debugWsConfig;

  /// MCP 活动跟踪器（未注入时为 null）。
  McpActivityTracker? get activity => _activity ?? _mcpServer.activity;

  /// 更新服务配置（仅替换配置字段并重建对应实例，不自动启停）。
  ///
  /// 运行中或宿主已关闭时抛 [StateError]；运行中需先 [stop] 再更新，随后按需 [start]。
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  }) {
    if (_closed) {
      throw StateError('本地服务宿主已关闭，不能更新配置');
    }
    if (mcpRunning || debugWsRunning) {
      throw StateError('本地服务运行中，不能更新配置');
    }
    if (mcpConfig != null) {
      _mcpConfig = mcpConfig;
      _mcpServer = McpServer(
        services: services,
        config: mcpConfig,
        activity: _activity,
      );
    }
    if (debugWsConfig != null) {
      _debugWsConfig = debugWsConfig;
      _debugWsServer = DebugWsServer(services: services, config: debugWsConfig);
    }
  }

  /// 任一本地服务是否正在监听。
  bool get isRunning => mcpRunning || debugWsRunning;

  /// MCP Server 是否正在监听。
  bool get mcpRunning => mcpServer.isRunning;

  /// 调试 WebSocket 是否正在监听。
  bool get debugWsRunning => debugWsServer.isRunning;

  /// 最近一次启动 MCP 失败的异常；成功启动后清空。
  Object? get mcpError => _mcpError;

  /// 最近一次启动调试 WebSocket 失败的异常；成功启动后清空。
  Object? get debugWsError => _debugWsError;

  /// MCP 端点地址（已启动时含系统分配的实际端口）。
  String get mcpEndpoint => mcpServer.endpoint;

  /// MCP 实际监听端口（未启动时为配置端口）。
  int get mcpPort => mcpServer.port;

  /// 调试 WebSocket 实际监听端口；未启动为 null。
  int? get debugWsPort => debugWsServer.port;

  /// 串行执行 [action]：并发调用按调用顺序排队，任一调用失败不阻断后续。
  Future<void> _enqueue(Future<void> Function() action) {
    final completer = Completer<void>();
    _tail = _tail.then((_) async {
      try {
        await action();
        completer.complete();
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  /// 启动两个本地服务；各自捕获异常并记录，重复调用幂等。
  Future<void> start() => _enqueue(_startAll);

  Future<void> _startAll() async {
    if (_closed) return;
    await _startMcp();
    await _startDebugWs();
  }

  Future<void> _startMcp() async {
    if (mcpServer.isRunning) return;
    try {
      await mcpServer.start();
      _mcpError = null;
    } catch (error) {
      _mcpError = error;
    }
  }

  Future<void> _startDebugWs() async {
    if (debugWsServer.isRunning) return;
    try {
      await debugWsServer.start();
      _debugWsError = null;
    } catch (error) {
      _debugWsError = error;
    }
  }

  /// 停止两个本地服务；未启动或已停止时忽略。与 [start] 共用串行队列。
  Future<void> stop() => _enqueue(_stopAll);

  Future<void> _stopAll() async {
    try {
      await mcpServer.stop();
    } catch (_) {
      // 忽略停止失败。
    }
    try {
      await debugWsServer.stop();
    } catch (_) {
      // 忽略停止失败。
    }
  }

  /// 停止本地服务并释放 [services]；重复调用安全。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await stop();
    services.close();
  }
}
