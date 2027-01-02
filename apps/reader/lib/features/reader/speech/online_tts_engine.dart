/// 在线多音色 TTS 引擎（Edge / OpenAI 兼容），带磁盘缓存与可注入播放器。
///
/// 流程：解析音色 → 查缓存（`tts_cache/<sha256>.mp3`）→ 未命中则调用远端合成
/// （写 `.part` 后 rename）→ 清理超限缓存 → 播放本地文件。所有异步回调都由
/// 代际 token 守卫：新一次 [speak] / [stop] / [dispose] 会让旧回调失效。
/// 合成或播放失败经 `onError` 上报一次（由 [SpeechController] 降级）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'cast_models.dart';
import 'edge_tts_client.dart';
import 'openai_tts_client.dart';
import 'tts_engine.dart';
import 'tts_settings.dart';
import 'voice_catalog.dart';

/// 音频播放器适配器（默认实现基于 audioplayers；单测可注入 Fake）。
abstract class TtsAudioPlayer {
  /// 播放本地文件；自然播完调用 [onComplete]，播放失败调用 [onError]。
  Future<void> playFile(
    String path, {
    required void Function() onComplete,
    required void Function(Object error) onError,
  });

  /// 停止播放（不触发 onComplete）。
  Future<void> stop();

  /// 释放资源。
  Future<void> dispose();
}

/// 基于 audioplayers 的默认播放器实现。
class AudioplayersTtsAudioPlayer implements TtsAudioPlayer {
  AudioPlayer? _player;
  StreamSubscription<void>? _completeSub;

  AudioPlayer get _ensurePlayer => _player ??= AudioPlayer();

  Future<void> _cancelSub() async {
    final sub = _completeSub;
    _completeSub = null;
    try {
      await sub?.cancel();
    } catch (_) {}
  }

  @override
  Future<void> playFile(
    String path, {
    required void Function() onComplete,
    required void Function(Object error) onError,
  }) async {
    final player = _ensurePlayer;
    await _cancelSub();
    try {
      await player.stop();
    } catch (_) {}
    _completeSub = player.onPlayerComplete.listen((_) {
      onComplete();
    });
    try {
      await player.setReleaseMode(ReleaseMode.stop);
      await player.play(DeviceFileSource(path));
    } catch (e) {
      onError(e);
    }
  }

  @override
  Future<void> stop() async {
    await _cancelSub();
    final player = _player;
    if (player == null) return;
    try {
      await player.stop();
    } catch (_) {}
  }

  @override
  Future<void> dispose() async {
    await _cancelSub();
    final player = _player;
    _player = null;
    if (player == null) return;
    try {
      await player.dispose();
    } catch (_) {}
  }
}

/// 可注入的 Edge 合成函数（单测用）；默认走 [EdgeTtsClient.synthesize]。
typedef EdgeTtsSynth = Future<List<int>> Function({
  required String text,
  required String voice,
  required double rate,
  required double pitch,
});

/// 可注入的 OpenAI 兼容合成函数（单测用）；默认走 [OpenAiTtsClient.synthesize]。
typedef OpenAiTtsSynth = Future<List<int>> Function({
  required String text,
  required String voiceId,
});

/// 在线 TTS 引擎。
class OnlineTtsEngine implements TtsEngine {
  OnlineTtsEngine({
    required this.provider,
    EdgeTtsClient? edgeClient,
    OpenAiTtsClient? openAiClient,
    Future<String?> Function()? apiKeyProvider,
    String openAiBaseUrl = '',
    String openAiModel = 'tts-1',
    Future<Directory> Function()? cacheDirectoryProvider,
    TtsAudioPlayer? player,
    this.maxCacheBytes = 200 * 1024 * 1024,
    EdgeTtsSynth? edgeSynth,
    OpenAiTtsSynth? openAiSynth,
  }) :
       // ignore: prefer_initializing_formals
       _edgeClient = edgeClient,
       // ignore: prefer_initializing_formals
       _openAiClient = openAiClient,
       // ignore: prefer_initializing_formals
       _apiKeyProvider = apiKeyProvider,
       _openAiBaseUrl = openAiBaseUrl.trim(),
       _openAiModel = openAiModel.trim().isEmpty
           ? 'tts-1'
           : openAiModel.trim(),
       _cacheDirectoryProvider =
           cacheDirectoryProvider ?? _defaultCacheDirectory,
       _player = player ?? AudioplayersTtsAudioPlayer(),
       // ignore: prefer_initializing_formals
       _edgeSynth = edgeSynth,
       // ignore: prefer_initializing_formals
       _openAiSynth = openAiSynth {
    assert(
      provider == TtsProvider.edge || provider == TtsProvider.openaiCompatible,
      'OnlineTtsEngine 只支持 edge / openaiCompatible',
    );
  }

