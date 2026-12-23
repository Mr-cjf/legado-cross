/// MCP Server 配置（对应兼容规范第 2 节：默认 127.0.0.1:1236，路径 `/mcp`）。
class McpServerConfig {
  const McpServerConfig({
    this.host = '127.0.0.1',
    this.port = 1236,
    this.path = '/mcp',
    this.token,
    this.extraAllowedHosts = const <String>[],
    this.maxBodyBytes = 4 * 1024 * 1024,
  }) : assert(port >= 0 && port <= 65535, 'port 必须在 0..65535'),
       assert(maxBodyBytes > 0, 'maxBodyBytes 必须大于 0');

  /// 监听地址；默认仅绑定回环地址。
  final String host;

  /// 监听端口；`0` 表示由系统分配临时端口（测试用）。
  final int port;

  /// MCP 端点路径；默认 `/mcp`，必须以 `/` 开头。
  final String path;

  /// 访问令牌；非空即开启令牌保护（请求头 `X-Legado-Token` 必须一致）。
  final String? token;

  /// 额外允许的 Host / Origin 主机名（默认只允许回环与设备局域网 IP）。
  final List<String> extraAllowedHosts;

  /// 请求体大小上限（字节）。
  final int maxBodyBytes;

  /// 是否开启令牌保护；空白 token 视为未配置。
  bool get tokenRequired => token?.trim().isNotEmpty ?? false;
}
