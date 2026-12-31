/// 书架与阅读进度的数据模型。
///
/// 只依赖纯 Dart 类型，序列化均为 JSON 友好的 Map，便于 [ReaderStorage]
/// 持久化与测试。
library;

import '../../../core/parser/content_blocks.dart';

// ---------------------------------------------------------------------------
// JSON 读取辅助（容错：类型不符时退回默认值）
// ---------------------------------------------------------------------------

int jsonInt(Object? value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

double jsonDouble(Object? value, {double fallback = 0}) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim()) ?? fallback;
  return fallback;
}

String jsonString(Object? value, {String fallback = ''}) {
  if (value is String) return value;
  if (value == null) return fallback;
  return value.toString();
}

Map<String, dynamic>? jsonMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
  return null;
}

List<Object?> jsonList(Object? value) {
  if (value is List) return value;
  return const <Object?>[];
}

/// 把 0..1 的比例格式化为整数百分比文本，如 `62%`。
String percentLabel(double fraction) {
  final clamped = fraction.clamp(0.0, 1.0).toDouble();
  return '${(clamped * 100).round()}%';
}

/// 同址异名内部来源键前缀（对应 [BookSource.variantKey] 的生成规则）。
const String internalSourceKeyPrefix = 'legado-local-variant:';

/// 是否为内部来源键（不能直接展示给用户）。
bool isInternalSourceKey(String key) =>
    key.trim().startsWith(internalSourceKeyPrefix);

/// 无书源名称时的来源展示兜底：仅真实 `bookSourceUrl` 可辨认时展示网址，
/// 内部来源键缺失对应书源时展示缺源文案，不把内部键当 URL。
String sourceFallbackLabel(String? bookSourceUrl, String sourceKey) {
  final url = bookSourceUrl?.trim() ?? '';
  if (url.isNotEmpty) return url;
  final key = sourceKey.trim();
  if (key.isNotEmpty && !isInternalSourceKey(key)) return key;
  return '书源已缺失';
}

// ---------------------------------------------------------------------------
// 书籍
// ---------------------------------------------------------------------------

/// 书籍来源：内置离线示例，或来自网络书源。
enum BookOrigin { demo, network }

/// 书架上的书籍条目。
class BookshelfBook {
  const BookshelfBook({
    required this.id,
    required this.title,
    required this.author,
    this.intro = '',
    this.origin = BookOrigin.demo,
    this.sourceUrl = '',
    this.sourceName = '',
    this.bookUrl = '',
    this.tocUrl = '',
    this.addedAt,
  });

  /// 网络书籍的稳定 id（同一来源键、同一书籍地址视为同一本）。
  static String networkId(String sourceUrl, String bookUrl) {
    return 'net::$sourceUrl::$bookUrl';
  }

  final String id;
  final String title;
  final String author;
  final String intro;
  final BookOrigin origin;

  /// 所属书源的来源键 `BookSource.sourceKey`（仅网络书籍有意义；
  /// 旧书源即 `bookSourceUrl`，同址异名第二条为内部键）。
  final String sourceUrl;

  /// 所属书源的 `bookSourceName` 快照（仅网络书籍有意义；未知时为空串）。
  final String sourceName;
  final String bookUrl;
  final String tocUrl;
  final DateTime? addedAt;

  bool get isDemo => origin == BookOrigin.demo;
  bool get isNetwork => origin == BookOrigin.network;

  /// 封面占位用的首字：去掉书名号等前缀标点后取第一个字符。
  String get coverCharacter {
    final trimmed = title
        .replaceFirst(
          RegExp(
            r'^[\s《「『【（(\[“"‘'
            ']+',
          ),
          '',
        )
        .trim();
    if (trimmed.isEmpty) return '书';
    return String.fromCharCode(trimmed.runes.first);
  }

  BookshelfBook copyWith({
    String? title,
    String? author,
    String? intro,
    BookOrigin? origin,
    String? sourceUrl,
    String? sourceName,
    String? bookUrl,
    String? tocUrl,
    DateTime? addedAt,
  }) {
    return BookshelfBook(
      id: id,
      title: title ?? this.title,
      author: author ?? this.author,
      intro: intro ?? this.intro,
      origin: origin ?? this.origin,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      sourceName: sourceName ?? this.sourceName,
      bookUrl: bookUrl ?? this.bookUrl,
      tocUrl: tocUrl ?? this.tocUrl,
      addedAt: addedAt ?? this.addedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'author': author,
      'intro': intro,
      'origin': origin.name,
      'sourceUrl': sourceUrl,
      'sourceName': sourceName,
      'bookUrl': bookUrl,
      'tocUrl': tocUrl,
      if (addedAt != null) 'addedAt': addedAt!.millisecondsSinceEpoch,
    };
  }

