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
import 'tts_settings.dart';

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
    TtsEngine? onlineEngine,
    TtsEngine? offlineEngine,
    TtsServiceSettings? initialServiceSettings,
    Future<TtsServiceSettings> Function()? serviceSettingsLoader,
    double initialRate = 1.0,
    bool initialAutoNextChapter = true,
    Duration Function(int length, double rate)? completionTimeout,
  }) : _bookId = bookId,
       _systemEngine = systemEngine,
       // ignore: prefer_initializing_formals
       _onlineEngine = onlineEngine,
       // ignore: prefer_initializing_formals
       _offlineEngine = offlineEngine,
       _fallback = fallbackEngine ?? SilentTtsEngine(),
       _completionTimeout = completionTimeout ?? _defaultCompletionTimeout,
       _serviceSettingsLoader = serviceSettingsLoader,
       _serviceSettings = initialServiceSettings ??
           const TtsServiceSettings(provider: TtsProvider.system),
       _serviceSettingsLoaded =
           initialServiceSettings != null || serviceSettingsLoader == null,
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
  final TtsEngine? _onlineEngine;
  final TtsEngine? _offlineEngine;
  final TtsEngine _fallback;
  final Future<TtsServiceSettings> Function()? _serviceSettingsLoader;
  TtsServiceSettings _serviceSettings;
  bool _serviceSettingsLoaded;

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

  /// 试听看门狗：超时后停止试听、恢复当前句并给出固定中文提示。
  Timer? _previewWatchdog;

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

  /// 当前 TTS 服务设置（不负责持久化）。
  TtsServiceSettings get serviceSettings => _serviceSettings;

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

    await _ensureServiceSettings();
    if (_disposed || token != _generation) return;
    final selection = await _selectEngine();
    if (_disposed || token != _generation) return;
    _engine = selection.engine;
    _engineKind = selection.engine.kind;
    _statusMessage = selection.message;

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

  /// 切换 TTS 服务设置并重新探测引擎；不负责持久化（由调用方保存）。
  Future<void> setServiceSettings(TtsServiceSettings next) async {
    if (_disposed) return;
    _serviceSettings = next;
    _serviceSettingsLoaded = true;
    notifyListeners();
    await refreshEngineAvailability();
  }

  /// 重新探测各引擎可用性并刷新 [engineKind] / [statusMessage]。
  Future<void> refreshEngineAvailability() async {
    if (_disposed) return;
    await _ensureServiceSettings();
    if (_disposed) return;
    final selection = await _selectEngine();
    if (_disposed) return;
    final previousKind = _engineKind;
    final previousMessage = _statusMessage;
    _engine = selection.engine;
    _engineKind = selection.engine.kind;
    _statusMessage = selection.message;
    if (previousKind != _engineKind || previousMessage != _statusMessage) {
      notifyListeners();
    }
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
  Future<void> previewVoice(String? speakerId, {String? voiceId}) async {
    if (_disposed) return;
    final TtsEngine previewEngine;
    final current = _engine;
    if (current != null) {
      previewEngine = current;
    } else {
      await _ensureServiceSettings();
      if (_disposed) return;
      final resolved = await _selectEngine();
      if (_disposed) return;
      previewEngine = resolved.engine;
      if (resolved.message != null ||
          resolved.engine.kind != _engineKind) {
        _engineKind = previewEngine.kind;
        _statusMessage = resolved.message;
        notifyListeners();
      }
    }
    if (_disposed) return;
    final voice = voiceId != null
        ? voiceById(voiceId)
        : resolver.resolveVoice(_cast, speakerId);
    final name = _cast.speakerLabel(speakerId);
    final wasPlaying = _state == SpeechPlaybackState.playing;
    final token = ++_generation;
    _cancelWatchdog();
    final speakId = ++_speakSeq;
    final previewText = '你好，我是$name。';
    final previewRate = rateForVoice(voice);
    void recoverAfterPreview() {
      if (_disposed) return;
      if (!wasPlaying) return;
      if (_state != SpeechPlaybackState.playing) return;
      if (token != _generation) return;
      final nextToken = ++_generation;
      unawaited(_playCurrent(nextToken));
    }

    void failPreview() {
      if (_disposed || token != _generation) return;
      if (_speakSeq != speakId) return;
      _cancelPreviewWatchdog();
      _speakSeq++;
      // 不向用户暴露原始异常（可能含远端响应片段）。
      _statusMessage = previewFailureStatusMessage;
      notifyListeners();
      unawaited(_stopSpecificEngineQuietly(previewEngine));
      recoverAfterPreview();
    }

    try {
      await previewEngine.speak(
        text: previewText,
        pitch: voice.pitch,
        rate: previewRate,
        voiceId: voice.id,
        onDone: () {
          if (token != _generation) return;
          if (_speakSeq != speakId) return;
          _cancelPreviewWatchdog();
          recoverAfterPreview();
        },
        onError: (Object error) {
          failPreview();
        },
      );
    } catch (e) {
      failPreview();
      return;
    }
    if (_disposed || token != _generation) return;
    if (_speakSeq != speakId) return;
    // 试听看门狗：与主朗读一样按引擎类型加余量，避免卡在损坏的试听上。
    final base = _completionTimeout(previewText.length, previewRate);
    _previewWatchdog = Timer(
      base + speechWatchdogMargin(previewEngine.kind, _serviceSettings.provider),
      () {
        _previewWatchdog = null;
        failPreview();
      },
    );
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

  Future<void> _playCurrent(int token, {Set<TtsEngine>? attempted}) async {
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
        voiceId: voice.id,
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
          _handleEngineFailure(
            token,
            engine,
            error,
            attempted,
            fromCallback: true,
          );
        },
      );
    } catch (e) {
      if (_disposed || token != _generation) return;
      if (_speakSeq != speakId) return;
      _handleEngineFailure(
        token,
        engine,
        e,
        attempted,
        fromCallback: false,
      );
      return;
    }
    if (_disposed || token != _generation) return;
    if (_state != SpeechPlaybackState.playing) return;
    // 完成信号可能已在 speak 内同步到达（此时 _speakSeq 已变），不再为旧句布防。
    if (_speakSeq != speakId) return;
    final baseTimeout = _completionTimeout(segment.text.length, effectiveRate);
    final timeout = baseTimeout +
        speechWatchdogMargin(engine.kind, _serviceSettings.provider);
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
    _previewWatchdog?.cancel();
    _previewWatchdog = null;
  }

  void _cancelPreviewWatchdog() {
    _previewWatchdog?.cancel();
    _previewWatchdog = null;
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
    await _stopSpecificEngineQuietly(engine);
  }

  Future<void> _stopSpecificEngineQuietly(TtsEngine engine) async {
    try {
      await engine.stop();
    } catch (_) {}
  }

  /// 按设置加载一次 TTS 服务设置（仅注入 loader 且尚未加载时）。
  Future<void> _ensureServiceSettings() async {
    if (_serviceSettingsLoaded) return;
    _serviceSettingsLoaded = true;
    final loader = _serviceSettingsLoader;
    if (loader == null) return;
    try {
      final loaded = await loader();
      if (_disposed) return;
      _serviceSettings = loaded;
    } catch (_) {
      // 加载失败保持当前设置。
    }
  }

  /// 当前 provider 对应的候选引擎链（末尾总是 fallback）。
  List<TtsEngine> _providerChain() {
    final list = <TtsEngine>[];
    void add(TtsEngine? engine) {
      if (engine == null) return;
      if (list.any((item) => identical(item, engine))) return;
      list.add(engine);
    }

    final allowOnline = _serviceSettings.onlineConsent;
    switch (_serviceSettings.provider) {
      case TtsProvider.edge:
      case TtsProvider.openaiCompatible:
        // 未同意联网时绝不把在线引擎放进候选链（含失败降级）。
        if (allowOnline) add(_onlineEngine);
        add(_offlineEngine);
        add(_systemEngine);
      case TtsProvider.offline:
        add(_offlineEngine);
        add(_systemEngine);
      case TtsProvider.system:
        add(_systemEngine);
    }
    list.add(_fallback);
    return list;
  }

  /// 按 provider 选择主引擎；不可用/抛错时依次降级，并给出区分提示。
  Future<({TtsEngine engine, String? message})> _selectEngine() async {
    final provider = _serviceSettings.provider;
    final consentBlocked =
        (provider == TtsProvider.edge ||
            provider == TtsProvider.openaiCompatible) &&
        !_serviceSettings.onlineConsent;
    final expectedKind = switch (provider) {
      TtsProvider.edge ||
      TtsProvider.openaiCompatible =>
        SpeechEngineKind.online,
      TtsProvider.offline => SpeechEngineKind.offline,
      TtsProvider.system => SpeechEngineKind.systemVoice,
    };
    final chain = _providerChain();
    TtsEngine? chosen;
    for (final candidate in chain) {
      if (identical(candidate, _fallback)) continue;
      var available = false;
      try {
        available = await candidate.isAvailable();
      } catch (_) {
        available = false;
      }
      if (available) {
        chosen = candidate;
        break;
      }
    }
    if (chosen == null) {
      if (consentBlocked) {
        return (
          engine: _fallback,
          message:
              '未同意在线语音，已使用${_engineTargetLabel(SpeechEngineKind.silentFollow)}',
        );
      }
      // 没有任何可用引擎：回退静音跟读。provider=system 且未提供系统引擎时
      // 视为调用方有意只用 fallback，不算降级（保持既有行为）。
      final degraded = expectedKind == SpeechEngineKind.systemVoice
          ? _systemEngine != null
          : true;
      return (
        engine: _fallback,
        message: degraded ? degradedEngineMessage : null,
      );
    }
    if (consentBlocked) {
      return (
        engine: chosen,
        message: '未同意在线语音，已使用${_engineTargetLabel(chosen.kind)}',
      );
    }
    if (chosen.kind == expectedKind) {
      return (
        engine: chosen,
        message: _engineInfoMessage(chosen.kind, provider),
      );
    }
    return (
      engine: chosen,
      message: _unavailableDegradeMessage(provider, chosen.kind),
    );
  }

  static String? _engineInfoMessage(
    SpeechEngineKind kind,
    TtsProvider provider,
  ) {
    switch (kind) {
      case SpeechEngineKind.online:
        return provider == TtsProvider.edge
            ? '在线语音（Edge）'
            : '在线语音（OpenAI 兼容）';
      case SpeechEngineKind.offline:
        return '离线语音包';
      case SpeechEngineKind.systemVoice:
      case SpeechEngineKind.silentFollow:
        return null;
    }
  }

  static String _engineTargetLabel(SpeechEngineKind kind) {
    switch (kind) {
      case SpeechEngineKind.online:
        return '在线语音';
      case SpeechEngineKind.offline:
        return '离线语音包';
      case SpeechEngineKind.systemVoice:
        return '系统语音';
      case SpeechEngineKind.silentFollow:
        return '静音跟读';
    }
  }

  static String _requestedLabel(TtsProvider provider) {
    switch (provider) {
      case TtsProvider.edge:
      case TtsProvider.openaiCompatible:
        return '在线语音';
      case TtsProvider.offline:
        return '离线语音包';
      case TtsProvider.system:
        return '系统语音';
    }
  }

  static String _unavailableDegradeMessage(
    TtsProvider provider,
    SpeechEngineKind chosenKind,
  ) {
    if (chosenKind == SpeechEngineKind.silentFollow &&
        provider == TtsProvider.system) {
      return degradedEngineMessage;
    }
    return '${_requestedLabel(provider)}不可用，已降级为'
        '${_engineTargetLabel(chosenKind)}';
  }

  /// 失败降级提示，如「在线合成失败，已降级为系统语音」。
  static String _failureDegradeMessage(
    SpeechEngineKind failedKind,
    SpeechEngineKind nextKind,
  ) {
    final String failedLabel;
    switch (failedKind) {
      case SpeechEngineKind.online:
        failedLabel = '在线合成失败';
      case SpeechEngineKind.offline:
        failedLabel = '离线语音合成失败';
      case SpeechEngineKind.systemVoice:
        failedLabel = '系统语音失败';
      case SpeechEngineKind.silentFollow:
        failedLabel = '朗读失败';
    }
    return '$failedLabel，已降级为${_engineTargetLabel(nextKind)}';
  }

  /// 是否允许在 [failed] 失败后继续沿候选链降级。
  ///
  /// online / offline 失败总是允许；systemVoice 只有在本次朗读已经处于降级链
  /// （之前尝试过 online/offline）时才继续降到 fallback，直接使用系统语音时
  /// 保持既有行为（置 idle + 中文提示）。
  bool _canDegradeAfter(TtsEngine failed, Set<TtsEngine> attempted) {
    if (failed.kind == SpeechEngineKind.online ||
        failed.kind == SpeechEngineKind.offline) {
      return true;
    }
    return attempted.any(
      (item) =>
          item.kind == SpeechEngineKind.online ||
          item.kind == SpeechEngineKind.offline,
    );
  }

  void _handleEngineFailure(
    int token,
    TtsEngine failed,
    Object error,
    Set<TtsEngine>? attempted, {
    required bool fromCallback,
  }) {
    if (_disposed || token != _generation) return;
    if (_state != SpeechPlaybackState.playing) return;
    final prior = attempted == null
        ? <TtsEngine>{}
        : Set<TtsEngine>.of(attempted);
    if (!_canDegradeAfter(failed, prior)) {
      _failPlayback(
        fromCallback ? engineErrorStatusMessage : '朗读失败：$error',
      );
      return;
    }
    _cancelWatchdog();
    _speakSeq++;
    prior.add(failed);
    unawaited(
      _degradeAndReplay(
        token,
        failed,
        error,
        prior,
        fromCallback: fromCallback,
      ),
    );
  }

  /// 当前句失败后，沿候选链找下一个可用引擎重播当前句一次；都不行则 idle。
  Future<void> _degradeAndReplay(
    int token,
    TtsEngine failed,
    Object error,
    Set<TtsEngine> attempted, {
    required bool fromCallback,
  }) async {
    final chain = _providerChain();
    final startIndex = chain.indexWhere((item) => identical(item, failed));
    TtsEngine? next;
    for (var i = startIndex + 1; i < chain.length; i++) {
      final candidate = chain[i];
      if (attempted.any((item) => identical(item, candidate))) continue;
      if (!identical(candidate, _fallback)) {
        var available = false;
        try {
          available = await candidate.isAvailable();
        } catch (_) {
          available = false;
        }
        if (_disposed || token != _generation) return;
        if (_state != SpeechPlaybackState.playing) return;
        if (!available) {
          attempted.add(candidate);
          continue;
        }
      }
      next = candidate;
      break;
    }
    if (next == null) {
      _failPlayback(
        fromCallback ? engineErrorStatusMessage : '朗读失败：$error',
      );
      return;
    }
    _engine = next;
    _engineKind = next.kind;
    _statusMessage = _failureDegradeMessage(failed.kind, next.kind);
    notifyListeners();
    await _playCurrent(token, attempted: attempted);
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
    final online = _onlineEngine;
    if (online != null) await release(online);
    final offline = _offlineEngine;
    if (offline != null) await release(offline);
    await release(_fallback);
  }
}

