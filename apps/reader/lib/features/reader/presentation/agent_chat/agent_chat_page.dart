/// 内嵌 Agent 会话页：会话列表、对话区、审批/提问卡与输入区。
///
/// 三档响应式：
/// - compact（<600）：顶栏 + 会话切换 bottom sheet + 对话；
/// - medium（600–1023）：左侧 220 会话窄栏 + 右侧对话；
/// - expanded（≥1024）：左侧 280 会话栏 + 右侧对话。
///
/// 嵌入方式：把 [AgentChatView] 放进任意带约束的容器（modal / 抽屉 / 页面），
/// 或用 [AgentChatPage] 作为整页。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../application/agent_chat_controller.dart';
import '../reader_theme.dart';
import 'agent_chat_cards.dart';
import 'agent_chat_widgets.dart';
import 'model_config_dialog.dart';

/// 整页包装：深色底 + SafeArea。
class AgentChatPage extends StatelessWidget {
  const AgentChatPage({
    super.key,
    required this.controller,
    this.onBack,
    this.onOpenModelConfig,
  });

  final AgentChatController controller;
  final VoidCallback? onBack;
  final VoidCallback? onOpenModelConfig;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ShelfPalette.bg,
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        child: AgentChatView(
          controller: controller,
          onBack: onBack,
          onOpenModelConfig: onOpenModelConfig,
        ),
      ),
    );
  }
}

/// 可嵌入的会话主视图（自带局部 [ScaffoldMessenger] 与 [Scaffold]）。
class AgentChatView extends StatefulWidget {
  const AgentChatView({
    super.key,
    required this.controller,
    this.onBack,
    this.onOpenModelConfig,
    this.isDuplicateError,
  });

  final AgentChatController controller;

  /// 提供时在顶栏显示返回按钮。
  final VoidCallback? onBack;

  /// 提供时由外部接管“模型配置”（例如打开 7H 自己的对话框）；
  /// 未提供时使用内嵌的 [showModelConfigDialog]。
  final VoidCallback? onOpenModelConfig;

  /// 返回 true 时页面不渲染 errorBar（例如同一错误已由外层 gate 横幅展示）。
  final bool Function(String message)? isDuplicateError;

  @override
  State<AgentChatView> createState() => _AgentChatViewState();
}

class _AgentChatViewState extends State<AgentChatView> {
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _inputController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  String _lastSignature = '';
  String? _lastSessionId;

  /// 用户离底阈值：滚动位置距底部不超过该值时仍视为「在底部附近」。
  static const double _followTailThreshold = 80;

  /// 是否自动跟随最新消息。用户上翻查看历史时置 false，回到底部或自己发送后恢复。
  bool _followTail = true;

  /// 自己刚发送消息：下一次内容变化即使不在底部附近也滚底并恢复跟随。
  bool _pendingFollowRequest = false;

  /// 程序触发的滚底动画进行中：滚动监听忽略，避免误判为用户上翻。
  bool _programmaticScroll = false;

