import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/agent_process_launcher.dart';
import 'package:legado_cross/services/agent_host/file_agent_session_store.dart';
import 'package:legado_cross/services/agent_host/sdk_agent_host.dart';
import 'package:legado_cross/services/agent_host/web_agent_host.dart';

const String _mcpToken = 'mcp-wiring-secret';
const String _apiKey = 'sk-wiring-secret';
const Duration _waitTimeout = Duration(seconds: 5);

final class _FakeProcess implements AgentHostProcess {
  _FakeProcess(this._pid);

  final int _pid;
  final StreamController<List<int>> _stderr =
      StreamController<List<int>>.broadcast();
  final StreamController<AgentStdoutFrame> _frames =
      StreamController<AgentStdoutFrame>.broadcast();
  final Completer<int> _exit = Completer<int>();
  final List<String> writtenLines = <String>[];

  @override
  int get pid => _pid;

  @override
  bool get spawnViaShell => false;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Stream<AgentStdoutFrame> get stdoutFrames => _frames.stream;

  @override
  Stream<String> get stdoutLines => _frames.stream.map((frame) => frame.line);

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void writeLine(String line) {
    writtenLines.add(line);
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (decoded is Map && decoded['method'] == 'shutdown') {
      final id = decoded['id'];
      Future<void>.microtask(() {
        emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{},
        });
        if (!_exit.isCompleted) _exit.complete(0);
      });
    }
  }

  @override
  Future<void> closeStdin() async {}

  @override
  void terminate() {
    if (!_exit.isCompleted) _exit.complete(1);
  }

  @override
  Future<void> killTree() async {
    if (!_exit.isCompleted) _exit.complete(1);
  }

  void emitJson(Map<String, Object?> message) {
    if (_frames.isClosed) return;
    _frames.add(AgentStdoutFrame(jsonEncode(message)));
  }

  List<Map<String, Object?>> rpcsWithMethod(String method) {
    final result = <Map<String, Object?>>[];
    for (final line in writtenLines) {
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException {
        continue;
      }
      if (decoded is Map && decoded['method'] == method) {
        result.add(decoded.cast<String, Object?>());
      }
    }
    return result;
  }
}

final class _FakeLauncher implements AgentProcessLauncher {
  final List<_FakeProcess> processes = <_FakeProcess>[];
  final List<List<String>> launchArguments = <List<String>>[];
  int _nextPid = 6000;

  @override
  Future<AgentHostProcess> launch({
    required String executablePath,
    required List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    bool spawnViaShell = false,
  }) async {
    final process = _FakeProcess(_nextPid++);
    launchArguments.add(List<String>.of(arguments));
    processes.add(process);
    return process;
  }
}

/// 旧 SDK 历史恢复契约仅由测试显式装配，不经过生产 Web 工厂。
AgentHostFactory _sdkHostFactory({
  required AgentSessionStore sessionStore,
  required AgentHostLayout layout,
  required AgentProcessLauncher launcher,
  bool memoryOnlySessions = false,
}) {
  return () => SdkAgentHost(
    launcher: launcher,
    sessionHasHistory: (sessionId) =>
        _sessionHasHistory(sessionStore, layout, sessionId),
    memoryOnlySessions: memoryOnlySessions,
  );
}

/// 只有索引存在且事件日志缺失或为空时，才能证明是从未产生回合的空会话。
/// 无索引、非空日志（含坏行）或读取失败均保守尝试真实 resume。
Future<bool> _sessionHasHistory(
  AgentSessionStore store,
  AgentHostLayout layout,
  String sessionId,
) async {
  try {
    final summary = await store.findSession(sessionId);
    if (summary == null) return true;
    final file = File(layout.sessionEventsFile(sessionId));
    if (!await file.exists()) return false;
    return await file.length() > 0;
  } catch (_) {
    return true;
  }
}

ResolvedAgentLaunchConfig _makeConfig(String root) {
  final sep = Platform.pathSeparator;
  return ResolvedAgentLaunchConfig(
    runtime: const ResolvedRuntime(
      source: AgentRuntimeSource.env,
      platform: 'windows',
      arch: 'x64',
      executablePath: r'C:\fake\dsh.exe',
      version: '0.3.0',
      verification: AgentRuntimeVerification.unverified,
    ),
    model: const AgentModelConfig(),
    dshHome: '$root${sep}dsh-home',
    workingDirectory: '$root${sep}cwd',
    patchesDirectory: '$root${sep}patches',
    mcpEndpoint: 'http://127.0.0.1:1236/mcp',
    mcpToken: _mcpToken,
    apiKey: _apiKey,
    environment: const <String, String>{},
  );
}

