/// 章节目录与正文的加载：演示书籍直接读内置数据；网络书籍先读本地缓存，
/// 缓存未命中才通过书源解析器请求网络并把结果写入缓存。
library;

import 'dart:convert';

import 'package:legado_cross/core/services/source_operation_log.dart';

import '../../../core/engine/js_reading_context.dart';
import '../../../core/legado_core.dart';
import '../../../core/models/static_source.dart';
import '../../../core/parser/body_text_normalizer.dart';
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
    this.title = '',
  });

  /// 从书架书或试读书构建。
  factory ContentBookRef.fromShelfBook(BookshelfBook book) {
    return ContentBookRef(
      id: book.id,
      sourceUrl: book.sourceUrl,
      bookUrl: book.bookUrl,
      tocUrl: book.tocUrl,
      origin: book.origin,
      title: book.title,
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
      title: book.name,
    );
  }

  /// 目录与正文缓存的主键，同时也是加入书架后的书架 id。
  final String id;

  /// 来源键 `BookSource.sourceKey`（旧书源即 `bookSourceUrl`）。
  final String sourceUrl;
  final String bookUrl;
  final String tocUrl;
  final BookOrigin origin;

  /// 真实书名快照（搜索结果的 `name` 或书架的 `title`）；仅用于书源缺少
  /// `ruleBookInfo.name` 且配置了 `tocUrl` 规则时作为详情解析回退，空串表示未知。
  final String title;

  bool get isDemo => origin == BookOrigin.demo;
}

class ReaderContentRepository {
  ReaderContentRepository({required this._storage, this._services});

  final ReaderStorage _storage;
  final AppServices? _services;

  /// 整本下载运行标记（S3 接入点）：返回 true 时跳过该书的预取，把后续
  /// 章节留给下载任务，避免与下载重复抓取；未接入时保持 null。
  bool Function(String bookId)? isDownloadingBook;

  /// 章节正文缓存 schema 版本。
  ///
  /// v1 缓存保存的是书源解析出的原始 HTML 片段，阅读时会把标签直接显示
  /// 出来；v2 改为保存解析后的纯文本正文与图文流解析块。版本进入缓存
  /// key，旧 key 的缓存不再被读取（章节重新下载），目录与书架等其它
  /// 缓存不受影响。
  static const int chapterCacheSchemaVersion = 2;

  static const String _tocPrefix = 'reader.toc.v1.';
  static const String _chapterPrefix =
      'reader.chapter.v$chapterCacheSchemaVersion.';
  static const String _cacheIndexPrefix =
      'reader.cacheindex.v$chapterCacheSchemaVersion.';

  /// 升级前（v1）的章节正文与索引前缀：不再读取，仅用于清理缓存时删除
  /// 残留文件。
  static const String _legacyChapterPrefix = 'reader.chapter.v1.';
  static const String _legacyCacheIndexPrefix = 'reader.cacheindex.v1.';

  static String tocKey(String bookId) => '$_tocPrefix$bookId';

  static String chapterKey(String bookId, int index) =>
      '$_chapterPrefix$bookId#$index';

  static String cacheIndexKey(String bookId) => '$_cacheIndexPrefix$bookId';

  final Map<String, List<ChapterInfo>> _tocMemo = <String, List<ChapterInfo>>{};
  final Map<String, bool> _tocCompleteMemo = <String, bool>{};
  final Map<String, ChapterText> _chapterMemo = <String, ChapterText>{};
  final Map<String, Set<int>> _cacheIndexMemo = <String, Set<int>>{};

  /// 在途的章节抓取：按章节缓存 key 共享同一个 Future，前台加载与后台
  /// 预取不会对同一章重复发请求；结束（成功或失败）后只移除本次登记。
  final Map<String, Future<ChapterText>> _chapterInflight =
      <String, Future<ChapterText>>{};

  /// 每本书的缓存版本号：清理缓存时递增，使清理前发起的在途抓取无法把
  /// 过期正文/索引写回缓存。
  final Map<String, int> _cacheGeneration = <String, int>{};

