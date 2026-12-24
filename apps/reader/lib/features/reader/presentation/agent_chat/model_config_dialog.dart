/// 模型配置对话框：provider / model / Base URL / 代理 / reasoning / maxTokens / API Key。
///
/// 安全约定：
/// - 已保存的 API Key 永远不回显（只显示“已保存（不显示）”，留空表示不修改）；
/// - 清除 API Key 需要二次确认；
/// - 保存成功由父层负责提示（若 7H 注入了 `onModelConfigSaved` 重启宿主，父层文案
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
  final TextEditingController _provider = TextEditingController();
  final TextEditingController _model = TextEditingController();
  final TextEditingController _baseUrl = TextEditingController();
  final TextEditingController _proxyUrl = TextEditingController();
  final TextEditingController _maxTokens = TextEditingController();
  final TextEditingController _apiKey = TextEditingController();

  String _reasoning = '';
  String _credentialRef = AgentModelConfig.defaultCredentialRef;
  bool _hasStoredKey = false;
  bool _loading = true;
  bool _saving = false;
  String? _errorText;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _provider.dispose();
    _model.dispose();
    _baseUrl.dispose();
    _proxyUrl.dispose();
    _maxTokens.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final config = await widget.controller.loadModelConfigStrict();
      if (!mounted) return;
      final hasKey = await widget.controller.hasStoredApiKey(
        config.credentialRef,
      );
      if (!mounted) return;
      setState(() {
        _provider.text = config.provider;
        _model.text = config.model;
        _baseUrl.text = config.baseURL ?? '';
        _proxyUrl.text = config.proxyURL ?? '';
        _maxTokens.text = config.maxTokens == null ? '' : '${config.maxTokens}';
        _reasoning = config.reasoningEffort ?? '';
        _credentialRef = config.credentialRef;
        _hasStoredKey = hasKey;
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
        _provider.text = AgentModelConfig.defaultProvider;
        _model.text = AgentModelConfig.defaultModel;
      });
    }
  }

  /// 仅 Android 本机内嵌模式：旧配置使用了非默认凭据引用时需要显式恢复入口。
  bool get _needsDefaultCredentialRecovery =>
      widget.androidEmbedded &&
      _credentialRef != AgentModelConfig.defaultCredentialRef;

  /// 把对话框中的凭据引用切回默认 `DEEPSEEK_API_KEY`（只改内存状态，保存才落盘；
  /// 不删除、不迁移旧凭据，也不显示旧键名）。
  Future<void> _useDefaultCredential() async {
    if (_saving) return;
    const defaultRef = AgentModelConfig.defaultCredentialRef;
    if (_credentialRef == defaultRef) return;
    setState(() {
      _credentialRef = defaultRef;
      _hasStoredKey = false;
      _errorText = null;
    });
    final hasKey = await widget.controller.hasStoredApiKey(defaultRef);
    if (!mounted || _credentialRef != defaultRef) return;
    setState(() => _hasStoredKey = hasKey);
  }

  String? _trimmedOrNull(TextEditingController controller) {
    final value = controller.text.trim();
    return value.isEmpty ? null : value;
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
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
          _saving = false;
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
      final error = await widget.controller.applyModelConfig(
        config,
        newApiKey: apiKeyText.isEmpty ? null : apiKeyText,
      );
      if (!mounted) return;
      if (error != null) {
        setState(() {
          _saving = false;
          _errorText = error;
        });
        return;
      }
      setState(() => _saving = false);
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = '保存失败：$error';
      });
    }
  }

  Future<void> _clearStoredKey() async {
    if (_saving) return;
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
      _saving = true;
      _errorText = null;
    });
    try {
      final error = await widget.controller.clearApiKey(_credentialRef);
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (error != null) {
          _errorText = error;
        } else {
          _hasStoredKey = false;
          _apiKey.clear();
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = '清除失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = Row(
      children: [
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
        const Expanded(
          child: Text(
            '模型配置',
            style: TextStyle(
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
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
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
    } else {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.androidEmbedded) ...[
            Container(
              key: const ValueKey<String>('model-config-android-note'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: ShelfPalette.accent.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: ShelfPalette.accent.withValues(alpha: 0.30),
                ),
              ),
              child: const Text(
                'Android 本机内嵌模式仅支持默认 DEEPSEEK_API_KEY 凭据；仍需联网调用模型。API Key 与模型配置保留在 App 内。',
                style: TextStyle(
                  color: ShelfPalette.text,
                  fontSize: 11.5,
                  height: 1.45,
                ),
              ),
            ),
            const SizedBox(height: 10),
            if (_needsDefaultCredentialRecovery) ...[
              Container(
                key: const ValueKey<String>('model-config-credential-recovery'),
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                decoration: BoxDecoration(
                  color: ShelfPalette.danger.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: ShelfPalette.danger.withValues(alpha: 0.35),
                  ),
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
                        onPressed: _saving
                            ? null
                            : () => unawaited(_useDefaultCredential()),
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
                  enabled: !_saving,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _Field(
                  label: 'Model',
                  hint: AgentModelConfig.defaultModel,
                  controller: _model,
                  fieldKey: const ValueKey<String>('model-config-model'),
                  enabled: !_saving,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _Field(
            label: 'Base URL（可选）',
            hint: 'https://…',
            controller: _baseUrl,
            fieldKey: const ValueKey<String>('model-config-base-url'),
            enabled: !_saving,
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 12),
          _Field(
            label: '代理 URL（可选）',
            hint: 'http://127.0.0.1:7890',
            controller: _proxyUrl,
            fieldKey: const ValueKey<String>('model-config-proxy-url'),
            enabled: !_saving,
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
                          onChanged: _saving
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
                  enabled: !_saving,
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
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
                      (_hasStoredKey
                              ? ShelfPalette.celadon
                              : ShelfPalette.accent)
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
                      _hasStoredKey ? '已保存（不显示）' : '未设置',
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
            enabled: !_saving,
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
                  _hasStoredKey
                      ? '已保存的 API Key 不会回显；留空表示保持不变。'
                      : '保存前请填写 API Key，否则内嵌 Agent 无法调用模型。',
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
                  onPressed: _saving ? null : _clearStoredKey,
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

    // 保存中拦截返回键与遮罩点击：避免用户以为已取消但保存其实已落盘。
    return PopScope(
      canPop: !_saving,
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
            if (_loadError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  _loadError!,
                  key: const ValueKey<String>('model-config-load-error'),
                  style: const TextStyle(
                    color: ShelfPalette.accent,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ),
            const Divider(height: 1, thickness: 1, color: ShelfPalette.line),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'API Key 以明文保存在本机应用数据目录，请勿共享该目录。',
                      style: TextStyle(
                        color: ShelfPalette.faint,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey<String>('model-config-cancel'),
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(false),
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
                    onPressed: (_loading || _saving) ? null : _save,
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
                    child: _saving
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
            ),
          ],
        ),
      ),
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