  /// 服务来源（仅 edge / openaiCompatible）。
  final TtsProvider provider;

  /// 缓存总大小上限（字节）；超出时按修改时间删除最旧文件（测试可注入小值）。
  final int maxCacheBytes;

  final EdgeTtsClient? _edgeClient;
  final OpenAiTtsClient? _openAiClient;
  final Future<String?> Function()? _apiKeyProvider;
  final String _openAiBaseUrl;
  final String _openAiModel;
  final Future<Directory> Function() _cacheDirectoryProvider;
  final TtsAudioPlayer _player;
  final EdgeTtsSynth? _edgeSynth;
  final OpenAiTtsSynth? _openAiSynth;

  static const String defaultEdgeVoice = 'zh-CN-XiaoxiaoNeural';
  static const String defaultOpenAiVoice = 'alloy';

  static Future<Directory> _defaultCacheDirectory() async {
    final temp = await getTemporaryDirectory();
    return Directory('${temp.path}${Platform.pathSeparator}tts_cache');
  }

  int _generation = 0;
  bool _disposed = false;

  @override
  SpeechEngineKind get kind => SpeechEngineKind.online;

  @override
  Future<bool> isAvailable() async {
    if (_disposed) return false;
    if (provider == TtsProvider.edge) return true;
    if (_openAiBaseUrl.isEmpty) return false;
    if (_openAiModel.isEmpty) return false;
    if (_apiKeyProvider != null) {
      try {
        final key = await _apiKeyProvider();
        if (key == null || key.trim().isEmpty) return false;
      } catch (_) {
        return false;
      }
      return true;
    }
    // 外部注入的客户端 / 合成函数视为已完成配置。
    return _openAiSynth != null || _openAiClient != null;
  }

  /// 把传入的 voiceId 解析为实际发给远端的 voice 名。
  ///
  /// Edge：`edge:<ShortName>` 取 ShortName；音色池 id 走默认映射；空回退晓晓；
  /// 裸 ShortName（含 `-` 且无 `:`）原样使用；其他未知值回退晓晓。
  /// OpenAI：`openai:<voice>` 取 `<voice>`；池 id 映射（旁白 nova / 男 onyx /
  /// 女 shimmer / 童 fable / 年长 echo）；空或未知回退 alloy。
  String resolveVoiceName(String? voiceId) {
    final raw = (voiceId ?? '').trim();
    if (provider == TtsProvider.openaiCompatible) {
      if (raw.toLowerCase().startsWith('openai:')) {
        final value = raw.substring('openai:'.length).trim();
        return value.isEmpty ? defaultOpenAiVoice : value;
      }
      final kind = voiceKindForPoolId(raw);
      if (kind != null) return _openAiVoiceForKind(kind);
      return defaultOpenAiVoice;
    }
    if (raw.toLowerCase().startsWith('edge:')) {
      final value = raw.substring('edge:'.length).trim();
      if (value.isNotEmpty) return value;
    }
    final kind = voiceKindForPoolId(raw);
    if (kind != null) return defaultEdgeVoiceForVoiceKind(kind);
    if (raw.isEmpty) return defaultEdgeVoice;
    if (raw.contains('-') &&
        !raw.contains(':') &&
        raw.toLowerCase().startsWith('zh-')) {
      return raw;
    }
    return defaultEdgeVoice;
  }

  /// 音色池 id → [VoiceKind]；未知返回 null。
  static VoiceKind? voiceKindForPoolId(String id) {
    for (final kind in VoiceKind.values) {
      if (kind.name == id) return kind;
    }
    return null;
  }

  static String _openAiVoiceForKind(VoiceKind kind) {
    switch (kind) {
      case VoiceKind.narrator:
        return 'nova';
      case VoiceKind.maleAdult:
        return 'onyx';
      case VoiceKind.femaleAdult:
        return 'shimmer';
      case VoiceKind.child:
        return 'fable';
      case VoiceKind.elder:
        return 'echo';
    }
  }

  /// 缓存 key：区分端点/模型/音色与参与合成的参数。
  ///
  /// - Edge：`edge|voiceName|rate|pitch|text`
  /// - OpenAI 兼容：`openai|baseUrl|model|voiceName|text`
  ///   （该端点不使用 rate/pitch，不计入键，避免同请求重复合成）。
  String cacheKey({
    required String voiceName,
    required double rate,
    required double pitch,
    required String text,
  }) {
    final material = provider == TtsProvider.openaiCompatible
        ? 'openai|$_openAiBaseUrl|$_openAiModel|$voiceName|$text'
        : 'edge|$voiceName|$rate|$pitch|$text';
    return sha256.convert(utf8.encode(material)).toString();
  }

