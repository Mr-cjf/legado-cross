/// 离线语音包（下载 / 校验 / 解压 / 安装 / 移除）管理。
///
/// 存储布局（[baseDir] 由调用方传入应用支持目录，便于单测注入临时目录）：
/// `<baseDir>/tts_models/<pack.id>/model/…` 解压后的模型文件，
/// `<baseDir>/tts_models/<pack.id>/.installed` 安装标记（JSON）。
///
/// 下载先写入 `<pack.id>.download.part`，sha256 校验通过后再解压到
/// `.extract`，定位模型目录后移动到 `model/`，最后写 `.installed` 标记。
/// 任何一步失败都会清理 `.part` / `.extract` / 未完成安装的 `model/`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

/// 离线语音包描述。
class OfflineVoicePack {
  const OfflineVoicePack({
    required this.id,
    required this.label,
    this.description = '',
    required this.url,
    this.sha256 = '',
    this.sizeBytes,
    this.voiceCount = 5,
    this.license = '',
    this.source = '',
  });

  /// 稳定标识，用作目录名（仅字母/数字/`-`/`_`）。
  final String id;

  /// 展示名称。
  final String label;

  /// 说明文字。
  final String description;

  /// 下载地址（tar.bz2 / tar.gz / tar，按后缀识别）。
  final String url;

  /// 期望的 sha256（小写十六进制）；空串表示跳过校验（镜像/待核包）。
  final String sha256;

  /// 期望的压缩包字节数（用于进度百分比）；未知为 null。
  final int? sizeBytes;

  /// 模型包含的说话人数量（VITS 多说话人 sid 上限）。
  final int voiceCount;

  /// 许可说明（展示/合规用）。
  final String license;

  /// 来源页面。
  final String source;
}

/// 中文多说话人 VITS 离线语音包（sherpa-onnx-vits-zh-ll，5 说话人）。
///
/// 已核实（HEAD + 完整下载现算 + HuggingFace 文件列表）：
/// - `sherpa-onnx-vits-zh-ll.tar.bz2` 来自 k2-fsa/sherpa-onnx 的 `tts-models` 发布，
///   HTTP 200，Content-Length = 118810709（约 113 MB），中途重定向到
///   objects.githubusercontent.com；镜像 `csukuangfj/sherpa-onnx-vits-zh-ll`
///   含 `model.onnx`、`tokens.txt`、`lexicon.txt`、`dict/` 等文件。
/// - 许可：sherpa-onnx 代码为 Apache-2.0；该模型为社区贡献、由
///   VITS-fast-fine-tuning 训练（模型卡未单独声明许可，上线前需复核）。
/// - 压缩包 sha256 已实测（2026-10 下载现算）：
///   `f7393d1bbc59709d5f52ea76cd5bceeec62f6a29f9c1f79ff64b4c15ec841f3a`；
///   包内顶层目录 `sherpa-onnx-vits-zh-ll/`，含 `model.onnx`、`tokens.txt`、
///   `lexicon.txt`、`dict/`、`*.fst` 等。
/// - `sha256` 已回填为实测值，下载后强制校验。
const OfflineVoicePack kOfflineVoicePackZhLl = OfflineVoicePack(
  id: 'vits-zh-ll',
  label: '中文多角色离线语音（5 说话人）',
  description: 'sherpa-onnx 中文多说话人 VITS 模型，约 113 MB；下载安装后无需联网即可朗读。',
  url: 'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/sherpa-onnx-vits-zh-ll.tar.bz2',
  sha256: 'f7393d1bbc59709d5f52ea76cd5bceeec62f6a29f9c1f79ff64b4c15ec841f3a',
  sizeBytes: 118810709,
  voiceCount: 5,
  license: 'Apache-2.0（sherpa-onnx 代码与发布）；模型卡未单独声明，需复核',
  source: 'https://github.com/k2-fsa/sherpa-onnx/releases/tag/tts-models',
);

/// 内置离线语音包清单。
const List<OfflineVoicePack> kOfflineVoicePacks = <OfflineVoicePack>[
  kOfflineVoicePackZhLl,
];

