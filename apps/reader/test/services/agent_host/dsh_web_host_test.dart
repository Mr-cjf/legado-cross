import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/agent_patch_builder.dart';
import 'package:legado_cross/services/agent_host/agent_process_launcher.dart';
import 'package:legado_cross/services/agent_host/dsh_web_host.dart';
import 'package:legado_cross/services/agent_host/source_generation_sop.dart';
import 'package:legado_cross/services/agent_host/web_agent_host.dart';

const String _apiKey = 'sk-test-api-key-SECRET-1';
const String _mcpToken = 'mcp-token-SECRET-2';
const String _webToken = 'web-token-SECRET-3';
const String _baseUrl = 'https://api.deepseek.com';

// -----------------------------------------------------------------------------
// Fake 进程与 launcher
// -----------------------------------------------------------------------------

/// 假 dsh Web 进程：单订阅 controller（缓冲）保证 emit 不依赖监听时机。
final class _FakeDshProcess implements AgentHostProcess {
  @override
  int get pid => 4242;

  @override
  bool get spawnViaShell => false;

  final StreamController<AgentStdoutFrame> _stdout =
      StreamController<AgentStdoutFrame>();
  final StreamController<List<int>> _stderr =
      StreamController<List<int>>();
  final Completer<int> _exit = Completer<int>();

  bool exitOnTerminate = true;
  bool stdinClosed = false;
  bool terminated = false;
  int terminateCalls = 0;
  int killTreeCalls = 0;
  final List<String> stdinLines = <String>[];

  @override
  Stream<AgentStdoutFrame> get stdoutFrames => _stdout.stream;

  @override
  Stream<String> get stdoutLines => _stdout.stream.map((frame) => frame.line);

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void writeLine(String line) => stdinLines.add(line);

  @override
  Future<void> closeStdin() async {
    stdinClosed = true;
  }

  @override
  void terminate() {
    terminated = true;
    terminateCalls++;
    if (exitOnTerminate) exit(0);
  }

  @override
  Future<void> killTree() async {
    killTreeCalls++;
    exit(-9);
  }

  void emitLine(String line) {
    if (!_stdout.isClosed) _stdout.add(AgentStdoutFrame(line));
  }

  void emitStderr(String text) {
    if (!_stderr.isClosed) _stderr.add(utf8.encode(text));
  }

  void exit(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }
}

final class _FakeLauncher implements AgentProcessLauncher {
  _FakeLauncher(this.process) : _processes = null;

  _FakeLauncher.sequence(List<_FakeDshProcess> processes)
    : process = processes.first,
      _processes = List<_FakeDshProcess>.of(processes);

  final _FakeDshProcess process;
  final List<_FakeDshProcess>? _processes;
  final List<_FakeDshProcess> _launched = <_FakeDshProcess>[];
  final List<List<String>> argumentHistory = <List<String>>[];
  final List<Map<String, String>> environmentHistory = <Map<String, String>>[];
  int peakActive = 0;

  int get active =>
      _launched.where((process) => !process._exit.isCompleted).length;

  int launchCalls = 0;
  String? executablePath;
  List<String>? arguments;
  Map<String, String>? environment;
  String? workingDirectory;
  bool? spawnViaShell;

  @override
  Future<AgentHostProcess> launch({
    required String executablePath,
    required List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    bool spawnViaShell = false,
  }) async {
    launchCalls++;
    this.executablePath = executablePath;
    this.arguments = List<String>.of(arguments);
    this.workingDirectory = workingDirectory;
    this.environment =
        environment == null ? null : Map<String, String>.of(environment);
    this.spawnViaShell = spawnViaShell;
    argumentHistory.add(List<String>.of(arguments));
    environmentHistory.add(Map<String, String>.of(environment ?? const {}));
    final next = _processes?[launchCalls - 1] ?? process;
    _launched.add(next);
    if (active > peakActive) peakActive = active;
    return next;
  }
}

// -----------------------------------------------------------------------------
// 夹具
// -----------------------------------------------------------------------------

