import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/speech/cast_models.dart';
import 'package:legado_cross/features/reader/speech/cast_store.dart';
import 'package:legado_cross/features/reader/speech/speech_controller.dart';
import 'package:legado_cross/features/reader/speech/tts_engine.dart';

/// 延迟完成 load 的 CastStore：用于模拟 start 等待名册加载期间的并发修改。
class _DelayedCastStore extends CastStore {
  _DelayedCastStore(super.storage);

  Completer<void>? loadGate;
  int loadCalls = 0;

  @override
  Future<CastDocument> load(String bookId) async {
    loadCalls++;
    final doc = await super.load(bookId);
    final gate = loadGate;
    if (gate != null) await gate.future;
    return doc;
  }
}

class SpeakCall {
  SpeakCall(this.text, this.pitch, this.rate);

  final String text;
  final double pitch;
  final double rate;
}

class FakeTtsEngine implements TtsEngine {
  FakeTtsEngine({
    this.kind = SpeechEngineKind.systemVoice,
    this.available = true,
  });

  @override
  final SpeechEngineKind kind;

  bool available;
  bool throwOnSpeak = false;
  final List<SpeakCall> calls = <SpeakCall>[];
  void Function()? lastOnDone;
  void Function(Object error)? lastOnError;
  int stopCount = 0;
  int disposeCount = 0;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<void> speak({
    required String text,
    required double pitch,
    required double rate,
    required void Function() onDone,
    void Function(Object error)? onError,
  }) async {
    if (throwOnSpeak) throw StateError('speak boom');
    calls.add(SpeakCall(text, pitch, rate));
    lastOnDone = onDone;
    lastOnError = onError;
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }

  /// 手动触发最近一次 speak 的 onDone（模拟播报完成）。
  void complete() {
    final cb = lastOnDone;
    lastOnDone = null;
    lastOnError = null;
    cb?.call();
  }

  /// 手动触发最近一次 speak 的 onError（模拟平台播报出错）。
  void fail(Object error) {
    final cb = lastOnError;
    lastOnDone = null;
    lastOnError = null;
    cb?.call(error);
  }
}

