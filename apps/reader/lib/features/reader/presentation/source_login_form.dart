import 'dart:collection';

import 'package:material_ui/material_ui.dart';

import '../../../core/parser/static_data_literal.dart';
import 'reader_theme.dart';

/// 一次用户主动点击。action 只是来源声明的字符串，绝不能直接求值。
///
/// values 仅在 onAction 的 Future 完成前有效；完成、取消或销毁后清空。
/// 宿主不得记录、持久化或长期保留这些值，并应响应 isCancelled。
class SourceLoginAction {
  SourceLoginAction._({
    required this.index,
    required this.name,
    required this.action,
    required this._values,
  });

  final int index;
  final String name;
  final String? action;
  final Map<String, String> _values;
  bool _isCancelled = false;

  Map<String, String> get values => UnmodifiableMapView(_values);
  bool get isCancelled => _isCancelled;

  void _clear({bool cancelled = false}) {
    _isCancelled = _isCancelled || cancelled;
    _values.clear();
  }

  @override
  String toString() => 'SourceLoginAction([redacted])';
}

/// 仅含按钮的本地声明；动作字符串只供受限会话静态登记。
class SourceLoginButton {
  const SourceLoginButton(this.index, this.name, this.action);

  final int index;
  final String name;
  final String? action;
}

/// 宿主执行登录动作失败时抛出的可读提示。
///
/// 表单只显示该固定/受控文案（截断到 [_maxFailureLength]），不显示异常原文，
/// 避免把脚本、URL 或凭据泄露到界面。
class SourceLoginActionFailure implements Exception {
  const SourceLoginActionFailure(this.message);

  final String message;

  @override
  String toString() => 'SourceLoginActionFailure';
}

/// 独立、无网络与脚本执行能力的声明式书源登录表单。
///
/// 传入 BookSource.loginUi 与 sourceKey；仅支持静态 JSON 数组中明确声明的
/// text/password/button：可以是严格 JSON，也可以是未加引号键的 JS 对象字面量
/// 写法（真实书源常见），但只读取纯数据子集——脚本、表达式、函数、展开、v2、
/// 未知控件与无效声明一律关闭操作并给出固定提示。
/// 不在初始化、字段编辑或键盘完成时提交，只在来源按钮点击后调用 onAction。
/// 父级切换书源必须更新 sourceKey；关闭弹窗的所有路径应卸载此组件。
class SourceLoginForm extends StatefulWidget {
  const SourceLoginForm({
    super.key,
    required this.sourceKey,
    required this.loginUi,
    required this.onAction,
    required this.onCancel,
    this.sourceName = '',
    this.isLoading = false,
    this.hasError = false,
    this.localActionsOnly = false,
    this.disabledActionReasons = const {},
    this.loginStateHint,
  });

  final String sourceKey;
  final String? loginUi;
  final String sourceName;
  final Future<void> Function(SourceLoginAction request) onAction;

  /// 始终可取消；宿主负责关闭页面并停止自己发起的任务。
  final VoidCallback onCancel;

  /// 宿主的额外忙碌/失败状态。错误仅显示固定文案，避免异常泄露凭据。
  final bool isLoading;
  final bool hasError;

  /// 本地书源操作不创建输入框、不读取或传递任何输入值。
  final bool localActionsOnly;
  final Map<int, String> disabledActionReasons;

  /// 登录态提示（由宿主读取登录态存储后计算；只在真实登录模式显示）。
  final String? loginStateHint;

  /// 只读静态数据；混有输入控件、动态协议或无效声明时不开放操作入口。
  static List<SourceLoginButton>? localButtons(String? loginUi) {
    final raw = loginUi?.trim() ?? '';
    if (!raw.startsWith('[') || raw.length > 65536) return null;
    try {
      final decoded = StaticDataLiteral.parse(raw);
      if (decoded is! List || decoded.isEmpty || decoded.length > 64) {
        return null;
      }
      final buttons = <SourceLoginButton>[];
      for (var index = 0; index < decoded.length; index++) {
        final item = decoded[index];
        if (item is! Map<String, Object?> || item['type'] != 'button') {
          return null;
        }
        final name = item['name'];
        final action = item['action'];
        final initial = item['default'];
        if (name is! String ||
            name.trim().isEmpty ||
            name.length > 256 ||
            (action != null && (action is! String || action.length > 8192)) ||
            (initial != null &&
                (initial is! String || initial.length > 4096))) {
          return null;
        }
        buttons.add(SourceLoginButton(index, name, action as String?));
      }
      return List.unmodifiable(buttons);
    } catch (_) {
      return null;
    }
  }

  @override
  State<SourceLoginForm> createState() => _SourceLoginFormState();
}

