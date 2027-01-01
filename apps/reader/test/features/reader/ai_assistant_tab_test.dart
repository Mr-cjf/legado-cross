import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/presentation/ai_assistant/ai_assistant_tab.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart' show AgentMode;
import 'package:material_ui/material_ui.dart';

/// 最小 fake：只提供「不支持内嵌 WebView」分支所需的 [mode] 与监听接口，
/// 其余成员一律不可达。
class _FakeAgentController implements AgentIntegrationController {
  const _FakeAgentController();

  @override
  AgentMode get mode => AgentMode.embedded;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试 fake 未实现 ${invocation.memberName}');
}

void main() {
  final bool supportsEmbeddedWebView =
      PlatformCapabilities.current.aiAssistantWebView.isAvailable;

  Future<void> pumpTab(
    WidgetTester tester, {
    AgentIntegrationController? controller,
    VoidCallback? onOpenSettings,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: AiAssistantTab(
          agentController: controller,
          onOpenSettings: onOpenSettings,
        ),
      ),
    ),
  );

  testWidgets('内嵌模式在不支持内嵌 WebView 的平台上展示占位提示', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(
      supportsEmbeddedWebView,
      isFalse,
      reason: '本用例只在无内嵌 WebView 能力的宿主（CI Linux）上验证不支持分支',
    );

    await pumpTab(tester, controller: const _FakeAgentController());

    expect(
      find.byKey(const ValueKey<String>('ai-assistant-unsupported-platform')),
      findsOneWidget,
    );
    expect(find.text('当前平台暂不支持内嵌 dsh 界面'), findsOneWidget);
    expect(find.textContaining('当前平台尚无可用的内嵌网页组件'), findsOneWidget);
    expect(find.textContaining('切换为「外接 dsh」'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ai-assistant-open-integration')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey<String>('ai-assistant-web-view')), findsNothing);
    expect(find.byKey(const ValueKey<String>('ai-assistant-idle')), findsNothing);
  });

  testWidgets('不支持分支沿用注入的设置入口文案', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(
      supportsEmbeddedWebView,
      isFalse,
      reason: '本用例只在无内嵌 WebView 能力的宿主（CI Linux）上验证不支持分支',
    );

    await pumpTab(
      tester,
      controller: const _FakeAgentController(),
      onOpenSettings: () {},
    );

    expect(
      find.byKey(const ValueKey<String>('ai-assistant-unsupported-platform')),
      findsOneWidget,
    );
    expect(find.textContaining('「设置 → Agent 与运行时」'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ai-assistant-open-settings')),
      findsOneWidget,
    );
  });
}
