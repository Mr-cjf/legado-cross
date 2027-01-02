/// 离线 TTS 引擎：基于 sherpa_onnx（VITS 多说话人）+ 本地 WAV 缓存 + audioplayers 播放。
///
/// 运行模型在独立常驻 isolate 中加载与合成（FFI 生成会阻塞数秒），
/// 通过消息队列串行处理请求；引擎侧用代际 token 丢弃过期结果。
/// 真实模型未安装时 [OfflineTtsEngine.isAvailable] 返回 false，由控制器降级。
/// 注：本实现依赖 dart:io 与本地动态库，不支持 Web 目标。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'offline_voice_store.dart';
import 'tts_engine.dart';

/// 离线合成运行时抽象（便于单测替换）。
abstract class OfflineTtsRuntime {
  /// 加载 [modelDir] 下的模型（幂等）。
  Future<void> load(String modelDir);

  /// 以 [speakerId] / [speed] 合成 [text]，返回完整 WAV（16bit mono PCM）字节。
  Future<Uint8List> synthesizeWav({
    required String text,
    required int speakerId,
    required double speed,
  });

  /// 释放运行时资源。
  Future<void> dispose();
}

/// 轻量播放器抽象（独立于其它模块的播放器接口）。
abstract class OfflineTtsAudioPlayer {
  /// 播放 WAV 文件，直到播放完成、被 [stop] 或出错。
  Future<void> playFile(String filePath);

  /// 停止当前播放。
  Future<void> stop();

  /// 释放播放器。
  Future<void> dispose();
}

/// 基于 audioplayers 的本地文件播放器。
class AudioplayersOfflinePlayer implements OfflineTtsAudioPlayer {
  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<void>? _completeSub;
  Completer<void>? _done;

  @override
  Future<void> playFile(String filePath) async {
    _completeDone();
    final done = Completer<void>();
    _done = done;
    _completeSub ??= _player.onPlayerComplete.listen((_) => _completeDone());
    await _player.play(DeviceFileSource(filePath));
    await done.future;
  }

  void _completeDone() {
    final done = _done;
    _done = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  @override
  Future<void> stop() async {
    _completeDone();
    await _player.stop();
  }

  @override
  Future<void> dispose() async {
    _completeDone();
    await _completeSub?.cancel();
    _completeSub = null;
    await _player.dispose();
  }
}

/// 把 [-1, 1] 的 float 样本编码为 16bit mono PCM WAV。
Uint8List encodePcm16Wav(Float32List samples, int sampleRate) {
  final dataLength = samples.length * 2;
  final out = Uint8List(44 + dataLength);
  final bd = ByteData.sublistView(out);
  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      out[offset + i] = text.codeUnitAt(i);
    }
  }

  ascii(0, 'RIFF');
  bd.setUint32(4, 36 + dataLength, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little); // PCM
  bd.setUint16(22, 1, Endian.little); // mono
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * 2, Endian.little);
  bd.setUint16(32, 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  bd.setUint32(40, dataLength, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    final value = samples[i];
    final clamped = value.isFinite ? value.clamp(-1.0, 1.0) : 0.0;
    bd.setInt16(44 + i * 2, (clamped * 32767).round(), Endian.little);
  }
  return out;
}

/// sherpa_onnx 实现的离线运行时。
///
/// 模型加载与合成在常驻后台 isolate 中执行（FFI 调用阻塞，不占 UI isolate）；
/// 每个 isolate 内单独初始化 sherpa 绑定。
class SherpaOfflineTtsRuntime implements OfflineTtsRuntime {
  SherpaOfflineTtsRuntime({
    this.requestTimeout = const Duration(seconds: 120),
  });

  /// 单次 load/synth 请求的超时；超时后丢弃并重启工作 isolate，避免永久堵队列。
  final Duration requestTimeout;

  SendPort? _worker;
  ReceivePort? _receivePort;
  Isolate? _isolate;
  Future<void>? _workerInit;
  final List<Completer<List<Object?>>> _waiters = <Completer<List<Object?>>>[];
  bool _disposed = false;

