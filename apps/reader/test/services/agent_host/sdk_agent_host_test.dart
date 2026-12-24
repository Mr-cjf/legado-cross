import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/agent_patch_builder.dart';
import 'package:legado_cross/services/agent_host/agent_process_launcher.dart';
import 'package:legado_cross/services/agent_host/sdk_agent_host.dart';

const String _apiKey = 'sk-test-api-key-SECRET-1';
const String _mcpToken = 'mcp-token-SECRET-2';
const String _serverName = 'deepseek-harness-sdk-runtime';
const String _serverVersion = '0.0.1';

// -----------------------------------------------------------------------------
// Fake 进程与 launcher
// -----------------------------------------------------------------------------

final class _FakeAgentProcess implements AgentHostProcess {
  _FakeAgentProcess({required this.pid, required this.spawnViaShell});

  @override
  final int pid;

  @override
  final bool spawnViaShell;

  final StreamController<List<int>> _stderr =
      StreamController<List<int>>.broadcast();
  final StreamController<AgentStdoutFrame> _stdoutFrames =
      StreamController<AgentStdoutFrame>.broadcast();
  final Completer<int> _exitCode = Completer<int>();
  final List<String> writtenLines = <String>[];

  bool stdinClosed = false;
  bool terminated = false;
  bool killed = false;
  bool autoShutdown = true;
  bool exitOnTerminate = true;
  bool failWrites = false;
  int terminateCalls = 0;
  int killTreeCalls = 0;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Stream<AgentStdoutFrame> get stdoutFrames => _stdoutFrames.stream;

  @override
  Stream<String> get stdoutLines => stdoutFrames.map((frame) => frame.line);

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  void writeLine(String line) {
    if (failWrites) throw StateError('simulated write failure');
    writtenLines.add(line);
    if (!autoShutdown) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (decoded is Map && decoded['method'] == 'shutdown') {
      final requestId = decoded['id'];
      Future<void>.microtask(() {
        emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': requestId,
          'result': <String, Object?>{},
        });
        exit(0);
      });
    }
  }

  @override
  Future<void> closeStdin() async {
    stdinClosed = true;
  }

  @override
  void terminate() {
    terminated = true;
    terminateCalls++;
    if (exitOnTerminate && !_exitCode.isCompleted) {
      _exitCode.complete(1);
    }
  }

  @override
  Future<void> killTree() async {
    killed = true;
    killTreeCalls++;
    if (!_exitCode.isCompleted) {
      _exitCode.complete(1);
    }
  }

  void emitLine(String line, {bool oversized = false}) {
    if (!_stdoutFrames.isClosed) {
      _stdoutFrames.add(AgentStdoutFrame(line, oversized: oversized));
    }
  }

  void emitJson(Map<String, Object?> message) => emitLine(jsonEncode(message));

  void emitStderr(String text) {
    if (!_stderr.isClosed) {
      _stderr.add(utf8.encode(text));
    }
  }

  void exit(int code) {
    if (!_exitCode.isCompleted) {
      _exitCode.complete(code);
    }
  }

  List<Map<String, Object?>> writtenJson() => writtenLines
      .map((line) => (jsonDecode(line) as Map).cast<String, Object?>())
      .toList();

  List<Map<String, Object?>> rpcsWithMethod(String method) =>
      writtenJson().where((message) => message['method'] == method).toList();

  Map<String, Object?>? lastRpcWithMethod(String method) {
    final matches = rpcsWithMethod(method);
    return matches.isEmpty ? null : matches.last;
  }
}

typedef _LaunchCall = ({
  String executablePath,
  List<String> arguments,
  String? workingDirectory,
  Map<String, String>? environment,
  bool spawnViaShell,
});

final class _FakeLauncher implements AgentProcessLauncher {
  final List<_FakeAgentProcess> processes = <_FakeAgentProcess>[];
  final List<_LaunchCall> calls = <_LaunchCall>[];
  Completer<void>? _launchNotifier;
  int _nextPid = 1000;

  /// 等待累计至少 [count] 次 launch 完成（不依赖调用时序）。
  Future<void> waitForLaunch(int count) async {
    while (processes.length < count) {
      final completer = Completer<void>();
      _launchNotifier = completer;
      if (processes.length >= count) break;
      await completer.future;
    }
  }

  @override
  Future<AgentHostProcess> launch({
    required String executablePath,
    required List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    bool spawnViaShell = false,
  }) async {
    calls.add((
      executablePath: executablePath,
      arguments: List<String>.of(arguments),
      workingDirectory: workingDirectory,
      environment: environment == null
          ? null
          : Map<String, String>.of(environment),
      spawnViaShell: spawnViaShell,
    ));
    final process = _FakeAgentProcess(
      pid: _nextPid++,
      spawnViaShell: spawnViaShell,
    );
    processes.add(process);
    final notifier = _launchNotifier;
    if (notifier != null && !notifier.isCompleted) {
      notifier.complete();
    }
    _launchNotifier = null;
    return process;
  }
}

final class _HostHarness {
  _HostHarness._(this.host, this.launcher, this._done);

  final SdkAgentHost host;
  final _FakeLauncher launcher;
  final Completer<void> _done;
  final List<AgentHostEvent> events = <AgentHostEvent>[];
  late final StreamSubscription<AgentHostEvent> _subscription;

  bool get eventsDone => _done.isCompleted;