const ResolvedRuntime _runtime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'linux',
  arch: 'x64',
  executablePath: '/opt/legado-runtime/bin/dsh',
  version: '0.0.1',
  verification: AgentRuntimeVerification.verified,
);

const AgentModelConfig _model = AgentModelConfig(baseURL: _baseUrl);

ResolvedAgentLaunchConfig _buildConfig(Directory temp) {
  return buildResolvedAgentLaunchConfig(
    runtime: _runtime,
    model: _model,
    apiKey: _apiKey,
    dshHome: '${temp.path}/dsh-home',
    workingDirectory: '${temp.path}/work',
    patchesDirectory: '${temp.path}/patches',
    mcpEndpoint: 'http://127.0.0.1:8765/mcp',
    mcpToken: _mcpToken,
  );
}

/// 等 start() 完成进程启动与 stdout 订阅。
Future<void> _waitUntilRunning(DshWebHost host, _FakeLauncher launcher) async {
  // 启动前有 SOP / patch 的异步文件写入，仅让出微任务不足以等到 launch；
  // 用真实时间轮询（上限 10 秒），确保进程已拉起。
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!(launcher.launchCalls > 0 && host.isRunning)) {
    if (DateTime.now().isAfter(deadline)) {
      fail('dsh Web host did not start within 10 seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  // 再多让出两轮，确保 _waitForListenUri 的订阅已建立。
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Matcher _throwsHostError(AgentHostErrorCode code) {
  return throwsA(
    isA<AgentHostException>().having((e) => e.code, 'code', code),
  );
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('dsh-web-host-test-');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('EmbeddedAgentHost + WebAgentHost 单宿主生命周期', () {
    test('start → restartWithConfig → stop → start → close 始终仅一个 Web 进程', () async {
      final firstUri = Uri.parse('http://127.0.0.1:4321/?token=first-web');
      final secondUri = Uri.parse('http://127.0.0.1:5432/?token=second-web');
      final thirdUri = Uri.parse('http://127.0.0.1:6543/?token=third-web');
      final processes = <_FakeDshProcess>[
        _FakeDshProcess()..emitLine('dsh web listening on $firstUri'),
        _FakeDshProcess()..emitLine('dsh web listening on $secondUri'),
        _FakeDshProcess()..emitLine('dsh web listening on $thirdUri'),
      ];
      final launcher = _FakeLauncher.sequence(processes);
      final host = EmbeddedAgentHost(
        hostFactory: () => WebAgentHost(launcher: launcher),
      );
      addTearDown(host.close);
      final events = <AgentHostEvent>[];
      final subscription = host.events.listen(events.add);
      addTearDown(subscription.cancel);
      final config = _buildConfig(temp);
      final changedConfig = buildResolvedAgentLaunchConfig(
        runtime: _runtime,
        model: _model,
        apiKey: 'sk-new-config',
        dshHome: config.dshHome,
        workingDirectory: config.workingDirectory,
        patchesDirectory: config.patchesDirectory,
        mcpEndpoint: 'http://127.0.0.1:9876/mcp',
        mcpToken: 'new-mcp-token',
      );

      expect(host.webUri, isNull);
      final first = await host.start(config);
      expect(first.serverName, 'dsh web');
      expect(first.capabilities, AgentCapabilities.none);
      expect(host.state, AgentHostState.ready);
      expect(host.webUri, firstUri);
      expect(launcher.active, 1);

      final second = await host.restartWithConfig(changedConfig);
      expect(second.capabilities, AgentCapabilities.none);
      expect(host.state, AgentHostState.ready);
      expect(host.webUri, secondUri);
      expect(host.webUri, isNot(firstUri));
      expect(processes[0].terminateCalls, 1);
      expect(processes[0].stdinClosed, isTrue);
      expect(launcher.environmentHistory[1]['DEEPSEEK_API_KEY'], 'sk-new-config');
      expect(launcher.active, 1);

      // Web 交互由页面负责，Flutter 代理不能偷偷创建 SDK 宿主或握手。
      expect(host.capabilities, AgentCapabilities.none);
      await expectLater(host.listSessions(), throwsUnsupportedError);
      await expectLater(host.newSession(), throwsUnsupportedError);
      await expectLater(host.openSession('web-session'), throwsUnsupportedError);
      await expectLater(host.prompt('web-session', '找书'), throwsUnsupportedError);
      await expectLater(
        host.respondApproval(RpcRequestId.fromWire(1), ApprovalDecision.rejected),
        throwsUnsupportedError,
      );
      await expectLater(
        host.answerQuestion(RpcRequestId.fromWire(2), const QuestionAnswer()),
        throwsUnsupportedError,
      );
      expect(launcher.launchCalls, 2);

      await host.stop();
      expect(host.state, AgentHostState.stopped);
      expect(host.webUri, isNull);
      expect(host.capabilities, AgentCapabilities.none);
      expect(launcher.active, 0);
      await host.stop();
      expect(launcher.launchCalls, 2);

      await host.start(changedConfig);
      expect(host.webUri, thirdUri);
      expect(launcher.active, 1);
      await host.close();
      await host.close();
      expect(host.state, AgentHostState.closed);
      expect(host.webUri, isNull);
      expect(launcher.active, 0);
      expect(launcher.peakActive, 1);
      expect(launcher.launchCalls, 3);

      for (final arguments in launcher.argumentHistory) {
        expect(arguments, <String>[
          '--profile',
          'web',
          '--patch',
          '${config.patchesDirectory}/$legadoMcpPatchFileName'
              .replaceAll('\\', '/'),
          '--port',
          '0',
          '--no-open',
        ]);
        expect(arguments, isNot(contains('sdk')));
      }
      for (final process in processes) {
        expect(process.stdinLines, isEmpty);
        expect(process.stdinClosed, isTrue);
        expect(process.terminateCalls, 1);
        expect(process.killTreeCalls, 0);
      }
      expect(events.whereType<AgentHostStarted>(), hasLength(3));
      final exits = events.whereType<AgentHostExited>().toList();
      expect(exits, hasLength(3));
      expect(exits.every((event) => event.expected), isTrue);
    });

    test('并发提交 start/restartWithConfig/stop 仍经外层队列串行回收', () async {
      final processes = <_FakeDshProcess>[
        _FakeDshProcess()
          ..emitLine('http://127.0.0.1:4321/?token=queued-first'),
        _FakeDshProcess()
          ..emitLine('http://127.0.0.1:5432/?token=queued-second'),
      ];
      final launcher = _FakeLauncher.sequence(processes);
      final host = EmbeddedAgentHost(
        hostFactory: () => WebAgentHost(launcher: launcher),
      );
      addTearDown(host.close);
      final config = _buildConfig(temp);

      final starting = host.start(config);
      final restarting = host.restartWithConfig(config);
      final stopping = host.stop();
      await Future.wait<void>(<Future<void>>[
        starting.then<void>((_) {}),
        restarting.then<void>((_) {}),
        stopping,
      ]);

      expect(host.state, AgentHostState.stopped);
      expect(host.webUri, isNull);
      expect(launcher.launchCalls, 2);
      expect(launcher.peakActive, 1);
      expect(launcher.active, 0);
      for (final arguments in launcher.argumentHistory) {
        expect(arguments.take(2), <String>['--profile', 'web']);
        expect(arguments, isNot(contains('sdk')));
      }
      for (final process in processes) {
        expect(process.stdinLines, isEmpty);
        expect(process.terminateCalls, 1);
      }
      await host.close();
      expect(host.state, AgentHostState.closed);
      expect(launcher.active, 0);
    });
  });

  group('DshWebHost.start', () {
    test('正常 stdout 行 → 返回校验过的 Uri，参数/环境/patch 符合约定', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess();
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        inheritedEnvironment: const <String, String>{
          'DSH_HOME': '/wrong/home',
          'DSH_TELEMETRY_MODE': 'FULL',
          'DSH_EXTRA': 'leak',
          'DEEPSEEK_API_KEY': 'parent-key-SECRET-9',
          'KEEP_ME': '1',
        },
      );

      final future = host.start();
      await _waitUntilRunning(host, launcher);
      process.emitLine(
        'dsh web listening on http://127.0.0.1:4321/?token=$_webToken',
      );

      final uri = await future;
      expect(uri.scheme, 'http');
      expect(uri.host, '127.0.0.1');
      expect(uri.port, 4321);
      expect(uri.queryParameters['token'], _webToken);
      expect(host.uri, uri);
      expect(host.isRunning, isTrue);

      // 参数：--profile web --patch <patch 文件> --port 0 --no-open
      // writeLegadoMcpPatchFile 会把目录规范为正斜杠，期望值同步规范化。
      final expectedPatchPath =
          '${config.patchesDirectory}/$legadoMcpPatchFileName'
              .replaceAll('\\', '/');
      expect(launcher.executablePath, _runtime.executablePath);
      expect(launcher.arguments, <String>[
        '--profile',
        'web',
        '--patch',
        expectedPatchPath,
        '--port',
        '0',
        '--no-open',
      ]);
      expect(launcher.workingDirectory, config.workingDirectory);
      expect(launcher.spawnViaShell, isFalse);

      // patch 文件已落盘且含 MCP 端点与 token。
      final patchFile = File(expectedPatchPath);
      expect(patchFile.existsSync(), isTrue);
      final patchText = patchFile.readAsStringSync();
      expect(patchText, contains('http://127.0.0.1:8765/mcp'));
      expect(patchText, contains(_mcpToken));

      // 环境：DSH_* 父值被清掉，显式权威值 + 模型 env 注入，无关变量保留。
      final env = launcher.environment!;
      expect(env[AgentHostEnvironmentKeys.dshHome], config.dshHome);
      expect(
        env[AgentHostEnvironmentKeys.telemetryMode],
        AgentHostEnvironmentKeys.telemetryDisabled,
      );
      expect(env['DSH_EXTRA'], isNull);
      expect(env['DEEPSEEK_API_KEY'], _apiKey);
      expect(env[AgentHostEnvironmentKeys.baseUrl], _baseUrl);
      expect(env['KEEP_ME'], '1');

      // stop 回收。
      await host.stop();
      expect(process.terminateCalls, 1);
      expect(process.killTreeCalls, 0);
      expect(process.stdinClosed, isTrue);
      expect(host.isRunning, isFalse);
      expect(host.uri, isNull);
    });

    test('缺少 token 的 URL → 抛 protocolError，且不泄漏 URL 中的内容', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess();
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        inheritedEnvironment: const <String, String>{},
      );

      final future = host.start();
      final expectation = expectLater(
        future,
        _throwsHostError(AgentHostErrorCode.protocolError),
      );
      await _waitUntilRunning(host, launcher);
      process.emitLine('dsh web listening on http://127.0.0.1:4321/');

      await expectation;
      expect(process.terminated, isTrue);
      expect(host.isRunning, isFalse);
      expect(host.uri, isNull);
    });

    test('畸形 URL（非回环 / 非 http / 空 token）→ 抛 protocolError', () async {
      for (final line in <String>[
        'http://example.com:4321/?token=$_webToken',
        'https://127.0.0.1:4321/?token=$_webToken',
        'http://127.0.0.1:4321/?token=',
        'http://127.0.0.1:4321/?token=%20',
      ]) {
        final config = _buildConfig(temp);
        final process = _FakeDshProcess();
        final launcher = _FakeLauncher(process);
        final host = DshWebHost(
          launchConfig: config,
          launcher: launcher,
          isWindows: false,
          inheritedEnvironment: const <String, String>{},
        );

        final future = host.start();
        Object? caught;
        final settled = future.then<Object?>(
          (value) => value,
          onError: (Object error) {
            caught = error;
            return error;
          },
        );
        await _waitUntilRunning(host, launcher);
        process.emitLine(line);

        await settled;
        expect(
          caught,
          isA<AgentHostException>().having(
            (e) => e.code,
            'code',
            AgentHostErrorCode.protocolError,
          ),
          reason: 'line=$line',
        );
        expect('$caught', isNot(contains(_webToken)));
        expect('$caught', isNot(contains(_mcpToken)));
        expect(process.terminated, isTrue);
        expect(host.isRunning, isFalse);
      }
    });

    test('非 URL 的日志行被忽略，等待后续 URL 行', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess();
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        inheritedEnvironment: const <String, String>{},
      );

      final future = host.start();
      await _waitUntilRunning(host, launcher);
      process.emitLine('starting dsh web profile...');
      process.emitLine('patch loaded');
      process.emitLine('ready at http://localhost:5555/?token=$_webToken');

      final uri = await future;
      expect(uri.host, 'localhost');
      expect(uri.port, 5555);
      expect(uri.queryParameters['token'], _webToken);
      expect(host.diagnostics, contains('starting dsh web profile...'));
      await host.stop();
    });

    test('进程提前退出 → 抛 hostExited，stderr 脱敏后进入错误文本', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess();
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        inheritedEnvironment: const <String, String>{},
      );

      final future = host.start();
      Object? caught;
      final expectation = future.catchError((Object error) {
        caught = error;
        return Uri();
      });
      await _waitUntilRunning(host, launcher);
      process.emitStderr(
        'fatal: failed with token=$_webToken mcp=$_mcpToken key=$_apiKey\n',
      );
      process.exit(7);

      await expectation;
      expect(
        caught,
        isA<AgentHostException>().having(
          (e) => e.code,
          'code',
          AgentHostErrorCode.hostExited,
        ),
      );
      final message = '$caught';
      expect(message, contains('exitCode: 7'));
      expect(message, isNot(contains(_webToken)));
      expect(message, isNot(contains(_mcpToken)));
      expect(message, isNot(contains(_apiKey)));
      expect(message, contains('***'));
      expect(host.isRunning, isFalse);
      expect(host.uri, isNull);
    });

    test('启动超时（30s 默认值可注入）→ 抛超时异常并回收进程', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess();
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        startTimeout: const Duration(milliseconds: 80),
        terminateGrace: const Duration(milliseconds: 50),
        killWait: const Duration(milliseconds: 50),
        inheritedEnvironment: const <String, String>{},
      );

      await expectLater(
        host.start(),
        throwsA(
          isA<AgentHostException>().having(
            (e) => e.code,
            'code',
            AgentHostErrorCode.rpcTimeout,
          ),
        ),
      );
      expect(process.terminateCalls, 1);
      expect(host.isRunning, isFalse);
      expect(host.uri, isNull);
      expect(DshWebHost.defaultStartTimeout, const Duration(seconds: 30));
    });

    test('重复 start → hostAlreadyStarted', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess();
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        inheritedEnvironment: const <String, String>{},
      );

      final future = host.start();
      await _waitUntilRunning(host, launcher);
      process.emitLine('http://127.0.0.1:4321/?token=$_webToken');
      await future;

      await expectLater(
        host.start(),
        _throwsHostError(AgentHostErrorCode.hostAlreadyStarted),
      );
      await host.stop();
    });

    test('启动前写入书源生成 SOP 到 DSH_HOME/AGENTS.md', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess();
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        inheritedEnvironment: const <String, String>{},
      );

      final future = host.start();
      await _waitUntilRunning(host, launcher);
      // 写入发生在拉起 dsh 进程之前：进程刚启动时 SOP 已经在 DSH_HOME 中。
      final sopFile = File('${config.dshHome}/$sourceGenerationSopFileName');
      expect(sopFile.existsSync(), isTrue);
      final content = sopFile.readAsStringSync();
      expect(content, sourceGenerationSop);
      expect(content.split('\n').first, sourceGenerationSopManagedMarker);
      expect(host.diagnostics, isEmpty);

      process.emitLine('http://127.0.0.1:4321/?token=$_webToken');
      final uri = await future;
      expect(uri.port, 4321);
      expect(launcher.launchCalls, 1);
      await host.stop();
    });

    test('SOP 写入失败只记录诊断，不阻断 dsh 启动', () async {
      final config = _buildConfig(temp);
      // 用同名目录占住 AGENTS.md 路径，使 SOP 写入失败。
      Directory(
        '${config.dshHome}/$sourceGenerationSopFileName',
      ).createSync(recursive: true);
      final process = _FakeDshProcess();
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        inheritedEnvironment: const <String, String>{},
      );

      final future = host.start();
      await _waitUntilRunning(host, launcher);
      expect(
        host.diagnostics.any(
          (line) => line.contains('source generation SOP injection failed'),
        ),
        isTrue,
      );
      process.emitLine('http://127.0.0.1:4321/?token=$_webToken');
      final uri = await future;
      expect(uri.port, 4321);
      expect(launcher.launchCalls, 1);
      expect(host.isRunning, isTrue);
      await host.stop();
    });
  });

  group('DshWebHost.stop', () {
    test('SIGTERM 后进程退出：不触发强杀', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess()..exitOnTerminate = true;
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        terminateGrace: const Duration(milliseconds: 80),
        killWait: const Duration(milliseconds: 80),
        inheritedEnvironment: const <String, String>{},
      );

      final future = host.start();
      await _waitUntilRunning(host, launcher);
      process.emitLine('http://127.0.0.1:4321/?token=$_webToken');
      await future;

      await host.stop();
      expect(process.terminateCalls, 1);
      expect(process.killTreeCalls, 0);
      expect(host.isRunning, isFalse);

      // 幂等：再次 stop 不重复发信号、不抛。
      await host.stop();
      expect(process.terminateCalls, 1);
    });

    test('SIGTERM 后未退出：超时后 killTree 强杀', () async {
      final config = _buildConfig(temp);
      final process = _FakeDshProcess()..exitOnTerminate = false;
      final launcher = _FakeLauncher(process);
      final host = DshWebHost(
        launchConfig: config,
        launcher: launcher,
        isWindows: false,
        terminateGrace: const Duration(milliseconds: 60),
        killWait: const Duration(milliseconds: 60),
        inheritedEnvironment: const <String, String>{},
      );

      final future = host.start();
      await _waitUntilRunning(host, launcher);
      process.emitLine('http://127.0.0.1:4321/?token=$_webToken');
      await future;

      await host.stop();
      expect(process.terminateCalls, 1);
      expect(process.killTreeCalls, 1);
      expect(host.isRunning, isFalse);
      expect(host.uri, isNull);
    });

    test('未启动时 stop 不抛', () async {
      final config = _buildConfig(temp);
      final host = DshWebHost(
        launchConfig: config,
        launcher: _FakeLauncher(_FakeDshProcess()),
        isWindows: false,
        inheritedEnvironment: const <String, String>{},
      );
      await host.stop();
      expect(host.isRunning, isFalse);
    });
  });

  group('DshWebHost.buildChildEnvironment', () {
    test('清除继承的 DSH_*（大小写不敏感）并叠加显式配置', () {
      final config = _buildConfig(temp);
      final env = DshWebHost.buildChildEnvironment(
        config,
        parentEnvironment: const <String, String>{
          'DSH_HOME': '/wrong/home',
          'DSH_TELEMETRY_MODE': 'FULL',
          'dsh_telemetry_disabled': '0',
          'DSH_SOMETHING_NEW': 'leak',
          'dsh_lower': 'leak',
          'DEEPSEEK_API_KEY': 'parent-key',
          'DEEPSEEK_BASE_URL': 'https://wrong.example.com',
          'HTTPS_PROXY': 'http://parent-proxy:8080',
          'PATH': '/usr/bin',
          'HOME': '/root',
        },
      );
      expect(env[AgentHostEnvironmentKeys.dshHome], config.dshHome);
      expect(
        env[AgentHostEnvironmentKeys.telemetryMode],
        AgentHostEnvironmentKeys.telemetryDisabled,
      );
      expect(env.containsKey('DSH_SOMETHING_NEW'), isFalse);
      expect(env.containsKey('dsh_lower'), isFalse);
      expect(env.containsKey('dsh_telemetry_disabled'), isFalse);
      expect(env['DEEPSEEK_API_KEY'], _apiKey);
      expect(env[AgentHostEnvironmentKeys.baseUrl], _baseUrl);
      expect(env.containsKey('HTTPS_PROXY'), isFalse);
      expect(env['PATH'], '/usr/bin');
      expect(env['HOME'], '/root');
    });
  });
}