  /// 解析失败（缺少 id）时返回 null，调用方跳过该条而不崩溃。
  static BookshelfBook? tryFromJson(Object? raw) {
    final map = jsonMap(raw);
    if (map == null) return null;
    final id = jsonString(map['id']).trim();
    if (id.isEmpty) return null;
    final title = jsonString(map['title']).trim();
    final author = jsonString(map['author']).trim();
    final addedAtMs = jsonInt(map['addedAt'], fallback: 0);
    return BookshelfBook(
      id: id,
      title: title.isEmpty ? '未命名书籍' : title,
      author: author.isEmpty ? '佚名' : author,
      intro: jsonString(map['intro']),
      origin: jsonString(map['origin']) == BookOrigin.network.name
          ? BookOrigin.network
          : BookOrigin.demo,
      sourceUrl: jsonString(map['sourceUrl']),
      sourceName: jsonString(map['sourceName']),
      bookUrl: jsonString(map['bookUrl']),
      tocUrl: jsonString(map['tocUrl']),
      addedAt: addedAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(addedAtMs)
          : null,
    );
  }
}

// ---------------------------------------------------------------------------
// 阅读进度
// ---------------------------------------------------------------------------

/// 阅读进度：章节序号 + 章节内字符偏移为唯一真源。
class ReadingProgress {
  const ReadingProgress({
    required this.bookId,
    this.chapterIndex = 0,
    this.charOffset = 0,
    this.chapterLength = 0,
    this.chapterCount = 0,
    required this.updatedAt,
  });

  final String bookId;
  final int chapterIndex;
  final int charOffset;

  /// 当前章节总字符数（用于计算章节内比例）。
  final int chapterLength;

  /// 全书章节数（用于计算全书比例）。
  final int chapterCount;
  final DateTime updatedAt;

  /// 章节内进度 0..1。
  double get chapterFraction {
    if (chapterLength <= 0) return 0;
    return (charOffset / chapterLength).clamp(0.0, 1.0).toDouble();
  }

  /// 全书进度 0..1：(章节序号 + 章节内比例) / 总章数。
  double get bookFraction {
    if (chapterCount <= 0) return 0;
    final total = chapterIndex + chapterFraction;
    return (total / chapterCount).clamp(0.0, 1.0).toDouble();
  }

  /// 是否已读完：处于最后一章且章节内比例接近 100%。
  bool get isFinished => chapterCount > 0 && bookFraction >= 0.999;

  /// 是否开始过阅读。
  bool get hasStarted => chapterIndex > 0 || charOffset > 0;

  /// 全书整数百分比（0..100）。
  int get percent => (bookFraction * 100).round();

  ReadingProgress copyWith({
    int? chapterIndex,
    int? charOffset,
    int? chapterLength,
    int? chapterCount,
    DateTime? updatedAt,
  }) {
    return ReadingProgress(
      bookId: bookId,
      chapterIndex: chapterIndex ?? this.chapterIndex,
      charOffset: charOffset ?? this.charOffset,
      chapterLength: chapterLength ?? this.chapterLength,
      chapterCount: chapterCount ?? this.chapterCount,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'bookId': bookId,
      'chapterIndex': chapterIndex,
      'charOffset': charOffset,
      'chapterLength': chapterLength,
      'chapterCount': chapterCount,
      'updatedAt': updatedAt.millisecondsSinceEpoch,
    };
  }

