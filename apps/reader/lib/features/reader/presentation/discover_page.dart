import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/contracts/book_source_repository.dart';
import '../../../core/models/book_source.dart';
import '../../../core/models/static_source.dart';
import '../../../core/parser/dynamic_url_template.dart';
import '../../../core/parser/parse_models.dart';
import '../../../core/parser/parser_exception.dart';
import '../../../core/parser/parser_retry.dart';
import '../../../core/parser/source_dispatch.dart';
import '../../../core/parser/source_parser.dart';
import '../../../core/parser/url_utils.dart' show resolveUrl, splitUrlOptions;
import '../../../core/services/discover_catalog_cache.dart';
import '../data/source_import_preview.dart' show sourceSearchUnavailableReason;
import 'category_book_list.dart';
import 'reader_theme.dart';
import 'region_status.dart';
import 'source_log_sheet.dart';

/// 发现工作区。父级提供可用宽高，并在书源变更后递增 [sourcesRevision]。
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({
    super.key,
    required this.repository,
    required this.parser,
    required this.onOpenBook,
    this.onManageSources,
    this.onOpenMenu,
    this.onSearchSource,
    this.isInShelf,
    this.initialSourceUrl,
    this.discoverJumpRevision = 0,
    this.sourcesRevision = 0,
    this.staticExternalSources = false,
    this.exploreRetryPolicy = exploreParserRetryPolicy,
    this.catalogCache,
  });

  final BookSourceRepository repository;
  final SourceParser parser;
  final void Function(SearchBook book, BookSource source) onOpenBook;
  final VoidCallback? onManageSources;

  /// 顶栏菜单按钮回调：外层有悬浮抽屉时传入以呼出抽屉；
  /// 独立路由没有抽屉时保持 null，顶栏不显示菜单按钮。
  final VoidCallback? onOpenMenu;
  final ValueChanged<BookSource>? onSearchSource;
  final bool Function(SearchBook book, BookSource source)? isInShelf;

  /// 来源键 [BookSource.sourceKey]（旧书源即 bookSourceUrl）；从管理页进入时在目录中展开此书源。
  final String? initialSourceUrl;

  /// 父级每次明确要求跳转到 [initialSourceUrl] 时递增，消费后不再复用。
  final int discoverJumpRevision;
  final int sourcesRevision;

  /// 为 true 时，保留域名的外部静态书源只展示静态分类入口，不联网加载书单。
  final bool staticExternalSources;

  /// 逐源加载发现分类的超时与有限重试策略；默认 30s 超时、最多重试 2 次、
  /// 间隔 500ms，仅对可重试（瞬态）错误重试。
  final ParserRetryPolicy exploreRetryPolicy;

  /// 发现分类目录缓存；为 null 时退化为每次联网解析、不缓存。
  final DiscoverCatalogCache? catalogCache;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  final _query = TextEditingController();
  final _catalogHeading = FocusNode(debugLabel: '发现书源', skipTraversal: true);
  final _resultHeading = FocusNode(debugLabel: '书单标题', skipTraversal: true);
  final _entryFocus = <(String, int), FocusNode>{};
  final _pickerFocus = <(String, String), FocusNode>{};
  final _retiredFocus = <FocusNode>[];
  final _expanded = <String>{};
  final _panelAnchors = <String, GlobalKey>{};
  final _catalogScroll = ScrollController();
  final _catalogHeaderKey = GlobalKey();

  /// 本页只拿到仓库与解析器，没有服务上下文，保持默认 NoopLogger。
  final _log = SourceOperationLog();

  List<_DiscoverSource> _sources = const [];
  List<_DiscoverSource> _visibleSources = const [];
  String _group = '';
  (String, int)? _active;
  (String, int)? _catalogOrigin;
  String? _pendingSourceUrl;
  String? _missingTarget;
  String? _pendingReveal;
  int _revealAttempts = 0;
  bool _showResults = false;
  // 仅表示本地目录（仓库）读取中；分类加载不影响目录级 loading。
  bool _loading = true;
  bool _catalogFailed = false;
  int _catalogRequest = 0;
  int _selectionRevision = 0;

  /// 按 sourceKey 索引的分类加载状态（缺省即 idle，不预加载）。
  final _categoryStates = <String, _CategoryState>{};

  /// 按 sourceKey 递增的分类请求代次；旧请求完成时据此丢弃结果。
  final _categoryRequests = <String, int>{};

  /// 按 sourceKey 索引的在途分类请求；非强制加载复用同一 Future。
  final _categoryInflight = <String, Future<void>>{};

  /// 按 sourceKey 索引的待执行强制刷新：在途请求完成后再排一次，多次强刷合并。
  final _categoryForceQueued = <String, Future<void>>{};

  @override
  void initState() {
    super.initState();
    _pendingSourceUrl = widget.initialSourceUrl;
    unawaited(_readSources());
  }

  @override
  void didUpdateWidget(covariant DiscoverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final targetChanged = oldWidget.initialSourceUrl != widget.initialSourceUrl;
    final jumpRequested =
        oldWidget.discoverJumpRevision != widget.discoverJumpRevision;
    final explicitTarget = targetChanged || jumpRequested;
    final parserChanged = oldWidget.parser != widget.parser;
    if (parserChanged) {
      _selectionRevision++;
      final hadResults = _showResults;
      // 解析器已更换：全部源分类状态作废（旧在途请求完成后被丢弃），
      // 活动书源与书单视图一并清空，避免指向已作废分类的状态残留
      // （活动源已收起时宽屏也不会停在「正在加载分类…」）；
      // 目录重读后仅重新加载当前仍展开的源。
      _invalidateAllCategories();
      _active = null;
      _catalogOrigin = null;
      _showResults = false;
      // 所有源的分类入口 / 图库选择器焦点都已指向作废分类，一并移除。
      _dropAllSourceFocus();
      if (hadResults) _focusAfterBuild(_catalogHeading);
    }
    if (explicitTarget) _pendingSourceUrl = widget.initialSourceUrl;
    final needsRefresh =
        oldWidget.repository != widget.repository ||
        parserChanged ||
        oldWidget.sourcesRevision != widget.sourcesRevision ||
        oldWidget.staticExternalSources != widget.staticExternalSources;
    if (explicitTarget) {
      final url = widget.initialSourceUrl;
      final existing = url == null ? null : _sourceFor(url);
      if (!needsRefresh && !_loading && existing != null) {
        _selectExplicitTarget(existing);
      } else {
        unawaited(_readSources());
      }
    } else if (needsRefresh) {
      unawaited(_readSources());
    }
  }

  @override
  void dispose() {
    _log.dispose();
    _query.dispose();
    _catalogHeading.dispose();
    _resultHeading.dispose();
    _catalogScroll.dispose();
    for (final node in _entryFocus.values) {
      node.dispose();
    }
    for (final node in _pickerFocus.values) {
      node.dispose();
    }
    for (final node in _retiredFocus) {
      node.dispose();
    }
    super.dispose();
  }

  _DiscoverSource? _sourceFor(String? url) {
    for (final source in _sources) {
      if (source.key == url) return source;
    }
    return null;
  }

  /// 在给定目录里按 sourceKey 精确查找书源（同址异名互不串台）。
  _DiscoverSource? _matchSource(List<_DiscoverSource> catalog, String? key) {
    if (key == null) return null;
    for (final source in catalog) {
      if (source.key == key) return source;
    }
    return null;
  }

  void _selectExplicitTarget(_DiscoverSource target) {
    final hadResults = _showResults;
    final previousActive = _active;
    // 让在途的目录读取请求作废：定向结果优先，旧请求不得回写目录状态。
    _catalogRequest++;
    setState(() {
      // 定向进入只保留目标书源的展开：其余书源（含同址异名兄弟源）收起，
      // 旧结果一并清掉，避免进入新源后目录里仍留着上一个源的书单。
      final collapsed = [
        for (final key in _expanded)
          if (key != target.key) key,
      ];
      _expanded
        ..clear()
        ..add(target.key);
      // 被收起书源的分类入口焦点随面板卸载一并作废。
      for (final key in collapsed) {
        _dropSourceFocus(key);
      }
      _query.clear();
      _group = '';
      _missingTarget = null;
      // 定向进入（含同源重复「去逛逛」）：一律清掉旧的活动分类、目录来源与
      // 书单结果，并移除旧分类入口焦点，避免宽屏仍停在旧 CategoryBookList /
      // 预选分类上。
      _active = null;
      _catalogOrigin = null;
      _showResults = false;
      if (previousActive != null) _dropSourceFocus(previousActive.$1);
    });
    _pendingSourceUrl = null;
    if (hadResults || previousActive != null) {
      _focusAfterBuild(_catalogHeading);
    }
    // 归位焦点后再定位，焦点滚动不会把目标书源顶回目录顶部。
    _revealSource(target.key);
    // 定向进入：只自动展开并加载目标源的分类，不自动选中具体分类。
    unawaited(_ensureCategories(target.key));
  }

  /// 定向进入后把目标书源滚动到目录可见位置，避免仍停在上一个源的位置。
  void _revealSource(String key) {
    _pendingReveal = key;
    _revealAttempts = 0;
    _scheduleReveal();
  }

  void _scheduleReveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _runReveal();
    });
  }

  void _runReveal() {
    final key = _pendingReveal;
    if (!mounted || key == null) return;
    final anchor = _panelAnchors[key]?.currentContext;
    if (anchor == null) {
      // Sliver 懒建：目标面板还没构建，先按估算位置滚过去触发构建，再精确对齐。
      if (_revealAttempts >= 6) {
        _pendingReveal = null;
        return;
      }
      _revealAttempts++;
      final estimate = _estimatePanelOffset(key);
      if (estimate == null || !_catalogScroll.hasClients) {
        _pendingReveal = null;
        return;
      }
      _catalogScroll.jumpTo(estimate);
      _scheduleReveal();
      return;
    }
    _pendingReveal = null;
    try {
      // 面板头对齐视口顶部（alignment 0.0）：超高面板也能看到标题下的分类，
      // 而不是只看到面板尾部。零时长即同步 jumpTo，不产生动画抖动。
      Scrollable.ensureVisible(anchor, duration: Duration.zero, alignment: 0.0);
    } catch (_) {
      // 目标书源尚未构建（目录正在重读）时忽略，定位会在下一帧自然完成。
    }
  }

  /// 估算目标书源在目录中的纵向位置，用于把还没构建的目标滚进缓存区。
  double? _estimatePanelOffset(String key) {
    final matches = _visibleSources;
    final index = matches.indexWhere((source) => source.key == key);
    if (index < 0) return null;
    var offset = _catalogHeaderKey.currentContext?.size?.height ?? 0;
    // 折叠态面板高度一致，取首个已构建面板的实测高度做步长，估算误差最小。
    var step = 66.0;
    for (final source in matches) {
      final height = _panelHeight(source.key);
      if (height != null) {
        step = height;
        break;
      }
    }
    for (var i = 0; i < index; i++) {
      offset += _panelHeight(matches[i].key) ?? step;
    }
    return offset;
  }

  /// 已构建面板的实测高度（收起态下即面板整体高度）。
  double? _panelHeight(String key) {
    final context = _panelAnchors[key]?.currentContext;
    final height = context?.size?.height;
    if (height == null) return null;
    return height + 1;
  }

  /// 下拉刷新 / 顶部「刷新」：先重读本地目录，再仅强制刷新当前已展开的源。
  /// 全部收起时零解析；不清空磁盘缓存；各源就绪后各自显示，互不阻塞。
  Future<void> _refreshCatalog() async {
    if (_loading) return;
    await _readSources(refreshExpanded: true);
    _pruneOrphanCaches();
  }

  /// 用户显式刷新且目录读取成功后，后台清理已删除 / 关闭发现的孤儿缓存。
  /// 普通进入不触发，保持首屏不读写分类缓存；失败忽略，不阻塞界面。
  void _pruneOrphanCaches() {
    final cache = widget.catalogCache;
    if (cache == null || !mounted || _loading || _catalogFailed) return;
    final keys = {for (final source in _sources) source.key};
    unawaited(cache.removeMissing(keys).catchError((Object _) {}));
  }

  /// 只读仓库并更新轻量目录：不解析任何 discover 规则、不联网、不预加载分类。
  Future<void> _readSources({bool refreshExpanded = false}) async {
    final request = ++_catalogRequest;
    setState(() {
      _loading = true;
      _catalogFailed = false;
    });

    try {
      List<BookSource> sources;
      try {
        sources = await _log.run('读取发现', () => widget.repository.getAll());
      } catch (error, stack) {
        _log.note(
          '发现源目录',
          code: '失败',
          error: error,
          detail: SourceOperationLog.describeError(error),
          stack: stack.toString(),
        );
        if (!mounted || request != _catalogRequest) return;
        setState(() {
          _loading = false;
          _catalogFailed = true;
        });
        return;
      }
      if (!mounted || request != _catalogRequest) return;

      // 有效发现源：开启发现且配置了 exploreUrl。仅本地过滤。
      final candidates = <(int, BookSource)>[];
      for (var index = 0; index < sources.length; index++) {
        final source = sources[index];
        if (!source.enabledExplore ||
            (source.exploreUrl?.trim().isEmpty ?? true)) {
          continue;
        }
        candidates.add((index, source));
      }

      // 按 sourceKey 去重保序（重复身份只保留首次出现的目录项）。
      final byKey = <String, _DiscoverSource>{};
      final catalog = <_DiscoverSource>[];
      for (final (index, source) in candidates) {
        final key = source.sourceKey;
        if (byKey.containsKey(key)) continue;
        final entry = _DiscoverSource(
          source,
          order: index,
          staticExternal:
              widget.staticExternalSources && isStaticExternalSource(source),
        );
        byKey[key] = entry;
        catalog.add(entry);
      }

      final active = _active;
      final focusSource = _pendingSourceUrl;
      final hadResults = _showResults;
      final previousSources = {
        for (final source in _sources) source.key: source,
      };
      final target = _matchSource(catalog, focusSource);

      setState(() {
        // 作废已删除、关闭发现或发现规则（exploreUrl）变化的源分类状态；
        // 仍在目录中且 exploreUrl 未变的源保留内存分类与在途请求。
        for (final key in _categoryStates.keys.toList(growable: false)) {
          final next = byKey[key];
          final state = _categoryStates[key];
          if (next == null ||
              (state != null && state.exploreUrl != next.source.exploreUrl)) {
            _invalidateCategories(key);
            // 规则变化或书源已删除：旧分类入口 / 图库选择器的焦点一并作废。
            _dropSourceFocus(key);
          }
        }
        _sources = catalog;
        _loading = false;
        _catalogFailed = false;
        // 已不在目录中的源（含未加载过的展开项）把展开状态与焦点一并清掉。
        final removedExpanded = [
          for (final key in _expanded)
            if (!byKey.containsKey(key)) key,
        ];
        _expanded.retainAll(byKey.keys);
        for (final key in removedExpanded) {
          _dropSourceFocus(key);
        }
        if (!catalog.any((source) => source.groups.contains(_group))) {
          _group = '';
        }
        if (active != null) {
          final current = byKey[active.$1];
          if (current == null ||
              previousSources[active.$1]?.source.exploreUrl !=
                  current.source.exploreUrl) {
            _active = null;
            _catalogOrigin = null;
            _showResults = false;
            _dropSourceFocus(active.$1);
          }
        }
        _pendingSourceUrl = null;
        if (target != null) {
          // 定向进入：只展开目标书源并清掉旧结果，
          // 其余书源（含同址异名兄弟源）收起。
          final collapsed = [
            for (final key in _expanded)
              if (key != target.key) key,
          ];
          _expanded
            ..clear()
            ..add(target.key);
          for (final key in collapsed) {
            _dropSourceFocus(key);
          }
          _query.clear();
          _group = '';
          _missingTarget = null;
          // 定向进入（含同源重复「去逛逛」）：一律清掉旧的活动分类、目录来源
          // 与书单结果，并移除旧分类入口焦点。
          _active = null;
          _catalogOrigin = null;
          _showResults = false;
          if (active != null) _dropSourceFocus(active.$1);
        } else if (focusSource != null && focusSource.isNotEmpty) {
          // 定向目标没有可用发现入口：清掉旧结果、残留筛选与展开状态，
          // 避免继续显示上一个源的分类面板 / 书单或被旧筛选挡住目录。
          final staleExpanded = _expanded.toList(growable: false);
          _expanded.clear();
          for (final key in staleExpanded) {
            _dropSourceFocus(key);
          }
          _active = null;
          _catalogOrigin = null;
          _showResults = false;
          if (active != null) _dropSourceFocus(active.$1);
          _query.clear();
          _group = '';
          _missingTarget = _missingTargetLabel(focusSource, sources);
        } else {
          _missingTarget = null;
        }
      });
      final activeCleared = active != null && _active == null;
      if ((hadResults || activeCleared) && !_showResults) {
        _focusAfterBuild(_catalogHeading);
      }
      // 归位焦点后再定位，焦点滚动不会把目标书源顶回目录顶部。
      if (target != null) _revealSource(target.key);

      // 只对当前已展开且仍存在的源按需加载：首次进入不展开任何源，
      // 不自动解析新增源；刷新时强制刷新已展开的源。
      final expandedKeys = _expanded.toList(growable: false);
      if (refreshExpanded) {
        final refreshKeys = [
          for (final key in expandedKeys)
            if (byKey.containsKey(key)) key,
        ];
        // 刷新批次汇总所有成功源后一次性写缓存，避免 K 源 K 次整文件写。
        if (refreshKeys.isNotEmpty) unawaited(_refreshCategories(refreshKeys));
      } else {
        for (final key in expandedKeys) {
          if (!byKey.containsKey(key)) continue;
          if (_categoryStates[key] == null) {
            unawaited(_ensureCategories(key));
          }
        }
      }
    } finally {
      // 任何未预期异常也不能让「正在读取发现书源…」卡死。
      if (mounted && request == _catalogRequest && _loading) {
        setState(() {
          _loading = false;
          _catalogFailed = true;
        });
      }
    }
  }

  /// 作废单个源的全部分类状态与在途请求；代次递增使旧请求完成时被丢弃。
  void _invalidateCategories(String key) {
    _categoryRequests[key] = (_categoryRequests[key] ?? 0) + 1;
    _categoryInflight.remove(key);
    _categoryForceQueued.remove(key);
    _categoryStates.remove(key);
  }

  /// 作废全部分类状态（解析器更换等），保留代次计数避免新旧请求撞号。
  void _invalidateAllCategories() {
    final keys = <String>{
      ..._categoryRequests.keys,
      ..._categoryStates.keys,
      ..._categoryInflight.keys,
    };
    for (final key in keys) {
      _categoryRequests[key] = (_categoryRequests[key] ?? 0) + 1;
    }
    _categoryStates.clear();
    _categoryInflight.clear();
    _categoryForceQueued.clear();
  }

  /// 刷新一批已展开的书源：逐个强制刷新（各自就绪即展示），
  /// 全部结束后校验请求身份，把仍有效的成功结果汇总为一次
  /// [DiscoverCatalogCache.saveAll]。
  Future<void> _refreshCategories(List<String> keys) async {
    final cache = widget.catalogCache;
    if (cache == null) {
      for (final key in keys) {
        unawaited(_ensureCategories(key, forceRefresh: true));
      }
      return;
    }
    final bucket = <DiscoverCacheWrite>[];
    await Future.wait(
      keys.map(
        (key) => _ensureCategories(
          key,
          forceRefresh: true,
          cacheBucket: bucket,
        ).catchError((Object _) {}),
      ),
    );
    if (bucket.isEmpty) return;
    // 落盘前再校验请求身份：等待期间解析器更换、规则变更、书源删除或页面
    // 销毁都会让桶中结果不再是当前展示的分类，这些结果不得写入缓存。
    final valid = [
      for (final write in bucket)
        if (_isCurrentCacheWrite(write)) write,
    ];
    if (valid.isEmpty) return;
    try {
      await cache.saveAll(valid);
    } catch (_) {
      // 缓存写入失败不影响本次展示。
    }
  }

  /// 缓存写入是否仍对应当前展示的分类状态：页面存活、目录项存在且
  /// exploreUrl 指纹一致，并且同一 entries 列表仍是该源就绪态的分类。
  bool _isCurrentCacheWrite(DiscoverCacheWrite write) {
    if (!mounted) return false;
    final key = write.sourceKey;
    final entry = _sourceFor(key);
    if (entry == null ||
        DiscoverCatalogCache.fingerprintOf(entry.source.exploreUrl) !=
            write.fingerprint) {
      return false;
    }
    final state = _categoryStates[key];
    return state != null &&
        state.phase == _CategoryPhase.ready &&
        state.exploreUrl == entry.source.exploreUrl &&
        identical(state.entries, write.entries);
  }

  /// 确保指定书源的分类已加载（按需）：
  /// - 内存已加载（ready/empty/error）直接复用，不重复解析；
  /// - 同源在途请求一律复用同一 Future（无论是否强制刷新）；
  /// - 首次加载先查磁盘缓存（指纹匹配才命中），未命中才联网解析；
  /// - [forceRefresh] 跳过内存与磁盘，强制联网并覆盖缓存；若有在途请求，
  ///   等它完成后再排一次强制刷新（多次强刷共用同一后续请求，不重复解析）。
  /// - [cacheBucket] 非 null 时成功结果写入该批次桶，由调用方统一 [DiscoverCatalogCache.saveAll]。
  Future<void> _ensureCategories(
    String key, {
    bool forceRefresh = false,
    List<DiscoverCacheWrite>? cacheBucket,
  }) {
    final entry = _sourceFor(key);
    if (entry == null) return Future<void>.value();
    final inflight = _categoryInflight[key];
    if (inflight != null) {
      if (!forceRefresh) return inflight;
      final queued = _categoryForceQueued[key];
      if (queued != null) return queued;
      late final Future<void> followUp;
      followUp = inflight.then<void>((_) {}, onError: (Object _) {}).then((
        _,
      ) async {
        // 已被作废（规则变化 / 解析器更换等）的排队刷新直接丢弃。
        if (!identical(_categoryForceQueued[key], followUp)) return;
        _categoryForceQueued.remove(key);
        if (!mounted) return;
        await _ensureCategories(
          key,
          forceRefresh: true,
          cacheBucket: cacheBucket,
        );
      });
      _categoryForceQueued[key] = followUp;
      return followUp;
    }
    if (!forceRefresh) {
      if (_categoryStates[key] != null) return Future<void>.value();
    }
    final future = _loadCategories(
      entry,
      forceRefresh: forceRefresh,
      cacheBucket: cacheBucket,
    );
    _categoryInflight[key] = future;
    unawaited(
      future.whenComplete(() {
        // 只清理本请求自己的在途登记，旧请求不得清掉新请求。
        if (identical(_categoryInflight[key], future)) {
          _categoryInflight.remove(key);
        }
      }),
    );
    return future;
  }

  /// 加载单个书源的分类入口；所有 await 之后都校验请求身份与 mounted。
  Future<void> _loadCategories(
    _DiscoverSource entry, {
    required bool forceRefresh,
    List<DiscoverCacheWrite>? cacheBucket,
  }) async {
    if (!mounted) return;
    final key = entry.key;
    final source = entry.source;
    final exploreUrl = source.exploreUrl;
    final fingerprint = DiscoverCatalogCache.fingerprintOf(exploreUrl);
    final request = (_categoryRequests[key] ?? 0) + 1;
    _categoryRequests[key] = request;
    final previous = _categoryStates[key];
    final fallback = previous != null && previous.hasEntries
        ? previous.entries
        : const <ExploreCategory>[];
    final label = _sourceLogLabel(source, entry.order);
    final cache = widget.catalogCache;

    bool isCurrent() {
      if (!mounted) return false;
      if (_categoryRequests[key] != request) return false;
      final current = _sourceFor(key);
      return current != null && current.source.exploreUrl == exploreUrl;
    }

    void apply(_CategoryState state) {
      if (!isCurrent()) return;
      setState(() {
        _reconcileSelection(key, state);
        _categoryStates[key] = state;
      });
      // 分类到达后面板高度可能变化：仍在等待定位时重新校准滚动。
      if (_pendingReveal == key) _scheduleReveal();
    }

    setState(() {
      _categoryStates[key] = _CategoryState(
        phase: _CategoryPhase.loading,
        exploreUrl: exploreUrl,
        entries: fallback,
      );
    });

    try {
      // 1. 磁盘缓存：仅首次加载读取，指纹匹配且含可用入口才命中。
      if (!forceRefresh && cache != null) {
        List<ExploreCategory>? cached;
        try {
          cached = await cache.loadOne(key, fingerprint: fingerprint);
        } catch (_) {
          cached = null;
        }
        if (!isCurrent()) return;
        if (cached != null && cached.any((item) => !_isHeading(item))) {
          apply(
            _CategoryState(
              phase: _CategoryPhase.ready,
              exploreUrl: exploreUrl,
              entries: cached,
            ),
          );
          return;
        }
      }

      // 2. 未命中：联网解析该源分类。逐源超时 + 有限重试，仅对瞬态错误重试；
      // 请求身份失效（折叠不失效，规则变更 / 新请求 / 页面销毁才失效）后不再重试。
      final outcome = await runWithParserRetry(
        () => widget.parser.parseExploreUrlAsync(source),
        policy: widget.exploreRetryPolicy,
        phase: 'explore',
        shouldRetry: isCurrent,
      );
      if (!isCurrent()) return;
      final error = outcome.error;
      if (error != null) {
        final reason = SourceOperationLog.describeError(error);
        if (fallback.isNotEmpty && error.kind != ParserErrorKind.emptyResult) {
          // 刷新失败但内存中仍有旧分类：局部兜底展示并提示。
          _log.note(
            '发现分类',
            code: '缓存',
            field: label,
            error: error,
            detail: SourceOperationLog.describeError(
              error,
              prefix: '$label 重试${outcome.retries}次后显示缓存',
            ),
            stack: outcome.stackTrace?.toString(),
          );
          apply(
            _CategoryState(
              phase: _CategoryPhase.ready,
              exploreUrl: exploreUrl,
              entries: fallback,
              message: '显示的是缓存，刷新失败: $reason',
            ),
          );
          return;
        }
        if (error.kind == ParserErrorKind.emptyResult) {
          _log.note(
            '发现分类',
            code: '空',
            field: label,
            detail: '$label 没有可展示的发现分类',
          );
          apply(
            _CategoryState(
              phase: _CategoryPhase.empty,
              exploreUrl: exploreUrl,
              message: '该书源没有可展示的发现分类。',
            ),
          );
          return;
        }
        _log.note(
          '发现分类',
          code: '失败',
          field: label,
          error: error,
          detail: SourceOperationLog.describeError(
            error,
            prefix: '$label 重试${outcome.retries}次',
          ),
          stack: outcome.stackTrace?.toString(),
        );
        apply(
          _CategoryState(
            phase: _CategoryPhase.error,
            exploreUrl: exploreUrl,
            message: reason,
          ),
        );
        return;
      }
      if (outcome.retries > 0) {
        _log.note(
          '发现分类',
          code: '重试成功',
          field: label,
          detail: '$label 重试${outcome.retries}次后成功',
        );
      }
      final entries = outcome.value!;
      if (!entries.any((item) => !_isHeading(item))) {
        apply(
          _CategoryState(
            phase: _CategoryPhase.empty,
            exploreUrl: exploreUrl,
            message: '该书源没有可展示的发现分类。',
          ),
        );
        return;
      }
      apply(
        _CategoryState(
          phase: _CategoryPhase.ready,
          exploreUrl: exploreUrl,
          entries: entries,
        ),
      );
      // 写缓存前再次校验请求身份：过期请求不得写入；失败 / 空结果不写。
      if (cache == null || !isCurrent()) return;
      final write = DiscoverCacheWrite(
        sourceKey: key,
        fingerprint: fingerprint,
        entries: entries,
      );
      if (cacheBucket != null) {
        cacheBucket.add(write);
        return;
      }
      // 单源写盘移出加载关键路径：结果已置 ready，排队的强制刷新不必等磁盘
      // I/O；写盘失败忽略，不影响本次展示（批量刷新仍走 cacheBucket 汇总写）。
      unawaited(
        cache.saveAll(<DiscoverCacheWrite>[write]).catchError((Object _) {}),
      );
    } catch (error, stack) {
      if (!isCurrent()) return;
      _log.note(
        '发现分类',
        code: '异常',
        field: label,
        error: error,
        detail: SourceOperationLog.describeError(error, prefix: label),
        stack: stack.toString(),
      );
      final reason = SourceOperationLog.describeError(error);
      apply(
        fallback.isNotEmpty
            ? _CategoryState(
                phase: _CategoryPhase.ready,
                exploreUrl: exploreUrl,
                entries: fallback,
                message: '显示的是缓存，刷新失败: $reason',
              )
            : _CategoryState(
                phase: _CategoryPhase.error,
                exploreUrl: exploreUrl,
                message: reason,
              ),
      );
    }
  }

  /// 分类结果变化后校准当前选择：入口消失、重排或地址变化时清理失效选择与焦点。
  /// 调用时 [_categoryStates] 中仍是本次加载前的状态（含兜底旧分类）。
  void _reconcileSelection(String key, _CategoryState next) {
    final active = _active;
    if (active == null || active.$1 != key) return;
    final previous = _categoryStates[key];
    final entries = next.entries;
    final index = active.$2;
    final usable =
        next.phase == _CategoryPhase.ready &&
        index >= 0 &&
        index < entries.length &&
        !_isHeading(entries[index]) &&
        _unavailableReason(entries[index]) == null;
    var keep = usable;
    if (keep) {
      final previousEntries = previous != null && previous.hasEntries
          ? previous.entries
          : null;
      if (previousEntries == null || previousEntries.isEmpty) {
        // 上一次没有可用分类可比对（如首次加载/空态）：按索引保留可能错位，
        // 保守清掉选择，让用户重新选择。
        keep = false;
      } else {
        final before = index < previousEntries.length
            ? previousEntries[index]
            : null;
        if (before == null || !_sameCategory(before, entries[index])) {
          keep = false;
        }
      }
    }
    if (keep) return;
    final wasShowing = _showResults;
    _active = null;
    if (_catalogOrigin?.$1 == key) _catalogOrigin = null;
    _showResults = false;
    _dropSourceFocus(key);
    if (wasShowing && !_showResults) _focusAfterBuild(_catalogHeading);
  }

  /// 入口身份（标题 / 地址 / 类型 / 动作）一致才视为同一分类入口。
  bool _sameCategory(ExploreCategory a, ExploreCategory b) {
    return a.title == b.title &&
        a.url == b.url &&
        a.type == b.type &&
        a.action == b.action;
  }

  /// 移除某个源已失效的分类 / 图库选择器焦点节点；节点先退役，页面销毁时统一释放，
  /// 避免在当前帧仍被树引用时提前 dispose。
  void _dropSourceFocus(String key) {
    _entryFocus.removeWhere((identity, node) {
      if (identity.$1 != key) return false;
      _retiredFocus.add(node);
      return true;
    });
    _pickerFocus.removeWhere((identity, node) {
      if (identity.$1 != key) return false;
      _retiredFocus.add(node);
      return true;
    });
  }

  /// 移除全部书源已失效的分类 / 图库选择器焦点节点（解析器更换等全量作废场景）。
  void _dropAllSourceFocus() {
    final keys = <String>{
      for (final identity in _entryFocus.keys) identity.$1,
      for (final identity in _pickerFocus.keys) identity.$1,
    };
    for (final key in keys) {
      _dropSourceFocus(key);
    }
  }

  /// 发现日志里的书源标识：序号 + 书源名（不含地址与规则）。
  String _sourceLogLabel(BookSource source, int index) {
    final name = source.bookSourceName.trim();
    return '#${index + 1} ${name.isEmpty ? '未命名书源' : name}';
  }

  /// 定向目标缺少发现入口时的可读名称。
  String _missingTargetLabel(String key, List<BookSource> sources) {
    for (final source in sources) {
      if (source.sourceKey != key) continue;
      final name = source.bookSourceName.trim();
      if (name.isNotEmpty) return name;
    }
    final host = Uri.tryParse(key)?.host ?? '';
    return host.isEmpty ? key : host;
  }

  void _focusAfterBuild(
    FocusNode node, {
    bool scrollToTop = false,
    FocusNode? fallback,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final usable = node.canRequestFocus && node.context?.mounted == true;
      final target = usable ? node : fallback;
      if (target == null || !target.canRequestFocus) return;
      final focusContext = target.context;
      if (focusContext == null) return;
      if (scrollToTop) {
        final position = Scrollable.maybeOf(focusContext)?.position;
        if (position != null &&
            position.hasContentDimensions &&
            position.pixels != position.minScrollExtent) {
          position.jumpTo(position.minScrollExtent);
        }
      }
      target.requestFocus();
    });
  }

  void _choose(
    _DiscoverSource source,
    int index, {
    bool fromCatalog = false,
    bool narrow = true,
    String? pickerFocus,
  }) {
    final next = (source.key, index);
    if (_missingTarget != null) {
      setState(() => _missingTarget = null);
    }
    if (_active == next) {
      // 重复激活已选分类：不重建书单，仅恢复结果区可见并归位焦点，双栏不再滚回顶部。
      final restore = !_showResults || (fromCatalog && _catalogOrigin != next);
      if (restore) {
        setState(() {
          if (fromCatalog) _catalogOrigin = next;
          _expanded.add(source.key);
          _showResults = true;
        });
      }
      if (fromCatalog) _focusAfterBuild(_resultHeading, scrollToTop: narrow);
      return;
    }
    setState(() {
      _active = next;
      if (fromCatalog) _catalogOrigin = next;
      _expanded.add(source.key);
      _showResults = true;
    });
    if (fromCatalog) {
      _focusAfterBuild(_resultHeading, scrollToTop: true);
    } else if (pickerFocus != null) {
      final node = _pickerFocus[(source.key, pickerFocus)];
      _focusAfterBuild(node ?? _resultHeading, fallback: _resultHeading);
    }
  }

  void _returnToCatalog() {
    setState(() => _showResults = false);
    final origin = _entryFocus[_catalogOrigin];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _showResults) return;
      if (origin != null && origin.context != null && origin.canRequestFocus) {
        origin.requestFocus();
      } else {
        _catalogHeading.requestFocus();
      }
    });
  }

  void _clearFilters() {
    setState(() {
      _query.clear();
      _group = '';
    });
  }

  Widget _sourceFilters(ModuPalette palette, List<String> groups) {
    return Row(
      children: [
        Expanded(
          flex: 3,
          child: TextField(
            controller: _query,
            style: const TextStyle(fontSize: 12),
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '筛选书源名',
              floatingLabelBehavior: FloatingLabelBehavior.never,
              constraints: BoxConstraints(minHeight: kModuMinTapTarget),
              contentPadding: EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 12,
              ),
              border: OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: Semantics(
            label: '发现书源分组',
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: palette.surface,
                border: Border.all(color: palette.line),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: _group,
                    isExpanded: true,
                    style: TextStyle(fontSize: 12, color: palette.text),
                    iconSize: 18,
                    borderRadius: BorderRadius.circular(8),
                    onChanged: (group) {
                      if (group != null) setState(() => _group = group);
                    },
                    items: [
                      const DropdownMenuItem(value: '', child: Text('全部分组')),
                      for (final group in groups)
                        DropdownMenuItem(
                          value: group,
                          child: Text(group, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _withLog(Widget status) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        status,
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SourceLogButton(log: _log),
          ),
        ),
      ],
    );
  }

  Widget _catalogStatus(List<_DiscoverSource> matches) {
    if (_loading) {
      return RegionStatus(
        kind: RegionStatusKind.loading,
        message: '正在读取发现书源…',
        returnFocusNode: _catalogHeading,
      );
    }
    if (_catalogFailed) {
      return _withLog(
        RegionStatus(
          kind: RegionStatusKind.error,
          message: '发现书源读取失败',
          description: '暂时无法读取书源目录，请稍后重试。',
          cacheNote: _sources.isNotEmpty ? '已保留上次读取的目录。' : null,
          onAction: () => unawaited(_refreshCatalog()),
          returnFocusNode: _catalogHeading,
        ),
      );
    }
    final missing = _missingTarget;
    if (missing != null) {
      return _withLog(
        RegionStatus(
          kind: RegionStatusKind.empty,
          message: '目标书源没有可用的发现入口',
          description: '「$missing」未开启发现或未配置发现地址，请检查该书源的发现规则，或在书源管理中重新进入。',
          actionLabel: '刷新目录',
          onAction: () => unawaited(_refreshCatalog()),
          returnFocusNode: _catalogHeading,
        ),
      );
    }
    if (_sources.isEmpty) {
      return _withLog(
        RegionStatus(
          kind: RegionStatusKind.empty,
          message: '还没有可展示的发现书源',
          description: '添加带有发现入口的书源，或在书源管理中开启发现。',
          actionLabel: widget.onManageSources == null ? null : '管理书源',
          onAction: widget.onManageSources,
          returnFocusNode: _catalogHeading,
        ),
      );
    }
    if (matches.isEmpty) {
      return _withLog(
        RegionStatus(
          kind: RegionStatusKind.empty,
          message: '没有匹配的书源',
          description: '试试更短的名称或其他分组。',
          actionLabel: '清除筛选',
          onAction: _clearFilters,
          returnFocusNode: _catalogHeading,
        ),
      );
    }
    return RegionStatus(
      kind: RegionStatusKind.idle,
      returnFocusNode: _catalogHeading,
    );
  }

  Widget _catalog(bool narrow, bool phone, ModuPalette palette) {
    final groups = <String>{for (final source in _sources) ...source.groups}
        .toList();
    final query = _query.text.trim().toLowerCase();
    final matches = _sources.where((source) {
      return source.name.toLowerCase().contains(query) &&
          (_group.isEmpty || source.groups.contains(_group));
    }).toList();
    _visibleSources = matches;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '发现书源目录',
      child: RefreshIndicator(
        onRefresh: _refreshCatalog,
        color: palette.green,
        backgroundColor: palette.paper,
        child: CustomScrollView(
          primary: false,
          controller: _catalogScroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                key: _catalogHeaderKey,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (widget.onOpenMenu != null) ...[
                        ModuAction(
                          key: const ValueKey<String>('discover-menu-button'),
                          label: '打开导航菜单',
                          onPressed: widget.onOpenMenu!,
                          child: Center(
                            widthFactor: 1,
                            child: Icon(
                              Icons.menu_rounded,
                              size: 20,
                              color: palette.green,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Focus(
                          focusNode: _catalogHeading,
                          child: Semantics(
                            header: true,
                            child: Text(
                              '发现书源',
                              style: _titleStyle(palette, 21),
                            ),
                          ),
                        ),
                      ),
                      if (widget.catalogCache != null)
                        ModuAction(
                          label: '刷新发现目录',
                          onPressed: () => unawaited(_refreshCatalog()),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Center(
                              widthFactor: 1,
                              child: Text(
                                '刷新',
                                style: TextStyle(
                                  color: palette.green,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ),
                        ),
                      SourceLogButton(log: _log, compact: true),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _sourceFilters(palette, groups),
                  if (matches.isNotEmpty)
                    Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Semantics(
                              liveRegion: !_loading && !_catalogFailed,
                              child: Text(
                                '${matches.length} / ${_sources.length} 个发现书源',
                                style: TextStyle(
                                  color: palette.muted,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (_group.isNotEmpty || query.isNotEmpty)
                          ModuAction(
                            label: '清除筛选',
                            onPressed: () {
                              _clearFilters();
                              _focusAfterBuild(_catalogHeading);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Center(
                                widthFactor: 1,
                                child: Text(
                                  '清除筛选',
                                  style: TextStyle(
                                    color: palette.green,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  _catalogStatus(matches),
                ],
              ),
            ),
            SliverOpacity(
              opacity: _loading ? .65 : 1,
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) =>
                      _sourcePanel(matches[index], narrow, phone, palette),
                  childCount: matches.length,
                  findChildIndexCallback: (key) {
                    final index = matches.indexWhere(
                      (source) => ValueKey(source.key) == key,
                    );
                    return index < 0 ? null : index;
                  },
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
          ],
        ),
      ),
    );
  }

  Widget _sourcePanel(
    _DiscoverSource entry,
    bool narrow,
    bool phone,
    ModuPalette palette,
  ) {
    final expanded = _expanded.contains(entry.key);
    final selected = _active?.$1 == entry.key;
    // 目录行只显示名称与分组；不再展示 / 播报入口数量（分类按需加载）。
    final detail = entry.groupLabel;
    final showSearch = widget.onSearchSource != null && entry.source.enabled;
    final searchUnavailable = showSearch
        ? sourceSearchUnavailableReason(
            entry.source,
            staticExternal: entry.staticExternal,
          )
        : null;
    return DecoratedBox(
      key: ValueKey(entry.key),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: palette.line)),
      ),
      child: Column(
        children: [
          MergeSemantics(
            child: Semantics(
              expanded: expanded,
              selected: selected,
              child: ModuAction(
                key: _panelAnchors.putIfAbsent(entry.key, GlobalKey.new),
                label: '${entry.name}，$detail',
                onPressed: () => _toggleSource(entry),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 12,
                    horizontal: 4,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 40,
                        decoration: BoxDecoration(
                          color: selected ? palette.greenSoft : palette.surface,
                          border: Border.all(color: palette.line),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(
                          Icons.menu_book_outlined,
                          size: 18,
                          color: palette.green,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(entry.name, style: _titleStyle(palette, 16)),
                            Text(
                              detail,
                              style: TextStyle(
                                color: palette.muted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        expanded
                            ? Icons.keyboard_arrow_down
                            : Icons.chevron_right,
                        size: 18,
                        color: expanded ? palette.green : palette.muted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _categoryPanel(entry, narrow, phone, palette),
            ),
          if (expanded && showSearch && searchUnavailable != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                searchUnavailable,
                style: TextStyle(color: palette.muted),
              ),
            ),
          if (expanded && showSearch && searchUnavailable == null)
            Align(
              alignment: Alignment.centerLeft,
              child: ModuAction(
                label: '在这个书源里搜书',
                onPressed: () => widget.onSearchSource?.call(entry.source),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    '在这个书源里搜书',
                    style: TextStyle(color: palette.green),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 展开 / 收起书源面板：展开时才触发该源分类加载；折叠不取消有效在途请求。
  void _toggleSource(_DiscoverSource entry) {
    final expanding = !_expanded.contains(entry.key);
    setState(() {
      if (expanding) {
        _expanded.add(entry.key);
      } else {
        _expanded.remove(entry.key);
        if (_pendingReveal == entry.key) _pendingReveal = null;
      }
    });
    if (expanding) unawaited(_ensureCategories(entry.key));
  }

  /// 源面板内的分类区域：loading / ready / empty / error 全部局部展示，
  /// 失败与空态带「重试」，缓存兜底带提示，均不影响目录级状态。
  Widget _categoryPanel(
    _DiscoverSource entry,
    bool narrow,
    bool phone,
    ModuPalette palette,
  ) {
    final state = _categoryStates[entry.key];
    final phase = state?.phase ?? _CategoryPhase.idle;
    if (phase == _CategoryPhase.idle) {
      // 展开即触发加载；理论上不会停留在 idle，兜底显示 loading 占位。
      return RegionStatus(
        kind: RegionStatusKind.loading,
        message: '正在加载分类…',
        returnFocusNode: _catalogHeading,
      );
    }
    final entries = state!.entries;
    if (phase == _CategoryPhase.loading && !state.hasEntries) {
      return RegionStatus(
        kind: RegionStatusKind.loading,
        message: '正在加载分类…',
        returnFocusNode: _catalogHeading,
      );
    }
    if (phase == _CategoryPhase.empty) {
      return _categoryNotice(
        entry,
        message: '没有可展示的发现分类',
        description: '请检查该书源的发现规则，或重试。',
        palette: palette,
        showRetry: true,
        liveRegion: true,
      );
    }
    if (phase == _CategoryPhase.error) {
      return _categoryNotice(
        entry,
        message: '分类加载失败',
        description: state.message,
        palette: palette,
        showRetry: true,
        liveRegion: true,
      );
    }
    // ready，或刷新中仍有旧分类：展示分类入口，刷新中附带进度提示。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (phase == _CategoryPhase.loading)
          RegionStatus(
            kind: RegionStatusKind.loading,
            message: '正在刷新分类…',
            returnFocusNode: _catalogHeading,
          ),
        if (state.message != null)
          _categoryNotice(
            entry,
            message: state.message!,
            palette: palette,
            showRetry: true,
            liveRegion: true,
          ),
        _CategoryGrid(
          entries: entries,
          narrow: narrow,
          phone: phone,
          buildEntry: (index) {
            final category = entries[index];
            if (_isHeading(category)) {
              return Semantics(
                header: true,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.greenSoft,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: Text(
                      _entryTitle(category),
                      style: TextStyle(color: palette.green, fontSize: 11),
                    ),
                  ),
                ),
              );
            }
            final identity = (entry.key, index);
            final unavailable = _unavailableReason(category);
            final action = category.isButton;
            return _DiscoverChoice(
              label: _entryTitle(category),
              selected: _active == identity,
              reason: unavailable,
              action: action,
              focusNode: unavailable == null
                  ? _entryFocus.putIfAbsent(identity, () => FocusNode())
                  : null,
              onPressed: unavailable == null
                  ? () =>
                        _choose(entry, index, fromCatalog: true, narrow: narrow)
                  : null,
            );
          },
        ),
      ],
    );
  }

  /// 源面板内的局部提示（空态 / 失败 / 缓存兜底），带「重试」。
  Widget _categoryNotice(
    _DiscoverSource entry, {
    required String message,
    String? description,
    required ModuPalette palette,
    required bool showRetry,
    bool liveRegion = false,
  }) {
    final details = description?.trim() ?? '';
    final textBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          message,
          style: TextStyle(color: palette.text, fontSize: 12, height: 1.5),
        ),
        if (details.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              details,
              style: TextStyle(color: palette.muted, fontSize: 11, height: 1.5),
            ),
          ),
      ],
    );
    final announcement = liveRegion
        ? Semantics(
            container: true,
            liveRegion: true,
            label: details.isEmpty ? message : '$message\n$details',
            child: ExcludeSemantics(child: textBlock),
          )
        : textBlock;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          announcement,
          if (showRetry)
            Align(
              alignment: Alignment.centerLeft,
              child: ModuAction(
                label: '重试',
                onPressed: () =>
                    unawaited(_ensureCategories(entry.key, forceRefresh: true)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  child: Text(
                    '重试',
                    style: TextStyle(color: palette.green, fontSize: 12),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _backAction(ModuPalette palette, {required bool breadcrumb}) {
    final label = breadcrumb ? '发现' : '书源目录';
    return ModuAction(
      label: label,
      outlined: !breadcrumb,
      onPressed: _returnToCatalog,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: breadcrumb ? 0 : 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!breadcrumb) ...[
              Icon(Icons.arrow_back, size: 16, color: palette.green),
              const SizedBox(width: 6),
            ],
            Text(label, style: TextStyle(color: palette.green, fontSize: 12)),
          ],
        ),
      ),
    );
  }

  Widget _results(bool narrow, double contentWidth, ModuPalette palette) {
    final active = _active;
    final entry = _sourceFor(active?.$1);
    if (active == null || entry == null) {
      return SingleChildScrollView(
        child: RegionStatus(
          kind: RegionStatusKind.idle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 26),
            child: Text(
              '选择一个书源分类查看书单。',
              style: TextStyle(color: palette.muted),
            ),
          ),
        ),
      );
    }

    final index = active.$2;
    // 取分类前校验按需加载状态与索引：刷新中保留旧分类，失效时给出局部提示。
    final state = _categoryStates[entry.key];
    if (state == null ||
        (state.phase == _CategoryPhase.loading && !state.hasEntries)) {
      return SingleChildScrollView(
        child: RegionStatus(
          kind: RegionStatusKind.loading,
          message: '正在加载分类…',
          returnFocusNode: _resultHeading,
        ),
      );
    }
    final entries = state.entries;
    if (index < 0 ||
        index >= entries.length ||
        _isHeading(entries[index]) ||
        _unavailableReason(entries[index]) != null) {
      return SingleChildScrollView(
        child: RegionStatus(
          kind: RegionStatusKind.idle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 26),
            child: Text(
              '这个分类暂时不可用，请在分类入口中重新选择。',
              style: TextStyle(color: palette.muted),
            ),
          ),
        ),
      );
    }
    final source = entry.source;
    final category = entries[index];
    final header = _resultHeader(
      entry,
      entries,
      category,
      index,
      narrow,
      palette,
      showPicker: !entry.staticExternal,
    );
    if (entry.staticExternal) {
      return Semantics(
        container: true,
        explicitChildNodes: true,
        label: '当前书源的书单',
        child: Focus(
          focusNode: _resultHeading,
          skipTraversal: true,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                header,
                RegionStatus(
                  kind: RegionStatusKind.empty,
                  message: '入口已记录，尚未连接书源',
                  description:
                      '“${_entryTitle(category)}”来自你导入的静态配置，当前不会执行书源规则，因而没有可展示的联网书籍。',
                  returnFocusNode: _resultHeading,
                ),
              ],
            ),
          ),
        ),
      );
    }
    final isImage = readingKindOf(source) == SourceReadingKind.image;
    final parser = widget.parser;
    final isInShelf = widget.isInShelf;
    final firstPageUrl = _expandedCategoryUrl(source, category, 1);
    final secondPageUrl = _expandedCategoryUrl(source, category, 2);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '当前书源的书单',
      child: Focus(
        focusNode: _resultHeading,
        skipTraversal: true,
        child: CategoryBookList(
          key: ValueKey((active, _selectionRevision, entry.requestConfig)),
          sourceName: entry.name,
          workspaceWidth: contentWidth,
          ranked: _isRanked(category),
          hasPageTemplate:
              category.isDynamicUrl ||
              (firstPageUrl != null &&
                  secondPageUrl != null &&
                  firstPageUrl != secondPageUrl),
          usePager: isImage,
          pageUrl: isImage
              ? (page) => _categoryAddressPreview(
                  _expandedCategoryUrl(source, category, page),
                  baseUrl: source.bookSourceUrl,
                )
              : null,
          loadPage: (page) => _log.run(
            '发现书单',
            () => parser.exploreBooks(source, category, page: page),
          ),
          onOpenBook: (book) => widget.onOpenBook(book, source),
          isInShelf: isInShelf == null
              ? null
              : (book) => isInShelf(book, source),
          onBack: _returnToCatalog,
          returnFocusNode: _resultHeading,
          header: header,
          logButton: SourceLogButton(log: _log),
        ),
      ),
    );
  }

  Widget _resultHeader(
    _DiscoverSource entry,
    List<ExploreCategory> entries,
    ExploreCategory category,
    int index,
    bool narrow,
    ModuPalette palette, {
    required bool showPicker,
  }) {
    // 图库派生组合按当前分类列表即时生成，分类刷新变化后不会保留旧模型。
    final comic =
        showPicker && readingKindOf(entry.source) == SourceReadingKind.image
        ? _ComicCombinations(entries)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (narrow) _backAction(palette, breadcrumb: false),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            _backAction(palette, breadcrumb: true),
            ExcludeSemantics(
              child: Icon(Icons.chevron_right, size: 15, color: palette.muted),
            ),
            Text(
              entry.name,
              style: TextStyle(color: palette.muted, fontSize: 12),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    _entryTitle(category),
                    style: _titleStyle(palette, 24),
                  ),
                ),
              ),
              SourceLogButton(log: _log, compact: true),
            ],
          ),
        ),
        if (showPicker &&
            comic != null &&
            comic.combinations.containsKey(index))
          _ComicPicker(
            model: comic,
            active: index,
            focusNodeFor: (key) =>
                _pickerFocus.putIfAbsent((entry.key, key), () => FocusNode()),
            onSelect: (next, focusKey) =>
                _choose(entry, next, pickerFocus: focusKey),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final windowWidth = MediaQuery.sizeOf(context).width;
    final phone = windowWidth < 600;
    final inset = phone
        ? (windowWidth < 360 ? 16.0 : 20.0)
        : windowWidth < 1200
        ? 30.0
        : (windowWidth * .038).clamp(28.0, 64.0).toDouble();
    // 视觉规范 §17.3：安全区由 MediaQuery 统一读取一次再向下传递；padding 为 0
    // （桌面 / Web）时不留额外间距，只让出刘海 / 手势条本身的高度。
    final safePadding = MediaQuery.paddingOf(context);
    final topSafe = safePadding.top;
    final bottomSafe = safePadding.bottom;
    return ColoredBox(
      color: palette.paper,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final workspaceWidth = constraints.maxWidth;
          // 断点按内容宽度 C 判断（规范 visual-spec §4），C 为扣除两侧 inset 后的宽度。
          final contentWidth = math.min(workspaceWidth, 1416.0) - 2 * inset;
          final narrow = contentWidth <= 760;
          final compact = contentWidth <= 990;
          final columnWidth = narrow ? null : (compact ? 245.0 : 300.0);
          final gap = compact ? 24.0 : 35.0;
          final showCatalog = !narrow || !_showResults;
          final showResults = !narrow || _showResults;
          return Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: math.min(workspaceWidth, 1416.0),
              child: Padding(
                // 顶部让出状态栏（否则顶栏按钮压在状态栏里），底部让出手势条，
                // 两列 Positioned 随之内缩；安全区为 0 时等同于原布局。
                padding: EdgeInsets.fromLTRB(inset, topSafe, inset, bottomSafe),
                child: Stack(
                  children: [
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: 0,
                      right: narrow ? 0 : null,
                      width: columnWidth,
                      child: ExcludeFocus(
                        excluding: !showCatalog,
                        child: Visibility(
                          visible: showCatalog,
                          maintainState: true,
                          child: _catalog(narrow, phone, palette),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: (columnWidth ?? 0) + (narrow ? 0 : gap),
                      right: 0,
                      child: ExcludeFocus(
                        excluding: !showResults,
                        child: Visibility(
                          visible: showResults,
                          maintainState: true,
                          child: Container(
                            decoration: BoxDecoration(
                              border: narrow
                                  ? null
                                  : Border(
                                      left: BorderSide(color: palette.line),
                                    ),
                            ),
                            padding: EdgeInsets.only(left: narrow ? 0 : gap),
                            child: _results(narrow, contentWidth, palette),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DiscoverSource {
  _DiscoverSource(
    this.source, {
    required this.order,
    this.staticExternal = false,
  });

  final BookSource source;

  /// 原仓库序号（仅用于发现日志定位，不含地址与规则）。
  final int order;
  final bool staticExternal;

  /// 真实请求地址（解析、展示、请求用）。
  String get url => source.bookSourceUrl;

  /// 稳定书源身份键（同址异名用于区分）。
  String get key => source.sourceKey;
  String get name {
    final label = source.bookSourceName.trim();
    if (label.isNotEmpty) return label;
    final host = Uri.tryParse(url)?.host ?? '';
    return host.isEmpty ? '未命名书源' : host;
  }

  late final List<String> groups = () {
    final labels = (source.bookSourceGroup ?? '')
        .split(RegExp(r'[,，;；\n]'))
        .map((label) => label.trim())
        .where((label) => label.isNotEmpty)
        .toSet();
    return labels.isEmpty ? ['未分组'] : labels.toList();
  }();
  String get groupLabel => groups.join('、');
  late final String requestConfig = jsonEncode([
    source.ruleExplore.toJson(),
    source.header,
    source.enabledCookieJar,
    source.concurrentRate,
    source.bookSourceType,
  ]);
}

enum _CategoryPhase { idle, loading, ready, empty, error }

/// 单个书源分类入口的按需加载状态（按 sourceKey 存放，缺省即 idle）。
class _CategoryState {
  const _CategoryState({
    required this.phase,
    required this.exploreUrl,
    this.entries = const <ExploreCategory>[],
    this.message,
  });

  final _CategoryPhase phase;

  /// 本次状态对应的 exploreUrl；规则变化后与目录项不一致即作废。
  final String? exploreUrl;

  /// 已就绪 / 刷新中兜底的分类入口；失败或空态时为空。
  final List<ExploreCategory> entries;

  /// 局部提示（失败原因或「显示的是缓存，刷新失败」）。
  final String? message;

  bool get hasEntries => entries.any((entry) => !_isHeading(entry));
}

bool _isHeading(ExploreCategory category) =>
    category.type == ExploreEntryType.title || category.isGroupHeader;

String _entryTitle(ExploreCategory category) {
  if (category.title.trim().isNotEmpty) return category.title;
  return _categoryAddressPreview(category.url) ?? '未命名分类';
}

String? _unavailableReason(ExploreCategory category) {
  if (category.isButton) return '此维护操作需要脚本支持。';
  // 动态分类地址（`@js:` / `<js>` / `javascript:` 开头）在选择后由书单
  // 加载阶段求值得到真实地址，这里不再预判为不可用。
  if (category.url.trim().isEmpty) return '此分类缺少发现地址。';
  return null;
}

bool _isRanked(ExploreCategory category) {
  final flag = category.infoFields['rank']?.toLowerCase();
  return switch (flag) {
    'true' || '1' => true,
    'false' || '0' => false,
    _ => category.title.contains('排行') || category.title.trim().endsWith('榜'),
  };
}

String? _expandedCategoryUrl(
  BookSource source,
  ExploreCategory category,
  int page,
) {
  // 动态分类地址在加载书单时由 parser 求值；同步预展开不执行脚本，返回
  // null（仅用于分页模板探测与地址预览），也不调用会抛异常的 pageUrl。
  if (category.isDynamicUrl) return null;
  try {
    return category.pageUrl(page, bookSourceUrl: source.bookSourceUrl);
  } on DynamicUrlTemplateException {
    return null;
  }
}

String? _categoryAddressPreview(String? url, {String? baseUrl}) {
  if (url == null ||
      url.trim().isEmpty ||
      url.contains('{{') ||
      isDynamicScriptUrlTemplate(url)) {
    return null;
  }
  try {
    final address = splitUrlOptions(url, phase: 'explore').url;
    return baseUrl == null ? address : resolveUrl(baseUrl, address);
  } on ParserException {
    return null;
  } on FormatException {
    return null;
  }
}

TextStyle _titleStyle(ModuPalette palette, double size) => TextStyle(
  color: palette.ink,
  fontSize: size,
  fontWeight: FontWeight.w600,
  fontFamily: kReaderSerifFallback.first,
  fontFamilyFallback: kReaderSerifFallback,
);

class _CategoryGrid extends StatelessWidget {
  const _CategoryGrid({
    required this.entries,
    required this.narrow,
    required this.phone,
    required this.buildEntry,
  });

  final List<ExploreCategory> entries;
  final bool narrow;
  final bool phone;
  final Widget Function(int index) buildEntry;

  double _contentWidth(BuildContext context, ExploreCategory entry) {
    final label = TextPainter(
      text: TextSpan(
        text: _entryTitle(entry),
        style: DefaultTextStyle.of(context).style
            .copyWith(fontSize: 11, fontWeight: FontWeight.w600),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = label.width + 14;
    label.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final gap = narrow ? (phone ? 7.0 : 8.0) : 6.0;
    final weighted =
        !narrow &&
        entries.any((entry) {
          final layout = entry.layout;
          return _basisPercent(layout) > 0 || _growth(layout) != null;
        });
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final third = math.max(0.0, (width - 2 * gap) / 3);
        final items = <Widget>[];
        final line = <({int index, double basis, double grow})>[];
        var used = 0.0;

        void flush() {
          final totalGrow = line.fold<double>(
            0,
            (sum, item) => sum + item.grow,
          );
          final remaining = math.max(0.0, width - used);
          for (final item in line) {
            final share = totalGrow > 0 ? item.grow / totalGrow : 0.0;
            items.add(
              SizedBox(
                key: ValueKey(item.index),
                width: item.basis + remaining * share,
                child: buildEntry(item.index),
              ),
            );
          }
          line.clear();
          used = 0;
        }

        for (var i = 0; i < entries.length; i++) {
          final entry = entries[i];
          final layout = entry.layout;
          final percent = _basisPercent(layout);
          if (_isHeading(entry) || layout.wrapBefore == true || percent >= 1) {
            if (line.isNotEmpty) flush();
            items.add(
              SizedBox(key: ValueKey(i), width: width, child: buildEntry(i)),
            );
            continue;
          }
          final basis = switch (percent) {
            _ when narrow => third,
            _ when percent > 0 => width * percent - gap * (1 - percent),
            _ => _contentWidth(context, entry),
          };
          final clamped = math.min(width, math.max(kModuMinTapTarget, basis));
          if ((!weighted && line.length == 3) ||
              (line.isNotEmpty && used + gap + clamped > width + .0001)) {
            flush();
          }
          line.add((
            index: i,
            basis: clamped,
            grow: narrow ? 0 : (_growth(layout) ?? 1),
          ));
          used += clamped + (line.length > 1 ? gap : 0);
        }
        if (line.isNotEmpty) flush();
        return Wrap(spacing: gap, runSpacing: gap, children: items);
      },
    );
  }

  static double _basisPercent(ExploreLayout layout) {
    final value = layout.flexBasisPercent;
    return value != null && value.isFinite && value > 0 ? value : 0;
  }

  static double? _growth(ExploreLayout layout) {
    final value = layout.flexGrow;
    return value != null && value.isFinite && value >= 0 ? value : null;
  }
}

class _DiscoverChoice extends StatelessWidget {
  const _DiscoverChoice({
    super.key,
    required this.label,
    required this.onPressed,
    this.selected = false,
    this.pill = false,
    this.action = false,
    this.reason,
    this.focusNode,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool selected;
  final bool pill;
  final bool action;
  final String? reason;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final darkFill = selected && !pill;
    final button = OutlinedButton(
      focusNode: focusNode,
      onPressed: onPressed,
      style:
          OutlinedButton.styleFrom(
            minimumSize: const Size(kModuMinTapTarget, kModuMinTapTarget),
            padding: EdgeInsets.symmetric(
              horizontal: pill ? 13 : 6,
              vertical: 4,
            ),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.standard,
            backgroundColor: darkFill
                ? palette.green
                : (selected ? palette.greenSoft : palette.surface),
            disabledBackgroundColor: palette.soft,
            foregroundColor: darkFill ? palette.onGreen : palette.green,
            disabledForegroundColor: palette.muted,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(pill ? 20 : 8),
            ),
            textStyle: TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
            animationDuration: Duration.zero,
          ).copyWith(
            side: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.focused)) {
                return BorderSide(
                  color: palette.accent,
                  width: kModuFocusWidth,
                );
              }
              return BorderSide(
                color: action
                    ? palette.accent
                    : (selected ? palette.green : palette.line),
              );
            }),
          ),
      child: Text(label, textAlign: TextAlign.center),
    );
    final explanation = reason;
    if (explanation == null) {
      return MergeSemantics(
        child: Semantics(selected: selected, child: button),
      );
    }
    return Tooltip(
      excludeFromSemantics: true,
      message: explanation,
      child: Semantics(
        container: true,
        button: true,
        enabled: onPressed != null,
        selected: onPressed == null ? null : selected,
        label: '$label，$explanation',
        excludeSemantics: true,
        child: button,
      ),
    );
  }
}

class _ComicRegion {
  _ComicRegion(this.label);

  final String label;
  final genres = <int, String>{};
}

class _ComicCombinations {
  _ComicCombinations(List<ExploreCategory> entries) {
    var status = '全部';
    for (var i = 0; i < entries.length; i++) {
      final category = entries[i];
      if (_isHeading(category)) {
        status = _entryTitle(category);
        continue;
      }
      if (_unavailableReason(category) != null ||
          !_tagPattern.hasMatch(category.url)) {
        continue;
      }
      final region = _regionPattern.firstMatch(category.url)?.group(1);
      if (region == null) continue;
      final title = _entryTitle(category);
      final separator = math.max(
        title.lastIndexOf('-'),
        title.lastIndexOf('－'),
      );
      final label = separator > 0
          ? title.substring(separator + 1).trim()
          : '全部';
      final genre = separator > 0
          ? title.substring(0, separator).trim()
          : title;
      final regions = statuses.putIfAbsent(status, () => {});
      final items = regions.putIfAbsent(region, () => _ComicRegion(label));
      items.genres[i] = genre;
      combinations[i] = (status, region);
    }
  }

  static final _regionPattern = RegExp(r'region(\d+)', caseSensitive: false);
  static final _tagPattern = RegExp(r'tag(\d+)', caseSensitive: false);
  final statuses = <String, Map<String, _ComicRegion>>{};
  final combinations = <int, (String, String)>{};
}

class _ComicPicker extends StatelessWidget {
  const _ComicPicker({
    required this.model,
    required this.active,
    required this.onSelect,
    this.focusNodeFor,
  });

  final _ComicCombinations model;
  final int active;
  final void Function(int index, String? focusKey) onSelect;
  final FocusNode? Function(String key)? focusNodeFor;

  void _pick(int index, String focusKey) {
    final node = focusNodeFor?.call(focusKey);
    final fromKeyboard = node?.hasPrimaryFocus ?? false;
    onSelect(index, fromKeyboard ? focusKey : null);
  }

  Widget _dimension(String label, List<Widget> choices, ModuPalette palette) {
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: label,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 34,
            height: kModuMinTapTarget,
            child: Align(
              alignment: Alignment.centerLeft,
              child: ExcludeSemantics(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 11, color: palette.muted),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Wrap(spacing: 6, runSpacing: 6, children: choices)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final (status, region) = model.combinations[active]!;
    final regions = model.statuses[status]!;
    final genres = regions[region]!.genres;
    final regionCount = model.statuses.values
        .expand((items) => items.keys)
        .toSet()
        .length;
    final genreCount = model.statuses.values
        .expand((items) => items.values)
        .expand((area) => area.genres.values)
        .toSet()
        .length;
    return Container(
      margin: const EdgeInsets.only(top: 3, bottom: 16),
      padding: const EdgeInsets.fromLTRB(15, 14, 15, 11),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border.all(color: palette.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _dimension('状态', [
            for (final group in model.statuses.entries)
              _DiscoverChoice(
                key: ValueKey(group.key),
                label: group.key,
                pill: true,
                selected: group.key == status,
                focusNode: focusNodeFor?.call('状态:${group.key}'),
                onPressed: () {
                  if (group.key == status) return;
                  final preferred =
                      group.value[region] ?? group.value.values.first;
                  _pick(preferred.genres.keys.first, '状态:${group.key}');
                },
              ),
          ], palette),
          const SizedBox(height: 10),
          _dimension('地区', [
            for (final area in regions.entries)
              _DiscoverChoice(
                key: ValueKey(area.key),
                label: area.value.label,
                pill: true,
                selected: area.key == region,
                focusNode: focusNodeFor?.call('地区:${area.key}'),
                onPressed: () {
                  if (area.key != region) {
                    _pick(area.value.genres.keys.first, '地区:${area.key}');
                  }
                },
              ),
          ], palette),
          const SizedBox(height: 10),
          _dimension('题材', [
            for (final genre in genres.entries)
              _DiscoverChoice(
                key: ValueKey(genre.key),
                label: genre.value,
                pill: true,
                selected: genre.key == active,
                focusNode: focusNodeFor?.call('题材:${genre.key}'),
                onPressed: () => _pick(genre.key, '题材:${genre.key}'),
              ),
          ], palette),
          const SizedBox(height: 10),
          Text(
            '${model.statuses.length} 个状态 · $regionCount 个地区 · $genreCount 种题材 · ${model.combinations.length} 个组合',
            style: TextStyle(fontSize: 10, color: palette.muted),
          ),
        ],
      ),
    );
  }
}
