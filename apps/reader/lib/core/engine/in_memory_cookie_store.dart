import 'dart:io';

import '../contracts/source_http_client.dart';

/// 内存 Cookie 存储（对应规范中 `enabledCookieJar` / `cookie.*` 桥接）。
///
/// 支持 Domain / Path / Secure / Expires / Max-Age 基础语义；
/// 会话 Cookie 与持久 Cookie 均保存在内存中，进程退出即失效。
class InMemoryCookieStore implements CookieStore {
  final Map<String, StoredCookie> _cookies = <String, StoredCookie>{};

  @override
  String? getCookieHeader(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final now = DateTime.now();
    _removeExpired(now);
    final isSecure = uri.scheme == 'https';
    final path = uri.path.isEmpty ? '/' : uri.path;

    final matched = _cookies.values.where((c) {
      if (c.isExpired(now)) return false;
      if (c.secure && !isSecure) return false;
      if (!_domainMatches(uri.host, c.domain)) return false;
      if (!_pathMatches(path, c.path)) return false;
      return true;
    }).toList()
      ..sort((a, b) => b.path.length.compareTo(a.path.length));

    if (matched.isEmpty) return null;
    return matched.map((c) => '${c.name}=${c.value}').join('; ');
  }

  @override
  void saveFromResponse(String url, List<String> setCookieHeaders) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return;
    final now = DateTime.now();
    for (final header in setCookieHeaders) {
      final parsed = _parseSetCookie(header, uri, now);
      if (parsed == null) continue;
      final key = storedCookieKey(parsed);
      if (parsed.expired) {
        _cookies.remove(key);
      } else {
        _cookies[key] = parsed;
      }
    }
  }

  @override
  void replaceCookies(String url, List<String> setCookieHeaders) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return;
    final now = DateTime.now();
    for (final header in setCookieHeaders) {
      final parsed = _parseSetCookie(header, uri, now);
      if (parsed == null) continue;
      // 同名覆盖：先删除该 URL 范围内同名同路径的旧记录（含不同 domain 的
      // 匹配项），再写入新值，避免请求头出现同名重复 Cookie。
      _cookies.removeWhere(
        (_, c) =>
            c.name == parsed.name &&
            c.path == parsed.path &&
            _domainMatches(uri.host, c.domain),
      );
      if (!parsed.expired) {
        _cookies[storedCookieKey(parsed)] = parsed;
      }
    }
  }

  @override
  void clear(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return;
    _cookies.removeWhere(
      (_, c) => _domainMatches(uri.host, c.domain),
    );
  }

  /// 当前保存的 Cookie 数量（测试/调试用）。
  int get length => _cookies.length;

  /// 当前全部记录的只读快照（含会话 Cookie；持久化与测试用）。
  List<StoredCookie> snapshot() =>
      List<StoredCookie>.unmodifiable(_cookies.values);

  /// 用给定记录替换全部内部状态（加载持久化数据用）。
  void restoreAll(Iterable<StoredCookie> records) {
    _cookies
      ..clear()
      ..addEntries(records.map((c) => MapEntry(storedCookieKey(c), c)));
  }

  /// 记录的存储键：`domain|path|name`。
  static String storedCookieKey(StoredCookie cookie) =>
      '${cookie.domain}|${cookie.path}|${cookie.name}';

  /// 超过该时长（100 年）的 Max-Age 视为上限，避免 DateTime 越界。
  static const int maxLifetimeSeconds = 100 * 365 * 24 * 3600;

  void _removeExpired(DateTime now) {
    _cookies.removeWhere((_, c) => c.isExpired(now));
  }

  static bool _domainMatches(String host, String domain) {
    final h = host.toLowerCase();
    final d = domain.toLowerCase();
    if (h == d) return true;
    return h.endsWith('.$d');
  }

  static bool _pathMatches(String requestPath, String cookiePath) {
    if (requestPath == cookiePath) return true;
    if (!requestPath.startsWith(cookiePath)) return false;
    if (cookiePath.endsWith('/')) return true;
    return requestPath[cookiePath.length] == '/';
  }

  static StoredCookie? _parseSetCookie(
    String header,
    Uri uri,
    DateTime now,
  ) {
    final parts = header.split(';');
    if (parts.isEmpty) return null;
    final first = parts.first;
    final eq = first.indexOf('=');
    if (eq <= 0) return null;
    final name = first.substring(0, eq).trim();
    final value = first.substring(eq + 1).trim();
    if (name.isEmpty) return null;
    // 控制字符/分隔符会让 Cookie 头不可解析，直接忽略该 Cookie。
    if (StoredCookie.hasUnsafeCharacters(name) ||
        StoredCookie.hasUnsafeCharacters(value)) {
      return null;
    }

    var domain = uri.host.toLowerCase();
    var path = _defaultPath(uri.path);
    var secure = false;
    var hasMaxAge = false;
    int? maxAgeSeconds;
    DateTime? expiresFromHeader;

    for (var i = 1; i < parts.length; i++) {
      final part = parts[i].trim();
      if (part.isEmpty) continue;
      final idx = part.indexOf('=');
      final attrName = (idx < 0 ? part : part.substring(0, idx)).trim().toLowerCase();
      final attrValue = idx < 0 ? '' : part.substring(idx + 1).trim();
      switch (attrName) {
        case 'domain':
          final d = StoredCookie.normalizeDomain(attrValue);
          if (d.isNotEmpty) domain = d;
        case 'path':
          if (attrValue.startsWith('/')) path = attrValue;
        case 'secure':
          secure = true;
        case 'max-age':
          final seconds = int.tryParse(attrValue);
          if (seconds != null) {
            hasMaxAge = true;
            maxAgeSeconds = seconds;
          }
        case 'expires':
          final parsed = _tryParseHttpDate(attrValue);
          if (parsed != null) expiresFromHeader = parsed;
        default:
          break;
      }
    }

    if (domain != uri.host.toLowerCase() &&
        !uri.host.toLowerCase().endsWith('.$domain')) {
      // 非法 Domain：按规范忽略该 Cookie
      return null;
    }

    // 属性解析完毕后再统一决策：存在 Max-Age 时优先于 Expires（RFC 6265 §5.3），
    // 因此属性顺序不影响结果，先出现的过期 Expires 也不会残留 expired 标记。
    final DateTime? expires;
    var expired = false;
    if (hasMaxAge) {
      final seconds = maxAgeSeconds!;
      if (seconds <= 0) {
        expires = null;
        expired = true;
      } else {
        final clamped = seconds > maxLifetimeSeconds
            ? maxLifetimeSeconds
            : seconds;
        expires = now.add(Duration(seconds: clamped));
      }
    } else if (expiresFromHeader != null) {
      expires = expiresFromHeader;
      if (!expiresFromHeader.isAfter(now)) expired = true;
    } else {
      expires = null;
    }

    return StoredCookie(
      name: name,
      value: value,
      domain: domain,
      path: path,
      secure: secure,
      expires: expires,
      expired: expired,
    );
  }

  static String _defaultPath(String requestPath) {
    if (requestPath.isEmpty || !requestPath.startsWith('/')) return '/';
    final lastSlash = requestPath.lastIndexOf('/');
    if (lastSlash <= 0) return '/';
    return requestPath.substring(0, lastSlash);
  }

  static DateTime? _tryParseHttpDate(String value) {
    try {
      return HttpDate.parse(value);
    } catch (_) {
      try {
        return DateTime.parse(value);
      } catch (_) {
        return null;
      }
    }
  }
}