void main() {
  const content = '旁白第一句。张三说道：「你好啊。」李四问道：「你是谁？」旁白最后一句。';
  const voiceContent =
      '旁白开场。阿男说道：「男声台词。」阿女说道：「女声台词。」阿童说道：「童声台词。」阿老说道：「老声台词。」';

  late InMemoryReaderStorage storage;
  late CastStore store;
  late FakeTtsEngine system;
  late FakeTtsEngine fallback;
  late SpeechController controller;

  SpeechController build({
    TtsEngine? systemEngine,
    TtsEngine? fallbackEngine,
    bool autoNext = true,
    double rate = 1.0,
    Duration Function(int length, double rate)? completionTimeout,
  }) {
    return SpeechController(
      castStore: store,
      bookId: 'book-1',
      systemEngine: systemEngine,
      fallbackEngine: fallbackEngine,
      initialRate: rate,
      initialAutoNextChapter: autoNext,
      completionTimeout: completionTimeout,
    );
  }

  setUp(() {
    storage = InMemoryReaderStorage();
    store = CastStore(storage);
    system = FakeTtsEngine();
    fallback = FakeTtsEngine(kind: SpeechEngineKind.silentFollow);
    controller = build(systemEngine: system, fallbackEngine: fallback);
  });

  tearDown(() {
    controller.dispose();
  });

  test('start 后 segments 非空、定位正确并保存新角色', () async {
    expect(controller.hasContent, isFalse);
    expect(controller.currentSegment, isNull);
    await controller.start(chapterIndex: 2, content: content);
    expect(controller.hasContent, isTrue);
    expect(controller.segments, isNotEmpty);
    expect(controller.currentIndex, 0);
    expect(controller.currentSegment, controller.segments[0]);
    expect(controller.chapterIndex, 2);
    expect(controller.state, SpeechPlaybackState.playing);
    expect(controller.isPlaying, isTrue);
    expect(controller.engineKind, SpeechEngineKind.systemVoice);
    expect(controller.statusMessage, isNull);
    expect(system.calls.single.text, controller.segments[0].text);
    expect(controller.cast.characterById('char:张三'), isNotNull);
    final loaded = await store.load('book-1');
    expect(loaded.characterById('char:张三'), isNotNull);
    expect(loaded.characterById('char:李四'), isNotNull);
  });

  test('fromCharOffset 定位：段内 / 段首 / 间隙 / 超出末尾 / 首段前', () async {
    // 换行符不属于任何段，用作段间“间隙”。
    const gapContent = '旁白第一句。\n旁白第二句。';
    await controller.start(chapterIndex: 0, content: gapContent);
    final segs = controller.segments;
    expect(segs.length, 2);
    expect(segs[1].start, greaterThan(segs[0].end));

    // 段内：取覆盖 offset 的段。
    await controller.start(
      chapterIndex: 0,
      content: gapContent,
      fromCharOffset: segs[1].start + 1,
    );
    expect(controller.currentIndex, 1);
    // 段首（start 处）归该段。
    await controller.start(
      chapterIndex: 0,
      content: gapContent,
      fromCharOffset: segs[1].start,
    );
    expect(controller.currentIndex, 1);
    // 间隙：未命中任何段，取 start <= offset 的最后一段。
    await controller.start(
      chapterIndex: 0,
      content: gapContent,
      fromCharOffset: segs[0].end,
    );
    expect(controller.currentIndex, 0);
    // 超出末尾：取最后一段而非回到 0。
    await controller.start(
      chapterIndex: 0,
      content: gapContent,
      fromCharOffset: gapContent.length + 10,
    );
    expect(controller.currentIndex, segs.length - 1);
    // 首段前：取首段（空行让首段从偏移 2 开始）。
    const leadingContent = '\n\n旁白第一句。\n旁白第二句。';
    await controller.start(chapterIndex: 0, content: leadingContent);
    expect(controller.segments.first.start, greaterThan(1));
    await controller.start(
      chapterIndex: 0,
      content: leadingContent,
      fromCharOffset: 1,
    );
    expect(controller.currentIndex, 0);

    // 原有多段内容：从第三段中间开始 → 第三段。
    await controller.start(chapterIndex: 0, content: content);
    final target = controller.segments[2].start + 1;
    await controller.start(
      chapterIndex: 0,
      content: content,
      fromCharOffset: target,
    );
    expect(controller.currentIndex, 2);
  });

  test('播放完成自动推进下一句，读完触发 onRequestChapter 并进入 buffering', () async {
    final requested = <int>[];
    final seen = <int?>[];
    controller.onRequestChapter = requested.add;
    controller.onCurrentSegmentChanged = (s) => seen.add(s?.index);
    await controller.start(chapterIndex: 4, content: content);
    expect(seen, <int?>[0]);
    expect(system.calls.length, 1);
    for (var i = 1; i < controller.segments.length; i++) {
      system.complete();
      expect(controller.currentIndex, i);
      expect(controller.state, SpeechPlaybackState.playing);
      expect(seen.last, i);
      expect(system.calls.length, i + 1);
      expect(system.calls.last.text, controller.segments[i].text);
    }
    system.complete();
    expect(controller.state, SpeechPlaybackState.buffering);
    expect(requested, <int>[5]);
    expect(controller.currentIndex, controller.segments.length - 1);
  });

  test('未注册 onRequestChapter 时读完置 idle', () async {
    await controller.start(chapterIndex: 0, content: content);
    for (var i = 0; i < controller.segments.length; i++) {
      system.complete();
    }
    expect(controller.state, SpeechPlaybackState.idle);
  });

  test('autoNextChapter=false 时读完置 idle 且不请求下一章', () async {
    final requested = <int>[];
    controller.onRequestChapter = requested.add;
    controller.setAutoNextChapter(false);
    expect(controller.autoNextChapter, isFalse);
    await controller.start(chapterIndex: 0, content: content);
    for (var i = 0; i < controller.segments.length; i++) {
      system.complete();
    }
    expect(controller.state, SpeechPlaybackState.idle);
    expect(requested, isEmpty);
  });

  test('pause 不推进，resume 从当前句重播，stop 回到 idle 并保留数据', () async {
    await controller.start(chapterIndex: 0, content: content);
    final firstDone = system.lastOnDone!;
    await controller.pause();
    expect(controller.state, SpeechPlaybackState.paused);
    expect(controller.isPlaying, isFalse);
    final stopsAfterPause = system.stopCount;
    expect(stopsAfterPause, greaterThanOrEqualTo(1));
    firstDone();
    expect(controller.currentIndex, 0);
    expect(controller.state, SpeechPlaybackState.paused);
    await controller.resume();
    expect(controller.state, SpeechPlaybackState.playing);
    expect(controller.currentIndex, 0);
    expect(system.calls.length, 2);
    expect(system.calls.last.text, controller.segments[0].text);
    system.complete();
    expect(controller.currentIndex, 1);
    await controller.stop();
    expect(controller.state, SpeechPlaybackState.idle);
    expect(controller.segments, isNotEmpty);
    expect(controller.cast.characterById('char:张三'), isNotNull);
    expect(controller.currentIndex, 1);
    final stale = system.lastOnDone;
    stale?.call();
    expect(controller.currentIndex, 1);
    expect(controller.state, SpeechPlaybackState.idle);
    expect(system.stopCount, greaterThan(stopsAfterPause));
  });

  test('nextSentence / previousSentence / jumpToSegment', () async {
    await controller.start(chapterIndex: 0, content: content);
    await controller.nextSentence();
    expect(controller.currentIndex, 1);
    expect(controller.state, SpeechPlaybackState.playing);
    expect(system.calls.last.text, controller.segments[1].text);
    await controller.previousSentence();
    expect(controller.currentIndex, 0);
    await controller.jumpToSegment(3);
    expect(controller.currentIndex, 3);
    expect(system.calls.last.text, controller.segments[3].text);
    await controller.jumpToSegment(99);
    expect(controller.currentIndex, controller.segments.length - 1);
    await controller.jumpToSegment(-5);
    expect(controller.currentIndex, 0);
    await controller.jumpToSegment(controller.segments.length - 1);
    await controller.nextSentence();
    expect(controller.state, SpeechPlaybackState.idle);
  });

  test('overrideSpeaker 更新 segment/confidence 并持久化，重新构造后仍生效', () async {
    await controller.start(chapterIndex: 1, content: content);
    final dialogue = controller.segments.indexWhere(
      (s) => s.text.contains('你好啊'),
    );
    expect(dialogue, greaterThan(0));
    expect(controller.segments[dialogue].speakerId, 'char:张三');
    await controller.overrideSpeaker(dialogue, 'char:李四');
    expect(controller.segments[dialogue].speakerId, 'char:李四');
    expect(controller.segments[dialogue].confidence, 1.0);
    expect(controller.cast.overrides, hasLength(1));
    final saved = await store.load('book-1');
    expect(saved.overrides, hasLength(1));
    expect(saved.overrides.single.chapterIndex, 1);
    expect(saved.overrides.single.speakerId, 'char:李四');
    expect(
      saved.overrides.single.hash,
      fnv1a32OfRange(
        content,
        controller.segments[dialogue].start,
        controller.segments[dialogue].end,
      ),
    );

    final controller2 = SpeechController(
      castStore: CastStore(storage),
      bookId: 'book-1',
      systemEngine: FakeTtsEngine(),
      fallbackEngine: FakeTtsEngine(kind: SpeechEngineKind.silentFollow),
    );
    await controller2.start(chapterIndex: 1, content: content);
    expect(controller2.segments[dialogue].speakerId, 'char:李四');
    expect(controller2.segments[dialogue].confidence, 1.0);
    controller2.dispose();

    await controller.overrideSpeaker(dialogue, null);
    expect(controller.segments[dialogue].speakerId, isNull);
    expect(controller.segments[dialogue].confidence, 1.0);
  });

  test('音色 pitch 与 rate*rateMul：旁白/男/女/童/年长', () async {
    final doc = CastDocument.empty('book-1')
        .upsertCharacter(
          const CharacterProfile(
            id: 'char:阿男',
            name: '阿男',
            kind: VoiceKind.maleAdult,
          ),
        )
        .upsertCharacter(
          const CharacterProfile(
            id: 'char:阿女',
            name: '阿女',
            kind: VoiceKind.femaleAdult,
          ),
        )
        .upsertCharacter(
          const CharacterProfile(
            id: 'char:阿童',
            name: '阿童',
            kind: VoiceKind.child,
          ),
        )
        .upsertCharacter(
          const CharacterProfile(
            id: 'char:阿老',
            name: '阿老',
            kind: VoiceKind.elder,
          ),
        );
    await store.save(doc);
    await controller.start(chapterIndex: 0, content: voiceContent);
    final byText = <String, SpeechSegment>{
      for (final s in controller.segments) s.text: s,
    };
    final expected = <String, List<double>>{
      '旁白开场。': <double>[1.0, 1.0],
      '「男声台词。」': <double>[0.88, 1.0],
      '「女声台词。」': <double>[1.12, 1.0],
      '「童声台词。」': <double>[1.30, 1.05],
      '「老声台词。」': <double>[0.78, 0.92],
    };
    for (final entry in expected.entries) {
      final seg = byText[entry.key];
      expect(seg, isNotNull, reason: entry.key);
      final voice = controller.voiceFor(seg!);
      expect(voice.pitch, closeTo(entry.value[0], 1e-9), reason: entry.key);
      expect(
        controller.rateForVoice(voice),
        closeTo(entry.value[1], 1e-9),
        reason: entry.key,
      );
    }
    expect(system.calls.first.pitch, 1.0);
    expect(system.calls.first.rate, 1.0);
    final childIndex = controller.segments.indexWhere(
      (s) => s.text == '「童声台词。」',
    );
    while (controller.currentIndex < childIndex) {
      system.complete();
    }
    expect(system.calls.last.text, '「童声台词。」');
    expect(system.calls.last.pitch, closeTo(1.30, 1e-9));
    expect(system.calls.last.rate, closeTo(1.05, 1e-9));
  });

  test('systemEngine 不可用降级 silentFollow 并设置中文 statusMessage', () async {
    system.available = false;
    await controller.start(chapterIndex: 0, content: content);
    expect(controller.engineKind, SpeechEngineKind.silentFollow);
    expect(controller.statusMessage, isNotNull);
    expect(controller.statusMessage, contains('静音跟读'));
    expect(controller.state, SpeechPlaybackState.playing);
    expect(system.calls, isEmpty);
    expect(fallback.calls.length, 1);
    expect(fallback.calls.first.text, controller.segments[0].text);
  });

  test('systemEngine 可用时 engineKind=systemVoice 且无 statusMessage', () async {
    await controller.start(chapterIndex: 0, content: content);
    expect(controller.engineKind, SpeechEngineKind.systemVoice);
    expect(controller.statusMessage, isNull);
    expect(system.calls.length, 1);
    expect(fallback.calls, isEmpty);
  });

  test('不传 systemEngine 时使用 fallback 且不算降级', () async {
    final fb = FakeTtsEngine(kind: SpeechEngineKind.silentFollow);
    final c = SpeechController(
      castStore: store,
      bookId: 'book-1',
      fallbackEngine: fb,
    );
    await c.start(chapterIndex: 0, content: content);
    expect(c.engineKind, SpeechEngineKind.silentFollow);
    expect(c.statusMessage, isNull);
    expect(fb.calls.length, 1);
    c.dispose();
  });

  test('setRate clamp 到 0.5..2.0 且 rate*rateMul 再次 clamp', () async {
    expect(controller.rate, 1.0);
    controller.setRate(0.1);
    expect(controller.rate, 0.5);
    controller.setRate(9.0);
    expect(controller.rate, 2.0);
    controller.setRate(1.5);
    expect(controller.rate, 1.5);
    final child = defaultVoiceFor(VoiceKind.child);
    final elder = defaultVoiceFor(VoiceKind.elder);
    controller.setRate(2.0);
    expect(controller.rateForVoice(child), 2.0);
    controller.setRate(1.5);
    expect(controller.rateForVoice(child), closeTo(1.575, 1e-9));
    controller.setRate(0.5);
    expect(controller.rateForVoice(elder), 0.5);
    controller.setRate(1.0);
    expect(controller.rateForVoice(elder), closeTo(0.92, 1e-9));
  });

  test('过期回调不推进（快速 start/start 与 stop）', () async {
    await controller.start(chapterIndex: 0, content: content);
    final oldDone = system.lastOnDone!;
    await controller.start(chapterIndex: 0, content: content);
    expect(system.calls.length, 2);
    oldDone();
    expect(controller.currentIndex, 0);
    expect(controller.state, SpeechPlaybackState.playing);
    system.complete();
    expect(controller.currentIndex, 1);
    final secondDone = system.lastOnDone!;
    await controller.stop();
    secondDone();
    expect(controller.currentIndex, 1);
    expect(controller.state, SpeechPlaybackState.idle);
  });

  test('引擎 speak 抛错时置 idle 并设置中文 statusMessage', () async {
    system.throwOnSpeak = true;
    await controller.start(chapterIndex: 0, content: content);
    expect(controller.state, SpeechPlaybackState.idle);
    expect(controller.statusMessage, isNotNull);
    expect(controller.statusMessage, contains('朗读失败'));
    expect(controller.segments, isNotEmpty);
  });

  test('dispose 后不再推进', () async {
    final c = SpeechController(
      castStore: store,
      bookId: 'book-1',
      systemEngine: system,
      fallbackEngine: fallback,
    );
    await c.start(chapterIndex: 0, content: content);
    final done = system.lastOnDone!;
    c.dispose();
    done();
    expect(c.currentIndex, 0);
    expect(c.state, SpeechPlaybackState.idle);
  });

  test('dispose 自建 fallback 时释放内部静音引擎（不泄漏定时器）', () async {
    final c = SpeechController(castStore: store, bookId: 'book-1');
    await c.start(chapterIndex: 0, content: content);
    expect(c.engineKind, SpeechEngineKind.silentFollow);
    c.dispose();
  });

  test('updateCast 保存并替换 cast，新音色从下一句生效且不重播当前句', () async {
    await controller.start(chapterIndex: 0, content: content);
    final index = controller.segments.indexWhere(
      (s) => s.speakerId == 'char:张三',
    );
    expect(index, greaterThan(0));
    final updated = controller.cast.updateCharacter(
      'char:张三',
      voiceId: 'elder',
    );
    await controller.updateCast(updated);
    expect(controller.cast.characterById('char:张三')!.voiceId, 'elder');
    final saved = await store.load('book-1');
    expect(saved.characterById('char:张三')!.voiceId, 'elder');
    while (controller.currentIndex < index) {
      system.complete();
    }
    expect(controller.currentIndex, index);
    expect(system.calls.last.text, controller.segments[index].text);
    expect(system.calls.last.pitch, closeTo(0.78, 1e-9));
    // 正在播当前句时再改音色：不重播当前句
    final callsNow = system.calls.length;
    await controller.updateCast(
      controller.cast.updateCharacter('char:张三', voiceId: 'child'),
    );
    expect(system.calls.length, callsNow);
    expect(controller.state, SpeechPlaybackState.playing);
    expect(controller.currentIndex, index);
  });

  test('previewVoice 朗读试听文本且不改变 state/currentIndex', () async {
    await controller.start(chapterIndex: 0, content: content);
    final indexBefore = controller.currentIndex;
    final callsBefore = system.calls.length;
    await controller.previewVoice('char:张三');
    expect(controller.state, SpeechPlaybackState.playing);
    expect(controller.currentIndex, indexBefore);
    expect(system.calls.length, callsBefore + 1);
    final call = system.calls.last;
    expect(call.text, '你好，我是张三。');
    expect(call.pitch, closeTo(0.88, 1e-9));
    // 试听结束 → 重播当前句
    system.complete();
    expect(system.calls.length, callsBefore + 2);
    expect(system.calls.last.text, controller.segments[indexBefore].text);
    expect(controller.state, SpeechPlaybackState.playing);
    expect(controller.currentIndex, indexBefore);
  });

  test('previewVoice 失败静默设置 statusMessage', () async {
    system.throwOnSpeak = true;
    await controller.previewVoice('char:张三');
    expect(controller.state, SpeechPlaybackState.idle);
    expect(controller.currentIndex, 0);
    expect(controller.statusMessage, isNotNull);
    expect(controller.statusMessage, contains('试听失败'));
  });

  test('previewVoice 未 start 且系统引擎不可用：降级静音跟读并提示，不改状态', () async {
    system.available = false;
    expect(controller.state, SpeechPlaybackState.idle);
    expect(controller.currentIndex, 0);
    await controller.previewVoice('char:张三');
    expect(controller.engineKind, SpeechEngineKind.silentFollow);
    expect(controller.statusMessage, contains('静音跟读'));
    expect(controller.state, SpeechPlaybackState.idle);
    expect(controller.currentIndex, 0);
    expect(controller.currentSegment, isNull);
    expect(system.calls, isEmpty);
    expect(fallback.calls.single.text, '你好，我是张三。');
  });

  test('引擎 onError 后置 idle + 中文提示，迟到的完成事件不再推进', () async {
    await controller.start(chapterIndex: 0, content: content);
    expect(controller.state, SpeechPlaybackState.playing);
    final staleDone = system.lastOnDone!;
    system.fail(StateError('platform tts error'));
    expect(controller.state, SpeechPlaybackState.idle);
    expect(controller.statusMessage, contains('朗读出错'));
    expect(controller.currentIndex, 0);
    expect(controller.segments, isNotEmpty);
    // 错误后迟到的完成回调不再推进。
    staleDone();
    expect(controller.currentIndex, 0);
    expect(controller.state, SpeechPlaybackState.idle);
  });

  test('完成看门狗超时：停止引擎、置 idle + 超时提示、不再推进', () async {
    final c = build(
      systemEngine: system,
      fallbackEngine: fallback,
      completionTimeout: (int length, double rate) =>
          const Duration(milliseconds: 30),
    );
    addTearDown(c.dispose);
    final requested = <int>[];
    c.onRequestChapter = requested.add;
    await c.start(chapterIndex: 0, content: content);
    expect(c.state, SpeechPlaybackState.playing);
    final stopsBefore = system.stopCount;
    final staleDone = system.lastOnDone!;
    await Future<void>.delayed(const Duration(milliseconds: 90));
    expect(c.state, SpeechPlaybackState.idle);
    expect(c.statusMessage, contains('超时'));
    expect(c.currentIndex, 0);
    expect(system.calls.length, 1);
    expect(system.stopCount, greaterThan(stopsBefore));
    expect(requested, isEmpty);
    staleDone();
    expect(c.currentIndex, 0);
    expect(c.state, SpeechPlaybackState.idle);
  });

  testWidgets('正常 onDone 完成后取消看门狗：不残留定时器也不报超时', (tester) async {
    final sys = FakeTtsEngine();
    final fb = FakeTtsEngine(kind: SpeechEngineKind.silentFollow);
    final c = SpeechController(
      castStore: store,
      bookId: 'book-1',
      systemEngine: sys,
      fallbackEngine: fb,
      initialAutoNextChapter: false,
      completionTimeout: (int length, double rate) =>
          const Duration(minutes: 1),
    );
    await c.start(chapterIndex: 0, content: content);
    expect(c.state, SpeechPlaybackState.playing);
    for (var i = 0; i < c.segments.length; i++) {
      // 让每次 speak 的看门狗定时器先被布防，再触发正常完成。
      await tester.pump(const Duration(milliseconds: 1));
      sys.complete();
    }
    await tester.pump(const Duration(milliseconds: 10));
    expect(c.state, SpeechPlaybackState.idle);
    expect(c.statusMessage, isNull);
    expect(c.currentIndex, c.segments.length - 1);
    // 若看门狗未被取消，测试结束会因挂起的 Timer 失败。
    c.dispose();
  });

  test('pause / stop 取消看门狗：之后不会被超时改成 idle', () async {
    final c = build(
      systemEngine: system,
      fallbackEngine: fallback,
      completionTimeout: (int length, double rate) =>
          const Duration(milliseconds: 25),
    );
    addTearDown(c.dispose);
    await c.start(chapterIndex: 0, content: content);
    await c.pause();
    expect(c.state, SpeechPlaybackState.paused);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(c.state, SpeechPlaybackState.paused);
    expect(c.statusMessage, isNull);
    expect(c.currentIndex, 0);
    // 暂停后引擎迟到的 onError 也不应改变状态。
    final staleError = system.lastOnError;
    staleError?.call(StateError('late error'));
    expect(c.state, SpeechPlaybackState.paused);
    expect(c.statusMessage, isNull);

    await c.resume();
    expect(c.state, SpeechPlaybackState.playing);
    await c.stop();
    expect(c.state, SpeechPlaybackState.idle);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(c.state, SpeechPlaybackState.idle);
    expect(c.statusMessage, isNull);
    expect(c.currentIndex, 0);
  });

  test('start 等待 castStore.load 期间 updateCast 修改角色：不被旧名册覆盖', () async {
    await store.save(
      CastDocument.empty('book-1').upsertCharacter(
        const CharacterProfile(id: 'char:张三', name: '张三'),
      ),
    );
    final delayed = _DelayedCastStore(storage);
    delayed.loadGate = Completer<void>();
    final sys = FakeTtsEngine();
    final fb = FakeTtsEngine(kind: SpeechEngineKind.silentFollow);
    final c = SpeechController(
      castStore: delayed,
      bookId: 'book-1',
      systemEngine: sys,
      fallbackEngine: fb,
    );
    addTearDown(c.dispose);
    final startFuture = c.start(chapterIndex: 0, content: content);
    await Future<void>.delayed(Duration.zero);
    expect(delayed.loadCalls, 1);
    // 加载尚未完成时用户改了张三的音色。
    await c.updateCast(
      c.cast
          .upsertCharacter(const CharacterProfile(id: 'char:张三', name: '张三'))
          .updateCharacter('char:张三', voiceId: 'child'),
    );
    expect(c.cast.characterById('char:张三')!.voiceId, 'child');
    // 旧名册（张三无 voiceId）此刻才返回。
    delayed.loadGate!.complete();
    await startFuture;
    expect(c.cast.characterById('char:张三')!.voiceId, 'child');
    expect(c.state, SpeechPlaybackState.playing);
    final saved = await store.load('book-1');
    expect(saved.characterById('char:张三')!.voiceId, 'child');
    // 分析出的其他角色仍被并入并保存。
    expect(saved.characterById('char:李四'), isNotNull);
  });

  test('dispose 释放传入的 systemEngine 与 fallbackEngine（不重复 dispose）', () async {
    final sys = FakeTtsEngine();
    final fb = FakeTtsEngine(kind: SpeechEngineKind.silentFollow);
    final c = SpeechController(
      castStore: store,
      bookId: 'book-1',
      systemEngine: sys,
      fallbackEngine: fb,
    );
    await c.start(chapterIndex: 0, content: content);
    c.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 1));
    expect(sys.disposeCount, 1);
    expect(fb.disposeCount, 1);
    // 幂等：再次 dispose 不再释放。
    c.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 1));
    expect(sys.disposeCount, 1);
    expect(fb.disposeCount, 1);
  });
}
