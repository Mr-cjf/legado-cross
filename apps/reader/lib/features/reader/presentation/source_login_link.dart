import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/legado_core.dart';
import '../../../core/platform/platform_capabilities.dart';

/// 仅把普通网页登录地址交给外部浏览器，不执行规则、不读取或同步凭据。
class SourceLoginLink {
  SourceLoginLink._(this.sourceUrl, this.url);

  final String sourceUrl;
  final String url;

  static const _channel = MethodChannel('legado/source_login_link');

  /// 判定源 ⑤：`forTarget(defaultTargetPlatform)` 并保留 `kIsWeb` 短路。
  static bool get _supported =>
      !kIsWeb &&
      PlatformCapabilities.forTarget(defaultTargetPlatform)
          .sourceLoginExternal
          .isAvailable;

  static SourceLoginLink? fromSource(BookSource source) {
    if (!_supported) return null;
    final origin = _publicHttps(source.bookSourceUrl);
    final login = _publicHttps(source.loginUrl ?? '');
    if (origin == null || login == null || origin.origin != login.origin) {
      return null;
    }
    return SourceLoginLink._(origin.toString(), login.toString());
  }

  /// 返回固定、脱敏的提示；通道返回 true 也不代表已经登录。
  Future<String> open() async {
    if (!_supported) return '当前平台不支持外部登录页。';
    try {
      final opened = await _channel.invokeMethod<bool>('open', {
        'sourceUrl': sourceUrl,
        'url': url,
      });
      return opened == true
          ? '已交给外部浏览器打开；登录状态不会自动同步。'
          : '无法打开登录页，请检查是否已安装浏览器。';
    } on MissingPluginException {
      return '当前版本尚不支持打开外部登录页。';
    } on PlatformException {
      return '登录页未能打开，可能被安全检查拦截或没有可用浏览器。';
    } catch (_) {
      return '登录页未能打开。';
    }
  }

  @override
  String toString() => 'SourceLoginLink([redacted])';

  static Uri? _publicHttps(String raw) {
    final value = raw.trim();
    // 不把脚本、模板或 Legado 的 URL 附加选项当作普通链接。
    if (value.isEmpty ||
        RegExp(r'[\s\x00-\x1f\x7f\\{}<>"`,]').hasMatch(value) ||
        RegExp(
          r'@js:|%(?:0[0-9a-f]|1[0-9a-f]|7f|5c|7b|7d|3c|3e)',
          caseSensitive: false,
        ).hasMatch(value)) {
      return null;
    }
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        !_publicHost(uri.host)) {
      return null;
    }
    return uri;
  }

  /// 只做无网络的保守筛选；原生通道仍须独立校验目标后才能打开。
  static bool _publicHost(String host) {
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    if (host.contains(':')) {
      try {
        final bytes = Uri.parseIPv6Address(host);
        // 仅全球单播，排除协议分配、文档地址与 6to4 隧道。
        return (bytes[0] & 0xe0) == 0x20 &&
            !(bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] <= 0x01) &&
            !(bytes[0] == 0x20 &&
                bytes[1] == 0x01 &&
                bytes[2] == 0x0d &&
                bytes[3] == 0xb8) &&
            !(bytes[0] == 0x20 && bytes[1] == 0x02) &&
            !(bytes[0] == 0x3f && bytes[1] == 0xff && bytes[2] < 0x10);
      } on FormatException {
        return false;
      }
    }
    if (host.length > 253) return false;
    final labels = host.toLowerCase().split('.');
    if (labels.length < 2 || labels.any((label) => label.isEmpty)) return false;
    if (RegExp(r'^[0-9.]+$').hasMatch(host)) {
      if (labels.length != 4) return false;
      final bytes = <int>[];
      for (final label in labels) {
        final byte = int.tryParse(label);
        if (byte == null || byte > 255 || byte.toString() != label) return false;
        bytes.add(byte);
      }
      final a = bytes[0];
      final b = bytes[1];
      final c = bytes[2];
      return a != 0 &&
          a != 10 &&
          a != 127 &&
          a < 224 &&
          !(a == 100 && b >= 64 && b <= 127) &&
          !(a == 169 && b == 254) &&
          !(a == 172 && b >= 16 && b <= 31) &&
          !(a == 192 && (b == 0 || b == 168 || (b == 88 && c == 99))) &&
          !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
          !(a == 203 && b == 0 && c == 113);
    }
    const privateSuffixes = {
      'localhost',
      'local',
      'localdomain',
      'internal',
      'intranet',
      'lan',
      'home',
      'corp',
      'private',
      'test',
      'invalid',
      'example',
      'onion',
      'alt',
      'arpa',
      'i2p',
    };
    if (privateSuffixes.contains(labels.last) ||
        !RegExp(r'^[a-z][a-z0-9-]*$').hasMatch(labels.last)) {
      return false;
    }
    return labels.every(
      (label) =>
          label.length <= 63 &&
          RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$').hasMatch(label),
    );
  }
}
