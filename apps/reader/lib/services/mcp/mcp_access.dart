import 'dart:convert';

import '../shared/local_access_policy.dart';
import 'mcp_config.dart';

/// MCP 请求令牌请求头（兼容规范第 2 节）。
const String mcpTokenHeader = 'X-Legado-Token';

/// 访问令牌校验失败时的提示文本（与上游一致）。
const String mcpTokenErrorMessage = 'Web 书源访问令牌未配置或不正确';

/// MCP 访问控制：校验令牌、Host 与 Origin。
///
/// Host / Origin 判定委托 [LocalAccessPolicy]：仅允许严格回环、绑定地址、
/// 额外白名单与设备局域网 IP；令牌保护开启时所有请求都必须携带正确的
/// `X-Legado-Token`（空白 token 视为未配置）。
class McpAccessPolicy {
  McpAccessPolicy({
    required String host,
    this.token,
    Iterable<String> extraAllowedHosts = const <String>[],
  }) : _policy = LocalAccessPolicy(
         bindHost: host,
         extraAllowedHosts: extraAllowedHosts.toList(growable: false),
       );

  factory McpAccessPolicy.fromConfig(McpServerConfig config) => McpAccessPolicy(
    host: config.host,
    token: config.token,
    extraAllowedHosts: config.extraAllowedHosts,
  );

  final LocalAccessPolicy _policy;
  final String? token;

  /// 是否开启令牌保护；空白 token 视为未配置。
  bool get tokenRequired => token?.trim().isNotEmpty ?? false;

  /// 校验请求头 `X-Legado-Token`；未开启令牌保护时始终通过。
  ///
  /// 使用常量时间逐字节比较（长度不同也扫完），避免通过响应时间推测令牌。
  bool allowsToken(String? provided) {
    if (!tokenRequired) return true;
    if (provided == null) return false;
    return _constantTimeEquals(provided.trim(), token!.trim());
  }

  /// 校验 HTTP `Host` 请求头（可带端口）。
  bool allowsHost(String? hostHeader) => _policy.allowsHost(hostHeader);

  /// 校验 `Origin` 请求头；缺省时通过。
  bool allowsOrigin(String? originHeader) => _policy.allowsOrigin(originHeader);

  /// 校验原始 `Origin` 头值列表；缺省放行，多值视为非法。
  bool allowsOriginValues(List<String>? originValues) =>
      _policy.allowsOriginValues(originValues);

  /// 主机名是否允许（回环、绑定地址、额外白名单、设备局域网 IPv4）。
  bool allowsHostname(String hostname) => _policy.allowsHostname(hostname);

  /// 从 `Host` 请求头提取主机名（去掉端口与 IPv6 方括号）。
  static String? hostnameOf(String hostHeader) =>
      LocalAccessPolicy.hostnameOf(hostHeader);

  static bool _constantTimeEquals(String a, String b) {
    final left = utf8.encode(a);
    final right = utf8.encode(b);
    var diff = left.length ^ right.length;
    final maxLen = left.length > right.length ? left.length : right.length;
    for (var i = 0; i < maxLen; i++) {
      final x = i < left.length ? left[i] : 0;
      final y = i < right.length ? right[i] : 0;
      diff |= x ^ y;
    }
    return diff == 0;
  }
}
