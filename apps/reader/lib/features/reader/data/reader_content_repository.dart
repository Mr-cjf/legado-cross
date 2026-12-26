/// 章节目录与正文的加载：演示书籍直接读内置数据；网络书籍先读本地缓存，
/// 缓存未命中才通过书源解析器请求网络并把结果写入缓存。
library;

import 'dart:convert';

import '../../../core/legado_core.dart';
import '../../../core/models/static_source.dart';
import '../../../core/parser/offline_sample.dart';
import 'demo_books.dart';
import 'reader_models.dart';
import 'reader_storage.dart';

/// 面向界面的加载错误：带可直接展示的中文文案与可选技术细节。
class ReaderLoadException implements Exception {
  const ReaderLoadException(this.message, {this.detail, this.canRetry = true});

  final String message;

  /// 技术细节（错误类型、阶段、原始信息），展示在「详情」里。
  final String? detail;

  /// 重试是否有意义（规则缺失、章节不存在等错误为 false）。
  final bool canRetry;

  @override
  String toString() =>
      'ReaderLoadException: $message${detail == null ? '' : ' ($detail)'}';
}

/// 内容加载目标：书架书、试读书或详情页/搜索结果的候选来源（不必已加入书架）。
///
/// 身份由 [id] 决定：目录与正文缓存、以及后续加入书架的书架条目共用同一个 id。
class ContentBookRef {
  const ContentBookRef({
    required this.id,
    required this.sourceUrl,
    required this.bookUrl,
    this.tocUrl = '',
    this.origin = BookOrigin.network,
  });

  /// 从书架书或试读书构建。
  factory ContentBookRef.fromShelfBook(BookshelfBook book) {
    return ContentBookRef(
      id: book.id,
      sourceUrl: book.sourceUrl,
      bookUrl: book.bookUrl,
      tocUrl: book.tocUrl,
      origin: book.origin,
    );
  }

  /// 从搜索/发现/详情条目构建（尚未加入书架）。
  ///
  /// [sourceUrl] 为来源键（`BookSource.sourceKey`），缺省时使用条目的
  /// `origin`；[id] 缺省为 [BookshelfBook.networkId]，与之后加入书架的
  /// 书架 id 保持一致。
  factory ContentBookRef.fromSearchBook(
    SearchBook book, {
    String? sourceUrl,
    String? bookUrl,
    String? id,
  }) {
    final resolvedSource = (sourceUrl ?? book.origin).trim();
    final resolvedBookUrl = (bookUrl ?? book.bookUrl).trim();
    final explicitId = (id ?? '').trim();
    return ContentBookRef(
      id: explicitId.isNotEmpty
          ? explicitId
          : BookshelfBook.networkId(resolvedSource, resolvedBookUrl),
      sourceUrl: resolvedSource,
      bookUrl: resolvedBookUrl,
    );
  }

  /// 目录与正文缓存的主键，同时也是加入书架后的书架 id。
  final String id;

  /// 来源键 `BookSource.sourceKey`（旧书源即 `bookSourceUrl`）。
  final String sourceUrl;
  final String bookUrl;
  final String tocUrl;
  final BookOrigin origin;

  bool get isDemo => origin == BookOrigin.demo;
}

class ReaderContentRepository {
  ReaderContentRepository({required this._storage, this._services});

  final ReaderStorage _storage;
  final AppServices? _services;

  static const String _tocPrefix = 'reader.toc.v1.';
  static const String _chapterPrefix = 'reader.chapter.v1.';
  static const String _cacheIndexPrefix = 'reader.cacheindex.v1.';

  static String tocKey(String bookId) => '$_tocPrefix$bookId';

  static String chapterKey(String bookId, int index) =>
      '$_chapterPrefix$bookId#$index';

  static String cacheIndexKey(String bookId) => '$_cacheIndexPrefix$bookId';

