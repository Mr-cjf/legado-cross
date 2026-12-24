// 只读验证（不修改任何源码）：手机首次配对、运行时检查/升级与回退界面在
// 320×640 / 360×760 窄屏、2.0 系统字号与软键盘下的实际渲染、可读性与可触达性。
//
// 全部为离线 widget 测试：不监听端口、不访问用户数据、不联网、不发起模型。
//
// 2.0 系统字号会放大所有文字；每个界面在滚动到位的状态下运行（任何 RenderFlex /
// RenderParagraph 溢出等 FlutterError 都会让 testWidgets 直接失败），长版本
// 串与长说明不被截断（RenderParagraph.didExceedMaxLines == false），按钮可滚动
// 触达且点击区不小于 44 逻辑像素，配对码在输入框内被遮蔽且错误信息不回显。

import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/agent_integration_panel.dart';
import 'package:legado_cross/features/reader/presentation/dsh_runtime_update_section.dart';
import 'package:legado_cross/features/reader/presentation/mobile_companion_section.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/mcp/mcp_test_support.dart';

// ---- 界面定位常量（与 mobile_companion_section / dsh_runtime_update_section 对应）----

const ValueKey<String> _dialogKey = ValueKey<String>('mobile-companion-dialog');
const ValueKey<String> _fieldKey = ValueKey<String>(
  'mobile-companion-pairing-code-field',
);
const ValueKey<String> _pairKey = ValueKey<String>(
  'mobile-companion-pair-button',
);
const ValueKey<String> _unpairKey = ValueKey<String>(
  'mobile-companion-unpair-button',
);
const ValueKey<String> _closeKey = ValueKey<String>(
  'mobile-companion-close-button',
);
const ValueKey<String> _errorKey = ValueKey<String>('mobile-companion-error');
const ValueKey<String> _companionStatusKey = ValueKey<String>(
  'mobile-companion-status',
);
const ValueKey<String> _entryKey = ValueKey<String>('mobile-companion-entry');
const ValueKey<String> _entryStatusKey = ValueKey<String>(
  'mobile-companion-entry-status',
);
const ValueKey<String> _openCompanionKey = ValueKey<String>(
  'mobile-companion-open-button',
);

const ValueKey<String> _channelKey = ValueKey<String>('agent-mode-selector');
const ValueKey<String> _openPanelKey = ValueKey<String>('open-agent-panel');
const ValueKey<String> _openCompanionHostKey = ValueKey<String>(
  'open-companion',
);

const ValueKey<String> _runtimeSectionKey = ValueKey<String>(
  'dsh-runtime-section',
);
const ValueKey<String> _runtimeStatusKey = ValueKey<String>(
  'dsh-runtime-status-label',
);
const ValueKey<String> _currentVersionKey = ValueKey<String>(
  'dsh-runtime-current-version',
);
const ValueKey<String> _baselineVersionKey = ValueKey<String>(
  'dsh-runtime-baseline-version',
);
const ValueKey<String> _availableVersionKey = ValueKey<String>(
  'dsh-runtime-available-version',
);
const ValueKey<String> _messageKey = ValueKey<String>('dsh-runtime-message');
const ValueKey<String> _checkKey = ValueKey<String>('dsh-runtime-check-button');
const ValueKey<String> _applyKey = ValueKey<String>('dsh-runtime-apply-button');
const ValueKey<String> _rollbackKey = ValueKey<String>(
  'dsh-runtime-rollback-button',
);
const ValueKey<String> _policyManualKey = ValueKey<String>(
  'dsh-runtime-policy-manual',
);

// ---- 长内容夹具（版本串与说明均明显超过窄屏一行宽度）----

const String _currentVersion =
    '0.3.0+mobile.android.arm64-v8a.build.1766450000.9f3a2b7c';
const String _baselineVersion =
    '0.3.0+mobile.baseline.2026-12-20.1766190000.abcdef01';
const String _availableVersion =
    '0.4.0+mobile.android.arm64-v8a.build.1766450000.9f3a2b7c';
const String _longMessage =
    '发现新版本 0.4.0：更新包包含 116 个文件与 3 个原生依赖，下载约 89 MB；'
    '切换会在内嵌 dsh 空闲时进行。若下载中断，会自动从断点继续并校验 sha256；'
    '校验失败会保留当前版本并在此处给出说明，不会中断你正在阅读的内容。';
const int _downloadBytes = 89 * 1024 * 1024;

