import 'dart:async';
import 'dart:convert';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../engine/source_rate_limiter.dart';
import '../engine/js_evaluator.dart';
import '../models/book_source.dart';
import '../models/rules.dart';
import 'content_block_extractor.dart';
import 'content_blocks.dart';
import 'js_static.dart';
import 'literal_image_array_rule.dart';
import 'offline_sample.dart';
import 'parse_models.dart';
import 'parser_exception.dart';
import 'source_dispatch.dart';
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
    this.rateLimiter,
    this.jsEvaluator,
    this.maxPages = 20,
  }) : assert(maxPages > 0, 'maxPages 必须大于 0');

  final RuleEngine ruleEngine;
  final SourceHttpClient httpClient;

  /// 书源级 `header` 为 `@js:` / `<js>` 脚本时使用的求值器；未注入时按
  /// 能力未接入报错，普通 JSON header 不受影响。
  final JsEvaluator? jsEvaluator;

  /// 书源级限速器（常驻实例）；未注入时请求行为保持不变。
  final SourceRateLimiter? rateLimiter;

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
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.search(source, key, page: page);
    }
    final searchUrl = source.searchUrl;
    if (searchUrl == null || searchUrl.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '书源未配置 searchUrl',
        field: 'searchUrl',
      );
    }
    final bookListRule = source.ruleSearch.bookList;
    if (bookListRule == null || bookListRule.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleSearch.bookList',
        field: 'ruleSearch.bookList',
      );
    }
    final String url;
    try {
      url = buildSearchUrl(
        searchUrl: searchUrl,
        bookSourceUrl: source.bookSourceUrl,
        key: key,
        page: page,
      );
    } on DynamicUrlTemplateException catch (e) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: e.reason,
        field: 'searchUrl',
      );
    }
    final response = await _fetch(phase: phase, url: url, source: source);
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

  /// 解析原始 exploreUrl：JSON 数组，或 JS 动态发现脚本（只静态提取）。
  ///
  /// 交接稿口径：
  /// - JSON 数组条目支持 `title` / `url` / `type` / `action` / `style` / `infoMap`；
  /// - 以 `<js>` / `@js:` / `javascript:` 开头的动态脚本仅做静态识别与
  ///   文本提取（[extractJsExploreEntries]），**不执行 JS**；提取不到任何条目
  ///   时抛 emptyResult。
  List<ExploreCategory> parseExploreCategories(
    String? raw, {
    String phase = 'explore',
  }) {
    if (raw == null || raw.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '书源未配置 exploreUrl',
        field: 'exploreUrl',
      );
    }
    final trimmed = raw.trim();
    if (startsWithDynamicScriptPrefix(trimmed)) {
      final categories = <ExploreCategory>[
        for (final entry in extractJsExploreEntries(trimmed))
          ExploreCategory(
            title: entry.title,
            url: entry.url,
            type: entry.type,
            action: entry.action,
            style: entry.style,
            layout: parseExploreLayout(entry.style),
          ),
      ];
      return _ensureExploreCategories(
        categories,
        raw: raw,
        phase: phase,
        noMatchMessage: '动态 exploreUrl 未静态提取到任何分类',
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
      final action = map['action']?.toString().trim() ?? '';
      categories.add(
        ExploreCategory(
          title: title,
          url: url,
          type: _parseExploreType(map['type'], title: title, url: url),
          action: action,
          style: map['style'],
          infoMap: map['infoMap'],
          layout: parseExploreLayout(map['style']),
          infoFields: parseExploreInfoFields(map['infoMap']),
        ),
      );
    }
    return _ensureExploreCategories(
      categories,
      raw: raw,
      phase: phase,
      noMatchMessage: 'exploreUrl 未配置任何分类',
    );
  }

  List<ExploreCategory> _ensureExploreCategories(
    List<ExploreCategory> categories, {
    required String raw,
    required String phase,
    required String noMatchMessage,
  }) {
    if (categories.isEmpty) {
      throw _diagnosticException(
        diagnostics: const <JsDiagnostic>[],
        hasValues: false,
        phase: phase,
        field: 'exploreUrl',
        noMatchMessage: noMatchMessage,
        rule: raw,
      );
    }
    return categories;
  }

  static ExploreEntryType _parseExploreType(
    Object? rawType, {
    required String title,
    required String url,
  }) {
    final value = rawType?.toString().trim().toLowerCase() ?? '';
    switch (value) {
      case 'button':
        return ExploreEntryType.button;
      case 'title':
      case 'header':
      case 'group':
        return ExploreEntryType.title;
      case 'link':
      case 'url':
      case 'item':
        return ExploreEntryType.link;
    }
    if (url.isEmpty && title.isNotEmpty) return ExploreEntryType.title;
    return ExploreEntryType.link;
  }

  /// 将 exploreUrl 条目的 `style` 解释为结构化排版信息。
  ///
  /// 键名按 Android Flexbox 布局参数约定解释（**语义待验证**，规范未展开
  /// `style` 语义）；全部按 JSON 声明值原样保留，不按真机渲染结果反推。
  /// 未识别的键原样保存在 [ExploreLayout.extra]。
  static ExploreLayout parseExploreLayout(Object? style) {
    if (style is! Map) return ExploreLayout.none;
    double? readDouble(String key) {
      final value = style[key];
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value.trim());
      return null;
    }

    int? readInt(String key) {
      final value = style[key];
      if (value is int) return value;
      if (value is num) return value.round();
      if (value is String) return int.tryParse(value.trim());
      return null;
    }

    num? readNum(String key) {
      final value = style[key];
      if (value is num) return value;
      if (value is String) return num.tryParse(value.trim());
      return null;
    }

    bool? readBool(String key) {
      final value = style[key];
      if (value is bool) return value;
      if (value is String) {
        final normalized = value.trim().toLowerCase();
        if (normalized == 'true' || normalized == '1') return true;
        if (normalized == 'false' || normalized == '0') return false;
      }
      return null;
    }

    const knownKeys = <String>{
      'layout_flexGrow',
      'layout_flexShrink',
      'layout_flexBasisPercent',
      'layout_alignSelf',
      'layout_order',
      'layout_wrapBefore',
      'layout_minWidth',
      'layout_minHeight',
      'layout_maxWidth',
      'layout_maxHeight',
      'layout_marginLeft',
      'layout_marginTop',
      'layout_marginRight',
      'layout_marginBottom',
    };
    final extra = <String, dynamic>{};
    for (final entry in style.entries) {
      final key = entry.key.toString();
      if (!knownKeys.contains(key)) extra[key] = entry.value;
    }
    return ExploreLayout(
      flexGrow: readDouble('layout_flexGrow'),
      flexShrink: readDouble('layout_flexShrink'),
      flexBasisPercent: readDouble('layout_flexBasisPercent'),
      alignSelf: readNum('layout_alignSelf'),
      order: readInt('layout_order'),
      wrapBefore: readBool('layout_wrapBefore'),
      minWidth: readDouble('layout_minWidth'),
      minHeight: readDouble('layout_minHeight'),
      maxWidth: readDouble('layout_maxWidth'),
      maxHeight: readDouble('layout_maxHeight'),
      marginLeft: readDouble('layout_marginLeft'),
      marginTop: readDouble('layout_marginTop'),
      marginRight: readDouble('layout_marginRight'),
      marginBottom: readDouble('layout_marginBottom'),
      extra: extra,
    );
  }

  /// 将 exploreUrl 条目的 `infoMap` 解释为键值映射（**语义待验证**：
  /// 假设为字段名到规则/占位键的映射，仅保留标量值）。
  static Map<String, String> parseExploreInfoFields(Object? infoMap) {
    if (infoMap is! Map) return const <String, String>{};
    final result = <String, String>{};
    for (final entry in infoMap.entries) {
      final value = entry.value;
      if (value == null) continue;
      if (value is Map || value is List) continue;
      result[entry.key.toString()] = value.toString();
    }
    return result;
  }

  /// 抓取某个发现分类的第 [page] 页，按 `ruleExplore` 解析书籍列表。
  Future<List<SearchBook>> exploreBooks(
    BookSource source,
    ExploreCategory category, {
    int page = 1,
  }) async {
    const phase = 'explore';
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.exploreBooks(source, category, page: page);
    }
    if (category.url.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '发现分类未配置 url',
        field: 'exploreUrl.url',
      );
    }
    final bookListRule = source.ruleExplore.bookList;
    if (bookListRule == null || bookListRule.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleExplore.bookList',
        field: 'ruleExplore.bookList',
      );
    }
    final String expandedUrl;
    try {
      expandedUrl = category.pageUrl(page, bookSourceUrl: source.bookSourceUrl);
    } on DynamicUrlTemplateException catch (e) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: e.reason,
        field: 'exploreUrl.url',
      );
    }
    final String url;
    try {
      url = resolveUrl(source.bookSourceUrl, expandedUrl);
    } catch (_) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '发现分类地址无法解析',
        field: 'exploreUrl.url',
      );
    }
    final response = await _fetch(phase: phase, url: url, source: source);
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
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.bookInfo(source, bookUrl);
    }
    if (bookUrl.trim().isEmpty) {
      throw _ruleMissing(phase: phase, message: '缺少书籍详情 URL', field: 'bookUrl');
    }
    final rule = source.ruleBookInfo;
    if (rule.name == null || rule.name!.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleBookInfo.name',
        field: 'ruleBookInfo.name',
      );
    }
    final response = await _fetch(phase: phase, url: bookUrl, source: source);
    final pageUrl = _pageUrl(response, bookUrl);
    var context = _sourceContext(source: source, pageUrl: pageUrl);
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
        throw _responseException(
          initResponse,
          phase: phase,
          field: 'ruleBookInfo.init',
          noMatchMessage: 'init 规则未匹配到详情容器',
          rule: rule.init,
          url: pageUrl,
        );
      }
      content = initValue;
      context = context.withRootElementAttributes(true);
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
    final status = await _scalar(
      rule.status,
      'ruleBookInfo.status',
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
    final tocUrl = await _bookInfoTocUrl(rule.tocUrl, content, context, phase);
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
      status: status,
      kind: kind,
      lastChapter: lastChapter,
      updateTime: updateTime,
      coverUrl: coverRaw.isEmpty ? '' : resolveUrl(pageUrl, coverRaw),
      tocUrl: tocUrl,
      wordCount: wordCount,
      canReName: _parseBool(canReNameRaw),
      downloadUrls: downloadUrls,
    );
  }

  Future<String> _bookInfoTocUrl(
    String? rule,
    Object? content,
    RuleContext context,
    String phase,
  ) async {
    final pageUrl = context.baseUrl;
    if (rule == null || rule.trim().isEmpty) return pageUrl;

    Future<String> evaluate(RuleContext urlContext) async {
      final response = await _evalOptional(
        phase: phase,
        field: 'ruleBookInfo.tocUrl',
        rule: rule,
        content: content,
        context: urlContext,
        throwOnFailure: true,
      );
      return (response.first ?? '').trim();
    }

    final extracted = await evaluate(context.withLegadoUrlExtractor());
    if (extracted.isNotEmpty) {
      return _isTocUrlReference(extracted, allowBarePath: true)
          ? resolveUrl(pageUrl, extracted)
          : pageUrl;
    }

    // 脚本和模板可能有副作用，仅执行一次。普通选择规则可兼容旧的文本取值。
    final lowerRule = rule.toLowerCase();
    if (lowerRule.contains('@js:') ||
        lowerRule.contains('<js>') ||
        rule.contains('{{') ||
        rule.contains(r'##$##')) {
      return pageUrl;
    }
    final legacy = await evaluate(context);
    return _isTocUrlReference(legacy) ? resolveUrl(pageUrl, legacy) : pageUrl;
  }

  static final _invalidTocUrlCharacters = RegExp(r'[\s<>\\\x00-\x1f\x7f]');
  static final _bareTocPath = RegExp(r"^[a-zA-Z0-9_~!$&'()*+,;=@%-]+$");
  static final _tocPathExtension = RegExp(r'\.[^./]+$');

  static bool _isTocUrlReference(String value, {bool allowBarePath = false}) {
    if (allowBarePath && isDynamicScriptUrlTemplate(value)) return true;
    final address = stripUrlOptions(value);
    if (address.isEmpty || _invalidTocUrlCharacters.hasMatch(address)) {
      return false;
    }
    final uri = Uri.tryParse(address);
    if (uri == null) return false;
    if (uri.hasScheme || uri.hasAuthority || address.startsWith('//')) {
      final scheme = uri.scheme;
      return (scheme.isEmpty || scheme == 'http' || scheme == 'https') &&
          uri.host.isNotEmpty;
    }
    // 回退提取的纯文本必须含有地址结构，避免将单词当作路径。
    return address == '.' ||
        address == '..' ||
        address.contains('/') ||
        uri.hasQuery ||
        uri.hasFragment ||
        _tocPathExtension.hasMatch(address) ||
        (allowBarePath && _bareTocPath.hasMatch(address));
  }

  // ---------------------------------------------------------------------------
  // 目录
  // ---------------------------------------------------------------------------

  /// 抓取 [tocUrl] 并按 `ruleToc` 解析章节列表，跟随 `nextTocUrl` 分页。
  Future<TocResult> toc(BookSource source, String tocUrl) async {
    const phase = 'toc';
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.toc(source, tocUrl);
    }
    if (tocUrl.trim().isEmpty) {
      throw _ruleMissing(phase: phase, message: '缺少目录 URL', field: 'tocUrl');
    }
    final rule = source.ruleToc;
    final diagnostics = <JsDiagnostic>[];
    // 目录阶段执行的 JS 钩子当前未接入 JS 引擎：仅在执行到本阶段时明确
    // 诊断，不因字段存在而中断整条流水线。
    _collectUnsupportedFieldDiagnostics(
      diagnostics,
      fields: <String, String?>{
        'ruleToc.preUpdateJs': rule.preUpdateJs,
        'ruleToc.formatJs': rule.formatJs,
      },
    );
    final chapters = <Chapter>[];
    final visited = <String>{};
    final pages = <String>[];
    var currentUrl = tocUrl;
    var pageCount = 0;
    var isComplete = true;
    while (true) {
      if (!visited.add(currentUrl)) break;
      final response = await _fetch(
        phase: phase,
        url: currentUrl,
        source: source,
      );
      final pageUrl = _pageUrl(response, currentUrl);
      pages.add(pageUrl);
      final context = _sourceContext(source: source, pageUrl: pageUrl);
      final List<String> items;
      try {
        items = await _tocItems(rule, phase, response.body, pageUrl, context);
      } on ParserException catch (error) {
        if (chapters.isEmpty ||
            error.field != 'ruleToc.chapterList' ||
            error.outcome != RuleOutcome.noMatch) {
          rethrow;
        }
        isComplete = false;
        diagnostics.add(
          JsDiagnostic(
            code: RuleDiagnosticCode.noMatch,
            message: '第 ${pages.length} 个目录页未匹配到章节，目录分页不完整',
            ruleField: error.field,
          ),
        );
        break;
      }
      final itemContext = context.withRootElementAttributes(true);
      for (final item in items) {
        final index = chapters.length;
        final title = await _itemField(
          rule.chapterName,
          'ruleToc.chapterName',
          phase,
          item,
          itemContext,
          pageUrl,
          index,
        );
        final urlRaw = await _itemField(
          rule.chapterUrl,
          'ruleToc.chapterUrl',
          phase,
          item,
          itemContext.withLegadoUrlExtractor(),
          pageUrl,
          index,
        );
        final isVolume = _parseBool(
          await _scalar(
            rule.isVolume,
            'ruleToc.isVolume',
            phase,
            item,
            itemContext,
          ),
        );
        final isVip = _parseBool(
          await _scalar(rule.isVip, 'ruleToc.isVip', phase, item, itemContext),
        );
        final isPay = _parseBool(
          await _scalar(rule.isPay, 'ruleToc.isPay', phase, item, itemContext),
        );
        final updateTime = await _scalar(
          rule.updateTime,
          'ruleToc.updateTime',
          phase,
          item,
          itemContext,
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
        throwOnFailure: true,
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
      throw _diagnosticException(
        diagnostics: const <JsDiagnostic>[],
        hasValues: false,
        phase: phase,
        field: 'ruleToc.chapterList',
        noMatchMessage: '目录未解析到任何章节',
        rule: rule.chapterList,
        url: pages.isEmpty ? tocUrl : pages.first,
      );
    }
    return TocResult(
      chapters: chapters,
      pages: pages,
      diagnostics: diagnostics,
      isComplete: isComplete,
    );
  }

  // ---------------------------------------------------------------------------
  // 正文
  // ---------------------------------------------------------------------------

  /// 抓取 [chapterUrl] 并按 `ruleContent` 解析正文，跟随 `nextContentUrl` 分页。
  Future<ContentResult> content(BookSource source, String chapterUrl) async {
    const phase = 'content';
    final sample = OfflineSample.tryParse(source);
    if (sample != null) {
      return sample.content(source, chapterUrl);
    }
    if (chapterUrl.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少章节 URL',
        field: 'chapterUrl',
      );
    }
    final rule = source.ruleContent;
    if (rule.content == null || rule.content!.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleContent.content',
        field: 'ruleContent.content',
      );
    }
    final diagnostics = <JsDiagnostic>[];
    // 正文阶段依赖 JS / WebView / 加解密能力的字段当前未接入：仅在执行到
    // 本阶段时明确诊断，不因字段存在而中断整条流水线。
    _collectUnsupportedFieldDiagnostics(
      diagnostics,
      fields: <String, String?>{
        'ruleContent.webJs': rule.webJs,
        'ruleContent.callBackJs': rule.callBackJs,
        'ruleContent.payAction': rule.payAction,
        'ruleContent.imageDecode': rule.imageDecode,
      },
    );
    // 正文规则含 `@js:` 后处理时只做静态提取：只按 `@js:` 之前的静态选择器
    // 取原始值（例如图片属性列表），不执行 JS，并给出能力未接入诊断。
    final contentAnalysis = analyzeRuleJs(
      rule.content,
      field: 'ruleContent.content',
    );
    final useStaticContentSelector =
        contentAnalysis.kind == JsRuleKind.postProcess &&
        contentAnalysis.selector.isNotEmpty;
    final staticContentRule = useStaticContentSelector
        ? contentAnalysis.selector
        : rule.content!.trim();
    if (useStaticContentSelector) {
      diagnostics.add(
        const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message:
              '能力未接入：ruleContent.content 的 @js 后处理暂不执行，'
              '仅按静态选择器提取图片/正文',
          capability: 'js',
          ruleField: 'ruleContent.content',
        ),
      );
    }
    final staticSelector = useStaticContentSelector
        ? contentAnalysis.selector
        : rule.content!.trim();
    final imageSourceHint = imageSourceKindHint(staticContentRule);
    final subSelector = rule.subContent?.trim() ?? '';
    final subImageSourceHint = imageSourceKindHint(subSelector);
    // 跨页共享：同一图片 URL 只输出一次，避免重复追加。
    final seenImageSrcs = <String>{};
    final chapterBlocks = <ContentBlock>[];
    final visited = <String>{};
    final pages = <String>[];
    final segments = <String>[];
    var title = '';
    var currentUrl = chapterUrl;
    var pageCount = 0;
    while (true) {
      if (!visited.add(currentUrl)) break;
      final response = await _fetch(
        phase: phase,
        url: currentUrl,
        source: source,
      );
      final pageUrl = _pageUrl(response, currentUrl);
      pages.add(pageUrl);
      final context = _sourceContext(source: source, pageUrl: pageUrl);
      if (pageCount == 0) {
        title = await _scalar(
          rule.title,
          'ruleContent.title',
          phase,
          response.body,
          context,
        );
      }
      final extraction = await _extractContent(
        rule,
        staticContentRule,
        phase,
        response.body,
        pageUrl,
        context,
        allowLiteralImageArray: source.bookSourceType == bookSourceTypeImage,
      );
      diagnostics.addAll(extraction.diagnostics);
      var pageText = extraction.text;
      final sub = await _evalOptional(
        phase: phase,
        field: 'ruleContent.subContent',
        rule: rule.subContent,
        content: response.body,
        context: context,
        mode: RuleResultMode.all,
      );
      final subValues = sub.values
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .toList(growable: false);
      final subText = subValues.join('\n');
      if (subText.isNotEmpty) {
        pageText = pageText.isEmpty ? subText : '$pageText\n$subText';
      }
      final pageBlocks = <ContentBlock>[];
      // 仅图片型书源（bookSourceType == 2）启用图文块模式；文字源（含 type 0）
      // 即使 @html 内嵌表情或广告图，也沿用原有文本提取、清洗与替换路径。
      if (source.bookSourceType == bookSourceTypeImage &&
          (extraction.values.isNotEmpty || subValues.isNotEmpty)) {
        final referer = imageRefererForPage(source.header, pageUrl);
        if (extraction.values.isNotEmpty) {
          pageBlocks.addAll(
            buildPageContentBlocks(
              values: extraction.values,
              pageUrl: pageUrl,
              referer: referer,
              selector: staticSelector,
              imageSourceHint: imageSourceHint,
              seenImageSrcs: seenImageSrcs,
            ),
          );
        }
        if (subValues.isNotEmpty) {
          pageBlocks.addAll(
            buildPageContentBlocks(
              values: subValues,
              pageUrl: pageUrl,
              referer: referer,
              selector: subSelector,
              imageSourceHint: subImageSourceHint,
              seenImageSrcs: seenImageSrcs,
            ),
          );
        }
      }
      if (pageText.isEmpty && pageBlocks.isEmpty) {
        if (pageCount == 0) {
          throw _diagnosticException(
            diagnostics: extraction.diagnostics,
            hasValues: false,
            phase: phase,
            field: 'ruleContent.content',
            noMatchMessage: '正文规则未匹配到内容',
            rule: rule.content,
            url: pageUrl,
          );
        }
        // 后续分页 HTTP 正常但正文无匹配：视为分页结束，保留已解析内容。
        pages.removeLast();
        break;
      }
      segments.add(pageText);
      chapterBlocks.addAll(pageBlocks);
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
    var rawContentText = segments.join('\n');
    if (rule.replaceRegex != null && rule.replaceRegex!.trim().isNotEmpty) {
      rawContentText = _applyReplaceRegex(
        rawContentText,
        rule.replaceRegex!,
        phase: phase,
        field: 'ruleContent.replaceRegex',
      );
    }
    // 识别到图片块时：blocks 承载有序图文流，content 保留清理后的文本部分
    // （纯图正文 content 可为空串）；纯文本正文 blocks 保持空列表，content
    // 维持原有文本语义。
    final hasImages =
        source.bookSourceType == bookSourceTypeImage &&
        chapterBlocks.any((block) => block.isImage);
    final List<ContentBlock> finalBlocks;
    final String contentText;
    if (hasImages) {
      finalBlocks = _finalizeChapterBlocks(
        chapterBlocks,
        rule.replaceRegex,
        phase: phase,
      );
      contentText = finalBlocks
          .where((block) => block.isText)
          .map((block) => block.text)
          .join('\n');
    } else {
      finalBlocks = const <ContentBlock>[];
      contentText = rawContentText;
    }
    final orderedPages = pages.isEmpty ? chapterUrl : pages.last;
    final resources = _extractResources(
      rawContentText,
      rule.sourceRegex,
      baseUrl: orderedPages,
      phase: phase,
      field: 'ruleContent.sourceRegex',
    );
    return ContentResult(
      title: title,
      content: contentText.trim(),
      pages: pages,
      resources: resources,
      imageStyle: parseContentImageStyle(rule.imageStyle),
      diagnostics: diagnostics,
      blocks: finalBlocks,
    );
  }

  /// 章节图文块收尾：按 `replaceRegex` 清理文本块、丢弃空文本块、合并相邻
  /// 文本块；图片块原样保留（去重已在逐页构建时完成）。
  List<ContentBlock> _finalizeChapterBlocks(
    List<ContentBlock> blocks,
    String? replaceRegex, {
    required String phase,
  }) {
    final pattern = replaceRegex?.trim() ?? '';
    final result = <ContentBlock>[];
    for (final block in blocks) {
      if (!block.isText) {
        result.add(block);
        continue;
      }
      var text = block.text;
      if (pattern.isNotEmpty) {
        text = _applyReplaceRegex(
          text,
          replaceRegex!,
          phase: phase,
          field: 'ruleContent.replaceRegex',
        );
      }
      text = text.trim();
      if (text.isEmpty) continue;
      if (result.isNotEmpty && result.last.isText) {
        result[result.length - 1] = ContentBlock(
          type: ContentBlock.typeText,
          text: '${result.last.text}\n$text',
        );
      } else {
        result.add(ContentBlock(type: ContentBlock.typeText, text: text));
      }
    }
    return List<ContentBlock>.unmodifiable(result);
  }

  /// 将 `ruleContent.imageStyle` 解析为结构化显示模式（**语义待验证**：
  /// 规范仅列出字段名，未展开取值定义；假设为单个风格标识）。
  static ContentImageStyle? parseContentImageStyle(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final token = trimmed.split(RegExp(r'[\s,;]+')).first.toUpperCase();
    final mode = switch (token) {
      'FULL' => ContentImageMode.full,
      'TEXT' => ContentImageMode.text,
      'NONE' || 'HIDDEN' || 'OFF' => ContentImageMode.hidden,
      _ => ContentImageMode.unknown,
    };
    return ContentImageStyle(raw: trimmed, mode: mode);
  }

  // ---------------------------------------------------------------------------
  // 段评（review）
  // ---------------------------------------------------------------------------

  /// 抓取 [reviewUrl] 并按 `ruleReview` 解析段评列表。
  ///
  /// 语义假设（**语义待验证**，规范只列出 `ruleReview` 字段名）：整页作为
  /// 评论集合容器，`contentRule` 以 `all` 模式提取全部评论文本，`avatarRule`
  /// 与 `postTimeRule` 同样以 `all` 模式提取并按出现顺序与评论文本逐条配对。
  /// 未展开语义的 `summary*` / `reviewDetail*` / `detail*` / `reply*` 系列
  /// 以及 JS 类字段不执行，按字段给出 [RuleDiagnosticCode.capabilityUnsupported]
  /// 诊断；写操作 URL 字段（投票、发布、引用、删除）只保留在配置模型中，
  /// 本读取入口不发起写请求。
  Future<ReviewResult> review(BookSource source, String reviewUrl) async {
    const phase = 'review';
    final rule = source.ruleReview;
    final diagnostics = <JsDiagnostic>[];
    if (!rule.enabled) {
      // 书源明确关闭段评：不静默跳过，返回可判别原因与诊断。
      diagnostics.add(
        const JsDiagnostic(
          code: RuleDiagnosticCode.noMatch,
          message: '书源已关闭段评（ruleReview.enabled=false），未抓取段评页',
          ruleField: 'ruleReview.enabled',
        ),
      );
      return ReviewResult(diagnostics: diagnostics, skipped: true);
    }
    if (reviewUrl.trim().isEmpty) {
      throw _ruleMissing(phase: phase, message: '缺少段评 URL', field: 'reviewUrl');
    }
    if (rule.contentRule == null || rule.contentRule!.trim().isEmpty) {
      throw _ruleMissing(
        phase: phase,
        message: '缺少规则字段 ruleReview.contentRule',
        field: 'ruleReview.contentRule',
      );
    }
    _collectReviewUnsupportedDiagnostics(rule, diagnostics);
    final response = await _fetch(phase: phase, url: reviewUrl, source: source);
    final pageUrl = _pageUrl(response, reviewUrl);
    final context = _sourceContext(source: source, pageUrl: pageUrl);
    final contentResponse = await _eval(
      phase: phase,
      field: 'ruleReview.contentRule',
      rule: rule.contentRule,
      content: response.body,
      context: context,
      mode: RuleResultMode.all,
    );
    final contents = contentResponse.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .toList(growable: false);
    if (contents.isEmpty) {
      throw _responseException(
        contentResponse,
        phase: phase,
        field: 'ruleReview.contentRule',
        noMatchMessage: '段评规则未匹配到任何评论内容',
        rule: rule.contentRule,
        url: pageUrl,
      );
    }
    final avatarResponse = await _evalOptional(
      phase: phase,
      field: 'ruleReview.avatarRule',
      rule: rule.avatarRule,
      content: response.body,
      context: context,
      mode: RuleResultMode.all,
    );
    final postTimeResponse = await _evalOptional(
      phase: phase,
      field: 'ruleReview.postTimeRule',
      rule: rule.postTimeRule,
      content: response.body,
      context: context,
      mode: RuleResultMode.all,
    );
    final avatars = avatarResponse.values.map((v) => v.trim()).toList();
    final postTimes = postTimeResponse.values.map((v) => v.trim()).toList();
    final items = <ReviewItem>[];
    for (var i = 0; i < contents.length; i++) {
      final avatarRaw = i < avatars.length ? avatars[i] : '';
      final postTime = i < postTimes.length ? postTimes[i] : '';
      items.add(
        ReviewItem(
          content: contents[i],
          avatarUrl: avatarRaw.isEmpty ? '' : resolveUrl(pageUrl, avatarRaw),
          postTime: postTime,
        ),
      );
    }
    return ReviewResult(
      items: items,
      pages: <String>[pageUrl],
      diagnostics: diagnostics,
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

  Future<({SourceRequest request, String? bodyJs})> _buildRequest({
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    final split = splitUrlOptions(url, phase: phase);
    assertNoUnsupportedUrlTemplates(split.url, phase: phase);
    final options = parseUrlRequestOptions(
      split.options,
      phase: phase,
      url: split.url,
    );
    final bodyJs = _readBodyJsOption(
      split.options,
      phase: phase,
      url: split.url,
    );
    final headers = mergeRequestHeaders(
      sourceHeaders: await _resolveSourceHeaders(
        raw: source.header,
        phase: phase,
        url: split.url,
        source: source,
      ),
      requestHeaders: options.headers,
    );
    return (
      request: SourceRequest(
        url: split.url,
        method: options.method ?? SourceRequest.defaultMethod,
        headers: headers,
        body: options.body,
        charset: options.charset,
        timeout: options.timeout ?? SourceRequest.defaultTimeout,
        followRedirects:
            options.followRedirects ?? SourceRequest.defaultFollowRedirects,
        proxy: options.proxy,
        dnsIp: options.dnsIp,
        enabledCookieJar: source.enabledCookieJar,
      ),
      bodyJs: bodyJs,
    );
  }

  /// 从 URL 尾随选项的原始 map 中读取 `bodyJs`（响应体二次处理脚本）。
  ///
  /// 官方 `UrlOption` 把空白 `bodyJs` 归一化为 null，因此空字符串或纯空白
  /// 按未配置处理，不报错也不执行脚本；非字符串值仍按 invalidFormat 报错。
  static String? _readBodyJsOption(
    Map<String, dynamic> rawOptions, {
    required String phase,
    required String url,
  }) {
    if (!rawOptions.containsKey('bodyJs')) return null;
    final value = rawOptions['bodyJs'];
    if (value is! String) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: 'URL 选项 bodyJs 必须是字符串',
        field: 'bodyJs',
        url: url,
      );
    }
    if (value.trim().isEmpty) return null;
    return value;
  }

  /// 解析书源 `header`：普通 JSON 文本走 [parseSourceHeaders]；
  /// `@js:` / `<js>` 脚本先经 [jsEvaluator] 求值，再把结果按 JSON 对象解析。
  Future<Map<String, String>> _resolveSourceHeaders({
    required String? raw,
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    final text = raw?.trim() ?? '';
    if (!text.startsWith('@js:') && !text.startsWith('<js>')) {
      return parseSourceHeaders(raw, phase: phase);
    }
    final script = _extractHeaderJsScript(text);
    final evaluator = jsEvaluator;
    if (evaluator == null) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 当前未接入 JS 引擎，header @js 暂不支持',
          capability: 'js',
          ruleField: 'header',
        ),
        phase: phase,
        field: 'header',
        rule: raw,
        url: url,
      );
    }
    final result = await evaluator.evaluate(
      script,
      context: _sourceContext(source: source, pageUrl: url),
    );
    for (final diagnostic in result.diagnostics) {
      if (!diagnostic.isError) continue;
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: diagnostic.code,
          message: diagnostic.message,
          capability: diagnostic.capability ?? 'js',
          className: diagnostic.className,
          member: diagnostic.member,
          ruleField: 'header',
          scriptLine: diagnostic.scriptLine,
          scriptCol: diagnostic.scriptCol,
          elapsedMs: diagnostic.elapsedMs,
          jsStack: diagnostic.jsStack,
        ),
        phase: phase,
        field: 'header',
        rule: raw,
        url: url,
      );
    }
    final values = result.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .toList(growable: false);
    if (values.isEmpty) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '书源 header 的 JS 脚本未返回 JSON 对象',
        field: 'header',
        rule: raw,
        url: url,
      );
    }
    try {
      return parseSourceHeaders(values.first, phase: phase);
    } on ParserException catch (e) {
      throw ParserException(
        kind: e.kind,
        phase: e.phase,
        message: e.message,
        field: 'header',
        rule: raw,
        url: url,
        cause: e,
      );
    }
  }

  /// 从 `@js:` 前缀或 `<js>...</js>` 包裹的 header 文本中提取脚本。
  static String _extractHeaderJsScript(String text) {
    if (text.startsWith('@js:')) return text.substring(4).trim();
    final close = text.lastIndexOf('</js>');
    if (close > 0) return text.substring(4, close).trim();
    return text.substring(4).trim();
  }

  Future<SourceResponse> _fetch({
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    final built = await _buildRequest(phase: phase, url: url, source: source);
    final request = built.request;
    final SourceResponse response;
    try {
      response = await _sendRequest(
        phase: phase,
        request: request,
        source: source,
      );
    } on ParserException {
      rethrow;
    } catch (e) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.http,
          message: 'HTTP 请求异常: $e',
        ),
        phase: phase,
        url: request.url,
        cause: e,
      );
    }
    final finalUrl = _pageUrl(response, request.url);
    if (!response.isSuccess) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.http,
          message: 'HTTP 状态码 ${response.statusCode}',
        ),
        phase: phase,
        url: finalUrl,
        statusCode: response.statusCode,
      );
    }
    final bodyJs = built.bodyJs;
    if (bodyJs == null) {
      if (response.body.trim().isEmpty) {
        throw ParserException.fromDiagnostic(
          diagnostic: const JsDiagnostic(
            code: RuleDiagnosticCode.noMatch,
            message: '响应正文为空',
          ),
          phase: phase,
          url: finalUrl,
          statusCode: response.statusCode,
        );
      }
      return response;
    }
    // 配置了 bodyJs 时即便原始响应 body 为空/空白也执行脚本，
    // 与官方 AnalyzeUrl 普通 HTTP 分支只判断 bodyJs != null 一致。
    final body = await _applyBodyJs(
      script: bodyJs,
      response: response,
      phase: phase,
      url: finalUrl,
      source: source,
    );
    return SourceResponse(
      url: response.url,
      statusCode: response.statusCode,
      body: body,
      headers: response.headers,
      setCookieHeaders: response.setCookieHeaders,
      contentType: response.contentType,
      charset: response.charset,
      bodyBytes: response.bodyBytes,
      duration: response.duration,
    );
  }

  /// 执行 URL 选项 `bodyJs`：在 HTTP 成功响应解码之后、交给规则解析之前，
  /// 以响应文本作为 JS 全局 `result` 执行脚本，取第一条字符串结果作为后续
  /// 解析用的响应体。请求本身的 body 不受影响。
  ///
  /// 与官方 `AnalyzeUrl` 普通 HTTP 分支一致：只要配置了非空 `bodyJs` 就调用
  /// `evalJS(bodyJs, response.body)` 并把返回值写回响应体，即使原始响应为空
  /// 或脚本返回空字符串也照常回填，由后续规则自行判定命中与否。
  /// 未注入求值器、脚本执行报错或未产出字符串结果时抛 [ParserException]。
  Future<String> _applyBodyJs({
    required String script,
    required SourceResponse response,
    required String phase,
    required String url,
    required BookSource source,
  }) async {
    final evaluator = jsEvaluator;
    if (evaluator == null) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 当前未接入 JS 引擎，bodyJs 暂不支持',
          capability: 'js',
          ruleField: 'bodyJs',
        ),
        phase: phase,
        field: 'bodyJs',
        rule: script,
        url: url,
      );
    }
    final JsEvaluationResult result;
    try {
      result = await evaluator.evaluate(
        script,
        content: response.body,
        context: _sourceContext(source: source, pageUrl: url),
      );
    } on ParserException {
      rethrow;
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.ruleEvaluation,
        phase: phase,
        message: 'bodyJs 求值异常: $e',
        field: 'bodyJs',
        rule: script,
        url: url,
        cause: e,
      );
    }
    final diagnostic = _dominantDiagnostic(result.diagnostics);
    if (diagnostic != null) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: diagnostic.code,
          message: diagnostic.message,
          capability: diagnostic.capability ?? 'js',
          className: diagnostic.className,
          member: diagnostic.member,
          ruleField: 'bodyJs',
          scriptLine: diagnostic.scriptLine,
          scriptCol: diagnostic.scriptCol,
          elapsedMs: diagnostic.elapsedMs,
          jsStack: diagnostic.jsStack,
        ),
        phase: phase,
        field: 'bodyJs',
        rule: script,
        url: url,
      );
    }
    if (result.values.isEmpty) {
      throw ParserException.fromDiagnostic(
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.noMatch,
          message: 'bodyJs 脚本未返回字符串结果',
          ruleField: 'bodyJs',
        ),
        phase: phase,
        field: 'bodyJs',
        rule: script,
        url: url,
      );
    }
    final body = result.values.first;
    // 脚本返回空字符串时同样作为响应体交给后续规则，不在此处报 emptyResult。
    return body;
  }

  /// 发送请求：注入 [rateLimiter] 时先按书源 `concurrentRate` 获取限速许可。
  ///
  /// 现有调用路径没有取消信号可传递（HTTP 客户端的取消不暴露为 signal），
  /// 因此只把请求超时作为等待许可的 `acquireTimeout`；等待被取消/超时的
  /// 异常会转换为带对应诊断的 [ParserException]。
  Future<SourceResponse> _sendRequest({
    required String phase,
    required SourceRequest request,
    required BookSource source,
  }) async {
    final limiter = rateLimiter;
    if (limiter == null) return httpClient.send(request);
    var acquired = false;
    try {
      return await limiter.run<SourceResponse>(
        source.bookSourceUrl,
        source.concurrentRate,
        () {
          acquired = true;
          return httpClient.send(request);
        },
        acquireTimeout: request.timeout,
      );
    } on SourceRateCancelledException catch (e) {
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.cancelled,
          message: '等待书源限速许可被取消: ${e.message}',
          ruleField: 'concurrentRate',
        ),
        phase: phase,
        field: 'concurrentRate',
        url: request.url,
        cause: e,
      );
    } on TimeoutException catch (e) {
      if (acquired) rethrow;
      throw ParserException.fromDiagnostic(
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.timeout,
          message: '等待书源限速许可超时: ${e.message}',
          ruleField: 'concurrentRate',
        ),
        phase: phase,
        field: 'concurrentRate',
        url: request.url,
        cause: e,
      );
    }
  }

  String _pageUrl(SourceResponse response, String requestUrl) {
    final resolved = response.url.trim();
    return resolved.isEmpty ? stripUrlOptions(requestUrl) : resolved;
  }

  /// 书源 header 中允许进入 [RuleContext.sourceHeaders] 快照的公开配置项。
  ///
  /// Cookie / Authorization / Proxy-Authorization / Referer 等可能携带凭据
  /// 或会话信息的请求头不在白名单内，不写入规则求值上下文。
  static const Set<String> _publicSourceHeaderNames = <String>{
    'user-agent',
    'accept',
    'accept-language',
    'accept-encoding',
    'content-type',
    'content-language',
    'cache-control',
    'pragma',
  };

  /// 书源快照：`variable` 持久字段文本；未配置或空白时为 null。
  ///
  /// 该字段在 [BookSource] 中未被显式建模，作为未知字段原样保留在
  /// [BookSource.extra] 中，因此这里只读取真实持久字段，绝不使用单次规则
  /// 求值的临时 `variables`。
  String? _sourceVariableSnapshot(BookSource source) {
    final raw = source.extra['variable'];
    if (raw is String && raw.trim().isNotEmpty) return raw;
    return null;
  }

  /// 书源快照：`header` 中的公开请求头配置（见 [_publicSourceHeaderNames]）。
  ///
  /// `@js:` / `<js>` 形式的 header 需要求值，且已在请求阶段解析，这里不重复
  /// 求值也不引入新的失败路径；非法 JSON 同样降级为空映射。
  Map<String, String> _sourceHeaderSnapshot(String? raw) {
    final text = raw?.trim() ?? '';
    if (text.isEmpty) return const <String, String>{};
    if (text.startsWith('@js:') || text.startsWith('<js>')) {
      return const <String, String>{};
    }
    final Map<String, String> parsed;
    try {
      parsed = parseSourceHeaders(raw, phase: 'sourceSnapshot');
    } on Object {
      return const <String, String>{};
    }
    final filtered = <String, String>{};
    for (final entry in parsed.entries) {
      if (_publicSourceHeaderNames.contains(entry.key.toLowerCase())) {
        filtered[entry.key] = entry.value;
      }
    }
    if (filtered.isEmpty) return const <String, String>{};
    return Map<String, String>.unmodifiable(filtered);
  }

  /// 构造带书源快照的 [RuleContext]：页面地址仍为 [pageUrl]。
  ///
  /// `sourceKey` 必须是 [BookSource.sourceKey]（仓库内部唯一键），不能使用
  /// `bookSourceUrl`：同址异名书源的内部键各不相同，若用地址会让 `cache.*`
  /// 分区与 `sourceKey` 全局在兄弟书源之间串数据。真实地址仍通过 `sourceUrl`
  /// 传给 `source.getKey()` / `source.bookSourceUrl`，两者互不替代。
  RuleContext _sourceContext({
    required BookSource source,
    required String pageUrl,
  }) => RuleContext(
    baseUrl: pageUrl,
    sourceKey: source.sourceKey,
    sourceUrl: source.bookSourceUrl,
    sourceVariable: _sourceVariableSnapshot(source),
    sourceHeaders: _sourceHeaderSnapshot(source.header),
  );

  Future<List<SearchBook>> _parseBookList({
    required BookSource source,
    required BookListRule rule,
    required String phase,
    required String fieldPrefix,
    required String pageUrl,
    required String body,
  }) async {
    final context = _sourceContext(source: source, pageUrl: pageUrl);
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
      throw _responseException(
        listResponse,
        phase: phase,
        field: '$fieldPrefix.bookList',
        noMatchMessage: 'bookList 未匹配到任何条目',
        rule: rule.bookList,
        url: pageUrl,
      );
    }
    final books = <SearchBook>[];
    final itemContext = context.withRootElementAttributes(true);
    ParserException? firstMissingName;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final String name;
      try {
        name = await _itemField(
          rule.name,
          '$fieldPrefix.name',
          phase,
          item,
          itemContext,
          pageUrl,
          i,
        );
      } on ParserException catch (error) {
        if (phase != 'explore' || error.outcome != RuleOutcome.noMatch) rethrow;
        // 发现列表可能混有分隔等非书籍元素。整页无书名时保留首条错误。
        firstMissingName ??= error;
        continue;
      }
      final author = await _scalar(
        rule.author,
        '$fieldPrefix.author',
        phase,
        item,
        itemContext,
      );
      final intro = await _scalar(
        rule.intro,
        '$fieldPrefix.intro',
        phase,
        item,
        itemContext,
      );
      final kind = await _scalar(
        rule.kind,
        '$fieldPrefix.kind',
        phase,
        item,
        itemContext,
      );
      final lastChapter = await _scalar(
        rule.lastChapter,
        '$fieldPrefix.lastChapter',
        phase,
        item,
        itemContext,
      );
      final updateTime = await _scalar(
        rule.updateTime,
        '$fieldPrefix.updateTime',
        phase,
        item,
        itemContext,
      );
      final bookUrlRaw = await _itemField(
        rule.bookUrl,
        '$fieldPrefix.bookUrl',
        phase,
        item,
        itemContext,
        pageUrl,
        i,
      );
      final coverRaw = await _scalar(
        rule.coverUrl,
        '$fieldPrefix.coverUrl',
        phase,
        item,
        itemContext,
      );
      final wordCount = await _scalar(
        rule.wordCount,
        '$fieldPrefix.wordCount',
        phase,
        item,
        itemContext,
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
          origin: source.sourceKey,
          originName: source.bookSourceName,
        ),
      );
    }
    if (books.isEmpty && firstMissingName != null) throw firstMissingName;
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
        throw _diagnosticException(
          diagnostics: const <JsDiagnostic>[],
          hasValues: false,
          phase: phase,
          field: '$fieldPrefix.checkKeyWord',
          noMatchMessage: '搜索结果未通过 checkKeyWord 校验: $checkKeyWord',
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
      throw _responseException(
        response,
        phase: phase,
        field: 'ruleToc.chapterList',
        noMatchMessage: 'chapterList 未匹配到任何章节',
        rule: rule.chapterList,
        url: pageUrl,
      );
    }
    return items;
  }

  Future<({List<String> values, String text, List<JsDiagnostic> diagnostics})>
  _extractContent(
    ContentRule rule,
    String contentRule,
    String phase,
    String body,
    String pageUrl,
    RuleContext context, {
    bool allowLiteralImageArray = false,
  }) async {
    // 图片源的 `@js:` 正文规则若静态识别出「按字面量键读页面内联 JSON
    // 字符串数组、并拼 <img> 输出」的明确意图，则改用受限字面量数组提取：
    // 不执行脚本，也不把页面其它脚本里的图片当正文。
    final literalImageArrayRule = allowLiteralImageArray
        ? LiteralImageArrayRule.tryParse(contentRule)
        : null;
    if (literalImageArrayRule != null) {
      final extraction = literalImageArrayRule.extract(body);
      final diagnostics = <JsDiagnostic>[];
      if (extraction.error.isNotEmpty) {
        diagnostics.add(
          JsDiagnostic(
            code: extraction.limitExceeded
                ? RuleDiagnosticCode.resourceLimit
                : RuleDiagnosticCode.noMatch,
            message: extraction.error,
            ruleField: 'ruleContent.content',
          ),
        );
      } else if (extraction.rejected > 0) {
        diagnostics.add(
          JsDiagnostic(
            code: RuleDiagnosticCode.noMatch,
            message: '字面量图片数组丢弃了 ${extraction.rejected} 条非法条目',
            ruleField: 'ruleContent.content',
          ),
        );
      }
      return (
        values: extraction.values,
        text: extraction.values.join('\n'),
        diagnostics: diagnostics,
      );
    }
    final primary = await _eval(
      phase: phase,
      field: 'ruleContent.content',
      rule: contentRule,
      content: body,
      context: context,
      mode: RuleResultMode.all,
    );
    var values = primary.values
        .map((v) => v.trim())
        .where((v) => v.isNotEmpty)
        .toList(growable: false);
    final diagnostics = <JsDiagnostic>[...primary.diagnostics];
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
      diagnostics.addAll(batch.diagnostics);
      final batchValues = batch.values
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .toList(growable: false);
      final maxBatch = effectiveMaxBatchSize(rule);
      values = batchValues.length > maxBatch
          ? batchValues.sublist(0, maxBatch)
          : batchValues;
    }
    return (values: values, text: values.join('\n'), diagnostics: diagnostics);
  }

  String _applyReplaceRegex(
    String input,
    String pattern, {
    required String phase,
    required String field,
  }) {
    final trimmed = pattern.trim();
    final regExp = _compileRegex(pattern, phase: phase, field: field);
    var replacement = '';
    if (trimmed.startsWith('##')) {
      // ##pattern##replacement 形式（replacement 可省）。
      final parts = trimmed.split('##');
      replacement = parts.length >= 3 ? parts.sublist(2).join('##') : '';
    }
    return input.replaceAll(regExp, replacement);
  }

  /// 编译正则：支持 `##pattern##replacement`、`/pattern/flags`
  /// （i / m / s）与裸正则三种写法。
  RegExp _compileRegex(
    String pattern, {
    required String phase,
    required String field,
  }) {
    final trimmed = pattern.trim();
    try {
      if (trimmed.startsWith('##')) {
        final parts = trimmed.split('##');
        final expr = parts.length >= 2 ? parts[1] : '';
        return RegExp(expr);
      }
      if (trimmed.startsWith('/') && trimmed.lastIndexOf('/') > 0) {
        final last = trimmed.lastIndexOf('/');
        final expr = trimmed.substring(1, last);
        final flags = trimmed.substring(last + 1);
        return RegExp(
          expr,
          caseSensitive: !flags.contains('i'),
          multiLine: flags.contains('m'),
          dotAll: flags.contains('s'),
        );
      }
      return RegExp(trimmed);
    } catch (e) {
      throw ParserException(
        kind: ParserErrorKind.invalidFormat,
        phase: phase,
        message: '$field 不是合法正则: $e',
        field: field,
        rule: pattern,
        cause: e,
      );
    }
  }

  /// 按 `ruleContent.sourceRegex` 从正文中提取资源 URL。
  ///
  /// 语义假设（**语义待验证**，规范仅列出字段名）：正则含捕获组时取首个
  /// 非空捕获组，否则取整个匹配；匹配结果解析为绝对 URL 并去重保序。
  List<String> _extractResources(
    String input,
    String? pattern, {
    required String baseUrl,
    required String phase,
    required String field,
  }) {
    final trimmed = pattern?.trim() ?? '';
    if (trimmed.isEmpty) return const <String>[];
    final regExp = _compileRegex(trimmed, phase: phase, field: field);
    final resources = <String>[];
    final seen = <String>{};
    for (final match in regExp.allMatches(input)) {
      var raw = '';
      for (var i = 1; i <= match.groupCount; i++) {
        final group = match.group(i)?.trim() ?? '';
        if (group.isNotEmpty) {
          raw = group;
          break;
        }
      }
      if (raw.isEmpty) raw = match.group(0)?.trim() ?? '';
      if (raw.isEmpty) continue;
      final resolved = resolveUrl(baseUrl, raw);
      if (seen.add(resolved)) resources.add(resolved);
    }
    return resources;
  }

  /// 收集「能力未接入」字段诊断：仅对配置了非空值的字段产生，
  /// 不中断流水线，由结果对象的 `diagnostics` 承载。
  void _collectUnsupportedFieldDiagnostics(
    List<JsDiagnostic> diagnostics, {
    required Map<String, String?> fields,
  }) {
    for (final entry in fields.entries) {
      final value = entry.value?.trim() ?? '';
      if (value.isEmpty) continue;
      diagnostics.add(
        JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '能力未接入：${entry.key} 需要尚未接入的执行能力，已跳过该字段',
          capability: entry.key,
          ruleField: entry.key,
        ),
      );
    }
  }

  /// 段评规则内的 JS 类字段与未展开语义的系列字段（`summary*` /
  /// `reviewDetail*` / `detail*` / `reply*`）：按字段给出「能力未接入」
  /// 诊断，不中断段评读取。
  void _collectReviewUnsupportedDiagnostics(
    ReviewRule rule,
    List<JsDiagnostic> diagnostics,
  ) {
    final keys = rule.extra.keys.toList()..sort();
    for (final key in keys) {
      final value = rule.extra[key];
      if (value == null) continue;
      if (value is String && value.trim().isEmpty) continue;
      final lower = key.toLowerCase();
      final isJsField = lower.endsWith('js');
      final isUnverifiedSeries =
          key.startsWith('summary') ||
          key.startsWith('reviewDetail') ||
          key.startsWith('detail') ||
          key.startsWith('reply');
      if (!isJsField && !isUnverifiedSeries) continue;
      diagnostics.add(
        JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: isJsField
              ? '能力未接入：ruleReview.$key 需要尚未接入的 JS 执行能力，已跳过该字段'
              : '能力未接入：ruleReview.$key 属于语义待验证的系列字段，本轮未执行该字段',
          capability: 'ruleReview.$key',
          ruleField: 'ruleReview.$key',
        ),
      );
    }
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
      throw _ruleMissing(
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
          context: context
              .withXPathElementAsXml(_isXPathContainerField(field))
              .withCssElementAsHtml(_isXPathContainerField(field)),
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
    bool throwOnFailure = false,
  }) async {
    if (rule == null || rule.trim().isEmpty) {
      return const RuleResponse();
    }
    final response = await _eval(
      phase: phase,
      field: field,
      rule: rule,
      content: content,
      context: context,
      mode: mode,
    );
    if (throwOnFailure) {
      final diagnostic = _dominantDiagnostic(response.diagnostics);
      if (diagnostic != null) {
        throw ParserException.fromDiagnostic(
          diagnostic: diagnostic,
          phase: phase,
          field: field,
          rule: rule,
          url: context.baseUrl,
        );
      }
    }
    return response;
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
      throw _responseException(
        response,
        phase: phase,
        field: field,
        noMatchMessage: '规则未匹配到 $field',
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
      throw _responseException(
        response,
        phase: phase,
        field: field,
        noMatchMessage: '第 ${index + 1} 个条目缺少 $field',
        rule: rule,
        url: pageUrl,
      );
    }
    return value;
  }

  /// 构造带 `E_RULE_MISSING` 诊断的解析异常。
  static ParserException _ruleMissing({
    required String phase,
    required String message,
    required String field,
    String? rule,
    String? url,
  }) {
    return ParserException.fromDiagnostic(
      diagnostic: JsDiagnostic(
        code: RuleDiagnosticCode.ruleMissing,
        message: message,
        ruleField: field,
      ),
      phase: phase,
      field: field,
      rule: rule,
      url: url,
    );
  }

  /// 按 [RuleResponse] 的五态判别构造解析异常。
  ///
  /// 结果为空且存在错误类诊断（能力缺失 / 执行失败 / 超时 / 缺规则）时，
  /// 抛出携带主导诊断的 [ParserException]；否则按正常无匹配（`E_NO_MATCH`）
  /// 使用 [noMatchMessage] 文案。
  static ParserException _responseException(
    RuleResponse response, {
    required String phase,
    required String field,
    required String noMatchMessage,
    String? rule,
    String? url,
  }) {
    return _diagnosticException(
      diagnostics: response.diagnostics,
      hasValues: response.values.isNotEmpty,
      phase: phase,
      field: field,
      noMatchMessage: noMatchMessage,
      rule: rule,
      url: url,
    );
  }

  static ParserException _diagnosticException({
    required Iterable<JsDiagnostic> diagnostics,
    required bool hasValues,
    required String phase,
    required String field,
    required String noMatchMessage,
    String? rule,
    String? url,
  }) {
    final outcome = classifyRuleOutcome(
      hasValues: hasValues,
      diagnostics: diagnostics,
    );
    if (outcome != RuleOutcome.matched && outcome != RuleOutcome.noMatch) {
      final diagnostic = _dominantDiagnostic(diagnostics);
      if (diagnostic != null) {
        return ParserException.fromDiagnostic(
          diagnostic: diagnostic,
          phase: phase,
          field: field,
          rule: rule,
          url: url,
        );
      }
    }
    return ParserException.fromDiagnostic(
      diagnostic: JsDiagnostic(
        code: RuleDiagnosticCode.noMatch,
        message: noMatchMessage,
        ruleField: field,
      ),
      phase: phase,
      field: field,
      rule: rule,
      url: url,
    );
  }

  /// 按 [classifyRuleOutcome] 的优先级挑选主导错误诊断：
  /// 超时/取消 > 能力未接入 > 执行失败 > 缺规则 > 其他错误。
  static JsDiagnostic? _dominantDiagnostic(Iterable<JsDiagnostic> diagnostics) {
    JsDiagnostic? unsupported;
    JsDiagnostic? executionFailure;
    JsDiagnostic? missing;
    JsDiagnostic? fallback;
    for (final diagnostic in diagnostics) {
      final code = diagnostic.code;
      if (RuleDiagnosticCode.isTimeoutOrCancelled(code)) return diagnostic;
      if (RuleDiagnosticCode.isUnsupported(code)) {
        unsupported ??= diagnostic;
      } else if (RuleDiagnosticCode.isExecutionFailure(code)) {
        executionFailure ??= diagnostic;
      } else if (RuleDiagnosticCode.isRuleMissing(code)) {
        missing ??= diagnostic;
      } else if (diagnostic.isError) {
        fallback ??= diagnostic;
      }
    }
    return unsupported ?? executionFailure ?? missing ?? fallback;
  }

  bool _parseBool(String value) {
    final normalized = value.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    if (normalized == 'false' || normalized == '0') return false;
    return true;
  }
}

/// 解析层字段中，XPath 选中元素节点时需保留序列化 XML（供后续字段规则
/// 继续解析子元素）的列表/容器字段：搜索结果列表、发现列表、目录列表与
/// 详情 `init`（列表首项）。其余字段（正文、段评、下载链接等）按标量文本取用。
bool _isXPathContainerField(String field) {
  return field == 'ruleBookInfo.init' ||
      field == 'ruleToc.chapterList' ||
      field.endsWith('.bookList');
}
