import 'package:material_ui/material_ui.dart';

import '../../../core/legado_core.dart';
import '../data/reader_controller.dart';
import '../data/source_import_service.dart';
import 'book_cover.dart';
import 'reader_theme.dart';

/// 打开「添加书源」对话框：导入书源 → 关键词搜索 → 加入书架。
/// 返回本次成功加入书架的书籍数量。
Future<int> showAddSourceDialog(
  BuildContext context, {
  required ReaderController controller,
  required SourceImportService importService,
}) async {
  final added = await showDialog<int>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.64),
    builder: (dialogContext) =>
        _AddSourceDialog(controller: controller, importService: importService),
  );
  return added ?? 0;
}

enum _Stage { input, search }

class _AddSourceDialog extends StatefulWidget {
  const _AddSourceDialog({
    required this.controller,
    required this.importService,
  });

  final ReaderController controller;
  final SourceImportService importService;

  @override
  State<_AddSourceDialog> createState() => _AddSourceDialogState();
}

class _AddSourceDialogState extends State<_AddSourceDialog> {
  final TextEditingController _inputController = TextEditingController();
  final TextEditingController _keywordController = TextEditingController();
  final FocusNode _keywordFocus = FocusNode();

  _Stage _stage = _Stage.input;
  bool _busy = false;
  String? _error;
  String? _errorDetail;
  SourceImportOutcome? _outcome;
  List<BookSource> _sources = const <BookSource>[];
  String? _selectedSourceUrl;
  List<SearchBook>? _results;
  String? _searchError;
  String? _searchErrorDetail;
  String _searchedKeyword = '';
  String? _addingId;
  final Set<String> _addedIds = <String>{};
  int _addedCount = 0;

  @override
  void dispose() {
    _inputController.dispose();
    _keywordController.dispose();
    _keywordFocus.dispose();
    super.dispose();
  }

  bool _isSearchable(BookSource source) =>
      source.enabled && (source.searchUrl ?? '').trim().isNotEmpty;

  BookSource? get _selectedSource {
    if (_sources.isEmpty) return null;
    for (final source in _sources) {
      if (source.bookSourceUrl == _selectedSourceUrl) return source;
    }
    return _sources.first;
  }

  String _sourceLabel(BookSource source) {
    final name = source.bookSourceName.trim();
    return name.isEmpty ? '未命名书源' : name;
  }

