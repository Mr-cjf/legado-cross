import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/cast_models.dart';
import 'package:legado_cross/features/reader/speech/online_tts_engine.dart';
import 'package:legado_cross/features/reader/speech/tts_engine.dart';
import 'package:legado_cross/features/reader/speech/tts_settings.dart';
import 'package:legado_cross/features/reader/speech/voice_catalog.dart';

/// 可注入 Fake 播放器：记录播放路径，手动触发完成/错误。
class FakeTtsAudioPlayer implements TtsAudioPlayer {
  final List<String> played = <String>[];
  int stopCount = 0;
  int disposeCount = 0;
  bool throwOnPlay = false;
  void Function()? onComplete;
  void Function(Object error)? onError;

  @override
  Future<void> playFile(
    String path, {
    required void Function() onComplete,
    required void Function(Object error) onError,
  }) async {
    if (throwOnPlay) throw StateError('play boom');
    played.add(path);
    this.onComplete = onComplete;
    this.onError = onError;
  }

  void complete() {
    final cb = onComplete;
    onComplete = null;
    onError = null;
    cb?.call();
  }

  void fail(Object error) {
    final cb = onError;
    onComplete = null;
    onError = null;
    cb?.call(error);
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

typedef SynthCall = ({
  String text,
  String voice,
  double rate,
  double pitch,
});

void main() {
  late Directory cacheDir;
  late FakeTtsAudioPlayer player;
  late List<SynthCall> synthCalls;
  late List<Object> errors;
  late int doneCount;

  OnlineTtsEngine buildEdge({
    int maxCacheBytes = 200 * 1024 * 1024,
    Future<List<int>> Function({
      required String text,
      required String voice,
      required double rate,
      required double pitch,
    })? synth,
  }) {
    return OnlineTtsEngine(
      provider: TtsProvider.edge,
      cacheDirectoryProvider: () async => cacheDir,
      player: player,
      maxCacheBytes: maxCacheBytes,
      edgeSynth: synth ??
          ({
            required String text,
            required String voice,
            required double rate,
            required double pitch,
          }) async {
            synthCalls.add(
              (text: text, voice: voice, rate: rate, pitch: pitch),
            );
            return utf8.encode('mp3:$voice');
          },
    );
  }

  setUp(() async {
    cacheDir = await Directory.systemTemp.createTemp('tts_cache_test_');
    player = FakeTtsAudioPlayer();
    synthCalls = <SynthCall>[];
    errors = <Object>[];
    doneCount = 0;
  });

  tearDown(() async {
    try {
      await cacheDir.delete(recursive: true);
    } catch (_) {}
  });

  test('缓存命中不再合成：首次合成写文件并播放，第二次直接播同一文件', () async {
    final engine = buildEdge();
    addTearDown(engine.dispose);
    await engine.speak(
      text: '你好世界',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'edge:zh-CN-YunxiNeural',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    expect(synthCalls.length, 1);
    expect(synthCalls.single.voice, 'zh-CN-YunxiNeural');
    expect(synthCalls.single.text, '你好世界');
    expect(synthCalls.single.rate, 1.0);
    expect(synthCalls.single.pitch, 1.0);
    expect(player.played.length, 1);
    final path = player.played.single;
    expect(path, endsWith('.mp3'));
    expect(File(path).existsSync(), isTrue);
    expect(File(path).readAsBytesSync(), utf8.encode('mp3:zh-CN-YunxiNeural'));
    player.complete();
    expect(doneCount, 1);
    expect(errors, isEmpty);

    // 同一参数再次 speak：命中缓存，不再调用合成。
    await engine.speak(
      text: '你好世界',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'edge:zh-CN-YunxiNeural',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    expect(synthCalls.length, 1);
    expect(player.played.length, 2);
    expect(player.played.last, path);
    player.complete();
    expect(doneCount, 2);
    // 不同音色/文本 → 不同缓存 key。
    await engine.speak(
      text: '你好世界',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'edge:zh-CN-XiaoyiNeural',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    expect(synthCalls.length, 2);
    expect(synthCalls.last.voice, 'zh-CN-XiaoyiNeural');
    expect(player.played.last, isNot(path));
  });

  test('本测试的路径与已经发生的缓存目录一致且 key 稳定', () async {
    final engine = buildEdge();
    addTearDown(engine.dispose);
    final key1 = engine.cacheKey(
      voiceName: 'zh-CN-XiaoxiaoNeural',
      rate: 1.2,
      pitch: 0.9,
      text: '文本',
    );
    final key2 = engine.cacheKey(
      voiceName: 'zh-CN-XiaoxiaoNeural',
      rate: 1.2,
      pitch: 0.9,
      text: '文本',
    );
    expect(key1, key2);
    expect(key1, hasLength(64));
  });

  test('Edge 音色解析：edge: 前缀 / 池 id / 空 / 裸 ShortName', () {
    final engine = buildEdge();
    addTearDown(engine.dispose);
    expect(engine.resolveVoiceName('edge:zh-CN-XiaoyiNeural'), 'zh-CN-XiaoyiNeural');
    expect(engine.resolveVoiceName('narrator'), defaultEdgeVoiceForVoiceKind(VoiceKind.narrator));
    expect(engine.resolveVoiceName('maleAdult'), defaultEdgeVoiceForVoiceKind(VoiceKind.maleAdult));
    expect(engine.resolveVoiceName('femaleAdult'), defaultEdgeVoiceForVoiceKind(VoiceKind.femaleAdult));
    expect(engine.resolveVoiceName('child'), defaultEdgeVoiceForVoiceKind(VoiceKind.child));
    expect(engine.resolveVoiceName('elder'), defaultEdgeVoiceForVoiceKind(VoiceKind.elder));
    expect(engine.resolveVoiceName(null), 'zh-CN-XiaoxiaoNeural');
    expect(engine.resolveVoiceName(''), 'zh-CN-XiaoxiaoNeural');
    expect(engine.resolveVoiceName('zh-CN-YunyangNeural'), 'zh-CN-YunyangNeural');
    expect(engine.resolveVoiceName('unknown-pool'), 'zh-CN-XiaoxiaoNeural');
  });

  test('OpenAI 音色解析：openai: 前缀 / 池 id 映射 / 空回退 alloy', () {
    final openai = OnlineTtsEngine(
      provider: TtsProvider.openaiCompatible,
      openAiBaseUrl: 'https://tts.example.com/v1',
      apiKeyProvider: () async => 'k',
      cacheDirectoryProvider: () async => cacheDir,
      player: player,
    );
    addTearDown(openai.dispose);
    expect(openai.resolveVoiceName('openai:shimmer'), 'shimmer');
    expect(openai.resolveVoiceName('narrator'), 'nova');
    expect(openai.resolveVoiceName('maleAdult'), 'onyx');
    expect(openai.resolveVoiceName('femaleAdult'), 'shimmer');
    expect(openai.resolveVoiceName('child'), 'fable');
    expect(openai.resolveVoiceName('elder'), 'echo');
    expect(openai.resolveVoiceName(null), 'alloy');
    expect(openai.resolveVoiceName(''), 'alloy');
    expect(openai.resolveVoiceName('edge:zh-CN-XiaoyiNeural'), 'alloy');
    expect(openai.kind, SpeechEngineKind.online);
  });

  test('OpenAI 引擎合成走 openAiSynth 并记录解析后的 voice', () async {
    final voices = <String>[];
    final openai = OnlineTtsEngine(
      provider: TtsProvider.openaiCompatible,
      openAiBaseUrl: 'https://tts.example.com/v1',
      apiKeyProvider: () async => 'k',
      cacheDirectoryProvider: () async => cacheDir,
      player: player,
      openAiSynth: ({
        required String text,
        required String voiceId,
      }) async {
        voices.add(voiceId);
        return utf8.encode('openai-audio');
      },
    );
    addTearDown(openai.dispose);
    expect(await openai.isAvailable(), isTrue);
    await openai.speak(
      text: '你好',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'maleAdult',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    expect(voices, <String>['onyx']);
    expect(player.played.length, 1);
    expect(errors, isEmpty);
    player.complete();
    expect(doneCount, 1);
  });

  test('isAvailable：edge 恒 true；openai 需要 baseUrl/model/key', () async {
    final edge = buildEdge();
    addTearDown(edge.dispose);
    expect(await edge.isAvailable(), isTrue);
    // 无 key 的 openai 引擎不可用。
    final noKey = OnlineTtsEngine(
      provider: TtsProvider.openaiCompatible,
      openAiBaseUrl: 'https://tts.example.com/v1',
      apiKeyProvider: () async => '',
      cacheDirectoryProvider: () async => cacheDir,
      player: player,
    );
    addTearDown(noKey.dispose);
    expect(await noKey.isAvailable(), isFalse);
    // 缺 baseUrl 不可用。
    final noUrl = OnlineTtsEngine(
      provider: TtsProvider.openaiCompatible,
      apiKeyProvider: () async => 'k',
      cacheDirectoryProvider: () async => cacheDir,
      player: player,
    );
    addTearDown(noUrl.dispose);
    expect(await noUrl.isAvailable(), isFalse);
  });

  test('stop 后旧句回调失效：合成迟到不播放、播放迟到不触发 onDone', () async {
    final gate = Completer<List<int>>();
    var index = 0;
    final engine = buildEdge(
      synth: ({
        required String text,
        required String voice,
        required double rate,
        required double pitch,
      }) async {
        index++;
        if (index == 1) return gate.future;
        return utf8.encode('second');
      },
    );
    addTearDown(engine.dispose);
    final first = engine.speak(
      text: '旧句',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'edge:zh-CN-XiaoxiaoNeural',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    await Future<void>.delayed(Duration.zero);
    await engine.stop();
    gate.complete(utf8.encode('first'));
    await first;
    expect(player.played, isEmpty);
    expect(doneCount, 0);
    expect(errors, isEmpty);

    // 播放中 stop：迟到的完成/错误回调不再上报。
    await engine.speak(
      text: '第二句',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'edge:zh-CN-XiaoxiaoNeural',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    expect(player.played.length, 1);
    final staleComplete = player.onComplete!;
    await engine.stop();
    staleComplete();
    player.onComplete = null;
    expect(doneCount, 0);
    expect(errors, isEmpty);
    expect(player.stopCount, greaterThanOrEqualTo(2));
  });

  test('合成错误 / 播放错误 → onError 仅一次', () async {
    final failing = buildEdge(
      synth: ({
        required String text,
        required String voice,
        required double rate,
        required double pitch,
      }) async {
        throw StateError('network down');
      },
    );
    addTearDown(failing.dispose);
    await failing.speak(
      text: '失败句',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'narrator',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    expect(doneCount, 0);
    expect(errors.length, 1);
    expect(errors.single, isA<StateError>());
    expect(player.played, isEmpty);

    errors.clear();
    player.throwOnPlay = true;
    final okSynth = buildEdge();
    addTearDown(okSynth.dispose);
    await okSynth.speak(
      text: '播放失败句',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'narrator',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    expect(errors.length, 1);
    expect(doneCount, 0);

    // 播放中回调 onError → 只上报一次。
    errors.clear();
    player.throwOnPlay = false;
    final engine = buildEdge();
    addTearDown(engine.dispose);
    await engine.speak(
      text: '播放中错误',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'narrator',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    final err = player.onError!;
    err(StateError('player failed'));
    err(StateError('player failed again'));
    expect(errors.length, 1);
  });

  test('LRU：缓存总量超上限时按修改时间删除最旧文件（保留刚写入的）', () async {
    final old1 = File('${cacheDir.path}${Platform.pathSeparator}old1.mp3');
    final old2 = File('${cacheDir.path}${Platform.pathSeparator}old2.mp3');
    await old1.writeAsBytes(List<int>.filled(100, 1));
    await old2.writeAsBytes(List<int>.filled(100, 2));
    await old1.setLastModified(DateTime(2020, 1, 1));
    await old2.setLastModified(DateTime(2021, 1, 1));
    final engine = buildEdge(maxCacheBytes: 150);
    addTearDown(engine.dispose);
    await engine.speak(
      text: '新句',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'narrator',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(old1.existsSync(), isFalse);
    expect(old2.existsSync(), isTrue);
    expect(File(player.played.single).existsSync(), isTrue);
    expect(errors, isEmpty);
  });

  test('dispose 后不再合成与播放', () async {
    final engine = buildEdge();
    await engine.speak(
      text: '句一',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'narrator',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    await engine.dispose();
    expect(player.disposeCount, 1);
    await engine.speak(
      text: '句二',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'narrator',
      onDone: () => doneCount++,
      onError: errors.add,
    );
    expect(synthCalls.length, 1);
    expect(player.played.length, 1);
  });

  test('缓存键：openai 区分 baseUrl/model 且不计 rate/pitch；同请求命中缓存', () async {
    OnlineTtsEngine buildOpenAi({
      required String baseUrl,
      required String model,
      required List<String> calls,
    }) {
      return OnlineTtsEngine(
        provider: TtsProvider.openaiCompatible,
        openAiBaseUrl: baseUrl,
        openAiModel: model,
        cacheDirectoryProvider: () async => cacheDir,
        player: player,
        openAiSynth: ({required String text, required String voiceId}) async {
          calls.add('$baseUrl|$model|$voiceId|$text');
          return utf8.encode('mp3:$voiceId');
        },
      );
    }

    final callsA = <String>[];
    final a = buildOpenAi(
      baseUrl: 'https://a.example/v1',
      model: 'tts-1',
      calls: callsA,
    );
    addTearDown(a.dispose);
    final keyA = a.cacheKey(
      voiceName: 'alloy',
      rate: 1.0,
      pitch: 1.0,
      text: '你好',
    );
    // rate/pitch 不参与 openai 键。
    expect(
      a.cacheKey(voiceName: 'alloy', rate: 1.7, pitch: 0.5, text: '你好'),
      keyA,
    );
    final b = buildOpenAi(
      baseUrl: 'https://b.example/v1',
      model: 'tts-1',
      calls: <String>[],
    );
    addTearDown(b.dispose);
    expect(
      b.cacheKey(voiceName: 'alloy', rate: 1.0, pitch: 1.0, text: '你好'),
      isNot(keyA),
    );
    final c = buildOpenAi(
      baseUrl: 'https://a.example/v1',
      model: 'tts-2',
      calls: <String>[],
    );
    addTearDown(c.dispose);
    expect(
      c.cacheKey(voiceName: 'alloy', rate: 1.0, pitch: 1.0, text: '你好'),
      isNot(keyA),
    );

    // 相同请求命中缓存：只合成一次，播放同一文件。
    for (var i = 0; i < 2; i++) {
      await a.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        voiceId: 'openai:alloy',
        onDone: () => doneCount++,
        onError: errors.add,
      );
      player.complete();
    }
    expect(callsA.length, 1);
    expect(player.played.length, 2);
    expect(player.played[0], player.played[1]);
    expect(errors, isEmpty);
  });
}
