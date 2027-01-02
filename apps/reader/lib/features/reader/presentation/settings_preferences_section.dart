/// 统一设置页「外观与阅读」与「导航」偏好分组内容。
///
/// 本文件只提供可嵌入的设置分组组件，不改动设置骨架、阅读页或壳层：
/// - [SettingsAppearanceSection]：夜间模式、阅读样式（展开复用 [ReaderStylePanel]）、
///   多角色阅读（角色着色 / 朗读语速 / 自动朗读下一章）；
///   原「预加载章数」行已迁入「阅读下载与缓存」分组
///   （`SettingsDownloadCacheSection`），这里只保留 key 常量兼容既有测试；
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

/// 「外观与阅读」偏好分组：夜间模式、阅读样式与多角色阅读。
///
/// - 夜间模式行原地切换持久化主题（见库注释的边界说明），状态显示「已开启 /
///   未开启」，开关仅作展示，整行点击即可切换；
/// - 阅读样式行显示当前字号（如 `20 px`），点击展开复用 [ReaderStylePanel]，
///   面板内字号、行距、纸张等修改直接通过 [onChanged] 写回同一份设置；再次点击
///   收起。
/// - 「多角色阅读」分区：角色着色开关（`castTint`）、朗读语速滑块（`speechRate`,
///   0.5–2.0，步进 0.05）与自动朗读下一章开关（`speechAutoNextChapter`），
///   全部通过 [onChanged] 回写完整 [ReaderSettings]。
/// - 「预加载章数」已迁入「阅读下载与缓存」分组（U-46），本分组不再渲染该行，
///   避免重复入口；[preloadRowKey] 等常量保留给迁移后的行与既有测试引用。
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

  /// 「多角色阅读」分区标题。
  static const ValueKey<String> multiCastGroupKey = ValueKey<String>(
    'settings-appearance-multicast',
  );
  static const ValueKey<String> castTintRowKey = ValueKey<String>(
    'settings-appearance-cast-tint',
  );
  static const ValueKey<String> castTintSwitchKey = ValueKey<String>(
    'settings-appearance-cast-tint-switch',
  );
  static const ValueKey<String> speechRateRowKey = ValueKey<String>(
    'settings-appearance-speech-rate',
  );
  static const ValueKey<String> speechRateSliderKey = ValueKey<String>(
    'settings-appearance-speech-rate-slider',
  );
  static const ValueKey<String> speechRateValueKey = ValueKey<String>(
    'settings-appearance-speech-rate-value',
  );
  static const ValueKey<String> speechAutoNextRowKey = ValueKey<String>(
    'settings-appearance-speech-auto-next',
  );
  static const ValueKey<String> speechAutoNextSwitchKey = ValueKey<String>(
    'settings-appearance-speech-auto-next-switch',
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

  void _setCastTint(bool value) {
    final settings = widget.settings;
    if (settings.castTint == value) return;
    widget.onChanged(settings.copyWith(castTint: value));
  }

  void _setSpeechAutoNextChapter(bool value) {
    final settings = widget.settings;
    if (settings.speechAutoNextChapter == value) return;
    widget.onChanged(settings.copyWith(speechAutoNextChapter: value));
  }

  void _setSpeechRate(double value) {
    final settings = widget.settings;
    if (settings.speechRate == value) return;
    widget.onChanged(settings.copyWith(speechRate: value));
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
        const SizedBox(height: 12),
        const _GroupHeader(
          key: SettingsAppearanceSection.multiCastGroupKey,
          title: '多角色阅读',
        ),
        _PreferenceRow(
          key: SettingsAppearanceSection.castTintRowKey,
          icon: Icons.palette_outlined,
          title: '角色着色',
          subtitle: '按角色给对白着色，区分不同说话人',
          status: settings.castTint ? '开启' : '关闭',
          onTap: () => _setCastTint(!settings.castTint),
          trailing: Switch(
            key: SettingsAppearanceSection.castTintSwitchKey,
            value: settings.castTint,
            onChanged: _setCastTint,
          ),
        ),
        _rowDivider(palette),
        _SpeechRateRow(
          key: SettingsAppearanceSection.speechRateRowKey,
          value: settings.speechRate,
          onChanged: _setSpeechRate,
        ),
        _rowDivider(palette),
        _PreferenceRow(
          key: SettingsAppearanceSection.speechAutoNextRowKey,
          icon: Icons.skip_next_outlined,
          title: '自动朗读下一章',
          subtitle: '朗读到章末后自动接着朗读下一章',
          status: settings.speechAutoNextChapter ? '开启' : '关闭',
          onTap: () => _setSpeechAutoNextChapter(
            !settings.speechAutoNextChapter,
          ),
          trailing: Switch(
            key: SettingsAppearanceSection.speechAutoNextSwitchKey,
            value: settings.speechAutoNextChapter,
            onChanged: _setSpeechAutoNextChapter,
          ),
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
///   向左，阅读页不启用中间横滑），顶栏菜单按钮为辅助入口；关闭走抽屉内
///   收起、反向滑动、选中后自动收起与桌面 Esc，点遮罩只隔离背景、不关闭
///   抽屉。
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
              '右手向左滑，阅读页不启用中间横滑。也可点顶栏菜单按钮。'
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
    SettingsGroupId.keepAlive ||
    SettingsGroupId.readDownloadCache ||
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

/// 分区标题：与「阅读下载与缓存」分组的小标题同款。
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
      child: Text(
        title,
        style: _sans(
          palette,
          size: 12.5,
          weight: FontWeight.w700,
          color: palette.accent,
        ),
      ),
    );
  }
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.icon, required this.palette});

  final IconData icon;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: palette.greenSoft,
        border: Border.all(color: palette.line),
      ),
      child: Icon(icon, size: 18, color: palette.green),
    );
  }
}

