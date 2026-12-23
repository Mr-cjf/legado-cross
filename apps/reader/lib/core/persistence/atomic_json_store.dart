import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 原子 JSON 存储的读取结果。
class StoredJson {
  const StoredJson({
    required this.value,
    this.recoveredFromBackup = false,
    this.schemaVersion,
  });

  /// 顶层 JSON 对象（存储从未写入过时为空 Map）。
  final Map<String, Object?> value;

  /// 是否因主文件损坏/缺失而从备份恢复。
  final bool recoveredFromBackup;

  /// 值中的 `schemaVersion` 整数（缺失或类型不符时为 null，由调用方校验）。
  final int? schemaVersion;
}

/// 主文件与备份均损坏，或主文件损坏且无有效备份。
class AtomicStoreCorruptException implements Exception {
  const AtomicStoreCorruptException({
    required this.path,
    required this.message,
    this.backupPath,
  });

  final String path;
  final String message;
  final String? backupPath;

  @override
  String toString() => 'AtomicStoreCorruptException($path): $message';
}

/// 读取到未知 `schemaVersion`（调用方校验后拒绝，禁止静默覆盖）。
class UnsupportedSchemaVersionException implements Exception {
  const UnsupportedSchemaVersionException({
    required this.found,
    required this.supported,
    this.path,
  });

  final Object? found;
  final Object supported;
  final String? path;

  @override
  String toString() =>
      'UnsupportedSchemaVersionException($path): 发现 schemaVersion=$found，仅支持 $supported';
}

/// 可替换的底层文件操作（测试故障注入与 IO 隔离用）。
class AtomicStoreHooks {
  const AtomicStoreHooks({
    this.writeFile,
    this.renameFile,
    this.deleteFile,
    this.onBackupCleanupError,
  });

  /// 写入并 flush 文件内容；默认 `file.writeAsString(contents, flush: true)`。
  final Future<void> Function(File file, String contents)? writeFile;

  /// 原子替换目标文件；默认 `source.rename(target.path)`。
  final Future<void> Function(File source, File target)? renameFile;

  /// 删除文件；默认 `file.delete()`。
  final Future<void> Function(File file)? deleteFile;

  /// 新主文件发布成功后清理备份失败时上报（未提供时写入 stderr，绝不静默）。
  final void Function(Object error, StackTrace stack)? onBackupCleanupError;
}

/// 严格原子 JSON 文件存储。
///
/// - 写入与读取共用一条串行队列：同一实例并发 [write] / [read] 安全，
///   读取不会看到未发布的中间状态；
/// - 临时文件写在目标同目录并 flush，再原子重命名覆盖目标（Windows 已验证可替换）；
///   临时文件名带进程号与实例标识，避免多实例撞名；
/// - 发布前把有效的旧主文件轮转为备份（`backupPath`，默认 `$path.bak`）；
/// - 写入失败向上抛出，不删除唯一有效副本，不提前提交；
/// - 读取时主文件损坏回退有效备份并标记 [StoredJson.recoveredFromBackup]，
///   主备均损坏抛出 [AtomicStoreCorruptException]。
class AtomicJsonStore {
  AtomicJsonStore(this.path, {String? backupPath, AtomicStoreHooks? hooks})
    : backupPath = backupPath ?? '$path.bak',
      _hooks = hooks ?? const AtomicStoreHooks();

  final String path;
  final String backupPath;
  final AtomicStoreHooks _hooks;

  Future<void> _queue = Future<void>.value();
  int _tempSeq = 0;
  bool _closed = false;
  Object? _firstWriteError;
  StackTrace? _firstWriteErrorStack;

  static int _instanceSeq = 0;
  late final String _tempTag =
      '${pid}_${++_instanceSeq}_${DateTime.now().microsecondsSinceEpoch}';

  /// 是否已调用 [close]（关闭后拒绝新的写入）。
  bool get isClosed => _closed;