  @override
  Future<void> speak({
    required String text,
    required double pitch,
    required double rate,
    required void Function() onDone,
    void Function(Object error)? onError,
    String? voiceId,
  }) async {
    if (_disposed) return;
    final token = ++_generation;
    await _stopPlayerQuietly();
    if (_disposed || token != _generation) return;

    var errorDelivered = false;
    void deliverError(Object error) {
      if (errorDelivered) return;
      errorDelivered = true;
      if (_disposed || token != _generation) return;
      onError?.call(error);
    }

    try {
      final voiceName = resolveVoiceName(voiceId);
      final key = cacheKey(
        voiceName: voiceName,
        rate: rate,
        pitch: pitch,
        text: text,
      );
      final dir = await _cacheDirectoryProvider();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      if (_disposed || token != _generation) return;
      final file = File('${dir.path}${Platform.pathSeparator}$key.mp3');
      var hit = false;
      try {
        hit = await file.exists() && await file.length() > 0;
      } catch (_) {
        hit = false;
      }
      if (hit) {
        try {
          await file.setLastModified(DateTime.now());
        } catch (_) {}
      } else {
        final bytes = await _synthesize(
          text: text,
          voiceName: voiceName,
          rate: rate,
          pitch: pitch,
        );
        if (_disposed || token != _generation) return;
        final part = File('${file.path}.$token.part');
        try {
          await part.writeAsBytes(bytes, flush: true);
          await part.rename(file.path);
        } catch (_) {
          try {
            if (await part.exists()) await part.delete();
          } catch (_) {}
          rethrow;
        }
        unawaited(_pruneCache(dir, keepPath: file.path));
      }
      if (_disposed || token != _generation) return;
      await _player.playFile(
        file.path,
        onComplete: () {
          if (_disposed || token != _generation) return;
          onDone();
        },
        onError: (Object error) {
          deliverError(error);
        },
      );
    } catch (e) {
      deliverError(e);
    }
  }

  Future<List<int>> _synthesize({
    required String text,
    required String voiceName,
    required double rate,
    required double pitch,
  }) async {
    if (provider == TtsProvider.openaiCompatible) {
      final synth = _openAiSynth;
      if (synth != null) {
        final bytes = await synth(text: text, voiceId: voiceName);
        return _toIntList(bytes);
      }
      final client = _openAiClient ??
          OpenAiTtsClient(
            baseUrl: _openAiBaseUrl,
            model: _openAiModel,
            apiKeyProvider: _apiKeyProvider == null
                ? null
                : () async => (await _apiKeyProvider()) ?? '',
          );
      final bytes = await client.synthesize(text: text, voiceId: voiceName);
      return _toIntList(bytes);
    }
    final synth = _edgeSynth;
    if (synth != null) {
      final bytes = await synth(
        text: text,
        voice: voiceName,
        rate: rate,
        pitch: pitch,
      );
      return _toIntList(bytes);
    }
    final client = _edgeClient ?? EdgeTtsClient();
    final bytes = await client.synthesize(
      text: text,
      voice: voiceName,
      rate: rate,
      pitch: pitch,
    );
    return _toIntList(bytes);
  }

  static List<int> _toIntList(List<int> bytes) {
    if (bytes.isEmpty) {
      throw StateError('在线语音返回了空音频');
    }
    return bytes;
  }

  /// 按修改时间清理缓存：总大小超过 [maxCacheBytes] 时删除最旧文件
  /// （当前刚写入的 [keepPath] 不删）。
  Future<void> _pruneCache(Directory dir, {required String keepPath}) async {
    try {
      final entries = <({File file, int size, DateTime modified})>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final path = entity.path;
        if (!path.toLowerCase().endsWith('.mp3')) continue;
        try {
          final stat = await entity.stat();
          entries.add((
            file: entity,
            size: stat.size,
            modified: stat.modified,
          ));
        } catch (_) {}
      }
      var total = entries.fold<int>(0, (sum, e) => sum + e.size);
      if (total <= maxCacheBytes) return;
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in entries) {
        if (total <= maxCacheBytes) break;
        if (entry.file.path == keepPath) continue;
        try {
          await entry.file.delete();
          total -= entry.size;
        } catch (_) {}
      }
    } catch (_) {
      // 清理失败不影响播放。
    }
  }

  Future<void> _stopPlayerQuietly() async {
    try {
      await _player.stop();
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    _generation++;
    await _stopPlayerQuietly();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    await _stopPlayerQuietly();
    try {
      await _player.dispose();
    } catch (_) {}
  }
}
