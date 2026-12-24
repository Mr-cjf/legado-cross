// Android 单 APK 本机内嵌（EmbeddedAndroidRuntime）的组件 / 面板 / 门控 UI 测试。
//
// 不联网、不启动真实 dsh 进程、不读取任何用户数据：运行时安装与宿主启动
// 全部使用 fake；配置与凭据使用内存 store，临时目录位于系统临时区。
//
// 覆盖：
// - DshRuntimeUpdateSection：本机说明与 npm 表述、sizeBytes=0 不出现「0 B」、
//   已知 / 未知进度、失败后「重试更新」、窄屏放大字体；
// - AgentIntegrationPanel：Android 本机说明、无手机伴侣入口、npm 下载进度、
//   下载失败「重试安装」后重试成功、检查到更新时的按钮文案；
// - EmbeddedAgentGate：安装进度横幅、下载失败「重试安装」、缺 API Key 打开带
//   本机说明的模型配置对话框；
// - ModelConfigDialog：本机凭据与联网说明。
//
// 说明：controller 的 `embeddedAndroid` / `RuntimeRelease.androidNpm` 等本机
// 接口已落地；若后续接口调整，需同步本文件。

import 'dart:async' show Completer, StreamController, unawaited;
import 'dart:convert' show base64Encode;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/agent_chat/agent_chat_page.dart';
import 'package:legado_cross/features/reader/presentation/agent_chat/model_config_dialog.dart';
import 'package:legado_cross/features/reader/presentation/agent_integration_panel.dart';
import 'package:legado_cross/features/reader/presentation/dsh_runtime_update_section.dart';
import 'package:legado_cross/features/reader/presentation/embedded_agent_gate.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/mcp/mcp_test_support.dart';
import 'agent_chat_test_support.dart';

// ---------------------------------------------------------------------------
// 常量
// ---------------------------------------------------------------------------

/// 已安装的 Android 本机运行时（fake 路径，不访问文件系统）。
const ResolvedRuntime _installedRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'android',
  arch: 'js',
  executablePath: '/data/user/0/dev.example/files/agent-runtime/1.5.0',
  version: '1.5.0',
  verification: AgentRuntimeVerification.verified,
);

/// 更新候选运行时。
const ResolvedRuntime _candidateRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'android',
  arch: 'js',
  executablePath: '/data/user/0/dev.example/files/agent-runtime/2.0.0',
  version: '2.0.0',
  verification: AgentRuntimeVerification.verified,
);

/// 约 43 MB 与约 87 MB 的字节常量（用于进度文案断言）。
const int _mb = 1024 * 1024;
const int _knownReceived = 43 * _mb;
const int _knownTotal = 87 * _mb;

/// Android npm 发行包（`sizeBytes` 恒为 0：压缩大小未知）。
RuntimeRelease _androidRelease() => RuntimeRelease.androidNpm(
  version: '2.0.0',
  integrity: 'sha512-${base64Encode(List<int>.filled(64, 7))}',
);

// ---------------------------------------------------------------------------
// fake
// ---------------------------------------------------------------------------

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

typedef _EnsureHandler = Future<ResolvedRuntime> Function(
  void Function(AgentRuntimeInstallProgress progress)? onProgress,
);

/// Android 单 APK 本机运行时 fake 后端：实现 [EmbeddedAndroidRuntime]
/// （不是 [MobileRuntimeBackend]，因此不需要配对、不展示手机伴侣）。
class _FakeAndroidBackend implements EmbeddedAndroidRuntime {
  _FakeAndroidBackend({this.current, this.release});

  ResolvedRuntime? current;
  RuntimeRelease? release;
  _EnsureHandler? onEnsure;

  int locateCalls = 0;
  int checkCalls = 0;
  int ensureCalls = 0;
  int stageCalls = 0;
  int activateCalls = 0;
  int previousCalls = 0;
  int rollbackCalls = 0;

  @override
  bool get isMobile => true;

  @override
  Future<ResolvedRuntime?> locate() async {
    locateCalls += 1;
    return current;
  }

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async {
    checkCalls += 1;
    return release;
  }

  @override
  Future<ResolvedRuntime> ensureInstalled({
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    ensureCalls += 1;
    final handler = onEnsure;
    if (handler != null) return handler(onProgress);
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 1,
        totalBytes: 2,
      ),
    );
    return current ?? _candidateRuntime;
  }

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    stageCalls += 1;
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
    return null;
  }

  @override
  Future<ResolvedRuntime?> rollback() async {
    rollbackCalls += 1;
    return null;
  }
}

/// 记录调用的 fake 内嵌宿主：start 后进入 ready。
class _InnerHost implements AgentHost {
  final List<String> calls = <String>[];
  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();
  AgentHostState _state = AgentHostState.stopped;

  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentCapabilities get capabilities => AgentCapabilities.sdkProfile;

  @override
  AgentHostState get state => _state;

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async {
    calls.add('start');
    _state = AgentHostState.ready;
    return _startInfo();
  }

  @override
  Future<void> close() async {
    calls.add('close');
    _state = AgentHostState.closed;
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
    return const <AgentSessionSummary>[];
  }

  @override
  Future<SessionOpenResult> newSession() async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<SessionOpenResult> openSession(String sessionId) async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision answer,
  ) async {}

  @override
  Future<void> answerQuestion(
    RpcRequestId requestId,
    QuestionAnswer answer,
  ) async {}

  Future<void> disposeStream() async {
    if (!_events.isClosed) await _events.close();
  }
}

