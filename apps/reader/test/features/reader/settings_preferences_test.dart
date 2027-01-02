import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/presentation/reader_style_panel.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/settings_download_cache_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_page.dart';
import 'package:legado_cross/features/reader/presentation/settings_preferences_section.dart';
import 'package:material_ui/material_ui.dart';

/// 受控宿主：持有 [ReaderSettings]，记录每次回调并把新设置写回组件。
///
/// 使用壳层固定的暗色主题挂载，验证偏好分组不依赖阅读页的会话亮度覆盖。
Future<List<ReaderSettings>> _pumpSection(
  WidgetTester tester,
  ReaderSettings initial,
  Widget Function(
    ReaderSettings settings,
    ValueChanged<ReaderSettings> onChanged,
  )
  build, {
  Size size = const Size(600, 1600),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);

  final changes = <ReaderSettings>[];
  var current = initial;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: build(current, (next) {
                changes.add(next);
                setState(() => current = next);
              }),
            );
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return changes;
}

void main() {
  group('夜间模式纯函数', () {
    test('以持久化 themeId 为准，关闭时恢复上次亮色主题', () {
      const green = ReaderSettings(themeId: ReaderThemeId.green);
      expect(isReaderNightModeEnabled(green), isFalse);
      expect(readerLightThemeOf(green), ReaderThemeId.green);

      final night = readerSettingsWithNightMode(green, enabled: true);
      expect(night.themeId, ReaderThemeId.night);
      expect(isReaderNightModeEnabled(night), isTrue);
      expect(readerLightThemeOf(night), ReaderThemeId.paper);
      expect(
        readerLightThemeOf(night, fallback: ReaderThemeId.green),
        ReaderThemeId.green,
      );

      expect(
        readerSettingsWithNightMode(
          night,
          enabled: false,
          lightTheme: ReaderThemeId.green,
        ).themeId,
        ReaderThemeId.green,
      );
      expect(
        readerSettingsWithNightMode(night, enabled: false).themeId,
        ReaderThemeId.paper,
      );
      expect(
        readerSettingsWithNightMode(
          night,
          enabled: false,
          lightTheme: ReaderThemeId.night,
        ).themeId,
        ReaderThemeId.paper,
      );
    });
  });

  group('外观与阅读分组', () {
    testWidgets('渲染夜间模式与阅读样式状态，样式面板默认收起', (tester) async {
      await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsAppearanceSection(settings: settings, onChanged: onChanged),
      );

      expect(find.byKey(SettingsAppearanceSection.sectionKey), findsOneWidget);
      expect(
        find.byKey(SettingsAppearanceSection.nightModeRowKey),
        findsOneWidget,
      );
      expect(find.text('夜间模式'), findsOneWidget);
      expect(find.text('未开启'), findsOneWidget);
      expect(find.text('阅读样式'), findsOneWidget);
      expect(find.text('20 px'), findsOneWidget);
      expect(
        find.byKey(SettingsAppearanceSection.nightModeHintKey),
        findsOneWidget,
      );
      expect(find.byKey(SettingsAppearanceSection.stylePanelKey), findsNothing);
      expect(find.byType(ReaderStylePanel), findsNothing);
      final nightSwitch = tester.widget<Switch>(
        find.byKey(SettingsAppearanceSection.nightModeSwitchKey),
      );
      expect(nightSwitch.value, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('夜间模式切换写入持久化 themeId，关闭时恢复上次亮色主题', (tester) async {
      final changes = await _pumpSection(
        tester,
        const ReaderSettings(fontSize: 20, themeId: ReaderThemeId.green),
        (settings, onChanged) =>
            SettingsAppearanceSection(settings: settings, onChanged: onChanged),
      );
      expect(find.text('未开启'), findsOneWidget);

      await tester.tap(find.byKey(SettingsAppearanceSection.nightModeRowKey));
      await tester.pumpAndSettle();
      expect(changes, hasLength(1));
      expect(changes.single.themeId, ReaderThemeId.night);
      expect(changes.single.fontSize, 20);
      expect(find.text('已开启'), findsOneWidget);
      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsAppearanceSection.nightModeSwitchKey),
            )
            .value,
        isTrue,
      );

      // 关闭夜间模式：恢复进入夜间前的护眼主题，而不是一律回纸白。
      await tester.tap(find.byKey(SettingsAppearanceSection.nightModeRowKey));
      await tester.pumpAndSettle();
      expect(changes, hasLength(2));
      expect(changes.last.themeId, ReaderThemeId.green);
      expect(changes.last.fontSize, 20);
      expect(find.text('未开启'), findsOneWidget);
      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsAppearanceSection.nightModeSwitchKey),
            )
            .value,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('阅读样式行展开复用面板，修改字号后恢复原值并可收起', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsAppearanceSection(settings: settings, onChanged: onChanged),
      );

      await tester.tap(
        find.byKey(SettingsAppearanceSection.readingStyleRowKey),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(SettingsAppearanceSection.stylePanelKey),
        findsOneWidget,
      );
      expect(find.byType(ReaderStylePanel), findsOneWidget);
      expect(find.text('20 px'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pumpAndSettle();
      expect(changes, hasLength(1));
      expect(changes.single.fontSize, 21);
      expect(find.text('21 px'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.remove_rounded));
      await tester.pumpAndSettle();
      expect(changes, hasLength(2));
      expect(changes.last.fontSize, 20);
      expect(find.text('20 px'), findsOneWidget);

      // 再点阅读样式行收起面板。
      await tester.tap(
        find.byKey(SettingsAppearanceSection.readingStyleRowKey),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(SettingsAppearanceSection.stylePanelKey), findsNothing);
      expect(find.byType(ReaderStylePanel), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('面板内选择夜读纸张与夜间模式开关联动', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsAppearanceSection(settings: settings, onChanged: onChanged),
      );

      await tester.tap(
        find.byKey(SettingsAppearanceSection.readingStyleRowKey),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('夜读'));
      await tester.pumpAndSettle();
      expect(changes.last.themeId, ReaderThemeId.night);
      expect(find.text('已开启'), findsOneWidget);
      expect(find.byType(ReaderStylePanel), findsOneWidget);

      // 仍展开时用夜间模式行关回，恢复进入夜间前的纸白主题。
      await tester.tap(find.byKey(SettingsAppearanceSection.nightModeRowKey));
      await tester.pumpAndSettle();
      expect(changes.last.themeId, ReaderThemeId.paper);
      expect(find.text('未开启'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('预加载章数已迁出外观分组，原位置不再渲染', (tester) async {
      await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsAppearanceSection(settings: settings, onChanged: onChanged),
      );
      expect(find.byKey(SettingsAppearanceSection.preloadRowKey), findsNothing);
      expect(find.byKey(SettingsAppearanceSection.preloadHintKey), findsNothing);
      expect(find.text('预加载章数'), findsNothing);
      expect(find.text('预加载章节数'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('预加载章数行显示当前值，+/- 步进后立即写回设置（迁移至阅读下载与缓存）', (
      tester,
    ) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        find.byKey(SettingsAppearanceSection.preloadRowKey),
        findsOneWidget,
      );
      expect(find.text('预加载章节数'), findsOneWidget);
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
      expect(changes, hasLength(1));
      expect(changes.single.preloadChapterCount, 2);
      expect(changes.single.fontSize, ReaderSettings.moduDefaults.fontSize);
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.preloadValueKey),
            )
            .data,
        '2 章',
      );

      await tester.tap(find.byKey(SettingsAppearanceSection.preloadDecreaseKey));
      await tester.pumpAndSettle();
      expect(changes, hasLength(2));
      expect(changes.last.preloadChapterCount, 1);
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.preloadValueKey),
            )
            .data,
        '1 章',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('预加载章数 0 显示关闭，下界按钮禁用；到 24 上界按钮禁用', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults.copyWith(preloadChapterCount: 0),
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.preloadValueKey),
            )
            .data,
        '关闭',
      );
      expect(
        tester
            .widget<IconButton>(
              find.descendant(
                of: find.byKey(SettingsAppearanceSection.preloadDecreaseKey),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
        reason: '0 章（关闭）已到区间下界',
      );
      await tester.tap(find.byKey(SettingsAppearanceSection.preloadDecreaseKey));
      await tester.pumpAndSettle();
      expect(changes, isEmpty, reason: '到达下界后不再触发写回');

      await tester.tap(find.byKey(SettingsAppearanceSection.preloadIncreaseKey));
      await tester.pumpAndSettle();
      expect(changes, hasLength(1));
      expect(changes.last.preloadChapterCount, 1);
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.preloadValueKey),
            )
            .data,
        '1 章',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('预加载章数到 24 上界时上界按钮禁用', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults.copyWith(preloadChapterCount: 24),
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.preloadValueKey),
            )
            .data,
        '24 章',
      );
      expect(
        tester
            .widget<IconButton>(
              find.descendant(
                of: find.byKey(SettingsAppearanceSection.preloadIncreaseKey),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
        reason: '24 章已到区间上界',
      );
      await tester.tap(find.byKey(SettingsAppearanceSection.preloadIncreaseKey));
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('导航分组', () {
    testWidgets('渲染侧边栏位置与悬浮抽屉说明入口', (tester) async {
      await _pumpSection(
        tester,
        const ReaderSettings(),
        (settings, onChanged) =>
            SettingsNavigationSection(settings: settings, onChanged: onChanged),
      );

      expect(find.byKey(SettingsNavigationSection.sectionKey), findsOneWidget);
      expect(find.byKey(SettingsNavigationSection.handRowKey), findsOneWidget);
      expect(find.text('侧边栏位置'), findsOneWidget);
      expect(find.text('左手'), findsOneWidget);
      expect(find.text('右手'), findsNothing);
      expect(find.text('悬浮抽屉'), findsOneWidget);
      expect(find.text('操作说明'), findsOneWidget);
      expect(find.byKey(SettingsNavigationSection.drawerHelpKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('侧边栏位置复用现有手别对话框，切换写入共享设置并可切回', (tester) async {
      final changes = await _pumpSection(
        tester,
        const ReaderSettings(),
        (settings, onChanged) =>
            SettingsNavigationSection(settings: settings, onChanged: onChanged),
      );

      await tester.tap(find.byKey(SettingsNavigationSection.handRowKey));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('导航设置'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('sidebar-hand-left')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('sidebar-hand-right')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('sidebar-hand-right')),
      );
      await tester.pumpAndSettle();
      expect(changes, hasLength(1));
      expect(changes.last.sidebarHand, SidebarHand.right);

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('右手'), findsOneWidget);
      expect(find.text('左手'), findsNothing);

      // 再次打开切回左手。
      await tester.tap(find.byKey(SettingsNavigationSection.handRowKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('sidebar-hand-left')));
      await tester.pumpAndSettle();
      expect(changes, hasLength(2));
      expect(changes.last.sidebarHand, SidebarHand.left);

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text('左手'), findsOneWidget);
      expect(find.text('右手'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('悬浮抽屉操作说明展开与收起', (tester) async {
      await _pumpSection(
        tester,
        const ReaderSettings(),
        (settings, onChanged) =>
            SettingsNavigationSection(settings: settings, onChanged: onChanged),
      );

      await tester.tap(find.byKey(SettingsNavigationSection.drawerRowKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(SettingsNavigationSection.drawerHelpKey),
        findsOneWidget,
      );
      expect(find.textContaining('横向滑动'), findsOneWidget);
      expect(find.textContaining('顶栏菜单按钮'), findsOneWidget);
      expect(find.textContaining('边缘把手'), findsNothing);
      expect(find.textContaining('反向滑动'), findsOneWidget);
      expect(find.textContaining('点遮罩不关闭'), findsOneWidget);

      await tester.tap(find.byKey(SettingsNavigationSection.drawerRowKey));
      await tester.pumpAndSettle();
      expect(find.byKey(SettingsNavigationSection.drawerHelpKey), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('多角色阅读设置', () {
    Widget buildAppearance(
      ReaderSettings settings,
      ValueChanged<ReaderSettings> onChanged,
    ) => SettingsAppearanceSection(settings: settings, onChanged: onChanged);

    testWidgets('默认值：角色着色关闭、语速 1.00×、自动朗读下一章开启', (tester) async {
      await _pumpSection(tester, ReaderSettings.moduDefaults, buildAppearance);

      expect(
        find.byKey(SettingsAppearanceSection.multiCastGroupKey),
        findsOneWidget,
      );
      expect(find.text('多角色阅读'), findsOneWidget);
      expect(find.byKey(SettingsAppearanceSection.castTintRowKey), findsOneWidget);
      expect(find.text('角色着色'), findsOneWidget);
      expect(find.text('朗读语速'), findsOneWidget);
      expect(find.text('自动朗读下一章'), findsOneWidget);
      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsAppearanceSection.castTintSwitchKey),
            )
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsAppearanceSection.speechAutoNextSwitchKey),
            )
            .value,
        isTrue,
      );
      final slider = tester.widget<Slider>(
        find.byKey(SettingsAppearanceSection.speechRateSliderKey),
      );
      expect(slider.value, 1.0);
      expect(slider.min, ReaderSettings.minSpeechRate);
      expect(slider.max, ReaderSettings.maxSpeechRate);
      expect(slider.divisions, 30);
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.speechRateValueKey),
            )
            .data,
        '1.00×',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('初始值来自 settings：三项控件分别显示持久化值', (tester) async {
      await _pumpSection(
        tester,
        const ReaderSettings(
          fontSize: 20,
          castTint: true,
          speechRate: 1.25,
          speechAutoNextChapter: false,
        ),
        buildAppearance,
      );

      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsAppearanceSection.castTintSwitchKey),
            )
            .value,
        isTrue,
      );
      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsAppearanceSection.speechAutoNextSwitchKey),
            )
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<Slider>(
              find.byKey(SettingsAppearanceSection.speechRateSliderKey),
            )
            .value,
        1.25,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.speechRateValueKey),
            )
            .data,
        '1.25×',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('切换角色着色开关写回完整设置并保持其他字段', (tester) async {
      const initial = ReaderSettings(
        fontSize: 22,
        themeId: ReaderThemeId.green,
        speechRate: 1.25,
        speechAutoNextChapter: false,
      );
      final changes = await _pumpSection(tester, initial, buildAppearance);

      await tester.tap(
        find.byKey(SettingsAppearanceSection.castTintSwitchKey),
      );
      await tester.pumpAndSettle();
      expect(changes, hasLength(1));
      expect(changes.single.castTint, isTrue);
      expect(changes.single, initial.copyWith(castTint: true));
      expect(changes.single.speechRate, 1.25);
      expect(changes.single.speechAutoNextChapter, isFalse);
      expect(changes.single.fontSize, 22);
      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsAppearanceSection.castTintSwitchKey),
            )
            .value,
        isTrue,
      );

      // 整行点击同样可切回。
      await tester.tap(find.byKey(SettingsAppearanceSection.castTintRowKey));
      await tester.pumpAndSettle();
      expect(changes, hasLength(2));
      expect(changes.last.castTint, isFalse);
      expect(changes.last, initial);
      expect(tester.takeException(), isNull);
    });

    testWidgets('切换自动朗读下一章开关写回完整设置并保持其他字段', (tester) async {
      const initial = ReaderSettings(castTint: true, speechRate: 1.25);
      final changes = await _pumpSection(tester, initial, buildAppearance);

      await tester.tap(
        find.byKey(SettingsAppearanceSection.speechAutoNextSwitchKey),
      );
      await tester.pumpAndSettle();
      expect(changes, hasLength(1));
      expect(changes.single.speechAutoNextChapter, isFalse);
      expect(changes.single, initial.copyWith(speechAutoNextChapter: false));
      expect(changes.single.castTint, isTrue);
      expect(changes.single.speechRate, 1.25);
      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsAppearanceSection.speechAutoNextSwitchKey),
            )
            .value,
        isFalse,
      );

      // 整行点击同样可切回。
      await tester.tap(
        find.byKey(SettingsAppearanceSection.speechAutoNextRowKey),
      );
      await tester.pumpAndSettle();
      expect(changes, hasLength(2));
      expect(changes.last.speechAutoNextChapter, isTrue);
      expect(changes.last, initial);
      expect(tester.takeException(), isNull);
    });

    testWidgets('拖动朗读语速滑块按 0.05 步进写回 speechRate 并保持其他字段', (
      tester,
    ) async {
      const initial = ReaderSettings(
        castTint: true,
        speechAutoNextChapter: false,
      );
      final changes = await _pumpSection(tester, initial, buildAppearance);
      final sliderFinder = find.byKey(
        SettingsAppearanceSection.speechRateSliderKey,
      );

      await tester.drag(sliderFinder, const Offset(400, 0));
      await tester.pumpAndSettle();
      expect(changes, isNotEmpty);
      expect(changes.last.speechRate, 2.0);
      expect(changes.last, initial.copyWith(speechRate: 2.0));
      expect(changes.last.castTint, isTrue);
      expect(changes.last.speechAutoNextChapter, isFalse);
      for (final change in changes) {
        final steps = change.speechRate / 0.05;
        expect(
          (steps - steps.roundToDouble()).abs(),
          lessThan(1e-6),
          reason: '语速应落在 0.05 步进上：${change.speechRate}',
        );
      }
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.speechRateValueKey),
            )
            .data,
        '2.00×',
      );

      await tester.drag(sliderFinder, const Offset(-400, 0));
      await tester.pumpAndSettle();
      expect(changes.last.speechRate, 0.5);
      expect(changes.last, initial.copyWith(speechRate: 0.5));
      expect(
        tester
            .widget<Text>(
              find.byKey(SettingsAppearanceSection.speechRateValueKey),
            )
            .data,
        '0.50×',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('分组注入', () {
    test('settingsPreferencesSection 返回外观与导航分组，其余交回调用方', () {
      const settings = ReaderSettings();
      void onChanged(ReaderSettings _) {}

      expect(
        settingsPreferencesSection(
          SettingsGroupId.appearance,
          settings: settings,
          onChanged: onChanged,
        ),
        isA<SettingsAppearanceSection>(),
      );
      expect(
        settingsPreferencesSection(
          SettingsGroupId.navigation,
          settings: settings,
          onChanged: onChanged,
        ),
        isA<SettingsNavigationSection>(),
      );
      for (final group in <SettingsGroupId>[
        SettingsGroupId.agent,
        SettingsGroupId.appUpdate,
        SettingsGroupId.readDownloadCache,
        SettingsGroupId.sources,
        SettingsGroupId.about,
      ]) {
        expect(
          settingsPreferencesSection(
            group,
            settings: settings,
            onChanged: onChanged,
          ),
          isNull,
        );
      }
    });

    testWidgets('可注入统一设置页骨架：外观与阅读分组直接渲染偏好内容', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 900);
      addTearDown(tester.view.reset);

      var settings = ReaderSettings.moduDefaults;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildModuTheme(),
          home: StatefulBuilder(
            builder: (context, setState) {
              return SettingsPage(
                groupContent: (context, group) =>
                    settingsPreferencesSection(
                      group,
                      settings: settings,
                      onChanged: (next) => setState(() => settings = next),
                    ) ??
                    const SizedBox.shrink(),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('settings-group-appearance')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SettingsAppearanceSection), findsOneWidget);
      expect(find.text('夜间模式'), findsOneWidget);

      await tester.tap(find.byKey(SettingsAppearanceSection.nightModeRowKey));
      await tester.pumpAndSettle();
      expect(settings.themeId, ReaderThemeId.night);
      expect(find.text('已开启'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
