import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../core/services/source_diagnostic_models.dart';
import '../../../../core/services/source_diagnostic_store.dart';
import '../../../../core/services/source_issue_queue.dart';
import '../reader_theme.dart';

/// 「交给 DSH 诊断」入口的界面状态（对应设计稿 idle/sending/queued/claimed/failed/missing）。
enum SourceDiagnosticUiState { idle, sending, queued, claimed, failed, missing }

/// 测试或受控场景可替换的提交动作；默认走 [SourceIssueQueue.submit]。
typedef SourceDiagnosticSubmit =
    Future<PendingSourceIssue> Function(SourceDiagnosticRecord record);

/// 一次「交给 DSH 诊断」提交的状态机：
/// 查询当前上下文最近一条失败类诊断 → 入队 → 提示引导用户手动切换「AI 助手」。
/// 只提交本次记录，不跳转、不自动发起对话、不改写书源。
class SourceDiagnosticController extends ChangeNotifier {
  SourceDiagnosticController({
    required this.diagnosticStore,
    required this.issueQueue,
    required this.stage,
    this.sourceRef,
    this.sourceName,
    this.url,
    this.title,
    this.submitDelay = const Duration(milliseconds: 240),
    this.submitOverride,
  });

  final SourceDiagnosticStore diagnosticStore;
  final SourceIssueQueue issueQueue;

  /// 诊断阶段（`search` / `bookInfo` / `toc` / `content`）。
  final String stage;

  /// 默认提交动作的可见「提交中…」时长；真实入队由队列同步完成。
  final Duration submitDelay;

  /// 可替换提交动作（测试注入挂起/失败用）；返回最终入队的待办条目。
  final SourceDiagnosticSubmit? submitOverride;

  /// 当前上下文的来源键（`BookSource.sourceKey`），用于挑选对应来源的诊断。
  String? sourceRef;

  /// 展示与提交用的书源标题。
  String? sourceName;
  String? title;

  /// 出问题的页面地址；提交前由诊断脱敏器处理。
  String? url;
  SourceDiagnosticUiState? _state;
  String? _submittedDiagnosticId;
  PendingSourceIssue? _lastIssue;
  bool _disposed = false;

  /// 更新当前错误上下文（换源 / 换书）；上下文变化时清空上一次提交反馈。
  void configure({
    String? sourceRef,
    String? sourceName,
    String? url,
    String? title,
  }) {
    if (sourceRef == this.sourceRef &&
        sourceName == this.sourceName &&
        url == this.url &&
        title == this.title) {
      return;
    }
    this.sourceRef = sourceRef;
    this.sourceName = sourceName;
    this.url = url;
    this.title = title;
    _state = null;
    _submittedDiagnosticId = null;
    _lastIssue = null;
  }

  /// 最近一次入队的待办条目（未提交或提交失败时为 null）。
  PendingSourceIssue? get lastIssue => _lastIssue;

  /// 当前上下文最新一条诊断（按阶段与来源键过滤）。
  ///
  /// 只检查最新一条：最新为 success / cancelled 时视为无可诊断记录并返回 null，
  /// 不回退到更早的失败记录；来源键为空时无法确认归属，直接返回 null；
  /// 不按名称猜测。
  SourceDiagnosticRecord? get record {
    final ref = _trimmed(sourceRef);
    if (ref == null) return null;
    final page = diagnosticStore.query(
      stage: stage,
      sourceRef: ref,
      limit: 1,
    );
    if (page.records.isEmpty) return null;
    final latest = page.records.first;
    if (!_matchesContext(latest)) return null;
    if (latest.status == SourceDiagnosticStatus.success ||
        latest.status == SourceDiagnosticStatus.cancelled) {
      return null;
    }
    return latest;
  }

  /// 记录是否属于当前来源与阶段（提交前再次校验，避免上下文变化后误提交）。
  bool _matchesContext(SourceDiagnosticRecord item) {
    final ref = _trimmed(sourceRef);
    if (ref == null) return false;
    final stageNorm = SourceDiagnosticStages.normalize(stage);
    if (SourceDiagnosticStages.normalize(item.stage) != stageNorm) {
      return false;
    }
    return item.sourceRef == ref ||
        item.sourceKey == ref ||
        item.bookSourceUrl == ref;
  }

  bool _queuedInQueue(String diagnosticId) =>
      issueQueue.list().any((issue) => issue.diagnosticId == diagnosticId);

