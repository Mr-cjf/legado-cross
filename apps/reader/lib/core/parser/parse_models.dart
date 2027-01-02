import '../contracts/rule_engine.dart';
import 'content_blocks.dart';
import 'url_utils.dart';

/// 搜索结果 / 发现列表中的书籍条目。
class SearchBook {
  const SearchBook({
    required this.name,
    required this.author,
    required this.bookUrl,
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.coverUrl = '',
    this.wordCount = '',
    this.origin = '',
    this.originName = '',
  });

  final String name;
  final String author;
  final String bookUrl;
  final String intro;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String coverUrl;
  final String wordCount;

  /// 来源书源的唯一键（`BookSource.sourceKey`，旧书源默认等于
  /// `bookSourceUrl`，同址异名书源为内部键）；未知时为空串。
  final String origin;

  /// 来源书源的 `bookSourceName`；未知时为空串。
  final String originName;
}

/// `exploreUrl` 条目 `style` 字段的结构化解释。
///
/// 语义说明（**语义待验证**）：规范第 1 节只列出 `exploreUrl` JSON 的
/// `title` / `url` / `style` / `infoMap`，未展开 `style` 的键名与含义。
/// 本实现假设 `style` 的键名取自 Android Flexbox 布局参数约定，按 JSON
/// 声明值原样解释：例如 `layout_flexBasisPercent: 0.25` 解释为占父容器
/// 主轴 25%（即每行约 4 个），不按真机录屏观测到的渲染结果反推。
/// 未识别的键原样保留在 [extra]；未知键的语义同为「语义待验证」。
class ExploreLayout {
  const ExploreLayout({
    this.flexGrow,
    this.flexShrink,
    this.flexBasisPercent,
    this.alignSelf,
    this.order,
    this.wrapBefore,
    this.minWidth,
    this.minHeight,
    this.maxWidth,
    this.maxHeight,
    this.marginLeft,
    this.marginTop,
    this.marginRight,
    this.marginBottom,
    this.extra = const <String, dynamic>{},
  });

  /// 未配置 `style` 时的默认布局（全部参数缺省）。
  static const ExploreLayout none = ExploreLayout();

  /// `layout_flexGrow`。
  final double? flexGrow;

  /// `layout_flexShrink`。
  final double? flexShrink;

  /// `layout_flexBasisPercent`（声明值，0~1 表示占父容器主轴的比例）。
  final double? flexBasisPercent;

  /// `layout_alignSelf`（保留声明值，枚举含义**语义待验证**）。
  final num? alignSelf;

  /// `layout_order`。
  final int? order;

  /// `layout_wrapBefore`。
  final bool? wrapBefore;

  /// `layout_minWidth`（单位**语义待验证**，按声明值保留）。
  final double? minWidth;

  /// `layout_minHeight`（单位**语义待验证**，按声明值保留）。
  final double? minHeight;

  /// `layout_maxWidth`（单位**语义待验证**，按声明值保留）。
  final double? maxWidth;

  /// `layout_maxHeight`（单位**语义待验证**，按声明值保留）。
  final double? maxHeight;

  /// `layout_marginLeft`（单位**语义待验证**，按声明值保留）。
  final double? marginLeft;

  /// `layout_marginTop`（单位**语义待验证**，按声明值保留）。
  final double? marginTop;

  /// `layout_marginRight`（单位**语义待验证**，按声明值保留）。
  final double? marginRight;

  /// `layout_marginBottom`（单位**语义待验证**，按声明值保留）。
  final double? marginBottom;

  /// 未识别的 style 键，原样保留。
  final Map<String, dynamic> extra;

  /// 是否带有任何已知布局参数或未知键。
  bool get hasValues =>
      flexGrow != null ||
      flexShrink != null ||
      flexBasisPercent != null ||
      alignSelf != null ||
      order != null ||
      wrapBefore != null ||
      minWidth != null ||
      minHeight != null ||
      maxWidth != null ||
      maxHeight != null ||
      marginLeft != null ||
      marginTop != null ||
      marginRight != null ||
      marginBottom != null ||
      extra.isNotEmpty;

  /// 依据 [flexBasisPercent] 的声明值推算每行可排列数量（**语义待验证**）。
  ///
  /// 例如声明 `0.25` 解释为 25% 宽度，返回 4。缺省、非正数或大于 1 时
  /// 无法推算，返回 null（由 UI 按默认流式布局处理）。
  int? get itemsPerRow {
    final basis = flexBasisPercent;
    if (basis == null || basis <= 0 || basis > 1) return null;
    final count = (1 / basis).round();
    return count < 1 ? 1 : count;
  }
}

