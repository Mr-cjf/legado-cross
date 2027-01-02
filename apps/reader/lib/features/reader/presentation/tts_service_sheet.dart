/// 「语音服务」设置面板：服务选择（Edge 在线 / OpenAI 兼容 / 离线语音包 / 系统 TTS）、
/// 在线隐私告知、离线音色包下载与删除、API Key 保存、引擎可用性重新检测。
///
/// 只做展示与事件转发：设置变更通过 [onSettingsChanged] 交给上层（上层负责
/// `controller.setServiceSettings` 与 `TtsSettingsStore.save`）。离线包存储通过
/// [TtsOfflinePackStore] 抽象注入，便于单测使用假实现。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/reader_settings.dart';
import '../speech/tts_settings.dart';
import '../speech/voice_catalog.dart';
import 'reader_theme.dart';

/// 离线音色包展示信息。
class OfflineVoicePackView {
  const OfflineVoicePackView({
    required this.id,
    required this.name,
    required this.description,
    required this.sizeMegabytes,
    required this.voiceCount,
  });

  final String id;
  final String name;
  final String description;
  final double sizeMegabytes;
  final int voiceCount;

  String get sizeLabel {
    if (sizeMegabytes >= 1) return '${sizeMegabytes.toStringAsFixed(0)} MB';
    return '${(sizeMegabytes * 1024).toStringAsFixed(0)} KB';
  }
}

/// 离线音色包存储抽象（由页面用真实存储适配；单测可用假实现）。
abstract class TtsOfflinePackStore {
  /// 全部可用离线包。
  List<OfflineVoicePackView> get packs;

  /// 已安装的包 id 集合。
  Future<Set<String>> installedPackIds();

  /// 下载并安装 [packId]；[onProgress] 为 0..1 进度或 null（不确定进度）。
  Future<void> downloadPack(
    String packId, {
    void Function(double? progress)? onProgress,
  });

  /// 删除已安装的 [packId]。
  Future<void> deletePack(String packId);
}

/// 服务展示名。
String ttsProviderLabel(TtsProvider provider) => switch (provider) {
  TtsProvider.edge => 'Edge 在线',
  TtsProvider.openaiCompatible => 'OpenAI 兼容',
  TtsProvider.offline => '离线语音包',
  TtsProvider.system => '系统 TTS',
};

/// 在线隐私确认文案。
const String kTtsOnlineConsentMessage =
    '启用在线语音会把朗读句文本发送至第三方语音合成服务（Edge 为微软），是否同意？';

/// 语音服务设置面板内容（底部弹层 / 对话框内容均可）。
class TtsServiceSheet extends StatefulWidget {
  const TtsServiceSheet({
    super.key,
    required this.settings,
    required this.palette,
    required this.onSettingsChanged,
    this.offlineStore,
    this.statusText,
    this.onRefreshAvailability,
    this.loadApiKey,
    this.saveApiKey,
  });

  /// 当前服务设置。
  final TtsServiceSettings settings;

  /// 调色板。
  final ReaderThemePalette palette;

  /// 设置变更回调（每次选择服务 / 同意隐私 / 下载选择包 / 保存 OpenAI 配置时触发）。
  final ValueChanged<TtsServiceSettings> onSettingsChanged;

  /// 离线音色包存储；为 null 时离线包区域只显示不可用提示。
  final TtsOfflinePackStore? offlineStore;

  /// 当前引擎状态文案（来自 controller.statusMessage 等）。
  final String? statusText;

  /// 「重新检测」回调；返回值作为新的状态展示文案。
  final Future<String?> Function()? onRefreshAvailability;

  /// 读取已保存的 API Key（可选）。
  final Future<String?> Function()? loadApiKey;

  /// 保存 API Key 到本机凭据存储（可选）。
  final Future<void> Function(String apiKey)? saveApiKey;

  @override
  State<TtsServiceSheet> createState() => _TtsServiceSheetState();
}

