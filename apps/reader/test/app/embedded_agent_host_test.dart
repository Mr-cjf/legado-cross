import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';

/// 轻量 fake 内部宿主：不启动进程，只记录调用并手动推事件。
class _FakeInnerHost implements AgentHost {
  _FakeInnerHost({this.startError, this.startGate});

  final AgentHostException? startError;
  final Completer<void>? startGate;
  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();
  final List<String> calls = <String>[];
  ResolvedAgentLaunchConfig? lastConfig;
  AgentHostState _state = AgentHostState.stopped;
  bool closed = false;

  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentCapabilities get capabilities => AgentCapabilities.sdkProfile;

  @override
  AgentHostState get state => _state;

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async {
    calls.add('start');
    lastConfig = config;
    final gate = startGate;
    if (gate != null) await gate.future;
    final error = startError;
    if (error != null) {
      _state = AgentHostState.stopped;
      throw error;
    }
    _state = AgentHostState.ready;
    final info = _startInfo();
    emit(AgentHostStarted(info, at: DateTime.utc(2026, 12, 23, 10)));
    return info;
  }

  @override
  Future<HostStartInfo> stopAndRestart() async {
    calls.add('stopAndRestart');
    _state = AgentHostState.ready;
    return _startInfo();
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() async {
    calls.add('listSessions');
    return <AgentSessionSummary>[_summary('s1')];
  }

  @override
  Future<SessionOpenResult> newSession() async {
    calls.add('newSession');
    return SessionOpenResult(
      session: _summary('s1'),
      contextState: AgentSessionContextState.active,
      resumed: false,
    );
  }

  @override
  Future<SessionOpenResult> openSession(String sessionId) async {
    calls.add('openSession:$sessionId');
    return SessionOpenResult(
      session: _summary(sessionId),
      contextState: AgentSessionContextState.active,
      resumed: true,
    );
  }

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async {
    calls.add('prompt:$sessionId:$text');
    return PromptReceipt(
      sessionId: sessionId,
      kind: PromptKind.prompt,
      messageId: 'm1',
      acceptedAt: DateTime.utc(2026, 12, 23, 10),
    );
  }

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision decision,
  ) async {
    calls.add('respondApproval:${requestId.value}:${decision.wireValue}');
  }

  @override
  Future<void> answerQuestion(
    RpcRequestId requestId,
    QuestionAnswer answer,
  ) async {
    calls.add('answerQuestion:${requestId.value}');
  }

  @override
  Future<void> close() async {
    calls.add('close');
    closed = true;
    final wasActive =
        _state == AgentHostState.ready || _state == AgentHostState.starting;
    _state = AgentHostState.closed;
    if (wasActive) {
      emit(
        AgentHostExited(
          at: DateTime.utc(2026, 12, 23, 10, 1),
          exitCode: 0,
          expected: true,
        ),
      );
    }
  }

  void emit(AgentHostEvent event) {
    if (_events.isClosed) return;
    _events.add(event);
  }

  Future<void> disposeStream() async {
    if (!_events.isClosed) await _events.close();
  }
}

const ResolvedRuntime _runtime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '0.3.0',
  verification: AgentRuntimeVerification.verified,
);

ResolvedAgentLaunchConfig _launchConfig({String? apiKey = 'sk-test'}) {
  return buildResolvedAgentLaunchConfig(
    runtime: _runtime,
    model: const AgentModelConfig(),
    apiKey: apiKey,
    dshHome: r'C:\fake\dsh_home',
    workingDirectory: r'C:\fake\workspace',
    patchesDirectory: r'C:\fake\patches',
    mcpEndpoint: 'http://127.0.0.1:1236/mcp',
    mcpToken: 'mcp-token',
  );
}