  /// 探测原生库是否可用（不加载模型）。
  static Future<bool> isSupported() async {
    if (kIsWeb) return false;
    try {
      await sherpa.initBindingsAsync();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _ensureWorker() => _workerInit ??= _startWorker();

  Future<void> _startWorker() async {
    final rp = ReceivePort();
    final ready = Completer<SendPort>();
    rp.listen(
      (message) {
        if (message is SendPort) {
          if (!ready.isCompleted) ready.complete(message);
          return;
        }
        if (message is List) {
          if (_waiters.isNotEmpty) {
            _waiters.removeAt(0).complete(message.cast<Object?>());
          }
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _failAll(error);
        if (!ready.isCompleted) ready.completeError(error);
      },
      onDone: () {
        final error = StateError('离线语音合成线程已退出');
        _failAll(error);
        if (!ready.isCompleted) ready.completeError(error);
      },
    );
    try {
      final spawned = await Isolate.spawn<SendPort>(
        _sherpaTtsWorkerMain,
        rp.sendPort,
        debugName: 'sherpa-offline-tts',
      );
      _isolate = spawned;
      _worker = await ready.future;
      _receivePort = rp;
    } catch (e) {
      final spawned = _isolate;
      _isolate = null;
      try {
        spawned?.kill(priority: Isolate.immediate);
      } catch (_) {}
      rp.close();
      _workerInit = null;
      rethrow;
    }
  }

  void _failAll(Object error) {
    final pending = List<Completer<List<Object?>>>.of(_waiters);
    _waiters.clear();
    for (final waiter in pending) {
      if (!waiter.isCompleted) waiter.completeError(error);
    }
  }

  Future<List<Object?>> _request(List<Object?> message) async {
    if (_disposed) throw StateError('离线语音运行时已释放');
    await _ensureWorker();
    final worker = _worker;
    if (worker == null) throw StateError('离线语音合成线程未就绪');
    final completer = Completer<List<Object?>>();
    _waiters.add(completer);
    worker.send(message);
    final List<Object?> response;
    try {
      response = await completer.future.timeout(requestTimeout);
    } on TimeoutException {
      _waiters.remove(completer);
      _resetWorker();
      throw TimeoutException('离线语音请求超时', requestTimeout);
    }
    if (response.length > 2 && response[2] != null) {
      throw StateError('${response[2]}');
    }
    return response;
  }

  /// 放弃当前 worker（超时后响应顺序已不可信）：杀掉 isolate、关闭端口并
  /// 让所有等待者立即失败；下次请求会重新启动 worker 并重新加载模型。
  void _resetWorker() {
    final isolate = _isolate;
    _isolate = null;
    try {
      isolate?.kill(priority: Isolate.immediate);
    } catch (_) {}
    final rp = _receivePort;
    _receivePort = null;
    try {
      rp?.close();
    } catch (_) {}
    _worker = null;
    _workerInit = null;
    _failAll(StateError('离线语音合成线程已重启'));
  }

  @override
  Future<void> load(String modelDir) async {
    if (kIsWeb) throw UnsupportedError('离线语音不支持 Web');
    await _request(<Object?>['load', modelDir]);
  }

  @override
  Future<Uint8List> synthesizeWav({
    required String text,
    required int speakerId,
    required double speed,
  }) async {
    final response = await _request(<Object?>[
      'synth',
      text,
      speakerId,
      speed,
    ]);
    final payload = response.length > 1 ? response[1] : null;
    if (payload is! Uint8List) throw StateError('离线语音合成未返回音频数据');
    return payload;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    final worker = _worker;
    if (worker != null) {
      // 直接发送退出消息（_request 在 disposed 后会拒绝），并等待确认。
      final completer = Completer<List<Object?>>();
      _waiters.add(completer);
      worker.send(<Object?>['quit']);
      try {
        await completer.future.timeout(const Duration(seconds: 3));
      } catch (_) {
        // 工作线程可能已退出或超时，下面统一强制收尾。
      }
    }
    _disposed = true;
    final isolate = _isolate;
    _isolate = null;
    try {
      isolate?.kill(priority: Isolate.immediate);
    } catch (_) {}
    _receivePort?.close();
    _receivePort = null;
    _worker = null;
    _workerInit = null;
    _failAll(StateError('离线语音运行时已释放'));
  }
}

/// 工作 isolate 入口：串行处理 load / synth / quit。
Future<void> _sherpaTtsWorkerMain(SendPort replyPort) async {
  final inbox = ReceivePort();
  replyPort.send(inbox.sendPort);
  sherpa.OfflineTts? tts;
  await for (final raw in inbox) {
    final msg = raw as List<Object?>;
    final type = msg[0] as String;
    if (type == 'load') {
      try {
        await sherpa.initBindingsAsync();
        final files = _locateSherpaModelFiles(msg[1] as String);
        tts?.free();
        tts = sherpa.OfflineTts(
          sherpa.OfflineTtsConfig(
            model: sherpa.OfflineTtsModelConfig(
              vits: sherpa.OfflineTtsVitsModelConfig(
                model: files.model,
                lexicon: files.lexicon,
                tokens: files.tokens,
              ),
              numThreads: 2,
            ),
            maxNumSentences: 2,
          ),
        );
        replyPort.send(<Object?>['load', null, null]);
      } catch (e) {
        replyPort.send(<Object?>['load', null, '$e']);
      }
    } else if (type == 'synth') {
      try {
        final engine = tts;
        if (engine == null) throw StateError('离线语音模型尚未加载');
        final audio = engine.generate(
          text: msg[1] as String,
          sid: msg[2] as int,
          speed: msg[3] as double,
        );
        if (audio.samples.isEmpty || audio.sampleRate <= 0) {
          throw StateError('离线语音合成未返回音频');
        }
        final wav = encodePcm16Wav(audio.samples, audio.sampleRate);
        replyPort.send(<Object?>['synth', wav, null]);
      } catch (e) {
        replyPort.send(<Object?>['synth', null, '$e']);
      }
    } else if (type == 'quit') {
      tts?.free();
      tts = null;
      inbox.close();
      replyPort.send(<Object?>['quit', null, null]);
      return;
    } else {
      replyPort.send(<Object?>[type, null, '未知指令：$type']);
    }
  }
}

class _SherpaModelFiles {
  const _SherpaModelFiles({
    required this.model,
    required this.tokens,
    required this.lexicon,
  });

  final String model;
  final String tokens;
  final String lexicon;
}

/// 在模型目录中定位 VITS 文件：`*.onnx`（优先 model.onnx）、tokens.txt、lexicon*.txt。
_SherpaModelFiles _locateSherpaModelFiles(String modelDir) {
  final dir = Directory(modelDir);
  if (!dir.existsSync()) throw StateError('模型目录不存在：$modelDir');
  String? model;
  String? tokens;
  String? lexicon;
  for (final file in dir.listSync(followLinks: false).whereType<File>()) {
    final name = _basename(file.path).toLowerCase();
    if (name == 'tokens.txt') {
      tokens = file.path;
    } else if (name.startsWith('lexicon') && name.endsWith('.txt')) {
      if (lexicon == null || name == 'lexicon.txt') lexicon = file.path;
    } else if (name.endsWith('.onnx')) {
      final isAux = name.contains('encoder') || name.contains('decoder');
      if (model == null || (!isAux && !_basename(model).toLowerCase().contains('model'))) {
        model = file.path;
      }
    }
  }
  if (model == null) throw StateError('模型目录缺少 *.onnx：$modelDir');
  if (tokens == null) throw StateError('模型目录缺少 tokens.txt：$modelDir');
  return _SherpaModelFiles(
    model: model,
    tokens: tokens,
    lexicon: lexicon ?? '',
  );
}

/// 离线朗读引擎：下载/安装好的模型 → 合成 WAV（带磁盘缓存）→ 播放。
class OfflineTtsEngine implements TtsEngine {
  OfflineTtsEngine({
    required OfflineVoiceStore store,
    required OfflineVoicePack pack,
    OfflineTtsRuntime Function()? runtimeFactory,
    OfflineTtsAudioPlayer Function()? playerFactory,
    Directory? cacheDir,
    int? voiceCount,
    this.maxCacheBytes = 200 * 1024 * 1024,
  }) : _store = store,
       _pack = pack,
       _customRuntime = runtimeFactory != null,
       _runtimeFactory = runtimeFactory ?? SherpaOfflineTtsRuntime.new,
       _playerFactory = playerFactory ?? AudioplayersOfflinePlayer.new,
       _cacheDir =
           cacheDir ??
           Directory(
             _joinPath(_joinPath(store.baseDir.path, 'tts_cache'), pack.id),
           ),
       _voiceCount = math.max(1, voiceCount ?? pack.voiceCount);

  final OfflineVoiceStore _store;
  final OfflineVoicePack _pack;
  final bool _customRuntime;
  final OfflineTtsRuntime Function() _runtimeFactory;
  final OfflineTtsAudioPlayer Function() _playerFactory;
  final Directory _cacheDir;
  final int _voiceCount;

  /// 离线 WAV 缓存总大小上限（字节）；超出时按修改时间删除最旧文件。
  final int maxCacheBytes;

  OfflineTtsRuntime? _runtime;
  String? _loadedDir;
  OfflineTtsAudioPlayer? _player;
  Future<void>? _loadFuture;
  int _generation = 0;
  bool _disposed = false;

  @override
  SpeechEngineKind get kind => SpeechEngineKind.offline;

  /// 已安装且运行时可用（不真正加载大模型；默认运行时只探测原生库可加载）。
  @override
  Future<bool> isAvailable() async {
    if (_disposed || kIsWeb) return false;
    final status = await _store.status(_pack);
    if (!status.installed || status.modelDir == null) return false;
    if (_customRuntime) return true;
    return SherpaOfflineTtsRuntime.isSupported();
  }

  /// 把池 id / `offline:` 语音标识解析为模型说话人序号（对说话人数取模）。
  int resolveSpeakerId(String? voiceId) {
    const aliases = <String, int>{
      'narrator': 0,
      'maleAdult': 1,
      'femaleAdult': 2,
      'child': 3,
      'elder': 4,
    };
    int? base;
    final raw = voiceId?.trim();
    if (raw != null && raw.isNotEmpty) {
      if (raw.startsWith('offline:')) {
        final suffix = raw.substring('offline:'.length).trim();
        final parsed = int.tryParse(suffix);
        base = parsed ?? aliases[suffix] ?? 0;
      } else if (raw.toLowerCase().startsWith('edge:') ||
          raw.toLowerCase().startsWith('openai:')) {
        // 在线音色 id 降级到离线时用稳定 hash 分散到可用说话人，
        // 避免所有角色都落到 speaker 0。
        return _fnv1a32(raw) % _voiceCount;
      } else {
        base = aliases[raw];
      }
    }
    final value = base ?? 0;
    return ((value % _voiceCount) + _voiceCount) % _voiceCount;
  }

  /// 缓存文件路径（key = sha256('offline|packId|speakerId|rate|pitch|text')）。
  Future<File> cacheFileFor({
    required String text,
    required int speakerId,
    required double rate,
    required double pitch,
  }) async {
    final key = sha256
        .convert(
          utf8.encode('offline|${_pack.id}|$speakerId|$rate|$pitch|$text'),
        )
        .toString();
    return File(_joinPath(_cacheDir.path, '$key.wav'));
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
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      if (token == _generation && !_disposed) onDone();
      return;
    }
    var settled = false;
    bool stale() => token != _generation || _disposed;
    try {
      final status = await _store.status(_pack);
      final modelDir = status.modelDir;
      if (!status.installed || modelDir == null) {
        throw StateError('离线语音包尚未安装');
      }
      if (stale()) return;
      final speakerId = resolveSpeakerId(voiceId);
      final speed = (rate.isFinite && rate > 0) ? rate : 1.0;
      final file = await _wavFor(
        text: trimmed,
        speakerId: speakerId,
        speed: speed,
        pitch: pitch,
        modelDir: modelDir,
        stale: stale,
      );
      if (stale() || file == null) return;
      final player = _player ??= _playerFactory();
      await player.playFile(file.path);
      if (stale() || settled) return;
      settled = true;
      onDone();
    } on _StaleGeneration {
      return;
    } catch (e) {
      if (stale() || settled) return;
      settled = true;
      onError?.call(e);
    }
  }

  Future<File?> _wavFor({
    required String text,
    required int speakerId,
    required double speed,
    required double pitch,
    required String modelDir,
    required bool Function() stale,
  }) async {
    final file = await cacheFileFor(
      text: text,
      speakerId: speakerId,
      rate: speed,
      pitch: pitch,
    );
    if (await file.exists()) {
      if (await file.length() > 44) {
        try {
          await file.setLastModified(DateTime.now());
        } catch (_) {}
        await _pruneCache(keepPath: file.path);
        return file;
      }
      try {
        await file.delete();
      } catch (_) {}
    }
    final runtime = _runtime ??= _runtimeFactory();
    await _ensureLoaded(runtime, modelDir);
    if (stale()) throw const _StaleGeneration();
    final wav = await runtime.synthesizeWav(
      text: text,
      speakerId: speakerId,
      speed: speed,
    );
    if (stale()) throw const _StaleGeneration();
    if (wav.length <= 44) throw StateError('离线语音合成返回了空音频');
    await _cacheDir.create(recursive: true);
    final tmp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await tmp.writeAsBytes(wav, flush: true);
    try {
      await tmp.rename(file.path);
    } catch (_) {
      // 并发写同一 key 时另一请求可能已写好：保留已有缓存，删除临时文件。
      if (await tmp.exists()) await tmp.delete();
      if (!await file.exists()) rethrow;
    }
    await _pruneCache(keepPath: file.path);
    return file;
  }

  /// 加载模型（幂等）。加载失败时清空缓存状态，下次 speak 可重试。
  Future<void> _ensureLoaded(OfflineTtsRuntime runtime, String modelDir) async {
    if (_loadedDir != modelDir || _loadFuture == null) {
      final future = runtime.load(modelDir);
      _loadedDir = modelDir;
      _loadFuture = future;
    }
    final pending = _loadFuture!;
    try {
      await pending;
    } catch (_) {
      if (identical(_loadFuture, pending)) {
        _loadFuture = null;
        _loadedDir = null;
      }
      rethrow;
    }
  }

  /// 缓存上限清理：按修改时间删除最旧 `.wav`（保留 [keepPath]），并清掉
  /// 残留的 `.tmp` / `.part` 临时文件。失败不影响朗读。
  Future<void> _pruneCache({required String keepPath}) async {
    try {
      if (!await _cacheDir.exists()) return;
      final entries = <({File file, int size, DateTime modified})>[];
      await for (final entity in _cacheDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final path = entity.path;
        final lower = path.toLowerCase();
        if (lower.endsWith('.tmp') || lower.endsWith('.part')) {
          if (path != keepPath) {
            try {
              await entity.delete();
            } catch (_) {}
          }
          continue;
        }
        if (!lower.endsWith('.wav')) continue;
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
      // 清理尽力而为，不影响播放。
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    final player = _player;
    if (player != null) await player.stop();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    try {
      await _player?.stop();
    } catch (_) {}
    try {
      await _player?.dispose();
    } catch (_) {}
    _player = null;
    try {
      await _runtime?.dispose();
    } catch (_) {}
    _runtime = null;
    _loadFuture = null;
    _loadedDir = null;
  }
}

class _StaleGeneration implements Exception {
  const _StaleGeneration();
}

String _joinPath(String a, String b) {
  if (a.endsWith(Platform.pathSeparator) || a.endsWith('/')) return '$a$b';
  return '$a${Platform.pathSeparator}$b';
}

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  return index < 0 ? normalized : normalized.substring(index + 1);
}

/// FNV-1a 32bit：把在线音色 id 稳定映射为 speaker 序号。
int _fnv1a32(String input) {
  var hash = 0x811c9dc5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash;
}
