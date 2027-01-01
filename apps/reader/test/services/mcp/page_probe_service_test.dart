import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/mcp/html_analyzer.dart';
import 'package:legado_cross/services/mcp/page_probe_service.dart';

/// 公共可访问的公网测试 IP（仅用于地址校验；传输层为 fake，不会真实连接）。
const String _publicIp = '93.184.216.34';

class _FakeTransport implements PageProbeTransport {
  _FakeTransport(this.handler);

  final FutureOr<PageProbeTransportResponse> Function(
    PageProbeTransportRequest request,
  )
  handler;

  final List<PageProbeTransportRequest> requests =
      <PageProbeTransportRequest>[];

  @override
  Future<PageProbeTransportResponse> send(
    PageProbeTransportRequest request,
  ) async {
    requests.add(request);
    return handler(request);
  }
}

PageProbeTransportResponse _htmlResponse(
  String body, {
  int statusCode = 200,
  String? contentType = 'text/html; charset=utf-8',
  String? location,
  bool truncated = false,
  List<int>? bodyBytes,
}) {
  return PageProbeTransportResponse(
    statusCode: statusCode,
    contentType: contentType,
    location: location,
    bodyBytes: bodyBytes ?? utf8.encode(body),
    truncated: truncated,
  );
}

PageProbeService _service(
  PageProbeTransport transport, {
  PageProbeDnsLookup? dnsLookup,
}) {
  return PageProbeService(
    transport: transport,
    dnsLookup:
        dnsLookup ??
        (host) async => <InternetAddress>[InternetAddress(_publicIp)],
  );
}

