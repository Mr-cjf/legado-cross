// Agent 接入面板：DSH 运行时更新区与 Android 本机伴侣入口 / 对话框的
// 真实 controller + fake 后端 widget 测试。
//
// 覆盖：当前版本与基线、检查更新→有新版本提示与顶部小标记、下载并更新失败、
// 更新策略切换与持久化、隐藏配对码输入与关闭销毁、配对失败、未配对时内嵌
// 启动门禁、解除绑定二次确认与失败、窄屏放大字体可滚动、回退二次确认。

import 'dart:async' show unawaited;
import 'dart:convert' show base64Encode;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/agent_integration_panel.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/mcp/mcp_test_support.dart';

// ---------------------------------------------------------------------------
// 常量与 fake
// ---------------------------------------------------------------------------

const String _runtimePolicyKey = 'reader.agent.runtimeUpdate.policy';

const ResolvedRuntime _currentRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '1.5.0',
  verification: AgentRuntimeVerification.verified,
);

const ResolvedRuntime _candidateRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '2.0.0',
  verification: AgentRuntimeVerification.verified,
);

const ResolvedRuntime _previousRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '1.4.0',
  verification: AgentRuntimeVerification.verified,
);

/// 约 91 MB 的合法官方 wheel 元数据。
RuntimeRelease _release() => RuntimeRelease(
  runtimeVersion: '2.0.0',
  distributionVersion: '2.0.0',
  platform: 'win',
  arch: 'x64',
  uri: Uri.parse(
    'https://files.pythonhosted.org/packages/ab/cd/ef/'
    'deepseek_harness_runtime_bin-2.0.0-py3-none-win_amd64.whl',
  ),
  sizeBytes: 95420416,
  sha256: 'a' * 64,
);

/// 不监听端口的 fake 宿主。
class _FakeHost implements AgentHostControl {
  @override
  McpServerConfig mcpConfig = const McpServerConfig(token: 'mcp-token-initial');

  @override
  DebugWsConfig debugWsConfig = const DebugWsConfig(
    accessToken: 'ws-token-initial',
    tokenRequired: true,
  );

  @override
  bool mcpRunning = false;

  @override
  bool debugWsRunning = false;

  @override
  Object? mcpError;

  @override
  Object? debugWsError;

  final List<String> calls = <String>[];

  @override
  String get mcpEndpoint =>
      'http://${mcpConfig.host}:${mcpConfig.port}${mcpConfig.path}';

  @override
  int get mcpPort => mcpConfig.port;

  @override
  String get debugWsEndpoint =>
      'ws://${debugWsConfig.host}:${debugWsConfig.port}';

  @override
  Future<void> start() async {
    calls.add('start');
    mcpRunning = true;
    debugWsRunning = true;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    mcpRunning = false;
    debugWsRunning = false;
  }

  @override
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  }) {
    calls.add('updateConfigs');
    if (mcpRunning || debugWsRunning) {
      throw StateError('本地服务运行中，不能更新配置');
    }
    if (mcpConfig != null) this.mcpConfig = mcpConfig;
    if (debugWsConfig != null) this.debugWsConfig = debugWsConfig;
  }
}

/// 可注入失败与记录的运行时更新 fake 后端（桌面：只实现
/// [RuntimeUpdateBackend]，不触发手机伴侣配对门禁）。
class _FakeRuntimeBackend implements RuntimeUpdateBackend {
  _FakeRuntimeBackend({
    this.current = _currentRuntime,
    this.release,
    this.previousRuntime,
  });

  @override
  bool get isMobile => false;

  ResolvedRuntime? current;
  RuntimeRelease? release;
  ResolvedRuntime? previousRuntime;

  Object? checkError;
  Object? stageError;
  Object? previousError;

  int locateCalls = 0;
  int checkCalls = 0;
  int stageCalls = 0;
  int activateCalls = 0;
  int previousCalls = 0;
  int rollbackCalls = 0;

  @override
  Future<ResolvedRuntime?> locate() async {
    locateCalls += 1;
    return current;
  }

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async {
    checkCalls += 1;
    final failure = checkError;
    if (failure != null) throw failure;
    return release;
  }

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    stageCalls += 1;
    final failure = stageError;
    if (failure != null) throw failure;
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 10,
        totalBytes: 100,
      ),
    );
    return _candidateRuntime;
  }

  @override
  Future<void> activate(ResolvedRuntime candidate) async {
    activateCalls += 1;
  }

  @override
  Future<ResolvedRuntime?> previous() async {
    previousCalls += 1;
    final failure = previousError;
    if (failure != null) throw failure;
    return previousRuntime;
  }

  @override
  Future<ResolvedRuntime?> rollback() async {
    rollbackCalls += 1;
    return previousRuntime;
  }
}

