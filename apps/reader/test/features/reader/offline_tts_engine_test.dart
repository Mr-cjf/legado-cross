import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/offline_tts_engine.dart';
import 'package:legado_cross/features/reader/speech/offline_voice_store.dart';
import 'package:legado_cross/features/reader/speech/tts_engine.dart';

Uint8List _demoArchive() {
  final archive = Archive();
  final files = <String, String>{
    'sherpa-onnx-demo/model.onnx': 'fake-onnx',
    'sherpa-onnx-demo/tokens.txt': 'a 1\n',
    'sherpa-onnx-demo/lexicon.txt': '你好 ni3 hao3\n',
  };
  files.forEach((name, content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(GZipEncoder().encode(TarEncoder().encode(archive))!);
}

final Uint8List _fakeWav = encodePcm16Wav(
  Float32List.fromList(<double>[0.0, 0.25, -0.5, 0.75]),
  16000,
);

class _FakeRuntime implements OfflineTtsRuntime {
  final List<String> loaded = <String>[];
  final List<Map<String, Object>> calls = <Map<String, Object>>[];
  Object? loadError;
  Object? synthError;
  int disposals = 0;

  @override
  Future<void> load(String modelDir) async {
    loaded.add(modelDir);
    if (loadError != null) throw loadError!;
  }

  @override
  Future<Uint8List> synthesizeWav({
    required String text,
    required int speakerId,
    required double speed,
  }) async {
    calls.add(<String, Object>{
      'text': text,
      'speakerId': speakerId,
      'speed': speed,
    });
    if (synthError != null) throw synthError!;
    return _fakeWav;
  }

  @override
  Future<void> dispose() async {
    disposals++;
  }
}

class _FakePlayer implements OfflineTtsAudioPlayer {
  final List<String> played = <String>[];
  final List<Completer<void>> _pending = <Completer<void>>[];
  Completer<void>? _nextStarted;
  bool disposed = false;

  Completer<void> expectPlay() {
    final c = Completer<void>();
    _nextStarted = c;
    return c;
  }

  @override
  Future<void> playFile(String filePath) async {
    played.add(filePath);
    final started = _nextStarted;
    _nextStarted = null;
    if (started != null && !started.isCompleted) started.complete();
    final c = Completer<void>();
    _pending.add(c);
    await c.future;
  }

  void finishNext() {
    _pending.removeAt(0).complete();
  }

  void finishAll() {
    final pending = List<Completer<void>>.of(_pending);
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) c.complete();
    }
  }

  @override
  Future<void> stop() async {
    finishAll();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    finishAll();
  }
}

