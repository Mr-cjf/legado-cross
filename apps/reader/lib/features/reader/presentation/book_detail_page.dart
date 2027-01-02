import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/models/book_source.dart';
import '../../../core/models/static_source.dart';
import '../../../core/parser/offline_sample.dart';
import '../../../core/parser/parse_models.dart';
import '../../../core/parser/search_merger.dart';
import '../../../core/services/source_diagnostic_models.dart';
import '../data/reader_content_repository.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import '../data/source_import_service.dart';
import 'book_result_row.dart';
import 'book_search_page.dart'
    show SourceSearchIssue, searchBookSources, showSourceSearchIssues;
import 'reader_theme.dart';
import 'region_status.dart';
import 'shelf_components.dart' show confirmShelfBookRemoval;
import 'source_log_sheet.dart';
import 'source_diagnostics/source_diagnostic_action.dart';

/// 目录行最小高度（visual-spec 要求整行可点且高度不低于 49）。
const double _chapterRowMinHeight = 49;

/// 打开阅读器时，点选的目录条目及其序号一并传给壳层。
typedef DetailOpenBookCallback = void Function(
  BookshelfBook book, {
  int? chapterIndex,
  ChapterInfo? chapter,
});

class BookDetailPage extends StatefulWidget {
  const BookDetailPage({
    super.key,
    required this.controller,
    required this.onOpenBook,
    this.onDownload,
    this.searchBook,
    this.shelfBook,
    this.candidates = const [],
    this.importService,
    this.openSourcePicker = false,
    this.fromSearch = false,
    this.onBack,
    this.backLabel = '返回',
  }) : assert((searchBook == null) != (shelfBook == null));

  final ReaderController controller;
  final DetailOpenBookCallback onOpenBook;

  /// 整本下载入口；为 null 时不显示「下载整本」按钮（保持兼容）。
  final ValueChanged<BookshelfBook>? onDownload;
  final SearchBook? searchBook;
  final BookshelfBook? shelfBook;
  final List<SearchBook> candidates;
  final SourceImportService? importService;
  final bool openSourcePicker;

  /// 是否由搜书结果进入：为 true 时显示本次搜索实际去重后的来处数。
  final bool fromSearch;
  final VoidCallback? onBack;
  final String backLabel;

  @override
  State<BookDetailPage> createState() => _BookDetailPageState();
}

class _BookDetailPageState extends State<BookDetailPage> {
  final _sourceFocus = FocusNode(debugLabel: '详情换源');
  final _directoryFocus = FocusNode(debugLabel: '详情目录');
  final _readFocus = FocusNode(debugLabel: '详情阅读');

  /// 键为来源键（[BookSource.sourceKey]，旧书源即 bookSourceUrl）。
  final _sources = <String, SearchBook>{};

  /// 来源键到真实 bookSourceUrl 的映射，仅用于展示兜底，不显示内部键。
  final _sourceUrls = <String, String>{};
  late SearchBook _entry;
  late BookshelfBook _book;
  BookInfo? _info;
  List<ChapterInfo>? _chapters;
  Object? _infoError;
  Object? _directoryError;
  Future<void>? _directoryRequest;
  Future<void>? _infoRequest;
  int _bookRevision = 0;
  int _generation = 0;
  bool _loadingInfo = true;
  bool _loadingDirectory = true;
  bool _catalogueOpen = false;
  bool _busy = false;
  bool _searchedSources = false;
  bool _pickingSource = false;
  bool _searchingSources = false;
  List<SourceSearchIssue> _sourceSearchIssues = const [];
  int _searchOriginCount = 0;
  String? _actionError;
  String? _actionNotice;
  String? _actionLogFilter;
  SourceDiagnosticController? _infoDiagnostic;
  SourceDiagnosticController? _directoryDiagnostic;

  /// 书源操作日志：只记固定中文阶段名、结果数与错误类型，不含地址或正文。
  final _log = SourceOperationLog();

  ReaderController get _controller => widget.controller;
  ReaderContentRepository get _repository => _controller.content;
  ContentBookRef get _ref => ContentBookRef.fromShelfBook(_book);
  bool get _inShelf => _controller.isInShelf(_book.id);

  @override
  void initState() {
    super.initState();
    _initBook();
    final services = _repository.services;
    if (services != null) {
      _infoDiagnostic = SourceDiagnosticController(
        diagnosticStore: services.diagnosticStore,
        issueQueue: services.sourceIssueQueue,
        stage: SourceDiagnosticStages.bookInfo,
      );
      _directoryDiagnostic = SourceDiagnosticController(
        diagnosticStore: services.diagnosticStore,
        issueQueue: services.sourceIssueQueue,
        stage: SourceDiagnosticStages.toc,
      );
    }
    _controller.addListener(_syncCurrentBook);
    if (widget.openSourcePicker) _scheduleSourcePicker();
  }

