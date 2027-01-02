import 'package:material_ui/material_ui.dart';

import '../../../core/engine/js_evaluator.dart';
import '../../../core/engine/js_execution_context.dart';
import '../../../core/engine/js_execution_evaluator.dart';
import '../../../core/engine/js_source_login_script.dart';
import '../../../core/engine/js_source_login_store.dart';
import '../../../core/legado_core.dart' show BookSource;
import 'reader_theme.dart';
import 'source_login_form.dart';

/// 书源登录对话框：真实输入 + 动态 `loginUi` + 在完整求值器上执行登录脚本。
///
/// - `loginUi` 为静态 `[` JSON 时原样交给 [SourceLoginForm]；`<js>` / `@js:` /
///   JS 表达式先用完整求值器求值为 JSON 数组；
/// - 按钮动作以 `result`（全部 text / password 输入值映射）执行
///   `loginUrl + action`，使用与规则解析同一个完整求值器（能联网、能读写
///   Cookie / 书源变量 / 登录态存储）；
/// - `loginUrl` 为空或为 http(s) 外部网页地址时给出可读的降级提示，不执行
///   脚本；外部网页登录仍走「在浏览器打开登录页」；
/// - 登录成功后刷新表单中的书源登录态提示（只显示“已保存/尚未保存”，不回显
///   凭据原文）。
class SourceLoginDialog extends StatefulWidget {
  const SourceLoginDialog({
    super.key,
    required this.source,
    required this.isCurrent,
    this.evaluator,
    this.loginStore,
  });

  final BookSource source;

  /// 当前书源是否仍与打开登录时的快照一致（外部编辑 / 删除后拒绝执行）。
  final Future<bool> Function() isCurrent;

  /// 完整 JS 求值器（与规则解析共用；为 null 时降级为可读错误）。
  final JsEvaluator? evaluator;

  /// 书源登录态存储（用于展示登录态提示；为 null 时不显示保存状态）。
  final JsSourceLoginStore? loginStore;

  /// 书源是否声明了登录入口（`loginUi` 或 `loginUrl` 任一非空）。
  static bool supports(BookSource source) =>
      JsSourceLoginScript.hasLoginEntry(source);

  static Future<void> show(
    BuildContext context, {
    required BookSource source,
    required Future<bool> Function() isCurrent,
    JsEvaluator? evaluator,
    JsSourceLoginStore? loginStore,
  }) async {
    final phone = MediaQuery.sizeOf(context).width < 600;
    await showDialog<void>(
      context: context,
      barrierColor: ModuPalette.dialogScrim,
      animationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (context) => Dialog(
        alignment: phone ? Alignment.bottomCenter : Alignment.center,
        insetPadding: const EdgeInsets.all(16),
        child: SourceLoginDialog(
          source: source,
          isCurrent: isCurrent,
          evaluator: evaluator,
          loginStore: loginStore,
        ),
      ),
    );
  }

  @override
  State<SourceLoginDialog> createState() => _SourceLoginDialogState();
}

class _SourceLoginDialogState extends State<SourceLoginDialog> {
  /// 只有脚本 `loginUrl`、没有 `loginUi` 时使用的单按钮声明。
  static const String _scriptOnlyLoginUi =
      '[{"name":"登录","type":"button","action":""}]';

  String? _evaluatedUi;
  String? _uiError;
  bool _loading = true;
  int _generation = 0;
  bool _closed = false;

  /// 当前在途求值的执行上下文（求值器支持时）：关闭 / 重载时取消，避免在途
  /// 登录脚本或动态界面求值继续占用 worker 直到 30s 预算耗尽。
  JsExecutionContext? _evaluation;

  @override
  void initState() {
    super.initState();
    _loadUi();
  }