  /// 当前界面状态；无记录为 missing，同一条记录在队列中仍为 pending 时为
  /// queued（按队列实时状态计算），本次提交返回 claimed 时显示已认领。
  SourceDiagnosticUiState get state {
    final current = record;
    if (current == null) return SourceDiagnosticUiState.missing;
    if (_state == SourceDiagnosticUiState.sending) {
      return SourceDiagnosticUiState.sending;
    }
    if (_state == SourceDiagnosticUiState.failed &&
        _submittedDiagnosticId == current.id) {
      return SourceDiagnosticUiState.failed;
    }
    if (_state == SourceDiagnosticUiState.claimed &&
        _submittedDiagnosticId == current.id) {
      return SourceDiagnosticUiState.claimed;
    }
    if (_queuedInQueue(current.id)) {
      return SourceDiagnosticUiState.queued;
    }
    return SourceDiagnosticUiState.idle;
  }

  /// 点击一次「交给 DSH 诊断」：查询记录 → 提交中 → 已排队 / 提交失败。
  Future<void> submit() async {
    if (_disposed || _state == SourceDiagnosticUiState.sending) return;
    final current = record;
    if (current == null) {
      _state = SourceDiagnosticUiState.missing;
      _submittedDiagnosticId = null;
      _notify();
      return;
    }
    final before = state;
    if (before == SourceDiagnosticUiState.queued ||
        before == SourceDiagnosticUiState.sending) {
      return;
    }
    _state = SourceDiagnosticUiState.sending;
    _submittedDiagnosticId = current.id;
    _notify();
    if (submitDelay > Duration.zero) {
      await Future<void>.delayed(submitDelay);
      if (_disposed) return;
    }
    // 提交前校验记录仍属于当前来源与阶段（等待期间可能已切换上下文）。
    if (!_matchesContext(current)) {
      _state = SourceDiagnosticUiState.missing;
      _submittedDiagnosticId = null;
      _notify();
      return;
    }
    try {
      final override = submitOverride;
      final PendingSourceIssue issue;
      if (override != null) {
        issue = await override(current);
      } else {
        issue = issueQueue.submit(
          diagnosticId: current.id,
          sourceRef: current.sourceRef,
          bookSourceUrl: current.bookSourceUrl,
          stage: current.stage,
          url: _sanitizedUrl,
          title: _trimmed(title ?? sourceName),
        );
      }
      if (_disposed) return;
      _lastIssue = issue;
      _state = issue.status == PendingSourceIssueStatus.claimed
          ? SourceDiagnosticUiState.claimed
          : SourceDiagnosticUiState.queued;
      _notify();
    } catch (_) {
      if (_disposed) return;
      _state = SourceDiagnosticUiState.failed;
      _notify();
    }
  }

  static String? _trimmed(String? value) {
    final text = value?.trim();
    return text == null || text.isEmpty ? null : text;
  }

  String? get _sanitizedUrl {
    final raw = _trimmed(url);
    if (raw == null) return null;
    final safe = SourceDiagnosticSanitizer.safeUrl(raw);
    return safe.isEmpty ? null : safe;
  }

  String get _displaySource =>
      _trimmed(sourceName) ?? _trimmed(title) ?? '当前书源';

  String get _stageLabel =>
      switch (SourceDiagnosticStages.normalize(stage)) {
        SourceDiagnosticStages.search => '搜索',
        SourceDiagnosticStages.bookInfo => '详情',
        SourceDiagnosticStages.toc => '目录',
        SourceDiagnosticStages.content => '正文',
        _ => '诊断',
      };

  /// 读屏按钮名称里的上下文（来源与阶段）。
  String get semanticContext => '$_displaySource，$_stageLabel';

  /// 已排队提示的主文案；示例话术见 [examplePrompt]。
  String get queuedMessage => '诊断请求已排队。请返回主导航，切换到「AI 助手」，发送：';

