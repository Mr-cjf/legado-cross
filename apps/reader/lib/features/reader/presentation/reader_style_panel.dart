import 'package:material_ui/material_ui.dart';

import '../data/reader_settings.dart';
import 'reader_theme.dart';

/// 面板可选行距下限；旧设置允许低至 [ReaderSettings.minLineHeight]（1.2），
/// 仅滑块位置安全 clamp，用户主动拖动后才进入新设置范围。
const double _panelMinLineHeight = 1.4;

/// 阅读样式面板：主题、字号、行距、段距、缩进、对齐、边距、翻页方式。
///
/// 纯受控组件：只根据传入的 [settings] 渲染，用户每次操作都通过 [onChanged]
/// 把新设置交给调用方（由调用方持久化并重绘）。
class ReaderStylePanel extends StatelessWidget {
  const ReaderStylePanel({
    super.key,
    required this.settings,
    required this.onChanged,
    this.onClose,
    this.showHeader = true,
    this.brightness,
    this.paperPreferences,
    this.onPaperPreferencesChanged,
    this.palette,
    this.showPageMode = true,
  });

  final ReaderSettings settings;
  final ValueChanged<ReaderSettings> onChanged;

  /// 关闭面板（底部弹层或桌面侧栏收起）。为 null 时不显示关闭按钮。
  final VoidCallback? onClose;
  final bool showHeader;
  final Brightness? brightness;
  final ReaderPaperPreferences? paperPreferences;
  final ValueChanged<ReaderPaperPreferences>? onPaperPreferencesChanged;
  final ReaderThemePalette? palette;
  final bool showPageMode;