class _TtsServiceSheetState extends State<TtsServiceSheet> {
  late TtsServiceSettings _settings;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _modelController;
  late final TextEditingController _apiKeyController;
  String? _statusText;
  bool _refreshing = false;
  bool _savingOpenAi = false;
  String? _openAiMessage;
  final Set<String> _installed = <String>{};
  final Map<String, double?> _downloading = <String, double?>{};
  final Map<String, String> _packErrors = <String, String>{};
  bool _packsLoaded = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _settings = widget.settings;
    _statusText = widget.statusText;
    _baseUrlController = TextEditingController(text: _settings.openaiBaseUrl);
    _modelController = TextEditingController(
      text: _settings.openaiModel.trim().isEmpty
          ? 'tts-1'
          : _settings.openaiModel,
    );
    _apiKeyController = TextEditingController();
    unawaited(_loadInstalledPacks());
    unawaited(_loadApiKey());
  }

  @override
  void didUpdateWidget(covariant TtsServiceSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.settings != _settings) {
      _settings = widget.settings;
    }
    if (widget.statusText != oldWidget.statusText) {
      _statusText = widget.statusText;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _baseUrlController.dispose();
    _modelController.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _loadInstalledPacks() async {
    final store = widget.offlineStore;
    if (store == null) {
      if (mounted) setState(() => _packsLoaded = true);
      return;
    }
    Set<String> ids;
    try {
      ids = await store.installedPackIds();
    } catch (_) {
      ids = <String>{};
    }
    if (!mounted || _disposed) return;
    setState(() {
      _installed
        ..clear()
        ..addAll(ids);
      _packsLoaded = true;
    });
  }

  Future<void> _loadApiKey() async {
    final loader = widget.loadApiKey;
    if (loader == null) return;
    String? key;
    try {
      key = await loader();
    } catch (_) {
      key = null;
    }
    if (!mounted || _disposed) return;
    if (key != null && key.isNotEmpty && _apiKeyController.text.isEmpty) {
      _apiKeyController.text = key;
    }
  }

  void _emit(TtsServiceSettings next) {
    if (next == _settings) return;
    setState(() => _settings = next);
    widget.onSettingsChanged(next);
  }

  // ---------------------------------------------------------------------------
  // 服务选择与隐私确认
  // ---------------------------------------------------------------------------

  bool _isOnline(TtsProvider provider) =>
      provider == TtsProvider.edge ||
      provider == TtsProvider.openaiCompatible;

  Future<void> _selectProvider(TtsProvider target) async {
    if (_settings.provider == target) return;
    if (_isOnline(target) && !_settings.onlineConsent) {
      final agreed = await _confirmOnlineConsent();
      if (!mounted || agreed != true) return;
      _emit(_settings.copyWith(provider: target, onlineConsent: true));
      return;
    }
    _emit(_settings.copyWith(provider: target));
  }

  Future<bool?> _confirmOnlineConsent() {
    final palette = widget.palette;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return showDialog<bool>(
      context: context,
      barrierColor: ModuPalette.dialogScrim,
      animationStyle: reduceMotion ? AnimationStyle.noAnimation : null,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey<String>('tts-consent-dialog'),
        backgroundColor: palette.surface,
        title: Text(
          '启用在线语音',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: palette.text,
            fontFamilyFallback: kReaderSerifFallback,
          ),
        ),
        content: Text(
          kTtsOnlineConsentMessage,
          style: TextStyle(
            fontSize: 13.5,
            height: 1.55,
            color: palette.text,
            fontFamilyFallback: kShelfSansFallback,
          ),
        ),
        actions: <Widget>[
          TextButton(
            key: const ValueKey<String>('tts-consent-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            style: TextButton.styleFrom(
              foregroundColor: palette.secondaryText,
              minimumSize: const Size(44, kModuMinTapTarget),
            ),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey<String>('tts-consent-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: palette.accent,
              foregroundColor: palette.onAccent,
              minimumSize: const Size(44, kModuMinTapTarget),
            ),
            child: const Text('同意'),
          ),
        ],
      ),
    );
  }

  void _onConsentSwitchChanged(bool value) {
    if (value) {
      _emit(_settings.copyWith(onlineConsent: true));
      return;
    }
    // 关闭在线语音：回退到离线（已选定离线包）或系统 TTS。
    final fallback = _settings.offlinePackId != null
        ? TtsProvider.offline
        : TtsProvider.system;
    _emit(_settings.copyWith(onlineConsent: false, provider: fallback));
  }

  // ---------------------------------------------------------------------------
  // 重新检测 / OpenAI 保存 / 离线包
  // ---------------------------------------------------------------------------

  Future<void> _refreshAvailability() async {
    final callback = widget.onRefreshAvailability;
    setState(() {
      _refreshing = true;
    });
    if (callback == null) {
      if (mounted) setState(() => _refreshing = false);
      return;
    }
    String? message;
    try {
      message = await callback();
    } catch (e) {
      message = '检测失败：$e';
    }
    if (!mounted || _disposed) return;
    setState(() {
      _refreshing = false;
      if (message != null && message.trim().isNotEmpty) {
        _statusText = message;
      }
    });
  }

  Future<void> _saveOpenAi() async {
    final baseUrl = _baseUrlController.text.trim();
    final model = _modelController.text.trim();
    if (baseUrl.isEmpty) {
      setState(() => _openAiMessage = '请填写 Base URL');
      return;
    }
    if (!baseUrl.startsWith('http://') && !baseUrl.startsWith('https://')) {
      setState(() => _openAiMessage = 'Base URL 需以 http:// 或 https:// 开头');
      return;
    }
    final resolvedModel = model.isEmpty ? 'tts-1' : model;
    setState(() {
      _savingOpenAi = true;
      _openAiMessage = null;
    });
    final key = _apiKeyController.text.trim();
    if (key.isNotEmpty && widget.saveApiKey != null) {
      try {
        await widget.saveApiKey!(key);
      } catch (_) {
        if (mounted) {
          setState(() {
            _savingOpenAi = false;
            _openAiMessage = 'API Key 保存失败，请重试';
          });
        }
        return;
      }
    }
    if (!mounted || _disposed) return;
    setState(() => _savingOpenAi = false);
    _emit(
      _settings.copyWith(openaiBaseUrl: baseUrl, openaiModel: resolvedModel),
    );
    if (mounted) setState(() => _openAiMessage = '已保存 OpenAI 兼容配置');
  }

  Future<void> _downloadPack(OfflineVoicePackView pack) async {
    final store = widget.offlineStore;
    if (store == null || _downloading.containsKey(pack.id)) return;
    setState(() {
      _downloading[pack.id] = null;
      _packErrors.remove(pack.id);
    });
    try {
      await store.downloadPack(
        pack.id,
        onProgress: (progress) {
          if (!mounted || _disposed) return;
          setState(() => _downloading[pack.id] = progress);
        },
      );
      if (!mounted || _disposed) return;
      setState(() {
        _downloading.remove(pack.id);
        _installed.add(pack.id);
      });
    } catch (e) {
      if (!mounted || _disposed) return;
      setState(() {
        _downloading.remove(pack.id);
        _packErrors[pack.id] = '下载失败：$e';
      });
    }
  }

  Future<void> _deletePack(OfflineVoicePackView pack) async {
    final store = widget.offlineStore;
    if (store == null) return;
    setState(() {
      _packErrors.remove(pack.id);
    });
    try {
      await store.deletePack(pack.id);
      if (!mounted || _disposed) return;
      setState(() => _installed.remove(pack.id));
      if (_settings.offlinePackId == pack.id) {
        _emit(
          _settings.copyWith(
            clearOfflinePackId: true,
            provider: _settings.provider == TtsProvider.offline
                ? TtsProvider.system
                : _settings.provider,
          ),
        );
      }
    } catch (e) {
      if (!mounted || _disposed) return;
      setState(() => _packErrors[pack.id] = '删除失败：$e');
    }
  }

  void _selectPack(OfflineVoicePackView pack) {
    if (!_installed.contains(pack.id)) return;
    _emit(
      _settings.copyWith(provider: TtsProvider.offline, offlinePackId: pack.id),
    );
  }

  // ---------------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Material(
      color: palette.surface,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          key: const ValueKey<String>('tts-service-sheet'),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 26),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _header(palette),
              const SizedBox(height: 10),
              _statusCard(palette),
              const SizedBox(height: 14),
              _sectionLabel('选择语音服务', palette),
              _providerTile(
                palette,
                TtsProvider.edge,
                'Edge 在线',
                '免 Key · 中文 ${kEdgeChineseVoices.length} 音色 · 需联网',
              ),
              _providerTile(
                palette,
                TtsProvider.openaiCompatible,
                '自定义 OpenAI 兼容',
                '自备 Base URL、模型与 API Key · 需联网',
              ),
              _providerTile(
                palette,
                TtsProvider.offline,
                '离线语音包',
                '下载后离线朗读 · 无需联网',
              ),
              _providerTile(
                palette,
                TtsProvider.system,
                '系统 TTS',
                '使用系统自带中文语音',
              ),
              const SizedBox(height: 12),
              _consentRow(palette),
              if (_isOnline(_settings.provider)) ...<Widget>[
                const SizedBox(height: 8),
                _onlineHint(palette),
              ],
              if (_settings.provider == TtsProvider.edge) ...<Widget>[
                const SizedBox(height: 10),
                _edgeVoicesCard(palette),
              ],
              if (_settings.provider == TtsProvider.openaiCompatible) ...<Widget>[
                const SizedBox(height: 10),
                _openAiCard(palette),
              ],
              if (_settings.provider == TtsProvider.offline) ...<Widget>[
                const SizedBox(height: 10),
                _offlineSection(palette),
              ],
              if (_settings.provider == TtsProvider.system) ...<Widget>[
                const SizedBox(height: 10),
                _systemSection(palette),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(ReaderThemePalette palette) {
    return Row(
      children: <Widget>[
        Container(
          width: 4,
          height: 18,
          decoration: BoxDecoration(
            color: palette.accent,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '语音服务',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: palette.text,
              fontFamilyFallback: kShelfSansFallback,
              letterSpacing: 0.4,
            ),
          ),
        ),
        IconButton(
          key: const ValueKey<String>('tts-service-close'),
          tooltip: '关闭语音服务',
          onPressed: () {
            final navigator = Navigator.of(context);
            if (navigator.canPop()) navigator.pop();
          },
          icon: Icon(
            Icons.close_rounded,
            size: 20,
            color: palette.secondaryText,
          ),
          style: IconButton.styleFrom(
            backgroundColor: palette.background,
            minimumSize: const Size.square(kModuMinTapTarget),
            padding: EdgeInsets.zero,
          ),
        ),
      ],
    );
  }

  Widget _statusCard(ReaderThemePalette palette) {
    final status = _statusText?.trim() ?? '';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '当前服务：${ttsProviderLabel(_settings.provider)}'
                  '${_settings.onlineConsent ? ' · 已同意在线语音' : ''}',
                  key: const ValueKey<String>('tts-current-service'),
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: palette.text,
                    fontFamilyFallback: kShelfSansFallback,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  status.isEmpty ? '尚未检测引擎状态' : status,
                  key: const ValueKey<String>('tts-status-text'),
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: palette.secondaryText,
                    fontFamilyFallback: kShelfSansFallback,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            key: const ValueKey<String>('tts-refresh-availability'),
            onPressed: _refreshing
                ? null
                : () => unawaited(_refreshAvailability()),
            style: TextButton.styleFrom(
              foregroundColor: palette.accent,
              minimumSize: const Size(44, kModuMinTapTarget),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              textStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                fontFamilyFallback: kShelfSansFallback,
              ),
            ),
            child: _refreshing
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  )
                : const Text('重新检测'),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text, ReaderThemePalette palette) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.4,
          color: palette.secondaryText,
          fontFamilyFallback: kShelfSansFallback,
        ),
      ),
    );
  }

  Widget _providerTile(
    ReaderThemePalette palette,
    TtsProvider provider,
    String title,
    String subtitle,
  ) {
    final selected = _settings.provider == provider;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: selected
            ? palette.accent.withValues(alpha: 0.12)
            : palette.background,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: ValueKey<String>('tts-provider-${provider.name}'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => unawaited(_selectProvider(provider)),
          child: Container(
            constraints: const BoxConstraints(minHeight: kModuMinTapTarget),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? palette.accent : palette.divider,
              ),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 18,
                  color: selected ? palette.accent : palette.secondaryText,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: palette.text,
                          fontFamilyFallback: kShelfSansFallback,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: palette.secondaryText,
                          fontFamilyFallback: kShelfSansFallback,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _consentRow(ReaderThemePalette palette) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '在线语音',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _settings.onlineConsent
                    ? '已同意把朗读句文本发送给第三方语音服务；关闭后回退离线/系统语音'
                    : '未同意：只能使用离线语音包或系统 TTS',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: palette.secondaryText,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
            ],
          ),
        ),
        Switch(
          key: const ValueKey<String>('tts-online-consent-switch'),
          value: _settings.onlineConsent,
          onChanged: _onConsentSwitchChanged,
        ),
      ],
    );
  }

  Widget _onlineHint(ReaderThemePalette palette) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '在线语音会把朗读句文本发送至第三方语音合成服务（Edge 为微软），请确认已获得同意。',
        key: const ValueKey<String>('tts-online-hint'),
        style: TextStyle(
          fontSize: 12,
          height: 1.5,
          color: palette.secondaryText,
          fontFamilyFallback: kShelfSansFallback,
        ),
      ),
    );
  }

  Widget _edgeVoicesCard(ReaderThemePalette palette) {
    final voices = kEdgeChineseVoices;
    final names = voices.map((v) => v.label).join('、');
    return _panelCard(
      palette,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            'Edge 中文音色（${voices.length} 个）',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: palette.text,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '$names。在下方「角色与音色」里可为每个角色选择具体 Edge 音色；'
            '未选择时按角色类型分配默认音色。',
            key: const ValueKey<String>('tts-edge-voice-summary'),
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: palette.secondaryText,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
        ],
      ),
    );
  }

  Widget _openAiCard(ReaderThemePalette palette) {
    final inputStyle = TextStyle(
      fontSize: 14,
      color: palette.text,
      fontFamilyFallback: kShelfSansFallback,
    );
    return _panelCard(
      palette,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            'OpenAI 兼容语音服务',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: palette.text,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey<String>('tts-openai-base-url'),
            controller: _baseUrlController,
            style: inputStyle,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Base URL',
              hintText: '如 https://api.openai.com/v1',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey<String>('tts-openai-model'),
            controller: _modelController,
            style: inputStyle,
            decoration: const InputDecoration(
              labelText: 'Model',
              hintText: '如 tts-1',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey<String>('tts-openai-api-key'),
            controller: _apiKeyController,
            style: inputStyle,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'API Key',
              hintText: 'sk-…',
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'API Key 会明文保存在本机凭据存储（仅保存在本设备，不上传）。',
            key: const ValueKey<String>('tts-openai-key-hint'),
            style: TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: palette.secondaryText,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              FilledButton(
                key: const ValueKey<String>('tts-openai-save'),
                onPressed: _savingOpenAi ? null : () => unawaited(_saveOpenAi()),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.accent,
                  foregroundColor: palette.onAccent,
                  minimumSize: const Size(44, kModuMinTapTarget),
                ),
                child: _savingOpenAi
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: palette.onAccent,
                        ),
                      )
                    : const Text('保存配置'),
              ),
              const SizedBox(width: 10),
              if (_openAiMessage != null)
                Expanded(
                  child: Text(
                    _openAiMessage!,
                    key: const ValueKey<String>('tts-openai-message'),
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.secondaryText,
                      fontFamilyFallback: kShelfSansFallback,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _offlineSection(ReaderThemePalette palette) {
    final store = widget.offlineStore;
    final packs = store?.packs ?? const <OfflineVoicePackView>[];
    final selected = _settings.offlinePackId;
    final selectedReady = selected != null && _installed.contains(selected);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (store == null)
          _hint(palette, '离线语音包功能暂不可用（未接入离线存储）', 'tts-offline-unavailable')
        else if (!_packsLoaded)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          ),
        if (store != null && _packsLoaded) ...<Widget>[
          if (!selectedReady)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _hint(
                palette,
                '尚未选择已安装的离线语音包：请先下载，再点「选择」。',
                'tts-offline-not-selected',
              ),
            ),
          for (final pack in packs) _packCard(palette, pack),
          if (packs.isEmpty)
            _hint(palette, '暂无可用的离线语音包', 'tts-offline-empty'),
        ],
      ],
    );
  }

  Widget _packCard(ReaderThemePalette palette, OfflineVoicePackView pack) {
    final installed = _installed.contains(pack.id);
    final downloading = _downloading.containsKey(pack.id);
    final progress = _downloading[pack.id];
    final selected = _settings.offlinePackId == pack.id &&
        _settings.provider == TtsProvider.offline;
    final error = _packErrors[pack.id];
    return Container(
      key: ValueKey<String>('tts-offline-pack-${pack.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected ? palette.accent : palette.divider,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  pack.name,
                  key: ValueKey<String>('tts-offline-name-${pack.id}'),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: palette.text,
                    fontFamilyFallback: kShelfSansFallback,
                  ),
                ),
              ),
              Text(
                '${pack.voiceCount} 个音色 · ${pack.sizeLabel}',
                key: ValueKey<String>('tts-offline-meta-${pack.id}'),
                style: TextStyle(
                  fontSize: 11.5,
                  color: palette.secondaryText,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            pack.description,
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              color: palette.secondaryText,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
          const SizedBox(height: 6),
          if (!installed) ...<Widget>[
            Text(
              downloading ? '正在下载…' : '未下载：下载后才能离线朗读',
              key: ValueKey<String>('tts-offline-hint-${pack.id}'),
              style: TextStyle(
                fontSize: 12,
                color: palette.secondaryText,
                fontFamilyFallback: kShelfSansFallback,
              ),
            ),
            if (downloading)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: LinearProgressIndicator(
                  key: ValueKey<String>('tts-offline-progress-${pack.id}'),
                  value: progress,
                  minHeight: 4,
                  color: palette.accent,
                  backgroundColor: palette.divider,
                ),
              ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              if (!installed)
                FilledButton(
                  key: ValueKey<String>('tts-offline-download-${pack.id}'),
                  onPressed: downloading
                      ? null
                      : () => unawaited(_downloadPack(pack)),
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.accent,
                    foregroundColor: palette.onAccent,
                    minimumSize: const Size(44, kModuMinTapTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  child: Text(downloading ? '下载中…' : '下载'),
                )
              else ...<Widget>[
                FilledButton(
                  key: ValueKey<String>('tts-offline-select-${pack.id}'),
                  onPressed: selected ? null : () => _selectPack(pack),
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.accent,
                    foregroundColor: palette.onAccent,
                    disabledBackgroundColor: palette.accent.withValues(
                      alpha: 0.35,
                    ),
                    disabledForegroundColor: palette.onAccent,
                    minimumSize: const Size(44, kModuMinTapTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  child: Text(selected ? '使用中' : '选择'),
                ),
                TextButton(
                  key: ValueKey<String>('tts-offline-delete-${pack.id}'),
                  onPressed: () => unawaited(_deletePack(pack)),
                  style: TextButton.styleFrom(
                    foregroundColor: palette.secondaryText,
                    minimumSize: const Size(44, kModuMinTapTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text('删除'),
                ),
              ],
            ],
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                error,
                key: ValueKey<String>('tts-offline-error-${pack.id}'),
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _systemSection(ReaderThemePalette palette) {
    final status = _statusText?.trim() ?? '';
    return _panelCard(
      palette,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '系统 TTS',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: palette.text,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            status.isEmpty ? '尚未检测系统语音可用性' : status,
            key: const ValueKey<String>('tts-system-status'),
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              color: palette.secondaryText,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '如系统没有中文语音，请到系统设置 → 辅助功能 / 语言与输入法中启用或下载中文语音后再点「重新检测」。',
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              color: palette.secondaryText,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
        ],
      ),
    );
  }

  Widget _panelCard(ReaderThemePalette palette, {required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.divider),
      ),
      child: child,
    );
  }

  Widget _hint(ReaderThemePalette palette, String text, String keyName) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.divider),
      ),
      child: Text(
        text,
        key: ValueKey<String>(keyName),
        style: TextStyle(
          fontSize: 12,
          height: 1.45,
          color: palette.secondaryText,
          fontFamilyFallback: kShelfSansFallback,
        ),
      ),
    );
  }
}
