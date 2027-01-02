/// 阅读样式设置与阅读主题色板。
library;

import 'dart:ui' show Color;

/// 阅读主题标识。
enum ReaderThemeId { paper, sepia, green, night }

extension ReaderThemeIdX on ReaderThemeId {
  String get label => switch (this) {
    ReaderThemeId.paper => '纸白',
    ReaderThemeId.sepia => '羊皮纸',
    ReaderThemeId.green => '护眼',
    ReaderThemeId.night => '夜间',
  };

  String get description => switch (this) {
    ReaderThemeId.paper => '暖白纸面，明亮柔和',
    ReaderThemeId.sepia => '旧书般的米黄，久读不刺眼',
    ReaderThemeId.green => '低饱和豆绿，适合白天长读',
    ReaderThemeId.night => '深色底、暖灰字，夜里不惊眼',
  };
}

/// 一套阅读主题的完整配色（背景、正文、次要文字、强调色等）。
class ReaderThemePalette {
  const ReaderThemePalette({
    required this.id,
    required this.background,
    required this.surface,
    required this.text,
    required this.secondaryText,
    required this.accent,
    required this.onAccent,
    required this.divider,
    required this.swatch,
    required this.isDark,
  });

  final ReaderThemeId id;
  final Color background;

  /// 浮层/面板底色（与背景略作区分）。
  final Color surface;
  final Color text;
  final Color secondaryText;
  final Color accent;
  final Color onAccent;
  final Color divider;

  /// 主题选择色卡的主色（通常取背景色）。
  final Color swatch;
  final bool isDark;

  String get label => id.label;

  /// 菜单浮层的遮罩色：跟随主题明暗微调。
  Color get overlayScrim =>
      isDark ? const Color(0xB3000000) : const Color(0x8C3A3226);
}

/// 内置阅读主题：纸白 / 羊皮纸 / 护眼 / 夜间。
class ReaderThemes {
  const ReaderThemes._();

  static const ReaderThemePalette paper = ReaderThemePalette(
    id: ReaderThemeId.paper,
    background: Color(0xFFF6F1E6),
    surface: Color(0xFFFCF8EF),
    text: Color(0xFF2C2721),
    secondaryText: Color(0xFF8A8071),
    accent: Color(0xFF9C4A2F),
    onAccent: Color(0xFFFFF7EC),
    divider: Color(0xFFE3DBC9),
    swatch: Color(0xFFF6F1E6),
    isDark: false,
  );

  static const ReaderThemePalette sepia = ReaderThemePalette(
    id: ReaderThemeId.sepia,
    background: Color(0xFFEADCB9),
    surface: Color(0xFFF2E7CC),
    text: Color(0xFF43331F),
    secondaryText: Color(0xFF846E4B),
    accent: Color(0xFF8A5628),
    onAccent: Color(0xFFFFF6E4),
    divider: Color(0xFFD3C096),
    swatch: Color(0xFFE3D2AB),
    isDark: false,
  );

  static const ReaderThemePalette green = ReaderThemePalette(
    id: ReaderThemeId.green,
    background: Color(0xFFCCE0C8),
    surface: Color(0xFFD9E9D5),
    text: Color(0xFF22362A),
    secondaryText: Color(0xFF546C57),
    accent: Color(0xFF2F6B4C),
    onAccent: Color(0xFFF2FAF1),
    divider: Color(0xFFB2CBB0),
    swatch: Color(0xFFC0D8BB),
    isDark: false,
  );

  static const ReaderThemePalette night = ReaderThemePalette(
    id: ReaderThemeId.night,
    background: Color(0xFF101319),
    surface: Color(0xFF1A1F28),
    text: Color(0xFFC9C3B7),
    secondaryText: Color(0xFF817D74),
    accent: Color(0xFFD9A45B),
    onAccent: Color(0xFF1B1408),
    divider: Color(0xFF2A303B),
    swatch: Color(0xFF1A1F28),
    isDark: true,
  );

  static const List<ReaderThemePalette> all = <ReaderThemePalette>[
    paper,
    sepia,
    green,
    night,
  ];

  static ReaderThemePalette byId(ReaderThemeId id) => switch (id) {
    ReaderThemeId.paper => paper,
    ReaderThemeId.sepia => sepia,
    ReaderThemeId.green => green,
    ReaderThemeId.night => night,
  };
}

