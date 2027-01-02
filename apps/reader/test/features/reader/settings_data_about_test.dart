import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/settings_data_about_section.dart';
import 'package:legado_cross/features/reader/presentation/settings_page.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';
import 'package:material_ui/material_ui.dart';

/// 挂载单个设置分组内容并统一视口与主题。
Future<void> _pumpSection(WidgetTester tester, Widget child) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(600, 1600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: child,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('书源与数据分组', () {
    testWidgets('渲染书源管理、书源草案与可选缓存入口及状态', (tester) async {
      await _pumpSection(
        tester,
        const SettingsSourcesSection(
          sourceCount: 3,
          draftCount: 2,
          cacheLabel: '86 MB',
        ),
      );

      expect(find.byKey(SettingsSourcesSection.sectionKey), findsOneWidget);
      expect(find.byKey(SettingsSourcesSection.sourcesRowKey), findsOneWidget);
      expect(find.byKey(SettingsSourcesSection.draftsRowKey), findsOneWidget);
      expect(find.byKey(SettingsSourcesSection.cacheRowKey), findsOneWidget);
      expect(find.byKey(SettingsSourcesSection.hintKey), findsOneWidget);

      expect(find.text('书源管理'), findsOneWidget);
      expect(find.text('3 个'), findsOneWidget);
      expect(find.text('书源草案'), findsOneWidget);
      expect(find.text('2 份'), findsOneWidget);
      expect(find.text('缓存管理'), findsOneWidget);
      expect(find.text('86 MB'), findsOneWidget);
      expect(find.text('书源草案由 dsh Agent 通过 MCP 创建；确认保存只在本机 UI 进行。'), findsOneWidget);
      expect(find.byKey(SettingsSourcesSection.draftsPreviewKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未提供缓存文案与回调时不渲染缓存入口', (tester) async {
      await _pumpSection(
        tester,
        const SettingsSourcesSection(sourceCount: 0, draftCount: 0),
      );

      expect(find.byKey(SettingsSourcesSection.cacheRowKey), findsNothing);
      expect(find.text('缓存管理'), findsNothing);
      expect(find.text('0 个'), findsOneWidget);
      expect(find.text('暂无'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('缺少计数且无控制器与仓库时状态显示占位符', (tester) async {
      await _pumpSection(tester, const SettingsSourcesSection());

      expect(find.text('—'), findsNWidgets(2));
      expect(find.byKey(SettingsSourcesSection.cacheRowKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点击书源管理、书源草案与缓存管理分别触发回调', (tester) async {
      var openedSources = 0;
      var openedDrafts = 0;
      var openedCache = 0;
      await _pumpSection(
        tester,
        SettingsSourcesSection(
          sourceCount: 1,
          draftCount: 0,
          cacheLabel: '12 MB',
          onOpenSources: () => openedSources++,
          onOpenDrafts: () => openedDrafts++,
          onOpenCache: () => openedCache++,
        ),
      );

      await tester.tap(find.byKey(SettingsSourcesSection.sourcesRowKey));
      await tester.pumpAndSettle();
      expect(openedSources, 1);
      expect(openedDrafts, 0);
      expect(openedCache, 0);

      await tester.tap(find.byKey(SettingsSourcesSection.draftsRowKey));
      await tester.pumpAndSettle();
      expect(openedDrafts, 1);
      // 提供 onOpenDrafts 时不在原地展开草案预览。
      expect(find.byKey(SettingsSourcesSection.draftsPreviewKey), findsNothing);

      await tester.tap(find.byKey(SettingsSourcesSection.cacheRowKey));
      await tester.pumpAndSettle();
      expect(openedCache, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('仅有缓存文案而没有回调时入口仍渲染且点击不抛错', (tester) async {
      await _pumpSection(
        tester,
        const SettingsSourcesSection(sourceCount: 1, cacheLabel: '5 MB'),
      );

      expect(find.byKey(SettingsSourcesSection.cacheRowKey), findsOneWidget);
      await tester.tap(find.byKey(SettingsSourcesSection.cacheRowKey));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('未提供 onOpenDrafts 时点击草案行原地展开只读预览', (tester) async {
      await _pumpSection(
        tester,
        const SettingsSourcesSection(draftCount: 0),
      );

      expect(find.byKey(SettingsSourcesSection.draftsPreviewKey), findsNothing);
      await tester.tap(find.byKey(SettingsSourcesSection.draftsRowKey));
      await tester.pumpAndSettle();

      expect(find.byKey(SettingsSourcesSection.draftsPreviewKey), findsOneWidget);
      expect(find.text('草案预览'), findsOneWidget);
      expect(find.text('未接入书源草案控制器，无法预览草案内容。'), findsOneWidget);

      await tester.tap(find.byKey(SettingsSourcesSection.draftsRowKey));
      await tester.pumpAndSettle();
      expect(find.byKey(SettingsSourcesSection.draftsPreviewKey), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('关于分组', () {
    testWidgets('渲染关于墨读与开源许可入口及版本状态', (tester) async {
      await _pumpSection(
        tester,
        const SettingsAboutSection(
          version: AppVersion('1.2.3', 45),
        ),
      );

      expect(find.byKey(SettingsAboutSection.sectionKey), findsOneWidget);
      expect(find.byKey(SettingsAboutSection.aboutRowKey), findsOneWidget);
      expect(find.byKey(SettingsAboutSection.licensesRowKey), findsOneWidget);
      expect(find.text('关于墨读'), findsOneWidget);
      expect(find.text('产品信息与当前版本'), findsOneWidget);
      expect(find.text('1.2.3（build 45）'), findsOneWidget);
      expect(find.text('开源许可'), findsOneWidget);
      expect(find.text('应用与运行时第三方许可'), findsOneWidget);
      expect(find.byKey(SettingsAboutSection.infoKey), findsNothing);
      expect(
        find.text('检查应用更新保留在「应用更新」分组；本组只展示产品、版本与许可信息。'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('版本未知时状态显示查看', (tester) async {
      await _pumpSection(tester, const SettingsAboutSection());

      expect(find.text('查看'), findsNWidgets(2));
      await tester.tap(find.byKey(SettingsAboutSection.aboutRowKey));
      await tester.pumpAndSettle();
      expect(find.byKey(SettingsAboutSection.infoKey), findsOneWidget);
      expect(find.text('—'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('未提供 onOpenAbout 时点击关于墨读展开产品信息', (tester) async {
      await _pumpSection(
        tester,
        const SettingsAboutSection(version: AppVersion('1.2.3', 45)),
      );

      await tester.tap(find.byKey(SettingsAboutSection.aboutRowKey));
      await tester.pumpAndSettle();

      expect(find.byKey(SettingsAboutSection.infoKey), findsOneWidget);
      expect(find.text('产品信息'), findsOneWidget);
      expect(find.text('应用名称'), findsOneWidget);
      expect(find.text('墨读'), findsOneWidget);
      expect(find.text('当前版本'), findsOneWidget);
      expect(find.text('1.2.3（build 45）'), findsNWidgets(2));
      expect(find.text('构建号'), findsOneWidget);
      expect(find.text('45'), findsOneWidget);
      expect(
        find.text('本地优先的阅读应用：书源、发现、书架、阅读样式与内置 AI 助手（dsh）。'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(SettingsAboutSection.aboutRowKey));
      await tester.pumpAndSettle();
      expect(find.byKey(SettingsAboutSection.infoKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('自定义 onOpenAbout 与 onOpenLicenses 回调优先于缺省行为', (tester) async {
      var openedAbout = 0;
      var openedLicenses = 0;
      await _pumpSection(
        tester,
        SettingsAboutSection(
          version: const AppVersion('1.2.3', null),
          onOpenAbout: () => openedAbout++,
          onOpenLicenses: () => openedLicenses++,
        ),
      );

      await tester.tap(find.byKey(SettingsAboutSection.aboutRowKey));
      await tester.pumpAndSettle();
      expect(openedAbout, 1);
      expect(find.byKey(SettingsAboutSection.infoKey), findsNothing);
      expect(find.text('1.2.3'), findsOneWidget);

      await tester.tap(find.byKey(SettingsAboutSection.licensesRowKey));
      await tester.pumpAndSettle();
      expect(openedLicenses, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未注入 onOpenLogs 时日志与诊断行保留、整行禁用并提示未接入', (tester) async {
      await _pumpSection(
        tester,
        const SettingsAboutSection(version: AppVersion('1.2.3', 45)),
      );

      expect(find.byKey(SettingsAboutSection.logsRowKey), findsOneWidget);
      final licensesTop = tester
          .getTopLeft(find.byKey(SettingsAboutSection.licensesRowKey))
          .dy;
      final logsTop = tester
          .getTopLeft(find.byKey(SettingsAboutSection.logsRowKey))
          .dy;
      expect(logsTop, greaterThan(licensesTop));
      expect(find.text('日志与诊断'), findsOneWidget);
      expect(find.text('当前版本尚未接入本地诊断'), findsOneWidget);
      expect(find.text('管理本地记录与诊断包'), findsNothing);
      // 未接入时不显示「查看」状态与尾部箭头（本用例版本已知，仅许可行显示「查看」）。
      expect(find.text('查看'), findsOneWidget);
      // 整行禁用：点击不触发任何动作、不抛异常。
      await tester.tap(
        find.byKey(SettingsAboutSection.logsRowKey),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(SettingsAboutSection.infoKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('注入 onOpenLogs 后日志与诊断行可点并触发回调', (tester) async {
      var openedLogs = 0;
      await _pumpSection(
        tester,
        SettingsAboutSection(onOpenLogs: () => openedLogs++),
      );

      expect(find.text('管理本地记录与诊断包'), findsOneWidget);
      expect(find.text('当前版本尚未接入本地诊断'), findsNothing);
      await tester.tap(find.byKey(SettingsAboutSection.logsRowKey));
      await tester.pumpAndSettle();
      expect(openedLogs, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('settingsDataAboutSection 按分组注入', () {
    testWidgets('书源与数据分组返回书源分组组件', (tester) async {
      await _pumpSection(
        tester,
        settingsDataAboutSection(
          SettingsGroupId.sources,
          cacheLabel: '86 MB',
        )!,
      );

      expect(find.byType(SettingsSourcesSection), findsOneWidget);
      expect(find.byKey(SettingsSourcesSection.sourcesRowKey), findsOneWidget);
      expect(find.byKey(SettingsSourcesSection.cacheRowKey), findsOneWidget);
      expect(find.text('86 MB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('关于分组返回关于分组组件并透传版本与回调', (tester) async {
      var openedLicenses = 0;
      var openedLogs = 0;
      await _pumpSection(
        tester,
        settingsDataAboutSection(
          SettingsGroupId.about,
          version: const AppVersion('2.0.0', 7),
          onOpenLicenses: () => openedLicenses++,
          onOpenLogs: () => openedLogs++,
        )!,
      );

      expect(find.byType(SettingsAboutSection), findsOneWidget);
      expect(find.text('2.0.0（build 7）'), findsOneWidget);
      await tester.tap(find.byKey(SettingsAboutSection.licensesRowKey));
      await tester.pumpAndSettle();
      expect(openedLicenses, 1);
      await tester.tap(find.byKey(SettingsAboutSection.logsRowKey));
      await tester.pumpAndSettle();
      expect(openedLogs, 1);
      expect(tester.takeException(), isNull);
    });

    test('其余五个分组返回 null', () {
      expect(settingsDataAboutSection(SettingsGroupId.appearance), isNull);
      expect(settingsDataAboutSection(SettingsGroupId.navigation), isNull);
      expect(settingsDataAboutSection(SettingsGroupId.agent), isNull);
      expect(settingsDataAboutSection(SettingsGroupId.appUpdate), isNull);
      expect(
        settingsDataAboutSection(SettingsGroupId.readDownloadCache),
        isNull,
      );
    });
  });
}
