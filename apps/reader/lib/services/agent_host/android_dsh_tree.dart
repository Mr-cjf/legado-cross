import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 默认允许的 DSH 目录普通文件数量上限（同时约束子目录数量）。
const int androidDshTreeMaxFiles = 80000;

/// 默认允许的 DSH 目录普通文件总字节数上限（512 MiB）。
const int androidDshTreeMaxTotalBytes = 512 * 1024 * 1024;

/// 安卓内嵌 DSH 目录树指纹校验失败。
final class AndroidDshTreeException implements Exception {
  AndroidDshTreeException(this.message);

  final String message;

  @override
  String toString() => 'AndroidDshTreeException: $message';
}

const String _domainTag = 'legado-cross/android-dsh-tree/v1\u0000';
const int _readChunkBytes = 64 * 1024;
const List<int> _newline = <int>[0x0A];

/// 计算安卓内嵌 DSH npm 目录树的稳定 SHA-256 指纹（64 位小写十六进制）。
///
/// 规范序列化（`len`/`size` 为十进制无前导零，`len(path)` 为路径 UTF-8
/// 字节数）：
///
/// ```text
/// treeHash = SHA-256(
///   "legado-cross/android-dsh-tree/v1" || 0x00 ||
///   entry_1 || entry_2 || ... || entry_n
/// )
/// entry(dir)  = "d" || len(path) || ":" || path || "\n"
/// entry(file) = "f" || len(path) || ":" || path || ":" || size ||
///               ":" || sha256Hex(fileContent) || "\n"
/// ```
///
/// - 条目为根目录下所有普通文件与目录（不含根目录自身），相对路径以 `/`
///   分隔、无首尾 `/`，按路径的 UTF-8 字节序升序排列；
/// - 每个普通文件的 `size` 为实际读取字节数，`sha256Hex` 为其内容 SHA-256
///   的 64 位小写十六进制；
/// - 目录条目同样参与指纹，因此空目录增删或文件/目录类型变化都会改变指纹。
///
/// 拒绝：
/// - 根路径为空、含控制字符或孤立代理项、不存在、不是目录或为符号链接；
/// - 树内符号链接（文件/目录/悬空）、管道、套接字等非常规条目；
/// - 异常文件名（空名、`.`、`..`、含 `/` 或 `\`、控制字符、孤立代理项）；
/// - 没有任何普通文件的空树（仅含空目录也算空树）；
/// - 普通文件或子目录数量超过 [maxFiles]，或文件总大小超过 [maxTotalBytes]；
/// - 遍历或读取期间条目类型变化、重复相对路径。
///
/// 遍历在后台 isolate 中以同步 API 单次完成，文件内容按 64 KiB 分块哈希，
/// 不将整棵树内容读入内存。失败抛 [AndroidDshTreeException]，消息不含路径。
Future<String> androidDshTreeHash(
  Directory root, {
  int maxFiles = androidDshTreeMaxFiles,
  int maxTotalBytes = androidDshTreeMaxTotalBytes,
}) async {
  if (maxFiles <= 0) {
    throw ArgumentError.value(maxFiles, 'maxFiles', 'must be positive');
  }
  if (maxTotalBytes <= 0) {
    throw ArgumentError.value(
      maxTotalBytes,
      'maxTotalBytes',
      'must be positive',
    );
  }
  final rawPath = root.path;
  if (rawPath.trim().isEmpty ||
      _hasControlChar(rawPath) ||
      _hasUnpairedSurrogate(rawPath)) {
    throw AndroidDshTreeException('DSH 目录根路径无效');
  }
  final rootPath = root.absolute.path;
  return Isolate.run(
    () => _androidDshTreeHashSync(rootPath, maxFiles, maxTotalBytes),
  );
}

