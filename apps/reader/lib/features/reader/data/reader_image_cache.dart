import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

/// 漫画图片的磁盘缓存。
///
/// - 每个 URL 对应一个缓存文件，文件名为 URL 的 SHA-256 十六进制串加 `.img`；
///   同一 URL 重复写入会覆盖旧文件。
/// - 缓存总量超过 [maxBytes] 时，按文件修改时间升序删除最旧的文件，直到总量
///   不超出上限；刚写入的文件即使自身超过上限也会保留，保证 [put] 的返回值
///   始终可读。
/// - [lookup] 命中时刷新文件修改时间，使最近读取过的图片不易被淘汰（LRU）。
/// - 写操作（[put]、[remove]、[clear]）串行执行，避免并发写入互相覆盖或淘汰
///   竞争；读操作（[lookup]、[totalBytes]）不阻塞。
class ReaderImageCache {
  /// 默认缓存上限：512 MiB。
  static const int defaultMaxBytes = 512 * 1024 * 1024;

  /// 缓存目录名，位于应用支持目录下。
  static const String folderName = 'reader_image_cache';

  static const String _extension = '.img';

  /// 缓存根目录；为空时使用 `getApplicationSupportDirectory()/reader_image_cache`。
  final Directory? rootDir;

  /// 缓存总量上限（字节），默认 [defaultMaxBytes]（512 MiB）。
  ///
  /// 运行时可更新（热生效）：修改后后续 [put] 的淘汰、以及
  /// [trimToLimit] 都按新上限执行；如需立刻把已有缓存收敛到调低后的上限，
  /// 调用 [trimToLimit]。上限必须为正数，传入非正数抛出 [ArgumentError]。
  int get maxBytes => _maxBytes;

  set maxBytes(int value) {
    if (value <= 0) {
      throw ArgumentError.value(value, 'maxBytes', '缓存上限必须为正数');
    }
    _maxBytes = value;
  }

  int _maxBytes;

  Directory? _resolvedDir;
  DateTime? _lastStamp;
  Future<void> _tail = Future<void>.value();
  int _tempCounter = 0;

  ReaderImageCache({this.rootDir, int maxBytes = defaultMaxBytes})
    : assert(maxBytes > 0, 'maxBytes 必须为正数'),
      _maxBytes = maxBytes;

  /// 确保缓存目录存在（包含多级父目录），可重复调用。
  Future<void> ensureReady() async {
    await _ready();
  }

  /// 查找 [url] 对应的缓存文件；命中返回文件并刷新访问时间，未命中返回 null。
  Future<File?> lookup(Uri url) async {
    final dir = await _ready();
    final file = _fileFor(dir, url);
    if (!await file.exists()) return null;
    await _touch(file);
    return file;
  }

  /// 写入 [url] 对应的图片字节，返回缓存文件。
  ///
  /// 先写临时文件再改名替换目标文件，写入中途失败不会破坏已有的缓存内容。
  /// 写入后若缓存总量超过 [maxBytes]，按修改时间升序淘汰旧文件。
  Future<File> put(Uri url, List<int> bytes) {
    return _serialized(() async {
      final dir = await _ready();
      final target = _fileFor(dir, url);
      final temp = File(
        _join(dir.path, '.${_nameFor(url)}_${_tempCounter++}.tmp'),
      );
      try {
        await temp.writeAsBytes(bytes, flush: true);
        await temp.rename(target.path);
      } catch (_) {
        await _deleteQuietly(temp);
        rethrow;
      }
      await _touch(target);
      await _evict(dir, keep: target);
      return target;
    });
  }

  /// 删除 [url] 对应的缓存文件；不存在时不抛出。
  Future<void> remove(Uri url) {
    return _serialized(() async {
      final dir = await _ready();
      final file = _fileFor(dir, url);
      if (await file.exists()) {
        await _deleteQuietly(file);
      }
    });
  }

