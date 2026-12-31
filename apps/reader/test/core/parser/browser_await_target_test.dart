/// 书源挑战页自动人机验证目标地址 / Cookie / UA 工具测试。
///
/// 覆盖：
/// - [resolveBrowserAwaitUrl]：同源相对/绝对地址解析，跨源、跨端口、跨 scheme、
///   userinfo、控制字符、空串与非 http(s) 地址拒绝；
/// - [isPublicBrowserAwaitHost]：单标签主机名、内网后缀与私网 / 回环 / 保留
///   IP 字面量拒绝，公网 IP 与普通域名放行（不做 DNS）；
/// - [browserAwaitCookieLines]：`a=b; c=d` 拆行、补 `Path=/`、https 补
///   `; Secure`、畸形片段跳过；
/// - [pickAwaitUserAgent]：大小写不敏感取 `User-Agent`，缺失或空白回落默认 UA。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/parser/browser_await_target.dart';

void main() {
  group('resolveBrowserAwaitUrl', () {
    final source = Uri.parse('https://example.test');

    test('同源相对与绝对地址解析成功', () {
      final relative = resolveBrowserAwaitUrl(
        raw: '/verify?next=1',
        sourceUri: source,
      );
      expect(relative, isNotNull);
      expect(relative!.scheme, 'https');
      expect(relative.host, 'example.test');
      expect(relative.path, '/verify');
      expect(relative.query, 'next=1');

      final absolute = resolveBrowserAwaitUrl(
        raw: '  https://example.test:443/verify  ',
        sourceUri: source,
      );
      expect(absolute, isNotNull);
      expect(absolute!.host, 'example.test');
      expect(absolute.path, '/verify');
    });

    test('跨源、跨端口、跨 scheme 与协议相对地址拒绝', () {
      expect(
        resolveBrowserAwaitUrl(
          raw: 'https://other.example.test/verify',
          sourceUri: source,
        ),
        isNull,
      );
      expect(
        resolveBrowserAwaitUrl(
          raw: 'https://example.test:8443/verify',
          sourceUri: source,
        ),
        isNull,
      );
      expect(
        resolveBrowserAwaitUrl(
          raw: 'http://example.test/verify',
          sourceUri: source,
        ),
        isNull,
      );
      expect(
        resolveBrowserAwaitUrl(
          raw: '//other.example.test/verify',
          sourceUri: source,
        ),
        isNull,
      );
    });

    test('userinfo、控制字符、空串与非 http(s) 地址拒绝', () {
      expect(
        resolveBrowserAwaitUrl(
          raw: 'https://user:pass@example.test/verify',
          sourceUri: source,
        ),
        isNull,
      );
      expect(
        resolveBrowserAwaitUrl(raw: 'https://example.test/a\tb', sourceUri: source),
        isNull,
      );
      expect(resolveBrowserAwaitUrl(raw: '   ', sourceUri: source), isNull);
      expect(
        resolveBrowserAwaitUrl(
          raw: 'ftp://example.test/verify',
          sourceUri: source,
        ),
        isNull,
      );
      expect(
        resolveBrowserAwaitUrl(
          raw: 'javascript:alert(1)',
          sourceUri: source,
        ),
        isNull,
      );
    });
  });

  group('isPublicBrowserAwaitHost', () {
    bool isPublic(String url) => isPublicBrowserAwaitHost(Uri.parse(url));

    test('公网 IP 字面量与普通域名放行', () {
      expect(isPublic('https://93.184.216.34/'), isTrue);
      expect(isPublic('https://8.8.8.8/'), isTrue);
      expect(isPublic('https://example.com/'), isTrue);
      expect(isPublic('https://sub.example.com:8443/'), isTrue);
      expect(isPublic('https://[2606:2800:220:1:248:1893:25c8:1946]/'), isTrue);
      // `.local` 出现在标签中间不是内网后缀。
      expect(isPublic('https://local.example.com/'), isTrue);
    });

    test('私网 / 回环 / 链路本地 / 保留 IP 字面量拒绝', () {
      const rejected = <String>[
        '0.0.0.0',
        '10.0.0.1',
        '100.64.0.1',
        '127.0.0.1',
        '169.254.1.1',
        '172.16.0.1',
        '192.0.0.1',
        '192.0.2.1',
        '192.168.1.1',
        '198.18.0.1',
        '198.51.100.1',
        '203.0.113.1',
        '224.0.0.1',
        '255.255.255.255',
      ];
      for (final host in rejected) {
        expect(isPublic('http://$host/'), isFalse, reason: host);
      }
      expect(isPublic('http://[::1]/'), isFalse);
      expect(isPublic('http://[fe80::1]/'), isFalse);
      expect(isPublic('http://[fc00::1]/'), isFalse);
      expect(isPublic('http://[2001:db8::1]/'), isFalse);
      expect(isPublic('http://[ff02::1]/'), isFalse);
      expect(isPublic('http://[::ffff:127.0.0.1]/'), isFalse);
      expect(isPublic('http://[::ffff:10.0.0.1]/'), isFalse);
    });

    test('单标签主机名、localhost 与内网域名后缀拒绝', () {
      for (final host in <String>[
        'localhost',
        'intranet',
        'foo.localhost',
        'printer.local',
        'api.internal',
        'nas.lan',
        'home.arpa',
        'box.home.arpa',
      ]) {
        expect(isPublic('http://$host/'), isFalse, reason: host);
      }
    });
  });

  group('browserAwaitCookieLines', () {
    test('补 Path=/，https 补 Secure，畸形片段跳过', () {
      final https = Uri.parse('https://example.test/verify');
      expect(
        browserAwaitCookieLines('cf_clearance=abc; session=xyz', https),
        <String>[
          'cf_clearance=abc; Path=/; Secure',
          'session=xyz; Path=/; Secure',
        ],
      );

      final http = Uri.parse('http://example.test/verify');
      expect(
        browserAwaitCookieLines('a=1', http),
        <String>['a=1; Path=/'],
      );

      // 空片段、无等号、名为空、值为空都跳过；值内的 `=` 保留。
      expect(
        browserAwaitCookieLines('; bad; =x; c=; d=a=b; ', https),
        <String>['d=a=b; Path=/; Secure'],
      );
    });
  });

  group('pickAwaitUserAgent', () {
    final fallback = DartIoSourceHttpClient.defaultUserAgentValue;

    test('大小写不敏感取 User-Agent，缺失或空白回落默认 UA', () {
      expect(
        pickAwaitUserAgent(const <String, String>{'user-agent': '  UA-Lower/1.0  '}),
        'UA-Lower/1.0',
      );
      expect(
        pickAwaitUserAgent(const <String, String>{'User-Agent': 'UA-Mixed/2.0'}),
        'UA-Mixed/2.0',
      );
      expect(
        pickAwaitUserAgent(const <String, String>{'User-Agent': '   '}),
        fallback,
      );
      expect(pickAwaitUserAgent(const <String, String>{'Accept': '*/*'}), fallback);
      expect(pickAwaitUserAgent(const <String, String>{}), fallback);
    });
  });
}