AgentSessionSummary _summary(String id, DateTime at) => AgentSessionSummary(
  id: id,
  title: '',
  createdAt: at,
  updatedAt: at,
  runtimeVersion: '0.3.0',
  model: 'deepseek-v4-flash',
  contextState: AgentSessionContextState.active,
  draftRefs: const <String>[],
  lastStatus: AgentSessionLastStatus.idle,
);

Future<_FakeProcess> _startHost(
  EmbeddedAgentHost host,
  ResolvedAgentLaunchConfig config,
  _FakeLauncher launcher,
  int index,
) async {
  final startFuture = host.start(config);
  final launchWatch = Stopwatch()..start();
  while (launcher.processes.length <= index) {
    if (launchWatch.elapsed > _waitTimeout) {
      fail('等待内嵌宿主进程启动超时（index=$index）');
    }
    await pumpEventQueue();
  }
  final process = launcher.processes[index];
  final init = await _waitForRpc(process, 'initialize');
  process.emitJson(<String, Object?>{
    'jsonrpc': '2.0',
    'id': init['id'],
    'result': <String, Object?>{
      'serverInfo': <String, Object?>{'name': 'fake-host', 'version': '0.0.1'},
    },
  });
  await startFuture;
  await pumpEventQueue();
  return process;
}

/// 等待 [method] 的第 [occurrence] 次 RPC 写出；给出 [sessionId] 时只统计该会话。
///
/// 宿主写出 `session/resume` / `session/query` 前有真实磁盘 I/O，单次
/// [pumpEventQueue] 不是完成信号；这里以 RPC 实际写出为准并带明确时限。
Future<Map<String, Object?>> _waitForRpc(
  _FakeProcess process,
  String method, {
  String? sessionId,
  int occurrence = 1,
}) async {
  final watch = Stopwatch()..start();
  while (true) {
    final matched = process.rpcsWithMethod(method).where((rpc) {
      if (sessionId == null) return true;
      final params = rpc['params'];
      return params is Map && params['sessionId'] == sessionId;
    }).toList();
    if (matched.length >= occurrence) return matched[occurrence - 1];
    if (watch.elapsed > _waitTimeout) {
      fail(
        '等待 RPC $method（sessionId=$sessionId，第 $occurrence 次）超时'
        '（${_waitTimeout.inMilliseconds}ms），实际写出 ${matched.length} 次',
      );
    }
    await pumpEventQueue();
  }
}

