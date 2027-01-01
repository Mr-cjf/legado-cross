/// 统一设置页「外观与阅读」与「导航」偏好分组内容。
///
/// 本文件只提供可嵌入的设置分组组件，不改动设置骨架、阅读页或壳层：
/// - [SettingsAppearanceSection]：夜间模式、阅读样式（展开复用 [ReaderStylePanel]）、
///   预加载章数（-/+ 步进，0 表示关闭）；
/// - [SettingsNavigationSection]：侧边栏位置（复用 [showSidebarHandDialog]）、悬浮抽屉说明；
/// - [settingsPreferencesSection]：按 [SettingsGroupId] 返回对应分组内容，供 S8 组装注入。
///
/// 两个分组都是受控组件：只读入 `settings`，把用户操作通过 `onChanged` 交回
/// 调用方持久化（如 `ReaderController.updateSettings`），自身不保存设置值。
///
/// 夜间模式的口径：壳层当前固定为暗色主题（`buildShelfTheme`），阅读页顶栏的
/// 亮度切换只是会话内的临时覆盖（`ReaderPage._brightnessOverride`），不能代表
/// 全局偏好。因此这里以持久化的 [ReaderSettings.themeId] 为准：开启写入
/// [ReaderThemeId.night]，关闭恢复上次的亮色主题（默认纸白）。该值与阅读样式
/// 面板的纸张选项同源，打开阅读页时按它初始化纸张。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/reader_settings.dart';
import 'reader_style_panel.dart';
import 'reader_theme.dart';
import 'settings_page.dart';
import 'sidebar_navigation.dart';

// ---------------------------------------------------------------------------
// 夜间模式纯函数
// ---------------------------------------------------------------------------

/// 夜间模式是否开启：以持久化的阅读主题 [ReaderSettings.themeId] 为准。
bool isReaderNightModeEnabled(ReaderSettings settings) =>
    settings.themeId == ReaderThemeId.night;

/// 取亮色主题：夜间模式开启时回退到 [fallback]（默认纸白）。
ReaderThemeId readerLightThemeOf(
  ReaderSettings settings, {
  ReaderThemeId fallback = ReaderThemeId.paper,
}) {
  final themeId = settings.themeId;
  if (themeId != ReaderThemeId.night) return themeId;
  return fallback == ReaderThemeId.night ? ReaderThemeId.paper : fallback;
}

/// 切换夜间模式后的设置：开启切到夜读，关闭恢复 [lightTheme]（夜间值回退纸白）。
ReaderSettings readerSettingsWithNightMode(
  ReaderSettings settings, {
  required bool enabled,
  ReaderThemeId lightTheme = ReaderThemeId.paper,
}) {
  if (enabled) return settings.copyWith(themeId: ReaderThemeId.night);
  return settings.copyWith(
    themeId: lightTheme == ReaderThemeId.night
        ? ReaderThemeId.paper
        : lightTheme,
  );
}

// ---------------------------------------------------------------------------
// 外观与阅读
// ---------------------------------------------------------------------------

/// 「外观与阅读」偏好分组：夜间模式与阅读样式。
///
/// - 夜间模式行原地切换持久化主题（见库注释的边界说明），状态显示「已开启 /
///   未开启」，开关仅作展示，整行点击即可切换；
/// - 阅读样式行显示当前字号（如 `20 px`），点击展开复用 [ReaderStylePanel]，
///   面板内字号、行距、纸张等修改直接通过 [onChanged] 写回同一份设置；再次点击
///   收起。
/// - 预加载章数行显示当前值（`N 章` / `关闭`），用 -/+ 在 0..24 间步进，
///   修改立即通过 [onChanged] 写回并在下次读完当前章后生效。
///
/// 设计稿里的「演示书库」仅 Web 原型提供，Flutter 端不渲染。
class SettingsAppearanceSection extends StatefulWidget {
  const SettingsAppearanceSection({
    super.key,
    required this.settings,
    required this.onChanged,
  });

  /// 当前持久化的阅读设置（由调用方持有并持久化）。
  final ReaderSettings settings;

  /// 用户修改后的新设置；调用方需持久化并重建组件。
  final ValueChanged<ReaderSettings> onChanged;