void main() {
  late Directory root;
  late OfflineVoiceStore store;
  late OfflineVoicePack pack;
  late _FakeRuntime runtime;
  late _FakePlayer player;
  late OfflineTtsEngine engine;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('offline_tts_engine_test');
    final gz = _demoArchive();
    pack = OfflineVoicePack(
      id: 'demo',
      label: 'demo',
      url: 'https://example.invalid/sherpa-onnx-demo.tar.gz',
      sizeBytes: gz.length,
      voiceCount: 5,
    );
    store = OfflineVoiceStore(
      baseDir: root,
      downloader: (uri) async => Stream<List<int>>.value(gz),
    );
    await store.download(pack);
    runtime = _FakeRuntime();
    player = _FakePlayer();
    engine = OfflineTtsEngine(
      store: store,
      pack: pack,
      runtimeFactory: () => runtime,
      playerFactory: () => player,
    );
  });

  tearDown(() async {
    try {
      await engine.dispose();
    } catch (_) {}
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('kind 与 isAvailable：已安装为 true，未安装为 false', () async {
    expect(engine.kind, SpeechEngineKind.offline);
    expect(await engine.isAvailable(), isTrue);
    // isAvailable 不加载模型。
    expect(runtime.loaded, isEmpty);

    final emptyDir = await Directory.systemTemp.createTemp('offline_tts_empty');
    addTearDown(() => emptyDir.delete(recursive: true));
    final emptyStore = OfflineVoiceStore(baseDir: emptyDir);
    final missing = OfflineTtsEngine(
      store: emptyStore,
      pack: pack,
      runtimeFactory: () => _FakeRuntime(),
      playerFactory: () => _FakePlayer(),
    );
    expect(await missing.isAvailable(), isFalse);
    await missing.dispose();
  });

  test('speaker 映射：池 id 与 offline: 前缀', () {
    expect(engine.resolveSpeakerId(null), 0);
    expect(engine.resolveSpeakerId(''), 0);
    expect(engine.resolveSpeakerId('narrator'), 0);
    expect(engine.resolveSpeakerId('maleAdult'), 1);
    expect(engine.resolveSpeakerId('femaleAdult'), 2);
    expect(engine.resolveSpeakerId('child'), 3);
    expect(engine.resolveSpeakerId('elder'), 4);
    expect(engine.resolveSpeakerId('offline:3'), 3);
    expect(engine.resolveSpeakerId('offline:femaleAdult'), 2);
    expect(engine.resolveSpeakerId('offline:7'), 2);
    expect(engine.resolveSpeakerId('offline:-1'), 4);
    expect(engine.resolveSpeakerId('offline:'), 0);
    expect(engine.resolveSpeakerId('unknown-voice'), 0);
  });

  test('edge:/openai: 音色 id 降级到离线：按稳定 hash 分散 speaker，池 id 不变', () {
    final ids = <String>[
      'edge:zh-CN-XiaoxiaoNeural',
      'edge:zh-CN-YunxiNeural',
      'edge:zh-CN-XiaoyiNeural',
      'openai:alloy',
      'openai:shimmer',
      'openai:onyx',
    ];
    for (final id in ids) {
      final sid = engine.resolveSpeakerId(id);
      expect(sid, _fnv1a32(id) % 5, reason: id);
      expect(sid, inInclusiveRange(0, 4));
      expect(engine.resolveSpeakerId(id), sid);
    }
    final spread = ids.map(engine.resolveSpeakerId).toSet();
    expect(spread.length, greaterThan(1));
    // 池 id 映射保持 narrator0/male1/female2/child3/elder4。
    expect(engine.resolveSpeakerId('narrator'), 0);
    expect(engine.resolveSpeakerId('maleAdult'), 1);
    expect(engine.resolveSpeakerId('femaleAdult'), 2);
    expect(engine.resolveSpeakerId('child'), 3);
    expect(engine.resolveSpeakerId('elder'), 4);
  });

  test('speak：合成到缓存 WAV → 播放完成 → onDone，仅一次', () async {
    var done = 0;
    final errors = <Object>[];
    final started = player.expectPlay();
    final future = engine.speak(
      text: '你好世界',
      pitch: 1.0,
      rate: 1.25,
      voiceId: 'maleAdult',
      onDone: () => done++,
      onError: errors.add,
    );
    await started.future;
    expect(runtime.loaded, <String>[store.modelDirFor(pack)!]);
    expect(runtime.calls.single['text'], '你好世界');
    expect(runtime.calls.single['speakerId'], 1);
    expect(runtime.calls.single['speed'], 1.25);
    expect(player.played, hasLength(1));
    expect(player.played.single, endsWith('.wav'));
    expect(done, 0);

    final cached = await engine.cacheFileFor(
      text: '你好世界',
      speakerId: 1,
      rate: 1.25,
      pitch: 1.0,
    );
    expect(player.played.single, cached.path);
    expect(await cached.exists(), isTrue);
    expect(await cached.length(), _fakeWav.length);

    player.finishNext();
    await future;
    expect(done, 1);
    expect(errors, isEmpty);
  });

  test('缓存命中：同参数第二次不再合成', () async {
    var done = 0;
    for (var i = 0; i < 2; i++) {
      final started = player.expectPlay();
      final future = engine.speak(
        text: '缓存测试',
        pitch: 1.0,
        rate: 1.0,
        voiceId: 'femaleAdult',
        onDone: () => done++,
      );
      await started.future;
      player.finishNext();
      await future;
    }
    expect(done, 2);
    expect(runtime.calls, hasLength(1));
    expect(runtime.calls.single['speakerId'], 2);
    expect(runtime.loaded, hasLength(1));
    expect(player.played, hasLength(2));
    expect(player.played[0], player.played[1]);
  });

  test('stop：不再触发 onDone，随后可重新朗读', () async {
    var done = 0;
    final started = player.expectPlay();
    final future = engine.speak(
      text: '会被停止',
      pitch: 1.0,
      rate: 1.0,
      onDone: () => done++,
    );
    await started.future;
    await engine.stop();
    await future;
    expect(done, 0);

    final started2 = player.expectPlay();
    final future2 = engine.speak(
      text: '重新朗读',
      pitch: 1.0,
      rate: 1.0,
      onDone: () => done++,
    );
    await started2.future;
    player.finishNext();
    await future2;
    expect(done, 1);
  });

  test('新的 speak 使旧请求过期：只有最新一次触发 onDone', () async {
    var firstDone = 0;
    var secondDone = 0;
    final started1 = player.expectPlay();
    final first = engine.speak(
      text: '第一句',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'narrator',
      onDone: () => firstDone++,
    );
    await started1.future;

    final started2 = player.expectPlay();
    final second = engine.speak(
      text: '第二句',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'child',
      onDone: () => secondDone++,
    );
    await started2.future;
    expect(runtime.calls, hasLength(2));
    expect(runtime.calls[1]['speakerId'], 3);

    player.finishAll();
    await first;
    await second;
    expect(firstDone, 0);
    expect(secondDone, 1);
  });

  test('合成错误 → onError 一次，不播放', () async {
    runtime.synthError = StateError('合成失败');
    var done = 0;
    final errors = <Object>[];
    await engine.speak(
      text: '错误路径',
      pitch: 1.0,
      rate: 1.0,
      onDone: () => done++,
      onError: errors.add,
    );
    expect(done, 0);
    expect(errors, hasLength(1));
    expect(errors.single.toString(), contains('合成失败'));
    expect(player.played, isEmpty);

    // 失败不写缓存：修复后重新朗读仍会调用合成。
    runtime.synthError = null;
    final started = player.expectPlay();
    final future = engine.speak(
      text: '错误路径',
      pitch: 1.0,
      rate: 1.0,
      onDone: () => done++,
    );
    await started.future;
    player.finishNext();
    await future;
    expect(runtime.calls, hasLength(2));
    expect(done, 1);
  });

  test('模型加载失败 → onError 一次', () async {
    runtime.loadError = StateError('模型损坏');
    final errors = <Object>[];
    var done = 0;
    await engine.speak(
      text: '加载失败',
      pitch: 1.0,
      rate: 1.0,
      onDone: () => done++,
      onError: errors.add,
    );
    expect(done, 0);
    expect(errors, hasLength(1));
    expect(errors.single.toString(), contains('模型损坏'));
    expect(player.played, isEmpty);
  });

  test('模型加载失败后清缓存：下次 speak 重新加载并成功', () async {
    runtime.loadError = StateError('模型损坏');
    final errors = <Object>[];
    await engine.speak(
      text: '重试加载',
      pitch: 1.0,
      rate: 1.0,
      onDone: () {},
      onError: errors.add,
    );
    expect(errors, hasLength(1));
    expect(runtime.loaded, hasLength(1));

    runtime.loadError = null;
    var done = 0;
    final started = player.expectPlay();
    final future = engine.speak(
      text: '重试加载',
      pitch: 1.0,
      rate: 1.0,
      onDone: () => done++,
      onError: errors.add,
    );
    await started.future;
    expect(runtime.loaded, hasLength(2));
    player.finishNext();
    await future;
    expect(done, 1);
    expect(errors, hasLength(1));
  });

  test('未安装语音包 → onError，不加载运行时', () async {
    final emptyDir = await Directory.systemTemp.createTemp('offline_tts_empty2');
    addTearDown(() => emptyDir.delete(recursive: true));
    final emptyRuntime = _FakeRuntime();
    final missing = OfflineTtsEngine(
      store: OfflineVoiceStore(baseDir: emptyDir),
      pack: pack,
      runtimeFactory: () => emptyRuntime,
      playerFactory: () => _FakePlayer(),
    );
    final errors = <Object>[];
    await missing.speak(
      text: '未安装',
      pitch: 1.0,
      rate: 1.0,
      onDone: () {},
      onError: errors.add,
    );
    expect(errors, hasLength(1));
    expect(errors.single.toString(), contains('尚未安装'));
    expect(emptyRuntime.loaded, isEmpty);
    await missing.dispose();
  });

  test('rate 非法时按 1.0 合成；空文本直接完成不调用运行时', () async {
    final started = player.expectPlay();
    final future = engine.speak(
      text: '  ',
      pitch: 1.0,
      rate: 1.0,
      onDone: () {},
    );
    await future;
    expect(runtime.calls, isEmpty);
    expect(player.played, isEmpty);
    started.complete();

    var done = 0;
    final started2 = player.expectPlay();
    final future2 = engine.speak(
      text: '语速夹取',
      pitch: 1.0,
      rate: double.nan,
      onDone: () => done++,
    );
    await started2.future;
    player.finishNext();
    await future2;
    expect(done, 1);
    expect(runtime.calls.single['speed'], 1.0);
  });

  test('dispose 释放运行时与播放器，之后 speak 无动作', () async {
    // 先成功朗读一次，确保运行时与播放器已被创建。
    final started = player.expectPlay();
    final first = engine.speak(
      text: '释放前',
      pitch: 1.0,
      rate: 1.0,
      onDone: () {},
    );
    await started.future;
    player.finishNext();
    await first;

    await engine.dispose();
    expect(runtime.disposals, 1);
    expect(player.disposed, isTrue);
    final callsBefore = runtime.calls.length;
    var done = 0;
    await engine.speak(
      text: '释放后',
      pitch: 1.0,
      rate: 1.0,
      onDone: () => done++,
    );
    expect(done, 0);
    expect(runtime.calls, hasLength(callsBefore));
    expect(await engine.isAvailable(), isFalse);
  });

  test('WAV 编码：header 正确（16bit mono PCM）', () {
    final wav = encodePcm16Wav(Float32List.fromList(<double>[0.5, -0.5]), 22050);
    expect(wav.length, 44 + 4);
    expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
    expect(ascii.decode(wav.sublist(8, 12)), 'WAVE');
    expect(ascii.decode(wav.sublist(36, 40)), 'data');
    final bd = ByteData.sublistView(wav);
    expect(bd.getUint16(20, Endian.little), 1);
    expect(bd.getUint16(22, Endian.little), 1);
    expect(bd.getUint32(24, Endian.little), 22050);
    expect(bd.getUint16(34, Endian.little), 16);
    expect(bd.getUint32(40, Endian.little), 4);
    expect(bd.getInt16(44, Endian.little), 16384); // 0.5 * 32767 = 16383.5 → 四舍五入
    expect(bd.getInt16(46, Endian.little), -16384);
  });

  test('WAV 缓存超上限：按修改时间删旧文件、保留当前文件并清残留临时文件', () async {
    final cacheDir = Directory(
      '${root.path}${Platform.pathSeparator}tts_cache'
      '${Platform.pathSeparator}demo',
    );
    await cacheDir.create(recursive: true);
    final sep = Platform.pathSeparator;
    final old1 = File('${cacheDir.path}${sep}old1.wav');
    final old2 = File('${cacheDir.path}${sep}old2.wav');
    final recent = File('${cacheDir.path}${sep}old3.wav');
    await old1.writeAsBytes(List<int>.filled(30, 1));
    await old2.writeAsBytes(List<int>.filled(30, 2));
    await recent.writeAsBytes(List<int>.filled(30, 3));
    final now = DateTime.now();
    await old1.setLastModified(now.subtract(const Duration(minutes: 3)));
    await old2.setLastModified(now.subtract(const Duration(minutes: 2)));
    await recent.setLastModified(now.subtract(const Duration(minutes: 1)));
    final part = File('${cacheDir.path}${sep}stale.part');
    final tmp = File('${cacheDir.path}${sep}stale.tmp');
    await part.writeAsString('x');
    await tmp.writeAsString('x');

    final lru = OfflineTtsEngine(
      store: store,
      pack: pack,
      runtimeFactory: () => runtime,
      playerFactory: () => player,
      maxCacheBytes: 82,
    );
    addTearDown(lru.dispose);
    var done = 0;
    final started = player.expectPlay();
    final future = lru.speak(
      text: '缓存上限',
      pitch: 1.0,
      rate: 1.0,
      voiceId: 'narrator',
      onDone: () => done++,
    );
    await started.future;
    player.finishNext();
    await future;
    expect(done, 1);
    final newFile = await lru.cacheFileFor(
      text: '缓存上限',
      speakerId: 0,
      rate: 1.0,
      pitch: 1.0,
    );
    expect(await newFile.exists(), isTrue);
    expect(await recent.exists(), isTrue);
    expect(await old1.exists(), isFalse);
    expect(await old2.exists(), isFalse);
    expect(await part.exists(), isFalse);
    expect(await tmp.exists(), isFalse);
  });

}

int _fnv1a32(String input) {
  var hash = 0x811c9dc5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash;
}
