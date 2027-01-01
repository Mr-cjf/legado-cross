/// 书架与阅读器共用的主题、字体回退、纸色和交互样式。
library;

import 'package:material_ui/material_ui.dart';

import '../data/reader_settings.dart';

// ---------------------------------------------------------------------------
// 字体
// ---------------------------------------------------------------------------

/// 阅读正文的衬线字体回退：优先思源宋体/Noto Serif，其次系统宋体。
const List<String> kReaderSerifFallback = <String>[
  'Noto Serif SC',
  'Source Han Serif SC',
  'Songti SC',
  'STSong',
  'SimSun',
  'Serif',
];

/// 界面文字的无衬线字体回退。
const List<String> kShelfSansFallback = <String>[
  'PingFang SC',
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'Noto Sans SC',
  'sans-serif',
];

const List<String> kModuNumberFallback = <String>['Georgia', 'Serif'];

/// 映想阅读页的初始字号与行距，保存后的用户设置优先。
const ReaderSettings kModuReaderDefaults = ReaderSettings.moduDefaults;

/// 按 [ReaderSettings] 构造正文文字样式（排版测量与渲染共用，必须完全一致）。
///
/// 样式必须是完整字面量（`inherit: false` + 显式主字族）：`Text` 渲染时会去
/// 合并 `DefaultTextStyle`（应用主题是 `PingFang SC`），一旦这里把字族留空，
/// 渲染就会改用主题字族，而分页测量仍用回退字族——断行与行数因此不同，末行被
/// 页底裁掉。两份样式字段完全相同，测量与渲染才落在同一份排版上。
TextStyle readerBodyTextStyle(ReaderSettings settings, {ReaderPaper? paper}) {
  final fallback = settings.fontFamily == ReaderFontFamily.sans
      ? kShelfSansFallback
      : kReaderSerifFallback;
  return TextStyle(
    inherit: false,
    fontSize: settings.fontSize,
    height: settings.lineHeight,
    color: paper?.ink ?? settings.palette.text,
    fontFamily: fallback.first,
    fontFamilyFallback: fallback,
    letterSpacing: 0.2,
    fontWeight: FontWeight.w400,
  );
}

/// 按阅读字号和纸色构造章节标题样式（同样不继承环境样式，理由见正文样式）。
TextStyle readerPageTitleStyle(ReaderSettings settings, {ReaderPaper? paper}) {
  return TextStyle(
    inherit: false,
    fontSize: settings.fontSize * 1.32,
    height: 1.35,
    fontWeight: FontWeight.w700,
    color: paper?.ink ?? settings.palette.text,
    fontFamily: kReaderSerifFallback.first,
    fontFamilyFallback: kReaderSerifFallback,
    letterSpacing: 0.4,
  );
}

/// 阅读排版的对齐方式：分页测量与渲染共用同一份映射。
TextAlign readerTextAlignFor(ReaderAlign align) {
  return switch (align) {
    ReaderAlign.justify => TextAlign.justify,
    ReaderAlign.start => TextAlign.start,
    ReaderAlign.center => TextAlign.center,
  };
}

/// 文字与图文阅读共用的四种纸色。已有设置可用 [fromThemeId] 转换。
enum ReaderPaper {
  white('纸白', Color(0xFFF8F5EC), Color(0xFF394238), Color(0xFF8B8C7E)),
  sand('柔沙', Color(0xFFEFE5CF), Color(0xFF514A39), Color(0xFF94866D)),
  celadon('青瓷', Color(0xFFE8EEE5), Color(0xFF374E3D), Color(0xFF81917B)),
  night('夜读', Color(0xFF16251F), Color(0xFFC5D2C0), Color(0xFF7F927D));

  const ReaderPaper(this.label, this.background, this.ink, this.muted);

  final String label;
  final Color background;
  final Color ink;
  final Color muted;

  Brightness get brightness =>
      this == night ? Brightness.dark : Brightness.light;

  static ReaderPaper fromThemeId(ReaderThemeId id) => switch (id) {
    ReaderThemeId.paper => white,
    ReaderThemeId.sepia => sand,
    ReaderThemeId.green => celadon,
    ReaderThemeId.night => night,
  };
}

/// 应用亮、暗主题各自记住一种纸色，任一主题都可选用四种预设。
@immutable
class ReaderPaperPreferences {
  const ReaderPaperPreferences({
    this.light = ReaderPaper.white,
    this.dark = ReaderPaper.night,
  });

  final ReaderPaper light;
  final ReaderPaper dark;

