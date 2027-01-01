import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/features/reader/presentation/ai_assistant/ai_assistant_web_view.dart';
import 'package:material_ui/material_ui.dart';

/// 仅在无内嵌 WebView 实现的平台上运行（CI Linux）；其它平台跳过。
final bool _supportsEmbeddedWebView =
    PlatformCapabilities.current.aiAssistantWebView.isAvailable;

void main() {
  testWidgets('不支持的平台只展示主机名，URL 更新后不泄露 token', (WidgetTester tester) async {
    final first = Uri.parse(
      'https://first.example.com/chat?token=secret-token-a',
    );
    final second = Uri.parse(
      'https://second.example.com/chat?token=secret-token-b',
    );

    await tester.pumpWidget(MaterialApp(home: AiAssistantWebView(url: first)));
    expect(find.text('当前平台暂不支持内嵌 WebView'), findsOneWidget);
    expect(find.textContaining('first.example.com'), findsOneWidget);
    expect(find.textContaining('secret-token-a'), findsNothing);

    await tester.pumpWidget(MaterialApp(home: AiAssistantWebView(url: second)));
    await tester.pump();
    expect(find.text('当前平台暂不支持内嵌 WebView'), findsOneWidget);
    expect(find.textContaining('second.example.com'), findsOneWidget);
    expect(find.textContaining('first.example.com'), findsNothing);
    expect(find.textContaining('secret-token-b'), findsNothing);
  }, skip: _supportsEmbeddedWebView);
}
