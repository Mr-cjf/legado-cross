import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/doh_resolver.dart';

Map<String, dynamic> _aRecord(String ip) => <String, dynamic>{
  'name': 'example.com.',
  'type': 1,
  'TTL': 60,
  'data': ip,
};

Map<String, dynamic> _aaaaRecord(String ip) => <String, dynamic>{
  'name': 'example.com.',
  'type': 28,
  'TTL': 60,
  'data': ip,
};

String _dohJson(List<Map<String, dynamic>> answers) => jsonEncode(
  <String, dynamic>{'Status': 0, 'Answer': answers},
);

void main() {
  group('DohResolver 默认配置', () {
    test('默认端点包含 dns.google 与 dns.alidns.com 且固定 IP 映射正确', () {
      final endpoints = DohResolver.defaultEndpoints;
      expect(endpoints.length, 2);
      expect(endpoints[0].url, 'https://dns.google/resolve');
      expect(endpoints[0].host, 'dns.google');
      expect(endpoints[0].bootstrapIp, '8.8.8.8');
      expect(endpoints[1].url, 'https://dns.alidns.com/resolve');
      expect(endpoints[1].host, 'dns.alidns.com');
      expect(endpoints[1].bootstrapIp, '223.5.5.5');
    });

    test('默认超时 4 秒、缓存 TTL 60 秒', () {
      final resolver = DohResolver();
      expect(resolver.timeout, const Duration(seconds: 4));
      expect(resolver.cacheTtl, const Duration(seconds: 60));
    });
  });

  group('DohResolver 解析', () {
    test('成功解析返回 A 记录公网 IPv4，并携带 name/type 与 Accept 头', () async {
      late Uri capturedUri;
      late Map<String, String> capturedHeaders;
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve', bootstrapIp: '8.8.8.8'),
        ],
        sender: (
          Uri uri,
          Map<String, String> headers,
          DohEndpoint endpoint,
        ) async {
          capturedUri = uri;
          capturedHeaders = headers;
          return _dohJson(<Map<String, dynamic>>[
            _aRecord('93.184.216.34'),
            _aRecord('93.184.216.35'),
          ]);
        },
      );

      final ips = await resolver.resolve('Example.COM');

      expect(ips, <String>[
        '93.184.216.34',
        '93.184.216.35',
      ]);
      expect(capturedUri.toString(), startsWith('https://dns.google/resolve?'));
      expect(capturedUri.queryParameters['name'], 'example.com');
      expect(capturedUri.queryParameters['type'], 'A');
      expect(capturedHeaders['Accept'], 'application/json');
    });

    test('A 查询响应中伪造的 AAAA 记录被忽略，只保留公网 IPv4', () async {
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          expect(uri.queryParameters['type'], 'A');
          return _dohJson(<Map<String, dynamic>>[
            _aaaaRecord('2606:4700:4700::1111'),
            _aRecord('93.184.216.34'),
          ]);
        },
      );

      expect(await resolver.resolve('example.com'), <String>['93.184.216.34']);
    });

    test('只返回 AAAA 记录（IPv6-only 域名）不在兜底范围，返回空列表', () async {
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          expect(uri.queryParameters['type'], 'A');
          return _dohJson(<Map<String, dynamic>>[
            _aaaaRecord('2606:4700:4700::1111'),
          ]);
        },
      );

      expect(await resolver.resolve('ipv6-only.example.com'), isEmpty);
    });

    test('IPv6 字面量经公网校验后直接返回，不发起 DoH 请求', () async {
      var calls = 0;
      final resolver = DohResolver(
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          calls++;
          return _dohJson(<Map<String, dynamic>>[]);
        },
      );

      expect(
        await resolver.resolve('2606:4700:4700::1111'),
        <String>[InternetAddress('2606:4700:4700::1111').address],
      );
      expect(await resolver.resolve('fe80::1'), isEmpty);
      expect(calls, 0);
    });

    test('忽略非法/非公网记录并去重', () async {
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          return _dohJson(<Map<String, dynamic>>[
            _aRecord('93.184.216.34'),
            _aRecord('93.184.216.34'),
            _aRecord('not-an-ip'),
            <String, dynamic>{'type': 5, 'data': 'cname.example.com.'},
            <String, dynamic>{'type': 1, 'data': 12345},
          ]);
        },
      );

      expect(await resolver.resolve('example.com'), <String>['93.184.216.34']);
    });

    test('字面量公网 IP 直接返回，私网字面量返回空，且不发起 DoH 请求', () async {
      var calls = 0;
      final resolver = DohResolver(
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          calls++;
          return _dohJson(<Map<String, dynamic>>[]);
        },
      );

      expect(
        await resolver.resolve('93.184.216.34'),
        <String>['93.184.216.34'],
      );
      expect(await resolver.resolve('10.0.0.1'), isEmpty);
      expect(await resolver.resolve('127.0.0.1'), isEmpty);
      expect(calls, 0);
    });

    test('空 host 返回空列表', () async {
      final resolver = DohResolver();
      expect(await resolver.resolve(''), isEmpty);
      expect(await resolver.resolve('   '), isEmpty);
    });
  });

  group('DohResolver 缓存', () {
    test('TTL 内命中缓存不重复请求，过期后重新请求', () async {
      var calls = 0;
      var current = DateTime.utc(2026, 1, 1);
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        now: () => current,
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          calls++;
          return _dohJson(<Map<String, dynamic>>[_aRecord('93.184.216.34')]);
        },
      );

      final first = await resolver.resolve('example.com');
      final second = await resolver.resolve('example.com');
      expect(first, <String>['93.184.216.34']);
      expect(second, <String>['93.184.216.34']);
      expect(calls, 1);

      current = current.add(const Duration(seconds: 59));
      await resolver.resolve('example.com');
      expect(calls, 1);

      current = current.add(const Duration(seconds: 2));
      await resolver.resolve('example.com');
      expect(calls, 2);
    });

    test('不同 host 各自缓存', () async {
      final requested = <String>[];
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          final name = uri.queryParameters['name']!;
          requested.add(name);
          return _dohJson(<Map<String, dynamic>>[
            _aRecord(name == 'a.example.com' ? '93.184.216.34' : '93.184.216.35'),
          ]);
        },
      );

      expect(await resolver.resolve('a.example.com'), <String>['93.184.216.34']);
      expect(await resolver.resolve('b.example.com'), <String>['93.184.216.35']);
      expect(await resolver.resolve('a.example.com'), <String>['93.184.216.34']);
      expect(requested, <String>['a.example.com', 'b.example.com']);
    });
  });

  group('DohResolver 端点回退与超时', () {
    test('端点抛错、返回非 JSON 或空 Answer 时回退到下一个端点', () async {
      final called = <String>[];
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
          DohEndpoint('https://dns.alidns.com/resolve'),
          DohEndpoint('https://doh.example.net/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          called.add(endpoint.host);
          switch (endpoint.host) {
            case 'dns.google':
              throw Exception('network down');
            case 'dns.alidns.com':
              return 'not-json';
            default:
              return _dohJson(<Map<String, dynamic>>[_aRecord('8.8.4.4')]);
          }
        },
      );

      expect(await resolver.resolve('example.com'), <String>['8.8.4.4']);
      expect(called, <String>[
        'dns.google',
        'dns.alidns.com',
        'doh.example.net',
      ]);
    });

    test('全部端点失败返回空列表，且空结果不缓存', () async {
      var fail = true;
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          if (fail) return _dohJson(<Map<String, dynamic>>[]);
          return _dohJson(<Map<String, dynamic>>[_aRecord('93.184.216.34')]);
        },
      );

      expect(await resolver.resolve('example.com'), isEmpty);
      fail = false;
      expect(await resolver.resolve('example.com'), <String>['93.184.216.34']);
    });

    test('端点请求超时返回空列表', () async {
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        timeout: const Duration(milliseconds: 30),
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) {
          return Completer<String>().future;
        },
      );

      final stopwatch = Stopwatch()..start();
      final ips = await resolver.resolve('example.com');
      stopwatch.stop();

      expect(ips, isEmpty);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('端点超时后回退到下一个端点', () async {
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
          DohEndpoint('https://dns.alidns.com/resolve'),
        ],
        timeout: const Duration(milliseconds: 30),
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) {
          if (endpoint.host == 'dns.google') {
            return Completer<String>().future;
          }
          return Future<String>.value(
            _dohJson(<Map<String, dynamic>>[_aRecord('223.5.5.6')]),
          );
        },
      );

      expect(await resolver.resolve('example.com'), <String>['223.5.5.6']);
    });

    test('整体预算到期后不再发起新端点请求，返回空列表', () async {
      final called = <String>[];
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
          DohEndpoint('https://dns.alidns.com/resolve'),
        ],
        timeout: const Duration(seconds: 4),
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) {
          called.add(endpoint.host);
          return Completer<String>().future;
        },
      );

      final stopwatch = Stopwatch()..start();
      final ips = await resolver.resolve(
        'example.com',
        timeout: const Duration(milliseconds: 40),
      );
      stopwatch.stop();

      expect(ips, isEmpty);
      expect(called, <String>['dns.google']);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));

      // 预算到期后等待一段时间，确认没有迟到的端点请求被发起。
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(called, <String>['dns.google']);
    });

    test('整体预算到期时强制关闭当前临时 HttpClient，且不再创建新客户端', () async {
      final clients = <_FakeHttpClient>[];
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
          DohEndpoint('https://dns.alidns.com/resolve'),
        ],
        timeout: const Duration(seconds: 4),
        clientFactory: () {
          final client = _FakeHttpClient();
          clients.add(client);
          return client;
        },
      );

      final ips = await resolver.resolve(
        'example.com',
        timeout: const Duration(milliseconds: 40),
      );

      expect(ips, isEmpty);
      expect(clients.length, 1);
      expect(clients.first.closeCalls, 1);
      expect(clients.first.lastForce, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(clients.length, 1);
    });

    test('整体预算内完成时正常返回结果', () async {
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          return _dohJson(<Map<String, dynamic>>[_aRecord('93.184.216.34')]);
        },
      );

      expect(
        await resolver.resolve(
          'example.com',
          timeout: const Duration(seconds: 1),
        ),
        <String>['93.184.216.34'],
      );
    });

    test('零预算立即返回空列表且不发起请求', () async {
      var calls = 0;
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          calls++;
          return _dohJson(<Map<String, dynamic>>[_aRecord('93.184.216.34')]);
        },
      );

      expect(
        await resolver.resolve('example.com', timeout: Duration.zero),
        isEmpty,
      );
      expect(calls, 0);
    });
  });

  group('DohResolver 非公网地址过滤', () {
    test('拒绝私网/回环/CGNAT/链路本地/文档/组播等非公网 IPv4', () async {
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          return _dohJson(<Map<String, dynamic>>[
            _aRecord('0.0.0.0'),
            _aRecord('10.1.2.3'),
            _aRecord('100.64.0.1'),
            _aRecord('127.0.0.1'),
            _aRecord('169.254.1.1'),
            _aRecord('172.16.0.1'),
            _aRecord('192.0.0.1'),
            _aRecord('192.0.2.1'),
            _aRecord('192.88.99.1'),
            _aRecord('192.168.1.1'),
            _aRecord('198.18.0.1'),
            _aRecord('198.51.100.1'),
            _aRecord('203.0.113.1'),
            _aRecord('224.0.0.1'),
            _aRecord('255.255.255.255'),
          ]);
        },
      );

      expect(await resolver.resolve('example.com'), isEmpty);
    });

    test('混合公网与非公网结果时只保留公网地址', () async {
      final resolver = DohResolver(
        endpoints: const <DohEndpoint>[
          DohEndpoint('https://dns.google/resolve'),
        ],
        sender: (Uri uri, Map<String, String> headers, DohEndpoint endpoint) async {
          return _dohJson(<Map<String, dynamic>>[
            _aRecord('10.0.0.1'),
            _aRecord('127.0.0.1'),
            _aRecord('198.18.0.1'),
            _aRecord('93.184.216.34'),
            _aRecord('93.184.216.35'),
          ]);
        },
      );

      expect(
        await resolver.resolve('example.com'),
        <String>['93.184.216.34', '93.184.216.35'],
      );
    });
  });
}

/// 永不返回响应的假 [HttpClient]，记录 [close] 调用以便断言被强制关闭。
class _FakeHttpClient implements HttpClient {
  final Completer<HttpClientRequest> _request = Completer<HttpClientRequest>();
  int closeCalls = 0;
  bool? lastForce;

  @override
  set findProxy(String Function(Uri url)? findProxy) {}

  @override
  set connectionTimeout(Duration? value) {}

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(
      Uri url,
      String? proxyHost,
      int? proxyPort,
    )?
    f,
  ) {}

  @override
  Future<HttpClientRequest> getUrl(Uri url) => _request.future;

  @override
  void close({bool force = false}) {
    closeCalls++;
    lastForce = force;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
