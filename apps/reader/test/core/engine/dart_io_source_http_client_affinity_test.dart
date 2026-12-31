/// 成功 IP 亲和（DNS 缓存）测试。
///
/// 覆盖：
/// - 第二次连接优先使用上次成功 IP（排在拨号计划第一位）；
/// - 缓存 IP 不在新 dnsIps 名单时忽略，按原逻辑轮换；
/// - 首选 IP 失败时清除亲和并回退其余 IP 成功；全部失败不写缓存；
/// - 持久化：写入/重载/TTL 过期/非法或私网 IP 丢弃；
/// - 安全：缓存中的私网 IP 不会被使用，缓存只做排序不放宽校验。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';

class _FakeSocket implements Socket {
  @override
  void destroy() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeConnector {
  _FakeConnector({Set<String>? failingIps})
    : failingIps = failingIps ?? <String>{};

  final Set<String> failingIps;
  final List<String> dialed = <String>[];

  Future<ConnectionTask<Socket>> call(InternetAddress address, Uri uri) async {
    dialed.add(address.address);
    final completer = Completer<Socket>();
    Future<void>.microtask(() {
      if (failingIps.contains(address.address)) {
        completer.completeError(
          const SocketException('Connection reset by peer'),
        );
      } else {
        completer.complete(_FakeSocket());
      }
    });
    return ConnectionTask.fromSocket<Socket>(completer.future, () {});
  }
}

IpConnectionDialer _dialer({
  required List<String> ips,
  required _FakeConnector connector,
  IpAffinityCache? affinity,
  int maxAttempts = 10,
  int? Function(int max)? randomInt,
}) {
  return IpConnectionDialer(
    addresses: <InternetAddress>[for (final ip in ips) InternetAddress(ip)],
    maxAttempts: maxAttempts,
    timeout: const Duration(seconds: 30),
    clock: Stopwatch()..start(),
    wait: (_) async {},
    randomInt: randomInt ?? (_) => 0,
    connector: connector.call,
    affinity: affinity,
    onAttempt: (_) {},
    onSuccessAttempt: (_) {},
  );
}

void main() {
  const ip1 = '93.184.216.34';
  const ip2 = '93.184.216.35';
  const ip3 = '93.184.216.36';
  const ip4 = '93.184.216.37';

  group('成功 IP 亲和（内存级）', () {
    test('第二次连接优先使用上次成功 IP', () async {
      final affinity = IpAffinityCache();
      final firstConnector = _FakeConnector(failingIps: <String>{ip1});
      final first = _dialer(
        ips: <String>[ip1, ip2, ip3],
        connector: firstConnector,
        affinity: affinity,
      );
      await first.connect(Uri.parse('http://example.com/'));
      expect(firstConnector.dialed, <String>[ip1, ip2]);
      expect(affinity.preferredIp('example.com'), ip2);

      final secondConnector = _FakeConnector();
      final second = _dialer(
        ips: <String>[ip1, ip2, ip3],
        connector: secondConnector,
        affinity: affinity,
      );
      // host 规范化：大写与末尾点在连接层同样命中亲和记录。
      await second.connect(Uri.parse('http://EXAMPLE.com./'));
      expect(secondConnector.dialed, <String>[ip2]);
    });

    test('名单大于预算时缓存 IP 仍排第一，其余保持原顺序', () async {
      final affinity = IpAffinityCache();
      affinity.recordSuccess('example.com', ip4);
      final connector = _FakeConnector(failingIps: <String>{ip4});
      final dialer = _dialer(
        ips: <String>[ip1, ip2, ip3, ip4],
        connector: connector,
        affinity: affinity,
        maxAttempts: 2,
      );
      await dialer.connect(Uri.parse('http://example.com/'));
      expect(connector.dialed, <String>[ip4, ip1]);
    });

    test('缓存 IP 不在新 dnsIps 名单时忽略，按原逻辑轮换', () async {
      final affinity = IpAffinityCache();
      affinity.recordSuccess('example.com', '1.1.1.1');
      final connector = _FakeConnector();
      final dialer = _dialer(
        ips: <String>[ip1, ip2],
        connector: connector,
        affinity: affinity,
      );
      await dialer.connect(Uri.parse('http://example.com/'));
      expect(connector.dialed, <String>[ip1]);
      expect(connector.dialed, isNot(contains('1.1.1.1')));
    });

    test('名单大于预算且缓存未命中时仍按随机起点轮换', () async {
      final affinity = IpAffinityCache();
      affinity.recordSuccess('example.com', '1.1.1.1');
      final connector = _FakeConnector(failingIps: <String>{ip3, ip4});
      final dialer = _dialer(
        ips: <String>[ip1, ip2, ip3, ip4],
        connector: connector,
        affinity: affinity,
        maxAttempts: 2,
        randomInt: (_) => 2,
      );
      await expectLater(
        dialer.connect(Uri.parse('http://example.com/')),
        throwsA(isA<SocketException>()),
      );
      expect(connector.dialed, <String>[ip3, ip4]);
    });

    test('首选 IP 失败：清除亲和并回退其余 IP 成功', () async {
      final affinity = IpAffinityCache();
      affinity.recordSuccess('example.com', ip3);
      final connector = _FakeConnector(failingIps: <String>{ip3});
      int? successAttempt;
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress(ip1),
          InternetAddress(ip2),
          InternetAddress(ip3),
        ],
        maxAttempts: 10,
        timeout: const Duration(seconds: 30),
        clock: Stopwatch()..start(),
        wait: (_) async {},
        randomInt: (_) => 0,
        connector: connector.call,
        affinity: affinity,
        onAttempt: (_) {},
        onSuccessAttempt: (attempt) => successAttempt = attempt,
      );
      await dialer.connect(Uri.parse('http://example.com/'));
      expect(connector.dialed, <String>[ip3, ip1]);
      expect(successAttempt, 2);
      // 失败后回退成功，缓存更新为新的成功 IP。
      expect(affinity.preferredIp('example.com'), ip1);
    });

    test('全部失败不写缓存（已有亲和记录被清除）', () async {
      final affinity = IpAffinityCache();
      affinity.recordSuccess('example.com', ip3);
      final connector = _FakeConnector(failingIps: <String>{ip1, ip2, ip3});
      final dialer = _dialer(
        ips: <String>[ip1, ip2, ip3],
        connector: connector,
        affinity: affinity,
      );
      await expectLater(
        dialer.connect(Uri.parse('http://example.com/')),
        throwsA(isA<SocketException>()),
      );
      expect(connector.dialed, <String>[ip3, ip1, ip2]);
      expect(affinity.preferredIp('example.com'), isNull);

      final emptyAffinity = IpAffinityCache();
      final failing = _FakeConnector(failingIps: <String>{ip1, ip2});
      final dialer2 = _dialer(
        ips: <String>[ip1, ip2],
        connector: failing,
        affinity: emptyAffinity,
      );
      await expectLater(
        dialer2.connect(Uri.parse('http://example.com/')),
        throwsA(isA<SocketException>()),
      );
      expect(emptyAffinity.preferredIp('example.com'), isNull);
    });

    test('客户端接线：send 使用注入的亲和缓存并优先拨缓存 IP', () async {
      final affinity = IpAffinityCache();
      affinity.recordSuccess('example.com', ip3);
      final connector = _FakeConnector(failingIps: <String>{ip1, ip2, ip3});
      final client = DartIoSourceHttpClient(
        connector: connector.call,
        wait: (_) async {},
        affinityCache: affinity,
        maxConnectionAttempts: 2,
      );
      addTearDown(client.close);
      expect(client.ipAffinity, same(affinity));
      await expectLater(
        client.send(
          SourceRequest(
            url: 'https://example.com/',
            dnsIps: const <String>[ip1, ip2, ip3],
            timeout: const Duration(seconds: 5),
          ),
        ),
        throwsA(anything),
      );
      expect(connector.dialed, isNotEmpty);
      expect(connector.dialed.first, ip3);
    });
  });

  group('持久化与安全校验', () {
    late Directory tempDir;
    late String cachePath;
    late DateTime current;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('ip_affinity_test_');
      cachePath = '${tempDir.path}${Platform.pathSeparator}ip_affinity.v1.json';
      current = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('写入、重载并保持亲和记录', () async {
      final cache1 = IpAffinityCache(filePath: cachePath, now: () => current);
      cache1.recordSuccess('example.com', ip2);
      await cache1.flush();
      expect(File(cachePath).existsSync(), isTrue);

      final cache2 = IpAffinityCache(filePath: cachePath, now: () => current);
      expect(cache2.preferredIp('example.com'), isNull);
      await cache2.ensureLoaded();
      expect(cache2.preferredIp('example.com'), ip2);
      expect(cache2.preferredIp('EXAMPLE.com.'), ip2);
      expect(cache2.preferredIp('other.com'), isNull);
    });

    test('TTL 过期后在加载与查询时丢弃', () async {
      final cache1 = IpAffinityCache(filePath: cachePath, now: () => current);
      cache1.recordSuccess('example.com', ip2);
      await cache1.flush();

      // 29 分钟内仍有效。
      current = current.add(const Duration(minutes: 29));
      final cache2 = IpAffinityCache(filePath: cachePath, now: () => current);
      await cache2.ensureLoaded();
      expect(cache2.preferredIp('example.com'), ip2);

      // 超过 30 分钟：新实例加载时丢弃。
      current = current.add(const Duration(minutes: 2));
      final cache3 = IpAffinityCache(filePath: cachePath, now: () => current);
      await cache3.ensureLoaded();
      expect(cache3.preferredIp('example.com'), isNull);

      // 内存中的记录过期后查询同样丢弃。
      final cache4 = IpAffinityCache(now: () => current);
      cache4.recordSuccess('example.com', ip2);
      current = current.add(const Duration(minutes: 31));
      expect(cache4.preferredIp('example.com'), isNull);
    });

    test('非法 IP 与私网 IP 在加载时被丢弃，合法公网保留', () async {
      final nowMs = current.millisecondsSinceEpoch;
      File(cachePath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': 1,
          'entries': <String, Object?>{
            'bad-ip.com': <String, Object?>{'ip': 'not-an-ip', 'savedAtMs': nowMs},
            'private.com': <String, Object?>{'ip': '10.0.0.5', 'savedAtMs': nowMs},
            'loopback.com': <String, Object?>{
              'ip': '127.0.0.1',
              'savedAtMs': nowMs,
            },
            'ipv6-private.com': <String, Object?>{
              'ip': 'fc00::1',
              'savedAtMs': nowMs,
            },
            'bad-shape.com': 'oops',
            'good.com': <String, Object?>{'ip': ip1, 'savedAtMs': nowMs},
          },
        }),
      );
      final cache = IpAffinityCache(filePath: cachePath, now: () => current);
      await cache.ensureLoaded();
      expect(cache.preferredIp('bad-ip.com'), isNull);
      expect(cache.preferredIp('private.com'), isNull);
      expect(cache.preferredIp('loopback.com'), isNull);
      expect(cache.preferredIp('ipv6-private.com'), isNull);
      expect(cache.preferredIp('bad-shape.com'), isNull);
      expect(cache.preferredIp('good.com'), ip1);
    });

    test('recordSuccess 拒绝非法/私网 IP，缓存里塞私网 IP 不会被拨号使用', () async {
      final cache = IpAffinityCache(filePath: cachePath, now: () => current);
      cache.recordSuccess('example.com', '10.0.0.5');
      cache.recordSuccess('example.com', '127.0.0.1');
      cache.recordSuccess('example.com', 'not-an-ip');
      expect(cache.preferredIp('example.com'), isNull);

      // 手写文件塞入私网 IP：加载后丢弃，dialer 正常轮换公网名单。
      File(cachePath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': 1,
          'entries': <String, Object?>{
            'example.com': <String, Object?>{
              'ip': '10.0.0.5',
              'savedAtMs': current.millisecondsSinceEpoch,
            },
          },
        }),
      );
      final loaded = IpAffinityCache(filePath: cachePath, now: () => current);
      await loaded.ensureLoaded();
      expect(loaded.preferredIp('example.com'), isNull);

      final connector = _FakeConnector();
      final dialer = _dialer(
        ips: <String>[ip1, ip2],
        connector: connector,
        affinity: loaded,
      );
      await dialer.connect(Uri.parse('http://example.com/'));
      expect(connector.dialed, <String>[ip1]);
    });

    test('损坏的持久化文件不影响连接，写入失败被吞掉', () async {
      File(cachePath).writeAsStringSync('{not json');
      final cache = IpAffinityCache(filePath: cachePath, now: () => current);
      await cache.ensureLoaded();
      expect(cache.preferredIp('example.com'), isNull);

      final connector = _FakeConnector();
      final dialer = _dialer(
        ips: <String>[ip1, ip2],
        connector: connector,
        affinity: cache,
      );
      await dialer.connect(Uri.parse('http://example.com/'));
      expect(connector.dialed, <String>[ip1]);
      await cache.flush();
      expect(cache.preferredIp('example.com'), ip1);

      // 父路径不可写（把缓存路径指向目录）时写入失败不影响记录与连接。
      final blocked = IpAffinityCache(filePath: tempDir.path, now: () => current);
      blocked.recordSuccess('example.com', ip2);
      await blocked.flush();
      expect(blocked.preferredIp('example.com'), ip2);
    });
  });
}
