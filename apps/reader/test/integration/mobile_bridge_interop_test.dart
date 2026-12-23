// 本机跨进程互通测试：真实 Python TLS 伴侣（scripts/dsh/mobile_bridge.py）+
// Dart production client/backend（MobileBridgeClient / AndroidMobileRuntimeBackend）+
// SdkAgentHost + 可控 fake runtime（仅测试夹具）。
//
// 仅在 LEGADO_MOBILE_INTEROP=1 且由 `scripts/dsh/mobile_interop_smoke.py --run-dart`
// 准备独立私有临时沙箱（LEGADO_MOBILE_INTEROP_SANDBOX 指向 sandbox.json）时运行；
// 默认 skip。测试不联网、不读取用户数据或真实密钥、不通过进程参数传递配对码、
// 不在失败信息中输出配对码或密钥。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/mobile_bridge_client.dart';
import 'package:legado_cross/services/agent_host/mobile_runtime_backend.dart';
import 'package:legado_cross/services/agent_host/runtime_release_catalog.dart';
import 'package:legado_cross/services/agent_host/sdk_agent_host.dart';

const String _enabledFlag = 'LEGADO_MOBILE_INTEROP';
const String _sandboxEnv = 'LEGADO_MOBILE_INTEROP_SANDBOX';

// 仅用于本测试的假凭据（非真实密钥）；用于断言它们不会出现在桥输出/运行时事件中。
const String _fakeApiKey = 'sk-interop-fake-9f3c2a7b-not-a-real-key';
const String _fakeMcpToken = 'mcp-interop-token-4e8d2f1a-not-a-real-token';

const String _baseVersion = '0.3.0';
const String _nextVersion = '0.3.1';
const String _stubServerName = 'legado-mobile-interop-stub';
const String _stubServerVersion = '0.3.0-interop';
const String _mcpEndpoint = 'http://127.0.0.1:1236/mcp';

final RegExp _pairingCodePattern = RegExp(r'LD1\.[0-9a-f]{64}\.[0-9a-f]{64}');
final RegExp _patchFilePattern = RegExp(r'(^|/)patch-[^/]*\.yml$');