  ReaderPaper forBrightness(Brightness brightness) => switch (brightness) {
    Brightness.light => light,
    Brightness.dark => dark,
  };

  ReaderPaperPreferences withPaper(Brightness brightness, ReaderPaper paper) =>
      switch (brightness) {
        Brightness.light => ReaderPaperPreferences(light: paper, dark: dark),
        Brightness.dark => ReaderPaperPreferences(light: light, dark: paper),
      };
}

// ---------------------------------------------------------------------------
// 响应式断点
// ---------------------------------------------------------------------------

/// 三档响应式形态：<600 手机，600–1023 平板，≥1024 桌面。
enum ReaderFormFactor { compact, medium, expanded }

ReaderFormFactor formFactorFor(double width) {
  if (width < 600) return ReaderFormFactor.compact;
  if (width < 1024) return ReaderFormFactor.medium;
  return ReaderFormFactor.expanded;
}

extension ReaderFormFactorX on ReaderFormFactor {
  bool get isCompact => this == ReaderFormFactor.compact;
  bool get isMedium => this == ReaderFormFactor.medium;
  bool get isExpanded => this == ReaderFormFactor.expanded;

  /// 平板与桌面统称宽屏。
  bool get isWide => this != ReaderFormFactor.compact;
}

// ---------------------------------------------------------------------------
// 映想应用主题
// ---------------------------------------------------------------------------

/// 映想应用层语义色。阅读器纸面单独取 [ReaderPaper]。
@immutable
class ModuPalette {
  const ModuPalette._({
    required this.paper,
    required this.surface,
    required this.sidebar,
    required this.soft,
    required this.ink,
    required this.text,
    required this.muted,
    required this.line,
    required this.accent,
    required this.accentSoft,
    required this.greenSoft,
    required this.green,
    required this.onGreen,
    required this.hero,
    required this.shadow,
    required this.errorInk,
    required this.heroButton,
    required this.onHeroButton,
  });

  final Color paper;
  final Color surface;
  final Color sidebar;
  final Color soft;
  final Color ink;
  final Color text;
  final Color muted;
  final Color line;
  final Color accent;
  final Color accentSoft;
  final Color greenSoft;
  final Color green;
  final Color onGreen;
  final Color hero;
  final BoxShadow shadow;
  final Color errorInk;
  final Color heroButton;
  final Color onHeroButton;

  static const light = ModuPalette._(
    paper: Color(0xFFF8F7F3),
    surface: Color(0xFFFFFEFA),
    sidebar: Color(0xFFEFEEE8),
    soft: Color(0xFFEEEEE7),
    ink: Color(0xFF263E35),
    text: Color(0xFF29382F),
    muted: Color(0xFF7A8279),
    line: Color(0xFFE4E5DC),
    accent: Color(0xFFB47D4F),
    accentSoft: Color(0xFFF0E5D6),
    greenSoft: Color(0xFFE4ECE4),
    green: Color(0xFF2A5142),
    onGreen: Color(0xFFFBFAF2),
    hero: Color(0xFFE4EEE9),
    shadow: BoxShadow(
      color: Color(0x14233A29),
      offset: Offset(0, 18),
      blurRadius: 60,
    ),
    errorInk: Color(0xFF963F31),
    heroButton: Color(0xFF315441),
    onHeroButton: Color(0xFFFFFDF4),
  );

  static const dark = ModuPalette._(
    paper: Color(0xFF13201B),
    surface: Color(0xFF1B2B23),
    sidebar: Color(0xFF101B16),
    soft: Color(0xFF22342A),
    ink: Color(0xFFE0E8DA),
    text: Color(0xFFD6DFD1),
    muted: Color(0xFF96A492),
    line: Color(0xFF304034),
    accent: Color(0xFFD6A475),
    accentSoft: Color(0xFF3D3425),
    greenSoft: Color(0xFF2C4335),
    green: Color(0xFFABC7AB),
    onGreen: Color(0xFF14281B),
    hero: Color(0xFF233D34),
    shadow: BoxShadow(
      color: Color(0x44000000),
      offset: Offset(0, 20),
      blurRadius: 70,
    ),
    errorInk: Color(0xFFF0A395),
    heroButton: Color(0xFFC3D4B9),
    onHeroButton: Color(0xFF213A2A),
  );

  static const selection = Color(0xFFB7CBB4);
  static const onSelection = Color(0xFF1B3627);
  static const switchActive = Color(0xFF66866A);
  static const toast = Color(0xFF2C4337);
  static const onToast = Color(0xFFF5F3E7);
  static const dialogScrim = Color(0x5510251C);
  static const readerProgressTrack = Color(0xFF7F977A);
  static const readerProgressThumb = Color(0xFF7D9474);

