import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/browser/browser_bridge.dart';
import 'package:legado_cross/services/browser/browser_service.dart';

/// 固定返回公网 IP 的 DNS 解析器（测试不联网）。
Future<List<InternetAddress>> _publicDns(String host) async =>
    <InternetAddress>[InternetAddress('93.184.216.34')];

BrowserService _browser({
  BrowserPageController? controller,
  BrowserCookieSyncAdapter? cookieSync,
  BrowserHostResolver? hostResolver,
  DateTime Function()? clock,
}) {
  return BrowserService(
    controller: controller,
    cookieSync: cookieSync,
    hostResolver: hostResolver ?? _publicDns,
    clock: clock,
  );
}

Matcher _throwsBrowserCode(BrowserErrorCode code) {
  return throwsA(
    isA<BrowserException>().having((error) => error.code, 'code', code),
  );
}

class _FakeController extends BrowserPageController {
  final List<String> loadedUrls = <String>[];
  final List<String> evaluatedScripts = <String>[];
  int stopLoadingCalls = 0;
  int snapshotCalls = 0;
  int lastSnapshotMaxChars = -1;

  Completer<void>? loadGate;
  Completer<Object?>? evalGate;
  Future<void> Function(String url)? loadHandler;
  Future<Object?> Function(String js)? evalHandler;
  BrowserSnapshot snapshotValue = const BrowserSnapshot();

  @override
  Future<void> loadUrl(String url) async {
    loadedUrls.add(url);
    final handler = loadHandler;
    if (handler != null) {
      await handler(url);
      return;
    }
    final gate = loadGate;
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<Object?> evaluateJavascript(String js) async {
    evaluatedScripts.add(js);
    final handler = evalHandler;
    if (handler != null) {
      return handler(js);
    }
    final gate = evalGate;
    if (gate != null) {
      return gate.future;
    }
    return null;
  }

  @override
  Future<void> stopLoading() async {
    stopLoadingCalls++;
  }

  @override
  Future<BrowserSnapshot> snapshot({
    int maxChars = BrowserLimits.defaultMaxChars,
  }) async {
    snapshotCalls++;
    lastSnapshotMaxChars = maxChars;
    return snapshotValue;
  }
}

/// 不覆盖 snapshot，用于验证控制器抽象类的默认快照实现（SNAPSHOT_JS + 解析）。
class _JsSnapshotController extends BrowserPageController {
  final List<String> evaluatedScripts = <String>[];
  Object? result;

  @override
  Future<void> loadUrl(String url) async {}

  @override
  Future<Object?> evaluateJavascript(String js) async {
    evaluatedScripts.add(js);
    return result;
  }
}

class _RecordingCookieSync implements BrowserCookieSyncAdapter {
  _RecordingCookieSync(this.events);

  final List<String> events;
  bool failPush = false;
  bool failPull = false;

  @override
  Future<void> syncAppCookiesToWebView(String url) async {
    events.add('push:$url');
    if (failPush) throw StateError('push failed');
  }