void main() {
  test(
    '真实 TLS 伴侣 + Dart 手机端客户端/后端 + SdkAgentHost 跨进程互通',
    () async {
      final manifestPath = Platform.environment[_sandboxEnv];
      if (manifestPath == null || manifestPath.isEmpty) {
        fail(
          '缺少环境变量 $_sandboxEnv；请通过 scripts/dsh/mobile_interop_smoke.py --run-dart 运行',
        );
      }
      final manifest =
          jsonDecode(File(manifestPath).readAsStringSync())
              as Map<String, dynamic>;
      _validateManifest(manifest);
      final bridge = await _BridgeHandle.start(manifest);
      try {
        await _runScenario(manifest, bridge);
      } finally {
        await bridge.stop();
      }
    },
    skip: Platform.environment[_enabledFlag] == '1'
        ? null
        : '默认跳过：仅在 $_enabledFlag=1 且由 scripts/dsh/mobile_interop_smoke.py '
              '--run-dart 准备独立沙箱时运行',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

Future<void> _runScenario(
  Map<String, dynamic> manifest,
  _BridgeHandle bridge,
) async {
  final sandbox = manifest['sandbox'] as String;
  final root = manifest['root'] as String;
  final stateDir = manifest['runtimeStateDir'] as String;
  final port = manifest['port'] as int;

  // 预置 fake runtime 状态：已安装 0.3.0（当前版本），供 locate/previous 观测。
  _writeJson('$stateDir${Platform.pathSeparator}fake_state.json', <String, dynamic>{
    'current': _baseVersion,
    'previous': null,
    'installed': <String>[_baseVersion],
  });
  _writeText(
    '$stateDir${Platform.pathSeparator}stub_version.txt',
    '$_stubServerVersion\n',
  );

  final layoutRoot = _joinPath(_joinPath(sandbox, 'client'), 'agent_host');
  Directory(layoutRoot).createSync(recursive: true);
  final layout = AgentHostLayout(layoutRoot);
  final pairingFile = File(_joinPath(layout.rootDirectory, 'mobile-pairing.v1.json'));
  final tmpPatchDir = Directory(layout.patchesDirectory);

  // 配对码只从桥 stdout 读取；测试不打印，也不通过进程参数传递。
  final pairingCode = await bridge.awaitPairingCode();
  final segments = pairingCode.split('.');
  expect(segments.length, 3);

  final client = MobileBridgeClient(layout: layout, port: port);
  final backend = AndroidMobileRuntimeBackend(client: client);

  // ---- 未配对：一切请求/启动均被拒绝，不写配对文件、不启动 runtime、不动桥目录。
  final rootBefore = _snapshotTree(root);
  expect(await client.isPaired(), isFalse);
  expect(pairingFile.existsSync(), isFalse);
  await expectLater(client.request('status'), throwsA(isA<AgentHostException>()));
  await expectLater(backend.locate(), throwsA(isA<AgentHostException>()));
  await expectLater(
    backend.stage(_releaseFixture()),
    throwsA(isA<AgentHostException>()),
  );

  final unpairedHost = SdkAgentHost(launcher: client);
  await expectLater(
    unpairedHost.start(
      _config(layout: layout, runtime: _runtime(_baseVersion, _baseVersion)),
    ),
    throwsA(isA<AgentHostException>()),
  );
  await unpairedHost.close();

  expect(await client.isPaired(), isFalse);
  expect(pairingFile.existsSync(), isFalse);
  expect(
    _snapshotTree(root),
    equals(rootBefore),
    reason: '未配对阶段不应在桥工作目录产生任何副作用',
  );
  expect(
    File('$stateDir${Platform.pathSeparator}runtime_events.jsonl').existsSync(),
    isFalse,
    reason: '未配对阶段不应启动 runtime',
  );
  expect(
    File('$stateDir${Platform.pathSeparator}runtime.pid').existsSync(),
    isFalse,
    reason: '未配对阶段不应启动 runtime',
  );
  expect(bridge.isAlive, isTrue);
  expect(bridge.combinedOutput, isNot(contains(_fakeApiKey)));
  expect(bridge.combinedOutput, isNot(contains(_fakeMcpToken)));

  // ---- 错误配对码（错误 pin / 错误令牌）不写入配对。
  final pin = segments[1];
  final token = segments[2];
  final wrongPin = '${pin[0] == '0' ? '1' : '0'}${pin.substring(1)}';
  await expectLater(
    client.pair('LD1.$wrongPin.$token'),
    throwsA(isA<AgentHostException>()),
  );
  expect(pairingFile.existsSync(), isFalse);
  expect(await client.isPaired(), isFalse);
  final wrongToken = '${token[0] == '0' ? '1' : '0'}${token.substring(1)}';
  await expectLater(
    client.pair('LD1.$pin.$wrongToken'),
    throwsA(isA<AgentHostException>()),
  );
  expect(pairingFile.existsSync(), isFalse);

  // ---- 正确配对（TLS pin + 令牌）。
  await client.pair(pairingCode);
  expect(await client.isPaired(), isTrue);
  expect(pairingFile.existsSync(), isTrue);
  expect(bridge.isAlive, isTrue);

  // ---- 当前版本：经真实桥 status 读取。
  final located = await backend.locate();
  expect(located, isNotNull);
  expect(located!.version, _baseVersion);
  expect(located.distributionVersion, _baseVersion);
  expect(located.platform, 'linux');
  expect(located.arch, 'x64');
  expect(located.source, AgentRuntimeSource.downloaded);
  expect(located.verification, AgentRuntimeVerification.verified);
  expect(
    located.executablePath,
    MobileBridgeClient.executablePath(_baseVersion),
  );
  expect(await backend.previous(), isNull);

  // ---- SdkAgentHost：launch → initialize → close，且无残留。
  final host = SdkAgentHost(launcher: client);
  final hostEvents = <AgentHostEvent>[];
  final subscription = host.events.listen(hostEvents.add);
  final pidFile = File('$stateDir${Platform.pathSeparator}runtime.pid');
  try {
    final started = await host.start(_config(layout: layout, runtime: located));
    expect(started.serverName, _stubServerName);
    expect(started.serverVersion, _stubServerVersion);
    expect(host.state, AgentHostState.ready);
    expect(bridge.isAlive, isTrue);

    final pid = _readRuntimePid(stateDir);
    expect(await _isPidAlive(pid), isTrue, reason: 'runtime 子进程应在运行');

    final runningEvents = await _waitForEvents(
      stateDir,
      (events) =>
          events.any((e) => e['event'] == 'started') &&
          events.any(
            (e) => e['event'] == 'request' && e['method'] == 'initialize',
          ) &&
          events.any(
            (e) =>
                e['event'] == 'args' &&
                e['profileArg'] == true &&
                e['patchArg'] == true,
          ),
      '启动、固定启动参数与 initialize',
    );
    expect(
      runningEvents.any((e) => e['event'] == 'started' && e['pid'] == pid),
      isTrue,
    );

    await host.close();
    expect(host.state, AgentHostState.closed);
    expect(pidFile.existsSync(), isFalse, reason: 'runtime 正常退出后删除 pid 文件');
    await _expectPidGone(pid);

    final stoppedEvents = await _waitForEvents(
      stateDir,
      (events) => events.any((e) => e['event'] == 'stopped'),
      'runtime 正常退出事件',
    );
    expect(
      stoppedEvents.any(
        (e) => e['event'] == 'request' && e['method'] == 'shutdown',
      ),
      isTrue,
    );
    expect(
      stoppedEvents.lastWhere((e) => e['event'] == 'stopped')['exitCode'],
      0,
    );

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(hostEvents.whereType<AgentHostStarted>().isNotEmpty, isTrue);
    final exited = hostEvents.whereType<AgentHostExited>();
    expect(exited.isNotEmpty, isTrue);
    expect(exited.last.expected, isTrue);
  } finally {
    await subscription.cancel();
    await host.close();
  }

  // 无残留：桥临时 patch 文件已清理、客户端目录 patch 文件不落地到桥、日志不泄漏密钥。
  expect(_findFilesMatching(root, _patchFilePattern), isEmpty);
  expect(pidFile.existsSync(), isFalse);
  final eventsText = File(
    '$stateDir${Platform.pathSeparator}runtime_events.jsonl',
  ).readAsStringSync();
  expect(eventsText, isNot(contains(_fakeApiKey)));
  expect(eventsText, isNot(contains(_fakeMcpToken)));
  expect(bridge.combinedOutput, isNot(contains(_fakeApiKey)));
  expect(bridge.combinedOutput, isNot(contains(_fakeMcpToken)));
  expect(bridge.isAlive, isTrue);
  // 配对后客户端只在自己的私有目录持有补丁文件，桥目录内不出现该文件。
  expect(_findFilesMatching(root, RegExp(r'legado-mcp\.patch\.yml$')), isEmpty);
  expect(File('${tmpPatchDir.path}${Platform.pathSeparator}legado-mcp.patch.yml').existsSync(), isTrue);

  // ---- 运行时升级：stage → activate → 重新 locate/previous → rollback。
  final staged = await backend.stage(_releaseFixture());
  expect(staged.version, _nextVersion);
  expect(staged.distributionVersion, _nextVersion);
  expect(staged.platform, 'linux');
  expect(staged.arch, 'x64');
  expect(
    staged.executablePath,
    MobileBridgeClient.executablePath(_nextVersion),
  );
  expect(
    (await backend.locate())!.version,
    _baseVersion,
    reason: 'stage 不应切换当前版本',
  );
  expect(
    _readFakeState(stateDir)['installed'],
    contains(_nextVersion),
  );

  await backend.activate(staged);
  expect((await backend.locate())!.version, _nextVersion);
  final previous = await backend.previous();
  expect(previous, isNotNull);
  expect(previous!.version, _baseVersion);
  expect(previous.distributionVersion, _baseVersion);

  final rolledBack = await backend.rollback();
  expect(rolledBack, isNotNull);
  expect(rolledBack!.version, _baseVersion);
  expect((await backend.locate())!.version, _baseVersion);
  expect(await backend.previous(), isNull);
  final finalState = _readFakeState(stateDir);
  expect(finalState['current'], _baseVersion);
  expect(finalState['previous'], isNull);
  expect(bridge.isAlive, isTrue);
}

// -----------------------------------------------------------------------------
// 桥子进程句柄
// -----------------------------------------------------------------------------

final class _BridgeHandle {
  _BridgeHandle._(this._process);

  final Process _process;
  final List<String> _stdoutLines = <String>[];
  final List<String> _stderrLines = <String>[];
  final Completer<String> _pairingCode = Completer<String>();
  int? exitCode;

  static Future<_BridgeHandle> start(Map<String, dynamic> manifest) async {
    final separator = Platform.isWindows ? ';' : ':';
    final sandbox = manifest['sandbox'] as String;
    final home = _joinPath(sandbox, 'home');
    final tmp = _joinPath(sandbox, 'tmp');
    Directory(home).createSync(recursive: true);
    Directory(tmp).createSync(recursive: true);
    final python = manifest['python'] as String;
    final pythonDir = _joinPath(File(python).parent.path, '')
        .replaceFirst(RegExp(r'/$'), '');
    final systemRoot = _parentEnvironmentVariable('SYSTEMROOT');
    final basePath = _parentEnvironmentVariable('PATH');
    // 最小环境：不继承宿主环境变量（避免 API key 等凭据进入桥/子进程），HOME 与临时目录隔离进沙箱。
    final pathParts = <String>[
      manifest['opensslDir'] as String,
      pythonDir,
      if (Platform.isWindows && systemRoot != null) '$systemRoot\\System32',
      if (basePath != null && basePath.isNotEmpty) basePath,
    ];
    final env = <String, String>{
      'PATH': pathParts.join(separator),
      'HOME': home,
      'USERPROFILE': home,
      'TMP': tmp,
      'TEMP': tmp,
      'TMPDIR': tmp,
      'PYTHONUNBUFFERED': '1',
      'PYTHONIOENCODING': 'utf-8',
      'PYTHONDONTWRITEBYTECODE': '1',
      'NO_PROXY': '127.0.0.1,localhost',
      'no_proxy': '127.0.0.1,localhost',
    };
    if (Platform.isWindows && systemRoot != null) {
      env['SystemRoot'] = systemRoot;
    }

    final bridgeRunner = manifest['bridgeRunner'] as String;
    final process = await Process.start(
      python,
      <String>[
        bridgeRunner,
        '--root',
        manifest['root'] as String,
        '--state-dir',
        manifest['runtimeStateDir'] as String,
        '--port',
        '${manifest['port']}',
        '--launcher',
        manifest['launcher'] as String,
      ],
      workingDirectory: File(bridgeRunner).parent.path,
      environment: env,
      includeParentEnvironment: false,
    );
    final handle = _BridgeHandle._(process);
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(handle._onStdout, onError: (Object _) {});
    process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (String line) => handle._stderrLines.add(_redactPairingCode(line)),
          onError: (Object _) {},
        );
    unawaited(process.exitCode.then((int code) => handle.exitCode = code));
    return handle;
  }

  void _onStdout(String line) {
    if (!_pairingCode.isCompleted) {
      final match = _pairingCodePattern.firstMatch(line);
      if (match != null) _pairingCode.complete(match.group(0)!);
    }
    // 进程日志只保存脱敏行，避免断言失败时回显配对码/token。
    _stdoutLines.add(_redactPairingCode(line));
  }

  bool get isAlive => exitCode == null;

  /// 桥 stdout/stderr（不含测试主动打印；仅用于断言其中不出现假密钥）。
  String get combinedOutput =>
      '${_stdoutLines.join('\n')}\n${_stderrLines.join('\n')}';

  Future<String> awaitPairingCode() async {
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    while (!_pairingCode.isCompleted) {
      if (exitCode != null) {
        fail('本机伴侣在输出配对码前退出（退出码 $exitCode）');
      }
      if (DateTime.now().isAfter(deadline)) {
        fail('等待本机伴侣输出配对码超时');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return _pairingCode.future;
  }

  Future<void> stop() async {
    if (exitCode != null) return;
    _process.kill(ProcessSignal.sigterm);
    try {
      await _process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      _process.kill(ProcessSignal.sigkill);
      try {
        await _process.exitCode.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        // 交给进程宿主回收。
      }
    }
  }
}

// -----------------------------------------------------------------------------
// 夹具与观测辅助
// -----------------------------------------------------------------------------

String _redactPairingCode(String text) => text.replaceAllMapped(
  _pairingCodePattern,
  (m) => 'LD1.${m.group(0)!.split('.')[1]}.<redacted>',
);

String? _parentEnvironmentVariable(String name) {
  final upper = name.toUpperCase();
  for (final entry in Platform.environment.entries) {
    if (entry.key.toUpperCase() == upper) return entry.value;
  }
  return null;
}

String _normalizePath(String path) =>
    path.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '');

String _pathKey(String path) {
  final normalized = _normalizePath(path);
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

bool _isAbsolutePath(String path) =>
    path.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

String _realPath(String path, String key) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.link) {
    fail('沙箱清单 $key 不能是符号链接');
  }
  if (type == FileSystemEntityType.notFound) {
    fail('沙箱清单 $key 不存在');
  }
  return type == FileSystemEntityType.directory
      ? Directory(path).resolveSymbolicLinksSync()
      : File(path).resolveSymbolicLinksSync();
}

/// 只接受本脚本创建、位于系统临时目录内且清单路径不逃逸出沙箱的独占沙箱。
void _validateManifest(Map<String, dynamic> manifest) {
  String requireString(String key) {
    final value = manifest[key];
    if (value is! String || value.isEmpty || !_isAbsolutePath(value)) {
      fail('沙箱清单 $key 必须是绝对路径');
    }
    return value;
  }

  final sandboxRaw = requireString('sandbox');
  final sandbox = _pathKey(sandboxRaw);
  final tempRoot = _pathKey(Directory.systemTemp.resolveSymbolicLinksSync());
  if (sandbox == tempRoot || !sandbox.startsWith('$tempRoot/')) {
    fail('沙箱不在系统临时目录内');
  }
  if (_pathKey(_realPath(sandboxRaw, 'sandbox')) != sandbox) {
    fail('沙箱路径必须与清单一致且不含链接');
  }
  final expected = <String, String>{
    'root': '$sandbox/root',
    'runtimeStateDir': '$sandbox/runtime',
  };
  for (final entry in expected.entries) {
    final raw = requireString(entry.key);
    if (_pathKey(raw) != entry.value ||
        _pathKey(_realPath(raw, entry.key)) != entry.value) {
      fail('沙箱清单 ${entry.key} 不在所属沙箱内');
    }
  }
  for (final key in const <String>['stub', 'launcher']) {
    final raw = requireString(key);
    if (!_pathKey(_realPath(raw, key)).startsWith('$sandbox/')) {
      fail('沙箱清单 $key 不在所属沙箱内');
    }
  }
  final bridge = requireString('bridge');
  final runner = requireString('bridgeRunner');
  final sameDir =
      _pathKey(File(bridge).parent.path) == _pathKey(File(runner).parent.path);
  if (!sameDir ||
      !_pathKey(bridge).endsWith('/scripts/dsh/mobile_bridge.py') ||
      !_pathKey(runner).endsWith('/scripts/dsh/mobile_interop_fake_runtime.py') ||
      _pathKey(_realPath(bridge, 'bridge')) != _pathKey(bridge) ||
      _pathKey(_realPath(runner, 'bridgeRunner')) != _pathKey(runner)) {
    fail('沙箱清单的 bridge/bridgeRunner 不是本仓库 scripts/dsh 互通脚本');
  }
  if (!File(requireString('python')).existsSync()) {
    fail('沙箱清单 python 不存在');
  }
  requireString('openssl');
  requireString('opensslDir');
}

RuntimeRelease _releaseFixture() {
  final release = RuntimeRelease(
    runtimeVersion: _nextVersion,
    distributionVersion: _nextVersion,
    platform: 'linux',
    arch: 'x64',
    uri: Uri.parse(
      'https://files.pythonhosted.org/packages/aa/bb/${'ab' * 32}/'
      'deepseek_harness_runtime_bin-$_nextVersion-py3-none-manylinux_2_28_x86_64.whl',
    ),
    sizeBytes: 45678901,
    sha256: 'cd' * 32,
  );
  release.validate();
  return release;
}

ResolvedRuntime _runtime(String version, String distributionVersion) =>
    ResolvedRuntime(
      source: AgentRuntimeSource.downloaded,
      platform: 'linux',
      arch: 'x64',
      executablePath: MobileBridgeClient.executablePath(version),
      version: version,
      distributionVersion: distributionVersion,
      verification: AgentRuntimeVerification.verified,
    );

ResolvedAgentLaunchConfig _config({
  required AgentHostLayout layout,
  required ResolvedRuntime runtime,
}) => buildResolvedAgentLaunchConfig(
  runtime: runtime,
  model: const AgentModelConfig(),
  apiKey: _fakeApiKey,
  dshHome: layout.dshHomeDirectory,
  workingDirectory: layout.workspaceDirectory,
  patchesDirectory: layout.patchesDirectory,
  mcpEndpoint: _mcpEndpoint,
  mcpToken: _fakeMcpToken,
);

String _joinPath(String base, String child) {
  final normalized = base.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '');
  return '$normalized/$child';
}

