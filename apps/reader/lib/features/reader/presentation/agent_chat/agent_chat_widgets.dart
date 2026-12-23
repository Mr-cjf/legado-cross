/// 内嵌 Agent 会话的通用视觉组件：状态徽标、会话列表、气泡、工具卡、
/// 提示行与空状态。
library;

import 'package:material_ui/material_ui.dart';

import '../../application/agent_chat_controller.dart';
import '../../../../services/agent_host/agent_host.dart';
import '../reader_theme.dart';

// ---------------------------------------------------------------------------
// 局部 ScaffoldMessenger 外壳
// ---------------------------------------------------------------------------

/// 让本页 SnackBar 渲染在局部外壳内（嵌入 modal / 抽屉时不被遮挡）。
class AgentChatLocalScaffold extends StatelessWidget {
  const AgentChatLocalScaffold({
    super.key,
    required this.messengerKey,
    required this.child,
  });

  final GlobalKey<ScaffoldMessengerState> messengerKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ScaffoldMessenger(
      key: messengerKey,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: true,
        body: child,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 小标签
// ---------------------------------------------------------------------------

/// 药丸标签：深底 + 彩色描边 + 同色文字（不新增低对比色）。
class AgentPill extends StatelessWidget {
  const AgentPill({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: ShelfPalette.bgDeep,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          height: 1.2,
        ),
      ),
    );
  }
}

String hostStateLabel(AgentHostState state) => AgentChatController.hostStateLabel(state);

Color hostStateColor(AgentHostState state) => switch (state) {
      AgentHostState.ready => ShelfPalette.celadon,
      AgentHostState.starting || AgentHostState.restarting => ShelfPalette.accent,
      AgentHostState.stopped || AgentHostState.closing || AgentHostState.closed => ShelfPalette.faint,
    };

/// 顶部宿主状态 chip。
class AgentHostStateChip extends StatelessWidget {
  const AgentHostStateChip({super.key, required this.state});

  final AgentHostState state;

  @override
  Widget build(BuildContext context) {
    final label = hostStateLabel(state);
    final color = hostStateColor(state);
    return Semantics(
      label: '内嵌 Agent 状态：$label',
      excludeSemantics: true,
      child: Tooltip(
        message: '内嵌 Agent 状态：$label',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: color.withValues(alpha: 0.45)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 时间与会话状态
// ---------------------------------------------------------------------------

String _two(int value) => value.toString().padLeft(2, '0');

/// 会话更新时间：今天 HH:mm / 昨天 HH:mm / 同年 MM-dd HH:mm / 跨年 yyyy-MM-dd。
String formatSessionTime(DateTime time, {DateTime? now}) {
  final local = time.toLocal();
  final reference = (now ?? DateTime.now()).toLocal();
  final today = DateTime(reference.year, reference.month, reference.day);
  final day = DateTime(local.year, local.month, local.day);
  final diff = today.difference(day).inDays;
  final hhmm = '${_two(local.hour)}:${_two(local.minute)}';
  if (diff == 0) return hhmm;
  if (diff == 1) return '昨天 $hhmm';
  if (local.year == reference.year) return '${_two(local.month)}-${_two(local.day)} $hhmm';
  return '${local.year}-${_two(local.month)}-${_two(local.day)}';
}

class SessionStatusVisual {
  const SessionStatusVisual(this.label, this.color);

  final String label;
  final Color color;
}

/// 会话列表项的状态点 / 徽标。
SessionStatusVisual sessionStatusVisual(AgentSessionSummary summary) {
  if (summary.contextState == AgentSessionContextState.lost) {
    return const SessionStatusVisual('上下文已丢失', ShelfPalette.danger);
  }
  switch (summary.lastStatus) {
    case AgentSessionLastStatus.running:
      return const SessionStatusVisual('运行中', ShelfPalette.celadon);
    case AgentSessionLastStatus.error:
      return const SessionStatusVisual('失败', ShelfPalette.danger);
    case AgentSessionLastStatus.interrupted:
      return const SessionStatusVisual('已中断', ShelfPalette.accent);
    case AgentSessionLastStatus.idle:
      return const SessionStatusVisual('空闲', ShelfPalette.muted);
  }
}

// ---------------------------------------------------------------------------
// 会话列表
// ---------------------------------------------------------------------------

/// 会话列表：标题、更新时间、状态徽标；点击切换会话。
class SessionListView extends StatelessWidget {
  const SessionListView({
    super.key,
    required this.sessions,
    required this.currentSessionId,
    required this.busy,
    required this.onSelect,
    required this.onCreate,
    this.emptyMessage,
  });

  final List<AgentSessionSummary> sessions;
  final String? currentSessionId;
  final bool busy;
  final ValueChanged<String> onSelect;
  final VoidCallback onCreate;
  final String? emptyMessage;

  @override
  Widget build(BuildContext context) {
    if (sessions.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.chat_bubble_outline_rounded, size: 28, color: ShelfPalette.faint),
              const SizedBox(height: 10),
              Text(
                emptyMessage ?? '还没有会话',
                style: const TextStyle(
                  color: ShelfPalette.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '新建会话即可开始与 Agent 对话。',
                textAlign: TextAlign.center,
                style: TextStyle(color: ShelfPalette.muted, fontSize: 12.5, height: 1.5),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey<String>('agent-chat-list-empty-new'),
                onPressed: busy ? null : onCreate,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建会话'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: ShelfPalette.accent,
                  minimumSize: const Size(44, 44),
                  side: BorderSide(color: ShelfPalette.accent.withValues(alpha: 0.5)),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 16),
      itemCount: sessions.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final summary = sessions[index];
        return _SessionTile(
          summary: summary,
          selected: summary.id == currentSessionId,
          onTap: busy ? null : () => onSelect(summary.id),
        );
      },
    );
  }
}

class _SessionTile extends StatelessWidget {
  const _SessionTile({required this.summary, required this.selected, required this.onTap});

  final AgentSessionSummary summary;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final visual = sessionStatusVisual(summary);
    final rawTitle = summary.title.trim();
    final title = rawTitle.isEmpty ? '未命名会话' : rawTitle;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(
        color: selected ? ShelfPalette.accent.withValues(alpha: 0.55) : ShelfPalette.line,
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: '会话：$title，${visual.label}',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: selected ? ShelfPalette.surfaceHigh : ShelfPalette.surface,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('agent-chat-session-${summary.id}'),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(color: visual.color, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: selected ? ShelfPalette.text : ShelfPalette.text.withValues(alpha: 0.92),
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          formatSessionTime(summary.updatedAt),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: ShelfPalette.faint, fontSize: 11.5, height: 1.2),
                        ),
                      ),
                      const SizedBox(width: 6),
                      // 深底实底药丸保证 danger/faint 等状态字色对比度 ≥ 4.5:1。
                      AgentPill(label: visual.label, color: visual.color),
                    ],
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

// ---------------------------------------------------------------------------
// 气泡
// ---------------------------------------------------------------------------

const TextStyle _bodyTextStyle = TextStyle(
  color: ShelfPalette.text,
  fontSize: 14.5,
  height: 1.65,
);

/// 用户消息气泡（右侧、琥珀渐变）。
class UserBubble extends StatelessWidget {
  const UserBubble({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFF2B872), ShelfPalette.accent],
            ),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(16),
              topRight: Radius.circular(16),
              bottomLeft: Radius.circular(16),
              bottomRight: Radius.circular(4),
            ),
            boxShadow: [
              BoxShadow(
                color: ShelfPalette.accentDeep.withValues(alpha: 0.22),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: SelectableText(
            text,
            style: const TextStyle(
              color: ShelfPalette.onAccent,
              fontSize: 14,
              fontWeight: FontWeight.w500,
              height: 1.55,
            ),
          ),
        ),
      ),
    );
  }
}

