// 「组件来源与开源许可」页面与面板入口 widget 测试。
//
// 覆盖：通过 mock `legado/embedded_node` 通道按固定枚举加载许可文本、
// 读取失败提示与重试、小屏放大字体下懒渲染不溢出；以及 Agent 接入面板
// 底部入口在 Android 内嵌后端 / Windows 桌面内嵌后端 / 手机伴侣下的可见性
// 与跳转，原有运行时区入口不受影响。

import 'dart:async' show unawaited;
import 'dart:io';

import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, MissingPluginException, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/agent_integration_panel.dart';
import 'package:legado_cross/features/reader/presentation/dsh_licenses_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/mcp/mcp_test_support.dart';

// ---------------------------------------------------------------------------
// 通道 mock
// ---------------------------------------------------------------------------

const MethodChannel _channel = MethodChannel('legado/embedded_node');

const Map<String, String> _assetTexts = <String, String>{
  'nodejsMobileLicense':
      'Node.js License\n\nCopyright Node.js contributors. All rights reserved.\n\n'
      'Permission is hereby granted, free of charge, to any person obtaining a copy '
      'of this software and associated documentation files (the "Software").',
  'ndkLlvmLibcxxNotice':
      'LLVM libc++ Notice\n\nPart A: Apache-2.0 with LLVM Exceptions.\n\nPart B: third-party notices.',
  'ndkSysrootNotice': 'NDK sysroot NOTICE\n\nBionic and sysroot notices.',
};

List<MethodCall> _installChannelMock(
  Future<Object?> Function(MethodCall call) handler,
) {
  final calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) {
        calls.add(call);
        return handler(call);
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });
  return calls;
}

Future<Object?> _assetHandler(MethodCall call) async {
  if (call.method == 'licenseText') {
    final args = (call.arguments as Map?)?.cast<String, Object?>();
    final name = args?['name'];
    if (name is String && _assetTexts.containsKey(name)) {
      return _assetTexts[name];
    }
    throw PlatformException(
      code: 'invalid_argument',
      message: 'Unsupported license document',
    );
  }
  if (call.method == 'nodePath') return null;
  throw MissingPluginException('unknown ${call.method}');
}

// ---------------------------------------------------------------------------
// 页面 pump 辅助
// ---------------------------------------------------------------------------