  /// 清空缓存目录下的全部缓存文件；目录为空时不抛出。
  Future<void> clear() {
    return _serialized(() async {
      final dir = await _ready();
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith(_extension)) {
          await _deleteQuietly(entity);
        }
      }
    });
  }

  /// 按当前 [maxBytes] 立即淘汰最旧文件，直到总量不超出上限。
  ///
  /// 上限调低后调用可立刻释放磁盘空间（不保留任何文件，单文件超过上限也会
  /// 被删除）。与 [put]/[remove]/[clear] 串行执行，不阻塞 [lookup] /
  /// [totalBytes] 等只读操作；目录不存在或删除失败时不抛出。
  Future<void> trimToLimit() {
    return _serialized(() async {
      final dir = await _ready();
      await _evict(dir, keep: null);
    });
  }

  /// 当前全部缓存文件的总字节数。
  Future<int> totalBytes() async {
    final dir = await _ready();
    return _sumBytes(dir);
  }

  /// 解析并确保根目录存在。
  Future<Directory> _ready() async {
    var dir = _resolvedDir;
    if (dir == null) {
      dir = rootDir ?? await _defaultRoot();
      _resolvedDir = dir;
    }
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _defaultRoot() async {
    final support = await getApplicationSupportDirectory();
    return Directory(_join(support.path, folderName));
  }

  /// URL 对应的缓存文件名：SHA-256 十六进制串 + `.img`。
  String _nameFor(Uri url) {
    final digest = sha256.convert(utf8.encode(url.toString())).toString();
    return '$digest$_extension';
  }

  File _fileFor(Directory dir, Uri url) {
    return File(_join(dir.path, _nameFor(url)));
  }

  static String _join(String directory, String name) {
    final separator = Platform.pathSeparator;
    return directory.endsWith(separator)
        ? '$directory$name'
        : '$directory$separator$name';
  }

  /// 把写操作排入串行队列：队列内失败不会中断后续操作。
  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  /// 刷新访问时间；同一实例内保证时间戳严格递增，避免同一时刻写入的文件
  /// 因文件系统时间精度相同而无法判定新旧。
  Future<void> _touch(File file) async {
    try {
      await file.setLastModified(_nextStamp());
    } on FileSystemException {
      // 刷新访问时间失败不影响命中结果。
      return;
    }
  }

  DateTime _nextStamp() {
    final now = DateTime.now();
    final last = _lastStamp;
    final next = last != null && !now.isAfter(last)
        ? last.add(const Duration(milliseconds: 1))
        : now;
    _lastStamp = next;
    return next;
  }

  /// 超过当前 [maxBytes] 时按修改时间升序删除旧文件，直到不超上限；[keep]
  /// 非空时始终保留（保证刚写入的目标文件可读）。
  Future<void> _evict(Directory dir, {required File? keep}) async {
    final limit = _maxBytes;
    final entries = <({File file, int size, DateTime modified})>[];
    var total = 0;
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.endsWith(_extension)) {
        final stat = await entity.stat();
        entries.add((file: entity, size: stat.size, modified: stat.modified));
        total += stat.size;
      }
    }
    if (total <= limit) return;
    entries.sort((a, b) {
      final byTime = a.modified.compareTo(b.modified);
      if (byTime != 0) return byTime;
      return a.file.path.compareTo(b.file.path);
    });
    final keepPath = keep?.path;
    for (final entry in entries) {
      if (total <= limit) break;
      if (entry.file.path == keepPath) continue;
      if (await _deleteQuietly(entry.file)) {
        total -= entry.size;
      }
    }
  }

  Future<int> _sumBytes(Directory dir) async {
    var total = 0;
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.endsWith(_extension)) {
        try {
          total += await entity.length();
        } on FileSystemException {
          // 统计期间文件被删除：跳过该项。
          continue;
        }
      }
    }
    return total;
  }

  Future<bool> _deleteQuietly(File file) async {
    try {
      await file.delete();
      return true;
    } on FileSystemException {
      // 文件可能已被删除或正被占用：缓存删除失败不向调用方抛出。
      return false;
    }
  }
}
