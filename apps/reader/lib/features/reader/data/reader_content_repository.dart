/// 章节目录与正文的加载：演示书籍直接读内置数据；网络书籍先读本地缓存，
/// 缓存未命中才通过书源解析器请求网络并把结果写入缓存。
library;

import 'dart:convert';

import '../../../core/legado_core.dart';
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
  final Map<String, ChapterText> _chapterMemo = <String, ChapterText>{};
  final Map<String, Set<int>> _cacheIndexMemo = <String, Set<int>>{};

  bool isDemoBook(BookshelfBook book) => book.origin == BookOrigin.demo;

  // -------------------------------------------------------------------------
  // 目录
  // -------------------------------------------------------------------------

  /// 加载目录。演示书籍直接返回内置章节；网络书籍优先读本地缓存的目录，
  /// 否则请求书源并缓存。
  Future<List<ChapterInfo>> loadToc(BookshelfBook book) async {
    if (isDemoBook(book)) {
      final demo = findDemoBook(book.id);
      if (demo == null) {
        throw const ReaderLoadException(
          '演示书籍数据缺失，请移除后重新加入演示书籍。',
          canRetry: false,
        );
      }
      return <ChapterInfo>[
        for (var i = 0; i < demo.chapters.length; i++)
          ChapterInfo(
            title: demo.chapters[i].title,
            url: 'demo://${book.id}/$i',
          ),
      ];
    }

    final memo = _tocMemo[book.id];
    if (memo != null && memo.isNotEmpty) return memo;

    final cached = await _readStoredToc(book.id);
    if (cached != null) {
      _tocMemo[book.id] = cached;
      return cached;
    }

    final loaded = await _fetchToc(book);
    _tocMemo[book.id] = loaded;
    await _storage.writeString(
      tocKey(book.id),
      jsonEncode(<String, dynamic>{
        'version': 1,
        'chapters': <Map<String, dynamic>>[
          for (final chapter in loaded) chapter.toJson(),
        ],
      }),
    );
    return loaded;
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

  Future<List<ChapterInfo>> _fetchToc(BookshelfBook book) async {
    final services = _requireServices();
    final source = await _requireSource(book);
    final bookUrl = book.bookUrl.trim();
    var tocUrl = book.tocUrl.trim();

    try {
      final hasBookInfoRule = (source.ruleBookInfo.name ?? '').trim().isNotEmpty;
      if (hasBookInfoRule && bookUrl.isNotEmpty) {
        try {
          final info = await services.parser.bookInfo(source, bookUrl);
          if (info.tocUrl.trim().isNotEmpty) {
            tocUrl = info.tocUrl.trim();
          }
        } on ParserException {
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
      return chapters;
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
  Future<ChapterText> loadChapter(BookshelfBook book, int index) async {
    if (index < 0) {
      throw const ReaderLoadException('章节序号无效。', canRetry: false);
    }

    if (isDemoBook(book)) {
      final demo = findDemoBook(book.id);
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

    final key = chapterKey(book.id, index);
    final memo = _chapterMemo[key];
    if (memo != null && memo.content.isNotEmpty) return memo;

    final cached = await _readStoredChapter(book.id, index);
    if (cached != null) {
      _chapterMemo[key] = cached;
      return cached;
    }

    return _fetchChapter(book, index);
  }

  Future<ChapterText?> _readStoredChapter(String bookId, int index) async {
    try {
      final raw = await _storage.readString(chapterKey(bookId, index));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final content = jsonString(decoded['content']);
      if (content.trim().isEmpty) return null;
      final title = jsonString(decoded['title']);
      final cachedAt = jsonInt(decoded['cachedAt'], fallback: 0);
      return ChapterText(
        title: title,
        content: content,
        fromCache: true,
        updatedAt: cachedAt > 0
            ? DateTime.fromMillisecondsSinceEpoch(cachedAt)
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  Future<ChapterText> _fetchChapter(BookshelfBook book, int index) async {
    final services = _requireServices();
    final source = await _requireSource(book);
    final toc = await loadToc(book);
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
      if (content.isEmpty) {
        throw const ReaderLoadException('这一章暂时没有正文内容，书源规则可能需要调整。');
      }
      final title = chapter.title;
      final text = ChapterText(
        title: title,
        content: content,
        fromCache: false,
        updatedAt: DateTime.now(),
      );
      await _storage.writeString(
        chapterKey(book.id, index),
        jsonEncode(<String, dynamic>{
          'title': title,
          'content': content,
          'cachedAt': text.updatedAt!.millisecondsSinceEpoch,
        }),
      );
      await _markCachedChapter(book.id, index);
      _chapterMemo[chapterKey(book.id, index)] = text;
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
  Future<int> cachedChapterCount(BookshelfBook book) async {
    if (isDemoBook(book)) {
      return findDemoBook(book.id)?.chapters.length ?? 0;
    }
    return (await cachedChapterIndexes(book.id)).length;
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
  // 依赖与错误转换
  // -------------------------------------------------------------------------

  AppServices _requireServices() {
    final services = _services;
    if (services == null) {
      throw const ReaderLoadException('当前没有可用的书源服务，无法加载网络书籍。', canRetry: false);
    }
    return services;
  }

  Future<BookSource> _requireSource(BookshelfBook book) async {
    final services = _requireServices();
    final sourceUrl = book.sourceUrl.trim();
    BookSource? source;
    if (sourceUrl.isNotEmpty) {
      source = await services.repository.getByUrl(sourceUrl);
    }
    if (source == null) {
      throw const ReaderLoadException('这本书所属的书源已被删除，请重新添加书源。', canRetry: false);
    }
    return source;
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
      ParserErrorKind.http => error.statusCode != null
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