const Size _smallPhone = Size(320, 640);
const Size _largePhone = Size(360, 760);
const double _smallerKeyboard = 240;
const double _largerKeyboard = 300;

// ---- fake 宿主 / fake 手机后端（不监听端口、不产生真实 I/O）----

/// 不监听端口的 fake 宿主（与 agent_integration_panel_test 同构）。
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
    mcpRunning = true;
    debugWsRunning = true;
    mcpError = null;
    debugWsError = null;
  }

  @override
  Future<void> stop() async {
    mcpRunning = false;
    debugWsRunning = false;
  }

  @override
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  }) {
    if (mcpRunning || debugWsRunning) {
      throw StateError('本地服务运行中，不能更新配置');
    }
    if (mcpConfig != null) this.mcpConfig = mcpConfig;
    if (debugWsConfig != null) this.debugWsConfig = debugWsConfig;
  }
}

/// 纯内存手机伴侣后端：记录配对尝试，可注入失败，不产生任何网络访问。
class _FakeMobileBackend implements MobileRuntimeBackend {
  bool paired = false;
  final List<String> pairCalls = <String>[];
  final List<String> badCalls = <String>[];
  Object? pairError;

  @override
  bool get isMobile => true;

  @override
  Future<bool> isPaired() async => paired;

  @override
  Future<void> pair(String pairingCode) async {
    pairCalls.add(pairingCode);
    final error = pairError;
    if (error != null) {
      badCalls.add(pairingCode);
      throw error;
    }
    paired = true;
  }

  @override
  Future<void> unpair() async {
    paired = false;
  }

  @override
  Future<ResolvedRuntime?> locate() async => null;

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async => null;

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    throw UnimplementedError('本测试不触发下载/解压。');
  }

  @override
  Future<void> activate(ResolvedRuntime candidate) async {}

  @override
  Future<ResolvedRuntime?> previous() async => null;

  @override
  Future<ResolvedRuntime?> rollback() async => null;
}

/// 测试环境（真实临时目录上的凭据/草案存储 + 假宿主 + 手机后端）。
class _Env {
  _Env({
    required this.drafts,
    required this.credentials,
    required this.host,
    required this.agent,
    required this.mobile,
  });

  final McpDraftTestHarness drafts;
  final AgentCredentialsStore credentials;
  final _FakeHost host;
  final AgentIntegrationController agent;
  final _FakeMobileBackend mobile;

  /// 与 agent_integration_panel_test 相同的同步释放方式：不 await store 的
  /// close()（它们等待 fake-zone 写队列，在收尾阶段会挂起）。
  void dispose() {
    agent.dispose();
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
  final mobile = _FakeMobileBackend();
  final agent = AgentIntegrationController(
    host: host,
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: InMemoryReaderStorage(),
    runtimeLocator: mobile,
  );
  await agent.init();
  return _Env(
    drafts: drafts,
    credentials: credentials,
    host: host,
    agent: agent,
    mobile: mobile,
  );
}

/// 在真实异步环境里准备环境（testWidgets 默认 FakeAsync 无法完成真实文件 I/O）。
Future<_Env> _prepareEnv(WidgetTester tester) async {
  final env = (await tester.runAsync(_buildEnv))!;
  addTearDown(env.dispose);
  return env;
}

/// 让 UI 回调里触发的真实文件 I/O 逐跳推进直至条件成立，再结算界面。
Future<void> _driveIo(
  WidgetTester tester, {
  required bool Function() until,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 3)),
    );
    await tester.pump(const Duration(milliseconds: 10));
    if (until()) break;
    if (DateTime.now().isAfter(deadline)) {
      fail('_driveIo 等待条件超时（${timeout.inMilliseconds}ms）');
    }
  }
  await tester.pump(const Duration(milliseconds: 400));
}

// ---- 视图 / 滚动 / 断言工具 ----

/// 设置逻辑屏幕尺寸与（可选）软键盘高度；结束后恢复测试视图默认值。
void _configureView(WidgetTester tester, Size size, {double keyboard = 0}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.view.viewInsets = keyboard == 0
      ? const FakeViewPadding()
      : FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
}

