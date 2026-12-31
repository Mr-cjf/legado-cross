import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// DoH（DNS over HTTPS）端点定义。
///
/// [url] 为 DoH 查询地址（如 `https://dns.google/resolve`）；
/// [bootstrapIp] 为建立连接时直连的固定 IP，TLS 的 SNI 与证书校验仍使用
/// [url] 的主机名，不关闭主机名/证书校验。
class DohEndpoint {
  const DohEndpoint(this.url, {this.bootstrapIp});

  /// 完整 DoH 查询地址。
  final String url;

  /// 固定连接 IP（可空；为空时按 [url] 的主机名解析）。
  final String? bootstrapIp;

  /// 解析后的 [url]。
  Uri get uri => Uri.parse(url);

  /// [url] 的主机名（TLS SNI 与证书校验使用）。
  String get host => uri.host;
}

/// DoH 原始请求发送函数：返回响应体文本（JSON）。
///
/// [uri] 已附带 `name`/`type` 查询参数；[headers] 至少包含
/// `Accept: application/json`；[endpoint] 为当前端点。
typedef DohRequestSender = Future<String> Function(
  Uri uri,
  Map<String, String> headers,
  DohEndpoint endpoint,
);

/// DoH 兜底解析器：当系统 DNS 不可信（被污染/被劫持）时，通过 DoH 查询
/// 域名的公网 IP，供上层按 IP 直连。
///
/// 行为约定：
/// - [resolve] 依次尝试 [endpoints]，第一个返回非空公网结果即返回；
/// - 所有端点失败、超时、响应非法或结果全部被拒绝时返回**空列表**，
///   不抛出异常，调用方以 `isEmpty` 判断失败；
/// - 结果按 host 缓存 [cacheTtl]（默认 60 秒），TTL 内不重复请求；
///   空结果不缓存，便于下次重试；
/// - 当前只查询 `type=A`，只接受公网 IPv4 记录（拒绝私网、回环、链路本地、
///   CGNAT、文档、组播等非公网地址）；仅配置 AAAA 记录的 IPv6-only 域名不在
///   本兜底范围（IPv6 字面量仍直接校验并返回）。
class DohResolver {
  DohResolver({
    List<DohEndpoint>? endpoints,
    this.timeout = const Duration(seconds: 4),
    this.cacheTtl = const Duration(seconds: 60),
    this.sender,
    DateTime Function()? now,
    HttpClient Function()? clientFactory,
  }) : endpoints = List<DohEndpoint>.unmodifiable(
         endpoints ?? defaultEndpoints,
       ),
       _now = now ?? DateTime.now,
       _clientFactory = clientFactory ?? HttpClient.new;

  /// 默认 DoH 端点：Google DoH（固定 IP 8.8.8.8）与阿里 DoH（固定 IP 223.5.5.5）。
  static const List<DohEndpoint> defaultEndpoints = <DohEndpoint>[
    DohEndpoint('https://dns.google/resolve', bootstrapIp: '8.8.8.8'),
    DohEndpoint('https://dns.alidns.com/resolve', bootstrapIp: '223.5.5.5'),
  ];

  static const Map<String, String> _defaultHeaders = <String, String>{
    'Accept': 'application/json',
  };

  /// DoH 端点列表（按顺序尝试）。
  final List<DohEndpoint> endpoints;

  /// 单个端点的请求超时。
  final Duration timeout;

  /// 解析结果缓存 TTL。
  final Duration cacheTtl;

  /// 可注入的原始请求发送函数（默认使用 dart:io HttpClient 直连固定 IP）。
  final DohRequestSender? sender;

  final DateTime Function() _now;

  /// 创建临时 [HttpClient] 的工厂（默认 [HttpClient.new]，仅用于测试注入）。
  final HttpClient Function() _clientFactory;

  final Map<String, _CachedAddresses> _cache = <String, _CachedAddresses>{};

