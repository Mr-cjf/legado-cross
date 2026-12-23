import 'dart:convert';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../models/book_source.dart';
import '../models/rules.dart';
import 'parse_models.dart';
import 'parser_exception.dart';
import 'url_utils.dart';

/// 书源解析层：以 [RuleEngine] 与 [SourceHttpClient] 契约为依赖，
/// 完成搜索、发现、详情、目录、正文的抓取与结构化解析。
///
/// 所有失败路径均抛出带定位信息（阶段 / 字段 / 规则 / URL / 状态码）的
/// [ParserException]，不静默返回空结果。
class SourceParser {
  SourceParser({
    required this.ruleEngine,
    required this.httpClient,
    this.maxPages = 20,
  }) : assert(maxPages > 0, 'maxPages 必须大于 0');

  final RuleEngine ruleEngine;
  final SourceHttpClient httpClient;

  /// 目录 / 正文分页抓取的最大页数（含首页）。
  final int maxPages;

  // ---------------------------------------------------------------------------
  // 搜索
  // ---------------------------------------------------------------------------

  /// 按书源 `searchUrl` 搜索关键词 [key]，返回结构化书籍列表。
  Future<List<SearchBook>> search(
    BookSource source,
    String key, {
    int page = 1,
  }) async {
    const phase = 'search';
    final searchUrl = source.searchUrl;
    if (searchUrl == null || searchUrl.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '书源未配置 searchUrl',
        field: 'searchUrl',
      );
    }
    final bookListRule = source.ruleSearch.bookList;
    if (bookListRule == null || bookListRule.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '缺少规则字段 ruleSearch.bookList',
        field: 'ruleSearch.bookList',
      );
    }
    final url = expandUrlTemplate(searchUrl, key: key, page: page);
    final response = await _fetch(phase: phase, url: url);
    final pageUrl = _pageUrl(response, url);
    return _parseBookList(
      source: source,
      rule: source.ruleSearch,
      phase: phase,
      fieldPrefix: 'ruleSearch',
      pageUrl: pageUrl,
      body: response.body,
    );
  }

  // ---------------------------------------------------------------------------
  // 发现（explore）
  // ---------------------------------------------------------------------------

  /// 解析书源的 `exploreUrl` JSON（`title` / `url` / `style` / `infoMap`）。
  List<ExploreCategory> parseExploreUrl(BookSource source) =>
      parseExploreCategories(source.exploreUrl);

  /// 解析原始 exploreUrl JSON 文本。
  List<ExploreCategory> parseExploreCategories(
    String? raw, {
    String phase = 'explore',
  }) {
    if (raw == null || raw.trim().isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '书源未配置 exploreUrl',
        field: 'exploreUrl',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: 'exploreUrl 不是合法 JSON: $e',
        field: 'exploreUrl',
        rule: raw,
        cause: e,
      );
    }
    if (decoded is! List) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: 'exploreUrl 必须是 JSON 数组',
        field: 'exploreUrl',
        rule: raw,
      );
    }
    final categories = <ExploreCategory>[];
    for (var i = 0; i < decoded.length; i++) {
      final entry = decoded[i];
      if (entry is! Map) {
        throw ParserException(
          kind: ParserErrorKind.invalidFormat,
          phase: phase,
          message: 'exploreUrl 第 ${i + 1} 项不是 JSON 对象',
          field: 'exploreUrl[$i]',
        );
      }
      final map = Map<String, dynamic>.from(entry);
      final title = (map['title'] as Object?)?.toString().trim() ?? '';
      final url = (map['url'] as Object?)?.toString().trim() ?? '';
      if (title.isEmpty && url.isEmpty) {
        throw ParserException(
          kind: ParserErrorKind.invalidFormat,
          phase: phase,
          message: 'exploreUrl 第 ${i + 1} 项缺少 title 与 url',
          field: 'exploreUrl[$i]',
        );
      }
      categories.add(
        ExploreCategory(
          title: title,
          url: url,
          style: map['style'],
          infoMap: map['infoMap'],
        ),
      );
    }
    if (categories.isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.emptyResult,
        phase: phase,
        message: 'exploreUrl 未配置任何分类',
        field: 'exploreUrl',
        rule: raw,
      );
    }
    return categories;
  }

  /// 抓取某个发现分类的第 [page] 页，按 `ruleExplore` 解析书籍列表。
  Future<List<SearchBook>> exploreBooks(
    BookSource source,
    ExploreCategory category, {
    int page = 1,
  }) async {
    const phase = 'explore';
    if (category.url.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '发现分类未配置 url',
        field: 'exploreUrl.url',
      );
    }
    final bookListRule = source.ruleExplore.bookList;
    if (bookListRule == null || bookListRule.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '缺少规则字段 ruleExplore.bookList',
        field: 'ruleExplore.bookList',
      );
    }
    final url = resolveUrl(source.bookSourceUrl, category.pageUrl(page));
    final response = await _fetch(phase: phase, url: url);
    final pageUrl = _pageUrl(response, url);
    return _parseBookList(
      source: source,
      rule: source.ruleExplore,
      phase: phase,
      fieldPrefix: 'ruleExplore',
      pageUrl: pageUrl,
      body: response.body,
    );
  }

  // ---------------------------------------------------------------------------
  // 详情
  // ---------------------------------------------------------------------------

  /// 抓取 [bookUrl] 页面并按 `ruleBookInfo` 解析书籍详情。
  Future<BookInfo> bookInfo(BookSource source, String bookUrl) async {
    const phase = 'bookInfo';
    if (bookUrl.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '缺少书籍详情 URL',
        field: 'bookUrl',
      );
    }
    final rule = source.ruleBookInfo;
    if (rule.name == null || rule.name!.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '缺少规则字段 ruleBookInfo.name',
        field: 'ruleBookInfo.name',
      );
    }
    final response = await _fetch(phase: phase, url: bookUrl);
    final pageUrl = _pageUrl(response, bookUrl);
    final context = RuleContext(
      baseUrl: pageUrl,
      sourceKey: source.bookSourceUrl,
    );
    Object? content = response.body;
    if (rule.init != null && rule.init!.trim().isNotEmpty) {
      final initResponse = await _eval(
        phase: phase,
        field: 'ruleBookInfo.init',
        rule: rule.init,
        content: content,
        context: context,
        mode: RuleResultMode.first,
      );
      final initValue = (initResponse.first ?? '').trim();
      if (initValue.isEmpty) {
        throw ParserException(
          kind: ParserErrorKind.emptyResult,
          phase: phase,
          message: 'init 规则未匹配到详情容器',
          field: 'ruleBookInfo.init',
          rule: rule.init,
          url: pageUrl,
        );
      }
      content = initValue;
    }
    final name = await _requiredScalar(
      rule.name,
      'ruleBookInfo.name',
      phase,
      content,
      context,
      pageUrl,
    );
    final author = await _scalar(
      rule.author,
      'ruleBookInfo.author',
      phase,
      content,
      context,
    );
    final intro = await _scalar(
      rule.intro,
      'ruleBookInfo.intro',
      phase,
      content,
      context,
    );
    final kind = await _scalar(
      rule.kind,
      'ruleBookInfo.kind',
      phase,
      content,
      context,
    );
    final lastChapter = await _scalar(
      rule.lastChapter,
      'ruleBookInfo.lastChapter',
      phase,
      content,
      context,
    );
    final updateTime = await _scalar(
      rule.updateTime,
      'ruleBookInfo.updateTime',
      phase,
      content,
      context,
    );
    final coverRaw = await _scalar(
      rule.coverUrl,
      'ruleBookInfo.coverUrl',
      phase,
      content,
      context,
    );
    final tocRaw = await _scalar(
      rule.tocUrl,
      'ruleBookInfo.tocUrl',
      phase,
      content,
      context,
    );
    final wordCount = await _scalar(
      rule.wordCount,
      'ruleBookInfo.wordCount',
      phase,
      content,
      context,
    );
    final canReNameRaw = await _scalar(
      rule.canReName,
      'ruleBookInfo.canReName',
      phase,
      content,
      context,
    );
    final downloadResponse = await _evalOptional(
      phase: phase,
      field: 'ruleBookInfo.downloadUrls',
      rule: rule.downloadUrls,
      content: content,
      context: context,
      mode: RuleResultMode.all,
    );
    final downloadUrls = downloadResponse.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .map((v) => resolveUrl(pageUrl, v))
        .toList(growable: false);
    return BookInfo(
      name: name,
      author: author,
      bookUrl: pageUrl,
      intro: intro,
      kind: kind,
      lastChapter: lastChapter,
      updateTime: updateTime,
      coverUrl: coverRaw.isEmpty ? '' : resolveUrl(pageUrl, coverRaw),
      tocUrl: tocRaw.isEmpty ? pageUrl : resolveUrl(pageUrl, tocRaw),
      wordCount: wordCount,
      canReName: _parseBool(canReNameRaw),
      downloadUrls: downloadUrls,
    );
  }

  // ---------------------------------------------------------------------------
  // 目录
  // ---------------------------------------------------------------------------

  /// 抓取 [tocUrl] 并按 `ruleToc` 解析章节列表，跟随 `nextTocUrl` 分页。
  Future<TocResult> toc(BookSource source, String tocUrl) async {
    const phase = 'toc';
    if (tocUrl.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '缺少目录 URL',
        field: 'tocUrl',
      );
    }
    final rule = source.ruleToc;
    final chapters = <Chapter>[];
    final visited = <String>{};
    final pages = <String>[];
    var currentUrl = tocUrl;
    var pageCount = 0;
    while (true) {
      if (!visited.add(currentUrl)) break;
      final response = await _fetch(phase: phase, url: currentUrl);
      final pageUrl = _pageUrl(response, currentUrl);
      pages.add(pageUrl);
      final context = RuleContext(
        baseUrl: pageUrl,
        sourceKey: source.bookSourceUrl,
      );
      final items = await _tocItems(
        rule,
        phase,
        response.body,
        pageUrl,
        context,
      );
      for (final item in items) {
        final index = chapters.length;
        final title = await _itemField(
          rule.chapterName,
          'ruleToc.chapterName',
          phase,
          item,
          context,
          pageUrl,
          index,
        );
        final urlRaw = await _itemField(
          rule.chapterUrl,
          'ruleToc.chapterUrl',
          phase,
          item,
          context,
          pageUrl,
          index,
        );
        final isVolume = _parseBool(
          await _scalar(
            rule.isVolume,
            'ruleToc.isVolume',
            phase,
            item,
            context,
          ),
        );
        final isVip = _parseBool(
          await _scalar(rule.isVip, 'ruleToc.isVip', phase, item, context),
        );
        final isPay = _parseBool(
          await _scalar(rule.isPay, 'ruleToc.isPay', phase, item, context),
        );
        final updateTime = await _scalar(
          rule.updateTime,
          'ruleToc.updateTime',
          phase,
          item,
          context,
        );
        chapters.add(
          Chapter(
            index: index,
            title: title,
            url: resolveUrl(pageUrl, urlRaw),
            isVolume: isVolume,
            isVip: isVip,
            isPay: isPay,
            updateTime: updateTime,
          ),
        );
      }
      pageCount++;
      if (pageCount >= maxPages) break;
      final nextResponse = await _evalOptional(
        phase: phase,
        field: 'ruleToc.nextTocUrl',
        rule: rule.nextTocUrl,
        content: response.body,
        context: context,
        mode: RuleResultMode.all,
      );
      String? nextUrl;
      for (final raw in nextResponse.values) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        final resolved = resolveUrl(pageUrl, trimmed);
        if (!visited.contains(resolved)) {
          nextUrl = resolved;
          break;
        }
      }
      if (nextUrl == null) break;
      currentUrl = nextUrl;
    }
    if (chapters.isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.emptyResult,
        phase: phase,
        message: '目录未解析到任何章节',
        field: 'ruleToc.chapterList',
        rule: rule.chapterList,
        url: pages.isEmpty ? tocUrl : pages.first,
      );
    }
    return TocResult(chapters: chapters, pages: pages);
  }

  // ---------------------------------------------------------------------------
  // 正文
  // ---------------------------------------------------------------------------

  /// 抓取 [chapterUrl] 并按 `ruleContent` 解析正文，跟随 `nextContentUrl` 分页。
  Future<ContentResult> content(BookSource source, String chapterUrl) async {
    const phase = 'content';
    if (chapterUrl.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '缺少章节 URL',
        field: 'chapterUrl',
      );
    }
    final rule = source.ruleContent;
    if (rule.content == null || rule.content!.trim().isEmpty) {
      throw const ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '缺少规则字段 ruleContent.content',
        field: 'ruleContent.content',
      );
    }
    final visited = <String>{};
    final pages = <String>[];
    final segments = <String>[];
    var title = '';
    var currentUrl = chapterUrl;
    var pageCount = 0;
    while (true) {
      if (!visited.add(currentUrl)) break;
      final response = await _fetch(phase: phase, url: currentUrl);
      final pageUrl = _pageUrl(response, currentUrl);
      pages.add(pageUrl);
      final context = RuleContext(
        baseUrl: pageUrl,
        sourceKey: source.bookSourceUrl,
      );
      if (pageCount == 0) {
        title = await _scalar(
          rule.title,
          'ruleContent.title',
          phase,
          response.body,
          context,
        );
      }
      var pageText = await _extractContent(
        rule,
        phase,
        response.body,
        pageUrl,
        context,
      );
      final sub = await _evalOptional(
        phase: phase,
        field: 'ruleContent.subContent',
        rule: rule.subContent,
        content: response.body,
        context: context,
        mode: RuleResultMode.all,
      );
      final subText = sub.values
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .join('\n');
      if (subText.isNotEmpty) {
        pageText = pageText.isEmpty ? subText : '$pageText\n$subText';
      }
      if (pageText.isEmpty) {
        throw ParserException(
          kind: ParserErrorKind.emptyResult,
          phase: phase,
          message: '正文规则未匹配到内容',
          field: 'ruleContent.content',
          rule: rule.content,
          url: pageUrl,
        );
      }
      segments.add(pageText);
      pageCount++;
      if (pageCount >= maxPages) break;
      final nextResponse = await _evalOptional(
        phase: phase,
        field: 'ruleContent.nextContentUrl',
        rule: rule.nextContentUrl,
        content: response.body,
        context: context,
        mode: RuleResultMode.first,
      );
      final nextRaw = (nextResponse.first ?? '').trim();
      if (nextRaw.isEmpty) break;
      final nextUrl = resolveUrl(pageUrl, nextRaw);
      if (visited.contains(nextUrl)) break;
      currentUrl = nextUrl;
    }
    var contentText = segments.join('\n');
    if (rule.replaceRegex != null && rule.replaceRegex!.trim().isNotEmpty) {
      contentText = _applyReplaceRegex(
        contentText,
        rule.replaceRegex!,
        phase: phase,
        field: 'ruleContent.replaceRegex',
      );
    }
    return ContentResult(
      title: title,
      content: contentText.trim(),
      pages: pages,
    );
  }

  /// 正文批量规则的有效上限：`maxBatchSize` 缺省或越界时收敛到
  /// `[1, ContentRule.maxBatchSizeLimit]`。
  static int effectiveMaxBatchSize(ContentRule rule) {
    final raw = rule.maxBatchSize;
    if (raw == null) return ContentRule.maxBatchSizeLimit;
    if (raw < 1) return 1;
    if (raw > ContentRule.maxBatchSizeLimit) {
      return ContentRule.maxBatchSizeLimit;
    }
    return raw;
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  Future<SourceResponse> _fetch({
    required String phase,
    required String url,
  }) async {
    final SourceResponse response;
    try {
      response = await httpClient.send(SourceRequest(url: url));
    } on ParserException {
      rethrow;
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.http,
        phase: phase,
        message: 'HTTP 请求异常: $e',
        url: url,
        cause: e,
      );
    }
    final finalUrl = _pageUrl(response, url);
    if (!response.isSuccess) {
      throw ParserException(
        kind: ParserErrorKind.http,
        phase: phase,
        message: 'HTTP 状态码 ${response.statusCode}',
        url: finalUrl,
        statusCode: response.statusCode,
      );
    }
    if (response.body.trim().isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.emptyResult,
        phase: phase,
        message: '响应正文为空',
        url: finalUrl,
        statusCode: response.statusCode,
      );
    }
    return response;
  }

  String _pageUrl(SourceResponse response, String requestUrl) {
    final resolved = response.url.trim();
    return resolved.isEmpty ? requestUrl : resolved;
  }

  Future<List<SearchBook>> _parseBookList({
    required BookSource source,
    required BookListRule rule,
    required String phase,
    required String fieldPrefix,
    required String pageUrl,
    required String body,
  }) async {
    final context = RuleContext(
      baseUrl: pageUrl,
      sourceKey: source.bookSourceUrl,
    );
    final listResponse = await _eval(
      phase: phase,
      field: '$fieldPrefix.bookList',
      rule: rule.bookList,
      content: body,
      context: context,
      mode: RuleResultMode.all,
    );
    final items = listResponse.values
        .where((v) => v.trim().isNotEmpty)
        .toList(growable: false);
    if (items.isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.emptyResult,
        phase: phase,
        message: 'bookList 未匹配到任何条目',
        field: '$fieldPrefix.bookList',
        rule: rule.bookList,
        url: pageUrl,
      );
    }
    final books = <SearchBook>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final name = await _itemField(
        rule.name,
        '$fieldPrefix.name',
        phase,
        item,
        context,
        pageUrl,
        i,
      );
      final author = await _scalar(
        rule.author,
        '$fieldPrefix.author',
        phase,
        item,
        context,
      );
      final intro = await _scalar(
        rule.intro,
        '$fieldPrefix.intro',
        phase,
        item,
        context,
      );
      final kind = await _scalar(
        rule.kind,
        '$fieldPrefix.kind',
        phase,
        item,
        context,
      );
      final lastChapter = await _scalar(
        rule.lastChapter,
        '$fieldPrefix.lastChapter',
        phase,
        item,
        context,
      );
      final updateTime = await _scalar(
        rule.updateTime,
        '$fieldPrefix.updateTime',
        phase,
        item,
        context,
      );
      final bookUrlRaw = await _itemField(
        rule.bookUrl,
        '$fieldPrefix.bookUrl',
        phase,
        item,
        context,
        pageUrl,
        i,
      );
      final coverRaw = await _scalar(
        rule.coverUrl,
        '$fieldPrefix.coverUrl',
        phase,
        item,
        context,
      );
      final wordCount = await _scalar(
        rule.wordCount,
        '$fieldPrefix.wordCount',
        phase,
        item,
        context,
      );
      books.add(
        SearchBook(
          name: name,
          author: author,
          bookUrl: resolveUrl(pageUrl, bookUrlRaw),
          intro: intro,
          kind: kind,
          lastChapter: lastChapter,
          updateTime: updateTime,
          coverUrl: coverRaw.isEmpty ? '' : resolveUrl(pageUrl, coverRaw),
          wordCount: wordCount,
          origin: source.bookSourceUrl,
          originName: source.bookSourceName,
        ),
      );
    }
    final checkKeyWord = rule.checkKeyWord?.trim() ?? '';
    if (checkKeyWord.isNotEmpty) {
      final matched = books
          .where(
            (b) =>
                b.name.contains(checkKeyWord) ||
                b.author.contains(checkKeyWord),
          )
          .toList(growable: false);
      if (matched.isEmpty) {
        throw ParserException(
          kind: ParserErrorKind.emptyResult,
          phase: phase,
          message: '搜索结果未通过 checkKeyWord 校验: $checkKeyWord',
          field: '$fieldPrefix.checkKeyWord',
          rule: rule.checkKeyWord,
          url: pageUrl,
        );
      }
      return matched;
    }
    return books;
  }

  Future<List<String>> _tocItems(
    TocRule rule,
    String phase,
    String body,
    String pageUrl,
    RuleContext context,
  ) async {
    if (rule.chapterList == null || rule.chapterList!.trim().isEmpty) {
      // 未配置 chapterList 时整页作为唯一章节容器（Legado 兼容行为）。
      return <String>[body];
    }
    final response = await _eval(
      phase: phase,
      field: 'ruleToc.chapterList',
      rule: rule.chapterList,
      content: body,
      context: context,
      mode: RuleResultMode.all,
    );
    final items = response.values
        .where((v) => v.trim().isNotEmpty)
        .toList(growable: false);
    if (items.isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.emptyResult,
        phase: phase,
        message: 'chapterList 未匹配到任何章节',
        field: 'ruleToc.chapterList',
        rule: rule.chapterList,
        url: pageUrl,
      );
    }
    return items;
  }

  Future<String> _extractContent(
    ContentRule rule,
    String phase,
    String body,
    String pageUrl,
    RuleContext context,
  ) async {
    final primary = await _eval(
      phase: phase,
      field: 'ruleContent.content',
      rule: rule.content,
      content: body,
      context: context,
      mode: RuleResultMode.all,
    );
    var values = primary.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .toList(growable: false);
    if (values.isEmpty &&
        rule.contentBatch != null &&
        rule.contentBatch!.trim().isNotEmpty) {
      final batch = await _eval(
        phase: phase,
        field: 'ruleContent.contentBatch',
        rule: rule.contentBatch,
        content: body,
        context: context,
        mode: RuleResultMode.all,
      );
      final batchValues = batch.values
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .toList(growable: false);
      final maxBatch = effectiveMaxBatchSize(rule);
      values = batchValues.length > maxBatch
          ? batchValues.sublist(0, maxBatch)
          : batchValues;
    }
    return values.join('\n');
  }

  String _applyReplaceRegex(
    String input,
    String pattern, {
    required String phase,
    required String field,
  }) {
    final trimmed = pattern.trim();
    final RegExp regExp;
    var replacement = '';
    try {
      if (trimmed.startsWith('##')) {
        // ##pattern##replacement 形式（replacement 可省）。
        final parts = trimmed.split('##');
        final expr = parts.length >= 2 ? parts[1] : '';
        replacement = parts.length >= 3 ? parts.sublist(2).join('##') : '';
        regExp = RegExp(expr);
      } else if (trimmed.startsWith('/') && trimmed.lastIndexOf('/') > 0) {
        // /pattern/flags 形式（支持 i / m / s）。
        final last = trimmed.lastIndexOf('/');
        final expr = trimmed.substring(1, last);
        final flags = trimmed.substring(last + 1);
        regExp = RegExp(
          expr,
          caseSensitive: !flags.contains('i'),
          multiLine: flags.contains('m'),
          dotAll: flags.contains('s'),
        );
      } else {
        regExp = RegExp(trimmed);
      }
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: 'replaceRegex 不是合法正则: $e',
        field: field,
        rule: pattern,
        cause: e,
      );
    }
    return input.replaceAll(regExp, replacement);
  }

  Future<RuleResponse> _eval({
    required String phase,
    required String field,
    required String? rule,
    required Object? content,
    required RuleContext context,
    required RuleResultMode mode,
  }) async {
    if (rule == null || rule.trim().isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.ruleMissing,
        phase: phase,
        message: '缺少规则字段 $field',
        field: field,
        url: context.baseUrl,
      );
    }
    try {
      return await ruleEngine.evaluate(
        RuleRequest(
          rule: rule,
          content: content,
          context: context,
          mode: mode,
        ),
      );
    } on ParserException {
      rethrow;
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.ruleEvaluation,
        phase: phase,
        message: '规则求值异常: $e',
        field: field,
        rule: rule,
        url: context.baseUrl,
        cause: e,
      );
    }
  }

  Future<RuleResponse> _evalOptional({
    required String phase,
    required String field,
    required String? rule,
    required Object? content,
    required RuleContext context,
    RuleResultMode mode = RuleResultMode.first,
  }) {
    if (rule == null || rule.trim().isEmpty) {
      return Future<RuleResponse>.value(const RuleResponse());
    }
    return _eval(
      phase: phase,
      field: field,
      rule: rule,
      content: content,
      context: context,
      mode: mode,
    );
  }

  /// 可选单值字段：规则缺失或结果为空时返回空串。
  Future<String> _scalar(
    String? rule,
    String field,
    String phase,
    Object? content,
    RuleContext context,
  ) async {
    final response = await _evalOptional(
      phase: phase,
      field: field,
      rule: rule,
      content: content,
      context: context,
      mode: RuleResultMode.first,
    );
    return (response.first ?? '').trim();
  }

  /// 必需单值字段：规则缺失抛 [ParserErrorKind.ruleMissing]，结果为空抛
  /// [ParserErrorKind.emptyResult]。
  Future<String> _requiredScalar(
    String? rule,
    String field,
    String phase,
    Object? content,
    RuleContext context,
    String url,
  ) async {
    final response = await _eval(
      phase: phase,
      field: field,
      rule: rule,
      content: content,
      context: context,
      mode: RuleResultMode.first,
    );
    final value = (response.first ?? '').trim();
    if (value.isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.emptyResult,
        phase: phase,
        message: '规则未匹配到 $field',
        field: field,
        rule: rule,
        url: url,
      );
    }
    return value;
  }

  /// 列表条目内的必需字段：错误信息携带条目序号便于定位。
  Future<String> _itemField(
    String? rule,
    String field,
    String phase,
    Object? item,
    RuleContext context,
    String pageUrl,
    int index,
  ) async {
    final response = await _eval(
      phase: phase,
      field: field,
      rule: rule,
      content: item,
      context: context,
      mode: RuleResultMode.first,
    );
    final value = (response.first ?? '').trim();
    if (value.isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.emptyResult,
        phase: phase,
        message: '第 ${index + 1} 个条目缺少 $field',
        field: field,
        rule: rule,
        url: pageUrl,
      );
    }
    return value;
  }

  bool _parseBool(String value) {
    final normalized = value.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    if (normalized == 'false' || normalized == '0') return false;
    return true;
  }
}
