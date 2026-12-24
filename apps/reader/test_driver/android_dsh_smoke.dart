// Android 单 APK 内嵌 dsh 冒烟测试入口（仅测试 APK，不进入产品 main）。
//
// 构建专用测试 APK（不改变产品入口、不引入 integration_test 依赖）：
//   flutter build apk --debug --target test_driver/android_dsh_smoke.dart
// 安装后通过 adb logcat 观察 `ANDROID_DSH_SMOKE` 前缀的进度与终态：
//   adb logcat -s flutter | Select-String 'ANDROID_DSH_SMOKE'
// 终态行（保留 `[RESULT] PASS` / `[RESULT] FAIL` 兼容前缀，同一行补充升级覆验结论）：
//   `ANDROID_DSH_SMOKE [RESULT] PASS smoke=ok update=verified`
//   `ANDROID_DSH_SMOKE [RESULT] PASS smoke=ok update=skipped reason=<固定代码>`
//   `ANDROID_DSH_SMOKE [RESULT] FAIL <脱敏原因>`（真实失败/超时）
// 严格升级验收（默认关）：构建时加 `--dart-define=ANDROID_DSH_SMOKE_REQUIRE_UPDATE=1`，
// 此时升级覆验被跳过会在正常清理完成后输出
//   `ANDROID_DSH_SMOKE [RESULT] FAIL smoke=ok update=skipped reason=<固定代码> requireUpdate=true`。
//
// 边界：
// - 只使用应用私有临时目录（cache/android_dsh_smoke），不触碰真实书源/会话/凭据；
// - 模型凭据为虚拟值，模型 baseURL 指向内置的本机回环 HTTP stub（Anthropic Messages SSE，
//   与 Windows 验收脚本 scripts/dsh/stub-model-server.mjs 的响应格式一致）；
// - 在 stub 进入可服务状态前先核实持久化模型配置仅指向回环 stub 且凭据为虚拟值，
//   回合期间再安装仅允许回环连接的 HttpOverrides 护栏，确保不产生对外模型连接；
// - 通过 AppRuntime 的现有工厂与生产控制器启动真正的 AndroidEmbeddedRuntimeBackend +
//   AndroidNodeLauncher（由 app_runtime.dart 默认装配），不自行拼装替身；
// - 运行结束关闭宿主并检查无残留（宿主状态、子进程、端口、临时目录），随后输出 PASS/FAIL。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/android_dsh_lock.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'android_dsh_smoke_result.dart';

const String _logPrefix = 'ANDROID_DSH_SMOKE';

/// 正式仓库资产 `apps/reader/assets/dsh/android-dsh-lock.json` 的 SHA-256
/// （最终清单：84 个包 = 83 个基线包 + dsh-http-proxy 依赖的官方 undici、
/// baseline 0.3.0-rc.3、含 sdk-minimal、无 node-addon-*）。
/// 启动时与 APK 内打包的 asset 字节比对，不一致直接 FAIL。
const String _expectedLockSha256 =
    '1dc8f7e5cbdacd814271de91c1c0469d8942959fccd77809d5be820e6236c6dc';
const String _expectedBaselineVersion = '0.3.0-rc.3';
const String _fakeApiKey = 'sk-local-stub-android-0001';
const String _sourceName = 'AndroidSmokeSource';
const String _sourceUrl = 'https://smoke.invalid/src';
const String _finalAssistantText = 'Android 冒烟验证：已读取书源列表';
const String _listSourcesTool = 'mcp__legado__list_sources';
const String _turnPrompt = '请调用 legado 的 list_sources 工具查看书源列表，然后告诉我结果';

/// 禁止出现在模型请求 `tools` 中的内建工具名特征（终端/bash/读写文件/工作目录）。
/// 仅用于给失败原因分类；严格判定见 `_runStages` 中「只允许 mcp__legado__* 工具」。
final RegExp _forbiddenBuiltinToolPattern = RegExp(
  r'(bash|shell|terminal|powershell|\bcmd\b|\bsh\b|\bzsh\b|exec|command|console|'
  r'read_?file|write_?file|edit_?file|file_?(read|write|edit|list|delete|move|copy|search)|'
  r'list_?(dir|file)|directory|\bdir\b|\bpath\b|\bfs\b|\bfiles\b|'
  r'working_?dir|\bcwd\b|\bpwd\b|\bglob\b|\bgrep\b|\bls\b|\bcat\b|\brm\b|\bmv\b|\bcp\b|\btouch\b|\bmkdir\b|'
  r'\bread\b|\bwrite\b|\bedit\b|\bdelete\b|\bpatch\b)',
  caseSensitive: false,
);

const Duration _totalTimeout = Duration(minutes: 30);
const Duration _hostReadyTimeout = Duration(minutes: 20);
const Duration _turnTimeout = Duration(minutes: 5);
const Duration _closeTimeout = Duration(seconds: 60);
const Duration _applyUpdateTimeout = Duration(minutes: 15);
const Duration _rollbackTimeout = Duration(minutes: 10);

final _Redactor _redactor = _Redactor();

void _logLine(String text) {
  // 统一脱敏并截断，保证 logcat 中不出现原始密钥/token/路径。
  final sanitized = _redactor.redact(text);
  // ignore: avoid_print
  print('$_logPrefix $sanitized');
}

void _stage(String name, [String detail = '']) {
  _logLine(detail.isEmpty ? '[STAGE] $name' : '[STAGE] $name $detail');
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final status = ValueNotifier<String>('starting');
  runApp(_SmokeApp(status: status));
  // 首帧后启动：MethodChannel（原生 node 路径）与 path_provider 在引擎绑定就绪后可用。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(_runSmoke(status));
  });
}

/// 严格升级验收开关（默认关）：仅在构建时 `--dart-define=ANDROID_DSH_SMOKE_REQUIRE_UPDATE=1` 生效。
final bool _requireUpdate = AndroidDshSmokeResult.requireUpdateFromEnv(
  const String.fromEnvironment(AndroidDshSmokeResult.requireUpdateDefine),
);

Future<void> _runSmoke(ValueNotifier<String> status) async {
  final run = _SmokeRun(status);
  try {
    // execute() 内部已完成宿主关闭、残留检查与临时目录清理；之后才输出终态行，
    // 保证严格模式下升级跳过时先清理再 FAIL，且不会先输出 PASS。
    await run.execute().timeout(_totalTimeout);
    final line = AndroidDshSmokeResult.passOrStrictFailure(
      update: run.updateOutcome,
      skipReason: run.updateSkipReason,
      requireUpdate: _requireUpdate,
    );
    _logLine(line);
    status.value = line.startsWith('[RESULT] PASS')
        ? 'PASS'
        : 'FAIL: update required but skipped (${run.updateSkipReason})';
  } on TimeoutException {
    final reason = 'total timeout after ${_totalTimeout.inMinutes}min';
    _logLine(AndroidDshSmokeResult.failure(reason));
    status.value = 'FAIL: $reason';
  } catch (error) {
    final reason = _redactor.redact(_describeError(error));
    _logLine(AndroidDshSmokeResult.failure(reason));
    status.value = 'FAIL: $reason';
  }
}

