import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/parser/parse_models.dart';
import '../../../core/parser/parser_exception.dart';
import 'book_result_row.dart';
import 'reader_theme.dart';
import 'region_status.dart';

typedef CategoryPageLoader = Future<List<SearchBook>> Function(int page);

/// 单源书单。调用方用分类身份作为 key，分类不变时保留页码和滚动位置。
class CategoryBookList extends StatefulWidget {
  const CategoryBookList({
    super.key,
    required this.sourceName,
    required this.loadPage,
    required this.onOpenBook,
    this.header,
    this.workspaceWidth,
    this.ranked = false,
    this.hasPageTemplate = false,
    this.usePager = false,
    this.pageUrl,
    this.isInShelf,
    this.onBack,
    this.returnFocusNode,
    this.logButton,
  });

  final String sourceName;
  final CategoryPageLoader loadPage;
  final ValueChanged<SearchBook> onOpenBook;
  final Widget? header;
  final double? workspaceWidth;
  final bool ranked;
  final bool hasPageTemplate;
  final bool usePager;
  final String? Function(int page)? pageUrl;
  final bool Function(SearchBook book)? isInShelf;
  final VoidCallback? onBack;
  final FocusNode? returnFocusNode;
  final Widget? logButton;

  @override
  State<CategoryBookList> createState() => _CategoryBookListState();
}

class _CategoryBookListState extends State<CategoryBookList> {
  static const _batchSize = 3;
  static const _appendDistance = 160.0;

  final _scroll = ScrollController(keepScrollOffset: false);
  final _moreFocus = FocusNode(debugLabel: '加载更多');
  final _previousFocus = FocusNode(debugLabel: '上一页');
  final _nextFocus = FocusNode(debugLabel: '下一页');
  final _summaryFocus = FocusNode(debugLabel: '书单进度', skipTraversal: true);
  final _allBooksFocus = FocusNode(debugLabel: '全部书籍');
  final _books = <SearchBook>[];
  final _seen = <(String, String, String)>{};
  final _pageSizes = <int, int>{};

  int _page = 1;
  int _visibleLimit = _batchSize;
  int? _lastPage;
  int? _failedPage;
  String? _errorDescription;
  bool _loading = false;
  bool _refreshing = false;
  bool _autoAppendScheduled = false;
  _ShelfFilter _filter = _ShelfFilter.all;

  bool get _canGoNext {
    final lastPage = _lastPage;
    return widget.hasPageTemplate && (lastPage == null || _page < lastPage);
  }

  bool _hasMore(int matches) => matches > _visibleLimit || _canGoNext;

  List<int> get _matchingIndices {
    final isInShelf = widget.isInShelf;
    return [
      for (var i = 0; i < _books.length; i++)
        if (_filter == _ShelfFilter.all ||
            isInShelf == null ||
            isInShelf(_books[i]) == (_filter == _ShelfFilter.inShelf))
          i,
    ];
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    unawaited(_load(1));
  }

  @override
  void dispose() {
    _scroll.dispose();
    _moreFocus.dispose();
    _previousFocus.dispose();
    _nextFocus.dispose();
    _summaryFocus.dispose();
    _allBooksFocus.dispose();
    super.dispose();
  }

  static (String, String, String) _identity(SearchBook book) =>
      book.bookUrl.trim().isEmpty
      ? ('', book.name, book.author)
      : (book.bookUrl, '', '');

  void _onScroll() {
    if (!widget.usePager &&
        _books.isNotEmpty &&
        _scroll.position.hasContentDimensions &&
        _scroll.position.extentAfter <= _appendDistance) {
      _loadMore();
    }
  }