  Future<void> _submitImport() async {
    if (_busy) return;
    final raw = _inputController.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _error = '请先粘贴书源链接或书源 JSON。';
        _errorDetail = null;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _errorDetail = null;
    });
    try {
      final before = (await widget.importService.services.repository.getAll())
          .map((source) => source.bookSourceUrl)
          .toSet();
      final outcome = await widget.importService.importFromInput(raw);
      if (!mounted) return;
      final all = await widget.importService.services.repository.getAll();
      final searchable = all.where(_isSearchable).toList();
      final fresh = searchable
          .where((source) => !before.contains(source.bookSourceUrl))
          .toList();
      final selected = fresh.isNotEmpty
          ? fresh.first
          : (searchable.isNotEmpty ? searchable.first : null);
      setState(() {
        _busy = false;
        _outcome = outcome;
        _sources = searchable;
        _selectedSourceUrl = selected?.bookSourceUrl;
        _stage = _Stage.search;
        _results = null;
        _searchError = null;
        _searchErrorDetail = null;
        _addedIds.clear();
        _addingId = null;
      });
    } on SourceImportException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
        _errorDetail = error.detail;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '导入书源时出了点问题，请稍后重试。';
        _errorDetail = '$error';
      });
    }
  }

  Future<void> _submitSearch() async {
    if (_busy) return;
    final keyword = _keywordController.text.trim();
    if (keyword.isEmpty) {
      setState(() {
        _searchError = '先输入书名或作者，再开始搜索。';
        _searchErrorDetail = null;
        _results = null;
      });
      return;
    }
    final source = _selectedSource;
    if (source == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _searchError = null;
      _searchErrorDetail = null;
      _results = null;
      _searchedKeyword = keyword;
      _addingId = null;
    });
    try {
      final books = await widget.importService.search(source, keyword);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _results = books;
      });
    } on SourceSearchException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _searchError = error.message;
      });
    } on SourceImportException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _searchError = error.message;
        _searchErrorDetail = error.detail;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _searchError = '搜索时出了点问题，请稍后重试。';
        _searchErrorDetail = '$error';
      });
    }
  }

  Future<void> _addBook(SearchBook result, BookSource source) async {
    if (_addingId != null) return;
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
      _searchErrorDetail = null;
    });
    try {
      final added = await widget.controller.addBook(shelfBook);
      if (!mounted) return;
      setState(() {
        _addingId = null;
        _addedIds.add(shelfBook.id);
        if (added) _addedCount += 1;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _addingId = null;
        _searchError = '加入书架失败，请稍后重试。';
        _searchErrorDetail = '$error';
      });
    }
  }

  void _backToInput() {
    setState(() {
      _stage = _Stage.input;
      _error = null;
      _errorDetail = null;
      _results = null;
      _searchError = null;
      _searchErrorDetail = null;
      _addedIds.clear();
      _addingId = null;
    });
  }

  void _close() {
    Navigator.of(context).pop(_addedCount);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 580,
          maxHeight: media.size.height * 0.86,
        ),
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: ShelfPalette.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: ShelfPalette.line),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.5),
                blurRadius: 42,
                offset: const Offset(0, 18),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 4, 22, 20),
                  child: _stage == _Stage.input
                      ? _buildInputStage()
                      : _buildSearchStage(),
                ),
              ),
              _buildFooter(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final isInput = _stage == _Stage.input;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 10, 8),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: ShelfPalette.accent.withValues(alpha: 0.13),
              shape: BoxShape.circle,
              border: Border.all(
                color: ShelfPalette.accent.withValues(alpha: 0.36),
              ),
            ),
            child: Icon(
              isInput
                  ? Icons.add_link_rounded
                  : Icons.travel_explore_rounded,
              size: 20,
              color: ShelfPalette.accent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isInput ? '添加书源' : '搜索并加入书架',
                  style: const TextStyle(
                    color: ShelfPalette.text,
                    fontFamilyFallback: kReaderSerifFallback,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  isInput ? '粘贴 Legado 书源链接或 JSON' : '选一个书源，搜索关键词后把书加入书架',
                  style: const TextStyle(
                    color: ShelfPalette.muted,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: _busy ? null : _close,
            icon: const Icon(
              Icons.close_rounded,
              color: ShelfPalette.muted,
              size: 21,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter() {
    if (_stage == _Stage.input) {
      return Container(
        padding: const EdgeInsets.fromLTRB(22, 14, 22, 18),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: ShelfPalette.line)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: _busy ? null : _close,
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _busy ? null : _submitImport,
              icon: _busy
                  ? const _ButtonSpinner()
                  : const Icon(Icons.download_rounded, size: 18),
              label: Text(_busy ? '正在导入…' : '导入书源'),
            ),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 22, 18),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: ShelfPalette.line)),
      ),
      child: Row(
        children: [
          TextButton.icon(
            onPressed: _busy ? null : _backToInput,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('再导入一个'),
          ),
          const Spacer(),
          FilledButton(
            onPressed: _busy ? null : _close,
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  Widget _buildInputStage() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          '支持两种方式：\n· 书源链接：以 http(s):// 开头、返回书源 JSON 的地址\n· 书源 JSON：从 Legado 导出的书源文本（单个对象或数组）',
          style: TextStyle(
            color: ShelfPalette.muted,
            fontSize: 12.5,
            height: 1.65,
          ),
        ),
        const SizedBox(height: 16),
        const _FieldLabel('书源链接或 JSON'),
        const SizedBox(height: 8),
        TextField(
          controller: _inputController,
          enabled: !_busy,
          minLines: 4,
          maxLines: 7,
          keyboardType: TextInputType.multiline,
          style: const TextStyle(
            color: ShelfPalette.text,
            fontSize: 13.5,
            height: 1.5,
          ),
          decoration: const InputDecoration(
            hintText: 'https://example.com/booksource.json\n或在这里粘贴书源 JSON…',
          ),
          onChanged: (_) {
            if (_error != null) {
              setState(() {
                _error = null;
                _errorDetail = null;
              });
            }
          },
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          _ErrorBox(message: _error!, detail: _errorDetail),
        ],
        const SizedBox(height: 14),
        const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(
                Icons.info_outline_rounded,
                size: 14,
                color: ShelfPalette.faint,
              ),
            ),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                '书源会保存在本机；没有网络时，内置演示书籍依然可以离线阅读。',
                style: TextStyle(
                  color: ShelfPalette.faint,
                  fontSize: 11.5,
                  height: 1.5,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSearchStage() {
    final source = _selectedSource;
    final outcome = _outcome;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _ImportSummaryBox(outcome: outcome, addedCount: _addedCount),
        const SizedBox(height: 16),
        if (_sources.isEmpty || source == null) ...[
          const _PlaceholderHint(
            icon: Icons.search_off_rounded,
            text: '已导入书源，但它没有配置搜索地址，无法按关键词找书。\n可以先返回书架，用内置演示书籍离线阅读。',
          ),
        ] else ...[
          if (_sources.length > 1) ...[
            const _FieldLabel('选择要搜索的书源'),
            const SizedBox(height: 8),
            _SourceDropdown(
              sources: _sources,
              value: source.bookSourceUrl,
              enabled: !_busy,
              labelFor: _sourceLabel,
              onChanged: (value) {
                setState(() {
                  _selectedSourceUrl = value;
                  _results = null;
                  _searchError = null;
                  _searchErrorDetail = null;
                });
              },
            ),
            const SizedBox(height: 14),
          ] else ...[
            const _FieldLabel('书源'),
            const SizedBox(height: 8),
            Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: ShelfPalette.surfaceHigh,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: ShelfPalette.line),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.link_rounded,
                    size: 16,
                    color: ShelfPalette.muted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _sourceLabel(source),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: ShelfPalette.text,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: ShelfPalette.celadon.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: const Text(
                      '可搜索',
                      style: TextStyle(
                        color: ShelfPalette.celadon,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          const _FieldLabel('搜索关键词'),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final field = TextField(
                controller: _keywordController,
                focusNode: _keywordFocus,
                enabled: !_busy,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _submitSearch(),
                style: const TextStyle(
                  color: ShelfPalette.text,
                  fontSize: 14,
                ),
                decoration: const InputDecoration(
                  hintText: '输入书名或作者，例如：剑来',
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    size: 19,
                    color: ShelfPalette.muted,
                  ),
                  prefixIconConstraints: BoxConstraints(minWidth: 42),
                ),
                onChanged: (_) {
                  if (_searchError != null) {
                    setState(() {
                      _searchError = null;
                      _searchErrorDetail = null;
                    });
                  }
                },
              );
              final button = FilledButton.icon(
                onPressed: _busy ? null : _submitSearch,
                icon: _busy
                    ? const _ButtonSpinner()
                    : const Icon(Icons.travel_explore_rounded, size: 18),
                label: Text(_busy ? '搜索中…' : '搜索'),
              );
              if (constraints.maxWidth < 420) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [field, const SizedBox(height: 10), button],
                );
              }
              return Row(
                children: [
                  Expanded(child: field),
                  const SizedBox(width: 10),
                  button,
                ],
              );
            },
          ),
          const SizedBox(height: 14),
          if (_searchError != null) ...[
            _ErrorBox(message: _searchError!, detail: _searchErrorDetail),
            const SizedBox(height: 10),
          ],
          if (_busy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: ShelfPalette.accent,
                      ),
                    ),
                    SizedBox(height: 10),
                    Text(
                      '正在搜索书源…',
                      style: TextStyle(
                        color: ShelfPalette.muted,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (_results == null && _searchError == null)
            const _PlaceholderHint(
              icon: Icons.travel_explore_rounded,
              text: '输入关键词后点「搜索」，联网找到的书会出现在这里，\n再选择要加入书架的。',
            )
          else if (_results != null && _results!.isEmpty)
            const _PlaceholderHint(
              icon: Icons.search_off_rounded,
              text: '没有找到相关书籍，换个关键词试试。',
            )
          else if (_results != null) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '找到 ${_results!.length} 本 · 点击「加入书架」保存到本机',
                style: const TextStyle(
                  color: ShelfPalette.faint,
                  fontSize: 11.5,
                ),
              ),
            ),
            for (final result in _results!)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _buildResultTile(result, source),
              ),
          ],
        ],
      ],
    );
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
    return _SearchResultTile(
      result: result,
      added: added,
      adding: adding,
      onAdd: () => _addBook(result, source),
    );
  }
}

