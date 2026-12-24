import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';

import '../../core/parser/parser_test_support.dart';
import 'debug_ws_test_support.dart';

void main() {
  group('/bookSourceDebug 正常调试流程', () {
    test('搜索调试：逐行日志带耗时前缀，终态 1000 后以 1000 调试结束', () async {
      final http = FakeSourceHttpClient(wsTestRoutes());
      final services = buildWsTestServices(httpClient: http);
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(server.port!);
      client.sendJson(<String, Object?>{'key': 'abc', 'tag': wsTestSourceUrl});
      await client.waitClosed();

      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, '调试结束');
      expect(client.messages, isNotEmpty);
      for (final line in client.messages) {
        expect(
          line,
          matches(RegExp(r'^\[\+\d+ms\] ')),
          reason: '日志行应带耗时前缀: $line',
        );
      }
      final joined = client.messages.join('\n');
      expect(joined, contains('调试 key: abc'));
      expect(joined, contains('示例书籍'));
      expect(joined, contains('结果数量: 2'));

      // 中间态 10/20/30/40 与终态 1000/-1 不作为独立消息发送。
      for (final state in <String>['10', '20', '30', '40', '1000', '-1']) {
        expect(
          client.messages,
          isNot(contains(state)),
          reason: '不应发送状态 $state',
        );
      }

      expect(services.debugger.isBusy, isFalse);
      expect(http.requests, hasLength(1));
      expect(
        http.requests.single.url,
        'https://example.test/search?q=abc&page=1',
      );
    });

    test('发现调试：分类::url 形式 key', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(server.port!);
      client.sendJson(<String, Object?>{
        'key': '玄幻::https://example.test/list/{{page}}.html',
        'tag': wsTestSourceUrl,
      });
      await client.waitClosed();

      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, '调试结束');
      final joined = client.messages.join('\n');
      expect(joined, contains('开始发现: 玄幻'));
      expect(joined, contains('发现书籍'));
      expect(joined, contains('结果数量: 1'));
      expect(joined, isNot(contains('示例书籍')));
      expect(services.debugger.isBusy, isFalse);
    });

    test('错误调试（-1 终态）：发送错误日志后仍以 1000 调试结束', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      // 关键词未命中任何路由：stub 返回 404，解析失败进入 -1 终态。
      final client = await openWsClient(server.port!);
      client.sendJson(<String, Object?>{
        'key': 'no-such-keyword',
        'tag': wsTestSourceUrl,
      });
      await client.waitClosed();

      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, '调试结束');
      expect(client.messages.join('\n'), contains('调试失败'));
      expect(services.debugger.isBusy, isFalse);
    });
  });

  group('/bookSourceDebug 首消息校验与认证超时', () {
    test('缺少 key / tag 或为空白：提示后以 1000 调试结束', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final payloads = <Map<String, Object?>>[
        <String, Object?>{'key': 'abc'},
        <String, Object?>{'tag': wsTestSourceUrl},
        <String, Object?>{'key': '   ', 'tag': wsTestSourceUrl},
        <String, Object?>{'key': 'abc', 'tag': '  '},
        <String, Object?>{'key': 'abc', 'tag': null},
      ];
      for (final payload in payloads) {
        final client = await openWsClient(server.port!);
        client.sendJson(payload);
        await client.waitClosed();
        expect(client.messages, <String>['The input content cannot be empty']);
        expect(client.closeCode, WebSocketStatus.normalClosure);
        expect(client.closeReason, '调试结束');
      }
    });

    test('首消息非 JSON / 非对象：1008 认证数据格式错误', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      for (final payload in <String>['not-json', '["abc"]', '{"key":123}']) {
        final client = await openWsClient(server.port!);
        client.sendText(payload);
        await client.waitClosed();
        expect(client.messages, isEmpty);
        expect(client.closeCode, WebSocketStatus.policyViolation);
        expect(client.closeReason, '认证数据格式错误');
      }
    });

    test('首消息为二进制帧：1008 认证数据格式错误', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(server.port!);
      client.socket.add(<int>[1, 2, 3]);
      await client.waitClosed();
      expect(client.messages, isEmpty);
      expect(client.closeCode, WebSocketStatus.policyViolation);
      expect(client.closeReason, '认证数据格式错误');
    });

    test('首消息超时：1008 认证超时，不推送任何消息', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(
        services,
        authTimeout: const Duration(milliseconds: 200),
      );

      final client = await openWsClient(server.port!);
      await client.waitClosed(const Duration(seconds: 3));
      expect(client.messages, isEmpty);
      expect(client.closeCode, WebSocketStatus.policyViolation);
      expect(client.closeReason, '认证超时');
      expect(services.debugger.isBusy, isFalse);
    });

    test('书源不存在：提示后以 1000 调试结束', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(server.port!);
      client.sendJson(<String, Object?>{
        'key': 'abc',
        'tag': 'https://example.test/not-exist',
      });
      await client.waitClosed();
      expect(client.messages, <String>['书源不存在']);
      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, '调试结束');
      expect(services.debugger.isBusy, isFalse);
    });
  });

  group('/bookSourceDebug 超时、占用与断开', () {
    test('调试超时：发送超时提示日志后以 1000 调试结束并释放通道', () async {
      final gated = GatedHttpClient(FakeSourceHttpClient(wsTestRoutes()));
      final services = buildWsTestServices(
        httpClient: gated,
        debugTimeout: const Duration(seconds: 1),
      );
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(server.port!);
      client.sendJson(<String, Object?>{'key': 'abc', 'tag': wsTestSourceUrl});
      await client.waitClosed(const Duration(seconds: 5));

      final joined = client.messages.join('\n');
      expect(joined, contains('[调试超时 1s'));
      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, '调试结束');
      expect(services.debugger.isBusy, isFalse);
      gated.gate.complete();
    });

    test('通道占用：第二个会话收到占用提示并以 1000 调试结束，首个会话不受影响', () async {
      final gated = GatedHttpClient(FakeSourceHttpClient(wsTestRoutes()));
      final services = buildWsTestServices(httpClient: gated);
      addTearDown(services.close);
      final server = await startTestServer(services);

      final first = await openWsClient(server.port!);
      first.sendJson(<String, Object?>{'key': 'abc', 'tag': wsTestSourceUrl});
      await waitUntil(
        () => services.debugger.isBusy && first.messages.isNotEmpty,
        reason: '首个调试会话进入占用状态',
      );

      final second = await openWsClient(server.port!);
      second.sendJson(<String, Object?>{'key': 'abc', 'tag': wsTestSourceUrl});
      await second.waitClosed();
      expect(second.messages, <String>[debugChannelBusyMessage]);
      expect(second.closeCode, WebSocketStatus.normalClosure);
      expect(second.closeReason, '调试结束');

      // 首个会话仍占用通道并正常完成。
      expect(services.debugger.isBusy, isTrue);
      gated.gate.complete();
      await first.waitClosed();
      expect(first.closeCode, WebSocketStatus.normalClosure);
      expect(first.closeReason, '调试结束');
      expect(first.messages.join('\n'), contains('结果数量: 2'));
      expect(services.debugger.isBusy, isFalse);
    });

    test('断线中断调试并释放通道；同一 tag 重连重新开始不串旧会话', () async {
      final gated = GatedHttpClient(FakeSourceHttpClient(wsTestRoutes()));
      final services = buildWsTestServices(httpClient: gated);
      addTearDown(services.close);
      final server = await startTestServer(services);

      final first = await openWsClient(server.port!);
      first.sendJson(<String, Object?>{'key': 'abc', 'tag': wsTestSourceUrl});
      await waitUntil(
        () => services.debugger.isBusy && first.messages.isNotEmpty,
        reason: '首个调试会话开始',
      );
      // 等启动日志（书源 / 调试 key / 开始搜索）全部到达：此后流程阻塞在被
      // gate 拦住的 HTTP 请求上，直到放行前不会再有新日志。
      await waitUntil(
        () => first.messages.any((line) => line.contains('开始搜索: abc')),
        reason: '启动日志全部到达',
      );

      await first.close();
      await first.waitClosed();
      final firstLogCount = first.messages.length;
      await waitUntil(() => !services.debugger.isBusy, reason: '断线后释放调试通道');

      // 放行被中断的旧请求：旧请求确实进入 HTTP 客户端后，旧连接不应再收到任何日志。
      gated.gate.complete();
      await waitUntil(
        () => gated.inner.requests.isNotEmpty,
        reason: '放行后的旧调试请求进入 HTTP 客户端',
      );
      expect(
        gated.inner.requests.single.url,
        'https://example.test/search?q=abc&page=1',
      );
      await pumpEventQueue();
      expect(first.messages.length, firstLogCount);

      // 同一 tag 重连：使用发现 key 重新开始，只收到新会话日志。
      final second = await openWsClient(server.port!);
      second.sendJson(<String, Object?>{
        'key': '玄幻::https://example.test/list/{{page}}.html',
        'tag': wsTestSourceUrl,
      });
      await second.waitClosed();

      final joined = second.messages.join('\n');
      expect(second.closeCode, WebSocketStatus.normalClosure);
      expect(second.closeReason, '调试结束');
      expect(joined, contains('调试 key: 玄幻'));
      expect(joined, contains('发现书籍'));
      expect(joined, isNot(contains('示例书籍')));
      expect(joined, isNot(contains('调试 key: abc')));
      expect(joined, isNot(contains('开始搜索')));
      expect(services.debugger.isBusy, isFalse);
    });

    test('服务停止：以 1001 关闭活动连接并释放调试通道', () async {
      final gated = GatedHttpClient(FakeSourceHttpClient(wsTestRoutes()));
      final services = buildWsTestServices(httpClient: gated);
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(server.port!);
      client.sendJson(<String, Object?>{'key': 'abc', 'tag': wsTestSourceUrl});
      await waitUntil(
        () => services.debugger.isBusy && client.messages.isNotEmpty,
        reason: '调试开始',
      );

      await server.stop();
      await client.waitClosed();
      expect(client.closeCode, WebSocketStatus.goingAway);
      expect(client.closeReason, '服务停止');
      await waitUntil(() => !services.debugger.isBusy, reason: '服务停止后释放调试通道');
      expect(server.isRunning, isFalse);
      gated.gate.complete();
    });
  });

  group('/bookSourceDebug 日志脱敏', () {
    test('URL 中的 token / password 等敏感参数不泄露', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(server.port!);
      client.sendJson(<String, Object?>{
        'key': '--https://example.test/chap/1?token=secret123&password=pw999',
        'tag': wsTestSourceUrl,
      });
      await client.waitClosed();

      final joined = client.messages.join('\n');
      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, '调试结束');
      expect(joined, isNot(contains('secret123')));
      expect(joined, isNot(contains('pw999')));
      expect(joined, contains('token=***'));
      expect(joined, contains('password=***'));
    });
  });
}