  /// 引导用户手动发送的示例话术（可选中复制）。
  String get examplePrompt => '请诊断「$_displaySource」的$_stageLabel问题。';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 描边诊断按钮外观：与「重试」并排，位于重试之后。
class _DiagnosticButtonFrame extends StatelessWidget {
  const _DiagnosticButtonFrame({
    required this.label,
    required this.icon,
    required this.enabled,
    required this.busy,
    required this.semanticLabel,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final bool enabled;
  final bool busy;
  final String semanticLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final disabled = !enabled || onPressed == null;
    return Semantics(
      button: true,
      enabled: !disabled,
      label: semanticLabel,
      child: ExcludeSemantics(
        child: OutlinedButton(
          onPressed: disabled ? null : onPressed,
          style: OutlinedButton.styleFrom(
            foregroundColor: palette.green,
            disabledForegroundColor: palette.green,
            backgroundColor: Colors.transparent,
            disabledBackgroundColor: palette.greenSoft,
            side: disabled ? BorderSide.none : BorderSide(color: palette.green),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            minimumSize: const Size(154, kModuMinTapTarget),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(busy ? Icons.autorenew_rounded : icon, size: 17),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  softWrap: true,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「交给 DSH 诊断」按钮：默认 / 提交中 / 已排队 / 提交失败 / 无诊断记录。
///
/// 使用方将其与重试按钮并排（[RegionStatus.secondaryAction]），并在下方放
/// [SourceDiagnosticNotice] 显示内联提示。
class SourceDiagnosticButton extends StatelessWidget {
  const SourceDiagnosticButton({super.key, required this.controller});

  final SourceDiagnosticController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final state = controller.state;
      final enabled =
          state == SourceDiagnosticUiState.idle ||
          state == SourceDiagnosticUiState.failed ||
          state == SourceDiagnosticUiState.claimed;
      final (label, icon) = switch (state) {
        SourceDiagnosticUiState.sending => (
          '提交中…',
          Icons.autorenew_rounded,
        ),
        SourceDiagnosticUiState.queued => ('已排队', Icons.schedule_outlined),
        SourceDiagnosticUiState.claimed => (
          '已认领',
          Icons.check_circle_outline_rounded,
        ),
        _ => ('交给 DSH 诊断', Icons.smart_toy_outlined),
      };
      final semanticLabel = switch (state) {
        SourceDiagnosticUiState.sending =>
          '提交中…，${controller.semanticContext}',
        SourceDiagnosticUiState.queued => '已排队，${controller.semanticContext}',
        SourceDiagnosticUiState.claimed =>
          '已认领（可再次提交），${controller.semanticContext}',
        SourceDiagnosticUiState.failed =>
          '交给 DSH 诊断（上次提交失败，可重试），${controller.semanticContext}',
        SourceDiagnosticUiState.missing =>
          '交给 DSH 诊断不可用，没有找到这次失败的诊断记录',
        SourceDiagnosticUiState.idle =>
          '交给 DSH 诊断，${controller.semanticContext}',
      };
      return _DiagnosticButtonFrame(
        label: label,
        icon: icon,
        enabled: enabled,
        busy: state == SourceDiagnosticUiState.sending,
        semanticLabel: semanticLabel,
        onPressed: enabled ? () => unawaited(controller.submit()) : null,
      );
    },
  );
}

/// 只打开书源搜索明细、不提交的入口按钮（搜索失败摘要用）。
class SourceDiagnosticEntryButton extends StatelessWidget {
  const SourceDiagnosticEntryButton({
    super.key,
    required this.onPressed,
    this.semanticLabel = '交给 DSH 诊断，先选择书源',
  });

  final VoidCallback? onPressed;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) => _DiagnosticButtonFrame(
    label: '交给 DSH 诊断',
    icon: Icons.smart_toy_outlined,
    enabled: onPressed != null,
    busy: false,
    semanticLabel: semanticLabel,
    onPressed: onPressed,
  );
}

/// 诊断按钮下方的常驻内联提示：已排队（引导手动切 AI 助手）、提交失败、无记录。
///
/// 文本可选中；不用容易错过的短提示，也不以完成勾暗示已修复。
class SourceDiagnosticNotice extends StatelessWidget {
  const SourceDiagnosticNotice({super.key, required this.controller});

  final SourceDiagnosticController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final state = controller.state;
      final palette = ModuPalette.of(context);
      final Color background;
      final Color foreground;
      final IconData icon;
      final String message;
      Widget? example;
      switch (state) {
        case SourceDiagnosticUiState.queued:
          background = palette.greenSoft;
          foreground = palette.green;
          icon = Icons.smart_toy_outlined;
          message = controller.queuedMessage;
          example = Padding(
            padding: const EdgeInsets.only(top: 3),
            child: SelectableText(
              controller.examplePrompt,
              style: TextStyle(
                color: palette.ink,
                fontSize: 13,
                height: 1.65,
              ),
            ),
          );
        case SourceDiagnosticUiState.failed:
          background = palette.errorInk.withValues(alpha: 0.12);
          foreground = palette.errorInk;
          icon = Icons.info_outline_rounded;
          message = '提交失败，尚未排队。请再点一次「交给 DSH 诊断」。';
        case SourceDiagnosticUiState.claimed:
          background = palette.greenSoft;
          foreground = palette.green;
          icon = Icons.check_circle_outline_rounded;
          message = '诊断请求已被认领。如需再次提交，请再点一次「交给 DSH 诊断」。';
        case SourceDiagnosticUiState.missing:
          background = palette.soft;
          foreground = palette.muted;
          icon = Icons.info_outline_rounded;
          message = '没有找到这次失败的诊断记录。请先重试，复现问题后再提交。';
        case SourceDiagnosticUiState.idle || SourceDiagnosticUiState.sending:
          return const SizedBox.shrink();
      }
      return Semantics(
        container: true,
        liveRegion: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 394),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(icon, size: 18, color: foreground),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          message,
                          style: TextStyle(
                            color: foreground,
                            fontSize: 13,
                            height: 1.65,
                          ),
                        ),
                        ?example,
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