  /// 按书籍 id 的后台预取队列：同一本书一次只跑一个预取任务，新任务排在
  /// 队尾；队列内 `pending` 记录已排队/进行中的章节用于去重。
  final Map<String, _ChapterPrefetchQueue> _prefetchQueues =
      <String, _ChapterPrefetchQueue>{};

  /// 已真实解析到的书籍详情快照（仅来自 [SourceParser.bookInfo] 成功结果）。
  ///
  /// 供后续 toc / content 透传 `book` 上下文；未解析到时不写入，也不按
  /// URL 或书架条目字段补造。
  final Map<String, BookInfo> _bookInfoMemo = <String, BookInfo>{};

  /// 详情快照的写入序号（按书架 id）：值越大表示数据越新。清除缓存也会
  /// 推进序号，使清除之前发起的在途请求无法把过期详情写回。
  final Map<String, int> _bookInfoStamp = <String, int>{};
  int _bookInfoSeq = 0;

  /// 快照的身份标签（按书籍 id）：记录该快照解析时使用的来源键与书籍地址。
  /// 只读读取快照时必须与请求方一致，避免同 id 不同来源/地址的详情串源。
  final Map<String, ({String sourceUrl, String bookUrl})> _bookInfoOrigin =
      <String, ({String sourceUrl, String bookUrl})>{};

  /// 成功详情快照的目录上下文（按书籍 id）：书源配置（含 bookInfo / toc
  /// 规则）与目录输入。仅当来源、书籍、配置与目录输入全部一致时才允许
  /// 目录前置详情复用快照；仅驻留内存，不持久化也不输出。
  final Map<String, ({String sourceConfig, String tocUrl, String title})>
  _bookInfoTocContext =
      <String, ({String sourceConfig, String tocUrl, String title})>{};

  /// 在途详情请求：按「书籍 id + 来源键」共享同一个 Future，两个入口只会
  /// 发出一次请求；结束（成功或失败）只移除本次登记的 Future，失败后下一次
  /// 调用会重新发起。
  final Map<String, _BookInfoInflight> _bookInfoInflight =
      <String, _BookInfoInflight>{};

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
    SourceOperationLog.mark('目录加载', code: '完成');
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
    SourceOperationLog.mark('目录缓存', code: '开始');
    try {
      await _storage.writeString(
        tocKey(ref.id),
        jsonEncode(<String, dynamic>{
          'version': 1,
          'chapters': <Map<String, dynamic>>[
            for (final chapter in loaded.chapters) chapter.toJson(),
          ],
        }),
      );
      SourceOperationLog.mark('目录缓存', code: '完成');
    } catch (_) {
      SourceOperationLog.mark('目录缓存', code: '失败');
      rethrow;
    }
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
    final fallbackName = ref.title.trim();
    final hasTocUrlRule = (source.ruleBookInfo.tocUrl ?? '').trim().isNotEmpty;

