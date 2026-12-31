/// 书源草案审阅：草案卡片与二次确认对话框（覆盖 / 取消草案 / 轮换令牌）。
library;

import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../core/legado_core.dart';
import '../../../services/agent/source_draft_diff.dart';
import '../../../services/agent/source_draft_models.dart';
import '../application/agent_integration_controller.dart';
import 'reader_theme.dart';
import 'source_log_sheet.dart';

/// 覆盖已有书源的确认对话框；返回 true 表示用户选择覆盖保存。
Future<bool> showOverwriteSourceDialog(
  BuildContext context, {
  required String name,
  required String url,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('覆盖确认'),
      content: Text('已存在同名书源 $name（$url），确认后将覆盖当前版本'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('覆盖保存'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// 取消（丢弃）草案的确认对话框；返回 true 表示确认取消。
Future<bool> showCancelDraftDialog(
  BuildContext context, {
  required SourceDraft draft,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('取消草案？'),
      content: const Text('该草案将被丢弃；它尚未执行，取消不会影响书源库。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('保留草案'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          style: TextButton.styleFrom(foregroundColor: ShelfPalette.danger),
          child: const Text('取消草案'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// 删除草案的确认对话框；返回 true 表示确认删除。
Future<bool> showConfirmDeleteSourceDialog(
  BuildContext context, {
  required String name,
  required String url,
}) async {
  final trimmedName = name.trim();
  final target = trimmedName.isEmpty ? url : '$trimmedName（$url）';
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('删除确认'),
      content: Text('将删除书源 $target，确认后不可恢复。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('确认删除'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// 轮换令牌的二次确认对话框；返回 true 表示确认轮换。
Future<bool> showRotateTokenDialog(
  BuildContext context, {
  required String label,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('轮换 $label？'),
      content: const Text('轮换后旧令牌立即失效，需要同步更新 Agent 配置中的令牌。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('轮换'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// 草案状态徽章文案与配色。
String draftStatusLabel(DraftStatus status) => switch (status) {
  DraftStatus.unverified => '待调试',
  DraftStatus.verified => '已验证',
  DraftStatus.failed => '验证失败',
  DraftStatus.stale => '需重新调试',
  DraftStatus.applied => '已保存',
};

String draftOperationLabel(DraftOperation operation) => switch (operation) {
  DraftOperation.upsert => '新增/更新',
  DraftOperation.delete => '删除',
};

/// 单张草案卡片：元信息、验证摘要、候选 JSON 与操作按钮。
class DraftCard extends StatefulWidget {
  const DraftCard({
    super.key,
    required this.controller,
    required this.draft,
    required this.onConfirm,
    required this.onVerify,
    required this.onCancel,
    this.log,
  });

  final AgentIntegrationController controller;
  final SourceDraft draft;
  final VoidCallback onConfirm;
  final VoidCallback onVerify;
  final VoidCallback onCancel;

  /// 当前草案专属的操作日志；为空时不显示日志入口（如单卡复用场景）。
  final SourceOperationLog? log;

  @override
  State<DraftCard> createState() => _DraftCardState();
}

class _DraftCardState extends State<DraftCard> {
  bool _expanded = false;

  /// 字段级差异（相对正式库基底）的异步加载结果。
  Future<List<DraftFieldChange>>? _fieldChanges;

  @override
  void initState() {
    super.initState();
    _fieldChanges = _loadFieldChanges();
  }

  @override
  void didUpdateWidget(covariant DraftCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.draft;
    final current = widget.draft;
    if (previous.id != current.id ||
        previous.revision != current.revision ||
        previous.bookSourceUrl != current.bookSourceUrl ||
        previous.operation != current.operation ||
        oldWidget.controller != widget.controller) {
      _fieldChanges = _loadFieldChanges();
    }
  }

  /// 读取正式库基底并计算候选的字段差异；不阻塞卡片渲染。
  Future<List<DraftFieldChange>> _loadFieldChanges() async {
    final draft = widget.draft;
    final candidate = draft.candidate;
    if (draft.operation == DraftOperation.delete || candidate == null) {
      return const <DraftFieldChange>[];
    }
    BookSource? baseline;
    try {
      baseline = await widget.controller.repository.getByUrl(
        draft.bookSourceUrl,
      );
    } catch (_) {
      // 读取失败时按新建书源处理：候选字段全部记为新增，仍不阻塞卡片。
      baseline = null;
    }
    return diffSourceFields(baseline, candidate);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final draft = widget.draft;
    final applied = draft.applied || draft.status == DraftStatus.applied;
    final disabledReason = controller.confirmDisabledReason(draft);
    final confirmEnabled = controller.isConfirmEnabled(draft) && !controller.busy;
    final canExpand =
        draft.operation == DraftOperation.upsert && draft.candidate != null;
    // 未验证显示 [调试]；失败/过期显示 [重新调试]；已保存不显示调试入口。
    final verifyLabel = switch (draft.status) {
      DraftStatus.unverified => '调试',
      DraftStatus.failed || DraftStatus.stale => '重新调试',
      _ => null,
    };

    return Container(
      key: ValueKey<String>('draft-card-${draft.id}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '书源草案 v${draft.revision}',
                style: const TextStyle(
                  color: ShelfPalette.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              _Pill(
                label: draftOperationLabel(draft.operation),
                color: draft.operation == DraftOperation.delete
                    ? ShelfPalette.danger
                    : ShelfPalette.celadon,
              ),
              _Pill(
                label: draftStatusLabel(draft.status),
                color: switch (draft.status) {
                  DraftStatus.verified => ShelfPalette.celadon,
                  DraftStatus.applied => ShelfPalette.accent,
                  DraftStatus.failed => ShelfPalette.danger,
                  DraftStatus.stale => ShelfPalette.accent,
                  DraftStatus.unverified => ShelfPalette.muted,
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            draft.name.isEmpty ? '（未命名书源）' : draft.name,
            style: const TextStyle(
              color: ShelfPalette.text,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          SelectableText(
            draft.bookSourceUrl,
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 10),
          _VerificationSummary(verification: draft.verification),
          if (draft.lastError != null && draft.lastError!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              draft.lastError!.trim(),
              style: const TextStyle(
                color: ShelfPalette.danger,
                fontSize: 12,
                height: 1.5,
              ),
            ),
          ],
          if (canExpand) ...[
            const SizedBox(height: 10),
            _DraftFieldDiffSection(changes: _fieldChanges),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(44, 44),
                ),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? '收起候选 JSON' : '展开候选 JSON'),
              ),
            ),
            if (_expanded)
              Container(
                constraints: const BoxConstraints(maxHeight: 260),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: ShelfPalette.bgDeep,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: ShelfPalette.line),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _prettyJson(draft.candidate!),
                    style: const TextStyle(
                      color: ShelfPalette.text,
                      fontSize: 11.5,
                      height: 1.45,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!applied)
                TextButton(
                  onPressed: controller.busy ? null : widget.onCancel,
                  style: TextButton.styleFrom(
                    foregroundColor: ShelfPalette.danger,
                    minimumSize: const Size(44, 44),
                  ),
                  child: const Text('取消草案'),
                ),
              if (!applied && verifyLabel != null)
                OutlinedButton(
                  onPressed: controller.busy ? null : widget.onVerify,
                  child: Text(verifyLabel),
                ),
              // 日志入口紧邻验证/重新调试控件；无验证记录时也能安全查看。
              if (widget.log != null) SourceLogButton(log: widget.log!),
              if (!applied)
                FilledButton(
                  onPressed: confirmEnabled ? widget.onConfirm : null,
                  child: const Text('确认保存'),
                ),
            ],
          ),
          if (!applied && disabledReason != null) ...[
            const SizedBox(height: 8),
            Text(
              disabledReason,
              style: const TextStyle(
                color: ShelfPalette.faint,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _prettyJson(BookSource source) {
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(source.toJson());
  }
}

/// 字段变更区块：摘要行 + 每字段一行（新增 / 修改 / 删除）。
///
/// 基底相比候选的差异在 [DraftCard] 的 State 内异步读取；未完成时只显示占位，
/// 不阻塞卡片的其它按钮。
class _DraftFieldDiffSection extends StatelessWidget {
  const _DraftFieldDiffSection({required this.changes});

  final Future<List<DraftFieldChange>>? changes;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<DraftFieldChange>>(
      future: changes,
      builder: (context, snapshot) {
        final list = snapshot.data;
        final added =
            list
                ?.where(
                  (change) => change.kind == DraftFieldChangeKind.added,
                )
                .length ??
            0;
        final modified =
            list
                ?.where(
                  (change) => change.kind == DraftFieldChangeKind.modified,
                )
                .length ??
            0;
        final removed =
            list
                ?.where(
                  (change) => change.kind == DraftFieldChangeKind.removed,
                )
                .length ??
            0;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '字段变更',
              style: TextStyle(
                color: ShelfPalette.muted,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            if (snapshot.hasError)
              const Text(
                '字段变更读取失败',
                style: TextStyle(color: ShelfPalette.faint, fontSize: 11.5),
              )
            else if (list == null)
              const Text(
                '正在读取正式库基底…',
                style: TextStyle(color: ShelfPalette.faint, fontSize: 11.5),
              )
            else if (list.isEmpty)
              const Text(
                '与正式库一致（无字段变更）',
                style: TextStyle(color: ShelfPalette.faint, fontSize: 11.5),
              )
            else ...[
              Text(
                '新增 $added / 修改 $modified / 删除 $removed',
                style: const TextStyle(
                  color: ShelfPalette.faint,
                  fontSize: 11.5,
                ),
              ),
              for (final change in list) _DraftFieldChangeRow(change: change),
            ],
          ],
        );
      },
    );
  }
}

/// 单条字段变更：`＋` 新增 / `～ 旧 → 新` 修改 / `－` 删除。
class _DraftFieldChangeRow extends StatelessWidget {
  const _DraftFieldChangeRow({required this.change});

  final DraftFieldChange change;

  @override
  Widget build(BuildContext context) {
    final prefix = switch (change.kind) {
      DraftFieldChangeKind.added => '＋',
      DraftFieldChangeKind.modified => '～',
      DraftFieldChangeKind.removed => '－',
    };
    final color = switch (change.kind) {
      DraftFieldChangeKind.added => ShelfPalette.celadon,
      DraftFieldChangeKind.modified => ShelfPalette.accent,
      DraftFieldChangeKind.removed => ShelfPalette.danger,
    };
    final detail = switch (change.kind) {
      DraftFieldChangeKind.added => change.after ?? '',
      DraftFieldChangeKind.modified =>
        '${change.before ?? ''} → ${change.after ?? ''}',
      DraftFieldChangeKind.removed => change.before ?? '',
    };
    return Padding(
      key: ValueKey<String>('draft-field-change-${change.field}'),
      padding: const EdgeInsets.only(top: 4),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$prefix ${change.field}',
              style: TextStyle(color: color, fontWeight: FontWeight.w700),
            ),
            if (detail.isNotEmpty)
              TextSpan(
                text: '：$detail',
                style: const TextStyle(color: ShelfPalette.muted),
              ),
          ],
        ),
        style: const TextStyle(
          color: ShelfPalette.text,
          fontSize: 12,
          height: 1.5,
          fontFamily: 'monospace',
        ),
      ),
    );
  }
}

class _VerificationSummary extends StatelessWidget {
  const _VerificationSummary({required this.verification});

  final CandidateVerification? verification;

  @override
  Widget build(BuildContext context) {
    final verification = this.verification;
    if (verification == null) {
      return const Text(
        '尚未验证',
        style: TextStyle(color: ShelfPalette.faint, fontSize: 12),
      );
    }
    final checkedAt = verification.checkedAt.toLocal();
    final stamp =
        '${checkedAt.hour.toString().padLeft(2, '0')}:${checkedAt.minute.toString().padLeft(2, '0')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 4,
          children: [
            for (final stage in verification.stages)
              Text(
                '${stage.ok ? '✓' : '✗'} ${stage.stage}',
                style: TextStyle(
                  color: stage.ok ? ShelfPalette.celadon : ShelfPalette.danger,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '验证于 $stamp',
          style: const TextStyle(color: ShelfPalette.faint, fontSize: 11.5),
        ),
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        // 实色底 + 前景色文字：小字对比度 ≥4.5:1（celadon/danger/accent/muted 在 bgDeep 上均 ≥4.8:1），
        // 避免半透明叠底导致对比度不稳。
        color: ShelfPalette.bgDeep,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700),
      ),
    );
  }
}
