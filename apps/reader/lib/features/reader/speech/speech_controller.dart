/// 朗读状态机：章节切片 → 逐句播放 → 自动下一章请求。
///
/// 只消费 [start] 传入的章节正文，不自行加载章节；角色名册与覆盖由
/// [CastStore] 持久化。引擎异步回调通过 generation token 丢弃过期结果。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'cast_models.dart';
import 'cast_resolver.dart';
import 'cast_store.dart';
import 'tts_engine.dart';

/// 播放状态。
enum SpeechPlaybackState { idle, playing, paused, buffering }

/// 朗读控制器。
///
/// 策略说明：
/// - [pause] 递增 generation 并停止引擎，保留 [currentIndex]；[resume] 从当前句
///   开头重播（不保留句中位置）。
/// - [setRate] 不打断当前句，新语速从下一句起生效。
/// - [overrideSpeaker] / [updateCast] 只更新数据不重播当前句；若改的是当前句，
///   当前句继续用旧音色播完，新音色从下一句生效（当前句被 next/previous/jump
///   重播时也会使用新音色）。
/// - [previewVoice] 不改变 state/currentIndex；若当时正在播放，试听结束后重播
///   当前句。
class SpeechController extends ChangeNotifier {
  SpeechController({
    required this.castStore,
    required String bookId,
    this.resolver = const CastResolver(),
    TtsEngine? systemEngine,
    TtsEngine? fallbackEngine,
    double initialRate = 1.0,
    bool initialAutoNextChapter = true,
    Duration Function(int length, double rate)? completionTimeout,
  }) : _bookId = bookId,
       _systemEngine = systemEngine,
       _fallback = fallbackEngine ?? SilentTtsEngine(),
       _completionTimeout = completionTimeout ?? _defaultCompletionTimeout,
       _rate = _normalizeRate(initialRate),
       _autoNextChapter = initialAutoNextChapter,
       _cast = CastDocument.empty(bookId),
       _engineKind = systemEngine?.kind ?? SpeechEngineKind.silentFollow;

  /// 角色文档存储（只读公开）。
  final CastStore castStore;
  final String _bookId;
  /// 角色解析器（只读公开）。
  final CastResolver resolver;
  final TtsEngine? _systemEngine;
  final TtsEngine _fallback;

  /// 完成看门狗的超时估算：入参为文本长度与生效语速（已乘 rateMul）。
  final Duration Function(int length, double rate) _completionTimeout;

  SpeechPlaybackState _state = SpeechPlaybackState.idle;
  SpeechEngineKind _engineKind;
  String? _statusMessage;
  CastDocument _cast;
  bool _castLoaded = false;
  /// cast 版本号：overrideSpeaker / updateCast 每次修改递增，用于丢弃过期的
  /// 异步 load 结果并保证保存以最新内存 cast 为准。
  int _castVersion = 0;
  List<SpeechSegment> _segments = const <SpeechSegment>[];
  String _content = '';
  int _chapterIndex = 0;
  int _currentIndex = 0;
  double _rate;
  bool _autoNextChapter;
  int _generation = 0;
  TtsEngine? _engine;
  bool _disposed = false;

  /// 每次 speak 的序号：用于让上一句的看门狗 / 回调失效。
  int _speakSeq = 0;

  /// 完成看门狗：超过估算时长仍未收到 onDone/onError 则停止并复位为 idle。
  Timer? _watchdog;

  /// 本章读完且 [autoNextChapter] 为 true 时请求加载下一章；参数为下一章序号。
  /// 页面加载完成后调用 [start] 继续。未注册时读完置 idle。
  void Function(int chapterIndex)? onRequestChapter;

  /// 当前句变化时回调（start 定位、自动推进、next/previous/jump），供页面翻页/高亮。
  ValueChanged<SpeechSegment?>? onCurrentSegmentChanged;

  // ---------------------------------------------------------------------------
  // 公开状态
  // ---------------------------------------------------------------------------

  SpeechPlaybackState get state => _state;

  bool get isPlaying => _state == SpeechPlaybackState.playing;

  SpeechEngineKind get engineKind => _engineKind;

  String? get statusMessage => _statusMessage;

  CastDocument get cast => _cast;

  List<SpeechSegment> get segments => _segments;

  int get chapterIndex => _chapterIndex;

  int get currentIndex => _currentIndex;