/// 引擎错误后的通用中文提示。
const String engineErrorStatusMessage = '朗读出错，已停止';

/// 完成看门狗超时后的中文提示。
const String timeoutStatusMessage = '朗读超时，已停止';

/// 降级到静音跟读时的中文提示。
const String degradedEngineMessage = '本机无可用中文语音，已切换静音跟读';

/// 在线引擎的完成看门狗额外网络余量。
const Duration onlineNetworkMargin = edgeWatchdogMargin;

/// Edge 在线引擎看门狗余量：最坏 3×20s 请求 + 退避。
const Duration edgeWatchdogMargin = Duration(seconds: 70);

/// OpenAI 兼容在线引擎看门狗余量（client 超时 30s）。
const Duration openAiWatchdogMargin = Duration(seconds: 35);

/// 离线合成（模型加载 + 合成）看门狗余量。
const Duration offlineWatchdogMargin = Duration(seconds: 30);

/// 试听失败后的固定中文提示（不展示原始异常）。
const String previewFailureStatusMessage = '试听失败，请稍后重试';

/// 按引擎类型与设置中的 provider 计算完成看门狗的额外余量，
/// 保证看门狗不会先于引擎自身的超时/退避触发。
Duration speechWatchdogMargin(SpeechEngineKind kind, TtsProvider provider) {
  switch (kind) {
    case SpeechEngineKind.online:
      return provider == TtsProvider.openaiCompatible
          ? openAiWatchdogMargin
          : edgeWatchdogMargin;
    case SpeechEngineKind.offline:
      return offlineWatchdogMargin;
    case SpeechEngineKind.systemVoice:
    case SpeechEngineKind.silentFollow:
      return Duration.zero;
  }
}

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