/// 翻页方式。
enum ReaderPageMode {
  auto('自动'),
  paged('翻页'),
  scroll('滚动');

  const ReaderPageMode(this.label);

  final String label;
}

/// 翻页动画：滑动淡入 / 覆盖 / 无动画。
enum ReaderPageTurnAnimation {
  slideFade('滑淡'),
  cover('覆盖'),
  none('无动画');

  const ReaderPageTurnAnimation(this.label);

  final String label;
}

/// 正文对齐方式。
enum ReaderAlign {
  justify('两端'),
  start('左对齐'),
  center('居中');

  const ReaderAlign(this.label);

  final String label;
}

/// 正文字体：沿用系统字体回退，不随包内置字体文件。
enum ReaderFontFamily {
  serif('书宋'),
  sans('黑体');

  const ReaderFontFamily(this.label);

  final String label;
}

/// 侧边栏左右手模式：决定侧栏贴左还是贴右，整套位置与方向镜像。
///
/// 设计稿与规范口径（visual-spec §4、§15 U-05）：默认左手，仅手动切换。
enum SidebarHand {
  left('左手'),
  right('右手');

  const SidebarHand(this.label);

  final String label;
}

/// 阅读样式设置（全局共享并持久化）。
class ReaderSettings {
  const ReaderSettings({
    this.fontSize = defaultFontSize,
    this.lineHeight = 1.6,
    this.paragraphSpacing = 0.5,
    this.firstLineIndent = true,
    this.align = ReaderAlign.justify,
    this.themeId = ReaderThemeId.paper,
    this.pageMode = ReaderPageMode.auto,
    this.marginLevel = 1,
    this.fontFamily = ReaderFontFamily.serif,
    this.sidebarHand = SidebarHand.left,
    this.imageQuarterTurns = defaultImageQuarterTurns,
    this.hideStatusBar = false,
    this.pageTurnAnimation = ReaderPageTurnAnimation.cover,
    this.preloadChapterCount = defaultPreloadChapterCount,
    this.preloadImageCount = defaultPreloadImageCount,
    this.preloadWifiOnly = defaultPreloadWifiOnly,
    this.downloadImageConcurrency = defaultDownloadImageConcurrency,
    this.downloadIncludeImages = defaultDownloadIncludeImages,
    this.imageCacheMaxBytes = defaultImageCacheMaxBytes,
    this.imagePinnedMaxBytes = defaultImagePinnedMaxBytes,
    this.castTint = false,
    this.speechRate = defaultSpeechRate,
    this.speechAutoNextChapter = true,
  });

  static const ReaderSettings defaults = ReaderSettings();

  /// 新会话尚未保存任何样式设置时的映想默认样式。
  static const ReaderSettings moduDefaults = ReaderSettings(
    fontSize: 20.0,
    lineHeight: 1.95,
  );

  static const double defaultFontSize = 18.0;
  static const double minFontSize = 14.0;
  static const double maxFontSize = 36.0;
  static const double minLineHeight = 1.2;
  static const double maxLineHeight = 2.4;
  static const double lineHeightStep = 0.05;
  static const double minParagraphSpacing = 0.0;
  static const double maxParagraphSpacing = 2.0;
  static const int minMarginLevel = 0;
  static const int maxMarginLevel = 3;

  /// 图片全局默认旋转档位：每档 90°，取 0..3。
  static const int defaultImageQuarterTurns = 0;
  static const int minImageQuarterTurns = 0;
  static const int maxImageQuarterTurns = 3;

  /// 预加载章数：读完当前章后后台预取后续章节的数量。
  ///
  /// 默认预取下一章；0 表示关闭预加载；用户可在 0..24 之间自定义。
  static const int defaultPreloadChapterCount = 1;
  static const int minPreloadChapterCount = 0;
  static const int maxPreloadChapterCount = 24;

  /// 图片预加载章数：读完当前章后后台预取后续章节图片的数量。
  ///
  /// 默认 2 章（图片预取默认开启）；0 表示关闭图片预取；用户可在
  /// 0..24 之间自定义（与 [preloadChapterCount] 对齐）。
  static const int defaultPreloadImageCount = 2;
  static const int minPreloadImageCount = 0;
  static const int maxPreloadImageCount = 24;

