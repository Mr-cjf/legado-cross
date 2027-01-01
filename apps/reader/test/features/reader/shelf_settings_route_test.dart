import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/settings_page.dart';
import 'package:legado_cross/features/reader/presentation/settings_preferences_section.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:material_ui/material_ui.dart';

/// 从书架侧栏进入统一设置修改「预加载章数」的回归用例。
///
/// 设置页路由不随书架重建：书架入口必须注入 settingsListenable /
/// settingsReader，否则页内一直用打开路由时的旧 settings 快照，
/// 改完不刷新且连续点 + 停在第 2 章。
void main() {
  late ReaderController controller;
  late SourceImportService service;

  setUp(() async {
    final services = createDefaultAppServices();
    controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    service = SourceImportService(services);
    await controller.load();
  });

  tearDown(() => controller.dispose());

  Future<void> pumpShelf(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: ShelfPage(
          controller: controller,
          importService: service,
          onOpenBook: (book, {restart = false}) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String preloadValue(WidgetTester tester) =>
      tester
          .widget<Text>(find.byKey(SettingsAppearanceSection.preloadValueKey))
          .data!;

  testWidgets('书架侧栏设置改预加载章数立即生效并刷新显示', (tester) async {
    await pumpShelf(tester);

    // 书架侧栏底部「设置」入口。
    await tester.tap(
      find.byKey(const ValueKey<String>('shelf-sidebar-settings')),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(
        ValueKey<String>('settings-group-${SettingsGroupId.appearance.id}'),
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.settings.preloadChapterCount, 1);
    expect(preloadValue(tester), '1 章');

    // 第一次 +：控制器与页面都要变成 2。
    await tester.tap(find.byKey(SettingsAppearanceSection.preloadIncreaseKey));
    await tester.pumpAndSettle();
    expect(controller.settings.preloadChapterCount, 2);
    expect(preloadValue(tester), '2 章');

    // 连续第二次 +：旧快照会写回 2（停在第 2 章），必须能到 3。
    await tester.tap(find.byKey(SettingsAppearanceSection.preloadIncreaseKey));
    await tester.pumpAndSettle();
    expect(controller.settings.preloadChapterCount, 3);
    expect(preloadValue(tester), '3 章');
    expect(tester.takeException(), isNull);
  });
}
