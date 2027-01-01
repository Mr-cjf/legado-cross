import 'dart:collection' show IterableExtensions;

import 'package:material_ui/material_ui.dart';

import '../../../core/legado_core.dart';
import '../../../core/models/static_source.dart';
import '../../../core/parser/offline_sample.dart';
import '../data/reader_controller.dart';
import '../data/source_import_service.dart';
import 'book_result_row.dart';
import 'book_source_editor.dart' show bookSourceTypeLabel;
import 'reader_theme.dart';
import 'region_status.dart';
import 'source_log_sheet.dart';

/// 打开「添加书源」对话框：导入书源 → 关键词搜索 → 加入书架。
/// 返回本次成功加入书架的书籍数量。
Future<int> showAddSourceDialog(
  BuildContext context, {
  required ReaderController controller,
  required SourceImportService importService,
  ValueChanged<BookSource>? onDiscoverSource,
  VoidCallback? onSourcesCommitted,
}) async {
  BookSource? discoverSource;
  final added = await showDialog<int>(
    context: context,
    barrierColor: ModuPalette.dialogScrim,
    animationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (dialogContext) => Theme(
      data: buildModuTheme(brightness: Theme.of(dialogContext).brightness),
      child: _AddSourceDialog(
        controller: controller,
        importService: importService,
        onDiscoverSource: onDiscoverSource == null
            ? null
            : (source) => discoverSource = source,
        onSourcesCommitted: onSourcesCommitted,
      ),
    ),
  );
  if (context.mounted && discoverSource != null) {
    onDiscoverSource?.call(discoverSource!);
  }
  return added ?? 0;
}

enum _Stage { input, preview, search }

class _AddSourceDialog extends StatefulWidget {
  const _AddSourceDialog({
    required this.controller,
    required this.importService,
    required this.onDiscoverSource,
    required this.onSourcesCommitted,
  });

  final ReaderController controller;
  final SourceImportService importService;
  final ValueChanged<BookSource>? onDiscoverSource;
  final VoidCallback? onSourcesCommitted;

  @override
  State<_AddSourceDialog> createState() => _AddSourceDialogState();
}

class _AddSourceDialogState extends State<_AddSourceDialog> {
  final TextEditingController _inputController = TextEditingController();
  final TextEditingController _keywordController = TextEditingController();
  final FocusNode _keywordFocus = FocusNode();
  final FocusNode _inputFocus = FocusNode();
  final FocusNode _titleFocus = FocusNode(skipTraversal: true);
  final SourceOperationLog _log = SourceOperationLog();

  _Stage _stage = _Stage.input;
  bool _busy = false;

  /// 当前忙碌是否由「从文件导入」触发，用于让对应按钮显示进度。
  bool _busyFromFile = false;
  String? _error;

  /// 错误是否来自文件导入：显示在文件入口旁，避免与手填输入混淆。
  bool _errorFromFile = false;
  bool _retryInput = false;
  bool _canReuse = true;
  SourceImportPreview? _preview;
  final Set<int> _selectedIndexes = {};

  /// 预览统计缓存：状态计数、可保存条目数、是否有同址已有项，以及当前
  /// 选中的新增/替换数量。只在加载预览与勾选变化时更新，避免每次 build 全表重算。
  List<String> _previewSummary = const <String>[];
  int _previewSelectableCount = 0;
  bool _previewHasExisting = false;
  int _selectedAddCount = 0;
  int _selectedUpdateCount = 0;
  bool _preserveLocal = true;
  SourceImportOutcome? _outcome;
  Set<String> _savedUrls = {};
  Set<String> _newUrls = {};
  List<BookSource> _savedSources = const <BookSource>[];
  bool _savedReadFailed = false;

  /// 复用已有书源失败（无可用书源）时显示的空态提示；有可搜书源时为 null。
  String? _emptyHint;
  List<BookSource> _sources = const <BookSource>[];
  String? _selectedSourceKey;
  List<SearchBook>? _results;
  String? _searchError;
  int _searchRequest = 0;
  String _searchedKeyword = '';
  String? _addingId;
  final Set<String> _addedIds = <String>{};
  int _addedCount = 0;

  bool get _blocked => _busy || _addingId != null;

  @override
  void initState() {
    super.initState();
    _reuseExistingSources();
  }

  @override
  void dispose() {
    _inputController.dispose();
    _keywordController.dispose();
    _keywordFocus.dispose();
    _inputFocus.dispose();
    _titleFocus.dispose();
    _log.dispose();
    super.dispose();
  }

