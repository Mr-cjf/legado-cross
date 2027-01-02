import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

/// 图片离线固定层（每本书独立配额内固定保存，不计入 512 MiB 可淘汰 LRU 层）。
///
/// 目录结构：
/// `<appSupport>/reader_image_cache/pinned/<bookHash>/<sha256(url)>.img`
///
/// 特性：
/// - 按 [bookHash] 作用域隔离，[clearBook] 只清指定书的离线图，[clearAll] 清全部；
/// - 写操作（[pin]、[clearBook]、[clearAll]）串行执行，避免并发写入互相覆盖或
///   配额统计竞争；读操作（[lookup]、[downloadedBytes] 等）不阻塞；
/// - [pin] 先写同目录临时文件再改名替换目标文件（原子写），写入中途失败不会
///   破坏已有离线图；
/// - 超配额策略：若写入后总量超过 [maxBytes]，拒绝新的 pin 并返回 false，
///   **不淘汰、不删除任何已有离线图**（离线固定层语义是「已保存的图必须可离线看」）。
///   同一 URL 重复 pin（覆盖）时按「总量 - 旧文件大小 + 新字节数」判定配额。
/// - 本类不做图片内容校验（magic bytes 由 [ReaderImageService] 在写入前完成）。
class ReaderImageOfflineStore {
  /// 默认离线固定层上限：1 GiB（与 512 MiB 可淘汰层分开计算）。
  static const int defaultMaxBytes = 1024 * 1024 * 1024;

  /// 根目录默认位于 `<appSupport>/reader_image_cache/pinned`。
  static const String parentFolderName = 'reader_image_cache';
  static const String folderName = 'pinned';

  static const String _extension = '.img';

  /// 离线固定层根目录；为空时使用
  /// `getApplicationSupportDirectory()/reader_image_cache/pinned`。
  final Directory? rootDir;

  /// 离线固定层总量上限（字节），可注入便于测试。
  ///
  /// 运行时可更新（热生效，对应设置项 imagePinnedMaxBytes）：之后的每次
  /// [pin] 都按新配额判定；已有离线图不会因配额调低被删除，只是新 pin 在
  /// 占用降到配额以内前会被拒绝。允许 0（拒绝一切新 pin），负数抛出
  /// [ArgumentError]。
  int get maxBytes => _maxBytes;

  set maxBytes(int value) {
    if (value < 0) {
      throw ArgumentError.value(value, 'maxBytes', '离线固定层上限不能为负数');
    }
    _maxBytes = value;
  }

  int _maxBytes;

  Directory? _resolvedDir;
  Future<void> _tail = Future<void>.value();
  int _tempCounter = 0;

  ReaderImageOfflineStore({
    this.rootDir,
    int maxBytes = defaultMaxBytes,
  }) : assert(maxBytes >= 0, 'maxBytes 不能为负数'),
       _maxBytes = maxBytes;

  /// 确保根目录存在（包含多级父目录），可重复调用。
  Future<void> ensureReady() async {
    await _ready();
  }

  /// 查找指定书下 [uri] 对应的离线文件；命中返回文件，未命中返回 null。
  Future<File?> lookup(String bookHash, Uri uri) async {
    final safeHash = _safeBookHash(bookHash);
    if (safeHash == null) return null;
    final root = await _ready();
    final file = File(_filePath(root, safeHash, uri));
    try {
      if (!await file.exists()) return null;
    } on FileSystemException {
      return null;
    }
    return file;
  }

  /// 指定书下是否已固定保存 [uri]。
  Future<bool> contains(String bookHash, Uri uri) async {
    return (await lookup(bookHash, uri)) != null;
  }

