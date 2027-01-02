import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/speech/offline_voice_store.dart';

String joinPath(String a, String b) => '$a${Platform.pathSeparator}$b';

/// 生成一个 tar.gz 压缩包（模拟真实语音包：顶层目录 + 模型文件 + 子目录）。
Uint8List buildTarGz(Map<String, String> files) {
  final archive = Archive();
  files.forEach((name, content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  final tar = TarEncoder().encode(archive);
  final gz = GZipEncoder().encode(tar);
  return Uint8List.fromList(gz!);
}

List<List<int>> chunkBytes(Uint8List data, int size) {
  final chunks = <List<int>>[];
  for (var i = 0; i < data.length; i += size) {
    chunks.add(data.sublist(i, i + size > data.length ? data.length : i + size));
  }
  return chunks;
}

Uint8List demoArchive() => buildTarGz(<String, String>{
  'sherpa-onnx-demo/model.onnx': 'fake-onnx',
  'sherpa-onnx-demo/tokens.txt': 'a 1\nb 2\n',
  'sherpa-onnx-demo/lexicon.txt': '你好 ni3 hao3\n',
  'sherpa-onnx-demo/dict/README.md': 'dict',
  'sherpa-onnx-demo/README.md': 'demo',
});

OfflineVoicePack demoPack(Uint8List gz, {String sha256Hex = ''}) =>
    OfflineVoicePack(
      id: 'demo-pack',
      label: '演示语音包',
      description: '测试用',
      url: 'https://example.invalid/sherpa-onnx-demo.tar.gz',
      sha256: sha256Hex,
      sizeBytes: gz.length,
      voiceCount: 5,
    );

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('offline_voice_store_test');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('未安装 → 下载 → 校验 → 安装 → 移除', () async {
    final gz = demoArchive();
    final goodSha = sha256.convert(gz).toString();
    final pack = demoPack(gz, sha256Hex: goodSha);
    final requested = <Uri>[];
    final progress = <List<int>>[];
    final store = OfflineVoiceStore(
      baseDir: tempDir,
      downloader: (uri) async {
        requested.add(uri);
        return Stream<List<int>>.fromIterable(chunkBytes(gz, 11));
      },
    );

    final before = await store.status(pack);
    expect(before.installed, isFalse);
    expect(before.modelDir, isNull);
    expect(store.modelDirFor(pack), isNull);

    await store.download(
      pack,
      onProgress: (received, total) => progress.add(<int>[received, total]),
    );

    expect(requested.single.toString(), pack.url);
    final after = await store.status(pack);
    expect(after.installed, isTrue);
    final modelDir = after.modelDir!;
    expect(modelDir, store.modelDirFor(pack));
    expect(modelDir, joinPath(store.packRoot(pack).path, 'model'));
    expect(File(joinPath(modelDir, 'model.onnx')).existsSync(), isTrue);
    expect(File(joinPath(modelDir, 'tokens.txt')).existsSync(), isTrue);
    expect(File(joinPath(modelDir, 'lexicon.txt')).existsSync(), isTrue);
    expect(
      File(joinPath(joinPath(modelDir, 'dict'), 'README.md')).existsSync(),
      isTrue,
    );
    expect(File(joinPath(store.packRoot(pack).path, '.installed')).existsSync(), isTrue);
    // 临时文件已清理。
    expect(Directory(joinPath(store.packRoot(pack).path, '.extract')).existsSync(), isFalse);
    expect(File(joinPath(store.packRoot(pack).path, '${pack.id}.download.part')).existsSync(), isFalse);

    // 进度：多次回调、递增，最终到达总量。
    expect(progress.length, greaterThan(1));
    expect(progress.last, <int>[gz.length, gz.length]);
    for (var i = 1; i < progress.length; i++) {
      expect(progress[i][0], greaterThanOrEqualTo(progress[i - 1][0]));
    }

    // 再次下载：已安装则直接返回，不再请求网络。
    requested.clear();
    final again = <List<int>>[];
    await store.download(
      pack,
      onProgress: (received, total) => again.add(<int>[received, total]),
    );
    expect(requested, isEmpty);
    expect(again, <List<int>>[
      <int>[gz.length, gz.length],
    ]);

    await store.remove(pack);
    final removed = await store.status(pack);
    expect(removed.installed, isFalse);
    expect(store.packRoot(pack).existsSync(), isFalse);
  });

  test('sha256 不匹配：失败并清理 .part/.extract/半成品目录', () async {
    final gz = demoArchive();
    final pack = demoPack(gz, sha256Hex: '0' * 64);
    final store = OfflineVoiceStore(
      baseDir: tempDir,
      downloader: (uri) async => Stream<List<int>>.value(gz),
    );

    await expectLater(
      store.download(pack),
      throwsA(
        isA<OfflineVoiceInstallException>().having(
          (e) => e.message,
          'message',
          contains('sha256'),
        ),
      ),
    );
    expect((await store.status(pack)).installed, isFalse);
    final root = store.packRoot(pack);
    expect(Directory(joinPath(root.path, '.extract')).existsSync(), isFalse);
    expect(File(joinPath(root.path, '${pack.id}.download.part')).existsSync(), isFalse);
    expect(root.existsSync(), isFalse);
  });

  test('下载流抛错：失败并清理', () async {
    final gz = demoArchive();
    final pack = demoPack(gz);
    final store = OfflineVoiceStore(
      baseDir: tempDir,
      downloader: (uri) async {
        return Stream<List<int>>.fromFuture(
          Future<List<int>>.error(StateError('网络中断')),
        );
      },
    );

    await expectLater(
      store.download(pack),
      throwsA(isA<OfflineVoiceInstallException>()),
    );
    expect((await store.status(pack)).installed, isFalse);
    expect(store.packRoot(pack).existsSync(), isFalse);
  });

  test('压缩包内缺少模型文件：失败并清理，不写 .installed', () async {
    final gz = buildTarGz(<String, String>{'demo/readme.txt': 'no model here'});
    final pack = demoPack(gz);
    final store = OfflineVoiceStore(
      baseDir: tempDir,
      downloader: (uri) async => Stream<List<int>>.value(gz),
    );

    await expectLater(
      store.download(pack),
      throwsA(
        isA<OfflineVoiceInstallException>().having(
          (e) => e.message,
          'message',
          contains('未找到模型文件'),
        ),
      ),
    );
    expect((await store.status(pack)).installed, isFalse);
    expect(store.packRoot(pack).existsSync(), isFalse);
  });

  test('默认清单包含可用的中文多说话人 VITS 包', () {
    expect(kOfflineVoicePacks, isNotEmpty);
    final pack = kDefaultOfflineVoicePack;
    expect(pack.id, 'vits-zh-ll');
    expect(pack.url, contains('sherpa-onnx-vits-zh-ll.tar.bz2'));
    expect(pack.voiceCount, 5);
    expect(pack.sha256, hasLength(64));
    expect(pack.sizeBytes, greaterThan(0));
  });

  test('归档路径规范化：拒绝绝对路径/盘符/.. 逃逸，不误杀含 .. 子串的合法名', () {
    expect(normalizeArchiveEntryPath('../evil'), isNull);
    expect(normalizeArchiveEntryPath('a/../../evil'), isNull);
    expect(normalizeArchiveEntryPath('/etc/passwd'), isNull);
    expect(normalizeArchiveEntryPath('C:\\Windows\\evil'), isNull);
    expect(normalizeArchiveEntryPath('..'), isNull);
    expect(normalizeArchiveEntryPath('a/..'), isNull);
    expect(normalizeArchiveEntryPath(''), isNull);
    // 合法的 `..` 归约与文件名中仅含 `..` 子串（不误杀）。
    expect(normalizeArchiveEntryPath('dir/../ok.txt'), 'ok.txt');
    expect(normalizeArchiveEntryPath('./a//b/./c.txt'), 'a/b/c.txt');
    expect(
      normalizeArchiveEntryPath('model..v2/weights..onnx'),
      'model..v2/weights..onnx',
    );
    expect(
      normalizeArchiveEntryPath('sherpa..demo/tokens.txt'),
      'sherpa..demo/tokens.txt',
    );
  });

  test('越界/绝对路径条目被跳过，合法文件仍安装成功', () async {
    final gz = buildTarGz(<String, String>{
      'sherpa-onnx-demo/model.onnx': 'fake-onnx',
      'sherpa-onnx-demo/tokens.txt': 'a 1\n',
      '../evil.txt': 'evil',
      'sherpa-onnx-demo/../../evil2.txt': 'evil',
      '/abs.txt': 'evil',
      'sherpa-onnx-demo/weights..v2.bin': 'ok',
    });
    final pack = demoPack(gz);
    final store = OfflineVoiceStore(
      baseDir: tempDir,
      downloader: (uri) async => Stream<List<int>>.value(gz),
    );
    await store.download(pack);
    final modelDir = store.modelDirFor(pack)!;
    expect(File(joinPath(modelDir, 'model.onnx')).existsSync(), isTrue);
    expect(File(joinPath(modelDir, 'weights..v2.bin')).existsSync(), isTrue);
    // 没有任何越界文件写到包目录之外。
    expect(File(joinPath(tempDir.path, 'evil.txt')).existsSync(), isFalse);
    expect(
      File('${tempDir.path}${Platform.pathSeparator}tts_models'
              '${Platform.pathSeparator}evil2.txt')
          .existsSync(),
      isFalse,
    );
    expect(
      Directory(joinPath(store.packRoot(pack).path, '.extract')).existsSync(),
      isFalse,
    );
  });

  test('解压超限（单文件/总量）：抛错并清理半成品目录', () async {
    final gz = buildTarGz(<String, String>{
      'sherpa-onnx-demo/model.onnx': '0123456789',
      'sherpa-onnx-demo/tokens.txt': 'a 1\n',
    });
    final pack = demoPack(gz);
    final perFile = OfflineVoiceStore(
      baseDir: tempDir,
      downloader: (uri) async => Stream<List<int>>.value(gz),
      maxExtractedFileBytes: 5,
    );
    await expectLater(
      perFile.download(pack),
      throwsA(
        isA<OfflineVoiceInstallException>().having(
          (e) => e.message,
          'message',
          contains('单个文件过大'),
        ),
      ),
    );
    expect((await perFile.status(pack)).installed, isFalse);
    expect(perFile.packRoot(pack).existsSync(), isFalse);

    final total = OfflineVoiceStore(
      baseDir: tempDir,
      downloader: (uri) async => Stream<List<int>>.value(gz),
      maxExtractedTotalBytes: 8,
    );
    await expectLater(
      total.download(pack),
      throwsA(
        isA<OfflineVoiceInstallException>().having(
          (e) => e.message,
          'message',
          contains('总体积过大'),
        ),
      ),
    );
    expect((await total.status(pack)).installed, isFalse);
    expect(total.packRoot(pack).existsSync(), isFalse);
  });
}
