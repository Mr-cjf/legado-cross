/// 朗读引擎抽象与静音跟读引擎。
///
/// [TtsEngine] 屏蔽具体 TTS 实现；[SilentTtsEngine] 不发声，仅按文本长度
/// 估算时长并用 [Timer] 模拟播报，用于无系统语音时仍能跟读高亮与自动翻页。
library;

import 'dart:async';

/// 朗读引擎种类。
enum SpeechEngineKind {
  /// 系统语音（真实 TTS）。
  systemVoice,

  /// 静音跟读：不发声，仅按估算时长推进。
  silentFollow,

  /// 在线朗读（Edge / OpenAI 兼容端点）。
  online,

  /// 离线音色包（sherpa-onnx）。
  offline,
}

/// 朗读引擎接口。
abstract class TtsEngine {
  SpeechEngineKind get kind;

  /// 当前是否可用（系统语音不可用时由控制器降级）。
  Future<bool> isAvailable();

  /// 朗读 [text]；播放完成（或被新一次 speak 替换前）调用 [onDone]。
  ///
  /// 可选 [onError]：播报过程中引擎报错或被非 `stop()` 原因取消时调用，
  /// 用于让控制器及时复位状态（不再依赖完成信号必然到达）。
  Future<void> speak({
    required String text,
    required double pitch,
    required double rate,
    required void Function() onDone,
    void Function(Object error)? onError,
    String? voiceId,
  });

  /// 停止当前朗读；停止后不再触发 onDone。
  Future<void> stop();

  /// 释放资源；之后不再朗读。
  Future<void> dispose();
}

/// 静音跟读引擎：不发声，按文本长度估算时长（每字符约 180ms / rate，
/// 最小 350ms，最大 12s），用 [Timer] 到点调用 onDone。
class SilentTtsEngine implements TtsEngine {
  Timer? _timer;
  bool _disposed = false;

  /// 每字符基准时长（毫秒）。
  static const int msPerChar = 180;
  static const int minDurationMs = 350;
  static const int maxDurationMs = 12000;

  @override
  SpeechEngineKind get kind => SpeechEngineKind.silentFollow;

  @override
  Future<bool> isAvailable() async => true;

  /// 估算 [text] 在 [rate] 下的播报时长（毫秒夹在 350..12000）。
  Duration estimateDuration(String text, double rate) {
    final safeRate = (rate.isFinite && rate > 0) ? rate : 1.0;
    final raw = (text.length * msPerChar / safeRate).round();
    final clamped = raw < minDurationMs
        ? minDurationMs
        : (raw > maxDurationMs ? maxDurationMs : raw);
    return Duration(milliseconds: clamped);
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
    _timer?.cancel();
    _timer = null;
    if (_disposed) return;
    _timer = Timer(estimateDuration(text, rate), () {
      _timer = null;
      onDone();
    });
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }
}
