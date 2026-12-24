/// 模型配置对话框：两级页面。
///
/// - 列表页：当前使用模型、其他模型、添加 / 编辑 / 删除 / 设为当前；
/// - 编辑页：provider / model / Base URL / 代理 / reasoning / maxTokens / API Key。
///
/// 安全约定：
/// - 已保存的 API Key 永远不回显（只显示“已保存（不显示）”或“未填写”）；
/// - 清除 API Key 需要二次确认；
/// - 模型配置档案只保存模型参数，API Key 仍存放在独立的凭据库中；
/// - 保存成功由父层负责提示（若注入了 `onModelConfigSaved` 重启宿主，父层文案
///   为“已保存，正在重启内嵌 Agent…”）。
library;

import 'dart:async' show unawaited;

import 'package:material_ui/material_ui.dart';

import '../../application/agent_chat_controller.dart';
import '../../../../services/agent_host/agent_host_errors.dart';
import '../../../../services/agent_host/agent_model_config.dart';
import '../reader_theme.dart';

/// 打开模型配置对话框；保存成功返回 `true`，取消/关闭返回 `false`/`null`。
///
/// [androidEmbedded] 为 Android 单 APK 本机内嵌模式：仅支持默认
/// `DEEPSEEK_API_KEY`，仍需联网调用模型，配置保留在 App 内。
Future<bool?> showModelConfigDialog(
  BuildContext context, {
  required AgentChatController controller,
  bool androidEmbedded = false,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
      return Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 700),
          child: ModelConfigDialog(
            controller: controller,
            androidEmbedded: androidEmbedded,
          ),
        ),
      );
    },
  );
}

/// reasoningEffort 下拉项（值, 文案）；空字符串代表“不设置”。
const List<(String, String)> _reasoningOptions = <(String, String)>[
  ('', '不设置'),
  ('off', '关闭 (off)'),
  ('low', '低 (low)'),
  ('high', '高 (high)'),
  ('max', '最高 (max)'),
];

class ModelConfigDialog extends StatefulWidget {
  const ModelConfigDialog({
    super.key,
    required this.controller,
    this.androidEmbedded = false,
  });

  final AgentChatController controller;

  /// 是否为 Android 单 APK 本机内嵌模式（展示本机模式说明）。
  final bool androidEmbedded;

  @override
  State<ModelConfigDialog> createState() => _ModelConfigDialogState();
}

class _ModelConfigDialogState extends State<ModelConfigDialog> {
  final GlobalKey<_ProfileEditorState> _editorKey =
      GlobalKey<_ProfileEditorState>();

  List<AgentModelProfile> _profiles = const <AgentModelProfile>[];
  Map<String, Object?> _extra = const <String, Object?>{};
  String _activeId = AgentHostConfig.defaultProfileId;
  bool _loading = true;
  bool _mutating = false;
  bool _changed = false;
  String? _errorText;
  String? _loadError;

  /// 下一个可用档案序号（持久化在 config.extra）：确保删除档案后不再复用其
  /// id，避免新档案继承已删除档案保留的 API Key。
  int _profileSequence = 1;

  /// 正在编辑的档案 id；null 表示新增；`_editing` 为 false 时展示列表页。
  bool _editing = false;
  String? _editingProfileId;
  String? _pendingNewProfileId;
  AgentModelConfig? _editingInitial;
  bool _forcedDefaultCredential = false;

  static const String _profileSequenceExtraKey = 'profileIdSequence';

  int _computeInitialProfileSequence(
    List<AgentModelProfile> profiles,
    Map<String, Object?> extra,
  ) {
    var sequence = 1;
    final stored = extra[_profileSequenceExtraKey];
    if (stored is int && stored > sequence) sequence = stored;
    final pattern = RegExp(r'^profile-(\d+)$');
    for (final profile in profiles) {
      final match = pattern.firstMatch(profile.id);
      if (match == null) continue;
      final index = int.tryParse(match.group(1)!) ?? 0;
      if (index >= sequence) sequence = index + 1;
    }
    return sequence;
  }

