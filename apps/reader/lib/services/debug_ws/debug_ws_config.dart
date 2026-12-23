/// 调试 WebSocket 服务配置（对应兼容规范第 3 节）。
class DebugWsConfig {
  const DebugWsConfig({
    this.host = '127.0.0.1',
    this.port = 1235,
    this.accessToken,
    this.tokenRequired = true,
    this.authTimeout = const Duration(seconds: 10),
    this.heartbeatInterval = const Duration(seconds: 30),
    this.extraAllowedHosts = const <String>[],
    this.maxMessageBytes = 65536,
    this.maxConnections = 16,
    this.searchConcurrency = 4,
    this.searchSourceTimeout = const Duration(seconds: 20),
  }) : assert(port >= 0 && port <= 65535, 'port 必须在 0..65535 之间'),
       assert(maxMessageBytes > 0, 'maxMessageBytes 必须大于 0'),
       assert(maxConnections > 0, 'maxConnections 必须大于 0'),
       assert(searchConcurrency > 0, 'searchConcurrency 必须大于 0');

  /// 监听地址；默认仅回环地址。
  final String host;

  /// 监听端口；`0` 表示由系统分配临时端口。
  final int port;

  /// 访问令牌（与 Web 服务 / MCP 共用）；空白视为未配置。
  final String? accessToken;

  /// 是否要求访问令牌保护；默认开启。
  final bool tokenRequired;

  /// 首条消息认证超时；超时后以 1008 `认证超时` 关闭。
  final Duration authTimeout;

  /// 认证成功后的心跳间隔；通过 WebSocket ping 帧保活。
  final Duration heartbeatInterval;

  /// 除回环 / 绑定地址 / 局域网地址外，额外允许的 Host / Origin 主机名。
  final List<String> extraAllowedHosts;

  /// 单条消息（首消息与后续帧）的 UTF-8 字节上限；超限以 1009 关闭。
  final int maxMessageBytes;

  /// 同时活动的 WebSocket 连接数上限（含握手中连接）；超限返回 503。
  final int maxConnections;

  /// `/searchBook` 多书源搜索的并发上限。
  final int searchConcurrency;

  /// `/searchBook` 单书源搜索超时；超时只跳过该源，不中断整体。
  final Duration searchSourceTimeout;
}
