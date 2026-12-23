import '../json_reader.dart';

/// 搜索 / 发现共用的书籍列表规则（对应规范中的 SearchRule / ExploreRule）。
class BookListRule {
  const BookListRule({
    this.checkKeyWord,
    this.bookList,
    this.name,
    this.author,
    this.intro,
    this.kind,
    this.lastChapter,
    this.updateTime,
    this.bookUrl,
    this.coverUrl,
    this.wordCount,
    this.extra = const <String, dynamic>{},
  });

  /// 仅搜索使用：校验搜索结果是否为有效书籍的关键词。
  final String? checkKeyWord;
  final String? bookList;
  final String? name;
  final String? author;
  final String? intro;
  final String? kind;
  final String? lastChapter;
  final String? updateTime;
  final String? bookUrl;
  final String? coverUrl;
  final String? wordCount;

  /// 未识别的原始 JSON 字段，原样保留以向前兼容。
  final Map<String, dynamic> extra;

  factory BookListRule.fromJson(Map<String, dynamic> json) {
    final reader = JsonReader(json);
    return BookListRule(
      checkKeyWord: reader.readString('checkKeyWord'),
      bookList: reader.readString('bookList'),
      name: reader.readString('name'),
      author: reader.readString('author'),
      intro: reader.readString('intro'),
      kind: reader.readString('kind'),
      lastChapter: reader.readString('lastChapter'),
      updateTime: reader.readString('updateTime'),
      bookUrl: reader.readString('bookUrl'),
      coverUrl: reader.readString('coverUrl'),
      wordCount: reader.readString('wordCount'),
      extra: reader.takeUnknown(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...extra,
    if (checkKeyWord != null) 'checkKeyWord': checkKeyWord,
    if (bookList != null) 'bookList': bookList,
    if (name != null) 'name': name,
    if (author != null) 'author': author,
    if (intro != null) 'intro': intro,
    if (kind != null) 'kind': kind,
    if (lastChapter != null) 'lastChapter': lastChapter,
    if (updateTime != null) 'updateTime': updateTime,
    if (bookUrl != null) 'bookUrl': bookUrl,
    if (coverUrl != null) 'coverUrl': coverUrl,
    if (wordCount != null) 'wordCount': wordCount,
  };
}

/// 书籍详情规则。
class BookInfoRule {
  const BookInfoRule({
    this.init,
    this.name,
    this.author,
    this.intro,
    this.kind,
    this.lastChapter,
    this.updateTime,
    this.coverUrl,
    this.tocUrl,
    this.wordCount,
    this.canReName,
    this.downloadUrls,
    this.extra = const <String, dynamic>{},
  });

  final String? init;
  final String? name;
  final String? author;
  final String? intro;
  final String? kind;
  final String? lastChapter;
  final String? updateTime;
  final String? coverUrl;
  final String? tocUrl;
  final String? wordCount;
  final String? canReName;
  final String? downloadUrls;

  /// 未识别的原始 JSON 字段，原样保留以向前兼容。
  final Map<String, dynamic> extra;

  factory BookInfoRule.fromJson(Map<String, dynamic> json) {
    final reader = JsonReader(json);
    return BookInfoRule(
      init: reader.readString('init'),
      name: reader.readString('name'),
      author: reader.readString('author'),
      intro: reader.readString('intro'),
      kind: reader.readString('kind'),
      lastChapter: reader.readString('lastChapter'),
      updateTime: reader.readString('updateTime'),
      coverUrl: reader.readString('coverUrl'),
      tocUrl: reader.readString('tocUrl'),
      wordCount: reader.readString('wordCount'),
      canReName: reader.readString('canReName'),
      downloadUrls: reader.readString('downloadUrls'),
      extra: reader.takeUnknown(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...extra,
    if (init != null) 'init': init,
    if (name != null) 'name': name,
    if (author != null) 'author': author,
    if (intro != null) 'intro': intro,
    if (kind != null) 'kind': kind,
    if (lastChapter != null) 'lastChapter': lastChapter,
    if (updateTime != null) 'updateTime': updateTime,
    if (coverUrl != null) 'coverUrl': coverUrl,
    if (tocUrl != null) 'tocUrl': tocUrl,
    if (wordCount != null) 'wordCount': wordCount,
    if (canReName != null) 'canReName': canReName,
    if (downloadUrls != null) 'downloadUrls': downloadUrls,
  };
}

/// 目录规则。
class TocRule {
  const TocRule({
    this.preUpdateJs,
    this.chapterList,
    this.chapterName,
    this.chapterUrl,
    this.formatJs,
    this.isVolume,
    this.isVip,
    this.isPay,
    this.updateTime,
    this.nextTocUrl,
    this.extra = const <String, dynamic>{},
  });

  final String? preUpdateJs;
  final String? chapterList;
  final String? chapterName;
  final String? chapterUrl;
  final String? formatJs;
  final String? isVolume;
  final String? isVip;
  final String? isPay;
  final String? updateTime;
  final String? nextTocUrl;

  /// 未识别的原始 JSON 字段，原样保留以向前兼容。
  final Map<String, dynamic> extra;

  factory TocRule.fromJson(Map<String, dynamic> json) {
    final reader = JsonReader(json);
    return TocRule(
      preUpdateJs: reader.readString('preUpdateJs'),
      chapterList: reader.readString('chapterList'),
      chapterName: reader.readString('chapterName'),
      chapterUrl: reader.readString('chapterUrl'),
      formatJs: reader.readString('formatJs'),
      isVolume: reader.readString('isVolume'),
      isVip: reader.readString('isVip'),
      isPay: reader.readString('isPay'),
      updateTime: reader.readString('updateTime'),
      nextTocUrl: reader.readString('nextTocUrl'),
      extra: reader.takeUnknown(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...extra,
    if (preUpdateJs != null) 'preUpdateJs': preUpdateJs,
    if (chapterList != null) 'chapterList': chapterList,
    if (chapterName != null) 'chapterName': chapterName,
    if (chapterUrl != null) 'chapterUrl': chapterUrl,
    if (formatJs != null) 'formatJs': formatJs,
    if (isVolume != null) 'isVolume': isVolume,
    if (isVip != null) 'isVip': isVip,
    if (isPay != null) 'isPay': isPay,
    if (updateTime != null) 'updateTime': updateTime,
    if (nextTocUrl != null) 'nextTocUrl': nextTocUrl,
  };
}

/// 正文规则。
class ContentRule {
  const ContentRule({
    this.content,
    this.subContent,
    this.title,
    this.nextContentUrl,
    this.webJs,
    this.sourceRegex,
    this.replaceRegex,
    this.imageStyle,
    this.imageDecode,
    this.payAction,
    this.callBackJs,
    this.contentBatch,
    this.maxBatchSize,
    this.extra = const <String, dynamic>{},
  });

  /// 规范中 `MAX_CONTENT_BATCH_SIZE = 50`。
  static const int maxBatchSizeLimit = 50;

  final String? content;
  final String? subContent;
  final String? title;
  final String? nextContentUrl;
  final String? webJs;
  final String? sourceRegex;
  final String? replaceRegex;
  final String? imageStyle;
  final String? imageDecode;
  final String? payAction;
  final String? callBackJs;
  final String? contentBatch;
  final int? maxBatchSize;

  /// 未识别的原始 JSON 字段，原样保留以向前兼容。
  final Map<String, dynamic> extra;

  factory ContentRule.fromJson(Map<String, dynamic> json) {
    final reader = JsonReader(json);
    return ContentRule(
      content: reader.readString('content'),
      subContent: reader.readString('subContent'),
      title: reader.readString('title'),
      nextContentUrl: reader.readString('nextContentUrl'),
      webJs: reader.readString('webJs'),
      sourceRegex: reader.readString('sourceRegex'),
      replaceRegex: reader.readString('replaceRegex'),
      imageStyle: reader.readString('imageStyle'),
      imageDecode: reader.readString('imageDecode'),
      payAction: reader.readString('payAction'),
      callBackJs: reader.readString('callBackJs'),
      contentBatch: reader.readString('contentBatch'),
      maxBatchSize: reader.readNullableInt('maxBatchSize'),
      extra: reader.takeUnknown(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...extra,
    if (content != null) 'content': content,
    if (subContent != null) 'subContent': subContent,
    if (title != null) 'title': title,
    if (nextContentUrl != null) 'nextContentUrl': nextContentUrl,
    if (webJs != null) 'webJs': webJs,
    if (sourceRegex != null) 'sourceRegex': sourceRegex,
    if (replaceRegex != null) 'replaceRegex': replaceRegex,
    if (imageStyle != null) 'imageStyle': imageStyle,
    if (imageDecode != null) 'imageDecode': imageDecode,
    if (payAction != null) 'payAction': payAction,
    if (callBackJs != null) 'callBackJs': callBackJs,
    if (contentBatch != null) 'contentBatch': contentBatch,
    if (maxBatchSize != null) 'maxBatchSize': maxBatchSize,
  };
}

/// 段评（Review）规则。
///
/// 规范列出的 `summary*`、`reviewDetail*`、`detail*`、`reply*` 系列字段
/// 未在规范中逐一展开，这里通过 [extra] 原样保留（导入导出不丢失），
/// 待后续阶段按锁定上游版本确认键名后再补强类型字段。
class ReviewRule {
  const ReviewRule({
    this.reviewUrl,
    this.avatarRule,
    this.contentRule,
    this.postTimeRule,
    this.reviewQuoteUrl,
    this.voteUpUrl,
    this.voteDownUrl,
    this.postReviewUrl,
    this.postQuoteUrl,
    this.deleteUrl,
    this.enabled = true,
    this.extra = const <String, dynamic>{},
  });

  final String? reviewUrl;
  final String? avatarRule;
  final String? contentRule;
  final String? postTimeRule;
  final String? reviewQuoteUrl;
  final String? voteUpUrl;
  final String? voteDownUrl;
  final String? postReviewUrl;
  final String? postQuoteUrl;
  final String? deleteUrl;
  final bool enabled;

  /// 未识别的原始 JSON 字段（含 `summary*` 等系列），原样保留以向前兼容。
  final Map<String, dynamic> extra;

  factory ReviewRule.fromJson(Map<String, dynamic> json) {
    final reader = JsonReader(json);
    return ReviewRule(
      reviewUrl: reader.readString('reviewUrl'),
      avatarRule: reader.readString('avatarRule'),
      contentRule: reader.readString('contentRule'),
      postTimeRule: reader.readString('postTimeRule'),
      reviewQuoteUrl: reader.readString('reviewQuoteUrl'),
      voteUpUrl: reader.readString('voteUpUrl'),
      voteDownUrl: reader.readString('voteDownUrl'),
      postReviewUrl: reader.readString('postReviewUrl'),
      postQuoteUrl: reader.readString('postQuoteUrl'),
      deleteUrl: reader.readString('deleteUrl'),
      enabled: reader.readBool('enabled', defaultValue: true),
      extra: reader.takeUnknown(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...extra,
    if (reviewUrl != null) 'reviewUrl': reviewUrl,
    if (avatarRule != null) 'avatarRule': avatarRule,
    if (contentRule != null) 'contentRule': contentRule,
    if (postTimeRule != null) 'postTimeRule': postTimeRule,
    if (reviewQuoteUrl != null) 'reviewQuoteUrl': reviewQuoteUrl,
    if (voteUpUrl != null) 'voteUpUrl': voteUpUrl,
    if (voteDownUrl != null) 'voteDownUrl': voteDownUrl,
    if (postReviewUrl != null) 'postReviewUrl': postReviewUrl,
    if (postQuoteUrl != null) 'postQuoteUrl': postQuoteUrl,
    if (deleteUrl != null) 'deleteUrl': deleteUrl,
    'enabled': enabled,
  };
}
