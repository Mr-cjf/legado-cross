/// 章节目录与正文的加载：演示书籍直接读内置数据；网络书籍先读本地缓存，
/// 缓存未命中才通过书源解析器请求网络并把结果写入缓存。
library;

import 'dart:async';
import 'dart:convert';

import 'package:legado_cross/core/services/source_diagnostic_context.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';
import 'package:legado_cross/core/services/source_diagnostic_store.dart';
import 'package:legado_cross/core/services/source_operation_log.dart';

import '../../../core/engine/js_reading_context.dart';
import '../../../core/legado_core.dart';
import '../../../core/models/static_source.dart';
import '../../../core/parser/body_text_normalizer.dart';
import '../../../core/parser/offline_sample.dart';
import 'demo_books.dart';
import 'reader_image_headers.dart';
import 'reader_image_service.dart';
import 'reader_image_uri.dart';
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
  ReaderContentRepository({
    required this._storage,
    this._services,
    this.imageService,
  });

  final ReaderStorage _storage;
  final AppServices? _services;

  /// 注入的应用服务（含诊断存储与书源问题待办队列）；未注入时为 null。
  AppServices? get services => _services;

  /// 图片预取使用的统一图片服务（可注入）。
  ///
  /// 为 null 时不预取图片（兼容现有测试与嵌入场景）；生产装配在 main.dart
  /// 创建 [ReaderImageService] 后通过 `controller.content.imageService` 接线。
  ReaderImageService? imageService;

  /// 整本下载运行标记（S3 接入点）：返回 true 时跳过该书的预取，把后续
  /// 章节留给下载任务，避免与下载重复抓取；未接入时保持 null。
  bool Function(String bookId)? isDownloadingBook;

  /// 后台图片预取的并发上限（低优先级任务，独立于整本下载的图片并发设置）。
  static const int imagePrefetchConcurrency = 2;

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

  /// 每本书缓存索引落盘的串行队列：避免「按章清理」与并发 `_markCachedChapter`
  /// 的读-改-写交错，把刚清掉的序号又写回索引。
  final Map<String, Future<void>> _cacheIndexWriteChain =
      <String, Future<void>>{};

  /// 在途的章节抓取：按章节缓存 key 共享同一个 Future，前台加载与后台
  /// 预取不会对同一章重复发请求；结束（成功或失败）后只移除本次登记。
  final Map<String, Future<ChapterText>> _chapterInflight =
      <String, Future<ChapterText>>{};

  /// 每本书的缓存版本号：清理缓存时递增，使清理前发起的在途抓取无法把
  /// 过期正文/索引写回缓存。
  final Map<String, int> _cacheGeneration = <String, int>{};

  /// 每章正文的缓存版本号（key 为章节缓存 key）：按章清理时只递增目标章，
  /// 使清理前发起的该章抓取无法把过期正文 / 索引 / 内存副本写回，且不影响
  /// 其它章节在途的请求与预取。
  final Map<String, int> _chapterGeneration = <String, int>{};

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
  ///
  /// [origin] 标记本次加载来源（默认 `user`；后台预取传入 `prefetch`），
  /// 仅用于实际解析器调用时写入的使用期诊断。
  Future<List<ChapterInfo>> loadTocFor(
    ContentBookRef ref, {
    String origin = SourceDiagnosticOrigins.user,
  }) async {
    final loaded = await _loadTocFor(ref, origin: origin);
    _tocCompleteMemo[ref.id] = loaded.isComplete;
    SourceOperationLog.mark('目录加载', code: '完成');
    return loaded.chapters;
  }

  Future<({List<ChapterInfo> chapters, bool isComplete})> _loadTocFor(
    ContentBookRef ref, {
    String origin = SourceDiagnosticOrigins.user,
  }) async {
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

    final loaded = await _fetchToc(ref, origin: origin);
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
    ContentBookRef ref, {
    String origin = SourceDiagnosticOrigins.user,
  }) async {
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
                origin: origin,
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
      final result = await _runParserCallWithDiagnostics<TocResult>(
        services: services,
        source: source,
        stage: SourceDiagnosticStages.toc,
        origin: origin,
        diagnosticField: 'chapterList',
        action: () => services.parser.toc(
          source,
          tocUrl,
          // 目录阶段没有章节：只透传真实已知的书籍详情快照（缺省为 null）。
          book: _bookBridge(peekBookInfoFor(ref)),
        ),
        classify: (value) {
          // 业务可读章节：过滤掉卷标题等无地址条目后再判定空结果。
          final readable = value.chapters
              .where((chapter) => chapter.url.trim().isNotEmpty)
              .length;
          final isEmpty = readable == 0;
          final complete = value.isComplete;
          return (
            isEmpty
                ? SourceDiagnosticStatus.empty
                : (complete
                      ? SourceDiagnosticStatus.success
                      : SourceDiagnosticStatus.partial),
            isEmpty
                ? _emptyDiagnosticParse(
                    field: 'chapterList',
                    isComplete: complete,
                  )
                : SourceDiagnosticParse(
                    field: 'chapterList',
                    outcome: RuleOutcome.matched.name,
                    count: readable,
                    empty: false,
                    isComplete: complete,
                  ),
          );
        },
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

    // 读盘前记版本：读盘期间若该章被清理 / 刷新（版本推进），旧读结果不得
    // 回写内存副本，避免覆盖刷新后的状态。
    final generation = _chapterGeneration[key] ?? 0;
    final cached = await _readStoredChapter(ref.id, index);
    if (cached != null) {
      if ((_chapterGeneration[key] ?? 0) == generation) {
        _chapterMemo[key] = cached;
      }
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

  Future<ChapterText> _fetchChapter(
    ContentBookRef ref,
    int index, {
    String origin = SourceDiagnosticOrigins.user,
  }) async {
    final generation = _cacheGeneration[ref.id] ?? 0;
    final chapterGeneration = _chapterGeneration[chapterKey(ref.id, index)] ?? 0;
    final services = _requireServices();
    final source = await _requireSource(ref.sourceUrl);
    _ensureConnectableSource(services, source);
    final toc = await loadTocFor(ref, origin: origin);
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
      final isImageSource = readingKindOf(source) == SourceReadingKind.image;
      final result = await _runParserCallWithDiagnostics<ContentResult>(
        services: services,
        source: source,
        stage: SourceDiagnosticStages.content,
        origin: origin,
        diagnosticField: 'content',
        action: () => services.parser.content(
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
        ),
        classify: (value) {
          // 业务空结果判定与下方正文有效判定保持一致：正文页数不代表正文
          // 有效；文字源忽略未声明 FULL 的附带块；图文流允许空章。
          final text = value.content.trim();
          final effectiveBlocks =
              (isImageSource || value.imageStyle?.mode == ContentImageMode.full)
              ? value.blocks
              : const <ContentBlock>[];
          final isEmpty = text.isEmpty && effectiveBlocks.isEmpty;
          return (
            isEmpty
                ? SourceDiagnosticStatus.empty
                : SourceDiagnosticStatus.success,
            isEmpty
                ? _emptyDiagnosticParse(field: 'content')
                : SourceDiagnosticParse(
                    field: 'content',
                    outcome: RuleOutcome.matched.name,
                    count: effectiveBlocks.isNotEmpty
                        ? effectiveBlocks.length
                        : text.length,
                    empty: false,
                    isComplete: true,
                  ),
          );
        },
      );
      final content = result.content.trim();
      final title = chapter.title;
      // 图文流来源（bookSourceType == 2）使用解析块；文字来源仅在显式声明
      // ruleContent.imageStyle=FULL（parser 已按图文块路径生成块）时保留块，
      // 其余情况忽略附带块：正文为空时按原错误路径处理，正文非空时保持纯文本，
      // 避免把文字章节误判为图文流阅读模式。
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
      // 单章清理只推进该章的版本号，不影响其它章节。
      bool stillFresh() =>
          (_cacheGeneration[ref.id] ?? 0) == generation &&
          (_chapterGeneration[chapterKey(ref.id, index)] ?? 0) ==
              chapterGeneration;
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
  Future<ChapterText> _loadChapterFromNetwork(
    ContentBookRef ref,
    int index, {
    String origin = SourceDiagnosticOrigins.user,
  }) {
    final key = chapterKey(ref.id, index);
    final pending = _chapterInflight[key];
    if (pending != null) return pending;
    late final Future<ChapterText> future;
    future = _fetchChapter(ref, index, origin: origin).whenComplete(() {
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
  /// - [imageCount] > 0 且已注入 [imageService] 时，对本次预取的章节额外
  ///   后台预取图片到可淘汰层（低优先级、fire-and-forget，失败静默跳过，
  ///   不影响正文预取与阅读）；
  /// - 不触碰界面状态；单章失败静默跳过并继续后续章节，不会向外抛出。
  ///
  /// 图片预取章数联动规则：有效图片预取章数 = min([imageCount], [count])。
  /// [imageCount] 来自 `ReaderSettings.preloadImageCount`（默认 2，0=关闭），
  /// [count] 来自 `ReaderSettings.preloadChapterCount`（默认 1，0=关闭）：
  /// 任一为 0 时不预取图片；两者默认下有效 1 章；用户把章节预取调到 ≥2 时
  /// 图片预取按 preloadImageCount=2 生效。图片预取范围是本次请求中
  /// `currentIndex` 之后的前「有效章数」章（本次真正被去重登记/已缓存的章节）。
  Future<void> prefetchAfter(
    ContentBookRef ref,
    int currentIndex, {
    required int count,
    int imageCount = 0,
  }) {
    if (count <= 0 || currentIndex < 0) return Future<void>.value();
    if (ref.isDemo) return Future<void>.value();
    if (isDownloadingBook?.call(ref.id) ?? false) return Future<void>.value();

    // 有效图片预取章数 = min(imageCount, count)：preloadChapterCount=0 或
    // preloadImageCount=0 时为 0（不预取图片）；默认（1 与 2）下有效 1 章；
    // 章节预取调到 ≥2 时按 preloadImageCount=2 生效。
    final effectiveImageCount = imageCount <= 0
        ? 0
        : (imageCount < count ? imageCount : count);
    final imageIndexes = <int>{
      for (var offset = 1; offset <= effectiveImageCount; offset++)
        currentIndex + offset,
    };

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
      (_) => _runPrefetchTask(
        ref,
        queue,
        indexes,
        generation,
        imageIndexes: imageIndexes,
      ),
    );
    queue.tail = task;
    return task;
  }

  Future<void> _runPrefetchTask(
    ContentBookRef ref,
    _ChapterPrefetchQueue queue,
    List<int> indexes,
    int generation, {
    Set<int> imageIndexes = const <int>{},
  }) async {
    try {
      for (final index in indexes) {
        try {
          // 缓存被清理后放弃本次剩余预取，避免把旧内容写回新缓存。
          if (queue.generation != generation) break;
          // 下载任务已接管这本书：剩余章节留给下载，不再重复抓取。
          if (isDownloadingBook?.call(ref.id) ?? false) break;
          final cached = await cachedChapterIndexes(ref.id);
          if (cached.contains(index)) {
            // 已缓存章节不重抓正文；开启图片预取时仍补预取该章图片。
            if (imageIndexes.contains(index)) {
              final chapter = await _cachedChapterForImages(ref, index);
              if (chapter != null) {
                _scheduleImagePrefetch(ref, queue, generation, index, chapter);
              }
            }
            continue;
          }
          final chapterKeyForIndex = chapterKey(ref.id, index);
          final chapterGeneration =
              _chapterGeneration[chapterKeyForIndex] ?? 0;
          final chapter = await _loadChapterFromPrefetch(ref, index);
          // 抓取期间缓存被清理：放弃本次剩余预取，不把过期缓存登记进索引
          // （正文写入侧已有同样的版本守卫）。
          if (queue.generation != generation) break;
          // 抓取期间该章被按章清理：不把过期结果登记进索引。
          if ((_chapterGeneration[chapterKeyForIndex] ?? 0) !=
              chapterGeneration) {
            continue;
          }
          if (chapter.content.isEmpty && !chapter.hasBlocks) continue;
          await _markCachedChapter(
            ref.id,
            index,
            stillFresh: () =>
                queue.generation == generation &&
                (_chapterGeneration[chapterKeyForIndex] ?? 0) ==
                    chapterGeneration,
          );
          // 正文预取成功后再后台预取该章图片（不阻塞正文预取返回）。
          if (imageIndexes.contains(index)) {
            _scheduleImagePrefetch(ref, queue, generation, index, chapter);
          }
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
    // 与 loadChapterFor 一致：读盘期间该章被清理 / 刷新时不回写旧内存副本。
    final generation = _chapterGeneration[key] ?? 0;
    final cached = await _readStoredChapter(ref.id, index);
    if (cached != null) {
      if ((_chapterGeneration[key] ?? 0) == generation) {
        _chapterMemo[key] = cached;
      }
      return cached;
    }
    return _loadChapterFromNetwork(
      ref,
      index,
      origin: SourceDiagnosticOrigins.prefetch,
    );
  }

  /// 已缓存章节的正文（仅内存/磁盘读取，不触发网络抓取），用于图片预取清单。
  Future<ChapterText?> _cachedChapterForImages(
    ContentBookRef ref,
    int index,
  ) async {
    final key = chapterKey(ref.id, index);
    final memo = _chapterMemo[key];
    if (memo != null && (memo.content.isNotEmpty || memo.hasBlocks)) return memo;
    return _readStoredChapter(ref.id, index);
  }

  // -------------------------------------------------------------------------
  // 后台图片预取（可淘汰层）
  // -------------------------------------------------------------------------

  /// 调度一章的图片预取：fire-and-forget，不阻塞正文预取、不向外抛出。
  void _scheduleImagePrefetch(
    ContentBookRef ref,
    _ChapterPrefetchQueue queue,
    int generation,
    int index,
    ChapterText chapter,
  ) {
    final service = imageService;
    if (service == null) return;
    if (chapter.blocks.isEmpty) return;
    unawaited(
      _prefetchChapterImages(
        ref: ref,
        queue: queue,
        generation: generation,
        index: index,
        blocks: chapter.blocks,
        service: service,
      ),
    );
  }

  /// 后台预取一章的图片到可淘汰层（低优先级、不阻塞、失败静默跳过）。
  ///
  /// - 只写 [ImageTier.evictable]，不写离线固定层；
  /// - 离线固定层已命中的图片（整本下载固定保存）跳过，阅读页会命中固定层；
  /// - 图片清单 = 章节 `blocks` 的 [ContentBlock.typeImage] 经
  ///   [cacheableImageUri]（章节 URL 与下载器一致：目录项 url，相对地址按
  ///   [ContentBookRef.bookUrl] 解析），同章内按绝对 URL 去重；
  /// - 请求头与阅读页/下载器一致：书源静态 header + 图片块 referer +
  ///   书源来源/页面来源同源判定（[buildImageRequestHeaders]）；
  /// - 每张图片取图前检查预取队列版本与整本下载互斥：清理缓存（队列版本
  ///   递增）或下载接管后立即放弃剩余图片，不把过期图片写回；
  /// - 并发上限 [imagePrefetchConcurrency]，单张失败静默跳过。
  Future<void> _prefetchChapterImages({
    required ContentBookRef ref,
    required _ChapterPrefetchQueue queue,
    required int generation,
    required int index,
    required List<ContentBlock> blocks,
    required ReaderImageService service,
  }) async {
    try {
      if (queue.generation != generation) return;
      if (isDownloadingBook?.call(ref.id) ?? false) return;
      final toc = await loadTocFor(
        ref,
        origin: SourceDiagnosticOrigins.prefetch,
      );
      if (queue.generation != generation) return;
      if (isDownloadingBook?.call(ref.id) ?? false) return;
      final chapterUrl = _imageChapterUrl(toc, index, ref.bookUrl);
      final entries = <({Uri uri, ContentBlock block})>[];
      final seen = <String>{};
      for (final block in blocks) {
        if (block.type != ContentBlock.typeImage) continue;
        final uri = cacheableImageUri(block, chapterUrl);
        if (uri == null) continue;
        if (!seen.add(uri.toString())) continue;
        entries.add((uri: uri, block: block));
      }
      if (entries.isEmpty) return;
      final bookHash = bookHashOf(ref.id);
      final source = await _loadImageSourceFor(ref);
      if (queue.generation != generation) return;
      final pageUri = Uri.tryParse(chapterUrl);
      var next = 0;
      Future<void> worker() async {
        while (true) {
          // 清理缓存或整本下载接管后立即放弃剩余图片。
          if (queue.generation != generation) return;
          if (isDownloadingBook?.call(ref.id) ?? false) return;
          if (next >= entries.length) return;
          final entry = entries[next];
          next += 1;
          try {
            // 离线固定层已命中：阅读页会命中固定层，无需重复取图。
            if (await service.offlineStore.lookup(bookHash, entry.uri) !=
                null) {
              continue;
            }
            final headers = buildImageRequestHeaders(
              targetUri: entry.uri,
              sourceHeaders: source.headers,
              blockReferer: entry.block.referer,
              sourceUri: source.uri,
              pageUri: pageUri,
            );
            await service.ensure(
              entry.uri,
              headers,
              bookHash: bookHash,
              tier: ImageTier.evictable,
            );
          } catch (_) {
            // 单张图片预取失败静默跳过，不影响其余图片与阅读。
          }
        }
      }

      await Future.wait(<Future<void>>[
        for (var i = 0; i < imagePrefetchConcurrency; i++) worker(),
      ]);
    } catch (_) {
      // 图片预取失败不影响正文预取与阅读。
    }
  }

  /// 章节页地址：目录项 url；相对地址按书籍地址解析为绝对 URL（与整本下载
  /// 的 `_chapterUrlOf` 及阅读页章节地址一致）。
  String _imageChapterUrl(
    List<ChapterInfo> toc,
    int index,
    String bookUrl,
  ) {
    final raw = index >= 0 && index < toc.length ? toc[index].url.trim() : '';
    final candidate = raw.isNotEmpty ? raw : bookUrl.trim();
    final parsed = Uri.tryParse(candidate);
    if (parsed == null) return candidate;
    if (parsed.hasScheme) return parsed.toString();
    final base = Uri.tryParse(bookUrl.trim());
    if (base != null && base.hasScheme) {
      return base.resolveUri(parsed).toString();
    }
    return candidate;
  }

  /// 读取书源静态请求头（`header` JSON）与书源地址；失败时返回空头与仅按
  /// 来源键解析出的 sourceUri（与阅读页/下载器一致的取头方式），至少保证
  /// blockReferer / pageUri 同源判定可用。
  Future<({Map<String, String> headers, Uri? uri})> _loadImageSourceFor(
    ContentBookRef ref,
  ) async {
    var headers = const <String, String>{};
    Uri? sourceUri = Uri.tryParse(ref.sourceUrl.trim());
    try {
      final source = await findSource(ref.sourceUrl);
      final raw = source?.header;
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final parsed = <String, String>{};
          decoded.forEach((key, value) {
            if (key is String && value is String) parsed[key] = value;
          });
          if (parsed.isNotEmpty) headers = parsed;
        }
      }
      final sourceBookUrl = source?.bookSourceUrl.trim() ?? '';
      final parsedUri = Uri.tryParse(sourceBookUrl);
      if (parsedUri != null && parsedUri.scheme.isNotEmpty) {
        sourceUri = parsedUri;
      }
    } catch (_) {
      // 书源读取/解析失败只影响图片请求头，不阻断图片预取。
    }
    return (headers: headers, uri: sourceUri);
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
  }) {
    // 与 clearChapterContent 的索引落盘串行化：同一本书的索引读-改-写不再
    // 交错。版本校验放在拿到串行名额之后，清理已推进版本的登记直接放弃。
    return _serializeCacheIndexWrite(bookId, () async {
      final set = await cachedChapterIndexes(bookId);
      if (stillFresh != null && !stillFresh()) return;
      if (!set.add(index)) return;
      await _storage.writeString(
        cacheIndexKey(bookId),
        jsonEncode(<String, dynamic>{'chapters': set.toList()..sort()}),
      );
    });
  }

  /// 把一本书的缓存索引读-改-写动作排进串行队列，避免并发登记与清理互相
  /// 覆盖（旧序号复活）。前一个动作失败不阻断后续动作，调用方仍收到自己
  /// 这次动作的结果。
  Future<void> _serializeCacheIndexWrite(
    String bookId,
    Future<void> Function() action,
  ) {
    final previous = _cacheIndexWriteChain[bookId] ?? Future<void>.value();
    final next = previous
        .then<void>((_) {}, onError: (Object _) {})
        .then((_) => action());
    _cacheIndexWriteChain[bookId] = next;
    return next;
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

  /// 清理某一章的正文本地缓存（对齐 Legado 的「刷新当前章」）。
  ///
  /// 只删除该章的正文缓存、缓存索引登记与内存副本，并推进该章版本号使
  /// 清理前发起的抓取无法写回；目录缓存、其它章节正文、详情快照、旧 schema
  /// 残留与内存目录都不受影响。清理后再次 [loadChapterFor] 会重新联网获取该章。
  Future<void> clearChapterContent(String bookId, int index) async {
    final key = chapterKey(bookId, index);
    // 推进该章版本并丢弃在途登记：清理前发起的抓取不能把过期正文 /
    // 索引 / 内存副本写回；新请求会重新发起网络抓取。
    _chapterGeneration[key] = (_chapterGeneration[key] ?? 0) + 1;
    _chapterInflight.remove(key);
    _chapterMemo.remove(key);
    await _storage.remove(key);
    await _serializeCacheIndexWrite(bookId, () async {
      final indexes = await cachedChapterIndexes(bookId);
      if (indexes.remove(index)) {
        await _storage.writeString(
          cacheIndexKey(bookId),
          jsonEncode(<String, dynamic>{
            'chapters': indexes.toList()..sort(),
          }),
        );
      }
    });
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
    String origin = SourceDiagnosticOrigins.user,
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
    final future = _runSharedBookInfo(
      ref,
      source,
      stamp,
      key,
      inflight,
      origin: origin,
    );
    inflight.future = future;
    return future;
  }

  Future<BookInfo> _runSharedBookInfo(
    ContentBookRef ref,
    BookSource source,
    int stamp,
    String key,
    _BookInfoInflight inflight, {
    String origin = SourceDiagnosticOrigins.user,
  }) async {
    try {
      final fallbackName = ref.title.trim();
      final services = _requireServices();
      final info = await _runParserCallWithDiagnostics<BookInfo>(
        services: services,
        source: source,
        stage: SourceDiagnosticStages.bookInfo,
        origin: origin,
        diagnosticField: 'name',
        action: () => services.parser.bookInfo(
          source,
          ref.bookUrl.trim(),
          // 书源缺少 name 规则时由 parser 按其自身条件决定是否采用回退书名。
          fallbackName: fallbackName.isEmpty ? null : fallbackName,
        ),
        classify: (value) {
          // 与解析层详情有效性口径一致：书名或目录地址任一有效即成功。
          final valid =
              value.name.trim().isNotEmpty || value.tocUrl.trim().isNotEmpty;
          return (
            valid
                ? SourceDiagnosticStatus.success
                : SourceDiagnosticStatus.empty,
            valid
                ? SourceDiagnosticParse(
                    field: 'name',
                    outcome: RuleOutcome.matched.name,
                    count: 1,
                    empty: false,
                    isComplete: true,
                  )
                : _emptyDiagnosticParse(field: 'name'),
          );
        },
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

// ---------------------------------------------------------------------------
// 使用期诊断：业务层上下文包裹与最终结果归并
// ---------------------------------------------------------------------------

/// 在诊断上下文中执行一次解析器调用，并按业务最终结果只写入一条阶段记录。
///
/// - 上下文只在 [action] 执行期间有效；HTTP 线索由当前上下文收集；
/// - parser 自身阶段埋点写入临时归并存储（不直接进全局存储），业务层按
///   [classify] 的口径（空结果 / 成功）或失败状态统一写入
///   [AppServices.diagnosticStore]，保证一次调用只有一条诊断；
/// - 任何诊断采集/记录异常都被吞掉，绝不影响解析结果与异常传播。
Future<T> _runParserCallWithDiagnostics<T>({
  required AppServices services,
  required BookSource source,
  required String stage,
  required String origin,
  required String diagnosticField,
  required Future<T> Function() action,
  required (SourceDiagnosticStatus, SourceDiagnosticParse) Function(T value)
  classify,
}) async {
  final staging = SourceDiagnosticStore();
  final context = SourceDiagnosticContext(
    store: staging,
    sourceKey: source.sourceKey,
    bookSourceUrl: source.bookSourceUrl,
    sourceRevision: sourceRepositoryRevision(services.repository),
    origin: origin,
  );
  final stopwatch = Stopwatch()..start();
  final T value;
  try {
    value = await SourceDiagnosticContext.runAsync(context, action);
  } on ParserException catch (error) {
    stopwatch.stop();
    final noMatch = error.outcome == RuleOutcome.noMatch;
    _recordParserStageDiagnostic(
      services: services,
      source: source,
      stage: stage,
      origin: origin,
      traceId: context.traceId,
      status: noMatch
          ? SourceDiagnosticStatus.empty
          : _diagnosticStatusForError(error, treatNoMatchAsEmpty: true),
      durationMs: stopwatch.elapsedMilliseconds,
      requests: _collectDiagnosticRequests(staging, context),
      parse: noMatch
          ? _emptyDiagnosticParseFromError(error, fallbackField: diagnosticField)
          : _failureDiagnosticParse(error),
    );
    rethrow;
  } catch (_) {
    stopwatch.stop();
    _recordParserStageDiagnostic(
      services: services,
      source: source,
      stage: stage,
      origin: origin,
      traceId: context.traceId,
      status: SourceDiagnosticStatus.failure,
      durationMs: stopwatch.elapsedMilliseconds,
      requests: _collectDiagnosticRequests(staging, context),
      parse: _unexpectedDiagnosticParse(),
    );
    rethrow;
  }
  stopwatch.stop();
  final (status, parse) = classify(value);
  _recordParserStageDiagnostic(
    services: services,
    source: source,
    stage: stage,
    origin: origin,
    traceId: context.traceId,
    status: status,
    durationMs: stopwatch.elapsedMilliseconds,
    requests: _collectDiagnosticRequests(staging, context),
    parse: parse,
  );
  return value;
}

/// 把一次解析器调用的最终诊断写入全局诊断存储；记录失败不影响主流程。
void _recordParserStageDiagnostic({
  required AppServices services,
  required BookSource source,
  required String stage,
  required String origin,
  required String traceId,
  required SourceDiagnosticStatus status,
  required int durationMs,
  required List<SourceDiagnosticRequest> requests,
  required SourceDiagnosticParse parse,
}) {
  try {
    final context = SourceDiagnosticContext(
      store: services.diagnosticStore,
      traceId: traceId,
      sourceKey: source.sourceKey,
      bookSourceUrl: source.bookSourceUrl,
      sourceRevision: sourceRepositoryRevision(services.repository),
      origin: origin,
    );
    context.recordStage(
      stage: stage,
      status: status,
      durationMs: durationMs,
      requests: requests,
      parse: parse,
    );
  } catch (_) {
    // 诊断采集失败不得影响业务结果。
  }
}

/// 收集一次调用期间 parser 临时记录与上下文尚存的 HTTP 线索（按发生顺序）。
List<SourceDiagnosticRequest> _collectDiagnosticRequests(
  SourceDiagnosticStore staging,
  SourceDiagnosticContext context,
) {
  final collected = <SourceDiagnosticRequest>[];
  try {
    final records = staging
        .query(limit: SourceDiagnosticStore.maxQueryLimit)
        .records;
    for (final record in records.reversed) {
      collected.addAll(record.requests);
    }
  } catch (_) {
    // 诊断线索收集失败不影响主流程。
  }
  try {
    collected.addAll(context.takeRequests());
  } catch (_) {
    // 诊断线索收集失败不影响主流程。
  }
  return collected;
}

/// 解析层字段路径（如 `ruleToc.chapterList`）只取末段短名。
String? _diagnosticFieldLeaf(String? field) {
  if (field == null) return null;
  final segments = field.split('.');
  return segments.isEmpty ? null : segments.last;
}

/// 业务空结果的解析摘要（无匹配 / 过滤后无可读内容 / 空正文）。
SourceDiagnosticParse _emptyDiagnosticParse({
  required String field,
  bool isComplete = true,
}) => SourceDiagnosticParse(
  field: field,
  outcome: RuleOutcome.noMatch.name,
  count: 0,
  empty: true,
  isComplete: isComplete,
  errorCode: 'E_EMPTY_RESULT',
  safeMessage: SourceDiagnosticSanitizer.safeMessage('E_EMPTY_RESULT'),
);

/// 由「无匹配」类解析异常构造空结果摘要（错误码优先取诊断码，回落 E_NO_MATCH）。
SourceDiagnosticParse _emptyDiagnosticParseFromError(
  ParserException error, {
  required String fallbackField,
}) {
  final diagnostic = error.diagnostic;
  final errorCode =
      SourceDiagnosticSanitizer.sanitizeErrorCode(diagnostic?.code) ??
      RuleDiagnosticCode.noMatch;
  final reasonCode = SourceDiagnosticSanitizer.sanitizeReasonCode(
    diagnostic?.reasonCode,
  );
  return SourceDiagnosticParse(
    field:
        SourceDiagnosticSanitizer.sanitizeField(
          _diagnosticFieldLeaf(error.field),
        ) ??
        fallbackField,
    outcome: RuleOutcome.noMatch.name,
    count: 0,
    empty: true,
    isComplete: true,
    errorCode: errorCode,
    reasonCode: reasonCode,
    safeMessage: SourceDiagnosticSanitizer.safeMessage(
      errorCode,
      reasonCode: reasonCode,
    ),
  );
}

/// 失败阶段的解析摘要：错误码优先取结构化诊断码，否则回落 [ParserException.kind]
/// 名称；字段、原因码与安全文案均经白名单收敛。
SourceDiagnosticParse _failureDiagnosticParse(ParserException error) {
  final diagnostic = error.diagnostic;
  // 结构化诊断码优先；无诊断码时按错误类别映射为 E_*，重试层超时
  // （kind=http + cause=TimeoutException，无 diagnostic）归为 E_TIMEOUT。
  final mappedCode = SourceDiagnosticErrorCodes.fromKind(error.kind.name);
  final fallbackCode = error.cause is TimeoutException
      ? 'E_TIMEOUT'
      : mappedCode ?? error.kind.name;
  final errorCode = SourceDiagnosticSanitizer.sanitizeErrorCode(
    diagnostic?.code ?? fallbackCode,
  );
  final reasonCode = SourceDiagnosticSanitizer.sanitizeReasonCode(
    diagnostic?.reasonCode,
  );
  return SourceDiagnosticParse(
    field: SourceDiagnosticSanitizer.sanitizeField(
      _diagnosticFieldLeaf(error.field),
    ),
    outcome: error.outcome.name,
    errorCode: errorCode,
    reasonCode: reasonCode,
    safeMessage: SourceDiagnosticSanitizer.safeMessage(
      errorCode,
      reasonCode: reasonCode,
    ),
  );
}

/// 失败状态判定：正常无匹配是否记为 empty 由调用方按业务口径决定。
SourceDiagnosticStatus _diagnosticStatusForError(
  ParserException error, {
  bool treatNoMatchAsEmpty = true,
}) {
  if (treatNoMatchAsEmpty && error.outcome == RuleOutcome.noMatch) {
    return SourceDiagnosticStatus.empty;
  }
  if (error.diagnostic?.code == RuleDiagnosticCode.cancelled) {
    return SourceDiagnosticStatus.cancelled;
  }
  return SourceDiagnosticStatus.failure;
}

/// 非 [ParserException] 意外异常的通用失败摘要（不含原始异常文本）。
SourceDiagnosticParse _unexpectedDiagnosticParse() =>
    const SourceDiagnosticParse(
      outcome: 'failure',
      empty: false,
      safeMessage: '解析失败',
    );