/// Android 单 APK 内嵌运行时 fake 后端（isMobile=true，但实现
/// [EmbeddedAndroidRuntime] 而非 [MobileRuntimeBackend]，不需要配对）。
class _FakeAndroidRuntimeBackend extends _FakeRuntimeBackend
    implements EmbeddedAndroidRuntime {
  _FakeAndroidRuntimeBackend({super.current, super.release});

  @override
  bool get isMobile => true;

  int ensureCalls = 0;

  @override
  Future<ResolvedRuntime> ensureInstalled({
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    ensureCalls += 1;
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 1,
        totalBytes: 2,
      ),
    );
    return current ?? _candidateRuntime;
  }
}

/// Android 手机伴侣 fake 后端（实现 [MobileRuntimeBackend]）。
class _FakeMobileRuntimeBackend extends _FakeRuntimeBackend
    implements MobileRuntimeBackend {
  _FakeMobileRuntimeBackend({super.current});

  @override
  bool get isMobile => true;

  bool paired = false;
  Object? pairError;
  Object? unpairError;
  int pairCalls = 0;
  int unpairCalls = 0;
  final List<String> pairCodes = <String>[];

  @override
  Future<bool> isPaired() async => paired;

  @override
  Future<void> pair(String pairingCode) async {
    pairCalls += 1;
    pairCodes.add(pairingCode);
    final failure = pairError;
    if (failure != null) throw failure;
    paired = true;
  }

  @override
  Future<void> unpair() async {
    unpairCalls += 1;
    final failure = unpairError;
    if (failure != null) throw failure;
    paired = false;
  }
}

/// 首装 fake 安装器：记录 install 次数，安装后让 [backend] 能定位到运行时。
class _FakeInstaller implements AgentRuntimeInstaller {
  _FakeInstaller(this.backend, {ResolvedRuntime? installed})
    : installed = installed ?? _currentRuntime;

  final _FakeRuntimeBackend backend;
  final ResolvedRuntime installed;

  int findInstalledCalls = 0;
  int installCalls = 0;
  Object? installError;

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async {
    findInstalledCalls += 1;
    return backend.current;
  }

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    installCalls += 1;
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 10,
        totalBytes: 100,
      ),
    );
    final failure = installError;
    if (failure != null) throw failure;
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.completed,
      ),
    );
    backend.current = installed;
  }
}

// ---------------------------------------------------------------------------
// 环境与通用操作
// ---------------------------------------------------------------------------

class _RuntimeEnv {
  _RuntimeEnv({
    required this.drafts,
    required this.credentials,
    required this.host,
    required this.storage,
    required this.controller,
    required this.manifest,
  });

  final McpDraftTestHarness drafts;
  final AgentCredentialsStore credentials;
  final _FakeHost host;
  final InMemoryReaderStorage storage;
  final AgentIntegrationController controller;
  final AgentRuntimeManifest manifest;

  /// 同步释放（不在收尾阶段 await 写队列）。
  void dispose() {
    controller.dispose();
    drafts.services.close();
    try {
      unawaited(credentials.close());
    } catch (_) {}
    try {
      unawaited(drafts.draftsStore.close());
    } catch (_) {}
    try {
      unawaited(drafts.sourcesStore.close());
    } catch (_) {}
    try {
      if (drafts.directory.existsSync()) {
        drafts.directory.deleteSync(recursive: true);
      }
    } catch (_) {}
  }
}

Future<_RuntimeEnv> _openRuntimeEnv(
  WidgetTester tester,
  _FakeRuntimeBackend backend, {
  AgentRuntimeInstaller? installer,
  String? operatingSystem,
}) async {
  final env = (await tester.runAsync(() async {
    final drafts = await buildMcpDraftTestServices(
      routes: mcpVerifyRoutes(),
      rules: mcpVerifyRules(),
    );
    final credentials = await AgentCredentialsStore.open(
      AtomicJsonStore(
        '${drafts.directory.path}${Platform.pathSeparator}tokens.v1.json',
      ),
    );
    final host = _FakeHost();
    final storage = InMemoryReaderStorage();
    final manifest = AgentRuntimeManifest.parse(
      File('assets/dsh/runtime-manifest.json').readAsStringSync(),
    );
    final controller = AgentIntegrationController(
      host: host,
      credentials: credentials,
      draftService: drafts.draftService,
      repository: drafts.repository,
      storage: storage,
      runtimeManifest: manifest,
      runtimeLocator: backend,
      runtimeInstaller: installer,
      operatingSystem: operatingSystem,
    );
    await controller.init();
    return _RuntimeEnv(
      drafts: drafts,
      credentials: credentials,
      host: host,
      storage: storage,
      controller: controller,
      manifest: manifest,
    );
  }))!;
  addTearDown(env.dispose);
  return env;
}