class _TitleBlock extends StatelessWidget {
  const _TitleBlock({
    required this.title,
    required this.subtitle,
    required this.palette,
  });

  final String title;
  final String subtitle;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Text(title, style: _serif(palette, size: 16, weight: FontWeight.w700)),
        const SizedBox(height: 3),
        Text(
          subtitle,
          style: _sans(palette, size: 12, color: palette.muted),
        ),
      ],
    );
  }
}

/// 朗读语速滑块行：[ReaderSettings.speechRate] 的 0.5–2.0 区间，步进 0.05。
///
/// 受控：不持有业务状态，拖动时直接把取值规整到 0.05 后经 [onChanged] 交给
/// 调用方持久化；尾部显示当前倍率（如 `1.00×`）。
class _SpeechRateRow extends StatelessWidget {
  const _SpeechRateRow({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final double value;
  final ValueChanged<double> onChanged;

  static const double _step = 0.05;

  /// 0.5–2.0 按 0.05 步进共 30 档。
  static const int _divisions = 30;

  static String _formatRate(double rate) => '${rate.toStringAsFixed(2)}×';

  static double _snapRate(double raw) {
    final snapped = (raw / _step).round() * _step;
    return double.parse(snapped.toStringAsFixed(2));
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final rate = value
        .clamp(ReaderSettings.minSpeechRate, ReaderSettings.maxSpeechRate)
        .toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              _IconBadge(icon: Icons.record_voice_over_outlined, palette: palette),
              const SizedBox(width: 12),
              Expanded(
                child: _TitleBlock(
                  title: '朗读语速',
                  subtitle: '朗读时的语速倍率，范围 0.5×–2.0×',
                  palette: palette,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                _formatRate(rate),
                key: SettingsAppearanceSection.speechRateValueKey,
                style: _sans(
                  palette,
                  size: 13,
                  weight: FontWeight.w600,
                  color: palette.green,
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 46),
            child: SliderTheme(
              data: SliderThemeData(
                trackHeight: 3,
                activeTrackColor: palette.green,
                inactiveTrackColor: palette.line,
                thumbColor: palette.green,
                overlayColor: palette.green.withValues(alpha: 0.12),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
                trackShape: const RoundedRectSliderTrackShape(),
              ),
              child: SizedBox(
                height: kModuMinTapTarget,
                child: Slider(
                  key: SettingsAppearanceSection.speechRateSliderKey,
                  value: rate,
                  min: ReaderSettings.minSpeechRate,
                  max: ReaderSettings.maxSpeechRate,
                  divisions: _divisions,
                  label: _formatRate(rate),
                  semanticFormatterCallback: (raw) =>
                      '朗读语速 ${_formatRate(_snapRate(raw))}',
                  onChanged: (raw) => onChanged(_snapRate(raw)),
                ),
              ),
            ),
          ),
        ],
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