/// 默认离线语音包。
const OfflineVoicePack kDefaultOfflineVoicePack = kOfflineVoicePackZhLl;

/// 语音包安装状态。
class OfflinePackStatus {
  const OfflinePackStatus({required this.installed, this.modelDir});

  /// 是否已安装完成（存在 `.installed` 标记且模型目录完整）。
  final bool installed;

  /// 已安装时的模型目录（含 `*.onnx` / `tokens.txt`）。
  final String? modelDir;
}

/// 下载/校验/解压失败。
class OfflineVoiceInstallException implements Exception {
  OfflineVoiceInstallException(this.message);

  final String message;

  @override
  String toString() => 'OfflineVoiceInstallException: $message';
}

/// 下载器抽象：返回数据流；默认实现基于 [HttpClient]。
typedef OfflineDownloader = Future<Stream<List<int>>> Function(Uri uri);

/// 默认下载器：GET 后返回响应字节流（不发送压缩协商，保证进度与 sha256 一致）。
Future<Stream<List<int>>> defaultOfflineDownloader(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  try {
    final request = await client.getUrl(uri);
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      final code = response.statusCode;
      await response.drain<void>();
      client.close(force: true);
      throw OfflineVoiceInstallException('下载失败：HTTP $code');
    }
    return _drainAndClose(client, response);
  } catch (_) {
    client.close(force: true);
    rethrow;
  }
}

Stream<List<int>> _drainAndClose(
  HttpClient client,
  HttpClientResponse response,
) async* {
  try {
    await for (final chunk in response) {
      yield chunk;
    }
  } finally {
    client.close();
  }
}

/// 解压防护上限：单个文件 300MB，解压总量 512MB。
const int kMaxOfflineSingleFileBytes = 300 * 1024 * 1024;
const int kMaxOfflineTotalExtractBytes = 512 * 1024 * 1024;

/// 离线语音包存储。
class OfflineVoiceStore {
  OfflineVoiceStore({
    required this.baseDir,
    OfflineDownloader? downloader,
    this.maxExtractedFileBytes = kMaxOfflineSingleFileBytes,
    this.maxExtractedTotalBytes = kMaxOfflineTotalExtractBytes,
  }) : _downloader = downloader ?? defaultOfflineDownloader;

  /// 应用支持目录（调用方传入）。
  final Directory baseDir;
  final OfflineDownloader _downloader;

  /// 解压防护：单文件上限 / 解压总量上限（字节，测试可注入小值）。
  final int maxExtractedFileBytes;
  final int maxExtractedTotalBytes;
  final Map<String, Future<void>> _inflight = {};

  /// `<baseDir>/tts_models/<pack.id>`。
  Directory packRoot(OfflineVoicePack pack) =>
      Directory(_joinPath(_joinPath(baseDir.path, 'tts_models'), pack.id));

  File _marker(OfflineVoicePack pack) =>
      File(_joinPath(packRoot(pack).path, '.installed'));

  File _partFile(OfflineVoicePack pack) =>
      File(_joinPath(packRoot(pack).path, '${pack.id}.download.part'));

  Directory _extractDir(OfflineVoicePack pack) =>
      Directory(_joinPath(packRoot(pack).path, '.extract'));

  /// 已安装则返回模型目录，否则返回 null（同步轻量检查，供引擎热路径用）。
  String? modelDirFor(OfflineVoicePack pack) {
    if (!_marker(pack).existsSync()) return null;
    final modelDir = Directory(_joinPath(packRoot(pack).path, 'model'));
    if (!modelDir.existsSync()) return null;
    if (!File(_joinPath(modelDir.path, 'tokens.txt')).existsSync()) return null;
    return modelDir.path;
  }

  /// 查询安装状态。
  Future<OfflinePackStatus> status(OfflineVoicePack pack) async {
    final dir = modelDirFor(pack);
    return OfflinePackStatus(installed: dir != null, modelDir: dir);
  }

