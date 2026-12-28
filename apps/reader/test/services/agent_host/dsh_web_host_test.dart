import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/agent_patch_builder.dart';
import 'package:legado_cross/services/agent_host/agent_process_launcher.dart';
import 'package:legado_cross/services/agent_host/dsh_web_host.dart';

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

  @override
  Stream<AgentStdoutFrame> get stdoutFrames => _stdout.stream;

  @override
  Stream<String> get stdoutLines => _stdout.stream.map((frame) => frame.line);

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void writeLine(String line) {}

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
  _FakeLauncher(this.process);

  final _FakeDshProcess process;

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
    return process;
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
  for (var i = 0; i < 200 && !(launcher.launchCalls > 0 && host.isRunning); i++) {
    await Future<void>.delayed(Duration.zero);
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
      final expectedPatchPath =
          '${config.patchesDirectory}/$legadoMcpPatchFileName';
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