  static const ValueKey<String> sectionKey = ValueKey<String>(
    'settings-appearance-section',
  );
  static const ValueKey<String> nightModeRowKey = ValueKey<String>(
    'settings-appearance-night-mode',
  );
  static const ValueKey<String> nightModeSwitchKey = ValueKey<String>(
    'settings-appearance-night-switch',
  );
  static const ValueKey<String> nightModeHintKey = ValueKey<String>(
    'settings-appearance-night-hint',
  );
  static const ValueKey<String> readingStyleRowKey = ValueKey<String>(
    'settings-appearance-reading-style',
  );
  static const ValueKey<String> stylePanelKey = ValueKey<String>(
    'settings-appearance-style-panel',
  );
  static const ValueKey<String> preloadRowKey = ValueKey<String>(
    'settings-appearance-preload',
  );
  static const ValueKey<String> preloadDecreaseKey = ValueKey<String>(
    'settings-appearance-preload-decrease',
  );
  static const ValueKey<String> preloadValueKey = ValueKey<String>(
    'settings-appearance-preload-value',
  );
  static const ValueKey<String> preloadIncreaseKey = ValueKey<String>(
    'settings-appearance-preload-increase',
  );
  static const ValueKey<String> preloadHintKey = ValueKey<String>(
    'settings-appearance-preload-hint',
  );

  @override
  State<SettingsAppearanceSection> createState() =>
      _SettingsAppearanceSectionState();
}

class _SettingsAppearanceSectionState extends State<SettingsAppearanceSection> {
  /// 上次的亮色主题：关闭夜间模式时恢复。
  ///
  /// 在 [initState] 初始化（字段初始化时 `widget` 尚不可用）；外部设置切到
  /// 非夜间主题时同步，避免在样式面板里改过纸张后丢失恢复值。
  late ReaderThemeId _lightTheme;
  bool _styleExpanded = false;

  @override
  void initState() {
    super.initState();
    _lightTheme = readerLightThemeOf(widget.settings);
  }

