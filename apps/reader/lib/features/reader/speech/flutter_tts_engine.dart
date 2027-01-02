/// 基于 flutter_tts 的系统语音引擎适配器。
///
/// 设计要点：
/// - 完成信号由平台回调（completion handler）驱动，不依赖 `speak()` 返回的
///   Future 何时结束——各平台在 stop 时该 Future 的完成语义不一致。
/// - 每次 speak / stop / dispose 递增代际 token；回调闭包只有在 token 仍为当前
///   代际、且本次 speak 已成功提交给平台（armed）时才会推进 onDone，避免旧句
///   的迟到事件导致提前或重复推进。
/// - 除 speak 两次尝试均失败时抛出 [StateError]（交给 SpeechController 的
///   try/catch 把状态机复位为 idle 并提示）外，所有平台异常均被吞掉；
///   不把用户文本写入日志。
library;

import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';

import 'tts_engine.dart';

/// 系统语音引擎：基于 flutter_tts 调用设备自带的 TTS 引擎朗读中文。
class FlutterTtsEngine implements TtsEngine {
  FlutterTtsEngine({
    FlutterTts? tts,
    this.availabilityTimeout = const Duration(seconds: 3),
  }) : _tts = tts ?? FlutterTts();

  final FlutterTts _tts;

  /// [isAvailable] 探测的整体超时（测试可注入更短时长）。
  final Duration availabilityTimeout;

  static const List<String> _languageCandidates = <String>['zh-CN', 'zh'];

  bool _disposed = false;

  /// 代际 token：每次 speak 开始、stop、dispose 都递增，比它旧的回调全部失效。
  int _generation = 0;

  /// 已成功提交给平台、正在等待 completion 事件的代际；0 表示不在等待。
  /// 用于忽略 setup 期间旧句迟到的 completion 事件。
  int _awaitingCompletionFor = 0;

  /// [isAvailable] 通过 setLanguage 成功确认的中文语言（'zh-CN' 或 'zh'）。
  String? _language;

  /// 可用性探测结果缓存（true / false 均缓存，避免每次朗读前重复探测）。
  bool? _cachedAvailable;

  /// 进行中的探测：并发调用 isAvailable 时共享同一个 Future。
  Future<bool>? _availabilityProbe;

  @override
  SpeechEngineKind get kind => SpeechEngineKind.systemVoice;

  // ---------------------------------------------------------------------------
  // 可用性
  // ---------------------------------------------------------------------------

  /// 判断中文语音是否可用；任何异常 / 超时（含 MissingPluginException）都返回 false。
  ///
  /// 不调用 `isLanguageAvailable`：Windows 等平台未实现该方法会抛
  /// PlatformException。改用 `setLanguage('zh-CN')` / `setLanguage('zh')` 的返回
  /// 结果（1 为成功），都失败时再用 `getLanguages` 列表是否含中文兜底。
  @override
  Future<bool> isAvailable() {
    final cached = _cachedAvailable;
    if (cached != null) return Future<bool>.value(cached);
    final pending = _availabilityProbe;
    if (pending != null) return pending;
    final probe = _probeAvailability().then((bool available) {
      _cachedAvailable = available;
      return available;
    }).whenComplete(() {
      _availabilityProbe = null;
    });
    _availabilityProbe = probe;
    return probe;
  }

  Future<bool> _probeAvailability() async {
    try {
      return await _probeAvailabilityInner().timeout(availabilityTimeout);
    } catch (_) {
      // 超时（TimeoutException）、插件缺失（MissingPluginException）或其他平台
      // 异常：一律视为不可用，由控制器降级到静音跟读。
      return false;
    }
  }

