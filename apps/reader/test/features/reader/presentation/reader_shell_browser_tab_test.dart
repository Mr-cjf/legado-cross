/// 「浏览器」主导航（第 5 tab）接线回归。
///
/// 覆盖：壳层侧栏第 5 项「浏览器」存在（图标 `Icons.public_outlined` / 选中
/// `Icons.public`）、点击切换到浏览器页；未注入浏览器服务时显示占位提示，
/// 注入后挂载 [BrowserTab]。
///
/// 离线：真实 ReaderShell + 内存存储，不触网、不调用模型。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/browser/browser_tab.dart';
import 'package:legado_cross/features/reader/presentation/discover_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:legado_cross/features/reader/presentation/sidebar_navigation.dart';
import 'package:legado_cross/services/browser/browser_service.dart';
import 'package:material_ui/material_ui.dart';

const Size _desktop = Size(1440, 900);

/// 侧栏入口按 ModuAction 语义标签查找（`SidebarNavTile` 以 label 作为语义标签）。
Finder _nav(String label) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == label,
);

Future<void> _tapNav(WidgetTester tester, String label) async {
  final target = _nav(label).last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// 同 [_tapNav]，但只推进固定时长：挂载真实 [BrowserTab] 后页面内存在进度动画
/// （WebView 环境准备），`pumpAndSettle` 会一直超时。
Future<void> _tapNavAndPump(WidgetTester tester, String label) async {
  final target = _nav(label).last;
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<BrowserService> _pumpShell(
  WidgetTester tester, {
  required bool injectBrowser,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _desktop;
  addTearDown(tester.view.reset);

  final services = createDefaultAppServices();
  final controller = ReaderController(
    storage: InMemoryReaderStorage(),
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  final browser = BrowserService();
  addTearDown(browser.dispose);
  await tester.pumpWidget(
    ReaderApp(
      controller: controller,
      importService: SourceImportService(services),
      browser: injectBrowser ? browser : null,
      cookieStore: injectBrowser ? services.cookieStore : null,
    ),
  );
  await tester.pumpAndSettle();
  return browser;
}

void main() {
  testWidgets('壳层侧栏第 5 项「浏览器」：未注入浏览器服务时显示占位提示，可切回书架', (
    tester,
  ) async {
    await _pumpShell(tester, injectBrowser: false);

    // 书架页由书架自带侧栏承担导航；进入发现页后由壳层侧栏提供 5 项主导航。
    await _tapNav(tester, '发现');
    expect(find.byType(DiscoverPage), findsOneWidget);
    expect(
      find.byType(SidebarNavTile),
      findsNWidgets(5),
      reason: '壳层侧栏应有书架/发现/书源/AI 助手/浏览器 5 项',
    );
    final browserTile = tester.widget<SidebarNavTile>(
      find.byWidgetPredicate(
        (widget) => widget is SidebarNavTile && widget.label == '浏览器',
      ),
    );
    expect(browserTile.selected, isFalse);
    expect(
      browserTile.icon,
      Icons.public_outlined,
      reason: '未选中项使用线性地球图标（设计稿 browser-source-generation）',
    );
    expect(
      browserTile.selectedIcon,
      Icons.public,
      reason: '选中项使用实心地球图标（设计稿 browser-source-generation）',
    );

    await _tapNav(tester, '浏览器');
    expect(
      find.byKey(const ValueKey<String>('browser-shell-no-service')),
      findsOneWidget,
      reason: '未注入浏览器服务时应显示占位提示而不是崩溃',
    );
    expect(find.text('浏览器暂不可用'), findsOneWidget);
    expect(
      find.byType(BrowserTab),
      findsNothing,
      reason: '浏览器服务缺失时不应创建浏览器页',
    );
    expect(find.byType(DiscoverPage), findsNothing, reason: '应已离开发现页');
    expect(find.byType(ShelfPage), findsNothing, reason: '应已离开书架页');
    final selected = tester.widget<SidebarNavTile>(
      find.byWidgetPredicate(
        (widget) => widget is SidebarNavTile && widget.selected,
      ),
    );
    expect(selected.label, '浏览器', reason: '侧栏应选中第 5 项「浏览器」');

    await _tapNav(tester, '书架');
    expect(find.byType(ShelfPage), findsOneWidget, reason: '点侧栏书架应回到书架页');
    expect(
      find.byKey(const ValueKey<String>('browser-shell-no-service')),
      findsNothing,
      reason: '离开浏览器页后不再显示其占位提示',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('注入浏览器服务与 Cookie 存储：点击「浏览器」挂载 BrowserTab', (tester) async {
    final browser = await _pumpShell(tester, injectBrowser: true);

    await _tapNav(tester, '发现');
    await _tapNavAndPump(tester, '浏览器');
    expect(
      find.byType(BrowserTab),
      findsOneWidget,
      reason: '注入 browser/cookieStore 后第 5 tab 应挂载真实 BrowserTab',
    );
    expect(
      find.byKey(const ValueKey<String>('browser-shell-no-service')),
      findsNothing,
    );
    // 浏览器页默认 AI 开关关：BrowserTab 初始化即 takeOver（AI 工具被拒）。
    expect(
      browser.aiPaused,
      isTrue,
      reason: '浏览器页挂载后默认处于 AI 接管态',
    );

    await _tapNavAndPump(tester, '书架');
    expect(find.byType(ShelfPage), findsOneWidget);
    expect(
      find.byType(BrowserTab),
      findsNothing,
      reason: '离开后浏览器页仅保留在 IndexedStack 中（不可见）',
    );
    // 卸载整页，释放浏览器页控制器与进度动画，避免测试结束仍有挂起帧调度。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