  static ModuPalette forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  static ModuPalette of(BuildContext context) =>
      forBrightness(Theme.of(context).brightness);
}

const double kModuMinTapTarget = 44;
const double kModuFocusWidth = 2;
const double kModuFocusOffset = 4;

/// 共用的键盘、触控与读屏入口。可见内容可以小于触控热区。
class ModuAction extends StatefulWidget {
  const ModuAction({
    super.key,
    required this.label,
    required this.onPressed,
    required this.child,
    this.focusNode,
    this.link = false,
    this.outlined = false,
  });

  final String label;
  final VoidCallback onPressed;
  final Widget child;
  final FocusNode? focusNode;
  final bool link;
  final bool outlined;

  @override
  State<ModuAction> createState() => _ModuActionState();
}

class _ModuActionState extends State<ModuAction> {
  final _localFocusNode = FocusNode();
  bool _showFocus = false;
  bool _showHover = false;

  FocusNode get _focusNode => widget.focusNode ?? _localFocusNode;

  void _activate() {
    _focusNode.requestFocus();
    widget.onPressed();
  }

  Object? _activateOnIntent(Intent intent) {
    _activate();
    return null;
  }

  @override
  void dispose() {
    _localFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    const radius = BorderRadius.all(Radius.circular(8));
    const ringInset = -(kModuFocusOffset + kModuFocusWidth);

    return Semantics(
      container: true,
      label: widget.label,
      button: !widget.link,
      link: widget.link,
      onTap: _activate,
      child: FocusableActionDetector(
        focusNode: _focusNode,
        mouseCursor: SystemMouseCursors.click,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: _activateOnIntent,
          ),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: _activateOnIntent,
          ),
        },
        onShowFocusHighlight: (show) => setState(() => _showFocus = show),
        onShowHoverHighlight: (show) => setState(() => _showHover = show),
        child: GestureDetector(
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          onTap: _activate,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: _showHover ? palette.soft : Colors.transparent,
                  border: widget.outlined
                      ? Border.all(color: palette.line)
                      : null,
                  borderRadius: radius,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: kModuMinTapTarget,
                    minHeight: kModuMinTapTarget,
                  ),
                  child: ExcludeSemantics(child: widget.child),
                ),
              ),
              if (_showFocus)
                Positioned.fill(
                  left: ringInset,
                  top: ringInset,
                  right: ringInset,
                  bottom: ringInset,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        border: Border.all(
                          color: palette.accent,
                          width: kModuFocusWidth,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 映想页面使用的应用主题，交由 MaterialApp 按应用亮度切换。
ThemeData buildModuTheme({Brightness brightness = Brightness.light}) {
  final palette = ModuPalette.forBrightness(brightness);
  final scheme = ColorScheme.fromSeed(
    seedColor: palette.green,
    brightness: brightness,
  ).copyWith(
    primary: palette.green,
    onPrimary: palette.onGreen,
    primaryContainer: palette.greenSoft,
    onPrimaryContainer: palette.green,
    secondary: palette.green,
    onSecondary: palette.onGreen,
    secondaryContainer: palette.greenSoft,
    onSecondaryContainer: palette.green,
    tertiary: palette.accent,
    tertiaryContainer: palette.accentSoft,
    onTertiaryContainer: palette.ink,
    surface: palette.surface,
    onSurface: palette.text,
    onSurfaceVariant: palette.muted,
    surfaceContainerLowest: palette.paper,
    surfaceContainerLow: palette.sidebar,
    surfaceContainer: palette.surface,
    surfaceContainerHigh: palette.soft,
    surfaceContainerHighest: palette.greenSoft,
    outline: palette.line,
    outlineVariant: palette.line,
    error: palette.errorInk,
    onError: palette.paper,
    scrim: ModuPalette.dialogScrim,
  );
  final base = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    visualDensity: VisualDensity.standard,
  );
  final interfaceText = base.textTheme.apply(
    fontFamily: kShelfSansFallback.first,
    fontFamilyFallback: kShelfSansFallback,
    bodyColor: palette.text,
    displayColor: palette.ink,
  );
  final titles = interfaceText.apply(
    fontFamily: kReaderSerifFallback.first,
    fontFamilyFallback: kReaderSerifFallback,
    bodyColor: palette.ink,
  );
  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(8),
  );
  final buttonText = TextStyle(
    fontFamily: kReaderSerifFallback.first,
    fontFamilyFallback: kReaderSerifFallback,
    fontSize: 14,
    fontWeight: FontWeight.w600,
  );
  final inputRadius = BorderRadius.circular(8);

  return base.copyWith(
    scaffoldBackgroundColor: palette.paper,
    focusColor: palette.accent,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    textTheme: interfaceText.copyWith(
      displayLarge: titles.displayLarge,
      displayMedium: titles.displayMedium,
      displaySmall: titles.displaySmall,
      headlineLarge: titles.headlineLarge,
      headlineMedium: titles.headlineMedium,
      headlineSmall: titles.headlineSmall,
      titleLarge: titles.titleLarge,
      titleMedium: titles.titleMedium,
      titleSmall: titles.titleSmall,
      bodyMedium: interfaceText.bodyMedium?.copyWith(fontSize: 14, height: 1.6),
    ),
    dividerTheme: DividerThemeData(color: palette.line, thickness: 1, space: 1),
    dialogTheme: DialogThemeData(
      backgroundColor: palette.surface,
      barrierColor: ModuPalette.dialogScrim,
      shadowColor: palette.shadow.color,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: palette.paper,
      hintStyle: TextStyle(color: palette.muted),
      errorStyle: TextStyle(
        color: palette.errorInk,
        fontSize: 11,
        height: 20 / 11,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(borderRadius: inputRadius),
      enabledBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: palette.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: palette.accent, width: kModuFocusWidth),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        foregroundColor: palette.onGreen,
        backgroundColor: palette.green,
        minimumSize: const Size(kModuMinTapTarget, kModuMinTapTarget),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        shape: buttonShape,
        textStyle: buttonText,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: palette.green,
        minimumSize: const Size(kModuMinTapTarget, kModuMinTapTarget),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        shape: buttonShape,
        side: BorderSide(color: palette.line),
        textStyle: buttonText,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: palette.green,
        minimumSize: const Size(kModuMinTapTarget, kModuMinTapTarget),
        shape: buttonShape,
        textStyle: buttonText,
      ),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      selectionColor: ModuPalette.selection,
      cursorColor: ModuPalette.onSelection,
      selectionHandleColor: ModuPalette.switchActive,
    ),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (!states.contains(WidgetState.disabled) &&
            states.contains(WidgetState.selected)) {
          return ModuPalette.switchActive;
        }
        return null;
      }),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: ModuPalette.toast,
      contentTextStyle: TextStyle(
        color: ModuPalette.onToast,
        fontFamilyFallback: kShelfSansFallback,
      ),
      behavior: SnackBarBehavior.floating,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: palette.green,
      circularTrackColor: palette.line,
    ),
  );
}