  Future<bool> _probeAvailabilityInner() async {
    for (final language in _languageCandidates) {
      try {
        final result = await _tts.setLanguage(language);
        if (_isSuccess(result)) {
          _language = language;
          return true;
        }
      } catch (_) {
        // 该语言设置失败（不支持 / 平台未实现 / 插件缺失）：继续尝试下一个候选。
      }
    }
    // 兜底：部分平台（如 Windows）的 setLanguage 探测不可靠或返回 0，
    // 改为检查引擎已安装的语言列表里是否含中文（不区分大小写与下划线）。
    try {
      final languages = await _tts.getLanguages;
      if (languages is List &&
          languages.any((dynamic item) => _isChineseLanguage('$item'))) {
        return true;
      }
    } catch (_) {
      // 语言列表也不可获取：视为不可用。
    }
    return false;
  }

  /// 语速映射：把控制器语义的 rate（0.5–2.0，1.0 为正常语速）线性映射到
  /// flutter_tts 的 `setSpeechRate` 约定范围 0.0（最慢）–1.0（最快）。
  ///
  /// flutter_tts 4.2.5 的 Android 实现内部把参数 ×2 后交给系统
  /// `TextToSpeech.setSpeechRate`（因此 normal 1.0 对应参数 0.5），iOS / Windows
  /// 则直接使用该 0.0–1.0 区间（平台差异由插件处理）。统一按 0.5 倍线性映射：
  /// 用户 0.5 → 0.25，1.0 → 0.5，2.0 → 1.0；越界夹在 [0.0, 1.0]；
  /// NaN 回退到正常语速对应的 0.5。
  static double mapSpeechRate(double rate) {
    if (rate.isNaN) return 0.5;
    return (rate * 0.5).clamp(0.0, 1.0).toDouble();
  }

  // ---------------------------------------------------------------------------
  // 朗读
  // ---------------------------------------------------------------------------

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

    // 抢占新一代 token：旧句的 completion / cancel / error 闭包随即失效
    // （包括先前已提交给平台、尚未到达的完成事件）。
    final token = ++_generation;
    // 先停止旧句（吞异常），再确认本次 speak 未被更新的 speak / stop 取代。
    await _stopPlatform();
    if (_disposed || token != _generation) return;

    var doneCalled = false;
    var errorCalled = false;
    void deliverDone() {
      if (doneCalled || errorCalled) return;
      doneCalled = true;
      if (_disposed || token != _generation) return;
      onDone();
    }

    void deliverError(Object error) {
      if (doneCalled || errorCalled) return;
      errorCalled = true;
      if (_disposed || token != _generation) return;
      _awaitingCompletionFor = 0;
      onError?.call(error);
    }

    // 确保语言已设置：优先沿用 isAvailable 时 setLanguage 成功的语言；
    // 若当时只是 getLanguages 兜底命中，这里再尝试设置一次候选语言。
    await _ensureLanguage();
    if (_disposed || token != _generation) return;

    try {
      await _tts.setPitch(pitch.isNaN ? 1.0 : pitch.clamp(0.5, 2.0).toDouble());
    } catch (_) {
      // pitch 设置失败不阻止朗读尝试（沿用引擎当前音高）。
    }
    if (_disposed || token != _generation) return;

    try {
      await _tts.setSpeechRate(mapSpeechRate(rate));
    } catch (_) {
      // 语速设置失败不阻止朗读尝试（沿用引擎当前语速）。
    }
    if (_disposed || token != _generation) return;

    // 回调驱动：只有 completion 事件会调用 onDone，且同一代际只调用一次。
    _tts.setCompletionHandler(() {
      if (_disposed || token != _generation) return;
      // 本次 speak 尚未成功提交给平台时，忽略旧句迟到的完成事件。
      if (_awaitingCompletionFor != token) return;
      _awaitingCompletionFor = 0;
      deliverDone();
    });
    _tts.setCancelHandler(() {
      // 由本引擎 stop() / dispose() / 新一次 speak 引发的取消已先递增代际并清零
      // armed，因此这里不会上报；只有“已提交且等待完成”期间平台主动取消才
      // 视为引擎错误上报 onError（不推进 onDone）。
      if (_disposed || token != _generation) return;
      if (_awaitingCompletionFor != token) return;
      _awaitingCompletionFor = 0;
      deliverError(StateError('系统语音播报被取消'));
    });
    _tts.setErrorHandler((dynamic error) {
      // 播报错误不触发 onDone（接口语义：只有正常播放完成才推进下一句），
      // 而是上报 onError 让控制器及时复位为 idle。
      if (_disposed || token != _generation) return;
      if (_awaitingCompletionFor != token) return;
      _awaitingCompletionFor = 0;
      deliverError(error ?? StateError('系统语音播报出错'));
    });

