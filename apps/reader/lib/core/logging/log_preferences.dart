import 'dart:io';

import '../persistence/atomic_json_store.dart';
import 'rolling_log_sink.dart';

/// 本地诊断记录的授权偏好（默认 OFF，含异常落盘共用授权）。
///
/// 持久化到 `<supportDir>/logs/preferences.json`，经 [AtomicJsonStore] 原子读写；
/// 文件仅含 `{"schemaVersion":1,"diagnosticsEnabled":false|true}`。授权只有一份：
/// 普通事件与异常（crash）日志共用 [recording] 的开关状态，不存在独立的异常开关。
///
/// - 默认 OFF；配置缺失、非法 JSON、顶层非对象、未知 `schemaVersion` 或
///   `diagnosticsEnabled` 非布尔时一律按 OFF 处理，不抛异常，也不改写原文件
///   （不会自动把损坏文件覆盖为 ON）；
/// - [setRecording] 先原子持久化成功才更新内存状态；写失败返回 `false`，状态不变；
/// - 关闭（写入 `false`）只停止新增，不删除、不改写任何已有事件文件。
///
/// 应用支持目录由调用方注入（生产传 `getApplicationSupportDirectory()`，单测传
/// 临时目录），本类不依赖 path_provider。
class LogPreferences {
  LogPreferences({required Directory supportDir, AtomicStoreHooks? hooks})
    : _supportDir = supportDir,
      _store = AtomicJsonStore(_preferencesPath(supportDir), hooks: hooks);

  /// 偏好文件格式版本（当前仅支持 1）。
  static const int schemaVersion = 1;

  /// 偏好文件所在子目录名（相对应用支持目录）。
  static const String directoryName = 'logs';

  /// 偏好文件名。
  static const String fileName = 'preferences.json';

  /// 授权字段名；普通事件与异常落盘共用。
  static const String diagnosticsEnabledKey = 'diagnosticsEnabled';

  final AtomicJsonStore _store;
  final Directory _supportDir;

  bool _recording = false;

  /// 当前生效的本地诊断记录授权（默认 OFF，含异常落盘）。
  bool get recording => _recording;

  /// 偏好主文件路径：`<supportDir>/logs/preferences.json`。
  String get preferencesPath => _store.path;

  /// 备份文件路径（`<preferencesPath>.bak`，由 [AtomicJsonStore] 维护）。
  String get backupPath => _store.backupPath;

  /// 从磁盘加载授权并更新内存状态，返回加载后生效的授权值。
  ///
  /// 缺失/损坏/未知 `schemaVersion`/字段类型不符一律按 OFF，不抛异常，也不改写
  /// 磁盘上的偏好文件。主文件损坏（非法 JSON、顶层非对象等）时沿用
  /// [AtomicJsonStore] 的既有行为：存在有效 `.bak` 备份则从备份恢复，否则按 OFF。
  /// 未知整数 `schemaVersion` 视为「可识别但不可用」，直接按 OFF，不回退备份。
  Future<bool> load() async {
    try {
      // 与落盘器共用同一路径校验：`logs` 是链接/越界/不可用时按 OFF，不读外部。
      if (await _safeLogDirectory() == null) {
        _recording = false;
        return false;
      }
      final stored = await _store.read(isValid: _isUsableEnvelope);
      _recording = _decode(stored.value);
    } catch (_) {
      // 包括主备均损坏（AtomicStoreCorruptException）与意外 IO 失败：一律按 OFF。
      _recording = false;
    }
    return _recording;
  }

  /// 设置本地诊断记录授权（含异常落盘共用），返回是否成功持久化并生效。
  ///
  /// 先经 [AtomicJsonStore] 原子写入 `<supportDir>/logs/preferences.json`，只有
  /// 持久化成功后才更新 [recording] 并返回 `true`；写失败返回 `false`，[recording]
  /// 保持原值（不出现「界面显示已开启但重启后丢失」或相反的状态）。重复调用同一
  /// 值结果一致（幂等）。关闭只写偏好为 `false`，不触碰任何已有事件文件。
  Future<bool> setRecording(bool enabled) async {
    try {
      final safeLogDirectory = await _safeLogDirectory();
      if (safeLogDirectory == null) return false;
      // 只在已校验（support 内、逐级无链接）的目录上创建；不跟随父级链接。
      await Directory(safeLogDirectory).create(recursive: true);
      await _store.write(<String, Object?>{
        'schemaVersion': schemaVersion,
        diagnosticsEnabledKey: enabled,
      }, isValid: _isWritableEnvelope);
    } catch (_) {
      return false;
    }
    _recording = enabled;
    return true;
  }

  /// 读取校验：当前 schema 必须带布尔 `diagnosticsEnabled`；未知整数 schema 视为
  /// 「可识别但不可用」（留给 [load] 按 OFF，不回退备份）；其余视为损坏以触发
  /// `.bak` 备份回退。
  static bool _isUsableEnvelope(Map<String, Object?> value) {
    final rawVersion = value['schemaVersion'];
    if (rawVersion is! int) return false;
    if (rawVersion != schemaVersion) return true;
    return value[diagnosticsEnabledKey] is bool;
  }

  /// 写入轮转校验：只有当前 schema 且字段合法的旧主文件才轮转为备份。
  static bool _isWritableEnvelope(Map<String, Object?> value) =>
      value['schemaVersion'] is int &&
      value['schemaVersion'] == schemaVersion &&
      value[diagnosticsEnabledKey] is bool;

  /// 把读取到的偏好对象解码为授权值；任何不符合当前格式的内容按 OFF。
  static bool _decode(Map<String, Object?> value) {
    if (value.isEmpty) return false;
    final rawVersion = value['schemaVersion'];
    if (rawVersion is! int || rawVersion != schemaVersion) return false;
    final enabled = value[diagnosticsEnabledKey];
    return enabled is bool && enabled;
  }

  static String _preferencesPath(Directory supportDir) {
    return '${_logsDirectoryPath(supportDir)}${Platform.pathSeparator}$fileName';
  }

  /// `<supportDir>/logs` 的词法路径；写操作经 [LogStoragePathGuard] 校验后使用。
  static String _logsDirectoryPath(Directory supportDir) {
    final separator = Platform.pathSeparator;
    final base = supportDir.path;
    final endsWithSeparator =
        base.endsWith(separator) || base.endsWith('/') || base.endsWith('\\');
    final prefix = endsWithSeparator ? base : '$base$separator';
    return '$prefix$directoryName';
  }

  /// 偏好读写前校验并返回 `logs` 的安全路径；`logs` 的任一路径分量是链接/
  /// junction、越出 support 或不是目录，或 `preferences.json`（含 `.bak`）本身
  /// 是符号链接时返回 null（按不可用/OFF 处理）。
  Future<String?> _safeLogDirectory() async {
    final safeLogDirectory = await LogStoragePathGuard.resolveDirectory(
      _supportDir,
      _logsDirectoryPath(_supportDir),
    );
    if (safeLogDirectory == null) return null;
    for (final path in <String>[preferencesPath, backupPath]) {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.link) return null;
    }
    return safeLogDirectory;
  }
}
