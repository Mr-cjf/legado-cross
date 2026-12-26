import '../models/book_source.dart';
import 'content_blocks.dart';
import 'parse_models.dart';
import 'parser_exception.dart';
import 'url_utils.dart';

/// 离线回放样本的本地数据契约（不联网、不执行 JS、不读取外部资源）。
///
/// 仅当同时满足以下三个条件时，书源才被识别为离线回放样本：
/// 1. 结构化标记为 [supportedMarker]（不读取 `bookSourceComment` 注释）；
/// 2. `replayPathPrefix` 是合法的本地回放路径前缀；
/// 3. 携带至少一项有效的回放数据（`books` / `detail` / `categoryResults` /
///    `search` / `variants`）。
///
/// 兼容两种合法形态：
/// - 04 原始形态：`BookSource.extra['offlineSample']` 为对象，包含 `marker`、
///   `replayPathPrefix`、`books`、`categoryResults`、`detail`、`search` 等字段；
/// - 扁平形态：`BookSource.extra['offlineSample'] == true`，`sampleMarker`、
///   `replayPathPrefix` 与回放数据位于 `BookSource.extra` 顶层。
///
/// 只有布尔值、注释文案、域名或残缺标记均不会被识别为离线样本。
class OfflineSample {
  OfflineSample._(
    this.marker,
    this.replayPathPrefix,
    this.data,
    this.sourceUrl,
    this._baseUri,
  );

  /// 04「图库漫画」离线回放夹具的结构化标记。
  static const String supportedMarker = 'TUKU-OFFLINE-SAMPLE-v1';

  final String marker;
  final String replayPathPrefix;
  final Map<String, dynamic> data;
  final String sourceUrl;
  final Uri? _baseUri;

  /// 尝试把 [source] 识别为离线回放样本；不满足条件时返回 `null`。
  static OfflineSample? tryParse(BookSource source) {
    final extra = source.extra;
    if (extra.isEmpty) {
      return null;
    }
    final raw = extra['offlineSample'];
    final Map<String, dynamic>? container;
    if (raw is Map) {
      container = _stringKeyedMap(raw);
    } else if (raw == true) {
      container = _stringKeyedMap(extra);
    } else {
      return null;
    }
    if (container == null) {
      return null;
    }
    final markerRaw = raw is Map
        ? container['marker']
        : (container['sampleMarker'] ?? container['marker']);
    final marker = markerRaw is String ? markerRaw.trim() : '';
    if (marker != supportedMarker) {
      return null;
    }
    final prefix = _normalizeReplayPrefix(container['replayPathPrefix']);
    if (prefix == null) {
      return null;
    }
    if (!_hasReplayData(container)) {
      return null;
    }
    return OfflineSample._(
      marker,
      prefix,
      container,
      source.bookSourceUrl,
      _parseHttpBase(source.bookSourceUrl),
    );
  }

  /// 是否为通过完整校验的离线回放样本。
  static bool isReplay(BookSource source) => tryParse(source) != null;

