import 'dart:io';

import 'package:flutter/services.dart';

/// Android 系统代理通道名（与原生 SystemProxyChannel 约定）。
const String kSystemProxyChannelName = 'legado/system_proxy';

/// 读取系统代理的方法名。
const String kSystemProxyGetProxyMethod = 'getProxy';

/// 系统网络代理配置（Android Wi-Fi 手动代理）。
///
/// [pacUrl] 非空表示系统配置了 PAC 自动代理；当前客户端不支持 PAC，
/// 由调用方降级直连并记录。
class SystemProxyInfo {
  const SystemProxyInfo({
    required this.host,
    required this.port,
    this.exclusionList = const <String>[],
    this.pacUrl,
  });

  /// 代理主机（PAC-only 配置时可能为空）。
  final String host;

  /// 代理端口（PAC-only 配置时可能为 0）。
  final int port;

  /// 不经过代理的目标主机/域名模式列表。
  final List<String> exclusionList;

  /// PAC 文件地址；null 表示未配置 PAC。
  final String? pacUrl;

  /// 是否配置了 PAC（不支持，调用方应降级直连）。
  bool get hasPac {
    final value = pacUrl?.trim();
    return value != null && value.isNotEmpty;
  }

  /// 是否具备可用的手动 HTTP 代理主机与端口。
  bool get hasHostProxy {
    final value = host.trim();
    return value.isNotEmpty && port > 0 && port <= 65535;
  }

  /// 目标主机是否命中排除列表。
  ///
  /// 支持精确匹配、域名后缀匹配（`example.com` 同时匹配其子域）以及
  /// `*.example.com` / `.example.com` 通配写法；大小写不敏感，忽略首尾空白、
  /// 方括号与末尾点。IP 字面量只做精确匹配。
  bool isExcludedForHost(String targetHost) {
    final target = normalizeHost(targetHost);
    if (target.isEmpty) return false;
    for (final raw in exclusionList) {
      if (matchesExclusion(raw, target)) return true;
    }
    return false;
  }

  /// 按目标主机返回 `HttpClient.findProxy` 指令。
  ///
  /// PAC 配置、无效代理或排除列表命中时返回 `DIRECT`。
  String directiveForHost(String targetHost) {
    if (hasPac || !hasHostProxy) return 'DIRECT';
    if (isExcludedForHost(targetHost)) return 'DIRECT';
    var value = host.trim();
    if (value.startsWith('[') && value.endsWith(']')) {
      value = value.substring(1, value.length - 1);
    }
    if (value.contains(':')) value = '[$value]';
    return 'PROXY $value:$port';
  }

  /// 规范化主机（小写、去空白/方括号/末尾点）。
  static String normalizeHost(String value) {
    var text = value.trim().toLowerCase();
    if (text.startsWith('[') && text.endsWith(']')) {
      text = text.substring(1, text.length - 1);
    }
    while (text.endsWith('.')) {
      text = text.substring(0, text.length - 1);
    }
    return text;
  }

  /// 判断单个排除模式是否命中规范化目标主机。
  static bool matchesExclusion(String rawPattern, String targetHost) {
    final target = normalizeHost(targetHost);
    if (target.isEmpty) return false;
    var pattern = rawPattern.trim().toLowerCase();
    if (pattern.isEmpty) return false;
    if (pattern == '*') return true;
    if (pattern.startsWith('*.')) pattern = pattern.substring(2);
    if (pattern.startsWith('.')) pattern = pattern.substring(1);
    pattern = normalizeHost(pattern);
    if (pattern.isEmpty) return false;
    if (target == pattern) return true;
    // 域名模式同时匹配子域；IP 字面量只做精确匹配。
    if (InternetAddress.tryParse(pattern) != null) return false;
    return target.endsWith('.$pattern');
  }
}

/// 系统代理读取器：封装 `MethodChannel('legado/system_proxy')`。
///
/// 仅 Android 调用原生通道；非 Android、通道缺失、平台异常或返回值不合法
/// 时一律返回 null（直连）。结果缓存 [cacheTtl]（默认 30 秒），避免每个
/// 请求都跨平台调用。
class SystemProxyProvider {
  SystemProxyProvider({
    MethodChannel? channel,
    bool Function()? isAndroid,
    DateTime Function()? now,
    this.cacheTtl = const Duration(seconds: 30),
  }) : _channel = channel ?? const MethodChannel(kSystemProxyChannelName),
       _isAndroid = isAndroid ?? (() => Platform.isAndroid),
       _now = now ?? DateTime.now;

  final MethodChannel _channel;
  final bool Function() _isAndroid;
  final DateTime Function() _now;

  /// 结果缓存有效期；不大于零表示不缓存。
  final Duration cacheTtl;

  SystemProxyInfo? _cached;
  DateTime? _cachedAt;

  /// 获取当前系统代理配置；无代理/不支持/失败返回 null。
  Future<SystemProxyInfo?> getProxy() async {
    if (!_isAndroid()) return null;
    final cachedAt = _cachedAt;
    if (cachedAt != null && cacheTtl > Duration.zero) {
      final elapsed = _now().difference(cachedAt);
      if (!elapsed.isNegative && elapsed < cacheTtl) return _cached;
    }
    SystemProxyInfo? info;
    try {
      final raw = await _channel
          .invokeMethod<Object?>(kSystemProxyGetProxyMethod)
          .timeout(const Duration(seconds: 2));
      info = parseProxyInfo(raw);
    } on MissingPluginException {
      info = null;
    } catch (_) {
      // PlatformException、通道超时或返回值异常：按无代理直连处理。
      info = null;
    }
    if (cacheTtl > Duration.zero) {
      _cached = info;
      _cachedAt = _now();
    } else {
      _cached = null;
      _cachedAt = null;
    }
    return info;
  }

  /// 清除缓存（测试或主动刷新时用）。
  void invalidateCache() {
    _cached = null;
    _cachedAt = null;
  }

  /// 解析原生返回的 `{host, port, exclusionList, pacUrl}`；非法返回 null。
  static SystemProxyInfo? parseProxyInfo(Object? raw) {
    if (raw is! Map) return null;
    final rawHost = raw['host'];
    final host = rawHost is String ? rawHost.trim() : '';
    final rawPort = raw['port'];
    final port = rawPort is int
        ? rawPort
        : (rawPort is num ? rawPort.toInt() : 0);
    final rawPac = raw['pacUrl'];
    final pacUrl = rawPac is String && rawPac.trim().isNotEmpty
        ? rawPac.trim()
        : null;
    final exclusions = <String>[];
    final rawExclusions = raw['exclusionList'];
    if (rawExclusions is List) {
      for (final item in rawExclusions) {
        if (item is String && item.trim().isNotEmpty) {
          exclusions.add(item.trim());
        }
      }
    }
    if (pacUrl == null && (host.isEmpty || port <= 0 || port > 65535)) {
      return null;
    }
    return SystemProxyInfo(
      host: host,
      port: port,
      exclusionList: List<String>.unmodifiable(exclusions),
      pacUrl: pacUrl,
    );
  }
}