  /// 解析 [host] 的公网 IP 列表。
  ///
  /// 当前只查询 `type=A`，返回的只是公网 IPv4；仅提供 AAAA 记录的 IPv6-only
  /// 域名不在本兜底范围。IPv6 字面量会经公网校验后直接返回。
  ///
  /// [timeout] 为本次解析的整体预算（含所有端点的尝试）。到期时立即停止
  /// 后续端点、强制关闭当前临时 [HttpClient] 并返回空列表；不传时行为与
  /// 原来一致，仅受单端点 [DohResolver.timeout] 约束。
  ///
  /// 返回空列表表示所有端点均失败、超时或没有可用的公网结果。
  Future<List<String>> resolve(String host, {Duration? timeout}) async {
    final normalized = host.trim().toLowerCase();
    if (normalized.isEmpty) return const <String>[];

    final literal = InternetAddress.tryParse(normalized);
    if (literal != null) {
      return _isPublicAddress(literal)
          ? <String>[literal.address]
          : const <String>[];
    }

    final cached = _cache[normalized];
    if (cached != null) {
      if (_now().isBefore(cached.expiresAt)) {
        return List<String>.unmodifiable(cached.addresses);
      }
      _cache.remove(normalized);
    }

    if (timeout != null && timeout <= Duration.zero) {
      return const <String>[];
    }

    if (timeout == null) {
      return _resolveViaEndpoints(normalized, null);
    }

    final state = _AttemptState();
    final completer = Completer<List<String>>();
    final timer = Timer(timeout, () {
      state.expired = true;
      state.closeActiveClient();
      if (!completer.isCompleted) {
        completer.complete(const <String>[]);
      }
    });

    _resolveViaEndpoints(normalized, state).then(
      (addresses) {
        timer.cancel();
        if (!completer.isCompleted) {
          completer.complete(addresses);
        }
      },
      onError: (Object _, StackTrace _) {
        timer.cancel();
        if (!completer.isCompleted) {
          completer.complete(const <String>[]);
        }
      },
    );

    return completer.future;
  }

  Future<List<String>> _resolveViaEndpoints(
    String normalized,
    _AttemptState? state,
  ) async {
    for (final endpoint in endpoints) {
      if (state?.expired ?? false) return const <String>[];
      try {
        final uri = _buildQueryUri(endpoint, normalized, 'A');
        final body = await _send(
          uri,
          _defaultHeaders,
          endpoint,
          state,
        ).timeout(timeout);
        if (state?.expired ?? false) return const <String>[];
        final addresses = _parseAnswers(body);
        if (addresses.isNotEmpty) {
          _cache[normalized] = _CachedAddresses(
            addresses,
            _now().add(cacheTtl),
          );
          return List<String>.unmodifiable(addresses);
        }
      } catch (_) {
        // 单个端点失败（网络错误、超时、非法响应）时继续尝试下一个端点。
        if (state?.expired ?? false) return const <String>[];
      }
    }
    return const <String>[];
  }

  /// 清空解析缓存。
  void clearCache() {
    _cache.clear();
  }

  Uri _buildQueryUri(DohEndpoint endpoint, String host, String type) {
    final base = endpoint.uri;
    final params = Map<String, String>.from(base.queryParameters);
    params['name'] = host;
    params['type'] = type;
    return base.replace(queryParameters: params);
  }

  Future<String> _send(
    Uri uri,
    Map<String, String> headers,
    DohEndpoint endpoint,
    _AttemptState? state,
  ) {
    final custom = sender;
    if (custom != null) return custom(uri, headers, endpoint);
    return _sendDefault(uri, headers, endpoint, state);
  }