  /// 打开弹窗时复用仓库中已有的可搜书源；没有则停在输入阶段并给出空态提示。
  Future<void> _reuseExistingSources() async {
    final List<BookSource> all;
    try {
      all = await widget.importService.services.repository.getAll();
    } catch (_) {
      // 读取失败不计入空态：停在输入阶段，原有导入入口仍可用。
      _log.note('书源读取', code: 'readFailed', count: 0);
      return;
    }
    if (!mounted) return;
    // 用户已开始输入、导入进行中、已导入成功或已有错误提示时不覆盖当前界面。
    if (_stage != _Stage.input ||
        !_canReuse ||
        _busy ||
        _outcome != null ||
        _error != null ||
        _inputFocus.hasFocus ||
        _inputController.text.trim().isNotEmpty) {
      return;
    }
    final candidates = all.where(_isSearchCandidate).toList();
    // 独立事件（无在途操作）：只记固定阶段与可搜书源数量。
    _log.note('书源读取', code: 'ok', count: candidates.length);
    if (candidates.isNotEmpty) {
      final selected =
          candidates.where(_isSearchable).firstOrNull ?? candidates.first;
      setState(() {
        _emptyHint = null;
        _sources = candidates;
        _savedSources = candidates;
        _selectedSourceKey = selected.sourceKey;
        _stage = _Stage.search;
        _results = null;
        _searchError = null;
        _addedIds.clear();
        _addingId = null;
      });
      return;
    }
    final String hint;
    if (all.isEmpty) {
      hint = '还没有书源，请先导入书源。';
    } else if (!all.any((source) => source.enabled)) {
      hint = '所有书源均已停用。请导入可用于搜书的书源。';
    } else {
      hint = '已启用的书源缺少搜索地址。请导入可用于搜书的书源。';
    }
    setState(() {
      _emptyHint = hint;
    });
  }

  bool _isSearchCandidate(BookSource source) =>
      source.enabled && (source.searchUrl ?? '').trim().isNotEmpty;

  bool _isStaticExternalSource(BookSource source) =>
      widget.importService.services.staticExternalSources &&
      isStaticExternalSource(source);

  String? _searchUnavailableReason(BookSource source) {
    final staticExternal = _isStaticExternalSource(source);
    final configuration = sourceSearchUnavailableReason(
      source,
      staticExternal: staticExternal,
    );
    if (configuration != null) return configuration;
    if (!source.enabled) return '该书源已停用。';
    return staticExternal ? staticSourceSearchUnavailableMessage : null;
  }

  bool _isSearchable(BookSource source) =>
      _searchUnavailableReason(source) == null;

  BookSource? get _selectedSource => _sources
      .where((source) => source.sourceKey == _selectedSourceKey)
      .firstOrNull;

  /// 当前下拉选中的图片源：按 sourceKey 精确命中。
  ///
  /// 未选中任何源，或选中的源不是图片源时返回 null —— 此时不提供分类入口，
  /// 避免「看分类」跳进另一个源。
  BookSource? get _selectedImageSource {
    final key = _selectedSourceKey;
    if (key == null) return null;
    return _imageSourceByKey(key);
  }

  /// 「在此搜书」的目标：优先当前选中的图片源，否则退回已保存列表里的首个图片源。
  BookSource? get _searchHereSource =>
      _selectedImageSource ??
      _savedSources.where((source) => source.bookSourceType == 2).firstOrNull;

  /// 按 sourceKey 在当前列表与已保存列表中查找图片源；命中但不是图片源时返回 null。
  BookSource? _imageSourceByKey(String key) {
    for (final source in _sources) {
      if (source.sourceKey == key) {
        return source.bookSourceType == 2 ? source : null;
      }
    }
    for (final source in _savedSources) {
      if (source.sourceKey == key) {
        return source.bookSourceType == 2 ? source : null;
      }
    }
    return null;
  }

