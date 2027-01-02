import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/tts_engine.dart';

void main() {
  group('SilentTtsEngine', () {
    test('kind 与 isAvailable', () async {
      final engine = SilentTtsEngine();
      expect(engine.kind, SpeechEngineKind.silentFollow);
      expect(await engine.isAvailable(), isTrue);
      await engine.dispose();
    });

    test('时长估算：每字符约 180ms / rate，夹在 350ms..12s', () {
      final engine = SilentTtsEngine();
      expect(engine.estimateDuration('abcd', 1.0).inMilliseconds, 720);
      expect(engine.estimateDuration('a', 1.0).inMilliseconds, 350);
      expect(engine.estimateDuration('', 1.0).inMilliseconds, 350);
      expect(engine.estimateDuration('abcd', 2.0).inMilliseconds, 360);
      expect(engine.estimateDuration('abcd', 0.5).inMilliseconds, 1440);
      expect(engine.estimateDuration('字' * 200, 1.0).inMilliseconds, 12000);
    });

    testWidgets('到点调用 onDone', (tester) async {
      final engine = SilentTtsEngine();
      var done = 0;
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => done++,
      );
      await tester.pump(const Duration(milliseconds: 359));
      expect(done, 0);
      await tester.pump(const Duration(milliseconds: 2));
      expect(done, 1);
      await engine.dispose();
    });

    testWidgets('stop 取消定时器，不再调用 onDone', (tester) async {
      final engine = SilentTtsEngine();
      var done = 0;
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => done++,
      );
      await engine.stop();
      await tester.pump(const Duration(seconds: 2));
      expect(done, 0);
      await engine.dispose();
    });

    testWidgets('重复 speak 先取消旧定时器，只触发新回调', (tester) async {
      final engine = SilentTtsEngine();
      var doneA = 0;
      var doneB = 0;
      await engine.speak(
        text: 'a',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneA++,
      );
      await tester.pump(const Duration(milliseconds: 100));
      await engine.speak(
        text: 'bbbb',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneB++,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(doneA, 0);
      expect(doneB, 0);
      await tester.pump(const Duration(milliseconds: 500));
      expect(doneA, 0);
      expect(doneB, 1);
      await engine.dispose();
    });

    testWidgets('dispose 后 speak 不触发 onDone', (tester) async {
      final engine = SilentTtsEngine();
      var done = 0;
      await engine.dispose();
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => done++,
      );
      await tester.pump(const Duration(seconds: 2));
      expect(done, 0);
    });
  });
}