  AgentChatController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
    _scrollController.addListener(_onScroll);
    if (!_controller.initialized) {
      unawaited(_controller.initialize());
    }
  }

  @override
  void didUpdateWidget(covariant AgentChatView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _lastSignature = '';
      _lastSessionId = null;
      _followTail = true;
      _pendingFollowRequest = false;
      if (!widget.controller.initialized) {
        unawaited(widget.controller.initialize());
      }
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _inputController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // 自动滚动
  // -------------------------------------------------------------------------

  String _signatureOf(AgentChatController c) {
    final lastSeq = c.events.isEmpty ? 0 : c.events.last.seq;
    final firstSeq = c.events.isEmpty ? 0 : c.events.first.seq;
    return '${c.currentSessionId}|${c.events.length}|$firstSeq|$lastSeq|'
        '${c.pendingApprovals.length}|${c.pendingQuestions.length}|${c.turnRunning}';
  }

  void _onScroll() {
    if (_programmaticScroll || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    final atBottom =
        position.maxScrollExtent <= 0 ||
        position.pixels >= position.maxScrollExtent - _followTailThreshold;
    _setFollowTail(atBottom);
  }

  void _setFollowTail(bool follow) {
    if (_followTail == follow) return;
    setState(() => _followTail = follow);
  }

  void _onControllerChanged() {
    final signature = _signatureOf(_controller);
    if (signature == _lastSignature) return;
    _lastSignature = signature;
    final sessionId = _controller.currentSessionId;
    final sessionChanged = sessionId != _lastSessionId;
    _lastSessionId = sessionId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      final force = _pendingFollowRequest;
      _pendingFollowRequest = false;
      if (target <= 0) {
        _setFollowTail(true);
        return;
      }
      // 用户上翻查看历史时不拉回；仅自己刚发送或切换会话时强制回底。
      if (!force && !sessionChanged && !_followTail) return;
      unawaited(_scrollToBottom());
    });
  }

  /// 滚到底部并恢复自动跟随。
  Future<void> _scrollToBottom() async {
    if (!_scrollController.hasClients) return;
    final target = _scrollController.position.maxScrollExtent;
    if (target <= 0) {
      _setFollowTail(true);
      return;
    }
    if (!_followTail) setState(() => _followTail = true);
    _programmaticScroll = true;
    try {
      await _scrollController.animateTo(
        target,
        duration: ReaderMotion.fast,
        curve: ReaderMotion.enter,
      );
    } catch (_) {
      // 列表重建等情况会中断动画：忽略异常，下面按实际位置恢复跟随状态。
    } finally {
      _programmaticScroll = false;
    }
    if (!mounted || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    final remaining = position.maxScrollExtent - position.pixels;
    if (remaining > 0 && remaining <= _followTailThreshold) {
      // 动画期间内容又增高了一小段（例如最后一行重新布局）：直接补齐，保持贴底。
      _programmaticScroll = true;
      try {
        position.jumpTo(position.maxScrollExtent);
      } finally {
        _programmaticScroll = false;
      }
      return;
    }
    if (remaining > 0) _setFollowTail(false);
  }

  void _jumpToBottom() {
    unawaited(_scrollToBottom());
  }

  // -------------------------------------------------------------------------
  // 交互
  // -------------------------------------------------------------------------

  void _showSnack(String message) {
    final messenger = _messengerKey.currentState;
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: const TextStyle(color: ShelfPalette.text, fontSize: 13.5),
        ),
        backgroundColor: ShelfPalette.surfaceHighest,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void _handleNewSession() {
    // 运行时切换进行中时新建会被控制器拒绝：直接挡住，避免点了没反应。
    if (_controller.busy || _controller.runtimeSwapLocked) return;
    unawaited(_controller.newSession());
  }

  void _handleOpenSession(String sessionId) {
    if (_controller.busy || _controller.runtimeSwapLocked) return;
    unawaited(_controller.openSession(sessionId));
  }

  Future<void> _openModelConfig() async {
    if (_controller.runtimeSwapLocked) {
      _showSnack('正在切换内嵌 Agent 运行时，请稍候');
      return;
    }
    final external = widget.onOpenModelConfig;
    if (external != null) {
      external();
      return;
    }
    final saved = await showModelConfigDialog(context, controller: _controller);
    if (!mounted) return;
    if (saved == true) {
      _showSnack(
        _controller.onModelConfigSaved != null &&
                _controller.lastHostConfigRestarted
            ? '已保存，正在重启内嵌 Agent…'
            : '模型配置已保存',
      );
    }
  }

  Future<void> _handleStopTap() async {
    final confirmed = await confirmStopAndRestartDialog(
      context,
      turnRunning: _controller.turnRunning,
      hasSession: _controller.hasSession,
    );
    if (!mounted || !confirmed) return;
    if (_controller.runtimeSwapLocked) {
      _showSnack('正在切换内嵌 Agent 运行时，请稍候');
      return;
    }
    unawaited(_controller.stopAndRestart());
  }

  Future<void> _handleSend() async {
    final before = _inputController.text;
    if (before.trim().isEmpty) return;
    // 自己发送时忽略离底状态，发送成功/内容变化后强制回底并恢复跟随。
    _pendingFollowRequest = true;
    final sent = await _controller.sendMessage(before);
    if (!mounted) return;
    if (sent && _inputController.text == before) {
      _inputController.clear();
    } else if (!sent) {
      _pendingFollowRequest = false;
    }
  }

  void _fillInput(String text) {
    _inputController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _focusNode.requestFocus();
  }

  Future<void> _openSessionsSheet() async {
    final controller = _controller;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final height = MediaQuery.sizeOf(sheetContext).height * 0.72;
        return SizedBox(
          height: height,
          child: Material(
            color: ShelfPalette.surface,
            clipBehavior: Clip.antiAlias,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
            ),
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 8),
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: ShelfPalette.line,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
                      child: Row(
                        children: [
                          const Text(
                            '会话',
                            style: TextStyle(
                              color: ShelfPalette.text,
                              fontFamilyFallback: kReaderSerifFallback,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _CountBadge(count: controller.sessions.length),
                          const Spacer(),
                          TextButton.icon(
                            key: const ValueKey<String>(
                              'agent-chat-sheet-new-session',
                            ),
                            onPressed:
                                controller.busy || controller.runtimeSwapLocked
                                ? null
                                : () {
                                    Navigator.of(sheetContext).pop();
                                    _handleNewSession();
                                  },
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: const Text('新建会话'),
                            style: TextButton.styleFrom(
                              foregroundColor: ShelfPalette.accent,
                              minimumSize: const Size(44, 44),
                            ),
                          ),
                          IconButton(
                            tooltip: '关闭',
                            onPressed: () => Navigator.of(sheetContext).pop(),
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            icon: const Icon(
                              Icons.close_rounded,
                              color: ShelfPalette.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(
                      height: 1,
                      thickness: 1,
                      color: ShelfPalette.line,
                    ),
                    Expanded(
                      child: SessionListView(
                        sessions: controller.sessions,
                        currentSessionId: controller.currentSessionId,
                        busy: controller.busy || controller.runtimeSwapLocked,
                        onSelect: (id) {
                          Navigator.of(sheetContext).pop();
                          if (id != controller.currentSessionId) {
                            _handleOpenSession(id);
                          }
                        },
                        onCreate: () {
                          Navigator.of(sheetContext).pop();
                          _handleNewSession();
                        },
                      ),
                    ),
                    const SafeArea(top: false, child: _LocalOnlyFootnote()),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  // -------------------------------------------------------------------------
  // 构建
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return AgentChatLocalScaffold(
      messengerKey: _messengerKey,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final controller = _controller;
          return LayoutBuilder(
            builder: (context, constraints) {
              if (!controller.initialized) {
                return const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      '正在加载会话…',
                      style: TextStyle(color: ShelfPalette.muted, fontSize: 13),
                    ),
                  ),
                );
              }
              final factor = formFactorFor(constraints.maxWidth);
              if (factor.isCompact) return _buildCompact(controller);
              return _buildWide(controller, factor);
            },
          );
        },
      ),
    );
  }

  Widget _buildCompact(AgentChatController controller) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AgentChatHeader(
          controller: controller,
          dense: true,
          showSessionsButton: true,
          onBack: widget.onBack,
          onSessionsTap: _openSessionsSheet,
          onNewSession: _handleNewSession,
          onModelConfig: _openModelConfig,
          onStop: _handleStopTap,
        ),
        Expanded(child: _buildConversationColumn(controller)),
      ],
    );
  }

  Widget _buildWide(AgentChatController controller, ReaderFormFactor factor) {
    final sidebarWidth = factor.isExpanded ? 280.0 : 220.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: sidebarWidth,
          child: ColoredBox(
            color: ShelfPalette.bgDeep,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SidebarHeader(
                  controller: controller,
                  onNewSession: _handleNewSession,
                ),
                const Divider(
                  height: 1,
                  thickness: 1,
                  color: ShelfPalette.line,
                ),
                Expanded(
                  child: SessionListView(
                    sessions: controller.sessions,
                    currentSessionId: controller.currentSessionId,
                    busy: controller.busy || controller.runtimeSwapLocked,
                    onSelect: _handleOpenSession,
                    onCreate: _handleNewSession,
                  ),
                ),
                const _LocalOnlyFootnote(),
              ],
            ),
          ),
        ),
        Container(width: 1, color: ShelfPalette.line),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _AgentChatHeader(
                controller: controller,
                dense: factor.isMedium,
                showSessionsButton: false,
                onBack: widget.onBack,
                onSessionsTap: null,
                onNewSession: _handleNewSession,
                onModelConfig: _openModelConfig,
                onStop: _handleStopTap,
              ),
              Expanded(child: _buildConversationColumn(controller)),
            ],
          ),
        ),
      ],
    );
  }

  /// 回合错误同时会以消息流错误提示行呈现（`ChatNoticeItem.error`）；
  /// 同样文案已在消息流中时不重复显示 errorBar，保证单显。
  bool _isErrorShownInStream(AgentChatController controller, String message) {
    if (controller.currentSessionId == null) return false;
    for (final item in buildChatItems(controller.events)) {
      if (item is ChatNoticeItem &&
          item.kind == ChatNoticeKind.error &&
          item.text == message) {
        return true;
      }
    }
    return false;
  }

  Widget _buildConversationColumn(AgentChatController controller) {
    final errorText = controller.errorText;
    final showErrorBar =
        errorText != null &&
        !(widget.isDuplicateError?.call(errorText) ?? false) &&
        !_isErrorShownInStream(controller, errorText);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showErrorBar)
          _BannerBar(
            key: const ValueKey<String>('agent-chat-error-bar'),
            message: errorText,
            color: ShelfPalette.danger,
            icon: Icons.error_outline_rounded,
            textColor: ShelfPalette.danger,
            closeKey: const ValueKey<String>('agent-chat-error-close'),
            onClose: controller.clearErrorText,
          ),
        if (controller.infoNotice != null)
          _BannerBar(
            key: const ValueKey<String>('agent-chat-notice-bar'),
            message: controller.infoNotice!,
            color: ShelfPalette.celadon,
            icon: Icons.info_outline_rounded,
            textColor: ShelfPalette.text,
            closeKey: const ValueKey<String>('agent-chat-notice-close'),
            onClose: controller.clearInfoNotice,
          ),
        Expanded(child: _buildConversationArea(controller)),
        _buildComposer(controller),
      ],
    );
  }

  Widget _buildConversationArea(AgentChatController controller) {
    final sessionId = controller.currentSessionId;
    if (sessionId == null) {
      return AgentChatEmptyState(
        hasSessions: controller.sessions.isNotEmpty,
        busy: controller.busy || controller.runtimeSwapLocked,
        onCreate: _handleNewSession,
      );
    }
    final items = buildChatItems(controller.events);
    final approvals = controller.pendingApprovals
        .where(
          (item) =>
              item.sessionId == null ||
              item.sessionId!.isEmpty ||
              item.sessionId == sessionId,
        )
        .toList();
    final questions = controller.pendingQuestions
        .where(
          (item) =>
              item.sessionId == null ||
              item.sessionId!.isEmpty ||
              item.sessionId == sessionId,
        )
        .toList();

    final children = <Widget>[];
    if (controller.contextLost) {
      children.add(
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ContextLostBanner(
              notice: controller.contextLostNotice,
              onNewSession: _handleNewSession,
              busy: controller.busy || controller.runtimeSwapLocked,
            ),
          ),
        ),
      );
    }
    if (items.isEmpty &&
        approvals.isEmpty &&
        questions.isEmpty &&
        !controller.turnRunning) {
      children.add(
        ConversationEmptyState(
          onPickSuggestion: _fillInput,
          showSuggestions: !controller.contextLost,
        ),
      );
    }
    for (final item in items) {
      children.add(_buildChatItem(item, controller));
    }
    for (final approval in approvals) {
      children.add(
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ApprovalCard(
              approval: approval,
              busy: controller.busy,
              onDecide: (decision) =>
                  unawaited(controller.respondApproval(approval, decision)),
            ),
          ),
        ),
      );
    }
    for (final question in questions) {
      children.add(
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: QuestionCard(
              pending: question,
              busy: controller.busy,
              onSubmit: (answer) =>
                  unawaited(controller.answerQuestion(question, answer)),
            ),
          ),
        ),
      );
    }
    if (controller.turnRunning) {
      children.add(const ThinkingRow());
    }

    return Stack(
      children: [
        Positioned.fill(
          child: ListView.builder(
            key: const ValueKey<String>('agent-chat-messages'),
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            itemCount: children.length,
            itemBuilder: (context, index) => Padding(
              padding: EdgeInsets.only(top: index == 0 ? 0 : 8),
              child: children[index],
            ),
          ),
        ),
        if (!_followTail)
          Positioned(
            right: 12,
            bottom: 12,
            child: IconButton(
              key: const ValueKey<String>('agent-chat-jump-bottom'),
              tooltip: '回到底部',
              onPressed: _jumpToBottom,
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              style: IconButton.styleFrom(
                backgroundColor: ShelfPalette.surfaceHighest,
                foregroundColor: ShelfPalette.accent,
                side: const BorderSide(color: ShelfPalette.line),
              ),
              icon: const Icon(
                Icons.keyboard_double_arrow_down_rounded,
                size: 22,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildChatItem(ChatItem item, AgentChatController controller) {
    final key = ValueKey<String>('agent-chat-item-${item.itemKey}');
    return switch (item) {
      ChatUserItem(:final text) => UserBubble(key: key, text: text),
      ChatAssistantItem(:final text) => AssistantBubble(key: key, text: text),
      ChatToolItem() => ChatToolCard(key: key, item: item),
      ChatNoticeItem(:final text) => ChatNoticeRow(
        key: key,
        item: item,
        onOpenModelConfig: text == kMissingCredentialMessage
            ? _openModelConfig
            : null,
      ),
    };
  }

  Widget _buildComposer(AgentChatController controller) {
    final disabledReason = controller.sendDisabledReason;
    final lost = controller.contextLost;
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: ShelfPalette.surface,
        border: Border(top: BorderSide(color: ShelfPalette.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey<String>('agent-chat-input'),
                      controller: _inputController,
                      focusNode: _focusNode,
                      enabled: !lost,
                      minLines: 1,
                      maxLines: 5,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      style: const TextStyle(
                        color: ShelfPalette.text,
                        fontSize: 14,
                        height: 1.5,
                      ),
                      decoration: InputDecoration(
                        hintText: lost
                            ? '上下文已丢失，新建会话后可继续输入'
                            : '描述你想让 Agent 做的事…',
                        hintStyle: const TextStyle(
                          color: ShelfPalette.faint,
                          fontSize: 13.5,
                        ),
                        isDense: true,
                        filled: true,
                        fillColor: ShelfPalette.bgDeep,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 12,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(
                            color: ShelfPalette.line,
                          ),
                        ),
                        disabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(
                            color: ShelfPalette.line,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: ShelfPalette.accent.withValues(alpha: 0.7),
                          ),
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _inputController,
                    builder: (context, value, _) {
                      final canSend =
                          disabledReason == null &&
                          !controller.busy &&
                          value.text.trim().isNotEmpty;
                      return SizedBox(
                        height: 46,
                        child: FilledButton(
                          key: const ValueKey<String>('agent-chat-send'),
                          onPressed: canSend ? _handleSend : null,
                          style: FilledButton.styleFrom(
                            backgroundColor: ShelfPalette.accent,
                            foregroundColor: ShelfPalette.onAccent,
                            disabledBackgroundColor:
                                ShelfPalette.surfaceHighest,
                            disabledForegroundColor: ShelfPalette.faint,
                            minimumSize: const Size(44, 46),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            textStyle: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.send_rounded, size: 16),
                              SizedBox(width: 6),
                              Text('发送'),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
              if (disabledReason != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6, left: 2, right: 2),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        size: 13,
                        color: ShelfPalette.faint,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          disabledReason,
                          key: const ValueKey<String>(
                            'agent-chat-send-disabled-reason',
                          ),
                          style: const TextStyle(
                            color: ShelfPalette.faint,
                            fontSize: 11.5,
                            height: 1.35,
                          ),
                        ),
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

// ---------------------------------------------------------------------------
// 顶栏
// ---------------------------------------------------------------------------

class _AgentChatHeader extends StatelessWidget {
  const _AgentChatHeader({
    required this.controller,
    required this.dense,
    required this.showSessionsButton,
    required this.onBack,
    required this.onSessionsTap,
    required this.onNewSession,
    required this.onModelConfig,
    required this.onStop,
  });

  final AgentChatController controller;
  final bool dense;
  final bool showSessionsButton;
  final VoidCallback? onBack;
  final VoidCallback? onSessionsTap;
  final VoidCallback onNewSession;
  final VoidCallback onModelConfig;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final title = controller.currentSessionTitle;
    final chip = AgentHostStateChip(
      key: const ValueKey<String>('agent-chat-status-chip'),
      state: controller.hostState,
    );
    final backButton = onBack == null
        ? null
        : IconButton(
            key: const ValueKey<String>('agent-chat-back'),
            tooltip: '返回',
            onPressed: onBack,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: const Icon(
              Icons.arrow_back_rounded,
              color: ShelfPalette.muted,
            ),
          );

    final Widget content;
    if (dense) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ?backButton,
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: ShelfPalette.text,
                          fontFamilyFallback: kReaderSerifFallback,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    chip,
                  ],
                ),
              ),
            ],
          ),
          Row(
            children: [
              if (showSessionsButton)
                TextButton.icon(
                  key: const ValueKey<String>('agent-chat-sessions-toggle'),
                  onPressed: onSessionsTap,
                  icon: const Icon(
                    Icons.format_list_bulleted_rounded,
                    size: 17,
                  ),
                  label: const Text('会话列表'),
                  style: TextButton.styleFrom(
                    foregroundColor: ShelfPalette.muted,
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              const Spacer(),
              _HeaderIconButton(
                key: const ValueKey<String>('agent-chat-new-session'),
                tooltip: '新建会话',
                icon: Icons.add_rounded,
                onPressed: controller.busy || controller.runtimeSwapLocked
                    ? null
                    : onNewSession,
              ),
              _HeaderIconButton(
                key: const ValueKey<String>('agent-chat-model-config'),
                tooltip: '模型配置',
                icon: Icons.settings_rounded,
                onPressed: controller.runtimeSwapLocked ? null : onModelConfig,
              ),
              _HeaderIconButton(
                key: const ValueKey<String>('agent-chat-stop'),
                tooltip: '停止并重启',
                icon: Icons.stop_circle_rounded,
                color: ShelfPalette.danger,
                onPressed: controller.canStop ? onStop : null,
              ),
            ],
          ),
        ],
      );
    } else {
      content = Row(
        children: [
          ?backButton,
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: ShelfPalette.text,
                fontFamilyFallback: kReaderSerifFallback,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.4,
              ),
            ),
          ),
          const SizedBox(width: 10),
          chip,
          const Spacer(),
          OutlinedButton.icon(
            key: const ValueKey<String>('agent-chat-new-session'),
            onPressed: controller.busy || controller.runtimeSwapLocked
                ? null
                : onNewSession,
            icon: const Icon(Icons.add_rounded, size: 17),
            label: const Text('新建会话'),
            style: _headerOutlinedStyle(ShelfPalette.accent),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            key: const ValueKey<String>('agent-chat-model-config'),
            onPressed: controller.runtimeSwapLocked ? null : onModelConfig,
            icon: const Icon(Icons.settings_rounded, size: 17),
            label: const Text('模型配置'),
            style: _headerOutlinedStyle(ShelfPalette.accent),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: '停止并重启',
            child: OutlinedButton.icon(
              key: const ValueKey<String>('agent-chat-stop'),
              onPressed: controller.canStop ? onStop : null,
              icon: const Icon(Icons.stop_circle_rounded, size: 17),
              label: const Text('停止并重启'),
              style: OutlinedButton.styleFrom(
                foregroundColor: ShelfPalette.danger,
                disabledForegroundColor: ShelfPalette.faint.withValues(
                  alpha: 0.45,
                ),
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                side: BorderSide(
                  color: ShelfPalette.danger.withValues(alpha: 0.5),
                ),
                textStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Container(
      decoration: const BoxDecoration(
        color: ShelfPalette.bg,
        border: Border(bottom: BorderSide(color: ShelfPalette.line)),
      ),
      padding: EdgeInsets.fromLTRB(
        dense ? 6 : 16,
        dense ? 4 : 10,
        dense ? 6 : 14,
        dense ? 2 : 10,
      ),
      child: content,
    );
  }

  static ButtonStyle _headerOutlinedStyle(Color color) {
    return OutlinedButton.styleFrom(
      foregroundColor: color,
      disabledForegroundColor: ShelfPalette.faint.withValues(alpha: 0.45),
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      side: BorderSide(color: color.withValues(alpha: 0.45)),
      textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
    );
  }
}

class _HeaderIconButton extends StatelessWidget {
  const _HeaderIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.color = ShelfPalette.muted,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      icon: Icon(
        icon,
        color: onPressed == null
            ? ShelfPalette.faint.withValues(alpha: 0.45)
            : color,
      ),
    );
  }
}

class _SidebarHeader extends StatelessWidget {
  const _SidebarHeader({required this.controller, required this.onNewSession});

  final AgentChatController controller;
  final VoidCallback onNewSession;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
      child: Row(
        children: [
          const Text(
            '会话',
            style: TextStyle(
              color: ShelfPalette.text,
              fontFamilyFallback: kReaderSerifFallback,
              fontSize: 16,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(width: 8),
          _CountBadge(count: controller.sessions.length),
          const Spacer(),
          TextButton.icon(
            key: const ValueKey<String>('agent-chat-sidebar-new'),
            onPressed: controller.busy || controller.runtimeSwapLocked
                ? null
                : onNewSession,
            icon: const Icon(Icons.add_rounded, size: 17),
            label: const Text('新建'),
            style: TextButton.styleFrom(
              foregroundColor: ShelfPalette.accent,
              minimumSize: const Size(44, 44),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              textStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Text(
        '$count',
        style: const TextStyle(
          color: ShelfPalette.faint,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          height: 1.3,
        ),
      ),
    );
  }
}

class _LocalOnlyFootnote extends StatelessWidget {
  const _LocalOnlyFootnote();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.fromLTRB(14, 8, 14, 10),
      child: Row(
        children: [
          Icon(Icons.lock_outline_rounded, size: 13, color: ShelfPalette.faint),
          SizedBox(width: 6),
          Expanded(
            child: Text(
              '会话记录仅保存在本机',
              style: TextStyle(
                color: ShelfPalette.faint,
                fontSize: 11.5,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 顶部内联提示条
// ---------------------------------------------------------------------------

class _BannerBar extends StatelessWidget {
  const _BannerBar({
    super.key,
    required this.message,
    required this.color,
    required this.icon,
    required this.textColor,
    required this.closeKey,
    required this.onClose,
  });

  final String message;
  final Color color;
  final IconData icon;
  final Color textColor;
  final Key closeKey;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 2, 0, 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: textColor, fontSize: 12.5, height: 1.4),
              ),
            ),
            IconButton(
              key: closeKey,
              tooltip: '关闭提示',
              onPressed: onClose,
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              icon: Icon(Icons.close_rounded, size: 16, color: color),
            ),
          ],
        ),
      ),
    );
  }
}