  void _scheduleAutoAppend() {
    if (_autoAppendScheduled || widget.usePager) return;
    _autoAppendScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoAppendScheduled = false;
      if (!mounted || widget.usePager || _loading || _failedPage != null) {
        return;
      }
      if (_books.isEmpty || !_scroll.hasClients) return;
      final position = _scroll.position;
      if (!position.hasContentDimensions || position.maxScrollExtent <= 0) {
        return;
      }
      if (position.extentAfter > _appendDistance) return;
      if (!_hasMore(_matchingIndices.length)) return;
      _loadMore();
    });
  }

  void _loadMore() {
    if (_loading || _failedPage != null) return;
    final matches = _matchingIndices.length;
    if (matches > _visibleLimit) {
      setState(() {
        _visibleLimit += _batchSize;
      });
      _restoreFooterFocus();
    } else if (_canGoNext) {
      unawaited(_load(_page + 1));
    }
  }

  /// 下拉刷新：清空已加载内容与分页、错误状态，重新加载第 1 页。
  ///
  /// 与 [_load] 的追加/翻页语义区分开；刷新进行中（[_refreshing]）或已有
  /// 加载请求在飞（[_loading]，含加载更多与上下页）时直接返回，避免并发重入。
  Future<void> _reloadFirstPage() async {
    if (_refreshing || _loading) return;
    _refreshing = true;
    try {
      setState(() {
        _books.clear();
        _seen.clear();
        _pageSizes.clear();
        _page = 1;
        _visibleLimit = _batchSize;
        _lastPage = null;
        _failedPage = null;
        _errorDescription = null;
      });
      await _load(1);
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _load(int page) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failedPage = null;
      _errorDescription = null;
    });

    List<SearchBook> books;
    try {
      books = await widget.loadPage(page);
    } on ParserException catch (error) {
      if (error.kind == ParserErrorKind.emptyResult &&
          (error.field == null || error.field == 'ruleExplore.bookList')) {
        books = const [];
      } else {
        _fail(page, switch (error.kind) {
          ParserErrorKind.http => '无法获取书单，请检查网络后重试。',
          _ => '无法读取书单，请检查此书源的发现规则。',
        });
        return;
      }
    } catch (_) {
      _fail(page, '暂时无法读取书单，请稍后重试。');
      return;
    }
    if (!mounted) return;

    final previousPage = _page;
    setState(() {
      if (widget.usePager) {
        _showPage(page, books);
      } else {
        final previousLength = _books.length;
        final alreadyVisible = math.min(_visibleLimit, _matchingIndices.length);
        for (final book in books) {
          if (_seen.add(_identity(book))) _books.add(book);
        }
        if (_books.length == previousLength || !widget.hasPageTemplate) {
          _lastPage = page;
        }
        _page = page;
        _visibleLimit = alreadyVisible + _batchSize;
      }
      _loading = false;
    });
    if (widget.usePager && _page != previousPage && _scroll.hasClients) {
      _scroll.jumpTo(0);
    }
    _restoreFooterFocus();
  }

  void _showPage(int page, List<SearchBook> books) {
    final currentIds = _books.map(_identity).toSet();
    if (page > _page &&
        (books.isEmpty ||
            books.every((book) => currentIds.contains(_identity(book))))) {
      _lastPage = _page;
      return;
    }
    _page = page;
    final pageIds = <(String, String, String)>{};
    _books
      ..clear()
      ..addAll(books.where((book) => pageIds.add(_identity(book))));
    _pageSizes[page] = _books.length;
    if (_books.isEmpty && _page == 1) _lastPage = 1;
  }

  void _fail(int page, String description) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _failedPage = page;
      _errorDescription = description;
    });
    _restoreFooterFocus();
  }

  void _restoreFooterFocus() {
    final focused = FocusManager.instance.primaryFocus;
    if ((focused == _moreFocus &&
            (_failedPage != null || !_hasMore(_matchingIndices.length))) ||
        (focused == _previousFocus && (_page == 1 || _failedPage != null)) ||
        (focused == _nextFocus && (!_canGoNext || _failedPage != null))) {
      _summaryFocus.requestFocus();
    }
  }

  void _selectFilter(_ShelfFilter filter) {
    if (_filter == filter) return;
    setState(() {
      _filter = filter;
      _visibleLimit = _batchSize;
    });
  }

  Widget _shelfFilters(ModuPalette palette) {
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '书单筛选',
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final filter in _ShelfFilter.values)
              _filterButton(filter, palette),
          ],
        ),
      ),
    );
  }

  Widget _filterButton(_ShelfFilter filter, ModuPalette palette) {
    final selected = filter == _filter;
    return MergeSemantics(
      child: Semantics(
        selected: selected,
        child: ModuAction(
          label: filter.label,
          focusNode: filter == _ShelfFilter.all ? _allBooksFocus : null,
          onPressed: () => _selectFilter(filter),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: selected ? palette.greenSoft : null,
              border: Border.all(
                color: selected ? palette.green : palette.line,
              ),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                widthFactor: 1,
                child: Text(
                  filter.label,
                  style: TextStyle(
                    color: palette.green,
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w600 : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _withLog(Widget status) {
    final button = widget.logButton;
    if (button == null) return status;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        status,
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Align(alignment: Alignment.centerLeft, child: button),
        ),
      ],
    );
  }

  Widget _status(int shown, {required bool atFooter}) {
    final focus = atFooter ? _summaryFocus : widget.returnFocusNode;
    if (atFooter == (shown > 0)) {
      if (_loading) {
        return RegionStatus(
          kind: RegionStatusKind.loading,
          message: _books.isEmpty ? '加载中…' : '正在加载更多书籍…',
          returnFocusNode: focus,
        );
      }
      final failedPage = _failedPage;
      if (failedPage != null) {
        return _withLog(
          RegionStatus(
            kind: RegionStatusKind.error,
            message: '加载失败',
            description: _errorDescription,
            cacheNote: _books.isEmpty ? null : '已保留本次加载的 ${_books.length} 本书。',
            onAction: () => unawaited(_load(failedPage)),
            returnFocusNode: focus,
          ),
        );
      }
    }
    if (!atFooter && shown == 0 && !_loading && _failedPage == null) {
      if (_books.isNotEmpty && widget.isInShelf != null) {
        return _withLog(
          RegionStatus(
            kind: RegionStatusKind.empty,
            message: '这一格，暂时留白',
            description: '当前筛选没有匹配的书。',
            actionLabel: '清除书单筛选',
            onAction: () {
              _selectFilter(_ShelfFilter.all);
              _allBooksFocus.requestFocus();
            },
            returnFocusNode: _allBooksFocus,
          ),
        );
      }
      return _withLog(
        RegionStatus(
          kind: RegionStatusKind.empty,
          message: '这一格，暂时留白',
          description: '这个分类还没有可显示的书籍。',
          actionLabel: widget.onBack == null ? null : '返回书源目录',
          onAction: widget.onBack,
          returnFocusNode: widget.returnFocusNode,
        ),
      );
    }
    return RegionStatus(kind: RegionStatusKind.idle, returnFocusNode: focus);
  }

  String _summary(int shown, int matches) {
    if (widget.usePager) {
      final lastPage = _lastPage;
      final pageLabel = lastPage == null ? '$_page' : '$_page / $lastPage';
      return '$shown 本 · ${widget.sourceName} · 第 $pageLabel 页';
    }
    if (!_hasMore(matches)) return '已显示全部 $shown 本';
    if (shown == matches) return '已显示 $shown 本';
    final loaded = _canGoNext ? '（已加载）' : '';
    return '已显示 $shown / $matches 本$loaded';
  }

  Widget _pageButton(String label, FocusNode focus, VoidCallback? onPressed) {
    final text = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Center(widthFactor: 1, child: Text(label)),
    );
    if (onPressed != null) {
      return ModuAction(
        label: label,
        focusNode: focus,
        outlined: true,
        onPressed: onPressed,
        child: text,
      );
    }
    return Semantics(
      label: label,
      button: true,
      enabled: false,
      child: ExcludeSemantics(
        child: Opacity(
          opacity: .4,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kModuMinTapTarget),
            child: text,
          ),
        ),
      ),
    );
  }

  Widget _footer(ModuPalette palette, int shown, int matches) {
    final showPager = widget.usePager && widget.hasPageTemplate;
    final failed = _failedPage != null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        children: [
          Focus(
            focusNode: _summaryFocus,
            child: Semantics(
              liveRegion: shown > 0 && !_loading && !failed,
              child: Text(
                _summary(shown, matches),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            ),
          ),
          if (showPager)
            Container(
              constraints: const BoxConstraints(minHeight: 65),
              alignment: Alignment.center,
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  _pageButton(
                    '上一页',
                    _previousFocus,
                    _page > 1 && !failed
                        ? () => unawaited(_load(_page - 1))
                        : null,
                  ),
                  _pageButton(
                    '下一页',
                    _nextFocus,
                    _canGoNext && !failed
                        ? () => unawaited(_load(_page + 1))
                        : null,
                  ),
                ],
              ),
            )
          else if (!widget.usePager && _hasMore(matches) && !failed)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _pageButton('加载更多', _moreFocus, _loadMore),
            ),
          _status(shown, atFooter: true),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final pageUrl = widget.pageUrl?.call(_page);
    final matching = _matchingIndices;
    final shown = widget.usePager
        ? matching.length
        : math.min(_visibleLimit, matching.length);
    final rankOffset = widget.usePager && widget.ranked
        ? _pageSizes.entries
              .where((entry) => entry.key < _page)
              .fold<int>(0, (count, entry) => count + entry.value)
        : 0;
    if (!widget.usePager &&
        !_loading &&
        _failedPage == null &&
        _books.isNotEmpty &&
        _hasMore(matching.length)) {
      _scheduleAutoAppend();
    }
    return RefreshIndicator(
      onRefresh: _reloadFirstPage,
      child: CustomScrollView(
        controller: _scroll,
        primary: false,
        // 书单未填满视口时也允许下拉，刷新才一直可用。
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (widget.header case final header?)
            SliverToBoxAdapter(child: header),
          if (pageUrl != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  '当前地址 · $pageUrl',
                  style: TextStyle(fontSize: 11, color: palette.muted),
                ),
              ),
            ),
          if (widget.isInShelf != null && _books.isNotEmpty)
            SliverToBoxAdapter(child: _shelfFilters(palette)),
          SliverToBoxAdapter(
            key: const ValueKey('category-first-status'),
            child: _status(shown, atFooter: false),
          ),
          SliverOpacity(
            opacity: _loading ? .65 : 1,
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
                final bookIndex = matching[index];
                final book = _books[bookIndex];
                return BookResultRow(
                  key: ValueKey(_identity(book)),
                  book: book,
                  layout: BookResultLayout.discovery,
                  workspaceWidth: widget.workspaceWidth,
                  rank: widget.ranked ? rankOffset + bookIndex + 1 : null,
                  inShelf: widget.isInShelf?.call(book) ?? false,
                  sourceName: widget.sourceName,
                  sourceCount: 1,
                  onOpen: () => widget.onOpenBook(book),
                );
              }, childCount: shown),
            ),
          ),
          if (shown > 0 ||
              (_books.isNotEmpty && _canGoNext) ||
              (widget.usePager && _page > 1))
            SliverToBoxAdapter(child: _footer(palette, shown, matching.length)),
        ],
      ),
    );
  }
}

enum _ShelfFilter {
  all('全部书籍'),
  notInShelf('未加入书架'),
  inShelf('已在书架');

  const _ShelfFilter(this.label);

  final String label;
}
