import '../json_reader.dart';
import 'rules.dart';

/// Legado 书源数据模型（字段以 `docs/compat/legado-compat-spec.md` 第 1 节为准）。
///
/// 序列化约定：
/// - 可空字符串字段为 null 时不输出；非空默认值字段（如 enabled、respondTime）始终输出；
/// - 未识别的字段保存在 [extra] 中，导出时原样写回（向前兼容）；
/// - 缺失字段取 Legado 默认值。
class BookSource {
  const BookSource({
    required this.bookSourceUrl,
    this.bookSourceName = '',
    this.bookSourceGroup,
    this.bookSourceType = 0,
    this.bookUrlPattern,
    this.customOrder = 0,
    this.enabled = true,
    this.enabledExplore = true,
    this.jsLib,
    this.enabledCookieJar = true,
    this.concurrentRate,
    this.header,
    this.loginUrl,
    this.loginUi,
    this.loginCheckJs,
    this.coverDecodeJs,
    this.bookSourceComment,
    this.variableComment,
    this.lastUpdateTime = 0,
    this.respondTime = defaultRespondTime,
    this.weight = 0,
    this.exploreUrl,
    this.exploreScreen,
    this.ruleExplore = const BookListRule(),
    this.searchUrl,
    this.ruleSearch = const BookListRule(),
    this.ruleBookInfo = const BookInfoRule(),
    this.ruleToc = const TocRule(),
    this.ruleContent = const ContentRule(),
    this.ruleReview = const ReviewRule(),
    this.mainJs,
    this.eventListener = false,
    this.customButton = false,
    this.extra = const <String, dynamic>{},
  });

  /// 规范中 `respondTime` 默认 180000。
  static const int defaultRespondTime = 180000;

  /// `bookSourceType` 上限：0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频。
  static const int maxBookSourceType = 4;

  /// 主键。
  final String bookSourceUrl;
  final String bookSourceName;
  final String? bookSourceGroup;

  /// 0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频。
  final int bookSourceType;
  final String? bookUrlPattern;
  final int customOrder;
  final bool enabled;
  final bool enabledExplore;
  final String? jsLib;
  final bool enabledCookieJar;
  final String? concurrentRate;
  final String? header;
  final String? loginUrl;
  final String? loginUi;
  final String? loginCheckJs;
  final String? coverDecodeJs;
  final String? bookSourceComment;
  final String? variableComment;
  final int lastUpdateTime;
  final int respondTime;
  final int weight;
  final String? exploreUrl;
  final String? exploreScreen;
  final BookListRule ruleExplore;
  final String? searchUrl;
  final BookListRule ruleSearch;
  final BookInfoRule ruleBookInfo;
  final TocRule ruleToc;
  final ContentRule ruleContent;
  final ReviewRule ruleReview;

  /// 纯 JS 单文件书源入口。
  final String? mainJs;
  final bool eventListener;
  final bool customButton;

  /// 未识别的原始 JSON 字段，原样保留以向前兼容。
  final Map<String, dynamic> extra;

  factory BookSource.fromJson(Map<String, dynamic> json) {
    final reader = JsonReader(json);
    return BookSource(
      bookSourceUrl: reader.readStringOrDefault('bookSourceUrl', ''),
      bookSourceName: reader.readStringOrDefault('bookSourceName', ''),
      bookSourceGroup: reader.readString('bookSourceGroup'),
      bookSourceType: reader.readInt('bookSourceType'),
      bookUrlPattern: reader.readString('bookUrlPattern'),
      customOrder: reader.readInt('customOrder'),
      enabled: reader.readBool('enabled', defaultValue: true),
      enabledExplore: reader.readBool('enabledExplore', defaultValue: true),
      jsLib: reader.readString('jsLib'),
      enabledCookieJar: reader.readBool('enabledCookieJar', defaultValue: true),
      concurrentRate: reader.readString('concurrentRate'),
      header: reader.readString('header'),
      loginUrl: reader.readString('loginUrl'),
      loginUi: reader.readString('loginUi'),
      loginCheckJs: reader.readString('loginCheckJs'),
      coverDecodeJs: reader.readString('coverDecodeJs'),
      bookSourceComment: reader.readString('bookSourceComment'),
      variableComment: reader.readString('variableComment'),
      lastUpdateTime: reader.readInt('lastUpdateTime'),
      respondTime: reader.readInt(
        'respondTime',
        defaultValue: defaultRespondTime,
      ),
      weight: reader.readInt('weight'),
      exploreUrl: reader.readString('exploreUrl'),
      exploreScreen: reader.readString('exploreScreen'),
      ruleExplore: BookListRule.fromJson(reader.readObject('ruleExplore')),
      searchUrl: reader.readString('searchUrl'),
      ruleSearch: BookListRule.fromJson(reader.readObject('ruleSearch')),
      ruleBookInfo: BookInfoRule.fromJson(reader.readObject('ruleBookInfo')),
      ruleToc: TocRule.fromJson(reader.readObject('ruleToc')),
      ruleContent: ContentRule.fromJson(reader.readObject('ruleContent')),
      ruleReview: ReviewRule.fromJson(reader.readObject('ruleReview')),
      mainJs: reader.readString('mainJs'),
      eventListener: reader.readBool('eventListener'),
      customButton: reader.readBool('customButton'),
      extra: reader.takeUnknown(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...extra,
    'bookSourceUrl': bookSourceUrl,
    'bookSourceName': bookSourceName,
    'bookSourceType': bookSourceType,
    'customOrder': customOrder,
    'enabled': enabled,
    'enabledExplore': enabledExplore,
    'enabledCookieJar': enabledCookieJar,
    'lastUpdateTime': lastUpdateTime,
    'respondTime': respondTime,
    'weight': weight,
    'ruleExplore': ruleExplore.toJson(),
    'ruleSearch': ruleSearch.toJson(),
    'ruleBookInfo': ruleBookInfo.toJson(),
    'ruleToc': ruleToc.toJson(),
    'ruleContent': ruleContent.toJson(),
    'ruleReview': ruleReview.toJson(),
    'eventListener': eventListener,
    'customButton': customButton,
    if (bookSourceGroup != null) 'bookSourceGroup': bookSourceGroup,
    if (bookUrlPattern != null) 'bookUrlPattern': bookUrlPattern,
    if (jsLib != null) 'jsLib': jsLib,
    if (concurrentRate != null) 'concurrentRate': concurrentRate,
    if (header != null) 'header': header,
    if (loginUrl != null) 'loginUrl': loginUrl,
    if (loginUi != null) 'loginUi': loginUi,
    if (loginCheckJs != null) 'loginCheckJs': loginCheckJs,
    if (coverDecodeJs != null) 'coverDecodeJs': coverDecodeJs,
    if (bookSourceComment != null) 'bookSourceComment': bookSourceComment,
    if (variableComment != null) 'variableComment': variableComment,
    if (exploreUrl != null) 'exploreUrl': exploreUrl,
    if (exploreScreen != null) 'exploreScreen': exploreScreen,
    if (searchUrl != null) 'searchUrl': searchUrl,
    if (mainJs != null) 'mainJs': mainJs,
  };
}