  /// 整本下载时的图片并发下载数：默认 4，区间 1..8。
  static const int defaultDownloadImageConcurrency = 4;
  static const int minDownloadImageConcurrency = 1;
  static const int maxDownloadImageConcurrency = 8;

  /// 整本下载是否包含图片的默认值（正文+图片）。
  static const bool defaultDownloadIncludeImages = true;

  /// 是否仅在 WiFi 下预加载（章节 / 图片的后台预取）。
  ///
  /// 默认开启：移动网络下不做后台预取以节省流量。网络类型门控由
  /// `ReaderController.prefetchAfter` 在节流 / 预取前校验（已接入：非 WiFi
  /// 时跳过后台章节与图片预取，手动阅读不受影响）。
  static const bool defaultPreloadWifiOnly = true;

  /// 可淘汰图片缓存上限（字节）：默认 512 MiB。
  ///
  /// 设置页档位：128 MiB / 256 MiB / 512 MiB / 1 GiB / 2 GiB；
  /// 值域 64 MiB..4 GiB（覆盖全部档位并保留余量），越界值收敛到边界。
  static const int defaultImageCacheMaxBytes = 512 * 1024 * 1024;
  static const int minImageCacheMaxBytes = 64 * 1024 * 1024;
  static const int maxImageCacheMaxBytes = 4 * 1024 * 1024 * 1024;

  /// 离线固定层图片缓存单独配额（字节）：默认 1 GiB。
  ///
  /// 与章节缓存分开计算；区间 0..16 GiB，越界值收敛。
  static const int defaultImagePinnedMaxBytes = 1073741824;
  static const int minImagePinnedMaxBytes = 0;
  static const int maxImagePinnedMaxBytes = 17179869184;

  /// 朗读语速倍率：默认 1.0，区间 0.5–2.0。
  static const double defaultSpeechRate = 1.0;
  static const double minSpeechRate = 0.5;
  static const double maxSpeechRate = 2.0;

  /// 正文列的最大宽度（宽屏下居中，避免一行过长）。
  static const double contentMaxWidth = 720.0;

  /// 边距档位名称。
  static const List<String> marginLabels = <String>['窄', '适中', '宽', '宽裕'];

  /// 首行缩进前缀（两个全角空格）。
  static const String indentPrefix = '\u3000\u3000';

  final double fontSize;

  /// 行高倍数（相对字号）。
  final double lineHeight;

  /// 段间距（单位：行；实际像素 = 值 × 字号 × 行高）。
  final double paragraphSpacing;
  final bool firstLineIndent;
  final ReaderAlign align;
  final ReaderThemeId themeId;
  final ReaderPageMode pageMode;

  /// 页边距档位 0..3。
  final int marginLevel;
  final ReaderFontFamily fontFamily;

  /// 侧边栏左右手模式（壳层与书架共享同一份偏好）。
  final SidebarHand sidebarHand;

  /// 图片阅读的全局默认旋转档位（0/90/180/270 对应 0..3）。
  ///
  /// 仅影响显示方向，不改原图文件；单图与整章调整不写回该值。
  final int imageQuarterTurns;

  /// 阅读时隐藏系统状态栏（仅移动端 Android / iOS 生效，默认关闭）。
  ///
  /// 只在阅读路由处于前台期间应用；退出阅读、关闭开关或桌面平台恢复系统栏。
  final bool hideStatusBar;

  /// 翻页动画（滑淡 / 覆盖 / 无动画，默认覆盖）。
  final ReaderPageTurnAnimation pageTurnAnimation;

  /// 读完当前章后后台预加载的后续章节数（0 表示关闭）。
  ///
  /// 预取章节复用现有章节缓存（`reader.chapter.v2.<bookId>#<index>` 与
  /// cacheindex）持久化；后续整本下载可据此跳过已缓存章节。
  final int preloadChapterCount;

  /// 读完当前章后后台预取后续章节图片的章数（0 表示关闭）。
  final int preloadImageCount;

  /// 是否仅在 WiFi 下预加载章节与图片（默认开启；门控已由
  /// `ReaderController.prefetchAfter` 实现：非 WiFi 网络跳过后台预取）。
  final bool preloadWifiOnly;

