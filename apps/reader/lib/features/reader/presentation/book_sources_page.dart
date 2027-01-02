import 'dart:async' show Timer;
import 'dart:collection' show IterableExtensions;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/legado_core.dart';
import '../../../core/engine/js_source_login_store.dart';
import '../../../core/models/static_source.dart';
import '../data/source_import_preview.dart';
import 'book_source_editor.dart';
import 'reader_theme.dart';
import 'region_status.dart';
import 'source_actions_dialog.dart';
import 'source_login_dialog.dart';
import 'source_login_link.dart';
import 'source_log_sheet.dart';

enum _SourceFilter {
  all('全部书源'),
  enabled('已启用'),
  disabled('已停用');

  const _SourceFilter(this.label);

  final String label;
}

enum _SourceAction {
  edit,
  pin,
  search,
  login,
  scriptLogin,
  localActions,
  refresh,
  delete,
}

String _sourceName(BookSource source) => source.bookSourceName.trim().isEmpty
    ? '未命名书源'
    : source.bookSourceName.trim();

Set<String> _groups(BookSource source) => {
  for (final group in (source.bookSourceGroup ?? '').split(RegExp(r'[,，;；]')))
    if (group.trim().isNotEmpty) group.trim(),
};

const _tapSize = Size(kModuMinTapTarget, kModuMinTapTarget);

class _SourceOperationResult {
  const _SourceOperationResult({
    this.changed = false,
    this.message,
    this.onSuccess,
    this.notify = true,
  });

  final bool changed;
  final String? message;
  final VoidCallback? onSuccess;
  final bool notify;
}

/// 书源管理的工作区。外层页面负责主导航和搜书、发现、导入对话框的接线。
class BookSourcesPage extends StatefulWidget {
  const BookSourcesPage({
    super.key,
    required this.repository,
    this.validator = const DefaultBookSourceValidator(),
    this.onImport,
    this.onSearchSource,
    this.onDiscoverSource,
    this.onSourcesChanged,
    this.onOpenMenu,
    this.refreshRevision = 0,
    this.staticExternalSources = false,
    this.jsEvaluator,
    this.loginStore,
  });

  final BookSourceRepository repository;
  final BookSourceValidator validator;
  final Future<void> Function(BuildContext context)? onImport;
  final ValueChanged<BookSource>? onSearchSource;
  final ValueChanged<BookSource>? onDiscoverSource;
  final VoidCallback? onSourcesChanged;

  /// 顶栏菜单按钮回调：外层有悬浮抽屉时传入以呼出抽屉；
  /// 独立路由没有抽屉时保持 null，顶栏不显示菜单按钮。
  final VoidCallback? onOpenMenu;

  /// 外层完成导入或修改后可递增，保留当前筛选并重新读取仓库。
  final int refreshRevision;

  /// 为 true 时把 `.invalid` 域名的记录识别为静态外部源并在卡片标示“尚未连接”。
  final bool staticExternalSources;

  /// 完整 JS 求值器（登录界面求值与登录脚本执行使用；为 null 时登录入口给出
  /// 可读的能力缺失提示）。
  final JsEvaluator? jsEvaluator;

  /// 书源登录态存储（登录对话框展示登录态提示使用；可为 null）。
  final JsSourceLoginStore? loginStore;

  @override
  State<BookSourcesPage> createState() => _BookSourcesPageState();
}

class _BookSourcesPageState extends State<BookSourcesPage> {
  final _log = SourceOperationLog();
  final _filter = TextEditingController();
  final _filterFocus = FocusNode();
  final Set<String> _selected = {};
  List<BookSource>? _sources;
  String? _group;
  _SourceFilter _enabled = _SourceFilter.all;

  /// 已应用的查询词（小写）。文本框内容经防抖后才同步到这里。
  String _query = '';

  /// 输入防抖计时器：书源规模较大时合并连续输入，避免每次按键都全量过滤。
  Timer? _filterTimer;

  /// 书源数不超过该值时立即应用输入；小数据集不需要为防抖引入延迟。
  static const int _filterInstantThreshold = 200;

  static const Duration _filterDebounce = Duration(milliseconds: 200);

  /// 可见列表与索引缓存，键为（sources 列表身份, 查询词, 分组, 启用筛选）。
  List<BookSource> _visibleCache = const <BookSource>[];
  Map<String, int> _indexCache = const <String, int>{};
  List<BookSource>? _visibleCacheSource;
  String? _visibleCacheQuery;
  String? _visibleCacheGroup;
  _SourceFilter? _visibleCacheEnabled;
  bool _visibleCacheValid = false;

  /// 分组下拉候选缓存，只随 sources 列表身份失效。
  List<String> _groupCache = const <String>[];
  List<BookSource>? _groupCacheSource;
  bool _selecting = false;
  bool _loading = true;
  bool _loadFailed = false;
  bool _showCache = false;
  bool _working = false;
  bool _showProgress = true;
  int _loadRequest = 0;
  String? _operationError;
  VoidCallback? _retryOperation;
  String? _notice;

