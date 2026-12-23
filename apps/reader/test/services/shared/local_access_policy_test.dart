import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/shared/local_access_policy.dart';

void main() {
  group('LocalAccessPolicy Host', () {
    test('严格回环主机名允许', () {
      final policy = LocalAccessPolicy();
      for (final host in <String>[
        'localhost',
        'localhost:1236',
        '127.0.0.1',
        '127.0.0.1:1236',
        '127.1.2.3:80',
        '127.0.0.0',
        '[::1]:1236',
        '[::1]',
        '::1',
        '0:0:0:0:0:0:0:1',
      ]) {
        expect(policy.allowsHost(host), isTrue, reason: host);
      }
    });

    test('前缀伪造与非严格 IP 拒绝', () {
      final policy = LocalAccessPolicy();
      for (final host in <String>[
        '127.0.0.1.evil.com',
        '127.0.0.1.evil.com:1236',
        'localhost.evil.com',
        'localhost.evil.com:1236',
        '127.0.0.1.attacker.test',
        '127.0.0.256',
        '127.0.0',
        '127.0.0.1.1',
        '128.0.0.1',
        '127.0.0.1:abc',
        '[::1]evil.com',
        'evil.test',
        '',
        '   ',
      ]) {
        expect(policy.allowsHost(host), isFalse, reason: host);
      }
      expect(policy.allowsHost(null), isFalse);
    });

    test('绑定地址、额外白名单与局域网 IPv4 保持原放行语义', () {
      final policy = LocalAccessPolicy(
        bindHost: '192.168.1.10',
        extraAllowedHosts: <String>['dev.lan'],
      );
      expect(policy.allowsHost('192.168.1.10:1236'), isTrue);
      expect(policy.allowsHost('dev.lan:1236'), isTrue);
      expect(policy.allowsHost('10.0.0.1'), isTrue);
      expect(policy.allowsHost('172.16.0.1'), isTrue);
      expect(policy.allowsHost('172.31.255.255'), isTrue);
      expect(policy.allowsHost('192.168.2.3'), isTrue);
      expect(policy.allowsHost('169.254.1.1'), isTrue);
      expect(policy.allowsHost('172.32.0.1'), isFalse);
      expect(policy.allowsHost('8.8.8.8'), isFalse);

      // 绑定 0.0.0.0 不应放行 0.0.0.0 本身。
      final wildcard = LocalAccessPolicy(bindHost: '0.0.0.0');
      expect(wildcard.allowsHost('0.0.0.0'), isFalse);
      expect(wildcard.allowsHost('127.0.0.1'), isTrue);
    });
  });

  group('LocalAccessPolicy Origin', () {
    final policy = LocalAccessPolicy(
      extraAllowedHosts: <String>['dev.lan'],
    );

    test('缺省放行，合法 http/https 回环/白名单放行', () {
      expect(policy.allowsOrigin(null), isTrue);
      expect(policy.allowsOrigin(''), isTrue);
      expect(policy.allowsOrigin('   '), isTrue);
      expect(policy.allowsOrigin('http://localhost:3000'), isTrue);
      expect(policy.allowsOrigin('https://127.0.0.1:8080'), isTrue);
      expect(policy.allowsOrigin('https://[::1]:8080'), isTrue);
      expect(policy.allowsOrigin('http://dev.lan:8080'), isTrue);
    });

    test('前缀伪造、非法协议与非 URL 拒绝', () {
      expect(policy.allowsOrigin('http://127.0.0.1.evil.com'), isFalse);
      expect(policy.allowsOrigin('http://127.0.0.1.evil.com:1236'), isFalse);
      expect(policy.allowsOrigin('http://localhost.evil.com'), isFalse);
      expect(policy.allowsOrigin('http://127.0.0.1.attacker.test'), isFalse);
      expect(policy.allowsOrigin('http://evil.test'), isFalse);
      expect(policy.allowsOrigin('file://localhost'), isFalse);
      expect(policy.allowsOrigin('ftp://localhost'), isFalse);
      expect(policy.allowsOrigin('not a url'), isFalse);
    });

    test('绑定回环地址时 Origin 不放行局域网 IPv4，白名单仍生效', () {
      expect(policy.allowsOrigin('http://192.168.1.5:8080'), isFalse);
      expect(policy.allowsOrigin('http://10.0.0.1:8080'), isFalse);
      expect(policy.allowsOrigin('http://172.16.0.1:8080'), isFalse);
      expect(policy.allowsOrigin('http://127.0.0.1:1235'), isTrue);
      expect(policy.allowsOrigin('http://localhost:1235'), isTrue);
      expect(policy.allowsOrigin('http://dev.lan:8080'), isTrue);
    });

    test('绑定 0.0.0.0 时 Origin 放行局域网 IPv4（保持原语义）', () {
      final wildcard = LocalAccessPolicy(bindHost: '0.0.0.0');
      expect(wildcard.allowsOrigin('http://192.168.1.5:8080'), isTrue);
      expect(wildcard.allowsOrigin('http://10.0.0.1:8080'), isTrue);
      expect(wildcard.allowsOrigin('http://127.0.0.1:1235'), isTrue);
      expect(wildcard.allowsOrigin('http://8.8.8.8'), isFalse);
    });

    test('Origin 头值列表：缺省放行，重复值视为非法', () {
      expect(policy.allowsOriginValues(null), isTrue);
      expect(policy.allowsOriginValues(const <String>[]), isTrue);
      expect(
        policy.allowsOriginValues(const <String>['http://127.0.0.1:1235']),
        isTrue,
      );
      expect(
        policy.allowsOriginValues(const <String>[
          'http://127.0.0.1:1235',
          'http://evil.test',
        ]),
        isFalse,
      );
      expect(
        policy.allowsOriginValues(const <String>[
          'http://127.0.0.1:1235',
          'http://127.0.0.1:1235',
        ]),
        isFalse,
      );
    });
  });

  group('LocalAccessPolicy.hostnameOf', () {
    test('去掉端口与 IPv6 方括号，非法端口后缀返回 null', () {
      expect(LocalAccessPolicy.hostnameOf('127.0.0.1:1236'), '127.0.0.1');
      expect(LocalAccessPolicy.hostnameOf('[::1]:1236'), '::1');
      expect(LocalAccessPolicy.hostnameOf('localhost'), 'localhost');
      expect(LocalAccessPolicy.hostnameOf('[::1]evil'), isNull);
      expect(LocalAccessPolicy.hostnameOf('127.0.0.1:abc'), isNull);
      expect(LocalAccessPolicy.hostnameOf(''), isNull);
    });
  });
}