/// 发现（exploreUrl）条目类型（交接稿分类三态：分组标题 / 分类链接 / 按钮）。
enum ExploreEntryType {
  /// 可点击的分类链接（默认）。
  link,

  /// 分组标题（不可点击）。
  title,

  /// 维护按钮（带 `action` 字符串，本分支不执行 JS）。
  button,
}

/// 发现（exploreUrl）分类条目。
class ExploreCategory {
  const ExploreCategory({
    required this.title,
    required this.url,
    this.type = ExploreEntryType.link,
    this.action = '',
    this.style,
    this.infoMap,
    this.layout = ExploreLayout.none,
    this.infoFields = const <String, String>{},
  });

  final String title;

  /// 原始 URL 模板（可能含 `{{page}}`）。
  final String url;

  /// 条目类型（分组标题 / 分类链接 / 按钮）。
  final ExploreEntryType type;

  /// 按钮的 `action` 字符串（仅 [ExploreEntryType.button] 使用；
  /// 本分支只静态保存，不执行 JS）。
  final String action;

  /// 原始 `style` 字段（结构由书源自定义，原样保留）。
  final Object? style;

  /// 原始 `infoMap` 字段（结构由书源自定义，原样保留）。
  final Object? infoMap;

  /// `style` 的结构化排版解释（见 [ExploreLayout] 语义说明）。
  final ExploreLayout layout;

  /// `infoMap` 的结构化键值解释（标量值转字符串；**语义待验证**：
  /// 假设为字段名到规则/占位键的映射）。
  final Map<String, String> infoFields;

  /// 是否为分组标题项：`title` 非空且 `url` 为空（按钮不视为分组标题），
  /// 不可点击、用于在发现页中分组展示。
  bool get isGroupHeader =>
      type != ExploreEntryType.button &&
      url.trim().isEmpty &&
      title.trim().isNotEmpty;

  /// 是否为维护按钮项。
  bool get isButton => type == ExploreEntryType.button;

  /// `url` 是否为 JS 动态地址（`@js:` / `<js>` / `javascript:`）。
  ///
  /// 本模型只做静态识别、不执行 JS；动态分类地址由 `SourceParser` 用
  /// JS 求值器求值后，把结果传给 [pageUrl] 的 `evaluatedDynamicUrl`。
  bool get isDynamicUrl => _dynamicUrlPattern.hasMatch(url);

  static final RegExp _dynamicUrlPattern = RegExp(
    r'^\s*(?:@js:|<js>|javascript:)',
    caseSensitive: false,
  );

  /// 构造第 [page] 页的 URL。
  ///
  /// 不传 [bookSourceUrl] 时保持旧行为（仅展开 `{{page}}`，其余占位符原样
  /// 保留）；传入时改用与搜索共用的白名单动态模板展开（仅支持 `{{page}}`、
  /// `{{source.getBookSourceUrl()}}` 与同义的 `{{baseUrl}}`，其他未知表达式
  /// 抛出 [DynamicUrlTemplateException]）。
  ///
  /// 动态脚本地址（[isDynamicUrl]）需要先由 JS 求值器执行脚本（`page` 变量
  /// 由求值上下文提供）；求值结果通过 [evaluatedDynamicUrl] 传入后，按与静态
  /// 分类地址相同的白名单模板展开（`{{page}}` 等）。同步调用无法执行脚本，
  /// 未传 [evaluatedDynamicUrl] 时仍抛出固定原因，避免把脚本文本当 URL 使用。
  String pageUrl(
    int page, {
    String? bookSourceUrl,
    String? evaluatedDynamicUrl,
  }) {
    if (bookSourceUrl == null) return expandUrlTemplate(url, page: page);
    if (isDynamicUrl) {
      final evaluated = evaluatedDynamicUrl?.trim() ?? '';
      if (evaluated.isEmpty) {
        throw const DynamicUrlTemplateException('分类地址是动态脚本地址，需先经 JS 求值');
      }
      return expandUrlTemplateWithContext(
        evaluated,
        page: page,
        bookSourceUrl: bookSourceUrl,
      );
    }
    return expandUrlTemplateWithContext(
      url,
      page: page,
      bookSourceUrl: bookSourceUrl,
    );
  }
}

/// 书籍详情解析结果。
class BookInfo {
  const BookInfo({
    required this.name,
    required this.author,
    required this.bookUrl,
    this.intro = '',
    this.status = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.coverUrl = '',
    this.tocUrl = '',
    this.wordCount = '',
    this.canReName = false,
    this.downloadUrls = const <String>[],
  });

  final String name;
  final String author;
  final String bookUrl;
  final String intro;