  bool get _busy => _loading || _working;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(BookSourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      _sources = null;
      _selected.clear();
      _operationError = null;
      _retryOperation = null;
      _notice = null;
      _load();
    } else if (oldWidget.refreshRevision != widget.refreshRevision) {
      _load();
    }
  }

  @override
  void dispose() {
    _filterTimer?.cancel();
    _log.dispose();
    _filter.dispose();
    _filterFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_loadRequest;
    setState(() {
      _loading = true;
      _loadFailed = false;
      _showCache = false;
    });
    try {
      final sources = await _log.run('书源读取', () => widget.repository.getAll());
      if (!mounted || request != _loadRequest) return;
      final urls = sources.map((source) => source.sourceKey).toSet();
      final groups = _groupsFor(sources);
      setState(() {
        _sources = sources;
        _loading = false;
        _operationError = null;
        _retryOperation = null;
        _selected.retainAll(urls);
        if (_group != null && _group!.isNotEmpty && !groups.contains(_group)) {
          _group = null;
        }
      });
    } catch (_) {
      if (!mounted || request != _loadRequest) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
        _showCache = _sources?.isNotEmpty == true;
      });
    }
  }

  void _restoreFocus(FocusNode? previous) {
    final route = ModalRoute.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || route?.isCurrent == false) return;
      final current = FocusManager.instance.primaryFocus;
      if (current != previous &&
          current is! FocusScopeNode &&
          current?.context?.mounted == true) {
        return;
      }
      if (previous?.context?.mounted == true && previous!.canRequestFocus) {
        previous.requestFocus();
      } else {
        _filterFocus.requestFocus();
      }
    });
  }

  Future<void> _operate(
    Future<_SourceOperationResult> Function(BookSourceRepository repository)
    action, {
    required String failure,
    bool showProgress = true,
  }) async {
    if (_busy) return;
    final repository = widget.repository;
    final focus = FocusManager.instance.primaryFocus;
    setState(() {
      _working = true;
      _showProgress = showProgress;
      _operationError = null;
      _retryOperation = null;
      _notice = null;
    });
    final _SourceOperationResult result;
    try {
      result = await _log.run('书源操作', () => action(repository));
    } catch (_) {
      if (mounted && widget.repository == repository) {
        setState(() {
          _operationError = failure;
          _retryOperation = () =>
              _operate(action, failure: failure, showProgress: showProgress);
        });
      }
      return;
    } finally {
      if (mounted) setState(() => _working = false);
    }
    if (!mounted || widget.repository != repository) return;
    if (result.changed) {
      await _load();
      if (!mounted || widget.repository != repository) return;
    }
    setState(() => _notice = result.message);
    _restoreFocus(focus);
    if (result.changed && result.notify) widget.onSourcesChanged?.call();
    result.onSuccess?.call();
  }

  Future<void> _refresh() async {
    if (_busy) return;
    final focus = FocusManager.instance.primaryFocus;
    await _load();
    if (mounted) _restoreFocus(focus);
  }

  Future<void> _import() async {
    final onImport = widget.onImport;
    if (onImport == null) return;
    await _operate(
      (repository) async {
        final startRevision = widget.refreshRevision;
        await onImport(context);
        // 壳层会在真实提交时通过 onSourcesCommitted 递增 revision；
        // 若已收到 revision 重建，由 didUpdateWidget 的刷新接管，避免重复读取。
        if (!mounted ||
            widget.repository != repository ||
            widget.refreshRevision != startRevision) {
          return const _SourceOperationResult();
        }
        // 壳层可能在对话框关闭后的下一帧才完成重建，先等一帧再判断是否收到 revision。
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted ||
            widget.repository != repository ||
            widget.refreshRevision != startRevision) {
          return const _SourceOperationResult();
        }
        // 未接壳层的独立场景保留本地重读；导入提交由壳层通知，不再由此处广播。
        return const _SourceOperationResult(changed: true, notify: false);
      },
      failure: '无法打开书源导入，请重试。',
      showProgress: false,
    );
  }

  // 精确按 sourceKey 查找，避免仓库按 URL 回退到同址兄弟书源。
  Future<BookSource?> _findExactSource(
    BookSourceRepository repository,
    String sourceKey,
  ) async {
    final keyRepository = repository is BookSourceKeyRepository
        ? repository as BookSourceKeyRepository
        : null;
    if (keyRepository != null) {
      return keyRepository.getBySourceKey(sourceKey);
    }
    final legacy = await repository.getByUrl(sourceKey);
    return legacy != null && legacy.sourceKey == sourceKey ? legacy : null;
  }

  Future<void> _edit([BookSource? source]) async {
    await _operate(
      (repository) async {
        BookSource? current;
        if (source != null) {
          current = await _findExactSource(repository, source.sourceKey);
          if (current == null) {
            return const _SourceOperationResult(message: '该书源已移除。');
          }
        }
        if (!mounted || widget.repository != repository) {
          return const _SourceOperationResult();
        }
        final saved = await BookSourceEditor.show(
          context,
          repository: repository,
          source: current,
          validator: widget.validator,
        );
        return saved == null
            ? const _SourceOperationResult()
            : _SourceOperationResult(
                changed: true,
                message: '已保存「${_sourceName(saved)}」。',
              );
      },
      failure: '无法打开书源编辑器，请重试。',
      showProgress: false,
    );
  }

  bool _isStaticExternalSource(BookSource source) =>
      widget.staticExternalSources && isStaticExternalSource(source);

  Future<void> _setEnabled(
    BookSource source,
    bool value, {
    required bool discover,
  }) async {
    await _operate((repository) async {
      final current = await _findExactSource(repository, source.sourceKey);
      if (current == null) {
        return const _SourceOperationResult(message: '该书源已移除。');
      }
      final unavailable = discover
          ? (sourceHasDiscoverCapability(current) ? null : '未配置发现')
          : sourceSearchUnavailableReason(
              current,
              staticExternal: _isStaticExternalSource(current),
            );
      if (value && unavailable != null) {
        return _SourceOperationResult(message: unavailable);
      }
      await repository.save(
        discover
            ? current.copyWith(enabledExplore: value)
            : current.copyWith(enabled: value),
      );
      return const _SourceOperationResult(changed: true);
    }, failure: '开关保存失败，请重试。');
  }

  Future<void> _openSource(BookSource source, {required bool discover}) async {
    final callback = discover ? widget.onDiscoverSource : widget.onSearchSource;
    if (callback == null || _busy) return;
    await _operate((repository) async {
      final current = await _findExactSource(repository, source.sourceKey);
      if (current == null) {
        return const _SourceOperationResult(message: '该书源已移除。');
      }
      final unavailable = discover
          ? (sourceHasDiscoverCapability(current) ? null : '未配置发现')
          : sourceSearchUnavailableReason(
              current,
              staticExternal: _isStaticExternalSource(current),
            );
      if (unavailable != null) {
        return _SourceOperationResult(message: unavailable);
      }
      final enabled = discover ? current.enabledExplore : current.enabled;
      if (enabled) {
        return _SourceOperationResult(onSuccess: () => callback(current));
      }
      final updated = discover
          ? current.copyWith(enabledExplore: true)
          : current.copyWith(enabled: true);
      await repository.save(updated);
      return _SourceOperationResult(
        changed: true,
        onSuccess: () => callback(updated),
      );
    }, failure: '无法打开书源入口，请重试。');
  }

  Future<void> _openLogin(BookSource source) async {
    await _operate(
      (repository) async {
        final current = await _findExactSource(repository, source.sourceKey);
        if (current == null) {
          return const _SourceOperationResult(message: '该书源已移除。');
        }
        final link = SourceLoginLink.fromSource(current);
        if (link == null) {
          return const _SourceOperationResult(message: '该书源暂不支持外部网页登录。');
        }
        if (!mounted || widget.repository != repository) {
          return const _SourceOperationResult();
        }
        final phone = MediaQuery.sizeOf(context).width < 600;
        final confirmed = await showDialog<bool>(
          context: context,
          barrierColor: ModuPalette.dialogScrim,
          animationStyle: MediaQuery.disableAnimationsOf(context)
              ? AnimationStyle.noAnimation
              : null,
          builder: (context) => AlertDialog(
            alignment: phone ? Alignment.bottomCenter : Alignment.center,
            insetPadding: phone ? EdgeInsets.zero : null,
            shape: phone
                ? const RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(18),
                    ),
                  )
                : null,
            title: const Text('在浏览器打开登录页？'),
            content: const Text(
              '仅在外部浏览器打开该书源的登录页。登录状态不会自动同步到阅读，'
              '也不代表该书源已登录；此操作不会收集或保存你的账号密码。',
            ),
            scrollable: true,
            actions: [
              TextButton(
                style: TextButton.styleFrom(minimumSize: _tapSize),
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: _tapSize),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('打开浏览器'),
              ),
            ],
          ),
        );
        if (!mounted || confirmed != true || widget.repository != repository) {
          return const _SourceOperationResult();
        }
        // 确认期间的外部编辑或删除不能悄悄替换用户刚确认的目标。
        final latest = await _findExactSource(repository, source.sourceKey);
        if (!mounted || widget.repository != repository) {
          return const _SourceOperationResult();
        }
        if (latest == null ||
            latest.bookSourceUrl != current.bookSourceUrl ||
            latest.loginUrl != current.loginUrl ||
            SourceLoginLink.fromSource(latest) == null) {
          return const _SourceOperationResult(message: '书源已变更，请重新打开菜单。');
        }
        return _SourceOperationResult(message: await link.open());
      },
      failure: '无法读取登录入口，请稍后重试。',
      showProgress: false,
    );
  }

  Future<void> _openLocalActions(BookSource source) async {
    await _operate(
      (repository) async {
        final current = await _findExactSource(repository, source.sourceKey);
        if (current == null) {
          return const _SourceOperationResult(message: '该书源已移除。');
        }
        if (!SourceActionsDialog.supports(current)) {
          return const _SourceOperationResult(message: '此书源未声明可用的纯按钮本地操作。');
        }
        if (!mounted || widget.repository != repository) {
          return const _SourceOperationResult();
        }
        await SourceActionsDialog.show(
          context,
          source: current,
          isCurrent: () async {
            if (!mounted || widget.repository != repository) return false;
            final latest = await _findExactSource(
              repository,
              current.sourceKey,
            );
            return mounted &&
                widget.repository == repository &&
                latest != null &&
                latest.sourceKey == current.sourceKey &&
                latest.loginUi == current.loginUi &&
                latest.loginUrl == current.loginUrl &&
                latest.bookSourceUrl == current.bookSourceUrl;
          },
        );
        return const _SourceOperationResult();
      },
      failure: '无法打开本地书源操作，请稍后重试。',
      showProgress: false,
    );
  }

  Future<void> _openScriptLogin(BookSource source) async {
    await _operate(
      (repository) async {
        final current = await _findExactSource(repository, source.sourceKey);
        if (current == null) {
          return const _SourceOperationResult(message: '该书源已移除。');
        }
        if (!SourceLoginDialog.supports(current)) {
          return const _SourceOperationResult(message: '此书源未声明登录界面或登录脚本。');
        }
        if (!mounted || widget.repository != repository) {
          return const _SourceOperationResult();
        }
        await SourceLoginDialog.show(
          context,
          source: current,
          evaluator: widget.jsEvaluator,
          loginStore: widget.loginStore,
          isCurrent: () async {
            if (!mounted || widget.repository != repository) return false;
            final latest = await _findExactSource(
              repository,
              current.sourceKey,
            );
            return mounted &&
                widget.repository == repository &&
                latest != null &&
                latest.sourceKey == current.sourceKey &&
                latest.loginUi == current.loginUi &&
                latest.loginUrl == current.loginUrl &&
                latest.bookSourceUrl == current.bookSourceUrl;
          },
        );
        return const _SourceOperationResult();
      },
      failure: '无法打开书源登录，请稍后重试。',
      showProgress: false,
    );
  }

  Future<void> _pin(BookSource source) async {
    await _operate((repository) async {
      final sources = await repository.getAll();
      final current = sources
          .where((item) => item.sourceKey == source.sourceKey)
          .firstOrNull;
      if (current == null) {
        return const _SourceOperationResult(message: '该书源已移除。');
      }
      final pinned = current.customOrder < 0;
      var order = 0;
      if (!pinned) {
        for (final item in sources) {
          if (item.customOrder < order) order = item.customOrder;
        }
        order -= 1;
      }
      await repository.save(current.copyWith(customOrder: order));
      return _SourceOperationResult(
        changed: true,
        message: pinned ? '已取消置顶。' : '已置顶「${_sourceName(current)}」。',
      );
    }, failure: '无法保存书源顺序，请重试。');
  }

  Future<void> _export() async {
    final selectedKeys = _selecting ? _selected.toList() : null;
    await _operate((repository) async {
      final multi = repository is BookSourceMultiSourceRepository
          ? repository as BookSourceMultiSourceRepository
          : null;
      final json = selectedKeys == null
          ? await repository.exportJson()
          : multi != null
          ? await multi.exportJson(sourceKeys: selectedKeys)
          : await repository.exportJson(urls: selectedKeys);
      try {
        await Clipboard.setData(ClipboardData(text: json));
      } catch (_) {
        return const _SourceOperationResult(message: '复制到剪贴板失败，请重试。');
      }
      return const _SourceOperationResult(message: '已将书源 JSON 复制到剪贴板。');
    }, failure: '书源导出失败，请重试。');
  }

  Future<void> _remove(List<String> urls, {String? name}) async {
    if (_busy || urls.isEmpty) return;
    final phone = MediaQuery.sizeOf(context).width < 600;
    final repository = widget.repository;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: ModuPalette.dialogScrim,
      animationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (context) => AlertDialog(
        alignment: phone ? Alignment.bottomCenter : Alignment.center,
        insetPadding: phone ? EdgeInsets.zero : null,
        shape: phone
            ? const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
              )
            : null,
        title: Text(name == null ? '移除 ${urls.length} 个书源？' : '移除「$name」？'),
        content: const Text('使用这些书源的书籍可能需要更换来源才能继续加载。'),
        scrollable: true,
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: _tapSize),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: _tapSize),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || widget.repository != repository) {
      return;
    }
    await _operate((repository) async {
      // 选择可能已过期（如外部删除了选中项）：只保留仍精确存在的 sourceKey，
      // 避免仓库按同 URL 回退误删同址的另一条书源。
      final existingKeys = <String>{
        for (final source in await repository.getAll()) source.sourceKey,
      };
      final liveKeys = urls.where(existingKeys.contains).toList();
      if (liveKeys.isEmpty) {
        return const _SourceOperationResult(
          changed: true,
          message: '已移除 0 个书源。',
        );
      }
      final int count;
      if (urls.length == 1) {
        final key = liveKeys.single;
        final keyRepository = repository is BookSourceKeyRepository
            ? repository as BookSourceKeyRepository
            : null;
        final deleted = keyRepository != null
            ? await keyRepository.deleteBySourceKey(key)
            : await repository.deleteByUrl(key);
        count = deleted ? 1 : 0;
      } else {
        if (repository is! BookSourceBatchRepository) {
          return const _SourceOperationResult(message: '当前仓库不支持批量移除，请逐个移除书源。');
        }
        count = (await (repository as BookSourceBatchRepository).commitBatch(
          deleteUrls: liveKeys,
        )).removed;
      }
      return _SourceOperationResult(changed: true, message: '已移除 $count 个书源。');
    }, failure: '无法移除书源，请重试。');
  }

  void _resetFilters() {
    _filterTimer?.cancel();
    _filterTimer = null;
    setState(() {
      _filter.clear();
      _query = '';
      _group = null;
      _enabled = _SourceFilter.all;
    });
    // 行内「清除筛选」在筛选条件清空后自身也会消失，把焦点还给筛选输入框。
    _restoreFocus(_filterFocus);
  }

  /// 搜索输入处理：大规模书源下按 [_filterDebounce] 合并连续输入。
  void _onFilterChanged(String value) {
    final query = value.trim().toLowerCase();
    _filterTimer?.cancel();
    _filterTimer = null;
    if (query == _query) return;
    if ((_sources?.length ?? 0) <= _filterInstantThreshold) {
      setState(() => _query = query);
      return;
    }
    _filterTimer = Timer(_filterDebounce, () {
      if (!mounted) return;
      final latest = _filter.text.trim().toLowerCase();
      if (latest == _query) return;
      setState(() => _query = latest);
    });
  }

  /// 全部书源的分组候选（排序后）；按 sources 身份缓存，避免每次 build 重算。
  List<String> _groupsFor(List<BookSource> all) {
    if (identical(_groupCacheSource, all)) return _groupCache;
    final groups = <String>{};
    for (final source in all) {
      groups.addAll(_groups(source));
    }
    final sorted = groups.toList()..sort();
    _groupCacheSource = all;
    _groupCache = sorted;
    return sorted;
  }

  /// 可见列表随（sources 身份, 查询词, 分组, 启用筛选）缓存，索引随列表一起更新。
  List<BookSource> _visibleSources(List<BookSource> all) {
    if (_visibleCacheValid &&
        identical(_visibleCacheSource, all) &&
        _visibleCacheQuery == _query &&
        _visibleCacheGroup == _group &&
        _visibleCacheEnabled == _enabled) {
      return _visibleCache;
    }
    final query = _query;
    final group = _group;
    final visible = <BookSource>[];
    for (final source in all) {
      if (_enabled != _SourceFilter.all &&
          source.enabled != (_enabled == _SourceFilter.enabled)) {
        continue;
      }
      if (group != null) {
        final groups = _groups(source);
        if (group.isEmpty ? groups.isNotEmpty : !groups.contains(group)) {
          continue;
        }
      }
      if (query.isNotEmpty &&
          ![
            source.bookSourceName,
            source.bookSourceUrl,
            source.bookSourceGroup ?? '',
          ].any((value) => value.toLowerCase().contains(query))) {
        continue;
      }
      visible.add(source);
    }
    final insertionOrder = {
      for (var i = 0; i < all.length; i++) all[i].sourceKey: i,
    };
    visible.sort((first, second) {
      final order = first.customOrder.compareTo(second.customOrder);
      if (order != 0) return order;
      return insertionOrder[first.sourceKey]!.compareTo(
        insertionOrder[second.sourceKey]!,
      );
    });
    _visibleCache = visible;
    _indexCache = <String, int>{
      for (var i = 0; i < visible.length; i++) visible[i].sourceKey: i,
    };
    _visibleCacheSource = all;
    _visibleCacheQuery = query;
    _visibleCacheGroup = group;
    _visibleCacheEnabled = _enabled;
    _visibleCacheValid = true;
    return visible;
  }

  Widget _controls(List<BookSource> all, int visibleCount) {
    final palette = ModuPalette.of(context);
    final groups = _groupsFor(all);
    final canRemove =
        _selected.isNotEmpty &&
        (_selected.length == 1 ||
            widget.repository is BookSourceBatchRepository);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (widget.onOpenMenu != null) ...[
              ModuAction(
                key: const ValueKey<String>('book-sources-menu-button'),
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
              child: Semantics(
                header: true,
                child: Text(
                  '书源管理',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
            SourceLogButton(log: _log, compact: true),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: _tapSize),
              onPressed: _busy ? null : _edit,
              child: const Text('新建书源'),
            ),
            if (widget.onImport != null)
              OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: _tapSize),
                onPressed: _busy ? null : _import,
                child: const Text('导入书源'),
              ),
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: _tapSize),
              onPressed: _busy || all.isEmpty ? null : _refresh,
              child: const Text('刷新列表'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 265,
              child: TextField(
                controller: _filter,
                focusNode: _filterFocus,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded, size: 18),
                  labelText: '筛选书源名',
                  constraints: BoxConstraints(minHeight: kModuMinTapTarget),
                ),
                onChanged: _onFilterChanged,
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Semantics(
                label: '按分组筛选书源',
                child: DropdownButton<String>(
                  key: const ValueKey('book-source-group-filter'),
                  isExpanded: true,
                  value: _group,
                  hint: const Text('全部分组'),
                  items: [
                    const DropdownMenuItem(child: Text('全部分组')),
                    const DropdownMenuItem(value: '', child: Text('未分组')),
                    for (final group in groups)
                      DropdownMenuItem(
                        value: group,
                        child: Text(group, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (group) => setState(() => _group = group),
                ),
              ),
            ),
            Semantics(
              label: '按启用状态筛选书源',
              child: DropdownButton<_SourceFilter>(
                value: _enabled,
                items: [
                  for (final option in _SourceFilter.values)
                    DropdownMenuItem(value: option, child: Text(option.label)),
                ],
                onChanged: (option) => setState(() => _enabled = option!),
              ),
            ),
            if (_sources != null && MediaQuery.sizeOf(context).width >= 360)
              Text(
                '显示 $visibleCount / ${all.length} 个书源',
                style: TextStyle(color: palette.muted),
              ),
            // 列表非空时也保留一键清除入口；空态由状态区提供同名按钮，避免重复。
            if (visibleCount > 0)
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _filter,
                builder: (context, value, _) {
                  final filtering =
                      value.text.trim().isNotEmpty ||
                      _group != null ||
                      _enabled != _SourceFilter.all;
                  if (!filtering) return const SizedBox.shrink();
                  return TextButton(
                    style: TextButton.styleFrom(minimumSize: _tapSize),
                    onPressed: _resetFilters,
                    child: const Text('清除筛选'),
                  );
                },
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              style: TextButton.styleFrom(minimumSize: _tapSize),
              onPressed: _busy || (!_selecting && all.isEmpty)
                  ? null
                  : () => setState(() {
                      _selecting = !_selecting;
                      _selected.clear();
                    }),
              child: Text(_selecting ? '结束多选' : '多选'),
            ),
            if (_selecting) ...[
              Text('已选 ${_selected.length} 个'),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: _tapSize,
                  foregroundColor: palette.errorInk,
                ),
                onPressed: _busy || !canRemove
                    ? null
                    : () => _remove(_selected.toList()),
                child: const Text('移除所选'),
              ),
            ],
            TextButton(
              style: TextButton.styleFrom(minimumSize: _tapSize),
              onPressed: _busy || (_selecting ? _selected.isEmpty : all.isEmpty)
                  ? null
                  : _export,
              child: Text(_selecting ? '导出所选 JSON' : '导出 JSON'),
            ),
          ],
        ),
        if (_selecting && _selected.length > 1 && !canRemove)
          const Text('当前仓库支持逐个移除书源。'),
      ],
    );
  }

  Widget _status(List<BookSource> all, List<BookSource> visible) {
    final kind = _loading
        ? RegionStatusKind.loading
        : _loadFailed
        ? RegionStatusKind.error
        : visible.isEmpty
        ? RegionStatusKind.empty
        : RegionStatusKind.idle;
    final emptyMessage = all.isEmpty ? '还没有书源' : '没有符合筛选条件的书源';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RegionStatus(
          kind: kind,
          message: switch (kind) {
            RegionStatusKind.loading => '正在读取书源…',
            RegionStatusKind.error => '读取书源失败',
            RegionStatusKind.empty => emptyMessage,
            _ => null,
          },
          cacheNote: _loadFailed && all.isEmpty ? '当前没有可用的书源缓存。' : null,
          onAction: _working
              ? null
              : _loadFailed
              ? _refresh
              : all.isEmpty
              ? (widget.onImport == null ? _edit : _import)
              : _resetFilters,
          actionLabel: _loadFailed
              ? '重试'
              : all.isEmpty
              ? (widget.onImport == null ? '新建第一个书源' : '导入第一个书源')
              : '清除筛选',
          fallbackFocusNode: _filterFocus,
        ),
        if (_showCache)
          RegionStatus(
            kind: RegionStatusKind.cache,
            message: '正在显示上次读取的书源。',
            onDismiss: () => setState(() => _showCache = false),
            fallbackFocusNode: _filterFocus,
          ),
        if ((_working && _showProgress) || _operationError != null)
          RegionStatus(
            kind: _working && _showProgress
                ? RegionStatusKind.loading
                : RegionStatusKind.error,
            message: _working && _showProgress ? '正在处理书源…' : _operationError,
            onAction: _retryOperation,
            fallbackFocusNode: _filterFocus,
          ),
        if (_loadFailed || _operationError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SourceLogButton(log: _log),
            ),
          ),
        if (_notice case final notice?)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(liveRegion: true, child: Text(notice)),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = _sources ?? const <BookSource>[];
    final visible = _visibleSources(all);
    final indexes = _indexCache;
    final viewport = MediaQuery.sizeOf(context);
    final width = viewport.width;
    final phone = width < 600;
    final desktop = width >= 1200;
    final inset = desktop
        ? (width * .038).clamp(28.0, 64.0).toDouble()
        : width < 360
        ? 16.0
        : phone
        ? 20.0
        : 30.0;
    final verticalInset = !phone && viewport.height <= 560 ? 10.0 : 20.0;
    final palette = ModuPalette.of(context);
    // 视觉规范 §17.3：安全区由 MediaQuery 统一读取一次再向下传递；padding 为 0
    // （桌面 / Web）时不留额外间距，只让出状态栏 / 手势条本身的高度。键盘弹起时
    // MediaQuery.padding 已扣掉 viewInsets，底部不会再叠加留白。
    final safePadding = MediaQuery.paddingOf(context);
    final topSafe = safePadding.top;
    final bottomSafe = safePadding.bottom;
    return Material(
      color: palette.paper,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1416),
          child: Padding(
            padding: EdgeInsets.only(top: topSafe, bottom: bottomSafe),
            child: CustomScrollView(
              key: const PageStorageKey('book-sources'),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset, verticalInset, inset, 8),
                  sliver: SliverToBoxAdapter(
                    child: _controls(all, visible.length),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  sliver: SliverToBoxAdapter(child: _status(all, visible)),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset, 0, inset, verticalInset),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final source = visible[index];
                        final sourceKey = source.sourceKey;
                        return _SourceRow(
                          key: ValueKey(sourceKey),
                          source: source,
                          staticExternal: _isStaticExternalSource(source),
                          scriptLoginAvailable: widget.jsEvaluator != null,
                          phone: phone,
                          desktop: desktop,
                          busy: _busy,
                          selecting: _selecting,
                          selected: _selected.contains(sourceKey),
                          onSelect: (value) => setState(() {
                            if (value) {
                              _selected.add(sourceKey);
                            } else {
                              _selected.remove(sourceKey);
                            }
                          }),
                          onSearchEnabled: (value) =>
                              _setEnabled(source, value, discover: false),
                          onDiscoverEnabled: (value) =>
                              _setEnabled(source, value, discover: true),
                          onSearch: widget.onSearchSource == null
                              ? null
                              : () => _openSource(source, discover: false),
                          onDiscover: widget.onDiscoverSource == null
                              ? null
                              : () => _openSource(source, discover: true),
                          onAction: (action) => switch (action) {
                            _SourceAction.edit => _edit(source),
                            _SourceAction.pin => _pin(source),
                            _SourceAction.search => _openSource(
                              source,
                              discover: false,
                            ),
                            _SourceAction.login => _openLogin(source),
                            _SourceAction.scriptLogin => _openScriptLogin(source),
                            _SourceAction.localActions => _openLocalActions(
                              source,
                            ),
                            _SourceAction.refresh => _refresh(),
                            _SourceAction.delete => _remove([
                              sourceKey,
                            ], name: _sourceName(source)),
                          },
                        );
                      },
                      childCount: visible.length,
                      findChildIndexCallback: (key) =>
                          key is ValueKey<String> ? indexes[key.value] : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ShowSourceMenuIntent extends Intent {
  const _ShowSourceMenuIntent();
}