  static Future<_HostHarness> create({
    Duration initializeTimeout = const Duration(milliseconds: 300),
    Duration resumeTimeout = const Duration(milliseconds: 200),
    Duration shutdownTimeout = const Duration(milliseconds: 150),
    Duration terminateGrace = const Duration(milliseconds: 60),
    Duration killWait = const Duration(milliseconds: 60),
    Future<bool> Function(String sessionId)? sessionHasHistory,
    bool memoryOnlySessions = false,
  }) async {
    final launcher = _FakeLauncher();
    final host = SdkAgentHost(
      launcher: launcher,
      initializeTimeout: initializeTimeout,
      resumeTimeout: resumeTimeout,
      shutdownTimeout: shutdownTimeout,
      terminateGrace: terminateGrace,
      killWait: killWait,
      sessionHasHistory: sessionHasHistory,
      memoryOnlySessions: memoryOnlySessions,
    );
    final done = Completer<void>();
    final harness = _HostHarness._(host, launcher, done);
    harness._subscription = host.events.listen(
      harness.events.add,
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    return harness;
  }

  Future<void> dispose() async {
    if (host.state != AgentHostState.closed) {
      await host.close();
    }
    await pumpEventQueue();
    await _subscription.cancel();
  }
}

// -----------------------------------------------------------------------------
// 测试辅助
// -----------------------------------------------------------------------------

Future<ResolvedAgentLaunchConfig> _makeConfig(Directory tempDir) async {
  final root = tempDir.path;
  return ResolvedAgentLaunchConfig(
    runtime: const ResolvedRuntime(
      source: AgentRuntimeSource.env,
      platform: 'windows',
      arch: 'x64',
      executablePath: r'C:\fake\dsh.exe',
      version: '0.3.0-rc.3',
      verification: AgentRuntimeVerification.unverified,
    ),
    model: const AgentModelConfig(),
    dshHome: '$root${Platform.pathSeparator}dsh-home',
    workingDirectory: '$root${Platform.pathSeparator}cwd',
    patchesDirectory: '$root${Platform.pathSeparator}patches',
    mcpEndpoint: 'http://127.0.0.1:1236/mcp',
    mcpToken: _mcpToken,
    apiKey: _apiKey,
    environment: const <String, String>{
      'DSH_HOME': '/custom/home',
      'DSH_TELEMETRY_MODE': 'DISABLED',
      'LEGADO_TEST_EXTRA': 'extra-value',
    },
  );
}

ResolvedAgentLaunchConfig _withModel(
  ResolvedAgentLaunchConfig base,
  AgentModelConfig model,
) => ResolvedAgentLaunchConfig(
  runtime: base.runtime,
  model: model,
  dshHome: base.dshHome,
  workingDirectory: base.workingDirectory,
  patchesDirectory: base.patchesDirectory,
  mcpEndpoint: base.mcpEndpoint,
  mcpToken: base.mcpToken,
  apiKey: base.apiKey,
  environment: base.environment,
);

Map<String, Object?> _initializeParams(_FakeAgentProcess process) {
  final rpc = process.rpcsWithMethod('initialize').single;
  return (rpc['params'] as Map).cast<String, Object?>();
}

/// 回应 [process] 上最近一条 `initialize` 请求（成功）。
void _answerInitialize(_FakeAgentProcess process, {int? id}) {
  final rpcs = process.rpcsWithMethod('initialize');
  expect(rpcs, isNotEmpty, reason: 'initialize 请求应已写入');
  final requestId = id ?? rpcs.last['id'];
  process.emitJson(<String, Object?>{
    'jsonrpc': '2.0',
    'id': requestId,
    'result': <String, Object?>{
      'serverInfo': <String, Object?>{
        'name': _serverName,
        'version': _serverVersion,
      },
    },
  });
}

/// 发起 start 并在不等待的前提下返回 future 与首个进程。
Future<({Future<HostStartInfo> future, _FakeAgentProcess process})> _beginStart(
  _HostHarness harness,
  ResolvedAgentLaunchConfig config,
) async {
  final targetCount = harness.launcher.processes.length + 1;
  final future = harness.host.start(config);
  await harness.launcher.waitForLaunch(targetCount);
  await pumpEventQueue();
  return (future: future, process: harness.launcher.processes.last);
}

/// 发起 start、回应 initialize 并等待 ready。
Future<HostStartInfo> _startReady(
  _HostHarness harness,
  ResolvedAgentLaunchConfig config,
) async {
  final started = await _beginStart(harness, config);
  _answerInitialize(started.process);
  final info = await started.future;
  await pumpEventQueue();
  return info;
}

Map<String, Object?> _sessionEventFrame(
  String sessionId,
  String type,
  Map<String, Object?> data, {
  int seq = 1,
}) => <String, Object?>{
  'jsonrpc': '2.0',
  'method': 'session.event',
  'params': <String, Object?>{
    'sessionId': sessionId,
    'event': <String, Object?>{
      'type': type,
      'seq': seq,
      'time': 0,
      'data': data,
    },
  },
};

void _emitSessionEvent(
  _FakeAgentProcess process,
  String sessionId,
  String type,
  Map<String, Object?> data, {
  int seq = 1,
}) => process.emitJson(_sessionEventFrame(sessionId, type, data, seq: seq));

List<Type> _eventTypes(Iterable<AgentHostEvent> events) =>
    events.map((event) => event.runtimeType).toList();

String _normalizePath(String path) => path.replaceAll('\\', '/');

Matcher _hostError(AgentHostErrorCode code) =>
    isA<AgentHostException>().having((e) => e.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late ResolvedAgentLaunchConfig config;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado_sdk_host_test_');
    config = await _makeConfig(tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<_HostHarness> newHarness({
    Duration initializeTimeout = const Duration(milliseconds: 300),
    Duration resumeTimeout = const Duration(milliseconds: 200),
    Duration shutdownTimeout = const Duration(milliseconds: 150),
    Duration terminateGrace = const Duration(milliseconds: 60),
    Duration killWait = const Duration(milliseconds: 60),
    Future<bool> Function(String sessionId)? sessionHasHistory,
    bool memoryOnlySessions = false,
  }) async {
    final harness = await _HostHarness.create(
      initializeTimeout: initializeTimeout,
      resumeTimeout: resumeTimeout,
      shutdownTimeout: shutdownTimeout,
      terminateGrace: terminateGrace,
      killWait: killWait,
      sessionHasHistory: sessionHasHistory,
      memoryOnlySessions: memoryOnlySessions,
    );
    addTearDown(harness.dispose);
    return harness;
  }

  // ---------------------------------------------------------------------------
  group('启动与握手', () {
    test('start 完成 initialize 握手：目录、patch、环境、argv、HostStartInfo 与事件', () async {
      final harness = await newHarness();
      expect(harness.host.state, AgentHostState.stopped);
      expect(harness.host.capabilities, AgentCapabilities.none);

      final started = await _beginStart(harness, config);
      final process = started.process;

      // 目录已递归创建
      expect(Directory(config.workingDirectory).existsSync(), isTrue);
      expect(Directory(config.dshHome).existsSync(), isTrue);
      expect(Directory(config.patchesDirectory).existsSync(), isTrue);

      // patch 文件已写入且 token 只在文件里
      final patchFile = File(
        '${config.patchesDirectory}${Platform.pathSeparator}legado-mcp.patch.yml',
      );
      expect(patchFile.existsSync(), isTrue);
      final patchText = patchFile.readAsStringSync();
      expect(
        patchText,
        buildLegadoMcpPatch(
          mcpEndpoint: config.mcpEndpoint,
          mcpToken: config.mcpToken,
        ),
      );
      expect(patchText, contains("'$_mcpToken'"));

      // launch 参数
      final call = harness.launcher.calls.single;
      expect(call.executablePath, config.runtime.executablePath);
      expect(call.arguments, <String>[
        '--profile',
        'sdk',
        '--patch',
        call.arguments[3],
      ]);
      expect(_normalizePath(call.arguments[3]), _normalizePath(patchFile.path));
      expect(call.arguments.join(' '), isNot(contains(_mcpToken)));
      expect(call.workingDirectory, config.workingDirectory);
      expect(call.spawnViaShell, isFalse);
      final env = call.environment!;
      expect(env['DSH_HOME'], '/custom/home');
      expect(env['DSH_TELEMETRY_MODE'], 'DISABLED');
      expect(env['LEGADO_TEST_EXTRA'], 'extra-value');

      // initialize 请求
      final init = process.rpcsWithMethod('initialize').single;
      expect(init['jsonrpc'], '2.0');
      expect(init['id'], 1);
      expect(init['params'], <String, Object?>{
        'cwd': config.workingDirectory,
        'provider': 'deepseek-official',
        'model': 'deepseek-v4-flash',
        'approvalRequests': true,
        'capabilities': <String, Object?>{'userQuestions': true},
      });
      expect(process.writtenLines.join('\n'), isNot(contains(_apiKey)));
      expect(process.writtenLines.join('\n'), isNot(contains(_mcpToken)));

      _answerInitialize(process);
      final info = await started.future;
      await pumpEventQueue();

      expect(info.serverName, _serverName);
      expect(info.serverVersion, _serverVersion);
      expect(info.capabilities, AgentCapabilities.sdkProfile);
      expect(info.process.processId, process.pid);
      expect(info.process.executablePath, config.runtime.executablePath);
      expect(info.process.source, AgentRuntimeSource.env);
      expect(info.process.spawnViaShell, isFalse);
      expect(info.process.runtimeVersion, '0.3.0-rc.3');
      expect(info.initializeElapsed, isA<Duration>());

      expect(harness.host.state, AgentHostState.ready);
      expect(harness.host.capabilities, AgentCapabilities.sdkProfile);
      expect(harness.events, hasLength(1));
      expect(harness.events.single, isA<AgentHostStarted>());
      expect((harness.events.single as AgentHostStarted).info, info);
    });

    test('Windows 下非 .exe 路径 spawnViaShell 为 true 并写入 HostStartInfo', () async {
      final harness = await newHarness();
      final cmdConfig = ResolvedAgentLaunchConfig(
        runtime: ResolvedRuntime(
          source: AgentRuntimeSource.pathDev,
          platform: 'windows',
          arch: 'x64',
          executablePath: r'C:\fake\dsh.cmd',
          version: '0.3.0-rc.3',
          verification: AgentRuntimeVerification.unverified,
        ),
        model: config.model,
        dshHome: config.dshHome,
        workingDirectory: config.workingDirectory,
        patchesDirectory: config.patchesDirectory,
        mcpEndpoint: config.mcpEndpoint,
        mcpToken: config.mcpToken,
        apiKey: config.apiKey,
        environment: config.environment,
      );
      final info = await _startReady(harness, cmdConfig);
      final expectedShell = Platform.isWindows;
      expect(harness.launcher.calls.single.spawnViaShell, expectedShell);
      expect(info.process.spawnViaShell, expectedShell);
    });

    test(
      'initialize 错误响应：抛 AgentRpcException，杀进程，状态 stopped，不发 AgentHostStarted',
      () async {
        final harness = await newHarness();
        final started = await _beginStart(harness, config);
        final init = started.process.rpcsWithMethod('initialize').single;
        started.process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': init['id'],
          'error': <String, Object?>{'code': -32603, 'message': 'boom'},
        });
        await expectLater(
          started.future,
          throwsA(
            isA<AgentRpcException>()
                .having((e) => e.rpcCode, 'rpcCode', -32603)
                .having((e) => e.rpcMessage, 'rpcMessage', 'boom')
                .having((e) => e.method, 'method', 'initialize'),
          ),
        );
        await pumpEventQueue();
        expect(started.process.killed, isTrue);
        expect(harness.host.state, AgentHostState.stopped);
        expect(harness.host.capabilities, AgentCapabilities.none);
        expect(harness.events.whereType<AgentHostStarted>(), isEmpty);
      },
    );

    test(
      'initialize 超时：抛 AgentTimeoutException，状态 stopped，可重新 start 成功',
      () async {
        final harness = await newHarness(
          initializeTimeout: const Duration(milliseconds: 40),
        );
        final started = await _beginStart(harness, config);
        await expectLater(
          started.future,
          throwsA(
            isA<AgentTimeoutException>().having(
              (e) => e.operation,
              'operation',
              'initialize',
            ),
          ),
        );
        await pumpEventQueue();
        expect(started.process.killed, isTrue);
        expect(harness.host.state, AgentHostState.stopped);

        final info = await _startReady(harness, config);
        expect(info.serverName, _serverName);
        expect(harness.host.state, AgentHostState.ready);
        expect(harness.launcher.processes, hasLength(2));
      },
    );

    test('已 ready 时 start 抛 hostAlreadyStarted；starting 并发 start 抛 hostBusy；closed 后 start 抛 hostClosed', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      await expectLater(
        harness.host.start(config),
        throwsA(_hostError(AgentHostErrorCode.hostAlreadyStarted)),
      );

      final harness2 = await newHarness();
      final started = await _beginStart(harness2, config);
      expect(harness2.host.state, AgentHostState.starting);
      expect(harness2.host.capabilities, AgentCapabilities.none);
      await expectLater(
        harness2.host.start(config),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await expectLater(
        harness2.host.newSession(),
        throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
      );
      await expectLater(
        harness2.host.prompt('s', 'x'),
        throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
      );
      _answerInitialize(started.process);
      final info = await started.future;
      expect(info.serverName, _serverName);

      await harness.host.close();
      await expectLater(
        harness.host.start(config),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
    });

    test('未启动时 newSession/openSession/prompt/stopAndRestart 抛 hostNotStarted，listSessions 返回空', () async {
      final harness = await newHarness();
      expect(await harness.host.listSessions(), isEmpty);
      await expectLater(
        harness.host.newSession(),
        throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
      );
      await expectLater(
        harness.host.openSession('sess-1'),
        throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
      );
      await expectLater(
        harness.host.prompt('sess-1', 'hi'),
        throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
      );
      await expectLater(
        harness.host.stopAndRestart(),
        throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
      );
      expect(harness.launcher.calls, isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  group('initialize 模型可选项（reasoningEffort / maxTokens）', () {
    test('默认：两个可选键均缺失，不覆盖 runtime 默认', () async {
      final harness = await newHarness();
      final started = await _beginStart(harness, config);
      final params = _initializeParams(started.process);
      expect(params.containsKey('reasoningEffort'), isFalse);
      expect(params.containsKey('maxTokens'), isFalse);
      _answerInitialize(started.process);
      await started.future;
      expect(harness.host.state, AgentHostState.ready);
    });

    test('单独设置：只发送已设置的字段，另一个键保持缺失', () async {
      final effortHarness = await newHarness();
      final effortStart = await _beginStart(
        effortHarness,
        _withModel(config, const AgentModelConfig(reasoningEffort: 'low')),
      );
      final effortParams = _initializeParams(effortStart.process);
      expect(effortParams['reasoningEffort'], 'low');
      expect(effortParams.containsKey('maxTokens'), isFalse);
      _answerInitialize(effortStart.process);
      await effortStart.future;
      await effortHarness.host.close();

      final tokensHarness = await newHarness();
      final tokensStart = await _beginStart(
        tokensHarness,
        _withModel(config, const AgentModelConfig(maxTokens: 2048)),
      );
      final tokensParams = _initializeParams(tokensStart.process);
      expect(tokensParams.containsKey('reasoningEffort'), isFalse);
      expect(tokensParams['maxTokens'], 2048);
      _answerInitialize(tokensStart.process);
      await tokensStart.future;
    });

    test('显式 off 与 maxTokens：原样下发，stopAndRestart 后保持一致', () async {
      final harness = await newHarness();
      final modelConfig = _withModel(
        config,
        const AgentModelConfig(reasoningEffort: 'off', maxTokens: 4096),
      );
      await _startReady(harness, modelConfig);
      final process1 = harness.launcher.processes.single;
      expect(_initializeParams(process1)['reasoningEffort'], 'off');
      expect(_initializeParams(process1)['maxTokens'], 4096);

      final restartFuture = harness.host.stopAndRestart();
      await harness.launcher.waitForLaunch(2);
      final process2 = harness.launcher.processes.last;
      await pumpEventQueue();
      final restartedParams = _initializeParams(process2);
      expect(restartedParams['reasoningEffort'], 'off');
      expect(restartedParams['maxTokens'], 4096);
      _answerInitialize(process2);
      final info = await restartFuture;
      expect(info.process.processId, process2.pid);
      expect(harness.host.state, AgentHostState.ready);
    });

    test('配置变更/清除：新宿主实例按新配置下发，清除后两键均缺失', () async {
      final harness1 = await newHarness();
      await _startReady(
        harness1,
        _withModel(
          config,
          const AgentModelConfig(reasoningEffort: 'low', maxTokens: 1024),
        ),
      );
      final first = _initializeParams(harness1.launcher.processes.single);
      expect(first['reasoningEffort'], 'low');
      expect(first['maxTokens'], 1024);
      await harness1.host.close();

      final harness2 = await newHarness();
      await _startReady(
        harness2,
        _withModel(
          config,
          const AgentModelConfig(reasoningEffort: 'max', maxTokens: 12345),
        ),
      );
      final changed = _initializeParams(harness2.launcher.processes.single);
      expect(changed['reasoningEffort'], 'max');
      expect(changed['maxTokens'], 12345);
      await harness2.host.close();

      final harness3 = await newHarness();
      await _startReady(harness3, _withModel(config, const AgentModelConfig()));
      final cleared = _initializeParams(harness3.launcher.processes.single);
      expect(cleared.containsKey('reasoningEffort'), isFalse);
      expect(cleared.containsKey('maxTokens'), isFalse);
    });

    test('边界接受：maxTokens = 1 与 maxTokensLimit 原值下发', () async {
      for (final value in <int>[1, AgentModelConfig.maxTokensLimit]) {
        final harness = await newHarness();
        await _startReady(
          harness,
          _withModel(config, AgentModelConfig(maxTokens: value)),
        );
        expect(
          _initializeParams(harness.launcher.processes.single)['maxTokens'],
          value,
        );
        await harness.host.close();
      }
    });

    test('无效值拒绝：非法 effort 与非正/越界 maxTokens 不启动进程且抛 invalidConfig', () async {
      final invalidModels = <AgentModelConfig>[
        const AgentModelConfig(reasoningEffort: 'medium'),
        const AgentModelConfig(reasoningEffort: ''),
        const AgentModelConfig(maxTokens: 0),
        const AgentModelConfig(maxTokens: -1),
        const AgentModelConfig(maxTokens: AgentModelConfig.maxTokensLimit + 1),
      ];
      for (final model in invalidModels) {
        final harness = await newHarness();
        await expectLater(
          harness.host.start(_withModel(config, model)),
          throwsA(_hostError(AgentHostErrorCode.invalidConfig)),
          reason: model.toJson().toString(),
        );
        expect(harness.launcher.calls, isEmpty);
        expect(harness.host.state, AgentHostState.stopped);
      }
    });
  });

  // ---------------------------------------------------------------------------
  group('会话与 prompt', () {
    test('newSession 本地生成 active 会话且不发 RPC；listSessions 为空', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final linesBefore = process.writtenLines.length;

      final result = await harness.host.newSession();
      expect(result.contextState, AgentSessionContextState.active);
      expect(result.resumed, isFalse);
      expect(result.notice, isNull);
      final session = result.session;
      expect(AgentSessionId.isValid(session.id), isTrue);
      expect(session.title, '');
      expect(session.createdAt, session.updatedAt);
      expect(session.runtimeVersion, '0.3.0-rc.3');
      expect(session.model, 'deepseek-v4-flash');
      expect(session.contextState, AgentSessionContextState.active);
      expect(session.draftRefs, isEmpty);
      expect(session.lastStatus, AgentSessionLastStatus.idle);

      expect(process.writtenLines.length, linesBefore);
      expect(await harness.host.listSessions(), isEmpty);
    });

    test('prompt 发送 session/query，解析 PromptReceipt 并完整映射回合事件', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      final promptFuture = harness.host.prompt(sessionId, 'hello 世界');
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      expect(query['params'], <String, Object?>{
        'sessionId': sessionId,
        'contentBlocks': <Object?>[
          <String, Object?>{'type': 'text', 'text': 'hello 世界'},
        ],
      });
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'msg-1'},
      });
      final receipt = await promptFuture;
      expect(receipt.sessionId, sessionId);
      expect(receipt.kind, PromptKind.prompt);
      expect(receipt.messageId, 'msg-1');
      expect(receipt.commandId, isNull);
      expect(receipt.acceptedAt, isA<DateTime>());
      await pumpEventQueue();
      expect(harness.events.whereType<AssistantMessage>(), isEmpty);

      _emitSessionEvent(process, sessionId, 'turn/start', <String, Object?>{
        'turn': 1,
      }, seq: 1);
      _emitSessionEvent(
        process,
        sessionId,
        'assistant/message',
        <String, Object?>{
          'turn': 1,
          'step': 1,
          'message': <String, Object?>{
            'id': 'msg-1',
            'role': 'assistant',
            'content': <Object?>[
              <String, Object?>{'type': 'text', 'text': '正在查询'},
            ],
            'stopReason': 'tool-calls',
          },
          'usage': <String, Object?>{
            'inputTokens': 5,
            'outputTokens': 3,
            'totalTokens': 8,
          },
        },
        seq: 2,
      );
      _emitSessionEvent(process, sessionId, 'tool/call', <String, Object?>{
        'turn': 1,
        'step': 2,
        'callId': 'call-1',
        'name': 'mcp__legado__debug_source',
        'arguments': '{"url":"https://a"}',
      }, seq: 3);
      _emitSessionEvent(process, sessionId, 'tool/result', <String, Object?>{
        'turn': 1,
        'step': 2,
        'message': <String, Object?>{
          'role': 'tool',
          'toolCallId': 'call-1',
          'toolName': 'mcp__legado__debug_source',
          'content': <Object?>[
            <String, Object?>{'type': 'text', 'text': 'ok-result'},
          ],
          'isError': false,
        },
      }, seq: 4);
      _emitSessionEvent(process, sessionId, 'turn/end', <String, Object?>{
        'turn': 1,
        'reason': <String, Object?>{'kind': 'completed'},
      }, seq: 5);
      await pumpEventQueue();

      final turnEvents = harness.events.skip(1).toList();
      expect(_eventTypes(turnEvents), <Type>[
        SessionTurnStarted,
        AssistantMessage,
        ToolCallStarted,
        ToolResultReceived,
        SessionTurnEnded,
      ]);
      final startedEvent = turnEvents[0] as SessionTurnStarted;
      expect(startedEvent.sessionId, sessionId);
      expect(startedEvent.turn, 1);
      final assistant = turnEvents[1] as AssistantMessage;
      expect(assistant.sessionId, sessionId);
      expect(assistant.turn, 1);
      expect(assistant.text, '正在查询');
      final callEvent = turnEvents[2] as ToolCallStarted;
      expect(callEvent.sessionId, sessionId);
      expect(callEvent.turn, 1);
      final toolResult = turnEvents[3] as ToolResultReceived;
      expect(toolResult.sessionId, sessionId);
      final ended = turnEvents[4] as SessionTurnEnded;
      expect(ended.sessionId, sessionId);
      expect(ended.turn, 1);
      expect(ended.kind, SessionTurnEndKind.completed);
    });

    test('prompt 解析 command 回执', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      final promptFuture = harness.host.prompt(sessionId, '/help');
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'command', 'commandId': 'cmd-9'},
      });
      final receipt = await promptFuture;
      expect(receipt.kind, PromptKind.command);
      expect(receipt.commandId, 'cmd-9');
      expect(receipt.messageId, isNull);
    });

    test('prompt 校验：无会话、非当前会话、空文本均报错且不写 RPC', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final linesAtReady = process.writtenLines.length;

      await expectLater(
        harness.host.prompt('sess-x', 'hi'),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );
      expect(process.rpcsWithMethod('session/query'), isEmpty);

      final sessionId = (await harness.host.newSession()).session.id;
      await expectLater(
        harness.host.prompt('sess-other', 'hi'),
        throwsA(_hostError(AgentHostErrorCode.sessionNotFound)),
      );
      await expectLater(
        harness.host.prompt(sessionId, '   '),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );
      await expectLater(
        harness.host.prompt(sessionId, '\n\t'),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );
      expect(process.rpcsWithMethod('session/query'), isEmpty);
      expect(process.writtenLines.length, linesAtReady);
    });

    test(
      'prompt 错误响应：无 turn/start 时清空活动回合可重试；有 turn/start 时保持 busy 直到 turn/end',
      () async {
        final harness = await newHarness();
        await _startReady(harness, config);
        final process = harness.launcher.processes.single;
        final sessionId = (await harness.host.newSession()).session.id;

        // 第一次：错误且无 turn/start
        final first = harness.host.prompt(sessionId, 'one');
        await pumpEventQueue();
        final query1 = process.lastRpcWithMethod('session/query')!;
        process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': query1['id'],
          'error': <String, Object?>{
            'code': -32000,
            'message': 'nope',
            'data': <String, Object?>{'x': 1},
          },
        });
        await expectLater(
          first,
          throwsA(
            isA<AgentRpcException>()
                .having((e) => e.rpcCode, 'rpcCode', -32000)
                .having((e) => e.rpcMessage, 'rpcMessage', 'nope')
                .having((e) => e.method, 'method', 'session/query')
                .having((e) => e.rpcData, 'rpcData', <String, Object?>{'x': 1}),
          ),
        );

        // 可重试（非 busy）
        final second = harness.host.prompt(sessionId, 'two');
        await pumpEventQueue();
        final query2 = process.lastRpcWithMethod('session/query')!;
        expect(query2['id'], isNot(query1['id']));
        process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': query2['id'],
          'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-2'},
        });
        await second;

        // 第二次成功后活动回合保持（未收到 turn/end / idle）→ busy
        await expectLater(
          harness.host.prompt(sessionId, 'too-fast'),
          throwsA(_hostError(AgentHostErrorCode.hostBusy)),
        );
        process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'method': 'session.status',
          'params': <String, Object?>{'sessionId': sessionId, 'status': 'idle'},
        });
        await pumpEventQueue();

        // 第三次：turn/start 先到，再错误 → 回合保持活动
        final third = harness.host.prompt(sessionId, 'three');
        await pumpEventQueue();
        final query3 = process.lastRpcWithMethod('session/query')!;
        _emitSessionEvent(process, sessionId, 'turn/start', <String, Object?>{
          'turn': 4,
        }, seq: 1);
        await pumpEventQueue();
        process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': query3['id'],
          'error': <String, Object?>{'code': -32000, 'message': 'late-error'},
        });
        await expectLater(third, throwsA(isA<AgentRpcException>()));
        await expectLater(
          harness.host.prompt(sessionId, 'four'),
          throwsA(_hostError(AgentHostErrorCode.hostBusy)),
        );

        _emitSessionEvent(process, sessionId, 'turn/end', <String, Object?>{
          'turn': 4,
          'reason': <String, Object?>{'kind': 'completed'},
        }, seq: 2);
        await pumpEventQueue();
        final fourth = harness.host.prompt(sessionId, 'four');
        await pumpEventQueue();
        final query4 = process.lastRpcWithMethod('session/query')!;
        process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': query4['id'],
          'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-4'},
        });
        final receipt = await fourth;
        expect(receipt.messageId, 'm-4');
      },
    );

    test('活动回合期间 newSession/openSession/prompt 抛 hostBusy；session.status idle 清除活动回合', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      // prompt 成功（未收到 turn/start 或 turn/end）→ 仍算活动回合
      final first = harness.host.prompt(sessionId, 'hi');
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-1'},
      });
      await first;

      await expectLater(
        harness.host.newSession(),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await expectLater(
        harness.host.openSession('sess-x'),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await expectLater(
        harness.host.prompt(sessionId, 'again'),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );

      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'session.status',
        'params': <String, Object?>{
          'sessionId': sessionId,
          'status': 'running',
        },
      });
      await pumpEventQueue();
      final running = harness.events.whereType<SessionStatusChanged>().last;
      expect(running.sessionId, sessionId);
      expect(running.status, SessionStatus.running);
      expect(running.rawStatus, isNull);
      await expectLater(
        harness.host.prompt(sessionId, 'still-busy'),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );

      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'session.status',
        'params': <String, Object?>{'sessionId': sessionId, 'status': 'idle'},
      });
      await pumpEventQueue();
      final idle = harness.events.whereType<SessionStatusChanged>().last;
      expect(idle.status, SessionStatus.idle);
      expect(idle.rawStatus, isNull);

      // 活动回合已清除
      final second = harness.host.prompt(sessionId, 'ok-now');
      await pumpEventQueue();
      final query2 = process.lastRpcWithMethod('session/query')!;
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query2['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-2'},
      });
      expect((await second).messageId, 'm-2');

      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'session.status',
        'params': <String, Object?>{'sessionId': sessionId, 'status': 'paused'},
      });
      await pumpEventQueue();
      final unknown = harness.events.whereType<SessionStatusChanged>().last;
      expect(unknown.status, SessionStatus.unknown);
      expect(unknown.rawStatus, 'paused');
    });

    test(
      'openSession：resume 成功 active/resumed；失败 lost 且 notice 脱敏；非法 id；超时 lost',
      () async {
        final harness = await newHarness(
          resumeTimeout: const Duration(milliseconds: 80),
        );
        await _startReady(harness, config);
        final process = harness.launcher.processes.single;

        // 成功
        final okFuture = harness.host.openSession('sess-1');
        await pumpEventQueue();
        final resume = process.lastRpcWithMethod('session/resume')!;
        expect(resume['params'], <String, Object?>{'sessionId': 'sess-1'});
        process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': resume['id'],
          'result': <String, Object?>{},
        });
        final ok = await okFuture;
        expect(ok.contextState, AgentSessionContextState.active);
        expect(ok.resumed, isTrue);
        expect(ok.notice, isNull);
        expect(ok.session.id, 'sess-1');
        expect(ok.session.contextState, AgentSessionContextState.active);

        // 失败（错误文本里含秘密）
        final failFuture = harness.host.openSession('sess-2');
        await pumpEventQueue();
        final resume2 = process.lastRpcWithMethod('session/resume')!;
        process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': resume2['id'],
          'error': <String, Object?>{
            'code': -32603,
            'message':
                'session "sess-2" not found token=$_mcpToken key=$_apiKey',
          },
        });
        final failed = await failFuture;
        expect(failed.contextState, AgentSessionContextState.lost);
        expect(failed.resumed, isFalse);
        expect(failed.session.contextState, AgentSessionContextState.lost);
        expect(failed.notice, isNotNull);
        expect(failed.notice, contains('not found'));
        expect(failed.notice, isNot(contains(_mcpToken)));
        expect(failed.notice, isNot(contains(_apiKey)));
        expect(harness.host.state, AgentHostState.ready);

        // 非法 id
        final writtenBefore = process.writtenLines.length;
        await expectLater(
          harness.host.openSession('bad id!'),
          throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
        );
        expect(process.writtenLines.length, writtenBefore);

        // 超时
        final slow = await harness.host.openSession('sess-slow');
        expect(slow.contextState, AgentSessionContextState.lost);
        expect(slow.resumed, isFalse);
        expect(slow.notice, isNotNull);
        expect(harness.host.state, AgentHostState.ready);

        // 失败后仍可 prompt（当前会话）
        final promptFuture = harness.host.prompt('sess-slow', 'hi');
        await pumpEventQueue();
        final query = process.lastRpcWithMethod('session/query')!;
        process.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': query['id'],
          'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-x'},
        });
        expect((await promptFuture).messageId, 'm-x');
      },
    );
  });

  // ---------------------------------------------------------------------------
  group('审批与提问', () {
    test('approval/request → ApprovalRequested；respondApproval 精确回包；二次/未知 id 抛 invalidArgument', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_1',
        'method': 'approval/request',
        'params': <String, Object?>{
          'sessionId': sessionId,
          'toolName': 'pwsh',
          'callId': 'call-1',
          'reason': 'escalate sandbox',
        },
      });
      await pumpEventQueue();
      final event = harness.events.whereType<ApprovalRequested>().single;
      expect(event.requestId, RpcRequestId.fromWire('req_1'));
      expect(event.sessionId, sessionId);
      expect(event.toolName, 'pwsh');
      expect(event.callId, 'call-1');
      expect(event.reason, 'escalate sandbox');
      expect(event.approvalEventId, isNull);

      await harness.host.respondApproval(
        RpcRequestId.fromWire('req_1'),
        ApprovalDecision.allowedOnce,
      );
      expect(process.writtenJson().last, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_1',
        'result': <String, Object?>{'outcome': 'allowed-once'},
      });

      await expectLater(
        harness.host.respondApproval(
          RpcRequestId.fromWire('req_1'),
          ApprovalDecision.rejected,
        ),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );
      await expectLater(
        harness.host.respondApproval(
          RpcRequestId.fromWire('req_unknown'),
          ApprovalDecision.rejected,
        ),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );
      await pumpEventQueue();
      expect(harness.events.whereType<ApprovalRequested>(), hasLength(1));
    });

    test('approval/request 参数非法：回 JSON-RPC -32602 且不发事件、不登记挂起', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_bad',
        'method': 'approval/request',
        'params': <String, Object?>{'sessionId': 's1'},
      });
      await pumpEventQueue();
      expect(process.writtenJson().last, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_bad',
        'error': <String, Object?>{
          'code': -32602,
          'message': 'invalid approval/request params',
        },
      });
      expect(harness.events.whereType<ApprovalRequested>(), isEmpty);
      await expectLater(
        harness.host.respondApproval(
          RpcRequestId.fromWire('req_bad'),
          ApprovalDecision.allowedOnce,
        ),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );
    });

    test('user-question/ask → QuestionAsked 解析；answerQuestion 回包并立即发 QuestionAnswered；二次非法；取消分支', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_q1',
        'method': 'user-question/ask',
        'params': <String, Object?>{
          'requestId': 'biz-1',
          'sessionId': sessionId,
          'questions': <Object?>[
            <String, Object?>{
              'id': 'q1',
              'question': 'Which?',
              'header': 'Confirm',
              'detail': 'more info',
              'multiSelect': true,
              'options': <Object?>[
                <String, Object?>{'label': 'A'},
                <String, Object?>{'label': 'B', 'description': 'second'},
              ],
            },
          ],
        },
      });
      await pumpEventQueue();
      final asked = harness.events.whereType<QuestionAsked>().single;
      expect(asked.requestId, RpcRequestId.fromWire('req_q1'));
      expect(asked.businessRequestId, 'biz-1');
      expect(asked.sessionId, sessionId);
      expect(asked.questions, hasLength(1));
      final question = asked.questions.single;
      expect(question.id, 'q1');
      expect(question.question, 'Which?');
      expect(question.header, 'Confirm');
      expect(question.detail, 'more info');
      expect(question.multiSelect, isTrue);
      expect(question.options, <AgentQuestionOption>[
        const AgentQuestionOption(label: 'A'),
        const AgentQuestionOption(label: 'B', description: 'second'),
      ]);

      await harness.host.answerQuestion(
        RpcRequestId.fromWire('req_q1'),
        const QuestionAnswer(
          answers: <QuestionAnswerItem>[
            QuestionAnswerItem(id: 'q1', selected: <String>['A']),
          ],
        ),
      );
      expect(process.writtenJson().last, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_q1',
        'result': <String, Object?>{
          'answers': <Object?>[
            <String, Object?>{
              'id': 'q1',
              'selected': <String>['A'],
            },
          ],
        },
      });
      await pumpEventQueue();
      final answered = harness.events.whereType<QuestionAnswered>().single;
      expect(answered.requestId, RpcRequestId.fromWire('req_q1'));
      expect(answered.businessRequestId, 'biz-1');
      expect(answered.sessionId, sessionId);
      expect(answered.cancelled, isFalse);
      expect(answered.answers, const <QuestionAnswerItem>[
        QuestionAnswerItem(id: 'q1', selected: <String>['A']),
      ]);

      await expectLater(
        harness.host.answerQuestion(
          RpcRequestId.fromWire('req_q1'),
          QuestionAnswer.cancelled(),
        ),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );

      // 取消分支 + 可选字段缺省
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_q2',
        'method': 'user-question/ask',
        'params': <String, Object?>{
          'requestId': 'biz-2',
          'sessionId': sessionId,
          'questions': <Object?>[
            <String, Object?>{'id': 'q2', 'question': 'Q2'},
          ],
        },
      });
      await pumpEventQueue();
      final asked2 = harness.events.whereType<QuestionAsked>().last;
      final q2 = asked2.questions.single;
      expect(q2.id, 'q2');
      expect(q2.header, isNull);
      expect(q2.detail, isNull);
      expect(q2.options, isNull);
      expect(q2.multiSelect, isFalse);

      await harness.host.answerQuestion(
        RpcRequestId.fromWire('req_q2'),
        QuestionAnswer.cancelled(),
      );
      expect(process.writtenJson().last, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_q2',
        'result': <String, Object?>{'cancelled': true},
      });
      await pumpEventQueue();
      final cancelled = harness.events.whereType<QuestionAnswered>().last;
      expect(cancelled.cancelled, isTrue);
      expect(cancelled.answers, isEmpty);
    });

    test('其它带 id 的 server 请求回 JSON-RPC -32601，不发事件', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final eventsBefore = harness.events.length;

      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_x',
        'method': 'future/request',
        'params': <String, Object?>{},
      });
      await pumpEventQueue();
      expect(process.writtenJson().last, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req_x',
        'error': <String, Object?>{
          'code': -32601,
          'message': 'Method not found: future/request',
        },
      });
      expect(harness.events.length, eventsBefore);
    });

    test('畸形 session.event 通知：协议错误事件、不崩溃、后续正常；通知不回包', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;
      final writtenBefore = process.writtenLines.length;

      // 缺 event 字段
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'session.event',
        'params': <String, Object?>{'sessionId': sessionId},
      });
      await pumpEventQueue();
      final protocolErrors = harness.events
          .whereType<AgentHostProtocolError>()
          .toList();
      expect(protocolErrors, hasLength(1));
      expect(protocolErrors.single.code, AgentHostErrorCode.protocolError);
      expect(protocolErrors.single.framePreview, contains('sessionId'));
      expect(process.writtenLines.length, writtenBefore);

      // 畸形 data（turn 非 int）→ 空事件 + 诊断，不崩
      _emitSessionEvent(process, sessionId, 'turn/start', <String, Object?>{
        'turn': 'bad',
      }, seq: 1);
      await pumpEventQueue();
      expect(harness.events.whereType<SessionTurnStarted>(), isEmpty);
      expect(harness.host.protocolDiagnostics, isNotEmpty);

      // 后续正常事件仍可映射
      _emitSessionEvent(process, sessionId, 'turn/start', <String, Object?>{
        'turn': 2,
      }, seq: 2);
      await pumpEventQueue();
      expect(harness.events.whereType<SessionTurnStarted>().single.turn, 2);
      expect(process.writtenLines.length, writtenBefore);
    });
  });

  // ---------------------------------------------------------------------------
  group('协议与退出', () {
    test(
      '非法 JSON 行：AgentHostProtocolError（framePreview 脱敏截断）并继续处理后续行',
      () async {
        final harness = await newHarness();
        await _startReady(harness, config);
        final process = harness.launcher.processes.single;
        final sessionId = (await harness.host.newSession()).session.id;

        final longGarbage = '{not json $_apiKey $_mcpToken ${'z' * 400}';
        process.emitLine(longGarbage);
        await pumpEventQueue();
        final error = harness.events.whereType<AgentHostProtocolError>().single;
        expect(error.code, AgentHostErrorCode.protocolError);
        expect(error.message, contains('invalid JSON'));
        expect(error.framePreview, isNotNull);
        expect(error.framePreview, isNot(contains(_apiKey)));
        expect(error.framePreview, isNot(contains(_mcpToken)));
        expect(
          error.framePreview!.length,
          lessThanOrEqualTo(AgentHostLimits.maxProtocolFramePreviewChars + 1),
        );

        // 宿主继续工作
        _emitSessionEvent(process, sessionId, 'turn/start', <String, Object?>{
          'turn': 1,
        }, seq: 1);
        await pumpEventQueue();
        expect(harness.events.whereType<SessionTurnStarted>(), hasLength(1));
        expect(harness.host.state, AgentHostState.ready);
      },
    );

    test('超长帧（oversized）：协议错误并终止会话（AgentHostExited expected:false）', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      process.emitLine('oversized-frame-preview', oversized: true);
      await pumpEventQueue();
      final protocolError = harness.events
          .whereType<AgentHostProtocolError>()
          .single;
      expect(protocolError.message, contains('maxFrameBytes'));
      expect(protocolError.framePreview, 'oversized-frame-preview');

      await pumpEventQueue();
      expect(process.terminated, isTrue);
      final exited = harness.events.whereType<AgentHostExited>().single;
      expect(exited.expected, isFalse);
      expect(exited.exitCode, 1);
      expect(exited.signal, isNull);
      expect(harness.host.state, AgentHostState.stopped);
    });

    test(
      '超长帧且已有活动回合：同步退出 ready 并补发恰好一个 interrupted，等待退出期间拒绝新操作，可重新 start',
      () async {
        final harness = await newHarness(
          terminateGrace: const Duration(milliseconds: 400),
          killWait: const Duration(milliseconds: 100),
        );
        await _startReady(harness, config);
        final process = harness.launcher.processes.single;
        final sessionId = (await harness.host.newSession()).session.id;

        final promptFuture = harness.host.prompt(sessionId, 'long-running');
        promptFuture.ignore();
        await pumpEventQueue();
        final promptError = expectLater(
          promptFuture,
          throwsA(
            isA<AgentHostExitedException>().having(
              (e) => e.expected,
              'expected',
              isFalse,
            ),
          ),
        );
        _emitSessionEvent(process, sessionId, 'turn/start', <String, Object?>{
          'turn': 3,
        }, seq: 1);
        await pumpEventQueue();
        expect(harness.events.whereType<SessionTurnStarted>(), hasLength(1));

        // 延迟退出：terminate 不立即完成
        process.exitOnTerminate = false;
        process.emitLine('oversized-frame-preview', oversized: true);
        await pumpEventQueue();
        await promptError;

        // 同步阶段：已退出 ready、capabilities none、回合已补发、退出事件尚未发出
        expect(harness.host.state, AgentHostState.stopped);
        expect(harness.host.capabilities, AgentCapabilities.none);
        final turnEnded = harness.events.whereType<SessionTurnEnded>().toList();
        expect(turnEnded, hasLength(1));
        expect(turnEnded.single.sessionId, sessionId);
        expect(turnEnded.single.turn, 3);
        expect(turnEnded.single.kind, SessionTurnEndKind.interrupted);
        expect(harness.events.whereType<AgentHostExited>(), isEmpty);

        // 等待退出期间不接新工作、不再发起新启动
        await expectLater(
          harness.host.newSession(),
          throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
        );
        await expectLater(
          harness.host.openSession(sessionId),
          throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
        );
        await expectLater(
          harness.host.prompt(sessionId, 'after-violation'),
          throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
        );
        await expectLater(
          harness.host.start(config),
          throwsA(_hostError(AgentHostErrorCode.hostBusy)),
        );

        // 再次超长帧不重复触发终止流程/协议错误
        process.emitLine('oversized-frame-preview-2', oversized: true);
        await pumpEventQueue();
        expect(process.terminateCalls, 1);
        expect(
          harness.events.whereType<AgentHostProtocolError>(),
          hasLength(1),
        );

        // 在 terminateGrace 内退出：终止流程收尾
        process.exit(1);
        await pumpEventQueue();

        final exited = harness.events.whereType<AgentHostExited>().single;
        expect(exited.expected, isFalse);
        expect(exited.exitCode, 1);
        expect(harness.events.whereType<SessionTurnEnded>(), hasLength(1));
        final types = _eventTypes(harness.events);
        expect(
          types.indexOf(SessionTurnEnded),
          lessThan(types.indexOf(AgentHostExited)),
        );
        expect(harness.host.state, AgentHostState.stopped);

        // 异常终止后可重新 start
        final info = await _startReady(harness, config);
        expect(info.serverVersion, _serverVersion);
        expect(harness.host.state, AgentHostState.ready);
        expect(harness.host.capabilities, AgentCapabilities.sdkProfile);
        expect(harness.launcher.processes, hasLength(2));
      },
    );

    test(
      '超长帧无活动回合：不补发 SessionTurnEnded；close 并发汇合同一终止流程，不重复终止/事件',
      () async {
        final harness = await newHarness(
          terminateGrace: const Duration(milliseconds: 80),
          killWait: const Duration(milliseconds: 80),
        );
        await _startReady(harness, config);
        final process = harness.launcher.processes.single;
        process.exitOnTerminate = false;

        process.emitLine('oversized-frame-preview', oversized: true);
        await pumpEventQueue();
        expect(harness.host.state, AgentHostState.stopped);
        expect(harness.host.capabilities, AgentCapabilities.none);
        expect(process.terminateCalls, 1);
        expect(harness.events.whereType<SessionTurnEnded>(), isEmpty);

        final closeFuture = harness.host.close();
        expect(harness.host.state, AgentHostState.closing);
        await closeFuture;
        await pumpEventQueue();

        expect(harness.host.state, AgentHostState.closed);
        expect(harness.host.capabilities, AgentCapabilities.none);
        expect(harness.eventsDone, isTrue);
        // 仅一次终止流程：terminate 一次、超时后 killTree 一次、不发 shutdown RPC
        expect(process.terminateCalls, 1);
        expect(process.killTreeCalls, 1);
        expect(process.rpcsWithMethod('shutdown'), isEmpty);
        expect(harness.events.whereType<SessionTurnEnded>(), isEmpty);
        final exited = harness.events.whereType<AgentHostExited>().single;
        expect(exited.expected, isFalse);
        expect(exited.exitCode, 1);
        expect(
          harness.events.whereType<AgentHostProtocolError>(),
          hasLength(1),
        );
      },
    );

    test(
      '超长帧后 stopAndRestart 并发：等待同一终止流程并成功重启，不重复终止/事件',
      () async {
        final harness = await newHarness(
          terminateGrace: const Duration(milliseconds: 80),
          killWait: const Duration(milliseconds: 80),
        );
        await _startReady(harness, config);
        final process1 = harness.launcher.processes.single;
        final sessionId = (await harness.host.newSession()).session.id;

        final promptFuture = harness.host.prompt(sessionId, 'long-running');
        promptFuture.ignore();
        await pumpEventQueue();
        final promptError = expectLater(
          promptFuture,
          throwsA(
            isA<AgentHostExitedException>().having(
              (e) => e.expected,
              'expected',
              isFalse,
            ),
          ),
        );
        process1.exitOnTerminate = false;

        process1.emitLine('oversized-frame-preview', oversized: true);
        await pumpEventQueue();
        await promptError;
        expect(harness.host.state, AgentHostState.stopped);
        expect(
          harness.events.whereType<SessionTurnEnded>(),
          hasLength(1),
        );

        final restartFuture = harness.host.stopAndRestart();
        expect(harness.host.state, AgentHostState.restarting);
        await expectLater(
          harness.host.prompt(sessionId, 'busy'),
          throwsA(_hostError(AgentHostErrorCode.hostBusy)),
        );

        await harness.launcher.waitForLaunch(2);
        final process2 = harness.launcher.processes.last;
        await pumpEventQueue();
        expect(process1.terminateCalls, 1);
        expect(process1.killTreeCalls, 1);
        expect(process1.rpcsWithMethod('shutdown'), isEmpty);

        _answerInitialize(process2);
        final info2 = await restartFuture;
        await pumpEventQueue();

        expect(info2.process.processId, process2.pid);
        expect(harness.host.state, AgentHostState.ready);
        expect(harness.host.capabilities, AgentCapabilities.sdkProfile);
        expect(
          _eventTypes(harness.events.skip(1)),
          <Type>[
            AgentHostProtocolError,
            SessionTurnEnded,
            AgentHostExited,
            AgentHostStarted,
          ],
        );
        final exited = harness.events.whereType<AgentHostExited>().single;
        expect(exited.expected, isFalse);
        expect(exited.exitCode, 1);

        // 重启后新会话可用
        final newSessionId = (await harness.host.newSession()).session.id;
        final secondPrompt = harness.host.prompt(newSessionId, 'fresh');
        await pumpEventQueue();
        final query = process2.rpcsWithMethod('session/query').single;
        process2.emitJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': query['id'],
          'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-9'},
        });
        expect((await secondPrompt).messageId, 'm-9');
      },
    );

    test('非预期退出：先补 SessionTurnEnded(interrupted)，再 AgentHostExited(expected:false, exitCode, 脱敏 stderrTail)，挂起 RPC 收敛', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      final promptFuture = harness.host.prompt(sessionId, 'hi');
      promptFuture.ignore();
      await pumpEventQueue();
      expect(process.rpcsWithMethod('session/query'), hasLength(1));

      process.emitStderr('first $_apiKey\n');
      process.emitStderr('${'y' * 90000}\n');
      process.emitStderr('tail-marker-$_mcpToken\n');
      await pumpEventQueue();

      final promptError = expectLater(
        promptFuture,
        throwsA(
          isA<AgentHostExitedException>()
              .having((e) => e.expected, 'expected', isFalse)
              .having((e) => e.exitCode, 'exitCode', 3),
        ),
      );
      process.exit(3);
      await pumpEventQueue();
      await promptError;

      final afterStarted = harness.events.skip(1).toList();
      expect(_eventTypes(afterStarted), <Type>[
        SessionTurnEnded,
        AgentHostExited,
      ]);
      final ended = afterStarted[0] as SessionTurnEnded;
      expect(ended.sessionId, sessionId);
      expect(ended.turn, 0);
      expect(ended.kind, SessionTurnEndKind.interrupted);

      final exited = afterStarted[1] as AgentHostExited;
      expect(exited.expected, isFalse);
      expect(exited.exitCode, 3);
      expect(exited.signal, isNull);
      expect(exited.stderrTail, isNotNull);
      expect(
        exited.stderrTail!.length,
        lessThanOrEqualTo(AgentHostLimits.maxStderrTailChars),
      );
      expect(exited.stderrTail, contains('tail-marker-'));
      expect(exited.stderrTail, isNot(contains(_apiKey)));
      expect(exited.stderrTail, isNot(contains(_mcpToken)));
      expect(harness.host.state, AgentHostState.stopped);
      expect(harness.host.capabilities, AgentCapabilities.none);

      // 非预期退出后可重新 start
      final info = await _startReady(harness, config);
      expect(info.serverVersion, _serverVersion);
      expect(harness.host.state, AgentHostState.ready);
      expect(harness.launcher.processes, hasLength(2));
    });

    test('stderr 环形缓冲：只保留尾部内容（早期文本被淘汰）', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      process.emitStderr('EARLY-MARKER-${'a' * 1000}\n');
      process.emitStderr('${'b' * 70000}\n');
      await pumpEventQueue();
      process.exit(2);
      await pumpEventQueue();

      final exited = harness.events.whereType<AgentHostExited>().single;
      expect(exited.exitCode, 2);
      expect(exited.expected, isFalse);
      expect(exited.stderrTail, isNot(contains('EARLY-MARKER-')));
      expect(exited.stderrTail, contains('b' * 100));
    });
  });

  // ---------------------------------------------------------------------------
  group('stopAndRestart 与 close', () {
    test('stopAndRestart 事件顺序、重启、旧挂起 RPC 以 expected:true 拒绝、会话置空', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process1 = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      final promptFuture = harness.host.prompt(sessionId, 'long-running');
      promptFuture.ignore();
      await pumpEventQueue();
      expect(process1.rpcsWithMethod('session/query'), hasLength(1));

      final promptError = expectLater(
        promptFuture,
        throwsA(
          isA<AgentHostExitedException>().having(
            (e) => e.expected,
            'expected',
            isTrue,
          ),
        ),
      );
      final restartFuture = harness.host.stopAndRestart();
      expect(harness.host.state, AgentHostState.restarting);

      // 发起第二次 launch：回应 initialize
      await harness.launcher.waitForLaunch(2);
      final process2 = harness.launcher.processes.last;
      expect(harness.launcher.processes, hasLength(2));
      await pumpEventQueue();
      expect(process1.rpcsWithMethod('shutdown'), hasLength(1));
      expect(process1.stdinClosed, isTrue);
      _answerInitialize(process2);
      final info2 = await restartFuture;
      await promptError;
      await pumpEventQueue();

      expect(info2.process.processId, process2.pid);
      expect(harness.host.state, AgentHostState.ready);
      expect(harness.host.capabilities, AgentCapabilities.sdkProfile);

      final afterStarted = harness.events.skip(1).toList();
      expect(_eventTypes(afterStarted), <Type>[
        SessionTurnEnded,
        AgentHostExited,
        AgentHostStarted,
      ]);
      final ended = afterStarted[0] as SessionTurnEnded;
      expect(ended.sessionId, sessionId);
      expect(ended.kind, SessionTurnEndKind.interrupted);
      final exited = afterStarted[1] as AgentHostExited;
      expect(exited.expected, isTrue);
      expect(exited.exitCode, 0);
      expect((afterStarted[2] as AgentHostStarted).info, info2);

      // 当前会话置空：prompt 旧会话 id 抛 invalidArgument
      await expectLater(
        harness.host.prompt(sessionId, 'after-restart'),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );
      // 新会话可用
      final newSessionId = (await harness.host.newSession()).session.id;
      final secondPrompt = harness.host.prompt(newSessionId, 'fresh');
      await pumpEventQueue();
      final query = process2.rpcsWithMethod('session/query').single;
      process2.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-9'},
      });
      expect((await secondPrompt).messageId, 'm-9');
    });

    test('stopAndRestart 进行中：prompt/newSession/openSession/stopAndRestart 抛 hostBusy', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final sessionId = (await harness.host.newSession()).session.id;

      final restartFuture = harness.host.stopAndRestart();
      expect(harness.host.state, AgentHostState.restarting);

      await expectLater(
        harness.host.prompt(sessionId, 'busy'),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await expectLater(
        harness.host.newSession(),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await expectLater(
        harness.host.openSession('sess-x'),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await expectLater(
        harness.host.stopAndRestart(),
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );

      await harness.launcher.waitForLaunch(2);
      await pumpEventQueue();
      _answerInitialize(harness.launcher.processes.last);
      final info = await restartFuture;
      expect(info.process.processId, harness.launcher.processes.last.pid);
      expect(harness.host.state, AgentHostState.ready);
    });

    test('close 幂等：仅一次 AgentHostExited(expected:true)，events 流 done，状态 closed，之后全部抛 hostClosed', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      final promptFuture = harness.host.prompt(sessionId, 'hi');
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-1'},
      });
      await promptFuture;

      await harness.host.close();
      await harness.host.close(); // 幂等
      await pumpEventQueue();

      expect(harness.host.state, AgentHostState.closed);
      expect(harness.host.capabilities, AgentCapabilities.none);
      expect(harness.eventsDone, isTrue);

      final afterStarted = harness.events.skip(1).toList();
      expect(_eventTypes(afterStarted), <Type>[
        SessionTurnEnded,
        AgentHostExited,
      ]);
      expect(
        (afterStarted[0] as SessionTurnEnded).kind,
        SessionTurnEndKind.interrupted,
      );
      expect((afterStarted[0] as SessionTurnEnded).sessionId, sessionId);
      final exited = afterStarted[1] as AgentHostExited;
      expect(exited.expected, isTrue);
      expect(exited.exitCode, 0);
      expect(harness.events.whereType<AgentHostExited>(), hasLength(1));

      await expectLater(
        harness.host.start(config),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await expectLater(
        harness.host.newSession(),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await expectLater(
        harness.host.openSession('sess-1'),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await expectLater(
        harness.host.prompt(sessionId, 'x'),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await expectLater(
        harness.host.listSessions(),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await expectLater(
        harness.host.stopAndRestart(),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await expectLater(
        harness.host.respondApproval(
          RpcRequestId.fromWire('r'),
          ApprovalDecision.rejected,
        ),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await expectLater(
        harness.host.answerQuestion(
          RpcRequestId.fromWire('q'),
          QuestionAnswer.cancelled(),
        ),
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await harness.host.close(); // closed 后 close 仍不抛
    });

    test(
      'close 时挂起 RPC 以 AgentHostExitedException(expected:true) 收敛，不悬挂',
      () async {
        final harness = await newHarness();
        await _startReady(harness, config);
        final sessionId = (await harness.host.newSession()).session.id;

        final promptFuture = harness.host.prompt(sessionId, 'pending');
        promptFuture.ignore();
        await pumpEventQueue();
        final promptError = expectLater(
          promptFuture,
          throwsA(
            isA<AgentHostExitedException>()
                .having((e) => e.expected, 'expected', isTrue)
                .having((e) => e.exitCode, 'exitCode', 0),
          ),
        );
        await harness.host.close();
        await promptError;
        await pumpEventQueue();

        expect(harness.host.state, AgentHostState.closed);
        expect(harness.host.capabilities, AgentCapabilities.none);
        final afterStarted = harness.events.skip(1).toList();
        expect(_eventTypes(afterStarted), <Type>[
          SessionTurnEnded,
          AgentHostExited,
        ]);
        expect((afterStarted[1] as AgentHostExited).expected, isTrue);
      },
    );

    test('未启动时 close：不发 AgentHostExited，状态 closed，events done', () async {
      final harness = await newHarness();
      await harness.host.close();
      await pumpEventQueue();
      expect(harness.host.state, AgentHostState.closed);
      expect(harness.events, isEmpty);
      expect(harness.eventsDone, isTrue);
      expect(harness.launcher.calls, isEmpty);
    });

    test('stopAndRestart 后再次非预期退出与再次 restart 仍可工作', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final p1 = harness.launcher.processes.single;

      final rf = harness.host.stopAndRestart();
      await harness.launcher.waitForLaunch(2);
      await pumpEventQueue();
      _answerInitialize(harness.launcher.processes.last);
      await rf;
      expect(p1.rpcsWithMethod('shutdown'), hasLength(1));

      final p2 = harness.launcher.processes.last;
      p2.exit(7);
      await pumpEventQueue();
      final exited = harness.events.whereType<AgentHostExited>().last;
      expect(exited.expected, isFalse);
      expect(exited.exitCode, 7);
      expect(harness.host.state, AgentHostState.stopped);

      final info = await _startReady(harness, config);
      expect(info.process.processId, harness.launcher.processes.last.pid);
      expect(harness.launcher.processes, hasLength(3));
    });

    test(
      'start 在 initialize 期间被 close：不产生 AgentHostStarted，进程被杀，start 以错误收敛',
      () async {
        final harness = await newHarness();
        final started = await _beginStart(harness, config);
        final process = started.process;
        final failure = expectLater(
          started.future,
          throwsA(isA<AgentHostException>()),
        );

        await harness.host.close();
        await failure;
        await pumpEventQueue();

        expect(harness.host.state, AgentHostState.closed);
        expect(process.killed, isTrue);
        expect(harness.events.whereType<AgentHostStarted>(), isEmpty);
      },
    );
  });

  group('子进程环境与脱敏', () {
    test('子进程环境过滤父凭据键与权威键，显式配置值生效（大小写不敏感）', () {
      final env = SdkAgentHost.buildChildEnvironment(
        config,
        parentEnvironment: <String, String>{
          'PATH': '/usr/bin',
          'UNRELATED_VAR': 'kept',
          'DEEPSEEK_API_KEY': 'parent-leak-key',
          'deepseek_api_key': 'lower-case-leak',
          'DSH_HOME': r'C:\parent\home',
          'dsh_home': r'C:\parent\home-lower',
          'DSH_TELEMETRY_MODE': 'FULL',
          'dsh_telemetry_mode': 'CUSTOM',
          'DSH_TELEMETRY_DISABLED': '0',
          'DEEPSEEK_BASE_URL': 'https://parent-base',
          'HTTPS_PROXY': 'http://parent-proxy',
        },
      );

      expect(env['PATH'], '/usr/bin');
      expect(env['UNRELATED_VAR'], 'kept');
      expect(
        env.keys.where((k) => k.toLowerCase() == 'deepseek_api_key'),
        isEmpty,
      );
      expect(env['DSH_HOME'], '/custom/home');
      expect(
        env.keys.where((k) => k.toLowerCase() == 'dsh_home'),
        hasLength(1),
      );
      expect(env['DSH_TELEMETRY_MODE'], 'DISABLED');
      expect(
        env.keys.where((k) => k.toLowerCase() == 'dsh_telemetry_disabled'),
        isEmpty,
      );
      expect(
        env.keys.where((k) => k.toLowerCase() == 'deepseek_base_url'),
        isEmpty,
      );
      expect(env.keys.where((k) => k.toLowerCase() == 'https_proxy'), isEmpty);
      expect(env['LEGADO_TEST_EXTRA'], 'extra-value');
    });

    test('子进程环境：自定义 credentialRef 的父值同样被过滤，仅使用显式 apiKey', () {
      final custom = ResolvedAgentLaunchConfig(
        runtime: config.runtime,
        model: const AgentModelConfig(credentialRef: 'CUSTOM_API_KEY'),
        dshHome: config.dshHome,
        workingDirectory: config.workingDirectory,
        patchesDirectory: config.patchesDirectory,
        mcpEndpoint: config.mcpEndpoint,
        mcpToken: config.mcpToken,
        apiKey: config.apiKey,
        environment: const <String, String>{
          'CUSTOM_API_KEY': 'explicit-child-key',
        },
      );
      final env = SdkAgentHost.buildChildEnvironment(
        custom,
        parentEnvironment: const <String, String>{
          'CUSTOM_API_KEY': 'parent-leak',
          'DEEPSEEK_API_KEY': 'parent-leak-2',
          'custom_api_key': 'parent-leak-3',
        },
      );
      expect(
        env.keys.where((k) => k.toLowerCase() == 'custom_api_key'),
        hasLength(1),
      );
      expect(env['CUSTOM_API_KEY'], 'explicit-child-key');
      expect(
        env.keys.where((k) => k.toLowerCase() == 'deepseek_api_key'),
        isEmpty,
      );
    });

    test('initialize 错误 rpcMessage 脱敏：原样/URL 编码/大小写变体不含明文', () async {
      final harness = await newHarness();
      final secretWithSymbols = 'sk-test/plus+key=SECRET-3';
      final customConfig = ResolvedAgentLaunchConfig(
        runtime: config.runtime,
        model: const AgentModelConfig(),
        dshHome: config.dshHome,
        workingDirectory: config.workingDirectory,
        patchesDirectory: config.patchesDirectory,
        mcpEndpoint: config.mcpEndpoint,
        mcpToken: _mcpToken,
        apiKey: secretWithSymbols,
        environment: const <String, String>{},
      );
      final started = await _beginStart(harness, customConfig);
      final requestId = started.process.rpcsWithMethod('initialize').last['id'];
      started.process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': requestId,
        'error': <String, Object?>{
          'code': -32603,
          'message':
              'provider failed: key=$secretWithSymbols '
              'encoded=${Uri.encodeComponent(secretWithSymbols)} '
              'query=${Uri.encodeQueryComponent(secretWithSymbols)} '
              'upper=${secretWithSymbols.toUpperCase()} token=$_mcpToken',
        },
      });

      await expectLater(
        started.future,
        throwsA(
          isA<AgentRpcException>().having(
            (e) => e.rpcMessage,
            'rpcMessage',
            allOf(
              contains('***'),
              isNot(contains(secretWithSymbols)),
              isNot(contains(Uri.encodeComponent(secretWithSymbols))),
              isNot(contains('SECRET-3')),
              isNot(contains(_mcpToken)),
            ),
          ),
        ),
      );
      expect(harness.host.state, AgentHostState.stopped);
    });

    test(
      'session 事件文本脱敏：assistant 文本、tool 参数/结果、turn 错误均不含秘密且先脱敏再截断',
      () async {
        final harness = await newHarness();
        await _startReady(harness, config);
        final process = harness.launcher.processes.single;
        final sessionId = (await harness.host.newSession()).session.id;

        final longArgs = '{"key":"$_apiKey","pad":"${'x' * 1200}"}';
        _emitSessionEvent(
          process,
          sessionId,
          'assistant/message',
          <String, Object?>{
            'turn': 1,
            'step': 1,
            'message': <String, Object?>{
              'id': 'msg-1',
              'role': 'assistant',
              'content': <Object?>[
                <String, Object?>{'type': 'text', 'text': 'key=$_apiKey raw'},
              ],
              'stopReason': 'tool-calls',
            },
          },
          seq: 1,
        );
        _emitSessionEvent(process, sessionId, 'tool/call', <String, Object?>{
          'turn': 1,
          'step': 1,
          'callId': 'call-1',
          'name': 'pwsh',
          'arguments': longArgs,
        }, seq: 2);
        _emitSessionEvent(process, sessionId, 'tool/result', <String, Object?>{
          'turn': 1,
          'step': 1,
          'message': <String, Object?>{
            'role': 'tool',
            'toolCallId': 'call-1',
            'toolName': 'pwsh',
            'content': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': 'leaked $_mcpToken ${Uri.encodeComponent(_mcpToken)}',
              },
            ],
            'isError': true,
          },
        }, seq: 3);
        _emitSessionEvent(process, sessionId, 'turn/end', <String, Object?>{
          'turn': 1,
          'reason': <String, Object?>{
            'kind': 'error',
            'error': <String, Object?>{
              'message': 'provider error key=$_apiKey token=$_mcpToken',
            },
          },
        }, seq: 4);
        await pumpEventQueue();

        final assistant = harness.events.whereType<AssistantMessage>().single;
        expect(assistant.text, isNot(contains(_apiKey)));
        expect(assistant.text, contains('***'));

        final toolCall = harness.events.whereType<ToolCallStarted>().single;
        expect(toolCall.argumentsPreview, isNot(contains(_apiKey)));
        expect(toolCall.argumentsPreview, isNot(contains('SECRET-1')));
        expect(toolCall.argumentsPreview, contains('***'));
        expect(toolCall.argumentsPreview, contains('…'));

        final result = harness.events.whereType<ToolResultReceived>().single;
        expect(result.textPreview, isNot(contains(_mcpToken)));
        expect(
          result.textPreview,
          isNot(contains(Uri.encodeComponent(_mcpToken))),
        );
        expect(result.textPreview, contains('***'));

        final ended = harness.events.whereType<SessionTurnEnded>().single;
        expect(ended.errorMessage, isNotNull);
        expect(ended.errorMessage, isNot(contains(_apiKey)));
        expect(ended.errorMessage, isNot(contains(_mcpToken)));
        expect(ended.errorMessage, contains('***'));
      },
    );
  });

  group('挂起上限与写入失败', () {
    Future<void> emitApproval(
      _FakeAgentProcess process,
      String id, {
      String? reason,
    }) {
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': 'approval/request',
        'params': <String, Object?>{
          'sessionId': 's1',
          'toolName': 'pwsh',
          'callId': 'call-$id',
          'reason': reason ?? 'escalate sandbox',
        },
      });
      return pumpEventQueue();
    }

    Future<void> emitQuestion(_FakeAgentProcess process, String id) {
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': 'user-question/ask',
        'params': <String, Object?>{
          'requestId': 'biz-$id',
          'sessionId': 's1',
          'questions': <Object?>[
            <String, Object?>{
              'id': 'q1',
              'question': '选哪个？',
              'options': <Object?>[
                <String, Object?>{'label': 'A'},
              ],
            },
          ],
        },
      });
      return pumpEventQueue();
    }

    test('approval 挂起数上限 64：超限请求回 JSON-RPC -32000 且不发事件；释放后新请求可登记', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      await harness.host.newSession();

      for (var i = 0; i < SdkAgentHost.maxPendingRequests; i++) {
        await emitApproval(process, 'req-$i');
      }
      expect(
        harness.events.whereType<ApprovalRequested>(),
        hasLength(SdkAgentHost.maxPendingRequests),
      );

      await emitApproval(process, 'req-overflow');
      expect(process.writtenJson().last, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req-overflow',
        'error': <String, Object?>{
          'code': -32000,
          'message': 'too many pending approval requests',
        },
      });
      expect(
        harness.events.whereType<ApprovalRequested>(),
        hasLength(SdkAgentHost.maxPendingRequests),
      );

      await harness.host.respondApproval(
        RpcRequestId.fromWire('req-0'),
        ApprovalDecision.rejected,
      );
      await emitApproval(process, 'req-after-free');
      expect(
        harness.events.whereType<ApprovalRequested>(),
        hasLength(SdkAgentHost.maxPendingRequests + 1),
      );
    });

    test('question 挂起数上限 64：超限请求回 JSON-RPC -32000 且不发事件', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      await harness.host.newSession();

      for (var i = 0; i < SdkAgentHost.maxPendingRequests; i++) {
        await emitQuestion(process, 'q-$i');
      }
      expect(
        harness.events.whereType<QuestionAsked>(),
        hasLength(SdkAgentHost.maxPendingRequests),
      );

      await emitQuestion(process, 'q-overflow');
      expect(process.writtenJson().last, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 'q-overflow',
        'error': <String, Object?>{
          'code': -32000,
          'message': 'too many pending question requests',
        },
      });
      expect(
        harness.events.whereType<QuestionAsked>(),
        hasLength(SdkAgentHost.maxPendingRequests),
      );
    });

    test('respondApproval 写入失败保留 pending，可重试成功；answerQuestion 同理', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      await harness.host.newSession();

      await emitApproval(process, 'req-w');
      process.failWrites = true;
      await expectLater(
        harness.host.respondApproval(
          RpcRequestId.fromWire('req-w'),
          ApprovalDecision.allowedOnce,
        ),
        throwsA(isA<StateError>()),
      );
      process.failWrites = false;
      await harness.host.respondApproval(
        RpcRequestId.fromWire('req-w'),
        ApprovalDecision.allowedOnce,
      );
      expect(process.writtenJson().last, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 'req-w',
        'result': <String, Object?>{'outcome': 'allowed-once'},
      });
      await expectLater(
        harness.host.respondApproval(
          RpcRequestId.fromWire('req-w'),
          ApprovalDecision.rejected,
        ),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );

      await emitQuestion(process, 'q-w');
      process.failWrites = true;
      await expectLater(
        harness.host.answerQuestion(
          RpcRequestId.fromWire('q-w'),
          const QuestionAnswer(cancelled: true),
        ),
        throwsA(isA<StateError>()),
      );
      process.failWrites = false;
      await harness.host.answerQuestion(
        RpcRequestId.fromWire('q-w'),
        const QuestionAnswer(cancelled: true),
      );
      await expectLater(
        harness.host.answerQuestion(
          RpcRequestId.fromWire('q-w'),
          const QuestionAnswer(cancelled: true),
        ),
        throwsA(_hostError(AgentHostErrorCode.invalidArgument)),
      );
      expect(harness.events.whereType<QuestionAnswered>(), hasLength(1));
      expect(
        harness.events.whereType<QuestionAnswered>().single.cancelled,
        isTrue,
      );
    });

    test('approval/request 与 user-question/ask 的文本字段脱敏（reason 含秘密）', () async {
      final harness = await newHarness();
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      await emitApproval(
        process,
        'req-s',
        reason: 'use key=$_apiKey token=$_mcpToken please',
      );
      final approval = harness.events.whereType<ApprovalRequested>().single;
      expect(approval.reason, isNot(contains(_apiKey)));
      expect(approval.reason, isNot(contains(_mcpToken)));
      expect(approval.reason, contains('***'));

      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 'q-s',
        'method': 'user-question/ask',
        'params': <String, Object?>{
          'requestId': 'biz-q-s',
          'sessionId': sessionId,
          'questions': <Object?>[
            <String, Object?>{
              'id': 'q1',
              'question': 'key=$_apiKey 是什么？',
              'detail': 'token=$_mcpToken',
            },
          ],
        },
      });
      await pumpEventQueue();
      final asked = harness.events.whereType<QuestionAsked>().single;
      expect(asked.questions.single.question, isNot(contains(_apiKey)));
      expect(asked.questions.single.detail, isNot(contains(_mcpToken)));
    });
  });

  // ---------------------------------------------------------------------------
  group('空会话历史探测（sessionHasHistory）', () {
    test('probe 返回 false：跳过 session/resume，active/resumed=false，保留当前会话可 prompt', () async {
      final probed = <String>[];
      final harness = await newHarness(
        sessionHasHistory: (sessionId) async {
          probed.add(sessionId);
          return false;
        },
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final opened = await harness.host.openSession('sess-empty');
      expect(probed, <String>['sess-empty']);
      expect(opened.session.id, 'sess-empty');
      expect(opened.contextState, AgentSessionContextState.active);
      expect(opened.session.contextState, AgentSessionContextState.active);
      expect(opened.resumed, isFalse);
      expect(opened.notice, isNull);
      expect(process.rpcsWithMethod('session/resume'), isEmpty);

      final promptFuture = harness.host.prompt('sess-empty', 'hello');
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      expect((query['params'] as Map)['sessionId'], 'sess-empty');
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-empty'},
      });
      expect((await promptFuture).messageId, 'm-empty');
    });

    test('probe 返回 true 或抛错：保守真实 session/resume，成功 active、失败 lost 不伪装空会话', () async {
      var probeThrows = false;
      final harness = await newHarness(
        sessionHasHistory: (sessionId) async {
          if (probeThrows) throw StateError('probe failed');
          return true;
        },
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final okFuture = harness.host.openSession('sess-history-ok');
      await pumpEventQueue();
      final resume = process.lastRpcWithMethod('session/resume')!;
      expect(resume['params'], <String, Object?>{'sessionId': 'sess-history-ok'});
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': resume['id'],
        'result': <String, Object?>{},
      });
      final ok = await okFuture;
      expect(ok.resumed, isTrue);
      expect(ok.contextState, AgentSessionContextState.active);

      final failFuture = harness.host.openSession('sess-history-lost');
      await pumpEventQueue();
      final resumeFail = process.lastRpcWithMethod('session/resume')!;
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': resumeFail['id'],
        'error': <String, Object?>{
          'code': -32603,
          'message': 'session "sess-history-lost" not found token=$_mcpToken',
        },
      });
      final failed = await failFuture;
      expect(failed.resumed, isFalse);
      expect(failed.contextState, AgentSessionContextState.lost);
      expect(failed.session.contextState, AgentSessionContextState.lost);
      expect(failed.notice, contains('not found'));
      expect(failed.notice, isNot(contains(_mcpToken)));

      probeThrows = true;
      final throwsFuture = harness.host.openSession('sess-probe-error');
      await pumpEventQueue();
      final resumeThrows = process.lastRpcWithMethod('session/resume')!;
      expect(
        resumeThrows['params'],
        <String, Object?>{'sessionId': 'sess-probe-error'},
      );
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': resumeThrows['id'],
        'result': <String, Object?>{},
      });
      final recovered = await throwsFuture;
      expect(recovered.resumed, isTrue);
      expect(recovered.contextState, AgentSessionContextState.active);
    });

    test('probe 等待期间 close：openSession 收敛为 hostClosed，不发送 resume，退出事件恰好一个', () async {
      final gate = Completer<bool>();
      final harness = await newHarness(sessionHasHistory: (_) => gate.future);
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final openFuture = harness.host.openSession('sess-closing');
      openFuture.ignore();
      final expectation = expectLater(
        openFuture,
        throwsA(_hostError(AgentHostErrorCode.hostClosed)),
      );
      await pumpEventQueue();
      final closeFuture = harness.host.close();
      gate.complete(false);
      await closeFuture;
      await expectation;
      await pumpEventQueue();

      expect(process.rpcsWithMethod('session/resume'), isEmpty);
      expect(harness.host.state, AgentHostState.closed);
      final exited = harness.events.whereType<AgentHostExited>().single;
      expect(exited.expected, isTrue);
      expect(harness.eventsDone, isTrue);
    });

    test('probe 等待期间 stopAndRestart：openSession 抛 hostBusy，不发送 resume，重启后可再次打开空会话', () async {
      final gate = Completer<bool>();
      var calls = 0;
      final harness = await newHarness(
        sessionHasHistory: (_) {
          calls++;
          return calls == 1 ? gate.future : Future<bool>.value(false);
        },
      );
      await _startReady(harness, config);
      final oldProcess = harness.launcher.processes.single;

      final openFuture = harness.host.openSession('sess-restart');
      openFuture.ignore();
      final expectation = expectLater(
        openFuture,
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await pumpEventQueue();

      final restartFuture = harness.host.stopAndRestart();
      await pumpEventQueue();
      gate.complete(false);
      await expectation;

      await harness.launcher.waitForLaunch(2);
      final newProcess = harness.launcher.processes[1];
      await pumpEventQueue();
      _answerInitialize(newProcess);
      await restartFuture;
      await pumpEventQueue();

      expect(oldProcess.rpcsWithMethod('session/resume'), isEmpty);
      expect(newProcess.rpcsWithMethod('session/resume'), isEmpty);
      expect(harness.host.state, AgentHostState.ready);

      final reopened = await harness.host.openSession('sess-restart');
      expect(calls, 2);
      expect(reopened.resumed, isFalse);
      expect(reopened.contextState, AgentSessionContextState.active);
      expect(newProcess.rpcsWithMethod('session/resume'), isEmpty);
    });

    test('probe 等待期间进入新回合：openSession 抛 hostBusy，不发送 resume，原回合不受影响', () async {
      final gate = Completer<bool>();
      final harness = await newHarness(sessionHasHistory: (_) => gate.future);
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      final openFuture = harness.host.openSession('sess-busy');
      openFuture.ignore();
      final expectation = expectLater(
        openFuture,
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await pumpEventQueue();

      final promptFuture = harness.host.prompt(sessionId, 'turn in progress');
      await pumpEventQueue();
      gate.complete(false);
      await expectation;
      expect(process.rpcsWithMethod('session/resume'), isEmpty);

      final query = process.lastRpcWithMethod('session/query')!;
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-keep'},
      });
      expect((await promptFuture).messageId, 'm-keep');
    });

    test('probe 等待期间并发 newSession：旧 openSession 抛 hostBusy，当前会话保持新会话', () async {
      final gate = Completer<bool>();
      final harness = await newHarness(sessionHasHistory: (_) => gate.future);
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final openFuture = harness.host.openSession('sess-old');
      openFuture.ignore();
      final expectation = expectLater(
        openFuture,
        throwsA(_hostError(AgentHostErrorCode.hostBusy)),
      );
      await pumpEventQueue();

      final fresh = await harness.host.newSession();
      gate.complete(false);
      await expectation;
      expect(process.rpcsWithMethod('session/resume'), isEmpty);

      final promptFuture = harness.host.prompt(fresh.session.id, 'hi');
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      expect((query['params'] as Map)['sessionId'], fresh.session.id);
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-fresh'},
      });
      expect((await promptFuture).messageId, 'm-fresh');
    });

    test('probe 等待期间超长帧终止：openSession 抛 hostNotStarted，不发送 resume，退出事件恰好一个', () async {
      final gate = Completer<bool>();
      final harness = await newHarness(
        sessionHasHistory: (_) => gate.future,
        terminateGrace: const Duration(milliseconds: 120),
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final openFuture = harness.host.openSession('sess-violated');
      openFuture.ignore();
      final expectation = expectLater(
        openFuture,
        throwsA(_hostError(AgentHostErrorCode.hostNotStarted)),
      );
      await pumpEventQueue();

      process.emitLine('oversized', oversized: true);
      await pumpEventQueue();
      expect(harness.host.state, AgentHostState.stopped);

      gate.complete(false);
      await expectation;
      await pumpEventQueue();
      expect(process.rpcsWithMethod('session/resume'), isEmpty);
      expect(harness.events.whereType<AgentHostExited>(), hasLength(1));
      expect(harness.events.whereType<AgentHostProtocolError>(), isNotEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  group('内存会话（memoryOnlySessions，Android sdk-minimal 无持久化）', () {
    const lostNotice = '本地聊天记录仍可查看，请新建会话继续';

    Future<void> answerQuery(
      _FakeAgentProcess process,
      String messageId,
    ) async {
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      final sessionId = (query['params'] as Map)['sessionId'] as String;
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': messageId},
      });
      // 回执后回合仍为活动状态，补发 idle 结束回合以便后续操作。
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'session.status',
        'params': <String, Object?>{'sessionId': sessionId, 'status': 'idle'},
      });
      await pumpEventQueue();
    }

    test('同会话重选：发消息后重选跳过探测与 session/resume，保持 active 可继续 prompt', () async {
      final probed = <String>[];
      final harness = await newHarness(
        memoryOnlySessions: true,
        sessionHasHistory: (sessionId) async {
          probed.add(sessionId);
          return true;
        },
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final sessionId = (await harness.host.newSession()).session.id;
      final firstPrompt = harness.host.prompt(sessionId, 'first');
      await answerQuery(process, 'm-first');
      expect((await firstPrompt).messageId, 'm-first');

      final reopened = await harness.host.openSession(sessionId);
      expect(reopened.session.id, sessionId);
      expect(reopened.contextState, AgentSessionContextState.active);
      expect(reopened.session.contextState, AgentSessionContextState.active);
      expect(reopened.resumed, isFalse);
      expect(reopened.notice, isNull);
      expect(probed, isEmpty);
      expect(process.rpcsWithMethod('session/resume'), isEmpty);

      final secondPrompt = harness.host.prompt(sessionId, 'second');
      await answerQuery(process, 'm-second');
      expect((await secondPrompt).messageId, 'm-second');
      expect(process.rpcsWithMethod('session/query'), hasLength(2));
    });

    test('A 发消息→B→A：切回 A 跳过 session/resume 并可继续 prompt', () async {
      final probed = <String>[];
      final harness = await newHarness(
        memoryOnlySessions: true,
        sessionHasHistory: (sessionId) async {
          probed.add(sessionId);
          return true;
        },
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final a = (await harness.host.newSession()).session.id;
      final aPrompt = harness.host.prompt(a, 'hello a');
      await answerQuery(process, 'm-a1');
      expect((await aPrompt).messageId, 'm-a1');

      final b = (await harness.host.newSession()).session.id;
      expect(b, isNot(a));

      final back = await harness.host.openSession(a);
      expect(back.session.id, a);
      expect(back.contextState, AgentSessionContextState.active);
      expect(back.resumed, isFalse);
      expect(back.notice, isNull);
      expect(probed, isEmpty);
      expect(process.rpcsWithMethod('session/resume'), isEmpty);

      final aPrompt2 = harness.host.prompt(a, 'again a');
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      expect((query['params'] as Map)['sessionId'], a);
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'result': <String, Object?>{'kind': 'prompt', 'messageId': 'm-a2'},
      });
      expect((await aPrompt2).messageId, 'm-a2');
    });

    test('跨进程已发消息历史会话：按 lost 返回中文提示，不发送 session/resume', () async {
      final harness = await newHarness(
        memoryOnlySessions: true,
        sessionHasHistory: (_) async => true,
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final opened = await harness.host.openSession('sess-history');
      expect(opened.contextState, AgentSessionContextState.lost);
      expect(opened.session.contextState, AgentSessionContextState.lost);
      expect(opened.resumed, isFalse);
      expect(opened.notice, lostNotice);
      expect(process.rpcsWithMethod('session/resume'), isEmpty);
      expect(harness.host.state, AgentHostState.ready);

      // 新建会话不受影响。
      final fresh = await harness.host.newSession();
      expect(fresh.contextState, AgentSessionContextState.active);
    });

    test('空会话不受影响：仍跳过 resume 开放 active，打开后加入活跃重选不再探测', () async {
      final probed = <String>[];
      final harness = await newHarness(
        memoryOnlySessions: true,
        sessionHasHistory: (sessionId) async {
          probed.add(sessionId);
          return false;
        },
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;

      final first = await harness.host.openSession('sess-empty');
      expect(first.contextState, AgentSessionContextState.active);
      expect(first.resumed, isFalse);
      expect(first.notice, isNull);
      expect(probed, <String>['sess-empty']);

      final second = await harness.host.openSession('sess-empty');
      expect(second.contextState, AgentSessionContextState.active);
      expect(second.resumed, isFalse);
      expect(probed, <String>['sess-empty']);
      expect(process.rpcsWithMethod('session/resume'), isEmpty);
    });

    test('stopAndRestart 后活跃会话清空：原会话按 lost 提示，新进程空会话仍可打开', () async {
      final harness = await newHarness(
        memoryOnlySessions: true,
        sessionHasHistory: (sessionId) async => sessionId != 'sess-empty',
      );
      await _startReady(harness, config);
      final first = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;
      final promptFuture = harness.host.prompt(sessionId, 'hi');
      await answerQuery(first, 'm-1');
      await promptFuture;

      final before = await harness.host.openSession(sessionId);
      expect(before.contextState, AgentSessionContextState.active);
      expect(before.resumed, isFalse);
      expect(first.rpcsWithMethod('session/resume'), isEmpty);

      final restartFuture = harness.host.stopAndRestart();
      await harness.launcher.waitForLaunch(2);
      final second = harness.launcher.processes[1];
      await pumpEventQueue();
      _answerInitialize(second);
      await restartFuture;
      await pumpEventQueue();

      final after = await harness.host.openSession(sessionId);
      expect(after.contextState, AgentSessionContextState.lost);
      expect(after.resumed, isFalse);
      expect(after.notice, lostNotice);
      expect(second.rpcsWithMethod('session/resume'), isEmpty);

      final empty = await harness.host.openSession('sess-empty');
      expect(empty.contextState, AgentSessionContextState.active);
      expect(empty.resumed, isFalse);
      expect(second.rpcsWithMethod('session/resume'), isEmpty);
    });

    test('异常退出后活跃会话清空：重新启动后原会话按 lost 提示', () async {
      final harness = await newHarness(
        memoryOnlySessions: true,
        sessionHasHistory: (_) async => true,
      );
      await _startReady(harness, config);
      final first = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      first.exit(1);
      await pumpEventQueue();
      expect(harness.host.state, AgentHostState.stopped);

      final restarted = await _startReady(harness, config);
      final second = harness.launcher.processes.last;
      expect(restarted.process.processId, second.pid);

      final after = await harness.host.openSession(sessionId);
      expect(after.contextState, AgentSessionContextState.lost);
      expect(after.resumed, isFalse);
      expect(after.notice, lostNotice);
      expect(second.rpcsWithMethod('session/resume'), isEmpty);
    });

    test('会话查询被拒绝且未进入回合后活跃标记失效：重选按 lost 提示', () async {
      final harness = await newHarness(
        memoryOnlySessions: true,
        sessionHasHistory: (_) async => true,
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;

      final promptFuture = harness.host.prompt(sessionId, 'hi');
      await pumpEventQueue();
      final query = process.lastRpcWithMethod('session/query')!;
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': query['id'],
        'error': <String, Object?>{
          'code': -32603,
          'message': 'session not found',
        },
      });
      await expectLater(promptFuture, throwsA(isA<AgentHostException>()));

      final reopened = await harness.host.openSession(sessionId);
      expect(reopened.contextState, AgentSessionContextState.lost);
      expect(reopened.resumed, isFalse);
      expect(reopened.notice, lostNotice);
      expect(process.rpcsWithMethod('session/resume'), isEmpty);
    });

    test('默认（Windows 桌面）保持旧规则：已发消息的会话重选仍真实 session/resume', () async {
      final harness = await newHarness(
        sessionHasHistory: (_) async => true,
      );
      await _startReady(harness, config);
      final process = harness.launcher.processes.single;
      final sessionId = (await harness.host.newSession()).session.id;
      final promptFuture = harness.host.prompt(sessionId, 'hi');
      await answerQuery(process, 'm-1');
      await promptFuture;

      final reopenFuture = harness.host.openSession(sessionId);
      await pumpEventQueue();
      final resume = process.lastRpcWithMethod('session/resume')!;
      expect(resume['params'], <String, Object?>{'sessionId': sessionId});
      process.emitJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': resume['id'],
        'result': <String, Object?>{},
      });
      final reopened = await reopenFuture;
      expect(reopened.contextState, AgentSessionContextState.active);
      expect(reopened.resumed, isTrue);
      expect(reopened.notice, isNull);
    });
  });
}