  /// 整本下载时图片并发下载数（1..8）。
  final int downloadImageConcurrency;

  /// 整本下载是否包含图片（默认 [defaultDownloadIncludeImages]：
  /// 正文+图片；可切仅正文并记忆）。
  final bool downloadIncludeImages;

  /// 可淘汰图片缓存的最大字节数（默认 512 MiB，单独配额）。
  ///
  /// 变更后由 main 装配处同步到运行中的 ReaderImageCache，尽量热生效。
  final int imageCacheMaxBytes;

  /// 离线固定层图片缓存的最大字节数（默认 1 GiB，单独配额）。
  final int imagePinnedMaxBytes;

  /// 是否按说话人给正文着色（多角色朗读提示，默认关闭）。
  final bool castTint;

  /// 朗读语速倍率（0.5–2.0，默认 1.0）。
  final double speechRate;

  /// 朗读到章末时是否自动接着播放下一章（默认开启）。
  final bool speechAutoNextChapter;

  ReaderThemePalette get palette => ReaderThemes.byId(themeId);

  /// 按视口宽度与边距档位计算左右边距（像素）。
  double horizontalPadding(double viewportWidth) {
    final List<double> lanes;
    if (viewportWidth < 600) {
      lanes = const <double>[12, 18, 26, 36];
    } else if (viewportWidth < 1024) {
      lanes = const <double>[28, 44, 64, 88];
    } else {
      lanes = const <double>[40, 64, 96, 128];
    }
    return lanes[marginLevel.clamp(0, lanes.length - 1)];
  }

  /// 段间距（像素）。
  double paragraphGapPixels() => paragraphSpacing * fontSize * lineHeight;

  ReaderSettings copyWith({
    double? fontSize,
    double? lineHeight,
    double? paragraphSpacing,
    bool? firstLineIndent,
    ReaderAlign? align,
    ReaderThemeId? themeId,
    ReaderPageMode? pageMode,
    int? marginLevel,
    ReaderFontFamily? fontFamily,
    SidebarHand? sidebarHand,
    int? imageQuarterTurns,
    bool? hideStatusBar,
    ReaderPageTurnAnimation? pageTurnAnimation,
    int? preloadChapterCount,
    int? preloadImageCount,
    bool? preloadWifiOnly,
    int? downloadImageConcurrency,
    bool? downloadIncludeImages,
    int? imageCacheMaxBytes,
    int? imagePinnedMaxBytes,
    bool? castTint,
    double? speechRate,
    bool? speechAutoNextChapter,
  }) {
    return ReaderSettings(
      fontSize: (fontSize ?? this.fontSize).clamp(minFontSize, maxFontSize),
      lineHeight: (lineHeight ?? this.lineHeight).clamp(
        minLineHeight,
        maxLineHeight,
      ),
      paragraphSpacing: (paragraphSpacing ?? this.paragraphSpacing).clamp(
        minParagraphSpacing,
        maxParagraphSpacing,
      ),
      firstLineIndent: firstLineIndent ?? this.firstLineIndent,
      align: align ?? this.align,
      themeId: themeId ?? this.themeId,
      pageMode: pageMode ?? this.pageMode,
      marginLevel: (marginLevel ?? this.marginLevel).clamp(
        minMarginLevel,
        maxMarginLevel,
      ),
      fontFamily: fontFamily ?? this.fontFamily,
      sidebarHand: sidebarHand ?? this.sidebarHand,
      imageQuarterTurns: (imageQuarterTurns ?? this.imageQuarterTurns).clamp(
        minImageQuarterTurns,
        maxImageQuarterTurns,
      ),
      hideStatusBar: hideStatusBar ?? this.hideStatusBar,
      pageTurnAnimation: pageTurnAnimation ?? this.pageTurnAnimation,
      preloadChapterCount: (preloadChapterCount ?? this.preloadChapterCount)
          .clamp(minPreloadChapterCount, maxPreloadChapterCount),
      preloadImageCount: (preloadImageCount ?? this.preloadImageCount).clamp(
        minPreloadImageCount,
        maxPreloadImageCount,
      ),
      preloadWifiOnly: preloadWifiOnly ?? this.preloadWifiOnly,
      downloadImageConcurrency:
          (downloadImageConcurrency ?? this.downloadImageConcurrency).clamp(
            minDownloadImageConcurrency,
            maxDownloadImageConcurrency,
          ),
      downloadIncludeImages: downloadIncludeImages ?? this.downloadIncludeImages,
      imageCacheMaxBytes: (imageCacheMaxBytes ?? this.imageCacheMaxBytes).clamp(
        minImageCacheMaxBytes,
        maxImageCacheMaxBytes,
      ),
      imagePinnedMaxBytes: (imagePinnedMaxBytes ?? this.imagePinnedMaxBytes)
          .clamp(minImagePinnedMaxBytes, maxImagePinnedMaxBytes),
      castTint: castTint ?? this.castTint,
      speechRate: (speechRate ?? this.speechRate).clamp(
        minSpeechRate,
        maxSpeechRate,
      ),
      speechAutoNextChapter: speechAutoNextChapter ?? this.speechAutoNextChapter,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'fontSize': fontSize,
      'lineHeight': lineHeight,
      'paragraphSpacing': paragraphSpacing,
      'firstLineIndent': firstLineIndent,
      'align': align.name,
      'themeId': themeId.name,
      'pageMode': pageMode.name,
      'marginLevel': marginLevel,
      'fontFamily': fontFamily.name,
      'sidebarHand': sidebarHand.name,
      'imageQuarterTurns': imageQuarterTurns,
      'hideStatusBar': hideStatusBar,
      'pageTurnAnimation': pageTurnAnimation.name,
      'preloadChapterCount': preloadChapterCount,
      'preloadImageCount': preloadImageCount,
      'preloadWifiOnly': preloadWifiOnly,
      'downloadImageConcurrency': downloadImageConcurrency,
      'downloadIncludeImages': downloadIncludeImages,
      'imageCacheMaxBytes': imageCacheMaxBytes,
      'imagePinnedMaxBytes': imagePinnedMaxBytes,
      'castTint': castTint,
      'speechRate': speechRate,
      'speechAutoNextChapter': speechAutoNextChapter,
    };
  }