HostStartInfo _startInfo() => HostStartInfo(
  process: const AgentHostProcessInfo(
    processId: 4321,
    executablePath: '/data/user/0/dev.example/files/agent-runtime/1.5.0/dsh',
    source: AgentRuntimeSource.downloaded,
    spawnViaShell: false,
    runtimeVersion: '1.5.0',
  ),
  serverName: 'fake-dsh',
  serverVersion: '1.5.0',
  capabilities: AgentCapabilities.sdkProfile,
  startedAt: DateTime.utc(2026, 12, 23, 10),
  initializeElapsed: const Duration(milliseconds: 10),
);

class _MemConfigStore implements AgentHostConfigStore {
  AgentHostConfig config = AgentHostConfig.defaults();

  @override
  Future<AgentHostConfig> read() async => config;

  @override
  Future<void> write(AgentHostConfig config) async {
    this.config = config;
  }

  @override
  Future<void> close() async {}
}

class _MemCredentialsStore implements ModelCredentialsStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<ModelCredentialEntry?> read(String credentialRef) async {
    final value = values[credentialRef];
    if (value == null) return null;
    return ModelCredentialEntry(
      value: value,
      updatedAt: DateTime.utc(2026, 12, 23),
    );
  }

  @override
  Future<void> write(
    String credentialRef,
    String value, {
    DateTime? now,
  }) async {
    values[credentialRef] = value;
  }

  @override
  Future<void> delete(String credentialRef) async {
    values.remove(credentialRef);
  }

  @override
  Future<void> close() async {}
}

// ---------------------------------------------------------------------------
// 环境与通用操作
// ---------------------------------------------------------------------------

class _AndroidEnv {
  _AndroidEnv({
    required this.drafts,
    required this.credentials,
    required this.host,
    required this.storage,
    required this.controller,
    required this.manifest,
    required this.inners,
  });

  final McpDraftTestHarness drafts;
  final AgentCredentialsStore credentials;
  final _FakeHost host;
  final InMemoryReaderStorage storage;
  final AgentIntegrationController controller;
  final AgentRuntimeManifest manifest;
  final List<_InnerHost> inners;

  /// 同步释放（不在收尾阶段 await 写队列）。
  void dispose() {
    controller.dispose();
    drafts.services.close();
    for (final inner in inners) {
      unawaited(inner.disposeStream());
    }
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

/// 以 Android 本机 fake 后端装配真实 controller。
///
/// [embedded] 为 true 时预写入内嵌模式并启动宿主（此时 [backend.current] 需
/// 非 null，避免 init 阶段进入安装流程）；[withApiKey] 控制内存凭据是否已有
/// 默认 DEEPSEEK_API_KEY。
Future<_AndroidEnv> _openAndroidEnv(
  WidgetTester tester,
  _FakeAndroidBackend backend, {
  bool embedded = false,
  bool withApiKey = true,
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
    await storage.writeString(
      AgentModeSettings.v2Key,
      AgentModeSettings.encode(embedded ? AgentMode.embedded : AgentMode.off),
    );
    final manifest = AgentRuntimeManifest.parse(
      File('assets/dsh/runtime-manifest.json').readAsStringSync(),
    );
    final inners = <_InnerHost>[];
    final embeddedHost = EmbeddedAgentHost(
      hostFactory: () {
        final inner = _InnerHost();
        inners.add(inner);
        return inner;
      },
    );
    final configStore = _MemConfigStore();
    final credentialsStore = _MemCredentialsStore();
    if (withApiKey) {
      credentialsStore.values[AgentModelConfig.defaultCredentialRef] = 'sk-x';
    }
    final controller = AgentIntegrationController(
      host: host,
      credentials: credentials,
      draftService: drafts.draftService,
      repository: drafts.repository,
      storage: storage,
      embeddedAgentHost: embeddedHost,
      runtimeManifest: manifest,
      runtimeLocator: backend,
      agentSessionStore: FakeAgentSessionStore(),
      agentHostConfigStore: configStore,
      modelCredentialsStore: credentialsStore,
      agentHostLayout: AgentHostLayout(
        '${drafts.directory.path}${Platform.pathSeparator}agent_host',
      ),
    );
    await controller.init();
    return _AndroidEnv(
      drafts: drafts,
      credentials: credentials,
      host: host,
      storage: storage,
      controller: controller,
      manifest: manifest,
      inners: inners,
    );
  }))!;
  addTearDown(env.dispose);
  return env;
}

