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

  /// 来源书源的 `bookSourceUrl`；未知时为空串。
  final String origin;

  /// 来源书源的 `bookSourceName`；未知时为空串。
  final String originName;
}

/// 发现（exploreUrl）分类条目。
class ExploreCategory {
  const ExploreCategory({
    required this.title,
    required this.url,
    this.style,
    this.infoMap,
  });

  final String title;

  /// 原始 URL 模板（可能含 `{{page}}`）。
  final String url;

  /// 原始 `style` 字段（结构由书源自定义，原样保留）。
  final Object? style;

  /// 原始 `infoMap` 字段（结构由书源自定义，原样保留）。
  final Object? infoMap;

  /// 构造第 [page] 页的 URL。
  String pageUrl(int page) => expandUrlTemplate(url, page: page);
}

/// 书籍详情解析结果。
class BookInfo {
  const BookInfo({
    required this.name,
    required this.author,
    required this.bookUrl,
    this.intro = '',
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
  const TocResult({required this.chapters, this.pages = const <String>[]});

  final List<Chapter> chapters;

  /// 实际抓取的目录页 URL（含首页）。
  final List<String> pages;
}

/// 正文解析结果（含分页信息）。
class ContentResult {
  const ContentResult({
    required this.title,
    required this.content,
    this.pages = const <String>[],
  });

  final String title;
  final String content;

  /// 实际抓取的正文页 URL（含首页）。
  final List<String> pages;
}
