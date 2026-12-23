/// 审批卡、提问卡、上下文丢失横幅、空状态与停止确认对话框。
library;

import 'package:material_ui/material_ui.dart';

import '../../application/agent_chat_controller.dart';
import '../../../../services/agent_host/agent_host_models.dart';
import '../reader_theme.dart';
import 'agent_chat_widgets.dart';

// ---------------------------------------------------------------------------
// 上下文丢失横幅
// ---------------------------------------------------------------------------

/// `lost` 会话仍显示历史事件，但顶部提示上下文已丢失并引导新建会话。
class ContextLostBanner extends StatelessWidget {
  const ContextLostBanner({
    super.key,
    required this.notice,
    required this.onNewSession,
    required this.busy,
  });

  final String? notice;
  final VoidCallback onNewSession;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final detail = (notice ?? '').trim();
    final showDetail = detail.isNotEmpty && detail != kContextLostMessage;
    return Container(
      key: const ValueKey<String>('agent-chat-context-lost'),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: ShelfPalette.accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ShelfPalette.accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.warning_amber_rounded, size: 18, color: ShelfPalette.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  kContextLostMessage,
                  style: const TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
          if (showDetail) ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 26),
              child: Text(
                detail,
                style: const TextStyle(color: ShelfPalette.muted, fontSize: 12, height: 1.45),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 18),
              child: FilledButton.icon(
                key: const ValueKey<String>('agent-chat-context-lost-new'),
                onPressed: busy ? null : onNewSession,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建会话'),
                style: FilledButton.styleFrom(
                  backgroundColor: ShelfPalette.accent,
                  foregroundColor: ShelfPalette.onAccent,
                  minimumSize: const Size(44, 44),
                  textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 审批卡
// ---------------------------------------------------------------------------

/// 工具审批卡：[允许一次] / [拒绝]，提交中禁用。
class ApprovalCard extends StatelessWidget {
  const ApprovalCard({
    super.key,
    required this.approval,
    required this.busy,
    required this.onDecide,
  });

  final PendingApproval approval;
  final bool busy;
  final ValueChanged<ApprovalDecision> onDecide;

  @override
  Widget build(BuildContext context) {
    final rid = approval.requestId.value;
    final toolName = approval.toolName.trim().isEmpty ? '未知工具' : approval.toolName.trim();
    final reason = approval.reason.trim();
    return Container(
      key: ValueKey<String>('agent-chat-approval-$rid'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.accent.withValues(alpha: 0.55)),
        boxShadow: [
          BoxShadow(
            color: ShelfPalette.accentDeep.withValues(alpha: 0.16),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: ShelfPalette.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.lock_outline_rounded, size: 15, color: ShelfPalette.accent),
              ),
              const SizedBox(width: 9),
              const Expanded(
                child: Text(
                  'Agent 请求执行工具',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: ShelfPalette.bgDeep,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: ShelfPalette.line),
            ),
            child: Text(
              toolName,
              style: const TextStyle(
                color: ShelfPalette.celadon,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                fontFamily: 'monospace',
                height: 1.35,
              ),
            ),
          ),
          if (reason.isNotEmpty) ...[
            const SizedBox(height: 9),
            Text(
              reason,
              style: const TextStyle(color: ShelfPalette.text, fontSize: 13, height: 1.55),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: ValueKey<String>('agent-chat-approval-reject-$rid'),
                  onPressed: busy ? null : () => onDecide(ApprovalDecision.rejected),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: ShelfPalette.danger,
                    minimumSize: const Size(44, 44),
                    side: BorderSide(color: ShelfPalette.danger.withValues(alpha: 0.55)),
                  ),
                  child: const Text('拒绝'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: ValueKey<String>('agent-chat-approval-allow-$rid'),
                  onPressed: busy ? null : () => onDecide(ApprovalDecision.allowedOnce),
                  style: FilledButton.styleFrom(
                    backgroundColor: ShelfPalette.accent,
                    foregroundColor: ShelfPalette.onAccent,
                    minimumSize: const Size(44, 44),
                    textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                  ),
                  child: const Text('允许一次'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 提问卡
// ---------------------------------------------------------------------------

/// 多题提问卡：单选题单选框、多选题复选框；无选项时必填文本输入；
/// 有选项时额外提供可选补充输入。
class QuestionCard extends StatefulWidget {
  const QuestionCard({
    super.key,
    required this.pending,
    required this.busy,
    required this.onSubmit,
  });

  final PendingQuestion pending;
  final bool busy;
  final ValueChanged<QuestionAnswer> onSubmit;

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<QuestionCard> {
  final Map<int, Set<int>> _selected = <int, Set<int>>{};
  final Map<int, TextEditingController> _custom = <int, TextEditingController>{};
  String? _validationMessage;

  List<AgentQuestion> get _questions => widget.pending.questions;

  @override
  void initState() {
    super.initState();
    _buildControllers();
  }

  @override
  void didUpdateWidget(covariant QuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pending.requestId != widget.pending.requestId ||
        oldWidget.pending.questions.length != widget.pending.questions.length) {
      _disposeControllers();
      _selected.clear();
      _buildControllers();
      _validationMessage = null;
    }
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  void _buildControllers() {
    for (var i = 0; i < _questions.length; i++) {
      _custom[i] = TextEditingController();
    }
  }

  void _disposeControllers() {
    for (final controller in _custom.values) {
      controller.dispose();
    }
    _custom.clear();
  }

  bool _hasOptions(AgentQuestion question) => (question.options?.isNotEmpty ?? false);

  void _toggle(int questionIndex, int optionIndex, bool multiSelect) {
    setState(() {
      _validationMessage = null;
      final current = _selected[questionIndex] ?? <int>{};
      if (multiSelect) {
        final next = Set<int>.of(current);
        if (!next.add(optionIndex)) next.remove(optionIndex);
        _selected[questionIndex] = next;
      } else {
        _selected[questionIndex] = <int>{optionIndex};
      }
    });
  }

  void _submit() {
    final answers = <QuestionAnswerItem>[];
    for (var i = 0; i < _questions.length; i++) {
      final question = _questions[i];
      final options = question.options ?? const <AgentQuestionOption>[];
      final selectedIndices = (_selected[i] ?? const <int>{}).toList()..sort();
      final labels = <String>[
        for (final index in selectedIndices)
          if (index >= 0 && index < options.length) options[index].label,
      ];
      final custom = (_custom[i]?.text ?? '').trim();
      if (labels.isEmpty && custom.isEmpty) {
        final header = (question.header ?? '').trim();
        final subject = header.isNotEmpty ? '「$header」' : '第 ${i + 1} 题';
        setState(() {
          _validationMessage = _hasOptions(question)
              ? '请为$subject选择一个选项或填写补充内容'
              : '请为$subject填写答案';
        });
        return;
      }
      answers.add(
        QuestionAnswerItem(id: question.id, selected: labels, custom: custom.isEmpty ? null : custom),
      );
    }
    setState(() => _validationMessage = null);
    widget.onSubmit(QuestionAnswer(answers: answers));
  }

  void _cancel() {
    setState(() => _validationMessage = null);
    widget.onSubmit(const QuestionAnswer(cancelled: true));
  }

  @override
  Widget build(BuildContext context) {
    final rid = widget.pending.requestId.value;
    final questions = _questions;
    final busy = widget.busy;
    return Container(
      key: ValueKey<String>('agent-chat-question-$rid'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.celadon.withValues(alpha: 0.5)),
        boxShadow: [
          BoxShadow(
            color: ShelfPalette.celadonDeep.withValues(alpha: 0.16),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: ShelfPalette.celadon.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.help_outline_rounded, size: 16, color: ShelfPalette.celadon),
              ),
              const SizedBox(width: 9),
              const Expanded(
                child: Text(
                  'Agent 需要你的确认',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          if (questions.isEmpty) ...[
            const SizedBox(height: 8),
            const Text(
              'Agent 发起了一次提问，但没有可显示的问题内容。',
              style: TextStyle(color: ShelfPalette.muted, fontSize: 12.5, height: 1.5),
            ),
          ],
          for (var qi = 0; qi < questions.length; qi++) ...[
            const SizedBox(height: 12),
            _QuestionBlock(
              questionIndex: qi,
              question: questions[qi],
              selected: _selected[qi] ?? const <int>{},
              customController: _custom[qi],
              busy: busy,
              onToggle: (optionIndex) => _toggle(qi, optionIndex, questions[qi].multiSelect),
              onTyped: () {
                if (_validationMessage != null) setState(() => _validationMessage = null);
              },
            ),
          ],
          if (_validationMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              _validationMessage!,
              key: const ValueKey<String>('agent-chat-question-validation'),
              style: const TextStyle(color: ShelfPalette.danger, fontSize: 12, height: 1.4),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: ValueKey<String>('agent-chat-question-cancel-$rid'),
                  onPressed: busy ? null : _cancel,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: ShelfPalette.muted,
                    minimumSize: const Size(44, 44),
                    side: const BorderSide(color: ShelfPalette.line),
                  ),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: ValueKey<String>('agent-chat-question-submit-$rid'),
                  onPressed: busy ? null : _submit,
                  style: FilledButton.styleFrom(
                    backgroundColor: ShelfPalette.celadon,
                    foregroundColor: ShelfPalette.bgDeep,
                    minimumSize: const Size(44, 44),
                    textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                  ),
                  child: const Text('提交'),
                ),
              ),
            ],
          ),
          if (busy) ...[
            const SizedBox(height: 6),
            const Text(
              '正在提交…',
              style: TextStyle(color: ShelfPalette.faint, fontSize: 11.5),
            ),
          ],
        ],
      ),
    );
  }
}

class _QuestionBlock extends StatelessWidget {
  const _QuestionBlock({
    required this.questionIndex,
    required this.question,
    required this.selected,
    required this.customController,
    required this.busy,
    required this.onToggle,
    required this.onTyped,
  });

  final int questionIndex;
  final AgentQuestion question;
  final Set<int> selected;
  final TextEditingController? customController;
  final bool busy;
  final ValueChanged<int> onToggle;
  final VoidCallback onTyped;

  @override
  Widget build(BuildContext context) {
    final options = question.options ?? const <AgentQuestionOption>[];
    final header = (question.header ?? '').trim();
    final detail = (question.detail ?? '').trim();
    final custom = customController;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (header.isNotEmpty) ...[
          Text(
            header,
            style: const TextStyle(
              color: ShelfPalette.accent,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 4),
        ],
        Text(
          question.question,
          style: const TextStyle(
            color: ShelfPalette.text,
            fontSize: 14,
            fontWeight: FontWeight.w600,
            height: 1.5,
          ),
        ),
        if (detail.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(detail, style: const TextStyle(color: ShelfPalette.muted, fontSize: 12.5, height: 1.5)),
        ],
        if (options.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (var oi = 0; oi < options.length; oi++) ...[
            if (oi > 0) const SizedBox(height: 6),
            _OptionRow(
              key: ValueKey<String>('agent-chat-question-option-$questionIndex-$oi'),
              label: options[oi].label,
              description: options[oi].description,
              selected: selected.contains(oi),
              multiSelect: question.multiSelect,
              onTap: busy ? null : () => onToggle(oi),
            ),
          ],
          const SizedBox(height: 8),
          _CustomInput(
            key: ValueKey<String>('agent-chat-question-custom-$questionIndex'),
            controller: custom,
            enabled: !busy,
            hint: '其他补充（选填）',
            onChanged: onTyped,
          ),
        ] else ...[
          const SizedBox(height: 8),
          _CustomInput(
            key: ValueKey<String>('agent-chat-question-custom-$questionIndex'),
            controller: custom,
            enabled: !busy,
            hint: '请输入你的回答',
            onChanged: onTyped,
          ),
        ],
      ],
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    super.key,
    required this.label,
    required this.description,
    required this.selected,
    required this.multiSelect,
    required this.onTap,
  });

  final String label;
  final String? description;
  final bool selected;
  final bool multiSelect;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final detail = (description ?? '').trim();
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(11),
      side: BorderSide(
        color: selected ? ShelfPalette.celadon.withValues(alpha: 0.6) : ShelfPalette.line,
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: '选项：$label',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: selected ? ShelfPalette.celadon.withValues(alpha: 0.12) : ShelfPalette.bgDeep,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    multiSelect
                        ? (selected ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded)
                        : (selected
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_unchecked_rounded),
                    size: 19,
                    color: selected ? ShelfPalette.celadon : ShelfPalette.faint,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          style: TextStyle(
                            color: ShelfPalette.text,
                            fontSize: 13,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            height: 1.4,
                          ),
                        ),
                        if (detail.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            detail,
                            style: const TextStyle(color: ShelfPalette.muted, fontSize: 12, height: 1.4),
                          ),
                        ],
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

class _CustomInput extends StatelessWidget {
  const _CustomInput({
    super.key,
    required this.controller,
    required this.enabled,
    required this.hint,
    required this.onChanged,
  });

  final TextEditingController? controller;
  final bool enabled;
  final String hint;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      enabled: enabled,
      minLines: 1,
      maxLines: 3,
      onChanged: (_) => onChanged(),
      style: const TextStyle(color: ShelfPalette.text, fontSize: 13, height: 1.45),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: ShelfPalette.faint, fontSize: 12.5),
        isDense: true,
        filled: true,
        fillColor: ShelfPalette.bgDeep,
        contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: ShelfPalette.line),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: ShelfPalette.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: ShelfPalette.celadon.withValues(alpha: 0.7)),
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 空状态
// ---------------------------------------------------------------------------

/// 快捷指令建议（点击后填入输入框）。
const List<String> kAgentChatSuggestions = <String>[
  '为示例站点生成一个书源草案',
  '调试现有书源并解释失败原因',
  '查看 MCP 工具能做什么',
];

/// 无当前会话时的空状态。
class AgentChatEmptyState extends StatelessWidget {
  const AgentChatEmptyState({
    super.key,
    required this.hasSessions,
    required this.busy,
    required this.onCreate,
  });

  final bool hasSessions;
  final bool busy;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [ShelfPalette.celadon, ShelfPalette.celadonDeep],
                  ),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: ShelfPalette.celadonDeep.withValues(alpha: 0.3),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: const Icon(Icons.auto_awesome_rounded, size: 30, color: ShelfPalette.bgDeep),
              ),
              const SizedBox(height: 18),
              const Text(
                '开始与内嵌 Agent 对话',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ShelfPalette.text,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                hasSessions
                    ? '从会话列表选择一个会话，或新建会话开始。'
                    : 'dsh Agent 可在此帮你生成与调试书源草案；确认保存请到书架的「Agent 接入」→「书源草案」→「确认保存」。',
                textAlign: TextAlign.center,
                style: const TextStyle(color: ShelfPalette.muted, fontSize: 13, height: 1.6),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                key: const ValueKey<String>('agent-chat-empty-new'),
                onPressed: busy ? null : onCreate,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建会话'),
                style: FilledButton.styleFrom(
                  backgroundColor: ShelfPalette.accent,
                  foregroundColor: ShelfPalette.onAccent,
                  minimumSize: const Size(44, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 有会话但还没有任何事件时的引导状态。
class ConversationEmptyState extends StatelessWidget {
  const ConversationEmptyState({
    super.key,
    required this.onPickSuggestion,
    this.showSuggestions = true,
  });

  final ValueChanged<String> onPickSuggestion;
  final bool showSuggestions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const AssistantSeal(size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '可以开始对话了',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '在内嵌模式中，dsh Agent 可直接调用本机 MCP 工具创建书源草案；确认保存请到书架的「Agent 接入」→「书源草案」→「确认保存」。',
            style: TextStyle(color: ShelfPalette.muted, fontSize: 12.5, height: 1.6),
          ),
          if (showSuggestions) ...[
            const SizedBox(height: 12),
            const Text(
              '试试这些指令',
              style: TextStyle(
                color: ShelfPalette.faint,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < kAgentChatSuggestions.length; i++)
                  _SuggestionChip(
                    key: ValueKey<String>('agent-chat-suggestion-$i'),
                    label: kAgentChatSuggestions[i],
                    onTap: () => onPickSuggestion(kAgentChatSuggestions[i]),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: ShelfPalette.surfaceHigh,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: const BorderSide(color: ShelfPalette.line),
      ),
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.auto_stories_rounded, size: 15, color: ShelfPalette.accent),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    style: const TextStyle(
                      color: ShelfPalette.text,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      height: 1.3,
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

// ---------------------------------------------------------------------------
// 停止并重启确认
// ---------------------------------------------------------------------------

/// 停止并重启确认对话框：确定返回 true。
///
/// [turnRunning] / [hasSession] 按实际状态给出准确提示：空闲时不误报
/// 「将中断当前回合」，无会话时不提「会话上下文」。
Future<bool> confirmStopAndRestartDialog(
  BuildContext context, {
  bool turnRunning = true,
  bool hasSession = true,
}) async {
  final String content;
  if (turnRunning && hasSession) {
    content = '将中断当前回合并丢失会话上下文，且内嵌 SDK 暂不支持取消单个回合。确定停止并重启？';
  } else if (turnRunning) {
    content = '将中断当前回合，且内嵌 SDK 暂不支持取消单个回合。确定停止并重启？';
  } else if (hasSession) {
    content = '当前没有进行中的回合；重启会关闭当前会话，重启后需新建会话继续。确定停止并重启？';
  } else {
    content = '当前没有进行中的回合，也没有打开的会话；确定停止并重启？';
  }
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        backgroundColor: ShelfPalette.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: ShelfPalette.line),
        ),
        title: const Text(
          '停止并重启内嵌 Agent？',
          style: TextStyle(color: ShelfPalette.text, fontSize: 17, fontWeight: FontWeight.w800),
        ),
        content: SizedBox(
          width: 380,
          child: Text(
            content,
            style: const TextStyle(color: ShelfPalette.muted, fontSize: 13, height: 1.6),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey<String>('agent-chat-stop-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
            child: const Text('取消', style: TextStyle(color: ShelfPalette.muted)),
          ),
          FilledButton(
            key: const ValueKey<String>('agent-chat-stop-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: ShelfPalette.danger,
              foregroundColor: ShelfPalette.bgDeep,
              minimumSize: const Size(44, 44),
              textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
            ),
            child: const Text('确定'),
          ),
        ],
      );
    },
  );
  return result ?? false;
}
