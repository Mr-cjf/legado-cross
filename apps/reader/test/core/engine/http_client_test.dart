import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';

void main() {
  late HttpServer server;
  late String baseUrl;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';

    server.listen((HttpRequest req) async {
      final res = req.response;
      final path = req.uri.path;
      try {
        switch (path) {
          case '/hello':
            res.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
            res.write('你好，世界');
          case '/echo':
            final raw = await req.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
            final headers = <String, String>{};
            req.headers.forEach((name, values) {
              headers[name] = values.join(', ');
            });
            res.headers.contentType = ContentType.json;
            res.write(
              jsonEncode(<String, Object?>{
                'method': req.method,
                'headers': headers,
                'body': utf8.decode(raw, allowMalformed: true),
                'bodyBytes': raw,
              }),
            );
          case '/gbk':
            res.headers.set('content-type', 'text/html; charset=gbk');
            res.add(gbk.encode('<html><body>中文测试</body></html>'));
          case '/gbk-meta':
            res.headers.set('content-type', 'text/html');
            res.add(
              gbk.encode(
                '<html><head><meta charset="gbk"></head><body>中文测试</body></html>',
              ),
            );
          case '/latin1':
            res.headers.set('content-type', 'text/plain; charset=iso-8859-1');
            res.add(latin1.encode('café'));
          case '/set-cookie':
            res.headers.add('set-cookie', 'sid=abc; Path=/');
            res.headers.add('set-cookie', 'lang=zh; Path=/');
            res.write('ok');
          case '/redirect':
            res.statusCode = HttpStatus.found;
            res.headers.set('location', '/hello');
          case '/redirect-set-cookie':
            res.statusCode = HttpStatus.found;
            res.headers.set('location', '/echo');
            res.headers.add('set-cookie', 'hop=1; Path=/echo');
          case '/notfound':
            res.statusCode = HttpStatus.notFound;
            res.write('missing');
          case '/slow':
            await Future<void>.delayed(const Duration(seconds: 2));
            res.write('late');
          case '/bytes':
            res.headers.contentType = ContentType.binary;
            res.add(<int>[0, 1, 2, 255]);
          default:
            res.statusCode = HttpStatus.notFound;
            res.write('unknown');
        }
      } catch (e) {
        res.statusCode = HttpStatus.internalServerError;
        res.write('server error: $e');
      } finally {
        await res.close();
      }
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  group('DartIoSourceHttpClient 基础', () {
    test('GET 文本响应、响应头与耗时', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(SourceRequest(url: '$baseUrl/hello'));
      expect(res.statusCode, 200);
      expect(res.isSuccess, isTrue);
      expect(res.body, '你好，世界');
      expect(res.charset, 'utf-8');
      expect(res.contentType, contains('text/plain'));
      expect(res.header('Content-Type'), contains('text/plain'));
      expect(res.header('content-type'), contains('text/plain'));
      expect(res.header('x-missing'), isNull);
      expect(res.bodyBytes, isNotNull);
      expect(res.url, '$baseUrl/hello');
      expect(res.duration, greaterThanOrEqualTo(Duration.zero));
    });

    test('请求头透传与 POST 文本请求体', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(
        SourceRequest(
          url: '$baseUrl/echo',
          method: 'POST',
          headers: const <String, String>{
            'X-Test': 'v1',
            'User-Agent': 'legado-test/1.0',
          },
          body: 'a=1&b=中文',
        ),
      );
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final headers = json['headers'] as Map<String, dynamic>;
      expect(json['method'], 'POST');
      expect(headers['x-test'], 'v1');
      expect(headers['user-agent'], 'legado-test/1.0');
      expect(json['body'], 'a=1&b=中文');
      expect(res.header('content-type'), contains('application/json'));
    });

    test('POST 二进制请求体与二进制响应', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(
        SourceRequest(
          url: '$baseUrl/echo',
          method: 'POST',
          bodyBytes: const <int>[1, 2, 3],
        ),
      );
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      expect(json['bodyBytes'], <int>[1, 2, 3]);

      final bin = await client.send(SourceRequest(url: '$baseUrl/bytes'));
      expect(bin.statusCode, 200);
      expect(bin.bodyBytes, Uint8List.fromList(<int>[0, 1, 2, 255]));
    });

    test('404 响应非成功状态', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(SourceRequest(url: '$baseUrl/notfound'));
      expect(res.statusCode, 404);
      expect(res.isSuccess, isFalse);
      expect(res.body, 'missing');
    });
  });

  group('字符集解码', () {
    test('按响应头 charset 解码 GBK', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(SourceRequest(url: '$baseUrl/gbk'));
      expect(res.charset, 'gbk');
      expect(res.body, '<html><body>中文测试</body></html>');
    });

    test('无响应头 charset 时按 meta 检测 GBK', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(SourceRequest(url: '$baseUrl/gbk-meta'));
      expect(res.charset, 'gbk');
      expect(res.body, contains('中文测试'));
    });

    test('请求显式 charset 优先于响应头', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(
        SourceRequest(url: '$baseUrl/latin1', charset: 'utf-8'),
      );
      // 用 utf-8 解码 latin1 字节会产生替换字符，但 charset 应为显式指定的 utf-8
      expect(res.charset, 'utf-8');
      expect(res.body, isNot('café'));

      final latin = await client.send(SourceRequest(url: '$baseUrl/latin1'));
      expect(latin.charset, 'iso-8859-1');
      expect(latin.body, 'café');
    });
  });

  group('Cookie', () {
    test('收集 Set-Cookie 并自动回传 Cookie 头', () async {
      final store = InMemoryCookieStore();
      final client = DartIoSourceHttpClient(cookieStore: store);
      addTearDown(client.close);

      final res = await client.send(SourceRequest(url: '$baseUrl/set-cookie'));
      expect(res.statusCode, 200);
      expect(res.setCookieHeaders, <String>['sid=abc; Path=/', 'lang=zh; Path=/']);
      expect(store.getCookieHeader('$baseUrl/any'), 'sid=abc; lang=zh');

      final echo = await client.send(SourceRequest(url: '$baseUrl/echo'));
      final headers = (jsonDecode(echo.body) as Map<String, dynamic>)['headers']
          as Map<String, dynamic>;
      expect(headers['cookie'], 'sid=abc; lang=zh');
    });

    test('enabledCookieJar=true 保存响应 Set-Cookie 并随后回传', () async {
      final store = InMemoryCookieStore();
      final client = DartIoSourceHttpClient(cookieStore: store);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(url: '$baseUrl/set-cookie', enabledCookieJar: true),
      );
      expect(res.statusCode, 200);
      expect(res.setCookieHeaders, <String>['sid=abc; Path=/', 'lang=zh; Path=/']);
      expect(store.getCookieHeader('$baseUrl/any'), 'sid=abc; lang=zh');

      final echo = await client.send(
        SourceRequest(url: '$baseUrl/echo', enabledCookieJar: true),
      );
      final headers = (jsonDecode(echo.body) as Map<String, dynamic>)['headers']
          as Map<String, dynamic>;
      expect(headers['cookie'], 'sid=abc; lang=zh');
    });

    test('enabledCookieJar=false 不保存新 Set-Cookie，但仍发送已有 Cookie', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('$baseUrl/', <String>['a=1; Path=/']);
      final client = DartIoSourceHttpClient(cookieStore: store);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(url: '$baseUrl/set-cookie', enabledCookieJar: false),
      );
      expect(res.statusCode, 200);
      // 响应中的 Set-Cookie 仍原样返回，仅不写入 CookieStore。
      expect(res.setCookieHeaders, <String>['sid=abc; Path=/', 'lang=zh; Path=/']);
      expect(store.getCookieHeader('$baseUrl/any'), 'a=1');

      final echo = await client.send(
        SourceRequest(url: '$baseUrl/echo', enabledCookieJar: false),
      );
      final headers = (jsonDecode(echo.body) as Map<String, dynamic>)['headers']
          as Map<String, dynamic>;
      expect(headers['cookie'], 'a=1');
    });

    test('enabledCookieJar=false 时手动 Cookie 头仍与 CookieStore 合并', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('$baseUrl/', <String>['a=1; Path=/']);
      final client = DartIoSourceHttpClient(cookieStore: store);
      addTearDown(client.close);

      final echo = await client.send(
        SourceRequest(
          url: '$baseUrl/echo',
          headers: const <String, String>{'Cookie': 'manual=2'},
          enabledCookieJar: false,
        ),
      );
      final headers = (jsonDecode(echo.body) as Map<String, dynamic>)['headers']
          as Map<String, dynamic>;
      expect(headers['cookie'], 'manual=2; a=1');
    });

    test('重定向逐跳读取已有 Cookie，true 时保存每跳 Set-Cookie', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('$baseUrl/', <String>['base=0; Path=/']);
      final client = DartIoSourceHttpClient(cookieStore: store);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(
          url: '$baseUrl/redirect-set-cookie',
          enabledCookieJar: true,
        ),
      );
      expect(res.url, '$baseUrl/echo');
      expect(res.setCookieHeaders, <String>['hop=1; Path=/echo']);
      final headers = (jsonDecode(res.body) as Map<String, dynamic>)['headers']
          as Map<String, dynamic>;
      expect(headers['cookie'], 'hop=1; base=0');
      expect(store.getCookieHeader('$baseUrl/echo'), 'hop=1; base=0');
    });

    test('重定向逐跳仍读取已有 Cookie，false 时不保存每跳 Set-Cookie', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('$baseUrl/', <String>['base=0; Path=/']);
      final client = DartIoSourceHttpClient(cookieStore: store);
      addTearDown(client.close);

      final res = await client.send(
        SourceRequest(
          url: '$baseUrl/redirect-set-cookie',
          enabledCookieJar: false,
        ),
      );
      expect(res.url, '$baseUrl/echo');
      expect(res.setCookieHeaders, <String>['hop=1; Path=/echo']);
      final headers = (jsonDecode(res.body) as Map<String, dynamic>)['headers']
          as Map<String, dynamic>;
      expect(headers['cookie'], 'base=0');
      expect(store.getCookieHeader('$baseUrl/echo'), 'base=0');
    });

    test('默认 enabledCookieJar 为 true 以兼容旧构造器', () {
      expect(const SourceRequest(url: 'https://example.test').enabledCookieJar, isTrue);
    });

    test('手动 Cookie 头与 CookieStore 合并', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('$baseUrl/', <String>['a=1; Path=/']);
      final client = DartIoSourceHttpClient(cookieStore: store);
      addTearDown(client.close);

      final echo = await client.send(
        SourceRequest(
          url: '$baseUrl/echo',
          headers: const <String, String>{'Cookie': 'manual=2'},
        ),
      );
      final headers = (jsonDecode(echo.body) as Map<String, dynamic>)['headers']
          as Map<String, dynamic>;
      expect(headers['cookie'], 'manual=2; a=1');
    });
  });

  group('重定向', () {
    test('followRedirects=true 跟随并返回最终 URL', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(SourceRequest(url: '$baseUrl/redirect'));
      expect(res.statusCode, 200);
      expect(res.body, '你好，世界');
      expect(res.url, '$baseUrl/hello');
    });

    test('followRedirects=false 返回 302 与 location 头', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      final res = await client.send(
        SourceRequest(url: '$baseUrl/redirect', followRedirects: false),
      );
      expect(res.statusCode, 302);
      expect(res.isSuccess, isFalse);
      expect(res.header('location'), '/hello');
      expect(res.url, '$baseUrl/redirect');
    });
  });

  group('超时', () {
    test('超时抛出 TimeoutException', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      await expectLater(
        client.send(
          SourceRequest(
            url: '$baseUrl/slow',
            timeout: const Duration(milliseconds: 200),
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('超时异常文案不含查询参数', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      try {
        await client.send(
          SourceRequest(
            url: '$baseUrl/slow?token=secret',
            timeout: const Duration(milliseconds: 200),
          ),
        );
        fail('预期抛出 TimeoutException');
      } on TimeoutException catch (error) {
        final text = error.toString();
        expect(text, contains('/slow'));
        expect(text, isNot(contains('token')));
        expect(text, isNot(contains('secret')));
      }
    });
  });

  group('默认 User-Agent', () {
    Future<Map<String, dynamic>> echoHeaders(
      DartIoSourceHttpClient client, {
      Map<String, String>? headers,
    }) async {
      addTearDown(client.close);
      final res = await client.send(
        SourceRequest(
          url: '$baseUrl/echo',
          headers: headers ?? const <String, String>{},
        ),
      );
      expect(res.statusCode, 200);
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      return json['headers'] as Map<String, dynamic>;
    }

    test('注入的 defaultUserAgent 生效', () async {
      final headers = await echoHeaders(
        DartIoSourceHttpClient(defaultUserAgent: 'legado-cross-test/1.0'),
      );
      expect(headers['user-agent'], 'legado-cross-test/1.0');
    });

    test('未注入时补默认 UA，值等于 defaultUserAgentValue', () async {
      expect(DartIoSourceHttpClient.defaultUserAgentValue, isNotEmpty);
      final headers = await echoHeaders(DartIoSourceHttpClient());
      expect(
        headers['user-agent'],
        DartIoSourceHttpClient.defaultUserAgentValue,
      );
    });

    test('书源显式小写 user-agent 不被默认值覆盖', () async {
      final headers = await echoHeaders(
        DartIoSourceHttpClient(),
        headers: const <String, String>{'user-agent': 'src/2.0'},
      );
      expect(headers['user-agent'], 'src/2.0');
    });

    test('defaultUserAgent: null 时不补默认 UA', () async {
      final headers = await echoHeaders(
        DartIoSourceHttpClient(defaultUserAgent: null),
      );
      expect(
        headers['user-agent'],
        isNot(DartIoSourceHttpClient.defaultUserAgentValue),
      );
    });
  });

  group('InMemoryCookieStore', () {
    test('Domain 子域匹配与默认主机匹配', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(
        'http://www.example.com/',
        <String>['a=1; Domain=example.com; Path=/'],
      );
      expect(store.getCookieHeader('http://sub.example.com/x'), 'a=1');
      expect(store.getCookieHeader('http://example.com/'), 'a=1');
      expect(store.getCookieHeader('http://other.com/'), isNull);
      expect(store.getCookieHeader('not a url'), isNull);
    });

    test('Path 匹配', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(
        'http://example.com/app/page',
        <String>['a=1; Path=/app'],
      );
      expect(store.getCookieHeader('http://example.com/app/x'), 'a=1');
      expect(store.getCookieHeader('http://example.com/app'), 'a=1');
      expect(store.getCookieHeader('http://example.com/application'), isNull);
      expect(store.getCookieHeader('http://example.com/'), isNull);
    });

    test('Secure 仅 https 发送', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(
        'https://example.com/',
        <String>['s=1; Secure; Path=/'],
      );
      expect(store.getCookieHeader('https://example.com/'), 's=1');
      expect(store.getCookieHeader('http://example.com/'), isNull);
    });

    test('过期 Cookie 不发送且 Max-Age=0 删除已有', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse('http://example.com/', <String>['a=1; Path=/']);
      expect(store.getCookieHeader('http://example.com/'), 'a=1');

      store.saveFromResponse(
        'http://example.com/',
        <String>['a=; Max-Age=0; Path=/'],
      );
      expect(store.getCookieHeader('http://example.com/'), isNull);

      store.saveFromResponse(
        'http://example.com/',
        <String>['b=2; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/'],
      );
      expect(store.getCookieHeader('http://example.com/'), isNull);
    });

    test('长路径优先排序', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(
        'http://example.com/',
        <String>['root=1; Path=/', 'deep=2; Path=/app'],
      );
      expect(store.getCookieHeader('http://example.com/app/x'), 'deep=2; root=1');
    });

    test('clear 清除指定主机全部 Cookie', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse(
        'http://example.com/',
        <String>['a=1; Path=/', 'b=2; Path=/app'],
      );
      store.saveFromResponse('http://other.com/', <String>['c=3; Path=/']);
      store.clear('http://example.com/');
      expect(store.getCookieHeader('http://example.com/'), isNull);
      expect(store.getCookieHeader('http://example.com/app'), isNull);
      expect(store.getCookieHeader('http://other.com/'), 'c=3');
      expect(store.length, 1);
    });

    test('非法 Set-Cookie 行被忽略', () {
      final store = InMemoryCookieStore();
      store.saveFromResponse('http://example.com/', <String>['noequals', '=bad', '']);
      expect(store.length, 0);
      expect(store.getCookieHeader('http://example.com/'), isNull);
    });
  });
}
