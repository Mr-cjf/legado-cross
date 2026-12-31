import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/book_source.dart';
import '../../../core/models/static_source.dart';
import '../../../core/parser/parse_models.dart';
import '../../../core/parser/search_merger.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import '../data/source_import_service.dart';
import 'book_result_row.dart';
import 'reader_theme.dart';
import 'region_status.dart';
import 'shelf_components.dart' show splitBookSourceGroups;
import 'source_log_sheet.dart';

typedef SourceSearchIssue = ({String sourceName, String reason});

class SourceSearchResults {
  const SourceSearchResults(this.books, this.failures);

  final List<SearchBook> books;
  final List<SourceSearchIssue> failures;

  int get failedSources => failures.length;
}

/// 同一次查询按书源顺序收集结果，供搜书和详情的候选来源查询共用。
Future<SourceSearchResults> searchBookSources(
  SourceImportService service,
  List<BookSource> sources,
  String keyword, {
  required bool Function() isCurrent,
}) async {
  final queue = service.services.staticExternalSources
      ? sources.where((source) => !isStaticExternalSource(source)).toList()
      : sources;
  final results = List<List<SearchBook>?>.filled(queue.length, null);
  final failures = List<SourceSearchIssue?>.filled(queue.length, null);
  var next = 0;

  Future<void> runWorker() async {
    while (isCurrent() && next < queue.length) {
      final index = next++;
      final source = queue[index];
      final unavailable = sourceSearchUnavailableReason(source);
      if (unavailable != null) {
        SourceOperationLog.mark(
          '搜索失败',
          code: '未发送',
          field: sourceSearchDisplayName(source),
          detail: '${sourceSearchDisplayName(source)}：$unavailable',
        );
        failures[index] = (
          sourceName: sourceSearchDisplayName(source),
          reason: unavailable,
        );
        continue;
      }
      try {
        results[index] = await service.search(source, keyword);
      } catch (error, stack) {
        final reason = sourceSearchFailureMessage(error);
        final name = sourceSearchDisplayName(source);
        SourceOperationLog.mark(
          '搜索失败',
          code: reason == null ? '无结果' : '失败',
          field: name,
          error: error,
          detail: SourceOperationLog.describeError(
            error,
            prefix: '$name ${reason == null ? '无匹配' : '出错'}',
          ),
          stack: stack.toString(),
        );
        if (reason != null) {
          failures[index] = (sourceName: name, reason: reason);
        }
      }
    }
  }

  const maxConcurrentSources = 4;
  await Future.wait<void>([
    for (var i = 0; i < queue.length && i < maxConcurrentSources; i++)
      runWorker(),
  ]);
  return SourceSearchResults(
    results.nonNulls.expand((books) => books).toList(),
    failures.nonNulls.toList(),
  );
}

Future<void> showSourceSearchIssues(
  BuildContext context,
  List<SourceSearchIssue> issues, {
  SourceOperationLog? log,
  String? logFilter,
}) => showDialog<void>(
  context: context,
  animationStyle: MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : null,
  builder: (context) => AlertDialog(
    title: const Text('书源搜索明细'),
    scrollable: true,
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final issue in issues)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(issue.sourceName),
              subtitle: Text(issue.reason),
            ),
        ],
      ),
    ),
    actions: [
      // 只读取同一实例的既有脱敏记录，不重新搜索、不新建日志。
      if (log != null) SourceLogButton(log: log, filter: logFilter),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  ),
);

/// 跨源搜书。由调用方打开详情并保留本页的查询、范围和页码。
class BookSearchPage extends StatefulWidget {
  const BookSearchPage({
    super.key,
    required this.controller,
    required this.importService,
    required this.onOpenDetail,
    this.initialQuery = '',
    this.initialSourceUrl,
    this.onOpenDiscover,
    this.onOpenSources,
    this.onBack,
    this.staticExternalSources = false,
    this.staticExternalSourcePredicate,
  });

  final ReaderController controller;
  final SourceImportService importService;
  final ValueChanged<SearchBookGroup> onOpenDetail;
  final String initialQuery;
  final String? initialSourceUrl;
  final VoidCallback? onOpenDiscover;
  final FutureOr<void> Function()? onOpenSources;
  final VoidCallback? onBack;