class _SourceRow extends StatefulWidget {
  const _SourceRow({
    super.key,
    required this.source,
    required this.staticExternal,
    required this.scriptLoginAvailable,
    required this.phone,
    required this.desktop,
    required this.busy,
    required this.selecting,
    required this.selected,
    required this.onSelect,
    required this.onSearchEnabled,
    required this.onDiscoverEnabled,
    required this.onSearch,
    required this.onDiscover,
    required this.onAction,
  });

  final BookSource source;
  final bool staticExternal;
  /// 是否已接入 JS 求值器（未接入时不显示「登录」菜单，避免进入必报能力缺失）。
  final bool scriptLoginAvailable;
  final bool phone;
  final bool desktop;
  final bool busy;
  final bool selecting;
  final bool selected;
  final ValueChanged<bool> onSelect;
  final ValueChanged<bool> onSearchEnabled;
  final ValueChanged<bool> onDiscoverEnabled;
  final VoidCallback? onSearch;
  final VoidCallback? onDiscover;
  final ValueChanged<_SourceAction> onAction;

  @override
  State<_SourceRow> createState() => _SourceRowState();
}

class _SourceRowState extends State<_SourceRow> {
  final _rowFocus = FocusNode();
  final _menuFocus = FocusNode();
  final _menuKey = GlobalKey();
  bool _showFocus = false;
  bool _menuOpen = false;
  Offset? _touchStart;