  @override
  Future<void> syncWebViewCookiesToApp(String url) async {
    events.add('pull:$url');
    if (failPull) throw StateError('pull failed');
  }
}

void main() {
  group('validateBrowserUrl', () {
    test('允许公网 http/https 地址', () {
      for (final url in <String>[
        'https://example.com/',
        'http://example.com:8080/path?q=1#frag',
        'https://sub.example.com./path',
        'https://8.8.8.8/',
        'http://172.15.0.1/',
        'http://172.32.0.1/',
        'http://100.128.0.1/',
        'http://[2606:4700:4700::1111]/',
        'http://[2001:4860:4860::8888]/',
        'http://[2002:808:808::]/',
        // fe40::/10 不属于 fe80::/10 或 fec0::/10，不应被过度拦截。
        'http://[fe40::1]/',
        'http://[fe7f::1]/',
      ]) {
        expect(() => validateBrowserUrl(url), returnsNormally, reason: url);
      }
    });

    test('拒绝非 http(s) 协议与非法格式', () {
      for (final url in <String>[
        'file:///etc/passwd',
        'javascript:alert(1)',
        'data:text/html,hi',
        'chrome://settings',
        'devtools://devtools/bundled/inspector.html',
        'ftp://example.com/a',
        'ws://example.com/socket',
        'wss://example.com/socket',
        'about:blank',
        'mailto:a@example.com',
        'http:///path',
        'not a url',
        '',
        '   ',
        'https://example.com/a b',
        'https://example.com\\@127.0.0.1/',
      ]) {
        expect(
          () => validateBrowserUrl(url),
          throwsA(isA<BrowserInvalidUrlException>()),
          reason: url,
        );
      }
      expect(
        () => validateBrowserUrl('file:///etc/passwd'),
        throwsA(
          isA<BrowserException>().having(
            (error) => error.code,
            'code',
            BrowserErrorCode.invalidUrl,
          ),
        ),
      );
    });

    test('拒绝回环/私网/链路本地/保留地址与内网主机名', () {
      for (final url in <String>[
        'http://localhost/',
        'http://LOCALHOST:8080/',
        'http://localhost./',
        'http://a.localhost/',
        'http://printer.local/',
        'http://intranet/',
        'http://127.0.0.1/',
        'http://127.1.2.3/',
        'http://10.0.0.1/',
        'http://172.16.0.1/',
        'http://172.31.255.255/',
        'http://192.168.1.1/',
        'http://169.254.169.254/latest/meta-data/',
        'http://100.64.0.1/',
        'http://100.127.255.255/',
        'http://0.0.0.0/',
        'http://224.0.0.1/',
        'http://255.255.255.255/',
        'http://192.0.2.1/',
        'http://198.51.100.1/',
        'http://203.0.113.1/',
        'http://198.18.0.1/',
        'http://[::1]/',
        'http://[::]/',
        'http://[fc00::1]/',
        'http://[fd12:3456::1]/',
        'http://[fe80::1]/',
        'http://[febf::1]/',
        'http://[ff02::1]/',
        'http://[2001:db8::1]/',
        'http://[::ffff:127.0.0.1]/',
        'http://[::ffff:7f00:1]/',
        'http://[::ffff:a9fe:a9fe]/',
        'http://[::ffff:0:7f00:1]/',
        'http://[2002:7f00:1::]/',
        'http://[2001::1]/',
      ]) {
        expect(
          () => validateBrowserUrl(url),
          throwsA(isA<BrowserInvalidUrlException>()),
          reason: url,
        );
      }
    });

    test('拒绝非严格数字主机名写法（八进制/十六进制/短写/十进制整数）', () {
      for (final url in <String>[
        'http://2130706433/',
        'http://0x7f000001/',
        'http://0177.0.0.1/',
        'http://127.1/',
        'http://0x7f.0.0.1/',
        'http://1.2.3.4.5/',
        'http://127.0.0.256/',
      ]) {
        expect(
          () => validateBrowserUrl(url),
          throwsA(isA<BrowserInvalidUrlException>()),
          reason: url,
        );
      }
    });
  });

  group('BrowserService.open', () {
    test('校验通过后导航，非法地址抛 invalidUrl 且不触碰控制器', () async {
      final controller = _FakeController();
      final service = _browser(controller: controller);
      await service.open('https://example.com/path');
      expect(controller.loadedUrls, <String>['https://example.com/path']);
      expect(service.agentBusy, isFalse);

      await expectLater(
        service.open('file:///etc/passwd'),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
      await expectLater(
        service.open('http://127.0.0.1/'),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
      expect(controller.loadedUrls, hasLength(1));
      service.dispose();
    });

    test('未接入控制器时抛 controllerUnavailable；attach/detach 生效', () async {
      final service = _browser();
      expect(service.isAttached, isFalse);
      await expectLater(
        service.open('https://example.com/'),
        _throwsBrowserCode(BrowserErrorCode.controllerUnavailable),
      );
      final controller = _FakeController();
      service.attachController(controller);
      expect(service.isAttached, isTrue);
      await service.open('https://example.com/');
      expect(controller.loadedUrls, <String>['https://example.com/']);
      service.detachController();
      expect(service.isAttached, isFalse);
      await expectLater(
        service.open('https://example.com/'),
        _throwsBrowserCode(BrowserErrorCode.controllerUnavailable),
      );
      service.dispose();
    });

    test('控制器异常包装为 controllerFailure', () async {
      final controller = _FakeController()
        ..loadHandler = (String url) async {
          throw StateError('boom');
        };
      final service = _browser(controller: controller);
      await expectLater(
        service.open('https://example.com/'),
        throwsA(
          isA<BrowserException>()
              .having(
                (error) => error.code,
                'code',
                BrowserErrorCode.controllerFailure,
              )
              .having((error) => error.cause, 'cause', isA<StateError>()),
        ),
      );
      expect(service.agentBusy, isFalse);
      service.dispose();
    });
  });

  group('Cookie 同步接口', () {
    test('open 导航前后双向同步：App→WebView、加载、WebView→App', () async {
      final events = <String>[];
      final controller = _FakeController()
        ..loadHandler = (String url) async {
          events.add('load:$url');
        };
      final sync = _RecordingCookieSync(events);
      final service = _browser(controller: controller, cookieSync: sync);
      await service.open('https://example.com/path');
      expect(events, <String>[
        'push:https://example.com/path',
        'load:https://example.com/path',
        'pull:https://example.com/path',
      ]);
      service.dispose();
    });

    test('open 中 Cookie 同步失败不阻断导航', () async {
      final events = <String>[];
      final controller = _FakeController()
        ..loadHandler = (String url) async {
          events.add('load:$url');
        };
      final sync = _RecordingCookieSync(events)
        ..failPush = true
        ..failPull = true;
      final service = _browser(controller: controller, cookieSync: sync);
      await service.open('https://example.com/');
      expect(events, <String>[
        'push:https://example.com/',
        'load:https://example.com/',
        'pull:https://example.com/',
      ]);
      service.dispose();
    });

    test('syncCookies 显式双向同步，未接入适配器时为空操作', () async {
      final events = <String>[];
      final sync = _RecordingCookieSync(events);
      final service = _browser(cookieSync: sync);
      await service.syncCookies('https://example.com/');
      expect(events, <String>[
        'push:https://example.com/',
        'pull:https://example.com/',
      ]);
      await expectLater(
        service.syncCookies('file:///etc/passwd'),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
      service.dispose();

      final noAdapter = _browser();
      await noAdapter.syncCookies('https://example.com/');
      noAdapter.dispose();
    });
  });

  group('超时与取消', () {
    test('open 超时抛 BrowserTimeoutException 并恢复 agentBusy', () async {
      final controller = _FakeController()..loadGate = Completer<void>();
      final service = _browser(controller: controller);
      var notifications = 0;
      service.addListener(() => notifications++);
      final expectation = expectLater(
        service.open(
          'https://example.com/',
          timeout: const Duration(milliseconds: 40),
        ),
        throwsA(
          isA<BrowserTimeoutException>()
              .having((error) => error.operation, 'operation', 'open')
              .having(
                (error) => error.timeout,
                'timeout',
                const Duration(milliseconds: 40),
              ),
        ),
      );
      expect(service.agentBusy, isTrue);
      await expectation;
      expect(service.agentBusy, isFalse);
      expect(notifications, greaterThanOrEqualTo(2));
      controller.loadGate!.complete();
      service.dispose();
    });

    test('取消令牌中止在途 open 并请求停止加载', () async {
      final controller = _FakeController()..loadGate = Completer<void>();
      final service = _browser(controller: controller);
      final token = BrowserCancelToken();
      final expectation = expectLater(
        service.open('https://example.com/', cancelToken: token),
        throwsA(isA<BrowserCancelledException>()),
      );
      expect(service.agentBusy, isTrue);
      token.cancel();
      await expectation;
      expect(service.agentBusy, isFalse);
      expect(controller.stopLoadingCalls, 1);
      expect(token.isCancelled, isTrue);
      controller.loadGate!.complete();
      service.dispose();
    });

    test('已取消的令牌在调用前直接失败，不触碰控制器', () async {
      final controller = _FakeController();
      final service = _browser(controller: controller);
      final token = BrowserCancelToken()..cancel();
      await expectLater(
        service.evalJs('1 + 1', cancelToken: token),
        throwsA(isA<BrowserCancelledException>()),
      );
      expect(controller.evaluatedScripts, isEmpty);
      expect(service.agentBusy, isFalse);
      service.dispose();
    });

    test('cancelActiveOperations 只取消在途操作，不暂停 AI', () async {
      final controller = _FakeController()..loadGate = Completer<void>();
      final service = _browser(controller: controller);
      final expectation = expectLater(
        service.open('https://example.com/'),
        throwsA(isA<BrowserCancelledException>()),
      );
      service.cancelActiveOperations();
      await expectation;
      expect(service.aiPaused, isFalse);
      expect(service.agentBusy, isFalse);
      expect(controller.stopLoadingCalls, 1);
      expect(controller.loadedUrls, <String>['https://example.com/']);
      controller.loadGate!.complete();
      service.dispose();
    });

    test('超时后底层完成也不改变状态', () async {
      final controller = _FakeController()..loadGate = Completer<void>();
      final service = _browser(controller: controller);
      await expectLater(
        service.open(
          'https://example.com/',
          timeout: const Duration(milliseconds: 20),
        ),
        throwsA(isA<BrowserTimeoutException>()),
      );
      controller.loadGate!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(service.agentBusy, isFalse);
      service.dispose();
    });
  });

  group('用户接管与释放', () {
    test('takeOver 后拒绝 AI 操作，resumeAi 恢复', () async {
      final controller = _FakeController();
      final service = _browser(controller: controller);
      var notifications = 0;
      service.addListener(() => notifications++);
      service.takeOver();
      expect(service.aiPaused, isTrue);
      expect(notifications, 1);
      service.takeOver();
      expect(notifications, 1);

      await expectLater(
        service.open('https://example.com/'),
        _throwsBrowserCode(BrowserErrorCode.aiPaused),
      );
      await expectLater(
        service.snapshot(),
        _throwsBrowserCode(BrowserErrorCode.aiPaused),
      );
      await expectLater(
        service.evalJs('1 + 1'),
        _throwsBrowserCode(BrowserErrorCode.aiPaused),
      );
      expect(controller.loadedUrls, isEmpty);
      expect(controller.snapshotCalls, 0);
      expect(controller.evaluatedScripts, isEmpty);

      service.resumeAi();
      expect(service.aiPaused, isFalse);
      await service.open('https://example.com/');
      expect(controller.loadedUrls, <String>['https://example.com/']);
      service.dispose();
    });

    test('takeOver 取消在途操作、请求停止加载并恢复 agentBusy', () async {
      final controller = _FakeController()..loadGate = Completer<void>();
      final service = _browser(controller: controller);
      final expectation = expectLater(
        service.open('https://example.com/'),
        throwsA(isA<BrowserCancelledException>()),
      );
      expect(service.agentBusy, isTrue);
      service.takeOver();
      expect(service.aiPaused, isTrue);
      expect(service.agentBusy, isFalse);
      await expectation;
      expect(controller.stopLoadingCalls, greaterThanOrEqualTo(1));
      controller.loadGate!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(service.agentBusy, isFalse);
      service.dispose();
    });

    test('dispose 取消在途操作并拒绝后续调用', () async {
      final controller = _FakeController()..evalGate = Completer<Object?>();
      final service = _browser(controller: controller);
      final expectation = expectLater(
        service.evalJs('1 + 1'),
        throwsA(isA<BrowserCancelledException>()),
      );
      service.dispose();
      await expectation;
      expect(controller.stopLoadingCalls, 1);
      await expectLater(
        service.open('https://example.com/'),
        _throwsBrowserCode(BrowserErrorCode.closed),
      );
      await expectLater(
        service.snapshot(),
        _throwsBrowserCode(BrowserErrorCode.closed),
      );
      await expectLater(
        service.evalJs('1 + 1'),
        _throwsBrowserCode(BrowserErrorCode.closed),
      );
      expect(
        () => service.submitToDsh(
          kind: PendingBrowserRequestKind.ask,
          url: 'https://example.com/',
        ),
        _throwsBrowserCode(BrowserErrorCode.closed),
      );
      controller.evalGate!.complete(null);
    });
  });

  group('snapshot', () {
    test('默认 maxChars=8000，截断文本/链接/表单字段并标记 truncated', () async {
      final controller = _FakeController();
      controller.snapshotValue = BrowserSnapshot(
        url: 'https://example.com/book',
        title: '示例',
        readyState: 'complete',
        text: 'a' * 9000,
        links: List<BrowserLink>.generate(
          BrowserLimits.maxLinks + 2,
          (index) => BrowserLink(
            text: 'l$index',
            href: 'https://example.com/$index',
          ),
        ),
        forms: List<BrowserForm>.generate(
          BrowserLimits.maxForms + 1,
          (index) => BrowserForm(
            action: '/f$index',
            fields: List<BrowserFormField>.generate(
              BrowserLimits.maxFormFields + 1,
              (field) => BrowserFormField(name: 'field$field'),
            ),
          ),
        ),
      );
      final service = _browser(controller: controller);
      final snapshot = await service.snapshot();
      expect(controller.lastSnapshotMaxChars, BrowserLimits.defaultMaxChars);
      expect(snapshot.text, hasLength(8000));
      expect(snapshot.truncated, isTrue);
      expect(snapshot.links, hasLength(BrowserLimits.maxLinks));
      expect(snapshot.forms, hasLength(BrowserLimits.maxForms));
      expect(snapshot.forms.first.fields, hasLength(BrowserLimits.maxFormFields));
      expect(snapshot.url, 'https://example.com/book');
      expect(snapshot.title, '示例');
      expect(snapshot.readyState, 'complete');
      service.dispose();
    });

    test('按 rune 截断且 maxChars 收敛到上限', () async {
      final controller = _FakeController();
      controller.snapshotValue = const BrowserSnapshot(text: '😀😀😀😀');
      final service = _browser(controller: controller);
      final snapshot = await service.snapshot(maxChars: 3);
      expect(snapshot.text, '😀😀😀');
      expect(snapshot.truncated, isTrue);
      await service.snapshot(maxChars: BrowserLimits.maxSnapshotChars + 100);
      expect(controller.lastSnapshotMaxChars, BrowserLimits.maxSnapshotChars);
      await service.snapshot(maxChars: -1);
      expect(controller.lastSnapshotMaxChars, 0);
      service.dispose();
    });

    test('默认控制器实现执行 SNAPSHOT_JS、解析结果并丢弃 cookie 字段', () async {
      final controller = _JsSnapshotController()
        ..result = jsonEncode(<String, Object?>{
          'url': 'https://example.com/books',
          'title': '书单',
          'readyState': 'complete',
          'text': 'x' * 20,
          'forms': <Map<String, Object?>>[
            <String, Object?>{
              'action': '/search',
              'method': 'post',
              'fields': <Map<String, Object?>>[
                <String, Object?>{'name': 'q', 'type': 'search'},
              ],
            },
          ],
          'links': <Map<String, Object?>>[
            <String, Object?>{
              'text': '下一页',
              'href': 'https://example.com/books?page=2',
            },
          ],
          'cookies': 'sid=top-secret',
          'cookie': 'token=top-secret',
        });
      final service = _browser(controller: controller);
      final snapshot = await service.snapshot(maxChars: 5);
      expect(controller.evaluatedScripts, <String>[SNAPSHOT_JS]);
      expect(snapshot.url, 'https://example.com/books');
      expect(snapshot.title, '书单');
      expect(snapshot.readyState, 'complete');
      expect(snapshot.text, 'xxxxx');
      expect(snapshot.truncated, isTrue);
      expect(snapshot.forms.single.action, '/search');
      expect(snapshot.forms.single.method, 'post');
      expect(snapshot.forms.single.fields.single.name, 'q');
      expect(snapshot.forms.single.fields.single.type, 'search');
      expect(snapshot.links.single.text, '下一页');
      expect(snapshot.links.single.href, 'https://example.com/books?page=2');
      final serialized = jsonEncode(snapshot.toJson());
      expect(serialized.toLowerCase().contains('cookie'), isFalse);
      expect(serialized.contains('top-secret'), isFalse);
      service.dispose();
    });

    test('快照结果非法时抛 controllerFailure', () async {
      final controller = _JsSnapshotController()..result = 'not-json';
      final service = _browser(controller: controller);
      await expectLater(
        service.snapshot(),
        _throwsBrowserCode(BrowserErrorCode.controllerFailure),
      );
      service.dispose();
    });
  });

  group('evalJs', () {
    test('执行 JS、返回小结果，空脚本抛 invalidArgument', () async {
      final controller = _FakeController()
        ..evalHandler = (String js) async => 42;
      final service = _browser(controller: controller);
      expect(await service.evalJs('40 + 2'), 42);
      expect(controller.evaluatedScripts, <String>['40 + 2']);
      await expectLater(
        service.evalJs('   '),
        _throwsBrowserCode(BrowserErrorCode.invalidArgument),
      );
      expect(controller.evaluatedScripts, <String>['40 + 2']);
      service.dispose();
    });

    test('结果按 UTF-8 16KiB 截断（字符串/多字节/大对象）', () async {
      final controller = _FakeController();
      final service = _browser(controller: controller);

      controller.evalHandler = (String js) async =>
          'a' * (BrowserLimits.evalResultMaxBytes + 1000);
      final ascii = await service.evalJs('ascii');
      expect(ascii, isA<String>());
      final asciiText = ascii as String;
      expect(asciiText, hasLength(BrowserLimits.evalResultMaxBytes));

      controller.evalHandler = (String js) async => '中' * 6000;
      final chinese = await service.evalJs('chinese');
      expect(chinese, isA<String>());
      final chineseText = chinese as String;
      expect(
        utf8.encode(chineseText).length,
        lessThanOrEqualTo(BrowserLimits.evalResultMaxBytes),
      );
      expect(chineseText, hasLength(5461));
      expect(
        chineseText.runes.every((rune) => rune == '中'.runes.first),
        isTrue,
      );

      controller.evalHandler = (String js) async => <String, Object?>{
        'items': List<String>.filled(2000, 'x' * 20),
      };
      final large = await service.evalJs('large');
      expect(large, isA<String>());
      expect(
        utf8.encode(large as String).length,
        lessThanOrEqualTo(BrowserLimits.evalResultMaxBytes),
      );

      controller.evalHandler = (String js) async => <String, Object?>{'ok': true};
      expect(
        await service.evalJs('small'),
        <String, Object?>{'ok': true},
      );

      controller.evalHandler = (String js) async => null;
      expect(await service.evalJs('empty'), isNull);

      controller.evalHandler = (String js) async => true;
      expect(await service.evalJs('flag'), isTrue);

      service.dispose();
    });

    test('evalJs 支持取消令牌', () async {
      final controller = _FakeController()..evalGate = Completer<Object?>();
      final service = _browser(controller: controller);
      final token = BrowserCancelToken();
      final expectation = expectLater(
        service.evalJs('1 + 1', cancelToken: token),
        throwsA(isA<BrowserCancelledException>()),
      );
      expect(service.agentBusy, isTrue);
      token.cancel();
      await expectation;
      expect(service.agentBusy, isFalse);
      expect(controller.stopLoadingCalls, 1);
      controller.evalGate!.complete(null);
      service.dispose();
    });

    testWidgets('evalJs 超时秒数收敛到 5–15 秒并在超时后抛错', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final controller = _FakeController()..evalGate = Completer<Object?>();
      final service = _browser(controller: controller);
      final expectation = expectLater(
        service.evalJs('1 + 1', timeoutSec: 1),
        throwsA(
          isA<BrowserTimeoutException>().having(
            (error) => error.timeout,
            'timeout',
            const Duration(seconds: 5),
          ),
        ),
      );
      expect(service.agentBusy, isTrue);
      await tester.pump(const Duration(seconds: 4));
      expect(service.agentBusy, isTrue);
      await tester.pump(const Duration(seconds: 1));
      await expectation;
      expect(service.agentBusy, isFalse);
      expect(controller.evaluatedScripts, <String>['1 + 1']);
      controller.evalGate!.complete(null);
      service.dispose();
    });
  });

  group('待处理请求队列', () {
    test('队列上限 20，超过时丢弃最旧', () {
      final service = _browser(clock: () => DateTime.utc(2027, 1, 1));
      final submitted = <PendingBrowserRequest>[];
      for (var i = 0; i < BrowserLimits.maxPending + 1; i++) {
        submitted.add(
          service.submitToDsh(
            kind: PendingBrowserRequestKind.makeSource,
            url: 'https://example.com/book/$i',
            title: '书名 $i',
            text: '第 $i 页正文',
            selection: i.isEven ? '选中 $i' : null,
          ),
        );
      }
      final pending = service.listPendingRequests();
      expect(pending, hasLength(BrowserLimits.maxPending));
      expect(pending.first.id, submitted[1].id);
      expect(pending.last.id, submitted.last.id);
      expect(pending.first.url, 'https://example.com/book/1');
      expect(
        pending.last.url,
        'https://example.com/book/${BrowserLimits.maxPending}',
      );
      expect(
        submitted.map((request) => request.id).toSet(),
        hasLength(BrowserLimits.maxPending + 1),
      );
      expect(
        pending.every(
          (request) => request.status == PendingBrowserRequestStatus.pending,
        ),
        isTrue,
      );
      service.dispose();
    });

    test('listPendingRequests 返回只读副本', () {
      final service = _browser(clock: () => DateTime.utc(2027, 1, 1));
      final first = service.submitToDsh(
        kind: PendingBrowserRequestKind.ask,
        url: 'https://example.com/a',
      );
      final listed = service.listPendingRequests();
      expect(() => listed.clear(), throwsUnsupportedError);
      service.submitToDsh(
        kind: PendingBrowserRequestKind.ask,
        url: 'https://example.com/b',
      );
      expect(listed, hasLength(1));
      expect(listed.single.id, first.id);
      expect(service.listPendingRequests(), hasLength(2));
      service.dispose();
    });

    test('提交内容规范化与序号唯一', () {
      final service = _browser(clock: () => DateTime.utc(2027, 1, 1, 8));
      final request = service.submitToDsh(
        kind: PendingBrowserRequestKind.makeSource,
        url: '  https://example.com/book  ',
        title: '  我的书  ',
        text: '  正文保留原样  ',
        selection: '  选中文字  ',
      );
      expect(request.url, 'https://example.com/book');
      expect(request.title, '我的书');
      expect(request.text, '  正文保留原样  ');
      expect(request.selection, '  选中文字  ');
      expect(request.ts, DateTime.utc(2027, 1, 1, 8));
      expect(request.toJson()['kind'], 'make_source');
      expect(request.toJson()['status'], 'pending');
      final blankSelection = service.submitToDsh(
        kind: PendingBrowserRequestKind.ask,
        url: 'https://example.com/ask',
        selection: '   ',
      );
      expect(blankSelection.selection, isNull);
      expect(blankSelection.id == request.id, isFalse);
      expect(
        () => service.submitToDsh(
          kind: PendingBrowserRequestKind.ask,
          url: '   ',
        ),
        _throwsBrowserCode(BrowserErrorCode.invalidArgument),
      );
      service.dispose();
    });

    test('认领状态流转与异常', () {
      final service = _browser(clock: () => DateTime.utc(2027, 1, 1));
      final first = service.submitToDsh(
        kind: PendingBrowserRequestKind.ask,
        url: 'https://example.com/a',
      );
      final claimed = service.claimPendingRequest(first.id);
      expect(claimed.status, PendingBrowserRequestStatus.claimed);
      expect(claimed.id, first.id);
      expect(claimed.text, first.text);
      expect(first.status, PendingBrowserRequestStatus.pending);
      expect(
        service.listPendingRequests().single.status,
        PendingBrowserRequestStatus.claimed,
      );
      expect(
        () => service.claimPendingRequest(first.id),
        throwsA(isA<BrowserRequestAlreadyClaimedException>()),
      );
      expect(
        () => service.claimPendingRequest('pending-missing'),
        throwsA(isA<BrowserRequestNotFoundException>()),
      );
      service.dispose();
    });

    test('队列与认领变化会通知监听者', () {
      final service = _browser(clock: () => DateTime.utc(2027, 1, 1));
      var notifications = 0;
      service.addListener(() => notifications++);
      final request = service.submitToDsh(
        kind: PendingBrowserRequestKind.ask,
        url: 'https://example.com/a',
      );
      expect(notifications, 1);
      service.claimPendingRequest(request.id);
      expect(notifications, 2);
      service.listPendingRequests();
      expect(notifications, 2);
      service.dispose();
    });
  });

  group('validateBrowserUrlResolved（DNS 解析后逐 IP 校验）', () {
    test('域名解析到公网地址时通过', () async {
      final uri = await validateBrowserUrlResolved(
        'https://example.com/path',
        resolver: (_) async =>
            <InternetAddress>[InternetAddress('93.184.216.34')],
      );
      expect(uri.toString(), 'https://example.com/path');
    });

    test('域名解析到回环/私网/链路本地/保留地址时拒绝（含混合结果）', () async {
      for (final ip in <String>[
        '127.0.0.1',
        '10.1.2.3',
        '172.16.0.1',
        '192.168.1.1',
        '169.254.169.254',
        '::1',
        'fe80::1',
        'fc00::1',
      ]) {
        await expectLater(
          validateBrowserUrlResolved(
            'https://rebind.example/',
            resolver: (_) async => <InternetAddress>[InternetAddress(ip)],
          ),
          throwsA(isA<BrowserInvalidUrlException>()),
          reason: ip,
        );
      }
      await expectLater(
        validateBrowserUrlResolved(
          'https://mixed.example/',
          resolver: (_) async => <InternetAddress>[
            InternetAddress('93.184.216.34'),
            InternetAddress('10.0.0.5'),
          ],
        ),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
    });

    test('DNS 失败、超时或空结果一律拒绝（fail-closed）', () async {
      await expectLater(
        validateBrowserUrlResolved(
          'https://nx.example/',
          resolver: (_) async => throw const SocketException('NXDOMAIN'),
        ),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
      await expectLater(
        validateBrowserUrlResolved(
          'https://slow.example/',
          resolver: (_) => Completer<List<InternetAddress>>().future,
          timeout: const Duration(milliseconds: 20),
        ),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
      await expectLater(
        validateBrowserUrlResolved(
          'https://empty.example/',
          resolver: (_) async => <InternetAddress>[],
        ),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
    });

    test('静态校验仍然生效（非法地址不触发 DNS）', () async {
      var lookups = 0;
      await expectLater(
        validateBrowserUrlResolved(
          'file:///etc/passwd',
          resolver: (_) async {
            lookups++;
            return <InternetAddress>[InternetAddress('93.184.216.34')];
          },
        ),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
      expect(lookups, 0);
    });
  });

  group('BrowserService：DNS 校验、attachCookieSync、拒绝表与脱敏', () {
    test('DNS 解析到内网地址时 open 抛 invalidUrl 且不触碰控制器', () async {
      final controller = _FakeController();
      final service = _browser(
        controller: controller,
        hostResolver: (_) async =>
            <InternetAddress>[InternetAddress('192.168.1.10')],
      );
      await expectLater(
        service.open('https://intranet.example/'),
        throwsA(isA<BrowserInvalidUrlException>()),
      );
      expect(controller.loadedUrls, isEmpty);
      expect(service.agentBusy, isFalse);
      service.dispose();
    });

    test('attachCookieSync / detachCookieSync 对称生效', () async {
      final events = <String>[];
      final controller = _FakeController()
        ..loadHandler = (String url) async {
          events.add('load:$url');
        };
      final sync = _RecordingCookieSync(events);
      final service = _browser(controller: controller);
      await service.open('https://example.com/');
      expect(events, <String>['load:https://example.com/']);
      service.attachCookieSync(sync);
      expect(identical(service.cookieSync, sync), isTrue);
      events.clear();
      await service.open('https://example.com/');
      expect(events, <String>[
        'push:https://example.com/',
        'load:https://example.com/',
        'pull:https://example.com/',
      ]);
      service.detachCookieSync();
      expect(service.cookieSync, isNull);
      events.clear();
      await service.syncCookies('https://example.com/');
      await service.open('https://example.com/');
      expect(events, <String>['load:https://example.com/']);
      service.dispose();
    });

    test('attachCookieSync 在服务释放后抛 closed', () {
      final service = _browser();
      service.dispose();
      expect(
        () => service.attachCookieSync(_RecordingCookieSync(<String>[])),
        _throwsBrowserCode(BrowserErrorCode.closed),
      );
    });

    test('evalJs 拒绝读取 Cookie/Web Storage、网络请求与 location 写入', () async {
      final controller = _FakeController();
      final service = _browser(controller: controller);
      for (final js in <String>[
        'document.cookie',
        r'document.cookie = "a=1"',
        "document['cookie']",
        'localStorage.getItem("token")',
        'sessionStorage.setItem("k","v")',
        'fetch("https://evil.example/?c=" + document.title)',
        'fetch ("https://evil.example/")',
        'new XMLHttpRequest()',
        'new WebSocket("wss://evil.example/")',
        'navigator.sendBeacon("https://evil.example/", "data")',
        'window.open("https://evil.example/")',
        "location = 'https://evil.example/'",
        "window.location = 'https://evil.example/'",
        "location.href = 'https://evil.example/'",
        "location.assign('https://evil.example/')",
        "location.replace('https://evil.example/')",
      ]) {
        await expectLater(
          service.evalJs(js),
          _throwsBrowserCode(BrowserErrorCode.invalidArgument),
          reason: js,
        );
      }
      expect(controller.evaluatedScripts, isEmpty);
      service.dispose();
    });

    test('evalJs 只读查询照常执行', () async {
      final controller = _FakeController()
        ..evalHandler = (String js) async => 'ok';
      final service = _browser(controller: controller);
      for (final js in <String>[
        'document.title',
        'document.body.innerText',
        'Array.from(document.querySelectorAll("a")).map(a => a.getAttribute("href"))',
        '1 + 1',
      ]) {
        expect(await service.evalJs(js), 'ok', reason: js);
      }
      expect(controller.evaluatedScripts, hasLength(4));
      service.dispose();
    });

    test('submitToDsh 截断超长字段', () {
      final service = _browser(clock: () => DateTime.utc(2027, 1, 1));
      final request = service.submitToDsh(
        kind: PendingBrowserRequestKind.ask,
        url: 'https://example.com/${'a' * 4000}',
        title: '标' * 500,
        text: '正' * 5000,
        selection: '选' * 2000,
      );
      expect(
        request.url.length,
        lessThanOrEqualTo(BrowserLimits.maxPendingUrlChars),
      );
      expect(request.title, hasLength(BrowserLimits.maxPendingTitleChars));
      expect(request.text, hasLength(BrowserLimits.maxPendingTextChars));
      expect(
        request.selection,
        hasLength(BrowserLimits.maxPendingSelectionChars),
      );
      service.dispose();
    });

    test('controllerFailure 消息不回显原始 error（可能含 token）', () async {
      final controller = _FakeController()
        ..loadHandler = (String url) async {
          throw StateError('https://example.com/?token=top-secret');
        };
      final service = _browser(controller: controller);
      await expectLater(
        service.open('https://example.com/'),
        throwsA(
          isA<BrowserException>().having(
            (error) => error.message,
            'message',
            isNot(contains('top-secret')),
          ),
        ),
      );
      service.dispose();
    });

    test('open 超时也请求停止加载', () async {
      final controller = _FakeController()..loadGate = Completer<void>();
      final service = _browser(controller: controller);
      await expectLater(
        service.open(
          'https://example.com/',
          timeout: const Duration(milliseconds: 30),
        ),
        throwsA(isA<BrowserTimeoutException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.stopLoadingCalls, 1);
      controller.loadGate!.complete();
      service.dispose();
    });

    test('双层 JSON 字符串返回时默认 snapshot 解析成功（Android InAppWebView 形状）', () async {
      final controller = _JsSnapshotController()
        ..result = jsonEncode(
          jsonEncode(<String, Object?>{
            'url': 'https://example.com/books',
            'title': '双层',
            'readyState': 'complete',
            'text': 'hello',
          }),
        );
      final service = _browser(controller: controller);
      final snapshot = await service.snapshot();
      expect(snapshot.url, 'https://example.com/books');
      expect(snapshot.title, '双层');
      expect(snapshot.text, 'hello');
      service.dispose();
    });
  });
}
