import 'dart:collection' show IterableExtensions;
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../core/legado_core.dart';
import '../data/source_import_preview.dart';
import 'reader_theme.dart';
import 'source_log_sheet.dart';

String bookSourceTypeLabel(int type) => switch (type) {
  0 => '文本',
  1 => '音频',
  2 => '图片',
  3 => '文件',
  4 => '视频',
  _ => '未知类型',
};

enum _EditorTab {
  basic('基本'),
  search('搜索'),
  discover('发现'),
  detail('详情'),
  toc('目录'),
  content('正文');

  const _EditorTab(this.label);

  final String label;
}

enum _SourceField {
  url('bookSourceUrl', '源 URL', _EditorTab.basic),
  name('bookSourceName', '源名称', _EditorTab.basic),
  group('bookSourceGroup', '源分组', _EditorTab.basic),
  comment('bookSourceComment', '源注释', _EditorTab.basic, lines: 3),
  loginUrl('loginUrl', '登录 URL', _EditorTab.basic),
  loginUi('loginUi', '登录 UI', _EditorTab.basic, lines: 3),
  loginCheckJs('loginCheckJs', '登录检查 JS', _EditorTab.basic, lines: 3),
  coverDecodeJs('coverDecodeJs', '封面解密', _EditorTab.basic, lines: 3),
  bookUrlPattern('bookUrlPattern', '书籍 URL 正则', _EditorTab.basic),
  header('header', '请求头', _EditorTab.basic, lines: 3),
  searchUrl('searchUrl', '搜索地址', _EditorTab.search, lines: 2),
  ruleSearch('ruleSearch', '搜索规则', _EditorTab.search, object: true),
  exploreUrl('exploreUrl', '发现地址', _EditorTab.discover, lines: 3),
  ruleExplore('ruleExplore', '发现规则', _EditorTab.discover, object: true),
  ruleBookInfo('ruleBookInfo', '详情规则', _EditorTab.detail, object: true),
  ruleToc('ruleToc', '目录规则', _EditorTab.toc, object: true),
  ruleContent('ruleContent', '正文规则', _EditorTab.content, object: true);

  const _SourceField(
    this.key,
    this.label,
    this.tab, {
    this.lines = 1,
    this.object = false,
  });

  final String key;
  final String label;
  final _EditorTab tab;
  final int lines;
  final bool object;
}

/// 新建或编辑 Legado 书源。成功保存后，路由返回保存的 [BookSource]。
class BookSourceEditor extends StatefulWidget {
  const BookSourceEditor({
    super.key,
    required this.repository,
    this.source,
    this.validator = const DefaultBookSourceValidator(),
  });

  final BookSourceRepository repository;
  final BookSource? source;
  final BookSourceValidator validator;

  static Future<BookSource?> show(
    BuildContext context, {
    required BookSourceRepository repository,
    BookSource? source,
    BookSourceValidator validator = const DefaultBookSourceValidator(),
  }) => showDialog<BookSource>(
    context: context,
    barrierColor: ModuPalette.dialogScrim,
    animationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (context) => BookSourceEditor(
      repository: repository,
      source: source,
      validator: validator,
    ),
  );

  @override
  State<BookSourceEditor> createState() => _BookSourceEditorState();
}