Future<void> _pumpPage(
  WidgetTester tester, {
  bool androidEmbedded = true,
  bool windowsDesktop = false,
  Size size = const Size(420, 900),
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
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: DshLicensesPage(
            androidEmbedded: androidEmbedded,
            windowsDesktop: windowsDesktop,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _key(String key) => find.byKey(ValueKey<String>(key));

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      320,
      maxScrolls: 200,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pump();
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  await _scrollTo(tester, _key(key));
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

void main() {
  test('splitLicenseParagraphs 按空行分段并切分超长段落', () {
    expect(
      splitLicenseParagraphs('A\r\n\r\nB\n\n\nC'),
      <String>['A', 'B', 'C'],
    );
    final long = List<String>.generate(80, (i) => 'line-$i ${'x' * 40}').join('\n');
    final paragraphs = splitLicenseParagraphs(long);
    expect(paragraphs.length, greaterThan(1));
    expect(paragraphs.every((p) => p.length <= 1400), isTrue);
    expect(paragraphs.join('\n'), long);
  });

  testWidgets('Android 页面：摘要、可选中地址与按需读取固定枚举许可全文', (tester) async {
    final calls = _installChannelMock(_assetHandler);
    await _pumpPage(tester, androidEmbedded: true);

    expect(_key('dsh-licenses-page'), findsOneWidget);
    expect(find.text('Android 内置组件'), findsOneWidget);
    expect(find.textContaining('v24.24.0-0'), findsWidgets);
    expect(find.textContaining('Node.js 24.24.0'), findsOneWidget);
    expect(find.textContaining('NDK libc++'), findsWidgets);
    expect(find.textContaining('@deepseek-ai/dsh'), findsWidgets);
    expect(find.textContaining('registry.npmjs.org'), findsWidgets);

    // 地址可选中。
    final nodeAddress = tester.widget<SelectableText>(
      _key('dsh-licenses-address-android-node-release'),
    );
    expect(nodeAddress.data, kDshNodejsMobileReleaseUrl);
    final npmAddress = tester.widget<SelectableText>(
      _key('dsh-licenses-address-android-npm'),
    );
    expect(npmAddress.data, kDshNpmRegistryUrl);

    // 未点开任何单项前不读取许可文本。
    expect(calls, isEmpty);

    await _tapKey(tester, 'dsh-license-item-nodejsMobileLicense');
    expect(calls.length, 1);
    expect(calls.single.method, 'licenseText');
    expect(calls.single.arguments, <String, Object>{
      'name': 'nodejsMobileLicense',
    });
    expect(
      _key('dsh-license-paragraph-nodejsMobileLicense-0'),
      findsOneWidget,
    );
    expect(find.textContaining('Copyright Node.js contributors'), findsOneWidget);
    await _scrollTo(tester, _key('dsh-license-paragraph-nodejsMobileLicense-1'));
    expect(find.textContaining('Permission is hereby granted'), findsOneWidget);

    // 收起后再次展开命中缓存，不重复读取。
    await _tapKey(tester, 'dsh-license-item-nodejsMobileLicense');
    expect(_key('dsh-license-paragraph-nodejsMobileLicense-0'), findsNothing);
    await _tapKey(tester, 'dsh-license-item-nodejsMobileLicense');
    expect(calls.length, 1);
    expect(
      _key('dsh-license-paragraph-nodejsMobileLicense-0'),
      findsOneWidget,
    );

    // 其余两项使用各自固定枚举名，且从不调用 nodePath。
    await _tapKey(tester, 'dsh-license-item-ndkLlvmLibcxxNotice');
    await _tapKey(tester, 'dsh-license-item-ndkSysrootNotice');
    expect(calls.map((c) => c.method).toSet(), <String>{'licenseText'});
    expect(
      calls.map((c) => (c.arguments as Map)['name']).toList(),
      <String>[
        'nodejsMobileLicense',
        'ndkLlvmLibcxxNotice',
        'ndkSysrootNotice',
      ],
    );
    expect(find.textContaining('LLVM libc++ Notice'), findsOneWidget);
    expect(find.textContaining('NDK sysroot NOTICE'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('读取失败：显示错误与重试，重试成功后展示许可文本', (tester) async {
    var fail = true;
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          if (fail) {
            throw PlatformException(
              code: 'unavailable',
              message: 'License asset unavailable',
            );
          }
          return _assetTexts['nodejsMobileLicense'];
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
    });

    await _pumpPage(tester, androidEmbedded: true);
    await _tapKey(tester, 'dsh-license-item-nodejsMobileLicense');

    expect(calls.length, 1);
    expect(calls.single.method, 'licenseText');
    expect(_key('dsh-license-error-nodejsMobileLicense'), findsOneWidget);
    expect(find.textContaining('读取许可失败'), findsOneWidget);
    expect(
      _key('dsh-license-paragraph-nodejsMobileLicense-0'),
      findsNothing,
    );

    fail = false;
    await _tapKey(tester, 'dsh-license-retry-nodejsMobileLicense');
    expect(calls.length, 2);
    expect(_key('dsh-license-error-nodejsMobileLicense'), findsNothing);
    expect(
      _key('dsh-license-paragraph-nodejsMobileLicense-0'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('读取返回空值：提示失败且不崩溃', (tester) async {
    _installChannelMock((call) async => null);
    await _pumpPage(tester, androidEmbedded: true);
    await _tapKey(tester, 'dsh-license-item-ndkSysrootNotice');

    expect(_key('dsh-license-error-ndkSysrootNotice'), findsOneWidget);
    expect(find.textContaining('读取许可失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('小屏放大字体：Android 长许可按段懒渲染、可滚动到底且不溢出', (tester) async {
    final longText = List<String>.generate(
      60,
      (i) => 'Paragraph $i: ${'license term ' * 12}',
    ).join('\n\n');
    _installChannelMock((call) async {
      final args = (call.arguments as Map?)?.cast<String, Object?>();
      if (call.method == 'licenseText' && args?['name'] == 'nodejsMobileLicense') {
        return longText;
      }
      return _assetHandler(call);
    });
    await _pumpPage(
      tester,
      androidEmbedded: true,
      size: const Size(320, 480),
      textScale: 1.5,
    );

    await _tapKey(tester, 'dsh-license-item-nodejsMobileLicense');
    expect(_key('dsh-license-paragraph-nodejsMobileLicense-0'), findsOneWidget);
    // 首屏只构建可见段落，不是一次性把 60 段全部布局。
    expect(
      _key('dsh-license-paragraph-nodejsMobileLicense-59'),
      findsNothing,
    );

    await _scrollTo(tester, _key('dsh-license-paragraph-nodejsMobileLicense-59'));
    expect(
      _key('dsh-license-paragraph-nodejsMobileLicense-59'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows 桌面页：显示 PyPI 来源与官方项目/许可地址，不出现 Android 许可单项', (
    tester,
  ) async {
    final calls = _installChannelMock(_assetHandler);
    await _pumpPage(
      tester,
      androidEmbedded: false,
      windowsDesktop: true,
      size: const Size(360, 640),
    );

    expect(find.text('Windows 运行时组件'), findsOneWidget);
    expect(find.textContaining('PyPI'), findsWidgets);
    final pypi = tester.widget<SelectableText>(
      _key('dsh-licenses-address-windows-pypi'),
    );
    expect(pypi.data, kDshPypiProjectUrl);
    final project = tester.widget<SelectableText>(
      _key('dsh-licenses-address-windows-project'),
    );
    expect(project.data, kDshProjectUrl);
    await _scrollTo(tester, _key('dsh-licenses-address-windows-notices'));
    expect(
      tester
          .widget<SelectableText>(_key('dsh-licenses-address-windows-notices'))
          .data,
      kDshNoticesUrl,
    );
    expect(_key('dsh-license-item-nodejsMobileLicense'), findsNothing);
    expect(calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('入口可见性：Android 内嵌即可见；Windows 桌面内嵌可见；手机伴侣不显示', (
    tester,
  ) async {
    expect(showAndroidDshLicensesEntry(embeddedAndroid: true), isTrue);
    expect(showAndroidDshLicensesEntry(embeddedAndroid: false), isFalse);
    expect(
      showWindowsDshLicensesEntry(
        embeddedAndroid: false,
        runtimeUpdatesSupported: true,
        mobileRuntime: false,
      ),
      isTrue,
    );
    expect(
      showWindowsDshLicensesEntry(
        embeddedAndroid: true,
        runtimeUpdatesSupported: true,
        mobileRuntime: false,
      ),
      isFalse,
    );
    expect(
      showWindowsDshLicensesEntry(
        embeddedAndroid: false,
        runtimeUpdatesSupported: true,
        mobileRuntime: true,
      ),
      isFalse,
    );
    expect(
      showWindowsDshLicensesEntry(
        embeddedAndroid: false,
        runtimeUpdatesSupported: false,
        mobileRuntime: false,
      ),
      isFalse,
    );
  });

  // -------------------------------------------------------------------------
  // 面板集成：底部入口、跳转与原有入口
  // -------------------------------------------------------------------------

  testWidgets('面板：Android 内嵌后端（未装 dsh）底部可见许可入口并跳转到 Android 许可页', (
    tester,
  ) async {
    final calls = _installChannelMock(_assetHandler);
    final backend = _FakeAndroidRuntimeBackend();
    final env = await _openRuntimeEnv(tester, backend);
    expect(env.controller.embeddedAndroid, isTrue);
    await _pumpPanel(tester, env.controller);

    // 原有入口保持原样：off 模式不显示运行时区与旧伴侣入口。
    expect(_key('dsh-runtime-section'), findsNothing);
    expect(_key('mobile-companion-entry'), findsNothing);

    await _scrollPanelTo(tester, _key('dsh-licenses-entry'));
    expect(_key('dsh-licenses-entry'), findsOneWidget);
    expect(_key('dsh-licenses-entry-title'), findsOneWidget);
    expect(
      tester.widget<Text>(_key('dsh-licenses-entry-title')).data,
      '组件来源与开源许可',
    );
    expect(calls, isEmpty);

    await _tapVisible(tester, _key('dsh-licenses-entry-button'));
    await tester.pumpAndSettle();
    expect(_key('dsh-licenses-page'), findsOneWidget);
    expect(find.text('Android 内置组件'), findsOneWidget);
    expect(_key('dsh-license-item-nodejsMobileLicense'), findsOneWidget);
    // 进入页面尚未点开单项，不读取许可文本。
    expect(calls, isEmpty);
  });

  testWidgets('面板：Windows 桌面内嵌运行时显示许可入口，运行时更新区仍在', (tester) async {
    final calls = _installChannelMock(_assetHandler);
    final backend = _FakeRuntimeBackend();
    final env = await _openRuntimeEnv(tester, backend);
    expect(env.controller.runtimeUpdatesSupported, isTrue);
    expect(env.controller.mobileRuntime, isFalse);
    expect(env.controller.embeddedAndroid, isFalse);
    await _pumpPanel(tester, env.controller);
    await _enterEmbedded(tester, env.controller);

    expect(_key('dsh-runtime-section'), findsOneWidget);
    expect(_key('mobile-companion-entry'), findsNothing);
    await _scrollPanelTo(tester, _key('dsh-licenses-entry'));
    expect(_key('dsh-licenses-entry'), findsOneWidget);

    await _tapVisible(tester, _key('dsh-licenses-entry-button'));
    await tester.pumpAndSettle();
    expect(_key('dsh-licenses-page'), findsOneWidget);
    expect(find.text('Windows 运行时组件'), findsOneWidget);
    expect(_key('dsh-licenses-address-windows-pypi'), findsOneWidget);
    expect(_key('dsh-license-item-nodejsMobileLicense'), findsNothing);
    expect(calls, isEmpty);
  });

  testWidgets('面板：旧手机伴侣后端不显示许可入口', (tester) async {
    _installChannelMock(_assetHandler);
    final backend = _FakeMobileRuntimeBackend();
    final env = await _openRuntimeEnv(tester, backend);
    expect(env.controller.mobileRuntime, isTrue);
    expect(env.controller.embeddedAndroid, isFalse);
    await _pumpPanel(tester, env.controller);

    expect(_key('mobile-companion-entry'), findsOneWidget);
    await _scrollPanelToBottom(tester);
    expect(_key('dsh-licenses-entry'), findsNothing);
  });
}

// ---------------------------------------------------------------------------
// 面板测试环境（真实 controller + fake 后端）
// ---------------------------------------------------------------------------

const ResolvedRuntime _currentRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '1.5.0',
  verification: AgentRuntimeVerification.verified,
);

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
    if (mcpConfig != null) this.mcpConfig = mcpConfig;
    if (debugWsConfig != null) this.debugWsConfig = debugWsConfig;
  }
}

class _FakeRuntimeBackend implements RuntimeUpdateBackend {
  @override
  bool get isMobile => false;

  @override
  Future<ResolvedRuntime?> locate() async => _currentRuntime;

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async => null;

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async => _currentRuntime;

  @override
  Future<void> activate(ResolvedRuntime candidate) async {}

  @override
  Future<ResolvedRuntime?> previous() async => null;

  @override
  Future<ResolvedRuntime?> rollback() async => null;
}

class _FakeAndroidRuntimeBackend extends _FakeRuntimeBackend
    implements EmbeddedAndroidRuntime {
  @override
  bool get isMobile => true;

  @override
  Future<ResolvedRuntime> ensureInstalled({
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async => _currentRuntime;
}

class _FakeMobileRuntimeBackend extends _FakeRuntimeBackend
    implements MobileRuntimeBackend {
  @override
  bool get isMobile => true;

  bool paired = false;

  @override
  Future<bool> isPaired() async => paired;

  @override
  Future<void> pair(String pairingCode) async {
    paired = true;
  }

  @override
  Future<void> unpair() async {
    paired = false;
  }
}

class _PanelEnv {
  _PanelEnv({
    required this.drafts,
    required this.credentials,
    required this.controller,
  });

  final McpDraftTestHarness drafts;
  final AgentCredentialsStore credentials;
  final AgentIntegrationController controller;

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

Future<_PanelEnv> _openRuntimeEnv(
  WidgetTester tester,
  RuntimeUpdateBackend backend,
) async {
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
    final controller = AgentIntegrationController(
      host: _FakeHost(),
      credentials: credentials,
      draftService: drafts.draftService,
      repository: drafts.repository,
      storage: InMemoryReaderStorage(),
      runtimeManifest: AgentRuntimeManifest.parse(
        File('assets/dsh/runtime-manifest.json').readAsStringSync(),
      ),
      runtimeLocator: backend,
    );
    await controller.init();
    return _PanelEnv(
      drafts: drafts,
      credentials: credentials,
      controller: controller,
    );
  }))!;
  addTearDown(env.dispose);
  return env;
}

Future<void> _pumpPanel(
  WidgetTester tester,
  AgentIntegrationController controller, {
  Size size = const Size(500, 1600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: Scaffold(
        body: AgentIntegrationPanel(controller: controller, onClose: () {}),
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
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 2)),
  );
  await _pumpFrames(tester, 12);
}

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

Future<void> _scrollPanelToBottom(WidgetTester tester) async {
  final list = find.byType(ListView).first;
  for (var i = 0; i < 12; i++) {
    await tester.drag(list, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _enterEmbedded(
  WidgetTester tester,
  AgentIntegrationController controller,
) async {
  await tester.runAsync(() async {
    await controller.setMode(AgentMode.embedded);
    await Future<void>.delayed(const Duration(milliseconds: 1));
  });
  await _pumpFrames(tester, 20);
}
