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
//   Web 检查期间再安装仅允许回环连接的 HttpOverrides 护栏，不发送模型请求；
// - 通过 AppRuntime 的现有工厂与生产控制器启动真正的 AndroidEmbeddedRuntimeBackend +
//   AndroidNodeLauncher（由 app_runtime.dart 默认装配），不自行拼装替身；
// - 运行结束关闭宿主并检查无残留（宿主状态、子进程、端口、临时目录），随后输出 PASS/FAIL。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/core/models/book_source.dart';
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

// 锁摘要取自 APK 内经过解析校验的原始资产字节，并与安装记录完整比对。
const String _expectedBaselineVersion = '0.3.0-rc.3';
const String _fakeApiKey = 'sk-local-stub-android-0001';
const String _sourceName = 'AndroidSmokeSource';
const String _sourceUrl = 'https://smoke.invalid/src';
const String _finalAssistantText = 'Android 冒烟验证：已读取书源列表';
const String _listSourcesTool = 'mcp__legado__list_sources';

const Duration _totalTimeout = Duration(minutes: 30);
const Duration _hostReadyTimeout = Duration(minutes: 20);
const Duration _webTimeout = Duration(seconds: 60);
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

  /// 解析校验 APK 内 lock，并按原始字节计算完整摘要供安装记录复核。
  Future<void> _verifyLockAsset() async {
    final data = await rootBundle.load(AndroidDshLock.assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final digest = sha256.convert(bytes).toString();
    final lock = await AndroidDshLock.load();
    final packages = lock.packages;
    var hasWebApp = false;
    var hasWebFrontend = false;
    var hasNodeAddon = false;
    var hasUndici = false;
    var hasHttpProxy = false;
    String? undiciVersion;
    String? httpProxyUndiciSpec;
    for (final entry in packages) {
      if (entry is Map) {
        final name = '${entry['name']}';
        if (name == '@deepseek-ai/dsh-web-app') hasWebApp = true;
        if (name == '@deepseek-ai/dsh-web-frontend') hasWebFrontend = true;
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
          'parsed=true '
          'lockHashMatch=${lock.lockHash == digest} packages=${packages.length} '
          'baseline=$baseline webApp=$hasWebApp webFrontend=$hasWebFrontend '
          'nodeAddon=$hasNodeAddon '
          'httpProxy=$hasHttpProxy undici=$hasUndici($undiciVersion) '
          'httpProxyUndici=$httpProxyUndiciSpec',
    );
    if (lock.lockHash != digest) {
      throw StateError('AndroidDshLock.lockHash 与 asset 字节 sha256 不一致');
    }
    if (!hasWebApp || !hasWebFrontend) {
      throw StateError('lock packages 缺少 dsh-web-app 或 dsh-web-frontend');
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
    // 3. 嵌入控制器 + 隔离模型配置（仅虚拟凭据，不调用 SDK 会话接口）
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

    await runtime.modelCredentialsStore.write(
      AgentModelConfig.defaultCredentialRef,
      _fakeApiKey,
    );
    await runtime.agentHostConfigStore.write(
      AgentHostConfig.singleModel(
        model: AgentModelConfig(
          baseURL: stub.baseUrl,
          credentialRef: AgentModelConfig.defaultCredentialRef,
        ),
      ),
    );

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
    // 4. 启动内嵌宿主（npm 下载/校验 → runtime 安装 → Web ready）
    //    走 AppRuntime.create 的生产装配（AndroidNodeLauncher + WebAgentHost），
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
      throw StateError('未观察到 AgentHostStarted（Web 启动未完成）');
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
    // 5. Web 回环认证与加载检查；URL 和 token 不写入日志。
    // ------------------------------------------------------------------
    await _verifyWeb(controller);
    final directText = await _McpClient(
      port: mcpPort,
      token: credentials.mcpToken,
    ).listSources();
    if (!directText.contains(_sourceName) || !directText.contains('共 1 条')) {
      throw StateError('直接 MCP list_sources 未包含预置书源或计数');
    }
    _stage('mcp_direct', 'listSources=true');

    // ------------------------------------------------------------------
    // 6. 可选覆验：check → stage → activate → 重开 → rollback（存在兼容更新时）
    // ------------------------------------------------------------------
    if (baselineVersion != null) {
      await _verifyRuntimeUpdate(
        controller: controller,
        runtime: runtime,
        baselineVersion: baselineVersion,
      );
    } else {
      _markUpdateSkipped(AndroidDshUpdateSkipReason.noBaselineVersion);
    }
  }

  /// 手动完成一次 token → 303 → 同源 cookie 页面加载，绝不自动跟随重定向。
  Future<void> _verifyWeb(AgentIntegrationController controller) async {
    var phase = 'uri';
    HttpClient? client;
    final blockedBefore = _LoopbackOnlyHttpOverrides.blockedCount;
    try {
      await HttpOverrides.runWithHttpOverrides(() async {
        final uri = controller.embeddedWebUri;
        if (uri == null ||
            uri.scheme != 'http' ||
            !const <String>{
              '127.0.0.1',
              'localhost',
              '::1',
            }.contains(uri.host) ||
            uri.userInfo.isNotEmpty ||
            uri.fragment.isNotEmpty) {
          throw StateError('invalid web uri');
        }
        final tokens = uri.queryParametersAll['token'];
        if (tokens == null || tokens.length != 1 || tokens.single.isEmpty) {
          throw StateError('missing web token');
        }
        _redactor.addSecret(tokens.single);
        final http = HttpClient()
          ..connectionTimeout = const Duration(seconds: 10);
        client = http;
        bool sameOrigin(Uri target) =>
            target.scheme == uri.scheme &&
            target.host == uri.host &&
            target.port == uri.port &&
            target.userInfo.isEmpty &&
            target.fragment.isEmpty &&
            !target.queryParameters.containsKey('token');

        Future<String> readBody(HttpClientResponse response, int limit) async {
          final bytes = <int>[];
          await for (final chunk in response) {
            if (bytes.length + chunk.length > limit) {
              throw StateError('web response too large');
            }
            bytes.addAll(chunk);
          }
          return utf8.decode(bytes);
        }

        phase = 'auth';
        final authRequest = await http.getUrl(uri);
        authRequest.followRedirects = false;
        final auth = await authRequest.close();
        if (auth.statusCode != HttpStatus.seeOther) {
          throw StateError('expected auth redirect');
        }
        final location = auth.headers.value(HttpHeaders.locationHeader);
        if (location == null) throw StateError('missing redirect');
        final pageUri = uri.resolve(location);
        if (!sameOrigin(pageUri)) throw StateError('unsafe redirect');
        final cookies = auth.cookies;
        if (cookies.isEmpty || cookies.any((cookie) => cookie.value.isEmpty)) {
          throw StateError('missing auth cookie');
        }
        for (final cookie in cookies) {
          _redactor.addSecret(cookie.value);
          // 只接受当前主机、当前页面路径适用的 cookie，拒绝宽域 cookie。
          final domain = cookie.domain;
          final path = cookie.path;
          if ((domain != null &&
                  domain.toLowerCase() != uri.host.toLowerCase()) ||
              (cookie.secure && uri.scheme != 'https') ||
              (cookie.maxAge != null && cookie.maxAge! <= 0) ||
              (cookie.expires != null &&
                  cookie.expires!.isBefore(DateTime.now())) ||
              (path != null &&
                  path.isNotEmpty &&
                  pageUri.path != path &&
                  !pageUri.path.startsWith(
                    path.endsWith('/') ? path : '$path/',
                  ))) {
            throw StateError('unsafe auth cookie');
          }
        }
        await readBody(auth, 1024 * 1024);

        phase = 'page';
        final pageRequest = await http.getUrl(pageUri);
        pageRequest.followRedirects = false;
        pageRequest.cookies.addAll(cookies);
        final page = await pageRequest.close();
        if (page.statusCode != HttpStatus.ok) {
          throw StateError('page not ready');
        }
        final html = await readBody(page, 4 * 1024 * 1024);
        if (!html.contains('__DSH_BOOT__')) {
          throw StateError('missing web boot');
        }

        phase = 'scripts';
        // base 会改变浏览器的相对地址解析，先校验它，再检查所有外链脚本。
        final baseTags = RegExp(r'<base\b[^>]*>', caseSensitive: false);
        final scriptTags = RegExp(r'<script\b[^>]*>', caseSensitive: false);
        String? attribute(String tag, String name) {
          final match = RegExp(
            '\\s$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))',
            caseSensitive: false,
          ).firstMatch(tag);
          return match == null ? null : match[1] ?? match[2] ?? match[3];
        }

        var baseUri = pageUri;
        for (final tag in baseTags.allMatches(html)) {
          final href = attribute(tag[0]!, 'href');
          if (href == null) continue;
          if (href.contains('&') ||
              href.contains('\\') ||
              RegExp(r'\s').hasMatch(href)) {
            throw StateError('invalid web base');
          }
          final resolved = pageUri.resolve(href);
          if (!sameOrigin(resolved)) throw StateError('unsafe web base');
          baseUri = resolved;
          break;
        }
        final scripts = <Uri>{};
        for (final tag in scriptTags.allMatches(html)) {
          final src = attribute(tag[0]!, 'src');
          if (src == null) continue;
          // 不自行猜测 HTML 实体解析，遇到非构建器常规输出直接拒绝。
          if (src.trim().isEmpty ||
              src.contains('&') ||
              src.contains('\\') ||
              RegExp(r'\s').hasMatch(src)) {
            throw StateError('invalid script source');
          }
          final scriptUri = baseUri.resolve(src);
          if (!sameOrigin(scriptUri)) throw StateError('unsafe script source');
          scripts.add(scriptUri);
        }
        if (scripts.isEmpty || scripts.length > 32) {
          throw StateError('invalid web scripts');
        }
        for (final scriptUri in scripts) {
          final request = await http.getUrl(scriptUri);
          request.followRedirects = false;
          request.cookies.addAll(cookies);
          final response = await request.close();
          if (response.statusCode != HttpStatus.ok) {
            throw StateError('script not ready');
          }
          final body = await readBody(response, 8 * 1024 * 1024);
          if (body.trim().isEmpty || body.trimLeft().startsWith('<')) {
            throw StateError('invalid script body');
          }
        }
        if (_LoopbackOnlyHttpOverrides.blockedCount != blockedBefore) {
          throw StateError('non-loopback web request');
        }
        _stage(
          'web_ready',
          'loopback=true auth303=true cookie=true '
              'boot=true sameOriginScripts=${scripts.length}',
        );
      }, _LoopbackOnlyHttpOverrides(HttpOverrides.current)).timeout(
        _webTimeout,
      );
    } catch (_) {
      // Socket/HTTP/URI 异常可能带完整 URL、token 或响应内容，不能向外透传。
      throw StateError('Web 检查失败：phase=$phase');
    } finally {
      client?.close(force: true);
    }
  }

  Future<void> _verifyRuntimeUpdate({
    required AgentIntegrationController controller,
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

    await _verifyWeb(controller);
    final directAfterApply = await _McpClient(
      port: runtime.host.mcpPort,
      token: runtime.credentials.current.mcpToken,
    ).listSources();
    if (!directAfterApply.contains(_sourceName)) {
      throw StateError('更新后 MCP list_sources 未包含预置书源');
    }
    _stage('update_reopen', 'webAuthLoad=true mcpListSources=true');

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
    await _verifyWeb(controller);
    _stage(
      'update_rollback_ok',
      'version=$rollbackVersion pidAfter=$pidAfterRollback '
          'webAuthLoad=true mcpListSources=true',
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

  Future<void> _closeAndVerify() async {
    final runtime = _runtime;
    final controller = _controller;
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

/// Web 检查期间生效的 HttpClient 护栏：只允许回环地址，其余连接直接拒绝并计数。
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