  static ReadingProgress? tryFromJson(Object? raw) {
    final map = jsonMap(raw);
    if (map == null) return null;
    final bookId = jsonString(map['bookId']).trim();
    if (bookId.isEmpty) return null;
    final updatedAtMs = jsonInt(map['updatedAt'], fallback: 0);
    return ReadingProgress(
      bookId: bookId,
      chapterIndex: jsonInt(map['chapterIndex'], fallback: 0).clamp(0, 1 << 30),
      charOffset: jsonInt(map['charOffset'], fallback: 0).clamp(0, 1 << 30),
      chapterLength: jsonInt(
        map['chapterLength'],
        fallback: 0,
      ).clamp(0, 1 << 30),
      chapterCount: jsonInt(map['chapterCount'], fallback: 0).clamp(0, 1 << 30),
      updatedAt: updatedAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(updatedAtMs)
          : DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

// ---------------------------------------------------------------------------
// 目录与章节正文
// ---------------------------------------------------------------------------

/// 目录条目（界面上使用的精简章节信息）。
class ChapterInfo {
  const ChapterInfo({required this.title, required this.url});

  final String title;
  final String url;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'title': title,
    'url': url,
  };

  static ChapterInfo? tryFromJson(Object? raw) {
    final map = jsonMap(raw);
    if (map == null) return null;
    final title = jsonString(map['title']).trim();
    final url = jsonString(map['url']).trim();
    if (title.isEmpty && url.isEmpty) return null;
    return ChapterInfo(title: title.isEmpty ? '未命名章节' : title, url: url);
  }
}

/// 一章正文的加载结果。
class ChapterText {
  const ChapterText({
    required this.title,
    required this.content,
    required this.fromCache,
    this.updatedAt,
    this.blocks = const <ContentBlock>[],
  });

  final String title;

  /// 纯文本正文（文字排版使用；图库漫画等纯图文章节可能为空串）。
  final String content;

  /// 有序图文块（图库漫画 / 离线回放使用）；纯文本章节为空列表。
  final List<ContentBlock> blocks;

  /// 是否直接来自本地缓存（离线可读，未请求网络）。
  final bool fromCache;
  final DateTime? updatedAt;

  /// 本章是否携带图文块（图库漫画图文流）。
  bool get hasBlocks => blocks.isNotEmpty;

  List<String> get paragraphs => splitParagraphs(content);

  /// 规范化正文（段落以单个换行连接）；分页偏移与阅读进度都以它为基准。
  String get normalizedContent => paragraphs.join('\n');

  int get charLength => normalizedContent.length;

  ChapterText copyWith({bool? fromCache, List<ContentBlock>? blocks}) {
    return ChapterText(
      title: title,
      content: content,
      blocks: blocks ?? this.blocks,
      fromCache: fromCache ?? this.fromCache,
      updatedAt: updatedAt,
    );
  }
}

/// 按换行拆分正文段落，去掉空行与首尾空白。
List<String> splitParagraphs(String content) {
  final normalized = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  return normalized
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);
}

// ---------------------------------------------------------------------------
// 试读会话
// ---------------------------------------------------------------------------

/// 未加入书架的试读会话（仅内存，不写入书架、正式进度、最近阅读或书签存储）。
class TrialSession {
  const TrialSession({
    required this.book,
    required this.progress,
    this.bookmarks = const <int>[],
  });

  /// 试读书目；换源后 [book] 的来源字段更新，但 [bookId] 保持不变。
  final BookshelfBook book;

  /// 试读进度（仅内存）。
  final ReadingProgress progress;

  /// 临时书签（章节序号，升序去重；放弃试读即丢弃，加入书架时转入正式书签）。
  final List<int> bookmarks;

  String get bookId => book.id;
  String get sourceUrl => book.sourceUrl;
  String get sourceName => book.sourceName;
  bool get hasBookmarks => bookmarks.isNotEmpty;

  TrialSession copyWith({
    BookshelfBook? book,
    ReadingProgress? progress,
    List<int>? bookmarks,
  }) {
    return TrialSession(
      book: book ?? this.book,
      progress: progress ?? this.progress,
      bookmarks: bookmarks ?? this.bookmarks,
    );
  }
}

/// 规范化书签章节序号：仅保留非负序号，去重并升序排列。
List<int> normalizeBookmarks(Iterable<int> chapters) {
  final set = <int>{};
  for (final chapter in chapters) {
    if (chapter >= 0) set.add(chapter);
  }
  final sorted = set.toList()..sort();
  return List<int>.unmodifiable(sorted);
}

// ---------------------------------------------------------------------------
// 书架筛选
// ---------------------------------------------------------------------------

/// 书架分组筛选。
enum ShelfFilter {
  all('全部'),
  reading('在读'),
  finished('已读完');

  const ShelfFilter(this.label);

  final String label;
}