class _BookSourceEditorState extends State<BookSourceEditor>
    with SingleTickerProviderStateMixin {
  final _log = SourceOperationLog();
  late final Map<String, dynamic> _original;
  late final Map<_SourceField, TextEditingController> _controllers;
  final _fieldFocus = {
    for (final field in _SourceField.values) field.key: FocusNode(),
    'bookSourceType': FocusNode(),
  };
  final _headingFocus = FocusNode(skipTraversal: true);
  late final TabController _tabs;
  _EditorTab _tab = _EditorTab.basic;
  late int _type;
  late bool _enabled;
  late bool _enabledExplore;
  late bool _enabledCookieJar;
  bool _busy = false;
  Map<String, String> _errors = {};
  String? _notice;
  List<String> _warnings = const [];

  @override
  void initState() {
    super.initState();
    final source = widget.source ?? const BookSource(bookSourceUrl: '');
    _original = source.toJson();
    _type = source.bookSourceType;
    _enabled = source.enabled;
    _enabledExplore = source.enabledExplore;
    _enabledCookieJar = source.enabledCookieJar;
    _controllers = {
      for (final field in _SourceField.values)
        field: TextEditingController(
          text: field.object
              ? const JsonEncoder.withIndent('  ').convert(_original[field.key])
              : (_original[field.key] as String? ?? ''),
        ),
    };
    _tabs = TabController(
      length: _EditorTab.values.length,
      vsync: this,
      animationDuration: Duration.zero,
    )..addListener(_selectTab);
  }

  void _selectTab() {
    final selected = _EditorTab.values[_tabs.index];
    if (selected != _tab) setState(() => _tab = selected);
  }

  @override
  void dispose() {
    _log.dispose();
    _tabs.dispose();
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    for (final focus in _fieldFocus.values) {
      focus.dispose();
    }
    _headingFocus.dispose();
    super.dispose();
  }

  void _clearInspection(String field) {
    _errors.remove(field);
    _notice = null;
    _warnings = const [];
  }

  Map<String, dynamic> _draft(Map<String, String> errors) {
    final json = <String, dynamic>{
      ..._original,
      'bookSourceType': _type,
      'enabled': _enabled,
      'enabledExplore': _enabledExplore,
      'enabledCookieJar': _enabledCookieJar,
    };
    for (final field in _SourceField.values) {
      final text = _controllers[field]!.text;
      if (field.object) {
        try {
          final Object? rule = text.trim().isEmpty
              ? <String, dynamic>{}
              : jsonDecode(text);
          if (rule is! Map<String, dynamic>) {
            throw const FormatException('规则应为 JSON 对象。');
          }
          json[field.key] = rule;
        } on FormatException {
          errors[field.key] = '请输入有效的 JSON 对象。';
        }
      } else if (field == _SourceField.url) {
        if (widget.source == null) {
          json[field.key] = text.trim();
          if (text.trim().isNotEmpty) {
            try {
              json[field.key] = canonicalSourceUrl(text);
            } on FormatException catch (error) {
              errors[field.key] = error.message;
            }
          }
        }
      } else if (field == _SourceField.name) {
        json[field.key] = text.trim();
      } else if (text.isEmpty) {
        json.remove(field.key);
      } else {
        json[field.key] = text;
      }
    }
    return json;
  }

  void _showErrors(Map<String, String> errors) {
    final first = errors.keys.first;
    final tab = _SourceField.values
        .where((field) => field.key == first)
        .firstOrNull
        ?.tab;
    final unplaced = errors.entries
        .where((entry) => !_fieldFocus.containsKey(entry.key))
        .map((entry) => entry.value)
        .firstOrNull;
    setState(() {
      _busy = false;
      _errors = errors;
      _notice = unplaced ?? '请检查标记的字段。';
    });
    _tabs.index = (tab ?? _EditorTab.basic).index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final focus = _fieldFocus[first] ?? _headingFocus;
      focus.requestFocus();
      if (focus.context case final fieldContext?) {
        Scrollable.ensureVisible(
          fieldContext,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      }
    });
  }

  bool _sameAddress(String first, String second) {
    try {
      return canonicalSourceUrl(first) == canonicalSourceUrl(second);
    } on FormatException {
      return first == second;
    }
  }

  Future<void> _inspect({required bool save}) async {
    if (_busy) return;
    final errors = <String, String>{};
    final draft = _draft(errors);
    final inspection = widget.validator.validateJson(draft);
    // 手动编辑仍要求源 URL 与源名称：全量导入把两者降为 warning 以便按 Legado
    // 口径落盘，但编辑器表单没有必填项会保存出无法定位的空书源，这里仍按
    // 错误标记到对应字段并阻止保存。
    const requiredFields = <String>{'bookSourceUrl', 'bookSourceName'};
    for (final issue in inspection.issues) {
      final field = issue.field.split('.').first;
      if (issue.severity == ValidationSeverity.error ||
          requiredFields.contains(field)) {
        errors.putIfAbsent(field, () => issue.message);
      }
    }
    if (errors.isNotEmpty) {
      _log.note(
        '书源校验',
        code: 'validation',
        count: errors.length,
        field: _fixedValidationField(errors.keys),
      );
      _showErrors(errors);
      return;
    }
    final source = BookSource.fromJson(draft);
    final unavailable = sourceSearchUnavailableReason(source);
    final warnings = [
      for (final issue in inspection.warnings) issue.message,
      ?unavailable,
    ];
    setState(() {
      _busy = true;
      _errors = {};
      _notice = null;
      _warnings = warnings;
    });
    final List<BookSource> existing;
    try {
      existing = await _log.run('书源读取', () => widget.repository.getAll());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = '无法读取书源列表，请重试。';
      });
      return;
    }
    if (!mounted) return;
    final editing = widget.source;
    final name = source.bookSourceName.trim();
    final conflict = existing.any(
      (item) =>
          (editing == null || item.sourceKey != editing.sourceKey) &&
          item.bookSourceName.trim() == name &&
          _sameAddress(item.bookSourceUrl, source.bookSourceUrl),
    );
    if (conflict) {
      _log.note('书源校验', code: 'conflict', count: 1);
      _showErrors({'bookSourceName': '已有同名同地址的书源，请从列表编辑。'});
      return;
    }
    final BookSource target;
    if (editing != null) {
      // 编辑保留原键：改名或改组不改变书源身份。
      target = source.copyWith(sourceKey: editing.sourceKey);
    } else {
      target = source.copyWith(
        sourceKey: BookSource.allocateSourceKey(source.bookSourceUrl, name, {
          for (final item in existing) item.sourceKey,
        }),
      );
    }
    if (!save) {
      setState(() {
        _busy = false;
        _notice = '格式与结构已检查';
      });
      return;
    }
    try {
      await _log.run('书源保存', () => widget.repository.save(target));
    } on BookSourceValidationException catch (error) {
      if (!mounted) return;
      final issues = <String, String>{};
      for (final issue in error.issues) {
        issues.putIfAbsent(issue.field.split('.').first, () => issue.message);
      }
      if (issues.isEmpty) {
        setState(() {
          _busy = false;
          _notice = '保存书源失败，请重试。';
        });
        return;
      }
      _log.note(
        '书源校验',
        code: 'validation',
        count: issues.length,
        field: _fixedValidationField(issues.keys),
      );
      _showErrors(issues);
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = '保存书源失败，请重试。';
      });
      return;
    }
    if (mounted) Navigator.of(context).pop(source);
  }

  /// 日志只记录固定字段名，绝不写入真实字段值或源文。
  String _fixedValidationField(Iterable<String> fields) {
    const fixed = {'bookSourceType', 'enabled', 'enabledExplore'};
    for (final field in fields) {
      if (_SourceField.values.any((item) => item.key == field)) return field;
      if (fixed.contains(field)) return field;
    }
    return '未知字段';
  }

  /// 字段输入框的辅助说明：动态 searchUrl 支持脚本求值，不再是「不支持」。
  String? _helperText(_SourceField field) {
    if (field.object) return 'JSON 对象';
    if (field == _SourceField.searchUrl) {
      return '支持 @js: / <js> / javascript: 动态脚本（返回 URL 字符串或 {url,...} JSON 请求对象）';
    }
    return null;
  }

  Widget _input(_SourceField field) => TextField(
    key: ValueKey(field.key),
    controller: _controllers[field],
    focusNode: _fieldFocus[field.key],
    enabled: !_busy,
    readOnly: field == _SourceField.url && widget.source != null,
    minLines: field.object ? 5 : field.lines,
    maxLines: field.object ? 12 : field.lines,
    autocorrect: false,
    decoration: InputDecoration(
      labelText: field.label,
      helperText: _helperText(field),
      helperMaxLines: 2,
      errorText: _errors[field.key],
      errorMaxLines: 4,
      constraints: const BoxConstraints(minHeight: kModuMinTapTarget),
    ),
    onChanged: (_) => setState(() => _clearInspection(field.key)),
  );

  Widget _flag(
    String key,
    String label,
    bool checked,
    ValueChanged<bool> update,
  ) => CheckboxListTile(
    key: ValueKey(key),
    title: Text(label),
    value: checked,
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    onChanged: _busy
        ? null
        : (value) => setState(() {
            update(value!);
            _clearInspection(key);
          }),
  );

  Widget _buildForm(ModuPalette palette) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: palette.soft,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('无法在离线预览中校验执行结果，规则将按文本保存'),
                for (final warning in _warnings) Text(warning),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        for (final field in _SourceField.values)
          if (field.tab == _tab) ...[_input(field), const SizedBox(height: 12)],
        if (_tab == _EditorTab.basic) ...[
          InputDecorator(
            decoration: InputDecoration(
              labelText: '类型',
              errorText: _errors['bookSourceType'],
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<int>(
                key: const ValueKey('bookSourceType'),
                focusNode: _fieldFocus['bookSourceType'],
                isExpanded: true,
                value: _type >= 0 && _type <= BookSource.maxBookSourceType
                    ? _type
                    : null,
                items: [
                  for (
                    var type = 0;
                    type <= BookSource.maxBookSourceType;
                    type++
                  )
                    DropdownMenuItem(
                      value: type,
                      child: Text(bookSourceTypeLabel(type)),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _type = value!;
                        _clearInspection('bookSourceType');
                      }),
              ),
            ),
          ),
          _flag('enabled', '启用', _enabled, (value) => _enabled = value),
          _flag(
            'enabledExplore',
            '发现',
            _enabledExplore,
            (value) => _enabledExplore = value,
          ),
          _flag(
            'enabledCookieJar',
            'CookieJar',
            _enabledCookieJar,
            (value) => _enabledCookieJar = value,
          ),
        ],
      ],
    ),
  );

  Widget _buildActions(ModuPalette palette) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_notice != null || _busy)
          Semantics(
            liveRegion: true,
            child: Text(
              _busy ? '正在检查书源…' : _notice!,
              style: TextStyle(
                color: _errors.isNotEmpty ? palette.errorInk : palette.ink,
              ),
            ),
          ),
        if (_errors.isNotEmpty ||
            _notice == '保存书源失败，请重试。' ||
            _notice == '无法读取书源列表，请重试。')
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SourceLogButton(log: _log),
            ),
          ),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton(
              onPressed: _busy ? null : () => _inspect(save: false),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.square(kModuMinTapTarget),
              ),
              child: const Text('检查规则'),
            ),
            FilledButton(
              onPressed: _busy ? null : () => _inspect(save: true),
              style: FilledButton.styleFrom(
                minimumSize: const Size.square(kModuMinTapTarget),
              ),
              child: const Text('保存书源'),
            ),
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final phone = media.width < 600;
    final palette = ModuPalette.of(context);
    return PopScope(
      canPop: !_busy,
      child: Dialog(
        alignment: phone ? Alignment.bottomCenter : Alignment.center,
        insetPadding: phone ? EdgeInsets.zero : const EdgeInsets.all(20),
        insetAnimationDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 100),
        backgroundColor: palette.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: phone
              ? const BorderRadius.vertical(top: Radius.circular(18))
              : BorderRadius.circular(16),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 880,
            maxHeight: media.height * (phone ? .88 : .9),
          ),
          child: SizedBox(
            width: double.infinity,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Keep the focused input mounted when keyboard insets shrink the dialog.
                final scrollWholeDialog = constraints.maxHeight < 280;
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
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
                          child: Row(
                            children: [
                              Expanded(
                                child: Focus(
                                  focusNode: _headingFocus,
                                  child: Semantics(
                                    header: true,
                                    child: Text(
                                      widget.source == null ? '新建书源' : '编辑书源',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge,
                                    ),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: '关闭',
                                constraints: const BoxConstraints.tightFor(
                                  width: kModuMinTapTarget,
                                  height: kModuMinTapTarget,
                                ),
                                onPressed: _busy
                                    ? null
                                    : () => Navigator.of(context).pop(),
                                icon: const Icon(Icons.close_rounded),
                              ),
                              SourceLogButton(log: _log, compact: true),
                            ],
                          ),
                        ),
                        TabBar(
                          controller: _tabs,
                          isScrollable: true,
                          tabAlignment: TabAlignment.start,
                          overlayColor: WidgetStateProperty.resolveWith<Color?>(
                            (states) => states.contains(WidgetState.focused)
                                ? palette.accentSoft
                                : null,
                          ),
                          tabs: [
                            for (final tab in _EditorTab.values)
                              Tab(text: tab.label, height: kModuMinTapTarget),
                          ],
                        ),
                        Flexible(
                          flex: scrollWholeDialog ? 0 : 1,
                          child: SingleChildScrollView(
                            key: PageStorageKey(_tab),
                            primary: false,
                            physics: scrollWholeDialog ? fixedScroll : null,
                            child: _buildForm(palette),
                          ),
                        ),
                        const Divider(),
                        _buildActions(palette),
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
}