/// 把目标滚入视口（对齐滚动视口顶部）。
///
/// 目标在懒加载列表中尚未构建时，先在 [list] 内向下滚动；随后用
/// [WidgetTester.ensureVisible] 让外层滚动容器（Dialog 的 SingleChildScrollView
/// 或 Section 的 SingleChildScrollView）把它移到视口内。
Future<void> _reveal(WidgetTester tester, Finder target, {Finder? list}) async {
  if (list != null && target.evaluate().isEmpty) {
    final scrollable = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(target, 120, scrollable: scrollable);
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

const double _edge = 0.01;

/// 断言目标（唯一）完整落在屏内，可选扣除软键盘占据的底部区域与最小点击高度。
void _expectOnScreen(
  WidgetTester tester,
  Finder target,
  Size screen, {
  double bottomInset = 0,
  bool requireMinTapHeight = false,
  String? reason,
}) {
  expect(target, findsOneWidget, reason: reason);
  final rect = tester.getRect(target);
  final label = reason ?? target.toString();
  expect(
    rect.left,
    greaterThanOrEqualTo(-_edge),
    reason: '$label 左侧溢出屏幕：$rect',
  );
  expect(
    rect.right,
    lessThanOrEqualTo(screen.width + _edge),
    reason: '$label 右侧溢出屏幕：$rect（屏宽 ${screen.width}）',
  );
  expect(rect.top, greaterThanOrEqualTo(-_edge), reason: '$label 顶部溢出屏幕：$rect');
  expect(
    rect.bottom,
    lessThanOrEqualTo(screen.height - bottomInset + _edge),
    reason:
        '$label 底部被遮挡或溢出：$rect'
        '（屏高 ${screen.height}，底部占用 $bottomInset）',
  );
  if (requireMinTapHeight) {
    expect(
      rect.height,
      greaterThanOrEqualTo(44 - _edge),
      reason: '$label 点击区高度不足 44：$rect',
    );
  }
}

/// 所有 RichText 的纯文本（只取 RenderParagraph 文本，不包含 EditableText 的
/// controller 明文，因此用于断言"配对码没有出现在可见文本里"）。
List<String> _allText(WidgetTester tester) => tester
    .widgetList<RichText>(find.byType(RichText))
    .map((widget) => widget.text.toPlainText())
    .toList(growable: false);

/// [scope] 内所有 RichText 的纯文本，按行拼接。
String _textOf(WidgetTester tester, Finder scope) => tester
    .widgetList<RichText>(
      find.descendant(of: scope, matching: find.byType(RichText)),
    )
    .map((widget) => widget.text.toPlainText())
    .join('\n');

/// 统一主题 + 2.0 系统字号。
Widget _buildApp({required Widget home}) => MaterialApp(
  theme: buildShelfTheme(),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: const TextScaler.linear(2.0)),
    child: child!,
  ),
  home: home,
);

/// 列表内省：AgentIntegrationPanel 的列表滚动容器。
Finder _panelList() => find.descendant(
  of: find.byType(AgentIntegrationPanel),
  matching: find.byType(ListView),
);

/// 直接打开手机伴侣对话框的壳（A 组用）。
class _CompanionHost extends StatefulWidget {
  const _CompanionHost({
    required this.notifier,
    required this.isPaired,
    required this.isBusy,
    required this.onPair,
    required this.onUnpair,
  });

  final ValueNotifier<int> notifier;
  final bool Function() isPaired;
  final bool Function() isBusy;
  final Future<String?> Function(String code) onPair;
  final Future<String?> Function() onUnpair;

  @override
  State<_CompanionHost> createState() => _CompanionHostState();
}

class _CompanionHostState extends State<_CompanionHost> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ShelfPalette.bgDeep,
      body: Center(
        child: TextButton(
          key: _openCompanionHostKey,
          onPressed: () => unawaited(
            showMobileCompanionDialog(
              context,
              listenable: widget.notifier,
              isPaired: widget.isPaired,
              isBusy: widget.isBusy,
              onPair: (code) async {
                final error = await widget.onPair(code);
                widget.notifier.value++;
                return error;
              },
              onUnpair: () async {
                final error = await widget.onUnpair();
                widget.notifier.value++;
                return error;
              },
            ),
          ),
          child: const Text('打开本机伴侣'),
        ),
      ),
    );
  }
}

/// 打开 Agent 设置面板的壳（B 组用，等价于生产环境 compact 入口）。
Widget _panelHarness(AgentIntegrationController controller) => _buildApp(
  home: Builder(
    builder: (context) => Scaffold(
      backgroundColor: ShelfPalette.bgDeep,
      body: Center(
        child: TextButton(
          key: _openPanelKey,
          onPressed: () => unawaited(
            showAgentIntegrationPanel(
              context,
              controller: controller,
              formFactor: ReaderFormFactor.compact,
            ),
          ),
          child: const Text('打开 Agent 面板'),
        ),
      ),
    ),
  ),
);

