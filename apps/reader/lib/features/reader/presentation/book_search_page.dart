import 'dart:async';

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../core/models/book_source.dart';
import '../../../core/models/static_source.dart';
import '../../../core/parser/parse_models.dart';
import '../../../core/parser/search_merger.dart';
import '../../../core/services/source_diagnostic_models.dart';
import '../../../core/services/source_diagnostic_store.dart';
import '../../../core/services/source_issue_queue.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import '../data/reader_storage.dart';
import '../data/search_history_store.dart';
import '../data/source_import_service.dart';
import 'book_result_row.dart';
import 'book_search_suggestions.dart';
import 'reader_theme.dart';
import 'region_status.dart';
import 'shelf_components.dart' show splitBookSourceGroups;
import 'source_log_sheet.dart';
import 'source_diagnostics/source_diagnostic_action.dart';

typedef SourceSearchIssue = ({String sourceName, String reason, String? sourceKey});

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
          sourceKey: source.sourceKey.trim(),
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
          failures[index] = (
            sourceName: name,
            reason: reason,
            sourceKey: source.sourceKey.trim(),
          );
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
  SourceDiagnosticStore? diagnosticStore,
  SourceIssueQueue? issueQueue,
  VoidCallback? onRetry,
}) => showDialog<void>(
  context: context,
  animationStyle: MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : null,
  builder: (context) => _SourceSearchIssuesDialog(
    issues: issues,
    log: log,
    logFilter: logFilter,
    diagnosticStore: diagnosticStore,
    issueQueue: issueQueue,
    onRetry: onRetry,
  ),
);

/// 书源搜索明细：单选一个失败来源，重试保持原范围，诊断只提交选中来源。
class _SourceSearchIssuesDialog extends StatefulWidget {
  const _SourceSearchIssuesDialog({
    required this.issues,
    this.log,
    this.logFilter,
    this.diagnosticStore,
    this.issueQueue,
    this.onRetry,
  });

  final List<SourceSearchIssue> issues;
  final SourceOperationLog? log;
  final String? logFilter;
  final SourceDiagnosticStore? diagnosticStore;
  final SourceIssueQueue? issueQueue;
  final VoidCallback? onRetry;

  @override
  State<_SourceSearchIssuesDialog> createState() =>
      _SourceSearchIssuesDialogState();
}