  SpeechSegment? get currentSegment {
    if (_currentIndex < 0 || _currentIndex >= _segments.length) return null;
    return _segments[_currentIndex];
  }

  double get rate => _rate;

  bool get autoNextChapter => _autoNextChapter;

  bool get hasContent => _segments.isNotEmpty;

  // ---------------------------------------------------------------------------
  // 音色
  // ---------------------------------------------------------------------------

  /// 该句使用的音色：speakerId 为空用旁白，否则 resolver.resolveVoice。
  VoiceProfile voiceFor(SpeechSegment s) {
    final speakerId = s.speakerId;
    if (speakerId == null || speakerId.trim().isEmpty) {
      return defaultVoiceFor(VoiceKind.narrator);
    }
    return resolver.resolveVoice(_cast, speakerId);
  }

  /// 把当前语速与音色 rateMul 相乘并夹在 0.5..2.0。
  double rateForVoice(VoiceProfile voice) => _clampRate(_rate * voice.rateMul);

  // ---------------------------------------------------------------------------
  // 控制
  // ---------------------------------------------------------------------------

  /// 开始朗读某章：先停当前播放，加载/分析角色，定位起点并播放。
  Future<void> start({
    required int chapterIndex,
    required String content,
    int fromCharOffset = 0,
  }) async {
    if (_disposed) return;
    final token = ++_generation;
    _cancelWatchdog();
    _speakSeq++;
    await _stopEngineQuietly();
    if (_disposed || token != _generation) return;

    _state = SpeechPlaybackState.idle;
    _statusMessage = null;
    notifyListeners();

    if (!_castLoaded) {
      final versionBefore = _castVersion;
      CastDocument loaded;
      try {
        loaded = await castStore.load(_bookId);
      } catch (_) {
        loaded = CastDocument.empty(_bookId);
      }
      if (_disposed || token != _generation) return;
      // 加载期间若有 updateCast / overrideSpeaker 修改（版本变化）或已由面板
      // 更新过（_castLoaded），丢弃旧名册，继续使用当前内存 cast。
      if (versionBefore == _castVersion && !_castLoaded) {
        _cast = loaded.bookId == _bookId
            ? loaded
            : loaded.copyWith(bookId: _bookId);
      }
      _castLoaded = true;
    }
    if (_disposed || token != _generation) return;

    final analysis = resolver.analyze(
      content: content,
      chapterIndex: chapterIndex,
      cast: _cast,
    );
    if (_disposed || token != _generation) return;

    final previousCast = _cast;
    _content = content;
    _chapterIndex = chapterIndex;
    _segments = analysis.segments;
    _cast = analysis.cast;
    _castLoaded = true;
    if (analysis.cast != previousCast) {
      await _saveLatestCast();
      if (_disposed || token != _generation) return;
    }

    _currentIndex = _segmentIndexForOffset(fromCharOffset);

    final TtsEngine engine;
    var degraded = false;
    final system = _systemEngine;
    if (system != null) {
      var available = false;
      try {
        available = await system.isAvailable();
      } catch (_) {
        available = false;
      }
      if (_disposed || token != _generation) return;
      if (available) {
        engine = system;
      } else {
        engine = _fallback;
        degraded = true;
      }
    } else {
      engine = _fallback;
    }
    _engine = engine;
    _engineKind = engine.kind;
    _statusMessage = degraded ? degradedEngineMessage : null;

    if (_segments.isEmpty) {
      _state = SpeechPlaybackState.idle;
      notifyListeners();
      return;
    }
    _state = SpeechPlaybackState.playing;
    notifyListeners();
    _emitCurrentSegmentChanged();
    await _playCurrent(token);
  }

  /// 暂停：停止当前句并保留位置；继续时从当前句重播。
  Future<void> pause() async {
    if (_disposed) return;
    if (_state != SpeechPlaybackState.playing) return;
    _generation++;
    _cancelWatchdog();
    _speakSeq++;
    _state = SpeechPlaybackState.paused;
    notifyListeners();
    await _stopEngineQuietly();
  }

  /// 继续：从当前句开头重播。
  Future<void> resume() async {
    if (_disposed) return;
    if (_state != SpeechPlaybackState.paused) return;
    if (_segments.isEmpty) {
      _state = SpeechPlaybackState.idle;
      notifyListeners();
      return;
    }
    final token = ++_generation;
    _state = SpeechPlaybackState.playing;
    notifyListeners();
    await _playCurrent(token);
  }