  /// 下载并安装 [pack]；已安装时直接返回。同一包并发调用共享同一个下载。
  Future<void> download(
    OfflineVoicePack pack, {
    void Function(int received, int total)? onProgress,
  }) {
    final existing = _inflight[pack.id];
    if (existing != null) return existing;
    final future = _doDownload(pack, onProgress);
    _inflight[pack.id] = future;
    future.whenComplete(() {
      if (identical(_inflight[pack.id], future)) _inflight.remove(pack.id);
    }).ignore();
    return future;
  }

  Future<void> _doDownload(
    OfflineVoicePack pack,
    void Function(int received, int total)? onProgress,
  ) async {
    _validateId(pack.id);
    if (modelDirFor(pack) != null) {
      final total = pack.sizeBytes ?? 0;
      onProgress?.call(total, total);
      return;
    }
    final root = packRoot(pack);
    await root.create(recursive: true);
    final part = _partFile(pack);
    final extract = _extractDir(pack);
    try {
      if (await extract.exists()) await extract.delete(recursive: true);
      if (await part.exists()) await part.delete();
      final stream = await _downloader(Uri.parse(pack.url));
      final sink = part.openWrite();
      _DigestSink? digestSink;
      ByteConversionSink? hasher;
      if (pack.sha256.trim().isNotEmpty) {
        digestSink = _DigestSink();
        hasher = sha256.startChunkedConversion(digestSink);
      }
      var received = 0;
      final total = pack.sizeBytes ?? 0;
      try {
        await for (final chunk in stream) {
          if (chunk.isEmpty) continue;
          sink.add(chunk);
          hasher?.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (hasher != null) {
        hasher.close();
        final actual = digestSink!.value.toString().toLowerCase();
        final expected = pack.sha256.trim().toLowerCase();
        if (actual != expected) {
          throw OfflineVoiceInstallException('语音包校验失败（sha256 不匹配）');
        }
      }
      if (received == 0) {
        throw OfflineVoiceInstallException('下载内容为空');
      }
      await extract.create(recursive: true);
      final partPath = part.path;
      final extractPath = extract.path;
      final url = pack.url;
      final maxFile = maxExtractedFileBytes;
      final maxTotal = maxExtractedTotalBytes;
      await Isolate.run(
        () => _extractArchive(
          File(partPath),
          Directory(extractPath),
          url,
          maxFileBytes: maxFile,
          maxTotalBytes: maxTotal,
        ),
      );
      final located = _findModelDir(extract);
      if (located == null) {
        throw OfflineVoiceInstallException('语音包内未找到模型文件（*.onnx、tokens.txt）');
      }
      final modelDir = Directory(_joinPath(root.path, 'model'));
      if (await modelDir.exists()) await modelDir.delete(recursive: true);
      await located.rename(modelDir.path);
      await _marker(pack).writeAsString(
        jsonEncode(<String, Object?>{
          'id': pack.id,
          'modelDir': 'model',
          'installedAt': DateTime.now().toUtc().toIso8601String(),
        }),
        flush: true,
      );
      if (await extract.exists()) await extract.delete(recursive: true);
      if (await part.exists()) await part.delete();
      final done = pack.sizeBytes ?? received;
      onProgress?.call(done, done);
    } catch (e) {
      await _cleanup(pack, part: part, extract: extract);
      if (e is OfflineVoiceInstallException) rethrow;
      throw OfflineVoiceInstallException('语音包安装失败：$e');
    }
  }

  Future<void> _cleanup(
    OfflineVoicePack pack, {
    required File part,
    required Directory extract,
  }) async {
    for (final dir in <Directory>[extract, Directory(packRoot(pack).path)]) {
      // 未写 `.installed` 时整个包目录都是半成品，直接删除。
      if (dir.path == packRoot(pack).path && _marker(pack).existsSync()) {
        continue;
      }
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // 清理尽力而为，不覆盖原始异常。
        }
      }
    }
    if (await part.exists()) {
      try {
        await part.delete();
      } catch (_) {}
    }
  }

  /// 移除已安装（或残留）的语音包目录。
  Future<void> remove(OfflineVoicePack pack) async {
    _validateId(pack.id);
    final root = packRoot(pack);
    if (await root.exists()) await root.delete(recursive: true);
  }