  @override
  void dispose() {
    _menuFocus.dispose();
    _rowFocus.dispose();
    super.dispose();
  }

  Future<void> _openMenu({Offset? position, required FocusNode trigger}) async {
    if (_menuOpen || widget.busy || widget.selecting) return;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final anchor = _menuKey.currentContext!.findRenderObject()! as RenderBox;
    final rect = position == null
        ? anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size
        : overlay.globalToLocal(position) & const Size(1, 1);
    trigger.requestFocus();
    _menuOpen = true;
    final palette = ModuPalette.of(context);
    final source = widget.source;
    final action = await showMenu<_SourceAction>(
      context: context,
      position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
      requestFocus: true,
      color: palette.surface,
      popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      items: [
        const PopupMenuItem(value: _SourceAction.edit, child: Text('编辑')),
        PopupMenuItem(
          value: _SourceAction.pin,
          child: Text(source.customOrder < 0 ? '取消置顶' : '置顶'),
        ),
        PopupMenuItem(
          value: _SourceAction.search,
          enabled:
              widget.onSearch != null &&
              sourceHasSearchCapability(
                source,
                staticExternal: widget.staticExternal,
              ),
          child: const Text('搜索'),
        ),
        if (widget.scriptLoginAvailable && SourceLoginDialog.supports(source))
          const PopupMenuItem(
            value: _SourceAction.scriptLogin,
            child: Text('登录'),
          ),
        if (SourceLoginLink.fromSource(source) != null)
          const PopupMenuItem(
            value: _SourceAction.login,
            child: Text('在浏览器打开登录页'),
          ),
        if (SourceActionsDialog.supports(source))
          const PopupMenuItem(
            value: _SourceAction.localActions,
            child: Text('书源操作（本地）'),
          ),
        const PopupMenuItem(value: _SourceAction.refresh, child: Text('刷新')),
        PopupMenuItem(
          value: _SourceAction.delete,
          child: Text('删除', style: TextStyle(color: palette.errorInk)),
        ),
      ],
    );
    if (!mounted) return;
    _menuOpen = false;
    trigger.requestFocus();
    if (action != null) widget.onAction(action);
  }