  /// 持久化写入 [value]（顶层必须 JSON 对象）。
  ///
  /// [retainBackup] 为 false 时不轮转旧备份并在发布成功后清除已有备份（用于
  /// Cookie 等需要防止已清理凭据从备份复活的场景）。主文件当前仍为有效数据时才会
  /// 在「发布前」删除备份；目标缺失/主文件损坏时一律先发布新主文件，成功后再删
  /// 备份，发布失败则保留旧备份与原文件。
  ///
  /// [isValid] 提供时用它替代默认的「顶层是 JSON 对象」判定，决定主文件是否仍是
  /// 有效数据（影响发布前清理备份与轮转备份能否覆盖既有备份）。由调用方按自身
  /// envelope 语义传入，避免「可解析但内容非法」的主文件被当作有效数据。
  ///
  /// [preserveExistingAt] 提供且主文件存在时，发布新主文件前先把主文件原子重命名
  /// 到该路径（保留原始字节，不删除、不轮转备份）；重命名失败则本次写入整体失败，
  /// 主文件原样保留、不写入任何内容。
  Future<void> write(
    Map<String, Object?> value, {
    bool retainBackup = true,
    bool Function(Map<String, Object?> value)? isValid,
    String? preserveExistingAt,
  }) {
    if (_closed) {
      return Future<void>.error(StateError('AtomicJsonStore 已关闭：$path'));
    }
    final String encoded;
    try {
      encoded = jsonEncode(value);
    } catch (error, stack) {
      return Future<void>.error(error, stack);
    }
    final completer = Completer<void>();
    _queue = _queue.then((_) async {
      try {
        await _writeLocked(
          encoded,
          retainBackup: retainBackup,
          isValid: isValid,
          preserveExistingAt: preserveExistingAt,
        );
        completer.complete();
      } catch (error, stack) {
        _firstWriteError ??= error;
        _firstWriteErrorStack ??= stack;
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  /// 读取存储：主文件损坏（或未通过 [isValid] 校验）回退备份；从未写入返回空对象。
  ///
  /// [isValid] 用于校验顶层对象的结构（如必须含 `cookies` 数组）；校验失败视作
  /// corrupt 并回退备份。读取参与与写入相同的串行队列，不会读到未发布的中间态。
  Future<StoredJson> read({
    bool Function(Map<String, Object?> value)? isValid,
  }) {
    final completer = Completer<StoredJson>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await _readLocked(isValid: isValid));
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  /// 只读取备份：备份不存在返回 null；备份损坏或未通过 [isValid] 校验时抛出
  /// [AtomicStoreCorruptException]（调用方可据此区分「无备份」与「备份不可用」）。
  Future<StoredJson?> readBackup({
    bool Function(Map<String, Object?> value)? isValid,
  }) {
    final completer = Completer<StoredJson?>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await _readBackupLocked(isValid: isValid));
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  /// 等待排队中的读写完成并禁止后续写入；期间的首个写错误会被上抛。
  Future<void> close() async {
    _closed = true;
    while (true) {
      final pending = _queue;
      await pending;
      if (identical(_queue, pending)) break;
    }
    final error = _firstWriteError;
    if (error != null) {
      final stack = _firstWriteErrorStack;
      if (stack != null) Error.throwWithStackTrace(error, stack);
      throw error;
    }
  }

  Future<void> _writeLocked(
    String encoded, {
    required bool retainBackup,
    bool Function(Map<String, Object?> value)? isValid,
    String? preserveExistingAt,
  }) async {
    final target = File(path);
    final dir = target.parent;
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final temp = File('${target.path}.$_tempTag.${_tempSeq++}.tmp');

    var published = false;
    var backupHandledBeforePublish = false;
    try {
      await _writeFile(temp, encoded);

      if (preserveExistingAt != null && await target.exists()) {
        // 先把旧主文件原始字节原子移走（不删除、不覆盖）；失败则整体不发布。
        await _renameFile(target, File(preserveExistingAt));
      }

      if (retainBackup) {
        await _rotateBackup(target, isValid);
      } else if (await _isValidFile(target, isValid)) {
        // 主文件当前仍是有效数据：此时先删旧备份不会造成数据丢失
        // （唯一有效副本就是主文件本身），可确保清理后的敏感数据不复活。
        await _deleteIfExists(File(backupPath));
        backupHandledBeforePublish = true;
      }
      // 目标缺失或主文件损坏：先发布新主文件，成功后再清理备份（见下方）。

      await _renameFile(temp, target);
      published = true;
    } finally {
      if (!published) await _tryDelete(temp);
    }

    if (!retainBackup && !backupHandledBeforePublish) {
      await _cleanupBackupAfterPublish();
    }
  }

  /// 新主文件发布成功后清理残留备份；失败上报（回调或 stderr），不静默。
  Future<void> _cleanupBackupAfterPublish() async {
    try {
      await _deleteIfExists(File(backupPath));
    } catch (error, stack) {
      final hook = _hooks.onBackupCleanupError;
      if (hook != null) {
        hook(error, stack);
      } else {
        stderr.writeln('AtomicJsonStore: 备份清理失败（$backupPath）：$error');
      }
    }
  }

  Future<void> _rotateBackup(
    File target,
    bool Function(Map<String, Object?> value)? isValid,
  ) async {
    if (!await target.exists()) return;
    final String current;
    try {
      current = await target.readAsString();
    } catch (_) {
      return; // 主文件不可读：保留已有备份，不覆盖。
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(current);
    } catch (_) {
      return; // 主文件已损坏：保留已有有效备份。
    }
    if (decoded is! Map) return;
    if (isValid != null) {
      bool accepted;
      try {
        accepted = isValid(Map<String, Object?>.from(decoded));
      } catch (_) {
        return;
      }
      // 主文件可解析但结构非法：同样保留既有有效备份。
      if (!accepted) return;
    }

    final backup = File(backupPath);
    final backupDir = backup.parent;
    if (!await backupDir.exists()) {
      await backupDir.create(recursive: true);
    }
    final backupTemp = File('${backup.path}.$_tempTag.${_tempSeq++}.tmp');
    try {
      await _writeFile(backupTemp, current);
      await _renameFile(backupTemp, backup);
    } catch (_) {
      await _tryDelete(backupTemp);
      rethrow;
    }
  }

  Future<void> _writeFile(File file, String contents) {
    final hook = _hooks.writeFile;
    if (hook != null) return hook(file, contents);
    return file.writeAsString(contents, flush: true);
  }

  Future<void> _renameFile(File source, File target) {
    final hook = _hooks.renameFile;
    if (hook != null) return hook(source, target);
    return source.rename(target.path);
  }

  Future<void> _deleteFile(File file) {
    final hook = _hooks.deleteFile;
    if (hook != null) return hook(file);
    return file.delete();
  }

  Future<void> _tryDelete(File file) async {
    try {
      if (await file.exists()) await _deleteFile(file);
    } catch (_) {
      // 清理自身临时文件失败不覆盖原始错误。
    }
  }

  Future<void> _deleteIfExists(File file) async {
    if (await file.exists()) await _deleteFile(file);
  }

  Future<StoredJson> _readLocked({
    bool Function(Map<String, Object?> value)? isValid,
  }) async {
    final main = await _tryRead(File(path), isValid);
    if (main.ok) {
      return StoredJson(
        value: main.value!,
        recoveredFromBackup: false,
        schemaVersion: _schemaVersionOf(main.value!),
      );
    }
    // 主文件在此刻不是可发布状态：主文件中若仍是有效对象，上面的分支已返回。
    final backup = await _tryRead(File(backupPath), isValid);
    if (main.missing && backup.missing) {
      return const StoredJson(value: <String, Object?>{});
    }
    if (backup.ok) {
      return StoredJson(
        value: backup.value!,
        recoveredFromBackup: true,
        schemaVersion: _schemaVersionOf(backup.value!),
      );
    }
    throw AtomicStoreCorruptException(
      path: path,
      backupPath: backupPath,
      message: main.missing
          ? '主文件不存在且备份损坏：${backup.error}'
          : '主文件损坏（${main.error}）；备份${backup.missing ? "不存在" : "损坏（${backup.error}）"}',
    );
  }

  Future<StoredJson?> _readBackupLocked({
    bool Function(Map<String, Object?> value)? isValid,
  }) async {
    final backup = await _tryRead(File(backupPath), isValid);
    if (backup.missing) return null;
    if (backup.ok) {
      return StoredJson(
        value: backup.value!,
        recoveredFromBackup: true,
        schemaVersion: _schemaVersionOf(backup.value!),
      );
    }
    throw AtomicStoreCorruptException(
      path: backupPath,
      backupPath: backupPath,
      message: '备份损坏：${backup.error}',
    );
  }

  Future<bool> _isValidFile(
    File file,
    bool Function(Map<String, Object?> value)? isValid,
  ) async {
    final outcome = await _tryRead(file, isValid);
    return outcome.ok;
  }

  Future<_ReadOutcome> _tryRead(
    File file,
    bool Function(Map<String, Object?> value)? isValid,
  ) async {
    final bool exists;
    try {
      exists = await file.exists();
    } catch (error) {
      return _ReadOutcome.corrupt('无法访问：$error');
    }
    if (!exists) return const _ReadOutcome.missing();
    final String text;
    try {
      text = await file.readAsString();
    } catch (error) {
      return _ReadOutcome.corrupt('读取失败：$error');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      return _ReadOutcome.corrupt('JSON 解析失败：${error.message}');
    }
    if (decoded is! Map) {
      return _ReadOutcome.corrupt(
        '顶层必须是 JSON 对象，实际为 ${decoded.runtimeType}',
      );
    }
    final value = Map<String, Object?>.from(decoded);
    if (isValid != null) {
      bool accepted;
      try {
        accepted = isValid(value);
      } catch (error) {
        return _ReadOutcome.corrupt('校验异常：$error');
      }
      if (!accepted) return _ReadOutcome.corrupt('内容校验未通过');
    }
    return _ReadOutcome.ok(value);
  }

  static int? _schemaVersionOf(Map<String, Object?> value) {
    final raw = value['schemaVersion'];
    return raw is int ? raw : null;
  }
}

class _ReadOutcome {
  const _ReadOutcome.ok(Map<String, Object?> this.value)
    : ok = true,
      missing = false,
      error = null;

  const _ReadOutcome.missing()
    : ok = false,
      missing = true,
      value = null,
      error = null;

  const _ReadOutcome.corrupt(String this.error)
    : ok = false,
      missing = false,
      value = null;

  final bool ok;
  final bool missing;
  final Map<String, Object?>? value;
  final String? error;
}