  void _focusAfterBuild(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent != false &&
          node.context?.mounted == true) {
        node.requestFocus();
      }
    });
  }

  Future<void> _readSavedSources() async {
    try {
      final all = await widget.importService.services.repository.getAll();
      if (!mounted) return;
      final saved = all
          .where((source) => _savedUrls.contains(source.sourceKey))
          .toList();
      final candidates = all
          .where(
            (source) =>
                _savedUrls.contains(source.sourceKey) ||
                _isSearchCandidate(source),
          )
          .toList();
      final added = saved.where(
        (source) => _newUrls.contains(source.sourceKey),
      );
      final selected =
          added.where(_isSearchable).firstOrNull ??
          added.firstOrNull ??
          saved.where(_isSearchable).firstOrNull ??
          saved.firstOrNull ??
          candidates.where(_isSearchable).firstOrNull ??
          candidates.firstOrNull;
      setState(() {
        _busy = false;
        _savedReadFailed = false;
        _sources = candidates;
        _savedSources = saved;
        _selectedSourceKey = selected?.sourceKey;
      });
      // 独立事件（无在途操作）：只记固定阶段与已保存书源数量。
      _log.note('书源重读', code: 'ok', count: saved.length);
    } catch (_) {
      if (!mounted) return;
      _log.note('书源重读', code: 'readFailed', count: 0);
      setState(() {
        _busy = false;
        _savedReadFailed = true;
      });
    }
  }

  Future<void> _submitImport() {
    if (_busy) return Future<void>.value();
    final raw = _inputController.text.trim();
    if (raw.isEmpty) {
      _log.note('导入校验', code: 'validation', count: 0);
      setState(() {
        _canReuse = false;
        _error = '请先粘贴书源链接或书源 JSON。';
        _errorFromFile = false;
        _retryInput = false;
      });
      return Future<void>.value();
    }
    return _loadPreview(
      () => widget.importService.previewFromInput(raw),
      fromFile: false,
    );
  }

  Future<void> _pickFile() =>
      _loadPreview(widget.importService.previewFromFile, fromFile: true);

  Future<void> _loadPreview(
    Future<SourceImportPreview?> Function() load, {
    required bool fromFile,
  }) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final previousError = _error;
    final previousErrorFromFile = _errorFromFile;
    final previousRetry = _retryInput;
    setState(() {
      _canReuse = false;
      _busy = true;
      _busyFromFile = fromFile;
      _error = null;
      _retryInput = false;
    });
    try {
      final preview = await _log.run('导入预览', () async {
        final result = await load();
        if (result == null) {
          // 文件选择被取消：只记录固定状态码，不写入任何用户内容。
          _log.note('导入校验', code: 'cancelled', count: 0);
        } else {
          // 只记录通过校验、可保存的书源实际数量。
          _log.note('导入校验', code: 'validation', count: result.selectableCount);
        }
        return result;
      });
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyFromFile = false;
        if (preview == null) {
          _error = previousError;
          _errorFromFile = previousErrorFromFile;
          _retryInput = previousRetry;
        } else {
          _preview = preview;
          _selectedIndexes
            ..clear()
            ..addAll(preview.defaultSelectedItems.map((item) => item.index));
          _refreshPreviewStats();
          _preserveLocal = true;
          _stage = _Stage.preview;
        }
      });
      if (preview != null) _focusAfterBuild(_titleFocus);
    } on SourceImportException catch (error) {
      _inputError(error.message, fromFile: fromFile, canRetry: error.canRetry);
    } catch (_) {
      _inputError('导入书源时出了点问题，请稍后重试。', fromFile: fromFile);
    }
  }

  void _inputError(
    String message, {
    required bool fromFile,
    bool canRetry = true,
  }) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _busyFromFile = false;
      _error = message;
      _errorFromFile = fromFile;
      _retryInput = canRetry && !fromFile;
    });
  }

  /// 保留原错误提示，并在其后直接放文字「查看日志」入口。
  ///
  /// 错误文本用 Expanded 约束宽度，窄屏时优先换行，按钮始终可见可点。
  Widget _errorWithLog(String message) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: _InlineNotice(message: message)),
        const SizedBox(width: 8),
        SourceLogButton(log: _log),
      ],
    );
  }

  /// 扫描一次预览条目，重建统计与已选数量缓存（供 build 直接读取）。
  void _refreshPreviewStats() {
    final preview = _preview;
    if (preview == null) {
      _previewSummary = const <String>[];
      _previewSelectableCount = 0;
      _previewHasExisting = false;
      _selectedAddCount = 0;
      _selectedUpdateCount = 0;
      return;
    }
    final counts = <SourceImportPreviewStatus, int>{
      for (final status in SourceImportPreviewStatus.values) status: 0,
    };
    var selectable = 0;
    var hasExisting = false;
    var add = 0;
    var update = 0;
    final selected = _selectedIndexes;
    for (final item in preview.items) {
      counts[item.status] = (counts[item.status] ?? 0) + 1;
      if (item.isSelectable) selectable += 1;
      if (item.hasExisting) hasExisting = true;
      if (item.isSelectable && selected.contains(item.index)) {
        if (item.existing == null) {
          add += 1;
        } else {
          update += 1;
        }
      }
    }
    _previewSummary = <String>[
      for (final status in SourceImportPreviewStatus.values)
        '${status.label} ${counts[status] ?? 0}',
    ];
    _previewSelectableCount = selectable;
    _previewHasExisting = hasExisting;
    _selectedAddCount = add;
    _selectedUpdateCount = update;
  }

  /// 勾选变化时增量维护已选数量，避免每次点击都重扫整份预览。
  void _applyPreviewSelection(SourceImportPreviewItem item, bool selected) {
    if (!item.isSelectable) return;
    final changed = selected
        ? _selectedIndexes.add(item.index)
        : _selectedIndexes.remove(item.index);
    if (!changed) return;
    final delta = selected ? 1 : -1;
    if (item.existing == null) {
      _selectedAddCount += delta;
    } else {
      _selectedUpdateCount += delta;
    }
  }

  Future<void> _confirmPreview() async {
    final preview = _preview;
    if (_busy || preview == null) return;
    if (_selectedIndexes.isEmpty) {
      _log.note('导入校验', code: 'validation', count: 0);
      setState(() => _error = '请勾选至少一个需要保存的书源。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final SourceImportOutcome outcome;
    try {
      outcome = await _log.run(
        '导入确认',
        () => widget.importService.confirmPreview(
          preview,
          selectedIndexes: _selectedIndexes,
          preserveLocal: _preserveLocal,
        ),
      );
    } on SourceImportException catch (error) {
      _inputError(error.message, fromFile: false, canRetry: false);
      return;
    } catch (_) {
      _inputError('保存书源失败，请重试。', fromFile: false, canRetry: false);
      return;
    }
    _notifySourcesCommitted(outcome);
    if (!mounted) return;
    setState(() {
      _outcome = outcome;
      // 以确认后的实际保存结果为准，避免预览阶段的规划键与落库键不同。
      _savedUrls = {for (final item in outcome.itemResults) item.sourceKey};
      _newUrls = {
        for (final item in outcome.itemResults)
          if (item.isAdded) item.sourceKey,
      };
      _stage = _Stage.search;
      _sources = const [];
      _savedSources = const [];
      _selectedSourceKey = null;
      _results = null;
      _searchError = null;
      _addedIds.clear();
    });
    _focusAfterBuild(_titleFocus);
    await _readSavedSources();
  }

  void _notifySourcesCommitted(SourceImportOutcome outcome) {
    if (outcome.importedCount <= 0) return;
    try {
      widget.onSourcesCommitted?.call();
    } catch (_) {
      // 书源已成功写入；通知回调异常不能回退为保存失败。
      return;
    }
  }

  Future<void> _submitSearch() async {
    if (_blocked) return;
    final source = _selectedSource;
    if (source == null || !_isSearchable(source)) return;
    final keyword = _keywordController.text.trim();
    if (keyword.isEmpty) {
      setState(() {
        _searchError = '先输入书名或作者，再开始搜索。';
        _results = null;
      });
      return;
    }
    final request = ++_searchRequest;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _searchError = null;
      _results = null;
      _searchedKeyword = keyword;
      _addingId = null;
    });
    try {
      final books = await _log.run('搜索', () async {
        final result = await widget.importService.search(source, keyword);
        // 只记固定解析阶段与结果数量，不含关键词、书名或任何站点信息；
        // 重复搜索各自生成新操作号，历史保留在同一 SourceOperationLog。
        _log.note('搜索解析', code: 'ok', count: result.length);
        return result;
      });
      if (!mounted || request != _searchRequest) return;
      setState(() {
        _busy = false;
        _results = books;
      });
    } catch (error) {
      if (!mounted || request != _searchRequest) return;
      final reason = sourceSearchFailureMessage(error);
      setState(() {
        _busy = false;
        _searchError = reason;
        if (reason == null) _results = const [];
      });
    }
  }

  Future<void> _addBook(SearchBook result, BookSource source) async {
    if (_blocked) return;
    final sample = OfflineSample.tryParse(source);
    if (sample != null && sample.containsPath(result.bookUrl)) {
      setState(() => _searchError = '离线回放样本暂不支持加入书架，仍可阅读。');
      return;
    }
    final shelfBook = widget.importService.buildShelfBook(
      book: result,
      source: source,
      keyword: _searchedKeyword,
    );
    if (_addedIds.contains(shelfBook.id) ||
        widget.controller.findBook(shelfBook.id) != null) {
      setState(() => _addedIds.add(shelfBook.id));
      return;
    }
    setState(() {
      _addingId = shelfBook.id;
      _searchError = null;
    });
    try {
      final added = await widget.controller.addBook(shelfBook);
      if (!mounted) return;
      setState(() {
        _addingId = null;
        _addedIds.add(shelfBook.id);
        if (added) _addedCount += 1;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _addingId = null;
        _searchError = '加入书架失败，请稍后重试。';
      });
    }
  }

  void _backToInput() {
    final wasPreview = _stage == _Stage.preview;
    setState(() {
      _searchRequest += 1;
      _stage = _Stage.input;
      _canReuse = false;
      _outcome = null;
      _preview = null;
      _selectedIndexes.clear();
      _refreshPreviewStats();
      _savedReadFailed = false;
      _emptyHint = null;
      _error = null;
      _errorFromFile = false;
      _retryInput = false;
      _busyFromFile = false;
      _results = null;
      _searchError = null;
      _addedIds.clear();
      _addingId = null;
    });
    _focusAfterBuild(wasPreview ? _inputFocus : _titleFocus);
  }

  void _close() {
    Navigator.of(context).pop(_addedCount);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final phone = media.width < 600;
    final palette = ModuPalette.of(context);
    return PopScope(
      canPop: !_blocked,
      child: Dialog(
        backgroundColor: palette.surface,
        alignment: phone ? Alignment.bottomCenter : Alignment.center,
        insetPadding: phone ? EdgeInsets.zero : const EdgeInsets.all(20),
        insetAnimationDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 100),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: phone
              ? const BorderRadius.vertical(top: Radius.circular(18))
              : BorderRadius.circular(16),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: _stage == _Stage.preview ? 880 : 580,
            maxHeight: media.height * (phone ? .88 : .90),
          ),
          child: SizedBox(
            width: double.infinity,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final content = Padding(
                  padding: EdgeInsets.fromLTRB(
                    phone ? 16 : 22,
                    4,
                    phone ? 16 : 22,
                    16,
                  ),
                  child: switch (_stage) {
                    _Stage.input => _buildInputStage(),
                    _Stage.preview => _buildPreviewStage(),
                    _Stage.search => _buildSearchStage(),
                  },
                );
                final scrollWholeDialog = constraints.maxHeight < 300;
                const fixedScroll = NeverScrollableScrollPhysics();
                return SingleChildScrollView(
                  primary: false,
                  physics: scrollWholeDialog ? null : fixedScroll,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: scrollWholeDialog
                          ? double.infinity
                          : constraints.maxHeight,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildHeader(),
                        Flexible(
                          flex: scrollWholeDialog ? 0 : 1,
                          child: SingleChildScrollView(
                            key: PageStorageKey(_stage),
                            primary: false,
                            physics: scrollWholeDialog ? fixedScroll : null,
                            child: content,
                          ),
                        ),
                        _buildFooter(),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final title = switch (_stage) {
      _Stage.input => '添加书源',
      _Stage.preview => '确认导入书源',
      _Stage.search => '搜索并加入书架',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Focus(
              focusNode: _titleFocus,
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
          ),
          SourceLogButton(log: _log, compact: true),
          IconButton(
            tooltip: '关闭',
            onPressed: _blocked ? null : _close,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter() {
    // 已选数量由缓存字段提供，避免每次 build 全表扫描几千条预览条目。
    final selectedAdd = _selectedAddCount;
    final selectedUpdate = _selectedUpdateCount;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_stage == _Stage.preview) ...[
                Semantics(
                  liveRegion: true,
                  child: Text(
                    '已选：新增 $selectedAdd 个，替换 $selectedUpdate 个',
                    style: TextStyle(
                      color: ModuPalette.of(context).muted,
                      fontSize: 11,
                      height: 1.5,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
              ],
              if (_stage == _Stage.preview && _error != null)
                _errorWithLog(_error!),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 4,
                children: switch (_stage) {
                  _Stage.input => [
                    TextButton(
                      onPressed: _busy ? null : _close,
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: _busy ? null : _submitImport,
                      child: Semantics(
                        label: '识别并预览',
                        excludeSemantics: true,
                        child: const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('识别并预览'),
                            Text('导入书源', style: TextStyle(fontSize: 10)),
                          ],
                        ),
                      ),
                    ),
                  ],
                  _Stage.preview => [
                    OutlinedButton(
                      onPressed: _busy ? null : _backToInput,
                      child: const Text('重新选择'),
                    ),
                    FilledButton(
                      onPressed: _busy || _previewSelectableCount == 0
                          ? null
                          : _confirmPreview,
                      child: Text(_busy ? '正在保存…' : '保存所选书源'),
                    ),
                  ],
                  _Stage.search => [
                    TextButton(
                      onPressed: _blocked ? null : _backToInput,
                      child: const Text('再导入一个'),
                    ),
                    FilledButton(
                      onPressed: _blocked ? null : _close,
                      child: const Text('完成'),
                    ),
                  ],
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildInputStage() {
    final palette = ModuPalette.of(context);
    final fileBusy = _busy && _busyFromFile;
    final emptyHint = _emptyHint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('选个书源文件，或粘贴链接 / JSON。'),
        if (emptyHint != null) _InlineNotice(message: emptyHint, error: false),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: CustomPaint(
            foregroundPainter: _DashedFileBorder(
              _busy ? palette.line : palette.green,
            ),
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _pickFile,
              style:
                  OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(60),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ).copyWith(
                    side: WidgetStateProperty.resolveWith((states) {
                      return states.contains(WidgetState.focused)
                          ? BorderSide(
                              color: palette.accent,
                              width: kModuFocusWidth,
                            )
                          : BorderSide.none;
                    }),
                  ),
              icon: const Icon(Icons.folder_open_rounded, size: 19),
              label: Text(fileBusy ? '正在导入文件…' : '从文件导入'),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '支持 UTF-8 编码的 .json 或 .txt 书源，'
          '最大 ${_formatFileLimit(widget.importService.maxFileImportBytes)}。',
          style: TextStyle(color: palette.muted, fontSize: 11, height: 1.5),
        ),
        if (_errorFromFile && _error != null) _errorWithLog(_error!),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              Expanded(child: Divider()),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Text('或'),
              ),
              Expanded(child: Divider()),
            ],
          ),
        ),
        TextField(
          controller: _inputController,
          focusNode: _inputFocus,
          enabled: !_busy,
          minLines: 3,
          maxLines: 6,
          keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(
            labelText: '书源链接或 JSON',
            alignLabelWithHint: true,
            hintText: 'https://example.com/booksource.json\n或在这里粘贴书源 JSON…',
          ),
          onChanged: (_) {
            _canReuse = false;
            if (_error != null && !_errorFromFile) {
              setState(() {
                _error = null;
                _retryInput = false;
              });
            }
          },
        ),
        if (!_errorFromFile && _error != null) _errorWithLog(_error!),
        if (_retryInput)
          TextButton(onPressed: _submitImport, child: const Text('重试识别')),
        if (_busy)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RegionStatus(
                  kind: RegionStatusKind.loading,
                  message: fileBusy
                      ? '正在识别文件内容，大文件可能需要几秒…'
                      : '正在识别书源…',
                ),
                // 大文件解析没有可读的实际进度，用不确定进度条给出持续反馈。
                if (fileBusy) ...[
                  const SizedBox(height: 8),
                  const LinearProgressIndicator(),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildPreviewSummary() {
    // 统计在预览加载与勾选时算好（_refreshPreviewStats），build 只读缓存。
    final entries = _previewSummary;
    return Semantics(
      liveRegion: true,
      label: entries.join(' · '),
      child: ExcludeSemantics(
        child: Wrap(
          runSpacing: 2,
          children: <Widget>[
            for (var index = 0; index < entries.length; index++)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(entries[index], softWrap: false),
                  if (index < entries.length - 1)
                    const Text(' ·', softWrap: false),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewStage() {
    final preview = _preview!;
    final palette = ModuPalette.of(context);
    final viewport = MediaQuery.sizeOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPreviewSummary(),
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: viewport.height * .38),
          child: ListView.builder(
            key: const PageStorageKey('source-import-preview'),
            primary: false,
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            itemCount: preview.items.length,
            itemBuilder: (context, index) {
              final item = preview.items[index];
              final source = item.source;
              return _ImportPreviewRow(
                item: item,
                staticExternal:
                    source != null && _isStaticExternalSource(source),
                selected: _selectedIndexes.contains(item.index),
                onChanged: !item.isSelectable || _busy
                    ? null
                    : (selected) {
                        setState(() {
                          _applyPreviewSelection(item, selected);
                          _error = null;
                        });
                      },
              );
            },
          ),
        ),
        if (_busy)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: RegionStatus(
              kind: RegionStatusKind.loading,
              message: '正在保存 ${_selectedAddCount + _selectedUpdateCount} 个书源…',
            ),
          ),
        if (_previewHasExisting)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('保留本地名称、分组及搜索 / 发现开关'),
            value: _preserveLocal,
            onChanged: _busy
                ? null
                : (value) => setState(() {
                    _preserveLocal = value!;
                    _error = null;
                  }),
          ),
        if (_previewSelectableCount == 0)
          _errorWithLog('没有可保存的书源，请修正内容后重新选择。'),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            '已识别配置结构。保存前可勾选需要的书源，规则仍待实际访问验证。',
            style: TextStyle(color: palette.muted, fontSize: 11, height: 1.5),
          ),
        ),
      ],
    );
  }

  Widget _buildSearchStage() {
    final source = _selectedSource;
    final unavailable = source == null
        ? null
        : _searchUnavailableReason(source);
    final outcome = _outcome;
    // 「看分类」只跟随当前下拉选中的源；没有选中图片源时不提供该入口。
    final imageSource = _selectedImageSource;
    final searchHereSource = _searchHereSource;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (outcome != null) ...[
          _ImportSummaryBox(outcome: outcome, addedCount: _addedCount),
          const SizedBox(height: 16),
        ],
        if (imageSource != null || searchHereSource != null)
          Wrap(
            spacing: 8,
            children: [
              if (imageSource != null &&
                  imageSource.enabledExplore &&
                  sourceHasDiscoverCapability(imageSource) &&
                  widget.onDiscoverSource != null)
                OutlinedButton(
                  onPressed: _blocked
                      ? null
                      : () {
                          widget.onDiscoverSource!(imageSource);
                          _close();
                        },
                  child: const Text('看分类'),
                ),
              if (searchHereSource != null && _isSearchable(searchHereSource))
                OutlinedButton(
                  onPressed: _blocked
                      ? null
                      : () {
                          _chooseSource(searchHereSource.sourceKey);
                          _focusAfterBuild(_keywordFocus);
                        },
                  child: const Text('在此搜书'),
                ),
            ],
          ),
        if (_savedReadFailed)
          RegionStatus(
            kind: RegionStatusKind.error,
            message: '书源已保存，无法读取书源列表',
            onAction: () {
              setState(() {
                _savedReadFailed = false;
                _busy = true;
              });
              _readSavedSources();
            },
            fallbackFocusNode: _titleFocus,
          )
        else if (source == null)
          _busy
              ? const RegionStatus(
                  kind: RegionStatusKind.loading,
                  message: '正在读取已保存的书源…',
                )
              : const _InlineNotice(
                  message: '已导入书源，但当前没有可用于搜索的书源。',
                  error: false,
                )
        else ...[
          if (_sources.length > 1)
            InputDecorator(
              decoration: const InputDecoration(labelText: '选择要搜索的书源'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: source.sourceKey,
                  items: _sourceDropdownItems(source),
                  onChanged: _addingId != null
                      ? null
                      : _onSourceDropdownChanged,
                ),
              ),
            )
          else
            InputDecorator(
              decoration: const InputDecoration(labelText: '书源'),
              child: Text(sourceSearchDisplayName(source)),
            ),
          const SizedBox(height: 12),
          if (unavailable != null)
            _InlineNotice(message: unavailable, error: false),
          TextField(
            controller: _keywordController,
            focusNode: _keywordFocus,
            enabled: !_blocked && unavailable == null,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _submitSearch(),
            onChanged: (_) {
              if (_searchError != null) setState(() => _searchError = null);
            },
            decoration: const InputDecoration(
              labelText: '搜索关键词',
              hintText: '输入书名或作者',
              prefixIcon: Icon(Icons.search_rounded, size: 19),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton(
              onPressed: _blocked || unavailable != null ? null : _submitSearch,
              child: const Text('搜索'),
            ),
          ),
          const SizedBox(height: 8),
          if (_searchError case final error?) _InlineNotice(message: error),
          if (_busy)
            const RegionStatus(
              kind: RegionStatusKind.loading,
              message: '正在搜索书源…',
            )
          else if (_results case final results?) ...[
            if (results.isEmpty)
              _InlineNotice(message: '找到 0 本书。换个关键词或书源试试。', error: false)
            else ...[
              Semantics(
                liveRegion: true,
                child: Text('找到 ${results.length} 本'),
              ),
              for (final result in results) _buildResultTile(result, source),
            ],
          ],
        ],
      ],
    );
  }

  void _chooseSource(String? value) {
    setState(() {
      _searchRequest += 1;
      _selectedSourceKey = value;
      _results = null;
      _searchError = null;
      _busy = false;
    });
  }

  /// 下拉一次最多构建多少条候选。书源规模大时只展示当前选中项与少量候选，
  /// 其余通过「搜索全部书源…」打开可搜索弹窗按需查找。
  static const int _sourcePickerLimit = 12;

  /// 「搜索全部书源…」项的哨兵值；只用于触发弹窗，不会成为选中值。
  static const String _sourcePickerSentinel = '\u0000pick-more';

  bool get _sourcePickerTruncated => _sources.length > _sourcePickerLimit;

  /// 截断后的下拉候选：当前选中的书源始终在列（避免 DropdownButton 断言），
  /// 其余按原顺序补足上限。
  List<BookSource> _pickerCandidates(BookSource selected) {
    if (!_sourcePickerTruncated) return _sources;
    final candidates = <BookSource>[selected];
    final seen = <String>{selected.sourceKey};
    for (final source in _sources) {
      if (candidates.length >= _sourcePickerLimit) break;
      if (seen.add(source.sourceKey)) candidates.add(source);
    }
    return candidates;
  }

  String _sourceLabel(BookSource source) =>
      '${sourceSearchDisplayName(source)}'
      '${_isSearchable(source) ? '' : '（不可搜）'}';

  List<DropdownMenuItem<String>> _sourceDropdownItems(BookSource source) {
    final truncated = _sourcePickerTruncated;
    return <DropdownMenuItem<String>>[
      if (truncated)
        DropdownMenuItem(
          value: _sourcePickerSentinel,
          child: Text(
            '搜索全部 ${_sources.length} 个书源…',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      for (final candidate in _pickerCandidates(source))
        DropdownMenuItem(
          value: candidate.sourceKey,
          child: Text(
            _sourceLabel(candidate),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
    ];
  }

  void _onSourceDropdownChanged(String? value) {
    if (_addingId != null) return;
    if (value == _sourcePickerSentinel) {
      // 哨兵项不改变当前选中源，只打开可搜索列表。
      _openSourcePicker();
      return;
    }
    _chooseSource(value);
  }

  Future<void> _openSourcePicker() async {
    if (_blocked) return;
    final picked = await showDialog<String>(
      context: context,
      barrierColor: ModuPalette.dialogScrim,
      animationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (dialogContext) => Theme(
        data: buildModuTheme(brightness: Theme.of(dialogContext).brightness),
        child: _SourcePickerDialog(
          sources: _sources,
          selectedKey: _selectedSourceKey,
          labelOf: _sourceLabel,
        ),
      ),
    );
    if (!mounted || picked == null) return;
    _chooseSource(picked);
  }

  Widget _buildResultTile(SearchBook result, BookSource source) {
    final shelfBook = widget.importService.buildShelfBook(
      book: result,
      source: source,
      keyword: _searchedKeyword,
    );
    final added =
        _addedIds.contains(shelfBook.id) ||
        widget.controller.findBook(shelfBook.id) != null;
    final adding = _addingId == shelfBook.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BookResultRow(
          book: result,
          layout: BookResultLayout.search,
          inShelf: added,
        ),
        if (!added)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: OutlinedButton(
              onPressed: _blocked ? null : () => _addBook(result, source),
              child: Text(adding ? '加入中…' : '加入书架'),
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// 「搜索全部书源」弹窗：书源规模大时（如 9,000+ 条）先按关键词过滤，再按页
/// 展示候选，每次最多渲染 [_SourcePickerDialogState._pageSize] 条，绝不为全部
/// 候选一次性建菜单项。
class _SourcePickerDialog extends StatefulWidget {
  const _SourcePickerDialog({
    required this.sources,
    required this.selectedKey,
    required this.labelOf,
  });

  final List<BookSource> sources;
  final String? selectedKey;
  final String Function(BookSource source) labelOf;

  @override
  State<_SourcePickerDialog> createState() => _SourcePickerDialogState();
}

class _SourcePickerDialogState extends State<_SourcePickerDialog> {
  /// 每次最多展示多少条候选；其余靠输入关键词缩小范围或「加载更多」分页。
  static const int _pageSize = 50;

  final TextEditingController _queryController = TextEditingController();

  /// 与 [widget.sources] 一一对应的小写检索串，避免每次按键都对全量字段重做
  /// 小写转换与字符串拼接。
  late final List<String> _haystack = <String>[
    for (final source in widget.sources)
      '${source.bookSourceName}\n${source.bookSourceUrl}\n'
              '${source.bookSourceGroup ?? ''}'
          .toLowerCase(),
  ];

  String _query = '';
  int _visibleLimit = _pageSize;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    final query = value.trim().toLowerCase();
    if (query == _query) return;
    setState(() {
      _query = query;
      // 换关键词后回到第一页，避免上一次「加载更多」放大新结果。
      _visibleLimit = _pageSize;
    });
  }

  /// 按当前查询词匹配候选；未输入关键词时把当前选中项置顶，避免它排到几千条
  /// 之后看不到。返回值只用于计数与当前页渲染，不用于一次性生成菜单项。
  List<BookSource> _matches() {
    final query = _query;
    final matched = <BookSource>[];
    for (var i = 0; i < widget.sources.length; i++) {
      if (query.isEmpty || _haystack[i].contains(query)) {
        matched.add(widget.sources[i]);
      }
    }
    final selectedKey = widget.selectedKey;
    if (query.isEmpty && selectedKey != null) {
      final index = matched.indexWhere(
        (source) => source.sourceKey == selectedKey,
      );
      if (index > 0) matched.insert(0, matched.removeAt(index));
    }
    return matched;
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final media = MediaQuery.sizeOf(context);
    final matches = _matches();
    final shown = matches.length > _visibleLimit
        ? _visibleLimit
        : matches.length;
    final remaining = matches.length - shown;
    return Dialog(
      backgroundColor: palette.surface,
      insetPadding: const EdgeInsets.all(20),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 520,
          maxHeight: media.height * .85,
        ),
        child: SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          '选择书源',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: TextField(
                  key: const ValueKey('source-picker-query'),
                  controller: _queryController,
                  autofocus: true,
                  onChanged: _onQueryChanged,
                  decoration: const InputDecoration(
                    labelText: '搜索书源',
                    hintText: '输入名称、地址或分组',
                    prefixIcon: Icon(Icons.search_rounded, size: 19),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                child: Text(
                  '共 ${widget.sources.length} 个书源，匹配 ${matches.length} 个，'
                  '已显示 $shown 个',
                  style: TextStyle(
                    color: palette.muted,
                    fontSize: 11,
                    height: 1.5,
                  ),
                ),
              ),
              Flexible(
                child: matches.isEmpty
                    ? const _InlineNotice(
                        message: '没有匹配的书源，换个关键词试试。',
                        error: false,
                      )
                    : ListView.builder(
                        key: const PageStorageKey('source-picker-results'),
                        primary: false,
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        itemCount: shown,
                        itemBuilder: (context, index) {
                          final source = matches[index];
                          final selected =
                              source.sourceKey == widget.selectedKey;
                          return ListTile(
                            key: ValueKey(
                              'source-picker-${source.sourceKey}',
                            ),
                            dense: true,
                            selected: selected,
                            title: Text(
                              widget.labelOf(source),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              source.sourceKey,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: selected
                                ? const Icon(Icons.check_rounded, size: 18)
                                : null,
                            onTap: () =>
                                Navigator.of(context).pop(source.sourceKey),
                          );
                        },
                      ),
              ),
              if (remaining > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      key: const ValueKey('source-picker-more'),
                      onPressed: () =>
                          setState(() => _visibleLimit += _pageSize),
                      child: Text('加载更多（还有 $remaining 个）'),
                    ),
                  ),
                ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ImportSummaryBox extends StatelessWidget {
  const _ImportSummaryBox({required this.outcome, required this.addedCount});

  final SourceImportOutcome outcome;
  final int addedCount;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.greenSoft,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(liveRegion: true, child: Text(outcome.summary)),
            for (final message in outcome.messages)
              Text(message, style: const TextStyle(fontSize: 11)),
            if (addedCount > 0)
              Semantics(
                liveRegion: true,
                child: Text('已加入 $addedCount 本书到书架。'),
              ),
          ],
        ),
      ),
    );
  }
}

String _formatFileLimit(int bytes) {
  const mib = 1024 * 1024;
  if (bytes >= mib && bytes % mib == 0) return '${bytes ~/ mib} MiB';
  const kib = 1024;
  if (bytes >= kib && bytes % kib == 0) return '${bytes ~/ kib} KiB';
  return '$bytes 字节';
}

class _InlineNotice extends StatelessWidget {
  const _InlineNotice({required this.message, this.error = true});

  final String message;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: TextStyle(
            color: error ? palette.errorInk : palette.text,
            fontSize: error ? 11 : 12,
            height: error ? 20 / 11 : 1.6,
          ),
        ),
      ),
    );
  }
}

