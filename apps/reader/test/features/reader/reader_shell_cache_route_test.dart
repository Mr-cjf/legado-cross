import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_cache_stats.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/reader_cache_management_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/settings_data_about_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_download_cache_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_page.dart';
import 'package:legado_cross/services/reader_download/reader_download_bridge.dart';
import 'package:legado_cross/services/reader_download/reader_download_manager.dart';
import 'package:legado_cross/services/reader_download/reader_download_store.dart';
import 'package:material_ui/material_ui.dart';

const int _mib = 1024 * 1024;

/// 可变的占用替身：模拟缓存管理页返回前占用发生变化（例如清理完成）。
class _MutableStatsManager extends ReaderDownloadManager {
  _MutableStatsManager({
    required super.content,
    required super.store,
    required super.bridge,
  });

  ReaderCacheStats current = const ReaderCacheStats(
    evictableImageBytes: 86 * _mib,
    pinnedImageBytes: 412 * _mib,
    chapterBodyBytes: 326 * _mib,
  );

  @override
  Future<ReaderCacheStats> cacheStats() async => current;
}

/// 壳层设置入口（ReaderShell._openSettings）的缓存接线回归：
/// 缓存入口只在「阅读下载与缓存」分区（U-46 迁移后「书源与数据」不再重复）；
/// 传入占用摘要与可重读 reader，管理页返回后入口摘要刷新。
void main() {
  testWidgets('壳层设置入口：唯一缓存入口 + 管理页返回后摘要刷新', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);

    final services = createDefaultAppServices();
    final storage = InMemoryReaderStorage();
    final controller = ReaderController(storage: storage, services: services);
    addTearDown(controller.dispose);
    await controller.load();
    final manager = _MutableStatsManager(
      content: controller.content,
      store: ReaderDownloadStore(storage: storage),
      bridge: ReaderDownloadBridge(platform: TargetPlatform.linux),
    );
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      ReaderApp(
        controller: controller,
        importService: SourceImportService(services),
        downloadManager: manager,
      ),
    );
    await tester.pumpAndSettle();

    // 书架侧栏「发现」→ 切换到非书架 tab，壳层侧栏（含设置入口）可见。
    await tester.tap(
      find.byKey(const ValueKey<String>('shelf-nav-discover')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('shell-sidebar-settings')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('shell-sidebar-settings')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('settings-directory')),
      findsOneWidget,
    );

    // 新分区「阅读下载与缓存」：入口显示打开设置路由时的占用摘要。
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

    await tester.tap(find.byKey(SettingsDownloadCacheSection.cacheRowKey));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderCacheManagementPage), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(ReaderCacheManagementPage.totalKey)).data,
      '824 MiB',
    );

    // 管理页内清理完成：占用变化后返回，入口摘要必须重读（不能停留旧值）。
    manager.current = ReaderCacheStats.zero;
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderCacheManagementPage), findsNothing);
    expect(find.text('0 B'), findsOneWidget);
    expect(find.text('824 MiB'), findsNothing, reason: '入口摘要不能是旧快照');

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
