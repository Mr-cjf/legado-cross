import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:legado_cross/features/reader/speech/flutter_tts_engine.dart';
import 'package:legado_cross/features/reader/speech/tts_engine.dart';

const MethodChannel _ttsChannel = MethodChannel('flutter_tts');

/// 记录 flutter_tts 通道上的调用并按需定制返回值。
class _TtsMock {
  final List<MethodCall> calls = <MethodCall>[];

  /// 自定义响应；返回 [defaultResponse] 或为 null 时走默认成功响应。
  Object? Function(MethodCall call)? onCall;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final handler = onCall;
    if (handler != null) return handler(call);
    return defaultResponse(call);
  }

  /// 默认：语言 / pitch / rate / speak / stop / awaitSpeakCompletion 均成功返回 1。
  static Object? defaultResponse(MethodCall call) {
    switch (call.method) {
      case 'setLanguage':
      case 'setPitch':
      case 'setSpeechRate':
      case 'speak':
      case 'stop':
      case 'awaitSpeakCompletion':
        return 1;
      case 'getLanguages':
        return <String>['zh-CN', 'en-US'];
      default:
        return 1;
    }
  }

  List<MethodCall> callsOf(String method) =>
      calls.where((MethodCall call) => call.method == method).toList();

  List<Object?> argsOf(String method) => callsOf(method)
      .map((MethodCall call) => call.arguments)
      .toList();

  List<String> speakTexts() =>
      callsOf('speak').map((MethodCall call) => _speakText(call)).toList();

  int indexOf(String method) =>
      calls.indexWhere((MethodCall call) => call.method == method);

  static String _speakText(MethodCall call) {
    final arguments = call.arguments;
    if (arguments is String) return arguments;
    if (arguments is Map) return '${arguments['text']}';
    return '$arguments';
  }
}