  /// 停止：回到 idle，保留 segments/cast/currentIndex。
  Future<void> stop() async {
    if (_disposed) return;
    _generation++;
    _cancelWatchdog();
    _speakSeq++;
    _state = SpeechPlaybackState.idle;
    notifyListeners();
    await _stopEngineQuietly();
  }

  /// 下一句并播放；当前已是最后一句时按读完处理（请求下一章或 idle）。
  Future<void> nextSentence() async {
    if (_disposed || _segments.isEmpty) return;
    if (_currentIndex + 1 >= _segments.length) {
      final token = ++_generation;
      _cancelWatchdog();
      _speakSeq++;
      await _stopEngineQuietly();
      if (_disposed || token != _generation) return;
      _finishChapter(token);
      return;
    }
    await _moveTo(_currentIndex + 1);
  }

  /// 上一句并播放；已在第一句时重播当前句。
  Future<void> previousSentence() async {
    if (_disposed || _segments.isEmpty) return;
    await _moveTo(_currentIndex > 0 ? _currentIndex - 1 : 0);
  }

  /// 跳到指定句并播放（越界夹到首尾）。
  Future<void> jumpToSegment(int index) async {
    if (_disposed || _segments.isEmpty) return;
    await _moveTo(index);
  }

  /// 设置语速（夹在 0.5..2.0）；不打断当前句，从下一句起生效。
  void setRate(double value) {
    if (_disposed) return;
    if (value.isNaN) return;
    final next = _clampRate(value);
    if (next == _rate) return;
    _rate = next;
    notifyListeners();
  }