class _SourceSearchIssuesDialogState
    extends State<_SourceSearchIssuesDialog> {
  int _selected = 0;
  final List<SourceDiagnosticController?> _diagnostics =
      <SourceDiagnosticController?>[];

  @override
  void initState() {
    super.initState();
    final store = widget.diagnosticStore;
    final queue = widget.issueQueue;
    if (store != null && queue != null) {
      for (final issue in widget.issues) {
        _diagnostics.add(
          SourceDiagnosticController(
            diagnosticStore: store,
            issueQueue: queue,
            stage: SourceDiagnosticStages.search,
            sourceRef: issue.sourceKey,
            sourceName: issue.sourceName,
            title: issue.sourceName,
            url: issue.sourceKey,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _diagnostics) {
      controller?.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final issues = widget.issues;
    final selected = issues.isEmpty
        ? 0
        : _selected.clamp(0, issues.length - 1).toInt();
    final controller = selected < _diagnostics.length
        ? _diagnostics[selected]
        : null;
    return AlertDialog(
      title: const Text('书源搜索明细'),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '选择要诊断的书源',
              style: TextStyle(color: palette.muted, fontSize: 13),
            ),
            const SizedBox(height: 6),
            for (var i = 0; i < issues.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 2,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(
                      color: i == selected
                          ? palette.green
                          : Colors.transparent,
                    ),
                  ),
                  tileColor: i == selected ? palette.greenSoft : null,
                  leading: Icon(
                    i == selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 19,
                    color: i == selected ? palette.green : palette.muted,
                  ),
                  title: Text(issues[i].sourceName),
                  subtitle: Text(issues[i].reason),
                  trailing: i < _diagnostics.length
                      ? _IssueStateLabel(controller: _diagnostics[i]!)
                      : null,
                  selected: i == selected,
                  minTileHeight: kModuMinTapTarget,
                  onTap: () => setState(() => _selected = i),
                ),
              ),
            const SizedBox(height: 12),
            Text(
              '重试会重新搜索全部参与源，诊断只针对选中书源。',
              textAlign: TextAlign.center,
              style: TextStyle(color: palette.muted, fontSize: 12),
            ),
            if (widget.onRetry != null || controller != null) ...[
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (widget.onRetry != null)
                    OutlinedButton(
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onRetry!();
                      },
                      child: const Text('重试'),
                    ),
                  if (controller != null)
                    SourceDiagnosticButton(controller: controller),
                ],
              ),
            ],
            if (controller != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SourceDiagnosticNotice(controller: controller),
              ),
          ],
        ),
      ),
      actions: [
        // 只读取同一实例的既有脱敏记录，不重新搜索、不新建日志。
        if (widget.log != null)
          SourceLogButton(log: widget.log!, filter: widget.logFilter),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// 明细列表项右侧的轻量状态标签（提交中… / 已排队）。
class _IssueStateLabel extends StatelessWidget {
  const _IssueStateLabel({required this.controller});

  final SourceDiagnosticController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final text = switch (controller.state) {
        SourceDiagnosticUiState.sending => '提交中…',
        SourceDiagnosticUiState.queued => '已排队',
        _ => '',
      };
      return Text(
        text,
        style: TextStyle(
          color: ModuPalette.of(context).green,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      );
    },
  );
}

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
    this.searchHistory,
  });

  final ReaderController controller;
  final SourceImportService importService;
  final ValueChanged<SearchBookGroup> onOpenDetail;
  final String initialQuery;
  final String? initialSourceUrl;
  final VoidCallback? onOpenDiscover;
  final FutureOr<void> Function()? onOpenSources;
  final VoidCallback? onBack;

  /// 最近搜索记录存储；省略时写入本机应用支持目录，插件不可用时退回内存。
  final SearchHistoryStore? searchHistory;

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

  /// 框下联想：停输 200ms 再匹配、至多 8 条（设计稿 §16.3、U-10）。
  static const Duration _suggestDebounce = Duration(milliseconds: 200);
  static const int _maxSuggestions = 8;

  /// 面板与输入外壳的间距、键盘上方留白、列表高度上限（设计稿「位置与尺寸提案」）。
  static const double _suggestGap = 6;
  static const double _suggestKeyboardGap = 12;
  static const double _suggestCapCompact = 220;
  static const double _suggestCapWide = 272;

  final _log = SourceOperationLog();
  late final _query = TextEditingController(text: widget.initialQuery);
  late final FocusNode _queryFocus;
  final _submitFocus = FocusNode(debugLabel: '开始搜书');
  final _previousPageFocus = FocusNode(debugLabel: '上一页');
  final _nextPageFocus = FocusNode(debugLabel: '下一页');
  final _resultSummaryFocus = FocusNode(
    debugLabel: '搜书结果摘要',
    skipTraversal: true,
  );
  final _suggestLink = LayerLink();
  final _suggestScroll = ScrollController();
  final _suggestPortal = OverlayPortalController();
  final _fieldShellKey = GlobalKey(debugLabel: '搜书输入外壳');
  final Object _suggestTapGroup = Object();
  Timer? _suggestTimer;
  SearchHistoryStore? _historyStore;
  List<String> _history = const [];
  List<SearchSuggestion> _suggestions = const [];
  int _activeSuggestion = -1;
  bool _suggestOpen = false;
  bool _suggestLoading = false;
  bool _suggestFitting = false;
  double? _suggestMaxHeight;
  bool _settingQuery = false;
  late String _lastQueryText;
  late bool _lastComposing;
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
    _queryFocus = FocusNode(
      debugLabel: '搜书关键词',
      onKeyEvent: _handleFieldKeyEvent,
    );
    _lastQueryText = _query.text;
    _lastComposing = _query.value.composing.isValid;
    _queryFocus.addListener(_handleQueryFocusChanged);
    _query.addListener(_handleQueryValueChanged);
    unawaited(_loadSources());
    unawaited(_loadSearchHistory());
  }

  @override
  void didUpdateWidget(covariant BookSearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.importService != widget.importService ||
        oldWidget.initialQuery != widget.initialQuery ||
        oldWidget.initialSourceUrl != widget.initialSourceUrl) {
      _setQueryText(widget.initialQuery);
      _closeSuggestions();
      _submitted = null;
      _groups = const [];
      _failures = const [];
      _fieldError = null;
      unawaited(_loadSources());
    }
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _queryFocus.removeListener(_handleQueryFocusChanged);
    _query.removeListener(_handleQueryValueChanged);
    _suggestScroll.dispose();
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

  // ---------------------------------------------------------------------
  // 框下联想（设计稿 search-suggest：输入联想、历史、键盘与读屏）
  // ---------------------------------------------------------------------

  bool get _isComposing => _query.value.composing.isValid;

  /// 列表高度上限：手机 220（4 行）、宽屏 272（5 行），含内边距与描边。
  double _suggestCap() => MediaQuery.sizeOf(context).width < 600
      ? _suggestCapCompact
      : _suggestCapWide;

  Future<void> _loadSearchHistory() async {
    SearchHistoryStore? store = widget.searchHistory;
    if (store == null) {
      try {
        store = SearchHistoryStore(
          await FileReaderStorage.createDefault(),
          maxEntries: _maxSuggestions,
        );
      } catch (_) {
        store = null;
      }
    }
    if (!mounted) return;
    _historyStore = store;
    if (store == null) return;
    final entries = await store.load();
    if (!mounted || entries.isEmpty) return;
    setState(() => _history = entries);
    if (_suggestOpen) _renderSuggestions();
  }

  void _recordSearchTerm(String keyword) {
    final next = recordSearchTerm(
      _history,
      keyword,
      maxEntries: _maxSuggestions,
    );
    if (sameSearchTerms(next, _history)) return;
    setState(() => _history = next);
    final store = _historyStore;
    if (store != null) unawaited(store.save(next));
  }

  /// 程序回填输入框：不触发联想计时（选中建议、初始词与快捷词共用）。
  void _setQueryText(String text) {
    _settingQuery = true;
    _query.value = _query.value.copyWith(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
      composing: TextRange.empty,
    );
    _lastQueryText = _query.text;
    _lastComposing = _query.value.composing.isValid;
    _settingQuery = false;
  }

  void _handleQueryFocusChanged() {
    if (!mounted) return;
    if (_queryFocus.hasFocus) {
      if (!_suggestOpen && !_isComposing) _renderSuggestions();
    } else {
      _closeSuggestions();
    }
  }

  void _handleQueryTap() {
    if (!_suggestOpen && !_isComposing) _renderSuggestions();
  }

  /// 输入监听：文本或输入法组合状态变化才重建联想（光标移动不重建）。
  void _handleQueryValueChanged() {
    final value = _query.value;
    final text = value.text;
    final composing = value.composing.isValid;
    if (text == _lastQueryText && composing == _lastComposing) return;
    _lastQueryText = text;
    _lastComposing = composing;
    if (_settingQuery || !_queryFocus.hasFocus) return;
    _suggestTimer?.cancel();
    _suggestTimer = null;
    if (composing) {
      // 输入法组合期间暂停联想，组合结束再计时。
      _closeSuggestions();
      return;
    }
    if (text.trim().isEmpty) {
      _renderSuggestions();
      return;
    }
    _renderSuggestions(loading: true);
    _suggestTimer = Timer(_suggestDebounce, () {
      _suggestTimer = null;
      if (mounted) _renderSuggestions();
    });
  }

  void _renderSuggestions({bool loading = false}) {
    final query = _query.text.trim();
    final items = loading
        ? const <SearchSuggestion>[]
        : buildSearchSuggestions(
            query: query,
            books: widget.controller.books,
            history: _history,
            limit: _maxSuggestions,
          );
    // 空词且没有历史时不展开（设计稿 U-11）。
    if (!loading && query.isEmpty && items.isEmpty) {
      _closeSuggestions();
      return;
    }
    setState(() {
      _suggestions = items;
      _suggestLoading = loading;
      _activeSuggestion = -1;
      _suggestOpen = true;
    });
    _syncSuggestOverlay();
    if (_suggestScroll.hasClients) _suggestScroll.jumpTo(0);
    _schedulePanelFit();
  }

  void _closeSuggestions() {
    _suggestTimer?.cancel();
    _suggestTimer = null;
    if (!_suggestOpen &&
        _suggestions.isEmpty &&
        !_suggestLoading &&
        _activeSuggestion < 0) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _suggestOpen = false;
      _suggestions = const [];
      _suggestLoading = false;
      _activeSuggestion = -1;
    });
    _syncSuggestOverlay();
  }

  /// 浮层开合跟随 [_suggestOpen]；构建期间不能改浮层，延后到本帧结束。
  void _syncSuggestOverlay() {
    if (_suggestOpen == _suggestPortal.isShowing) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncSuggestOverlay();
      });
      return;
    }
    if (_suggestOpen) {
      _suggestPortal.show();
    } else {
      _suggestPortal.hide();
    }
  }

  void _activateSuggestion(int index) {
    if (!_suggestOpen || index < 0 || index >= _suggestions.length) return;
    if (_activeSuggestion == index) return;
    setState(() => _activeSuggestion = index);
    _ensureActiveVisible(index);
  }

  /// 高亮项跟随滚动，只在列表溢出时生效。
  void _ensureActiveVisible(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_suggestScroll.hasClients) return;
      final position = _suggestScroll.position;
      const row = SearchSuggestionPanel.rowHeight;
      final top = index * row;
      final bottom = top + row;
      final double? target;
      if (top < position.pixels) {
        target = top;
      } else if (bottom > position.pixels + position.viewportDimension) {
        target = bottom - position.viewportDimension;
      } else {
        target = null;
      }
      if (target == null) return;
      _suggestScroll.jumpTo(
        target.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    });
  }

  /// 面板可用高度：取设计上限与键盘上方空间的较小值，不足一行则收起。
  void _schedulePanelFit() {
    if (_suggestFitting) return;
    _suggestFitting = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _suggestFitting = false;
      if (!mounted || !_suggestOpen) return;
      final box = _fieldShellKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final fieldBottom = box.localToGlobal(Offset(0, box.size.height)).dy;
      final media = MediaQuery.of(context);
      final visibleBottom =
          media.size.height - media.viewInsets.bottom - _suggestKeyboardGap;
      final room = visibleBottom - (fieldBottom + _suggestGap);
      final cap = _suggestCap();
      final next = room < cap ? room : cap;
      if (next < SearchSuggestionPanel.minHeight) {
        _closeSuggestions();
        return;
      }
      if (_suggestMaxHeight == next) return;
      setState(() => _suggestMaxHeight = next);
    });
  }

  KeyEventResult _handleFieldKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final down = key == LogicalKeyboardKey.arrowDown;
    final up = key == LogicalKeyboardKey.arrowUp;
    if (down || up) {
      if (_isComposing) return KeyEventResult.ignored;
      if (!_suggestOpen) _renderSuggestions();
      if (_suggestions.isEmpty) return KeyEventResult.ignored;
      final current = _activeSuggestion;
      final next = current < 0
          ? (down ? 0 : _suggestions.length - 1)
          : (current + (down ? 1 : -1)).clamp(0, _suggestions.length - 1);
      _activateSuggestion(next);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      // Esc 保留输入并收起，先于全局快捷键处理。
      if (!_suggestOpen) return KeyEventResult.ignored;
      _closeSuggestions();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      // Tab 收起后按自然顺序移出，不拦截默认焦点遍历。
      _closeSuggestions();
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_isComposing) return KeyEventResult.ignored;
      final active =
          _activeSuggestion >= 0 && _activeSuggestion < _suggestions.length
          ? _suggestions[_activeSuggestion]
          : null;
      // 无活动项时交给默认提交（搜索输入框原词），有活动项才选中提交。
      if (active == null) return KeyEventResult.ignored;
      _submitTerm(active.label);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 搜索提交入口：记入最近搜索并回填去空格后的词，校验仍由 [_search] 负责。
  void _submitTerm(String raw, {bool retry = false}) {
    final keyword = raw.trim();
    if (!retry && keyword.isNotEmpty && keyword.length <= 60) {
      _recordSearchTerm(keyword);
      if (keyword != _query.text) _setQueryText(keyword);
    }
    unawaited(_search(raw, retry: retry));
  }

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
    _closeSuggestions();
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
    if (pagerFocused) {
      _restoreFocusAfterPagerChange();
    } else {
      _focusResultSummaryAfterSubmit();
    }
  }

  /// 提交后焦点移到结果摘要（§13.1）；输入框已不在焦点时不抢焦点。
  void _focusResultSummaryAfterSubmit() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_queryFocus.hasFocus) return;
      _focusResultSummaryOrQuery();
    });
  }

  void _setScope(String scope) {
    if (_scope == scope) return;
    _closeSuggestions();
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
    // 键盘或窗口变化后面板可用高度需要重算。
    if (_suggestOpen) _schedulePanelFit();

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

  /// 输入外壳：浮层锚点、语义开合（expanded / controlsNodes）与浮层宿主。
  Widget _buildQueryField(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final field = TextField(
          controller: _query,
          focusNode: _queryFocus,
          textInputAction: TextInputAction.search,
          onChanged: (_) {
            if (_fieldError != null) setState(() => _fieldError = null);
          },
          onTap: _handleQueryTap,
          // 已聚焦时再点输入框也要重新展开（收起后要能点回来）。
          onTapAlwaysCalled: true,
          onSubmitted: _submitTerm,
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
                  : () => _submitTerm(_query.text),
              icon: const Icon(Icons.arrow_forward_rounded),
            ),
          ),
        );
        return Semantics(
          container: true,
          expanded: _suggestOpen,
          // 组合框角色在当前 Flutter 版本未实现（debug 断言抛错），这里只暴露开合与关联。
          controlsNodes: _suggestOpen
              ? const <String>{kSearchSuggestionListId}
              : null,
          child: TapRegion(
            groupId: _suggestTapGroup,
            onTapOutside: (_) => _closeSuggestions(),
            child: OverlayPortal(
              controller: _suggestPortal,
              overlayChildBuilder: (context) =>
                  _buildSuggestOverlay(context, width, reduceMotion),
              child: CompositedTransformTarget(
                link: _suggestLink,
                child: KeyedSubtree(key: _fieldShellKey, child: field),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 框下浮层：跟随输入外壳底部 6px、左右齐边，宽度不含搜索范围。
  Widget _buildSuggestOverlay(
    BuildContext context,
    double width,
    bool reduceMotion,
  ) {
    if (!_suggestOpen || width <= 0) return const SizedBox.shrink();
    final height = _suggestMaxHeight ?? _suggestCap();
    return CompositedTransformFollower(
      link: _suggestLink,
      showWhenUnlinked: false,
      targetAnchor: Alignment.bottomLeft,
      followerAnchor: Alignment.topLeft,
      offset: const Offset(0, _suggestGap),
      // 浮层继承 Overlay 的紧约束，Align 放松后按输入框宽度排版（不撑满屏）。
      child: Align(
        alignment: Alignment.topLeft,
        child: TapRegion(
          groupId: _suggestTapGroup,
          child: SizedBox(
            width: width,
            child: _SuggestAppear(
              reduceMotion: reduceMotion,
              child: SearchSuggestionPanel(
                items: _suggestions,
                activeIndex: _activeSuggestion,
                loading: _suggestLoading,
                query: _query.text,
                maxHeight: height,
                reduceMotion: reduceMotion,
                scrollController: _suggestScroll,
                onSelected: (suggestion) => _submitTerm(suggestion.label),
                onHover: _activateSuggestion,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMain(BuildContext context, double workspace) {
    final palette = ModuPalette.of(context);
    final sourceCount = _scopedSources.length;
    final staticExternalCount = _scopedStaticExternalCount;
    final searchableCount = _scopedSearchableSources.length;
    final queryField = _buildQueryField(context);
    final scopeField = _buildScope();
    final narrow = workspace <= 600;
    // 窄屏展开联想时暂时隐藏被覆盖的范围控件（设计稿「范围与胶囊」）。
    final hideScope = narrow && _suggestOpen;

    return Align(
      alignment: AlignmentDirectional.topStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (narrow) ...[
              queryField,
              if (!hideScope) ...[
                const SizedBox(height: 10),
                scopeField,
              ],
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

  void _openSearchIssues() {
    final submitted = _submitted;
    final services = widget.importService.services;
    showSourceSearchIssues(
      context,
      _failures,
      log: _log,
      logFilter: '搜书',
      diagnosticStore: services.diagnosticStore,
      issueQueue: services.sourceIssueQueue,
      onRetry: submitted == null
          ? null
          : () => _search(submitted, retry: true),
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
      secondaryAction:
          kind == RegionStatusKind.error && _failures.isNotEmpty
          ? SourceDiagnosticEntryButton(onPressed: _openSearchIssues)
          : null,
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
                      onPressed: _openSearchIssues,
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
                            onPressed: () => _submitTerm('雾港来信'),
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

/// 面板出现动画：淡入并下移 3px，150ms；减少动效时直接呈现（设计稿「出现与收起」）。
class _SuggestAppear extends StatefulWidget {
  const _SuggestAppear({required this.reduceMotion, required this.child});

  final bool reduceMotion;
  final Widget child;

  @override
  State<_SuggestAppear> createState() => _SuggestAppearState();
}

class _SuggestAppearState extends State<_SuggestAppear>
    with SingleTickerProviderStateMixin {
  static const Duration _duration = Duration(milliseconds: 150);
  static const double _shift = 3;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _duration,
  );

  @override
  void initState() {
    super.initState();
    if (widget.reduceMotion) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(covariant _SuggestAppear oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reduceMotion && _controller.value != 1) {
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.reduceMotion) return widget.child;
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = Curves.easeOut.transform(_controller.value);
        return Opacity(
          opacity: t,
          // 淡入期间也保留语义：加载与建议条数要即时播报，不等动画结束。
          alwaysIncludeSemantics: true,
          child: Transform.translate(
            offset: Offset(0, _shift * (1 - t)),
            child: child,
          ),
        );
      },
    );
  }
}
