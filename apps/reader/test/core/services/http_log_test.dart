import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/services/services.dart';

class _FakeInnerClient implements SourceHttpClient {
  _FakeInnerClient(this.handler);

  final Future<SourceResponse> Function(SourceRequest request) handler;
  final List<SourceRequest> requests = <SourceRequest>[];
  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) {
    requests.add(request);
    return handler(request);
  }

  @override
  void close() {
    closed = true;
  }
}

void main() {
  group('HttpLogStore', () {
    test('record 记录并按新→旧列出、按 id 读取', () {
      final store = HttpLogStore();
      final first = store.record(
        method: 'get',
        url: 'https://a.test/1',
        statusCode: 200,
        durationMs: 12,
        time: DateTime(2026, 12, 23, 10, 0, 1),
      );
      final second = store.record(
        method: 'POST',
        url: 'https://a.test/2',
        statusCode: 500,
        durationMs: 34,
      );

      expect(first, isNotNull);
      expect(first!.id, 1);
      expect(first.method, 'GET');
      expect(first.statusCode, 200);
      expect(
        first.summaryLine,
        '#1 2026-12-23 10:00:01 GET https://a.test/1 -> 200 12ms',
      );
      expect(second!.id, 2);
      expect(second.method, 'POST');
      expect(store.length, 2);
      expect(store.list().map((e) => e.id).toList(), <int>[2, 1]);
      expect(store.list(limit: 1).single.id, 2);
      expect(store.list(limit: 0), isEmpty);
      expect(store.get(1)?.url, 'https://a.test/1');
      expect(store.get(99), isNull);
    });

    test('敏感 header 与 JSON body 脱敏', () {
      final store = HttpLogStore();
      final entry = store.record(
        method: 'POST',
        url: 'https://a.test/login',
        statusCode: 200,
        durationMs: 5,
        requestHeaders: <String, String>{
          'Authorization': 'Bearer secret-token',
          'Cookie': 'sid=abc',
          'X-Api-Key': 'key123',
          'Content-Type': 'application/json',
          'User-Agent': 'legado-test',
        },
        requestBody:
            '{"username":"alice","password":"p@ss","token":"tok123","ok":"keep"}',
        responseHeaders: <String, String>{
          'Set-Cookie': 'sid=xyz; Path=/',
          'Content-Type': 'application/json',
        },
        responseBody: '{"access_token":"resp-secret","name":"示例"}',
      )!;

      expect(entry.requestHeaders['Authorization'], '***');
      expect(entry.requestHeaders['Cookie'], '***');
      expect(entry.requestHeaders['X-Api-Key'], '***');
      expect(entry.requestHeaders['Content-Type'], 'application/json');
      expect(entry.requestHeaders['User-Agent'], 'legado-test');
      expect(entry.requestBody, contains('"username":"alice"'));
      expect(entry.requestBody, contains('"password":"***"'));
      expect(entry.requestBody, contains('"token":"***"'));
      expect(entry.requestBody, contains('"ok":"keep"'));
      expect(entry.requestBody, isNot(contains('p@ss')));
      expect(entry.requestBody, isNot(contains('tok123')));
      expect(entry.responseHeaders['Set-Cookie'], '***');
      expect(entry.responseBody, contains('"access_token":"***"'));
      expect(entry.responseBody, contains('"name":"示例"'));
      expect(entry.responseBody, isNot(contains('resp-secret')));

      final detail = entry.formatDetail();
      expect(detail, contains('Authorization: ***'));
      expect(detail, contains('Set-Cookie: ***'));
      expect(detail, isNot(contains('secret-token')));
    });

    test('表单形式敏感字段脱敏', () {
      final store = HttpLogStore();
      final entry = store.record(
        method: 'POST',
        url: 'https://a.test/form',
        statusCode: 200,
        durationMs: 1,
        requestBody: 'username=alice&password=p@ss&token=tok123&page=2',
      )!;
      expect(
        entry.requestBody,
        'username=alice&password=***&token=***&page=2',
      );
    });

    test('body 截断到不超过 8KiB（UTF-8 且不截断多字节字符）', () {
      final store = HttpLogStore();
      final big = '中' * 5000; // 15000 字节
      final entry = store.record(
        method: 'GET',
        url: 'https://a.test/big',
        statusCode: 200,
        durationMs: 1,
        responseBody: big,
      )!;
      final body = entry.responseBody!;
      expect(
        utf8.encode(body).length,
        lessThanOrEqualTo(HttpLogEntry.maxBodyBytes),
      );
      expect(body, contains('[已截断]'));
      expect(body.length, lessThan(big.length));
      expect(utf8.decode(utf8.encode(body)), body);

      final small = store.record(
        method: 'GET',
        url: 'https://a.test/small',
        statusCode: 200,
        durationMs: 1,
        responseBody: '小响应',
      )!;
      expect(small.responseBody, '小响应');
    });

    test('32KiB 长 token 脱敏保持线性（不触发正则回溯）', () {
      final store = HttpLogStore();
      final longAlpha = 'a' * 32768;
      final longToken = 'x' * 32768;
      // 旧实现对每个起点重扫到串尾（O(n²)），这类 32KiB 连续 token 要数秒。
      final bodies = <String>[
        longAlpha,
        longToken,
        '$longToken=1',
        '$longToken: v',
        'token=$longAlpha',
      ];
      var maxMs = 0;
      for (final body in bodies) {
        final sw = Stopwatch()..start();
        final sanitized = HttpLogSanitizer.sanitizeBody(body);
        final entry = store.record(
          method: 'POST',
          url: 'https://a.test/long',
          statusCode: 200,
          durationMs: 1,
          responseBody: body,
        );
        sw.stop();
        expect(sanitized, isNotNull);
        expect(
          utf8.encode(sanitized!).length,
          lessThanOrEqualTo(HttpLogSanitizer.maxBodyBytes),
        );
        expect(entry, isNotNull);
        expect(
          utf8.encode(entry!.responseBody!).length,
          lessThanOrEqualTo(HttpLogEntry.maxBodyBytes),
        );
        expect(
          sw.elapsedMilliseconds,
          lessThan(100),
          reason: '长 token 脱敏耗时 ${sw.elapsedMilliseconds}ms',
        );
        if (sw.elapsedMilliseconds > maxMs) maxMs = sw.elapsedMilliseconds;
      }
      // 脱敏语义不变：超长 value 整体遮罩（超预算时先截断再脱敏，带截断标记）。
      expect(HttpLogSanitizer.redactBody('token=$longAlpha'), 'token=***');
      expect(
        HttpLogSanitizer.sanitizeBody('token=${'a' * 32760}'),
        'token=***',
      );
      expect(
        HttpLogSanitizer.sanitizeBody('token=$longAlpha'),
        startsWith('token=***\n'),
      );
      // ignore: avoid_print
      print('PERF LONG_TOKEN_MAX_MS=$maxMs');
    });

    test('truncateUtf8 只编码有界前缀且返回值语义不变', () {
      const suffix = '\n…[已截断]';
      final suffixBytes = utf8.encode(suffix).length;

      // 预算内：原样返回（含多字节字符与代理对）。
      expect(HttpLogSanitizer.truncateUtf8('短文本 abc', 64), '短文本 abc');
      expect(HttpLogSanitizer.truncateUtf8('😀abc', 64), '😀abc');
      expect(HttpLogSanitizer.truncateUtf8('abc', 0), '');

      // 超预算：字节数不超预算、带截断标记、前缀是原文真前缀且不切断代理对。
      final long = '中文和 emoji 😀12' * 5000;
      for (final maxBytes in <int>[16, 32, 64, 1024, 8192]) {
        final out = HttpLogSanitizer.truncateUtf8(long, maxBytes);
        expect(out.endsWith(suffix), isTrue, reason: 'maxBytes=$maxBytes');
        final head = out.substring(0, out.length - suffix.length);
        expect(long.startsWith(head), isTrue, reason: 'maxBytes=$maxBytes');
        expect(
          utf8.encode(head).length + suffixBytes,
          lessThanOrEqualTo(maxBytes),
        );
        expect(utf8.encode(out).length, lessThanOrEqualTo(maxBytes));
        // 编码往返一致 = 没有孤立代理或 U+FFFD。
        expect(utf8.decode(utf8.encode(out)), out);
      }

      // 预算放不下截断标记时：只截断、不加标记（与旧实现一致）。
      final tiny = HttpLogSanitizer.truncateUtf8(long, 8);
      expect(utf8.encode(tiny).length, lessThanOrEqualTo(8));
      expect(long.startsWith(tiny), isTrue);
      expect(tiny.endsWith(suffix), isFalse);
    });

    test('1MB HTML body 构造耗时可接受，且截断后 ≤ 8KiB', () {
      final buffer = StringBuffer('<html><body>\n');
      var i = 0;
      while (buffer.length < 1024 * 1024) {
        buffer.write(
          '<a href="https://example.com/api/item?id=$i&token=tok$i'
          '&page=$i">条目 $i</a>\n',
        );
        i++;
      }
      buffer.write('</body></html>');
      final html = buffer.toString();

      final stopwatch = Stopwatch()..start();
      final entry = HttpLogEntry(
        id: 1,
        time: DateTime(2026, 1, 1),
        method: 'GET',
        url: 'https://example.com/page?token=tok&page=1',
        statusCode: 200,
        durationMs: 1,
        responseBody: html,
      );
      stopwatch.stop();

      // 先截断再脱敏后应远低于 500ms；阈值故意放宽，避免机器抖动 flaky。
      expect(stopwatch.elapsedMilliseconds, lessThan(500));
      final body = entry.responseBody!;
      expect(
        utf8.encode(body).length,
        lessThanOrEqualTo(HttpLogEntry.maxBodyBytes),
      );
      expect(body, contains('[已截断]'));
      expect(body, contains('token=***'));
      expect(body, isNot(contains('token=tok0')));
      expect(body, isNot(contains('token=tok1')));
      // ignore: avoid_print
      print(
        'PERF 1MB_HTML_ENTRY_MS=${stopwatch.elapsedMilliseconds} '
        'OUT_BYTES=${utf8.encode(body).length}',
      );
    });

    test('URL 查询敏感参数脱敏，摘要与详情统一使用脱敏后 URL', () {
      const rawUrl =
          'https://a.test/api?token=tok123&sign=sig456&accessKey=ak1'
          '&secretKey=sk2&ticket=tk3&session=sess4&key=keep&page=2';
      final store = HttpLogStore();
      final entry = store.record(
        method: 'GET',
        url: rawUrl,
        statusCode: 200,
        durationMs: 3,
      )!;
      const expected =
          'https://a.test/api?token=***&sign=***&accessKey=***'
          '&secretKey=***&ticket=***&session=***&key=keep&page=2';
      expect(entry.url, expected);
      expect(entry.summaryLine, contains(expected));
      expect(entry.formatDetail(), contains('url: $expected'));
      expect(entry.formatDetail(), isNot(contains('tok123')));
      expect(entry.formatDetail(), isNot(contains('sig456')));
      expect(entry.formatDetail(), contains('key=keep'));
      expect(HttpLogSanitizer.sanitizeUrl(rawUrl), expected);
    });

    test('error 字段脱敏并截断，详情不泄露敏感参数', () {
      final store = HttpLogStore();
      final entry = store.record(
        method: 'GET',
        url: 'https://a.test/fail',
        statusCode: null,
        durationMs: 1,
        error: '请求失败: https://a.test/fail?token=secret&page=1 password=pw',
      )!;
      expect(entry.error, contains('token=***'));
      expect(entry.error, contains('password=***'));
      expect(entry.error, isNot(contains('secret')));
      expect(entry.error, isNot(contains('pw')));
      expect(entry.formatDetail(), isNot(contains('secret')));
      expect(entry.formatDetail(), isNot(contains('pw')));
    });

    test('脱敏名单补充 secret_key/session_id/auth，query 参数名归一化容错', () {
      expect(
        HttpLogSanitizer.redactBody(
          '{"token":123,"secret_key":"sk","session_id":"sess",'
          '"auth":"a","page":2}',
        ),
        '{"token":"***","secret_key":"***","session_id":"***",'
        '"auth":"***","page":2}',
      );
      expect(
        HttpLogSanitizer.sanitizeUrl(
          'https://a.test/api?%74oken=abc&session_id=s1&auth=a1'
          '&%zz=1&key=keep',
        ),
        'https://a.test/api?%74oken=***&session_id=***&auth=***'
        '&%zz=1&key=keep',
      );
      expect(
        HttpLogSanitizer.sanitizeHeaders(<String, String>{
          'Auth': 'a',
          'Session_Id': 's',
          'X-Custom': 'keep',
        }),
        <String, String>{
          'Auth': '***',
          'Session_Id': '***',
          'X-Custom': 'keep',
        },
      );
    });

    test('容量上限滚动淘汰最旧记录', () {
      final store = HttpLogStore(maxEntries: 3);
      for (var i = 0; i < 5; i++) {
        store.record(
          method: 'GET',
          url: 'https://a.test/$i',
          statusCode: 200,
          durationMs: i,
        );
      }
      expect(store.length, 3);
      expect(store.list().map((e) => e.id).toList(), <int>[5, 4, 3]);
      expect(store.get(1), isNull);
      expect(store.get(2), isNull);
      expect(store.get(3), isNotNull);
      expect(store.list(limit: 2).map((e) => e.id).toList(), <int>[5, 4]);
    });

    test('recording 开关：关闭不新增，已有记录保留', () {
      final store = HttpLogStore(recording: true);
      store.record(
        method: 'GET',
        url: 'https://a.test/1',
        statusCode: 200,
        durationMs: 1,
      );
      store.recording = false;
      final skipped = store.record(
        method: 'GET',
        url: 'https://a.test/2',
        statusCode: 200,
        durationMs: 1,
      );
      expect(skipped, isNull);
      expect(store.length, 1);
      expect(store.list().single.url, 'https://a.test/1');

      store.recording = true;
      final added = store.record(
        method: 'GET',
        url: 'https://a.test/3',
        statusCode: 200,
        durationMs: 1,
      );
      expect(added, isNotNull);
      expect(store.length, 2);

      store.clear();
      expect(store.length, 0);
    });
  });

  group('LoggingSourceHttpClient', () {
    test('记录请求/响应日志并原样返回响应', () async {
      final store = HttpLogStore();
      final inner = _FakeInnerClient(
        (request) async => SourceResponse(
          url: request.url,
          statusCode: 200,
          body: '{"hello":"世界"}',
          headers: const <String, String>{
            'content-type': 'application/json',
            'set-cookie': 'sid=1',
          },
        ),
      );
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);
      final response = await client.send(
        const SourceRequest(
          url: 'https://a.test/api?token=secret',
          method: 'POST',
          headers: <String, String>{
            'Authorization': 'Bearer abc',
            'X-Custom': 'v',
          },
          body: '{"password":"pw"}',
        ),
      );

      expect(response.body, '{"hello":"世界"}');
      expect(inner.requests.single.url, 'https://a.test/api?token=secret');

      final entry = store.list().single;
      expect(entry.method, 'POST');
      expect(entry.url, 'https://a.test/api?token=***');
      expect(entry.statusCode, 200);
      expect(entry.durationMs, greaterThanOrEqualTo(0));
      expect(entry.requestHeaders['Authorization'], '***');
      expect(entry.requestHeaders['X-Custom'], 'v');
      expect(entry.requestBody, '{"password":"***"}');
      expect(entry.responseHeaders['set-cookie'], '***');
      expect(entry.responseBody, '{"hello":"世界"}');
      expect(entry.error, isNull);
    });

    test('inner 抛异常时记录错误日志并重新抛出', () async {
      final store = HttpLogStore();
      final inner = _FakeInnerClient(
        (request) async => throw StateError('网络异常'),
      );
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);

      await expectLater(
        client.send(const SourceRequest(url: 'https://a.test/fail')),
        throwsA(isA<StateError>()),
      );

      final entry = store.list().single;
      expect(entry.statusCode, isNull);
      expect(entry.error, contains('网络异常'));
      expect(entry.summaryLine, contains('ERR'));
    });

    test('inner 异常含敏感 URL 时错误日志脱敏', () async {
      final store = HttpLogStore();
      final inner = _FakeInnerClient(
        (request) async =>
            throw StateError('请求失败: https://a.test/fail?token=secret'),
      );
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);

      await expectLater(
        client.send(const SourceRequest(url: 'https://a.test/fail')),
        throwsA(isA<StateError>()),
      );

      final entry = store.list().single;
      expect(entry.error, contains('token=***'));
      expect(entry.error, isNot(contains('secret')));
      expect(entry.formatDetail(), isNot(contains('secret')));
    });

    test('recording 关闭时不记录且 close 透传', () async {
      final store = HttpLogStore(recording: false);
      final inner = _FakeInnerClient(
        (request) async => SourceResponse(
          url: request.url,
          statusCode: 200,
          body: 'ok',
        ),
      );
      final client = LoggingSourceHttpClient(inner: inner, logStore: store);

      await client.send(const SourceRequest(url: 'https://a.test/1'));
      expect(store.length, 0);

      client.close();
      expect(inner.closed, isTrue);
    });
  });
}