class _SourceLoginFormState extends State<SourceLoginForm> {
  static const _failure = '操作未完成，请检查输入后重试。';
  static const int _maxFailureLength = 240;
  List<_LoginControl> _controls = const [];
  final Map<String, TextEditingController> _inputs = {};
  SourceLoginAction? _pending;
  String? _declarationError;
  String? _status;
  String? _failureMessage;
  bool _failed = false;
  bool _cancelled = false;

  bool get _busy => _pending != null || widget.isLoading;

  @override
  void initState() {
    super.initState();
    _readDeclaration();
  }

  @override
  void didUpdateWidget(covariant SourceLoginForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceKey != widget.sourceKey ||
        oldWidget.loginUi != widget.loginUi ||
        oldWidget.localActionsOnly != widget.localActionsOnly) {
      _releaseInputs();
      _cancelled = false;
      _status = null;
      _failed = false;
      _failureMessage = null;
      _readDeclaration();
    }
  }

  void _releaseInputs() {
    _pending?._clear(cancelled: true);
    _pending = null;
    for (final controller in _inputs.values) {
      controller.clear();
      controller.dispose();
    }
    _inputs.clear();
  }

  void _readDeclaration() {
    _controls = const [];
    _declarationError = null;
    if (widget.localActionsOnly) {
      final buttons = SourceLoginForm.localButtons(widget.loginUi);
      if (buttons == null) {
        _declarationError = '本地书源操作仅支持纯按钮声明，不支持输入或动态界面。';
      } else {
        _controls = [
          for (final button in buttons)
            _LoginControl(
              index: button.index,
              name: button.name,
              type: 'button',
              action: button.action,
            ),
        ];
      }
      return;
    }
    final raw = widget.loginUi?.trim() ?? '';
    if (raw.isEmpty) {
      _declarationError = '此书源没有声明登录表单，无法在此输入登录信息。';
      return;
    }
    if (raw.length > 65536) {
      _declarationError = '登录表单声明过大，已停止加载。';
      return;
    }
    if (!raw.startsWith('[')) {
      _declarationError = '此登录界面需要动态协议或脚本，当前表单不会执行。';
      return;
    }
    try {
      // 只读纯数据字面量：绝不执行、求值或联网，详见 StaticDataLiteral。
      final decoded = StaticDataLiteral.parse(raw);
      if (decoded is! List || decoded.isEmpty || decoded.length > 64) {
        throw const FormatException();
      }
      final controls = <_LoginControl>[];
      final names = <String>{};
      final initialValues = <String, String>{};
      for (var index = 0; index < decoded.length; index++) {
        final item = decoded[index];
        if (item is! Map<String, Object?>) {
          throw const FormatException();
        }
        final name = item['name'];
        final type = item['type'];
        final action = item['action'];
        final initial = item['default'];
        if (name is! String ||
            name.trim().isEmpty ||
            name.length > 256 ||
            (type != 'text' && type != 'password' && type != 'button') ||
            (action != null && (action is! String || action.length > 8192)) ||
            (initial != null &&
                (initial is! String || initial.length > 4096))) {
          throw const FormatException();
        }
        if (type != 'button' && !names.add(name)) {
          throw const FormatException();
        }
        if (type != 'button') {
          // 密码不采用来源声明中的默认明文，也不从存储恢复。
          initialValues[name] = type == 'text' ? initial as String? ?? '' : '';
        }
        controls.add(
          _LoginControl(
            index: index,
            name: name,
            type: type as String,
            action: action as String?,
          ),
        );
      }
      _controls = controls;
      for (final control in controls.where((item) => item.type != 'button')) {
        _inputs[control.name] = TextEditingController(
          text: initialValues[control.name],
        );
      }
    } on StaticLiteralException catch (error) {
      // 不回显原始声明或解析异常，它们可能包含来源预填的凭据。
      _declarationError = error.isLimitExceeded
          ? '登录表单声明过大，已停止加载。'
          : '登录表单包含无效或暂不支持的控件，未启用操作。';
    } catch (_) {
      // 不回显原始 JSON 或解析异常，它们可能包含来源预填的凭据。
      _declarationError = '登录表单包含无效或暂不支持的控件，未启用操作。';
    }
  }

  Future<void> _activate(_LoginControl control) async {
    if (_busy ||
        _cancelled ||
        _declarationError != null ||
        widget.disabledActionReasons.containsKey(control.index)) {
      return;
    }
    FocusScope.of(context).unfocus();
    final request = SourceLoginAction._(
      index: control.index,
      name: control.name,
      action: control.action,
      values: {
        for (final entry in _inputs.entries) entry.key: entry.value.text,
      },
    );
    setState(() {
      _pending = request;
      _status = null;
      _failed = false;
      _failureMessage = null;
    });
    try {
      await widget.onAction(request);
      if (mounted && identical(_pending, request)) {
        setState(
          () => _status = widget.localActionsOnly
              ? '本地动作已完成，不代表书源已登录。'
              : '操作已完成；登录状态以书源反馈为准。',
        );
      }
    } catch (error) {
      if (mounted && identical(_pending, request)) {
        final raw = error is SourceLoginActionFailure
            ? error.message.trim()
            : '';
        setState(() {
          _failed = true;
          _failureMessage = raw.isEmpty
              ? null
              : (raw.length > _maxFailureLength
                    ? '${raw.substring(0, _maxFailureLength - 1)}…'
                    : raw);
        });
      }
    } finally {
      request._clear();
      if (mounted && identical(_pending, request)) {
        setState(() {
          _pending = null;
          // 每次动作后清除密码，文本暂留以便用户继续主动操作。
          for (final item in _controls.where((c) => c.type == 'password')) {
            _inputs[item.name]?.clear();
          }
        });
      }
    }
  }

  void _cancel() {
    if (_cancelled) return;
    FocusScope.of(context).unfocus();
    _pending?._clear(cancelled: true);
    for (final controller in _inputs.values) {
      controller.clear();
    }
    setState(() {
      _pending = null;
      _cancelled = true;
      _failed = false;
      _failureMessage = null;
      _status = widget.localActionsOnly ? '已取消本地书源操作。' : '已取消，输入已清除。';
    });
    widget.onCancel();
  }

  @override
  void dispose() {
    _releaseInputs();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final theme = Theme.of(context);
    final error = _cancelled
        ? null
        : _declarationError ??
              ((_failed || widget.hasError)
                  ? (widget.localActionsOnly
                        ? '本地书源操作未完成；不支持的能力不会执行，请查看按钮下方原因。'
                        : (_failureMessage ?? _failure))
                  : null);
    final enabled = !_busy && !_cancelled && _declarationError == null;
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.circular(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    widget.localActionsOnly ? '本地书源操作' : '书源登录',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                if (widget.sourceName.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(widget.sourceName, style: theme.textTheme.bodyMedium),
                ],
                const SizedBox(height: 12),
                Text(
                  widget.localActionsOnly
                      ? '仅在你点击按钮时执行受限本地函数。无网络、Cookie 或网页能力，'
                            '不收集账号密码，也不读取登录凭据；操作结果不代表登录状态。'
                      : '仅在你点击下方按钮时传递输入并执行书源登录脚本；此表单不保存凭据，'
                            '登录状态由书源脚本保存。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: palette.text,
                  ),
                ),
                if (widget.loginStateHint
                    case final hint? when hint.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      hint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: palette.text,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                for (final control in _controls) ...[
                  if (control.type == 'button')
                    OutlinedButton(
                      onPressed:
                          enabled &&
                              !widget.disabledActionReasons.containsKey(
                                control.index,
                              )
                          ? () => _activate(control)
                          : null,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        foregroundColor: palette.green,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                      ),
                      child: Text(control.name, textAlign: TextAlign.center),
                    )
                  else
                    TextField(
                      key: ValueKey('${widget.sourceKey}:${control.index}'),
                      controller: _inputs[control.name],
                      enabled: enabled,
                      obscureText: control.type == 'password',
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      autofillHints: const <String>[],
                      maxLength: 4096,
                      textInputAction: TextInputAction.next,
                      keyboardType: control.type == 'password'
                          ? TextInputType.visiblePassword
                          : TextInputType.text,
                      decoration: InputDecoration(
                        labelText: control.name,
                        border: const OutlineInputBorder(),
                        counterText: '',
                      ),
                    ),
                  if (widget.disabledActionReasons[control.index]
                      case final reason?) ...[
                    const SizedBox(height: 6),
                    Text(reason, style: theme.textTheme.bodySmall),
                  ],
                  const SizedBox(height: 16),
                ],
                if (_declarationError == null &&
                    !_controls.any((item) => item.type == 'button')) ...[
                  const Text('此书源未声明操作按钮，不能从这里提交。'),
                  const SizedBox(height: 16),
                ],
                if (_busy && !_cancelled) ...[
                  Semantics(
                    liveRegion: true,
                    label: '正在处理书源操作，可以取消',
                    child: const LinearProgressIndicator(),
                  ),
                  const SizedBox(height: 12),
                  const Text('正在处理…'),
                  const SizedBox(height: 16),
                ],
                if (error != null || _status != null) ...[
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      error ?? _status!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: error == null ? palette.text : palette.errorInk,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                TextButton(
                  onPressed: _cancelled ? null : _cancel,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: Text(widget.localActionsOnly ? '取消' : '取消并清除输入'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LoginControl {
  const _LoginControl({
    required this.index,
    required this.name,
    required this.type,
    required this.action,
  });

  final int index;
  final String name;
  final String type;
  final String? action;
}