  @override
  void didUpdateWidget(covariant SourceLoginDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.sourceKey != widget.source.sourceKey ||
        oldWidget.source.loginUi != widget.source.loginUi ||
        oldWidget.source.loginUrl != widget.source.loginUrl ||
        oldWidget.source.bookSourceUrl != widget.source.bookSourceUrl) {
      _loadUi();
    }
  }

  @override
  void dispose() {
    _closed = true;
    _cancelEvaluation();
    super.dispose();
  }

  /// 为一次新的求值创建执行上下文；已有在途求值先取消。
  JsExecutionContext? _beginEvaluation() {
    _cancelEvaluation();
    final evaluator = widget.evaluator;
    if (evaluator is JsExecutionEvaluator) {
      final execution = evaluator.beginExecution();
      _evaluation = execution;
      return execution;
    }
    return null;
  }

  void _finishEvaluation(JsExecutionContext? execution) {
    if (execution == null) return;
    if (identical(_evaluation, execution)) _evaluation = null;
    execution.dispose();
  }

  void _cancelEvaluation() {
    final execution = _evaluation;
    _evaluation = null;
    execution?.cancel(JsStopReason.cancelled);
  }

  Future<void> _loadUi() async {
    final generation = ++_generation;
    final source = widget.source;
    setState(() {
      _loading = true;
      _uiError = null;
      _evaluatedUi = null;
    });
    final execution = _beginEvaluation();
    try {
      // 重新加载同样校验书源快照：外部编辑 / 删除后不再执行旧登录脚本。
      bool current;
      try {
        current = await widget.isCurrent();
      } catch (_) {
        current = false;
      }
      if (!mounted || _closed || generation != _generation) return;
      if (!current) {
        setState(() {
          _loading = false;
          _uiError = '书源已变更或移除，请重新打开登录。';
        });
        return;
      }
      final rawUi = source.loginUi?.trim() ?? '';
      final rawLoginUrl = source.loginUrl?.trim() ?? '';
      if (rawUi.isEmpty && rawLoginUrl.isNotEmpty) {
        if (JsSourceLoginScript.isExternalWebLogin(rawLoginUrl)) {
          if (!mounted || _closed || generation != _generation) return;
          setState(() {
            _loading = false;
            _uiError =
                '此书源的登录地址是外部网页，应用内没有登录表单；请使用「在浏览器打开登录页」，'
                '外部登录状态不会自动同步。';
          });
          return;
        }
        if (!mounted || _closed || generation != _generation) return;
        setState(() {
          _loading = false;
          _evaluatedUi = _scriptOnlyLoginUi;
          _uiError = null;
        });
        return;
      }
      final loaded = await JsSourceLoginScript.loadLoginUi(
        evaluator: widget.evaluator,
        source: source,
        execution: execution,
      );
      if (!mounted || _closed || generation != _generation) return;
      setState(() {
        _loading = false;
        _evaluatedUi = loaded.json;
        _uiError = loaded.error;
      });
    } finally {
      _finishEvaluation(execution);
    }
  }

  String? _loginStateText() {
    final store = widget.loginStore;
    if (store == null) return '书源登录态：未接入登录态存储，登录状态可能不会保存。';
    final key = widget.source.sourceKey;
    final header = store.getLoginHeader(key)?.trim() ?? '';
    final info = store.getLoginInfo(key)?.trim() ?? '';
    final parts = <String>[
      header.isNotEmpty ? '已保存登录请求头' : '尚未保存登录请求头',
      if (info.isNotEmpty) '已保存登录信息',
    ];
    return '书源登录态：${parts.join('，')}。';
  }

  Future<void> _onAction(SourceLoginAction request) async {
    final source = widget.source;
    final values = Map<String, String>.from(request.values);
    final bool current;
    try {
      current = await widget.isCurrent();
    } catch (_) {
      throw const SourceLoginActionFailure('无法确认书源状态，请关闭后重新打开登录。');
    }
    if (!mounted || _closed || request.isCancelled) {
      throw const SourceLoginActionFailure('登录已取消，请重新打开登录。');
    }
    if (!current) {
      throw const SourceLoginActionFailure('书源已变更或移除，请关闭后重新打开登录。');
    }
    final execution = _beginEvaluation();
    final JsSourceLoginActionResult result;
    try {
      result = await JsSourceLoginScript.runAction(
        evaluator: widget.evaluator,
        source: source,
        action: request.action ?? '',
        values: values,
        execution: execution,
      );
    } finally {
      _finishEvaluation(execution);
    }
    if (mounted && !_closed) {
      // 刷新登录态提示（登录脚本可能已通过 source.putLoginHeader 保存登录态）。
      setState(() {});
    }
    if (!result.ok) {
      throw SourceLoginActionFailure(result.message);
    }
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _cancelEvaluation();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final theme = Theme.of(context);
    if (_loading) {
      return _surface(
        palette,
        Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text('书源登录', style: theme.textTheme.titleLarge),
              ),
              if (widget.source.bookSourceName.trim().isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  widget.source.bookSourceName,
                  style: theme.textTheme.bodyMedium,
                ),
              ],
              const SizedBox(height: 20),
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
              const Text('正在加载登录界面…'),
              const SizedBox(height: 16),
              TextButton(
                onPressed: _close,
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                child: const Text('取消'),
              ),
            ],
          ),
        ),
      );
    }
    final error = _uiError;
    if (error != null || _evaluatedUi == null) {
      return _surface(
        palette,
        SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text('书源登录', style: theme.textTheme.titleLarge),
              ),
              if (widget.source.bookSourceName.trim().isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  widget.source.bookSourceName,
                  style: theme.textTheme.bodyMedium,
                ),
              ],
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  error ?? '登录界面不可用。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: palette.errorInk,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _closed ? null : _loadUi,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('重新加载'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _closed ? null : _close,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    return SourceLoginForm(
      key: ValueKey((
        widget.source.sourceKey,
        widget.source.loginUrl,
        _evaluatedUi,
      )),
      sourceKey: widget.source.sourceKey,
      sourceName: widget.source.bookSourceName,
      loginUi: _evaluatedUi,
      loginStateHint: _loginStateText(),
      onAction: _onAction,
      onCancel: _close,
    );
  }

  Widget _surface(ModuPalette palette, Widget child) => Material(
    color: palette.surface,
    borderRadius: BorderRadius.circular(20),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: child,
    ),
  );
}