  Future<String> _sendDefault(
    Uri uri,
    Map<String, String> headers,
    DohEndpoint endpoint,
    _AttemptState? state,
  ) async {
    final client = _clientFactory();
    state?.activeClient = client;
    client.findProxy = (Uri requestUri) => 'DIRECT';
    client.connectionTimeout = timeout;
    final bootstrapIp = endpoint.bootstrapIp;
    if (bootstrapIp != null) {
      final address = InternetAddress.tryParse(bootstrapIp);
      if (address != null) {
        client.connectionFactory =
            (Uri requestUri, String? proxyHost, int? proxyPort) {
              return _connectFixedIp(address, requestUri);
            };
      }
    }
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(
        HttpHeaders.acceptHeader,
        headers['Accept'] ?? 'application/json',
      );
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().timeout(timeout);
        throw HttpException(
          'DoH 响应状态码异常: ${response.statusCode}',
          uri: uri,
        );
      }
      return await response.transform(utf8.decoder).join().timeout(timeout);
    } finally {
      if (identical(state?.activeClient, client)) {
        state?.activeClient = null;
      }
      if (!(state?.closedClients.contains(client) ?? false)) {
        client.close(force: true);
        state?.closedClients.add(client);
      }
    }
  }

  /// 直连固定 IP，HTTPS 时按 [uri] 的原域名完成 TLS 握手与证书校验。
  static Future<ConnectionTask<Socket>> _connectFixedIp(
    InternetAddress address,
    Uri uri,
  ) async {
    final task = await Socket.startConnect(address, uri.port);
    if (!uri.isScheme('https')) return task;
    final secure = task.socket.then<Socket>((socket) async {
      try {
        // 使用原域名做 SNI 与证书/主机名校验，绝不放宽。
        return await SecureSocket.secure(socket, host: uri.host);
      } catch (_) {
        try {
          socket.destroy();
        } catch (_) {
          // 已销毁时忽略。
        }
        rethrow;
      }
    });
    return ConnectionTask.fromSocket<Socket>(secure, task.cancel);
  }

  /// 解析 DoH 响应中的 `Answer`。
  ///
  /// 当前只查询 `type=A`，因此只接受 `type=1` 的 IPv4 记录；`type=28`（AAAA）
  /// 等其他记录类型一律忽略，IPv6-only 域名不在兜底范围。
  static List<String> _parseAnswers(String body) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return const <String>[];
    }
    if (decoded is! Map) return const <String>[];
    final answers = decoded['Answer'];
    if (answers is! List) return const <String>[];

    final ipv4 = <String>[];
    final seen = <String>{};
    for (final item in answers) {
      if (item is! Map) continue;
      final type = item['type'];
      if (type is! num || type != 1) continue;
      final data = item['data'];
      if (data is! String) continue;
      final address = InternetAddress.tryParse(data.trim());
      if (address == null) continue;
      if (address.type != InternetAddressType.IPv4) continue;
      if (!_isPublicAddress(address)) continue;
      final canonical = address.address;
      if (!seen.add(canonical)) continue;
      ipv4.add(canonical);
    }
    return ipv4;
  }

  static bool _isPublicAddress(InternetAddress address) {
    final raw = address.rawAddress;
    if (raw.length == 4) return _isPublicIpv4(raw);
    if (raw.length == 16) return _isPublicIpv6(raw);
    return false;
  }

  static bool _isPublicIpv4(List<int> bytes) {
    final a = bytes[0];
    final b = bytes[1];
    final c = bytes[2];
    if (a == 0) return false;
    if (a == 10) return false;
    if (a == 100 && b >= 64 && b <= 127) return false;
    if (a == 127) return false;
    if (a == 169 && b == 254) return false;
    if (a == 172 && b >= 16 && b <= 31) return false;
    if (a == 192 && b == 0 && (c == 0 || c == 2)) return false;
    if (a == 192 && b == 88 && c == 99) return false;
    if (a == 192 && b == 168) return false;
    if (a == 198 && (b == 18 || b == 19)) return false;
    if (a == 198 && b == 51 && c == 100) return false;
    if (a == 203 && b == 0 && c == 113) return false;
    if (a >= 224) return false;
    return true;
  }

  static bool _isPublicIpv6(List<int> bytes) {
    bool allZero(int start, int end) {
      for (var i = start; i < end; i++) {
        if (bytes[i] != 0) return false;
      }
      return true;
    }

    // IPv4-mapped ::ffff:0:0/96：按内嵌 IPv4 判断。
    if (allZero(0, 10) && bytes[10] == 0xff && bytes[11] == 0xff) {
      return _isPublicIpv4(bytes.sublist(12));
    }
    // 未指定 ::、回环 ::1 及已废弃的 IPv4-compatible ::/96。
    if (allZero(0, 12)) return false;
    // NAT64 64:ff9b::/96：按内嵌 IPv4 判断。
    if (bytes[0] == 0x00 &&
        bytes[1] == 0x64 &&
        bytes[2] == 0xff &&
        bytes[3] == 0x9b &&
        allZero(4, 12)) {
      return _isPublicIpv4(bytes.sublist(12));
    }
    // 唯一本地地址 fc00::/7。
    if ((bytes[0] & 0xfe) == 0xfc) return false;
    // 链路本地 fe80::/10、站点本地 fec0::/10、组播 ff00::/8。
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) != 0) return false;
    if (bytes[0] == 0xff) return false;
    // IETF 协议分配 2001:0000::/23（含 Teredo、ORCHID、基准测试等）。
    if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] <= 0x01) {
      return false;
    }
    // 文档地址 2001:db8::/32。
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x0d &&
        bytes[3] == 0xb8) {
      return false;
    }
    // 6to4 2002::/16。
    if (bytes[0] == 0x20 && bytes[1] == 0x02) return false;
    // 仅接受全球单播 2000::/3。
    return (bytes[0] & 0xe0) == 0x20;
  }
}

class _CachedAddresses {
  const _CachedAddresses(this.addresses, this.expiresAt);

  final List<String> addresses;
  final DateTime expiresAt;
}

/// 单次 [DohResolver.resolve] 调用的尝试状态，用于整体预算到期时中断。
class _AttemptState {
  /// 整体预算是否已到期。
  bool expired = false;

  /// 当前正在使用的临时 [HttpClient]。
  HttpClient? activeClient;

  /// 已被强制关闭的临时 [HttpClient]，避免重复关闭。
  final Set<HttpClient> closedClients = <HttpClient>{};

  /// 强制关闭当前临时 [HttpClient]（如有）。
  void closeActiveClient() {
    final client = activeClient;
    activeClient = null;
    if (client != null) {
      if (closedClients.add(client)) {
        client.close(force: true);
      }
    }
  }
}
