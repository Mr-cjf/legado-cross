import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';

void main() {
  const base = 'https://example.com/app/page';
  const pastHttpDate = 'Thu, 01 Jan 1970 00:00:00 GMT';
  const futureHttpDate = 'Wed, 01 Jan 2031 00:00:00 GMT';

  group('Max-Age 与 Expires 优先级', () {
    test('Expires 在前、Max-Age 在后：Max-Age 生效，过期 Expires 不残留', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(base, <String>[
        'a=1; Path=/; Expires=$pastHttpDate; Max-Age=3600',
      ]);

      expect(store.length, 1);
      expect(store.getCookieHeader(base), 'a=1');
      final record = store.snapshot().single;
      expect(record.expired, isFalse);
      expect(record.isExpired(DateTime.now()), isFalse);
    });

    test('Max-Age 在前、Expires 在后：仍以 Max-Age 为准', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(base, <String>[
        'a=1; Path=/; Max-Age=3600; Expires=$pastHttpDate',
      ]);

      expect(store.length, 1);
      expect(store.getCookieHeader(base), 'a=1');
      expect(store.snapshot().single.isExpired(DateTime.now()), isFalse);
    });

    test('过去 Expires + 正 Max-Age：Cookie 存活（两种属性顺序一致）', () {
      for (final header in <String>[
        'a=1; Path=/; Expires=$pastHttpDate; Max-Age=600',
        'a=1; Path=/; Max-Age=600; Expires=$pastHttpDate',
      ]) {
        final store = InMemoryCookieStore();
        store.saveFromResponse(base, <String>[header]);
        expect(store.getCookieHeader(base), 'a=1', reason: header);
        final expires = store.snapshot().single.expires!;
        expect(
          expires.isAfter(DateTime.now().add(const Duration(minutes: 9))),
          isTrue,
          reason: header,
        );
      }
    });

    test('未来 Expires + Max-Age=0：按过期处理，不写入', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(base, <String>[
        'a=1; Path=/; Expires=$futureHttpDate; Max-Age=0',
      ]);

      expect(store.length, 0);
      expect(store.getCookieHeader(base), isNull);
    });

    test('Max-Age<=0 优先于未来 Expires：删除已有同名 Cookie', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(base, <String>['a=1; Path=/; Max-Age=3600']);
      expect(store.getCookieHeader(base), 'a=1');

      store.saveFromResponse(base, <String>[
        'a=; Path=/; Max-Age=0; Expires=$futureHttpDate',
      ]);
      expect(store.length, 0);
      expect(store.getCookieHeader(base), isNull);
    });

    test('无 Max-Age 时才用 Expires：过去时间判过期', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(base, <String>['a=1; Path=/; Expires=$pastHttpDate']);
      expect(store.length, 0);
    });

    test('无 Max-Age 时用 Expires：未来时间存活且采用该时间', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(base, <String>['a=1; Path=/; Expires=$futureHttpDate']);

      expect(store.getCookieHeader(base), 'a=1');
      final expires = store.snapshot().single.expires!;
      expect(expires.toUtc(), DateTime.utc(2031, 1, 1));
    });
  });

  group('StoredCookie 解析健壮性', () {
    Map<String, Object?> record({
      Object? name = 'n',
      Object? value = 'v',
      Object? domain = 'example.com',
      Object? path = '/',
      Object? secure = false,
      Object? expiresAt,
    }) => <String, Object?>{
      'name': name,
      'value': value,
      'domain': domain,
      'path': path,
      'secure': secure,
      'expiresAt': ?expiresAt,
    };

    test('domain 规范化为小写并去掉前导/尾点', () {
      final cookie = StoredCookie.fromJson(
        record(domain: '.EXAMPLE.CoM.'),
      );
      expect(cookie.domain, 'example.com');
    });

    test('path 不以 / 开头时按 / 处理', () {
      expect(StoredCookie.fromJson(record(path: 'app')).path, '/');
      expect(StoredCookie.fromJson(record(path: '/app/')).path, '/app/');
    });

    test('name/value 含 CR/LF 或分号时抛 FormatException', () {
      for (final bad in <String>['a\rb', 'a\nb', 'a;b']) {
        expect(
          () => StoredCookie.fromJson(record(name: bad)),
          throwsA(isA<FormatException>()),
          reason: bad,
        );
        expect(
          () => StoredCookie.fromJson(record(value: bad)),
          throwsA(isA<FormatException>()),
          reason: bad,
        );
      }
    });

    test('expiresAt 越界（超范围毫秒）抛 FormatException 而非 RangeError', () {
      expect(
        () => StoredCookie.fromJson(record(expiresAt: 9223372036854775807)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => StoredCookie.fromJson(record(expiresAt: -99999999999999)),
        throwsA(isA<FormatException>()),
      );
    });

    test('expiresAt 非 int 或字段非法抛 FormatException', () {
      expect(
        () => StoredCookie.fromJson(record(expiresAt: '123')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => StoredCookie.fromJson(record(name: 1)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => StoredCookie.fromJson(record(domain: '')),
        throwsA(isA<FormatException>()),
      );
    });

    test('会话 Cookie 序列化不含 expiresAt，且可往返解析', () {
      final session = StoredCookie(
        name: 'n',
        value: 'v',
        domain: 'example.com',
        path: '/',
        secure: true,
        expires: null,
        expired: false,
      );
      expect(session.toJson().containsKey('expiresAt'), isFalse);
      final restored = StoredCookie.fromJson(session.toJson());
      expect(restored.name, 'n');
      expect(restored.secure, isTrue);
      expect(restored.expires, isNull);
    });
  });
}