  /// [url] 是否为受支持的本地回放路径（相对路径或与书源同源的绝对地址）。
  ///
  /// 严格限制在 [replayPathPrefix] 前缀内：越出前缀、`..` / 编码穿越、
  /// 其它域名或非 HTTP(S) 地址一律返回 `false`。
  bool containsPath(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return false;
    }
    final String path;
    if (uri.hasScheme || uri.hasAuthority) {
      final scheme = uri.scheme.toLowerCase();
      if ((scheme != 'http' && scheme != 'https') ||
          uri.userInfo.isNotEmpty ||
          !_isSameOrigin(uri)) {
        return false;
      }
      path = uri.path;
    } else {
      if (trimmed.startsWith('//')) {
        return false;
      }
      path = uri.path;
    }
    if (path.isEmpty || path.contains('\\')) {
      return false;
    }
    final lower = path.toLowerCase();
    if (lower.contains('%2e') ||
        lower.contains('%2f') ||
        lower.contains('%5c')) {
      return false;
    }
    final segments = path.split('/');
    if (segments.any((segment) => segment == '..' || segment == '.')) {
      return false;
    }
    if (!path.startsWith(replayPathPrefix)) {
      return false;
    }
    final remainder = path.substring(replayPathPrefix.length);
    return remainder.isNotEmpty;
  }

  bool _isSameOrigin(Uri uri) {
    final base = _baseUri;
    if (base == null) {
      return false;
    }
    return uri.scheme.toLowerCase() == base.scheme.toLowerCase() &&
        uri.host.toLowerCase() == base.host.toLowerCase() &&
        _effectivePort(uri) == _effectivePort(base);
  }

  static int _effectivePort(Uri uri) {
    if (uri.hasPort) {
      return uri.port;
    }
    return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  static Uri? _parseHttpBase(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null) {
      return null;
    }
    final scheme = uri.scheme.toLowerCase();
    if ((scheme != 'http' && scheme != 'https') || uri.host.isEmpty) {
      return null;
    }
    return uri;
  }

  static Map<String, dynamic>? _stringKeyedMap(Map<dynamic, dynamic> raw) {
    final result = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String) {
        continue;
      }
      result[key] = entry.value;
    }
    return result;
  }

  static String? _normalizeReplayPrefix(Object? raw) {
    if (raw is! String) {
      return null;
    }
    var prefix = raw.trim();
    if (prefix.isEmpty ||
        !prefix.startsWith('/') ||
        prefix.startsWith('//') ||
        prefix.contains(RegExp(r'[\s?#\\]'))) {
      return null;
    }
    final segments = prefix.split('/');
    if (segments.any((segment) => segment == '..' || segment == '.')) {
      return null;
    }
    if (!prefix.endsWith('/')) {
      prefix = '$prefix/';
    }
    return prefix;
  }

  static bool _hasReplayData(Map<String, dynamic> data) {
    return _nonEmptyList(data['books']) ||
        _nonEmptyMap(data['categoryResults']) ||
        _nonEmptyMap(data['detail']) ||
        _nonEmptyMap(data['search']) ||
        _nonEmptyMap(data['variants']);
  }

  static bool _nonEmptyList(Object? value) => value is List && value.isNotEmpty;

  static bool _nonEmptyMap(Object? value) => value is Map && value.isNotEmpty;

  // ---------------------------------------------------------------------------
  // 纯本地查询与既有解析结果映射（供 SourceParser 离线分派使用）
  // ---------------------------------------------------------------------------

  /// 在回放样本的 `search` 数据中按 [key] 查询，只返回本地 [SearchBook]。
  ///
  /// 查询词不包含 `checkKeyWord`、命中用例无结果或数据缺失时返回空列表；
  /// 不读取外部资源、不执行 JS、不产生任何网络地址。
  List<SearchBook> search(BookSource source, String key, {int page = 1}) {
    final searchMap = _asMap(data['search']);
    if (searchMap == null) {
      return const <SearchBook>[];
    }
    final casesRaw = searchMap['cases'];
    if (casesRaw is! List) {
      throw _sampleError(
        phase: 'search',
        kind: ParserErrorKind.invalidFormat,
        message: '离线回放 search.cases 格式损坏',
        field: 'offlineSample.search.cases',
      );
    }
    var keyword = _readString(searchMap['checkKeyWord']).trim();
    if (keyword.isEmpty) {
      keyword = (source.ruleSearch.checkKeyWord ?? '').trim();
    }
    if (keyword.isEmpty) {
      return const <SearchBook>[];
    }
    final queryValue = _searchQueryValue(source, key, page: page);
    if (!queryValue.toLowerCase().contains(keyword.toLowerCase())) {
      return const <SearchBook>[];
    }
    for (final item in casesRaw) {
      final testCase = _asMap(item);
      if (testCase == null) {
        continue;
      }
      if (_readString(testCase['match']) != 'checkKeyWord-hit') {
        continue;
      }
      final resultsRaw = testCase['results'];
      if (resultsRaw is! List) {
        continue;
      }
      final books = <SearchBook>[];
      for (final result in resultsRaw) {
        final map = _asMap(result);
        if (map == null) {
          continue;
        }
        final name = _readString(map['name']).trim();
        final bookUrl = _readString(map['bookUrl']).trim();
        if (name.isEmpty || bookUrl.isEmpty || !containsPath(bookUrl)) {
          continue;
        }
        books.add(_toSearchBook(source, map));
      }
      return List<SearchBook>.unmodifiable(books);
    }
    return const <SearchBook>[];
  }

  /// 从 `categoryResults` 读取发现分类页的本地书籍列表。
  ///
  /// 分类键从 [category] 展开后的路径中提取（如
  /// `/comics-region1-tag1-status1-p2/` -> `region1-tag1-status1` + 第 2 页）；
  /// 无匹配分类或页数越界时返回空列表。
  List<SearchBook> exploreBooks(
    BookSource source,
    ExploreCategory category, {
    int page = 1,
  }) {
    final results = _asMap(data['categoryResults']);
    if (results == null) {
      return const <SearchBook>[];
    }
    final expanded = category.pageUrl(page).trim();
    final parsed = _parseCategoryPath(expanded);
    if (parsed == null) {
      return const <SearchBook>[];
    }
    final effectivePage = parsed.page > 0 ? parsed.page : page;
    final entry = _asMap(results[parsed.key]);
    if (entry == null) {
      return const <SearchBook>[];
    }
    final pageRaw = entry['page$effectivePage'];
    if (pageRaw is! List) {
      return const <SearchBook>[];
    }
    final booksById = _booksById();
    final books = <SearchBook>[];
    for (final idRaw in pageRaw) {
      final id = _readString(idRaw).trim();
      final book = booksById[id];
      if (book == null) {
        continue;
      }
      final name = _readString(book['name']).trim();
      final bookUrl = _readString(book['bookUrl']).trim();
      if (name.isEmpty || bookUrl.isEmpty || !containsPath(bookUrl)) {
        continue;
      }
      books.add(_toSearchBook(source, book));
    }
    return List<SearchBook>.unmodifiable(books);
  }

  /// 将 `detail` 映射为既有 [BookInfo]；仅对本地回放目标书返回。
  ///
  /// 越出回放前缀、缺少 `detail` 或请求其它书籍路径时抛出 [ParserException]，
  /// 不伪造额外详情，也不会回退到网络抓取。
  BookInfo bookInfo(BookSource source, String bookUrl) {
    const phase = 'bookInfo';
    _requireReplayPath(bookUrl, phase: phase, field: 'bookUrl');
    final detail = _asMap(data['detail']);
    if (detail == null) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.emptyResult,
        message: '离线回放样本缺少 detail 数据',
        field: 'offlineSample.detail',
        url: bookUrl.trim(),
      );
    }
    final target = _matchDetailBook(bookUrl, detail, phase: phase);
    final name = _readString(detail['name']).trim();
    if (name.isEmpty) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.invalidFormat,
        message: '离线回放 detail.name 格式损坏',
        field: 'offlineSample.detail.name',
        url: bookUrl.trim(),
      );
    }
    final rawUrl = bookUrl.trim();
    return BookInfo(
      name: name,
      author: _readString(detail['author']),
      bookUrl: rawUrl,
      intro: _readString(detail['intro']),
      status: _readString(detail['status']),
      kind: _readString(detail['kind']),
      lastChapter: _readString(detail['lastChapter']),
      updateTime: _readString(detail['updateTime']),
      coverUrl: _readString(target['coverUrl']),
      tocUrl: rawUrl,
      wordCount: _readString(detail['wordCount']),
      canReName: detail['canReName'] == true,
      downloadUrls: const <String>[],
    );
  }

  /// 将 `detail.chapters` 映射为既有 [TocResult]；仅返回本地章节项。
  TocResult toc(BookSource source, String tocUrl) {
    const phase = 'toc';
    _requireReplayPath(tocUrl, phase: phase, field: 'tocUrl');
    final detail = _asMap(data['detail']);
    if (detail == null) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.emptyResult,
        message: '离线回放样本缺少 detail 数据',
        field: 'offlineSample.detail',
        url: tocUrl.trim(),
      );
    }
    _matchDetailBook(tocUrl, detail, phase: phase);
    final chaptersRaw = detail['chapters'];
    if (chaptersRaw is! List) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.invalidFormat,
        message: '离线回放 detail.chapters 格式损坏',
        field: 'offlineSample.detail.chapters',
        url: tocUrl.trim(),
      );
    }
    if (chaptersRaw.isEmpty) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.emptyResult,
        message: '离线回放 detail.chapters 为空',
        field: 'offlineSample.detail.chapters',
        url: tocUrl.trim(),
      );
    }
    final chapters = <Chapter>[];
    for (final item in chaptersRaw) {
      final map = _asMap(item);
      if (map == null) {
        throw _sampleError(
          phase: phase,
          kind: ParserErrorKind.invalidFormat,
          message: '离线回放章节条目格式损坏',
          field: 'offlineSample.detail.chapters',
          url: tocUrl.trim(),
        );
      }
      final url = _readString(map['chapterUrl']).trim();
      if (url.isEmpty || !containsPath(url)) {
        throw _sampleError(
          phase: phase,
          kind: ParserErrorKind.invalidFormat,
          message: '离线回放章节路径无效或越出本地回放前缀',
          field: 'offlineSample.detail.chapters',
          url: url,
        );
      }
      final title = _readString(map['title']);
      if (title.trim().isEmpty) {
        continue;
      }
      chapters.add(Chapter(index: chapters.length, title: title, url: url));
    }
    if (chapters.isEmpty) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.emptyResult,
        message: '离线回放没有有效章节',
        field: 'offlineSample.detail.chapters',
        url: tocUrl.trim(),
      );
    }
    return TocResult(
      chapters: List<Chapter>.unmodifiable(chapters),
      pages: <String>[tocUrl.trim()],
    );
  }

  /// 将章节的 `blocks` 映射为既有 [ContentResult]（保持原始顺序与相对地址）。
  ///
  /// 支持 `detail.chapters` 与 `variants` 中的章节；仅做本地数据映射，
  /// 不执行脚本、不做真实图片后处理、不把相对路径拼成外部请求地址。
  ContentResult content(BookSource source, String chapterUrl, {String? title}) {
    const phase = 'content';
    final requestedPath = _requireReplayPath(
      chapterUrl,
      phase: phase,
      field: 'chapterUrl',
    );
    final chapter = _findChapter(requestedPath);
    if (chapter == null) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.emptyResult,
        message: '离线回放样本中没有该章节数据',
        field: 'offlineSample.detail.chapters',
        url: chapterUrl.trim(),
      );
    }
    final blocksRaw = chapter['blocks'];
    final List<ContentBlock> blocks;
    if (blocksRaw == null) {
      blocks = const <ContentBlock>[];
    } else if (blocksRaw is! List) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.invalidFormat,
        message: '离线回放章节 blocks 格式损坏',
        field: 'offlineSample.detail.blocks',
        url: chapterUrl.trim(),
      );
    } else {
      for (final item in blocksRaw) {
        if (item is! Map) {
          throw _sampleError(
            phase: phase,
            kind: ParserErrorKind.invalidFormat,
            message: '离线回放章节 blocks 条目格式损坏',
            field: 'offlineSample.detail.blocks',
            url: chapterUrl.trim(),
          );
        }
      }
      blocks = parseContentBlocks(blocksRaw);
    }
    final chapterTitle = _readString(chapter['title']);
    final resolvedTitle = chapterTitle.isNotEmpty
        ? chapterTitle
        : (title ?? '');
    final text = blocks
        .where((block) => block.isText)
        .map((block) => block.text)
        .join('\n')
        .trim();
    return ContentResult(
      title: resolvedTitle,
      content: text,
      pages: <String>[chapterUrl.trim()],
      resources: const <String>[],
      blocks: blocks,
    );
  }

  String _searchQueryValue(BookSource source, String key, {required int page}) {
    final template = source.searchUrl?.trim() ?? '';
    if (template.isEmpty) {
      return key;
    }
    final expanded = expandUrlTemplate(template, key: key, page: page);
    final uri = Uri.tryParse(expanded);
    if (uri != null) {
      for (final value in uri.queryParameters.values) {
        if (value.isNotEmpty) {
          return value;
        }
      }
    }
    return key;
  }

  SearchBook _toSearchBook(BookSource source, Map<String, dynamic> book) {
    return SearchBook(
      name: _readString(book['name']),
      author: _readString(book['author']),
      bookUrl: _readString(book['bookUrl']),
      intro: _readString(book['intro']),
      kind: _readString(book['kind']),
      lastChapter: _readString(book['lastChapter']),
      updateTime: _readString(book['updateTime']),
      coverUrl: _readString(book['coverUrl']),
      wordCount: _readString(book['wordCount']),
      origin: source.bookSourceUrl,
      originName: source.bookSourceName,
    );
  }

  ({String key, int page})? _parseCategoryPath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    final path = uri?.path ?? trimmed;
    final match = RegExp(r'(?:^|/)comics-(.+)-p(\d+)/?$').firstMatch(path);
    if (match == null) {
      return null;
    }
    final key = match.group(1)?.trim() ?? '';
    final page = int.tryParse(match.group(2) ?? '') ?? 0;
    if (key.isEmpty) {
      return null;
    }
    return (key: key, page: page);
  }

  Map<String, Map<String, dynamic>> _booksById() {
    final books = <String, Map<String, dynamic>>{};
    final raw = data['books'];
    if (raw is! List) {
      return books;
    }
    for (final item in raw) {
      final map = _asMap(item);
      if (map == null) {
        continue;
      }
      final id = _readString(map['id']).trim();
      if (id.isEmpty) {
        continue;
      }
      books.putIfAbsent(id, () => map);
    }
    return books;
  }

  Map<String, dynamic>? _bookEntryForDetail(Map<String, dynamic> detail) {
    final directUrl = _readString(detail['bookUrl']).trim();
    if (directUrl.isNotEmpty && containsPath(directUrl)) {
      final canonical = _canonicalPath(_localPath(directUrl)!);
      for (final book in _booksById().values) {
        final url = _readString(book['bookUrl']).trim();
        if (url.isNotEmpty &&
            containsPath(url) &&
            _canonicalPath(_localPath(url)!) == canonical) {
          return book;
        }
      }
      return <String, dynamic>{
        'name': _readString(detail['name']),
        'coverUrl': _readString(detail['coverUrl']),
        'bookUrl': directUrl,
      };
    }
    final id = _readString(detail['id']).trim();
    final byId = _booksById();
    if (id.isNotEmpty && byId[id] != null) {
      return byId[id];
    }
    final name = _readString(detail['name']).trim();
    if (name.isEmpty) {
      return null;
    }
    for (final book in byId.values) {
      if (_readString(book['name']).trim() == name) {
        return book;
      }
    }
    final searchMap = _asMap(data['search']);
    final cases = searchMap?['cases'];
    if (cases is List) {
      for (final item in cases) {
        final testCase = _asMap(item);
        if (testCase == null ||
            _readString(testCase['match']) != 'checkKeyWord-hit') {
          continue;
        }
        final results = testCase['results'];
        if (results is! List) {
          continue;
        }
        for (final result in results) {
          final map = _asMap(result);
          if (map == null) {
            continue;
          }
          final bookUrl = _readString(map['bookUrl']).trim();
          if (_readString(map['name']).trim() == name &&
              bookUrl.isNotEmpty &&
              containsPath(bookUrl)) {
            return <String, dynamic>{
              'name': _readString(map['name']),
              'coverUrl': _readString(map['coverUrl']),
              'bookUrl': bookUrl,
            };
          }
        }
      }
    }
    return null;
  }

  Map<String, dynamic> _matchDetailBook(
    String rawUrl,
    Map<String, dynamic> detail, {
    required String phase,
  }) {
    final requested = _canonicalPath(_localPath(rawUrl)!);
    final target = _bookEntryForDetail(detail);
    final targetUrl = _readString(target?['bookUrl']).trim();
    if (targetUrl.isEmpty || !containsPath(targetUrl)) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.emptyResult,
        message: '离线回放 detail 缺少可匹配的本地书籍路径',
        field: 'offlineSample.detail',
        url: rawUrl.trim(),
      );
    }
    final targetPath = _canonicalPath(_localPath(targetUrl)!);
    if (requested != targetPath) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.emptyResult,
        message: '离线回放样本中没有该书籍的详情数据',
        field: 'offlineSample.detail',
        url: rawUrl.trim(),
      );
    }
    return target!;
  }

  Map<String, dynamic>? _findChapter(String canonicalPath) {
    final detail = _asMap(data['detail']);
    final chapters = detail?['chapters'];
    if (chapters is List) {
      for (final item in chapters) {
        final map = _asMap(item);
        if (map == null) {
          continue;
        }
        final url = _readString(map['chapterUrl']).trim();
        if (url.isEmpty || !containsPath(url)) {
          continue;
        }
        if (_canonicalPath(_localPath(url)!) == canonicalPath) {
          return map;
        }
      }
    }
    final variants = _asMap(data['variants']);
    if (variants != null) {
      for (final value in variants.values) {
        final map = _asMap(value);
        if (map == null) {
          continue;
        }
        final url = _readString(map['chapterUrl']).trim();
        if (url.isEmpty || !containsPath(url)) {
          continue;
        }
        if (_canonicalPath(_localPath(url)!) == canonicalPath) {
          return map;
        }
      }
    }
    return null;
  }

  String _requireReplayPath(
    String url, {
    required String phase,
    required String field,
  }) {
    final trimmed = url.trim();
    if (!containsPath(trimmed)) {
      throw _sampleError(
        phase: phase,
        kind: ParserErrorKind.invalidFormat,
        message: '离线回放路径越出本地回放前缀或不是有效的本地路径',
        field: field,
        url: trimmed,
      );
    }
    return _canonicalPath(_localPath(trimmed)!);
  }

  ParserException _sampleError({
    required String phase,
    required ParserErrorKind kind,
    required String message,
    String? field,
    String? url,
  }) {
    return ParserException(
      kind: kind,
      phase: phase,
      message: message,
      field: field,
      url: url,
    );
  }

  String? _localPath(String url) {
    final trimmed = url.trim();
    if (!containsPath(trimmed)) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    return uri?.path;
  }

  static String _canonicalPath(String path) {
    final normalized = path.startsWith('/') ? path : '/$path';
    return normalized.endsWith('/') ? normalized : '$normalized/';
  }

  static Map<String, dynamic>? _asMap(Object? value) {
    if (value is! Map) {
      return null;
    }
    return _stringKeyedMap(value);
  }

  static String _readString(Object? value) => value is String ? value : '';
}
