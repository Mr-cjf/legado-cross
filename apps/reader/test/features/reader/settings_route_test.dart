import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/settings_data_about_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_download_cache_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_page.dart';
import 'package:legado_cross/features/reader/presentation/settings_preferences_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_route.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';
import 'package:material_ui/material_ui.dart';

/// 挂载组装好的设置路由并统一视口、主题。
Future<void> _pump(
  WidgetTester tester,
  Widget page, {
  Size size = const Size(800, 1600),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(theme: buildModuTheme(), home: page),
  );
  await tester.pumpAndSettle();
}

Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pumpAndSettle();
}

SettingsRouteConfig _config({
  ReaderSettings settings = ReaderSettings.moduDefaults,
  ValueChanged<ReaderSettings>? onSettingsChanged,
}) {
  return SettingsRouteConfig(
    settings: settings,
    onSettingsChanged: onSettingsChanged ?? (_) {},
    version: const AppVersion('1.2.0', 120),
    sourceCount: 3,
    draftCount: 1,
    cacheLabel: '86 MB',
  );
}

Future<void> _openGroup(WidgetTester tester, SettingsGroupId group) async {
  await tester.tap(find.byKey(ValueKey<String>('settings-group-${group.id}')));
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey<String>('settings-back')));
  await tester.pumpAndSettle();
}