String _describeError(Object error) {
  if (error is TimeoutException) {
    final message = error.message;
    return message == null || message.isEmpty ? 'timeout' : 'timeout: $message';
  }
  if (error is StateError) return error.message;
  return error.toString();
}

final class _SmokeRun {
  _SmokeRun(this.status);

  final ValueNotifier<String> status;

  AppRuntime? _runtime;
  AgentIntegrationController? _controller;
  AgentChatController? _chat;
  _ModelStub? _stub;
  StreamSubscription<AgentHostEvent>? _hostSub;
  final List<AgentHostEvent> _events = <AgentHostEvent>[];
  bool _closed = false;
  AndroidDshUpdateOutcome _updateOutcome = AndroidDshUpdateOutcome.skipped;
  String? _updateSkipReason = AndroidDshUpdateSkipReason.notRun;

  AndroidDshUpdateOutcome get updateOutcome => _updateOutcome;
  String? get updateSkipReason => _updateSkipReason;

  /// 升级覆验被跳过：记录固定原因代码，阶段日志可带脱敏细节。
  void _markUpdateSkipped(String reasonCode, {String detail = ''}) {
    _updateOutcome = AndroidDshUpdateOutcome.skipped;
    _updateSkipReason = reasonCode;
    _stage(
      'update_skip',
      detail.isEmpty ? 'reason=$reasonCode' : 'reason=$reasonCode $detail',
    );
  }

  Future<void> execute() async {
    _stage('boot', 'platform=${Platform.operatingSystem}');
    final tmp = await getTemporaryDirectory();
    final root = Directory(
      '${tmp.path}${Platform.pathSeparator}android_dsh_smoke',
    );
    _redactor.addSecret(root.path);
    await _deleteDir(root);
    await root.create(recursive: true);
    _stage('temp_dir', 'private=true');
    try {
      await _runStages(root);
      await _closeAndVerify();
      final removed = await _deleteDir(root);
      if (!removed) throw StateError('临时目录清理失败');
      _stage('temp_cleanup', 'removed=true');
    } finally {
      await _fallbackClose();
      await _deleteDir(root);
      await _stub?.close();
    }
  }