void _writeJson(String path, Map<String, dynamic> value) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(jsonEncode(value));
}

void _writeText(String path, String value) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(value);
}

Map<String, dynamic> _readFakeState(String stateDir) =>
    jsonDecode(
          File('$stateDir${Platform.pathSeparator}fake_state.json')
              .readAsStringSync(),
        )
        as Map<String, dynamic>;

// 桥工作目录快照：相对路径 → 长度:修改时间（只读，避免副作用）。
Map<String, String> _snapshotTree(String root) {
  final snapshot = <String, String>{};
  final directory = Directory(root);
  if (!directory.existsSync()) return snapshot;
  final normalizedRoot = _joinPath(root, '').replaceFirst(RegExp(r'/$'), '');
  for (final entity in directory.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final relative = entity.path
        .replaceAll('\\', '/')
        .replaceFirst('$normalizedRoot/', '');
    final stat = entity.statSync();
    snapshot[relative] =
        '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
  }
  return snapshot;
}

List<String> _findFilesMatching(String root, RegExp pattern) {
  final directory = Directory(root);
  if (!directory.existsSync()) return const <String>[];
  final normalizedRoot = _joinPath(root, '').replaceFirst(RegExp(r'/$'), '');
  final matches = <String>[];
  for (final entity in directory.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final relative = entity.path
        .replaceAll('\\', '/')
        .replaceFirst('$normalizedRoot/', '');
    if (pattern.hasMatch(relative)) matches.add(relative);
  }
  return matches;
}