  /// 从持久化数据恢复；非法值回退默认并收敛到合法区间。
  static ReaderSettings fromJson(Object? raw) {
    if (raw is! Map) return defaults;
    double readDouble(String key, double fallback) {
      final value = raw[key];
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value.trim()) ?? fallback;
      return fallback;
    }

    final indent = raw['firstLineIndent'];
    final hideStatusBar = raw['hideStatusBar'];
    final includeImages = raw['downloadIncludeImages'];
    final preloadWifiOnly = raw['preloadWifiOnly'];
    final castTint = raw['castTint'];
    final speechAutoNextChapter = raw['speechAutoNextChapter'];
    final rawSpeechRate = readDouble('speechRate', defaultSpeechRate);
    return ReaderSettings(
      fontSize: readDouble('fontSize', defaultFontSize).clamp(
        minFontSize,
        maxFontSize,
      ),
      lineHeight: readDouble('lineHeight', 1.6).clamp(
        minLineHeight,
        maxLineHeight,
      ),
      paragraphSpacing: readDouble('paragraphSpacing', 0.5).clamp(
        minParagraphSpacing,
        maxParagraphSpacing,
      ),
      firstLineIndent: indent is bool ? indent : true,
      align: _enumByName(ReaderAlign.values, raw['align'], ReaderAlign.justify),
      themeId: _enumByName(
        ReaderThemeId.values,
        raw['themeId'],
        ReaderThemeId.paper,
      ),
      pageMode: _enumByName(
        ReaderPageMode.values,
        raw['pageMode'],
        ReaderPageMode.auto,
      ),
      marginLevel: _jsonInt(
        raw['marginLevel'],
        fallback: 1,
      ).clamp(minMarginLevel, maxMarginLevel),
      fontFamily: _enumByName(
        ReaderFontFamily.values,
        raw['fontFamily'],
        ReaderFontFamily.serif,
      ),
      sidebarHand: _enumByName(
        SidebarHand.values,
        raw['sidebarHand'],
        SidebarHand.left,
      ),
      imageQuarterTurns: _jsonInt(
        raw['imageQuarterTurns'],
        fallback: defaultImageQuarterTurns,
      ).clamp(minImageQuarterTurns, maxImageQuarterTurns),
      hideStatusBar: hideStatusBar is bool ? hideStatusBar : false,
      pageTurnAnimation: _enumByName(
        ReaderPageTurnAnimation.values,
        raw['pageTurnAnimation'],
        ReaderPageTurnAnimation.cover,
      ),
      preloadChapterCount: _jsonInt(
        raw['preloadChapterCount'],
        fallback: defaultPreloadChapterCount,
      ).clamp(minPreloadChapterCount, maxPreloadChapterCount),
      preloadImageCount: _jsonInt(
        raw['preloadImageCount'],
        fallback: defaultPreloadImageCount,
      ).clamp(minPreloadImageCount, maxPreloadImageCount),
      preloadWifiOnly:
          preloadWifiOnly is bool ? preloadWifiOnly : defaultPreloadWifiOnly,
      downloadImageConcurrency: _jsonInt(
        raw['downloadImageConcurrency'],
        fallback: defaultDownloadImageConcurrency,
      ).clamp(minDownloadImageConcurrency, maxDownloadImageConcurrency),
      downloadIncludeImages:
          includeImages is bool ? includeImages : defaultDownloadIncludeImages,
      imageCacheMaxBytes: _jsonInt(
        raw['imageCacheMaxBytes'],
        fallback: defaultImageCacheMaxBytes,
      ).clamp(minImageCacheMaxBytes, maxImageCacheMaxBytes),
      imagePinnedMaxBytes: _jsonInt(
        raw['imagePinnedMaxBytes'],
        fallback: defaultImagePinnedMaxBytes,
      ).clamp(minImagePinnedMaxBytes, maxImagePinnedMaxBytes),
      castTint: castTint is bool ? castTint : false,
      speechRate: (rawSpeechRate.isFinite ? rawSpeechRate : defaultSpeechRate)
          .clamp(minSpeechRate, maxSpeechRate),
      speechAutoNextChapter:
          speechAutoNextChapter is bool ? speechAutoNextChapter : true,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ReaderSettings &&
        other.fontSize == fontSize &&
        other.lineHeight == lineHeight &&
        other.paragraphSpacing == paragraphSpacing &&
        other.firstLineIndent == firstLineIndent &&
        other.align == align &&
        other.themeId == themeId &&
        other.pageMode == pageMode &&
        other.marginLevel == marginLevel &&
        other.fontFamily == fontFamily &&
        other.sidebarHand == sidebarHand &&
        other.imageQuarterTurns == imageQuarterTurns &&
        other.hideStatusBar == hideStatusBar &&
        other.pageTurnAnimation == pageTurnAnimation &&
        other.preloadChapterCount == preloadChapterCount &&
        other.preloadImageCount == preloadImageCount &&
        other.preloadWifiOnly == preloadWifiOnly &&
        other.downloadImageConcurrency == downloadImageConcurrency &&
        other.downloadIncludeImages == downloadIncludeImages &&
        other.imageCacheMaxBytes == imageCacheMaxBytes &&
        other.imagePinnedMaxBytes == imagePinnedMaxBytes &&
        other.castTint == castTint &&
        other.speechRate == speechRate &&
        other.speechAutoNextChapter == speechAutoNextChapter;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    fontSize,
    lineHeight,
    paragraphSpacing,
    firstLineIndent,
    align,
    themeId,
    pageMode,
    marginLevel,
    fontFamily,
    sidebarHand,
    imageQuarterTurns,
    hideStatusBar,
    pageTurnAnimation,
    preloadChapterCount,
    preloadImageCount,
    preloadWifiOnly,
    downloadImageConcurrency,
    downloadIncludeImages,
    imageCacheMaxBytes,
    imagePinnedMaxBytes,
    castTint,
    speechRate,
    speechAutoNextChapter,
  ]);
}

T _enumByName<T extends Enum>(List<T> values, Object? raw, T fallback) {
  if (raw is String) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
  }
  return fallback;
}

int _jsonInt(Object? value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) {
    if (!value.isFinite) return fallback;
    try {
      return value.round();
    } on Object {
      return fallback;
    }
  }
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}