  /// 固定保存 [uri] 的图片字节，成功返回 true。
  ///
  /// 失败返回 false 的情形：字节为空、[bookHash] 非法、写入异常、或写入后
  /// 总量将超过 [maxBytes]（超配额时不删除任何已有离线图）。
  Future<bool> pin(String bookHash, Uri uri, List<int> bytes) {
    return _serialized(() async {
      if (bytes.isEmpty) return false;
      final safeHash = _safeBookHash(bookHash);
      if (safeHash == null) return false;
      try {
        final root = await _ready();
        final bookDir = Directory(_join(root.path, safeHash));
        if (!await bookDir.exists()) {
          await bookDir.create(recursive: true);
        }
        final fileName = _nameFor(uri);
        final target = File(_join(bookDir.path, fileName));
        var existingSize = 0;
        if (await target.exists()) {
          try {
            existingSize = await target.length();
          } on FileSystemException {
            existingSize = 0;
          }
        }
        final total = await _sumTree(root);
        final limit = _maxBytes;
        // 超配额策略：拒绝新 pin，返回 false，不淘汰、不删除已有离线图。
        if (total - existingSize + bytes.length > limit) {
          return false;
        }
        final temp = File(_join(bookDir.path, '.${fileName}_${_tempCounter++}.tmp'));
        try {
          await temp.writeAsBytes(bytes, flush: true);
          await temp.rename(target.path);
        } catch (_) {
          await _deleteQuietly(temp);
          rethrow;
        }
        return true;
      } catch (_) {
        return false;
      }
    });
  }

  /// 清空指定书的全部离线图片；该书不存在时不抛出。
  Future<void> clearBook(String bookHash) {
    return _serialized(() async {
      final safeHash = _safeBookHash(bookHash);
      if (safeHash == null) return;
      try {
        final root = await _ready();
        final bookDir = Directory(_join(root.path, safeHash));
        if (await bookDir.exists()) {
          await bookDir.delete(recursive: true);
        }
      } on FileSystemException {
        // 清理失败不向调用方抛出。
      }
    });
  }

  /// 清空离线固定层的全部内容（保留根目录）；失败不抛出。
  Future<void> clearAll() {
    return _serialized(() async {
      try {
        final root = await _ready();
        await for (final entity in root.list(followLinks: false)) {
          try {
            if (entity is Directory) {
              await entity.delete(recursive: true);
            } else {
              await entity.delete();
            }
          } catch (_) {
            // 单项清理失败不影响其余项。
          }
        }
      } catch (_) {
        // 根目录不可读时不抛出。
      }
    });
  }

  /// 离线固定层当前全部 `.img` 文件的总字节数。
  Future<int> downloadedBytes() async {
    final root = await _ready();
    return _sumTree(root);
  }

  /// 指定书目录下 `.img` 文件的总字节数；该书不存在时为 0。
  Future<int> bookBytes(String bookHash) async {
    final safeHash = _safeBookHash(bookHash);
    if (safeHash == null) return 0;
    final root = await _ready();
    final dir = Directory(_join(root.path, safeHash));
    return _sumDir(dir);
  }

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
    return Directory(
      _join(_join(support.path, parentFolderName), folderName),
    );
  }

  /// 只接受安全字符组成的短 bookHash，避免路径穿越或非法目录名。
  String? _safeBookHash(String bookHash) {
    final value = bookHash.trim();
    if (value.isEmpty || value.length > 64) return null;
    if (!RegExp(r'^[0-9a-zA-Z_-]+$').hasMatch(value)) return null;
    return value;
  }

  /// URL 对应的文件名：SHA-256 十六进制串 + `.img`（与可淘汰层一致）。
  String _nameFor(Uri url) {
    final digest = sha256.convert(utf8.encode(url.toString())).toString();
    return '$digest$_extension';
  }

  String _filePath(Directory root, String safeHash, Uri url) {
    return _join(_join(root.path, safeHash), _nameFor(url));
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

  /// 递归统计 [root] 下全部 `.img` 文件字节数（忽略临时文件）。
  Future<int> _sumTree(Directory root) async {
    var total = 0;
    try {
      if (!await root.exists()) return 0;
      await for (final entity in root.list(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.endsWith(_extension)) {
          try {
            total += await entity.length();
          } on FileSystemException {
            continue;
          }
        }
      }
    } on FileSystemException {
      return total;
    }
    return total;
  }

  /// 统计单本书目录下 `.img` 文件字节数。
  Future<int> _sumDir(Directory dir) async {
    var total = 0;
    try {
      if (!await dir.exists()) return 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith(_extension)) {
          try {
            total += await entity.length();
          } on FileSystemException {
            continue;
          }
        }
      }
    } on FileSystemException {
      return total;
    }
    return total;
  }

  Future<bool> _deleteQuietly(File file) async {
    try {
      await file.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }
}