  @override
  Widget build(BuildContext context) {
    final palette = this.palette ?? settings.palette;
    final brightness = this.brightness ?? Theme.of(context).brightness;
    // 隐藏状态栏只在移动端（Android / iOS）可用；桌面禁用并说明原因。
    final platform = Theme.of(context).platform;
    final hideStatusBarSupported =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final preferences = paperPreferences;
    final selectedPaper = preferences?.forBrightness(brightness) ??
        ReaderPaper.fromThemeId(settings.themeId);
    final labelStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      color: palette.text,
      fontFamilyFallback: kShelfSansFallback,
    );
    final valueStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: palette.secondaryText,
      fontFamilyFallback: kShelfSansFallback,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );

    return Material(
      color: palette.surface,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, showHeader ? 12 : 20, 20, 26),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (showHeader) ...<Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 4,
                    height: 18,
                    decoration: BoxDecoration(
                      color: palette.accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '样式设置',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: palette.text,
                      fontFamilyFallback: kShelfSansFallback,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const Spacer(),
                  if (onClose != null)
                    IconButton(
                      tooltip: '关闭样式设置',
                      onPressed: onClose,
                      icon: Icon(Icons.close_rounded, size: 20, color: palette.secondaryText),
                       style: IconButton.styleFrom(
                         backgroundColor: palette.background,
                         minimumSize: const Size.square(kModuMinTapTarget),
                         padding: EdgeInsets.zero,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
            ],
            _sectionLabel(
              preferences == null
                  ? '阅读主题'
                  : (brightness == Brightness.dark ? '暗色模式纸张' : '亮色模式纸张'),
              palette,
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = constraints.maxWidth >= 230 ? 4 : 2;
                const gap = 8.0;
                final width = (constraints.maxWidth - (columns - 1) * gap) / columns;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final paper in ReaderPaper.values)
                      SizedBox(
                        width: width,
                        child: _PaperOption(
                          paper: paper,
                          palette: palette,
                          selected: selectedPaper == paper,
                          onTap: () {
                            if (preferences != null) {
                              onPaperPreferencesChanged?.call(preferences.withPaper(brightness, paper));
                            } else {
                              onChanged(settings.copyWith(themeId: switch (paper) {
                                ReaderPaper.white => ReaderThemeId.paper,
                                ReaderPaper.sand => ReaderThemeId.sepia,
                                ReaderPaper.celadon => ReaderThemeId.green,
                                ReaderPaper.night => ReaderThemeId.night,
                              }));
                            }
                          },
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 20),
            _sectionLabel('字号与间距', palette),
            Row(
              children: <Widget>[
                SizedBox(width: 56, child: Text('字号', style: labelStyle)),
                const Spacer(),
                _StepButton(
                  icon: Icons.remove_rounded,
                  tooltip: '减小字号',
                  palette: palette,
                  onTap: settings.fontSize > ReaderSettings.minFontSize ? () => onChanged(settings.copyWith(fontSize: settings.fontSize - 1)) : null,
                ),
                SizedBox(
                  width: 52,
                  child: Center(
                    child: Text('${settings.fontSize.round()}', style: labelStyle.copyWith(fontFeatures: const <FontFeature>[FontFeature.tabularFigures()])),
                  ),
                ),
                _StepButton(
                  icon: Icons.add_rounded,
                  tooltip: '增大字号',
                  palette: palette,
                  onTap: settings.fontSize < ReaderSettings.maxFontSize ? () => onChanged(settings.copyWith(fontSize: settings.fontSize + 1)) : null,
                ),
              ],
            ),
            const SizedBox(height: 10),
            _SliderRow(
              label: '行距',
              valueText: settings.lineHeight.toStringAsFixed(2),
              value: settings.lineHeight,
              min: _panelMinLineHeight,
              max: ReaderSettings.maxLineHeight,
              divisions: ((ReaderSettings.maxLineHeight - _panelMinLineHeight) / ReaderSettings.lineHeightStep).round(),
              palette: palette,
              labelStyle: labelStyle,
              valueStyle: valueStyle,
              onChanged: (v) => onChanged(settings.copyWith(lineHeight: v)),
            ),
            const SizedBox(height: 10),
            _SegmentRow(
              label: '字体',
              palette: palette,
              child: _segmented<ReaderFontFamily>(
                values: ReaderFontFamily.values,
                selected: settings.fontFamily,
                labelOf: (v) => v.label,
                palette: palette,
                onSelected: (v) => onChanged(settings.copyWith(fontFamily: v)),
              ),
            ),
            const SizedBox(height: 10),
            _SliderRow(
              label: '段距',
              valueText: settings.paragraphSpacing.toStringAsFixed(2),
              value: settings.paragraphSpacing,
              min: ReaderSettings.minParagraphSpacing,
              max: ReaderSettings.maxParagraphSpacing,
              divisions: 8,
              palette: palette,
              labelStyle: labelStyle,
              valueStyle: valueStyle,
              onChanged: (v) => onChanged(settings.copyWith(paragraphSpacing: v)),
            ),
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                SizedBox(width: 56, child: Text('缩进', style: labelStyle)),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    settings.firstLineIndent ? '段首缩进两个汉字' : '段首顶格',
                    style: TextStyle(fontSize: 12.5, color: palette.secondaryText, fontFamilyFallback: kShelfSansFallback),
                  ),
                ),
                SwitchTheme(
                  data: SwitchThemeData(
                    thumbColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? palette.accent : palette.secondaryText),
                    trackColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? palette.accent.withValues(alpha: 0.38) : palette.divider),
                    trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
                  ),
                  child: Switch(
                    value: settings.firstLineIndent,
                    onChanged: (value) => onChanged(settings.copyWith(firstLineIndent: value)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _sectionLabel('排版', palette),
            _SegmentRow(
              label: '对齐',
              palette: palette,
              child: _segmented<ReaderAlign>(
                values: ReaderAlign.values,
                selected: settings.align,
                labelOf: (v) => v.label,
                palette: palette,
                onSelected: (v) => onChanged(settings.copyWith(align: v)),
              ),
            ),
            const SizedBox(height: 10),
            _SegmentRow(
              label: '边距',
              palette: palette,
              child: _segmented<int>(
                values: List<int>.generate(ReaderSettings.marginLabels.length, (i) => i),
                selected: settings.marginLevel,
                labelOf: (v) => ReaderSettings.marginLabels[v],
                palette: palette,
                onSelected: (v) => onChanged(settings.copyWith(marginLevel: v)),
              ),
            ),
            if (showPageMode) ...<Widget>[
              const SizedBox(height: 18),
              _sectionLabel('翻页方式', palette),
              _segmented<ReaderPageMode>(
                values: ReaderPageMode.values,
                selected: settings.pageMode,
                labelOf: (v) => v.label,
                palette: palette,
                onSelected: (v) => onChanged(settings.copyWith(pageMode: v)),
              ),
              const SizedBox(height: 14),
              _sectionLabel('翻页动画', palette),
              _segmented<ReaderPageTurnAnimation>(
                values: ReaderPageTurnAnimation.values,
                selected: settings.pageTurnAnimation,
                labelOf: (v) => v.label,
                palette: palette,
                onSelected: (v) =>
                    onChanged(settings.copyWith(pageTurnAnimation: v)),
              ),
            ],
            const SizedBox(height: 18),
            _sectionLabel('界面', palette),
            Row(
              children: <Widget>[
                SizedBox(width: 56, child: Text('状态栏', style: labelStyle)),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    hideStatusBarSupported
                        ? (settings.hideStatusBar
                            ? '阅读时隐藏顶部状态栏'
                            : '阅读时保留系统状态栏')
                        : '仅移动端可用，桌面保持系统栏原状',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: palette.secondaryText,
                      fontFamilyFallback: kShelfSansFallback,
                    ),
                  ),
                ),
                SwitchTheme(
                  data: SwitchThemeData(
                    thumbColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? palette.accent : palette.secondaryText),
                    trackColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? palette.accent.withValues(alpha: 0.38) : palette.divider),
                    trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
                  ),
                  child: Switch(
                    key: const ValueKey('reader-hide-status-bar'),
                    value: settings.hideStatusBar,
                    onChanged: hideStatusBarSupported ? (value) => onChanged(settings.copyWith(hideStatusBar: value)) : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

}

