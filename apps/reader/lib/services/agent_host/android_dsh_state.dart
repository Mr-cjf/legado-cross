import 'dart:convert';
import 'dart:io';

import 'agent_host.dart';
import 'runtime_release_catalog.dart';
import 'runtime_update_backend.dart';

/// Android 内嵌 dsh 的 active 状态：当前 pin 与上一 pin（供回退一次）。
final class AndroidDshState {
  const AndroidDshState({this.current, this.previous});

  static const AndroidDshState empty = AndroidDshState();

  /// 当前生效的发行包 pin；空状态为 null。
  final RuntimeRelease? current;

  /// 上一次生效的发行包 pin；回退一次后清空。
  final RuntimeRelease? previous;

  bool get isEmpty => current == null && previous == null;

  @override
  bool operator ==(Object other) =>
      other is AndroidDshState &&
      other.current == current &&
      other.previous == previous;

  @override
  int get hashCode => Object.hash(current, previous);

  @override
  String toString() =>
      'AndroidDshState(current: ${current?.runtimeVersion}, '
      'previous: ${previous?.runtimeVersion})';
}

/// [release] 是否为合法且通过 [RuntimeRelease.validate] 的 Android JS npm
/// 发行包（`android`/`js`，runtimeVersion 与 distributionVersion 规范同值）。
bool isAndroidDshRelease(RuntimeRelease release) {
  try {
    release.validate();
  } on FormatException {
    return false;
  }
  return release.isAndroidNpm;
}

/// Android 内嵌 dsh 的 active 状态文件（`runtimes/android-js/active.json`）。
///
/// 只保存经校验的 `android/js` npm 发行包 pin，不保存入口路径；入口每次由
/// pin 的版本推导到 `runtimes/android-js/<version>` 下并重新校验。
///
/// 写入采用同目录临时文件 + 原子替换，替换后回读确认：
/// - 回读等于期望状态：成功；
/// - 回读仍为写入前状态：确认未提交，抛 [AgentStoreException]（active 不变）；
/// - 回读为其它内容或无法读取：抛 [RuntimeStateUnconfirmedException]。
final class AndroidDshStateStore {
  AndroidDshStateStore({required this.layout, this.onWritePhase});

  static const int schemaVersion = 1;
  static const String stateDirectoryName = 'android-js';
  static const String stateFileName = 'active.json';

  static const Set<String> _stateKeys = <String>{
    'schemaVersion',
    'current',
    'previous',
  };
  static const Set<String> _pinKeys = <String>{
    'runtimeVersion',
    'distributionVersion',
    'platform',
    'arch',
    'uri',
    'sizeBytes',
    'sha256',
    'unpackedBytes',
    'npmIntegrity',
  };

  static int _tempCounter = 0;

  final AgentHostLayout layout;

  /// 仅测试使用：写入各阶段回调（'prepared'、'beforeBackupSwap'、
  /// 'afterBackupSwap'、'beforePrimarySwap'、'afterPrimarySwap'），可抛错或
  /// 篡改文件以模拟异常。
  final void Function(String phase)? onWritePhase;

  String get stateFile =>
      '${layout.runtimesDirectory}/$stateDirectoryName/$stateFileName';

  String get backupFile => '$stateFile.bak';

  /// 读取 active 状态；无状态文件返回 [AndroidDshState.empty]。
  ///
  /// 主文件无效时回退到备份文件；两者都不存在视为空状态；存在但均无效抛
  /// [AgentStoreException]。
  Future<AndroidDshState> read() async {
    final state = await _readState();
    return state ?? AndroidDshState.empty;
  }

  /// 持久化 [state]；[mirrorBackup] 为 true 时备份与主文件写入同一新状态
  /// （关键切换：断电后仍保留新状态），否则备份保留写入前的有效状态。
  Future<void> write(
    AndroidDshState state, {
    required String operation,
    bool mirrorBackup = false,
  }) async {
    final current = state.current;
    if (current == null || !isAndroidDshRelease(current)) {
      throw AgentStoreException(
        'android runtime state requires a valid current android npm release pin',
      );
    }
    final previous = state.previous;
    if (previous != null) {
      if (!isAndroidDshRelease(previous) ||
          compareRuntimeVersions(
                previous.runtimeVersion,
                current.runtimeVersion,
              ) >=
              0) {
        throw AgentStoreException(
          'android runtime state previous release must be a valid android npm '
          'release older than current',
        );
      }
    }
    final payload = _encodeState(state);
    final before = await _readState();
    final rotateBackup = mirrorBackup || before != null;
    final tempPrimary = File('$stateFile.${_tempSuffix()}.tmp');
    final tempBackup = File('$backupFile.${_tempSuffix()}.tmp');
    var mutating = false;
    Object? failure;
    try {
      await _prepareWrite(
        payload: payload,
        before: before,
        mirrorBackup: mirrorBackup,
        rotateBackup: rotateBackup,
        tempPrimary: tempPrimary,
        tempBackup: tempBackup,
      );
      mutating = true;
      onWritePhase?.call('beforeBackupSwap');
      if (rotateBackup) {
        await _swapFile(tempBackup, backupFile);
        onWritePhase?.call('afterBackupSwap');
      }
      onWritePhase?.call('beforePrimarySwap');
      await _swapFile(tempPrimary, stateFile);
      onWritePhase?.call('afterPrimarySwap');
    } catch (error) {
      if (!mutating) {
        // 尚未触碰状态文件：按普通失败处理。
        if (error is AgentHostException) rethrow;
        throw AgentStoreException(
          'failed to persist android runtime state during $operation: $error',
          cause: error,
        );
      }
      failure = error;
    } finally {
      await _deleteQuietly(tempPrimary);
      await _deleteQuietly(tempBackup);
    }

    AndroidDshState? after;
    var confirmed = false;
    try {
      after = await _readState();
      confirmed = true;
    } catch (_) {
      confirmed = false;
    }
    if (confirmed && after == state) return;
    if (confirmed && after == before) {
      // 回读仍是写入前状态：确认未提交。
      if (failure is AgentHostException) throw failure;
      throw AgentStoreException(
        'failed to persist android runtime state during $operation'
        '${failure == null ? '' : ': $failure'}',
        cause: failure,
      );
    }
    throw RuntimeStateUnconfirmedException(
      'android runtime state after $operation could not be confirmed',
      cause: failure,
    );
  }