  void _validateId(String id) {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      throw OfflineVoiceInstallException('非法的语音包标识：$id');
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;

  Digest get value => _value!;

  @override
  void add(Digest data) {
    _value = data;
  }

  @override
  void close() {}
}

/// 规范化归档条目路径：返回安全的相对路径（`/` 分隔）；绝对路径、盘符或
/// 通过 `..` 逃逸出根目录的条目返回 null。仅含 `..` 子串的普通文件名不误杀。
String? normalizeArchiveEntryPath(String rawName) {
  final name = rawName.replaceAll('\\', '/');
  if (name.isEmpty) return null;
  if (name.startsWith('/')) return null;
  if (RegExp(r'^[A-Za-z]:').hasMatch(name)) return null;
  final parts = <String>[];
  for (final segment in name.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (parts.isEmpty) return null;
      parts.removeLast();
      continue;
    }
    parts.add(segment);
  }
  if (parts.isEmpty) return null;
  return parts.join('/');
}

/// 在后台 isolate 中解压（bz2/gz 解压 + tar 解码可能耗时数百毫秒到数秒）。
///
/// 说明：当前用 `decodeBytes` 全量解码（bz2/gzip + tar），未做逐文件流式
/// 解压，内存峰值约为 压缩包 + tar + 单文件；写入前按单文件/总量上限校验，
/// 超限抛错由调用方清理 `.extract` 与 `.part`。
void _extractArchive(
  File archiveFile,
  Directory target,
  String url, {
  int maxFileBytes = kMaxOfflineSingleFileBytes,
  int maxTotalBytes = kMaxOfflineTotalExtractBytes,
}) {
  final bytes = archiveFile.readAsBytesSync();
  final lower = url.toLowerCase();
  final List<int> tarBytes;
  if (lower.contains('.tar.bz2') || lower.contains('.tbz2')) {
    tarBytes = BZip2Decoder().decodeBytes(bytes);
  } else if (lower.contains('.tar.gz') || lower.contains('.tgz')) {
    tarBytes = GZipDecoder().decodeBytes(bytes);
  } else if (lower.endsWith('.tar')) {
    tarBytes = bytes;
  } else {
    throw OfflineVoiceInstallException('不支持的语音包格式：$url');
  }
  final archive = TarDecoder().decodeBytes(tarBytes);
  final root = target.absolute.path;
  var totalBytes = 0;
  for (final file in archive) {
    if (!file.isFile) continue;
    final name = normalizeArchiveEntryPath(file.name);
    // 绝对路径/盘符/.. 逃逸条目直接跳过。
    if (name == null) continue;
    final dynamic content = file.content;
    final List<int> data = content is List<int>
        ? content
        : (content as InputStream).toUint8List();
    if (data.length > maxFileBytes) {
      throw OfflineVoiceInstallException('语音包内单个文件过大：$name');
    }
    totalBytes += data.length;
    if (totalBytes > maxTotalBytes) {
      throw OfflineVoiceInstallException('语音包解压后总体积过大');
    }
    final outFile = File('$root/$name');
    outFile.parent.createSync(recursive: true);
    outFile.writeAsBytesSync(data, flush: false);
  }
}

/// 在解压目录中定位模型目录：包含 `tokens.txt` 与 `*.onnx`，优先带 lexicon 的。
Directory? _findModelDir(Directory extract) {
  Directory? best;
  for (final entity in extract.listSync(recursive: true, followLinks: false)) {
    if (entity is! Directory) continue;
    final names = entity
        .listSync(followLinks: false)
        .whereType<File>()
        .map((f) => _basename(f.path).toLowerCase())
        .toSet();
    if (!names.contains('tokens.txt')) continue;
    if (!names.any((n) => n.endsWith('.onnx'))) continue;
    final hasLexicon = names.any((n) => n.startsWith('lexicon'));
    if (best == null || hasLexicon) best = entity;
  }
  return best;
}

/// 平台无关的路径拼接（避免依赖传递包 `path`）。
String _joinPath(String a, String b) {
  if (a.endsWith(Platform.pathSeparator) || a.endsWith('/')) return '$a$b';
  return '$a${Platform.pathSeparator}$b';
}

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  return index < 0 ? normalized : normalized.substring(index + 1);
}