// ---------------------------------------------------------------------------
// 旧版书架主题
// ---------------------------------------------------------------------------

class ShelfPalette {
  const ShelfPalette._();

  static const Color bgDeep = Color(0xFF080D0B);
  static const Color bg = Color(0xFF0D1411);
  static const Color surface = Color(0xFF16201B);
  static const Color surfaceHigh = Color(0xFF1E2A24);
  static const Color surfaceHighest = Color(0xFF26342C);
  static const Color line = Color(0xFF2B3832);
  static const Color text = Color(0xFFEDE7D8);
  static const Color muted = Color(0xFF9AA69B);

  /// 弱化文字：原 `#66736A` 在 [surfaceHigh] 上约 2.99:1，不达 WCAG AA 小字 4.5:1；
  /// 提亮为 `#8F9C93`（相对亮度 0.309）后：surfaceHigh ≈ 5.2:1、
  /// surfaceHighest ≈ 4.56:1、surface ≈ 6.3:1、bgDeep ≈ 6.8:1（均 ≥4.5:1）。
  static const Color faint = Color(0xFF8F9C93);
  static const Color accent = Color(0xFFE8A25A);
  static const Color accentDeep = Color(0xFFC9823C);
  static const Color onAccent = Color(0xFF21150A);
  static const Color celadon = Color(0xFF7FB7A0);
  static const Color celadonDeep = Color(0xFF4D8A74);
  static const Color danger = Color(0xFFE07A6B);
  static const Color paper = Color(0xFFF3EDDF);
}

/// 动效时长与曲线常量：统一节奏（快 180ms / 中 320ms / 慢 520ms）。
class ReaderMotion {
  const ReaderMotion._();

  static const Duration fast = Duration(milliseconds: 180);
  static const Duration medium = Duration(milliseconds: 320);
  static const Duration slow = Duration(milliseconds: 520);