  void setAutoNextChapter(bool value) {
    if (_disposed) return;
    if (_autoNextChapter == value) return;
    _autoNextChapter = value;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // 角色覆盖与音色面板
  // ---------------------------------------------------------------------------

  /// 人工指定某句归属：写覆盖（含 fnv1a32 段哈希）并持久化，更新该句
  /// speakerId 与 confidence=1.0。正在播且改的是当前句时不重播，从下一句生效。
  Future<void> overrideSpeaker(int segmentIndex, String? speakerId) async {
    if (_disposed) return;
    if (segmentIndex < 0 || segmentIndex >= _segments.length) return;
    final normalized =
        (speakerId == null || speakerId.trim().isEmpty) ? null : speakerId.trim();
    final segment = _segments[segmentIndex];
    final hash = fnv1a32OfRange(_content, segment.start, segment.end);
    _cast = _cast.setOverride(
      CastOverride(
        chapterIndex: _chapterIndex,
        start: segment.start,
        end: segment.end,
        hash: hash,
        speakerId: normalized,
      ),
    );
    _castVersion++;
    final next = List<SpeechSegment>.of(_segments);
    next[segmentIndex] = segment.copyWith(
      speakerId: normalized,
      clearSpeakerId: normalized == null,
      confidence: 1.0,
    );
    _segments = List<SpeechSegment>.unmodifiable(next);
    notifyListeners();
    await _saveLatestCast();
  }

  /// 面板修改角色（音色/名称/别名/类型）后替换并保存 cast；新音色从下一句
  /// 起生效，不重播当前句。
  Future<void> updateCast(CastDocument next) async {
    if (_disposed) return;
    final doc = next.bookId == _bookId ? next : next.copyWith(bookId: _bookId);
    _cast = doc;
    _castLoaded = true;
    _castVersion++;
    notifyListeners();
    await _saveLatestCast();
  }

  /// 试听某角色音色：朗读「你好，我是<角色名>。」；不改变 state/currentIndex，
  /// 失败静默设 statusMessage。正在播放时试听结束会重播当前句。
  ///
  /// 尚未 [start] 且系统引擎不可用时降级到静音跟读并提示，不改 state/currentIndex。
  Future<void> previewVoice(String? speakerId) async {
    if (_disposed) return;
    final TtsEngine previewEngine;
    final current = _engine;
    if (current != null) {
      previewEngine = current;
    } else {
      final resolved = await _resolvePreviewEngine();
      if (_disposed) return;
      previewEngine = resolved.engine;
      if (resolved.degraded) {
        _engineKind = previewEngine.kind;
        _statusMessage = degradedEngineMessage;
        notifyListeners();
      }
    }
    if (_disposed) return;
    final voice = resolver.resolveVoice(_cast, speakerId);
    final name = _cast.speakerLabel(speakerId);
    final wasPlaying = _state == SpeechPlaybackState.playing;
    final token = ++_generation;
    _cancelWatchdog();
    _speakSeq++;
    void recoverAfterPreview() {
      if (_disposed) return;
      if (!wasPlaying) return;
      if (_state != SpeechPlaybackState.playing) return;
      if (token != _generation) return;
      final nextToken = ++_generation;
      unawaited(_playCurrent(nextToken));
    }
    try {
      await previewEngine.speak(
        text: '你好，我是$name。',
        pitch: voice.pitch,
        rate: rateForVoice(voice),
        onDone: () {
          if (token != _generation) return;
          recoverAfterPreview();
        },
        onError: (Object error) {
          if (_disposed || token != _generation) return;
          _statusMessage = '试听失败：$error';
          notifyListeners();
          recoverAfterPreview();
        },
      );
    } catch (e) {
      if (_disposed) return;
      _statusMessage = '试听失败：$e';
      notifyListeners();
      recoverAfterPreview();
    }
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  Future<void> _moveTo(int index) async {
    final clamped = index < 0
        ? 0
        : (index >= _segments.length ? _segments.length - 1 : index);
    final token = ++_generation;
    _cancelWatchdog();
    _speakSeq++;
    final changed = clamped != _currentIndex;
    _currentIndex = clamped;
    await _stopEngineQuietly();
    if (_disposed || token != _generation) return;
    _state = SpeechPlaybackState.playing;
    notifyListeners();
    if (changed) _emitCurrentSegmentChanged();
    await _playCurrent(token);
  }

  Future<void> _playCurrent(int token) async {
    if (_disposed || token != _generation) return;
    if (_state != SpeechPlaybackState.playing) return;
    final engine = _engine;
    if (engine == null) return;
    if (_currentIndex < 0 || _currentIndex >= _segments.length) return;
    _cancelWatchdog();
    final speakId = ++_speakSeq;
    final segment = _segments[_currentIndex];
    final voice = voiceFor(segment);
    final effectiveRate = rateForVoice(voice);
    try {
      await engine.speak(
        text: segment.text,
        pitch: voice.pitch,
        rate: effectiveRate,
        onDone: () {
          if (_disposed || token != _generation) return;
          if (_state != SpeechPlaybackState.playing) return;
          if (_speakSeq != speakId) return;
          _cancelWatchdog();
          _handleSegmentDone(token);
        },
        onError: (Object error) {
          if (_disposed || token != _generation) return;
          if (_state != SpeechPlaybackState.playing) return;
          if (_speakSeq != speakId) return;
          _failPlayback(engineErrorStatusMessage);
        },
      );
    } catch (e) {
      if (_disposed || token != _generation) return;
      if (_speakSeq != speakId) return;
      _cancelWatchdog();
      _speakSeq++;
      _state = SpeechPlaybackState.idle;
      _statusMessage = '朗读失败：$e';
      notifyListeners();
      return;
    }
    if (_disposed || token != _generation) return;
    if (_state != SpeechPlaybackState.playing) return;
    // 完成信号可能已在 speak 内同步到达（此时 _speakSeq 已变），不再为旧句布防。
    if (_speakSeq != speakId) return;
    final timeout = _completionTimeout(segment.text.length, effectiveRate);
    _watchdog = Timer(timeout, () {
      _watchdog = null;
      if (_disposed || token != _generation) return;
      if (_state != SpeechPlaybackState.playing) return;
      if (_speakSeq != speakId) return;
      _failPlayback(timeoutStatusMessage);
    });
  }

  /// 引擎错误 / 完成看门狗超时：取消看门狗、复位 idle 并停止引擎，不再推进。
  void _failPlayback(String message) {
    if (_disposed) return;
    _cancelWatchdog();
    _speakSeq++;
    _generation++;
    _state = SpeechPlaybackState.idle;
    _statusMessage = message;
    notifyListeners();
    unawaited(_stopEngineQuietly());
  }

  void _cancelWatchdog() {
    _watchdog?.cancel();
    _watchdog = null;
  }

  /// 按 start <= offset < end 命中段；未命中取 start <= offset 的最后一段；
  /// offset 在首段前或无段时取首段（0）。
  int _segmentIndexForOffset(int offset) {
    if (_segments.isEmpty) return 0;
    if (offset <= 0) return 0;
    for (var i = 0; i < _segments.length; i++) {
      final segment = _segments[i];
      if (segment.start <= offset && offset < segment.end) return i;
    }
    var last = -1;
    for (var i = 0; i < _segments.length; i++) {
      if (_segments[i].start <= offset) last = i;
    }
    return last < 0 ? 0 : last;
  }

  /// 保存当前内存 cast；若保存期间版本又变（面板继续编辑），继续保存最新值，
  /// 保证最终落盘以最新 cast 为准。
  Future<void> _saveLatestCast() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final version = _castVersion;
      final snapshot = _cast;
      try {
        await castStore.save(snapshot);
      } catch (_) {}
      if (version == _castVersion) return;
    }
  }