HostStartInfo _startInfo() => HostStartInfo(
  process: const AgentHostProcessInfo(
    processId: 4321,
    executablePath: r'C:\fake\runtime\dsh.exe',
    source: AgentRuntimeSource.downloaded,
    spawnViaShell: false,
    runtimeVersion: '0.3.0',
  ),
  serverName: 'fake-dsh',
  serverVersion: '0.3.0',
  capabilities: AgentCapabilities.sdkProfile,
  startedAt: DateTime.utc(2026, 12, 23, 10),
  initializeElapsed: const Duration(milliseconds: 10),
);

AgentSessionSummary _summary(String id) => AgentSessionSummary(
  id: id,
  title: '会话 $id',
  createdAt: DateTime.utc(2026, 12, 23, 10),
  updatedAt: DateTime.utc(2026, 12, 23, 10),
  runtimeVersion: '0.3.0',
  model: 'deepseek-v4-flash',
  contextState: AgentSessionContextState.active,
  draftRefs: const <String>[],
  lastStatus: AgentSessionLastStatus.idle,
);

void main() {
  late EmbeddedAgentHost host;
  late List<_FakeInnerHost> inners;
  Object? nextStartError;
  Completer<void>? nextStartGate;

  _FakeInnerHost buildInner() {
    final error = nextStartError;
    nextStartError = null;
    final gate = nextStartGate;
    nextStartGate = null;
    final inner = _FakeInnerHost(
      startError: error is AgentHostException ? error : null,
      startGate: gate,
    );
    inners.add(inner);
    return inner;
  }

  void setUpHost() {
    inners = <_FakeInnerHost>[];
    nextStartError = null;
    nextStartGate = null;
    host = EmbeddedAgentHost(hostFactory: buildInner);
    addTearDown(() async {
      for (final inner in inners) {
        await inner.disposeStream();
      }
    });
  }

  setUp(setUpHost);

  Future<AgentHostException> expectHostError(Future<void> Function() action) async {
    try {
      await action();
    } on AgentHostException catch (error) {
      return error;
    }
    fail('应抛出 AgentHostException');
  }

  test('无内部实例：stopped / none / events 可用，交互方法抛 hostNotStarted', () async {
    expect(host.state, AgentHostState.stopped);
    expect(host.capabilities, AgentCapabilities.none);
    expect(host.events, isA<Stream<AgentHostEvent>>());

    final events = <AgentHostEvent>[];
    final sub = host.events.listen(events.add);
    addTearDown(sub.cancel);

    for (final action in <Future<void> Function()>[
      () => host.listSessions(),
      () => host.newSession(),
      () => host.openSession('s1'),
      () => host.prompt('s1', '你好'),
      () => host.respondApproval(
        RpcRequestId.fromWire(1),
        ApprovalDecision.allowedOnce,
      ),
      () => host.answerQuestion(
        RpcRequestId.fromWire(2),
        const QuestionAnswer(cancelled: true),
      ),
      () => host.stopAndRestart(),
    ]) {
      final error = await expectHostError(action);
      expect(error.code, AgentHostErrorCode.hostNotStarted);
    }
    expect(events, isEmpty);
  });

  test('start 后 ready：能力来自内部实例，交互委托到内部实例', () async {
    final info = await host.start(_launchConfig());
    expect(info.serverName, 'fake-dsh');
    expect(host.state, AgentHostState.ready);
    expect(host.capabilities, AgentCapabilities.sdkProfile);
    expect(inners.single.lastConfig, _launchConfig());

    expect((await host.listSessions()).single.id, 's1');
    final opened = await host.openSession('s9');
    expect(opened.session.id, 's9');
    expect(opened.resumed, isTrue);
    final receipt = await host.prompt('s1', '找书');
    expect(receipt.sessionId, 's1');
    await host.respondApproval(RpcRequestId.fromWire(3), ApprovalDecision.rejected);
    await host.answerQuestion(RpcRequestId.fromWire(4), const QuestionAnswer());
    await host.stopAndRestart();

    expect(inners.single.calls, <String>[
      'start',
      'listSessions',
      'openSession:s9',
      'prompt:s1:找书',
      'respondApproval:3:rejected',
      'answerQuestion:4',
      'stopAndRestart',
    ]);
  });

  test('事件从内部实例转发（订阅只建立一次）', () async {
    final events = <AgentHostEvent>[];
    final sub = host.events.listen(events.add);
    addTearDown(sub.cancel);

    await host.start(_launchConfig());
    final inner = inners.single;
    inner.emit(
      SessionStatusChanged(
        at: DateTime.utc(2026, 12, 23, 10, 2),
        sessionId: 's1',
        status: SessionStatus.idle,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(events, hasLength(2));
    expect(events[0], isA<AgentHostStarted>());
    expect(events[1], isA<SessionStatusChanged>());
  });

  test('restartWithConfig：旧实例 expected exit + 新实例 started，事件流不换订阅', () async {
    final events = <AgentHostEvent>[];
    final sub = host.events.listen(events.add);
    addTearDown(sub.cancel);

    await host.start(_launchConfig(apiKey: 'sk-old'));
    final first = inners.single;
    final newConfig = _launchConfig(apiKey: 'sk-new');
    final info = await host.restartWithConfig(newConfig);

    expect(info.serverName, 'fake-dsh');
    expect(inners, hasLength(2));
    final second = inners[1];
    expect(first.closed, isTrue);
    expect(first.calls, <String>['start', 'close']);
    expect(second.lastConfig, newConfig);
    expect(host.state, AgentHostState.ready);

    await Future<void>.delayed(Duration.zero);
    final exits = events.whereType<AgentHostExited>().toList();
    final starts = events.whereType<AgentHostStarted>().toList();
    expect(exits, hasLength(1));
    expect(exits.single.expected, isTrue);
    expect(starts, hasLength(2));

    // 旧实例不再转发事件。
    first.emit(
      SessionStatusChanged(
        at: DateTime.utc(2026, 12, 23, 10, 3),
        sessionId: 'old',
        status: SessionStatus.idle,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(events.whereType<SessionStatusChanged>(), isEmpty);

    // 新实例事件与交互正常。
    second.emit(
      SessionStatusChanged(
        at: DateTime.utc(2026, 12, 23, 10, 4),
        sessionId: 's1',
        status: SessionStatus.running,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(events.whereType<SessionStatusChanged>(), hasLength(1));
    await host.prompt('s1', '新配置');
    expect(second.calls, contains('prompt:s1:新配置'));
  });

  test('stop 后不终态可再次 start；旧实例收到 close 并转发退出事件', () async {
    final events = <AgentHostEvent>[];
    final sub = host.events.listen(events.add);
    addTearDown(sub.cancel);

    await host.start(_launchConfig());
    await host.stop();
    await Future<void>.delayed(Duration.zero);

    expect(host.state, AgentHostState.stopped);
    expect(host.capabilities, AgentCapabilities.none);
    expect(inners.single.closed, isTrue);
    expect(events.whereType<AgentHostExited>().single.expected, isTrue);
    final error = await expectHostError(() => host.listSessions());
    expect(error.code, AgentHostErrorCode.hostNotStarted);

    // 再次 start 创建新实例。
    await host.start(_launchConfig());
    expect(inners, hasLength(2));
    expect(host.state, AgentHostState.ready);
    await host.stop();
    expect(host.state, AgentHostState.stopped);
  });

  test('stop 幂等：无内部实例时不抛错', () async {
    await host.stop();
    await host.stop();
    expect(host.state, AgentHostState.stopped);
    expect(inners, isEmpty);
  });

  test('start 失败：异常透传且复位为 stopped，后续可重试成功', () async {
    nextStartError = AgentHostException(
      AgentHostErrorCode.unknown,
      '模拟启动失败',
    );
    final error = await expectHostError(() => host.start(_launchConfig()));
    expect(error.code, AgentHostErrorCode.unknown);
    expect(host.state, AgentHostState.stopped);
    expect(inners, hasLength(1));
    expect(inners.single.closed, isTrue);

    // 失败后可重试。
    await host.start(_launchConfig());
    expect(host.state, AgentHostState.ready);
    expect(inners, hasLength(2));
  });

  test('并发 start/restart 串行执行：最终仅最后一个实例存活', () async {
    final first = host.start(_launchConfig(apiKey: 'sk-1'));
    final second = host.restartWithConfig(_launchConfig(apiKey: 'sk-2'));
    await Future.wait(<Future<Object?>>[first, second]);

    expect(inners, hasLength(2));
    expect(host.state, AgentHostState.ready);
    // 两个实例最终只有最后一个未关闭（第一个在 restart 时被关闭）。
    expect(inners[0].closed, isTrue);
    expect(inners[1].closed, isFalse);
    await host.prompt('s1', 'hi');
    expect(inners.last.calls, contains('prompt:s1:hi'));
  });

  test('stopAndRestart 经串行队列：在途 start 未结束时不会并发触碰内部实例', () async {
    final gate = Completer<void>();
    nextStartGate = gate;
    final starting = host.start(_launchConfig());
    await pumpEventQueue();
    expect(inners, hasLength(1));
    expect(inners.single.calls, <String>['start']);

    final restarting = host.stopAndRestart();
    await pumpEventQueue();
    expect(
      inners.single.calls,
      isNot(contains('stopAndRestart')),
      reason: 'restart 必须排在在途 start 之后',
    );

    gate.complete();
    await starting;
    final info = await restarting;
    expect(info.serverName, 'fake-dsh');
    expect(inners.single.calls, contains('stopAndRestart'));
    expect(inners.single.calls.indexOf('stopAndRestart'), 1);
  });

  test('start 卡在 initialize 时 close 在 closeGrace 内完成，退出不被拖死', () async {
    host = EmbeddedAgentHost(
      hostFactory: buildInner,
      closeGrace: const Duration(milliseconds: 80),
    );
    final gate = Completer<void>();
    nextStartGate = gate;
    final starting = host.start(_launchConfig());
    await pumpEventQueue();
    expect(inners, hasLength(1));
    expect(inners.single.calls, <String>['start']);

    final startFailed = expectLater(
      starting,
      throwsA(
        isA<AgentHostException>().having(
          (error) => error.code,
          'code',
          AgentHostErrorCode.hostClosed,
        ),
      ),
    );

    final stopwatch = Stopwatch()..start();
    await host.close().timeout(const Duration(seconds: 2));
    stopwatch.stop();

    expect(host.state, AgentHostState.closed);
    expect(stopwatch.elapsedMilliseconds, lessThan(900));

    gate.complete();
    await startFailed;
    expect(inners.single.closed, isTrue);
  });

  test('close 幂等：终态 closed、事件流关闭、内部实例被关闭、后续调用抛 hostClosed', () async {
    await host.start(_launchConfig());
    final events = <AgentHostEvent>[];
    final sub = host.events.listen(events.add);
    var done = false;
    sub.onDone(() => done = true);
    addTearDown(sub.cancel);

    final firstClose = host.close();
    final secondClose = host.close();
    expect(identical(firstClose, secondClose), isTrue);
    await Future.wait(<Future<void>>[firstClose, secondClose]);
    await Future<void>.delayed(Duration.zero);

    expect(host.state, AgentHostState.closed);
    expect(inners.single.closed, isTrue);
    expect(events.whereType<AgentHostExited>(), hasLength(1));
    expect(done, isTrue);

    // 重复 close 不抛错。
    await host.close();
    expect(host.state, AgentHostState.closed);

    for (final action in <Future<void> Function()>[
      () => host.start(_launchConfig()),
      () => host.startForConfig(_launchConfig()),
      () => host.restartWithConfig(_launchConfig()),
      () => host.stop(),
      () => host.listSessions(),
      () => host.newSession(),
      () => host.prompt('s1', 'hi'),
      () => host.stopAndRestart(),
    ]) {
      final error = await expectHostError(action);
      expect(error.code, AgentHostErrorCode.hostClosed);
    }
  });
}