  @override
  void didUpdateWidget(covariant SettingsAppearanceSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.settings.themeId != ReaderThemeId.night) {
      _lightTheme = widget.settings.themeId;
    }
  }

  void _onNightModePressed() {
    final settings = widget.settings;
    if (isReaderNightModeEnabled(settings)) {
      widget.onChanged(
        readerSettingsWithNightMode(
          settings,
          enabled: false,
          lightTheme: _lightTheme,
        ),
      );
      return;
    }
    _lightTheme = settings.themeId;
    widget.onChanged(readerSettingsWithNightMode(settings, enabled: true));
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    final palette = ModuPalette.of(context);
    final nightMode = isReaderNightModeEnabled(settings);
    return Column(
      key: SettingsAppearanceSection.sectionKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _PreferenceRow(
          key: SettingsAppearanceSection.nightModeRowKey,
          icon: Icons.dark_mode_outlined,
          title: '夜间模式',
          subtitle: '切换阅读主题明暗',
          status: nightMode ? '已开启' : '未开启',
          onTap: _onNightModePressed,
          trailing: ExcludeFocus(
            child: IgnorePointer(
              child: Switch(
                key: SettingsAppearanceSection.nightModeSwitchKey,
                value: nightMode,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
        _rowDivider(palette),
        _PreferenceRow(
          key: SettingsAppearanceSection.readingStyleRowKey,
          icon: Icons.text_fields,
          title: '阅读样式',
          subtitle: '字体、行距与纸张',
          status: '${settings.fontSize.round()} px',
          chevron: _styleExpanded ? Icons.expand_less : Icons.expand_more,
          onTap: () => setState(() => _styleExpanded = !_styleExpanded),
        ),
        if (_styleExpanded) ...<Widget>[
          const SizedBox(height: 4),
          Container(
            key: SettingsAppearanceSection.stylePanelKey,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: palette.line),
            ),
            // 不传会话级 paperPreferences：面板内选纸张直接写回持久化 themeId。
            child: ReaderStylePanel(
              settings: settings,
              onChanged: widget.onChanged,
              showHeader: false,
              brightness: ReaderPaper.fromThemeId(settings.themeId).brightness,
            ),
          ),
          const SizedBox(height: 6),
        ],
        _rowDivider(palette),
        _PreloadChaptersRow(
          key: SettingsAppearanceSection.preloadRowKey,
          count: settings.preloadChapterCount,
          palette: palette,
          onChanged: (next) =>
              widget.onChanged(settings.copyWith(preloadChapterCount: next)),
        ),
        const _HintText(
          '后台预加载的章节写入本地缓存，可离线阅读；0 表示关闭，修改立即保存。',
          key: SettingsAppearanceSection.preloadHintKey,
        ),
        const _HintText(
          '夜间模式保存为全局阅读主题偏好；阅读页内临时切换亮度不会改写这里。',
          key: SettingsAppearanceSection.nightModeHintKey,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 导航
// ---------------------------------------------------------------------------

/// 「导航」偏好分组：侧边栏位置（手别偏好）与悬浮抽屉操作说明。
///
/// - 侧边栏位置行显示当前手别（左手 / 右手），点击复用现有
///   [showSidebarHandDialog]，选择后把 `sidebarHand` 写回共享设置，由调用方
///   持久化后让书架、壳层与设置面板一并镜像；
/// - 悬浮抽屉行展开说明：内容区任意位置横向滑动为主入口（左手向右、右手
///   向左，阅读页不启用中间横滑），顶栏菜单按钮与边缘把手（点击 / 向内拖动）
///   为辅助入口；关闭走抽屉内收起、反向滑动、选中后自动收起与桌面 Esc，
///   点遮罩只隔离背景、不关闭抽屉。
class SettingsNavigationSection extends StatefulWidget {
  const SettingsNavigationSection({
    super.key,
    required this.settings,
    required this.onChanged,
  });

  /// 当前持久化的阅读设置（其中 `sidebarHand` 为共享手别偏好）。
  final ReaderSettings settings;

  /// 用户修改后的新设置；调用方需持久化并重建组件。
  final ValueChanged<ReaderSettings> onChanged;

  static const ValueKey<String> sectionKey = ValueKey<String>(
    'settings-navigation-section',
  );
  static const ValueKey<String> handRowKey = ValueKey<String>(
    'settings-navigation-hand',
  );
  static const ValueKey<String> drawerRowKey = ValueKey<String>(
    'settings-navigation-drawer',
  );
  static const ValueKey<String> drawerHelpKey = ValueKey<String>(
    'settings-navigation-drawer-help',
  );

  @override
  State<SettingsNavigationSection> createState() =>
      _SettingsNavigationSectionState();
}

class _SettingsNavigationSectionState extends State<SettingsNavigationSection> {
  bool _drawerHelpExpanded = false;

  void _openHandDialog() {
    unawaited(
      showSidebarHandDialog(
        context,
        hand: widget.settings.sidebarHand,
        onChanged: (next) {
          if (next == widget.settings.sidebarHand) return;
          widget.onChanged(widget.settings.copyWith(sidebarHand: next));
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Column(
      key: SettingsNavigationSection.sectionKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _PreferenceRow(
          key: SettingsNavigationSection.handRowKey,
          icon: Icons.view_sidebar_outlined,
          title: '侧边栏位置',
          subtitle: '按惯用手调整导航方向',
          status: widget.settings.sidebarHand.label,
          onTap: _openHandDialog,
        ),
        _rowDivider(palette),
        _PreferenceRow(
          key: SettingsNavigationSection.drawerRowKey,
          icon: Icons.info_outline,
          title: '悬浮抽屉',
          subtitle: '内容区横滑或菜单打开',
          status: '操作说明',
          chevron: _drawerHelpExpanded ? Icons.expand_less : Icons.expand_more,
          onTap: () =>
              setState(() => _drawerHelpExpanded = !_drawerHelpExpanded),
        ),
        if (_drawerHelpExpanded)
          Container(
            key: SettingsNavigationSection.drawerHelpKey,
            margin: const EdgeInsets.only(top: 4),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: palette.soft,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: palette.line),
            ),
            child: Text(
              '手机和平板在内容区任意位置横向滑动即可呼出抽屉：左手向右滑、'
              '右手向左滑，阅读页不启用中间横滑。也可点顶栏菜单按钮，'
              '或点击 / 向内拖动侧边缘把手。'
              '关闭：抽屉内收起按钮、反向滑动、选中条目后自动收起，桌面还可用 Esc；'
              '点遮罩不关闭。桌面保留常驻侧栏。',
              style: _sans(
                palette,
                size: 12.5,
                color: palette.text,
              ).copyWith(height: 1.55),
            ),
          ),
        const _HintText('手别修改写入共享设置后，书架与壳层立即镜像。'),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 按分组注入
// ---------------------------------------------------------------------------

/// 按设置分组返回偏好分组内容；不属于本文件的四个分组返回 null，由调用方注入。
///
/// 供统一设置页组装（`SettingsPage.groupContent`）直接使用：
/// ```dart
/// groupContent: (context, group) =>
///     settingsPreferencesSection(group, settings: settings, onChanged: onChanged)
///     ?? const SizedBox.shrink(),
/// ```
Widget? settingsPreferencesSection(
  SettingsGroupId group, {
  required ReaderSettings settings,
  required ValueChanged<ReaderSettings> onChanged,
}) {
  return switch (group) {
    SettingsGroupId.appearance => SettingsAppearanceSection(
      settings: settings,
      onChanged: onChanged,
    ),
    SettingsGroupId.navigation => SettingsNavigationSection(
      settings: settings,
      onChanged: onChanged,
    ),
    SettingsGroupId.agent ||
    SettingsGroupId.appUpdate ||
    SettingsGroupId.sources ||
    SettingsGroupId.about => null,
  };
}

// ---------------------------------------------------------------------------
// 偏好行与文字样式
// ---------------------------------------------------------------------------

/// 整行可点的偏好行：线性图标、标题、说明、当前状态与尾部控件 / 箭头。
class _PreferenceRow extends StatelessWidget {
  const _PreferenceRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.status,
    required this.onTap,
    this.chevron = Icons.chevron_right,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String status;
  final VoidCallback onTap;
  final IconData chevron;

  /// 右侧尾部控件（夜间模式开关）；为 null 时显示 [chevron]。
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return ModuAction(
      label: '$title，$status',
      onPressed: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kSettingsRowHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: palette.greenSoft,
                  border: Border.all(color: palette.line),
                ),
                child: Icon(icon, size: 18, color: palette.green),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      title,
                      style: _serif(palette, size: 16, weight: FontWeight.w700),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: _sans(palette, size: 12, color: palette.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Text(
                status,
                style: _sans(
                  palette,
                  size: 13,
                  weight: FontWeight.w600,
                  color: palette.green,
                ),
              ),
              const SizedBox(width: 6),
              trailing ?? Icon(chevron, size: 20, color: palette.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「预加载章数」行：显示当前值，用 -/+ 在 0..24 间步进（0 表示关闭）。
///
/// 取值范围与 [ReaderSettings.preloadChapterCount] 的合法区间一致；到达边界
/// 时对应按钮禁用。修改通过 [onChanged] 交回调用方持久化并生效。
class _PreloadChaptersRow extends StatelessWidget {
  const _PreloadChaptersRow({
    super.key,
    required this.count,
    required this.palette,
    required this.onChanged,
  });

  final int count;
  final ModuPalette palette;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final clamped = count.clamp(
      ReaderSettings.minPreloadChapterCount,
      ReaderSettings.maxPreloadChapterCount,
    );
    final canDecrease = clamped > ReaderSettings.minPreloadChapterCount;
    final canIncrease = clamped < ReaderSettings.maxPreloadChapterCount;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      child: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: palette.greenSoft,
              border: Border.all(color: palette.line),
            ),
            child: Icon(
              Icons.download_for_offline,
              size: 18,
              color: palette.green,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  '预加载章数',
                  style: _serif(palette, size: 16, weight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                Text(
                  '读完当前章后后台预取后续章节，0 为关闭',
                  style: _sans(palette, size: 12, color: palette.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          _RoundStepButton(
            key: SettingsAppearanceSection.preloadDecreaseKey,
            // 与阅读样式面板的 -/+ 图标区分：避免同一分组内出现两个同名图标。
            icon: Icons.remove_circle_outline,
            tooltip: '减少预加载章数',
            palette: palette,
            onTap: canDecrease ? () => onChanged(clamped - 1) : null,
          ),
          SizedBox(
            width: 52,
            child: Center(
              child: Text(
                clamped == 0 ? '关闭' : '$clamped 章',
                key: SettingsAppearanceSection.preloadValueKey,
                style: _sans(
                  palette,
                  size: 13,
                  weight: FontWeight.w600,
                  color: palette.green,
                ),
              ),
            ),
          ),
          _RoundStepButton(
            key: SettingsAppearanceSection.preloadIncreaseKey,
            icon: Icons.add_circle_outline,
            tooltip: '增加预加载章数',
            palette: palette,
            onTap: canIncrease ? () => onChanged(clamped + 1) : null,
          ),
        ],
      ),
    );
  }
}

/// 圆角步进按钮：与阅读样式面板的 -/+ 按钮保持同一设计语言。
class _RoundStepButton extends StatelessWidget {
  const _RoundStepButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final ModuPalette palette;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, size: 19, color: enabled ? palette.text : palette.line),
      style: IconButton.styleFrom(
        backgroundColor: palette.paper,
        disabledBackgroundColor: palette.paper.withValues(alpha: 0.5),
        side: BorderSide(color: palette.line),
        minimumSize: const Size.square(kModuMinTapTarget),
        padding: EdgeInsets.zero,
      ),
    );
  }
}

class _HintText extends StatelessWidget {
  const _HintText(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
      child: Text(
        text,
        style: _sans(
          palette,
          size: 12,
          color: palette.muted,
        ).copyWith(height: 1.5),
      ),
    );
  }
}

Widget _rowDivider(ModuPalette palette) {
  return Divider(height: 1, thickness: 1, color: palette.line);
}

TextStyle _sans(
  ModuPalette palette, {
  double size = 14,
  FontWeight weight = FontWeight.w400,
  Color? color,
}) {
  return TextStyle(
    fontFamily: kShelfSansFallback.first,
    fontFamilyFallback: kShelfSansFallback,
    fontSize: size,
    fontWeight: weight,
    color: color ?? palette.text,
    height: 1.4,
  );
}

TextStyle _serif(
  ModuPalette palette, {
  double size = 16,
  FontWeight weight = FontWeight.w700,
  Color? color,
}) {
  return TextStyle(
    fontFamily: kReaderSerifFallback.first,
    fontFamilyFallback: kReaderSerifFallback,
    fontSize: size,
    fontWeight: weight,
    color: color ?? palette.ink,
    height: 1.3,
  );
}
