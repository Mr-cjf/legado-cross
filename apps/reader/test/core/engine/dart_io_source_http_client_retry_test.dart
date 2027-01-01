/// 多 IP 轮换连接与退避重试测试（优化④：TLS reset 观测与重试/退避可控）。
///
/// 覆盖：
/// - `dnsIps` 与 `dnsIp`/`proxy` 互斥、空名单与非法 IP 明确拒绝；
/// - 连接层按名单顺序轮换：IP1 握手 reset、IP2 reset、IP3 成功 → 断言拨号
///   顺序、失败连接被销毁、成功轮次为 3、统计记录完整；
/// - 全部失败时尝试次数不超过预算；
/// - 退避 100ms×2^n、封顶 1s、±20% 抖动（注入假 wait 与固定随机源）；
/// - 名单大于预算时按注入随机源轮转起点；
/// - 取消/截止时间后不再继续拨号；
/// - 桥接层不再固定 DNS IP：dnsIp/dnsIps 均为空，DNS 结果不拦截请求。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/engine/js_http_bridge.dart';

/// 可控的假 socket：记录是否被销毁，并可承载真实的 HTTP 响应字节。
class _FakeSocket implements Socket {
  _FakeSocket(this.responseBytes);

  final List<int> responseBytes;
  bool destroyed = false;

