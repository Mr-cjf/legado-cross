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
  final _expanded = <String>{};
  final _panelAnchors = <String, GlobalKey>{};
  final _catalogScroll = ScrollController();
  final _catalogHeaderKey = GlobalKey();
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
  bool _loading = true;
  bool _catalogFailed = false;
  int _invalidSources = 0;
  int _catalogRequest = 0;
  int _selectionRevision = 0;
  List<String> _cacheWarnings = const [];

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
    if (parserChanged) _selectionRevision++;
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
    // 让在途的目录读取请求作废：定向结果优先，旧请求不得回写目录状态。
    _catalogRequest++;
    setState(() {
      // 定向进入只保留目标书源的展开：其余书源（含同址异名兄弟源）收起，
      // 旧结果一并清掉，避免进入新源后目录里仍留着上一个源的书单。
      _expanded
        ..clear()
        ..add(target.key);
      _query.clear();
      _group = '';
      _missingTarget = null;
      // 同源重复进入：保留该源的分类选择（回到分类视图后可继续选），
      // 但显式跳转一律回到分类视图，不直接停在书单结果区。
      if (_active?.$1 != target.key) {
        _active = null;
        _catalogOrigin = null;
      }
      _showResults = false;
    });
    _pendingSourceUrl = null;
    if (hadResults && !_showResults) _focusAfterBuild(_catalogHeading);
    // 归位焦点后再定位，焦点滚动不会把目标书源顶回目录顶部。
    _revealSource(target.key);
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

  /// 下拉刷新发现目录；读取进行中不重复触发。
  Future<void> _refreshCatalog() {
    if (_loading) return Future<void>.value();
    return _readSources(forceRefresh: true);
  }

  Future<void> _readSources({bool forceRefresh = false}) async {
    final request = ++_catalogRequest;
    final parser = widget.parser;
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

      // 有效发现源：开启发现且配置了 exploreUrl。
      final candidates = <(int, BookSource)>[];
      for (var index = 0; index < sources.length; index++) {
        final source = sources[index];
        if (!source.enabledExplore ||
            (source.exploreUrl?.trim().isEmpty ?? true)) {
          continue;
        }
        candidates.add((index, source));
      }

      final cache = widget.catalogCache;
      var cached = const <String, DiscoverCatalogEntry>{};
      if (cache != null) {
        try {
          cached = await cache.load();
        } catch (_) {
          cached = const <String, DiscoverCatalogEntry>{};
        }
        if (!mounted || request != _catalogRequest) return;
        // 清理已删除或关闭发现书源的孤儿缓存。
        try {
          await cache.removeMissing({
            for (final (_, source) in candidates) source.sourceKey,
          });
        } catch (_) {
          // 缓存清理失败不影响目录展示。
        }
        if (!mounted || request != _catalogRequest) return;
      }

      final active = _active;
      final previous = _sourceFor(active?.$1);
      final focusSource = _pendingSourceUrl;
      final firstCatalog = _sources.isEmpty;
      final hadResults = _showResults;

      final byKey = <String, _DiscoverSource>{};
      final pending = <(int, BookSource)>[];
      final staleCache = <String, DiscoverCatalogEntry>{};
      for (final item in candidates) {
        final (_, source) = item;
        final entry = cached[source.sourceKey];
        final fingerprint = DiscoverCatalogCache.fingerprintOf(
          source.exploreUrl,
        );
        final cacheHit =
            entry != null &&
            entry.exploreUrlFingerprint == fingerprint &&
            entry.entries.any((item) => !_isHeading(item));
        if (!forceRefresh && cacheHit) {
          // 本地段：命中缓存且指纹一致，直接展示，不联网解析。
          byKey[source.sourceKey] = _DiscoverSource(
            source,
            entry.entries,
            staticExternal:
                widget.staticExternalSources &&
                isStaticExternalSource(source),
            fromCache: true,
          );
        } else {
          pending.add(item);
          if (entry != null) staleCache[source.sourceKey] = entry;
        }
      }

      if (byKey.isNotEmpty && pending.isNotEmpty) {
        // 先展示已命中缓存的目录，其余源后台联网更新，不阻塞已有内容。
        final localCatalog = _orderedCatalog(candidates, byKey);
        setState(() {
          _sources = localCatalog;
          _loading = true;
          _catalogFailed = false;
          _invalidSources = 0;
          if (!localCatalog.any((source) => source.groups.contains(_group))) {
            _group = '';
          }
        });
      }

      var invalidSources = 0;
      var failedSources = 0;
      final cacheWarnings = <String>[];
      for (final (index, source) in pending) {
        final label = _sourceLogLabel(source, index);
        final key = source.sourceKey;
        final fingerprint = DiscoverCatalogCache.fingerprintOf(
          source.exploreUrl,
        );
        try {
          // 逐源超时 + 有限重试：仅对瞬态（HTTP / 超时）错误重试，重试次数写入
          // 日志详情；加载代次变化（重复点击 / 重新读取）后不再重试。
          final outcome = await runWithParserRetry(
            () => parser.parseExploreUrlAsync(source),
            policy: widget.exploreRetryPolicy,
            phase: 'explore',
            shouldRetry: () => mounted && request == _catalogRequest,
          );
          if (!mounted || request != _catalogRequest) return;
          final error = outcome.error;
          if (error != null) {
            failedSources++;
            final fallback = staleCache[key];
            if (fallback != null &&
                fallback.entries.any((item) => !_isHeading(item))) {
              // 联网失败但存在旧缓存：保留旧缓存展示并提示。
              final reason = SourceOperationLog.describeError(error);
              cacheWarnings.add('$label 显示的是缓存，刷新失败: $reason');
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
              byKey[key] = _DiscoverSource(
                source,
                fallback.entries,
                staticExternal:
                    widget.staticExternalSources &&
                    isStaticExternalSource(source),
                fromCache: true,
                cacheNote: '显示的是缓存，刷新失败: $reason',
              );
              continue;
            }
            if (error.kind != ParserErrorKind.emptyResult) invalidSources++;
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
            continue;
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
          if (entries.any((entry) => !_isHeading(entry))) {
            byKey[key] = _DiscoverSource(
              source,
              entries,
              staticExternal:
                  widget.staticExternalSources &&
                  isStaticExternalSource(source),
            );
            if (cache != null) {
              try {
                await cache.save(key, fingerprint, entries);
              } catch (_) {
                // 缓存写入失败不影响本次展示。
              }
              if (!mounted || request != _catalogRequest) return;
            }
          }
        } catch (error, stack) {
          // 非 ParserException 同样记录并继续处理其余书源，不能逃出循环。
          failedSources++;
          invalidSources++;
          _log.note(
            '发现分类',
            code: '异常',
            field: label,
            error: error,
            detail: SourceOperationLog.describeError(error, prefix: label),
            stack: stack.toString(),
          );
        }
      }
      final catalog = _orderedCatalog(candidates, byKey);
      _log.note(
        '发现分类',
        code: failedSources == 0
            ? null
            : (failedSources >= candidates.length ? '全部失败' : '部分失败'),
        count: catalog.length,
        detail:
            '成功 ${catalog.length} / 失败 $failedSources / 可解析书源 ${sources.length}'
            '${cacheWarnings.isEmpty ? '' : ' / 缓存兜底 ${cacheWarnings.length}'}',
      );

      final target = _matchSource(catalog, focusSource);
      setState(() {
        _sources = catalog;
        _invalidSources = invalidSources;
        _cacheWarnings = cacheWarnings;
        _loading = false;
        _expanded.retainAll(catalog.map((source) => source.key));
        if (!catalog.any((source) => source.groups.contains(_group))) {
          _group = '';
        }
        if (active != null) {
          final current = _sourceFor(active.$1);
          if (current == null ||
              previous?.source.exploreUrl != current.source.exploreUrl) {
            _active = null;
            _catalogOrigin = null;
            _showResults = false;
          }
        }
        _pendingSourceUrl = null;
        if (target != null) {
          // 定向进入：只展开目标书源并清掉旧结果，
          // 其余书源（含同址异名兄弟源）收起。
          _expanded
            ..clear()
            ..add(target.key);
          _query.clear();
          _group = '';
          _missingTarget = null;
          // 同源重复进入：保留该源的分类选择，但显式跳转一律回到分类视图。
          if (_active?.$1 != target.key) {
            _active = null;
            _catalogOrigin = null;
          }
          _showResults = false;
        } else if (focusSource != null && focusSource.isNotEmpty) {
          // 定向目标没有可用发现入口：清掉旧结果与残留筛选，
          // 避免继续显示上一个源的书单或被旧筛选挡住目录。
          _active = null;
          _catalogOrigin = null;
          _showResults = false;
          _query.clear();
          _group = '';
          _missingTarget = _missingTargetLabel(focusSource, sources);
        } else if (firstCatalog && catalog.isNotEmpty) {
          _expanded.add(catalog.first.key);
          _missingTarget = null;
        } else {
          _missingTarget = null;
        }
      });
      if (hadResults && !_showResults) _focusAfterBuild(_catalogHeading);
      // 归位焦点后再定位，焦点滚动不会把目标书源顶回目录顶部。
      if (target != null) _revealSource(target.key);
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

  /// 按书源声明顺序整理已解析 / 缓存的目录项。
  List<_DiscoverSource> _orderedCatalog(
    List<(int, BookSource)> candidates,
    Map<String, _DiscoverSource> byKey,
  ) {
    final result = <_DiscoverSource>[];
    final seen = <String>{};
    for (final (_, source) in candidates) {
      final key = source.sourceKey;
      final entry = byKey[key];
      if (entry != null && seen.add(key)) result.add(entry);
    }
    return result;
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
    if (_catalogFailed || _invalidSources > 0) {
      return _withLog(
        RegionStatus(
          kind: RegionStatusKind.error,
          message: '发现书源读取失败',
          description: _catalogFailed
              ? '暂时无法读取书源目录，请稍后重试。'
              : '$_invalidSources 个书源的发现配置无法解析，请检查发现规则。',
          cacheNote: _catalogFailed && _sources.isNotEmpty
              ? '已保留上次读取的目录。'
              : null,
          onAction: () => unawaited(_readSources(forceRefresh: true)),
          returnFocusNode: _catalogHeading,
        ),
      );
    }
    if (_cacheWarnings.isNotEmpty) {
      return _withLog(
        RegionStatus(
          kind: RegionStatusKind.error,
          message: '部分书源刷新失败，显示的是缓存',
          description: _cacheWarnings.join('\n'),
          actionLabel: '刷新目录',
          onAction: () => unawaited(_readSources(forceRefresh: true)),
          returnFocusNode: _catalogHeading,
        ),
      );
    }
    final missing = _missingTarget;
    if (missing != null) {
      return _withLog(
        RegionStatus(
          kind: RegionStatusKind.empty,
          message: '目标书源没有可用的发现分类',
          description: '「$missing」当前没有可展示的发现分类，请检查该书源的发现规则，或在书源管理中重新进入。',
          actionLabel: '刷新目录',
          onAction: () => unawaited(_readSources(forceRefresh: true)),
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
                          onPressed: () =>
                              unawaited(_readSources(forceRefresh: true)),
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
                              liveRegion:
                                  !_loading &&
                                  !_catalogFailed &&
                                  _invalidSources == 0,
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
    final detail = '${entry.groupLabel} · ${entry.entryCount} 个入口';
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
                onPressed: () => setState(() {
                  if (!_expanded.remove(entry.key)) _expanded.add(entry.key);
                }),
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
                            if (entry.cacheNote != null)
                              Text(
                                entry.cacheNote!,
                                style: TextStyle(
                                  color: palette.accent,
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
              child: _CategoryGrid(
                entries: entry.entries,
                narrow: narrow,
                phone: phone,
                buildEntry: (index) {
                  final category = entry.entries[index];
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
                            style: TextStyle(
                              color: palette.green,
                              fontSize: 11,
                            ),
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
                        ? () => _choose(
                            entry,
                            index,
                            fromCatalog: true,
                            narrow: narrow,
                          )
                        : null,
                  );
                },
              ),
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
    final source = entry.source;
    final category = entry.entries[index];
    final header = _resultHeader(
      entry,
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
              firstPageUrl != null &&
              secondPageUrl != null &&
              firstPageUrl != secondPageUrl,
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
    ExploreCategory category,
    int index,
    bool narrow,
    ModuPalette palette, {
    required bool showPicker,
  }) {
    final comic = entry.comic;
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
    this.source,
    this.entries, {
    this.staticExternal = false,
    this.fromCache = false,
    this.cacheNote,
  });

  final BookSource source;
  final List<ExploreCategory> entries;
  final bool staticExternal;

  /// 分类是否来自本地缓存（未联网解析）。
  final bool fromCache;

  /// 缓存兜底提示（联网刷新失败但保留旧缓存时非空）。
  final String? cacheNote;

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
  late final int entryCount = entries
      .where((entry) => !_isHeading(entry))
      .length;
  late final String requestConfig = jsonEncode([
    source.ruleExplore.toJson(),
    source.header,
    source.enabledCookieJar,
    source.concurrentRate,
    source.bookSourceType,
  ]);
  late final _ComicCombinations? comic =
      readingKindOf(source) == SourceReadingKind.image
      ? _ComicCombinations(entries)
      : null;
}

bool _isHeading(ExploreCategory category) =>
    category.type == ExploreEntryType.title || category.isGroupHeader;

String _entryTitle(ExploreCategory category) {
  if (category.title.trim().isNotEmpty) return category.title;
  return _categoryAddressPreview(category.url) ?? '未命名分类';
}

String? _unavailableReason(ExploreCategory category) {
  if (category.isButton) return '此维护操作需要脚本支持。';
  if (category.isDynamicUrl) return '此分类地址需要动态脚本。';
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
