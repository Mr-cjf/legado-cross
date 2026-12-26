/// 阅读器本地存储：键值对形式的抽象，便于测试替换为内存实现。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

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
/// - 写操作先写本次唯一的临时文件再替换目标文件，降低中途退出导致文件损坏的
///   风险；替换成功前旧文件保持可用，替换失败时旧文件不被删除。
/// - 同一 key 的写入与删除按调用顺序串行执行，避免并发写共用临时文件或先删
///   后改名造成最后值丢失；不同 key 之间互不阻塞。
/// - 写入失败（磁盘满、无权限、插件不可用）时数据仍保留在内存中，下次读取
///   可命中；此时 [isDegraded] 为 true，仅影响重启后的恢复。
/// - 文件名由 key 的安全字符截断 + 双 FNV-1a 哈希组成，避免路径非法字符与冲突。
class FileReaderStorage implements ReaderStorage {
  FileReaderStorage(this.directory);

  final Directory directory;

  final Map<String, String> _memo = <String, String>{};
  final Set<String> _missing = <String>{};
  bool _degraded = false;

  /// 每个 key 的写/删操作队列尾：同一 key 按调用顺序串行执行。
  final Map<String, Future<void>> _queues = <String, Future<void>>{};

  /// 临时文件名计数器与随机源：为并发实例提供互不冲突的临时文件名。
  static int _tempCounter = 0;
  static final Random _tempRandom = Random();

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
    await tryWriteString(key, value);
  }

  /// 写入并返回本次写入是否已落盘。
  ///
  /// 与 [writeString] 共用同一实现：失败时数据仍保留在内存、全局 [isDegraded]
  /// 置 true 且本次返回 false；成功时本次返回 true 并清零全局 [isDegraded]。
  /// 事务应使用本次返回的 bool，而不是可能被其它 key 写入改写的全局状态。
  Future<bool> tryWriteString(String key, String value) {
    _memo[key] = value;
    _missing.remove(key);
    return _serialize<bool>(key, () async {
      File? temp;
      var persisted = false;
      try {
        if (!await directory.exists()) {
          await directory.create(recursive: true);
        }
        final file = _fileFor(key);
        temp = File(
          '${file.path}.tmp.$pid.${_tempCounter++}.'
          '${_tempRandom.nextInt(1 << 30)}',
        );
        await temp.writeAsString(
          jsonEncode(<String, String>{'k': key, 'v': value}),
          flush: true,
        );
        // 直接重命名覆盖目标文件：替换成功前旧文件保持可用，失败时不被删除。
        await temp.rename(file.path);
        temp = null;
        _degraded = false;
        persisted = true;
      } catch (_) {
        // 写入磁盘失败：数据保留在内存，不抛出异常；清理本次临时文件。
        _degraded = true;
        final leftover = temp;
        if (leftover != null) {
          try {
            if (await leftover.exists()) {
              await leftover.delete();
            }
          } catch (_) {
            // 清理临时文件失败不影响结果。
          }
        }
      }
      return persisted;
    });
  }

  @override
  Future<void> remove(String key) async {
    await tryRemove(key);
  }

  /// 删除并返回本次删除是否成功；内存移除语义与 [remove] 相同。
  Future<bool> tryRemove(String key) {
    _memo.remove(key);
    _missing.add(key);
    return _serialize<bool>(key, () async {
      try {
        final file = _fileFor(key);
        if (await file.exists()) {
          await file.delete();
        }
        return true;
      } catch (_) {
        // 删除失败不影响本次会话（内存中已移除，读取时也标记为缺失）。
        return false;
      }
    });
  }

  /// 将 [action] 排入 [key] 的串行队列：前一个操作完成（含失败）后才执行。
  Future<T> _serialize<T>(String key, Future<T> Function() action) {
    final previous = _queues[key] ?? Future<void>.value();
    final result = previous.then<T>(
      (_) => action(),
      // 前一个操作意外失败时也要释放队列，继续执行当前操作。
      onError: (Object _, StackTrace _) => action(),
    );
    late final Future<void> tail;
    tail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _queues[key] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_queues[key], tail)) {
          _queues.remove(key);
        }
      }),
    );
    return result;
  }
}
