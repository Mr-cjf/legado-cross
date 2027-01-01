import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../json_reader.dart';
import 'rules.dart';

/// Legado 书源数据模型（字段以 `docs/compat/legado-compat-spec.md` 第 1 节为准）。
///
/// 序列化约定：
/// - 可空字符串字段为 null 时不输出；非空默认值字段（如 enabled、respondTime）始终输出；
/// - 未识别的字段保存在 [extra] 中，导出时原样写回（向前兼容）；
/// - 缺失字段取 Legado 默认值。
class BookSource {
  /// 本地仓库内部携带 [sourceKey] 的字段名；不进入外部 Legado JSON。
  static const String internalSourceKeyField = '_sourceKey';

  /// 本地仓库内部携带「导入时原始 URL 原文」的字段名；不进入外部 Legado JSON。
  static const String internalRawBookSourceUrlField = '_rawBookSourceUrl';

  /// 外部输入可能携带的同名/保留字段，导入时剥离且不写入 extra。
  static const String externalSourceKeyField = 'sourceKey';

  static const String _variantKeyPrefix = 'legado-local-variant:';

  /// 内部 sourceKey 的最大长度；超长键在内部分序列化读取时会被拒绝并回退。
  static const int maxSourceKeyLength = 2048;

  /// 为碰撞后缀（`~2`、`~3`…）预留的长度，避免长基键追加后缀后越界。
  static const int _collisionReserveLength = 32;
  static const int _maxVariantBaseLength =
      maxSourceKeyLength - _collisionReserveLength;

  const BookSource({
    required this.bookSourceUrl,
    String? sourceKey,
    String? rawBookSourceUrl,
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
    // 公开命名参数 sourceKey / rawBookSourceUrl 映射到内部字段，避免把内部
    // 字段暴露为可变 API。
    // ignore: prefer_initializing_formals
  }) : _sourceKey = sourceKey,
       // ignore: prefer_initializing_formals
       _rawBookSourceUrl = rawBookSourceUrl;

  final String? _sourceKey;
  final String? _rawBookSourceUrl;

  /// 仓库内唯一标识。旧数据/未指定时等于 [bookSourceUrl]；
  /// 同址异名条目由 [allocateSourceKey] 分配独立键，并在编辑、排序、
  /// 序列化往返与重启后保持不变。
  String get sourceKey => _sourceKey ?? bookSourceUrl;