/// Cookie 存储记录（内存与文件持久化共享）。
class StoredCookie {
  StoredCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.path,
    required this.secure,
    required this.expires,
    required this.expired,
  });

  final String name;
  final String value;
  final String domain;
  final String path;
  final bool secure;

  /// 绝对过期时间；null 表示会话 Cookie（不跨重启持久化）。
  final DateTime? expires;
  final bool expired;

  bool isExpired(DateTime now) {
    if (expired) return true;
    final e = expires;
    return e != null && !e.isAfter(now);
  }

  /// 序列化为可 JSON 编码的记录（expiresAt 为毫秒绝对时间，会话 Cookie 省略）。
  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'value': value,
    'domain': domain,
    'path': path,
    'secure': secure,
    if (expires != null) 'expiresAt': expires!.millisecondsSinceEpoch,
  };

  /// 从持久化记录解析；字段非法时抛出 [FormatException]（调用方可跳过该条）。
  ///
  /// 健壮性加固：`expiresAt` 做类型与范围校验（越界抛 [FormatException] 而不是
  /// 让 `DateTime` 抛越界异常）；`name`/`value` 拒绝控制字符与 `;`；`domain`
  /// 规范化为小写并去掉前导/尾点；`path` 不以 `/` 开头时按 `/` 处理。
  factory StoredCookie.fromJson(Map<String, Object?> json) {
    final name = json['name'];
    final value = json['value'];
    final domainRaw = json['domain'];
    final pathRaw = json['path'];
    final secure = json['secure'];
    final expiresRaw = json['expiresAt'];
    if (name is! String ||
        value is! String ||
        domainRaw is! String ||
        pathRaw is! String) {
      throw const FormatException('Cookie 记录字段类型非法');
    }
    if (secure != null && secure is! bool) {
      throw const FormatException('secure 字段类型非法');
    }
    if (expiresRaw != null && expiresRaw is! int) {
      throw const FormatException('expiresAt 字段类型非法');
    }
    if (name.isEmpty || name != name.trim() || hasUnsafeCharacters(name)) {
      throw const FormatException('name 字段非法');
    }
    if (hasUnsafeCharacters(value)) {
      throw const FormatException('value 字段非法');
    }
    final domain = normalizeDomain(domainRaw);
    if (domain.isEmpty || hasUnsafeCharacters(domain)) {
      throw const FormatException('domain 字段非法');
    }
    final expires = expiresRaw == null
        ? null
        : _parseExpiresAt(expiresRaw as int);
    return StoredCookie(
      name: name,
      value: value,
      domain: domain,
      path: normalizePath(pathRaw),
      secure: secure == true,
      expires: expires,
      expired: false,
    );
  }

  /// domain 规范化：小写、去掉前导与尾部点。
  static String normalizeDomain(String raw) {
    var d = raw.trim().toLowerCase();
    while (d.startsWith('.')) {
      d = d.substring(1);
    }
    while (d.endsWith('.')) {
      d = d.substring(0, d.length - 1);
    }
    return d;
  }

  /// path 规范化：必须以 `/` 开头，否则按 `/` 处理。
  static String normalizePath(String raw) => raw.startsWith('/') ? raw : '/';

  /// 是否含控制字符或 Cookie 分隔符（CR/LF/`;` 等），含则不可安全回传。
  static bool hasUnsafeCharacters(String raw) {
    for (final unit in raw.codeUnits) {
      if (unit < 0x20 || unit == 0x7f || unit == 0x3b) return true;
    }
    return false;
  }

  static DateTime? _parseExpiresAt(int milliseconds) {
    // 可表示范围：1601-01-01 ~ 9999-12-31（UTC）。
    if (milliseconds < _minExpiresAt || milliseconds > _maxExpiresAt) {
      throw const FormatException('expiresAt 超出可表示范围');
    }
    return DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true);
  }

  static final int _minExpiresAt =
      DateTime.utc(1601, 1, 1).millisecondsSinceEpoch;
  static final int _maxExpiresAt =
      DateTime.utc(9999, 12, 31).millisecondsSinceEpoch;
}