/// Agent 印记（渐变印章）。
class AssistantSeal extends StatelessWidget {
  const AssistantSeal({super.key, this.size = 24});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [ShelfPalette.celadon, ShelfPalette.celadonDeep],
        ),
        borderRadius: BorderRadius.circular(size * 0.34),
        boxShadow: [
          BoxShadow(
            color: ShelfPalette.celadonDeep.withValues(alpha: 0.28),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Icon(
        Icons.auto_awesome_rounded,
        size: size * 0.56,
        color: ShelfPalette.bgDeep,
      ),
    );
  }
}

/// Agent 文本气泡（左侧、青瓷印章 + 墨绿卡面）。
class AssistantBubble extends StatelessWidget {
  const AssistantBubble({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: AssistantSeal(),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: ShelfPalette.surfaceHigh,
                  border: Border.all(color: ShelfPalette.line),
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(4),
                    topRight: Radius.circular(16),
                    bottomLeft: Radius.circular(16),
                    bottomRight: Radius.circular(16),
                  ),
                ),
                child: SelectableText(text, style: _bodyTextStyle),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 工具调用卡
// ---------------------------------------------------------------------------

class ToolStatusVisual {
  const ToolStatusVisual(this.label, this.color, this.icon);

  final String label;
  final Color color;
  final IconData icon;
}

ToolStatusVisual toolStatusVisual(ToolCallStatus status) => switch (status) {
      ToolCallStatus.running => const ToolStatusVisual('运行中', ShelfPalette.accent, Icons.hourglass_top_rounded),
      ToolCallStatus.success => const ToolStatusVisual('成功', ShelfPalette.celadon, Icons.check_circle_rounded),
      ToolCallStatus.failed => const ToolStatusVisual('失败', ShelfPalette.danger, Icons.error_outline_rounded),
    };

/// 工具调用卡：运行中 / 成功 / 失败三态，可展开查看参数与结果。
class ChatToolCard extends StatefulWidget {
  const ChatToolCard({super.key, required this.item});

  final ChatToolItem item;

