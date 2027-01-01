import 'dart:async' show Completer, StreamController, unawaited;
import 'dart:io';

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/file_agent_host_config_store.dart';
import 'package:legado_cross/services/agent_host/file_agent_session_store.dart';
import 'package:legado_cross/services/agent_host/file_model_credentials_store.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/core/persistence/file_book_source_repository.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/agent_integration_panel.dart';
import 'package:legado_cross/features/reader/presentation/draft_review_dialog.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/shelf_components.dart';
import 'package:legado_cross/features/reader/presentation/sidebar_navigation.dart';
import 'package:legado_cross/services/agent/source_draft_models.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/mcp/mcp_test_support.dart';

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

  /// 为 true 时 [start] 直接抛错（模拟宿主意外抛出，如轮换后重启失败）。
  bool throwOnStart = false;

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
    if (throwOnStart) throw StateError('意外启动失败');
    mcpRunning = true;
    debugWsRunning = true;
    mcpError = null;
    debugWsError = null;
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

class _Env {
  _Env({
    required this.drafts,
    required this.credentials,
    required this.host,
    required this.agent,
    required this.reader,
    required this.importService,
  });

  final McpDraftTestHarness drafts;
  final AgentCredentialsStore credentials;
  final _FakeHost host;
  final AgentIntegrationController agent;
  final ReaderController reader;
  final SourceImportService importService;

  FileBookSourceRepository get repository => drafts.repository;

  /// 释放环境。
  ///
  /// 注意：不能 `await` 各 store 的 `close()`/`flush()` —— 它们会等待由
  /// widget 测试 fake-zone 派生的写队列 Future，在收尾阶段无法被推进而挂起。
  /// 这里只做同步释放 + 同步删除临时目录（文件写入在 confirm 完成时已落盘）。
  void dispose() {
    agent.dispose();
    reader.dispose();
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

Future<_Env> _buildEnv() async {
  final drafts = await buildMcpDraftTestServices(
    routes: mcpVerifyRoutes(),
    rules: mcpVerifyRules(),
  );
  final tokenStore = AtomicJsonStore(
    '${drafts.directory.path}${Platform.pathSeparator}tokens.v1.json',
  );
  final credentials = await AgentCredentialsStore.open(tokenStore);
  final host = _FakeHost();
  final reader = ReaderController(
    storage: InMemoryReaderStorage(),
    services: drafts.services,
  );
  final agent = AgentIntegrationController(
    host: host,
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: InMemoryReaderStorage(),
    onSourcesChanged: reader.reloadShelf,
  );
  await agent.init();
  final importService = SourceImportService(drafts.services);
  return _Env(
    drafts: drafts,
    credentials: credentials,
    host: host,
    agent: agent,
    reader: reader,
    importService: importService,
  );
}

/// 在真实异步环境里准备环境（testWidgets 默认 FakeAsync 无法完成真实文件 I/O）。
Future<_Env> _prepareEnv(WidgetTester tester) async {
  final env = (await tester.runAsync(_buildEnv))!;
  addTearDown(env.dispose);
  return env;
}

/// 未指定 [until] 时的最短推进轮数（≈80×3ms 真实时间）。
const int _defaultIoRounds = 80;

/// 让 UI 回调里触发的真实文件 I/O 逐跳推进直至完成，再结算界面。
///
/// testWidgets 默认运行在 FakeAsync 中：真实 IO 完成后其回调排进 fake 微任务队列，
/// 需要「真实等待一瞬 + pump 冲刷微任务」交替推进每一跳。
///
/// 固定轮数在高并发负载下会因真实 IO 回调尚未结算而先到断言点（flaky）。
/// 传入 [until] 时改为**条件轮询**：每轮推进一跳后检查条件，成立即返回；
/// 超过 [timeout] 仍未成立则失败，并附带 [snapshot] 给出的最后一次状态。
/// 不传 [until] 时保留 [_defaultIoRounds] 轮的最短推进窗口（旧行为）。
Future<void> _driveIo(
  WidgetTester tester, {
  bool Function()? until,
  Duration timeout = const Duration(seconds: 10),
  Object? Function()? snapshot,
}) async {
  final deadline = DateTime.now().add(timeout);
  var rounds = 0;
  while (true) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 3)),
    );
    // 无条件轮询保留旧的单帧 pump 语义；条件轮询推进 10ms fake 时钟，
    // 让 SnackBar 入场动画等也随轮次推进（否则动画停在 t=0）。
    await (until == null
        ? tester.pump()
        : tester.pump(const Duration(milliseconds: 10)));
    rounds++;
    if (until == null) {
      if (rounds >= _defaultIoRounds) break;
    } else if (until()) {
      break;
    }
    if (until != null && DateTime.now().isAfter(deadline)) {
      final state = snapshot == null ? '' : '，最后状态：${snapshot()}';
      fail('_driveIo 等待条件超时（${timeout.inMilliseconds}ms / $rounds 轮）$state');
    }
  }
  await tester.pump(const Duration(milliseconds: 400));
}

/// 读取始终失败的书源库：验证面板在读取失败时中止确认。
class _ThrowingRepository implements BookSourceRepository {
  @override
  Future<BookSource?> getByUrl(String bookSourceUrl) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<List<BookSource>> getAll() async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<void> save(BookSource source) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<bool> deleteByUrl(String bookSourceUrl) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<ImportResult> importJson(String jsonText) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<String> exportJson({Iterable<String>? urls, bool pretty = true}) async {
    throw StateError('磁盘读取失败');
  }

  @override
  Future<ValidationResult> validate(BookSource source) async {
    throw StateError('磁盘读取失败');
  }
}

/// 构造直接驱动 [DraftCard] 的测试草案。
SourceDraft _fakeDraft({
  String id = 'd1',
  String url = mcpVerifyCandidateUrl,
  String name = '候选源',
  DraftOperation operation = DraftOperation.upsert,
  DraftStatus status = DraftStatus.unverified,
  bool applied = false,
  String? lastError,
}) {
  final now = DateTime(2026, 1, 1);
  return SourceDraft(
    id: id,
    bookSourceUrl: url,
    name: name,
    operation: operation,
    revision: 1,
    candidate: operation == DraftOperation.upsert ? mcpVerifyCandidate() : null,
    status: status,
    applied: applied,
    lastError: lastError,
    createdAt: now,
    updatedAt: now,
  );
}

/// 记录测试期间写入剪贴板的内容。
final List<String> _copiedTexts = <String>[];

/// 候选书源的不同 URL 副本（用于需要多个草案的测试）。
BookSource _candidateWithUrl(String url, {String name = '第二源'}) {
  final json = Map<String, dynamic>.from(mcpVerifyCandidate().toJson());
  json['bookSourceUrl'] = url;
  json['bookSourceName'] = name;
  return BookSource.fromJson(json);
}

/// 字段 diff 测试用的旧版基底：改名、换 searchUrl、多出 jsLib、缺少 exploreUrl。
BookSource _diffBaseline() {
  final json = Map<String, dynamic>.from(mcpVerifyCandidate().toJson());
  json['bookSourceName'] = '旧版源';
  json['searchUrl'] = 'https://example.test/old?q={{key}}&page={{page}}';
  json['jsLib'] = 'const legacy = 1;';
  json.remove('exploreUrl');
  return BookSource.fromJson(json);
}

Future<void> _pumpShelf(
  WidgetTester tester,
  _Env env, {
  required double width,
  required double height,
  AgentIntegrationController? agent,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ReaderApp(
      controller: env.reader,
      importService: env.importService,
      agentController: agent ?? env.agent,
    ),
  );
  await tester.pumpAndSettle();
}

