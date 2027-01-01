import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/settings_page.dart';
import 'package:material_ui/material_ui.dart';

/// 挂载设置页并统一视口、字号缩放与主题。
Future<void> _pump(
  WidgetTester tester,
  Widget page, {
  Size size = const Size(400, 800),
  double textScale = 1.0,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        );
      },
      home: page,
    ),
  );
  await tester.pumpAndSettle();
}

/// 调整视口宽度并重建（同一 State，用于跨档重建校验）。
Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pumpAndSettle();
}

SettingsGroupContentBuilder _injectedContent() {
  return (context, group) => Text(
    '注入内容 · ${group.label}',
    key: ValueKey<String>('injected-${group.id}'),
  );
}

void main() {
  group('骨架纯函数契约', () {
    test('七组目录顺序固定，来源参数 id 可解析', () {
      expect(SettingsGroupId.values.map((g) => g.label).toList(), [
        '外观与阅读',
        '导航',
        'Agent 与运行时',
        '应用更新',
        '阅读下载与缓存',
        '书源与数据',
        '关于',
      ]);
      expect(SettingsGroupId.fromId('appearance'), SettingsGroupId.appearance);
      expect(SettingsGroupId.fromId('nav'), SettingsGroupId.navigation);
      expect(SettingsGroupId.fromId('agent'), SettingsGroupId.agent);
      expect(SettingsGroupId.fromId('app'), SettingsGroupId.appUpdate);
      expect(
        SettingsGroupId.fromId('downloadCache'),
        SettingsGroupId.readDownloadCache,
      );
      expect(SettingsGroupId.fromId('sources'), SettingsGroupId.sources);
      expect(SettingsGroupId.fromId('about'), SettingsGroupId.about);
      expect(SettingsGroupId.fromId('unknown'), isNull);
      expect(SettingsGroupId.fromId(null), isNull);
      expect(SettingsGroupId.fromId('  AGENT '), SettingsGroupId.agent);
    });

    test('返回规则：目录/快捷详情退出，普通详情与外部无来源回目录', () {
      expect(
        settingsBackAction(selected: null, shortcutGroup: null),
        SettingsBackAction.exit,
      );
      expect(
        settingsBackAction(
          selected: SettingsGroupId.agent,
          shortcutGroup: SettingsGroupId.agent,
        ),
        SettingsBackAction.exit,
      );
      expect(
        settingsBackAction(
          selected: SettingsGroupId.agent,
          shortcutGroup: null,
        ),
        SettingsBackAction.showDirectory,
      );
      expect(
        settingsBackAction(
          selected: SettingsGroupId.about,
          shortcutGroup: SettingsGroupId.agent,
        ),
        SettingsBackAction.showDirectory,
      );
    });

    test('三档外壳按 600 / 1200 分档', () {
      expect(settingsShellFor(0), SettingsShell.compact);
      expect(settingsShellFor(599), SettingsShell.compact);
      expect(settingsShellFor(600), SettingsShell.medium);
      expect(settingsShellFor(1199), SettingsShell.medium);
      expect(settingsShellFor(1200), SettingsShell.expanded);
    });
  });

  testWidgets('目录列出七个分组，点击进入注入详情，返回先回目录再关闭', (tester) async {
    var closed = 0;
    final selected = <SettingsGroupId?>[];
    await _pump(
      tester,
      SettingsPage(
        groupContent: _injectedContent(),
        onSelectedGroupChanged: selected.add,
        onClose: () => closed++,
      ),
    );

    expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
    expect(SettingsGroupId.values, hasLength(7));
    for (final group in SettingsGroupId.values) {
      expect(
        find.byKey(ValueKey<String>('settings-group-${group.id}')),
        findsOneWidget,
      );
      expect(find.text(group.label), findsOneWidget);
    }

    // 点「导航」进入注入内容。
    await tester.tap(find.byKey(const ValueKey('settings-group-nav')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-detail-nav')), findsOneWidget);
    expect(find.byKey(const ValueKey('injected-nav')), findsOneWidget);
    expect(find.text('注入内容 · 导航'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-directory')), findsNothing);
    expect(selected, [SettingsGroupId.navigation]);
    expect(tester.takeException(), isNull);

    // 普通返回：先回设置目录，不关闭设置。
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
    expect(closed, 0);
    expect(selected.last, isNull);

    // 目录上再返回：关闭设置。
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快捷入口带 group id 直达分组，返回直接回来源', (tester) async {
    var closed = 0;
    await _pump(
      tester,
      SettingsPage(
        request: const SettingsRequest(
          groupId: 'agent',
          source: SettingsEntrySource.assistant,
          triggerLabel: '助手 · 连接服务',
        ),
        groupContent: _injectedContent(),
        onClose: () => closed++,
      ),
    );

    expect(find.byKey(const ValueKey('settings-detail-agent')), findsOneWidget);
    expect(find.text('注入内容 · Agent 与运行时'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-directory')), findsNothing);

    // 返回按钮的读屏名称指明去向来源。
    final back = tester.widget<ModuAction>(
      find.byKey(const ValueKey('settings-back')),
    );
    expect(back.label, '返回助手');

    // 快捷返回：直接退出设置，不回目录。
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(find.byKey(const ValueKey('settings-directory')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外部无来源带分组：返回先回设置目录，再返回才关闭', (tester) async {
    var closed = 0;
    await _pump(
      tester,
      SettingsPage(
        request: const SettingsRequest(
          groupId: 'app',
          source: SettingsEntrySource.external,
        ),
        groupContent: _injectedContent(),
        onClose: () => closed++,
      ),
    );

    expect(find.byKey(const ValueKey('settings-detail-app')), findsOneWidget);
    expect(find.text('注入内容 · 应用更新'), findsOneWidget);
    final back = tester.widget<ModuAction>(
      find.byKey(const ValueKey('settings-back')),
    );
    expect(back.label, '返回设置目录');

    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
    expect(closed, 0);

    // 目录内再进入另一个分组，返回仍是普通返回（回目录）。
    await tester.tap(find.byKey(const ValueKey('settings-group-about')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-detail-about')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
    expect(closed, 0);

    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未知 group id 落回设置目录；未注入内容显示占位（不接业务面板）', (tester) async {
    await _pump(
      tester,
      const SettingsPage(
        request: SettingsRequest(
          groupId: 'nope',
          source: SettingsEntrySource.external,
        ),
      ),
    );

    expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-detail-agent')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('settings-group-agent')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-detail-agent')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-placeholder-agent')),
      findsOneWidget,
    );
    expect(find.text('Agent 与运行时 · 内容待接入'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('三档外壳：手机全屏、平板最大宽 640 高 86%、桌面 420 侧滑按手别镜像', (tester) async {
    // 手机 390：compact 全屏路由，无面板遮罩。
    await _pump(
      tester,
      SettingsPage(groupContent: _injectedContent()),
      size: const Size(390, 800),
    );
    final compact = find.byKey(const ValueKey('settings-shell-compact'));
    expect(compact, findsOneWidget);
    expect(find.byType(Scaffold), findsOneWidget);
    expect(tester.getRect(compact), const Rect.fromLTWH(0, 0, 390, 800));
    expect(find.byKey(const ValueKey('settings-shell-medium')), findsNothing);
    expect(find.byKey(const ValueKey('settings-shell-expanded')), findsNothing);
    expect(tester.takeException(), isNull);

    // 平板 900×800：居中面板，最大宽 640，高 86%。
    await _resize(tester, const Size(900, 800));
    final medium = find.byKey(const ValueKey('settings-shell-medium'));
    expect(medium, findsOneWidget);
    expect(find.byType(Scaffold), findsNothing);
    final mediumRect = tester.getRect(medium);
    expect(mediumRect.width, 640);
    expect(mediumRect.height, moreOrLessEquals(800 * 0.86, epsilon: 0.01));
    expect(mediumRect.center.dx, moreOrLessEquals(450, epsilon: 0.01));
    expect(tester.takeException(), isNull);

    // 桌面 1280×800，左手：420 宽侧滑面板贴左。
    await _resize(tester, const Size(1280, 800));
    final expanded = find.byKey(const ValueKey('settings-shell-expanded'));
    expect(expanded, findsOneWidget);
    expect(find.byKey(const ValueKey('settings-shell-medium')), findsNothing);
    final leftRect = tester.getRect(expanded);
    expect(leftRect.width, 420);
    expect(leftRect.height, 800);
    expect(leftRect.left, 0);
    expect(leftRect.right, 420);
    expect(tester.takeException(), isNull);

    // 换手（右手）：同一选中状态下面板镜像贴右。
    await _pump(
      tester,
      SettingsPage(hand: SidebarHand.right, groupContent: _injectedContent()),
      size: const Size(1280, 800),
    );
    final rightRect = tester.getRect(
      find.byKey(const ValueKey('settings-shell-expanded')),
    );
    expect(rightRect.width, 420);
    expect(rightRect.right, 1280);
    expect(rightRect.left, 1280 - 420);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换分组后跨 599/600、1199/1200 重建不丢选中组', (tester) async {
    await _pump(
      tester,
      SettingsPage(groupContent: _injectedContent()),
      size: const Size(390, 800),
    );
    await tester.tap(find.byKey(const ValueKey('settings-group-sources')));
    await tester.pumpAndSettle();
    expect(find.text('注入内容 · 书源与数据'), findsOneWidget);

    const expectations = <(double, String)>[
      (599, 'settings-shell-compact'),
      (600, 'settings-shell-medium'),
      (900, 'settings-shell-medium'),
      (1199, 'settings-shell-medium'),
      (1200, 'settings-shell-expanded'),
      (1440, 'settings-shell-expanded'),
      (360, 'settings-shell-compact'),
    ];
    for (final (width, shellKey) in expectations) {
      await _resize(tester, Size(width, 800));
      expect(
        find.byKey(ValueKey<String>(shellKey)),
        findsOneWidget,
        reason: '$width 宽应为 $shellKey',
      );
      expect(
        find.byKey(const ValueKey('settings-detail-sources')),
        findsOneWidget,
        reason: '$width 宽应保留「书源与数据」选中组',
      );
      expect(
        find.text('注入内容 · 书源与数据'),
        findsOneWidget,
        reason: '$width 宽应保留注入内容',
      );
      expect(find.byKey(const ValueKey('settings-directory')), findsNothing);
      expect(tester.takeException(), isNull, reason: '$width 宽不应有布局异常');
    }

    // 跨档后返回仍按普通详情回目录。
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
    expect(find.text('注入内容 · 书源与数据'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机窄屏大字下目录与详情无溢出', (tester) async {
    await _pump(
      tester,
      SettingsPage(groupContent: _injectedContent()),
      size: const Size(320, 640),
      textScale: 1.6,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-group-appearance')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('settings-detail-appearance')),
      findsOneWidget,
    );
    expect(find.text('注入内容 · 外观与阅读'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('openSettingsPage 以全屏路由打开并直接返回', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => openSettingsPage(context),
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-directory')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-shell-compact')),
      findsOneWidget,
    );

    // 目录上返回 = 关闭设置：弹出路由回到来源页面。
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-directory')), findsNothing);
    expect(find.text('打开设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