  final Map<String, List<ChapterInfo>> _tocMemo = <String, List<ChapterInfo>>{};
  final Map<String, bool> _tocCompleteMemo = <String, bool>{};
  final Map<String, ChapterText> _chapterMemo = <String, ChapterText>{};
  final Map<String, Set<int>> _cacheIndexMemo = <String, Set<int>>{};

  bool isDemoBook(BookshelfBook book) => book.origin == BookOrigin.demo;

  // -------------------------------------------------------------------------
  // 目录
  // -------------------------------------------------------------------------

  /// 加载目录。演示书籍直接返回内置章节；网络书籍优先读本地缓存的目录，
  /// 否则请求书源并缓存。
  Future<List<ChapterInfo>> loadToc(BookshelfBook book) =>
      loadTocFor(ContentBookRef.fromShelfBook(book));

  /// 恢复阅读位置时还需要区分完整目录和仅加载到的前段。
  Future<({List<ChapterInfo> chapters, bool isComplete})> loadTocWithStatus(
    BookshelfBook book,
  ) async {
    final ref = ContentBookRef.fromShelfBook(book);
    final chapters = await loadToc(book);
    return (chapters: chapters, isComplete: _tocCompleteMemo[ref.id] ?? true);
  }

  /// 按 [ContentBookRef] 加载目录（支持搜索/详情来的未入架书与试读书）。
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref) async {
    final loaded = await _loadTocFor(ref);
    _tocCompleteMemo[ref.id] = loaded.isComplete;
    return loaded.chapters;
  }

  Future<({List<ChapterInfo> chapters, bool isComplete})> _loadTocFor(
    ContentBookRef ref,
  ) async {
    if (ref.isDemo) {
      final demo = findDemoBook(ref.id);
      if (demo == null) {
        throw const ReaderLoadException(
          '演示书籍数据缺失，请移除后重新加入演示书籍。',
          canRetry: false,
        );
      }
      return (
        chapters: <ChapterInfo>[
          for (var i = 0; i < demo.chapters.length; i++)
            ChapterInfo(
              title: demo.chapters[i].title,
              url: 'demo://${ref.id}/$i',
            ),
        ],
        isComplete: true,
      );
    }

    final memo = _tocMemo[ref.id];
    if (memo != null && memo.isNotEmpty) {
      return (chapters: memo, isComplete: true);
    }

    final cached = await _readStoredToc(ref.id);
    if (cached != null) {
      _tocMemo[ref.id] = cached;
      return (chapters: cached, isComplete: true);
    }

    final loaded = await _fetchToc(ref);
    if (!loaded.isComplete) return loaded;
    _tocMemo[ref.id] = loaded.chapters;
    await _storage.writeString(
      tocKey(ref.id),
      jsonEncode(<String, dynamic>{
        'version': 1,
        'chapters': <Map<String, dynamic>>[
          for (final chapter in loaded.chapters) chapter.toJson(),
        ],
      }),
    );
    return loaded;
  }

  /// 从搜索结果/详情条目加载目录（按条目所属来源缓存）。
  Future<List<ChapterInfo>> loadTocFromSearch(
    SearchBook book, {
    String? sourceUrl,
  }) {
    return loadTocFor(
      ContentBookRef.fromSearchBook(book, sourceUrl: sourceUrl),
    );
  }

  Future<List<ChapterInfo>?> _readStoredToc(String bookId) async {
    try {
      final raw = await _storage.readString(tocKey(bookId));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final chapters = <ChapterInfo>[];
      for (final item in jsonList(decoded['chapters'])) {
        final chapter = ChapterInfo.tryFromJson(item);
        if (chapter != null) chapters.add(chapter);
      }
      return chapters.isEmpty ? null : chapters;
    } catch (_) {
      return null;
    }
  }

  Future<({List<ChapterInfo> chapters, bool isComplete})> _fetchToc(
    ContentBookRef ref,
  ) async {
    final services = _requireServices();
    final source = await _requireSource(ref.sourceUrl);
    _ensureConnectableSource(services, source);
    final bookUrl = ref.bookUrl.trim();
    var tocUrl = ref.tocUrl.trim();

    try {
      // 离线回放样本命中本地回放路径时，即使静态 ruleBookInfo.name 为空，
      // 也允许经 parser 走样本详情（纯本地，不联网）。
      final hasBookInfoRule =
          (source.ruleBookInfo.name ?? '').trim().isNotEmpty ||
          _isReplaySamplePath(source, bookUrl);
      if (hasBookInfoRule && bookUrl.isNotEmpty) {
        try {
          final info = await services.parser.bookInfo(source, bookUrl);
          if (info.tocUrl.trim().isNotEmpty) {
            tocUrl = info.tocUrl.trim();
          }
        } on ParserException catch (error) {
          if (error.outcome != RuleOutcome.noMatch &&
              error.outcome != RuleOutcome.ruleMissing) {
            rethrow;
          }
          // 详情页解析失败时继续尝试：直接把书籍地址当作目录地址。
        }
      }
      if (tocUrl.isEmpty) tocUrl = bookUrl;
      if (tocUrl.isEmpty) {
        throw const ReaderLoadException(
          '这本书缺少目录地址，请重新搜索并加入书架。',
          canRetry: false,
        );
      }

      final result = await services.parser.toc(source, tocUrl);
      final chapters = <ChapterInfo>[];
      for (final chapter in result.chapters) {
        final url = chapter.url.trim();
        if (url.isEmpty) continue; // 卷标题等无地址条目跳过
        final title = chapter.title.trim();
        chapters.add(
          ChapterInfo(
            title: title.isEmpty ? '第 ${chapters.length + 1} 章' : title,
            url: url,
          ),
        );
      }
      if (chapters.isEmpty) {
        throw const ReaderLoadException('这本网络书籍暂时没有可读的章节，书源规则可能需要调整。');
      }
      return (chapters: chapters, isComplete: result.isComplete);
    } on ReaderLoadException {
      rethrow;
    } on ParserException catch (error) {
      throw _fromParser(error, phase: '目录');
    }
  }

  // -------------------------------------------------------------------------
  // 正文
  // -------------------------------------------------------------------------

  /// 加载章节正文。缓存优先：命中缓存（含演示书籍）时完全离线可读，
  /// 不发起任何网络请求。
  Future<ChapterText> loadChapter(BookshelfBook book, int index) =>
      loadChapterFor(ContentBookRef.fromShelfBook(book), index);

  /// 按 [ContentBookRef] 加载章节正文（支持搜索/详情来的未入架书与试读书）。
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    if (index < 0) {
      throw const ReaderLoadException('章节序号无效。', canRetry: false);
    }

    if (ref.isDemo) {
      final demo = findDemoBook(ref.id);
      if (demo == null) {
        throw const ReaderLoadException(
          '演示书籍数据缺失，请移除后重新加入演示书籍。',
          canRetry: false,
        );
      }
      if (index >= demo.chapters.length) {
        throw ReaderLoadException(
          '章节不存在（这本书共 ${demo.chapters.length} 章）。',
          canRetry: false,
        );
      }
      final chapter = demo.chapters[index];
      return ChapterText(
        title: chapter.title,
        content: chapter.content,
        fromCache: true,
      );
    }

    final key = chapterKey(ref.id, index);
    final memo = _chapterMemo[key];
    if (memo != null && (memo.content.isNotEmpty || memo.hasBlocks)) {
      return memo;
    }

    final cached = await _readStoredChapter(ref.id, index);
    if (cached != null) {
      _chapterMemo[key] = cached;
      return cached;
    }

    return _fetchChapter(ref, index);
  }

  /// 从搜索结果/详情条目加载章节正文（按条目所属来源缓存）。
  Future<ChapterText> loadChapterFromSearch(
    SearchBook book,
    int index, {
    String? sourceUrl,
  }) {
    return loadChapterFor(
      ContentBookRef.fromSearchBook(book, sourceUrl: sourceUrl),
      index,
    );
  }

  Future<ChapterText?> _readStoredChapter(String bookId, int index) async {
    try {
      final raw = await _storage.readString(chapterKey(bookId, index));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final content = jsonString(decoded['content']);
      final blocks = parseContentBlocks(decoded['blocks']);
      if (content.trim().isEmpty && blocks.isEmpty) return null;
      final title = jsonString(decoded['title']);
      final cachedAt = jsonInt(decoded['cachedAt'], fallback: 0);
      return ChapterText(
        title: title,
        content: content,
        blocks: blocks,
        fromCache: true,
        updatedAt: cachedAt > 0
            ? DateTime.fromMillisecondsSinceEpoch(cachedAt)
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  Future<ChapterText> _fetchChapter(ContentBookRef ref, int index) async {
    final services = _requireServices();
    final source = await _requireSource(ref.sourceUrl);
    _ensureConnectableSource(services, source);
    final toc = await loadTocFor(ref);
    if (index >= toc.length) {
      throw ReaderLoadException(
        '章节不存在（这本书共 ${toc.length} 章）。',
        canRetry: false,
      );
    }
    final chapter = toc[index];
    if (chapter.url.isEmpty) {
      throw const ReaderLoadException('这一章缺少正文地址，可能书源规则需要调整。');
    }
    try {
      final result = await services.parser.content(source, chapter.url);
      final content = result.content.trim();
      final title = chapter.title;
      // 只有 bookSourceType == 2 的图文流才使用解析块。文字来源忽略附带块：
      // 正文为空时即便解析出图片块也按原错误路径处理，正文非空时保持纯文本，
      // 避免把文字章节误判为图文流阅读模式。
      final isImageSource = readingKindOf(source) == SourceReadingKind.image;
      final blocks = isImageSource ? result.blocks : const <ContentBlock>[];
      if (content.isEmpty && blocks.isEmpty) {
        // 图文流书源的空章是正常状态：返回空章节，由阅读页显示空章态；
        // 不写入缓存，避免把一次空结果当成成功缓存。
        if (isImageSource) {
          return ChapterText(
            title: title,
            content: '',
            fromCache: false,
            updatedAt: DateTime.now(),
          );
        }
        throw const ReaderLoadException('这一章暂时没有正文内容，书源规则可能需要调整。');
      }
      final text = ChapterText(
        title: title,
        content: content,
        blocks: blocks,
        fromCache: false,
        updatedAt: DateTime.now(),
      );
      await _storage.writeString(
        chapterKey(ref.id, index),
        jsonEncode(<String, dynamic>{
          'title': title,
          'content': content,
          if (blocks.isNotEmpty)
            'blocks': <Map<String, dynamic>>[
              for (final block in blocks) block.toJson(),
            ],
          'cachedAt': text.updatedAt!.millisecondsSinceEpoch,
        }),
      );
      await _markCachedChapter(ref.id, index);
      _chapterMemo[chapterKey(ref.id, index)] = text;
      return text;
    } on ReaderLoadException {
      rethrow;
    } on ParserException catch (error) {
      throw _fromParser(error, phase: '正文');
    }
  }

  // -------------------------------------------------------------------------
  // 缓存索引与清理
  // -------------------------------------------------------------------------

  /// 已缓存正文的章节序号集合。
  Future<Set<int>> cachedChapterIndexes(String bookId) async {
    final memo = _cacheIndexMemo[bookId];
    if (memo != null) return memo;
    final set = <int>{};
    try {
      final raw = await _storage.readString(cacheIndexKey(bookId));
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final item in jsonList(decoded['chapters'])) {
            if (item is num) set.add(item.round());
          }
        }
      }
    } catch (_) {
      // 索引损坏时当作没有缓存索引，不影响阅读（章节正文仍可单独命中）。
    }
    _cacheIndexMemo[bookId] = set;
    return set;
  }

  /// 已缓存（可离线阅读）的章节数。演示书籍的所有章节都可离线阅读。
  Future<int> cachedChapterCount(BookshelfBook book) =>
      cachedChapterCountFor(ContentBookRef.fromShelfBook(book));

  Future<int> cachedChapterCountFor(ContentBookRef ref) async {
    if (ref.isDemo) {
      return findDemoBook(ref.id)?.chapters.length ?? 0;
    }
    return (await cachedChapterIndexes(ref.id)).length;
  }

  Future<void> _markCachedChapter(String bookId, int index) async {
    final set = await cachedChapterIndexes(bookId);
    if (!set.add(index)) return;
    await _storage.writeString(
      cacheIndexKey(bookId),
      jsonEncode(<String, dynamic>{'chapters': set.toList()..sort()}),
    );
  }

  /// 清理某本书的全部本地缓存（目录、正文、索引与内存中的副本）。
  Future<void> clearBookCache(String bookId) async {
    final indexes = await cachedChapterIndexes(bookId);
    for (final index in indexes) {
      await _storage.remove(chapterKey(bookId, index));
    }
    await _storage.remove(tocKey(bookId));
    await _storage.remove(cacheIndexKey(bookId));
    _cacheIndexMemo.remove(bookId);
    _tocMemo.remove(bookId);
    _chapterMemo.removeWhere(
      (key, _) => key.startsWith('$_chapterPrefix$bookId#'),
    );
  }

  // -------------------------------------------------------------------------
  // 详情与阅读形态
  // -------------------------------------------------------------------------

  /// 加载书籍详情（详情页用）。
  ///
  /// 书源未配置 `ruleBookInfo.name`、缺少书籍地址或为演示书籍时返回 null，
  /// 由调用方用列表条目字段兜底；网络/解析失败抛出 [ReaderLoadException]。
  ///
  /// 离线回放样本的书籍地址位于本地回放前缀内时，即使静态
  /// `ruleBookInfo.name` 为空也交给 [SourceParser.bookInfo] 读取样本详情；
  /// 越界路径或样本缺少 detail 时 parser 直接报错，不会回退到网络。
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async {
    if (ref.isDemo) return null;
    final services = _requireServices();
    final source = await _requireSource(ref.sourceUrl);
    _ensureConnectableSource(services, source);
    final bookUrl = ref.bookUrl.trim();
    if (bookUrl.isEmpty) return null;
    final replayBook = _isReplaySamplePath(source, bookUrl);
    if ((source.ruleBookInfo.name ?? '').trim().isEmpty && !replayBook) {
      return null;
    }
    try {
      return await services.parser.bookInfo(source, bookUrl);
    } on ParserException catch (error) {
      throw _fromParser(error, phase: '详情');
    }
  }

  /// 从搜索结果/详情条目加载书籍详情（规则缺失返回 null）。
  Future<BookInfo?> loadBookInfoFromSearch(
    SearchBook book, {
    String? sourceUrl,
  }) {
    return loadBookInfoFor(
      ContentBookRef.fromSearchBook(book, sourceUrl: sourceUrl),
    );
  }

  /// 按来源键 `BookSource.sourceKey` 查找书源（旧书源即 `bookSourceUrl`；
  /// 不存在或没有书源服务时返回 null，不回退取同址另一条）。
  Future<BookSource?> findSource(String sourceUrl) => _sourceByKey(sourceUrl);

  /// 按来源键精确读取：优先 `getBySourceKey`；对只实现兼容 `getByUrl` 的
  /// 轻量测试替身，校验返回项的 `sourceKey` 必须与请求键一致，避免同址
  /// 另一条书源被误当作缺失项。
  Future<BookSource?> _sourceByKey(String sourceKey) async {
    final services = _services;
    if (services == null) return null;
    final trimmed = sourceKey.trim();
    if (trimmed.isEmpty) return null;
    final repository = services.repository;
    final BookSourceKeyRepository? keyRepository =
        repository is BookSourceKeyRepository
        ? repository as BookSourceKeyRepository
        : null;
    final source = keyRepository != null
        ? await keyRepository.getBySourceKey(trimmed)
        : await repository.getByUrl(trimmed);
    if (source == null || source.sourceKey.trim() != trimmed) return null;
    return source;
  }

  /// 书源名称快照（[sourceUrl] 为来源键；找不到时返回空串）。
  Future<String> sourceNameFor(String sourceUrl) async =>
      (await findSource(sourceUrl))?.bookSourceName.trim() ?? '';

  /// 按书源字段判定阅读形态：`bookSourceType == 2` 走图文流，其余走文字排版。
  SourceReadingKind readingKindOfSource(BookSource source) =>
      readingKindOf(source);

  /// 按内容目标判定阅读形态（演示书/书源缺失回退文字排版）。
  Future<SourceReadingKind> readingKindForRef(ContentBookRef ref) async {
    if (ref.isDemo) return SourceReadingKind.text;
    final source = await findSource(ref.sourceUrl);
    return source == null ? SourceReadingKind.text : readingKindOf(source);
  }

  /// 按书架书判定阅读形态（供阅读页/壳层分派）。
  Future<SourceReadingKind> readingKindForBook(BookshelfBook book) =>
      readingKindForRef(ContentBookRef.fromShelfBook(book));

  // -------------------------------------------------------------------------
  // 依赖与错误转换
  // -------------------------------------------------------------------------

  AppServices _requireServices() {
    final services = _services;
    if (services == null) {
      throw const ReaderLoadException('当前没有可用的书源服务，无法加载网络书籍。', canRetry: false);
    }
    return services;
  }

  Future<BookSource> _requireSource(String sourceUrl) async {
    _requireServices();
    final source = await _sourceByKey(sourceUrl);
    if (source == null) {
      throw const ReaderLoadException('这本书所属的书源已被删除，请重新添加书源。', canRetry: false);
    }
    return source;
  }

  /// [source] 是带完整数据的离线回放样本，且 [bookUrl] 位于其本地回放前缀内。
  bool _isReplaySamplePath(BookSource source, String bookUrl) {
    final sample = OfflineSample.tryParse(source);
    return sample != null && sample.containsPath(bookUrl);
  }

  /// 静态外部源（保留域名 `.invalid`、无离线回放数据）不指向真实服务：
  /// 仅在服务装配启用 `staticExternalSources` 时，在触发 parser 之前阻断
  /// 目录 / 正文 / 详情加载。已有本地缓存不经过这里，仍可离线回读。
  void _ensureConnectableSource(AppServices services, BookSource source) {
    if (!services.staticExternalSources || !isStaticExternalSource(source)) {
      return;
    }
    throw const ReaderLoadException('尚未连接书源，只能阅读已缓存的内容。', canRetry: false);
  }

  ReaderLoadException _fromParser(
    ParserException error, {
    required String phase,
  }) {
    final detailParts = <String>[
      error.kind.name,
      error.phase,
      if (error.field != null) error.field!,
      error.message,
      if (error.url != null) error.url!,
    ];
    final detail = detailParts.join(' · ');
    final message = switch (error.kind) {
      ParserErrorKind.http =>
        error.statusCode != null
            ? '$phase加载失败：服务器返回 HTTP ${error.statusCode}。'
            : '$phase加载失败：网络连接异常，请检查网络后重试。',
      ParserErrorKind.ruleMissing => '$phase加载失败：书源缺少必要的规则配置。',
      ParserErrorKind.emptyResult => '$phase加载失败：规则没有匹配到内容，书源可能已失效。',
      ParserErrorKind.invalidFormat => '$phase加载失败：页面格式无法解析。',
      ParserErrorKind.ruleEvaluation => '$phase加载失败：书源规则执行出错。',
    };
    return ReaderLoadException(
      message,
      detail: detail,
      canRetry: error.kind != ParserErrorKind.ruleMissing,
    );
  }
}
