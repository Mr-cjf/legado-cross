/// 正文图文流的有序内容块模型（文本 / 图片）。
///
/// 用于图库漫画（`bookSourceType == 2`）与离线回放（夹具 `blocks[]`）：
/// 块按数组顺序即阅读顺序排列，`source` / `referer` / `encoding` 等字段
/// 原样保留供图片阅读器透传给加载器。本文件不执行任何 JS、不发起网络请求。
library;

/// 图片块 `source` 的已知取值（图库漫画离线夹具约定，未知值原样保留）。
class ContentBlockSources {
  ContentBlockSources._();

  /// 规则在 DOM 内嵌 HTML 中取图（如 `img@html`，或把 `amp-img` 改写为 `img`）。
  static const String domHtml = 'dom-html';

  /// 选择器取图片属性，再用 `@js` 拼接 `<img>` 标签。
  static const String attrJs = 'attr-js';

  /// 从 JSON API 图片数组取 URL 再拼 `<img>`，或由 JS 生成 base64 data URL。
  static const String apiJson = 'api-json';

  /// 静态识别出的页面内联 JSON 字面量图片数组（`@js` 图片源规则）。
  static const String literalArray = 'literal-array';
}

/// 图文流中的一个有序块。
class ContentBlock {
  const ContentBlock({
    required this.type,
    this.text = '',
    this.src = '',
    this.source = '',
    this.selector = '',
    this.sample = '',
    this.referer = '',
    this.encoding = '',
    this.note = '',
    this.alt = '',
    this.intendedError = false,
  });

  /// 文本块类型值。
  static const String typeText = 'text';

  /// 图片块类型值。
  static const String typeImage = 'image';

  /// 块类型：`'text'` 或 `'image'`；未识别类型原样保留。
  final String type;

  /// 文本块正文（仅文本块使用）。
  final String text;

  /// 图片地址（仅图片块使用；离线回放可能是本地素材相对路径）。
  final String src;

  /// 图片来源形态（见 [ContentBlockSources]）；未知值原样保留。
  final String source;

  /// 产生该图片块的规则/选择器（离线回放元信息）。
  final String selector;

  /// 夹具样例编号（如 `S0`）。
  final String sample;

  /// 图片请求 Referer（离线回放元信息）。
  final String referer;

  /// 图片编码形态（如 `base64-data-url`）。
  final String encoding;

  /// 回放说明（演示备注，可空）。
  final String note;

  /// 图片替代文本（可空）。
  final String alt;

  /// 离线夹具标注：该图片块刻意指向不可用素材，用于验证加载失败状态。
  final bool intendedError;

  bool get isText => type == typeText;

  bool get isImage => type == typeImage;

  /// 从夹具/回放的 JSON 对象构造块。
  ///
  /// `type` 缺失时按字段推断：有非空 `src` 视为图片块，否则视为文本块。
  factory ContentBlock.fromJson(Map<String, dynamic> json) {
    String readString(String key) => (json[key] as Object?)?.toString() ?? '';
    var type = readString('type').trim().toLowerCase();
    if (type.isEmpty) {
      type = readString('src').trim().isNotEmpty ? typeImage : typeText;
    }
    final text = json['text'];
    return ContentBlock(
      type: type,
      text: text is String ? text : '',
      src: readString('src'),
      source: readString('source'),
      selector: readString('selector'),
      sample: readString('sample'),
      referer: readString('referer'),
      encoding: readString('encoding'),
      note: readString('note'),
      alt: readString('alt'),
      intendedError: json['intendedError'] == true,
    );
  }

  /// 序列化为回放 JSON（省略默认/空字段）。
  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{'type': type};
    if (isText) {
      map['text'] = text;
    } else if (isImage) {
      map['src'] = src;
      if (source.isNotEmpty) map['source'] = source;
      if (selector.isNotEmpty) map['selector'] = selector;
      if (sample.isNotEmpty) map['sample'] = sample;
      if (referer.isNotEmpty) map['referer'] = referer;
      if (encoding.isNotEmpty) map['encoding'] = encoding;
      if (alt.isNotEmpty) map['alt'] = alt;
      if (intendedError) map['intendedError'] = true;
    }
    if (note.isNotEmpty) map['note'] = note;
    return map;
  }
}

/// 解析回放 JSON 的 `blocks` 数组（图文块有序模型）。
///
/// 非 List 输入返回空列表；列表中的非 Map 项跳过；顺序与输入一致。
List<ContentBlock> parseContentBlocks(Object? raw) {
  if (raw is! List) return const <ContentBlock>[];
  final blocks = <ContentBlock>[];
  for (final item in raw) {
    if (item is Map) {
      blocks.add(ContentBlock.fromJson(Map<String, dynamic>.from(item)));
    }
  }
  return List<ContentBlock>.unmodifiable(blocks);
}
