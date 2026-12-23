/// 书架与阅读器的视觉基础：书架暗色主题、字体回退、响应式断点与动效常量。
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
  'Noto Sans SC',
  'Source Han Sans SC',
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'PingFang SC',
  'Hiragino Sans GB',
  'Segoe UI',
];

/// 按 [ReaderSettings] 构造正文文字样式（排版测量与渲染共用，必须完全一致）。
TextStyle readerBodyTextStyle(ReaderSettings settings) {
  return TextStyle(
    fontSize: settings.fontSize,
    height: settings.lineHeight,
    color: settings.palette.text,
    fontFamilyFallback: kReaderSerifFallback,
    letterSpacing: 0.2,
    fontWeight: FontWeight.w400,
  );
}

/// 新建 [ReaderSettings] 时使用的主题默认字体（未指定 fontFamily，走系统回退）。
TextStyle readerPageTitleStyle(ReaderSettings settings) {
  return TextStyle(
    fontSize: settings.fontSize * 1.32,
    height: 1.35,
    fontWeight: FontWeight.w700,
    color: settings.palette.text,
    fontFamilyFallback: kReaderSerifFallback,
    letterSpacing: 0.4,
  );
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
// 书架暗色主题色板：深墨绿底 + 琥珀强调 + 青瓷次强调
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