AgentChatController _makeChat() {
  final chat = buildTestController();
  addTearDown(chat.dispose);
  return chat;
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
      theme: buildShelfTheme(),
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

Future<void> _pumpGate(
  WidgetTester tester,
  _AndroidEnv env,
  AgentChatController chat, {
  Size surface = const Size(900, 800),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: EmbeddedAgentGate(
          chatController: chat,
          integrationController: env.controller,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpSection(
  WidgetTester tester, {
  bool androidEmbedded = false,
  String? currentVersion = '1.5.0',
  String? baselineVersion = '1.0.0',
  String? availableVersion,
  RuntimeUpdatePolicy policy = RuntimeUpdatePolicy.notify,
  bool updateBusy = false,
  bool updateAvailable = false,
  int? downloadBytes,
  AgentRuntimeInstallProgress? progress,
  String? message,
  Size size = const Size(420, 1200),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: DshRuntimeUpdateSection(
            androidEmbedded: androidEmbedded,
            currentVersion: currentVersion,
            baselineVersion: baselineVersion,
            availableVersion: availableVersion,
            policy: policy,
            updateBusy: updateBusy,
            updateAvailable: updateAvailable,
            downloadBytes: downloadBytes,
            progress: progress,
            message: message,
            onCheckUpdate: () async {},
            onApplyUpdate: () async {},
            onRollback: () async {},
            onPolicyChanged: (_) async {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _driveIo(
  WidgetTester tester, {
  bool Function()? until,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  var rounds = 0;
  while (true) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 3)),
    );
    await (until == null
        ? tester.pump()
        : tester.pump(const Duration(milliseconds: 10)));
    rounds++;
    if (until == null) {
      if (rounds >= 20) break;
    } else if (until()) {
      break;
    }
    if (until != null && DateTime.now().isAfter(deadline)) {
      fail('_driveIo 等待条件超时（${timeout.inMilliseconds}ms / $rounds 轮）');
    }
  }
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _pumpFrames(WidgetTester tester, [int rounds = 24]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

Future<void> _flushRealAsync(WidgetTester tester, {int rounds = 3}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await _pumpFrames(tester, 12);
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

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// 通过路由打开模型配置对话框（保存成功可正常 pop）。
Future<void> _pumpAndroidModelConfigDialog(
  WidgetTester tester,
  AgentChatController chat, {
  required bool androidEmbedded,
}) async {
  tester.view.physicalSize = const Size(700, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              key: const ValueKey<String>('open-model-config'),
              onPressed: () => unawaited(
                showModelConfigDialog(
                  context,
                  controller: chat,
                  androidEmbedded: androidEmbedded,
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(_key('open-model-config'));
  await tester.pumpAndSettle();
  expect(_key('model-config-dialog'), findsOneWidget);
}

/// 读取 key 对应 widget（或其唯一子 Text）的纯文本。
String _textOfKey(WidgetTester tester, String key) {
  final finder = _key(key);
  final widget = tester.widget(finder);
  if (widget is Text) {
    return widget.data ?? widget.textSpan?.toPlainText() ?? '';
  }
  final inner = tester.widget<Text>(
    find.descendant(of: finder, matching: find.byType(Text)),
  );
  return inner.data ?? inner.textSpan?.toPlainText() ?? '';
}

/// 页面全部 RichText 文本（用于检查「不应出现」的文案）。
String _allText(WidgetTester tester) {
  return tester
      .widgetList<RichText>(find.byType(RichText))
      .map((widget) => widget.text.toPlainText())
      .join('\n');
}

/// 精确匹配「0 B」而非「100 B」「10 B」等包含 `0 B` 子串的数值文本。
Finder _zeroBytesText() => find.textContaining(RegExp(r'(^|[^0-9.])0 B'));

/// 某个容器内全部 Text 文本（用于横幅 / 卡片的精确断言）。
String _textsWithin(WidgetTester tester, Finder container) {
  return tester
      .widgetList<Text>(
        find.descendant(of: container, matching: find.byType(Text)),
      )
      .map((widget) => widget.data ?? widget.textSpan?.toPlainText() ?? '')
      .join('\n');
}

void main() {
  group('DshRuntimeUpdateSection · Android 本机', () {
    testWidgets('显示本机说明与 npm 表述；sizeBytes=0 不出现「0 B」或估算大小', (tester) async {
      await _pumpSection(
        tester,
        androidEmbedded: true,
        availableVersion: '2.0.0',
        updateAvailable: true,
        downloadBytes: 0,
        message: '发现新版本 2.0.0（当前 1.5.0），可手动更新',
      );

      expect(_key('dsh-runtime-android-note'), findsOneWidget);
      expect(
        _textOfKey(tester, 'dsh-runtime-android-note'),
        allOf(contains('无需另装应用'), contains('从 npm 下载并校验'), contains('独立更新')),
      );
      expect(
        _textOfKey(tester, 'dsh-runtime-android-note'),
        isNot(contains('伴侣')),
      );
      // 自动档策略使用 npm 表述，不写死桌面 wheel 的「约 100 MB」。
      expect(find.textContaining('自动从 npm 下载'), findsOneWidget);
      expect(find.textContaining('约 100 MB'), findsNothing);
      expect(find.textContaining('伴侣'), findsNothing);
      expect(find.textContaining('配对'), findsNothing);
      // sizeBytes=0：按钮只写「下载并更新」，不出现「0 B」或「约 0 B」。
      expect(
        find.descendant(
          of: _key('dsh-runtime-apply-button'),
          matching: find.text('下载并更新'),
        ),
        findsOneWidget,
      );
      final text = _allText(tester);
      expect(text, isNot(contains('约 ')));
      expect(_zeroBytesText(), findsNothing);
    });

    testWidgets('非本机模式不显示本机说明，沿用桌面/旧伴侣表述', (tester) async {
      await _pumpSection(
        tester,
        currentVersion: '1.5.0',
        availableVersion: '2.0.0',
        updateAvailable: true,
      );

      expect(_key('dsh-runtime-android-note'), findsNothing);
      expect(find.textContaining('自动从 npm 下载'), findsNothing);
      expect(find.textContaining('约 100 MB'), findsOneWidget);
      expect(find.textContaining('无需另装应用'), findsNothing);
    });

    testWidgets('npm 下载进度：已知总量显示百分比与字节，未知总量为不定进度且无「0 B」', (tester) async {
      await _pumpSection(
        tester,
        androidEmbedded: true,
        updateBusy: true,
        updateAvailable: true,
        progress: const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.downloading,
          receivedBytes: _knownReceived,
          totalBytes: _knownTotal,
        ),
      );

      final bar = tester.widget<LinearProgressIndicator>(
        _key('dsh-runtime-update-progress'),
      );
      expect(bar.value, closeTo(43 / 87, 0.001));
      expect(
        _textOfKey(tester, 'dsh-runtime-update-progress-text'),
        '正在从 npm 下载运行时更新 · 主包 49% · 43 MB / 87 MB',
      );

      // 总量未知（totalBytes 为 0 / null）：不定进度、不显示百分比与字节。
      await _pumpSection(
        tester,
        androidEmbedded: true,
        updateBusy: true,
        updateAvailable: true,
        progress: const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.downloading,
          receivedBytes: 512,
          totalBytes: 0,
        ),
      );

      final unknownBar = tester.widget<LinearProgressIndicator>(
        _key('dsh-runtime-update-progress'),
      );
      expect(unknownBar.value, isNull);
      final unknownText = _textOfKey(
        tester,
        'dsh-runtime-update-progress-text',
      );
      expect(unknownText, '正在从 npm 下载运行时更新');
      expect(unknownText, isNot(contains('%')));
      expect(unknownText, isNot(contains(' B')));
      expect(_zeroBytesText(), findsNothing);

      // 依赖阶段不显示百分比，改为明确 n/N 进度。
      await _pumpSection(
        tester,
        androidEmbedded: true,
        updateBusy: true,
        updateAvailable: true,
        progress: const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.extracting,
          message: '准备依赖 1/2',
        ),
      );
      expect(
        _textOfKey(tester, 'dsh-runtime-update-progress-text'),
        '准备依赖 1/2',
      );
      await _pumpSection(
        tester,
        androidEmbedded: true,
        updateBusy: true,
        updateAvailable: true,
        progress: const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.verifyingArtifact,
          message: '核对依赖 2/5',
        ),
      );
      expect(
        _textOfKey(tester, 'dsh-runtime-update-progress-text'),
        '核对依赖 2/5',
      );
    });

    testWidgets('更新失败后主按钮显示「重试更新」，非本机模式保持「下载并更新」', (tester) async {
      await _pumpSection(
        tester,
        androidEmbedded: true,
        updateAvailable: true,
        downloadBytes: 0,
        message: '下载运行时更新失败：网络不可达',
      );

      expect(
        find.descendant(
          of: _key('dsh-runtime-apply-button'),
          matching: find.text('重试更新'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key('dsh-runtime-apply-button'),
          matching: find.text('下载并更新'),
        ),
        findsNothing,
      );

      await _pumpSection(
        tester,
        updateAvailable: true,
        message: '下载运行时更新失败：网络不可达',
      );
      expect(
        find.descendant(
          of: _key('dsh-runtime-apply-button'),
          matching: find.text('下载并更新'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key('dsh-runtime-apply-button'),
          matching: find.text('重试更新'),
        ),
        findsNothing,
      );
    });

    testWidgets('窄屏（320×640）+ 2.0 字体：本机说明可读、不溢出', (tester) async {
      await _pumpSection(
        tester,
        androidEmbedded: true,
        availableVersion: '2.0.0',
        updateAvailable: true,
        downloadBytes: 0,
        size: const Size(320, 640),
        textScale: 2.0,
      );
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(_key('dsh-runtime-android-note'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('无需另装应用'), findsOneWidget);

      await tester.ensureVisible(_key('dsh-runtime-apply-button'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: _key('dsh-runtime-apply-button'),
          matching: find.text('下载并更新'),
        ),
        findsOneWidget,
      );
      expect(_zeroBytesText(), findsNothing);
    });
  });

  group('ModelConfigDialog · Android 本机', () {
    testWidgets('默认凭据：不显示恢复入口', (tester) async {
      tester.view.physicalSize = const Size(700, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final chat = _makeChat();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShelfTheme(),
          home: Scaffold(
            body: ModelConfigDialog(controller: chat, androidEmbedded: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_key('model-config-android-note'), findsOneWidget);
      expect(_key('model-config-credential-recovery'), findsNothing);
      expect(_key('model-config-use-default-credential'), findsNothing);
    });

    testWidgets('旧自定义凭据：显式恢复为默认凭据后保存，不泄露旧键名/Key、不删旧 Key', (tester) async {
      final gateway = FakeSettingsGateway(
        config: const AgentModelConfig(credentialRef: 'LEGACY_CUSTOM_KEY'),
      );
      gateway.apiKeys['LEGACY_CUSTOM_KEY'] = 'sk-legacy-placeholder';
      final chat = buildTestController(gateway: gateway);
      addTearDown(chat.dispose);
      await _pumpAndroidModelConfigDialog(tester, chat, androidEmbedded: true);

      expect(_key('model-config-credential-recovery'), findsOneWidget);
      expect(_key('model-config-use-default-credential'), findsOneWidget);
      final all = _allText(tester);
      expect(all, isNot(contains('LEGACY_CUSTOM_KEY')));
      expect(all, isNot(contains('sk-legacy-placeholder')));
      // 仅打开对话框不落盘、不迁移、不删除。
      expect(gateway.saveConfigCalls, 0);
      expect(gateway.savedKeys, isEmpty);
      expect(gateway.clearedKeys, isEmpty);

      await _tapVisible(tester, _key('model-config-use-default-credential'));
      await tester.pumpAndSettle();
      expect(_key('model-config-credential-recovery'), findsNothing);
      expect(_textOfKey(tester, 'model-config-key-status'), contains('未填写'));
      expect(gateway.savedConfigs, isEmpty);
      expect(gateway.clearedKeys, isEmpty);
      expect(gateway.apiKeys['LEGACY_CUSTOM_KEY'], 'sk-legacy-placeholder');

      await tester.enterText(
        _key('model-config-api-key'),
        'sk-new-placeholder',
      );
      await tester.pump();
      await _tapVisible(tester, _key('model-config-save'));
      await tester.pumpAndSettle();

      expect(gateway.savedConfigs, hasLength(1));
      expect(
        gateway.savedConfigs.single.credentialRef,
        AgentModelConfig.defaultCredentialRef,
      );
      expect(gateway.savedKeys, hasLength(1));
      expect(
        gateway.savedKeys.single.credentialRef,
        AgentModelConfig.defaultCredentialRef,
      );
      expect(gateway.savedKeys.single.value, 'sk-new-placeholder');
      expect(
        gateway.apiKeys[AgentModelConfig.defaultCredentialRef],
        'sk-new-placeholder',
      );
      // 旧凭据保持原样，不迁移也不删除。
      expect(gateway.apiKeys['LEGACY_CUSTOM_KEY'], 'sk-legacy-placeholder');
      expect(gateway.clearedKeys, isEmpty);
    });

    testWidgets('旧自定义凭据 + 默认凭据已有 Key：恢复后显示已保存，留空保存不覆盖', (tester) async {
      final gateway = FakeSettingsGateway(
        config: const AgentModelConfig(credentialRef: 'LEGACY_CUSTOM_KEY'),
      );
      gateway.apiKeys['LEGACY_CUSTOM_KEY'] = 'sk-legacy-placeholder';
      gateway.apiKeys[AgentModelConfig.defaultCredentialRef] =
          'sk-default-placeholder';
      final chat = buildTestController(gateway: gateway);
      addTearDown(chat.dispose);
      await _pumpAndroidModelConfigDialog(tester, chat, androidEmbedded: true);

      await _tapVisible(tester, _key('model-config-use-default-credential'));
      await tester.pumpAndSettle();
      expect(_key('model-config-credential-recovery'), findsNothing);
      expect(_textOfKey(tester, 'model-config-key-status'), contains('已保存'));

      await _tapVisible(tester, _key('model-config-save'));
      await tester.pumpAndSettle();

      expect(gateway.savedConfigs, hasLength(1));
      expect(
        gateway.savedConfigs.single.credentialRef,
        AgentModelConfig.defaultCredentialRef,
      );
      expect(gateway.savedKeys, isEmpty);
      expect(
        gateway.apiKeys[AgentModelConfig.defaultCredentialRef],
        'sk-default-placeholder',
      );
      expect(gateway.apiKeys['LEGACY_CUSTOM_KEY'], 'sk-legacy-placeholder');
      expect(gateway.clearedKeys, isEmpty);
    });

    testWidgets('非 Android 模式：自定义凭据不显示恢复入口，保存沿用原凭据引用', (tester) async {
      final gateway = FakeSettingsGateway(
        config: const AgentModelConfig(credentialRef: 'LEGACY_CUSTOM_KEY'),
      );
      gateway.apiKeys['LEGACY_CUSTOM_KEY'] = 'sk-legacy-placeholder';
      final chat = buildTestController(gateway: gateway);
      addTearDown(chat.dispose);
      await _pumpAndroidModelConfigDialog(tester, chat, androidEmbedded: false);

      expect(_key('model-config-android-note'), findsNothing);
      expect(_key('model-config-credential-recovery'), findsNothing);
      expect(_key('model-config-use-default-credential'), findsNothing);

      await _tapVisible(tester, _key('model-config-edit-default'));
      expect(_key('model-config-credential-recovery'), findsNothing);
      expect(_key('model-config-use-default-credential'), findsNothing);
      await tester.enterText(
        _key('model-config-api-key'),
        'sk-win-placeholder',
      );
      await tester.pump();
      await _tapVisible(tester, _key('model-config-save'));
      await tester.pumpAndSettle();

      expect(gateway.savedConfigs, hasLength(1));
      expect(gateway.savedConfigs.single.credentialRef, 'LEGACY_CUSTOM_KEY');
      expect(gateway.savedKeys.single.credentialRef, 'LEGACY_CUSTOM_KEY');
    });

    testWidgets('显示本机凭据与联网说明，其余表单与保存按钮保留', (tester) async {
      tester.view.physicalSize = const Size(700, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final chat = _makeChat();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShelfTheme(),
          home: Scaffold(
            body: ModelConfigDialog(controller: chat, androidEmbedded: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_key('model-config-android-note'), findsOneWidget);
      final note = _textOfKey(tester, 'model-config-android-note');
      expect(note, contains('DEEPSEEK_API_KEY'));
      expect(note, contains('仍需联网调用模型'));
      expect(note, contains('保留在 App 内'));
      expect(_key('model-config-done'), findsOneWidget);
      await tester.tap(_key('model-config-edit-default'));
      await tester.pumpAndSettle();
      expect(_key('model-config-android-note'), findsOneWidget);
      expect(_key('model-config-save'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('非本机模式不显示本机说明', (tester) async {
      tester.view.physicalSize = const Size(700, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final chat = _makeChat();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShelfTheme(),
          home: Scaffold(body: ModelConfigDialog(controller: chat)),
        ),
      );
      await tester.pumpAndSettle();

      expect(_key('model-config-android-note'), findsNothing);
      expect(_key('model-config-done'), findsOneWidget);
      await tester.tap(_key('model-config-edit-default'));
      await tester.pumpAndSettle();
      expect(_key('model-config-android-note'), findsNothing);
      expect(_key('model-config-save'), findsOneWidget);
    });

    testWidgets('Android：把自定义凭据的非 active 档案设为当前被拒，不落盘', (tester) async {
      final gateway = FakeSettingsGateway(
        hostConfig: AgentHostConfig(
          modelProfiles: <AgentModelProfile>[
            const AgentModelProfile(id: 'default', model: AgentModelConfig()),
            const AgentModelProfile(
              id: 'alt',
              name: '备用',
              model: AgentModelConfig(
                provider: 'openrouter',
                model: 'x-ai/grok',
                credentialRef: 'OPENROUTER_API_KEY',
              ),
            ),
          ],
          activeId: 'default',
        ),
      );
      final chat = buildTestController(gateway: gateway);
      addTearDown(chat.dispose);
      await _pumpAndroidModelConfigDialog(tester, chat, androidEmbedded: true);

      await _tapVisible(tester, _key('model-config-set-active-alt'));

      expect(_key('model-config-error'), findsOneWidget);
      expect(find.textContaining('只支持默认 DEEPSEEK_API_KEY'), findsOneWidget);
      expect(gateway.saveConfigCalls, 0);
      expect(gateway.hostConfig.activeId, 'default');

      // 非 active 档案仍可编辑（不触碰 active 限制），取消返回后错误清除。
      await _tapVisible(tester, _key('model-config-edit-alt'));
      expect(_key('model-config-save'), findsOneWidget);
      await _tapVisible(tester, _key('model-config-cancel'));
      expect(_key('model-config-error'), findsNothing);
    });

    testWidgets('Android：active 档案仍为自定义凭据时保存被拒，改回默认凭据后可保存', (tester) async {
      final gateway = FakeSettingsGateway(
        config: const AgentModelConfig(credentialRef: 'LEGACY_CUSTOM_KEY'),
      );
      gateway.apiKeys['LEGACY_CUSTOM_KEY'] = 'sk-legacy-placeholder';
      final chat = buildTestController(gateway: gateway);
      addTearDown(chat.dispose);
      await _pumpAndroidModelConfigDialog(tester, chat, androidEmbedded: true);

      await _tapVisible(tester, _key('model-config-edit-default'));
      await _tapVisible(tester, _key('model-config-save'));

      expect(_key('model-config-error'), findsOneWidget);
      expect(find.textContaining('只支持默认 DEEPSEEK_API_KEY'), findsOneWidget);
      expect(gateway.saveConfigCalls, 0);
      expect(gateway.savedKeys, isEmpty);
      expect(_key('model-config-save'), findsOneWidget, reason: '仍停留在编辑页');

      await _tapVisible(tester, _key('model-config-use-default-credential'));
      expect(_key('model-config-credential-recovery'), findsNothing);
      await _tapVisible(tester, _key('model-config-save'));
      await tester.pumpAndSettle();

      expect(gateway.savedConfigs, hasLength(1));
      expect(
        gateway.savedConfigs.single.credentialRef,
        AgentModelConfig.defaultCredentialRef,
      );
      expect(gateway.clearedKeys, isEmpty);
      expect(gateway.apiKeys['LEGACY_CUSTOM_KEY'], 'sk-legacy-placeholder');
    });

    testWidgets('Android：删除 active 后顺位档案为自定义凭据时被拒，不落盘', (tester) async {
      final gateway = FakeSettingsGateway(
        hostConfig: AgentHostConfig(
          modelProfiles: <AgentModelProfile>[
            const AgentModelProfile(
              id: 'legacy',
              name: '旧凭据',
              model: AgentModelConfig(
                provider: 'legacy',
                model: 'legacy-model',
                credentialRef: 'LEGACY_CUSTOM_KEY',
              ),
            ),
            const AgentModelProfile(id: 'default', model: AgentModelConfig()),
          ],
          activeId: 'default',
        ),
      );
      final chat = buildTestController(gateway: gateway);
      addTearDown(chat.dispose);
      await _pumpAndroidModelConfigDialog(tester, chat, androidEmbedded: true);

      await _tapVisible(tester, _key('model-config-delete-default'));

      expect(_key('model-config-error'), findsOneWidget);
      expect(find.textContaining('只支持默认 DEEPSEEK_API_KEY'), findsOneWidget);
      expect(gateway.saveConfigCalls, 0);
      expect(gateway.hostConfig.modelProfiles, hasLength(2));
      expect(gateway.hostConfig.activeId, 'default');
    });
  });

  group('AgentIntegrationPanel · Android 本机', () {
    testWidgets('显示本机说明、无手机伴侣 / 配对入口，运行时区使用 npm 表述', (tester) async {
      final backend = _FakeAndroidBackend(current: _installedRuntime);
      final env = await _openAndroidEnv(tester, backend, embedded: true);
      await _pumpPanel(tester, env.controller);

      expect(env.controller.embeddedAndroid, isTrue);
      expect(env.controller.mobileRuntime, isFalse);
      expect(env.controller.runtimeUpdatesSupported, isTrue);

      // 无伴侣入口与配对话术。
      expect(_key('mobile-companion-entry'), findsNothing);
      expect(find.textContaining('伴侣'), findsNothing);
      expect(find.textContaining('配对'), findsNothing);

      // 本机说明：无需另装、联网从 npm 下载并校验、可独立更新、联网调模型、
      // 仅 DEEPSEEK_API_KEY、保存在 App 内。
      expect(_key('agent-android-mode-note'), findsOneWidget);
      expect(
        _textOfKey(tester, 'agent-android-mode-note'),
        allOf(
          contains('无需另装应用'),
          contains('从 npm 下载并校验'),
          contains('独立更新'),
          contains('仍需联网调用模型'),
          contains('DEEPSEEK_API_KEY'),
          contains('保存在 App 内'),
        ),
      );
      // 旧的「自动安装运行时」表述不出现。
      expect(find.textContaining('自动安装运行时'), findsNothing);

      // 运行时区沿用已有设置区，带本机说明且不重复卡片。
      await _scrollPanelTo(tester, _key('dsh-runtime-section'));
      expect(_key('dsh-runtime-section'), findsOneWidget);
      expect(_key('dsh-runtime-android-note'), findsOneWidget);
      expect(
        _textOfKey(tester, 'dsh-runtime-android-note'),
        allOf(contains('无需另装应用'), contains('npm 下载并校验')),
      );
      expect(find.textContaining('约 100 MB'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('本机运行时安装：未知/已知进度、失败显示「重试安装」并能重试成功', (tester) async {
      final backend = _FakeAndroidBackend();
      final releaseUnknown = Completer<void>();
      final releaseKnown = Completer<void>();
      backend.onEnsure = (onProgress) async {
        if (backend.ensureCalls == 1) {
          onProgress?.call(
            const AgentRuntimeInstallProgress(
              phase: AgentRuntimeInstallPhase.downloading,
              receivedBytes: 512,
            ),
          );
          await releaseUnknown.future;
          onProgress?.call(
            const AgentRuntimeInstallProgress(
              phase: AgentRuntimeInstallPhase.downloading,
              receivedBytes: _knownReceived,
              totalBytes: _knownTotal,
            ),
          );
          await releaseKnown.future;
          throw AgentHostException(
            AgentHostErrorCode.runtimeDownloadFailed,
            '网络不可达',
          );
        }
        return _installedRuntime;
      };
      final env = await _openAndroidEnv(tester, backend, embedded: false);
      await _pumpPanel(tester, env.controller);
      expect(_key('mobile-companion-entry'), findsNothing);

      unawaited(env.controller.setMode(AgentMode.embedded));
      await _driveIo(
        tester,
        until: () => find.text('正在从 npm 下载内嵌 Agent 运行时').evaluate().isNotEmpty,
      );

      // 未知总大小：不定进度条、阶段文案、无百分比、无字节、无「0 B」。
      final unknownBar = tester.widget<LinearProgressIndicator>(
        _key('embedded-install-progress'),
      );
      expect(unknownBar.value, isNull);
      expect(
        _textOfKey(tester, 'embedded-install-progress-text'),
        '正在从 npm 下载内嵌 Agent 运行时',
      );
      expect(_zeroBytesText(), findsNothing);

      releaseUnknown.complete();
      await _driveIo(
        tester,
        until: () {
          final text = _key('embedded-install-progress-text').evaluate().isEmpty
              ? ''
              : _textOfKey(tester, 'embedded-install-progress-text');
          return text.contains('49%');
        },
      );

      // 已知总量：百分比 + 已下载字节；进度条为确定进度。
      final knownBar = tester.widget<LinearProgressIndicator>(
        _key('embedded-install-progress'),
      );
      expect(knownBar.value, closeTo(43 / 87, 0.001));
      expect(
        _textOfKey(tester, 'embedded-install-progress-text'),
        '正在从 npm 下载内嵌 Agent 运行时 · 主包 49% · 已下载 43 MB / 87 MB',
      );
      expect(_zeroBytesText(), findsNothing);

      releaseKnown.complete();
      await _driveIo(
        tester,
        until: () => _key('embedded-error-text').evaluate().isNotEmpty,
      );

      expect(
        _textOfKey(tester, 'embedded-error-text'),
        contains('下载内嵌 Agent 运行时失败'),
      );
      expect(
        find.descendant(
          of: _key('embedded-retry'),
          matching: find.text('重试安装'),
        ),
        findsOneWidget,
      );
      expect(_key('embedded-install-progress'), findsNothing);

      await tester.ensureVisible(_key('embedded-retry'));
      await tester.pump();
      await tester.tap(_key('embedded-retry'));
      await _driveIo(tester, until: () => env.controller.embeddedReady);

      expect(backend.ensureCalls, 2);
      expect(env.controller.embeddedReady, isTrue);
      expect(_key('embedded-error-text'), findsNothing);
      expect(_key('embedded-install-progress'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('检查到 Android npm 新版本：显示「下载并更新」，不出现「0 B」或「约」', (tester) async {
      final backend = _FakeAndroidBackend(
        current: _installedRuntime,
        release: _androidRelease(),
      );
      final env = await _openAndroidEnv(tester, backend, embedded: true);
      await _pumpPanel(tester, env.controller);

      await _scrollPanelTo(tester, _key('dsh-runtime-check-button'));
      await _tapVisible(tester, _key('dsh-runtime-check-button'));

      expect(backend.checkCalls, 1);
      expect(_key('dsh-runtime-apply-button'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('dsh-runtime-apply-button'),
          matching: find.text('下载并更新'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('约 '), findsNothing);
      expect(_zeroBytesText(), findsNothing);
      expect(_key('mobile-companion-entry'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏（320×640）+ 2.0 字体：本机说明与运行时区可滚动、不溢出', (tester) async {
      final backend = _FakeAndroidBackend(current: _installedRuntime);
      final env = await _openAndroidEnv(tester, backend, embedded: true);
      await _pumpPanel(
        tester,
        env.controller,
        size: const Size(320, 640),
        textScale: 2.0,
      );
      expect(tester.takeException(), isNull);

      expect(_key('agent-android-mode-note'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _scrollPanelTo(tester, _key('dsh-runtime-android-note'));
      expect(_key('dsh-runtime-android-note'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _scrollPanelTo(tester, _key('dsh-runtime-check-button'));
      expect(_key('dsh-runtime-check-button'), findsOneWidget);
      expect(_key('mobile-companion-entry'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('EmbeddedAgentGate · Android 本机', () {
    testWidgets('安装中显示 npm 下载进度与不定进度；失败为「重试安装」，重试成功并显示确定进度', (tester) async {
      final backend = _FakeAndroidBackend();
      final releaseDownload = Completer<void>();
      final releaseVerify = Completer<void>();
      backend.onEnsure = (onProgress) async {
        if (backend.ensureCalls == 1) {
          // 未知总量：仅已下载字节。
          onProgress?.call(
            const AgentRuntimeInstallProgress(
              phase: AgentRuntimeInstallPhase.downloading,
              receivedBytes: 512,
            ),
          );
          await releaseDownload.future;
          throw AgentHostException(
            AgentHostErrorCode.runtimeDownloadFailed,
            '网络不可达',
          );
        }
        // 重试：已知总量（1/2 → 50%）。
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.downloading,
            receivedBytes: 1,
            totalBytes: 2,
          ),
        );
        await releaseVerify.future;
        return _installedRuntime;
      };
      final env = await _openAndroidEnv(tester, backend, embedded: false);
      final chat = _makeChat();
      await _pumpGate(tester, env, chat);

      unawaited(env.controller.setMode(AgentMode.embedded));
      await _driveIo(
        tester,
        until: () => find.text('正在从 npm 下载内嵌 Agent 运行时').evaluate().isNotEmpty,
      );

      expect(_key('embedded-gate-progress-banner'), findsOneWidget);
      final unknownBar = tester.widget<LinearProgressIndicator>(
        find.descendant(
          of: _key('embedded-gate-progress-banner'),
          matching: find.byType(LinearProgressIndicator),
        ),
      );
      expect(unknownBar.value, isNull);
      final unknownText = _textsWithin(
        tester,
        _key('embedded-gate-progress-banner'),
      );
      expect(unknownText, contains('正在从 npm 下载内嵌 Agent 运行时'));
      expect(unknownText, isNot(contains('%')));
      expect(unknownText, isNot(contains('已下载')));
      expect(_zeroBytesText(), findsNothing);

      releaseDownload.complete();
      await _driveIo(
        tester,
        until: () => _key('embedded-gate-error-banner').evaluate().isNotEmpty,
      );

      expect(find.textContaining('下载内嵌 Agent 运行时失败'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('embedded-gate-retry'),
          matching: find.text('重试安装'),
        ),
        findsOneWidget,
      );
      expect(_key('embedded-gate-progress-banner'), findsNothing);

      await tester.tap(_key('embedded-gate-retry'));
      await _driveIo(
        tester,
        until: () => find.textContaining('50%').evaluate().isNotEmpty,
      );

      final knownBar = tester.widget<LinearProgressIndicator>(
        find.descendant(
          of: _key('embedded-gate-progress-banner'),
          matching: find.byType(LinearProgressIndicator),
        ),
      );
      expect(knownBar.value, closeTo(0.5, 0.001));
      final knownText = _textsWithin(
        tester,
        _key('embedded-gate-progress-banner'),
      );
      expect(knownText, contains('正在从 npm 下载内嵌 Agent 运行时'));
      expect(knownText, contains('主包 50%'));
      expect(knownText, contains('已下载 1 B / 2 B'));
      expect(_zeroBytesText(), findsNothing);

      releaseVerify.complete();
      await _driveIo(tester, until: () => env.controller.embeddedReady);

      expect(backend.ensureCalls, 2);
      expect(env.controller.embeddedReady, isTrue);
      expect(_key('embedded-gate-error-banner'), findsNothing);
      expect(_key('embedded-gate-progress-banner'), findsNothing);
      expect(find.byType(AgentChatView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('缺 API Key：打开带 Android 本机说明的模型配置对话框，取消后关闭', (tester) async {
      final backend = _FakeAndroidBackend(current: _installedRuntime);
      final env = await _openAndroidEnv(
        tester,
        backend,
        embedded: true,
        withApiKey: false,
      );
      final chat = _makeChat();
      await _pumpGate(tester, env, chat);
      await _driveIo(
        tester,
        until: () => _key('embedded-gate-api-key-banner').evaluate().isNotEmpty,
      );

      expect(_key('embedded-gate-api-key-banner'), findsOneWidget);
      expect(_key('model-config-android-note'), findsNothing);

      await tester.tap(_key('embedded-gate-open-model-config'));
      await tester.pumpAndSettle();

      expect(find.byType(ModelConfigDialog), findsOneWidget);
      expect(_key('model-config-android-note'), findsOneWidget);
      expect(
        _textOfKey(tester, 'model-config-android-note'),
        allOf(
          contains('DEEPSEEK_API_KEY'),
          contains('仍需联网调用模型'),
          contains('保留在 App 内'),
        ),
      );

      await tester.tap(
        find.descendant(
          of: find.byType(ModelConfigDialog),
          matching: find.text('取消'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ModelConfigDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏（320×640）+ 2.0 字体：缺 API Key 横幅与主体不溢出', (tester) async {
      final backend = _FakeAndroidBackend(current: _installedRuntime);
      final env = await _openAndroidEnv(
        tester,
        backend,
        embedded: true,
        withApiKey: false,
      );
      final chat = _makeChat();
      await _pumpGate(
        tester,
        env,
        chat,
        surface: const Size(320, 640),
        textScale: 2.0,
      );
      await _driveIo(
        tester,
        until: () => _key('embedded-gate-api-key-banner').evaluate().isNotEmpty,
      );

      expect(_key('embedded-gate-api-key-banner'), findsOneWidget);
      expect(_key('embedded-gate-open-model-config'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