  /// 昼夜主题的圆形揭示（设计稿定稿 550 ms、`cubic-bezier(.38, 0, .22, 1)`）。
  /// 只用于主题揭示；快 / 中 / 慢三档保持原值。
  static const Duration themeReveal = Duration(milliseconds: 550);
  static const Curve themeRevealCurve = Cubic(0.38, 0, 0.22, 1);

  static const Curve enter = Curves.easeOutCubic;
  static const Curve emphasized = Curves.easeOutExpo;
  static const Curve pop = Curves.easeOutBack;
}

/// 书架与导航使用的全局主题。
ThemeData buildShelfTheme() {
  final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: ShelfPalette.accent,
        brightness: Brightness.dark,
      ).copyWith(
        primary: ShelfPalette.accent,
        onPrimary: ShelfPalette.onAccent,
        primaryContainer: const Color(0xFF4A2F14),
        onPrimaryContainer: const Color(0xFFFFE2BF),
        secondary: ShelfPalette.celadon,
        onSecondary: const Color(0xFF0B1F18),
        secondaryContainer: const Color(0xFF213E34),
        onSecondaryContainer: const Color(0xFFD4F0E4),
        surface: ShelfPalette.surface,
        onSurface: ShelfPalette.text,
        onSurfaceVariant: ShelfPalette.muted,
        surfaceContainerLowest: ShelfPalette.bgDeep,
        surfaceContainerLow: ShelfPalette.bg,
        surfaceContainer: ShelfPalette.surface,
        surfaceContainerHigh: ShelfPalette.surfaceHigh,
        surfaceContainerHighest: ShelfPalette.surfaceHighest,
        outline: ShelfPalette.line,
        outlineVariant: ShelfPalette.line,
        error: ShelfPalette.danger,
        onError: const Color(0xFF2B0F0B),
      );

  final textTheme = base.textTheme.apply(
    fontFamilyFallback: kShelfSansFallback,
    bodyColor: ShelfPalette.text,
    displayColor: ShelfPalette.text,
  );

  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(14),
  );

  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: ShelfPalette.bg,
    textTheme: textTheme,
    dividerTheme: const DividerThemeData(
      color: ShelfPalette.line,
      thickness: 1,
      space: 1,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: ShelfPalette.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: ShelfPalette.surfaceHigh,
      hintStyle: const TextStyle(color: ShelfPalette.faint, fontSize: 14),
      errorStyle: const TextStyle(color: ShelfPalette.danger, fontSize: 12),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: ShelfPalette.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: ShelfPalette.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: ShelfPalette.accent, width: 1.4),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: ShelfPalette.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: ShelfPalette.danger, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: ShelfPalette.accent,
        foregroundColor: ShelfPalette.onAccent,
        disabledBackgroundColor: ShelfPalette.surfaceHighest,
        disabledForegroundColor: ShelfPalette.faint,
        minimumSize: const Size(0, 46),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        shape: buttonShape,
        textStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
          fontFamilyFallback: kShelfSansFallback,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: ShelfPalette.text,
        minimumSize: const Size(0, 46),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        side: const BorderSide(color: ShelfPalette.line),
        shape: buttonShape,
        textStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.2,
          fontFamilyFallback: kShelfSansFallback,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: ShelfPalette.accent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          fontFamilyFallback: kShelfSansFallback,
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: ShelfPalette.surfaceHighest,
      contentTextStyle: const TextStyle(
        color: ShelfPalette.text,
        fontSize: 14,
        height: 1.4,
        fontFamilyFallback: kShelfSansFallback,
      ),
      actionTextColor: ShelfPalette.accent,
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: ShelfPalette.accent,
      inactiveTrackColor: ShelfPalette.line,
      thumbColor: ShelfPalette.accent,
      overlayColor: ShelfPalette.accent.withValues(alpha: 0.14),
      trackHeight: 3,
      valueIndicatorColor: ShelfPalette.accent,
      valueIndicatorTextStyle: const TextStyle(
        color: ShelfPalette.onAccent,
        fontWeight: FontWeight.w700,
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: ShelfPalette.accent,
      linearTrackColor: ShelfPalette.line,
      circularTrackColor: ShelfPalette.line,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: ShelfPalette.surfaceHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      textStyle: const TextStyle(
        color: ShelfPalette.text,
        fontSize: 14,
        fontFamilyFallback: kShelfSansFallback,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: const TextStyle(
        color: ShelfPalette.text,
        fontSize: 12,
        fontFamilyFallback: kShelfSansFallback,
      ),
    ),
  );
}