  Future<AndroidDshState?> _readState() async {
    try {
      final primary = await _tryReadStateFile(stateFile);
      if (primary != null) return primary;
      final backup = await _tryReadStateFile(backupFile);
      if (backup != null) return backup;
      final primaryType = await FileSystemEntity.type(
        stateFile,
        followLinks: false,
      );
      final backupType = await FileSystemEntity.type(
        backupFile,
        followLinks: false,
      );
      if (primaryType != FileSystemEntityType.notFound ||
          backupType != FileSystemEntityType.notFound) {
        throw AgentStoreException(
          'android runtime state is corrupt or unreadable',
        );
      }
      return null;
    } on AgentStoreException {
      rethrow;
    } catch (error) {
      throw AgentStoreException(
        'failed to read android runtime state: $error',
        cause: error,
      );
    }
  }

  Future<AndroidDshState?> _tryReadStateFile(String path) async {
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type != FileSystemEntityType.file) return null;
      final text = await File(path).readAsString();
      return _decodeState(jsonDecode(text));
    } catch (_) {
      return null;
    }
  }

  AndroidDshState? _decodeState(Object? raw) {
    if (raw is! Map) return null;
    final map = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String || !_stateKeys.contains(key)) return null;
      map[key] = entry.value;
    }
    final version = map['schemaVersion'];
    if (version is! int || version != schemaVersion) return null;
    final current = _decodePin(map['current']);
    if (current == null) return null;
    final rawPrevious = map['previous'];
    RuntimeRelease? previous;
    if (rawPrevious != null) {
      previous = _decodePin(rawPrevious);
      if (previous == null) return null;
      if (compareRuntimeVersions(
            previous.runtimeVersion,
            current.runtimeVersion,
          ) >=
          0) {
        return null;
      }
    }
    return AndroidDshState(current: current, previous: previous);
  }

  RuntimeRelease? _decodePin(Object? raw) {
    if (raw is! Map) return null;
    final map = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String || !_pinKeys.contains(key)) return null;
      map[key] = entry.value;
    }
    try {
      final release = RuntimeRelease.fromJson(map);
      return isAndroidDshRelease(release) ? release : null;
    } catch (_) {
      return null;
    }
  }

  String _encodeState(AndroidDshState state) =>
      const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        'schemaVersion': schemaVersion,
        'current': state.current?.toJson(),
        'previous': state.previous?.toJson(),
      });

  Future<void> _prepareWrite({
    required String payload,
    required AndroidDshState? before,
    required bool mirrorBackup,
    required bool rotateBackup,
    required File tempPrimary,
    required File tempBackup,
  }) async {
    final primaryType = await FileSystemEntity.type(
      stateFile,
      followLinks: false,
    );
    if (primaryType != FileSystemEntityType.file &&
        primaryType != FileSystemEntityType.notFound) {
      throw AgentStoreException(
        'android runtime state target is not a regular file',
      );
    }
    final backupType = await FileSystemEntity.type(
      backupFile,
      followLinks: false,
    );
    if (backupType != FileSystemEntityType.file &&
        backupType != FileSystemEntityType.notFound) {
      throw AgentStoreException(
        'android runtime state backup is not a regular file',
      );
    }
    await Directory(File(stateFile).parent.path).create(recursive: true);
    await _writeTemp(tempPrimary, payload);
    if (rotateBackup) {
      await _writeTemp(
        tempBackup,
        mirrorBackup ? payload : _encodeState(before!),
      );
    }
    onWritePhase?.call('prepared');
  }

  Future<void> _writeTemp(File temp, String payload) async {
    await temp.writeAsString(payload, flush: true);
    final written = await temp.readAsString();
    if (written != payload) {
      throw AgentStoreException(
        'android runtime state temp file verification failed',
      );
    }
  }

  Future<void> _swapFile(File temp, String target) async {
    final targetType = await FileSystemEntity.type(target, followLinks: false);
    if (targetType == FileSystemEntityType.notFound) {
      await temp.rename(target);
      return;
    }
    if (targetType != FileSystemEntityType.file) {
      throw FileSystemException('state target is not a regular file', target);
    }
    final displaced = '$target.${_tempSuffix()}.old';
    await File(target).rename(displaced);
    try {
      await temp.rename(target);
    } catch (_) {
      final current = await FileSystemEntity.type(target, followLinks: false);
      if (current == FileSystemEntityType.notFound) {
        await File(displaced).rename(target);
      }
      rethrow;
    }
    await _deleteQuietly(File(displaced));
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        await file.delete();
      }
    } catch (_) {
      // 清理失败不影响结果。
    }
  }

  String _tempSuffix() =>
      '${DateTime.now().microsecondsSinceEpoch}_${_tempCounter++}';
}