int _readRuntimePid(String stateDir) {
  final raw = File(
    '$stateDir${Platform.pathSeparator}runtime.pid',
  ).readAsStringSync().trim();
  final pid = int.tryParse(raw);
  if (pid == null || pid <= 0) {
    fail('runtime.pid 内容不是合法 pid');
  }
  return pid;
}

List<Map<String, dynamic>> _readRuntimeEvents(String stateDir) {
  final file = File(
    '$stateDir${Platform.pathSeparator}runtime_events.jsonl',
  );
  if (!file.existsSync()) return const <Map<String, dynamic>>[];
  final events = <Map<String, dynamic>>[];
  for (final line in file.readAsLinesSync()) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final decoded = jsonDecode(trimmed);
    if (decoded is Map<String, dynamic>) events.add(decoded);
  }
  return events;
}

Future<List<Map<String, dynamic>>> _waitForEvents(
  String stateDir,
  bool Function(List<Map<String, dynamic>> events) predicate,
  String what,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  var events = _readRuntimeEvents(stateDir);
  while (!predicate(events) && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    events = _readRuntimeEvents(stateDir);
  }
  if (!predicate(events)) {
    fail('等待 runtime 事件超时：$what');
  }
  return events;
}

Future<bool> _isPidAlive(int pid) async {
  if (Platform.isWindows) {
    final result = await Process.run('tasklist', <String>[
      '/FI',
      'PID eq $pid',
      '/NH',
      '/FO',
      'CSV',
    ]);
    final output = '${result.stdout}';
    return RegExp('"$pid"').hasMatch(output);
  }
  final result = await Process.run('kill', <String>['-0', '$pid']);
  return result.exitCode == 0;
}

Future<void> _expectPidGone(int pid) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (DateTime.now().isBefore(deadline)) {
    if (!await _isPidAlive(pid)) return;
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  fail('runtime 子进程（pid=$pid）在 8 秒内仍未退出');
}