// ---------------------------------------------------------------------------
// 面板内部组件
// ---------------------------------------------------------------------------

Widget _sectionLabel(String text, ReaderThemePalette palette) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.4,
        color: palette.secondaryText,
        fontFamilyFallback: kShelfSansFallback,
      ),
    ),
  );
}

class _PaperOption extends StatelessWidget {
  const _PaperOption({required this.paper, required this.palette, required this.selected, required this.onTap});

  final ReaderPaper paper;
  final ReaderThemePalette palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      child: ModuAction(
        label: paper.label,
        onPressed: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              height: 46,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: paper.background,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  color: selected ? palette.accent : paper.muted.withValues(alpha: 0.45),
                  width: selected ? 2 : 1,
                ),
              ),
              child: Text('文', style: TextStyle(fontSize: 16, color: paper.ink, fontFamilyFallback: kReaderSerifFallback)),
            ),
            const SizedBox(height: 7),
            Text(
              paper.label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? palette.text : palette.secondaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.tooltip,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final ReaderThemePalette palette;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, size: 19, color: enabled ? palette.text : palette.divider),
      style: IconButton.styleFrom(
        backgroundColor: palette.background,
        disabledBackgroundColor: palette.background.withValues(alpha: 0.5),
        side: BorderSide(color: palette.divider),
        minimumSize: const Size.square(kModuMinTapTarget),
        padding: EdgeInsets.zero,
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.palette,
    required this.labelStyle,
    required this.valueStyle,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ReaderThemePalette palette;
  final TextStyle labelStyle;
  final TextStyle valueStyle;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(width: 56, child: Text(label, style: labelStyle)),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 3,
              activeTrackColor: palette.accent,
              inactiveTrackColor: palette.divider,
              thumbColor: palette.accent,
              overlayColor: palette.accent.withValues(alpha: 0.12),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
              trackShape: const RoundedRectSliderTrackShape(),
            ),
            child: SizedBox(
              height: kModuMinTapTarget,
              child: Slider(
                value: value.clamp(min, max).toDouble(),
                min: min,
                max: max,
                divisions: divisions,
                label: valueText,
                semanticFormatterCallback: (value) => '$label ${value.toStringAsFixed(2)}',
                onChanged: onChanged,
              ),
            ),
          ),
        ),
        SizedBox(width: 40, child: Text(valueText, textAlign: TextAlign.end, style: valueStyle)),
      ],
    );
  }
}

class _SegmentRow extends StatelessWidget {
  const _SegmentRow({required this.label, required this.palette, required this.child});

  final String label;
  final ReaderThemePalette palette;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 56,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: palette.text,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Expanded(child: child),
      ],
    );
  }
}

Widget _segmented<T>({
  required List<T> values,
  required T selected,
  required String Function(T) labelOf,
  required ReaderThemePalette palette,
  required ValueChanged<T> onSelected,
}) {
  return SegmentedButton<T>(
    segments: <ButtonSegment<T>>[
      for (final value in values) ButtonSegment<T>(value: value, label: Text(labelOf(value))),
    ],
    selected: <T>{selected},
    showSelectedIcon: false,
    expandedInsets: EdgeInsets.zero,
    onSelectionChanged: (selection) {
      if (selection.isNotEmpty) onSelected(selection.first);
    },
    style: ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? palette.accent : palette.background),
      foregroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? palette.onAccent : palette.text),
      side: WidgetStatePropertyAll<BorderSide>(BorderSide(color: palette.divider)),
      textStyle: WidgetStatePropertyAll<TextStyle>(
        TextStyle(fontSize: 13, fontWeight: FontWeight.w600, fontFamilyFallback: kShelfSansFallback),
      ),
      shape: WidgetStatePropertyAll<OutlinedBorder>(RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
      minimumSize: const WidgetStatePropertyAll(Size(0, kModuMinTapTarget)),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.padded,
      padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.symmetric(horizontal: 4, vertical: 8)),
    ),
  );
}