  /// 连载状态（`ruleBookInfo.status`，如「连载中」「已完结」；缺失为空串）。
  final String status;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String coverUrl;
  final String tocUrl;
  final String wordCount;
  final bool canReName;
  final List<String> downloadUrls;
}

/// 目录章节条目。
class Chapter {
  const Chapter({
    required this.index,
    required this.title,
    required this.url,
    this.isVolume = false,
    this.isVip = false,
    this.isPay = false,
    this.updateTime = '',
  });

  /// 从 0 开始的章节序号。
  final int index;
  final String title;
  final String url;
  final bool isVolume;
  final bool isVip;
  final bool isPay;
  final String updateTime;
}

/// 目录解析结果（含分页信息）。
class TocResult {
  const TocResult({
    required this.chapters,
    this.pages = const <String>[],
    this.diagnostics = const <JsDiagnostic>[],
    this.isComplete = true,
  });

  final List<Chapter> chapters;

  /// 实际抓取的目录页 URL（含首页）。
  final List<String> pages;

  /// 目录阶段产生的结构化诊断（如后续页无匹配、未接入能力的字段）。
  final List<JsDiagnostic> diagnostics;

  /// 后续页章节列表无匹配而提前停止时为 false。
  final bool isComplete;
}

/// `ruleContent.imageStyle` 的显示模式（**语义待验证**）。
///
/// 规范仅列出字段名 `imageStyle`，未展开取值语义。本实现假设取值为
/// 单个风格标识（如 `FULL` / `TEXT`），按标识归类，其余值归入 [unknown]
/// 并保留原始文本。
enum ContentImageMode {
  /// 铺满显示（对应声明值 `FULL`）。
  full,

  /// 文字样式显示（对应声明值 `TEXT`，具体渲染由 UI 决定）。
  text,

  /// 隐藏图片（对应声明值 `NONE` / `HIDDEN` / `OFF`）。
  hidden,

  /// 未识别的声明值（**语义待验证**）。
  unknown,
}

/// `ruleContent.imageStyle` 的结构化解释结果。
class ContentImageStyle {
  const ContentImageStyle({required this.raw, required this.mode});

  /// 书源中的原始声明值（去首尾空白）。
  final String raw;

  /// 归类后的显示模式。
  final ContentImageMode mode;
}

/// 正文解析结果（含分页信息）。
class ContentResult {
  const ContentResult({
    required this.title,
    required this.content,
    this.pages = const <String>[],
    this.resources = const <String>[],
    this.imageStyle,
    this.diagnostics = const <JsDiagnostic>[],
    this.blocks = const <ContentBlock>[],
  });

  final String title;
  final String content;

  /// 实际抓取的正文页 URL（含首页）。
  final List<String> pages;

  /// 按 `ruleContent.sourceRegex` 从正文中提取的资源 URL（已解析为绝对
  /// URL、去重保序；未配置该字段时为空列表）。
  final List<String> resources;

  /// `ruleContent.imageStyle` 的结构化解释（未配置时为 null）。
  final ContentImageStyle? imageStyle;

  /// 正文阶段产生的结构化诊断（如未接入能力的字段）。
  final List<JsDiagnostic> diagnostics;

  /// 正文静态提取出的有序图文块（按阅读顺序；仅识别到图片时非空，
  /// 纯文本正文为空列表，此时 [content] 保持原有文本语义）。
  final List<ContentBlock> blocks;

  /// 是否识别到图文块（为 true 时阅读器切换图文流渲染）。
  bool get hasBlocks => blocks.isNotEmpty;
}

/// 段评条目（由 `ruleReview` 解析得到）。
class ReviewItem {
  const ReviewItem({
    required this.content,
    this.avatarUrl = '',
    this.postTime = '',
  });

  /// 段评正文（`ruleReview.contentRule`）。
  final String content;

  /// 评论者头像 URL（`ruleReview.avatarRule`，已解析为绝对 URL；可空）。
  final String avatarUrl;

  /// 发布时间文本（`ruleReview.postTimeRule`；可空）。
  final String postTime;
}

/// 段评解析结果。
class ReviewResult {
  const ReviewResult({
    this.items = const <ReviewItem>[],
    this.pages = const <String>[],
    this.diagnostics = const <JsDiagnostic>[],
    this.skipped = false,
  });

  final List<ReviewItem> items;

  /// 实际抓取的段评页 URL。
  final List<String> pages;

  /// 段评阶段产生的结构化诊断（能力未接入字段、未验证字段等）。
  final List<JsDiagnostic> diagnostics;

  /// 书源明确关闭段评（`ruleReview.enabled=false`）时为 true，
  /// 此时不发起抓取且 [items] 为空，并由 [diagnostics] 给出说明。
  final bool skipped;
}