  void _handleSegmentDone(int token) {
    if (_disposed || token != _generation) return;
    if (_state != SpeechPlaybackState.playing) return;
    if (_currentIndex + 1 < _segments.length) {
      _currentIndex++;
      notifyListeners();
      _emitCurrentSegmentChanged();
      unawaited(_playCurrent(token));
    } else {
      _finishChapter(token);
    }
  }

  void _finishChapter(int token) {
    if (_disposed || token != _generation) return;
    final callback = onRequestChapter;
    if (_autoNextChapter && callback != null) {
      _state = SpeechPlaybackState.buffering;
      notifyListeners();
      callback(_chapterIndex + 1);
    } else {
      _state = SpeechPlaybackState.idle;
      notifyListeners();
    }
  }

  Future<void> _stopEngineQuietly() async {
    final engine = _engine;
    if (engine == null) return;
    try {
      await engine.stop();
    } catch (_) {}
  }

  Future<({TtsEngine engine, bool degraded})> _resolvePreviewEngine() async {
    final system = _systemEngine;
    if (system != null) {
      var available = false;
      try {
        available = await system.isAvailable();
      } catch (_) {}
      if (available) return (engine: system, degraded: false);
      return (engine: _fallback, degraded: true);
    }
    return (engine: _fallback, degraded: false);
  }

  void _emitCurrentSegmentChanged() {
    if (_disposed) return;
    final callback = onCurrentSegmentChanged;
    if (callback != null) callback(currentSegment);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _cancelWatchdog();
    _speakSeq++;
    _state = SpeechPlaybackState.idle;
    unawaited(_shutdownEngines());
    super.dispose();
  }

  Future<void> _shutdownEngines() async {
    final engine = _engine;
    if (engine != null) {
      try {
        await engine.stop();
      } catch (_) {}
    }
    // 释放所有引擎：systemEngine 由页面创建后交给本控制器，fallback 无论自建还是
    // 传入都归本控制器释放；按实例去重避免同一引擎被 dispose 两次。
    final released = <TtsEngine>[];
    Future<void> release(TtsEngine target) async {
      if (released.any((item) => identical(item, target))) return;
      released.add(target);
      try {
        await target.dispose();
      } catch (_) {}
    }

    final system = _systemEngine;
    if (system != null) await release(system);
    await release(_fallback);
  }
}

/// 引擎错误后的通用中文提示。
const String engineErrorStatusMessage = '朗读出错，已停止';

/// 完成看门狗超时后的中文提示。
const String timeoutStatusMessage = '朗读超时，已停止';

/// 降级到静音跟读时的中文提示。
const String degradedEngineMessage = '本机无可用中文语音，已切换静音跟读';

/// 默认完成超时估算：`文本长度 * 400ms / rate + 8s`，最短 5s。
Duration _defaultCompletionTimeout(int length, double rate) {
  final safeRate = (rate.isFinite && rate > 0) ? rate : 1.0;
  final rawMs = length * 400 / safeRate + 8000;
  final ms = rawMs.isFinite ? rawMs.ceil() : 8000 + 5000;
  return Duration(milliseconds: ms < 5000 ? 5000 : ms);
}

double _clampRate(double value) {
  if (value.isNaN) return 1.0;
  if (value < 0.5) return 0.5;
  if (value > 2.0) return 2.0;
  return value;
}

double _normalizeRate(double value) {
  if (value.isNaN) return 1.0;
  return _clampRate(value);
}