void main() {
  group('统一设置路由组装', () {
    testWidgets('目录副标题使用真实状态', (tester) async {
      await _pump(tester, buildSettingsRoute(config: _config()));

      expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
      expect(find.text('夜间模式未开启 · 阅读样式 20 px'), findsOneWidget);
      expect(find.text('侧边栏位置：左手 · 悬浮抽屉操作说明'), findsOneWidget);
      expect(find.text('当前版本 1.2.0+120 · 检查并安装更新'), findsOneWidget);
      expect(find.text('预加载 1 章 · 整本下载包含图片'), findsOneWidget);
      expect(find.text('书源 3 个 · 书源草案 1 份'), findsOneWidget);
      expect(find.text('墨读 1.2.0+120 · 开源许可'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('书源计数缺失时目录回退文案不再提缓存管理', (tester) async {
      final config = SettingsRouteConfig(
        settings: ReaderSettings.moduDefaults,
        onSettingsChanged: (_) {},
        version: const AppVersion('1.2.0', 120),
      );
      await _pump(tester, buildSettingsRoute(config: config));

      expect(find.text('书源管理、书源草案'), findsOneWidget);
      expect(find.textContaining('缓存管理'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('七组组装可打开，逐组渲染对应内容', (tester) async {
      await _pump(tester, buildSettingsRoute(config: _config()));

      // 外观与阅读：真实偏好分组。
      await _openGroup(tester, SettingsGroupId.appearance);
      expect(find.byKey(SettingsAppearanceSection.sectionKey), findsOneWidget);
      expect(find.byKey(SettingsAppearanceSection.nightModeRowKey), findsOneWidget);
      await _back(tester);

      // 导航：真实偏好分组。
      await _openGroup(tester, SettingsGroupId.navigation);
      expect(find.byKey(SettingsNavigationSection.sectionKey), findsOneWidget);
      expect(find.byKey(SettingsNavigationSection.handRowKey), findsOneWidget);
      await _back(tester);

      // Agent 与运行时：未注入控制器时就地说明，不新建面板。
      await _openGroup(tester, SettingsGroupId.agent);
      expect(find.byKey(const ValueKey('settings-agent-unavailable')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-space-placeholder')), findsNothing);
      await _back(tester);

      // 应用更新：未注入管理器时就地说明。
      await _openGroup(tester, SettingsGroupId.appUpdate);
      expect(
        find.byKey(const ValueKey('settings-app-update-unavailable')),
        findsOneWidget,
      );
      await _back(tester);

      // 阅读下载与缓存：三组设置项 + 唯一的缓存管理入口及其摘要。
      await _openGroup(tester, SettingsGroupId.readDownloadCache);
      expect(
        find.byKey(SettingsDownloadCacheSection.sectionKey),
        findsOneWidget,
      );
      expect(
        find.byKey(SettingsDownloadCacheSection.cacheRowKey),
        findsOneWidget,
      );
      expect(
        find.byKey(SettingsAppearanceSection.preloadRowKey),
        findsOneWidget,
      );
      expect(find.text('86 MB'), findsOneWidget);
      await _back(tester);

      // 书源与数据：真实分组，使用注入的计数；U-46 迁移后不再有缓存管理入口
      // （避免与「阅读下载与缓存」分区重复入口）。
      await _openGroup(tester, SettingsGroupId.sources);
      expect(find.byKey(SettingsSourcesSection.sectionKey), findsOneWidget);
      expect(find.text('3 个'), findsOneWidget);
      expect(find.text('1 份'), findsOneWidget);
      expect(find.byKey(SettingsSourcesSection.cacheRowKey), findsNothing);
      expect(find.text('缓存管理'), findsNothing);
      expect(find.text('86 MB'), findsNothing);
      await _back(tester);

      // 关于：真实分组。
      await _openGroup(tester, SettingsGroupId.about);
      expect(find.byKey(SettingsAboutSection.sectionKey), findsOneWidget);
      await _back(tester);

      expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('设置仍为七组且顺序不变（不新增分组）', () {
      expect(SettingsGroupId.values.map((g) => g.id).toList(), <String>[
        'appearance',
        'nav',
        'agent',
        'app',
        'downloadcache',
        'sources',
        'about',
      ]);
    });

    testWidgets('关于组日志与诊断入口注入 onOpenLogs 后可点并触发回调', (tester) async {
      var openedLogs = 0;
      final config = SettingsRouteConfig(
        settings: ReaderSettings.moduDefaults,
        onSettingsChanged: (_) {},
        version: const AppVersion('1.2.0', 120),
        onOpenLogs: () => openedLogs++,
      );
      await _pump(tester, buildSettingsRoute(config: config));

      await _openGroup(tester, SettingsGroupId.about);
      expect(find.byKey(SettingsAboutSection.logsRowKey), findsOneWidget);
      expect(find.text('管理本地记录与诊断包'), findsOneWidget);
      await tester.tap(find.byKey(SettingsAboutSection.logsRowKey));
      await tester.pumpAndSettle();
      expect(openedLogs, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未注入 onOpenLogs 时关于组日志与诊断入口整行禁用', (tester) async {
      await _pump(tester, buildSettingsRoute(config: _config()));

      await _openGroup(tester, SettingsGroupId.about);
      expect(find.byKey(SettingsAboutSection.logsRowKey), findsOneWidget);
      expect(find.text('当前版本尚未接入本地诊断'), findsOneWidget);
      expect(find.text('管理本地记录与诊断包'), findsNothing);
      await tester.tap(
        find.byKey(SettingsAboutSection.logsRowKey),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(SettingsAboutSection.logsRowKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('快捷入口直达与返回', () {
    testWidgets('快捷来源直达分组，返回直接回来源', (tester) async {
      final config = _config();
      await _pump(
        tester,
        Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey('open-agent'),
                  onPressed: () => openSettingsRoute(
                    context,
                    config: config,
                    group: SettingsGroupId.agent,
                    source: SettingsEntrySource.assistant,
                  ),
                  child: const Text('助手 · 连接服务'),
                ),
              ),
            );
          },
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-agent')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-detail-agent')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-agent-unavailable')), findsOneWidget);

      final back = tester.widget<ModuAction>(
        find.byKey(const ValueKey('settings-back')),
      );
      expect(back.label, '返回助手');

      await _back(tester);
      expect(find.byKey(const ValueKey('settings-directory')), findsNothing);
      expect(find.text('助手 · 连接服务'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('外部无来源直达分组，返回先退目录再关闭', (tester) async {
      final config = _config();
      await _pump(
        tester,
        Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey('open-about'),
                  onPressed: () => openSettingsRoute(
                    context,
                    config: config,
                    group: SettingsGroupId.about,
                    source: SettingsEntrySource.external,
                  ),
                  child: const Text('关于墨读'),
                ),
              ),
            );
          },
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-about')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-detail-about')), findsOneWidget);
      expect(find.byKey(SettingsAboutSection.sectionKey), findsOneWidget);

      await _back(tester);
      expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);

      await _back(tester);
      expect(find.byKey(const ValueKey('settings-directory')), findsNothing);
      expect(find.text('关于墨读'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('三档外壳', () {
    testWidgets('按窗口宽度切换 compact / medium / expanded', (tester) async {
      await _pump(
        tester,
        buildSettingsRoute(config: _config()),
        size: const Size(400, 800),
      );
      expect(find.byKey(const ValueKey('settings-shell-compact')), findsOneWidget);

      await _resize(tester, const Size(800, 900));
      expect(find.byKey(const ValueKey('settings-shell-medium')), findsOneWidget);

      await _resize(tester, const Size(1400, 900));
      expect(find.byKey(const ValueKey('settings-shell-expanded')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('跨档重建保持选中分组与偏好回写', (tester) async {
      final changes = <ReaderSettings>[];
      final config = _config(onSettingsChanged: changes.add);
      await _pump(
        tester,
        buildSettingsRoute(config: config),
        size: const Size(800, 1600),
      );

      await _openGroup(tester, SettingsGroupId.navigation);
      expect(find.byKey(SettingsNavigationSection.sectionKey), findsOneWidget);

      // 跨档：同 State 重建不丢选中分组。
      await _resize(tester, const Size(400, 800));
      expect(find.byKey(const ValueKey('settings-shell-compact')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-detail-nav')), findsOneWidget);
      expect(find.byKey(SettingsNavigationSection.sectionKey), findsOneWidget);

      await _resize(tester, const Size(1400, 900));
      expect(find.byKey(const ValueKey('settings-shell-expanded')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-detail-nav')), findsOneWidget);

      // 返回先回目录（普通详情）。
      await _back(tester);
      expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);

      // 外观偏好修改经回调写回同一份设置。
      await _openGroup(tester, SettingsGroupId.appearance);
      await tester.tap(find.byKey(SettingsAppearanceSection.nightModeRowKey));
      await tester.pumpAndSettle();
      expect(changes, isNotEmpty);
      expect(changes.last.themeId, ReaderThemeId.night);
      expect(tester.takeException(), isNull);
    });
  });

  group('设置来源实时刷新', () {
    testWidgets('注入 settingsListenable 后分组跟随最新设置重建', (tester) async {
      final notifier = ValueNotifier<ReaderSettings>(
        ReaderSettings.moduDefaults,
      );
      addTearDown(notifier.dispose);
      final config = SettingsRouteConfig(
        settings: notifier.value,
        onSettingsChanged: (next) => notifier.value = next,
        settingsListenable: notifier,
        settingsReader: () => notifier.value,
        version: const AppVersion('1.2.0', 120),
      );
      await _pump(tester, buildSettingsRoute(config: config));

      await _openGroup(tester, SettingsGroupId.appearance);
      expect(find.text('未开启'), findsOneWidget);
      // 预加载章数行已迁移：外观分组不再渲染它。
      expect(
        find.byKey(SettingsAppearanceSection.preloadRowKey),
        findsNothing,
      );

      // 设置页路由不重建：值由 settingsReader 读最新设置、由监听驱动重建。
      await tester.tap(find.byKey(SettingsAppearanceSection.nightModeRowKey));
      await tester.pumpAndSettle();
      expect(notifier.value.themeId, ReaderThemeId.night);
      expect(find.text('已开启'), findsOneWidget);
      await _back(tester);

      await _openGroup(tester, SettingsGroupId.readDownloadCache);
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.preloadValueKey),
            )
            .data,
        '1 章',
      );
      await tester.tap(find.byKey(SettingsAppearanceSection.preloadIncreaseKey));
      await tester.pumpAndSettle();
      expect(notifier.value.preloadChapterCount, 2);
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.preloadValueKey),
            )
            .data,
        '2 章',
      );
      expect(tester.takeException(), isNull);
    });
  });
}