/// 模拟平台 → Dart 的事件（speak.onComplete / speak.onCancel / speak.onError 等）。
Future<void> _emitPlatformEvent(String method, [Object? arguments]) async {
  final ByteData data = const StandardMethodCodec()
      .encodeMethodCall(MethodCall(method, arguments));
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage('flutter_tts', data, null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _TtsMock mock;

  setUp(() {
    mock = _TtsMock();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ttsChannel, mock.handle);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ttsChannel, null);
    _ttsChannel.setMethodCallHandler(null);
  });

  FlutterTtsEngine newEngine({
    Duration availabilityTimeout = const Duration(seconds: 2),
  }) => FlutterTtsEngine(
    tts: FlutterTts(),
    availabilityTimeout: availabilityTimeout,
  );

  group('mapSpeechRate', () {
    test('0.5–2.0 线性映射到 0.0–1.0（用户 1.0 → 0.5）', () {
      expect(FlutterTtsEngine.mapSpeechRate(0.5), closeTo(0.25, 1e-12));
      expect(FlutterTtsEngine.mapSpeechRate(1.0), closeTo(0.5, 1e-12));
      expect(FlutterTtsEngine.mapSpeechRate(1.5), closeTo(0.75, 1e-12));
      expect(FlutterTtsEngine.mapSpeechRate(2.0), closeTo(1.0, 1e-12));
    });

    test('越界夹在 0.0–1.0，NaN 回退 0.5', () {
      expect(FlutterTtsEngine.mapSpeechRate(0.0), 0.0);
      expect(FlutterTtsEngine.mapSpeechRate(-5.0), 0.0);
      expect(FlutterTtsEngine.mapSpeechRate(0.25), closeTo(0.125, 1e-12));
      expect(FlutterTtsEngine.mapSpeechRate(3.0), 1.0);
      expect(FlutterTtsEngine.mapSpeechRate(double.infinity), 1.0);
      expect(FlutterTtsEngine.mapSpeechRate(double.negativeInfinity), 0.0);
      expect(FlutterTtsEngine.mapSpeechRate(double.nan), 0.5);
    });
  });

  group('kind 与 isAvailable', () {
    test('kind 为 systemVoice', () {
      final engine = newEngine();
      expect(engine.kind, SpeechEngineKind.systemVoice);
    });

    test('setLanguage(zh-CN) 返回 1 → true，结果被缓存（不再调用平台）', () async {
      final engine = newEngine();
      expect(await engine.isAvailable(), isTrue);
      expect(mock.argsOf('setLanguage'), <Object?>['zh-CN']);
      expect(mock.argsOf('getLanguages'), isEmpty);
      expect(mock.callsOf('isLanguageAvailable'), isEmpty);

      final countBefore = mock.calls.length;
      expect(await engine.isAvailable(), isTrue);
      expect(mock.calls.length, countBefore);
    });

    test('zh-CN 返回 0 时回退 zh 成功 → true', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'setLanguage') {
          return call.arguments == 'zh-CN' ? 0 : 1;
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      expect(await engine.isAvailable(), isTrue);
      expect(mock.argsOf('setLanguage'), <Object?>['zh-CN', 'zh']);
      expect(mock.argsOf('getLanguages'), isEmpty);
    });

    test('setLanguage 全部失败，getLanguages 含中文（大小写/下划线变体）→ true', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'setLanguage') return 0;
        if (call.method == 'getLanguages') {
          return <String>['en-US', 'ZH_cn'];
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      expect(await engine.isAvailable(), isTrue);
      expect(mock.argsOf('setLanguage'), <Object?>['zh-CN', 'zh']);
      expect(mock.callsOf('isLanguageAvailable'), isEmpty);
    });

    test('setLanguage 全部失败且 getLanguages 不含中文 → false', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'setLanguage') return 0;
        if (call.method == 'getLanguages') {
          return <String>['en-US', 'ja-JP'];
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      expect(await engine.isAvailable(), isFalse);
    });

    test('setLanguage 抛 MissingPluginException 时用 getLanguages 兜底 → true', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'setLanguage') {
          throw MissingPluginException('flutter_tts 平台实现缺失');
        }
        if (call.method == 'getLanguages') {
          return <String>['zh-CN', 'en-US'];
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      expect(await engine.isAvailable(), isTrue);
    });

    test('平台调用全部抛异常 → false 且不抛出', () async {
      mock.onCall = (MethodCall call) {
        throw MissingPluginException('无平台实现');
      };
      final engine = newEngine();
      expect(await engine.isAvailable(), isFalse);
    });

    test('不可用结果也会被缓存', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'setLanguage') return 0;
        if (call.method == 'getLanguages') return <String>['en-US'];
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      expect(await engine.isAvailable(), isFalse);
      final countBefore = mock.calls.length;
      expect(await engine.isAvailable(), isFalse);
      expect(mock.calls.length, countBefore);
    });

    test('探测超时 → false 且不抛出（不等迟到的成功响应）', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'setLanguage') {
          return Future<Object?>.delayed(
            const Duration(milliseconds: 200),
            () => 1,
          );
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine(
        availabilityTimeout: const Duration(milliseconds: 20),
      );
      expect(await engine.isAvailable(), isFalse);
      // 等迟到的 setLanguage 响应完成，避免遗留的定时器影响后续用例。
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
  });

  group('speak', () {
    test('设置语言 / pitch / rate 后调用 speak(text)，完成由回调驱动', () async {
      final engine = newEngine();
      expect(await engine.isAvailable(), isTrue);
      mock.calls.clear();

      var doneCount = 0;
      await engine.speak(
        text: '你好世界',
        pitch: 1.25,
        rate: 1.5,
        onDone: () => doneCount++,
      );

      expect(mock.argsOf('setLanguage'), <Object?>['zh-CN']);
      expect(mock.argsOf('setPitch'), <Object?>[1.25]);
      expect(mock.argsOf('setSpeechRate'), <Object?>[0.75]);
      expect(mock.argsOf('awaitSpeakCompletion'), <Object?>[false]);
      expect(mock.speakTexts(), <String>['你好世界']);
      expect(doneCount, 0, reason: 'speak 返回后尚未收到 completion 事件');

      // 顺序：stop → setLanguage → setPitch → setSpeechRate → awaitSpeakCompletion → speak
      final stopIndex = mock.indexOf('stop');
      final languageIndex = mock.indexOf('setLanguage');
      final pitchIndex = mock.indexOf('setPitch');
      final rateIndex = mock.indexOf('setSpeechRate');
      final awaitIndex = mock.indexOf('awaitSpeakCompletion');
      final speakIndex = mock.indexOf('speak');
      expect(stopIndex, greaterThanOrEqualTo(0));
      expect(stopIndex, lessThan(languageIndex));
      expect(languageIndex, lessThan(pitchIndex));
      expect(pitchIndex, lessThan(rateIndex));
      expect(rateIndex, lessThan(awaitIndex));
      expect(awaitIndex, lessThan(speakIndex));
    });

    test('pitch 越界夹到 0.5–2.0（NaN 回退 1.0）', () async {
      final engine = newEngine();
      await engine.speak(text: '一', pitch: 3.0, rate: 1.0, onDone: () {});
      await engine.speak(text: '二', pitch: 0.1, rate: 1.0, onDone: () {});
      await engine.speak(
        text: '三',
        pitch: double.nan,
        rate: 1.0,
        onDone: () {},
      );
      expect(mock.argsOf('setPitch'), <Object?>[2.0, 0.5, 1.0]);
    });

    test('rate 越界时映射结果夹在 0.0–1.0', () async {
      final engine = newEngine();
      await engine.speak(text: '一', pitch: 1.0, rate: 0.0, onDone: () {});
      await engine.speak(text: '二', pitch: 1.0, rate: 3.0, onDone: () {});
      expect(mock.argsOf('setSpeechRate'), <Object?>[0.0, 1.0]);
    });

    test('未探测过 isAvailable 时，speak 自行设置语言 zh-CN', () async {
      final engine = newEngine();
      await engine.speak(text: '你好', pitch: 1.0, rate: 1.0, onDone: () {});
      expect(mock.argsOf('setLanguage'), <Object?>['zh-CN']);
      expect(mock.speakTexts(), <String>['你好']);
    });

    test('isAvailable 选定的语言为 zh 时，speak 用 zh 设置语言', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'setLanguage') {
          return call.arguments == 'zh-CN' ? 0 : 1;
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      expect(await engine.isAvailable(), isTrue);
      mock.calls.clear();
      await engine.speak(text: '你好', pitch: 1.0, rate: 1.0, onDone: () {});
      expect(mock.argsOf('setLanguage'), <Object?>['zh']);
    });

    test('getLanguages 兜底命中后，speak 仍尝试 setLanguage 设置语言', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'setLanguage') return 0;
        if (call.method == 'getLanguages') {
          return <String>['zh-CN', 'en-US'];
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      expect(await engine.isAvailable(), isTrue);
      mock.calls.clear();
      await engine.speak(text: '你好', pitch: 1.0, rate: 1.0, onDone: () {});
      expect(mock.argsOf('setLanguage'), <Object?>['zh-CN', 'zh']);
      expect(mock.speakTexts(), <String>['你好']);
    });

    test('重复 speak 先 stop 旧句，旧句的 onDone 不再触发', () async {
      final engine = newEngine();
      var firstDone = 0;
      var secondDone = 0;
      await engine.speak(
        text: '第一句',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => firstDone++,
      );
      mock.calls.clear();
      await engine.speak(
        text: '第二句',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => secondDone++,
      );

      expect(mock.calls.first.method, 'stop');
      expect(mock.speakTexts(), <String>['第二句']);
      expect(mock.indexOf('stop'), lessThan(mock.indexOf('speak')));

      // 平台的完成事件只推进当前句；旧句回调不会触发。
      await _emitPlatformEvent('speak.onComplete');
      expect(firstDone, 0);
      expect(secondDone, 1);
    });

    test('speak 返回 0（busy）时先 stop 再重试一次并成功', () async {
      var speakCalls = 0;
      mock.onCall = (MethodCall call) {
        if (call.method == 'speak') {
          speakCalls++;
          return speakCalls == 1 ? 0 : 1;
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      var doneCount = 0;
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneCount++,
      );

      expect(speakCalls, 2);
      final speakIndexes = <int>[
        for (var i = 0; i < mock.calls.length; i++)
          if (mock.calls[i].method == 'speak') i,
      ];
      expect(speakIndexes.length, 2);
      final between = mock.calls
          .sublist(speakIndexes.first + 1, speakIndexes.last)
          .map((MethodCall call) => call.method)
          .toList();
      expect(between, contains('stop'), reason: '重试前必须先 stop 残留队列');

      await _emitPlatformEvent('speak.onComplete');
      expect(doneCount, 1);
    });

    test('speak 首次抛 PlatformException 时 stop 后重试成功', () async {
      var speakCalls = 0;
      mock.onCall = (MethodCall call) {
        if (call.method == 'speak') {
          speakCalls++;
          if (speakCalls == 1) {
            throw PlatformException(code: 'busy');
          }
          return 1;
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      await engine.speak(text: '你好', pitch: 1.0, rate: 1.0, onDone: () {});
      expect(speakCalls, 2);
    });

    test('speak 重试后仍失败（返回 0）时抛出 StateError 且不调用 onDone', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'speak') return 0;
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      var doneCount = 0;
      await expectLater(
        engine.speak(
          text: '你好',
          pitch: 1.0,
          rate: 1.0,
          onDone: () => doneCount++,
        ),
        throwsA(isA<StateError>()),
      );
      expect(mock.callsOf('speak').length, 2);
      expect(doneCount, 0);
      // 失败后迟到的完成事件也不再推进。
      await _emitPlatformEvent('speak.onComplete');
      expect(doneCount, 0);
    });

    test('speak 重试后仍抛异常时抛出 StateError', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'speak') {
          throw PlatformException(code: 'init-failed');
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      await expectLater(
        engine.speak(text: '你好', pitch: 1.0, rate: 1.0, onDone: () {}),
        throwsA(isA<StateError>()),
      );
      expect(mock.callsOf('speak').length, 2);
    });

    test('speak 开头的 stop 抛异常也不阻塞本次朗读', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'stop') {
          throw PlatformException(code: 'stop-failed');
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      await engine.speak(text: '你好', pitch: 1.0, rate: 1.0, onDone: () {});
      expect(mock.speakTexts(), <String>['你好']);
    });
  });

  group('平台回调 → onDone', () {
    test('speak.onComplete 触发 onDone 且同一句只触发一次', () async {
      final engine = newEngine();
      var doneCount = 0;
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneCount++,
      );
      expect(doneCount, 0);
      await _emitPlatformEvent('speak.onComplete');
      expect(doneCount, 1);
      await _emitPlatformEvent('speak.onComplete');
      expect(doneCount, 1, reason: '重复完成事件不应重复推进');
    });

    test('speak.onCancel 与 speak.onError 不触发 onDone', () async {
      final engine = newEngine();
      var doneCount = 0;
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneCount++,
      );
      await _emitPlatformEvent('speak.onCancel');
      await _emitPlatformEvent('speak.onError', 'tts error');
      expect(doneCount, 0);
    });

    test('armed 期间 speak.onError 触发 onError 仅一次，且不触发 onDone', () async {
      final engine = newEngine();
      var doneCount = 0;
      final errors = <Object>[];
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneCount++,
        onError: (Object error) => errors.add(error),
      );
      await _emitPlatformEvent('speak.onError', 'tts error');
      expect(errors, hasLength(1));
      expect(doneCount, 0);
      // 后续的错误 / 取消 / 完成事件都不再重复上报或推进。
      await _emitPlatformEvent('speak.onError', 'tts error 2');
      await _emitPlatformEvent('speak.onCancel');
      await _emitPlatformEvent('speak.onComplete');
      expect(errors, hasLength(1));
      expect(doneCount, 0);
    });

    test('armed 期间 speak.onCancel（平台主动取消）触发 onError', () async {
      final engine = newEngine();
      var doneCount = 0;
      final errors = <Object>[];
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneCount++,
        onError: (Object error) => errors.add(error),
      );
      await _emitPlatformEvent('speak.onCancel');
      expect(errors, hasLength(1));
      expect(doneCount, 0);
      await _emitPlatformEvent('speak.onComplete');
      expect(doneCount, 0);
    });

    test('stop() 引发的取消 / 之后的迟到事件不触发 onError 与 onDone', () async {
      final engine = newEngine();
      var doneCount = 0;
      final errors = <Object>[];
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneCount++,
        onError: (Object error) => errors.add(error),
      );
      await engine.stop();
      await _emitPlatformEvent('speak.onCancel');
      await _emitPlatformEvent('speak.onError', 'tts error');
      await _emitPlatformEvent('speak.onComplete');
      expect(errors, isEmpty);
      expect(doneCount, 0);
    });

    test('被新一次 speak 取代的旧句错误不触发新句的 onError / onDone', () async {
      final engine = newEngine();
      var firstDone = 0;
      var secondDone = 0;
      final firstErrors = <Object>[];
      final secondErrors = <Object>[];
      await engine.speak(
        text: '第一句',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => firstDone++,
        onError: (Object error) => firstErrors.add(error),
      );
      await engine.speak(
        text: '第二句',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => secondDone++,
        onError: (Object error) => secondErrors.add(error),
      );
      await _emitPlatformEvent('speak.onError', 'old sentence error');
      expect(firstErrors, isEmpty);
      expect(secondErrors, hasLength(1));
      expect(firstDone, 0);
      expect(secondDone, 0);
    });

    test('正常 speak.onComplete 后迟到的 speak.onError 不触发 onError', () async {
      final engine = newEngine();
      var doneCount = 0;
      final errors = <Object>[];
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneCount++,
        onError: (Object error) => errors.add(error),
      );
      await _emitPlatformEvent('speak.onComplete');
      expect(doneCount, 1);
      await _emitPlatformEvent('speak.onError', 'late error');
      expect(errors, isEmpty);
      expect(doneCount, 1);
    });

    test('stop 后迟到的 speak.onComplete 不触发 onDone', () async {
      final engine = newEngine();
      var doneCount = 0;
      await engine.speak(
        text: '你好',
        pitch: 1.0,
        rate: 1.0,
        onDone: () => doneCount++,
      );
      await engine.stop();
      await _emitPlatformEvent('speak.onComplete');
      expect(doneCount, 0);
    });
  });

  group('stop 与 dispose', () {
    test('stop 吞掉平台异常，不抛出', () async {
      mock.onCall = (MethodCall call) {
        if (call.method == 'stop') {
          throw PlatformException(code: 'stop-failed');
        }
        return _TtsMock.defaultResponse(call);
      };
      final engine = newEngine();
      await expectLater(engine.stop(), completes);
    });

    test('dispose 幂等，之后不再朗读且不抛异常', () async {
      final engine = newEngine();
      await engine.isAvailable();
      mock.calls.clear();
      await engine.dispose();
      expect(mock.callsOf('stop').length, 1);

      await engine.dispose();
      expect(
        mock.callsOf('stop').length,
        1,
        reason: '重复 dispose 不应再次调用平台 stop',
      );

      await engine.speak(text: '你好', pitch: 1.0, rate: 1.0, onDone: () {});
      expect(mock.callsOf('speak'), isEmpty);
      await expectLater(engine.stop(), completes);
    });
  });
}
