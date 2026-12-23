/// 本地服务共享访问策略：严格校验 Host / Origin 是否指向本机或显式放行的主机。
///
/// 严格回环判定只接受：
/// - 精确 `localhost`；
/// - IPv6 回环 `::1` 与完整写法 `0:0:0:0:0:0:0:1`；
/// - 严格四段 0–255 且首段为 127 的 IPv4（如 `127.0.0.1`）。
///
/// 形如 `127.0.0.1.evil.com`、`localhost.evil.com` 的主机名一律拒绝。
class LocalAccessPolicy {
  LocalAccessPolicy({
    String bindHost = '127.0.0.1',
    List<String> extraAllowedHosts = const <String>[],
  }) : _bindHost = bindHost.trim().toLowerCase(),
       _extraAllowedHosts = <String>{
         for (final item in extraAllowedHosts) item.trim().toLowerCase(),
       };

  final String _bindHost;
  final Set<String> _extraAllowedHosts;

  /// 校验 HTTP `Host` 请求头（可带端口，如 `127.0.0.1:1236`、`[::1]:1236`）。
  bool allowsHost(String? hostHeader) {
    if (hostHeader == null) return false;
    final hostname = hostnameOf(hostHeader);
    if (hostname == null) return false;
    return allowsHostname(hostname);
  }

  /// 校验 `Origin` 请求头；缺省（null/空白）时放行。
  ///
  /// 仅允许 `http`/`https` 且主机名通过校验的 Origin：
  /// - 回环主机与 [extraAllowedHosts] 始终允许；
  /// - 绑定地址为回环地址时，不再在 Origin 中放行局域网 IPv4；
  /// - 仅当绑定地址非回环（如 `0.0.0.0` 或局域网地址）时放行局域网 IPv4。
  bool allowsOrigin(String? originHeader) {
    if (originHeader == null || originHeader.trim().isEmpty) return true;
    final uri = Uri.tryParse(originHeader.trim());
    if (uri == null || uri.host.isEmpty) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    final host = uri.host.trim().toLowerCase();
    if (_isLoopback(host)) return true;
    if (_extraAllowedHosts.contains(host)) return true;
    if (_bindHost.isNotEmpty &&
        _bindHost != '0.0.0.0' &&
        _bindHost != '::' &&
        host == _bindHost) {
      return true;
    }
    if (_isLoopback(_bindHost)) return false;
    return _isLanIpv4(host);
  }

  /// 校验原始 `Origin` 头值列表。
  ///
  /// 缺省（0 值）按放行处理；多个 `Origin` 头视为非法（避免多值头绕过校验）；
  /// 恰好一个值时按 [allowsOrigin] 校验。
  bool allowsOriginValues(List<String>? originValues) {
    if (originValues == null || originValues.isEmpty) return true;
    if (originValues.length != 1) return false;
    return allowsOrigin(originValues.single);
  }

  /// 主机名是否允许（严格回环、绑定地址、额外白名单、设备局域网 IPv4）。
  bool allowsHostname(String hostname) {
    final host = hostname.trim().toLowerCase();
    if (host.isEmpty) return false;
    if (_isLoopback(host)) return true;
    if (_bindHost.isNotEmpty &&
        _bindHost != '0.0.0.0' &&
        _bindHost != '::' &&
        host == _bindHost) {
      return true;
    }
    if (_extraAllowedHosts.contains(host)) return true;
    return _isLanIpv4(host);
  }

  /// 从 `Host` 请求头提取主机名（去掉端口与 IPv6 方括号）。
  static String? hostnameOf(String hostHeader) {
    final value = hostHeader.trim().toLowerCase();
    if (value.isEmpty) return null;
    if (value.startsWith('[')) {
      final end = value.indexOf(']');
      if (end <= 1) return null;
      final rest = value.substring(end + 1);
      if (rest.isNotEmpty && !_isPortSuffix(rest)) return null;
      final inner = value.substring(1, end);
      return inner.isEmpty ? null : inner;
    }
    final firstColon = value.indexOf(':');
    if (firstColon >= 0) {
      if (firstColon != value.lastIndexOf(':')) {
        // 多个冒号且未加方括号：按 IPv6 字面量处理（仅严格回环会被接受）。
        return value;
      }
      final port = value.substring(firstColon + 1);
      if (port.isNotEmpty && !_isDigits(port)) return null;
      final host = value.substring(0, firstColon);
      return host.isEmpty ? null : host;
    }
    return value;
  }

  static bool _isPortSuffix(String rest) {
    if (!rest.startsWith(':')) return false;
    final port = rest.substring(1);
    return port.isEmpty || _isDigits(port);
  }

  static bool _isDigits(String value) {
    if (value.isEmpty) return false;
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code < 0x30 || code > 0x39) return false;
    }
    return true;
  }

  static bool _isLoopback(String host) {
    if (host == 'localhost' || host == '::1' || host == '0:0:0:0:0:0:0:1') {
      return true;
    }
    final octets = _parseIpv4(host);
    return octets != null && octets[0] == 127;
  }

  static List<int>? _parseIpv4(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return null;
    final octets = <int>[];
    for (final part in parts) {
      if (part.isEmpty || part.length > 3 || !_isDigits(part)) return null;
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return null;
      octets.add(value);
    }
    return octets;
  }

  static bool _isLanIpv4(String host) {
    final octets = _parseIpv4(host);
    if (octets == null) return false;
    final a = octets[0];
    final b = octets[1];
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    if (a == 169 && b == 254) return true;
    return false;
  }
}