    try {
      // 让 speak() 立即返回而不等待播报结束；完成与否由 completion 回调决定。
      await _tts.awaitSpeakCompletion(false);
    } catch (_) {
      // awaitSpeakCompletion 不可用的平台：后续 await speak() 可能挂到播报结束，
      // 但 onDone 仍由回调触发，不影响推进。
    }
    if (_disposed || token != _generation) return;

    var started = await _trySpeak(text);
    if (started && !_disposed && token == _generation) {
      _awaitingCompletionFor = token;
    }

    if (!started && !_disposed && token == _generation) {
      // speak 返回 0（busy）或抛异常：先停掉残留队列 / 在播的旧句，再重试一次。
      await _stopPlatform();
      if (!_disposed && token == _generation) {
        started = await _trySpeak(text);
        if (started) _awaitingCompletionFor = token;
      }
    }

    if (_disposed || token != _generation) return;

    if (!started) {
      // 重试后仍失败：使本代际回调失效并抛出 StateError，由 SpeechController 的
      // try/catch 把状态机复位为 idle 并展示失败提示。不调用 onDone——否则控制器
      // 会把失败当作“播完”自动推进下一句，形成连续失败的推进循环。
      _generation++;
      _awaitingCompletionFor = 0;
      throw StateError('系统语音引擎暂时不可用');
    }
  }

  /// 尝试把 [text] 交给平台播报；返回是否被接受（1 / true），异常一律视为失败。
  Future<bool> _trySpeak(String text) async {
    try {
      final result = await _tts.speak(text);
      return _isSuccess(result);
    } catch (_) {
      return false;
    }
  }

  Future<void> _ensureLanguage() async {
    final known = _language;
    if (known != null) {
      try {
        await _tts.setLanguage(known);
      } catch (_) {
        // 语言设置失败不阻止朗读尝试（沿用引擎当前语言）。
      }
      return;
    }
    for (final language in _languageCandidates) {
      try {
        final result = await _tts.setLanguage(language);
        if (_isSuccess(result)) {
          _language = language;
          return;
        }
      } catch (_) {
        // 该候选失败：继续尝试。
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 停止与释放
  // ---------------------------------------------------------------------------

  @override
  Future<void> stop() async {
    // 代际递增即“标记取消”：在途句的 completion 闭包因 token 不匹配而不再推进。
    _generation++;
    _awaitingCompletionFor = 0;
    await _stopPlatform();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _awaitingCompletionFor = 0;
    // flutter_tts 4.2.5 没有 dispose / release API：清空本引擎注册的回调引用，
    // 让插件持有的 FlutterTts 不再回调本对象，然后停止平台播报。
    _tts
      ..setCompletionHandler(() {})
      ..setCancelHandler(() {})
      ..setErrorHandler((dynamic _) {});
    await _stopPlatform();
  }

  /// 停止平台播报；吞掉所有异常（平台未实现 / 引擎尚未初始化 / 插件缺失）。
  Future<void> _stopPlatform() async {
    try {
      await _tts.stop();
    } catch (_) {
      // 忽略：停止失败不应影响状态机。
    }
  }

  // ---------------------------------------------------------------------------
  // 工具
  // ---------------------------------------------------------------------------

  /// flutter_tts 各平台成功的返回约定：Android 为 int 1，部分平台为 bool true。
  static bool _isSuccess(Object? result) => result == 1 || result == true;

  /// 判断语言标签是否为中文（'zh'、'zh-CN'、'zh_CN'、'zh-Hans' 等），不区分大小写。
  static bool _isChineseLanguage(String tag) {
    final normalized = tag.trim().toLowerCase().replaceAll('_', '-');
    return normalized == 'zh' || normalized.startsWith('zh-');
  }
}
