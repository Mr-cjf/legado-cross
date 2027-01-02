/// TTS 服务设置：服务选择、联网同意、OpenAI 兼容端点与离线音色包选择。
///
/// [TtsSettingsStore] 按固定 key 存一份 JSON；读取失败/损坏时返回默认设置并吞异常，
/// 写入失败同样不向调用方抛出（风格对齐 `cast_store.dart`）。
library;

import 'dart:convert';

import '../data/reader_storage.dart';

/// TTS 服务来源。
enum TtsProvider {
  /// 微软 Edge 在线朗读（wss 协议）。
  edge,

  /// 任意 OpenAI 兼容的 `/audio/speech` 端点。
  openaiCompatible,

  /// 离线音色包（sherpa-onnx）。
  offline,

  /// 系统自带语音（flutter_tts）。
  system,
}

/// TTS 服务的持久化设置。
class TtsServiceSettings {
  const TtsServiceSettings({
    this.provider = TtsProvider.system,
    this.onlineConsent = false,
    this.openaiBaseUrl = '',
    this.openaiModel = '',
    this.openaiApiKeyRef = 'TTS_OPENAI_API_KEY',
    this.offlinePackId,
  });

  /// 当前选用的服务。
  final TtsProvider provider;

  /// 用户是否已同意联网朗读（未同意时不得走在线服务）。
  final bool onlineConsent;

  /// OpenAI 兼容端点基址（如 `https://api.example.com/v1`）。
  final String openaiBaseUrl;

  /// OpenAI 兼容模型名（如 `tts-1`）。
  final String openaiModel;

  /// API Key 的引用名（不在此处保存明文密钥）。
  final String openaiApiKeyRef;

  /// 选用的离线音色包 id；未选择时为 null。
  final String? offlinePackId;

  TtsServiceSettings copyWith({
    TtsProvider? provider,
    bool? onlineConsent,
    String? openaiBaseUrl,
    String? openaiModel,
    String? openaiApiKeyRef,
    String? offlinePackId,
    bool clearOfflinePackId = false,
  }) {
    return TtsServiceSettings(
      provider: provider ?? this.provider,
      onlineConsent: onlineConsent ?? this.onlineConsent,
      openaiBaseUrl: openaiBaseUrl ?? this.openaiBaseUrl,
      openaiModel: openaiModel ?? this.openaiModel,
      openaiApiKeyRef: openaiApiKeyRef ?? this.openaiApiKeyRef,
      offlinePackId:
          clearOfflinePackId ? null : (offlinePackId ?? this.offlinePackId),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'provider': provider.name,
        'onlineConsent': onlineConsent,
        'openaiBaseUrl': openaiBaseUrl,
        'openaiModel': openaiModel,
        'openaiApiKeyRef': openaiApiKeyRef,
        'offlinePackId': offlinePackId,
      };

  /// 从 JSON 解析；未知枚举、类型不符的字段回退默认值，不抛异常。
  factory TtsServiceSettings.fromJson(Object? raw) {
    if (raw is! Map) return const TtsServiceSettings();
    final providerName = raw['provider'];
    var provider = TtsProvider.system;
    if (providerName is String) {
      for (final value in TtsProvider.values) {
        if (value.name == providerName) {
          provider = value;
          break;
        }
      }
    }
    final consent = raw['onlineConsent'];
    final baseUrl = raw['openaiBaseUrl'];
    final model = raw['openaiModel'];
    final keyRef = raw['openaiApiKeyRef'];
    final packId = raw['offlinePackId'];
    return TtsServiceSettings(
      provider: provider,
      onlineConsent: consent is bool ? consent : false,
      openaiBaseUrl: baseUrl is String ? baseUrl : '',
      openaiModel: model is String ? model : '',
      openaiApiKeyRef: keyRef is String && keyRef.trim().isNotEmpty
          ? keyRef
          : 'TTS_OPENAI_API_KEY',
      offlinePackId: packId is String && packId.isNotEmpty ? packId : null,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is TtsServiceSettings &&
        other.provider == provider &&
        other.onlineConsent == onlineConsent &&
        other.openaiBaseUrl == openaiBaseUrl &&
        other.openaiModel == openaiModel &&
        other.openaiApiKeyRef == openaiApiKeyRef &&
        other.offlinePackId == offlinePackId;
  }

  @override
  int get hashCode => Object.hash(provider, onlineConsent, openaiBaseUrl,
      openaiModel, openaiApiKeyRef, offlinePackId);

  @override
  String toString() => 'TtsServiceSettings(provider=$provider, '
      'onlineConsent=$onlineConsent, openaiBaseUrl=$openaiBaseUrl, '
      'openaiModel=$openaiModel, openaiApiKeyRef=$openaiApiKeyRef, '
      'offlinePackId=$offlinePackId)';
}

/// TTS 设置存储：key 固定为 [key]。
class TtsSettingsStore {
  TtsSettingsStore(this._storage);

  final ReaderStorage _storage;

  /// 存储键。
  static const String key = 'reader.tts.settings.v1';

  /// 读取设置；无数据、损坏或读取异常时返回默认设置。
  Future<TtsServiceSettings> load() async {
    try {
      final raw = await _storage.readString(key);
      if (raw == null || raw.trim().isEmpty) {
        return const TtsServiceSettings();
      }
      return TtsServiceSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      return const TtsServiceSettings();
    }
  }

  /// 保存设置；异常吞掉不抛出。
  Future<void> save(TtsServiceSettings settings) async {
    try {
      await _storage.writeString(key, jsonEncode(settings.toJson()));
    } catch (_) {
      // 落盘失败不中断朗读流程。
    }
  }
}