  Widget _switch({
    required String name,
    required String label,
    required String unavailable,
    required bool value,
    required bool capable,
    required ValueChanged<bool> onChanged,
  }) => MergeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Switch(
          key: ValueKey((widget.source.sourceKey, label)),
          value: value,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          onChanged: capable && !widget.busy && !widget.selecting
              ? onChanged
              : null,
        ),
        Flexible(
          child: Semantics(
            label: '$name，$label${capable ? '' : '，$unavailable'}',
            excludeSemantics: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: const TextStyle(fontSize: 11)),
                if (!capable)
                  Text(unavailable, style: const TextStyle(fontSize: 10)),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final source = widget.source;
    final name = _sourceName(source);
    final groups = _groups(source);
    final searchUnavailable = sourceSearchUnavailableReason(
      source,
      staticExternal: widget.staticExternal,
    );
    final searchable = searchUnavailable == null;
    final discoverable = sourceHasDiscoverCapability(source);
    final actionStyle = TextButton.styleFrom(minimumSize: _tapSize);
    return FocusableActionDetector(
      focusNode: _rowFocus,
      onShowFocusHighlight: (show) => setState(() => _showFocus = show),
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.contextMenu):
            _ShowSourceMenuIntent(),
        SingleActivator(LogicalKeyboardKey.f10, shift: true):
            _ShowSourceMenuIntent(),
      },
      actions: {
        _ShowSourceMenuIntent: CallbackAction<_ShowSourceMenuIntent>(
          onInvoke: (_) {
            final trigger = FocusManager.instance.primaryFocus ?? _rowFocus;
            _openMenu(trigger: trigger);
            return null;
          },
        ),
      },
      child: Listener(
        onPointerDown: (event) => _touchStart = event.position,
        onPointerMove: (event) {
          final start = _touchStart;
          if (start != null && (event.position - start).distance > 10) {
            _touchStart = null;
          }
        },
        onPointerCancel: (_) => _touchStart = null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onSecondaryTapDown: widget.selecting
              ? null
              : (details) => _openMenu(
                  position: details.globalPosition,
                  trigger: _rowFocus,
                ),
          onLongPressStart: widget.selecting
              ? null
              : (details) {
                  if (_touchStart != null) {
                    _openMenu(
                      position: details.globalPosition,
                      trigger: _rowFocus,
                    );
                  }
                },
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: _showFocus
                  ? Border.all(color: palette.accent, width: kModuFocusWidth)
                  : Border(top: BorderSide(color: palette.line)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      if (widget.selecting)
                        Semantics(
                          label: '选择 $name',
                          child: Checkbox(
                            value: widget.selected,
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                            onChanged: widget.busy
                                ? null
                                : (value) => widget.onSelect(value!),
                          ),
                        )
                      else
                        ExcludeSemantics(
                          child: Container(
                            width: 48,
                            height: 54,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: source.enabled
                                  ? palette.greenSoft
                                  : palette.soft,
                              borderRadius: const BorderRadius.horizontal(
                                left: Radius.circular(4),
                                right: Radius.circular(8),
                              ),
                            ),
                            child: Text(
                              name.characters.first,
                              style: TextStyle(
                                color: palette.green,
                                fontFamilyFallback: kReaderSerifFallback,
                                fontSize: 25,
                              ),
                            ),
                          ),
                        ),
                      const SizedBox(width: 15),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              style: TextStyle(
                                color: palette.ink,
                                fontSize: 13,
                                fontWeight: source.enabled
                                    ? FontWeight.w500
                                    : FontWeight.w400,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              [
                                bookSourceTypeLabel(source.bookSourceType),
                                source.enabled ? '已启用' : '已停用',
                                if (source.customOrder < 0) '已置顶',
                                if (widget.staticExternal) '尚未连接',
                              ].join(' · '),
                              style: TextStyle(
                                color: palette.muted,
                                fontSize: 10,
                              ),
                            ),
                            Text(
                              groups.isEmpty ? '未分组' : groups.join(' · '),
                              style: TextStyle(
                                color: palette.green,
                                fontSize: 11,
                              ),
                            ),
                            Text(
                              source.bookSourceUrl,
                              style: TextStyle(
                                color: palette.muted,
                                fontSize: 9,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!widget.selecting)
                        IconButton(
                          key: _menuKey,
                          focusNode: _menuFocus,
                          tooltip: '$name的书源菜单',
                          constraints: BoxConstraints.tight(_tapSize),
                          onPressed: widget.busy
                              ? null
                              : () => _openMenu(trigger: _menuFocus),
                          icon: const Icon(Icons.more_horiz_rounded),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: EdgeInsets.only(left: widget.desktop ? 63 : 0),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        SizedBox(
                          width: widget.phone ? double.infinity : null,
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              _switch(
                                name: name,
                                label: '参与搜书',
                                unavailable: searchUnavailable ?? '',
                                value: source.enabled,
                                capable: searchable,
                                onChanged: widget.onSearchEnabled,
                              ),
                              _switch(
                                name: name,
                                label: '开启发现',
                                unavailable: '未配置发现',
                                value: source.enabledExplore,
                                capable: discoverable,
                                onChanged: widget.onDiscoverEnabled,
                              ),
                            ],
                          ),
                        ),
                        if (!widget.selecting && (searchable || discoverable))
                          Wrap(
                            spacing: 4,
                            children: [
                              if (searchable)
                                TextButton(
                                  style: actionStyle,
                                  onPressed: widget.busy
                                      ? null
                                      : widget.onSearch,
                                  child: const Text('去搜书'),
                                ),
                              if (discoverable)
                                TextButton(
                                  style: actionStyle,
                                  onPressed: widget.busy
                                      ? null
                                      : widget.onDiscover,
                                  child: Text(
                                    source.bookSourceType == 2 ? '看分类' : '去逛逛',
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