  String _allocateProfileId() {
    final existing = _profiles.map((profile) => profile.id).toSet();
    var index = _profileSequence;
    while (existing.contains('profile-$index')) {
      index++;
    }
    _profileSequence = index + 1;
    _extra = <String, Object?>{
      ..._extra,
      _profileSequenceExtraKey: _profileSequence,
    };
    return 'profile-$index';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final config = await widget.controller.loadHostConfigStrict();
      if (!mounted) return;
      setState(() {
        _loadError = null;
        _profiles = List<AgentModelProfile>.unmodifiable(config.modelProfiles);
        _activeId = config.activeId;
        _extra = config.extra;
        _profileSequence = _computeInitialProfileSequence(
          config.modelProfiles,
          config.extra,
        );
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      final reason = error is AgentHostException
          ? modelConfigErrorText(error)
          : '$error';
      setState(() {
        _loading = false;
        _loadError = '读取模型配置失败：$reason';
        // 不回退默认值、不进入编辑/保存：避免把默认配置或旧凭据写回、覆盖原数据。
        _profiles = const <AgentModelProfile>[];
        _activeId = AgentHostConfig.defaultProfileId;
        _extra = const <String, Object?>{};
        _profileSequence = 1;
        _editing = false;
        _editingProfileId = null;
        _pendingNewProfileId = null;
        _editingInitial = null;
        _forcedDefaultCredential = false;
        _errorText = null;
      });
    }
  }

  Future<void> _retryLoad() async {
    if (_mutating || _loading) return;
    setState(() {
      _loading = true;
      _loadError = null;
      _errorText = null;
    });
    await _load();
  }

  AgentModelProfile get _activeProfile {
    for (final profile in _profiles) {
      if (profile.id == _activeId) return profile;
    }
    return _profiles.first;
  }

  AgentHostConfig _buildConfig({
    required List<AgentModelProfile> profiles,
    required String activeId,
  }) {
    return AgentHostConfig(
      modelProfiles: List<AgentModelProfile>.unmodifiable(profiles),
      activeId: activeId,
      extra: _extra,
    );
  }

  /// 仅 Android 本机内嵌模式：当前使用配置为非默认凭据引用时给出恢复入口。
  bool get _showRecoveryBanner =>
      widget.androidEmbedded &&
      !_editing &&
      _profiles.isNotEmpty &&
      _activeProfile.model.credentialRef !=
          AgentModelConfig.defaultCredentialRef;

  void _openAddEditor() {
    if (_mutating || _loadError != null) return;
    final nextId = _allocateProfileId();
    setState(() {
      _editing = true;
      _editingProfileId = null;
      _pendingNewProfileId = nextId;
      _editingInitial = null;
      _forcedDefaultCredential = false;
      _errorText = null;
    });
  }

  void _openEditProfile(AgentModelProfile profile) {
    if (_mutating || _loadError != null) return;
    setState(() {
      _editing = true;
      _editingProfileId = profile.id;
      _pendingNewProfileId = null;
      _editingInitial = profile.model;
      _forcedDefaultCredential = false;
      _errorText = null;
    });
  }

  Future<void> _recoverActiveDefaultCredential() async {
    if (_mutating || _profiles.isEmpty) return;
    final active = _activeProfile;
    _openEditProfile(active);
    if (!mounted) return;
    setState(() => _forcedDefaultCredential = true);
  }

  Future<void> _closeEditor() async {
    if (_mutating) return;
    setState(() {
      _editing = false;
      _editingProfileId = null;
      _pendingNewProfileId = null;
      _editingInitial = null;
      _forcedDefaultCredential = false;
      _errorText = null;
    });
  }

  /// Android 本机内嵌模式仅支持默认凭据引用；用于切换/删除 active 前的显式拒绝。
  String? _androidCredentialBlocked(AgentModelConfig model) {
    if (!widget.androidEmbedded ||
        model.credentialRef == AgentModelConfig.defaultCredentialRef) {
      return null;
    }
    return '当前安卓内嵌运行时只支持默认 DEEPSEEK_API_KEY，请先编辑该模型改用默认凭据后再设为当前';
  }

  Future<void> _setActive(String id) async {
    if (_mutating || _loadError != null || id == _activeId) return;
    for (final profile in _profiles) {
      if (profile.id != id) continue;
      final blocked = _androidCredentialBlocked(profile.model);
      if (blocked != null) {
        setState(() => _errorText = blocked);
        return;
      }
      break;
    }
    setState(() {
      _mutating = true;
      _errorText = null;
    });
    try {
      final error = await widget.controller.applyHostConfig(
        _buildConfig(profiles: _profiles, activeId: id),
      );
      if (!mounted) return;
      setState(() {
        _mutating = false;
        if (error != null) {
          _errorText = error;
        } else {
          _activeId = id;
          _changed = true;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _mutating = false;
        _errorText = '保存失败：$error';
      });
    }
  }

  Future<void> _deleteProfile(AgentModelProfile profile) async {
    if (_mutating || _loadError != null) return;
    if (_profiles.length <= 1) {
      setState(() => _errorText = '至少保留一个模型配置');
      return;
    }
    final remaining = _profiles
        .where((item) => item.id != profile.id)
        .toList(growable: false);
    if (profile.id == _activeId) {
      final blocked = _androidCredentialBlocked(remaining.first.model);
      if (blocked != null) {
        setState(() => _errorText = blocked);
        return;
      }
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: ShelfPalette.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: const Text(
            '删除模型配置？',
            style: TextStyle(
              color: ShelfPalette.text,
              fontFamilyFallback: kReaderSerifFallback,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          content: Text(
            '将删除「${profile.displayName}」；不会删除已保存的 API Key。',
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey<String>('model-config-delete-cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              style: TextButton.styleFrom(
                foregroundColor: ShelfPalette.muted,
                minimumSize: const Size(44, 44),
              ),
              child: const Text('取消'),
            ),
            TextButton(
              key: const ValueKey<String>('model-config-delete-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(
                foregroundColor: ShelfPalette.danger,
                minimumSize: const Size(44, 44),
              ),
              child: const Text('删除'),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;
    var nextActiveId = _activeId;
    if (profile.id == _activeId) {
      nextActiveId = remaining.first.id;
    }
    setState(() {
      _mutating = true;
      _errorText = null;
    });
    try {
      final error = await widget.controller.applyHostConfig(
        _buildConfig(profiles: remaining, activeId: nextActiveId),
      );
      if (!mounted) return;
      setState(() {
        _mutating = false;
        if (error != null) {
          _errorText = error;
        } else {
          _profiles = List<AgentModelProfile>.unmodifiable(remaining);
          _activeId = nextActiveId;
          _changed = true;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _mutating = false;
        _errorText = '保存失败：$error';
      });
    }
  }

  Future<String?> _saveEditor(
    AgentModelConfig config,
    String? newApiKey,
  ) async {
    if (_mutating) return '正在保存，请稍候';
    if (_loadError != null) return '读取模型配置失败，请先重试读取后再保存';
    final editingId = _editingProfileId;
    if (editingId != null && editingId == _activeId) {
      final blocked = _androidCredentialBlocked(config);
      if (blocked != null) return blocked;
    }
    final targetProfileId =
        editingId ?? _pendingNewProfileId ?? _allocateProfileId();
    final List<AgentModelProfile> nextProfiles;
    if (editingId == null) {
      nextProfiles = <AgentModelProfile>[
        ..._profiles,
        AgentModelProfile(id: targetProfileId, model: config),
      ];
    } else {
      nextProfiles = <AgentModelProfile>[
        for (final profile in _profiles)
          if (profile.id == editingId)
            AgentModelProfile(id: profile.id, name: profile.name, model: config)
          else
            profile,
      ];
    }
    final nextConfig = _buildConfig(
      profiles: nextProfiles,
      activeId: _activeId,
    );
    final targetStorageRef = effectiveCredentialStorageRef(
      profileId: targetProfileId,
      credentialRef: config.credentialRef,
    );
    setState(() {
      _mutating = true;
      _errorText = null;
    });
    try {
      final error = await widget.controller.applyHostConfig(
        nextConfig,
        newApiKey: newApiKey,
        apiKeyCredentialRef: targetStorageRef,
        editedProfileId: targetProfileId,
      );
      if (!mounted) return error;
      setState(() => _mutating = false);
      if (error != null) return error;
      _changed = true;
      Navigator.of(context).pop(true);
      return null;
    } catch (error) {
      if (mounted) {
        setState(() => _mutating = false);
      }
      return '保存失败：$error';
    }
  }

  void _onKeyCleared() {
    _changed = true;
  }

  @override
  Widget build(BuildContext context) {
    final titleText = _editing
        ? (_editingProfileId == null ? '添加模型' : '编辑模型')
        : '模型配置';

    final title = Row(
      children: [
        if (_editing)
          IconButton(
            key: const ValueKey<String>('model-config-back'),
            tooltip: '返回模型列表',
            onPressed: _mutating ? null : () => unawaited(_closeEditor()),
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: const Icon(
              Icons.arrow_back_rounded,
              color: ShelfPalette.muted,
            ),
          )
        else
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: ShelfPalette.accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: ShelfPalette.accent.withValues(alpha: 0.28),
              ),
            ),
            child: const Icon(
              Icons.tune_rounded,
              size: 18,
              color: ShelfPalette.accent,
            ),
          ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            titleText,
            style: const TextStyle(
              color: ShelfPalette.text,
              fontFamilyFallback: kReaderSerifFallback,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
            ),
          ),
        ),
        IconButton(
          key: const ValueKey<String>('model-config-close'),
          tooltip: '关闭',
          onPressed: _mutating
              ? null
              : () => Navigator.of(context).pop(_changed),
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          icon: const Icon(Icons.close_rounded, color: ShelfPalette.muted),
        ),
      ],
    );

    final Widget body;
    if (_loading) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: ShelfPalette.accent,
              ),
            ),
            SizedBox(height: 12),
            Text(
              '正在读取模型配置…',
              style: TextStyle(color: ShelfPalette.muted, fontSize: 13),
            ),
          ],
        ),
      );
    } else if (_loadError != null) {
      body = _buildLoadFailure();
    } else if (_editing) {
      body = _ProfileEditor(
        key: _editorKey,
        controller: widget.controller,
        androidEmbedded: widget.androidEmbedded,
        profileId:
            _editingProfileId ??
            _pendingNewProfileId ??
            AgentHostConfig.defaultProfileId,
        initialConfig: _editingInitial ?? const AgentModelConfig(),
        forceDefaultCredential: _forcedDefaultCredential,
        busy: _mutating,
        onCancel: _closeEditor,
        onSave: _saveEditor,
        onCleared: _onKeyCleared,
      );
    } else {
      body = _buildProfileList();
    }

    final Widget footer;
    if (_loadError != null && !_loading) {
      footer = const SizedBox.shrink();
    } else if (_editing) {
      footer = Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        child: Row(
          children: [
            const Expanded(
              child: Text(
                'API Key 以明文保存在本机应用数据目录，请勿共享该目录。',
                style: TextStyle(color: ShelfPalette.faint, fontSize: 11.5),
              ),
            ),
            TextButton(
              key: const ValueKey<String>('model-config-cancel'),
              onPressed: _mutating ? null : () => unawaited(_closeEditor()),
              style: TextButton.styleFrom(
                foregroundColor: ShelfPalette.muted,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('取消'),
            ),
            const SizedBox(width: 4),
            FilledButton(
              key: const ValueKey<String>('model-config-save'),
              onPressed: (_loading || _mutating)
                  ? null
                  : () => unawaited(_editorKey.currentState?.save()),
              style: FilledButton.styleFrom(
                backgroundColor: ShelfPalette.accent,
                foregroundColor: ShelfPalette.onAccent,
                disabledBackgroundColor: ShelfPalette.surfaceHighest,
                disabledForegroundColor: ShelfPalette.faint,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
              child: _mutating
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: ShelfPalette.onAccent,
                      ),
                    )
                  : const Text('保存'),
            ),
          ],
        ),
      );
    } else {
      footer = Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        child: Row(
          children: [
            const Expanded(
              child: Text(
                'API Key 以明文保存在本机应用数据目录，请勿共享该目录。',
                style: TextStyle(color: ShelfPalette.faint, fontSize: 11.5),
              ),
            ),
            TextButton(
              key: const ValueKey<String>('model-config-cancel'),
              onPressed: _mutating
                  ? null
                  : () => Navigator.of(context).pop(_changed),
              style: TextButton.styleFrom(
                foregroundColor: ShelfPalette.muted,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('取消'),
            ),
            const SizedBox(width: 4),
            FilledButton(
              key: const ValueKey<String>('model-config-done'),
              onPressed: _loading || _mutating
                  ? null
                  : () => Navigator.of(context).pop(_changed),
              style: FilledButton.styleFrom(
                backgroundColor: ShelfPalette.accent,
                foregroundColor: ShelfPalette.onAccent,
                disabledBackgroundColor: ShelfPalette.surfaceHighest,
                disabledForegroundColor: ShelfPalette.faint,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
              child: const Text('完成'),
            ),
          ],
        ),
      );
    }

    // 保存中拦截返回键与遮罩点击：避免用户以为已取消但保存其实已落盘。
    return PopScope(
      canPop: !_mutating,
      child: Material(
        key: const ValueKey<String>('model-config-dialog'),
        color: ShelfPalette.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: ShelfPalette.line),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 6, 10),
              child: title,
            ),
            const Divider(height: 1, thickness: 1, color: ShelfPalette.line),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: body,
              ),
            ),
            const Divider(height: 1, thickness: 1, color: ShelfPalette.line),
            footer,
          ],
        ),
      ),
    );
  }

  Widget _buildLoadFailure() {
    return Column(
      key: const ValueKey<String>('model-config-load-failure'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: ShelfPalette.danger.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: ShelfPalette.danger.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.error_outline_rounded,
                  size: 15,
                  color: ShelfPalette.danger,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _loadError!,
                  key: const ValueKey<String>('model-config-load-error'),
                  style: const TextStyle(
                    color: ShelfPalette.danger,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          '为避免把默认值误写回、错误绑定旧凭据或清除原有 API Key，当前已暂停编辑与保存，不会修改任何配置或凭据。',
          style: TextStyle(
            color: ShelfPalette.muted,
            fontSize: 12.5,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          '请点击“重试”重新读取；如需退出，可点击“关闭”，原配置与已保存的 API Key 保持不变。',
          style: TextStyle(
            color: ShelfPalette.faint,
            fontSize: 11.5,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              key: const ValueKey<String>('model-config-load-close'),
              onPressed: _mutating
                  ? null
                  : () => Navigator.of(context).pop(_changed),
              style: TextButton.styleFrom(
                foregroundColor: ShelfPalette.muted,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              child: const Text('关闭'),
            ),
            const SizedBox(width: 4),
            FilledButton(
              key: const ValueKey<String>('model-config-load-retry'),
              onPressed: _mutating ? null : () => unawaited(_retryLoad()),
              style: FilledButton.styleFrom(
                backgroundColor: ShelfPalette.accent,
                foregroundColor: ShelfPalette.onAccent,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildProfileList() {
    final active = _activeProfile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.androidEmbedded) ...[
          _AndroidNote(),
          const SizedBox(height: 10),
          if (_showRecoveryBanner) ...[
            _RecoveryBanner(
              onPressed: _mutating
                  ? null
                  : () => unawaited(_recoverActiveDefaultCredential()),
            ),
            const SizedBox(height: 10),
          ],
        ],
        Container(
          key: const ValueKey<String>('model-config-current-summary'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: ShelfPalette.accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: ShelfPalette.accent.withValues(alpha: 0.26),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '当前使用',
                style: TextStyle(
                  color: ShelfPalette.muted,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                active.displayName,
                key: const ValueKey<String>('model-config-current-model'),
                style: const TextStyle(
                  color: ShelfPalette.text,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${active.model.provider} / ${active.model.model}',
                style: const TextStyle(
                  color: ShelfPalette.muted,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const ValueKey<String>('model-config-add-profile'),
                onPressed: _mutating ? null : _openAddEditor,
                icon: const Icon(Icons.add_rounded, size: 17),
                label: const Text('添加模型'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: ShelfPalette.accent,
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  side: BorderSide(
                    color: ShelfPalette.accent.withValues(alpha: 0.5),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        const _FieldLabel('模型列表'),
        for (final profile in _profiles) ...[
          _ProfileCard(
            profile: profile,
            isActive: profile.id == _activeId,
            enabled: !_mutating,
            onSetActive: () => unawaited(_setActive(profile.id)),
            onEdit: () => _openEditProfile(profile),
            onDelete: () => unawaited(_deleteProfile(profile)),
          ),
          const SizedBox(height: 8),
        ],
        if (_errorText != null) ...[
          const SizedBox(height: 2),
          Container(
            key: const ValueKey<String>('model-config-error'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: ShelfPalette.danger.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: ShelfPalette.danger.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.error_outline_rounded,
                    size: 15,
                    color: ShelfPalette.danger,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _errorText!,
                    style: const TextStyle(
                      color: ShelfPalette.danger,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.profile,
    required this.isActive,
    required this.enabled,
    required this.onSetActive,
    required this.onEdit,
    required this.onDelete,
  });

  final AgentModelProfile profile;
  final bool isActive;
  final bool enabled;
  final VoidCallback onSetActive;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: ValueKey<String>('model-config-profile-${profile.id}'),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
      decoration: BoxDecoration(
        color: ShelfPalette.bgDeep,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isActive
              ? ShelfPalette.accent.withValues(alpha: 0.5)
              : ShelfPalette.line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  profile.displayName,
                  style: const TextStyle(
                    color: ShelfPalette.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                  ),
                ),
              ),
              if (isActive)
                Container(
                  key: ValueKey<String>(
                    'model-config-active-badge-${profile.id}',
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: ShelfPalette.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    '当前使用',
                    style: TextStyle(
                      color: ShelfPalette.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '${profile.model.provider} / ${profile.model.model}',
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12,
              height: 1.4,
            ),
          ),
          Wrap(
            spacing: 2,
            runSpacing: 0,
            children: [
              if (!isActive)
                TextButton(
                  key: ValueKey<String>(
                    'model-config-set-active-${profile.id}',
                  ),
                  onPressed: enabled ? onSetActive : null,
                  style: TextButton.styleFrom(
                    foregroundColor: ShelfPalette.accent,
                    minimumSize: const Size(44, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: const Text('设为当前'),
                ),
              TextButton(
                key: ValueKey<String>('model-config-edit-${profile.id}'),
                onPressed: enabled ? onEdit : null,
                style: TextButton.styleFrom(
                  foregroundColor: ShelfPalette.text,
                  minimumSize: const Size(44, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('编辑'),
              ),
              TextButton(
                key: ValueKey<String>('model-config-delete-${profile.id}'),
                onPressed: enabled ? onDelete : null,
                style: TextButton.styleFrom(
                  foregroundColor: ShelfPalette.danger,
                  minimumSize: const Size(44, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('删除'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AndroidNote extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey<String>('model-config-android-note'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: ShelfPalette.accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ShelfPalette.accent.withValues(alpha: 0.30)),
      ),
      child: const Text(
        'Android 本机内嵌模式仅支持默认 DEEPSEEK_API_KEY 凭据；仍需联网调用模型。API Key 与模型配置保留在 App 内。',
        style: TextStyle(
          color: ShelfPalette.text,
          fontSize: 11.5,
          height: 1.45,
        ),
      ),
    );
  }
}

class _RecoveryBanner extends StatelessWidget {
  const _RecoveryBanner({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey<String>('model-config-credential-recovery'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
      decoration: BoxDecoration(
        color: ShelfPalette.danger.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ShelfPalette.danger.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '当前保存的模型配置使用了非默认凭据设置，Android 本机内嵌模式无法启动。可恢复为默认 DEEPSEEK_API_KEY；已保存的密钥不会被删除，恢复后请确认 API Key 并保存。',
            style: TextStyle(
              color: ShelfPalette.text,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: const ValueKey<String>(
                'model-config-use-default-credential',
              ),
              onPressed: onPressed,
              icon: const Icon(Icons.restore_rounded, size: 15),
              label: const Text('恢复默认凭据'),
              style: TextButton.styleFrom(
                foregroundColor: ShelfPalette.accent,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProfileEditor extends StatefulWidget {
  const _ProfileEditor({
    super.key,
    required this.controller,
    required this.androidEmbedded,
    required this.profileId,
    required this.initialConfig,
    required this.forceDefaultCredential,
    required this.busy,
    required this.onCancel,
    required this.onSave,
    required this.onCleared,
  });

  final AgentChatController controller;
  final bool androidEmbedded;

  /// 正在编辑（或新增）的档案 id，用于集中计算凭据存储标识。
  final String profileId;
  final AgentModelConfig initialConfig;
  final bool forceDefaultCredential;
  final bool busy;
  final Future<void> Function() onCancel;
  final Future<String?> Function(AgentModelConfig config, String? newApiKey)
  onSave;
  final VoidCallback onCleared;

  @override
  State<_ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<_ProfileEditor> {
  late final TextEditingController _provider;
  late final TextEditingController _model;
  late final TextEditingController _baseUrl;
  late final TextEditingController _proxyUrl;
  late final TextEditingController _maxTokens;
  late final TextEditingController _apiKey;

  late String _reasoning;
  late String _credentialRef;
  bool _advancedExpanded = false;
  bool _hasStoredKey = false;
  bool _submitting = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final config = widget.initialConfig;
    _provider = TextEditingController(text: config.provider);
    _model = TextEditingController(text: config.model);
    _baseUrl = TextEditingController(text: config.baseURL ?? '');
    _proxyUrl = TextEditingController(text: config.proxyURL ?? '');
    _maxTokens = TextEditingController(
      text: config.maxTokens == null ? '' : '${config.maxTokens}',
    );
    _apiKey = TextEditingController();
    _reasoning = config.reasoningEffort ?? '';
    _credentialRef = widget.forceDefaultCredential
        ? AgentModelConfig.defaultCredentialRef
        : config.credentialRef;
    _provider.addListener(_onEndpointTextChanged);
    _baseUrl.addListener(_onEndpointTextChanged);
    _loadKeyStatus();
  }

  void _onEndpointTextChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _provider.removeListener(_onEndpointTextChanged);
    _baseUrl.removeListener(_onEndpointTextChanged);
    _provider.dispose();
    _model.dispose();
    _baseUrl.dispose();
    _proxyUrl.dispose();
    _maxTokens.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  /// 当前编辑中的档案凭据存储标识（与运行时环境变量名分离）。
  String get _storageRef => effectiveCredentialStorageRef(
    profileId: widget.profileId,
    credentialRef: _credentialRef,
  );

  bool get _endpointEdited {
    return modelEndpointChanged(
      widget.initialConfig,
      AgentModelConfig(
        provider: _provider.text.trim(),
        model: _model.text.trim(),
        baseURL: _trimmedOrNull(_baseUrl),
      ),
    );
  }

  Future<void> _loadKeyStatus() async {
    try {
      final hasKey = await widget.controller.hasStoredApiKey(_storageRef);
      if (!mounted) return;
      setState(() => _hasStoredKey = hasKey);
    } catch (_) {
      if (!mounted) return;
      setState(() => _hasStoredKey = false);
    }
  }

  bool get _disabled => widget.busy || _submitting;

  /// 仅 Android 本机内嵌模式：旧配置使用了非默认凭据引用时需要显式恢复入口。
  bool get _needsDefaultCredentialRecovery =>
      widget.androidEmbedded &&
      _credentialRef != AgentModelConfig.defaultCredentialRef;

  Future<void> _useDefaultCredential() async {
    if (_disabled) return;
    const defaultRef = AgentModelConfig.defaultCredentialRef;
    if (_credentialRef == defaultRef) return;
    setState(() {
      _credentialRef = defaultRef;
      _hasStoredKey = false;
      _errorText = null;
    });
    final hasKey = await widget.controller.hasStoredApiKey(_storageRef);
    if (!mounted || _credentialRef != defaultRef) return;
    setState(() => _hasStoredKey = hasKey);
  }

  String? _trimmedOrNull(TextEditingController controller) {
    final value = controller.text.trim();
    return value.isEmpty ? null : value;
  }

  Future<void> save() async {
    if (_disabled) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });

    final maxTokensText = _maxTokens.text.trim();
    int? maxTokens;
    if (maxTokensText.isNotEmpty) {
      maxTokens = int.tryParse(maxTokensText);
      if (maxTokens == null ||
          maxTokens <= 0 ||
          maxTokens > AgentModelConfig.maxTokensLimit) {
        setState(() {
          _submitting = false;
          _errorText =
              'maxTokens 必须是 1 到 ${AgentModelConfig.maxTokensLimit} 之间的整数，或留空表示不设置';
        });
        return;
      }
    }

    final config = AgentModelConfig(
      provider: _provider.text.trim(),
      model: _model.text.trim(),
      baseURL: _trimmedOrNull(_baseUrl),
      proxyURL: _trimmedOrNull(_proxyUrl),
      credentialRef: _credentialRef,
      reasoningEffort: _reasoning.isEmpty ? null : _reasoning,
      maxTokens: maxTokens,
    );
    final apiKeyText = _apiKey.text.trim();

    try {
      final error = await widget.onSave(
        config,
        apiKeyText.isEmpty ? null : apiKeyText,
      );
      if (!mounted) return;
      if (error != null) {
        setState(() {
          _submitting = false;
          _errorText = error;
        });
        return;
      }
      setState(() => _submitting = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = '保存失败：$error';
      });
    }
  }

  Future<void> _clearStoredKey() async {
    if (_disabled) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: ShelfPalette.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: const Text(
            '清除已保存的 API Key？',
            style: TextStyle(
              color: ShelfPalette.text,
              fontFamilyFallback: kReaderSerifFallback,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          content: const Text(
            '清除后需要重新填写并保存 API Key，内嵌 Agent 才能调用模型。',
            style: TextStyle(
              color: ShelfPalette.muted,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey<String>('model-config-clear-cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              style: TextButton.styleFrom(
                foregroundColor: ShelfPalette.muted,
                minimumSize: const Size(44, 44),
              ),
              child: const Text('取消'),
            ),
            TextButton(
              key: const ValueKey<String>('model-config-clear-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(
                foregroundColor: ShelfPalette.danger,
                minimumSize: const Size(44, 44),
              ),
              child: const Text('清除'),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;

    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      final error = await widget.controller.clearApiKey(_storageRef);
      if (!mounted) return;
      setState(() {
        _submitting = false;
        if (error != null) {
          _errorText = error;
        } else {
          _hasStoredKey = false;
          _apiKey.clear();
          widget.onCleared();
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = '清除失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final disabled = _disabled;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.androidEmbedded) ...[
          _AndroidNote(),
          const SizedBox(height: 10),
          if (_needsDefaultCredentialRecovery) ...[
            _RecoveryBanner(
              onPressed: disabled
                  ? null
                  : () => unawaited(_useDefaultCredential()),
            ),
            const SizedBox(height: 10),
          ],
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _Field(
                label: 'Provider',
                hint: AgentModelConfig.defaultProvider,
                controller: _provider,
                fieldKey: const ValueKey<String>('model-config-provider'),
                enabled: !disabled,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Field(
                label: 'Model',
                hint: AgentModelConfig.defaultModel,
                controller: _model,
                fieldKey: const ValueKey<String>('model-config-model'),
                enabled: !disabled,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey<String>('model-config-advanced-toggle'),
            onPressed: disabled
                ? null
                : () => setState(() => _advancedExpanded = !_advancedExpanded),
            icon: Icon(
              _advancedExpanded
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              size: 18,
            ),
            label: Text(_advancedExpanded ? '收起高级设置' : '高级设置'),
            style: TextButton.styleFrom(
              foregroundColor: ShelfPalette.muted,
              minimumSize: const Size(44, 44),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              textStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        if (_advancedExpanded) ...[
          const SizedBox(height: 4),
          _Field(
            label: 'Base URL（可选）',
            hint: 'https://…',
            controller: _baseUrl,
            fieldKey: const ValueKey<String>('model-config-base-url'),
            enabled: !disabled,
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 12),
          _Field(
            label: '代理 URL（可选）',
            hint: 'http://127.0.0.1:7890',
            controller: _proxyUrl,
            fieldKey: const ValueKey<String>('model-config-proxy-url'),
            enabled: !disabled,
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _FieldLabel('推理强度'),
                    Container(
                      height: 46,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: ShelfPalette.bgDeep,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: ShelfPalette.line),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          key: const ValueKey<String>('model-config-reasoning'),
                          value: _reasoning,
                          isExpanded: true,
                          dropdownColor: ShelfPalette.surfaceHigh,
                          borderRadius: BorderRadius.circular(12),
                          icon: const Icon(
                            Icons.expand_more_rounded,
                            color: ShelfPalette.muted,
                          ),
                          style: const TextStyle(
                            color: ShelfPalette.text,
                            fontSize: 13.5,
                          ),
                          items: [
                            for (final option in _reasoningOptions)
                              DropdownMenuItem<String>(
                                value: option.$1,
                                child: Text(option.$2),
                              ),
                          ],
                          onChanged: disabled
                              ? null
                              : (value) =>
                                    setState(() => _reasoning = value ?? ''),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _Field(
                  label: 'Max Tokens（可选）',
                  hint: '例如 4096',
                  controller: _maxTokens,
                  fieldKey: const ValueKey<String>('model-config-max-tokens'),
                  enabled: !disabled,
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            const _FieldLabel('API Key'),
            const SizedBox(width: 8),
            Container(
              key: const ValueKey<String>('model-config-key-status'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color:
                    (_hasStoredKey ? ShelfPalette.celadon : ShelfPalette.accent)
                        .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color:
                      (_hasStoredKey
                              ? ShelfPalette.celadon
                              : ShelfPalette.accent)
                          .withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _hasStoredKey
                        ? Icons.lock_outline_rounded
                        : Icons.key_off_rounded,
                    size: 11,
                    color: _hasStoredKey
                        ? ShelfPalette.celadon
                        : ShelfPalette.accent,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _hasStoredKey ? '已保存（不显示）' : '未填写',
                    style: TextStyle(
                      color: _hasStoredKey
                          ? ShelfPalette.celadon
                          : ShelfPalette.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          key: const ValueKey<String>('model-config-api-key'),
          controller: _apiKey,
          enabled: !disabled,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          style: const TextStyle(color: ShelfPalette.text, fontSize: 13.5),
          decoration: _inputDecoration(
            _hasStoredKey ? '留空表示不修改已保存的 API Key' : '输入 API Key',
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                _endpointEdited && _hasStoredKey
                    ? '已更换提供方或 Base URL：原地址保存的 API Key 不能用于新地址，请填写新的 API Key，或先清除原 API Key 后再保存。'
                    : _hasStoredKey
                    ? '已保存的 API Key 不会回显；留空表示保持不变。'
                    : '该模型尚未保存 API Key（不会复用其他模型或默认 Key）；请填写 API Key，否则内嵌 Agent 无法调用模型。',
                style: const TextStyle(
                  color: ShelfPalette.faint,
                  fontSize: 11.5,
                  height: 1.4,
                ),
              ),
            ),
            if (_hasStoredKey)
              TextButton.icon(
                key: const ValueKey<String>('model-config-clear-key'),
                onPressed: disabled ? null : _clearStoredKey,
                icon: const Icon(Icons.delete_outline_rounded, size: 15),
                label: const Text('清除 API Key'),
                style: TextButton.styleFrom(
                  foregroundColor: ShelfPalette.danger,
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
        if (_errorText != null) ...[
          const SizedBox(height: 10),
          Container(
            key: const ValueKey<String>('model-config-error'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: ShelfPalette.danger.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: ShelfPalette.danger.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.error_outline_rounded,
                    size: 15,
                    color: ShelfPalette.danger,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _errorText!,
                    style: const TextStyle(
                      color: ShelfPalette.danger,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

InputDecoration _inputDecoration(String hint) {
  return InputDecoration(
    hintText: hint,
    hintStyle: const TextStyle(color: ShelfPalette.faint, fontSize: 13),
    isDense: true,
    filled: true,
    fillColor: ShelfPalette.bgDeep,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: ShelfPalette.line),
    ),
    disabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: ShelfPalette.line),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: ShelfPalette.accent.withValues(alpha: 0.7)),
    ),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
  );
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 5),
      child: Text(
        text,
        style: const TextStyle(
          color: ShelfPalette.muted,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.hint,
    required this.controller,
    required this.fieldKey,
    required this.enabled,
    this.keyboardType,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final Key fieldKey;
  final bool enabled;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FieldLabel(label),
        TextField(
          key: fieldKey,
          controller: controller,
          enabled: enabled,
          keyboardType: keyboardType,
          autocorrect: false,
          style: const TextStyle(color: ShelfPalette.text, fontSize: 13.5),
          decoration: _inputDecoration(hint),
        ),
      ],
    );
  }
}