void main() {
  group('PageProbeAddressPolicy', () {
    test('拒绝私网/回环/链路本地/CGNAT/保留 IPv4', () {
      const blocked = <String>[
        '0.0.0.0',
        '0.1.2.3',
        '10.0.0.1',
        '10.255.255.255',
        '100.64.0.1',
        '100.127.255.255',
        '127.0.0.1',
        '127.255.255.254',
        '169.254.169.254',
        '172.16.0.1',
        '172.31.255.255',
        '192.0.0.1',
        '192.0.2.1',
        '192.88.99.1',
        '192.168.0.1',
        '198.18.0.1',
        '198.51.100.1',
        '203.0.113.1',
        '224.0.0.1',
        '240.0.0.1',
        '255.255.255.255',
      ];
      for (final ip in blocked) {
        expect(
          PageProbeAddressPolicy.isBlocked(InternetAddress(ip)),
          isTrue,
          reason: ip,
        );
      }
    });

    test('拒绝 IPv6 回环/ULA/链路本地/IPv4 映射回环/组播/文档地址', () {
      const blocked = <String>[
        '::',
        '::1',
        'fc00::1',
        'fdff:ffff::1',
        'fe80::1',
        'febf::1',
        'fec0::1',
        'ff02::1',
        '::ffff:127.0.0.1',
        '::ffff:10.0.0.1',
        '::ffff:169.254.169.254',
        '::ffff:0:10.0.0.1',
        '::ffff:0:127.0.0.1',
        '2001:db8::1',
        '2002::1',
      ];
      for (final ip in blocked) {
        expect(
          PageProbeAddressPolicy.isBlocked(InternetAddress(ip)),
          isTrue,
          reason: ip,
        );
      }
    });

    test('允许公网 IPv4/IPv6 地址', () {
      const allowed = <String>[
        '93.184.216.34',
        '8.8.8.8',
        '1.1.1.1',
        '2606:4700:4700::1111',
        '2001:4860:4860::8888',
      ];
      for (final ip in allowed) {
        expect(
          PageProbeAddressPolicy.isBlocked(InternetAddress(ip)),
          isFalse,
          reason: ip,
        );
      }
    });
  });

  group('fetch_page 参数校验', () {
    test('拒绝非 http/https 协议', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      for (final url in <String>[
        'ftp://93.184.216.34/x',
        'file:///etc/passwd',
        'javascript:alert(1)',
      ]) {
        final result = await _service(transport).fetchPage(url: url);
        expect(result.errorCode, pageProbeErrorInvalidUrl, reason: url);
        expect(result.status, isNull);
      }
      expect(transport.requests, isEmpty);
    });

    test('空 URL 与无法解析的 URL 返回 E_INVALID_URL', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      for (final url in <String>['', '   ', 'http://[::1']) {
        final result = await _service(transport).fetchPage(url: url);
        expect(result.errorCode, pageProbeErrorInvalidUrl, reason: url);
      }
      expect(transport.requests, isEmpty);
    });

    test('拒绝 userinfo', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final result = await _service(transport)
          .fetchPage(url: 'http://user:pass@93.184.216.34/');
      expect(result.errorCode, pageProbeErrorSsrfBlocked);
      expect(transport.requests, isEmpty);
    });

    test('method 仅允许 GET/POST', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      for (final method in <String>['PUT', 'DELETE', 'HEAD', '']) {
        final result = await _service(transport)
            .fetchPage(url: 'https://93.184.216.34/', method: method);
        expect(result.errorCode, pageProbeErrorInvalidArgument, reason: method);
      }
      expect(transport.requests, isEmpty);
    });

    test('GET 请求不允许携带 body', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final result = await _service(transport)
          .fetchPage(url: 'https://93.184.216.34/', body: 'a=1');
      expect(result.errorCode, pageProbeErrorInvalidArgument);
      expect(transport.requests, isEmpty);
    });

    test('请求头白名单拒绝 Cookie/Authorization/Host 等敏感头', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      for (final name in <String>[
        'Cookie',
        'cookie',
        'Authorization',
        'Host',
        'X-Forwarded-For',
        'Proxy-Authorization',
        'Transfer-Encoding',
      ]) {
        final result = await _service(transport).fetchPage(
          url: 'https://93.184.216.34/',
          headers: <String, String>{name: 'value'},
        );
        expect(result.errorCode, pageProbeErrorInvalidArgument, reason: name);
      }
      expect(transport.requests, isEmpty);
    });

    test('请求头值禁止 CRLF 注入', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final result = await _service(transport).fetchPage(
        url: 'https://93.184.216.34/',
        headers: const <String, String>{'Accept': 'text/html\r\nX-Evil: 1'},
      );
      expect(result.errorCode, pageProbeErrorInvalidArgument);
      expect(transport.requests, isEmpty);
    });
  });

  group('fetch_page 成功与请求细节', () {
    test('成功抓取公网页面并返回结构化结果', () async {
      final transport = _FakeTransport(
        (_) => _htmlResponse(
          '<html><head><meta charset="utf-8"><title>书库</title></head>'
          '<body>ok</body></html>',
        ),
      );
      final hosts = <String>[];
      final service = PageProbeService(
        transport: transport,
        dnsLookup: (host) async {
          hosts.add(host);
          return <InternetAddress>[InternetAddress(_publicIp)];
        },
      );
      final result = await service.fetchPage(
        url: 'https://example.test/search?q=abc',
      );
      expect(result.ok, isTrue);
      expect(result.errorCode, isNull);
      expect(result.status, 200);
      expect(result.finalUrl, 'https://example.test/search?q=abc');
      expect(result.redirects, isEmpty);
      expect(result.contentType, 'text/html; charset=utf-8');
      expect(result.charset, 'utf-8');
      expect(result.html, contains('书库'));
      expect(result.truncated, isFalse);
      expect(hosts, <String>['example.test']);

      final request = transport.requests.single;
      expect(request.method, 'GET');
      expect(request.uri.toString(), 'https://example.test/search?q=abc');
      expect(request.addresses.single.address, _publicIp);
      expect(request.bodyBytes, isNull);
      expect(
        request.headers.keys.map((key) => key.toLowerCase()),
        isNot(contains('cookie')),
      );
      expect(request.headers['User-Agent'], pageProbeDefaultUserAgent);

      final json = result.toJson();
      expect(json['ok'], isTrue);
      expect(json['status'], 200);
      expect(json['finalUrl'], 'https://example.test/search?q=abc');
      expect(json['redirects'], <String>[]);
      expect(json['contentType'], 'text/html; charset=utf-8');
      expect(json['charset'], 'utf-8');
      expect(json['html'], contains('书库'));
      expect(json['truncated'], isFalse);
      expect(json['errorCode'], isNull);
    });

    test('IP 字面量不触发 DNS 解析', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final hosts = <String>[];
      final service = PageProbeService(
        transport: transport,
        dnsLookup: (host) async {
          hosts.add(host);
          return <InternetAddress>[InternetAddress(_publicIp)];
        },
      );
      final result = await service.fetchPage(url: 'https://93.184.216.34/');
      expect(result.ok, isTrue);
      expect(hosts, isEmpty);
      expect(transport.requests.single.addresses.single.address, _publicIp);
    });

    test('POST 请求体 UTF-8 编码并补默认 Content-Type', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final result = await _service(transport).fetchPage(
        url: 'https://93.184.216.34/search',
        method: 'post',
        body: 'wd=中文&page=1',
      );
      expect(result.ok, isTrue);
      final request = transport.requests.single;
      expect(request.method, 'POST');
      expect(request.bodyBytes, utf8.encode('wd=中文&page=1'));
      expect(
        request.headers['Content-Type'],
        'application/x-www-form-urlencoded; charset=utf-8',
      );
    });

    test('白名单请求头可透传并覆盖默认头（不重复 UA）', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      await _service(transport).fetchPage(
        url: 'https://93.184.216.34/',
        headers: const <String, String>{
          'User-Agent': 'MyAgent/1.0',
          'Accept-Language': 'en-US',
        },
      );
      final headers = transport.requests.single.headers;
      expect(
        headers.keys.where((key) => key.toLowerCase() == 'user-agent'),
        hasLength(1),
      );
      expect(headers['User-Agent'], 'MyAgent/1.0');
      expect(headers['Accept-Language'], 'en-US');
    });

    test('GBK 响应按 charset 解码', () async {
      const html =
          '<html><head><meta charset="gbk"><title>中文标题</title></head>'
          '<body>正文</body></html>';
      final transport = _FakeTransport(
        (_) => _htmlResponse(
          '',
          contentType: 'text/html; charset=gbk',
          bodyBytes: gbk.encode(html),
        ),
      );
      final result = await _service(transport)
          .fetchPage(url: 'https://93.184.216.34/');
      expect(result.ok, isTrue);
      expect(result.charset, 'gbk');
      expect(result.html, contains('中文标题'));
      expect(result.html, contains('正文'));
    });
  });

  group('fetch_page SSRF 防护', () {
    test('私网/回环/元数据 IP 字面量均被拒且不发起请求', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      const blockedUrls = <String>[
        'http://127.0.0.1/',
        'http://127.0.0.1:8080/',
        'http://10.0.0.1/',
        'http://172.16.0.1/',
        'http://172.31.255.255/',
        'http://192.168.1.1/',
        'http://169.254.169.254/latest/meta-data/',
        'http://100.64.0.1/',
        'http://0.0.0.0/',
        'http://[::1]/',
        'http://[fc00::1]/',
        'http://[fe80::1]/',
        'http://[::ffff:127.0.0.1]/',
      ];
      for (final url in blockedUrls) {
        final result = await _service(transport).fetchPage(url: url);
        expect(result.errorCode, pageProbeErrorSsrfBlocked, reason: url);
        expect(result.status, isNull, reason: url);
      }
      expect(transport.requests, isEmpty);
    });

    test('域名解析到私网（含混合结果、IPv6 回环）被拒', () async {
      for (final addresses in <List<InternetAddress>>[
        <InternetAddress>[InternetAddress('10.0.0.5')],
        <InternetAddress>[
          InternetAddress(_publicIp),
          InternetAddress('192.168.1.1'),
        ],
        <InternetAddress>[InternetAddress('::1')],
      ]) {
        final transport = _FakeTransport((_) => _htmlResponse('ok'));
        final service = _service(
          transport,
          dnsLookup: (host) async => addresses,
        );
        final result = await service.fetchPage(url: 'https://evil.example/');
        expect(
          result.errorCode,
          pageProbeErrorSsrfBlocked,
          reason: addresses.map((address) => address.address).join(','),
        );
        expect(transport.requests, isEmpty);
      }
    });

    test('DNS 解析失败或为空返回 E_FETCH', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final failing = _service(
        transport,
        dnsLookup: (host) async => throw const SocketException('lookup failed'),
      );
      final failed = await failing.fetchPage(url: 'https://none.example/');
      expect(failed.errorCode, pageProbeErrorFetch);

      final empty = _service(
        transport,
        dnsLookup: (host) async => <InternetAddress>[],
      );
      final noAddress = await empty.fetchPage(url: 'https://empty.example/');
      expect(noAddress.errorCode, pageProbeErrorFetch);
      expect(transport.requests, isEmpty);
    });

    test('本地服务端口 1234/1235/1236 被拒', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      for (final port in pageProbeBlockedPorts) {
        final result = await _service(transport)
            .fetchPage(url: 'http://93.184.216.34:$port/');
        expect(result.errorCode, pageProbeErrorSsrfBlocked, reason: '$port');
      }
      expect(transport.requests, isEmpty);
    });
  });

  group('fetch_page 重定向', () {
    test('逐跳跟随重定向并记录 redirects', () async {
      final transport = _FakeTransport((request) {
        final path = request.uri.path;
        if (path == '/start') {
          return _htmlResponse('', statusCode: 302, location: '/next');
        }
        if (path == '/next') {
          return _htmlResponse(
            '',
            statusCode: 301,
            location: 'https://final.example/page',
          );
        }
        return _htmlResponse('<html><body>done</body></html>');
      });
      final result = await _service(transport)
          .fetchPage(url: 'https://start.example/start');
      expect(result.ok, isTrue);
      expect(result.status, 200);
      expect(result.finalUrl, 'https://final.example/page');
      expect(result.redirects, <String>[
        'https://start.example/next',
        'https://final.example/page',
      ]);
      expect(result.html, contains('done'));
      expect(transport.requests, hasLength(3));
      expect(
        transport.requests.every(
          (request) => request.addresses.single.address == _publicIp,
        ),
        isTrue,
      );
    });

    test('重定向到私网地址被拒（E_SSRF_BLOCKED）', () async {
      final transport = _FakeTransport(
        (_) => _htmlResponse(
          '',
          statusCode: 302,
          location: 'http://10.0.0.5/secret',
        ),
      );
      final result = await _service(transport)
          .fetchPage(url: 'https://public.example/');
      expect(result.errorCode, pageProbeErrorSsrfBlocked);
      expect(result.status, isNull);
      expect(result.finalUrl, 'http://10.0.0.5/secret');
      expect(result.redirects, <String>['http://10.0.0.5/secret']);
      expect(transport.requests, hasLength(1));
    });

    test('重定向到解析为私网的主机名被拒', () async {
      final transport = _FakeTransport((request) {
        if (request.uri.host == 'public.example') {
          return _htmlResponse(
            '',
            statusCode: 302,
            location: 'https://internal.example/secret',
          );
        }
        return _htmlResponse('should not be requested');
      });
      final service = _service(
        transport,
        dnsLookup: (host) async {
          if (host == 'internal.example') {
            return <InternetAddress>[InternetAddress('192.168.10.10')];
          }
          return <InternetAddress>[InternetAddress(_publicIp)];
        },
      );
      final result = await service.fetchPage(url: 'https://public.example/');
      expect(result.errorCode, pageProbeErrorSsrfBlocked);
      expect(result.finalUrl, 'https://internal.example/secret');
      expect(result.redirects, <String>['https://internal.example/secret']);
      expect(transport.requests, hasLength(1));
    });

    test('重定向到本地服务端口被拒', () async {
      final transport = _FakeTransport(
        (_) => _htmlResponse(
          '',
          statusCode: 302,
          location: 'http://93.184.216.34:1236/mcp',
        ),
      );
      final result = await _service(transport)
          .fetchPage(url: 'https://public.example/');
      expect(result.errorCode, pageProbeErrorSsrfBlocked);
      expect(result.redirects, <String>['http://93.184.216.34:1236/mcp']);
      expect(transport.requests, hasLength(1));
    });

    test('跟随 5 跳后正常返回', () async {
      var count = 0;
      final transport = _FakeTransport((request) {
        count += 1;
        if (count <= 5) {
          return _htmlResponse(
            '',
            statusCode: 302,
            location: 'https://hop.example/$count',
          );
        }
        return _htmlResponse('<html><body>final</body></html>');
      });
      final result = await _service(transport)
          .fetchPage(url: 'https://hop.example/0');
      expect(result.ok, isTrue);
      expect(result.redirects, hasLength(5));
      expect(result.finalUrl, 'https://hop.example/5');
      expect(transport.requests, hasLength(6));
    });

    test('超过 5 跳返回 E_REDIRECT_LIMIT', () async {
      final transport = _FakeTransport(
        (_) => _htmlResponse('', statusCode: 302, location: '/loop'),
      );
      final result = await _service(transport)
          .fetchPage(url: 'https://loop.example/loop');
      expect(result.errorCode, pageProbeErrorRedirectLimit);
      expect(result.status, 302);
      expect(result.redirects, hasLength(5));
      expect(transport.requests, hasLength(6));
    });

    test('303 将 POST 重写为 GET 并丢弃 body', () async {
      final transport = _FakeTransport((request) {
        if (request.method == 'POST') {
          return _htmlResponse(
            '',
            statusCode: 303,
            location: 'https://93.184.216.34/result',
          );
        }
        return _htmlResponse('<html>ok</html>');
      });
      final result = await _service(transport).fetchPage(
        url: 'https://93.184.216.34/submit',
        method: 'POST',
        body: 'a=1',
      );
      expect(result.ok, isTrue);
      expect(result.finalUrl, 'https://93.184.216.34/result');
      expect(transport.requests, hasLength(2));
      expect(transport.requests[1].method, 'GET');
      expect(transport.requests[1].bodyBytes, isNull);
    });

    test('307 保留 POST 方法与请求体', () async {
      var first = true;
      final transport = _FakeTransport((request) {
        if (first) {
          first = false;
          return _htmlResponse(
            '',
            statusCode: 307,
            location: 'https://93.184.216.34/next',
          );
        }
        return _htmlResponse('ok');
      });
      final result = await _service(transport).fetchPage(
        url: 'https://93.184.216.34/start',
        method: 'POST',
        body: 'a=1',
      );
      expect(result.ok, isTrue);
      expect(transport.requests, hasLength(2));
      expect(transport.requests[1].method, 'POST');
      expect(transport.requests[1].bodyBytes, utf8.encode('a=1'));
    });
  });

  group('fetch_page 截断、超时与错误映射', () {
    test('服务层对超出 maxBytes 的响应做防御性截断', () async {
      final transport = _FakeTransport(
        (_) => _htmlResponse('0123456789ABCDEF'),
      );
      final result = await _service(transport)
          .fetchPage(url: 'https://93.184.216.34/', maxBytes: 5);
      expect(result.html, '01234');
      expect(result.truncated, isTrue);
      expect(transport.requests.single.maxBytes, 5);
    });

    test('maxBytes 默认与上限均为 256 KiB；timeoutSec 默认与上限 15s', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final service = _service(transport);
      await service.fetchPage(url: 'https://93.184.216.34/');
      expect(transport.requests.last.maxBytes, pageProbeMaxBytesLimit);
      expect(transport.requests.last.maxBytes, 256 * 1024);
      expect(
        transport.requests.last.timeout,
        greaterThan(const Duration(seconds: 14)),
      );
      expect(
        transport.requests.last.timeout,
        lessThanOrEqualTo(const Duration(seconds: 15)),
      );

      await service.fetchPage(
        url: 'https://93.184.216.34/',
        maxBytes: 1024 * 1024,
        timeoutSec: 600,
      );
      expect(transport.requests.last.maxBytes, pageProbeMaxBytesLimit);
      expect(
        transport.requests.last.timeout,
        lessThanOrEqualTo(const Duration(seconds: 15)),
      );
    });

    test('极小的 timeoutSec/maxBytes 被 clamp 到 1', () async {
      final transport = _FakeTransport((_) => _htmlResponse('abcdef'));
      final result = await _service(transport)
          .fetchPage(url: 'https://93.184.216.34/', maxBytes: 0, timeoutSec: 0);
      expect(transport.requests.single.maxBytes, 1);
      expect(result.html, 'a');
      expect(result.truncated, isTrue);
      expect(transport.requests.single.timeout, greaterThan(Duration.zero));
      expect(
        transport.requests.single.timeout,
        lessThanOrEqualTo(const Duration(seconds: 1)),
      );
    });

    test('传输层超时/网络错误映射为 E_FETCH', () async {
      final timeoutTransport = _FakeTransport(
        (_) => throw TimeoutException('boom'),
      );
      final timeout = await _service(timeoutTransport)
          .fetchPage(url: 'https://93.184.216.34/');
      expect(timeout.errorCode, pageProbeErrorFetch);
      expect(timeout.errorMessage, contains('超时'));

      final socketTransport = _FakeTransport(
        (_) => throw const SocketException('connection refused'),
      );
      final network = await _service(socketTransport)
          .fetchPage(url: 'https://93.184.216.34/');
      expect(network.errorCode, pageProbeErrorFetch);
      expect(network.errorMessage, contains('connection refused'));
    });

    test('默认传输层仅连接指定 IP 并在字节上限处截断（本地回环，不访问外网）', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType(
          'text',
          'plain',
          charset: 'utf-8',
        );
        request.response.write('a' * 4096);
        await request.response.close();
      });
      const transport = DartIoPageProbeTransport();
      final response = await transport.send(
        PageProbeTransportRequest(
          uri: Uri.parse('http://127.0.0.1:${server.port}/data'),
          method: 'GET',
          headers: const <String, String>{'User-Agent': 'page-probe-test'},
          bodyBytes: null,
          addresses: <InternetAddress>[InternetAddress.loopbackIPv4],
          maxBytes: 128,
          timeout: const Duration(seconds: 10),
        ),
      );
      expect(response.statusCode, 200);
      expect(response.bodyBytes.length, 128);
      expect(response.truncated, isTrue);
      expect(utf8.decode(response.bodyBytes), 'a' * 128);
      expect(response.contentType, startsWith('text/plain'));
    });
  });

  group('fetch_page 挑战检测', () {
    test('403 + Cloudflare/captcha 特征返回 E_CHALLENGE_REQUIRED', () async {
      for (final body in <String>[
        '<html><title>Just a moment...</title></html>',
        '<html><div id="challenge-platform">cf-chl</div></html>',
        '<html><body>Please solve the captcha</body></html>',
        '<html><body>Attention Required! | Cloudflare</body></html>',
      ]) {
        final transport = _FakeTransport(
          (_) => _htmlResponse(body, statusCode: 403),
        );
        final result = await _service(transport)
            .fetchPage(url: 'https://93.184.216.34/');
        expect(result.errorCode, pageProbeErrorChallengeRequired, reason: body);
        expect(result.status, 403);
        expect(result.html, isNotNull);
      }
    });

    test('429/503 + 挑战特征返回 E_CHALLENGE_REQUIRED', () async {
      for (final entry in <MapEntry<int, String>>[
        const MapEntry<int, String>(429, '<html>captcha required</html>'),
        const MapEntry<int, String>(503, '<html>cf-chl challenge</html>'),
        const MapEntry<int, String>(
          503,
          '<html>Checking your browser before accessing</html>',
        ),
      ]) {
        final transport = _FakeTransport(
          (_) => _htmlResponse(entry.value, statusCode: entry.key),
        );
        final result = await _service(transport)
            .fetchPage(url: 'https://93.184.216.34/');
        expect(
          result.errorCode,
          pageProbeErrorChallengeRequired,
          reason: '${entry.key}: ${entry.value}',
        );
        expect(result.status, entry.key);
      }
    });

    test('403 但无挑战特征时正常返回结构化结果', () async {
      final transport = _FakeTransport(
        (_) => _htmlResponse(
          '<html><body>Forbidden</body></html>',
          statusCode: 403,
        ),
      );
      final result = await _service(transport)
          .fetchPage(url: 'https://93.184.216.34/');
      expect(result.ok, isTrue);
      expect(result.status, 403);
      expect(result.errorCode, isNull);
    });

    test('200 页面即使含 captcha/Just a moment 字样也不判为挑战', () async {
      final transport = _FakeTransport(
        (_) => _htmlResponse(
          '<html>Just a moment... captcha</html>',
          statusCode: 200,
        ),
      );
      final result = await _service(transport)
          .fetchPage(url: 'https://93.184.216.34/');
      expect(result.ok, isTrue);
      expect(result.status, 200);
      expect(result.errorCode, isNull);
    });

    test('503 无挑战特征时不判为挑战', () async {
      final transport = _FakeTransport(
        (_) => _htmlResponse(
          '<html><body>Service Unavailable</body></html>',
          statusCode: 503,
        ),
      );
      final result = await _service(transport)
          .fetchPage(url: 'https://93.184.216.34/');
      expect(result.ok, isTrue);
      expect(result.status, 503);
      expect(result.errorCode, isNull);
    });
  });

  test('PageProbeService 默认使用 DartIoPageProbeTransport（可无参构造）', () {
    final service = PageProbeService();
    expect(service, isA<PageProbeService>());
  });

  test('HtmlAnalysis 可由 PageProbeResult.html 直接离线分析', () async {
    final transport = _FakeTransport(
      (_) => _htmlResponse(
        '<html><head><title>书库</title></head><body>'
        '<a href="/book/1">书</a></body></html>',
      ),
    );
    final result = await _service(transport)
        .fetchPage(url: 'https://93.184.216.34/');
    final analysis = const HtmlAnalyzer().analyze(
      result.html!,
      baseUrl: result.finalUrl,
    );
    expect(analysis.title, '书库');
    expect(analysis.links, <String>['https://93.184.216.34/book/1']);
  });

  group('DartIoPageProbeTransport 多地址回退', () {
    test('首个地址连接失败时回退到下一个地址', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.write('ok');
        await request.response.close();
      });
      const transport = DartIoPageProbeTransport();
      final response = await transport.send(
        PageProbeTransportRequest(
          uri: Uri.parse('http://127.0.0.1:${server.port}/'),
          method: 'GET',
          headers: const <String, String>{'User-Agent': 'page-probe-test'},
          bodyBytes: null,
          // 127.0.0.2 无监听（连接失败发生在 task.socket 上），必须回退到 127.0.0.1。
          addresses: <InternetAddress>[
            InternetAddress('127.0.0.2'),
            InternetAddress.loopbackIPv4,
          ],
          maxBytes: 1024,
          timeout: const Duration(seconds: 10),
        ),
      );
      expect(response.statusCode, 200);
      expect(utf8.decode(response.bodyBytes), 'ok');
    });
  });

  group('fetch_page 取消', () {
    test('已取消时立即返回 E_CANCELLED 且不发请求', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final result = await _service(transport).fetchPage(
        url: 'https://93.184.216.34/',
        isCancelled: () => true,
      );
      expect(result.errorCode, pageProbeErrorCancelled);
      expect(result.ok, isFalse);
      expect(transport.requests, isEmpty);
    });

    test('DNS 解析完成后取消则不发起传输', () async {
      var cancelled = false;
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      final service = _service(
        transport,
        dnsLookup: (host) async {
          cancelled = true;
          return <InternetAddress>[InternetAddress(_publicIp)];
        },
      );
      final result = await service.fetchPage(
        url: 'https://public.example/',
        isCancelled: () => cancelled,
      );
      expect(result.errorCode, pageProbeErrorCancelled);
      expect(transport.requests, isEmpty);
    });

    test('传输期间取消则不再跟随重定向', () async {
      var cancelled = false;
      final transport = _FakeTransport((request) {
        cancelled = true;
        return _htmlResponse('', statusCode: 302, location: '/next');
      });
      final result = await _service(transport).fetchPage(
        url: 'https://public.example/start',
        isCancelled: () => cancelled,
      );
      expect(result.errorCode, pageProbeErrorCancelled);
      expect(transport.requests, hasLength(1));
    });

    test('取消回调透传到传输层请求', () async {
      final transport = _FakeTransport((_) => _htmlResponse('ok'));
      var cancelled = false;
      final result = await _service(transport).fetchPage(
        url: 'https://93.184.216.34/',
        isCancelled: () => cancelled,
      );
      expect(result.ok, isTrue);
      final isCancelled = transport.requests.single.isCancelled;
      expect(isCancelled, isNotNull);
      expect(isCancelled!(), isFalse);
      cancelled = true;
      expect(isCancelled(), isTrue);
    });
  });
}