  @override
  void didUpdateWidget(covariant BookDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controllerChanged = oldWidget.controller != widget.controller;
    if (controllerChanged) {
      oldWidget.controller.removeListener(_syncCurrentBook);
      _controller.addListener(_syncCurrentBook);
    }
    if (controllerChanged ||
        oldWidget.shelfBook?.id != widget.shelfBook?.id ||
        oldWidget.searchBook?.origin != widget.searchBook?.origin ||
        oldWidget.searchBook?.bookUrl != widget.searchBook?.bookUrl ||
        oldWidget.fromSearch != widget.fromSearch) {
      _initBook();
      if (widget.openSourcePicker) _scheduleSourcePicker();
    } else if (!oldWidget.openSourcePicker && widget.openSourcePicker) {
      _scheduleSourcePicker();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_syncCurrentBook);
    _sourceFocus.dispose();
    _directoryFocus.dispose();
    _readFocus.dispose();
    _log.dispose();
    _infoDiagnostic?.dispose();
    _directoryDiagnostic?.dispose();
    super.dispose();
  }

  void _scheduleSourcePicker() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
        unawaited(_chooseSource());
      }
    });
  }

  /// 来源键按 trim 后比较；书架/搜索条目原始字段保持原样不改写。
  static String _sourceKey(String sourceUrl) => sourceUrl.trim();

  void _initBook() {
    _bookRevision++;
    final shelfBook = widget.shelfBook;
    final searchBook = widget.searchBook;
    _sources.clear();
    final searchOrigins = <String>{};
    for (final candidate in [?searchBook, ...widget.candidates]) {
      final origin = _sourceKey(candidate.origin);
      if (origin.isNotEmpty && candidate.bookUrl.trim().isNotEmpty) {
        _sources.putIfAbsent(origin, () => candidate);
        searchOrigins.add(origin);
      }
    }
    // 只统计进入详情时本次搜索的去重来处，不随后续补充来源或自动查找变化。
    _searchOriginCount = widget.fromSearch ? searchOrigins.length : 0;
    if (shelfBook != null) {
      _book =
          _controller.findBook(shelfBook.id) ??
          (_controller.isTrialBook(shelfBook.id)
              ? _controller.trialSession!.book
              : shelfBook);
    } else {
      final initial = _bookFromSearch(searchBook!);
      _book =
          _matchingShelfBook(initial) ??
          (_controller.isTrialBook(initial.id)
              ? _controller.trialSession!.book
              : initial);
      if (_book.id == initial.id &&
          !_inShelf &&
          !_controller.isTrialBook(_book.id)) {
        for (final candidate in _sources.values) {
          final saved = _matchingShelfBook(_bookFromSearch(candidate));
          if (saved != null) {
            _book = saved;
            break;
          }
        }
      }
    }
    _entry = _entryFor(_book);
    if (_book.isNetwork) _sources[_sourceKey(_book.sourceUrl)] = _entry;
    _catalogueOpen = false;
    _busy = false;
    _pickingSource = false;
    _searchingSources = false;
    _searchedSources = false;
    _reload();
  }

  BookshelfBook _bookFromSearch(SearchBook entry) {
    final ref = ContentBookRef.fromSearchBook(entry);
    return BookshelfBook(
      id: ref.id,
      title: entry.name,
      author: entry.author,
      intro: entry.intro,
      origin: BookOrigin.network,
      sourceUrl: ref.sourceUrl,
      sourceName: entry.originName,
      bookUrl: ref.bookUrl,
    );
  }

  BookshelfBook? _matchingShelfBook(BookshelfBook candidate) {
    for (final saved in _controller.books) {
      if (saved.id == candidate.id ||
          (saved.isNetwork &&
              candidate.isNetwork &&
              candidate.sourceUrl.isNotEmpty &&
              candidate.bookUrl.isNotEmpty &&
              saved.sourceUrl.trim() == candidate.sourceUrl &&
              saved.bookUrl.trim() == candidate.bookUrl)) {
        return saved;
      }
    }
    return null;
  }

  SearchBook _entryFor(BookshelfBook book) {
    final known = _sources[_sourceKey(book.sourceUrl)];
    if (known != null && known.bookUrl.trim() == book.bookUrl.trim()) {
      return known;
    }
    return SearchBook(
      name: book.title,
      author: book.author,
      intro: book.intro,
      bookUrl: book.bookUrl,
      origin: book.sourceUrl,
      originName: book.sourceName,
    );
  }

  void _syncCurrentBook() {
    if (_busy || !mounted) return;
    final active =
        _controller.findBook(_book.id) ??
        (_controller.isTrialBook(_book.id)
            ? _controller.trialSession!.book
            : null);
    if (active == null || identical(active, _book)) return;
    final changedSource =
        _sourceKey(active.sourceUrl) != _sourceKey(_book.sourceUrl) ||
        active.bookUrl != _book.bookUrl ||
        active.tocUrl != _book.tocUrl;
    setState(() {
      _book = active;
      if (changedSource) {
        _entry = _entryFor(active);
        _sources[_sourceKey(active.sourceUrl)] = _entry;
        _reload();
      }
    });
  }

  void _reload() {
    final generation = ++_generation;
    final ref = _ref;
    _info = null;
    _chapters = null;
    _infoError = null;
    _directoryError = null;
    _actionError = null;
    _actionNotice = null;
    _actionLogFilter = null;
    _sourceSearchIssues = const [];
    _loadingInfo = true;
    _loadingDirectory = true;
    _infoRequest = _loadInfo(ref, generation);
    _directoryRequest = _loadDirectory(ref, generation);
  }

  /// 手动下拉刷新：先清掉这本书的全部本地缓存（目录、正文与详情快照，
  /// 同时让在途请求失效），再重拉详情与目录。返回的 Future 在两次加载
  /// 都结束后完成，供 [RefreshIndicator] 收起指示器。
  Future<void> _refresh() async {
    if (_busy || _pickingSource) return;
    final bookId = _book.id;
    // 推进序号让在途请求作废：清理前发出的请求不会把旧目录/详情写回本页。
    final generation = ++_generation;
    await _repository.clearBookCache(bookId);
    if (!mounted || generation != _generation) return;
    setState(_reload);
    await Future.wait(<Future<void>>[?_infoRequest, ?_directoryRequest]);
  }

  Future<void> _loadInfo(ContentBookRef ref, int generation) async {
    BookInfo? info;
    String? sourceName;
    Object? error;
    try {
      info = await _log.run('详情加载', () async {
        try {
          return await _repository.loadBookInfoFor(ref);
        } catch (failure) {
          _log.note('详情', error: failure);
          rethrow;
        }
      });
    } catch (failure) {
      error = failure;
    }
    if (ref.sourceUrl.isNotEmpty) {
      try {
        final source = await _repository.findSource(ref.sourceUrl);
        if (source != null) {
          sourceName = source.bookSourceName.trim();
          final key = _sourceKey(source.sourceKey);
          final url = source.bookSourceUrl.trim();
          if (key.isNotEmpty && url.isNotEmpty) _sourceUrls[key] = url;
        }
      } catch (_) {
        // 书源名查找失败时沿用条目快照。
      }
    }
    if (!mounted || generation != _generation) return;
    setState(() {
      _info = info;
      if (sourceName != null &&
          sourceName.isNotEmpty &&
          _book.sourceName != sourceName) {
        _book = _book.copyWith(sourceName: sourceName);
      }
      _infoError = error;
      _loadingInfo = false;
    });
  }

  Future<void> _loadDirectory(ContentBookRef ref, int generation) async {
    try {
      final chapters = await _log.run('目录加载', () async {
        try {
          final loaded = await _repository.loadTocFor(ref);
          _log.note('目录', count: loaded.length);
          return loaded;
        } catch (failure) {
          _log.note('目录', error: failure);
          rethrow;
        }
      });
      if (!mounted || generation != _generation) return;
      setState(() {
        _chapters = chapters;
        _directoryError = null;
        _loadingDirectory = false;
        _syncInfoForDirectory();
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _directoryError = error;
        _loadingDirectory = false;
      });
    }
  }

  void _retryInfo() {
    setState(() {
      _loadingInfo = true;
      _infoError = null;
    });
    _infoRequest = _loadInfo(_ref, _generation);
  }

  void _retryDirectory() {
    setState(() {
      _loadingDirectory = true;
      _directoryError = null;
      _syncInfoForDirectory();
    });
    _directoryRequest = _loadDirectory(_ref, _generation);
  }

  /// 目录重试或成功时同步详情侧状态：仓库已缓存真实详情快照则直接刷新
  /// 展示并清除旧详情错误（详情与目录共享在途请求，快照来自同一次解析）；
  /// 仓库无快照且详情此前失败时联动重试详情加载。详情仍在加载中时不打断
  /// 在途请求，由其自身完成时写回状态。
  void _syncInfoForDirectory() {
    if (_loadingInfo) return;
    final peeked = _repository.peekBookInfoFor(_ref);
    if (peeked != null) {
      _info = peeked;
      _infoError = null;
      return;
    }
    if (_infoError != null) {
      _infoError = null;
      _loadingInfo = true;
      _infoRequest = _loadInfo(_ref, _generation);
    }
  }

  bool get _canChooseSource =>
      _book.isNetwork &&
      (_sources.keys.any((source) => source != _sourceKey(_book.sourceUrl)) ||
          (!_searchedSources &&
              widget.importService != null &&
              _entry.name.trim().isNotEmpty));

  Future<void> _chooseSource() async {
    if (_busy || _pickingSource || !_canChooseSource) return;
    final bookRevision = _bookRevision;
    final generation = _generation;
    final service = widget.importService;
    final willSearch =
        service != null && !_searchedSources && _sources.length <= 1;
    setState(() {
      _pickingSource = true;
      _searchingSources = willSearch;
      _actionError = null;
      _actionNotice = null;
      _actionLogFilter = null;
    });
    bool isCurrent() => mounted && generation == _generation;

    try {
      if (willSearch) {
        final sources = await _log.run(
          '换源读取',
          () => service.services.repository.getAll(),
        );
        if (!isCurrent()) return;
        for (final source in sources) {
          final key = _sourceKey(source.sourceKey);
          if (key.isNotEmpty) {
            _sourceUrls[key] = source.bookSourceUrl.trim();
          }
        }
        final alternatives = <BookSource>[];
        final unavailable = <SourceSearchIssue>[];
        for (final source in sources) {
          if (!source.enabled ||
              _sources.containsKey(_sourceKey(source.sourceKey))) {
            continue;
          }
          final reason =
              service.services.staticExternalSources &&
                  isStaticExternalSource(source)
              ? staticSourceSearchUnavailableMessage
              : sourceSearchUnavailableReason(source);
          if (reason == null) {
            alternatives.add(source);
          } else {
            unavailable.add((
              sourceName: sourceSearchDisplayName(source),
              reason: reason,
              sourceKey: source.sourceKey.trim(),
            ));
          }
        }
        final result = await _log.run('换源搜索', () async {
          try {
            final found = await searchBookSources(
              service,
              alternatives,
              _entry.name,
              isCurrent: isCurrent,
            );
            _log.note('换源', count: found.books.length);
            if (found.failedSources > 0) {
              _log.note(
                '换源失败',
                code: found.failedSources >= alternatives.length
                    ? '全部失败'
                    : '部分失败',
                count: found.failedSources,
              );
            }
            return found;
          } catch (failure) {
            _log.note('换源', error: failure);
            rethrow;
          }
        });
        if (!isCurrent()) return;
        final sameBook = mergeSearchResults([_entry, ...result.books])
            .firstWhere((group) => group.entries.contains(_entry));
        _searchedSources = result.failedSources == 0;
        for (final candidate in sameBook.entries) {
          final origin = _sourceKey(candidate.origin);
          if (origin.isNotEmpty && candidate.bookUrl.trim().isNotEmpty) {
            _sources.putIfAbsent(origin, () => candidate);
          }
        }
        if (!isCurrent()) return;
        // 查找结束：选择面板打开后不再显示查找中的反馈。
        setState(() {
          _searchingSources = false;
          _sourceSearchIssues = [...unavailable, ...result.failures];
        });
        if (_sources.length <= 1 && result.failedSources > 0) {
          setState(() {
            _actionError = result.failedSources == alternatives.length
                ? '换源查找失败，请重试。'
                : '部分书源查找失败，请重试换源。';
            _actionLogFilter = '换源';
          });
          return;
        }
      }
      if (_sources.length <= 1) {
        setState(() => _actionError = '暂未找到其他可用书源。');
        return;
      }
      final selected = await _showSources();
      if (isCurrent() && selected != null) await _switchSource(selected);
    } catch (_) {
      if (isCurrent()) {
        setState(() {
          _searchingSources = false;
          _actionError = '书源加载失败，请重试换源。';
          _actionLogFilter = '换源';
        });
      }
    } finally {
      if (mounted && bookRevision == _bookRevision) {
        setState(() {
          _pickingSource = false;
          _searchingSources = false;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              bookRevision == _bookRevision &&
              !_pickingSource &&
              _sourceFocus.context?.mounted == true &&
              _sourceFocus.canRequestFocus &&
              (ModalRoute.of(context)?.isCurrent ?? true)) {
            _sourceFocus.requestFocus();
          }
        });
      }
    }
  }

  Widget _sourceSearchDetails(BuildContext context) => TextButton(
    onPressed: () => showSourceSearchIssues(
      context,
      _sourceSearchIssues,
      log: _log,
      logFilter: '换源',
      diagnosticStore: _repository.services?.diagnosticStore,
      issueQueue: _repository.services?.sourceIssueQueue,
    ),
    child: const Text('查看明细'),
  );

  Future<SearchBook?> _showSources() {
    final currentSource = _sourceKey(_book.sourceUrl);
    Widget choices(BuildContext context) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final MapEntry(key: sourceUrl, value: entry) in _sources.entries)
          ListTile(
            key: ValueKey(('detail-source', sourceUrl)),
            title: Text(_sourceLabel(entry.originName, sourceUrl)),
            subtitle: sourceUrl == currentSource ? const Text('当前来源') : null,
            selected: sourceUrl == currentSource,
            enabled: sourceUrl != currentSource,
            minTileHeight: kModuMinTapTarget,
            onTap: sourceUrl == currentSource
                ? null
                : () => Navigator.pop(context, entry),
          ),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_sourceSearchIssues.isNotEmpty) _sourceSearchDetails(context),
            // 只读取同一实例的既有脱敏记录，不重新搜索、不新建日志。
            SourceLogButton(log: _log, filter: '换源'),
          ],
        ),
      ],
    );
    if (MediaQuery.sizeOf(context).width < 600) {
      return showModalBottomSheet<SearchBook>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (context) => SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.88,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(child: Text('选择书源')),
                      IconButton(
                        tooltip: '关闭',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                  choices(context),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return showDialog<SearchBook>(
      context: context,
      animationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (context) => AlertDialog(
        title: const Text('选择书源'),
        scrollable: true,
        content: SizedBox(width: 360, child: choices(context)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<void> _switchSource(SearchBook candidate) async {
    final controller = _controller;
    final current = _book;
    final generation = _generation;
    setState(() {
      _busy = true;
      _actionNotice = null;
    });
    try {
      // 在架/试读换源沿用书籍 id，先等待旧目录写入，再由控制器清除缓存。
      await _directoryRequest;
      if (!mounted || generation != _generation) return;
      final next = _bookFromSearch(candidate);
      final keepsProgress = _inShelf || controller.isTrialBook(current.id);
      final hadProgress =
          controller.progressFor(current) != null ||
          controller.isTrialBook(current.id);
      var sourceChanged = true;
      if (keepsProgress) {
        final result = await controller.switchSource(
          current.id,
          sourceUrl: next.sourceUrl,
          sourceName: next.sourceName,
          bookUrl: next.bookUrl,
        );
        if (!mounted || generation != _generation) return;
        if (result.status == SwitchSourceStatus.conflict ||
            result.book == null) {
          setState(
            () => _actionError = result.status == SwitchSourceStatus.conflict
                ? '书架上已有这个来源的书籍。'
                : '这本书已移出书架，请重新打开详情。',
          );
          return;
        }
        sourceChanged = result.status != SwitchSourceStatus.unchanged;
        _book = result.book!;
      } else {
        _book = _matchingShelfBook(next) ?? next;
      }
      _entry = candidate;
      setState(() {
        _busy = false;
        _reload();
        if (sourceChanged) {
          final name = _firstText(
            _book.sourceName,
            _entry.originName,
            sourceFallbackLabel(
              _sourceUrls[_book.sourceUrl.trim()],
              _book.sourceUrl,
            ),
          );
          _actionNotice = keepsProgress && hadProgress
              ? '已换到$name，阅读进度已保留。'
              : '已换到$name。';
        }
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _actionError = '换源失败，请重试。');
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  BookshelfBook get _bookForShelf => _book.copyWith(
    title: _firstText(_info?.name, _entry.name, _book.title),
    author: _firstText(_info?.author, _entry.author, _book.author),
    intro: _firstText(_info?.intro, _entry.intro, _book.intro),
    sourceName: _book.isDemo ? '' : _sourceName,
    tocUrl: _firstText(_info?.tocUrl, _book.tocUrl),
  );

  Future<void> _addToShelf() async {
    if (_busy || _pickingSource || _inShelf) return;
    final generation = _generation;
    setState(() {
      _busy = true;
      _actionError = null;
      _actionNotice = null;
      _actionLogFilter = null;
    });
    try {
      if (await _isOfflineReplayBook()) {
        if (!mounted || generation != _generation) return;
        setState(() => _actionNotice = '离线回放样本暂不支持加入书架，仍可阅读。');
        return;
      }
      final result = await _controller.commitAddToShelf(book: _bookForShelf);
      if (!mounted || generation != _generation) return;
      if (result.book != null) setState(() => _book = result.book!);
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _actionError = '加入书架失败，请重试。');
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  /// 本地回放样本（如图库漫画 04）不支持加入书架，仅允许阅读。
  ///
  /// 只按 [OfflineSample.tryParse] 的结构化标记与 [OfflineSample.containsPath]
  /// 判定的回放路径识别，不依赖书源注释、站名或域名。
  Future<bool> _isOfflineReplayBook() async {
    final sourceUrl = _book.sourceUrl.trim();
    if (sourceUrl.isEmpty) return false;
    final source = await _repository.findSource(sourceUrl);
    final sample = source == null ? null : OfflineSample.tryParse(source);
    if (sample == null) return false;
    return sample.containsPath(_book.bookUrl) ||
        sample.containsPath(_book.tocUrl);
  }

  Future<void> _removeFromShelf() async {
    if (_busy || _pickingSource || !_inShelf) return;
    final generation = _generation;
    final book = _book;
    if (!await confirmShelfBookRemoval(context, book) ||
        !mounted ||
        generation != _generation) {
      return;
    }

    final controller = _controller;
    setState(() {
      _busy = true;
      _actionError = null;
      _actionNotice = null;
      _actionLogFilter = null;
    });
    try {
      // 目录请求完成后再移除，避免删除缓存后旧请求又写回目录。
      await _directoryRequest;
      if (!mounted || generation != _generation) return;
      await controller.removeBook(book.id);
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _actionError = '移除失败，请重试。');
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _openBook([int? chapterIndex]) async {
    final chapters = _chapters;
    if (_busy || _pickingSource || chapters == null || chapters.isEmpty) return;
    final controller = _controller;
    final generation = _generation;
    var target = controller.findBook(_book.id) ?? _bookForShelf;
    setState(() {
      _busy = true;
      _actionError = null;
      _actionNotice = null;
      _actionLogFilter = null;
    });
    try {
      await _log.run('打开阅读', () async {
        try {
          if (!_inShelf) {
            final trial = controller.startTrial(
              target,
              chapterIndex: chapterIndex,
              chapterCount: chapters.length,
            );
            if (trial != null) target = trial.book;
          } else if (chapterIndex != null) {
            await controller.saveProgress(
              ReadingProgress(
                bookId: target.id,
                chapterIndex: chapterIndex,
                chapterCount: chapters.length,
                updatedAt: DateTime.now(),
              ),
              immediate: true,
            );
          }
          if (!mounted || generation != _generation) return;
          widget.onOpenBook(
            target,
            chapterIndex: chapterIndex,
            chapter: chapterIndex == null ? null : chapters[chapterIndex],
          );
        } catch (failure) {
          _log.note('打开阅读', error: failure);
          rethrow;
        }
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _actionError = '打开阅读失败，请重试。';
          _actionLogFilter = '打开阅读';
        });
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  /// 打开整本下载面板：优先传入书架上最新的书籍快照（含目录地址与来源名称），
  /// 未入架时用详情页当前拼装的书目信息。
  void _downloadBook() {
    if (_busy || _pickingSource) return;
    widget.onDownload?.call(_controller.findBook(_book.id) ?? _bookForShelf);
  }

  static String _firstText(String? first, [String? second, String? third]) {
    for (final text in [first, second, third]) {
      if (text != null && text.trim().isNotEmpty) return text.trim();
    }
    return '';
  }

  /// 展示书源：名称优先；缺失时仅真实 bookSourceUrl 可辨认才展示网址，
  /// 内部来源键缺失对应书源时展示缺源文案。
  String _sourceLabel(String? name, String key) =>
      _firstText(name, sourceFallbackLabel(_sourceUrls[key.trim()], key));

  String get _sourceName => _book.isDemo
      ? '本地演示'
      : _firstText(
          _book.sourceName,
          _entry.originName,
          sourceFallbackLabel(
            _sourceUrls[_book.sourceUrl.trim()],
            _book.sourceUrl,
          ),
        );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final palette = ModuPalette.of(context);
    final viewport = MediaQuery.sizeOf(context);
    final compact = viewport.width < 600;
    final horizontal = compact ? (viewport.width < 360 ? 16.0 : 20.0) : 30.0;
    final back =
        widget.onBack ??
        (Navigator.canPop(context) ? () => Navigator.maybePop(context) : null);
    return Scaffold(
      backgroundColor: palette.paper,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontal),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: viewport.height <= 560 ? 64 : 72,
                    ),
                    child: Row(
                      children: [
                        if (back != null)
                          IconButton(
                            tooltip: widget.backLabel,
                            constraints: const BoxConstraints(
                              minWidth: kModuMinTapTarget,
                              minHeight: kModuMinTapTarget,
                            ),
                            onPressed: back,
                            icon: const Icon(Icons.arrow_back_rounded),
                          ),
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              '书籍详情',
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                          ),
                        ),
                        SourceLogButton(log: _log, compact: true),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _refresh,
                    child: ListView(
                      // 内容不足一屏时也能下拉：刷新入口不依赖是否可滚动。
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.fromLTRB(
                        horizontal,
                        0,
                        horizontal,
                        24,
                      ),
                      children: _buildInfo(context, viewport),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 12),
                  child: _buildActions(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildInfo(BuildContext context, Size viewport) {
    final book = SearchBook(
      name: _firstText(_info?.name, _entry.name, _book.title),
      author: _firstText(_info?.author, _entry.author, _book.author),
      bookUrl: _book.bookUrl,
      kind: _firstText(_info?.kind, _entry.kind),
      coverUrl: _firstText(_info?.coverUrl, _entry.coverUrl),
    );
    final palette = ModuPalette.of(context);
    final overview = _firstText(_info?.intro, _entry.intro, _book.intro);
    final infoRetry = _canRetry(_infoError);
    final infoDiagnostic = _infoDiagnostic;
    infoDiagnostic?.configure(
      sourceRef: _book.sourceUrl,
      sourceName: _sourceName,
      title: _sourceName,
      url: _ref.bookUrl,
    );
    final directoryRetry = _canRetry(_directoryError);
    final directoryDiagnostic = _directoryDiagnostic;
    directoryDiagnostic?.configure(
      sourceRef: _book.sourceUrl,
      sourceName: _sourceName,
      title: _sourceName,
      url: _book.tocUrl.trim().isNotEmpty ? _book.tocUrl : _book.bookUrl,
    );

    return [
      BookResultRow(
        book: book,
        layout: BookResultLayout.detail,
        inShelf: _inShelf,
        statusLabel: _firstText(_info?.status),
      ),
      RegionStatus(
        kind: _loadingInfo
            ? RegionStatusKind.loading
            : _infoError != null
            ? RegionStatusKind.error
            : RegionStatusKind.idle,
        showSpinner: false,
        message: _loadingInfo ? '正在加载书籍信息…' : '书籍信息加载失败',
        description: _loadError(_infoError),
        onAction: infoRetry ? _retryInfo : null,
        secondaryAction: infoRetry && infoDiagnostic != null
            ? SourceDiagnosticButton(controller: infoDiagnostic)
            : null,
        actionNotice: infoRetry && infoDiagnostic != null
            ? SourceDiagnosticNotice(controller: infoDiagnostic)
            : null,
        fallbackFocusNode: _readFocus,
      ),
      if (_infoError != null) _logLink('详情'),
      Semantics(header: true, child: const Text('书籍信息')),
      const SizedBox(height: 8),
      _field(context, '作者', book.author),
      _field(context, '状态', _firstText(_info?.status)),
      _field(
        context,
        '来源',
        _sourceName,
        action: TextButton(
          focusNode: _sourceFocus,
          onPressed: _canChooseSource && !_busy && !_pickingSource
              ? _chooseSource
              : null,
          child: Text(_searchingSources ? '查找书源中…' : '换源'),
        ),
      ),
      _field(context, '最新', _firstText(_info?.lastChapter, _entry.lastChapter)),
      _field(context, '分组', '未分组'),
      _field(
        context,
        '目录',
        _chapters == null ? '' : '${_chapters!.length} 章',
        action: TextButton(
          focusNode: _directoryFocus,
          onPressed: _chapters?.isNotEmpty == true
              ? () => setState(() => _catalogueOpen = !_catalogueOpen)
              : null,
          child: Text(_catalogueOpen ? '收起目录' : '查看目录'),
        ),
      ),
      RegionStatus(
        kind: _loadingDirectory
            ? RegionStatusKind.loading
            : _directoryError != null
            ? RegionStatusKind.error
            : _chapters?.isEmpty == true
            ? RegionStatusKind.empty
            : RegionStatusKind.idle,
        message: _loadingDirectory
            ? '正在加载目录…'
            : _directoryError != null
            ? '目录加载失败'
            : '暂无可读章节',
        description: _loadError(_directoryError),
        onAction: directoryRetry ? _retryDirectory : null,
        secondaryAction:
            _directoryError != null &&
                directoryRetry &&
                directoryDiagnostic != null
            ? SourceDiagnosticButton(controller: directoryDiagnostic)
            : null,
        actionNotice:
            _directoryError != null &&
                directoryRetry &&
                directoryDiagnostic != null
            ? SourceDiagnosticNotice(controller: directoryDiagnostic)
            : null,
        showSpinner: false,
        returnFocusNode: _directoryFocus,
        fallbackFocusNode: _sourceFocus,
        child: _catalogueOpen && _chapters?.isNotEmpty == true
            ? _buildChapters(viewport)
            : null,
      ),
      // 目录可能复用详情请求，实际错误记在「详情加载」；失败时直接展示本页
      // 全部记录（含详情加载与目录加载），空目录仍按目录阶段筛选。
      if (_directoryError != null)
        _logLink(null, const ValueKey('directory-log-action'))
      else if (!_loadingDirectory && _chapters?.isEmpty == true)
        _logLink('目录', const ValueKey('directory-log-action')),
      if (book.kind.isNotEmpty) _field(context, '分类', book.kind),
      if (_firstText(_info?.wordCount, _entry.wordCount).isNotEmpty)
        _field(context, '字数', _firstText(_info?.wordCount, _entry.wordCount)),
      if (_firstText(_info?.updateTime, _entry.updateTime).isNotEmpty)
        _field(context, '更新', _firstText(_info?.updateTime, _entry.updateTime)),
      if (_searchOriginCount > 0) ...[
        const SizedBox(height: 12),
        Text(
          '本次找到 $_searchOriginCount 个来处。',
          style: TextStyle(color: palette.muted),
        ),
      ],
      const SizedBox(height: 18),
      Semantics(header: true, child: const Text('简介')),
      const SizedBox(height: 8),
      SelectableText(
        overview.isEmpty ? '暂无简介' : overview,
        style: TextStyle(color: palette.muted, height: 1.65),
      ),
    ];
  }

  Widget _field(
    BuildContext context,
    String label,
    String value, {
    Widget? action,
  }) {
    final palette = ModuPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: palette.line)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kModuMinTapTarget),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                label: value.isEmpty ? label : '$label，$value',
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          style: TextStyle(color: palette.muted),
                        ),
                      ),
                      if (value.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Expanded(flex: 3, child: Text(value)),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }

  static String? _loadError(Object? error) => switch (error) {
    ReaderLoadException(:final message) => message,
    _ => null,
  };

  static bool _canRetry(Object? error) =>
      error != null && (error is! ReaderLoadException || error.canRetry);

  Widget _buildChapters(Size viewport) {
    final chapters = _chapters!;
    final currentIndex = _controller.progressFor(_book)?.chapterIndex;
    final height = viewport.width < 600 ? viewport.height * 0.27 : 235.0;
    return SizedBox(
      height: math.min(height, chapters.length * 52.0),
      child: ListView.builder(
        key: ValueKey(('detail-chapters', _book.sourceUrl)),
        padding: EdgeInsets.zero,
        primary: false,
        itemCount: chapters.length,
        itemBuilder: (context, index) {
          final chapter = chapters[index];
          final selected = currentIndex == index;
          final palette = ModuPalette.of(context);
          return Semantics(
            key: ValueKey((chapter.url, index)),
            selected: selected,
            child: SizedBox(
              width: double.infinity,
              child: TextButton(
                style: TextButton.styleFrom(
                  alignment: AlignmentDirectional.centerStart,
                  minimumSize: const Size.fromHeight(_chapterRowMinHeight),
                  backgroundColor: selected ? palette.greenSoft : null,
                ),
                onPressed: _busy || _pickingSource
                    ? null
                    : () => _openBook(index),
                child: Text(chapter.title),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 失败与空态旁的日志入口：可见文字按钮，按阶段过滤（缺省展示本页全部），
  /// 位于重试下方不覆盖重试。
  Widget _logLink([String? filter, Key? key]) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: SourceLogButton(key: key, log: _log, filter: filter),
  );

  Widget _buildActions() {
    final progress = _controller.progressFor(_book);
    final started = progress?.hasStarted == true;
    // 未入架入口：进度已开始且未完成才显示“继续阅读”，点击仍是内存试读。
    final unfinished = started && progress?.isFinished != true;
    final locked = _busy || _pickingSource;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_actionNotice != null)
          Semantics(liveRegion: true, child: Text(_actionNotice!)),
        if (_actionError != null) ...[
          Semantics(liveRegion: true, child: Text(_actionError!)),
          if (_actionLogFilter != null) _logLink(_actionLogFilter!),
        ],
        if (!_pickingSource && _sourceSearchIssues.isNotEmpty) ...[
          if (_sourceSearchIssues.length == 1)
            Text(
              '${_sourceSearchIssues.single.sourceName}：'
              '${_sourceSearchIssues.single.reason}',
            ),
          _sourceSearchDetails(context),
        ],
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.center,
          children: [
            if (_inShelf) ...[
              const OutlinedButton(onPressed: null, child: Text('已在书架')),
              OutlinedButton(
                onPressed: locked ? null : _removeFromShelf,
                child: const Text('移出书架'),
              ),
            ] else
              OutlinedButton(
                onPressed: locked ? null : _addToShelf,
                child: const Text('放入书架'),
              ),
            if (widget.onDownload != null)
              OutlinedButton.icon(
                key: const ValueKey<String>('book-detail-download'),
                onPressed: locked ? null : _downloadBook,
                icon: const Icon(Icons.download_rounded, size: 18),
                label: const Text('下载整本'),
              ),
            FilledButton(
              focusNode: _readFocus,
              onPressed: locked || _chapters?.isNotEmpty != true
                  ? null
                  : _openBook,
              child: Text(
                _inShelf
                    ? (started ? '继续阅读' : '开始阅读')
                    : (unfinished ? '继续阅读' : '阅读'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
