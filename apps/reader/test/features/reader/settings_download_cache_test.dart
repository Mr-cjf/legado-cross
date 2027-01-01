import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/settings_download_cache_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_preferences_section.dart';
import 'package:material_ui/material_ui.dart';

/// 受控宿主：持有 [ReaderSettings]，记录每次回调并把新设置写回组件。
Future<List<ReaderSettings>> _pumpSection(
  WidgetTester tester,
  ReaderSettings initial,
  Widget Function(
    ReaderSettings settings,
    ValueChanged<ReaderSettings> onChanged,
  )
  build, {
  Size size = const Size(700, 1800),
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

String _textOf(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data!;

void Function()? _buttonOnPressed(WidgetTester tester, Key key) => tester
    .widget<IconButton>(
      find.descendant(of: find.byKey(key), matching: find.byType(IconButton)),
    )
    .onPressed;

void main() {
  group('阅读下载与缓存分组', () {
    testWidgets('渲染三组设置项、当前值与生效提示', (tester) async {
      await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        find.byKey(SettingsDownloadCacheSection.sectionKey),
        findsOneWidget,
      );
      expect(find.text('阅读预加载'), findsOneWidget);
      expect(find.text('下载'), findsOneWidget);
      expect(find.text('缓存与存储'), findsOneWidget);
      expect(find.text('预加载章节数'), findsOneWidget);
      expect(find.text('预加载图片数'), findsOneWidget);
      expect(find.text('仅 WiFi 下预加载'), findsOneWidget);
      expect(find.text('整本下载包含图片'), findsOneWidget);
      expect(find.text('图片下载并发'), findsOneWidget);
      expect(find.text('固定保留图片上限'), findsOneWidget);
      expect(find.text('可淘汰图片缓存上限'), findsOneWidget);

      expect(
        _textOf(tester, SettingsAppearanceSection.preloadValueKey),
        '1 章',
      );
      expect(
        _textOf(tester, SettingsDownloadCacheSection.preloadImagesValueKey),
        '2 章',
      );
      expect(
        _textOf(tester, SettingsDownloadCacheSection.preloadImagesHintKey),
        '生效：1 章（受章节预取章数限制）',
      );
      expect(
        _textOf(tester, SettingsDownloadCacheSection.concurrencyValueKey),
        '4',
      );
      expect(find.text('过高可能被源站限流'), findsOneWidget);
      // 未注入缓存摘要与打开回调时不显示缓存管理入口行。
      expect(find.byKey(SettingsDownloadCacheSection.cacheRowKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('预加载章节数步进写回新设置并驱动图片生效值', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      await tester.tap(
        find.byKey(SettingsAppearanceSection.preloadIncreaseKey),
      );
      await tester.pumpAndSettle();
      expect(changes.last.preloadChapterCount, 2);
      expect(changes.last.preloadImageCount, 2, reason: '不自动改写图片预取设定值');
      expect(
        _textOf(tester, SettingsAppearanceSection.preloadValueKey),
        '2 章',
      );
      expect(
        _textOf(tester, SettingsDownloadCacheSection.preloadImagesHintKey),
        '生效：2 章',
      );
      expect(changes.last.fontSize, ReaderSettings.moduDefaults.fontSize);

      await tester.tap(
        find.byKey(SettingsAppearanceSection.preloadDecreaseKey),
      );
      await tester.pumpAndSettle();
      expect(changes.last.preloadChapterCount, 1);
      expect(
        _textOf(tester, SettingsAppearanceSection.preloadValueKey),
        '1 章',
      );
      expect(
        _textOf(tester, SettingsDownloadCacheSection.preloadImagesHintKey),
        '生效：1 章（受章节预取章数限制）',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('章节预取为 0 时图片预取禁用并提示，章节步进下界禁用', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults.copyWith(preloadChapterCount: 0),
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        _textOf(tester, SettingsAppearanceSection.preloadValueKey),
        '关闭',
      );
      expect(
        _textOf(tester, SettingsDownloadCacheSection.preloadImagesHintKey),
        '章节预取已关闭，图片预取随之关闭',
      );
      expect(
        _buttonOnPressed(
          tester,
          SettingsDownloadCacheSection.preloadImagesDecreaseKey,
        ),
        isNull,
      );
      expect(
        _buttonOnPressed(
          tester,
          SettingsDownloadCacheSection.preloadImagesIncreaseKey,
        ),
        isNull,
      );
      await tester.tap(
        find.byKey(SettingsDownloadCacheSection.preloadImagesIncreaseKey),
      );
      await tester.pumpAndSettle();
      expect(changes, isEmpty, reason: '章节预取关闭时图片预取步进不触发写回');

      expect(
        _buttonOnPressed(tester, SettingsAppearanceSection.preloadDecreaseKey),
        isNull,
        reason: '0 章已到区间下界',
      );
      await tester.tap(
        find.byKey(SettingsAppearanceSection.preloadIncreaseKey),
      );
      await tester.pumpAndSettle();
      expect(changes.last.preloadChapterCount, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('预加载章节数到 24 上界时上界按钮禁用', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults.copyWith(preloadChapterCount: 24),
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        _textOf(tester, SettingsAppearanceSection.preloadValueKey),
        '24 章',
      );
      expect(
        _buttonOnPressed(tester, SettingsAppearanceSection.preloadIncreaseKey),
        isNull,
      );
      await tester.tap(
        find.byKey(SettingsAppearanceSection.preloadIncreaseKey),
      );
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('仅 WiFi 下预加载与整本下载包含图片开关写回', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsDownloadCacheSection.preloadWifiOnlySwitchKey),
            )
            .value,
        isTrue,
      );
      await tester.tap(
        find.byKey(SettingsDownloadCacheSection.preloadWifiOnlySwitchKey),
      );
      await tester.pumpAndSettle();
      expect(changes.last.preloadWifiOnly, isFalse);

      expect(
        tester
            .widget<Switch>(
              find.byKey(SettingsDownloadCacheSection.includeImagesSwitchKey),
            )
            .value,
        isTrue,
      );
      await tester.tap(
        find.byKey(SettingsDownloadCacheSection.includeImagesSwitchKey),
      );
      await tester.pumpAndSettle();
      expect(changes.last.downloadIncludeImages, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('图片下载并发 1..8 步进写回与下界禁用', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults.copyWith(downloadImageConcurrency: 1),
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        _textOf(tester, SettingsDownloadCacheSection.concurrencyValueKey),
        '1',
      );
      expect(
        _buttonOnPressed(
          tester,
          SettingsDownloadCacheSection.concurrencyDecreaseKey,
        ),
        isNull,
      );
      await tester.tap(find.byKey(SettingsDownloadCacheSection.concurrencyIncreaseKey));
      await tester.pumpAndSettle();
      expect(changes.last.downloadImageConcurrency, 2);
      expect(changes.last.downloadIncludeImages, isTrue);
      expect(
        _textOf(tester, SettingsDownloadCacheSection.concurrencyValueKey),
        '2',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('图片下载并发到 8 上界时上界按钮禁用', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults.copyWith(downloadImageConcurrency: 8),
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      expect(
        _textOf(tester, SettingsDownloadCacheSection.concurrencyValueKey),
        '8',
      );
      expect(
        _buttonOnPressed(
          tester,
          SettingsDownloadCacheSection.concurrencyIncreaseKey,
        ),
        isNull,
      );
      await tester.tap(find.byKey(SettingsDownloadCacheSection.concurrencyIncreaseKey));
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('固定保留与可淘汰图片上限选择控件写回对应字段', (tester) async {
      final changes = await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsDownloadCacheSection(settings: settings, onChanged: onChanged),
      );

      tester
          .widget<DropdownButton<int>>(
            find.byKey(SettingsDownloadCacheSection.pinnedLimitDropdownKey),
          )
          .onChanged!(2 * 1024 * 1024 * 1024);
      await tester.pumpAndSettle();
      expect(changes.last.imagePinnedMaxBytes, 2 * 1024 * 1024 * 1024);
      expect(changes.last.imageCacheMaxBytes, 512 * 1024 * 1024);

      tester
          .widget<DropdownButton<int>>(
            find.byKey(SettingsDownloadCacheSection.evictableLimitDropdownKey),
          )
          .onChanged!(1024 * 1024 * 1024);
      await tester.pumpAndSettle();
      expect(changes.last.imageCacheMaxBytes, 1024 * 1024 * 1024);
      expect(changes.last.imagePinnedMaxBytes, 2 * 1024 * 1024 * 1024);
      expect(tester.takeException(), isNull);
    });

    testWidgets('缓存管理入口行显示占用摘要并触发打开回调', (tester) async {
      var opened = 0;
      await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) => SettingsDownloadCacheSection(
          settings: settings,
          onChanged: onChanged,
          cacheLabel: '824 MiB',
          onOpenCache: () async {
            opened++;
          },
        ),
      );

      expect(find.byKey(SettingsDownloadCacheSection.cacheRowKey), findsOneWidget);
      expect(find.text('824 MiB'), findsOneWidget);
      await tester.tap(find.byKey(SettingsDownloadCacheSection.cacheRowKey));
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('缓存管理页打开期间重复点击入口只触发一次', (tester) async {
      var opened = 0;
      final gate = Completer<void>();
      await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) => SettingsDownloadCacheSection(
          settings: settings,
          onChanged: onChanged,
          cacheLabel: '824 MiB',
          onOpenCache: () {
            opened++;
            return gate.future;
          },
        ),
      );

      await tester.tap(find.byKey(SettingsDownloadCacheSection.cacheRowKey));
      await tester.pump();
      await tester.tap(find.byKey(SettingsDownloadCacheSection.cacheRowKey));
      await tester.pump();
      expect(opened, 1, reason: '打开中忽略重复点击');
      gate.complete();
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清理返回后入口摘要重读刷新：不再停留打开设置时的旧占用', (tester) async {
      var label = '824 MiB';
      final gate = Completer<void>();
      await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) => SettingsDownloadCacheSection(
          settings: settings,
          onChanged: onChanged,
          cacheLabel: '824 MiB',
          cacheLabelReader: () async => label,
          onOpenCache: () => gate.future,
        ),
      );

      expect(find.text('824 MiB'), findsOneWidget);
      // 管理页里清理完成：占用变为 412 MiB，管理页关闭后入口应重读摘要。
      label = '412 MiB';
      await tester.tap(find.byKey(SettingsDownloadCacheSection.cacheRowKey));
      await tester.pump();
      expect(find.text('824 MiB'), findsOneWidget, reason: '管理页未关闭前不刷新');
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('412 MiB'), findsOneWidget);
      expect(find.text('824 MiB'), findsNothing);
      // 上限提示说明固定保留不因调低上限被删除、可淘汰按最久未使用淘汰。
      expect(
        find.text(
          '固定保留与可淘汰图片分开计配额；固定保留图片不因调低上限被删除，'
          '可淘汰图片会按最久未使用淘汰。',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('外观与阅读分组不再渲染预加载章节数行（迁移后原位置不存在）', (tester) async {
      await _pumpSection(
        tester,
        ReaderSettings.moduDefaults,
        (settings, onChanged) =>
            SettingsAppearanceSection(settings: settings, onChanged: onChanged),
      );

      expect(find.byKey(SettingsAppearanceSection.sectionKey), findsOneWidget);
      expect(find.byKey(SettingsAppearanceSection.preloadRowKey), findsNothing);
      expect(find.byKey(SettingsAppearanceSection.preloadValueKey), findsNothing);
      expect(find.text('预加载章数'), findsNothing);
      expect(find.text('预加载章节数'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