class _DashedFileBorder extends CustomPainter {
  const _DashedFileBorder(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(.5),
          const Radius.circular(7),
        ),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke;
    for (final metric in path.computeMetrics()) {
      for (var offset = 0.0; offset < metric.length; offset += 8) {
        canvas.drawPath(metric.extractPath(offset, offset + 4), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedFileBorder oldDelegate) =>
      color != oldDelegate.color;
}

class _ImportPreviewRow extends StatelessWidget {
  const _ImportPreviewRow({
    required this.item,
    required this.staticExternal,
    required this.selected,
    this.onChanged,
  });

  final SourceImportPreviewItem item;
  final bool staticExternal;
  final bool selected;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final source = item.source;
    final uri = Uri.tryParse(item.displayUrl);
    final safeAddress = uri?.userInfo.isNotEmpty == true
        ? uri!.replace(userInfo: '').toString()
        : item.displayUrl;
    final caption = TextStyle(color: palette.text, fontSize: 11, height: 1.6);
    final details = [
      if (source != null) ...[
        bookSourceTypeLabel(source.bookSourceType),
        item.enabledLabel,
        sourceSearchUnavailableReason(source, staticExternal: staticExternal) ??
            (staticExternal ? staticSourceSearchUnavailableMessage : '支持搜索'),
        item.discoverCapable ? '有发现入口' : '未配置发现',
      ],
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: palette.line)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              label: '选择 ${item.displayName}，${item.statusLabel}',
              child: Checkbox(
                key: ValueKey('import-source-${item.index}'),
                value: selected,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onChanged: onChanged == null
                    ? null
                    : (value) => onChanged!(value!),
              ),
            ),
            SizedBox(width: MediaQuery.sizeOf(context).width < 600 ? 10 : 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Text(
                        item.displayName,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        item.statusLabel,
                        style: caption.copyWith(
                          color: item.isValid
                              ? palette.green
                              : palette.errorInk,
                        ),
                      ),
                    ],
                  ),
                  if (safeAddress.isNotEmpty) Text(safeAddress, style: caption),
                  if (details.isNotEmpty)
                    Text(details.join(' · '), style: caption),
                  if (source != null &&
                      {1, 3, 4}.contains(source.bookSourceType))
                    Text('此类型可保存配置，阅读支持待接入。', style: caption),
                  for (final issue in item.issues)
                    Text(
                      issue.formatted,
                      style: caption.copyWith(color: palette.errorInk),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
