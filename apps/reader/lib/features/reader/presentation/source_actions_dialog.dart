import 'package:material_ui/material_ui.dart';

import '../../../core/contracts/rule_engine.dart';
import '../../../core/engine/in_memory_js_host_cache.dart';
import '../../../core/engine/js_interpreter_evaluator.dart';
import '../../../core/engine/js_source_form_actions.dart';
import '../../../core/legado_core.dart' show BookSource;
import 'reader_theme.dart';
import 'source_login_form.dart';
import 'source_log_sheet.dart';

/// 用户主动打开的本地操作：不连接默认服务，也不继承其缓存或认证上下文。
class SourceActionsDialog extends StatefulWidget {
  const SourceActionsDialog({
    super.key,
    required this.source,
    required this.isCurrent,
  });

  final BookSource source;
  final Future<bool> Function() isCurrent;

  static bool supports(BookSource source) =>
      SourceLoginForm.localButtons(source.loginUi) != null;

  static Future<void> show(
    BuildContext context, {
    required BookSource source,
    required Future<bool> Function() isCurrent,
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
        child: SourceActionsDialog(source: source, isCurrent: isCurrent),
      ),
    );
  }

  @override
  State<SourceActionsDialog> createState() => _SourceActionsDialogState();
}

class _SourceActionsDialogState extends State<SourceActionsDialog> {
  JsSourceFormActions? _actions;
  final _registered = <int, int>{};
  final _disabled = <int, String>{};
  final _messages = <String>[];
  final _pendingMessages = <String>[];
  // 自持操作日志：只写固定阶段名、固定短码与计数，不写脚本消息、按钮名、
  // 输入值、URL、站点、正文、Cookie 或凭据。
  final _log = SourceOperationLog();
  int _generation = 0;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void didUpdateWidget(covariant SourceActionsDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.sourceKey != widget.source.sourceKey ||
        oldWidget.source.loginUi != widget.source.loginUi ||
        oldWidget.source.loginUrl != widget.source.loginUrl ||
        oldWidget.source.bookSourceUrl != widget.source.bookSourceUrl) {
      _release();
      _open();
    }
  }

  void _open() {
    final source = widget.source;
    final generation = _generation;
    final buttons = SourceLoginForm.localButtons(source.loginUi);
    if (buttons == null) {
      _log.note('本地操作准备', code: '无声明');
      return;
    }
    try {
      final built = JsSourceFormActions.open(
        sourceKey: source.sourceKey,
        librarySource: source.loginUrl ?? '',
        evaluator: JsInterpreterEvaluator(jsHostCache: InMemoryJsHostCache()),
        // 不传 variable、header、book、chapter 或其它凭据上下文。
        context: RuleContext(sourceKey: source.sourceKey),
        onToast: (message) {
          if (!_closed &&
              generation == _generation &&
              _pendingMessages.length < JsSourceFormActions.maxToasts) {
            _pendingMessages.add(message);
          }
        },
      );
      if (built is JsSourceFormActionsRejected) {
        for (final button in buttons) {
          _disabled[button.index] = built.message;
        }
        _log.note('本地操作准备', code: '准备失败', count: buttons.length);
        return;
      }
      final actions = (built as JsSourceFormActionsReady).actions;
      _actions = actions;
      for (final button in buttons) {
        final registration = actions.register(button.action);
        if (registration is JsSourceFormActionAccepted) {
          _registered[button.index] = registration.index;
        } else if (registration is JsSourceFormActionRegisterRejected) {
          _disabled[button.index] = registration.message;
        }
      }
      _log.note('本地操作准备', code: '准备成功', count: _registered.length);
    } catch (_) {
      _actions?.dispose();
      _actions = null;
      _registered.clear();
      for (final button in buttons) {
        _disabled[button.index] = '无法安全准备本地操作，已禁用（详情已脱敏）。';
      }
      _log.note('本地操作准备', code: '准备失败', count: buttons.length);
    }
  }

  Future<void> _trigger(SourceLoginAction request) {
    return _log.run<void>('本地操作', () async {
      final actions = _actions;
      final index = _registered[request.index];
      if (_closed || request.isCancelled || actions == null || index == null) {
        _log.note('本地操作', code: '未执行', field: '操作不可用');
        throw const FormatException('本地操作不可用');
      }
      _messages.clear();
      _pendingMessages.clear();
      try {
        final current = await widget.isCurrent();
        if (_closed || !mounted || request.isCancelled || _actions != actions) {
          _log.note(
            '本地操作',
            code: request.isCancelled ? '取消' : '未执行',
            field: '结果已失效',
          );
          return;
        }
        if (!current) {
          setState(() {
            for (final button in _registered.keys) {
              _disabled[button] = '书源已变更或移除，请关闭后重新打开操作。';
            }
          });
          actions.dispose();
          _log.note('本地操作', code: '失败', field: '书源变更');
          throw const FormatException('书源已变更');
        }
        final result = await actions.trigger(index);
        if (_closed || !mounted || request.isCancelled || _actions != actions) {
          _log.note(
            '本地操作',
            code: request.isCancelled ? '取消' : '未执行',
            field: '结果已失效',
          );
          return;
        }
        if (!result.ok) {
          setState(() => _disabled[request.index] = result.message);
          _log.note('本地操作', code: '失败', field: '动作未完成');
          throw const FormatException('本地操作未完成');
        }
        setState(() {
          _messages.addAll(_pendingMessages);
          if (actions.triggerCount >= actions.maxTriggers) {
            for (final button in _registered.keys) {
              _disabled[button] = '本次会话的操作次数已用完，可关闭后重新打开。';
            }
          }
        });
        _log.note(
          '本地操作',
          code: '完成',
          field: actions.triggerCount >= actions.maxTriggers ? '次数用尽' : null,
          count: actions.triggerCount,
        );
      } catch (_) {
        if (!_closed &&
            mounted &&
            !request.isCancelled &&
            _actions == actions) {
          setState(() {
            _disabled.putIfAbsent(
              request.index,
              () => '本地操作未完成，已禁用（详情已脱敏）；可关闭后重新打开。',
            );
          });
        }
        throw const FormatException('本地操作未完成（详情已脱敏）');
      } finally {
        if (_actions == actions) _pendingMessages.clear();
      }
    });
  }

  void _release() {
    _generation++;
    _actions?.dispose();
    _actions = null;
    _registered.clear();
    _disabled.clear();
    _messages.clear();
    _pendingMessages.clear();
  }

  void _cancel() {
    _closed = true;
    _release();
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _closed = true;
    _release();
    _log.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: SourceLoginForm(
          key: ValueKey((widget.source.sourceKey, widget.source.loginUrl)),
          sourceKey: widget.source.sourceKey,
          sourceName: widget.source.bookSourceName,
          loginUi: widget.source.loginUi,
          localActionsOnly: true,
          disabledActionReasons: Map.unmodifiable(_disabled),
          onAction: _trigger,
          onCancel: _cancel,
        ),
      ),
      if (_messages.isNotEmpty)
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Semantics(
              liveRegion: true,
              child: Text('书源脚本消息（非登录结果）：\n${_messages.join('\n')}'),
            ),
          ),
        ),
      // 表单外的固定入口：任何状态（含准备失败、已禁用、有脚本消息）都可
      // 打开本地日志快照；查看只读已记录内容，不准备或执行操作。
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
        child: Align(
          alignment: Alignment.centerRight,
          child: SourceLogButton(log: _log),
        ),
      ),
    ],
  );
}
