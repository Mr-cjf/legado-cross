import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_cache_stats.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/reader_cache_management_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/settings_data_about_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_download_cache_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_page.dart';
import 'package:legado_cross/features/reader/presentation/settings_preferences_section.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:material_ui/material_ui.dart';

/// 从书架侧栏进入统一设置修改「预加载章节数」（阅读下载与缓存分组）的回归用例。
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
        ValueKey<String>(
          'settings-group-${SettingsGroupId.readDownloadCache.id}',
        ),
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

  testWidgets('书架设置入口传入缓存摘要，清理返回后摘要刷新且入口不重复', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    const mib = 1024 * 1024;
    var current = const ReaderCacheStats(
      evictableImageBytes: 86 * mib,
      pinnedImageBytes: 412 * mib,
      chapterBodyBytes: 326 * mib,
    );
    var cleared = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: ShelfPage(
          controller: controller,
          importService: service,
          onOpenBook: (book, {restart = false}) {},
          cacheStatsReader: () async => current,
          clearEvictableCache: () async {
            cleared++;
            current = const ReaderCacheStats(
              evictableImageBytes: 0,
              pinnedImageBytes: 412 * mib,
              chapterBodyBytes: 326 * mib,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('shelf-sidebar-settings')),
    );
    await tester.pumpAndSettle();

    // 「阅读下载与缓存」分区：唯一的缓存管理入口，显示注入的占用摘要
    // （总占用 = 86 + 412 + 326 = 824 MiB）。
    await tester.tap(
      find.byKey(
        ValueKey<String>(
          'settings-group-${SettingsGroupId.readDownloadCache.id}',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(SettingsDownloadCacheSection.cacheRowKey),
      findsOneWidget,
    );
    expect(find.text('824 MiB'), findsOneWidget);

    // 打开缓存管理页并显示三类占用。
    await tester.tap(
      find.byKey(SettingsDownloadCacheSection.cacheRowKey),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ReaderCacheManagementPage), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(ReaderCacheManagementPage.totalKey)).data,
      '824 MiB',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(ReaderCacheManagementPage.evictableUsageKey),
          )
          .data,
      '86 MiB / 512 MiB',
    );

    // 二次确认后清理可淘汰缓存：管理页刷新为 0 B。
    await tester.tap(
      find.byKey(ReaderCacheManagementPage.clearButtonKey),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ReaderCacheManagementPage.confirmOkKey));
    await tester.pumpAndSettle();
    expect(cleared, 1);
    expect(
      tester
          .widget<Text>(
            find.byKey(ReaderCacheManagementPage.evictableUsageKey),
          )
          .data,
      '0 B / 512 MiB',
    );

    // 返回设置页：入口摘要必须重读（824 - 86 = 738 MiB），不能停留旧快照。
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderCacheManagementPage), findsNothing);
    expect(find.text('738 MiB'), findsOneWidget);
    expect(find.text('824 MiB'), findsNothing, reason: '清理后入口摘要应刷新');

    // 「书源与数据」分组不再渲染重复的缓存管理入口。
    await tester.tap(find.byKey(const ValueKey<String>('settings-back')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        ValueKey<String>('settings-group-${SettingsGroupId.sources.id}'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(SettingsSourcesSection.cacheRowKey), findsNothing);
    expect(find.text('缓存管理'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