  @override
  State<ChatToolCard> createState() => _ChatToolCardState();
}

class _ChatToolCardState extends State<ChatToolCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final visual = toolStatusVisual(item.status);
    final args = item.argumentsPreview.trim();
    final result = item.resultText.trim();
    final name = item.toolName.trim().isEmpty ? '工具调用' : item.toolName.trim();
    final bool hasDetail = args.isNotEmpty || result.isNotEmpty;
    final borderColor = item.status == ToolCallStatus.running
        ? ShelfPalette.accent.withValues(alpha: 0.5)
        : item.status == ToolCallStatus.failed
        ? ShelfPalette.danger.withValues(alpha: 0.45)
        : ShelfPalette.line;
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Material(
          key: ValueKey<String>('agent-chat-tool-${item.callId}'),
          color: ShelfPalette.surfaceHigh,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: hasDetail ? () => setState(() => _expanded = !_expanded) : null,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 50),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    child: Row(
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: visual.color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(visual.icon, size: 16, color: visual.color),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: ShelfPalette.text,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  fontFamily: 'monospace',
                                  height: 1.3,
                                ),
                              ),
                              if (args.isNotEmpty || result.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  _collapsedPreview(args, result, item.status),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: ShelfPalette.faint,
                                    fontSize: 11.5,
                                    fontFamily: 'monospace',
                                    height: 1.3,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        AgentPill(label: visual.label, color: visual.color),
                        if (hasDetail) ...[
                          const SizedBox(width: 4),
                          Icon(
                            _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                            size: 18,
                            color: ShelfPalette.faint,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (_expanded && hasDetail)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (args.isNotEmpty) _CodeBlock(title: '参数', text: args),
                      if (args.isNotEmpty && result.isNotEmpty) const SizedBox(height: 8),
                      if (result.isNotEmpty)
                        _CodeBlock(
                          title: '结果',
                          text: result,
                          color: item.status == ToolCallStatus.failed ? ShelfPalette.danger : ShelfPalette.text,
                        ),
                    ],
                  ),
                )
              else if (item.status == ToolCallStatus.running && result.isEmpty && !_expanded)
                const Padding(
                  padding: EdgeInsets.fromLTRB(50, 0, 12, 9),
                  child: Text(
                    '等待工具返回结果…',
                    style: TextStyle(color: ShelfPalette.faint, fontSize: 11.5),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String _collapsedPreview(String args, String result, ToolCallStatus status) {
    if (result.isNotEmpty) return result.replaceAll(RegExp(r'\s+'), ' ');
    if (args.isNotEmpty) return args.replaceAll(RegExp(r'\s+'), ' ');
    return status == ToolCallStatus.running ? '等待工具返回结果…' : '';
  }
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.title, required this.text, this.color = ShelfPalette.text});

  final String title;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: ShelfPalette.faint,
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: ShelfPalette.bgDeep,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: ShelfPalette.line),
          ),
          child: SelectableText(
            text,
            style: TextStyle(color: color, fontSize: 12, height: 1.5, fontFamily: 'monospace'),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 提示行与思考中
// ---------------------------------------------------------------------------

/// 回合错误 / 中断提示行（居中胶囊）。
class ChatNoticeRow extends StatelessWidget {
  const ChatNoticeRow({super.key, required this.item, this.onOpenModelConfig});

  final ChatNoticeItem item;
  final VoidCallback? onOpenModelConfig;

  @override
  Widget build(BuildContext context) {
    final isError = item.kind == ChatNoticeKind.error;
    final color = isError
        ? ShelfPalette.danger
        : item.kind == ChatNoticeKind.interrupted
        ? ShelfPalette.accent
        : ShelfPalette.muted;
    final icon = isError
        ? Icons.error_outline_rounded
        : item.kind == ChatNoticeKind.interrupted
        ? Icons.pause_circle_outline_rounded
        : Icons.info_outline_rounded;
    final showModelConfigAction = isError && item.text == kMissingCredentialMessage && onOpenModelConfig != null;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: color),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      item.text,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: isError ? ShelfPalette.danger : ShelfPalette.text,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
              if (item.detail != null && item.detail!.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  item.detail!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: ShelfPalette.muted, fontSize: 11.5, height: 1.4),
                ),
              ],
              if (showModelConfigAction) ...[
                const SizedBox(height: 2),
                TextButton.icon(
                  key: const ValueKey<String>('agent-chat-notice-open-model-config'),
                  onPressed: onOpenModelConfig,
                  icon: const Icon(Icons.settings_rounded, size: 16),
                  label: const Text('打开模型配置'),
                  style: TextButton.styleFrom(
                    foregroundColor: ShelfPalette.accent,
                    minimumSize: const Size(44, 44),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 回合进行中的静态状态行（不使用无限动画，避免测试与低端设备困扰）。
class ThinkingRow extends StatelessWidget {
  const ThinkingRow({super.key});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Semantics(
        label: 'Agent 正在思考',
        excludeSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AssistantSeal(size: 22),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: ShelfPalette.surfaceHigh,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: ShelfPalette.line),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.hourglass_top_rounded, size: 14, color: ShelfPalette.accent),
                  SizedBox(width: 6),
                  Text(
                    'Agent 正在思考…',
                    style: TextStyle(color: ShelfPalette.muted, fontSize: 12.5, height: 1.3),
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