class _ImportSummaryBox extends StatelessWidget {
  const _ImportSummaryBox({required this.outcome, required this.addedCount});

  final SourceImportOutcome? outcome;
  final int addedCount;

  @override
  Widget build(BuildContext context) {
    final messages = outcome?.messages ?? const <String>[];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: ShelfPalette.celadon.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ShelfPalette.celadon.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.check_circle_rounded,
              size: 17,
              color: ShelfPalette.celadon,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  outcome?.summary ?? '书源已导入。',
                  style: const TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.45,
                  ),
                ),
                for (final message in messages) ...[
                  const SizedBox(height: 3),
                  Text(
                    '· $message',
                    style: const TextStyle(
                      color: ShelfPalette.muted,
                      fontSize: 11.5,
                      height: 1.5,
                    ),
                  ),
                ],
                if (addedCount > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    '已加入 $addedCount 本书到书架。',
                    style: const TextStyle(
                      color: ShelfPalette.celadon,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SourceDropdown extends StatelessWidget {
  const _SourceDropdown({
    required this.sources,
    required this.value,
    required this.enabled,
    required this.labelFor,
    required this.onChanged,
  });

  final List<BookSource> sources;
  final String? value;
  final bool enabled;
  final String Function(BookSource source) labelFor;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          dropdownColor: ShelfPalette.surfaceHigh,
          borderRadius: BorderRadius.circular(14),
          icon: const Icon(
            Icons.expand_more_rounded,
            color: ShelfPalette.muted,
          ),
          style: const TextStyle(
            color: ShelfPalette.text,
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
          ),
          items: [
            for (final source in sources)
              DropdownMenuItem<String>(
                value: source.bookSourceUrl,
                child: Row(
                  children: [
                    const Icon(
                      Icons.link_rounded,
                      size: 16,
                      color: ShelfPalette.muted,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        labelFor(source),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
          ],
          onChanged: enabled ? onChanged : null,
        ),
      ),
    );
  }
}

class _SearchResultTile extends StatelessWidget {
  const _SearchResultTile({
    required this.result,
    required this.added,
    required this.adding,
    required this.onAdd,
  });

  final SearchBook result;
  final bool added;
  final bool adding;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final title = result.name.trim().isEmpty ? '未命名书籍' : result.name.trim();
    final author = result.author.trim().isEmpty ? '佚名' : result.author.trim();
    final intro = result.intro.trim();
    final kind = result.kind.trim();
    final meta = kind.isEmpty ? author : '$author · $kind';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BookCover(title: title, subtitle: author, width: 44, height: 60, radius: 6),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: ShelfPalette.muted,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
                if (intro.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    intro,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: ShelfPalette.faint,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ],
                const SizedBox(height: 9),
                Align(
                  alignment: Alignment.centerRight,
                  child: added
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.check_circle_rounded,
                              size: 16,
                              color: ShelfPalette.celadon,
                            ),
                            SizedBox(width: 5),
                            Text(
                              '已在书架',
                              style: TextStyle(
                                color: ShelfPalette.celadon,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        )
                      : OutlinedButton.icon(
                          onPressed: adding ? null : onAdd,
                          icon: adding
                              ? const _ButtonSpinner(color: ShelfPalette.accent)
                              : const Icon(Icons.add_rounded, size: 17),
                          label: Text(adding ? '加入中…' : '加入书架'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 36),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            foregroundColor: ShelfPalette.accent,
                            side: BorderSide(
                              color: ShelfPalette.accent.withValues(alpha: 0.55),
                            ),
                            textStyle: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message, this.detail});

  final String message;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final detailText = detail?.trim() ?? '';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: ShelfPalette.danger.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ShelfPalette.danger.withValues(alpha: 0.38)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.error_outline_rounded,
              size: 17,
              color: ShelfPalette.danger,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  message,
                  style: const TextStyle(
                    color: ShelfPalette.danger,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.45,
                  ),
                ),
                if (detailText.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    detailText,
                    style: TextStyle(
                      color: ShelfPalette.danger.withValues(alpha: 0.72),
                      fontSize: 11.5,
                      height: 1.45,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaceholderHint extends StatelessWidget {
  const _PlaceholderHint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
      decoration: BoxDecoration(
        color: ShelfPalette.bgDeep.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 26, color: ShelfPalette.faint),
          const SizedBox(height: 8),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12.5,
              height: 1.55,
            ),
          ),
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: ShelfPalette.faint,
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.4,
      ),
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner({this.color = ShelfPalette.onAccent});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 15,
      height: 15,
      child: CircularProgressIndicator(strokeWidth: 2, color: color),
    );
  }
}