/// 单独挂载运行时更新区块的壳（C 组用）。
Widget _sectionHarness(Widget section) => _buildApp(
  home: Scaffold(
    backgroundColor: ShelfPalette.bgDeep,
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: section,
    ),
  ),
);

void main() {
  // ===========================================================================
  // A 组：手机首次配对对话框（直接挂载，验证窄屏 + 大字 + 软键盘下的配对流程）
  // ===========================================================================

  testWidgets('A1 320×640 + 2.0 字号 + 软键盘 260：对话框完整可滚动、配对码遮蔽、按钮点击区 ≥ 44', (
    tester,
  ) async {
    _configureView(tester, _smallPhone, keyboard: 260);
    const code = 'LD1-TEST-0001';
    final notifier = ValueNotifier<int>(0);
    addTearDown(notifier.dispose);
    var paired = false;
    final codes = <String>[];

    await tester.pumpWidget(
      _buildApp(
        home: _CompanionHost(
          notifier: notifier,
          isPaired: () => paired,
          isBusy: () => false,
          onPair: (value) async {
            codes.add(value);
            paired = true;
            return null;
          },
          onUnpair: () async {
            paired = false;
            return null;
          },
        ),
      ),
    );
    await tester.tap(find.byKey(_openCompanionHostKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_dialogKey), findsOneWidget);
    expect(_textOf(tester, find.byKey(_companionStatusKey)), contains('未配对'));

    // 对话框表面整体位于软键盘上方（AnimatedPadding 已响应 viewInsets）。
    final surface = find
        .descendant(of: find.byKey(_dialogKey), matching: find.byType(Material))
        .first;
    final surfaceRect = tester.getRect(surface);
    expect(surfaceRect.top, greaterThanOrEqualTo(0));
    expect(surfaceRect.bottom, lessThanOrEqualTo(640 - 260 + _edge));
    expect(surfaceRect.left, greaterThanOrEqualTo(0));
    expect(surfaceRect.right, lessThanOrEqualTo(320 + _edge));

    // 输入框、配对按钮、关闭按钮依次可滚动触达，并完整落在键盘上方。
    final field = find.byKey(_fieldKey);
    await _reveal(tester, field);
    _expectOnScreen(
      tester,
      field,
      _smallPhone,
      bottomInset: 260,
      reason: '320×640 配对码输入框',
    );

    final pairButton = find.byKey(_pairKey);
    await _reveal(tester, pairButton);
    _expectOnScreen(
      tester,
      pairButton,
      _smallPhone,
      bottomInset: 260,
      requireMinTapHeight: true,
      reason: '320×640 配对按钮',
    );

    final closeButton = find.byKey(_closeKey);
    await _reveal(tester, closeButton);
    _expectOnScreen(
      tester,
      closeButton,
      _smallPhone,
      bottomInset: 260,
      requireMinTapHeight: true,
      reason: '320×640 关闭按钮',
    );

    // 输入配对码：输入框必须遮蔽，且可见文本中不出现配对码。
    await _reveal(tester, field);
    await tester.enterText(field, code);
    await tester.pump();
    final editable = tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    expect(editable.obscureText, isTrue);
    expect(editable.enableSuggestions, isFalse);
    expect(editable.autocorrect, isFalse);
    expect(editable.controller.text, code);
    final visibleWhileTyping = _allText(tester).join('\n');
    expect(visibleWhileTyping.contains(code), isFalse);
    expect(visibleWhileTyping.contains('9F3A'), isFalse);

    // 点击配对：成功 → 已配对视图；输入框清空且没有错误回显。
    await _reveal(tester, pairButton);
    await tester.tap(pairButton);
    await tester.pumpAndSettle();
    expect(codes, <String>[code]);
    expect(paired, isTrue);
    expect(notifier.value, greaterThan(0));
    expect(find.byKey(_errorKey), findsNothing);
    final afterPairText = _allText(tester).join('\n');
    expect(afterPairText.contains(code), isFalse);
    expect(afterPairText.contains('9F3A'), isFalse);

    final unpairButton = find.byKey(_unpairKey);
    await _reveal(tester, unpairButton);
    _expectOnScreen(
      tester,
      unpairButton,
      _smallPhone,
      bottomInset: 260,
      requireMinTapHeight: true,
      reason: '320×640 解除绑定按钮',
    );
    await _reveal(tester, closeButton);
    _expectOnScreen(
      tester,
      closeButton,
      _smallPhone,
      bottomInset: 260,
      requireMinTapHeight: true,
      reason: '320×640 关闭按钮（已配对视图）',
    );

    // 收起键盘后点关闭：对话框退出，期间无溢出。
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    await _reveal(tester, closeButton);
    await tester.tap(closeButton);
    await tester.pumpAndSettle();
    expect(find.byKey(_dialogKey), findsNothing);
  });

  testWidgets('A2 360×760 + 2.0 字号 + 软键盘 300：空码提示与失败信息完整可读、敏感情报被脱敏', (
    tester,
  ) async {
    _configureView(tester, _largePhone, keyboard: 300);
    const typed = '  LD1-9F3A-7B2C  ';
    const normalized = 'LD1-9F3A-7B2C';
    const failure = '配对失败：AgentHostException(invalidArgument): bad code=***';
    final notifier = ValueNotifier<int>(0);
    addTearDown(notifier.dispose);
    final codes = <String>[];

    await tester.pumpWidget(
      _buildApp(
        home: _CompanionHost(
          notifier: notifier,
          isPaired: () => false,
          isBusy: () => false,
          onPair: (value) async {
            codes.add(value);
            return failure;
          },
          onUnpair: () async => null,
        ),
      ),
    );
    await tester.tap(find.byKey(_openCompanionHostKey));
    await tester.pumpAndSettle();

    final surface = find
        .descendant(of: find.byKey(_dialogKey), matching: find.byType(Material))
        .first;
    final surfaceRect = tester.getRect(surface);
    expect(surfaceRect.bottom, lessThanOrEqualTo(760 - 300 + _edge));

    // 直接点配对（空码）：只显示空码提示，不调用 onPair。
    final pairButton = find.byKey(_pairKey);
    await _reveal(tester, pairButton);
    await tester.tap(pairButton);
    await tester.pumpAndSettle();
    expect(codes, isEmpty);
    final errorBox = find.byKey(_errorKey);
    expect(errorBox, findsOneWidget);
    expect(_textOf(tester, errorBox), '请输入配对码');
    await _reveal(tester, errorBox);
    _expectOnScreen(
      tester,
      errorBox,
      _largePhone,
      bottomInset: 300,
      reason: '360×760 空码提示',
    );

    // 输入带空白与连字符的配对码后提交失败：错误信息脱敏、不回显配对码。
    final field = find.byKey(_fieldKey);
    await _reveal(tester, field);
    await tester.enterText(field, typed);
    await tester.pump();
    expect(_allText(tester).join('\n').contains('9F3A'), isFalse);
    await _reveal(tester, pairButton);
    await tester.tap(pairButton);
    await tester.pumpAndSettle();
    expect(codes, <String>[normalized]);
    expect(find.byKey(_dialogKey), findsOneWidget);

    final errorText = _textOf(tester, errorBox);
    expect(errorText, failure);
    expect(errorText.contains('***'), isTrue);
    expect(errorText.contains('9F3A'), isFalse);
    expect(errorText.contains(normalized), isFalse);
    expect(errorText.contains('LD1'), isFalse);

    final allVisible = _allText(tester).join('\n');
    expect(allVisible.contains(normalized), isFalse);
    expect(allVisible.contains('9F3A'), isFalse);
    expect(find.textContaining('9F3A', findRichText: true), findsNothing);
    expect(find.textContaining('LD1-9F3A', findRichText: true), findsNothing);

    // 输入框在失败后清空。
    final editable = tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    expect(editable.controller.text, isEmpty);

    // 失败信息完整落在键盘上方，仍可再次滚动到按钮与关闭。
    await _reveal(tester, errorBox);
    _expectOnScreen(
      tester,
      errorBox,
      _largePhone,
      bottomInset: 300,
      reason: '360×760 失败信息',
    );
    await _reveal(tester, pairButton);
    _expectOnScreen(
      tester,
      pairButton,
      _largePhone,
      bottomInset: 300,
      requireMinTapHeight: true,
      reason: '360×760 重试配对按钮',
    );
    await _reveal(tester, find.byKey(_closeKey));
    _expectOnScreen(
      tester,
      find.byKey(_closeKey),
      _largePhone,
      bottomInset: 300,
      requireMinTapHeight: true,
      reason: '360×760 关闭按钮',
    );
  });

  // ===========================================================================
  // B 组：Agent 设置面板 compact 底部弹层端到端（入口 → 配对失败 → 重试成功 → 收键盘关闭）
  // ===========================================================================

  const panelCases = <(Size, double)>[
    (_smallPhone, _smallerKeyboard),
    (_largePhone, _largerKeyboard),
  ];

  for (final (size, keyboard) in panelCases) {
    final label = '${size.width.toInt()}×${size.height.toInt()}';
    testWidgets(
      'B 手机面板 $label + 2.0 字号 + 软键盘 ${keyboard.toInt()}：首次配对失败重试成功，配对码不回显且可关闭',
      (tester) async {
        final env = await _prepareEnv(tester);
        _configureView(tester, size, keyboard: keyboard);
        const badCode = 'LD1-WRONG-9F3A';
        const goodCode = 'LD1-GOOD-7B2C';
        env.mobile.pairError = AgentHostException(
          AgentHostErrorCode.invalidArgument,
          'bad code $badCode',
        );

        await tester.pumpWidget(_panelHarness(env.agent));
        await tester.pump();
        await tester.tap(find.byKey(_openPanelKey));
        await _driveIo(
          tester,
          until: () => find.byKey(_channelKey).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(_channelKey), findsOneWidget);

        // 回到顶部找到手机伴侣入口，滚动触达并检查状态。
        final list = _panelList();
        await _reveal(tester, find.byKey(_entryStatusKey), list: list);
        expect(
          _textOf(tester, find.byKey(_entryKey)),
          contains('未配对'),
          reason: '$label 初始状态应显示未配对',
        );
        final openButton = find.byKey(_openCompanionKey);
        await _reveal(tester, openButton, list: list);
        _expectOnScreen(
          tester,
          openButton,
          size,
          requireMinTapHeight: true,
          reason: '$label 面板中的手机伴侣入口按钮',
        );
        await tester.tap(openButton);
        await tester.pumpAndSettle();
        expect(find.byKey(_dialogKey), findsOneWidget);

        // 软键盘弹出后对话框表面移到键盘上方。
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        final surface = find
            .descendant(
              of: find.byKey(_dialogKey),
              matching: find.byType(Material),
            )
            .first;
        final surfaceRect = tester.getRect(surface);
        expect(surfaceRect.top, greaterThanOrEqualTo(0));
        expect(
          surfaceRect.bottom,
          lessThanOrEqualTo(size.height - keyboard + _edge),
        );
        expect(surfaceRect.right, lessThanOrEqualTo(size.width + _edge));

        // 输入错误配对码：遮蔽、提交失败（controller 抛 AgentHostException）。
        final field = find.byKey(_fieldKey);
        await _reveal(tester, field);
        await tester.enterText(field, badCode);
        await tester.pump();
        final editable = tester.widget<EditableText>(
          find.descendant(of: field, matching: find.byType(EditableText)),
        );
        expect(editable.obscureText, isTrue);
        expect(editable.enableSuggestions, isFalse);
        expect(editable.autocorrect, isFalse);
        expect(editable.controller.text, badCode);
        expect(_allText(tester).join('\n').contains(badCode), isFalse);

        final pairButton = find.byKey(_pairKey);
        await _reveal(tester, pairButton);
        _expectOnScreen(
          tester,
          pairButton,
          size,
          bottomInset: keyboard,
          requireMinTapHeight: true,
          reason: '$label 配对按钮',
        );
        await tester.tap(pairButton);
        await tester.pumpAndSettle();
        expect(env.mobile.pairCalls, <String>[badCode]);
        expect(env.mobile.badCalls, <String>[badCode]);
        expect(env.mobile.paired, isFalse);
        expect(env.agent.mobilePaired, isFalse);
        expect(env.agent.mobileRuntime, isTrue);

        final message = env.agent.runtimeUpdateMessage ?? '';
        expect(message, startsWith('配对失败'));
        expect(message.contains('***'), isTrue);
        expect(message.contains(badCode), isFalse);
        expect(message.contains('9F3A'), isFalse);

        final errorBox = find.byKey(_errorKey);
        expect(errorBox, findsOneWidget);
        expect(_textOf(tester, errorBox), message);
        expect(_textOf(tester, errorBox).contains(badCode), isFalse);

        final allVisible = _allText(tester).join('\n');
        expect(allVisible.contains(badCode), isFalse);
        expect(allVisible.contains('9F3A'), isFalse);
        expect(find.textContaining('9F3A', findRichText: true), findsNothing);
        expect(find.textContaining(badCode, findRichText: true), findsNothing);
        final cleared = tester.widget<EditableText>(
          find.descendant(of: field, matching: find.byType(EditableText)),
        );
        expect(cleared.controller.text, isEmpty);

        await _reveal(tester, errorBox);
        _expectOnScreen(
          tester,
          errorBox,
          size,
          bottomInset: keyboard,
          reason: '$label 失败信息',
        );

        // 清除故障后重试成功：配对生效、错误消失、输入框再次清空。
        env.mobile.pairError = null;
        await _reveal(tester, field);
        await tester.enterText(field, goodCode);
        await tester.pump();
        await _reveal(tester, pairButton);
        await tester.tap(pairButton);
        await tester.pumpAndSettle();
        expect(env.mobile.pairCalls, <String>[badCode, goodCode]);
        expect(env.mobile.paired, isTrue);
        expect(env.agent.mobilePaired, isTrue);
        expect(env.agent.runtimeUpdateMessage, '手机伴侣配对成功');
        expect(find.byKey(_errorKey), findsNothing);
        expect(find.byKey(_unpairKey), findsOneWidget);
        final afterSuccess = _allText(tester).join('\n');
        expect(afterSuccess.contains(badCode), isFalse);
        expect(afterSuccess.contains(goodCode), isFalse);
        expect(afterSuccess.contains('9F3A'), isFalse);
        expect(afterSuccess.contains('7B2C'), isFalse);
        expect(
          find.byKey(_fieldKey),
          findsNothing,
          reason: '$label 配对成功后输入框移出界面，配对码不残留',
        );

        // 收键盘后关闭对话框，并验证面板入口状态刷新为已配对。
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();
        final closeButton = find.byKey(_closeKey);
        await _reveal(tester, closeButton);
        _expectOnScreen(
          tester,
          closeButton,
          size,
          requireMinTapHeight: true,
          reason: '$label 关闭按钮',
        );
        await tester.tap(closeButton);
        await tester.pumpAndSettle();
        expect(find.byKey(_dialogKey), findsNothing);
        expect(find.byType(AgentIntegrationPanel), findsOneWidget);

        await tester.drag(list, const Offset(0, 800));
        await tester.pumpAndSettle();
        await _reveal(tester, find.byKey(_entryStatusKey), list: list);
        expect(_textOf(tester, find.byKey(_entryKey)), contains('已保存配对'));
        final reopen = find.byKey(_openCompanionKey);
        await _reveal(tester, reopen, list: list);
        _expectOnScreen(
          tester,
          reopen,
          size,
          requireMinTapHeight: true,
          reason: '$label 已配对后的手机伴侣入口按钮',
        );
        expect(_textOf(tester, reopen), contains('管理与解除绑定'));
      },
    );
  }

  // ===========================================================================
  // C 组：运行时更新区块（长版本号、长说明、检查/升级/回退按钮与策略选择）
  // ===========================================================================

  for (final (size, _) in panelCases) {
    final label = '${size.width.toInt()}×${size.height.toInt()}';
    testWidgets('C 运行时区块 $label + 2.0 字号：长版本与长说明不截断、按钮可滚动触达、回退确认可操作', (
      tester,
    ) async {
      _configureView(tester, size);
      var checkCount = 0;
      var applyCount = 0;
      var rollbackCount = 0;
      RuntimeUpdatePolicy? chosenPolicy;

      await tester.pumpWidget(
        _sectionHarness(
          DshRuntimeUpdateSection(
            currentVersion: _currentVersion,
            baselineVersion: _baselineVersion,
            availableVersion: _availableVersion,
            policy: RuntimeUpdatePolicy.notify,
            updateAvailable: true,
            rollbackAvailable: true,
            downloadBytes: _downloadBytes,
            message: _longMessage,
            onCheckUpdate: () async {
              checkCount++;
            },
            onApplyUpdate: () async {
              applyCount++;
            },
            onRollback: () async {
              rollbackCount++;
            },
            onPolicyChanged: (policy) async {
              chosenPolicy = policy;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_runtimeSectionKey), findsOneWidget);
      expect(find.byKey(_runtimeStatusKey), findsOneWidget);

      // 三个版本 chip：完整版本串可读（不截断）、可滚动触达且不越界。
      final chips = <(String, ValueKey<String>)>[
        (_currentVersion, _currentVersionKey),
        (_baselineVersion, _baselineVersionKey),
        (_availableVersion, _availableVersionKey),
      ];
      for (final (version, key) in chips) {
        final chip = find.byKey(key);
        await _reveal(tester, chip);
        final text = _textOf(tester, chip);
        expect(text, contains(version), reason: '$label 版本 chip 文案应含完整版本');
        final paragraphs = tester.renderObjectList<RenderParagraph>(
          find.descendant(of: chip, matching: find.byType(RichText)),
        );
        expect(paragraphs, isNotEmpty);
        for (final paragraph in paragraphs) {
          expect(
            paragraph.didExceedMaxLines,
            isFalse,
            reason: '$label 版本 $version 被截断',
          );
        }
        final chipHeight = tester
            .getSize(find.descendant(of: chip, matching: find.byType(RichText)))
            .height;
        expect(
          chipHeight,
          greaterThan(11.5 * 2 * 1.35 * 1.5),
          reason: '$label 长版本串应在窄屏内换行显示，而不是单行硬塞',
        );
        _expectOnScreen(
          tester,
          chip,
          size,
          reason: '$label 版本 chip ${key.value}',
        );
      }

      // 长说明：完整文本、无截断、可见高度显示为多行，整块可滚动触达到屏内。
      final message = find.byKey(_messageKey);
      await _reveal(tester, message);
      expect(_textOf(tester, message), _longMessage);
      final messageParagraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: message, matching: find.byType(RichText)),
      );
      expect(messageParagraph.didExceedMaxLines, isFalse);
      expect(
        tester.getSize(message).height,
        greaterThan(11.5 * 2 * 1.45 * 3),
        reason: '$label 长说明应换行成多行',
      );
      _expectOnScreen(tester, message, size, reason: '$label 长说明');

      // 检查更新按钮：可滚动触达、点击区 ≥ 44、点击触发回调。
      final checkButton = find.byKey(_checkKey);
      await _reveal(tester, checkButton);
      _expectOnScreen(
        tester,
        checkButton,
        size,
        requireMinTapHeight: true,
        reason: '$label 检查更新按钮',
      );
      await tester.tap(checkButton);
      await tester.pumpAndSettle();
      expect(checkCount, 1);
      expect(applyCount, 0);

      // 下载并更新按钮：完整文案（含下载体积）可见、可触达、点击触发回调。
      final applyLabel = '下载并更新（约 ${formatRuntimeBytes(_downloadBytes)}）';
      expect(find.text(applyLabel), findsOneWidget);
      final applyButton = find.byKey(_applyKey);
      await _reveal(tester, applyButton);
      _expectOnScreen(
        tester,
        applyButton,
        size,
        requireMinTapHeight: true,
        reason: '$label 下载并更新按钮',
      );
      final applyRect = tester.getRect(applyButton);
      expect(applyRect.right, lessThanOrEqualTo(size.width + _edge));
      await tester.tap(applyButton);
      await tester.pumpAndSettle();
      expect(applyCount, 1);

      // 回退按钮 → 确认对话框（窄屏下表面不越界、无溢出）→ 确认后触发回调。
      final rollbackButton = find.byKey(_rollbackKey);
      await _reveal(tester, rollbackButton);
      _expectOnScreen(
        tester,
        rollbackButton,
        size,
        requireMinTapHeight: true,
        reason: '$label 回退按钮',
      );
      await tester.tap(rollbackButton);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('回退 DSH 运行时？'), findsOneWidget);
      expect(rollbackCount, 0);
      final alertSurface = find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Material),
          )
          .first;
      final alertRect = tester.getRect(alertSurface);
      expect(alertRect.top, greaterThanOrEqualTo(-_edge));
      expect(alertRect.bottom, lessThanOrEqualTo(size.height + _edge));
      expect(alertRect.left, greaterThanOrEqualTo(-_edge));
      expect(alertRect.right, lessThanOrEqualTo(size.width + _edge));
      await _reveal(tester, find.widgetWithText(TextButton, '回退'));
      _expectOnScreen(
        tester,
        find.widgetWithText(TextButton, '回退'),
        size,
        requireMinTapHeight: true,
        reason: '$label 回退确认按钮',
      );
      await tester.tap(find.widgetWithText(TextButton, '回退'));
      await tester.pumpAndSettle();
      expect(rollbackCount, 1);
      expect(find.byType(AlertDialog), findsNothing);

      // 更新策略选项：可滚动触达、可点击切换。
      final policyManual = find.byKey(_policyManualKey);
      await _reveal(tester, policyManual);
      _expectOnScreen(
        tester,
        policyManual,
        size,
        requireMinTapHeight: true,
        reason: '$label 手动更新策略选项',
      );
      await tester.tap(policyManual);
      await tester.pumpAndSettle();
      expect(chosenPolicy, RuntimeUpdatePolicy.manual);
    });
  }
}