  /// 启动时比对 APK 内正式 lock asset 的 sha256 与仓库最终清单一致。
  Future<void> _verifyLockAsset() async {
    final data = await rootBundle.load(AndroidDshLock.assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final digest = sha256.convert(bytes).toString();
    final lock = await AndroidDshLock.load();
    final packages = lock.packages;
    var hasSdkMinimal = false;
    var hasNodeAddon = false;
    var hasUndici = false;
    var hasHttpProxy = false;
    String? undiciVersion;
    String? httpProxyUndiciSpec;
    for (final entry in packages) {
      if (entry is Map) {
        final name = '${entry['name']}';
        if (name == '@deepseek-ai/dsh-sdk-minimal') hasSdkMinimal = true;
        if (name.startsWith('node-addon-')) hasNodeAddon = true;
        if (name == 'undici') {
          hasUndici = true;
          undiciVersion = '${entry['version']}';
        }
        if (name == '@deepseek-ai/dsh-http-proxy') {
          hasHttpProxy = true;
          final deps = entry['dependencies'];
          if (deps is Map && deps['undici'] != null) {
            httpProxyUndiciSpec = '${deps['undici']}';
          }
        }
      }
    }
    final baseline = lock.baseline.runtimeVersion;
    _stage(
      'lock_asset',
      'bytes=${bytes.length} sha256Prefix=${digest.substring(0, 8)} '
          'sha256Match=${digest == _expectedLockSha256} parsed=true '
          'lockHashMatch=${lock.lockHash == digest} packages=${packages.length} '
          'baseline=$baseline sdkMinimal=$hasSdkMinimal nodeAddon=$hasNodeAddon '
          'httpProxy=$hasHttpProxy undici=$hasUndici($undiciVersion) '
          'httpProxyUndici=$httpProxyUndiciSpec',
    );
    if (digest != _expectedLockSha256) {
      throw StateError('APK 内 lock asset 的 sha256 与正式资产不一致');
    }
    if (lock.lockHash != digest) {
      throw StateError('AndroidDshLock.lockHash 与 asset 字节 sha256 不一致');
    }
    if (!hasSdkMinimal) {
      throw StateError('lock packages 缺少 @deepseek-ai/dsh-sdk-minimal');
    }
    if (hasNodeAddon) {
      throw StateError('lock packages 仍含 node-addon-* 条目');
    }
    if (!hasHttpProxy) {
      throw StateError('lock packages 缺少 @deepseek-ai/dsh-http-proxy');
    }
    if (httpProxyUndiciSpec == null) {
      throw StateError('@deepseek-ai/dsh-http-proxy 未声明 undici 依赖');
    }
    if (!hasUndici) {
      throw StateError('lock packages 缺少 dsh-http-proxy 依赖的官方 undici');
    }
    if (undiciVersion != httpProxyUndiciSpec) {
      throw StateError('lock undici 版本与 dsh-http-proxy 声明不一致');
    }
    if (baseline != _expectedBaselineVersion) {
      throw StateError('lock baseline 版本不符：$baseline');
    }
  }

  /// 记录宿主启动/退出事件证据（进程 ID、版本、退出码），不含路径/密钥。
  void _hostEvidence(String tag) {
    final started = _events.whereType<AgentHostStarted>().toList();
    final exited = _events.whereType<AgentHostExited>().toList();
    final lastStart = started.isEmpty ? null : started.last.info;
    final lastExit = exited.isEmpty ? null : exited.last;
    _stage(
      'host_evidence',
      'at=$tag starts=${started.length} '
          'lastPid=${lastStart?.process.processId ?? '-'} '
          'serverVersion=${lastStart?.serverVersion ?? '-'} '
          'runtimeVersion=${lastStart?.process.runtimeVersion ?? '-'} '
          'exits=${exited.length} lastExitCode=${lastExit?.exitCode ?? '-'} '
          'lastExitExpected=${lastExit?.expected ?? '-'}',
    );
  }

  Future<void> _runStages(Directory root) async {
    await _verifyLockAsset();
    // ------------------------------------------------------------------
    // 1. 生产运行时装配（AppRuntime 现有工厂）
    // ------------------------------------------------------------------
    final runtime = await AppRuntime.create(
      dataDirectory: root.path,
      runtimeManifest: null,
    );
    _runtime = runtime;
    final credentials = runtime.credentials.current;
    _redactor.addSecret(credentials.mcpToken);
    _redactor.addSecret(credentials.wsToken);
    _stage(
      'runtime',
      'embeddedAgentHost=${runtime.embeddedAgentHost.runtimeType != Object} '
          'locatorIsEmbeddedAndroid=${runtime.runtimeLocator is EmbeddedAndroidRuntime}',
    );

    // ------------------------------------------------------------------
    // 2. 内置本机回环模型 stub（先绑定、未 arm 前拒绝服务并记违规）
    // ------------------------------------------------------------------
    final stub = await _ModelStub.start(
      fakeApiKey: _fakeApiKey,
      finalText: _finalAssistantText,
    );
    _stub = stub;
    _stage('stub', 'loopback=true port=${stub.port} armed=false');

    // 预置唯一书源，供真实 mcp__legado__list_sources 返回。
    await runtime.services.repository.save(
      const BookSource(bookSourceUrl: _sourceUrl, bookSourceName: _sourceName),
    );

    // ------------------------------------------------------------------
    // 3. 嵌入控制器 + 会话控制器 + 模型配置（仅虚拟凭据）
    // ------------------------------------------------------------------
    _hostSub = runtime.embeddedAgentHost.events.listen(_events.add);
    final controller = AgentIntegrationController(
      host: ServiceHostAgentHost(runtime.host),
      credentials: runtime.credentials,
      draftService: runtime.draftService,
      repository: runtime.services.repository,
      storage: InMemoryReaderStorage(),
      embeddedAgentHost: runtime.embeddedAgentHost,
      runtimeManifest: runtime.runtimeManifest,
      runtimeLocator: runtime.runtimeLocator,
      runtimeInstaller: runtime.runtimeInstaller,
      agentSessionStore: runtime.agentSessionStore,
      agentHostConfigStore: runtime.agentHostConfigStore,
      modelCredentialsStore: runtime.modelCredentialsStore,
      agentHostLayout: runtime.agentHostLayout,
    );
    _controller = controller;
    await controller.init();
    await controller.setRuntimeUpdatePolicy(RuntimeUpdatePolicy.manual);
    if (!controller.embeddedAndroid ||
        runtime.runtimeLocator is! EmbeddedAndroidRuntime) {
      throw StateError('AndroidEmbeddedRuntimeBackend 未由 AppRuntime 装配');
    }
    _stage(
      'backend',
      'embeddedAndroid=true updatesSupported=${controller.runtimeUpdatesSupported} '
          'mode=${controller.mode.name}',
    );

    final chat = controller.ensureChatController();
    _chat = chat;
    await chat.initialize();
    final configError = await chat.applyModelConfig(
      AgentModelConfig(
        baseURL: stub.baseUrl,
        credentialRef: AgentModelConfig.defaultCredentialRef,
      ),
      newApiKey: _fakeApiKey,
    );
    if (configError != null) {
      throw StateError('applyModelConfig 失败：$configError');
    }

    // 在 stub 进入可服务状态（arm）前，核实持久化模型配置仅指向回环 stub 且凭据为虚拟值。
    final storedConfig = await runtime.agentHostConfigStore.read();
    final storedBase = storedConfig.model.baseURL;
    final parsedBase = storedBase == null ? null : Uri.tryParse(storedBase);
    if (parsedBase == null ||
        parsedBase.host != '127.0.0.1' ||
        parsedBase.port != stub.port) {
      throw StateError('模型 baseURL 未指向本机回环 stub');
    }
    final entry = await runtime.modelCredentialsStore.read(
      AgentModelConfig.defaultCredentialRef,
    );
    if (entry == null || entry.value != _fakeApiKey) {
      throw StateError('模型凭据不是虚拟凭据');
    }
    final proxyEnvPresent = const <String>[
      'HTTP_PROXY',
      'HTTPS_PROXY',
      'http_proxy',
      'https_proxy',
    ].any((name) => (Platform.environment[name] ?? '').isNotEmpty);
    stub.arm();
    _stage(
      'model_guard',
      'baseUrlLoopback=true virtualCredential=true stubArmed=true '
          'proxyEnv=$proxyEnvPresent',
    );

    // ------------------------------------------------------------------
    // 4. 启动内嵌宿主（npm 下载/校验 → runtime 安装 → DSH initialize）
    //    走 AppRuntime.create 的生产装配（AndroidNodeLauncher + SdkAgentHost），
    //    不注入自定义 launcher/参数/能力，由生产代码决定 profile 与工具集。
    // ------------------------------------------------------------------
    _stage('host_start', 'mode=embedded');
    final modeFuture = controller.setMode(AgentMode.embedded);
    await _awaitOperation(
      modeFuture,
      timeout: _hostReadyTimeout,
      label: 'host_start',
    );
    if (controller.embeddedError != null) {
      throw StateError('内嵌宿主启动失败：${controller.embeddedError}');
    }
    if (!controller.embeddedReady ||
        controller.embeddedHostState != AgentHostState.ready) {
      throw StateError('内嵌宿主未就绪：state=${controller.embeddedHostState.name}');
    }
    final startedEvents = _events.whereType<AgentHostStarted>().toList();
    if (startedEvents.isEmpty) {
      throw StateError('未观察到 AgentHostStarted（DSH initialize 未完成）');
    }
    final startInfo = startedEvents.last.info;
    final mcpPort = runtime.host.mcpPort;
    final debugWsPort = runtime.host.debugWsPort ?? 0;
    if (mcpPort <= 0 || debugWsPort <= 0) {
      throw StateError(
        '本地服务端口未就绪：mcpReady=${mcpPort > 0} debugWsReady=${debugWsPort > 0}',
      );
    }
    final baselineVersion =
        controller.currentRuntimeVersion ?? startInfo.process.runtimeVersion;
    _stage(
      'dsh_initialize',
      'serverVersion=${startInfo.serverVersion} '
          'runtimeVersion=${startInfo.process.runtimeVersion ?? '-'} '
          'initializeMs=${startInfo.initializeElapsed.inMilliseconds} '
          'mcpPortReady=true debugWsPortReady=true',
    );
    _hostEvidence('initial');

    // ------------------------------------------------------------------
    // 5. 回合：真实 mcp__legado__list_sources 调用并核实真实返回
    // ------------------------------------------------------------------
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _LoopbackOnlyHttpOverrides(previousOverrides);
    try {
      await chat.newSession();
      final sessionId = chat.currentSessionId;
      if (sessionId == null) {
        throw StateError('newSession 失败：${chat.errorText ?? ''}');
      }
      final disabled = chat.sendDisabledReason;
      if (disabled != null) throw StateError('无法发送消息：$disabled');
      _stage('turn1', 'sessionCreated=true send=true');
      final sent = await chat.sendMessage(_turnPrompt);
      if (!sent) {
        throw StateError('sendMessage 返回 false：${chat.errorText ?? ''}');
      }
      final turnEnd = await _waitTurnEnded(sessionId: sessionId, afterCount: 0);
      if (turnEnd.kind != SessionTurnEndKind.completed) {
        throw StateError(
          '回合未正常完成：kind=${turnEnd.kind.name} '
          'code=${turnEnd.errorCode ?? '-'} message=${turnEnd.errorMessage ?? '-'}',
        );
      }
      await _settleTurn(chat);

      final toolCalls = _events
          .whereType<ToolCallStarted>()
          .where((event) => event.sessionId == sessionId)
          .toList();
      final toolNames = toolCalls.map((event) => event.toolName).toList();
      final listCall = toolCalls
          .where((event) => event.toolName == _listSourcesTool)
          .toList();
      if (listCall.isEmpty) {
        throw StateError('未观察到 $_listSourcesTool 工具调用：$toolNames');
      }
      final results = _events
          .whereType<ToolResultReceived>()
          .where((event) => event.sessionId == sessionId)
          .toList();
      if (results.isEmpty) throw StateError('未收到工具结果事件');
      if (results.any((event) => event.isError)) {
        throw StateError('存在 isError=true 的工具结果');
      }
      final listResult = results
          .where((event) => event.callId == listCall.first.callId)
          .toList();
      if (listResult.isEmpty) throw StateError('未找到 list_sources 的工具结果事件');
      final preview = listResult.first.textPreview;
      if (!preview.contains(_sourceName) || !preview.contains('共 1 条')) {
        throw StateError('list_sources 工具结果未包含预置书源或计数');
      }

      final assistantTexts = _events
          .whereType<AssistantMessage>()
          .where((event) => event.sessionId == sessionId)
          .map((event) => event.text)
          .where((text) => text.trim().isNotEmpty)
          .toList();
      if (!assistantTexts.contains(_finalAssistantText)) {
        throw StateError('未收到期望的 assistant 文本');
      }

      // stub 侧记录：真实 MCP 返回确实回到模型，且全部请求携带虚拟凭据、已 arm。
      final stubRequests = stub.requests;
      if (stubRequests.isEmpty) throw StateError('模型 stub 未收到任何请求');
      final stubToolTexts = <String>[
        for (final request in stubRequests)
          for (final result
              in (request['toolResults'] as List? ?? const <Object?>[]))
            if (result is Map && result['text'] is String)
              result['text'] as String,
      ].join('\n');
      if (!stubToolTexts.contains(_sourceName) ||
          !stubToolTexts.contains('共 1 条')) {
        throw StateError('stub 未从 tool_result 中收到真实 list_sources 返回');
      }
      if (stubRequests.any(
        (request) => request['hasVirtualCredential'] != true,
      )) {
        throw StateError('stub 收到非虚拟凭据的模型请求');
      }
      if (stubRequests.any((request) => request['armed'] != true)) {
        throw StateError('stub 在 arm 之前收到模型请求');
      }
      if (stubRequests.any(
        (request) => !(request['toolNames'] as List? ?? const <Object?>[])
            .contains(_listSourcesTool),
      )) {
        throw StateError('模型请求未携带 $_listSourcesTool 工具定义');
      }

      // 从 stub 真正收到的 tools 提炼工具名：必须含 mcp__legado__list_sources，且不得出现
      // 任何非 legado MCP 工具（sdk-minimal 不提供终端/bash、读写文件、工作目录等内建工具）。
      // 非预期工具一律按真实失败上报，不吞掉。
      final receivedTools = stub.allToolNames.toList()..sort();
      _stage(
        'tools',
        'count=${receivedTools.length} names=[${receivedTools.join(',')}]',
      );
      if (!receivedTools.contains(_listSourcesTool)) {
        throw StateError('模型请求 tools 缺少 $_listSourcesTool');
      }
      // sdk-minimal 宿主自带的只读 MCP 资源助手（仅列/读 MCP 资源，非终端/文件工具），
      // 与 legado MCP 工具并列出现在 tools 中，属正常宿主能力，放行但不计入 legado 工具。
      const allowedHostTools = <String>{
        'list_mcp_resources',
        'list_mcp_resource_templates',
        'read_mcp_resource',
      };
      final hostResourceTools = receivedTools
          .where(allowedHostTools.contains)
          .toList();
      final nonLegadoTools = receivedTools
          .where(
            (name) =>
                !name.startsWith('mcp__legado__') &&
                !allowedHostTools.contains(name),
          )
          .toList();
      if (hostResourceTools.isNotEmpty) {
        _stage(
          'tools_host',
          'resourceHelpers=[${hostResourceTools.join(',')}]',
        );
      }
      if (nonLegadoTools.isNotEmpty) {
        final forbidden = nonLegadoTools
            .where(_forbiddenBuiltinToolPattern.hasMatch)
            .toList();
        if (forbidden.isNotEmpty) {
          throw StateError(
            '模型请求 tools 含禁止的终端/文件/工作目录工具：${forbidden.join(',')}',
          );
        }
        throw StateError('模型请求 tools 含非预期工具：${nonLegadoTools.join(',')}');
      }
      if (stub.violations != 0) {
        throw StateError('stub 违规计数非零：${stub.violations}');
      }
      if (_LoopbackOnlyHttpOverrides.blockedCount != 0) {
        throw StateError(
          '回合期间出现被拦截的非回环连接：${_LoopbackOnlyHttpOverrides.blockedCount}',
        );
      }
      _stage(
        'turn1_ok',
        'tool=list_sources resultOk=true assistantTextOk=true '
            'stubRequests=${stub.requestCount} violations=0',
      );

      // 独立回环 MCP 客户端复核真实 list_sources（真实 token 鉴权）。
      final directText = await _McpClient(
        port: mcpPort,
        token: credentials.mcpToken,
      ).listSources();
      if (!directText.contains(_sourceName) || !directText.contains('共 1 条')) {
        throw StateError('直接 MCP list_sources 未包含预置书源或计数');
      }
      _stage('mcp_direct', 'listSources=true');
    } finally {
      HttpOverrides.global = previousOverrides;
    }

    // ------------------------------------------------------------------
    // 6. 可选覆验：check → stage → activate → 重开 → rollback（存在兼容更新时）
    // ------------------------------------------------------------------
    if (baselineVersion != null) {
      await _verifyRuntimeUpdate(
        controller: controller,
        chat: chat,
        runtime: runtime,
        baselineVersion: baselineVersion,
      );
    } else {
      _markUpdateSkipped(AndroidDshUpdateSkipReason.noBaselineVersion);
    }
  }

  Future<void> _verifyRuntimeUpdate({
    required AgentIntegrationController controller,
    required AgentChatController chat,
    required AppRuntime runtime,
    required String baselineVersion,
  }) async {
    _stage('update_check', 'baseline=$baselineVersion');
    try {
      await _awaitOperation(
        controller.checkRuntimeUpdate(),
        timeout: const Duration(minutes: 3),
        label: 'update_check',
      );
      await _awaitUpdateIdle(controller, const Duration(minutes: 3));
    } catch (error) {
      // 更新覆验是可选附加项：检查失败（如更新源网络不可达）按固定代码 skip 记录；
      // 是否算 FAIL 由严格开关在正常清理后决定（见 _runSmoke）。
      final detail = _redactor.redact(_describeError(error));
      _markUpdateSkipped(
        AndroidDshUpdateSkipReason.checkError,
        detail: 'error=$detail',
      );
      return;
    }
    if (!controller.runtimeUpdateAvailable) {
      _markUpdateSkipped(
        AndroidDshUpdateSkipReason.noCompatibleUpdate,
        detail: 'message=${controller.runtimeUpdateMessage ?? '-'}',
      );
      return;
    }
    final available = controller.availableRuntimeVersion;
    if (available == null || available == baselineVersion) {
      _markUpdateSkipped(
        AndroidDshUpdateSkipReason.noCompatibleUpdate,
        detail: 'available=${available ?? '-'} baseline=$baselineVersion',
      );
      return;
    }
    final startedBeforeApply = _events.whereType<AgentHostStarted>().toList();
    _stage('update_apply', 'from=$baselineVersion to=$available');
    final applyFuture = controller.applyRuntimeUpdate();
    await _awaitOperation(
      applyFuture,
      timeout: _applyUpdateTimeout,
      label: 'update_apply',
    );
    await _awaitUpdateIdle(controller, const Duration(minutes: 2));
    if (controller.embeddedError != null) {
      throw StateError('更新激活失败：${controller.embeddedError}');
    }
    if (!controller.embeddedReady ||
        controller.embeddedHostState != AgentHostState.ready) {
      throw StateError('更新激活后宿主未就绪：state=${controller.embeddedHostState.name}');
    }
    final startedAfterApply = _events.whereType<AgentHostStarted>().toList();
    final applyVersion =
        controller.currentRuntimeVersion ??
        (startedAfterApply.isEmpty
            ? null
            : startedAfterApply.last.info.process.runtimeVersion);
    if (applyVersion != available) {
      throw StateError(
        '更新激活后运行时版本不符：expected=$available actual=${applyVersion ?? '-'}',
      );
    }
    final pidBeforeApply = startedBeforeApply.isEmpty
        ? null
        : startedBeforeApply.last.info.process.processId;
    final pidAfterApply = startedAfterApply.isEmpty
        ? null
        : startedAfterApply.last.info.process.processId;
    if (startedAfterApply.length <= startedBeforeApply.length ||
        pidAfterApply == null ||
        pidAfterApply == pidBeforeApply) {
      throw StateError(
        '更新激活后未见新的宿主进程：pidBefore=$pidBeforeApply '
        'pidAfter=$pidAfterApply',
      );
    }
    _stage(
      'update_activated',
      'version=$applyVersion rollbackAvailable=${controller.runtimeRollbackAvailable} '
          'pidBefore=$pidBeforeApply pidAfter=$pidAfterApply',
    );
    _hostEvidence('after_apply');

    // 重开：Android 内嵌会话不跨进程持久化，宿主重启后本地历史只能查看，
    // 因此必须新建会话再跑纯文本回合 + 真实 MCP 复核。
    await chat.refreshSessions();
    await chat.newSession();
    if (chat.currentSessionId == null) {
      throw StateError('更新后新建会话失败：${chat.errorText ?? ''}');
    }
    await _runTextTurn(chat, '请只回复一句确认');
    final directAfterApply = await _McpClient(
      port: runtime.host.mcpPort,
      token: runtime.credentials.current.mcpToken,
    ).listSources();
    if (!directAfterApply.contains(_sourceName)) {
      throw StateError('更新后 MCP list_sources 未包含预置书源');
    }
    _stage(
      'update_reopen',
      'newSession=true textTurn=true mcpListSources=true',
    );

    if (!controller.runtimeRollbackAvailable) {
      throw StateError('更新激活后未提供回滚可用性');
    }
    _stage('update_rollback', 'to=$baselineVersion');
    final rollbackFuture = controller.rollbackRuntimeUpdate();
    await _awaitOperation(
      rollbackFuture,
      timeout: _rollbackTimeout,
      label: 'update_rollback',
    );
    await _awaitUpdateIdle(controller, const Duration(minutes: 2));
    if (controller.embeddedError != null) {
      throw StateError('回滚失败：${controller.embeddedError}');
    }
    if (!controller.embeddedReady ||
        controller.embeddedHostState != AgentHostState.ready) {
      throw StateError('回滚后宿主未就绪：state=${controller.embeddedHostState.name}');
    }
    final startedAfterRollback = _events.whereType<AgentHostStarted>().toList();
    final rollbackVersion =
        controller.currentRuntimeVersion ??
        (startedAfterRollback.isEmpty
            ? null
            : startedAfterRollback.last.info.process.runtimeVersion);
    if (rollbackVersion != baselineVersion) {
      throw StateError(
        '回滚后运行时版本不符：expected=$baselineVersion actual=${rollbackVersion ?? '-'}',
      );
    }
    final pidAfterRollback = startedAfterRollback.isEmpty
        ? null
        : startedAfterRollback.last.info.process.processId;
    if (startedAfterRollback.length <= startedAfterApply.length ||
        pidAfterRollback == null ||
        pidAfterRollback == pidAfterApply) {
      throw StateError(
        '回滚后未见新的宿主进程：pidAfterApply=$pidAfterApply '
        'pidAfterRollback=$pidAfterRollback',
      );
    }
    final directAfterRollback = await _McpClient(
      port: runtime.host.mcpPort,
      token: runtime.credentials.current.mcpToken,
    ).listSources();
    if (!directAfterRollback.contains(_sourceName)) {
      throw StateError('回滚后 MCP list_sources 未包含预置书源');
    }
    // 回滚同样重启宿主进程：新建会话再验证一次纯文本回合。
    await chat.refreshSessions();
    await chat.newSession();
    if (chat.currentSessionId == null) {
      throw StateError('回滚后新建会话失败：${chat.errorText ?? ''}');
    }
    await _runTextTurn(chat, '请只回复一句确认');
    _stage(
      'update_rollback_ok',
      'version=$rollbackVersion pidAfter=$pidAfterRollback '
          'newSession=true textTurn=true mcpListSources=true',
    );
    _hostEvidence('after_rollback');
    // 只有 apply（含激活/重开）与 rollback 全部完成且走到这里，才允许标 verified。
    _updateOutcome = AndroidDshUpdateOutcome.verified;
    _updateSkipReason = null;
    _stage('update_verified', 'apply=true rollback=true');
  }

  Future<void> _awaitUpdateIdle(
    AgentIntegrationController controller,
    Duration timeout,
  ) async {
    final deadline = DateTime.now().add(timeout);
    while (controller.updateBusy || controller.busy) {
      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException('等待运行时更新空闲超时');
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  Future<void> _awaitOperation(
    Future<void> future, {
    required Duration timeout,
    required String label,
  }) async {
    var done = false;
    Object? failure;
    StackTrace? failureStack;
    unawaited(
      future.then(
        (_) => done = true,
        onError: (Object error, StackTrace stack) {
          failure = error;
          failureStack = stack;
          done = true;
        },
      ),
    );
    final watch = Stopwatch()..start();
    String? lastPhase;
    var lastBeat = 0;
    while (!done) {
      if (watch.elapsed > timeout) {
        throw TimeoutException('$label 超时（${timeout.inMinutes} 分钟）');
      }
      final install = _controller?.runtimeInstallProgress;
      final update = _controller?.updateProgress;
      final phase =
          '${install?.phase.name ?? '-'}/${update?.phase.name ?? '-'}';
      if (phase != lastPhase) {
        lastPhase = phase;
        _stage(
          '$label.progress',
          'install=${install?.phase.name ?? '-'} update=${update?.phase.name ?? '-'}',
        );
      }
      final elapsed = watch.elapsed.inSeconds;
      if (elapsed >= lastBeat + 15) {
        lastBeat = elapsed;
        _stage(
          '$label.wait',
          'elapsed=${elapsed}s install=${install?.phase.name ?? '-'}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (failure != null) {
      Error.throwWithStackTrace(failure!, failureStack ?? StackTrace.current);
    }
    _stage('$label.done', 'elapsedMs=${watch.elapsedMilliseconds}');
  }

  Future<SessionTurnEnded> _waitTurnEnded({
    required String sessionId,
    required int afterCount,
  }) async {
    final deadline = DateTime.now().add(_turnTimeout);
    final handledApprovals = <Object>{};
    final handledQuestions = <Object>{};
    while (DateTime.now().isBefore(deadline)) {
      final ended = _events
          .whereType<SessionTurnEnded>()
          .where((event) => event.sessionId == sessionId)
          .toList();
      if (ended.length > afterCount) return ended[afterCount];
      final chat = _chat;
      if (chat != null) {
        for (final approval in chat.pendingApprovals) {
          if (handledApprovals.add(approval.requestId)) {
            await chat.respondApproval(approval, ApprovalDecision.allowedOnce);
          }
        }
        for (final question in chat.pendingQuestions) {
          if (handledQuestions.add(question.requestId)) {
            await chat.answerQuestion(question, QuestionAnswer.cancelled());
          }
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    throw TimeoutException('等待回合结束超时（sessionId=$sessionId）');
  }

  Future<void> _settleTurn(AgentChatController chat) async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (chat.turnRunning && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  Future<void> _runTextTurn(AgentChatController chat, String prompt) async {
    if (chat.contextLost || chat.sendDisabledReason != null) {
      await chat.newSession();
    }
    final sessionId = chat.currentSessionId;
    if (sessionId == null) {
      throw StateError('newSession 失败：${chat.errorText ?? ''}');
    }
    final disabled = chat.sendDisabledReason;
    if (disabled != null) throw StateError('无法发送消息：$disabled');
    final endedBefore = _events
        .whereType<SessionTurnEnded>()
        .where((event) => event.sessionId == sessionId)
        .length;
    final sent = await chat.sendMessage(prompt);
    if (!sent) throw StateError('sendMessage 返回 false：${chat.errorText ?? ''}');
    final end = await _waitTurnEnded(
      sessionId: sessionId,
      afterCount: endedBefore,
    );
    if (end.kind != SessionTurnEndKind.completed) {
      throw StateError(
        '回合未正常完成：kind=${end.kind.name} code=${end.errorCode ?? '-'} '
        'message=${end.errorMessage ?? '-'}',
      );
    }
    await _settleTurn(chat);
    final texts = _events
        .whereType<AssistantMessage>()
        .where((event) => event.sessionId == sessionId)
        .map((event) => event.text)
        .where((text) => text.trim().isNotEmpty)
        .toList();
    if (texts.isEmpty) throw StateError('未收到 assistant 文本');
  }

  Future<void> _closeAndVerify() async {
    final runtime = _runtime;
    final controller = _controller;
    final chat = _chat;
    final stub = _stub;
    if (runtime == null) {
      _closed = true;
      return;
    }
    final startedEvents = _events.whereType<AgentHostStarted>().toList();
    final lastPid = startedEvents.isEmpty
        ? null
        : startedEvents.last.info.process.processId;
    final mcpPort = runtime.host.mcpPort;
    final debugWsPort = runtime.host.debugWsPort ?? 0;

    _stage('close', 'begin=true');
    chat?.dispose();
    controller?.dispose();
    await runtime.close().timeout(_closeTimeout);
    _closed = true;
    await _hostSub?.cancel();
    _hostSub = null;
    _hostEvidence('closed');

    final stateClosed =
        runtime.embeddedAgentHost.state == AgentHostState.closed;
    final pidGone = lastPid == null
        ? true
        : await _waitPidGone(lastPid, const Duration(seconds: 8));
    final mcpPortFree = mcpPort <= 0 ? true : await _canBind(mcpPort);
    final debugWsPortFree = debugWsPort <= 0
        ? true
        : await _canBind(debugWsPort);
    final stubViolations = stub?.violations ?? 0;
    await stub?.close();
    if (!stateClosed ||
        !pidGone ||
        !mcpPortFree ||
        !debugWsPortFree ||
        stubViolations != 0) {
      throw StateError(
        '关闭残留：stateClosed=$stateClosed pidGone=$pidGone '
        'mcpPortFree=$mcpPortFree debugWsPortFree=$debugWsPortFree '
        'stubViolations=$stubViolations',
      );
    }
    _stage(
      'close_ok',
      'hostState=closed pidGone=true mcpPortFree=true debugWsPortFree=true stubViolations=0',
    );
  }

  Future<void> _fallbackClose() async {
    if (_closed) return;
    _closed = true;
    try {
      await _hostSub?.cancel();
    } catch (_) {}
    try {
      _chat?.dispose();
    } catch (_) {}
    try {
      _controller?.dispose();
    } catch (_) {}
    try {
      await _runtime?.close().timeout(const Duration(seconds: 30));
    } catch (_) {}
  }
}

Future<bool> _waitPidGone(int pid, Duration timeout) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (!Directory('/proc/$pid').existsSync()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return !Directory('/proc/$pid').existsSync();
}

Future<bool> _canBind(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return true;
  } catch (_) {
    return false;
  }
}

Future<bool> _deleteDir(Directory dir) async {
  for (var attempt = 0; attempt < 3; attempt += 1) {
    if (!dir.existsSync()) return true;
    try {
      await dir.delete(recursive: true);
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }
  return !dir.existsSync();
}

/// 脱敏器：屏蔽虚拟密钥、token、绝对路径与长随机串。
final class _Redactor {
  final Set<String> _secrets = <String>{};

  void addSecret(String value) {
    final trimmed = value.trim();
    if (trimmed.length >= 4) _secrets.add(trimmed);
  }

  String redact(String text) {
    var out = text;
    for (final secret in _secrets) {
      out = out.replaceAll(secret, '***');
    }
    out = out.replaceAll(RegExp(r'sk-[A-Za-z0-9._-]+'), 'sk-***');
    out = out.replaceAll(RegExp(r'[A-Za-z0-9_-]{32,}'), '***');
    out = out.replaceAll(RegExp(r'''(?:[A-Za-z]:\\|/)[^\s"']+'''), '<path>');
    out = out.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (out.length > 1500) {
      out = '${out.substring(0, 1500)}…';
    }
    return out;
  }
}

/// 回合期间生效的 HttpClient 护栏：只允许回环地址，其余连接直接拒绝并计数。
final class _LoopbackOnlyHttpOverrides extends HttpOverrides {
  _LoopbackOnlyHttpOverrides(this._previous);

  static int blockedCount = 0;

  final HttpOverrides? _previous;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client =
        _previous?.createHttpClient(context) ?? super.createHttpClient(context);
    client.findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      final host = uri.host.toLowerCase();
      if (host != '127.0.0.1' && host != 'localhost' && host != '::1') {
        blockedCount += 1;
        throw StateError('non-loopback connection blocked');
      }
      return Socket.startConnect(
        host == 'localhost' ? '127.0.0.1' : host,
        uri.port,
      );
    };
    return client;
  }
}

/// 程序化本机 HTTP 模型 stub（Anthropic Messages 兼容 SSE）。
///
/// 与 scripts/dsh/stub-model-server.mjs 的响应格式一致：
/// - 仅绑定 127.0.0.1，仅接受 POST `.../messages`；
/// - 第 1 个请求返回 tool_use `mcp__legado__list_sources`，收到匹配的 tool_result 后
///   第 2 个请求返回最终文本，之后一律返回 `OK`；
/// - arm 之前收到的请求或携带非虚拟凭据的请求计入 violations。
final class _ModelStub {
  _ModelStub._(
    this._server, {
    required this._fakeApiKey,
    required this._finalText,
  }) {
    _server.listen(_handle, onError: (_) {});
  }

  static Future<_ModelStub> start({
    required String fakeApiKey,
    required String finalText,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _ModelStub._(server, fakeApiKey: fakeApiKey, finalText: finalText);
  }

  final HttpServer _server;
  final String _fakeApiKey;
  final String _finalText;
  final List<Map<String, Object?>> _requests = <Map<String, Object?>>[];

  bool _armed = false;
  bool _closed = false;
  int _violations = 0;
  int _stepIndex = 0;
  String? _pendingToolUseId;
  int _toolCounter = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';
  int get port => _server.port;
  int get violations => _violations;
  int get requestCount => _requests.length;
  List<Map<String, Object?>> get requests =>
      List<Map<String, Object?>>.unmodifiable(_requests);

  /// 所有请求中 stub 实际收到的工具名并集（已排序）。
  Set<String> get allToolNames => <String>{
    for (final request in _requests)
      for (final name in (request['toolNames'] as List? ?? const <Object?>[]))
        if (name is String) name,
  };

  void arm() {
    _armed = true;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'POST' || !request.uri.path.endsWith('/messages')) {
        response.statusCode = HttpStatus.notFound;
        response.headers.contentType = ContentType.json;
        response.write('{"error":"not found"}');
        await response.close();
        return;
      }
      final bodyText = await utf8.decoder.bind(request).join();
      Map<String, Object?> body;
      try {
        final decoded = jsonDecode(bodyText);
        if (decoded is! Map) throw const FormatException('not an object');
        body = Map<String, Object?>.from(decoded);
      } catch (_) {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }

      final messages = <Map<String, Object?>>[
        for (final item in (body['messages'] as List? ?? const <Object?>[]))
          if (item is Map) Map<String, Object?>.from(item),
      ];
      final resultBlocks = <Map<String, Object?>>[];
      for (final message in messages) {
        final content = message['content'];
        if (content is! List) continue;
        for (final block in content) {
          if (block is Map && block['type'] == 'tool_result') {
            resultBlocks.add(Map<String, Object?>.from(block));
          }
        }
      }

      final headerApiKey = request.headers.value('x-api-key');
      final authorization = request.headers.value('authorization');
      final bearer =
          authorization != null &&
              authorization.toLowerCase().startsWith('bearer ')
          ? authorization.substring(7).trim()
          : authorization;
      final credential = headerApiKey ?? bearer;
      final virtualCredential = credential != null && credential == _fakeApiKey;
      final requestNumber = _requests.length + 1;
      final armedAtRequest = _armed;
      if (!armedAtRequest) _violations += 1;
      if (credential != null && !virtualCredential) _violations += 1;

      if (_pendingToolUseId != null) {
        final matched = resultBlocks.any(
          (block) => block['tool_use_id'] == _pendingToolUseId,
        );
        if (matched) {
          _pendingToolUseId = null;
          _stepIndex += 1;
        }
      }

      // 记录 stub 真正收到的全部工具名（不筛选），供上层断言工具集合。
      final toolDefs = body['tools'] as List? ?? const <Object?>[];
      final toolNames = <String>{
        for (final tool in toolDefs)
          if (tool is Map && tool['name'] is String) tool['name'] as String,
      }.toList()..sort();
      final model = body['model'] is String
          ? body['model'] as String
          : AgentModelConfig.defaultModel;

      final events = <Map<String, Object?>>[
        <String, Object?>{
          'type': 'message_start',
          'message': <String, Object?>{
            'id': 'msg_android_smoke_$requestNumber',
            'type': 'message',
            'role': 'assistant',
            'model': model,
            'content': <Object?>[],
            'stop_reason': null,
            'stop_sequence': null,
            'usage': <String, Object?>{'input_tokens': 10, 'output_tokens': 1},
          },
        },
      ];

      final String stepKind;
      String? usedToolName;
      String? usedToolUseId;
      String? reply;
      if (_stepIndex == 0) {
        stepKind = 'tool';
        _toolCounter += 1;
        final toolUseId = 'toolu_android_smoke_$_toolCounter';
        usedToolName = _listSourcesTool;
        usedToolUseId = toolUseId;
        _pendingToolUseId = toolUseId;
        events.addAll(<Map<String, Object?>>[
          <String, Object?>{
            'type': 'content_block_start',
            'index': 0,
            'content_block': <String, Object?>{
              'type': 'tool_use',
              'id': toolUseId,
              'name': usedToolName,
              'input': <String, Object?>{},
            },
          },
          <String, Object?>{
            'type': 'content_block_delta',
            'index': 0,
            'delta': <String, Object?>{
              'type': 'input_json_delta',
              'partial_json': '{}',
            },
          },
          <String, Object?>{'type': 'content_block_stop', 'index': 0},
          <String, Object?>{
            'type': 'message_delta',
            'delta': <String, Object?>{
              'stop_reason': 'tool_use',
              'stop_sequence': null,
            },
            'usage': <String, Object?>{'output_tokens': 5},
          },
          <String, Object?>{'type': 'message_stop'},
        ]);
      } else {
        stepKind = 'text';
        reply = _stepIndex == 1 ? _finalText : 'OK';
        events.addAll(<Map<String, Object?>>[
          <String, Object?>{
            'type': 'content_block_start',
            'index': 0,
            'content_block': <String, Object?>{'type': 'text', 'text': ''},
          },
          <String, Object?>{
            'type': 'content_block_delta',
            'index': 0,
            'delta': <String, Object?>{'type': 'text_delta', 'text': reply},
          },
          <String, Object?>{'type': 'content_block_stop', 'index': 0},
          <String, Object?>{
            'type': 'message_delta',
            'delta': <String, Object?>{
              'stop_reason': 'end_turn',
              'stop_sequence': null,
            },
            'usage': <String, Object?>{'output_tokens': 2},
          },
          <String, Object?>{'type': 'message_stop'},
        ]);
      }

      _requests.add(<String, Object?>{
        'request': requestNumber,
        'stepKind': stepKind,
        'toolName': usedToolName,
        'toolUseId': usedToolUseId,
        'reply': reply,
        'model': model,
        'armed': armedAtRequest,
        'hasVirtualCredential': virtualCredential,
        'toolCount': toolDefs.length,
        'toolNames': toolNames,
        'toolResults': <Map<String, Object?>>[
          for (final block in resultBlocks)
            <String, Object?>{
              'toolUseId': block['tool_use_id'],
              'isError': block['is_error'] == true,
              'text': _toolResultText(block),
            },
        ],
      });

      response.statusCode = HttpStatus.ok;
      response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      response.headers.set('cache-control', 'no-cache');
      response.headers.set('connection', 'keep-alive');
      final buffer = StringBuffer();
      for (final event in events) {
        buffer.write('event: ${event['type']}\ndata: ${jsonEncode(event)}\n\n');
      }
      response.write(buffer.toString());
      await response.close();
    } catch (_) {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  static String _toolResultText(Map<String, Object?> block) {
    final content = block['content'];
    if (content is String) return content;
    if (content is List) {
      final parts = <String>[];
      for (final item in content) {
        if (item is Map && item['text'] is String) {
          parts.add(item['text'] as String);
        }
      }
      return parts.join('\n');
    }
    return '';
  }
}

/// 最小回环 MCP 客户端（真实 HTTP + 真实 token 鉴权），仅用于独立复核 list_sources。
final class _McpClient {
  _McpClient({required this.port, required this.token});

  final int port;
  final String token;

  Future<String> listSources() async {
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final init = await _post(client, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': <String, Object?>{
          'protocolVersion': '2025-06-18',
          'capabilities': <String, Object?>{},
          'clientInfo': <String, Object?>{
            'name': 'legado-android-dsh-smoke',
            'version': '1.0.0',
          },
        },
      });
      if (init.status != 200) {
        throw StateError('MCP initialize HTTP ${init.status}');
      }
      final sessionId = init.sessionId;
      final initialized = await _post(client, <String, Object?>{
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      }, sessionId: sessionId);
      if (initialized.status != 202) {
        throw StateError('MCP initialized HTTP ${initialized.status}');
      }
      final call = await _post(client, <String, Object?>{
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': <String, Object?>{
          'name': 'list_sources',
          'arguments': <String, Object?>{},
        },
      }, sessionId: sessionId);
      if (call.status != 200) {
        throw StateError('MCP tools/call HTTP ${call.status}');
      }
      final json = call.json;
      if (json == null) throw StateError('MCP tools/call 响应不是 JSON');
      if (json['error'] != null) {
        throw StateError('MCP tools/call 返回 JSON-RPC 错误');
      }
      final result = json['result'];
      if (result is! Map) throw StateError('MCP tools/call result 格式异常');
      if (result['isError'] == true) {
        throw StateError('MCP list_sources 返回 isError=true');
      }
      final content = result['content'];
      final texts = <String>[];
      if (content is List) {
        for (final item in content) {
          if (item is Map && item['text'] is String) {
            texts.add(item['text'] as String);
          }
        }
      }
      if (texts.isEmpty) throw StateError('MCP list_sources 返回空内容');
      return texts.join('\n');
    } finally {
      client.close(force: true);
    }
  }

  Future<({int status, String? sessionId, Map<String, Object?>? json})> _post(
    HttpClient client,
    Map<String, Object?> message, {
    String? sessionId,
  }) async {
    final request = await client.openUrl(
      'POST',
      Uri.parse('http://127.0.0.1:$port/mcp'),
    );
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.headers.set('X-Legado-Token', token);
    if (sessionId != null) request.headers.set('Mcp-Session-Id', sessionId);
    final bytes = utf8.encode(jsonEncode(message));
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    Map<String, Object?>? json;
    if (text.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) json = Map<String, Object?>.from(decoded);
      } catch (_) {
        json = null;
      }
    }
    return (
      status: response.statusCode,
      sessionId: response.headers.value('mcp-session-id'),
      json: json,
    );
  }
}

final class _SmokeApp extends StatelessWidget {
  const _SmokeApp({required this.status});

  final ValueNotifier<String> status;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: ValueListenableBuilder<String>(
              valueListenable: status,
              builder: (context, value, _) => Text(
                'Android DSH smoke: $value',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