  /// 导入时保留的原始 URL 原文（未规范化、未去空白）；旧数据或非导入来源为 null。
  ///
  /// 需要「原始地址」判重口径的调用方应使用
  /// `source.rawBookSourceUrl ?? source.bookSourceUrl`，以便兼容旧记录。
  String? get rawBookSourceUrl => _rawBookSourceUrl;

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
      extra: _sanitizeExternalExtra(reader.takeUnknown()),
    );
  }

  /// 同址异名条目的确定性内部键：编码规范化地址与去首尾空白后的名称。
  /// 仅用于本地标识，不输出到外部导出。
  ///
  /// 普通长度保持编码拼接；若结果超出有界上限（需为碰撞后缀留空间），
  /// 改用稳定 SHA-256 摘要生成短键，确保内部序列化可对称往返。
  static String variantKey(String canonicalUrl, String name) {
    final normalizedName = name.trim();
    final full =
        '$_variantKeyPrefix${_encodeKeyPart(canonicalUrl)}:${_encodeKeyPart(normalizedName)}';
    if (full.length <= _maxVariantBaseLength) return full;
    return '$_variantKeyPrefix${_shortDigest('v\u0000$canonicalUrl\u0000$normalizedName')}';
  }

  /// 为新记录分配 sourceKey：[canonicalUrl] 未被占用时直接使用它；
  /// 否则使用 [variantKey]；若该键已分给已改名的兄弟条目，按确定性计数
  /// 追加 `~2`、`~3`…直到不碰撞。
  ///
  /// [canonicalUrl] 自身超过 [maxSourceKeyLength] 时，即使未占用也返回有界
  /// 的生成键（前缀仍标记为本地键），避免写出内部读取无法接受的长键。
  /// 为空（含纯空白）或含控制字符时同样返回摘要生成键，避免写出空键或
  /// 含控制字符的键。
  ///
  /// 传入的 [occupiedKeys] 只读，不会被写入新键；批量分配请改用
  /// [allocateSourceKeyInto]，复用同一个可变集合即可线性分配。
  static String allocateSourceKey(
    String canonicalUrl,
    String name,
    Iterable<String> occupiedKeys,
  ) {
    // 已是集合时无需再复制整份已占用键。
    final isOccupied = occupiedKeys is Set<String>
        ? occupiedKeys.contains
        : occupiedKeys.toSet().contains;
    return _pickSourceKey(canonicalUrl, name, isOccupied);
  }

  /// 与 [allocateSourceKey] 规则完全一致，但把分配出的键直接加入可变的
  /// [occupiedKeys]。
  ///
  /// 批量导入时循环持有同一个集合即可完成线性分配，不必每条都复制全部
  /// 已占用键（旧实现每次 `toSet()` 复制，整体是 O(N²)）。
  static String allocateSourceKeyInto(
    String canonicalUrl,
    String name,
    Set<String> occupiedKeys,
  ) {
    final key = _pickSourceKey(canonicalUrl, name, occupiedKeys.contains);
    occupiedKeys.add(key);
    return key;
  }

  static String _pickSourceKey(
    String canonicalUrl,
    String name,
    bool Function(String key) isOccupied,
  ) {
    final needsDigest =
        canonicalUrl.trim().isEmpty || _hasControlCharacters(canonicalUrl);
    final primaryKey = !needsDigest && canonicalUrl.length <= maxSourceKeyLength
        ? canonicalUrl
        : '$_variantKeyPrefix${_shortDigest('p\u0000$canonicalUrl')}';
    if (!isOccupied(primaryKey)) return primaryKey;
    final base = variantKey(canonicalUrl, name);
    if (!isOccupied(base)) return base;
    for (var attempt = 2; ; attempt++) {
      final candidate = '$base~$attempt';
      if (candidate.length <= maxSourceKeyLength && !isOccupied(candidate)) {
        return candidate;
      }
    }
  }

  static String _shortDigest(String input) {
    final digest = sha256.convert(utf8.encode(input)).bytes;
    return base64Url.encode(digest).replaceAll('=', '');
  }

  static Map<String, dynamic> _sanitizeExternalExtra(
    Map<String, dynamic> extra,
  ) {
    if (!extra.containsKey(internalSourceKeyField) &&
        !extra.containsKey(externalSourceKeyField) &&
        !extra.containsKey(internalRawBookSourceUrlField)) {
      return extra;
    }
    return Map<String, dynamic>.from(extra)
      ..remove(internalSourceKeyField)
      ..remove(externalSourceKeyField)
      ..remove(internalRawBookSourceUrlField);
  }

  static String _encodeKeyPart(String value) =>
      base64Url.encode(utf8.encode(value)).replaceAll('=', '');

  static bool _hasControlCharacters(String value) {
    for (final code in value.codeUnits) {
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }

  /// 内部持久化序列化：仅当键不同于 [bookSourceUrl] 时附加内部字段。
  Map<String, dynamic> toInternalJson() {
    final json = toJson();
    if (sourceKey != bookSourceUrl) {
      json[internalSourceKeyField] = sourceKey;
    }
    if (_rawBookSourceUrl != null) {
      json[internalRawBookSourceUrlField] = _rawBookSourceUrl;
    }
    return json;
  }

  /// 内部持久化反序列化：不信任非法/异常的内部键，安全回退为 [bookSourceUrl]。
  factory BookSource.fromInternalJson(Map<String, dynamic> json) {
    final rawKey = json[internalSourceKeyField];
    final rawBookSourceUrl = json[internalRawBookSourceUrlField];
    final stripped = Map<String, dynamic>.from(json)
      ..remove(internalSourceKeyField)
      ..remove(internalRawBookSourceUrlField);
    var source = BookSource.fromJson(stripped);
    if (rawBookSourceUrl is String) {
      source = source.copyWith(rawBookSourceUrl: rawBookSourceUrl);
    }
    if (rawKey is! String || rawKey.isEmpty) return source;
    if (rawKey == source.bookSourceUrl) return source;
    if (rawKey.length > maxSourceKeyLength || _hasControlCharacters(rawKey)) {
      return source;
    }
    return source.copyWith(sourceKey: rawKey);
  }

  /// 浅拷贝并替换指定字段；不传 [sourceKey] / [rawBookSourceUrl] 时保留当前
  /// 内部字段。
  BookSource copyWith({
    String? bookSourceUrl,
    String? sourceKey,
    String? rawBookSourceUrl,
    String? bookSourceName,
    String? bookSourceGroup,
    int? bookSourceType,
    String? bookUrlPattern,
    int? customOrder,
    bool? enabled,
    bool? enabledExplore,
    String? jsLib,
    bool? enabledCookieJar,
    String? concurrentRate,
    String? header,
    String? loginUrl,
    String? loginUi,
    String? loginCheckJs,
    String? coverDecodeJs,
    String? bookSourceComment,
    String? variableComment,
    int? lastUpdateTime,
    int? respondTime,
    int? weight,
    String? exploreUrl,
    String? exploreScreen,
    String? searchUrl,
    BookListRule? ruleSearch,
    BookListRule? ruleExplore,
    BookInfoRule? ruleBookInfo,
    TocRule? ruleToc,
    ContentRule? ruleContent,
    ReviewRule? ruleReview,
    String? mainJs,
    bool? eventListener,
    bool? customButton,
    Map<String, dynamic>? extra,
  }) {
    return BookSource(
      bookSourceUrl: bookSourceUrl ?? this.bookSourceUrl,
      sourceKey: sourceKey ?? _sourceKey,
      rawBookSourceUrl: rawBookSourceUrl ?? _rawBookSourceUrl,
      bookSourceName: bookSourceName ?? this.bookSourceName,
      bookSourceGroup: bookSourceGroup ?? this.bookSourceGroup,
      bookSourceType: bookSourceType ?? this.bookSourceType,
      bookUrlPattern: bookUrlPattern ?? this.bookUrlPattern,
      customOrder: customOrder ?? this.customOrder,
      enabled: enabled ?? this.enabled,
      enabledExplore: enabledExplore ?? this.enabledExplore,
      jsLib: jsLib ?? this.jsLib,
      enabledCookieJar: enabledCookieJar ?? this.enabledCookieJar,
      concurrentRate: concurrentRate ?? this.concurrentRate,
      header: header ?? this.header,
      loginUrl: loginUrl ?? this.loginUrl,
      loginUi: loginUi ?? this.loginUi,
      loginCheckJs: loginCheckJs ?? this.loginCheckJs,
      coverDecodeJs: coverDecodeJs ?? this.coverDecodeJs,
      bookSourceComment: bookSourceComment ?? this.bookSourceComment,
      variableComment: variableComment ?? this.variableComment,
      lastUpdateTime: lastUpdateTime ?? this.lastUpdateTime,
      respondTime: respondTime ?? this.respondTime,
      weight: weight ?? this.weight,
      exploreUrl: exploreUrl ?? this.exploreUrl,
      exploreScreen: exploreScreen ?? this.exploreScreen,
      searchUrl: searchUrl ?? this.searchUrl,
      ruleSearch: ruleSearch ?? this.ruleSearch,
      ruleExplore: ruleExplore ?? this.ruleExplore,
      ruleBookInfo: ruleBookInfo ?? this.ruleBookInfo,
      ruleToc: ruleToc ?? this.ruleToc,
      ruleContent: ruleContent ?? this.ruleContent,
      ruleReview: ruleReview ?? this.ruleReview,
      mainJs: mainJs ?? this.mainJs,
      eventListener: eventListener ?? this.eventListener,
      customButton: customButton ?? this.customButton,
      extra: extra ?? this.extra,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    for (final entry in extra.entries)
      if (entry.key != internalSourceKeyField &&
          entry.key != externalSourceKeyField &&
          entry.key != internalRawBookSourceUrlField)
        entry.key: entry.value,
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