String _androidDshTreeHashSync(
  String rootPath,
  int maxFiles,
  int maxTotalBytes,
) {
  final rootType = FileSystemEntity.typeSync(rootPath, followLinks: false);
  if (rootType == FileSystemEntityType.link) {
    throw AndroidDshTreeException('DSH 目录根路径不能是符号链接');
  }
  if (rootType != FileSystemEntityType.directory) {
    throw AndroidDshTreeException('DSH 目录根路径不存在或不是目录');
  }

  final entries = <_TreeEntry>[];
  final pending = <_DirWork>[_DirWork(rootPath, '')];
  var fileCount = 0;
  var dirCount = 0;

  while (pending.isNotEmpty) {
    final current = pending.removeLast();
    final List<FileSystemEntity> children;
    try {
      children = Directory(current.absolutePath).listSync(followLinks: false);
    } on FileSystemException {
      throw AndroidDshTreeException('无法读取 DSH 目录');
    }
    for (final child in children) {
      final name = _basename(child.path);
      _checkEntryName(name);
      final relativePath = current.relativePath.isEmpty
          ? name
          : '${current.relativePath}/$name';
      final type = FileSystemEntity.typeSync(child.path, followLinks: false);
      if (type == FileSystemEntityType.file) {
        fileCount++;
        if (fileCount > maxFiles) {
          throw AndroidDshTreeException('DSH 目录文件数量超过上限');
        }
        entries.add(_TreeEntry(relativePath, utf8.encode(relativePath), false));
      } else if (type == FileSystemEntityType.directory) {
        dirCount++;
        if (dirCount > maxFiles) {
          throw AndroidDshTreeException('DSH 目录子目录数量超过上限');
        }
        entries.add(_TreeEntry(relativePath, utf8.encode(relativePath), true));
        pending.add(_DirWork(child.path, relativePath));
      } else if (type == FileSystemEntityType.link) {
        throw AndroidDshTreeException('DSH 目录包含符号链接');
      } else {
        throw AndroidDshTreeException('DSH 目录包含非常规条目');
      }
    }
  }

  if (fileCount == 0) {
    throw AndroidDshTreeException('DSH 目录为空');
  }

  entries.sort((a, b) => _compareBytes(a.pathBytes, b.pathBytes));
  for (var i = 1; i < entries.length; i++) {
    if (_compareBytes(entries[i - 1].pathBytes, entries[i].pathBytes) == 0) {
      throw AndroidDshTreeException('DSH 目录包含重复路径');
    }
  }

  final treeCollector = _DigestCollector();
  final treeConversion = sha256.startChunkedConversion(treeCollector);
  treeConversion.add(utf8.encode(_domainTag));
  final buffer = Uint8List(_readChunkBytes);
  var totalBytes = 0;

  for (final entry in entries) {
    final pathLength = entry.pathBytes.length;
    treeConversion.add(
      ascii.encode('${entry.isDirectory ? 'd' : 'f'}$pathLength:'),
    );
    treeConversion.add(entry.pathBytes);
    if (entry.isDirectory) {
      treeConversion.add(_newline);
      continue;
    }
    final filePath = _joinRoot(rootPath, entry.relativePath);
    if (FileSystemEntity.typeSync(filePath, followLinks: false) !=
        FileSystemEntityType.file) {
      throw AndroidDshTreeException('DSH 目录条目在计算指纹期间发生变化');
    }
    final ({int size, String sha256}) digest;
    try {
      digest = _hashFileSync(filePath, buffer, maxTotalBytes - totalBytes);
    } on AndroidDshTreeException {
      rethrow;
    } on FileSystemException {
      throw AndroidDshTreeException('无法读取 DSH 文件');
    }
    totalBytes += digest.size;
    treeConversion.add(ascii.encode(':${digest.size}:${digest.sha256}\n'));
  }

  treeConversion.close();
  final result = treeCollector.value;
  if (result == null) {
    throw StateError('sha256 digest was not produced');
  }
  return result.toString();
}

({int size, String sha256}) _hashFileSync(
  String path,
  Uint8List buffer,
  int remainingBytes,
) {
  final raf = File(path).openSync();
  try {
    final length = raf.lengthSync();
    if (length < 0 || length > remainingBytes) {
      throw AndroidDshTreeException('DSH 目录文件总大小超过上限');
    }
    final collector = _DigestCollector();
    final conversion = sha256.startChunkedConversion(collector);
    var total = 0;
    while (true) {
      final read = raf.readIntoSync(buffer);
      if (read <= 0) break;
      total += read;
      if (total > remainingBytes) {
        throw AndroidDshTreeException('DSH 目录文件总大小超过上限');
      }
      if (read == buffer.length) {
        conversion.add(buffer);
      } else {
        conversion.add(Uint8List.sublistView(buffer, 0, read));
      }
    }
    conversion.close();
    final digest = collector.value;
    if (digest == null) {
      throw StateError('sha256 digest was not produced');
    }
    return (size: total, sha256: digest.toString());
  } finally {
    raf.closeSync();
  }
}

String _basename(String path) {
  var index = path.length - 1;
  while (index >= 0) {
    final unit = path.codeUnitAt(index);
    if (unit == 0x2F || (Platform.isWindows && unit == 0x5C)) {
      break;
    }
    index--;
  }
  return path.substring(index + 1);
}

void _checkEntryName(String name) {
  if (name.isEmpty || name == '.' || name == '..') {
    throw AndroidDshTreeException('DSH 目录包含异常文件名');
  }
  if (name.contains('/') ||
      name.contains(r'\') ||
      _hasControlChar(name) ||
      _hasUnpairedSurrogate(name)) {
    throw AndroidDshTreeException('DSH 目录包含异常文件名');
  }
}

String _joinRoot(String rootPath, String relativePath) {
  final separator = Platform.pathSeparator;
  final needsSeparator = !rootPath.endsWith('/') && !rootPath.endsWith(r'\');
  final nativeRelative = relativePath.replaceAll('/', separator);
  return needsSeparator
      ? '$rootPath$separator$nativeRelative'
      : '$rootPath$nativeRelative';
}

bool _hasControlChar(String value) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7F) return true;
  }
  return false;
}

bool _hasUnpairedSurrogate(String value) {
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= value.length) return true;
      final next = value.codeUnitAt(i + 1);
      if (next < 0xDC00 || next > 0xDFFF) return true;
      i++;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

int _compareBytes(Uint8List a, Uint8List b) {
  final minLength = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < minLength; i++) {
    final diff = a[i] - b[i];
    if (diff != 0) return diff;
  }
  return a.length - b.length;
}

final class _TreeEntry {
  const _TreeEntry(this.relativePath, this.pathBytes, this.isDirectory);

  final String relativePath;
  final Uint8List pathBytes;
  final bool isDirectory;
}

final class _DirWork {
  const _DirWork(this.absolutePath, this.relativePath);

  final String absolutePath;
  final String relativePath;
}

final class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
