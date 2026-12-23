/// 阅读器本地存储：键值对形式的抽象，便于测试替换为内存实现。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 本地键值存储。
///
/// 约定：读取失败（不存在、损坏、无权限）返回 null；写入失败由实现内部兜底，
/// 不向调用方抛出异常。
abstract interface class ReaderStorage {
  Future<String?> readString(String key);

  Future<void> writeString(String key, String value);

  Future<void> remove(String key);
}

/// 内存实现：测试与兜底用。数据随实例消失。
class InMemoryReaderStorage implements ReaderStorage {
  final Map<String, String> _data = <String, String>{};

  /// 当前全部键值（只读快照，测试断言用）。
  Map<String, String> get snapshot => Map<String, String>.unmodifiable(_data);

  @override
  Future<String?> readString(String key) async => _data[key];

  @override
  Future<void> writeString(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _data.remove(key);
  }
}

/// 文件实现：每个 key 一个 JSON 文件，存放在应用支持目录下的 `reader_store/`。
///
/// - 写操作先写临时文件再替换目标文件，降低中途退出导致文件损坏的风险。
/// - 写入失败（磁盘满、无权限、插件不可用）时数据仍保留在内存中，下次读取
///   可命中；此时 [isDegraded] 为 true，仅影响重启后的恢复。
/// - 文件名由 key 的安全字符截断 + 双 FNV-1a 哈希组成，避免路径非法字符与冲突。
class FileReaderStorage implements ReaderStorage {
  FileReaderStorage(this.directory);

  final Directory directory;

  final Map<String, String> _memo = <String, String>{};
  final Set<String> _missing = <String>{};
  bool _degraded = false;

  static const String _storeFolderName = 'reader_store';

  /// 最近一次写入是否失败（已退回仅内存保存）。
  bool get isDegraded => _degraded;

  /// 用 `path_provider` 定位应用支持目录；插件不可用或初始化失败时退回内存实现。
  static Future<ReaderStorage> createDefault() async {
    try {
      final support = await getApplicationSupportDirectory();
      final directory = Directory(
        '${support.path}${Platform.pathSeparator}$_storeFolderName',
      );
      return FileReaderStorage(directory);
    } catch (_) {
      return InMemoryReaderStorage();
    }
  }

  File _fileFor(String key) {
    final safe = _safeName(key);
    final hashA = _fnv1a(key, 0x811C9DC5).toRadixString(16).padLeft(8, '0');
    final hashB = _fnv1a(key, 0x9E3779B9).toRadixString(16).padLeft(8, '0');
    return File(
      '${directory.path}${Platform.pathSeparator}${safe}_$hashA$hashB.json',
    );
  }

  static String _safeName(String key) {
    final buffer = StringBuffer();
    for (final unit in key.codeUnits) {
      final isDigit = unit >= 0x30 && unit <= 0x39;
      final isUpper = unit >= 0x41 && unit <= 0x5A;
      final isLower = unit >= 0x61 && unit <= 0x7A;
      final isDash = unit == 0x2D || unit == 0x5F || unit == 0x2E;
      if (isDigit || isUpper || isLower || isDash) {
        buffer.writeCharCode(unit);
      } else {
        buffer.write('_');
      }
      if (buffer.length >= 48) break;
    }
    final text = buffer.toString();
    return text.isEmpty ? 'k' : text;
  }

  static int _fnv1a(String input, int seed) {
    var hash = seed & 0xFFFFFFFF;
    for (final unit in input.codeUnits) {
      hash ^= unit & 0xFFFF;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }

  @override
  Future<String?> readString(String key) async {
    final cached = _memo[key];
    if (cached != null) return cached;
    if (_missing.contains(key)) return null;
    try {
      final file = _fileFor(key);
      if (!await file.exists()) {
        _missing.add(key);
        return null;
      }
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['k'] == key && decoded['v'] is String) {
        final value = decoded['v'] as String;
        _memo[key] = value;
        return value;
      }
      // 文件内容不是本实现写入的格式：视为不存在，下次写入会覆盖。
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeString(String key, String value) async {
    _memo[key] = value;
    _missing.remove(key);
    try {
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      final file = _fileFor(key);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode(<String, String>{'k': key, 'v': value}),
        flush: true,
      );
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {
        // 删除旧文件失败时下面的 rename 也会失败，交给外层 catch 兜底。
      }
      await temp.rename(file.path);
      _degraded = false;
    } catch (_) {
      // 写入磁盘失败：数据保留在内存，不抛出异常。
      _degraded = true;
    }
  }

  @override
  Future<void> remove(String key) async {
    _memo.remove(key);
    _missing.add(key);
    try {
      final file = _fileFor(key);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // 删除失败不影响本次会话（内存中已移除，读取时也标记为缺失）。
    }
  }
}