Future<void> _pumpPanel(
  WidgetTester tester,
  AgentIntegrationController controller, {
  Size size = const Size(500, 1600),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: AgentIntegrationPanel(controller: controller, onClose: () {}),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpFrames(WidgetTester tester, [int rounds = 24]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _pumpFrames(tester, 12);
  await _flushRealAsync(tester);
  await _pumpFrames(tester, 12);
}

/// 控制器模式队列（`_modeQueue`）等异步链尾可能落在真实异步区；在 fake async
/// 测试里用 `runAsync` 补几拍真实事件循环，让挂起的后续操作有机会完成。
Future<void> _flushRealAsync(WidgetTester tester, {int rounds = 3}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await _pumpFrames(tester, 12);
  }
}

/// 面板 `ListView` 懒构建：屏外的 section 需要先滚动到可见再查找 / 点击。
Future<void> _scrollPanelTo(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      120,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pump();
}

/// 对话框内部是 `SingleChildScrollView`：窄屏大字体下先滚动到目标控件。
Future<void> _scrollDialogTo(WidgetTester tester, Finder finder) async {
  final dialog = _key('mobile-companion-dialog');
  await tester.scrollUntilVisible(
    finder,
    100,
    scrollable: find
        .descendant(of: dialog, matching: find.byType(Scrollable))
        .first,
  );
  await tester.ensureVisible(finder);
  await tester.pump();
}

Future<void> _enterEmbedded(
  WidgetTester tester,
  AgentIntegrationController controller,
) async {
  // 控制器在 `tester.runAsync` 的真实异步区里创建，模式队列 Future 的回调也
  // 落在该区；这里同样在真实异步区里等待切换完成，并多等一拍让 `_modeQueue`
  // 的链尾回调在真实区跑完，否则之后从 widget 交互入队的操作会一直等它。
  await tester.runAsync(() async {
    await controller.setMode(AgentMode.embedded);
    await Future<void>.delayed(const Duration(milliseconds: 1));
  });
  await _pumpFrames(tester, 20);
}

/// 读取 key 对应 widget（或其唯一子 Text）的纯文本。
String _textOfKey(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  final widget = tester.widget(finder);
  if (widget is Text) {
    return widget.data ?? widget.textSpan?.toPlainText() ?? '';
  }
  final inner = tester.widget<Text>(
    find.descendant(of: finder, matching: find.byType(Text)),
  );
  return inner.data ?? inner.textSpan?.toPlainText() ?? '';
}

Finder _key(String key) => find.byKey(ValueKey<String>(key));

void main() {
  testWidgets('off 模式不显示 DSH 运行时区与手机伴侣入口', (tester) async {
    final backend = _FakeRuntimeBackend();
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);

    expect(_key('dsh-runtime-section'), findsNothing);
    expect(_key('mobile-companion-entry'), findsNothing);
    expect(_key('agent-runtime-update-badge'), findsNothing);
  });

  testWidgets('内嵌模式：显示当前未知与基线清单版本，默认每日检查仅提示', (tester) async {
    final backend = _FakeRuntimeBackend();
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);

    expect(env.controller.mode, AgentMode.embedded);
    expect(_key('dsh-runtime-section'), findsOneWidget);
    expect(_textOfKey(tester, 'dsh-runtime-current-version'), '当前 未知');
    expect(
      _textOfKey(tester, 'dsh-runtime-baseline-version'),
      '基线 ${env.manifest.runtimeVersion}',
    );
    expect(_key('dsh-runtime-check-button'), findsOneWidget);
    expect(_key('dsh-runtime-apply-button'), findsNothing);
    expect(_key('dsh-runtime-rollback-button'), findsNothing);
    expect(_key('agent-runtime-update-badge'), findsNothing);
    expect(_key('dsh-runtime-idle-note'), findsOneWidget);
    expect(find.text('每日检查，仅提示'), findsOneWidget);
    expect(find.textContaining('约 100 MB'), findsOneWidget);
    expect(env.controller.runtimeUpdatePolicy, RuntimeUpdatePolicy.notify);
  });

  testWidgets('手动检查发现新版本：版本胶囊、提示文案、下载按钮大小与顶部小标记', (tester) async {
    final backend = _FakeRuntimeBackend(release: _release());
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);

    await _tapVisible(tester, _key('dsh-runtime-check-button'));

    expect(backend.checkCalls, 1);
    expect(backend.locateCalls, greaterThanOrEqualTo(1));
    expect(env.controller.currentRuntimeVersion, '1.5.0');
    expect(env.controller.availableRuntimeVersion, '2.0.0');
    expect(env.controller.runtimeUpdateAvailable, isTrue);
    expect(env.controller.runtimeUpdateMessage, contains('发现新版本 2.0.0'));
    expect(_textOfKey(tester, 'dsh-runtime-current-version'), '当前 1.5.0');
    expect(_textOfKey(tester, 'dsh-runtime-available-version'), '可更新至 2.0.0');
    expect(_textOfKey(tester, 'dsh-runtime-message'), contains('发现新版本 2.0.0'));
    expect(_textOfKey(tester, 'dsh-runtime-status-label'), '有新版本');
    final applyButton = _key('dsh-runtime-apply-button');
    expect(applyButton, findsOneWidget);
    // 当前 controller 在检查阶段尚未下发更新包大小（`runtimeDownloadBytes` 为 null），
    // 按钮显示通用文案；带大小的按钮文案由 section 自身的 widget 测试覆盖。
    expect(env.controller.runtimeDownloadBytes, isNull);
    expect(
      find.descendant(of: applyButton, matching: find.text('下载并更新')),
      findsOneWidget,
    );
    expect(_key('agent-runtime-update-badge'), findsOneWidget);
    expect(
      find.descendant(
        of: _key('agent-runtime-update-badge'),
        matching: find.text('有新版本'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('无新版本时检查结果提示已是最新，且不出现下载按钮', (tester) async {
    final backend = _FakeRuntimeBackend();
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);

    await _tapVisible(tester, _key('dsh-runtime-check-button'));

    expect(backend.checkCalls, 1);
    expect(env.controller.runtimeUpdateAvailable, isFalse);
    expect(_textOfKey(tester, 'dsh-runtime-current-version'), '当前 1.5.0');
    expect(_textOfKey(tester, 'dsh-runtime-message'), '已是最新版本（1.5.0）');
    expect(_key('dsh-runtime-apply-button'), findsNothing);
    expect(_key('agent-runtime-update-badge'), findsNothing);
  });

  testWidgets('点击下载并更新失败：显示下载失败消息并恢复非忙碌', (tester) async {
    final backend = _FakeRuntimeBackend(release: _release());
    backend.stageError = AgentHostException(
      AgentHostErrorCode.runtimeDownloadFailed,
      '模拟下载失败',
    );
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);
    await _tapVisible(tester, _key('dsh-runtime-check-button'));

    await _tapVisible(tester, _key('dsh-runtime-apply-button'));

    expect(backend.stageCalls, 1);
    expect(backend.activateCalls, 0);
    expect(env.controller.updateBusy, isFalse);
    expect(env.controller.updateProgress, isNull);
    expect(_textOfKey(tester, 'dsh-runtime-message'), startsWith('下载运行时更新失败：'));
    expect(_key('dsh-runtime-update-progress'), findsNothing);
    // 更新项保持可再次点击（避免被错误卡死）。
    final apply = tester.widget<FilledButton>(_key('dsh-runtime-apply-button'));
    expect(apply.onPressed, isNotNull);
  });

  testWidgets('更新策略切换为自动与手动：持久化到存储', (tester) async {
    final backend = _FakeRuntimeBackend();
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);
    // 确认当前无可用更新，切换 automatic 不会触发自动下载流程。
    await _tapVisible(tester, _key('dsh-runtime-check-button'));
    expect(backend.checkCalls, 1);

    await _tapVisible(tester, _key('dsh-runtime-policy-automatic'));
    await _pumpFrames(tester, 8);
    expect(env.controller.runtimeUpdatePolicy, RuntimeUpdatePolicy.automatic);
    expect(await env.storage.readString(_runtimePolicyKey), 'automatic');
    expect(find.text('自动下载并更新'), findsOneWidget);

    await _tapVisible(tester, _key('dsh-runtime-policy-manual'));
    await _pumpFrames(tester, 8);
    expect(env.controller.runtimeUpdatePolicy, RuntimeUpdatePolicy.manual);
    expect(await env.storage.readString(_runtimePolicyKey), 'manual');
    expect(find.text('手动检查'), findsOneWidget);

    // 手动档不自动检查：没有额外 check 调用。
    expect(backend.checkCalls, 1);
  });

  testWidgets('Android 单 APK 内嵌后端：不显示旧伴侣入口，显示内嵌更新区且无需配对', (tester) async {
    final backend = _FakeAndroidRuntimeBackend(
      current: _currentRuntime,
      release: RuntimeRelease.androidNpm(
        version: '2.0.0',
        integrity: 'sha512-${base64Encode(List<int>.filled(64, 7))}',
        unpackedBytes: 1024,
      ),
    );
    final env = await _openRuntimeEnv(tester, backend);
    expect(env.controller.embeddedAndroid, isTrue);
    expect(env.controller.mobileRuntime, isFalse);
    expect(env.controller.runtimeUpdatesSupported, isTrue);
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);
    // 启动内嵌时会走一次 ensureInstalled 首装/定位；之后的检查更新不应再触发它。
    final ensureAfterStart = backend.ensureCalls;
    expect(ensureAfterStart, greaterThanOrEqualTo(1));

    expect(_key('mobile-companion-entry'), findsNothing);
    expect(_key('dsh-runtime-section'), findsOneWidget);
    await _tapVisible(tester, _key('dsh-runtime-check-button'));
    expect(backend.checkCalls, 1);
    expect(env.controller.availableRuntimeVersion, '2.0.0');
    expect(env.controller.runtimeUpdateAvailable, isTrue);
    expect(env.controller.mobilePaired, isFalse);
    expect(backend.ensureCalls, ensureAfterStart);
  });

  testWidgets('Android 未配对：入口显示未配对并可在关闭后销毁输入的配对码', (tester) async {
    final backend = _FakeMobileRuntimeBackend(current: null);
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);

    expect(_key('mobile-companion-entry'), findsOneWidget);
    expect(_textOfKey(tester, 'mobile-companion-entry-status'), '未配对');
    expect(
      find.descendant(
        of: _key('mobile-companion-open-button'),
        matching: find.text('查看说明并配对'),
      ),
      findsOneWidget,
    );

    await _tapVisible(tester, _key('mobile-companion-open-button'));
    expect(_key('mobile-companion-dialog'), findsOneWidget);
    expect(_textOfKey(tester, 'mobile-companion-status'), '未配对');
    expect(
      _textOfKey(tester, 'mobile-companion-notice'),
      contains('Android 暂无官方原生发行包'),
    );
    expect(find.textContaining('scripts/dsh/mobile_bridge.py'), findsOneWidget);
    expect(find.textContaining('docs/android-dsh.md'), findsOneWidget);
    expect(
      find.textContaining('初次使用需自行在手机上安装 Termux + Ubuntu'),
      findsOneWidget,
    );
    expect(find.textContaining('模型 API Key 和本机 MCP 授权'), findsOneWidget);
    expect(find.textContaining('PRoot 不隔离同一用户的数据'), findsOneWidget);
    // 未配对时不得出现"可用"类表述；说明解除绑定后可重新配对恢复。
    expect(
      find.descendant(
        of: _key('mobile-companion-dialog'),
        matching: find.textContaining('可用'),
      ),
      findsNothing,
    );
    expect(find.textContaining('与可信环境配对'), findsOneWidget);
    expect(_key('mobile-companion-repair-hint'), findsOneWidget);
    expect(find.textContaining('解除绑定后要恢复或重新配对'), findsOneWidget);

    final field = _key('mobile-companion-pairing-code-field');
    expect(field, findsOneWidget);
    final textField = tester.widget<TextField>(field);
    expect(textField.obscureText, isTrue);
    expect(textField.enableSuggestions, isFalse);
    expect(textField.autocorrect, isFalse);
    expect(textField.controller!.text, isEmpty);

    // 输入配对码后关闭对话框（不提交），配对码不泄露、重新打开为空。
    await tester.enterText(field, 'SECRET-CODE-4711');
    await _pumpFrames(tester, 2);
    // 输入内容隐藏在控件内（不回显为文字），界面上任何 Text 都不应出现明文。
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            (widget.data ?? widget.textSpan?.toPlainText() ?? '').contains(
              'SECRET-CODE-4711',
            ),
      ),
      findsNothing,
    );
    await _tapVisible(tester, _key('mobile-companion-cancel-button'));
    expect(_key('mobile-companion-dialog'), findsNothing);
    expect(backend.pairCalls, 0);
    expect(env.controller.mobilePaired, isFalse);

    await _tapVisible(tester, _key('mobile-companion-open-button'));
    final reopened = tester.widget<TextField>(
      _key('mobile-companion-pairing-code-field'),
    );
    expect(reopened.controller!.text, isEmpty);
  });

  testWidgets('Android 配对成功：去空白提交、不回显、立即显示已保存配对并可关闭', (tester) async {
    final backend = _FakeMobileRuntimeBackend(current: null);
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _tapVisible(tester, _key('mobile-companion-open-button'));

    final field = _key('mobile-companion-pairing-code-field');
    await tester.enterText(field, '  AB12-CD34  ');
    await _pumpFrames(tester, 2);
    await _tapVisible(tester, _key('mobile-companion-pair-button'));
    await _pumpFrames(tester, 12);

    expect(backend.pairCalls, 1);
    expect(backend.pairCodes, ['AB12-CD34']);
    expect(env.controller.mobilePaired, isTrue);
    expect(_textOfKey(tester, 'mobile-companion-status'), '已保存配对');
    expect(field, findsNothing);
    expect(_key('mobile-companion-unpair-button'), findsOneWidget);
    expect(find.textContaining('AB12-CD34'), findsNothing);
    expect(_key('mobile-companion-error'), findsNothing);
    // "已保存配对"只代表本地有配对记录，不声称伴侣在线或能够连接。
    expect(_key('mobile-companion-paired-summary'), findsOneWidget);
    expect(
      _textOfKey(tester, 'mobile-companion-paired-summary'),
      contains('不代表本机伴侣当前正在运行或能够连接'),
    );
    expect(
      _textOfKey(tester, 'mobile-companion-unpair-recovery-hint'),
      contains('伴侣未运行或离线时也能操作'),
    );

    await _tapVisible(tester, _key('mobile-companion-close-button'));
    expect(_key('mobile-companion-dialog'), findsNothing);
    expect(_textOfKey(tester, 'mobile-companion-entry-status'), '已保存配对');
    expect(
      find.descendant(
        of: _key('mobile-companion-open-button'),
        matching: find.text('管理与解除绑定'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Android 配对失败：显示失败原因、清空输入、保持未配对', (tester) async {
    final backend = _FakeMobileRuntimeBackend(current: null);
    backend.pairError = AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'pairing rejected',
    );
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _tapVisible(tester, _key('mobile-companion-open-button'));

    final field = _key('mobile-companion-pairing-code-field');
    await tester.enterText(field, 'BAD-CODE-9911');
    await _pumpFrames(tester, 2);
    await _tapVisible(tester, _key('mobile-companion-pair-button'));
    await _pumpFrames(tester, 12);

    expect(backend.pairCalls, 1);
    expect(env.controller.mobilePaired, isFalse);
    expect(_key('mobile-companion-error'), findsOneWidget);
    expect(_textOfKey(tester, 'mobile-companion-error'), startsWith('配对失败'));
    expect(find.textContaining('BAD-CODE-9911'), findsNothing);
    expect(_textOfKey(tester, 'mobile-companion-status'), '未配对');
    // 输入框仍在，但已清空，可重试。
    final textField = tester.widget<TextField>(field);
    expect(textField.controller!.text, isEmpty);
    expect(_key('mobile-companion-pair-button'), findsOneWidget);
  });

  testWidgets('Android 未配对：内嵌启动被门禁挡住，仍可打开入口配对后提示缺少运行时', (tester) async {
    final backend = _FakeMobileRuntimeBackend(current: null);
    // 用例语义是 Android 手机伴侣场景；显式注入平台以避免 Linux 宿主上被
    // 平台能力门禁（内嵌运行时能力不可用）提前拦截。
    final env = await _openRuntimeEnv(
      tester,
      backend,
      operatingSystem: 'android',
    );
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);

    expect(env.controller.embeddedError, '尚未与手机伴侣配对，请先输入配对码完成配对');
    expect(_key('dsh-runtime-section'), findsOneWidget);
    // embedded 启动失败时手机伴侣入口仍可操作。
    expect(_key('mobile-companion-entry'), findsOneWidget);
    expect(_key('mobile-companion-open-button'), findsOneWidget);

    await _tapVisible(tester, _key('mobile-companion-open-button'));
    await tester.enterText(
      _key('mobile-companion-pairing-code-field'),
      'PAIR-9',
    );
    await _pumpFrames(tester, 2);
    await _tapVisible(tester, _key('mobile-companion-pair-button'));
    await _pumpFrames(tester, 40);

    expect(backend.pairCodes, ['PAIR-9']);
    expect(env.controller.mobilePaired, isTrue);
    // 配对成功后控制器会自动重试内嵌启动：这里定位到伴侣缺少运行时并给出安装说明。
    expect(backend.locateCalls, greaterThanOrEqualTo(1));
    expect(env.controller.embeddedError, '手机伴侣上未找到可用的内嵌 Agent 运行时，请先在伴侣端安装');
    expect(find.textContaining('手机伴侣上未找到可用的内嵌 Agent 运行时'), findsOneWidget);

    await _tapVisible(tester, _key('mobile-companion-close-button'));
    expect(_key('mobile-companion-dialog'), findsNothing);
    expect(_textOfKey(tester, 'mobile-companion-entry-status'), '已保存配对');
  });

  testWidgets('已保存配对解除绑定：取消不解除，确认后回到未配对并提示可重新配对恢复', (tester) async {
    final backend = _FakeMobileRuntimeBackend(current: null)..paired = true;
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _tapVisible(tester, _key('mobile-companion-open-button'));

    expect(_textOfKey(tester, 'mobile-companion-status'), '已保存配对');
    // 解除绑定只清除本地保存的配对记录：确认框说明离线 / 伴侣未运行时也可解除。
    await _tapVisible(tester, _key('mobile-companion-unpair-button'));
    expect(find.text('解除本机伴侣绑定？'), findsOneWidget);
    expect(find.textContaining('伴侣未运行或离线时也可解除'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    await _pumpFrames(tester);
    await _flushRealAsync(tester);
    expect(backend.unpairCalls, 0);
    expect(env.controller.mobilePaired, isTrue);
    expect(_key('mobile-companion-unpair-button'), findsOneWidget);

    await _tapVisible(tester, _key('mobile-companion-unpair-button'));
    expect(find.text('解除本机伴侣绑定？'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('解除绑定'),
      ),
    );
    await _pumpFrames(tester, 30);
    await _flushRealAsync(tester);

    expect(backend.unpairCalls, 1);
    expect(env.controller.mobilePaired, isFalse);
    expect(env.controller.runtimeUpdateMessage, '已解除手机伴侣配对');
    expect(_textOfKey(tester, 'mobile-companion-status'), '未配对');
    expect(_key('mobile-companion-pairing-code-field'), findsOneWidget);
    // 解除后立即给出恢复 / 重新配对说明，且未配对分支不声称"可用"。
    expect(find.textContaining('解除绑定后要恢复或重新配对'), findsOneWidget);
    expect(
      find.descendant(
        of: _key('mobile-companion-dialog'),
        matching: find.textContaining('可用'),
      ),
      findsNothing,
    );

    await _tapVisible(tester, _key('mobile-companion-cancel-button'));
    expect(_textOfKey(tester, 'mobile-companion-entry-status'), '未配对');
    expect(
      _textOfKey(tester, 'mobile-companion-entry-summary'),
      contains('需要与可信环境配对'),
    );
  });

  testWidgets('解除绑定失败：保留已保存配对并显示错误，可重试', (tester) async {
    final backend = _FakeMobileRuntimeBackend(current: null)..paired = true;
    backend.unpairError = AgentHostException(
      AgentHostErrorCode.unknown,
      'unpair failed',
    );
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _tapVisible(tester, _key('mobile-companion-open-button'));

    await _tapVisible(tester, _key('mobile-companion-unpair-button'));
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('解除绑定'),
      ),
    );
    await _pumpFrames(tester, 30);
    await _flushRealAsync(tester);

    expect(backend.unpairCalls, 1);
    expect(env.controller.mobilePaired, isTrue);
    expect(_textOfKey(tester, 'mobile-companion-error'), contains('解除'));
    expect(_textOfKey(tester, 'mobile-companion-status'), '已保存配对');
    expect(_key('mobile-companion-unpair-button'), findsOneWidget);
  });

  testWidgets('窄屏 320 + 2 倍字体：运行时区与手机伴侣对话框可滚动操作无溢出', (tester) async {
    final backend = _FakeMobileRuntimeBackend(current: null);
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(
      tester,
      env.controller,
      size: const Size(320, 640),
      textScale: 2.0,
    );
    await _enterEmbedded(tester, env.controller);

    await _scrollPanelTo(tester, _key('dsh-runtime-section'));
    expect(_key('dsh-runtime-section'), findsOneWidget);
    await _tapVisible(tester, _key('dsh-runtime-check-button'));
    expect(backend.checkCalls, 0);
    expect(env.controller.runtimeUpdateMessage, '尚未与手机伴侣配对，请先完成配对');
    expect(_textOfKey(tester, 'dsh-runtime-message'), '尚未与手机伴侣配对，请先完成配对');

    // 从底部运行时区往回滚，直到懒构建的伴侣入口卡片进入视口。
    await tester.dragUntilVisible(
      _key('mobile-companion-open-button'),
      find.byType(ListView).first,
      const Offset(0, 160),
    );
    await _tapVisible(tester, _key('mobile-companion-open-button'));
    expect(_key('mobile-companion-dialog'), findsOneWidget);

    final field = _key('mobile-companion-pairing-code-field');
    await _scrollDialogTo(tester, field);
    await tester.enterText(field, 'PAIR-WIDE');
    await tester.pump();
    final pairButton = _key('mobile-companion-pair-button');
    await _scrollDialogTo(tester, pairButton);
    await tester.tap(pairButton);
    await _pumpFrames(tester, 30);
    await _flushRealAsync(tester);

    expect(backend.pairCodes, ['PAIR-WIDE']);
    expect(env.controller.mobilePaired, isTrue);
    expect(tester.takeException(), isNull);

    // 关闭对话框后，运行时区仍可滚动到并显示已保存配对后的内嵌状态。
    await _tapVisible(tester, _key('mobile-companion-close-button'));
    expect(_key('mobile-companion-dialog'), findsNothing);
    expect(_textOfKey(tester, 'mobile-companion-entry-status'), '已保存配对');
    expect(tester.takeException(), isNull);
  });

  testWidgets('回退到上一版本需二次确认，确认后报告内嵌尚未就绪', (tester) async {
    final backend = _FakeRuntimeBackend(previousRuntime: _previousRuntime);
    final env = await _openRuntimeEnv(tester, backend);
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);

    await tester.runAsync(() => env.controller.rollbackRuntimeUpdate());
    await _pumpFrames(tester, 20);
    expect(env.controller.runtimeRollbackAvailable, isTrue);
    final rollbackButton = _key('dsh-runtime-rollback-button');
    expect(rollbackButton, findsOneWidget);
    expect(backend.previousCalls, 1);

    // 取消：不再次请求回退。
    await _tapVisible(tester, rollbackButton);
    expect(find.text('回退 DSH 运行时？'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    await _pumpFrames(tester);
    await _flushRealAsync(tester);
    expect(backend.previousCalls, 1);
    expect(find.text('回退 DSH 运行时？'), findsNothing);

    // 确认：再次走回退流程，内嵌尚未就绪时给出说明。
    await _tapVisible(tester, rollbackButton);
    expect(find.text('回退 DSH 运行时？'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('回退')),
    );
    await _pumpFrames(tester, 40);
    await _flushRealAsync(tester);
    expect(backend.previousCalls, 2);
    expect(env.controller.runtimeUpdateMessage, '内嵌 Agent 尚未就绪，暂时无法回退运行时');
    expect(
      _textOfKey(tester, 'dsh-runtime-message'),
      '内嵌 Agent 尚未就绪，暂时无法回退运行时',
    );
  });

  testWidgets('首装需要用户确认：确认前零下载、取消不下载、确认后才走首装', (tester) async {
    final backend = _FakeRuntimeBackend(current: null);
    final installer = _FakeInstaller(backend);
    final env = await _openRuntimeEnv(
      tester,
      backend,
      installer: installer,
      operatingSystem: 'windows',
    );
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);

    // 切换模式只读：未确认前列出可安装条件与首装入口，不产生任何下载。
    expect(installer.installCalls, 0);
    expect(env.controller.installNeedsConfirmation, isTrue);
    expect(env.controller.installCondition?.canInstall, isTrue);
    expect(_key('dsh-install-section'), findsOneWidget);
    expect(_textOfKey(tester, 'dsh-install-status-label'), '可安装');
    expect(_key('dsh-install-confirm-button'), findsOneWidget);
    expect(
      _textOfKey(tester, 'dsh-install-description'),
      contains('确认后才会开始下载'),
    );

    // 「检查安装条件」只读：仍不产生下载。
    await _tapVisible(tester, _key('dsh-install-check-button'));
    expect(installer.installCalls, 0);
    expect(env.controller.installCondition?.canInstall, isTrue);
    expect(_textOfKey(tester, 'dsh-install-status-label'), '可安装');

    // 点「下载并安装」先弹二次确认；取消不触发任何下载。
    await _tapVisible(tester, _key('dsh-install-confirm-button'));
    expect(_key('dsh-install-confirm-dialog'), findsOneWidget);
    expect(find.text('下载并安装内嵌运行时？'), findsOneWidget);
    expect(
      find.descendant(
        of: _key('dsh-install-confirm-dialog'),
        matching: find.textContaining('目标版本'),
      ),
      findsOneWidget,
    );
    expect(installer.installCalls, 0);
    await tester.tap(_key('dsh-install-cancel-button'));
    await _pumpFrames(tester, 12);
    await _flushRealAsync(tester);
    expect(_key('dsh-install-confirm-dialog'), findsNothing);
    expect(installer.installCalls, 0);
    expect(env.controller.installNeedsConfirmation, isTrue);

    // 确认后才执行首装；安装成功后条件变为已安装。
    await _tapVisible(tester, _key('dsh-install-confirm-button'));
    await tester.tap(_key('dsh-install-accept-button'));
    await _pumpFrames(tester, 24);
    await _flushRealAsync(tester);
    expect(installer.installCalls, 1);
    expect(env.controller.installNeedsConfirmation, isFalse);
    expect(
      env.controller.installCondition?.status,
      AgentInstallStatus.installed,
    );
  });

  testWidgets('SettingsAgentSection：设置分组内组装首装入口与运行时卡', (tester) async {
    final backend = _FakeRuntimeBackend(current: null);
    final installer = _FakeInstaller(backend);
    final env = await _openRuntimeEnv(
      tester,
      backend,
      installer: installer,
      operatingSystem: 'windows',
    );
    tester.view.physicalSize = const Size(500, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: SettingsAgentSection(controller: env.controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 未切到内嵌：只有提示，不出现首装与运行时卡，也不触发下载。
    expect(_key('settings-agent-section'), findsOneWidget);
    expect(_key('settings-agent-idle-note'), findsOneWidget);
    expect(_key('dsh-install-section'), findsNothing);
    expect(_key('dsh-runtime-section'), findsNothing);
    expect(installer.installCalls, 0);

    await _enterEmbedded(tester, env.controller);

    expect(_key('settings-agent-idle-note'), findsNothing);
    expect(_key('dsh-install-section'), findsOneWidget);
    expect(_textOfKey(tester, 'dsh-install-status-label'), '可安装');
    expect(_key('dsh-runtime-section'), findsOneWidget);
    expect(
      _textOfKey(tester, 'dsh-runtime-baseline-version'),
      '基线 ${env.manifest.runtimeVersion}',
    );
    expect(installer.installCalls, 0);
  });
}