  @override
  void destroy() {
    destroyed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 确定性假时钟：由测试显式推进，消除真实耗时抖动造成的偶发失败。
class _FakeStopwatch implements Stopwatch {
  Duration _elapsed = Duration.zero;
  bool _running = false;

  /// 显式推进已流逝时间（模拟退避/拨号耗时）。
  void advance(Duration delta) {
    _elapsed += delta;
  }

  @override
  Duration get elapsed => _elapsed;

  @override
  int get elapsedMicroseconds => _elapsed.inMicroseconds;

  @override
  int get elapsedMilliseconds => _elapsed.inMilliseconds;

  @override
  int get elapsedTicks => _elapsed.inMicroseconds;

  @override
  int get frequency => Duration.microsecondsPerSecond;

  @override
  bool get isRunning => _running;

  @override
  void reset() {
    _elapsed = Duration.zero;
  }

  @override
  void start() {
    _running = true;
  }

  @override
  void stop() {
    _running = false;
  }
}

/// 假连接工厂：按 IP 决定成功/失败，并记录每次拨号。
class _FakeConnector {
  _FakeConnector({required this.failingIps});

  final Set<String> failingIps;
  final List<int> responseBytes = const <int>[];
  final List<String> dialed = <String>[];
  final List<_FakeSocket> created = <_FakeSocket>[];

  Future<ConnectionTask<Socket>> call(InternetAddress address, Uri uri) async {
    dialed.add(address.address);
    final fail = failingIps.contains(address.address);
    final completer = Completer<Socket>();
    final socket = _FakeSocket(responseBytes);
    created.add(socket);
    Future<void>.microtask(() {
      if (fail) {
        // 模拟 TLS 握手失败：底层连接已建立但必须立即销毁。
        socket.destroy();
        completer.completeError(
          const SocketException('Connection reset by peer'),
        );
      } else {
        completer.complete(socket);
      }
    });
    return ConnectionTask.fromSocket<Socket>(completer.future, () {
      cancelled++;
    });
  }

  int cancelled = 0;
}

void main() {
  group('dnsIps 参数校验', () {
    test('dnsIp 与 dnsIps 互斥', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      await expectLater(
        client.send(
          SourceRequest(
            url: 'https://example.com/',
            dnsIp: '93.184.216.34',
            dnsIps: const <String>['93.184.216.34'],
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('proxy 与 dnsIps 互斥', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      await expectLater(
        client.send(
          SourceRequest(
            url: 'https://example.com/',
            proxy: 'http://127.0.0.1:8080',
            dnsIps: const <String>['93.184.216.34'],
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('空名单与非法 IP 明确拒绝', () async {
      final client = DartIoSourceHttpClient();
      addTearDown(client.close);
      await expectLater(
        client.send(
          SourceRequest(url: 'https://example.com/', dnsIps: const <String>[]),
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        client.send(
          SourceRequest(
            url: 'https://example.com/',
            dnsIps: const <String>['not-an-ip'],
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('copyWith 保留 dnsIps', () {
      const request = SourceRequest(
        url: 'https://example.com/',
        dnsIps: <String>['93.184.216.34'],
      );
      expect(request.copyWith(url: 'https://example.com/b').dnsIps, <String>[
        '93.184.216.34',
      ]);
    });
  });

  group('IpConnectionDialer 轮换与预算', () {
    test('IP1 reset、IP2 reset、IP3 成功：顺序、销毁与成功轮次', () async {
      final connector = _FakeConnector(
        failingIps: <String>{'93.184.216.34', '93.184.216.35'},
      );
      final attempts = <ConnectionAttemptRecord>[];
      int? successAttempt;
      final waits = <Duration>[];
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress('93.184.216.34'),
          InternetAddress('93.184.216.35'),
          InternetAddress('93.184.216.36'),
        ],
        maxAttempts: 10,
        timeout: const Duration(seconds: 30),
        clock: Stopwatch()..start(),
        wait: (d) async => waits.add(d),
        randomInt: (_) => 0,
        connector: connector.call,
        onAttempt: attempts.add,
        onSuccessAttempt: (attempt) => successAttempt = attempt,
      );

      final task = await dialer.connect(Uri.parse('http://example.com/'));
      final socket = await task.socket;

      expect(connector.dialed, <String>[
        '93.184.216.34',
        '93.184.216.35',
        '93.184.216.36',
      ]);
      expect(successAttempt, 3);
      expect(attempts.map((a) => a.succeeded).toList(), <bool>[
        false,
        false,
        true,
      ]);
      expect(attempts.map((a) => a.errorKind).toList(), <String?>[
        'connection_reset',
        'connection_reset',
        null,
      ]);
      // 失败的两个连接必须被销毁，成功的保留。
      expect(connector.created[0].destroyed, isTrue);
      expect(connector.created[1].destroyed, isTrue);
      expect(connector.created[2].destroyed, isFalse);
      // 失败尝试取消其连接任务。
      expect(connector.cancelled, 2);
      expect(socket, same(connector.created[2]));
      // 两次退避，且都在 80ms..120ms / 160ms..240ms 区间内（±20% 抖动）。
      expect(waits, hasLength(2));
      expect(
        waits[0].inMilliseconds,
        inInclusiveRange(80, 120),
      );
      expect(
        waits[1].inMilliseconds,
        inInclusiveRange(160, 240),
      );
    });

    test('全部失败时尝试次数不超过预算', () async {
      final connector = _FakeConnector(
        failingIps: <String>{
          '93.184.216.34',
          '93.184.216.35',
          '93.184.216.36',
          '93.184.216.37',
        },
      );
      final attempts = <ConnectionAttemptRecord>[];
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress('93.184.216.34'),
          InternetAddress('93.184.216.35'),
          InternetAddress('93.184.216.36'),
          InternetAddress('93.184.216.37'),
        ],
        maxAttempts: 2,
        timeout: const Duration(seconds: 30),
        clock: Stopwatch()..start(),
        wait: (_) async {},
        randomInt: (_) => 0,
        connector: connector.call,
        onAttempt: attempts.add,
        onSuccessAttempt: (_) {},
      );

      await expectLater(
        dialer.connect(Uri.parse('http://example.com/')),
        throwsA(isA<SocketException>()),
      );
      expect(connector.dialed, hasLength(2));
      expect(attempts, hasLength(2));
    });

    test('名单大于预算时按注入随机源轮转起点', () async {
      final connector = _FakeConnector(
        failingIps: <String>{
          '93.184.216.34',
          '93.184.216.35',
          '93.184.216.36',
          '93.184.216.37',
        },
      );
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress('93.184.216.34'),
          InternetAddress('93.184.216.35'),
          InternetAddress('93.184.216.36'),
          InternetAddress('93.184.216.37'),
        ],
        maxAttempts: 2,
        timeout: const Duration(seconds: 30),
        clock: Stopwatch()..start(),
        wait: (_) async {},
        randomInt: (_) => 2,
        connector: connector.call,
        onAttempt: (_) {},
        onSuccessAttempt: (_) {},
      );

      await expectLater(
        dialer.connect(Uri.parse('http://example.com/')),
        throwsA(isA<SocketException>()),
      );
      expect(connector.dialed, <String>['93.184.216.36', '93.184.216.37']);
    });

    test('退避按 100ms×2^n 增长并封顶 1s', () {
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[InternetAddress('93.184.216.34')],
        maxAttempts: 10,
        timeout: const Duration(seconds: 30),
        clock: Stopwatch()..start(),
        wait: (_) async {},
        // 固定取中位抖动（span 的一半）→ 回到 100% 基准值。
        randomInt: (max) => (max - 1) ~/ 2,
        connector: _FakeConnector(failingIps: <String>{}).call,
        onAttempt: (_) {},
        onSuccessAttempt: (_) {},
      );

      expect(dialer.backoffFor(0).inMilliseconds, closeTo(100, 2));
      expect(dialer.backoffFor(1).inMilliseconds, closeTo(200, 2));
      expect(dialer.backoffFor(2).inMilliseconds, closeTo(400, 2));
      expect(dialer.backoffFor(3).inMilliseconds, closeTo(800, 2));
      // 第 4 次起封顶 1s（含 ±20% 抖动仍在 800..1200）。
      expect(
        dialer.backoffFor(4).inMilliseconds,
        inInclusiveRange(800, 1200),
      );
      expect(
        dialer.backoffFor(9).inMilliseconds,
        inInclusiveRange(800, 1200),
      );
    });

    test('截止时间耗尽后不再继续拨号', () async {
      final connector = _FakeConnector(
        failingIps: <String>{'93.184.216.34', '93.184.216.35'},
      );
      final attempts = <ConnectionAttemptRecord>[];
      // 注入确定性假时钟：避免真实耗时抖动让首个 IP 尚未拨号就被判超时。
      final clock = _FakeStopwatch()..start();
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress('93.184.216.34'),
          InternetAddress('93.184.216.35'),
          InternetAddress('93.184.216.36'),
        ],
        maxAttempts: 10,
        timeout: const Duration(milliseconds: 100),
        clock: clock,
        wait: (d) async {
          // 模拟退避等待期间预算耗尽：把假时钟推进到截止时间之后。
          clock.advance(const Duration(milliseconds: 200));
        },
        randomInt: (_) => 0,
        connector: connector.call,
        onAttempt: attempts.add,
        onSuccessAttempt: (_) {},
      );

      await expectLater(
        dialer.connect(Uri.parse('http://example.com/')),
        throwsA(anything),
      );
      // 只拨了第一个 IP，退避后已超时，不再尝试后续 IP。
      expect(connector.dialed, <String>['93.184.216.34']);
      expect(attempts, hasLength(1));
    });

    test('取消后不再继续拨号', () async {
      final connector = _FakeConnector(
        failingIps: <String>{'93.184.216.34'},
      );
      late IpConnectionDialer dialer;
      dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress('93.184.216.34'),
          InternetAddress('93.184.216.35'),
        ],
        maxAttempts: 10,
        timeout: const Duration(seconds: 30),
        clock: Stopwatch()..start(),
        wait: (_) async {
          // 退避等待期间取消。
          dialer.cancel();
        },
        randomInt: (_) => 0,
        connector: connector.call,
        onAttempt: (_) {},
        onSuccessAttempt: (_) {},
      );

      await expectLater(
        dialer.connect(Uri.parse('http://example.com/')),
        throwsA(anything),
      );
      expect(connector.dialed, <String>['93.184.216.34']);
    });
  });

  group('客户端统计与桥接层不固定 IP', () {
    test('统计记录每次尝试的 IP/耗时/错误类别与成功轮次', () async {
      // 直接构造拨号器并注入客户端统计回调，验证统计字段完整。
      final connector = _FakeConnector(
        failingIps: <String>{'93.184.216.34', '93.184.216.35'},
      );
      final records = <ConnectionAttemptRecord>[];
      int? successAttempt;
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress('93.184.216.34'),
          InternetAddress('93.184.216.35'),
          InternetAddress('93.184.216.36'),
        ],
        maxAttempts: 10,
        timeout: const Duration(seconds: 30),
        clock: Stopwatch()..start(),
        wait: (_) async {},
        randomInt: (_) => 0,
        connector: connector.call,
        onAttempt: records.add,
        onSuccessAttempt: (attempt) => successAttempt = attempt,
      );

      await dialer.connect(Uri.parse('http://example.com/'));
      expect(records, hasLength(3));
      expect(records[0].address, '93.184.216.34');
      expect(records[0].attempt, 1);
      expect(records[0].duration, greaterThanOrEqualTo(Duration.zero));
      expect(records[0].errorKind, 'connection_reset');
      expect(records[2].succeeded, isTrue);
      expect(records[2].attempt, 3);
      expect(successAttempt, 3);
    });

    test('桥接层不调用注入解析器：私网结果不拦截且不固定 IP', () async {
      var calls = 0;
      final http = _RecordingHttpClient();
      final bridge = JsHttpBridge.forClient(
        client: http,
        baseUri: Uri.parse('https://example.com'),
        sourceKey: 'test-source',
        hostResolver: (_) async {
          calls++;
          return <String>['93.184.216.34', '10.0.0.5'];
        },
      );

      expect(
        await bridge.bridgeFor('ajax')(<Object?>['https://example.com/a']),
        'ok',
      );
      // 桥不保存也不调用注入的解析器（不 pin、不预校验）。
      expect(calls, 0);
      expect(http.requests, hasLength(1));
      expect(http.requests.single.url, 'https://example.com/a');
      expect(http.requests.single.dnsIp, isNull);
      expect(http.requests.single.dnsIps, isNull);
    });

    test('桥接层不 pin DNS：解析器不被调用且不下发 dnsIps', () async {
      var calls = 0;
      final http = _RecordingHttpClient(
        response: const SourceResponse(url: '', statusCode: 200, body: 'ok'),
      );
      final bridge = JsHttpBridge.forClient(
        client: http,
        baseUri: Uri.parse('https://example.com'),
        sourceKey: 'test-source',
        hostResolver: (_) async {
          calls++;
          return <String>[
            '93.184.216.34',
            '93.184.216.34',
            '2606:2800:220:1:248:1893:25c8:1946',
            '93.184.216.35',
          ];
        },
      );

      expect(await bridge.bridgeFor('ajax')(<Object?>['https://example.com/a']), 'ok');
      expect(calls, 0);
      final request = http.requests.single;
      expect(request.dnsIp, isNull);
      expect(request.dnsIps, isNull);
    });

    test('桥接层只有单个公网地址时也不调用解析器且不写入 dnsIp', () async {
      var calls = 0;
      final http = _RecordingHttpClient(
        response: const SourceResponse(url: '', statusCode: 200, body: 'ok'),
      );
      final bridge = JsHttpBridge.forClient(
        client: http,
        baseUri: Uri.parse('https://example.com'),
        sourceKey: 'test-source',
        hostResolver: (_) async {
          calls++;
          return <String>['93.184.216.34'];
        },
      );

      expect(await bridge.bridgeFor('ajax')(<Object?>['https://example.com/a']), 'ok');
      expect(calls, 0);
      expect(http.requests.single.dnsIp, isNull);
      expect(http.requests.single.dnsIps, isNull);
    });
  });

  group('单 IP 尝试限时（黑洞 IP 不耗尽总预算）', () {
    test('首 IP 永不完成、次 IP 可用：按单 IP 超时切换并成功', () async {
      final connector = _BlackholeConnector(
        hangingIps: <String>{'93.184.216.34'},
      );
      final attempts = <ConnectionAttemptRecord>[];
      int? successAttempt;
      final stopwatch = Stopwatch()..start();
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress('93.184.216.34'),
          InternetAddress('93.184.216.35'),
        ],
        maxAttempts: 10,
        timeout: const Duration(seconds: 30),
        attemptTimeout: const Duration(milliseconds: 50),
        clock: stopwatch,
        wait: (_) async {},
        randomInt: (_) => 0,
        connector: connector.call,
        onAttempt: attempts.add,
        onSuccessAttempt: (attempt) => successAttempt = attempt,
      );

      final task = await dialer.connect(Uri.parse('https://example.com/'));
      final socket = await task.socket;

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(connector.dialed, <String>['93.184.216.34', '93.184.216.35']);
      expect(successAttempt, 2);
      expect(attempts.map((a) => a.errorKind).toList(), <String?>[
        'timeout',
        null,
      ]);
      expect(socket, same(connector.availableSockets.last));
      // 超时的首 IP 连接任务被取消；迟到 socket 完成时立即销毁。
      expect(connector.cancelled, 1);
      connector.completePending();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(connector.hangingSockets.single.destroyed, isTrue);
    });

    test('全部 IP 黑洞：在总预算内以 TimeoutException 失败且尝试记为 timeout', () async {
      final connector = _BlackholeConnector(
        hangingIps: <String>{'93.184.216.34', '93.184.216.35'},
      );
      final attempts = <ConnectionAttemptRecord>[];
      final stopwatch = Stopwatch()..start();
      final dialer = IpConnectionDialer(
        addresses: <InternetAddress>[
          InternetAddress('93.184.216.34'),
          InternetAddress('93.184.216.35'),
        ],
        maxAttempts: 10,
        timeout: const Duration(milliseconds: 300),
        attemptTimeout: const Duration(milliseconds: 40),
        clock: stopwatch,
        wait: (_) async {},
        randomInt: (_) => 0,
        connector: connector.call,
        onAttempt: attempts.add,
        onSuccessAttempt: (_) {},
      );

      await expectLater(
        dialer.connect(Uri.parse('https://example.com/')),
        throwsA(isA<TimeoutException>()),
      );
      expect(stopwatch.elapsed, lessThan(const Duration(milliseconds: 300)));
      expect(attempts, hasLength(2));
      expect(
        attempts.every((a) => !a.succeeded && a.errorKind == 'timeout'),
        isTrue,
      );
      expect(connector.cancelled, 2);
    });

    test('客户端 send：全黑洞 IP 在总预算内以 TimeoutException 失败', () async {
      final connector = _BlackholeConnector(
        hangingIps: <String>{'93.184.216.34', '93.184.216.35'},
      );
      final client = DartIoSourceHttpClient(
        connector: connector.call,
        wait: (_) async {},
        attemptTimeout: const Duration(milliseconds: 40),
      );
      addTearDown(client.close);
      final stopwatch = Stopwatch()..start();

      await expectLater(
        client.send(
          SourceRequest(
            url: 'https://example.com/',
            dnsIps: const <String>['93.184.216.34', '93.184.216.35'],
            timeout: const Duration(milliseconds: 300),
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(client.lastAttempts, isNotEmpty);
      expect(
        client.lastAttempts.every((a) => a.errorKind == 'timeout'),
        isTrue,
      );
    });
  });
}

/// 黑洞连接工厂：`hangingIps` 内的 IP 永不完成，其余 IP 立即返回可用 socket。
class _BlackholeConnector {
  _BlackholeConnector({Set<String>? hangingIps})
    : hangingIps = hangingIps ?? <String>{};

  final Set<String> hangingIps;
  final List<String> dialed = <String>[];
  final List<Completer<Socket>> pending = <Completer<Socket>>[];
  final List<_FakeSocket> hangingSockets = <_FakeSocket>[];
  final List<_FakeSocket> availableSockets = <_FakeSocket>[];
  int cancelled = 0;

  Future<ConnectionTask<Socket>> call(InternetAddress address, Uri uri) async {
    dialed.add(address.address);
    if (!hangingIps.contains(address.address)) {
      final socket = _FakeSocket(const <int>[]);
      availableSockets.add(socket);
      return ConnectionTask.fromSocket<Socket>(
        Future<Socket>.value(socket),
        () {},
      );
    }
    final completer = Completer<Socket>();
    final socket = _FakeSocket(const <int>[]);
    pending.add(completer);
    hangingSockets.add(socket);
    return ConnectionTask.fromSocket<Socket>(completer.future, () {
      cancelled++;
    });
  }

  /// 让所有挂起的黑洞连接迟到完成（用于验证晚到 socket 被销毁）。
  void completePending() {
    for (var i = 0; i < pending.length; i++) {
      if (!pending[i].isCompleted) pending[i].complete(hangingSockets[i]);
    }
  }
}

/// 记录请求的假客户端。
class _RecordingHttpClient implements SourceHttpClient {
  _RecordingHttpClient({this.response});

  final SourceResponse? response;
  final List<SourceRequest> requests = <SourceRequest>[];

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requests.add(request);
    final fixed = response;
    if (fixed != null) {
      return SourceResponse(
        url: request.url,
        statusCode: fixed.statusCode,
        body: fixed.body,
      );
    }
    return SourceResponse(url: request.url, statusCode: 200, body: 'ok');
  }

  @override
  void close() {}
}