  /// 是否把外部静态源当作仅记录来源（页面参数或服务旗标任一启用）。
  final bool staticExternalSources;

  /// 外部静态源判定覆盖；未提供时使用共享的 [isStaticExternalSource]。
  final bool Function(BookSource source)? staticExternalSourcePredicate;

  @override
  State<BookSearchPage> createState() => _BookSearchPageState();
}

class _BookSearchPageState extends State<BookSearchPage> {
  static const _pageSize = 3;
  static const _allSources = 'all';

  final _log = SourceOperationLog();
  late final _query = TextEditingController(text: widget.initialQuery);
  final _queryFocus = FocusNode(debugLabel: '搜书关键词');
  final _submitFocus = FocusNode(debugLabel: '开始搜书');
  final _previousPageFocus = FocusNode(debugLabel: '上一页');
  final _nextPageFocus = FocusNode(debugLabel: '下一页');
  final _resultSummaryFocus = FocusNode(
    debugLabel: '搜书结果摘要',
    skipTraversal: true,
  );
  List<BookSource> _sources = const [];
  List<BookSource> _participatingSources = const [];
  List<SearchBookGroup> _groups = const [];
  List<SourceSearchIssue> _failures = const [];
  String _scope = _allSources;
  String? _submitted;
  String? _fieldError;
  int _generation = 0;
  int _page = 0;
  bool _loadingSources = true;
  bool _sourcesFailed = false;
  bool _searching = false;
  bool _scopeReset = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSources());
  }

  @override
  void didUpdateWidget(covariant BookSearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.importService != widget.importService ||
        oldWidget.initialQuery != widget.initialQuery ||
        oldWidget.initialSourceUrl != widget.initialSourceUrl) {
      _query.text = widget.initialQuery;
      _submitted = null;
      _groups = const [];
      _failures = const [];
      _fieldError = null;
      unawaited(_loadSources());
    }
  }

  @override
  void dispose() {
    _log.dispose();
    _query.dispose();
    _queryFocus.dispose();
    _submitFocus.dispose();
    _previousPageFocus.dispose();
    _nextPageFocus.dispose();
    _resultSummaryFocus.dispose();
    super.dispose();
  }

  bool get _staticExternalSourcesEnabled =>
      widget.staticExternalSources ||
      widget.importService.services.staticExternalSources;

  bool _isStaticExternalSource(BookSource source) {
    if (!_staticExternalSourcesEnabled) return false;
    final predicate = widget.staticExternalSourcePredicate;
    return predicate != null
        ? predicate(source)
        : isStaticExternalSource(source);
  }

  String? _searchUnavailableReason(BookSource source) =>
      sourceSearchUnavailableReason(
        source,
        staticExternal: _isStaticExternalSource(source),
      );

  Future<void> _loadSources({bool keepScope = false}) async {
    final generation = ++_generation;
    setState(() {
      _loadingSources = true;
      _sourcesFailed = false;
      _searching = false;
      if (!keepScope) {
        _scopeReset = false;
        final initialSource = widget.initialSourceUrl?.trim();
        _scope = initialSource == null || initialSource.isEmpty
            ? _allSources
            : 'source:$initialSource';
      }
    });
    try {
      final sources = await widget.importService.services.repository.getAll();
      if (!mounted || generation != _generation) return;
      setState(() {
        _sources = sources;
        _participatingSources = sources
            .where(
              (source) =>
                  source.enabled && _searchUnavailableReason(source) == null,
            )
            .toList();
        if (_scope != _allSources &&
            _scopedSources.isEmpty &&
            _scopeUnavailableReason == null) {
          _scope = _allSources;
          _scopeReset = true;
          _submitted = null;
          _groups = const [];
          _failures = const [];
        } else {
          _scopeReset = false;
        }
        _loadingSources = false;
      });
      final query = keepScope ? _submitted : _query.text;
      if (!_scopeReset && query != null && query.trim().isNotEmpty) {
        unawaited(_search(query));
      }
    } catch (error, stack) {
      _log.note(
        '读取书源',
        code: '失败',
        error: error,
        detail: SourceOperationLog.describeError(error),
        stack: stack.toString(),
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingSources = false;
        _sourcesFailed = true;
      });
    }
  }

  Future<void> _openSources() async {
    final open = widget.onOpenSources;
    if (open == null) return;
    try {
      await open();
      if (mounted) {
        await _loadSources(keepScope: true);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法打开书源管理，请重试。')));
      }
    }
  }

  BookSource? get _scopedSource => _scope.startsWith('source:')
      ? _sources.where((s) => s.sourceKey == _scope.substring(7)).firstOrNull
      : null;

  String? get _scopeUnavailableReason {
    final source = _scopedSource;
    return source == null ? null : _searchUnavailableReason(source);
  }

  List<BookSource> get _scopedSources => switch (_scope) {
    _allSources => _participatingSources,
    _ when _scope.startsWith('group:') =>
      _participatingSources
          .where(
            (source) =>
                splitBookSourceGroups(source.bookSourceGroup)
                    .contains(_scope.substring(6)),
          )
          .toList(),
    _ =>
      _participatingSources
          .where((source) => source.sourceKey == _scope.substring(7))
          .toList(),
  };

  List<BookSource> get _scopedSearchableSources => _scopedSources
      .where((source) => !_isStaticExternalSource(source))
      .toList();

  int get _scopedStaticExternalCount =>
      _scopedSources.where(_isStaticExternalSource).length;

  bool _isPagerFocus(FocusNode? node) =>
      node == _previousPageFocus || node == _nextPageFocus;

  void _focusResultSummaryOrQuery() {
    final summaryContext = _resultSummaryFocus.context;
    if (summaryContext != null && summaryContext.mounted) {
      _resultSummaryFocus.requestFocus();
    } else {
      _queryFocus.requestFocus();
    }
  }

  void _restoreFocusAfterPagerChange() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pagerVisible =
          _pageCount > 1 &&
          _submitted != null &&
          !_searching &&
          !_loadingSources &&
          !_sourcesFailed;
      final focused = FocusManager.instance.primaryFocus;
      final focusLost =
          focused == null ||
          focused == FocusManager.instance.rootScope ||
          _isPagerFocus(focused);
      if (!focusLost) return;
      if (!pagerVisible) {
        _focusResultSummaryOrQuery();
        return;
      }
      if (focused == _nextPageFocus && _page + 1 < _pageCount) return;
      if (focused == _previousPageFocus && _page > 0) return;
      if (_page + 1 < _pageCount) {
        _nextPageFocus.requestFocus();
      } else if (_page > 0) {
        _previousPageFocus.requestFocus();
      } else {
        _focusResultSummaryOrQuery();
      }
    });
  }

  void _changePage(int nextPage) {
    if (nextPage < 0 || nextPage >= _pageCount || nextPage == _page) return;
    final pagerFocused = _isPagerFocus(FocusManager.instance.primaryFocus);
    setState(() => _page = nextPage);
    if (pagerFocused) _restoreFocusAfterPagerChange();
  }

  Future<void> _search(String raw, {bool retry = false}) async {
    final keyword = raw.trim();
    if (keyword.isEmpty || keyword.length > 60) {
      _log.note('搜书', code: '未发送', field: keyword.isEmpty ? '关键词为空' : '关键词超长');
      setState(() {
        _fieldError = keyword.isEmpty ? '请输入书名或作者' : '请输入 60 字以内的关键词';
      });
      _queryFocus.requestFocus();
      return;
    }
    if (_loadingSources || _sourcesFailed) {
      _log.note('搜书', code: '未发送', field: _loadingSources ? '书源加载中' : '书源加载失败');
      return;
    }

    final generation = ++_generation;
    final pagerFocused = _isPagerFocus(FocusManager.instance.primaryFocus);
    final sources = _scopedSearchableSources;
    setState(() {
      _fieldError = null;
      _submitted = keyword;
      _searching = sources.isNotEmpty;
      _failures = const [];
      if (!retry) {
        _groups = const [];
        _page = 0;
      }
    });
    if (sources.isEmpty) {
      _log.note('搜书', code: '未发送', field: '没有可用书源');
      if (pagerFocused) _restoreFocusAfterPagerChange();
      return;
    }

    bool isCurrent() => mounted && generation == _generation;
    final outcome = await _log.run('搜书', () async {
      final result = await searchBookSources(
        widget.importService,
        sources,
        keyword,
        isCurrent: isCurrent,
      );
      if (!isCurrent()) {
        if (mounted) _log.note('搜书', code: '取消');
        return result;
      }
      final hasFailures = result.failures.isNotEmpty;
      _log.note(
        '搜索结果',
        code: result.books.isEmpty ? (hasFailures ? '无结果(含失败)' : '无结果') : null,
        count: result.books.length,
        detail:
            '命中 ${result.books.length} 本 / 失败 ${result.failures.length} 个书源 / 参与 ${sources.length} 个',
      );
      if (hasFailures) {
        _log.note(
          '搜索失败',
          code: result.failures.length >= sources.length ? '全部失败' : '部分失败',
          count: result.failures.length,
          detail: result.failures
              .map((failure) => '${failure.sourceName}：${failure.reason}')
              .join('；'),
        );
      }
      return result;
    });
    if (!isCurrent()) return;

    setState(() {
      _searching = false;
      _failures = outcome.failures;
      if (_failures.length < sources.length || _groups.isEmpty) {
        _groups = mergeSearchResults(outcome.books);
      }
      _page = _page.clamp(0, _pageCount - 1).toInt();
    });
    if (pagerFocused) _restoreFocusAfterPagerChange();
  }

  void _setScope(String scope) {
    if (_scope == scope) return;
    setState(() {
      _scope = scope;
      _scopeReset = false;
    });
    final submitted = _submitted;
    if (submitted != null) unawaited(_search(submitted));
  }

  void _searchAllSources() {
    final hadSubmission = _submitted != null;
    _setScope(_allSources);
    if (!hadSubmission && _query.text.trim().isNotEmpty) {
      unawaited(_search(_query.text));
    }
  }

  int get _pageCount =>
      _groups.isEmpty ? 1 : (_groups.length / _pageSize).ceil();

  bool _isOnShelf(SearchBookGroup group) => group.entries.any((entry) {
    final id = BookshelfBook.networkId(entry.origin, entry.bookUrl);
    return widget.controller.books.any(
      (book) =>
          book.id == id ||
          (book.isNetwork &&
              book.sourceUrl == entry.origin &&
              book.bookUrl == entry.bookUrl),
    );
  });

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final viewport = MediaQuery.sizeOf(context);
    final compact = viewport.width < 600;
    final short = !compact && viewport.height <= 560;
    final horizontal = compact ? (viewport.width < 360 ? 16.0 : 20.0) : 30.0;
    final back =
        widget.onBack ??
        (Navigator.canPop(context) ? () => Navigator.maybePop(context) : null);

    return Scaffold(
      backgroundColor: palette.paper,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final workspace = constraints.maxWidth;
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1416),
                child: ListView(
                  padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 40),
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: short ? 64 : (compact ? 72 : 96),
                      ),
                      child: Row(
                        children: [
                          if (back != null)
                            IconButton(
                              onPressed: back,
                              tooltip: '返回',
                              icon: const Icon(Icons.arrow_back_rounded),
                            ),
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                '搜书',
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineSmall,
                              ),
                            ),
                          ),
                          SourceLogButton(log: _log, compact: true),
                        ],
                      ),
                    ),
                    if (workspace <= 1050)
                      _buildMain(context, workspace)
                    else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: (workspace - 300)
                                .clamp(0.0, 760.0)
                                .toDouble(),
                            child: _buildMain(context, workspace),
                          ),
                          const SizedBox(width: 50),
                          Expanded(child: _buildAside(context)),
                        ],
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildAside(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        '同名、同作者的结果合并展示，打开详情即可选择书源。',
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      if (widget.onOpenDiscover != null)
        TextButton(onPressed: widget.onOpenDiscover, child: const Text('去发现')),
    ],
  );

  Widget _buildMain(BuildContext context, double workspace) {
    final palette = ModuPalette.of(context);
    final sourceCount = _scopedSources.length;
    final staticExternalCount = _scopedStaticExternalCount;
    final searchableCount = _scopedSearchableSources.length;
    final queryField = TextField(
      controller: _query,
      focusNode: _queryFocus,
      textInputAction: TextInputAction.search,
      onChanged: (_) {
        if (_fieldError != null) setState(() => _fieldError = null);
      },
      onSubmitted: _search,
      decoration: InputDecoration(
        labelText: '搜索书名或作者',
        hintText: '输入书名或作者',
        error: _fieldError == null
            ? null
            : Semantics(
                // InputDecorator 仅在平台不支持 announce 时给错误加 liveRegion，这里在支持的平台补上。
                liveRegion: MediaQuery.supportsAnnounceOf(context),
                child: Text(_fieldError!),
              ),
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: IconButton(
          key: const ValueKey('book-search-submit'),
          tooltip: '开始搜书',
          focusNode: _submitFocus,
          constraints: const BoxConstraints(
            minWidth: kModuMinTapTarget,
            minHeight: kModuMinTapTarget,
          ),
          onPressed: _loadingSources || _sourcesFailed
              ? null
              : () => _search(_query.text),
          icon: const Icon(Icons.arrow_forward_rounded),
        ),
      ),
    );
    final scopeField = _buildScope();

    return Align(
      alignment: AlignmentDirectional.topStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (workspace <= 600) ...[
              queryField,
              const SizedBox(height: 10),
              scopeField,
            ] else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 2, child: queryField),
                  const SizedBox(width: 12),
                  Expanded(child: scopeField),
                ],
              ),
            const SizedBox(height: 14),
            if (!_loadingSources && !_sourcesFailed) ...[
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '$sourceCount 个书源参与搜书'
                    '${staticExternalCount > 0 ? ' · $staticExternalCount 个外部源仅静态记录' : ''}',
                    style: TextStyle(color: palette.muted),
                  ),
                  if ((sourceCount > 0 || _scopeUnavailableReason != null) &&
                      widget.onOpenSources != null)
                    TextButton(
                      onPressed: _openSources,
                      child: const Text('调整范围'),
                    ),
                ],
              ),
              if (_scopeReset)
                Semantics(
                  liveRegion: true,
                  child: const Text('所选范围已不可用，已切换到全部参与源。'),
                ),
              const SizedBox(height: 14),
            ],
            if (_submitted != null && !_searching && !_sourcesFailed)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Focus(
                  focusNode: _resultSummaryFocus,
                  child: Semantics(
                    liveRegion: _groups.isNotEmpty && _failures.isEmpty,
                    child: Text(
                      '${_groups.length} 部作品 · '
                      '${_groups.fold<int>(0, (count, group) => count + group.sourceCount)} 个候选来源',
                    ),
                  ),
                ),
              ),
            _buildResults(workspace, searchableCount, staticExternalCount),
          ],
        ),
      ),
    );
  }

  Widget _buildScope() {
    final groups =
        _participatingSources
            .expand((source) => splitBookSourceGroups(source.bookSourceGroup))
            .toSet()
            .toList()
          ..sort();
    final labels = <String, String>{
      _allSources: '全部参与源',
      for (final group in groups) 'group:$group': '分组 · $group',
      for (final source in _sources)
        if ((source.enabled && sourceHasSearchConfiguration(source)) ||
            source == _scopedSource)
          'source:${source.sourceKey}':
              '${sourceSearchDisplayName(source)}'
              '${_searchUnavailableReason(source) == null ? '' : '（不可搜）'}',
    };
    return InputDecorator(
      decoration: const InputDecoration(labelText: '搜索范围', isDense: true),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: const ValueKey('book-search-scope'),
          value: labels.containsKey(_scope) ? _scope : null,
          isExpanded: true,
          onChanged: _loadingSources || _sourcesFailed || _sources.isEmpty
              ? null
              : (value) {
                  if (value != null) _setScope(value);
                },
          items: [
            for (final entry in labels.entries)
              DropdownMenuItem(
                value: entry.key,
                child: Text(
                  entry.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildResults(
    double workspace,
    int searchableCount,
    int staticExternalCount,
  ) {
    final submitted = _submitted;
    final results = _groups.isEmpty ? null : _buildRows(workspace);
    final unavailable = _scopeUnavailableReason;
    late final RegionStatusKind kind;
    String? message;
    String? description;
    String? actionLabel;
    VoidCallback? action;

    if (_loadingSources || _searching) {
      kind = RegionStatusKind.loading;
      message = _loadingSources ? '正在读取书源…' : '正在搜书…';
    } else if (_sourcesFailed) {
      kind = RegionStatusKind.error;
      message = '书源列表加载失败';
      action = () => _loadSources(keepScope: true);
    } else if (unavailable != null) {
      kind = RegionStatusKind.empty;
      message = '此书源无法搜书';
      description = unavailable;
      if (_participatingSources.isNotEmpty) {
        actionLabel = '搜索全部参与源';
        action = _searchAllSources;
      }
    } else if (_participatingSources.isEmpty) {
      kind = RegionStatusKind.empty;
      message = '还没有参与搜书的源';
      description = '启用支持关键词搜索的书源后即可搜书。';
      actionLabel = '管理书源';
      action = widget.onOpenSources == null ? null : _openSources;
    } else if (_failures.isNotEmpty) {
      kind = RegionStatusKind.error;
      message = _failures.length == searchableCount
          ? '搜书失败'
          : '${_failures.length} 个书源搜索失败';
      final failure = _failures.first;
      final lines = [
        '${failure.sourceName}：${failure.reason}',
        if (results != null)
          '已显示可用来源的结果。'
        else if (_failures.length < searchableCount)
          '其余书源未找到匹配的书。',
      ];
      description = lines.join('\n');
      action = submitted == null ? null : () => _search(submitted, retry: true);
    } else if (submitted != null && results == null) {
      kind = RegionStatusKind.empty;
      message = '没有找到匹配的书';
      description =
          '试试作者名、缩短书名，或换一个搜索范围。'
          '${staticExternalCount > 0 ? '\n外部真实源尚未连接，不会生成模拟搜索结果。' : ''}';
      if (_scope != _allSources) {
        actionLabel = '搜索全部参与源';
        action = () => _setScope(_allSources);
      }
    } else {
      kind = RegionStatusKind.idle;
    }

    return RegionStatus(
      kind: kind,
      message: message,
      description: description,
      onAction: action,
      actionLabel: actionLabel,
      returnFocusNode: _submitFocus,
      fallbackFocusNode: _queryFocus,
      child: kind == RegionStatusKind.error && _failures.isNotEmpty
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton(
                      onPressed: () => showSourceSearchIssues(
                        context,
                        _failures,
                        log: _log,
                        logFilter: '搜书',
                      ),
                      child: const Text('查看明细'),
                    ),
                    SourceLogButton(log: _log),
                  ],
                ),
                ?results,
              ],
            )
          : results ??
                (kind == RegionStatusKind.idle && submitted == null
                    ? Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Text('试试搜索'),
                          TextButton(
                            onPressed: () {
                              _query.text = '雾港来信';
                              unawaited(_search(_query.text));
                            },
                            child: const Text('雾港来信'),
                          ),
                          if (workspace <= 1050 &&
                              widget.onOpenDiscover != null)
                            TextButton(
                              onPressed: widget.onOpenDiscover,
                              child: const Text('去发现'),
                            ),
                        ],
                      )
                    : kind == RegionStatusKind.empty ||
                          kind == RegionStatusKind.error
                    ? Center(child: SourceLogButton(log: _log))
                    : null),
    );
  }

  Widget _buildRows(double workspace) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in _groups.skip(_page * _pageSize).take(_pageSize))
          BookResultRow(
            key: ObjectKey(group),
            book: group.primary,
            layout: BookResultLayout.search,
            workspaceWidth: workspace,
            inShelf: _isOnShelf(group),
            sourceCount: group.sourceCount,
            onOpen: () => widget.onOpenDetail(group),
          ),
        if (_pageCount > 1)
          Wrap(
            spacing: 8,
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                focusNode: _previousPageFocus,
                onPressed: _page > 0 ? () => _changePage(_page - 1) : null,
                child: const Text('上一页'),
              ),
              Semantics(
                liveRegion: true,
                child: Text('第 ${_page + 1} / $_pageCount 页'),
              ),
              TextButton(
                focusNode: _nextPageFocus,
                onPressed: _page + 1 < _pageCount
                    ? () => _changePage(_page + 1)
                    : null,
                child: const Text('下一页'),
              ),
            ],
          ),
      ],
    ),
  );
}