    try {
      // 离线回放样本命中本地回放路径时，即使静态 ruleBookInfo.name 为空，
      // 也允许经 parser 走样本详情（纯本地，不联网）。
      // 普通源缺少 name 规则但提供 tocUrl 规则且有真实书名时，允许回退书名
      // 读取详情以取得真实目录地址；完全没有详情规则时仍沿用 bookUrl 直达目录。
      final hasBookInfoRule =
          (source.ruleBookInfo.name ?? '').trim().isNotEmpty ||
          (fallbackName.isNotEmpty && hasTocUrlRule) ||
          _isReplaySamplePath(source, bookUrl);
      if (hasBookInfoRule && bookUrl.isNotEmpty) {
        try {
          // 前置详情单独留痕：开始 → 完成 / 规则回退 / 解析失败，便于在操作
          // 日志里区分「目录前置详情失败」与「实际目录请求失败」。
          SourceOperationLog.mark('目录前置详情', code: '开始');
          // 详情由共享在途请求解析（详情页可能同时请求同一本书），
          // 快照写回由那次请求按失效序号完成。
          // 仅已有成功快照且来源、书籍、书源配置与目录上下文完全一致时
          // 复用；否则沿用共享在途请求重新解析。
          final info =
              _reusableBookInfoForToc(ref, source) ??
              await _sharedBookInfo(
                ref,
                source,
                stage: '目录',
                field: 'ruleBookInfo.tocUrl',
              );
          if (info.tocUrl.trim().isNotEmpty) {
            tocUrl = info.tocUrl.trim();
          }
          SourceOperationLog.mark('目录前置详情', code: '完成');
        } on ParserException catch (error) {
          if (error.outcome != RuleOutcome.noMatch &&
              error.outcome != RuleOutcome.ruleMissing) {
            SourceOperationLog.mark('目录前置详情', code: '解析失败');
            rethrow;
          }
          // 详情页解析失败时继续尝试：直接把书籍地址当作目录地址。
          SourceOperationLog.mark('目录前置详情', code: '规则回退');
        } catch (error) {
          // 非解析类失败（网络等）会让目录请求尚未发出就失败：补一条受控
          // 阶段事件，便于在日志中区分「目录前置详情」与目录请求本身；
          // 解析错误已由 parser 内部标记，不在这里重复。原样上抛，保持
          // 既有错误转换路径不变。
          SourceOperationLog.mark('目录前置详情', code: '详情失败', error: error);
          rethrow;
        }
      }
      if (tocUrl.isEmpty) tocUrl = bookUrl;
      if (tocUrl.isEmpty) {
        throw const ReaderLoadException(
          '这本书缺少目录地址，请重新搜索并加入书架。',
          canRetry: false,
        );
      }

      SourceOperationLog.mark('目录请求', code: '开始');
      final result = await services.parser.toc(
        source,
        tocUrl,
        // 目录阶段没有章节：只透传真实已知的书籍详情快照（缺省为 null）。
        book: _bookBridge(peekBookInfoFor(ref)),
      );
      SourceOperationLog.mark('目录请求', code: '完成');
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
      SourceOperationLog.mark('目录解析', code: '完成', count: chapters.length);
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

    return _loadChapterFromNetwork(ref, index);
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
      // key 已带 schema 版本，这里再校验一次数据自带的版本：版本不符的
      // 缓存视为未命中（重新下载），缺失时按当前版本兼容读取。
      final schema = decoded['schemaVersion'];
      if (schema != null && schema != chapterCacheSchemaVersion) return null;
      // 读时兜底：缺失 schemaVersion 的旧/遗留 payload 可能仍保存书源解析出
      // 的原始 HTML 片段与未还原转义（如 `\u003cbr\u003e`、`<br\/>`），
      // 交给上层前统一转成分段纯文本；`looksLikeHtml` 判定保守，正常纯文本
      // （含 `a<b` 这类比较符）不会被误改，已转换过的纯文本再次经过时结果
      // 不变（幂等）。内联 JSON 片段（`"content":"..."`）先取出纯正文；提取
      // 成功时 content 值已解过 JSON 字符串转义，只再解字面 `\uXXXX`，避免
      // 字面 `\n` 被二次解码成换行。
      // 新缓存带 `escapesNormalized` 标记：写入前 parser 已单次规范化，
      // 读回直接返回存储值，不再解码也不再 format（`decodeJsonStringEscapes`
      // 非幂等，`\\n` 二次解码会从字面 `\n` 变成真换行；而存储值已包含
      // `replaceRegex` 之后的最终文本，若读侧再 format，`replaceRegex` 引入
      // 的标签/实体会在冷读时被再清洗一次，与热读的 `result.content` 不一致）。
      // 清洗责任固定在写入侧（parser），读侧只对缺失标记的旧缓存兜底。
      final escapesNormalized = decoded['escapesNormalized'] == true;
      final storedContent = jsonString(decoded['content']);
      final content = escapesNormalized
          ? storedContent
          : normalizeBodyText(storedContent);
      final parsedBlocks = parseContentBlocks(decoded['blocks']);
      final blocks = escapesNormalized
          ? parsedBlocks
          : _decodeBlockTexts(parsedBlocks);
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

  /// 旧缓存里的文本块可能是旧版本写入的字面 `\uXXXX` / JSON 字符串转义序列：
  /// 读取侧兜底走与正文相同的规范化（内联 JSON 片段提取 + 转义解码 + HTML
  /// 清洗，见 [normalizeBodyText]）；新缓存（`escapesNormalized` 标记）写入
  /// 前已规范化，不再经过这里。无变化时返回同一个块对象与列表，图片块与
  /// 其它字段原样保留。
  static List<ContentBlock> _decodeBlockTexts(List<ContentBlock> blocks) {
    if (blocks.isEmpty) return blocks;
    var changed = false;
    final decoded = <ContentBlock>[];
    for (final block in blocks) {
      if (!block.isText) {
        decoded.add(block);
        continue;
      }
      final text = normalizeBodyText(block.text);
      if (text == block.text) {
        decoded.add(block);
        continue;
      }
      changed = true;
      decoded.add(
        ContentBlock(
          type: block.type,
          text: text,
          src: block.src,
          source: block.source,
          selector: block.selector,
          sample: block.sample,
          referer: block.referer,
          encoding: block.encoding,
          note: block.note,
          alt: block.alt,
          intendedError: block.intendedError,
        ),
      );
    }
    return changed ? List<ContentBlock>.unmodifiable(decoded) : blocks;
  }

  Future<ChapterText> _fetchChapter(ContentBookRef ref, int index) async {
    final generation = _cacheGeneration[ref.id] ?? 0;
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
      final result = await services.parser.content(
        source,
        chapter.url,
        book: _bookBridge(peekBookInfoFor(ref)),
        // 章节快照由已加载目录中的真实条目与序号构建；tag / variable 不伪造。
        chapter: buildJsChapterBridge(
          chapter: Chapter(
            index: index,
            title: chapter.title,
            url: chapter.url,
          ),
        ),
      );
      final content = result.content.trim();
      final title = chapter.title;
      // 图文流来源（bookSourceType == 2）使用解析块；文字来源仅在显式声明
      // ruleContent.imageStyle=FULL（parser 已按图文块路径生成块）时保留块，
      // 其余情况忽略附带块：正文为空时按原错误路径处理，正文非空时保持纯文本，
      // 避免把文字章节误判为图文流阅读模式。
      final isImageSource = readingKindOf(source) == SourceReadingKind.image;
      final blocks =
          (isImageSource || result.imageStyle?.mode == ContentImageMode.full)
          ? result.blocks
          : const <ContentBlock>[];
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
      // 清理缓存会推进版本号：清理前发起的抓取不能把过期正文写回缓存。
      bool stillFresh() => (_cacheGeneration[ref.id] ?? 0) == generation;
      if (stillFresh()) {
        await _storage.writeString(
          chapterKey(ref.id, index),
          jsonEncode(<String, dynamic>{
            'schemaVersion': chapterCacheSchemaVersion,
            'escapesNormalized': true,
            'title': title,
            'content': content,
            if (blocks.isNotEmpty)
              'blocks': <Map<String, dynamic>>[
                for (final block in blocks) block.toJson(),
              ],
            'cachedAt': text.updatedAt!.millisecondsSinceEpoch,
          }),
        );
      }
      if (stillFresh()) {
        await _markCachedChapter(ref.id, index, stillFresh: stillFresh);
      }
      // 等待索引写入期间缓存也可能被清理：清理后不再把正文登记进内存副本。
      if (stillFresh()) {
        _chapterMemo[chapterKey(ref.id, index)] = text;
      }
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

  /// 发起（或复用）章节网络抓取：同一章在途时共享同一个 Future。
  ///
  /// 前台 [loadChapterFor] 与后台 [prefetchAfter] 走同一入口，同一章同时
  /// 被两边请求时只会发出一次抓取；结束（成功或失败）只移除本次登记。
  Future<ChapterText> _loadChapterFromNetwork(ContentBookRef ref, int index) {
    final key = chapterKey(ref.id, index);
    final pending = _chapterInflight[key];
    if (pending != null) return pending;
    late final Future<ChapterText> future;
    future = _fetchChapter(ref, index).whenComplete(() {
      if (identical(_chapterInflight[key], future)) {
        _chapterInflight.remove(key);
      }
    });
    _chapterInflight[key] = future;
    return future;
  }

  // -------------------------------------------------------------------------
  // 后台预取
  // -------------------------------------------------------------------------

  /// 后台预取 [currentIndex] 之后的 [count] 章并写入章节缓存。
  ///
  /// - [count] <= 0、当前章序号为负或演示书籍（正文内置）时直接返回；
  /// - 按书籍 id 串行：同一本书同一时间只跑一个预取任务，新任务排到队尾；
  /// - 去重：已排队/进行中的章节不重复登记；前台加载与预取共享在途请求，
  ///   同一章不会重复抓取；
  /// - 已缓存章节（[cachedChapterIndexes]）直接跳过；
  /// - 整本下载运行中（[isDownloadingBook] 为 true）时跳过，后续章节留给
  ///   下载任务（S3 接入）；
  /// - 不触碰界面状态；单章失败静默跳过并继续后续章节，不会向外抛出。
  Future<void> prefetchAfter(
    ContentBookRef ref,
    int currentIndex, {
    required int count,
  }) {
    if (count <= 0 || currentIndex < 0) return Future<void>.value();
    if (ref.isDemo) return Future<void>.value();
    if (isDownloadingBook?.call(ref.id) ?? false) return Future<void>.value();

    final queue = _prefetchQueues.putIfAbsent(
      ref.id,
      _ChapterPrefetchQueue.new,
    );
    final generation = queue.generation;
    final indexes = <int>[];
    for (var offset = 1; offset <= count; offset++) {
      final index = currentIndex + offset;
      if (!queue.pending.containsKey(index)) {
        queue.pending[index] = generation;
        indexes.add(index);
      }
    }
    if (indexes.isEmpty) return queue.tail;
    final task = queue.tail.then<void>(
      (_) => _runPrefetchTask(ref, queue, indexes, generation),
    );
    queue.tail = task;
    return task;
  }

  Future<void> _runPrefetchTask(
    ContentBookRef ref,
    _ChapterPrefetchQueue queue,
    List<int> indexes,
    int generation,
  ) async {
    try {
      for (final index in indexes) {
        try {
          // 缓存被清理后放弃本次剩余预取，避免把旧内容写回新缓存。
          if (queue.generation != generation) break;
          // 下载任务已接管这本书：剩余章节留给下载，不再重复抓取。
          if (isDownloadingBook?.call(ref.id) ?? false) break;
          final cached = await cachedChapterIndexes(ref.id);
          if (cached.contains(index)) continue;
          final chapter = await _loadChapterFromPrefetch(ref, index);
          // 抓取期间缓存被清理：放弃本次剩余预取，不把过期缓存登记进索引
          // （正文写入侧已有同样的版本守卫）。
          if (queue.generation != generation) break;
          if (chapter.content.isEmpty && !chapter.hasBlocks) continue;
          await _markCachedChapter(
            ref.id,
            index,
            stillFresh: () => queue.generation == generation,
          );
        } catch (_) {
          // 单章预取失败静默跳过，继续后续章节。
        } finally {
          _releasePending(queue, index, generation);
        }
      }
    } finally {
      _releasePendingAll(queue, indexes, generation);
    }
  }

  /// 预取专用的正文读取：复用内存 / 磁盘缓存与网络抓取（共享在途请求），
  /// 但不经过可被测试替身重写的公开 [loadChapterFor] 入口。
  Future<ChapterText> _loadChapterFromPrefetch(
    ContentBookRef ref,
    int index,
  ) async {
    final key = chapterKey(ref.id, index);
    final memo = _chapterMemo[key];
    if (memo != null && (memo.content.isNotEmpty || memo.hasBlocks)) return memo;
    final cached = await _readStoredChapter(ref.id, index);
    if (cached != null) {
      _chapterMemo[key] = cached;
      return cached;
    }
    return _loadChapterFromNetwork(ref, index);
  }

  void _releasePending(
    _ChapterPrefetchQueue queue,
    int index,
    int generation,
  ) {
    if (queue.pending[index] == generation) queue.pending.remove(index);
  }

  void _releasePendingAll(
    _ChapterPrefetchQueue queue,
    Iterable<int> indexes,
    int generation,
  ) {
    for (final index in indexes) {
      _releasePending(queue, index, generation);
    }
  }

  /// 已缓存正文的章节序号集合。
  Future<Set<int>> cachedChapterIndexes(String bookId) async {
    final memo = _cacheIndexMemo[bookId];
    if (memo != null) return memo;
    final set = await _readCachedIndex(cacheIndexKey(bookId));
    final current = _cacheIndexMemo[bookId];
    if (current != null) {
      // 并发的首次读取：合并两边结果并复用已登记的集合实例，避免后续
      // 写入索引时丢失对方刚登记的章节。
      current.addAll(set);
      return current;
    }
    _cacheIndexMemo[bookId] = set;
    return set;
  }

  /// 从索引 key 读取章节序号集合；缺失或损坏时返回空集合，不影响阅读
  /// （章节正文仍可单独命中）。
  Future<Set<int>> _readCachedIndex(String key) async {
    final set = <int>{};
    try {
      final raw = await _storage.readString(key);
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

  /// 把章节序号登记进缓存索引。
  ///
  /// 内部先等待 [cachedChapterIndexes]（首次可能读盘），因此调用方在 await
  /// 之前做的版本校验可能已经过期：写入索引前用 [stillFresh] 再校验一次，
  /// 避免清理缓存前发起的抓取把过期索引写回（索引复活）。
  Future<void> _markCachedChapter(
    String bookId,
    int index, {
    bool Function()? stillFresh,
  }) async {
    final set = await cachedChapterIndexes(bookId);
    if (stillFresh != null && !stillFresh()) return;
    if (!set.add(index)) return;
    await _storage.writeString(
      cacheIndexKey(bookId),
      jsonEncode(<String, dynamic>{'chapters': set.toList()..sort()}),
    );
  }

  /// 清理某本书的全部本地缓存（目录、正文、旧 schema 残留、索引、内存中
  /// 的副本与详情快照）。
  ///
  /// 详情页的手动刷新（下拉刷新）复用本方法：清理后再次调用
  /// [loadTocFor] / [loadChapterFor] / [loadBookInfoFor] 即为绕过缓存的
  /// 强制重拉。清理同时推进详情快照序号并丢弃在途详情登记，使清理前发起
  /// 的请求无法把旧结果写回。
  Future<void> clearBookCache(String bookId) async {
    // 推进缓存版本并中止仍在排队/在途的预取：清理前发起的抓取不能把过期
    // 正文与索引写回缓存，排队中的预取也不再继续请求后续章节。
    _cacheGeneration[bookId] = (_cacheGeneration[bookId] ?? 0) + 1;
    _chapterInflight.removeWhere(
      (key, _) => key.startsWith('$_chapterPrefix$bookId#'),
    );
    final prefetch = _prefetchQueues[bookId];
    if (prefetch != null) {
      prefetch.generation += 1;
      prefetch.pending.clear();
    }
    final indexes = await cachedChapterIndexes(bookId);
    for (final index in indexes) {
      await _storage.remove(chapterKey(bookId, index));
    }
    // 旧 schema 的正文与索引不再读取，清理时按旧索引一并删除。
    final legacyIndexes = await _readCachedIndex(
      '$_legacyCacheIndexPrefix$bookId',
    );
    for (final index in legacyIndexes) {
      await _storage.remove('$_legacyChapterPrefix$bookId#$index');
    }
    await _storage.remove('$_legacyCacheIndexPrefix$bookId');
    await _storage.remove(tocKey(bookId));
    await _storage.remove(cacheIndexKey(bookId));
    _cacheIndexMemo.remove(bookId);
    _tocMemo.remove(bookId);
    // 目录完整性记录随目录一起作废：清理后重新加载前不保留旧判定。
    _tocCompleteMemo.remove(bookId);
    _bookInfoMemo.remove(bookId);
    _bookInfoOrigin.remove(bookId);
    _bookInfoTocContext.remove(bookId);
    // 推进序号，使清理前发起的在途详情请求无法把旧结果写回；同时丢弃在途
    // 登记，让清理后的调用重新解析。
    _bookInfoStamp[bookId] = ++_bookInfoSeq;
    _bookInfoInflight.removeWhere((key, _) => key.startsWith('$bookId\u0000'));
    _chapterMemo.removeWhere(
      (key, _) => key.startsWith('$_chapterPrefix$bookId#'),
    );
  }

  // -------------------------------------------------------------------------
  // 详情与阅读形态
  // -------------------------------------------------------------------------

  /// 加载书籍详情（详情页用）。
  ///
  /// 书源未配置 `ruleBookInfo.name` 且不满足回退条件、缺少书籍地址或为演示
  /// 书籍时返回 null，由调用方用列表条目字段兜底；网络/解析失败抛出
  /// [ReaderLoadException]。
  ///
  /// 书源缺少 `ruleBookInfo.name` 但配置了 `tocUrl` 规则且调用方带有真实
  /// 书名（搜索 `name` / 书架 `title`）时，允许以该书名作为回退读取详情。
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
    final fallbackName = ref.title.trim();
    final hasTocUrlRule = (source.ruleBookInfo.tocUrl ?? '').trim().isNotEmpty;
    if ((source.ruleBookInfo.name ?? '').trim().isEmpty &&
        !replayBook &&
        !(fallbackName.isNotEmpty && hasTocUrlRule)) {
      return null;
    }
    try {
      // 与目录加载共用同一条在途请求：打开详情时两端只会发出一次请求。
      return await _sharedBookInfo(ref, source);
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

  /// 在途详情请求的主键：已有书籍 id + 来源键。
  String _bookInfoKey(ContentBookRef ref) =>
      '${ref.id}\u0000${ref.sourceUrl.trim()}';

  /// 共享在途详情请求：同一本书、同一来源键只调用一次
  /// [SourceParser.bookInfo]；成功结果按失效序号写回快照，失败不缓存，
  /// 下一次调用会重新发起。
  Future<BookInfo> _sharedBookInfo(
    ContentBookRef ref,
    BookSource source, {
    String stage = '详情',
    String field = 'ruleBookInfo.name',
  }) {
    final key = _bookInfoKey(ref);
    final pending = _bookInfoInflight[key];
    if (pending != null) {
      // 目录加载命中在途详情请求时复用同一 Future，明确记录复用事件。
      SourceOperationLog.mark(stage, code: '复用详情请求', field: field);
      return pending.future;
    }

    final stamp = _bookInfoStamp[ref.id] ?? 0;
    final inflight = _BookInfoInflight();
    _bookInfoInflight[key] = inflight;
    final future = _runSharedBookInfo(ref, source, stamp, key, inflight);
    inflight.future = future;
    return future;
  }

  Future<BookInfo> _runSharedBookInfo(
    ContentBookRef ref,
    BookSource source,
    int stamp,
    String key,
    _BookInfoInflight inflight,
  ) async {
    try {
      final fallbackName = ref.title.trim();
      final info = await _requireServices().parser.bookInfo(
        source,
        ref.bookUrl.trim(),
        // 书源缺少 name 规则时由 parser 按其自身条件决定是否采用回退书名。
        fallbackName: fallbackName.isEmpty ? null : fallbackName,
      );
      // 清除缓存会推进序号：清理前发起的请求不能把旧详情写回快照。
      if ((_bookInfoStamp[ref.id] ?? 0) == stamp) {
        _bookInfoMemo[ref.id] = info;
        _bookInfoOrigin[ref.id] = (
          sourceUrl: source.sourceKey.trim(),
          bookUrl: ref.bookUrl.trim(),
        );
        final context = _tocContextOf(ref, source);
        if (context == null) {
          _bookInfoTocContext.remove(ref.id);
        } else {
          _bookInfoTocContext[ref.id] = context;
        }
      }
      return info;
    } finally {
      // 仅移除本次登记的 Future；清理后新发起的请求不受影响。
      if (identical(_bookInfoInflight[key], inflight)) {
        _bookInfoInflight.remove(key);
      }
    }
  }

  /// 从真实 [BookInfo] 构建只读 `book` 上下文快照；没有真实详情时为 null。
  Map<String, dynamic>? _bookBridge(BookInfo? info) =>
      info == null ? null : buildJsBookBridge(book: info);

  /// 详情快照的目录上下文：书源配置（含 bookInfo / toc 规则）与目录输入。
  /// 配置无法编码时返回 null，调用方据此不复用。
  ({String sourceConfig, String tocUrl, String title})? _tocContextOf(
    ContentBookRef ref,
    BookSource source,
  ) {
    String sourceConfig;
    try {
      sourceConfig = jsonEncode(source.toJson());
    } catch (_) {
      return null;
    }
    return (
      sourceConfig: sourceConfig,
      tocUrl: ref.tocUrl.trim(),
      title: ref.title.trim(),
    );
  }

  /// 仅当已有成功详情快照，且来源键、书籍地址、书源配置与目录输入都与
  /// 当前请求一致时返回快照；否则返回 null，由调用方走原解析流程。
  BookInfo? _reusableBookInfoForToc(ContentBookRef ref, BookSource source) {
    final info = _bookInfoMemo[ref.id];
    if (info == null) return null;
    final origin = _bookInfoOrigin[ref.id];
    if (origin == null ||
        origin.sourceUrl != ref.sourceUrl.trim() ||
        origin.bookUrl != ref.bookUrl.trim()) {
      return null;
    }
    final saved = _bookInfoTocContext[ref.id];
    final current = _tocContextOf(ref, source);
    if (saved == null || current == null || saved != current) return null;
    return info;
  }

  /// 只读读取已真实解析到的书籍详情快照：不发起任何请求，也不补造数据。
  ///
  /// 仅当快照存在且其解析时的来源键与书籍地址都与 [ref] 一致时才返回，
  /// 避免同 id 不同来源/地址的书籍串用快照；未解析到或身份不一致时为 null。
  BookInfo? peekBookInfoFor(ContentBookRef ref) {
    final info = _bookInfoMemo[ref.id];
    if (info == null) return null;
    final origin = _bookInfoOrigin[ref.id];
    if (origin == null) return null;
    if (origin.sourceUrl != ref.sourceUrl.trim() ||
        origin.bookUrl != ref.bookUrl.trim()) {
      return null;
    }
    return info;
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

/// 在途详情请求的占位：保存共享 Future，并以对象身份判断是否仍是当前登记。
class _BookInfoInflight {
  late Future<BookInfo> future;
}

/// 单本书的后台预取队列：`tail` 串行化预取任务，`pending` 去重。
class _ChapterPrefetchQueue {
  Future<void> tail = Future<void>.value();

  /// 已排队/进行中的章节序号 → 登记时的队列版本（[generation]）。
  final Map<int, int> pending = <int, int>{};

  /// 队列版本：清理缓存时递增，之前的任务放弃剩余章节。
  int generation = 0;
}