Finder _panelList(WidgetTester tester) => find.descendant(
  of: find.byType(AgentIntegrationPanel),
  matching: find.byType(ListView),
);

/// 滚动到指定草案卡片并稳定一帧。
Future<void> _scrollToCard(WidgetTester tester, Finder card) async {
  await tester.dragUntilVisible(card, _panelList(tester), const Offset(0, -160));
  await tester.pumpAndSettle();
}

// ---------------------------------------------------------------------------
// 内嵌 dsh 模式的面板测试装配
//
// 用真实 [AgentIntegrationController] + real EmbeddedAgentHost（内部宿主为 fake），
// 只替换端口宿主 / 运行时定位器 / 运行时安装器，从而在不联网、不装 runtime、
// 不监听端口的前提下驱动真实的模式切换、安装进度与失败重试分支。
// ---------------------------------------------------------------------------

const ResolvedRuntime _panelResolvedRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '0.3.0',
  verification: AgentRuntimeVerification.verified,
);

HostStartInfo _panelStartInfo() => HostStartInfo(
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

/// 记录启动/关闭调用的 fake 内部宿主（不启动进程）。
class _PanelInnerHost implements AgentHost {
  final List<String> calls = <String>[];
  final List<ResolvedAgentLaunchConfig> configs = <ResolvedAgentLaunchConfig>[];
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
    configs.add(config);
    _state = AgentHostState.ready;
    return _panelStartInfo();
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
    return _panelStartInfo();
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() async =>
      const <AgentSessionSummary>[];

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

class _PanelLocator implements AgentRuntimeLocator {
  ResolvedRuntime? result = _panelResolvedRuntime;
  AgentHostException? error;
  int calls = 0;

  @override
  Future<ResolvedRuntime?> locate() async {
    calls += 1;
    final failure = error;
    if (failure != null) throw failure;
    return result;
  }
}

class _PanelInstaller implements AgentRuntimeInstaller {
  Future<void> Function(
    AgentRuntimeManifest manifest,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  )?
  onInstall;
  int installCalls = 0;

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async =>
      null;

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    installCalls += 1;
    await onInstall?.call(manifest, onProgress);
  }
}

class _EmbeddedEnv {
  _EmbeddedEnv({
    required this.controller,
    required this.host,
    required this.inners,
    required this.locator,
    required this.installer,
    required this.directory,
    required this.drafts,
    required this.embeddedHost,
  });

  final AgentIntegrationController controller;
  final _FakeHost host;
  final List<_PanelInnerHost> inners;
  final _PanelLocator locator;
  final _PanelInstaller installer;
  final Directory directory;
  final McpDraftTestHarness drafts;
  final EmbeddedAgentHost embeddedHost;

  /// 同步释放（同 [_Env.dispose]：不在收尾阶段 await 写队列）。
  void dispose() {
    controller.dispose();
    unawaited(embeddedHost.close());
    drafts.services.close();
    try {
      unawaited(drafts.draftsStore.close());
    } catch (_) {}
    try {
      unawaited(drafts.sourcesStore.close());
    } catch (_) {}
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// 构建内嵌模式环境：真实临时目录 + 真实 File* 存储 + fake 运行时依赖。
Future<_EmbeddedEnv> _buildEmbeddedEnv(
  WidgetTester tester, {
  String? initialApiKey,
}) async {
  final env = (await tester.runAsync(() async {
    final drafts = await buildMcpDraftTestServices(
      routes: mcpVerifyRoutes(),
      rules: mcpVerifyRules(),
    );
    final directory = await Directory.systemTemp.createTemp('legado_panel_dsh_');
    final layout = AgentHostLayout(directory.path);
    final credentials = await AgentCredentialsStore.open(
      AtomicJsonStore(
        '${directory.path}${Platform.pathSeparator}tokens.v1.json',
      ),
    );
    final modelCredentials = FileModelCredentialsStore(
      store: AtomicJsonStore(layout.modelCredentialsFile),
    );
    if (initialApiKey != null) {
      await modelCredentials.write(
        AgentModelConfig.defaultCredentialRef,
        initialApiKey,
      );
    }
    final manifest = AgentRuntimeManifest.parse(
      File('assets/dsh/runtime-manifest.json').readAsStringSync(),
    );
    final locator = _PanelLocator();
    final installer = _PanelInstaller();
    final inners = <_PanelInnerHost>[];
    final portHost = _FakeHost();
    final embeddedHost = EmbeddedAgentHost(
      hostFactory: () {
        final inner = _PanelInnerHost();
        inners.add(inner);
        return inner;
      },
    );
    final controller = AgentIntegrationController(
      host: portHost,
      credentials: credentials,
      draftService: drafts.draftService,
      repository: drafts.repository,
      storage: InMemoryReaderStorage(),
      embeddedAgentHost: embeddedHost,
      runtimeManifest: manifest,
      runtimeLocator: locator,
      runtimeInstaller: installer,
      agentHostConfigStore: FileAgentHostConfigStore(
        store: AtomicJsonStore(layout.configFile),
        legacyStore: AtomicJsonStore(layout.legacyConfigFile),
      ),
      modelCredentialsStore: modelCredentials,
      agentSessionStore: FileAgentSessionStore(layout: layout),
      agentHostLayout: layout,
      operatingSystem: 'windows',
    );
    await controller.init();
    return _EmbeddedEnv(
      controller: controller,
      host: portHost,
      inners: inners,
      locator: locator,
      installer: installer,
      directory: directory,
      drafts: drafts,
      embeddedHost: embeddedHost,
    );
  }))!;
  addTearDown(env.dispose);
  return env;
}

/// 直接把面板铺满整屏渲染（不经侧边栏/底部 sheet），便于点击模式分段按钮。
Future<void> _pumpPanel(
  WidgetTester tester,
  AgentIntegrationController controller,
) async {
  tester.view.physicalSize = const Size(500, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: AgentIntegrationPanel(controller: controller, onClose: () {}),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 接入模式分段按钮中的某个选项（避免与内嵌状态卡标题文案重名）。
Finder _segment(String label) => find.descendant(
  of: find.byKey(const ValueKey<String>('agent-mode-selector')),
  matching: find.text(label),
);

Future<void> _tapSegment(WidgetTester tester, String label) async {
  final target = _segment(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pump();
}

void main() {
  setUp(() {
    _copiedTexts.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments;
            if (args is Map) {
              final text = args['text'];
              if (text is String) _copiedTexts.add(text);
            }
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('compact（宽 500）：移动档悬浮抽屉收起，Agent 入口进入设置 Agent 组', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpShelf(tester, env, width: 500, height: 900);

    // 手机档侧栏改为悬浮抽屉：默认收起不占位，宽度按抽屉规格。
    expect(
      find.byKey(const ValueKey<String>('shelf-menu-button')),
      findsOneWidget,
    );
    final sidebar = find.byType(ShelfSidebar);
    expect(sidebar, findsOneWidget);
    expect(tester.widget<ShelfSidebar>(sidebar).overlayDrawer, isTrue);
    expect(
      tester.getSize(sidebar).width,
      closeTo(sidebarDrawerWidthFor(500), 0.5),
    );
    final entry = find.byKey(const ValueKey<String>('agent-entry-button'));
    expect(entry, findsOneWidget);
    expect(find.byIcon(Icons.hub_rounded), findsOneWidget);

    await tester.tap(entry);
    await tester.pumpAndSettle();
    // 入口改走统一设置路由的「Agent 与运行时」组，不再弹接入面板。
    expect(
      find.byKey(const ValueKey<String>('settings-detail-agent')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings-agent-section')),
      findsOneWidget,
    );
    expect(find.byType(AgentIntegrationPanel), findsNothing);
  });

  testWidgets('medium（宽 800）：顶栏状态点 + 入口按钮，点击进入设置 Agent 组', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpShelf(tester, env, width: 800, height: 1000);

    expect(
      find.byKey(const ValueKey<String>('agent-entry-button')),
      findsOneWidget,
    );
    final dot = find.byKey(const ValueKey<String>('agent-status-dot'));
    expect(dot, findsOneWidget);
    // 中屏（600–1199）侧栏改为悬浮抽屉（overlay）：抽屉内保留带字的 AGENT 接入块。
    final sidebar = find.byType(ShelfSidebar);
    expect(sidebar, findsOneWidget);
    expect(tester.widget<ShelfSidebar>(sidebar).overlayDrawer, isTrue);
    expect(
      tester.getSize(sidebar).width,
      closeTo(sidebarDrawerWidthFor(800), 0.5),
    );
    expect(
      find.byKey(const ValueKey<String>('agent-sidebar-tile')),
      findsOneWidget,
    );

    await tester.tap(dot);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('settings-detail-agent')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings-agent-section')),
      findsOneWidget,
    );
    expect(find.byType(AgentIntegrationPanel), findsNothing);

    // 快捷入口直达分组：返回直接回到书架。
    await tester.tap(find.byKey(const ValueKey<String>('settings-back')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('settings-detail-agent')),
      findsNothing,
    );
    expect(find.byType(ShelfSidebar), findsOneWidget);
  });

  testWidgets('expanded（宽 1200）：侧栏 AGENT 接入块进入设置 Agent 组', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpShelf(tester, env, width: 1200, height: 900);

    final sidebar = find.byType(ShelfSidebar);
    expect(sidebar, findsOneWidget);
    expect(tester.widget<ShelfSidebar>(sidebar).overlayDrawer, isFalse);
    expect(
      find.byKey(const ValueKey<String>('agent-entry-button')),
      findsNothing,
    );
    expect(find.text('AGENT 接入'), findsOneWidget);
    final tile = find.byKey(const ValueKey<String>('agent-sidebar-tile'));
    expect(tile, findsOneWidget);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('settings-detail-agent')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings-agent-section')),
      findsOneWidget,
    );
    expect(find.byType(AgentIntegrationPanel), findsNothing);
  });

  testWidgets('面板渲染：状态药丸、两端点、Token 遮蔽 12 点与空态文案', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpPanel(tester, env.agent);

    expect(find.text('Agent 接入'), findsWidgets);
    expect(find.text('接入模式'), findsOneWidget);
    expect(find.byType(SegmentedButton<AgentMode>), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('外接 dsh'), findsOneWidget);
    expect(find.text('内嵌 dsh'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('已停止'), findsNWidgets(2));
    expect(find.text('http://127.0.0.1:1236/mcp'), findsOneWidget);
    expect(find.text('ws://127.0.0.1:1235'), findsOneWidget);
    expect(find.text('MCP Token'), findsOneWidget);
    expect(find.text('调试 WS Token'), findsOneWidget);
    expect(find.text(kTokenMask), findsNWidgets(2));
    expect(kTokenMask, hasLength(12));
    expect(
      find.text('暂无草案。让 dsh Agent 通过 MCP 创建或调试书源后，在此确认保存。'),
      findsOneWidget,
    );
  });

  testWidgets('Token：查看后显示明文，5 秒后自动回遮；复制弹出「已复制」', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpPanel(tester, env.agent);

    final mcpToken = env.agent.mcpToken;
    expect(find.text(mcpToken), findsNothing);

    await tester.tap(find.text('查看').first);
    await tester.pump();
    expect(find.text(mcpToken), findsOneWidget);
    expect(find.text(kTokenMask), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text(mcpToken), findsNothing);
    expect(find.text(kTokenMask), findsNWidgets(2));

    await tester.tap(find.text('复制').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已复制'), findsOneWidget);
    expect(_copiedTexts, <String>[mcpToken]);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('草案卡：已验证可确认、未验证置灰并显示原因文案', (tester) async {
    final env = await _prepareEnv(tester);
    final ids = await tester.runAsync(() async {
      final verified = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      await env.drafts.draftService.verifyDraft(verified.id);
      final unverified = await env.drafts.draftService.createDraft(
        _candidateWithUrl('https://example.test/two'),
      );
      await env.agent.refreshDrafts();
      return (verified.id, unverified.id);
    });
    final (verifiedId, unverifiedId) = ids!;

    await _pumpPanel(tester, env.agent);
    final listView = find.descendant(
      of: find.byType(AgentIntegrationPanel),
      matching: find.byType(ListView),
    );

    // 第一张卡：已验证 → 确认保存可用。
    final verifiedCard = find.byKey(ValueKey<String>('draft-card-$verifiedId'));
    await tester.dragUntilVisible(
      verifiedCard,
      listView,
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: verifiedCard, matching: find.text('候选源')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: verifiedCard, matching: find.text('已验证')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: verifiedCard, matching: find.text('新增/更新')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: verifiedCard, matching: find.text('✓ search')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: verifiedCard, matching: find.text('展开候选 JSON')),
      findsOneWidget,
    );
    final confirmButtons = find.descendant(
      of: verifiedCard,
      matching: find.widgetWithText(FilledButton, '确认保存'),
    );
    expect(tester.widget<FilledButton>(confirmButtons).onPressed, isNotNull);

    // 第二张卡：未验证 → 确认置灰并显示原因。
    final unverifiedCard = find.byKey(
      ValueKey<String>('draft-card-$unverifiedId'),
    );
    await tester.dragUntilVisible(
      unverifiedCard,
      listView,
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: unverifiedCard, matching: find.text('待调试')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: unverifiedCard, matching: find.text('请先完成调试验证')),
      findsOneWidget,
    );
    final disabledButton = find.descendant(
      of: unverifiedCard,
      matching: find.widgetWithText(FilledButton, '确认保存'),
    );
    expect(tester.widget<FilledButton>(disabledButton).onPressed, isNull);
  });

  testWidgets('确认保存：正式库存在同 URL 书源时先弹覆盖确认，确认后保存并刷新', (tester) async {
    final env = await _prepareEnv(tester);
    await tester.runAsync(() async {
      await env.repository.save(
        _candidateWithUrl(mcpVerifyCandidateUrl, name: '旧版源'),
      );
      final draft = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      await env.drafts.draftService.verifyDraft(draft.id);
      await env.agent.refreshDrafts();
    });

    await _pumpPanel(tester, env.agent);

    await tester.ensureVisible(find.widgetWithText(FilledButton, '确认保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '确认保存'));
    await tester.pumpAndSettle();
    expect(find.text('覆盖确认'), findsOneWidget);
    expect(
      find.text('已存在同名书源 旧版源（$mcpVerifyCandidateUrl），确认后将覆盖当前版本'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(FilledButton, '覆盖保存'));
    await _driveIo(
      tester,
      until: () =>
          env.agent.drafts.length == 1 &&
          env.agent.drafts.single.status.name == 'applied',
      snapshot: () =>
          'drafts=${env.agent.drafts.length}, '
          'status=${env.agent.drafts.isEmpty ? '-' : env.agent.drafts.single.status.name}',
    );

    final saved = await tester.runAsync(
      () => env.repository.getByUrl(mcpVerifyCandidateUrl),
    );
    expect(saved, isNotNull);
    expect(saved!.bookSourceName, '候选源');
    expect(env.agent.drafts.single.status.name, 'applied');
    expect(find.text('已保存书源 候选源'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('覆盖确认选择取消：不调用确认，草案保持已验证', (tester) async {
    final env = await _prepareEnv(tester);
    await tester.runAsync(() async {
      await env.repository.save(
        _candidateWithUrl(mcpVerifyCandidateUrl, name: '旧版源'),
      );
      final draft = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      await env.drafts.draftService.verifyDraft(draft.id);
      await env.agent.refreshDrafts();
    });

    await _pumpPanel(tester, env.agent);
    await tester.ensureVisible(find.widgetWithText(FilledButton, '确认保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '确认保存'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(TextButton, '取消').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '取消').last);
    await tester.pumpAndSettle();

    expect(env.agent.drafts.single.status.name, 'verified');
    final saved = await tester.runAsync(
      () => env.repository.getByUrl(mcpVerifyCandidateUrl),
    );
    expect(saved!.bookSourceName, '旧版源');
  });

  testWidgets('delete 草案：取消时二次确认并提示不影响书源库', (tester) async {
    final env = await _prepareEnv(tester);
    await tester.runAsync(() async {
      await env.repository.save(mcpVerifyCandidate());
      await env.drafts.draftService.createDeleteDraft(mcpVerifyCandidateUrl);
      await env.agent.refreshDrafts();
    });

    await _pumpPanel(tester, env.agent);

    expect(find.text('删除'), findsOneWidget);
    expect(find.text('确认保存'), findsOneWidget);

    await tester.ensureVisible(find.widgetWithText(TextButton, '取消草案'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '取消草案'));
    await tester.pumpAndSettle();
    expect(find.text('取消草案？'), findsOneWidget);
    expect(
      find.text('该草案将被丢弃；它尚未执行，取消不会影响书源库。'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(TextButton, '取消草案').last);
    await _driveIo(
      tester,
      until: () =>
          env.agent.drafts.isEmpty &&
          find.textContaining('暂无草案').evaluate().isNotEmpty,
      snapshot: () =>
          'drafts=${env.agent.drafts.length}, '
          'empty=${find.textContaining('暂无草案').evaluate().isNotEmpty}',
    );

    expect(env.agent.drafts, isEmpty);
    expect(
      find.text('暂无草案。让 dsh Agent 通过 MCP 创建或调试书源后，在此确认保存。'),
      findsOneWidget,
    );
    // 书源库未受影响。
    final stillThere = await tester.runAsync(
      () => env.repository.getByUrl(mcpVerifyCandidateUrl),
    );
    expect(stillThere, isNotNull);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('真实 AppRuntime + 适配器：默认关闭不监听，端点透传正确', (tester) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('legado_agent_runtime_'),
    ))!;
    final runtime = (await tester.runAsync(
      () => AppRuntime.create(dataDirectory: dir.path),
    ))!;
    // 关闭与清理放到 finally 里（真实异步区），避免在 FakeAsync 中等待真实 I/O。
    addTearDown(() async {
      try {
        await runtime.close();
      } catch (_) {}
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });
    final agent = AgentIntegrationController(
      host: ServiceHostAgentHost(runtime.host),
      credentials: runtime.credentials,
      draftService: runtime.draftService,
      repository: runtime.services.repository,
      storage: InMemoryReaderStorage(),
    );
    addTearDown(agent.dispose);
    await tester.runAsync(agent.init);

    try {
      expect(agent.enabled, isFalse);
      expect(runtime.host.isRunning, isFalse);
      expect(agent.mcpEndpoint, 'http://127.0.0.1:1236/mcp');
      expect(agent.debugWsEndpoint, 'ws://127.0.0.1:1235');
      expect(agent.mcpToken, runtime.credentials.current.mcpToken);
      expect(agent.wsToken, runtime.credentials.current.wsToken);
      expect(agent.drafts, isEmpty);
      expect(agent.pendingCount, 0);
    } finally {
      await tester.runAsync(() async {
        await runtime.close();
        if (await dir.exists()) await dir.delete(recursive: true);
      });
    }
  });

  testWidgets('打开面板自动刷新草案（无需手动 refresh）且入口徽标更新', (tester) async {
    final env = await _prepareEnv(tester);
    final id = (await tester.runAsync(() async {
      final d = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      return d.id;
    }))!;

    await _pumpShelf(tester, env, width: 500, height: 900);
    expect(env.agent.pendingCount, 0);
    expect(
      find.descendant(
        of: find.byType(AgentEntryButton),
        matching: find.text('1'),
      ),
      findsNothing,
    );

    // 面板由设置 / 助手等场景独立呈现；直接铺满渲染，进入即刷新草案。
    await _pumpPanel(tester, env.agent);
    await _driveIo(
      tester,
      until: () => env.agent.pendingCount == 1,
      snapshot: () => 'pendingCount=${env.agent.pendingCount}',
    );

    expect(env.agent.pendingCount, 1);
    final card = find.byKey(ValueKey<String>('draft-card-$id'));
    await _scrollToCard(tester, card);
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('候选源')), findsOneWidget);

    // 回到书架：入口徽标随待确认草案数更新。
    await _pumpShelf(tester, env, width: 500, height: 900);
    expect(
      find.descendant(
        of: find.byType(AgentEntryButton),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('面板刷新按钮：重新读取新增草案并更新列表', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpPanel(tester, env.agent);
    await _driveIo(
      tester,
      until: () => find.textContaining('暂无草案').evaluate().isNotEmpty,
      snapshot: () =>
          'empty=${find.textContaining('暂无草案').evaluate().isNotEmpty}',
    );
    expect(
      find.text('暂无草案。让 dsh Agent 通过 MCP 创建或调试书源后，在此确认保存。'),
      findsOneWidget,
    );

    final id = (await tester.runAsync(() async {
      final d = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      return d.id;
    }))!;
    // 未刷新前列表看不到新草案。
    final card = find.byKey(ValueKey<String>('draft-card-$id'));
    expect(card, findsNothing);

    final refresh = find.byTooltip('刷新草案');
    final refreshSize = tester.getSize(refresh);
    expect(refreshSize.width, greaterThanOrEqualTo(44));
    expect(refreshSize.height, greaterThanOrEqualTo(44));
    await tester.tap(refresh);
    await _driveIo(
      tester,
      until: () => env.agent.pendingCount == 1,
      snapshot: () => 'pendingCount=${env.agent.pendingCount}',
    );

    expect(env.agent.pendingCount, 1);
    await _scrollToCard(tester, card);
    expect(card, findsOneWidget);
  });

  testWidgets('应用从后台恢复（resumed）时刷新草案', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpShelf(tester, env, width: 500, height: 900);
    await tester.runAsync(() async {
      await env.drafts.draftService.createDraft(mcpVerifyCandidate());
    });
    expect(env.agent.pendingCount, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _driveIo(
      tester,
      until: () => env.agent.pendingCount == 1,
      snapshot: () => 'pendingCount=${env.agent.pendingCount}',
    );

    expect(env.agent.pendingCount, 1);
  });

  testWidgets('面板 SnackBar 反馈：复制令牌提示「已复制」', (
    tester,
  ) async {
    final env = await _prepareEnv(tester);
    await _pumpPanel(tester, env.agent);

    await tester.tap(find.text('复制').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('已复制'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('applied 草案：不显示取消/调试/确认保存', (tester) async {
    final env = await _prepareEnv(tester);
    final id = (await tester.runAsync(() async {
      final draft = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      await env.drafts.draftService.verifyDraft(draft.id);
      await env.agent.refreshDrafts();
      await env.agent.confirmDraft(env.agent.drafts.single);
      return draft.id;
    }))!;
    expect(env.agent.drafts.single.status.name, 'applied');

    await _pumpPanel(tester, env.agent);
    await _driveIo(tester);
    final card = find.byKey(ValueKey<String>('draft-card-$id'));
    await _scrollToCard(tester, card);

    expect(
      find.descendant(of: card, matching: find.text('已保存')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('取消草案')),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.widgetWithText(OutlinedButton, '调试')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: card,
        matching: find.widgetWithText(OutlinedButton, '重新调试'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: card,
        matching: find.widgetWithText(FilledButton, '确认保存'),
      ),
      findsNothing,
    );
  });

  testWidgets('delete 草案：显示调试入口，验证后确认成功提示「已删除书源」', (tester) async {
    final env = await _prepareEnv(tester);
    final id = (await tester.runAsync(() async {
      await env.repository.save(mcpVerifyCandidate());
      final d = await env.drafts.draftService.createDeleteDraft(
        mcpVerifyCandidateUrl,
      );
      return d.id;
    }))!;

    await _pumpPanel(tester, env.agent);
    await _driveIo(tester);
    final card = find.byKey(ValueKey<String>('draft-card-$id'));
    await _scrollToCard(tester, card);

    // delete 草案未验证也提供 [调试] 入口。
    final debugBtn = find.descendant(
      of: card,
      matching: find.widgetWithText(OutlinedButton, '调试'),
    );
    expect(debugBtn, findsOneWidget);
    await tester.ensureVisible(debugBtn);
    await tester.pumpAndSettle();
    await tester.tap(debugBtn);
    await _driveIo(
      tester,
      until: () => env.agent.lastSuccessMessage == '调试验证通过',
      snapshot: () =>
          'lastSuccessMessage=${env.agent.lastSuccessMessage}, '
          'actionError=${env.agent.actionError}',
    );
    expect(env.agent.lastSuccessMessage, '调试验证通过');

    final confirm = find.descendant(
      of: card,
      matching: find.widgetWithText(FilledButton, '确认保存'),
    );
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('删除确认'), findsOneWidget);
    expect(
      find.text('将删除书源 候选源（$mcpVerifyCandidateUrl），确认后不可恢复。'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, '确认删除'));
    await _driveIo(
      tester,
      until: () => find.textContaining('已删除书源').evaluate().isNotEmpty,
      snapshot: () =>
          'deleted=${find.textContaining('已删除书源').evaluate().isNotEmpty}, '
          'actionError=${env.agent.actionError}',
    );

    expect(env.agent.actionError, isNull);
    expect(find.text('已删除书源 候选源'), findsOneWidget);
    final gone = await tester.runAsync(
      () => env.repository.getByUrl(mcpVerifyCandidateUrl),
    );
    expect(gone, isNull);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('unverified 草案：[调试] 调用 verify 并变为已验证；failed/stale 显示 [重新调试]', (
    tester,
  ) async {
    final env = await _prepareEnv(tester);
    final id = (await tester.runAsync(() async {
      final d = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      return d.id;
    }))!;

    await _pumpPanel(tester, env.agent);
    await _driveIo(tester);
    final card = find.byKey(ValueKey<String>('draft-card-$id'));
    await _scrollToCard(tester, card);

    final debugBtn = find.descendant(
      of: card,
      matching: find.widgetWithText(OutlinedButton, '调试'),
    );
    expect(debugBtn, findsOneWidget);
    await tester.ensureVisible(debugBtn);
    await tester.pumpAndSettle();
    await tester.tap(debugBtn);
    await _driveIo(
      tester,
      until: () => env.agent.lastSuccessMessage == '调试验证通过',
      snapshot: () =>
          'lastSuccessMessage=${env.agent.lastSuccessMessage}, '
          'actionError=${env.agent.actionError}',
    );

    final verified = await tester.runAsync(() => env.drafts.draftService.get(id));
    expect(verified!.status, DraftStatus.verified);
    expect(env.agent.lastSuccessMessage, '调试验证通过');
    await _scrollToCard(tester, card);
    final confirm = find.descendant(
      of: card,
      matching: find.widgetWithText(FilledButton, '确认保存'),
    );
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    expect(
      find.descendant(of: card, matching: find.text('调试')),
      findsNothing,
    );
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('DraftCard 状态按钮：unverified 调试；failed/stale 重新调试；applied 无取消/无调试', (
    tester,
  ) async {
    final env = await _prepareEnv(tester);
    // 字段变更区块会拉高卡片：加大视口，保证按钮仍落在可点区域内。
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    var verifyCalls = 0;
    var cancelCalls = 0;
    var confirmCalls = 0;

    Future<void> pumpDraft(SourceDraft draft) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShelfTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: DraftCard(
                key: ValueKey<String>('card-${draft.status.name}-${draft.applied}'),
                controller: env.agent,
                draft: draft,
                onConfirm: () => confirmCalls++,
                onVerify: () => verifyCalls++,
                onCancel: () => cancelCalls++,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    // unverified：显示 [调试]，点击触发 onVerify。
    await pumpDraft(_fakeDraft(status: DraftStatus.unverified));
    final debug = find.widgetWithText(OutlinedButton, '调试');
    expect(debug, findsOneWidget);
    await tester.tap(debug);
    await tester.pump();
    expect(verifyCalls, 1);
    expect(
      find.widgetWithText(TextButton, '取消草案'),
      findsOneWidget,
    );

    // failed / stale：显示 [重新调试]。
    for (final status in [DraftStatus.failed, DraftStatus.stale]) {
      await pumpDraft(_fakeDraft(status: status, lastError: '连接失败'));
      final retry = find.widgetWithText(OutlinedButton, '重新调试');
      expect(retry, findsOneWidget, reason: status.name);
      expect(find.widgetWithText(OutlinedButton, '调试'), findsNothing);
      await tester.tap(retry);
      await tester.pump();
    }
    expect(verifyCalls, 3);

    // applied：不显示取消与调试，也不渲染确认保存（保留「已保存」徽章）。
    await pumpDraft(
      _fakeDraft(status: DraftStatus.applied, applied: true),
    );
    expect(find.text('取消草案'), findsNothing);
    expect(find.text('调试'), findsNothing);
    expect(find.text('重新调试'), findsNothing);
    expect(find.text('已保存'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '确认保存'), findsNothing);
    expect(cancelCalls, 0);
    expect(confirmCalls, 0);

    // delete 草案同样提供 [调试]。
    await pumpDraft(
      _fakeDraft(
        operation: DraftOperation.delete,
        status: DraftStatus.unverified,
      ),
    );
    expect(find.widgetWithText(OutlinedButton, '调试'), findsOneWidget);
    // 删除草案不展示字段变更 diff。
    expect(find.text('字段变更'), findsNothing);
  });

  testWidgets('DraftCard 字段变更：只显示变更字段，保留候选 JSON 展开入口', (
    tester,
  ) async {
    final env = await _prepareEnv(tester);
    await tester.runAsync(() => env.repository.save(_diffBaseline()));

    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildShelfTheme(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: DraftCard(
              key: const ValueKey<String>('draft-diff-card'),
              controller: env.agent,
              draft: _fakeDraft(),
              onConfirm: () {},
              onVerify: () {},
              onCancel: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 摘要行：新增 1（exploreUrl）/ 修改 2（bookSourceName、searchUrl）/ 删除 1（jsLib）。
    expect(find.text('字段变更'), findsOneWidget);
    expect(find.text('新增 1 / 修改 2 / 删除 1'), findsOneWidget);

    // 变更字段逐条出现。
    expect(find.textContaining('～ bookSourceName'), findsOneWidget);
    expect(find.textContaining('～ searchUrl'), findsOneWidget);
    expect(find.textContaining('＋ exploreUrl'), findsOneWidget);
    expect(find.textContaining('－ jsLib'), findsOneWidget);

    // 未变更字段不得出现在字段变更区块（候选 JSON 尚未展开）。
    expect(find.textContaining('ruleContent'), findsNothing);
    expect(find.textContaining('bookSourceType'), findsNothing);
    expect(find.textContaining('bookSourceUrl'), findsNothing);

    // 保留「展开候选 JSON」入口且仍可展开。
    expect(find.text('展开候选 JSON'), findsOneWidget);
    await tester.tap(find.text('展开候选 JSON'));
    await tester.pumpAndSettle();
    expect(find.text('收起候选 JSON'), findsOneWidget);
    expect(find.textContaining('"ruleContent"'), findsOneWidget);
  });

  testWidgets('轮换令牌成功后：回遮对应令牌并取消旧回遮计时器', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpPanel(tester, env.agent);

    final oldMcp = env.agent.mcpToken;
    await tester.tap(find.text('查看').first);
    await tester.pump();
    expect(find.text(oldMcp), findsOneWidget);

    await tester.tap(find.text('轮换').first);
    await tester.pumpAndSettle();
    expect(find.text('轮换 MCP Token？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '轮换'));
    await _driveIo(
      tester,
      until: () => env.agent.mcpToken != oldMcp,
      snapshot: () => 'mcpTokenChanged=${env.agent.mcpToken != oldMcp}',
    );

    expect(env.agent.mcpToken, isNot(oldMcp));
    expect(find.text(oldMcp), findsNothing);
    expect(find.text(env.agent.mcpToken), findsNothing);
    expect(find.text(kTokenMask), findsNWidgets(2));
    // 旧回遮计时器已取消：推进 5 秒仍保持遮蔽且无异常。
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text(kTokenMask), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('轮换成功但重启失败：错误提示优先于成功，且可重试', (tester) async {
    final env = await _prepareEnv(tester);
    await tester.runAsync(() => env.agent.setEnabled(true));
    env.host.throwOnStart = true;
    await _pumpPanel(tester, env.agent);

    await tester.tap(find.text('轮换').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '轮换'));
    await _driveIo(
      tester,
      until: () =>
          env.agent.lastSuccessMessage == '已轮换 MCP Token' &&
          env.agent.actionError != null,
      snapshot: () =>
          'lastSuccessMessage=${env.agent.lastSuccessMessage}, '
          'actionError=${env.agent.actionError}',
    );

    expect(env.agent.lastSuccessMessage, '已轮换 MCP Token');
    expect(env.agent.actionError, contains('重启本地服务失败'));
    expect(env.agent.actionError, contains('意外启动失败'));
    // 只显示错误 toast，不显示成功 toast。
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining('重启本地服务失败'),
      ),
      findsOneWidget,
    );
    expect(find.text('已轮换 MCP Token'), findsNothing);

    // 错误横幅上的关闭按钮点击区 ≥44。
    final closeErr = find.byTooltip('关闭提示');
    expect(tester.getSize(closeErr).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(closeErr).height, greaterThanOrEqualTo(44));

    // 服务未运行 → 横幅提供「重试」，恢复后错误清除。
    final retry = find.widgetWithText(TextButton, '重试');
    expect(retry, findsOneWidget);
    env.host.throwOnStart = false;
    await tester.tap(retry);
    await _driveIo(
      tester,
      until: () => env.agent.actionError == null && env.agent.mcpRunning,
      snapshot: () =>
          'actionError=${env.agent.actionError}, mcpRunning=${env.agent.mcpRunning}',
    );
    expect(env.agent.actionError, isNull);
    expect(env.agent.mcpRunning, isTrue);
    expect(find.byTooltip('关闭提示'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('读取书源库失败：设置 actionError 并中止确认，不弹覆盖确认', (
    tester,
  ) async {
    final env = await _prepareEnv(tester);
    final c = (await tester.runAsync(() async {
      final d = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      await env.drafts.draftService.verifyDraft(d.id);
      final controller = AgentIntegrationController(
        host: env.host,
        credentials: env.credentials,
        draftService: env.drafts.draftService,
        repository: _ThrowingRepository(),
        storage: InMemoryReaderStorage(),
      );
      await controller.refreshDrafts();
      return controller;
    }))!;
    addTearDown(c.dispose);

    await _pumpPanel(tester, c);
    await _driveIo(tester);
    final card = find.byKey(ValueKey<String>('draft-card-${c.drafts.single.id}'));
    await _scrollToCard(tester, card);

    final confirm = find.descendant(
      of: card,
      matching: find.widgetWithText(FilledButton, '确认保存'),
    );
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(find.text('覆盖确认'), findsNothing);
    expect(find.text('删除确认'), findsNothing);
    expect(c.actionError, contains('读取书源库失败'));
    expect(c.actionError, contains('磁盘读取失败'));
    expect(c.drafts.single.status, DraftStatus.verified);
    expect(c.drafts.single.applied, isFalse);
    // 点击处给出 SnackBar 反馈（局部 Scaffold，不被 modal 遮挡）。
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining('读取书源库失败'),
      ),
      findsOneWidget,
    );

    // 等 SnackBar 退场后，滚回顶部查看错误横幅并关闭。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.drag(_panelList(tester), const Offset(0, 1200));
    await tester.pumpAndSettle();
    expect(find.textContaining('读取书源库失败'), findsOneWidget);
    final closeErr = find.byTooltip('关闭提示');
    expect(tester.getSize(closeErr).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(closeErr).height, greaterThanOrEqualTo(44));
    await tester.tap(closeErr);
    await tester.pumpAndSettle();
    expect(c.actionError, isNull);
    expect(find.byTooltip('关闭提示'), findsNothing);
  });

  testWidgets('点击区与语义：状态点/入口按钮/面板按钮/侧栏块 ≥44 且语义标签正确', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final env = await _prepareEnv(tester);
    await _pumpShelf(tester, env, width: 800, height: 1000);

    final dot = find.byKey(const ValueKey<String>('agent-status-dot'));
    final dotSize = tester.getSize(dot);
    expect(dotSize.width, greaterThanOrEqualTo(44));
    expect(dotSize.height, greaterThanOrEqualTo(44));
    expect(tester.getSemantics(dot).label, contains('Agent 接入：已停止'));
    expect(tester.getSemantics(dot).label, isNot(contains('待确认')));

    final entrySize = tester.getSize(
      find.byKey(const ValueKey<String>('agent-entry-button')),
    );
    expect(entrySize.width, greaterThanOrEqualTo(44));
    expect(entrySize.height, greaterThanOrEqualTo(44));

    // 面板按钮（刷新 / 关闭）保持 ≥44 点击区：面板独立铺满渲染。
    await _pumpPanel(tester, env.agent);
    for (final tip in ['刷新草案', '关闭']) {
      final size = tester.getSize(find.byTooltip(tip));
      expect(size.width, greaterThanOrEqualTo(44), reason: tip);
      expect(size.height, greaterThanOrEqualTo(44), reason: tip);
    }

    // expanded 侧栏块最小高度 ≥44 且带按钮语义。
    await _pumpShelf(tester, env, width: 1200, height: 900);
    final tile = find.byKey(const ValueKey<String>('agent-sidebar-tile'));
    expect(tester.getSize(tile).height, greaterThanOrEqualTo(44));
    expect(tester.getSemantics(tile).label, contains('Agent 接入'));
    semantics.dispose();
  });

  testWidgets('徽标多位数：待确认 12 个草案显示「12」且不溢出、不压字', (tester) async {
    final env = await _prepareEnv(tester);
    await tester.runAsync(() async {
      for (var i = 0; i < 12; i++) {
        await env.drafts.draftService.createDraft(
          _candidateWithUrl('https://example.test/src-$i', name: '源$i'),
        );
      }
      await env.agent.refreshDrafts();
    });
    await _pumpShelf(tester, env, width: 500, height: 900);
    expect(tester.takeException(), isNull);
    expect(env.agent.pendingCount, 12);

    final badge = find.descendant(
      of: find.byType(AgentEntryButton),
      matching: find.text('12'),
    );
    expect(badge, findsOneWidget);
    final container = find.ancestor(
      of: badge,
      matching: find.byType(Container),
    ).first;
    final box = tester.getSize(container);
    expect(box.width, greaterThanOrEqualTo(box.height));
    expect(
      find.descendant(
        of: find.byType(AgentEntryButton),
        matching: find.text('Agent 接入'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('320px 宽 + textScale 2.0：面板冒烟不溢出', (tester) async {
    final env = await _prepareEnv(tester);
    await tester.runAsync(() async {
      await env.drafts.draftService.createDraft(
        _candidateWithUrl('https://example.test/very-long-url-for-layout-smoke'),
      );
      await env.agent.refreshDrafts();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildShelfTheme(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 700),
            textScaler: TextScaler.linear(2.0),
          ),
          child: Scaffold(
            backgroundColor: ShelfPalette.bgDeep,
            body: AgentIntegrationPanel(
              controller: env.agent,
              onClose: () {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await _driveIo(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消草案 / 删除确认对话框文案：去重且 name 为空回退 URL', (tester) async {
    Future<void> openDialog(Future<bool> Function(BuildContext) open) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShelfTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => unawaited(open(context)),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    // upsert 与 delete 统一文案：丢弃但尚未执行，不影响书源库。
    const cancelCopy = '该草案将被丢弃；它尚未执行，取消不会影响书源库。';
    for (final operation in [DraftOperation.upsert, DraftOperation.delete]) {
      await openDialog(
        (context) => showCancelDraftDialog(
          context,
          draft: _fakeDraft(operation: operation),
        ),
      );
      expect(find.text('取消草案？'), findsOneWidget);
      expect(find.text(cancelCopy), findsOneWidget);
      expect(find.text('该草案将被丢弃。'), findsNothing);
      await tester.tap(find.text('保留草案'));
      await tester.pumpAndSettle();
    }

    // 删除确认：name 为空时回退 URL。
    const url = 'https://example.test/no-name';
    await openDialog(
      (context) => showConfirmDeleteSourceDialog(
        context,
        name: '  ',
        url: url,
      ),
    );
    expect(find.text('删除确认'), findsOneWidget);
    expect(
      find.text('将删除书源 $url，确认后不可恢复。'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('连续两次 verify 成功：同文案也各提示一次 SnackBar', (tester) async {
    final env = await _prepareEnv(tester);
    final id = (await tester.runAsync(() async {
      final draft = await env.drafts.draftService.createDraft(
        mcpVerifyCandidate(),
      );
      await env.agent.refreshDrafts();
      return draft.id;
    }))!;

    await _pumpPanel(tester, env.agent);
    await _driveIo(tester);

    Future<void> verifyCard() async {
      final card = find.byKey(ValueKey<String>('draft-card-$id'));
      await _scrollToCard(tester, card);
      final debugBtn = find.descendant(
        of: card,
        matching: find.widgetWithText(OutlinedButton, '调试'),
      );
      await tester.ensureVisible(debugBtn);
      await tester.pumpAndSettle();
      await tester.tap(debugBtn);
      await _driveIo(
        tester,
        until: () => find
            .descendant(
              of: find.byType(SnackBar),
              matching: find.text('调试验证通过'),
            )
            .evaluate()
            .isNotEmpty,
        snapshot: () =>
            'lastSuccessMessage=${env.agent.lastSuccessMessage}, '
            'actionError=${env.agent.actionError}',
      );
    }

    final snack = find.descendant(
      of: find.byType(SnackBar),
      matching: find.text('调试验证通过'),
    );

    await verifyCard();
    expect(env.agent.lastSuccessMessage, '调试验证通过');
    expect(snack, findsOneWidget);

    // 等第一次 SnackBar 完全退场。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('调试验证通过'), findsNothing);

    // 同 URL 修订草案（revision+1）回到未验证，再验证一次同文案成功。
    //
    // 不能把这里的 createDraft/refreshDrafts 放进 tester.runAsync 的 await 里：
    // SourceDraftService 的串行链（_serialized）和 AtomicJsonStore 的写队列
    // （_queue）都是 .then 链，回调运行在注册时所在的 zone。第一次 verify 由
    // UI 点击在 FakeAsync zone 注册了后续队列回调，runAsync 的真实 zone 等不到
    // 它们（等待期间不会 pump FakeAsync），两个 zone 互等会死锁。改为在 fake
    // zone 发起、由 _driveIo 交替推进「真实 IO + pump 冲刷 fake 微任务」。
    var revised = false;
    Object? reviseError;
    unawaited(
      env.drafts.draftService
          .createDraft(mcpVerifyCandidate())
          .then((_) => env.agent.refreshDrafts())
          .then<void>(
            (_) => revised = true,
            onError: (Object error, StackTrace stackTrace) {
              reviseError = error;
              revised = true;
            },
          ),
    );
    await _driveIo(
      tester,
      until: () => revised,
      snapshot: () =>
          'revised=$revised, actionError=${env.agent.actionError}',
    );
    expect(
      reviseError,
      isNull,
      reason: '第二次 createDraft/refreshDrafts 失败：$reviseError',
    );
    await tester.pumpAndSettle();

    await verifyCard();
    expect(env.agent.lastSuccessMessage, '调试验证通过');
    expect(snack, findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('连续两次轮换：每次都有成功提示，reveal 保持隐藏', (tester) async {
    final env = await _prepareEnv(tester);
    await _pumpPanel(tester, env.agent);

    Future<void> rotate(String previousToken) async {
      await tester.tap(find.text('轮换').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '轮换'));
      await _driveIo(
        tester,
        until: () => env.agent.mcpToken != previousToken,
        snapshot: () =>
            'mcpTokenChanged=${env.agent.mcpToken != previousToken}',
      );
    }

    final toast = find.descendant(
      of: find.byType(SnackBar),
      matching: find.text('已轮换 MCP Token'),
    );

    // 第一次：先明文查看，轮换后回遮并提示。
    await tester.tap(find.text('查看').first);
    await tester.pump();
    final firstToken = env.agent.mcpToken;
    expect(find.text(firstToken), findsOneWidget);
    await rotate(firstToken);
    expect(env.agent.mcpToken, isNot(firstToken));
    expect(find.text(kTokenMask), findsNWidgets(2));
    expect(toast, findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('已轮换 MCP Token'), findsNothing);

    // 第二次：再次明文查看，轮换后同样提示且回遮。
    await tester.tap(find.text('查看').first);
    await tester.pump();
    final secondToken = env.agent.mcpToken;
    expect(find.text(secondToken), findsOneWidget);
    await rotate(secondToken);
    expect(env.agent.mcpToken, isNot(secondToken));
    expect(find.text(env.agent.mcpToken), findsNothing);
    expect(find.text(kTokenMask), findsNWidgets(2));
    expect(toast, findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('未初始化时模式选择禁用且不可切换', (tester) async {
    final env = await _prepareEnv(tester);
    final raw = AgentIntegrationController(
      host: env.host,
      credentials: env.credentials,
      draftService: env.drafts.draftService,
      repository: env.repository,
      storage: InMemoryReaderStorage(),
    );
    addTearDown(raw.dispose);
    expect(raw.initialized, isFalse);

    await _pumpPanel(tester, raw);
    await tester.pumpAndSettle();

    final selector = tester.widget<SegmentedButton<AgentMode>>(
      find.byType(SegmentedButton<AgentMode>),
    );
    expect(selector.selected, <AgentMode>{AgentMode.off});
    expect(selector.onSelectionChanged, isNull);
    expect(raw.enabled, isFalse);
    expect(raw.initialized, isFalse);
  });

  group('内嵌 dsh 模式面板（真实控制器 + fake 端口宿主/运行时）', () {
    testWidgets('实点分段按钮：关闭 → 内嵌 dsh → 外接 dsh → 关闭，宿主调用与状态对应', (tester) async {
      final env = await _buildEmbeddedEnv(tester, initialApiKey: 'sk-1');
      final controller = env.controller;
      await _pumpPanel(tester, controller);

      expect(controller.mode, AgentMode.off);
      expect(find.byKey(const ValueKey<String>('embedded-state-label')), findsNothing);

      await _tapSegment(tester, '内嵌 dsh');
      await _driveIo(
        tester,
        until: () => controller.mode == AgentMode.embedded && !controller.busy,
        snapshot: () =>
            'mode=${controller.mode.name} busy=${controller.busy} '
            'error=${controller.embeddedError}',
      );

      expect(controller.embeddedReady, isTrue);
      expect(env.inners, hasLength(1));
      expect(env.inners.single.calls, contains('start'));
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey<String>('embedded-state-label')),
            )
            .data,
        AgentChatController.hostStateLabel(AgentHostState.ready),
      );
      expect(
        find.byKey(const ValueKey<String>('embedded-error-text')),
        findsNothing,
      );

      await _tapSegment(tester, '外接 dsh');
      await _driveIo(
        tester,
        until: () => controller.mode == AgentMode.external && !controller.busy,
        snapshot: () => 'mode=${controller.mode.name} busy=${controller.busy}',
      );

      expect(controller.embeddedReady, isFalse);
      expect(controller.embeddedHostState, AgentHostState.stopped);
      expect(env.inners.single.calls, contains('close'));
      expect(find.byKey(const ValueKey<String>('embedded-state-label')), findsNothing);
      expect(env.host.mcpRunning, isTrue);
      expect(env.host.calls, contains('start'));

      await _tapSegment(tester, '关闭');
      await _driveIo(
        tester,
        until: () => controller.mode == AgentMode.off && !controller.busy,
        snapshot: () => 'mode=${controller.mode.name} busy=${controller.busy}',
      );

      expect(env.host.mcpRunning, isFalse);
      expect(env.host.calls, contains('stop'));
      expect(controller.enabled, isFalse);
      expect(find.byKey(const ValueKey<String>('embedded-state-label')), findsNothing);
    });

    testWidgets('运行时安装中显示进度条与文案，完成后自动就绪并收起进度', (tester) async {
      final env = await _buildEmbeddedEnv(tester);
      final release = Completer<void>();
      env.locator.result = null;
      env.installer.onInstall = (manifest, onProgress) async {
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.downloading,
            receivedBytes: 50,
            totalBytes: 100,
            message: '下载 dsh 运行时…',
          ),
        );
        await release.future;
      };
      await _pumpPanel(tester, env.controller);

      await _tapSegment(tester, '内嵌 dsh');
      // 首装必须用户确认：切到内嵌只读检查安装条件，不触发下载。
      await _driveIo(
        tester,
        until: () => env.controller.installNeedsConfirmation,
        snapshot: () =>
            'needsConfirm=${env.controller.installNeedsConfirmation} '
            'installCalls=${env.installer.installCalls}',
      );
      expect(env.installer.installCalls, 0);

      // 面板内安装卡：点「下载并安装」并在确认对话框接受后才开始下载。
      final confirmButton = find.byKey(
        const ValueKey<String>('dsh-install-confirm-button'),
      );
      expect(confirmButton, findsOneWidget);
      await tester.ensureVisible(confirmButton);
      await tester.pumpAndSettle();
      await tester.tap(confirmButton);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('dsh-install-confirm-dialog')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('dsh-install-accept-button')),
      );
      await tester.pump();
      await _driveIo(
        tester,
        until: () =>
            env.installer.installCalls > 0 &&
            env.controller.runtimeInstallProgress != null,
        snapshot: () =>
            'installCalls=${env.installer.installCalls} '
            'progress=${env.controller.runtimeInstallProgress?.phase}',
      );

      final progress = find.byKey(
        const ValueKey<String>('embedded-install-progress'),
      );
      expect(progress, findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(progress).value, 0.5);
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey<String>('embedded-install-progress-text'),
              ),
            )
            .data,
        '下载 dsh 运行时… · 50% · 已下载 50 B / 100 B',
      );
      expect(env.controller.embeddedReady, isFalse);
      expect(env.inners, isEmpty);

      // 安装完成：再次定位到运行时并启动内嵌宿主。
      env.locator.result = _panelResolvedRuntime;
      await tester.runAsync(() async {
        release.complete();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await _driveIo(
        tester,
        until: () => env.controller.embeddedReady && !env.controller.busy,
        snapshot: () =>
            'ready=${env.controller.embeddedReady} '
            'error=${env.controller.embeddedError}',
      );

      expect(find.byKey(const ValueKey<String>('embedded-install-progress')), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('embedded-install-progress-text')),
        findsNothing,
      );
      expect(env.inners, hasLength(1));
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey<String>('embedded-state-label')),
            )
            .data,
        AgentChatController.hostStateLabel(AgentHostState.ready),
      );
    });

    testWidgets('定位运行时失败：面板显示脱敏错误与重试，点重试后恢复就绪', (tester) async {
      final env = await _buildEmbeddedEnv(tester);
      env.locator.error = AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        '未找到 dsh 运行时',
      );
      await _pumpPanel(tester, env.controller);

      await _tapSegment(tester, '内嵌 dsh');
      await _driveIo(
        tester,
        until: () => env.controller.embeddedError != null && !env.controller.busy,
        snapshot: () =>
            'mode=${env.controller.mode.name} '
            'busy=${env.controller.busy} '
            'error=${env.controller.embeddedError}',
      );

      expect(env.controller.mode, AgentMode.embedded, reason: '失败后保留内嵌模式以便重试');
      expect(env.controller.embeddedReady, isFalse);
      expect(env.inners, isEmpty);
      final errorText = find.byKey(
        const ValueKey<String>('embedded-error-text'),
      );
      expect(errorText, findsOneWidget);
      expect(tester.widget<Text>(errorText).data, contains('未找到 dsh 运行时'));
      final retry = find.byKey(const ValueKey<String>('embedded-retry'));
      expect(retry, findsOneWidget);

      env.locator.error = null;
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await _driveIo(
        tester,
        until: () => env.controller.embeddedReady && !env.controller.busy,
        snapshot: () =>
            'ready=${env.controller.embeddedReady} '
            'error=${env.controller.embeddedError}',
      );

      expect(find.byKey(const ValueKey<String>('embedded-error-text')), findsNothing);
      expect(env.inners, hasLength(1));
      expect(env.locator.calls, 2);
      expect(env.controller.embeddedError, isNull);
    });
  });
}