void _answerResumeSuccess(_FakeProcess process, Map<String, Object?> rpc) {
  process.emitJson(<String, Object?>{
    'jsonrpc': '2.0',
    'id': rpc['id'],
    'result': <String, Object?>{},
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('legado_wiring_');
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  test('AppRuntime 生产工厂：仅创建独立 Web 宿主，以 Web profile 启动且无 SDK 握手', () async {
    final sep = Platform.pathSeparator;
    final layout = AgentHostLayout('${temp.path}${sep}agent_host');
    final store = FileAgentSessionStore(layout: layout);
    addTearDown(store.close);
    final launcher = _FakeLauncher();

    // 旧的 Android 内存会话标志不能把生产工厂切回 SDK。
    for (final memoryOnlySessions in <bool>[false, true]) {
      final factory = AppRuntime.embeddedHostFactory(
        sessionStore: store,
        layout: layout,
        launcher: launcher,
        memoryOnlySessions: memoryOnlySessions,
      );
      final host = factory();
      final nextHost = factory();
      addTearDown(host.close);
      addTearDown(nextHost.close);
      expect(host, isA<WebAgentHost>());
      expect(host, isNot(isA<SdkAgentHost>()));
      expect(nextHost, isA<WebAgentHost>());
      expect(nextHost, isNot(isA<SdkAgentHost>()));
      expect(nextHost, isNot(same(host)));
      final index = launcher.processes.length;
      expect(host.state, AgentHostState.stopped);
      expect(nextHost.state, AgentHostState.stopped);

      final startFuture = host.start(_makeConfig(temp.path));
      final watch = Stopwatch()..start();
      while (launcher.processes.length <= index) {
        if (watch.elapsed > _waitTimeout) fail('等待 Web 宿主进程启动超时');
        await pumpEventQueue();
      }
      // 确保 launch 返回后的 stdout 订阅已建立，再发送真实 Web 就绪信号。
      await pumpEventQueue();
      final process = launcher.processes[index];
      final uri = Uri.parse('http://127.0.0.1:23456/?token=web-wiring-token');
      process._frames.add(AgentStdoutFrame(uri.toString()));
      final started = await startFuture.timeout(_waitTimeout);
      expect(host.state, AgentHostState.ready);
      expect((host as WebAgentHost).webUri, uri);
      expect(started.serverName, 'dsh web');
      expect(launcher.processes, hasLength(index + 1));
      expect(
        launcher.launchArguments[index],
        containsAllInOrder(<String>['--profile', 'web']),
      );
      expect(launcher.launchArguments[index], isNot(contains('sdk')));
      expect(launcher.launchArguments[index], isNot(contains('sdk-minimal')));
      expect(process.rpcsWithMethod('initialize'), isEmpty);
      expect(process.writtenLines, isEmpty);
      await host.close();
    }
  });

  test('显式 SDK 测试工厂：空会话换宿主后跳过 resume 且可发送 prompt', () async {
    final sep = Platform.pathSeparator;
    final layout = AgentHostLayout('${temp.path}${sep}agent_host');
    final store = FileAgentSessionStore(layout: layout);
    addTearDown(store.close);
    await store.createSession(_summary('sess-empty', DateTime.utc(2026, 1, 1)));
    final launcher = _FakeLauncher();
    final host = EmbeddedAgentHost(
      hostFactory: _sdkHostFactory(
        sessionStore: store,
        layout: layout,
        launcher: launcher,
      ),
    );
    addTearDown(host.close);
    final config = _makeConfig(temp.path);

    final process1 = await _startHost(host, config, launcher, 0);
    final opened1 = await host.openSession('sess-empty');
    expect(opened1.contextState, AgentSessionContextState.active);
    expect(opened1.resumed, isFalse);
    expect(opened1.notice, isNull);
    expect(process1.rpcsWithMethod('session/resume'), isEmpty);

    final prompt1 = host.prompt('sess-empty', 'first');
    final query1 = await _waitForRpc(
      process1,
      'session/query',
      sessionId: 'sess-empty',
    );
    process1.emitJson(<String, Object?>{
      'jsonrpc': '2.0',
      'id': query1['id'],
      'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-1'},
    });
    expect((await prompt1).messageId, 'm-1');

    // 换宿主：stop 后再 start，内部宿主由同一工厂重建。
    await host.stop();
    final process2 = await _startHost(host, config, launcher, 1);
    final opened2 = await host.openSession('sess-empty');
    expect(opened2.contextState, AgentSessionContextState.active);
    expect(opened2.resumed, isFalse);
    expect(process2.rpcsWithMethod('session/resume'), isEmpty);

    final prompt2 = host.prompt('sess-empty', 'second');
    final query2 = await _waitForRpc(
      process2,
      'session/query',
      sessionId: 'sess-empty',
    );
    process2.emitJson(<String, Object?>{
      'jsonrpc': '2.0',
      'id': query2['id'],
      'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-2'},
    });
    expect((await prompt2).messageId, 'm-2');
  });

  test('显式 SDK 测试工厂：有历史会话真实 resume 成功 active、失败 lost，坏行日志不当作空会话', () async {
    final sep = Platform.pathSeparator;
    final layout = AgentHostLayout('${temp.path}${sep}agent_host');
    final store = FileAgentSessionStore(layout: layout);
    addTearDown(store.close);
    final at = DateTime.utc(2026, 1, 2);
    await store.createSession(_summary('sess-history-ok', at));
    await store.appendDraft(
      AgentSessionEventDraft.userMessage(
        sessionId: 'sess-history-ok',
        text: 'hi',
        at: at,
      ),
    );
    await store.createSession(_summary('sess-history-lost', at));
    await store.appendDraft(
      AgentSessionEventDraft.userMessage(
        sessionId: 'sess-history-lost',
        text: 'bye',
        at: at,
      ),
    );
    await store.createSession(_summary('sess-broken', at));
    final brokenFile = File(layout.sessionEventsFile('sess-broken'));
    await brokenFile.parent.create(recursive: true);
    await brokenFile.writeAsString('not-json\n', flush: true);

    final launcher = _FakeLauncher();
    final host = EmbeddedAgentHost(
      hostFactory: _sdkHostFactory(
        sessionStore: store,
        layout: layout,
        launcher: launcher,
      ),
    );
    addTearDown(host.close);
    final config = _makeConfig(temp.path);
    final process = await _startHost(host, config, launcher, 0);

    final okFuture = host.openSession('sess-history-ok');
    final resumeOk = await _waitForRpc(
      process,
      'session/resume',
      sessionId: 'sess-history-ok',
    );
    expect(resumeOk['params'], <String, Object?>{
      'sessionId': 'sess-history-ok',
    });
    _answerResumeSuccess(process, resumeOk);
    final ok = await okFuture;
    expect(ok.resumed, isTrue);
    expect(ok.contextState, AgentSessionContextState.active);

    final lostFuture = host.openSession('sess-history-lost');
    final resumeLost = await _waitForRpc(
      process,
      'session/resume',
      sessionId: 'sess-history-lost',
    );
    expect(resumeLost['params'], <String, Object?>{
      'sessionId': 'sess-history-lost',
    });
    process.emitJson(<String, Object?>{
      'jsonrpc': '2.0',
      'id': resumeLost['id'],
      'error': <String, Object?>{
        'code': -32603,
        'message': 'session not found token=$_mcpToken',
      },
    });
    final lost = await lostFuture;
    expect(lost.resumed, isFalse);
    expect(lost.contextState, AgentSessionContextState.lost);
    expect(lost.notice, contains('not found'));
    expect(lost.notice, isNot(contains(_mcpToken)));

    final brokenFuture = host.openSession('sess-broken');
    final resumeBroken = await _waitForRpc(
      process,
      'session/resume',
      sessionId: 'sess-broken',
    );
    expect(resumeBroken['params'], <String, Object?>{
      'sessionId': 'sess-broken',
    });
    _answerResumeSuccess(process, resumeBroken);
    final broken = await brokenFuture;
    expect(broken.resumed, isTrue);
    expect(broken.contextState, AgentSessionContextState.active);
  });

  test('显式 SDK 测试工厂：无索引记录或查询异常仍保守真实 resume', () async {
    final sep = Platform.pathSeparator;
    final layout = AgentHostLayout('${temp.path}${sep}agent_host');
    final store = FileAgentSessionStore(layout: layout);
    final launcher = _FakeLauncher();
    final host = EmbeddedAgentHost(
      hostFactory: _sdkHostFactory(
        sessionStore: store,
        layout: layout,
        launcher: launcher,
      ),
    );
    addTearDown(host.close);
    final config = _makeConfig(temp.path);
    final process = await _startHost(host, config, launcher, 0);

    // 无索引记录：不能证明是空会话，必须真实 resume。
    final unknownFuture = host.openSession('sess-unknown');
    final resumeUnknown = await _waitForRpc(
      process,
      'session/resume',
      sessionId: 'sess-unknown',
    );
    expect(resumeUnknown['params'], <String, Object?>{
      'sessionId': 'sess-unknown',
    });
    _answerResumeSuccess(process, resumeUnknown);
    final unknown = await unknownFuture;
    expect(unknown.resumed, isTrue);
    expect(unknown.contextState, AgentSessionContextState.active);

    // 查询异常（store 已关闭）：仍保守真实 resume。
    await store.close();
    final errorFuture = host.openSession('sess-any');
    final resumeAny = await _waitForRpc(
      process,
      'session/resume',
      sessionId: 'sess-any',
    );
    expect(resumeAny['params'], <String, Object?>{'sessionId': 'sess-any'});
    _answerResumeSuccess(process, resumeAny);
    final any = await errorFuture;
    expect(any.resumed, isTrue);
    expect(any.contextState, AgentSessionContextState.active);
  });

  test(
    '显式 SDK 测试工厂：复用 AppRuntime Android 与桌面 store/layout 可跳过空会话 resume',
    () async {
      for (final platform in <AppRuntimePlatform>[
        AppRuntimePlatform.android,
        AppRuntimePlatform.windowsX64,
        AppRuntimePlatform.other,
      ]) {
        final sep = Platform.pathSeparator;
        final runtimeRoot = Directory('${temp.path}$sep${platform.name}');
        await runtimeRoot.create(recursive: true);
        final runtime = await AppRuntime.create(
          dataDirectory: runtimeRoot.path,
          platformOverride: platform,
        );
        try {
          final sessionId = 'sess-${platform.name}';
          await runtime.agentSessionStore.createSession(
            _summary(sessionId, DateTime.utc(2026, 1, 3)),
          );
          expect(
            await runtime.agentSessionStore.findSession(sessionId),
            isNotNull,
          );
          expect(
            File(runtime.agentHostLayout.sessionIndexFile).existsSync(),
            isTrue,
          );

          final launcher = _FakeLauncher();
          final host = EmbeddedAgentHost(
            hostFactory: _sdkHostFactory(
              sessionStore: runtime.agentSessionStore,
              layout: runtime.agentHostLayout,
              launcher: launcher,
            ),
          );
          try {
            final config = _makeConfig('${runtimeRoot.path}${sep}host');
            final process = await _startHost(host, config, launcher, 0);
            final opened = await host.openSession(sessionId);
            expect(opened.resumed, isFalse);
            expect(opened.contextState, AgentSessionContextState.active);
            expect(process.rpcsWithMethod('session/resume'), isEmpty);
          } finally {
            await host.close();
          }
        } finally {
          await runtime.close();
        }
      }
    },
  );

  test('显式 SDK 测试工厂（内存会话）：A→B→A 跳过 resume，跨进程历史会话按 lost 提示且空会话不受影响', () async {
    final sep = Platform.pathSeparator;
    final layout = AgentHostLayout('${temp.path}${sep}agent_host');
    final store = FileAgentSessionStore(layout: layout);
    addTearDown(store.close);
    final at = DateTime.utc(2026, 1, 4);
    await store.createSession(_summary('sess-empty', at));
    await store.createSession(_summary('sess-history', at));
    await store.appendDraft(
      AgentSessionEventDraft.userMessage(
        sessionId: 'sess-history',
        text: 'old',
        at: at,
      ),
    );
    final launcher = _FakeLauncher();
    final host = EmbeddedAgentHost(
      hostFactory: _sdkHostFactory(
        sessionStore: store,
        layout: layout,
        launcher: launcher,
        memoryOnlySessions: true,
      ),
    );
    addTearDown(host.close);
    final config = _makeConfig(temp.path);
    final process = await _startHost(host, config, launcher, 0);

    // 跨进程已发消息历史会话：按 lost 返回中文提示，不发送 resume。
    final history = await host.openSession('sess-history');
    expect(history.contextState, AgentSessionContextState.lost);
    expect(history.resumed, isFalse);
    expect(history.notice, '本地聊天记录仍可查看，请新建会话继续');
    expect(process.rpcsWithMethod('session/resume'), isEmpty);

    // 空会话仍跳过 resume 开放 active。
    final empty = await host.openSession('sess-empty');
    expect(empty.contextState, AgentSessionContextState.active);
    expect(empty.resumed, isFalse);
    expect(empty.notice, isNull);
    expect(process.rpcsWithMethod('session/resume'), isEmpty);

    // A 发消息 → B → 回到 A：跳过 resume 继续可用。
    final a = (await host.newSession()).session.id;
    final idleA = host.events
        .firstWhere(
          (event) =>
              event is SessionStatusChanged &&
              event.sessionId == a &&
              event.status == SessionStatus.idle,
        )
        .timeout(_waitTimeout, onTimeout: () => fail('等待会话 $a 的 idle 状态事件超时'));
    final promptA = host.prompt(a, 'hello a');
    final queryA = await _waitForRpc(process, 'session/query', sessionId: a);
    process.emitJson(<String, Object?>{
      'jsonrpc': '2.0',
      'id': queryA['id'],
      'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-a1'},
    });
    // 回执后回合仍为活动状态，补发 idle 结束回合以便切换会话。
    process.emitJson(<String, Object?>{
      'jsonrpc': '2.0',
      'method': 'session.status',
      'params': <String, Object?>{'sessionId': a, 'status': 'idle'},
    });
    expect((await promptA).messageId, 'm-a1');
    await idleA;

    final b = (await host.newSession()).session.id;
    expect(b, isNot(a));

    final back = await host.openSession(a);
    expect(back.contextState, AgentSessionContextState.active);
    expect(back.resumed, isFalse);
    expect(process.rpcsWithMethod('session/resume'), isEmpty);

    final promptA2 = host.prompt(a, 'again a');
    final queryA2 = await _waitForRpc(
      process,
      'session/query',
      sessionId: a,
      occurrence: 2,
    );
    expect((queryA2['params'] as Map)['sessionId'], a);
    process.emitJson(<String, Object?>{
      'jsonrpc': '2.0',
      'id': queryA2['id'],
      'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-a2'},
    });
    expect((await promptA2).messageId, 'm-a2');
  });
}
