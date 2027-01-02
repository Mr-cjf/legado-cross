/// 应用更新状态持久化：`<supportDir>/app_updates/state.json`。
///
/// 存储格式（顶层 JSON 对象，由 [AtomicJsonStore] 原子落盘，schemaVersion=1）：
/// ```json
/// {
///   "schemaVersion": 1,
///   "platform": "android",
///   "version": "1.2.3",
///   "build": 45,
///   "tag": "v1.2.3+45",
///   "assetName": "legado-cross-android.apk",
///   "assetSize": 4096,
///   "assetSha256": "<64 位小写十六进制>",
///   "receivedBytes": 1024,
///   "phase": "downloading",
///   "operation": "download",
///   "userDownloadAuthorized": true,
///   "retryCount": 1,
///   "nextRetryAt": 1798804802000,
///   "lastCheckedAt": 1798804740000,
///   "lastPromptedTag": "v1.2.3+45",
///   "errorCode": "network",
///   "highlights": ["亮点一", "亮点二"],
///   "updates": ["更新内容一"],
///   "fixes": ["修复一"]
/// }
/// ```
/// `highlights` / `updates` / `fixes` 为目标发行版的更新说明（旧状态文件缺失时
/// 默认空数组）；时间字段（`nextRetryAt`、`lastCheckedAt`）以 Unix 毫秒整数保存
/// 并解码为 UTC，避免时区与格式歧义。
///
/// 断点续传所需的 ETag、`.part` 分片路径与分片元数据由下载器在
/// `<partPath>.json` 元数据中按资产身份维护（见 `app_update_downloader.dart`），
/// 不写入本状态文件：管理器拿不到下载器内部 ETag，状态文件里保存这些字段只会
/// 恒为 `null`，无法用于 `If-Range`。
///
/// 读取语义（[AppUpdateStore.load]）：
/// - 主备均缺失 → `state == null`，`corrupt == false`，`isUnsupportedSchema == false`；
/// - 主文件损坏（不可解析/字段类型非法/缺 schemaVersion）→ 回退 `.bak`，成功时
///   `recoveredFromBackup == true`；
/// - 主备均损坏（或主文件损坏且无有效备份）→ 返回 `corrupt == true`，不抛异常；
/// - 顶层 `schemaVersion` 为未知整数（非 1）→ 返回 `state == null` 且
///   `unsupportedSchemaVersion == 该值`，不覆盖、不破坏、不回退到旧备份。
///
/// 写入语义：
/// - [AppUpdateStore.save] 在发现当前有效状态为未知 schema 时抛出
///   [UnsupportedSchemaVersionException]，不触碰文件（保护新版本写入的数据）；
/// - [AppUpdateStore.clear] 同样在未知 schema 时拒绝删除；
/// - 损坏文件不阻止 `save()`/`clear()`（覆盖/清理损坏数据，保留有效备份）。
library;

import 'dart:io';

import '../../core/persistence/atomic_json_store.dart';
import 'app_update_retry.dart';

const Object _unset = Object();

/// 应用更新流程的持久化状态（不可变）。
///
/// 所有字段均为可选或有安全默认，缺失字段按默认值解码；未知 JSON 字段忽略；
/// 字段类型不符（或数值越界）时 [AppUpdatePersistedState.fromJson] 抛出
/// [FormatException]。
class AppUpdatePersistedState {
  const AppUpdatePersistedState({
    this.platform,
    this.version,
    this.build,
    this.tag,
    this.assetName,
    this.assetSize,
    this.assetSha256,
    this.receivedBytes = 0,
    this.phase,
    this.operation,
    this.userDownloadAuthorized = false,
    this.retryCount = 0,
    this.nextRetryAt,
    this.lastCheckedAt,
    this.lastPromptedTag,
    this.errorCode,
    this.highlights = const <String>[],
    this.updates = const <String>[],
    this.fixes = const <String>[],
  }) : assert(retryCount >= 0 && retryCount <= AppUpdateRetryState.maxRetries),
       assert(receivedBytes >= 0);

  /// 平台标识（如 `android` / `windows`）。
  final String? platform;

  /// 目标版本三段号（`MAJOR.MINOR.PATCH`）。
  final String? version;

  /// 目标构建号。
  final int? build;

  /// 目标发行版 GitHub release tag。
  final String? tag;

  /// 目标安装包资产名。
  final String? assetName;

  /// 目标安装包字节数。
  final int? assetSize;

  /// 目标安装包 SHA-256（64 位小写十六进制）。
  final String? assetSha256;

  /// 已接收字节数（断点续传进度），默认 0。
  final int receivedBytes;

  /// 当前阶段标识（如 `idle` / `downloading` / `verifying` / `installing`）。
  final String? phase;

  /// 当前操作标识（如 `check` / `download` / `install`）。
  final String? operation;

  /// 用户是否已明确授权下载（未授权不得自动下载）。
  final bool userDownloadAuthorized;

  /// 已消耗的自动重试次数（0..3）。
  final int retryCount;

  /// 下一次自动重试时间（UTC）；`null` 表示无等待。
  final DateTime? nextRetryAt;

  /// 最近一次检查更新的时间（UTC）。
  final DateTime? lastCheckedAt;

  /// 最近一次已主动提示过新版本的 tag（同一版本只主动提示一次）。
  final String? lastPromptedTag;

  /// 最近一次失败的错误码（不含路径或密钥）。
  final String? errorCode;

  /// 目标发行版的亮点列表（缺失时为空）。
  final List<String> highlights;

  /// 目标发行版的更新内容列表（缺失时为空）。
  final List<String> updates;

  /// 目标发行版的修复列表（缺失时为空）。
  final List<String> fixes;

  /// 与持久化字段互通的纯重试状态视图。
  AppUpdateRetryState get retryState =>
      AppUpdateRetryState(retryCount: retryCount, nextRetryAt: nextRetryAt);

  /// 用重试状态覆盖 [retryCount] / [nextRetryAt]，其余字段不变。
  AppUpdatePersistedState withRetry(AppUpdateRetryState retry) =>
      copyWith(retryCount: retry.retryCount, nextRetryAt: retry.nextRetryAt);

  /// 复制并覆盖指定字段。
  ///
  /// 可空字段传 `null` 表示清空，省略表示保持原值；非可空字段传 `null`
  /// 表示保持原值。
  AppUpdatePersistedState copyWith({
    Object? platform = _unset,
    Object? version = _unset,
    Object? build = _unset,
    Object? tag = _unset,
    Object? assetName = _unset,
    Object? assetSize = _unset,
    Object? assetSha256 = _unset,
    int? receivedBytes,
    Object? phase = _unset,
    Object? operation = _unset,
    bool? userDownloadAuthorized,
    int? retryCount,
    Object? nextRetryAt = _unset,
    Object? lastCheckedAt = _unset,
    Object? lastPromptedTag = _unset,
    Object? errorCode = _unset,
    List<String>? highlights,
    List<String>? updates,
    List<String>? fixes,
  }) => AppUpdatePersistedState(
    platform: identical(platform, _unset) ? this.platform : platform as String?,
    version: identical(version, _unset) ? this.version : version as String?,
    build: identical(build, _unset) ? this.build : build as int?,
    tag: identical(tag, _unset) ? this.tag : tag as String?,
    assetName: identical(assetName, _unset)
        ? this.assetName
        : assetName as String?,
    assetSize: identical(assetSize, _unset)
        ? this.assetSize
        : assetSize as int?,
    assetSha256: identical(assetSha256, _unset)
        ? this.assetSha256
        : assetSha256 as String?,
    receivedBytes: receivedBytes ?? this.receivedBytes,
    phase: identical(phase, _unset) ? this.phase : phase as String?,
    operation: identical(operation, _unset)
        ? this.operation
        : operation as String?,
    userDownloadAuthorized:
        userDownloadAuthorized ?? this.userDownloadAuthorized,
    retryCount: retryCount ?? this.retryCount,
    nextRetryAt: identical(nextRetryAt, _unset)
        ? this.nextRetryAt
        : nextRetryAt as DateTime?,
    lastCheckedAt: identical(lastCheckedAt, _unset)
        ? this.lastCheckedAt
        : lastCheckedAt as DateTime?,
    lastPromptedTag: identical(lastPromptedTag, _unset)
        ? this.lastPromptedTag
        : lastPromptedTag as String?,
    errorCode: identical(errorCode, _unset)
        ? this.errorCode
        : errorCode as String?,
    highlights: highlights ?? this.highlights,
    updates: updates ?? this.updates,
    fixes: fixes ?? this.fixes,
  );

  /// 序列化为 JSON 字段（不含顶层 `schemaVersion`，由 [AppUpdateStore] 封装）。
  Map<String, Object?> toJson() => <String, Object?>{
    'platform': platform,
    'version': version,
    'build': build,
    'tag': tag,
    'assetName': assetName,
    'assetSize': assetSize,
    'assetSha256': assetSha256,
    'receivedBytes': receivedBytes,
    'phase': phase,
    'operation': operation,
    'userDownloadAuthorized': userDownloadAuthorized,
    'retryCount': retryCount,
    'nextRetryAt': nextRetryAt?.millisecondsSinceEpoch,
    'lastCheckedAt': lastCheckedAt?.millisecondsSinceEpoch,
    'lastPromptedTag': lastPromptedTag,
    'errorCode': errorCode,
    'highlights': highlights,
    'updates': updates,
    'fixes': fixes,
  };

  /// 从 JSON 字段反序列化（忽略未知字段，包括顶层 `schemaVersion`）。
  ///
  /// 缺失或 `null` 的字段使用安全默认：可空字段为 `null`，`receivedBytes = 0`、
  /// `userDownloadAuthorized = false`、`retryCount = 0`，`highlights` / `updates` /
  /// `fixes` 为空数组。
  /// 字段类型不符或数值越界（`receivedBytes < 0`、`build < 0`、
  /// `assetSize <= 0`、`retryCount` 不在 0..3、说明字段不是字符串数组）时抛出
  /// [FormatException]。
  factory AppUpdatePersistedState.fromJson(Map<String, Object?> json) {
    final retry = AppUpdateRetryState.fromJson(json);
    final receivedBytes = _readInt(json, 'receivedBytes') ?? 0;
    if (receivedBytes < 0) {
      throw FormatException('字段 receivedBytes 不能为负数，实际为 $receivedBytes');
    }
    final build = _readInt(json, 'build');
    if (build != null && build < 0) {
      throw FormatException('字段 build 不能为负数，实际为 $build');
    }
    final assetSize = _readInt(json, 'assetSize');
    if (assetSize != null && assetSize <= 0) {
      throw FormatException('字段 assetSize 必须为正整数，实际为 $assetSize');
    }
    return AppUpdatePersistedState(
      platform: _readString(json, 'platform'),
      version: _readString(json, 'version'),
      build: build,
      tag: _readString(json, 'tag'),
      assetName: _readString(json, 'assetName'),
      assetSize: assetSize,
      assetSha256: _readString(json, 'assetSha256'),
      receivedBytes: receivedBytes,
      phase: _readString(json, 'phase'),
      operation: _readString(json, 'operation'),
      userDownloadAuthorized: _readBool(
        json,
        'userDownloadAuthorized',
        fallback: false,
      ),
      retryCount: retry.retryCount,
      nextRetryAt: retry.nextRetryAt,
      lastCheckedAt: _readTimestamp(json, 'lastCheckedAt'),
      lastPromptedTag: _readString(json, 'lastPromptedTag'),
      errorCode: _readString(json, 'errorCode'),
      highlights: _readStringList(json, 'highlights'),
      updates: _readStringList(json, 'updates'),
      fixes: _readStringList(json, 'fixes'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppUpdatePersistedState &&
      other.platform == platform &&
      other.version == version &&
      other.build == build &&
      other.tag == tag &&
      other.assetName == assetName &&
      other.assetSize == assetSize &&
      other.assetSha256 == assetSha256 &&
      other.receivedBytes == receivedBytes &&
      other.phase == phase &&
      other.operation == operation &&
      other.userDownloadAuthorized == userDownloadAuthorized &&
      other.retryCount == retryCount &&
      other.nextRetryAt?.millisecondsSinceEpoch ==
          nextRetryAt?.millisecondsSinceEpoch &&
      other.lastCheckedAt?.millisecondsSinceEpoch ==
          lastCheckedAt?.millisecondsSinceEpoch &&
      other.lastPromptedTag == lastPromptedTag &&
      other.errorCode == errorCode &&
      _sameStringList(other.highlights, highlights) &&
      _sameStringList(other.updates, updates) &&
      _sameStringList(other.fixes, fixes);

  @override
  int get hashCode => Object.hashAll(<Object?>[
    platform,
    version,
    build,
    tag,
    assetName,
    assetSize,
    assetSha256,
    receivedBytes,
    phase,
    operation,
    userDownloadAuthorized,
    retryCount,
    nextRetryAt?.millisecondsSinceEpoch,
    lastCheckedAt?.millisecondsSinceEpoch,
    lastPromptedTag,
    errorCode,
    Object.hashAll(highlights),
    Object.hashAll(updates),
    Object.hashAll(fixes),
  ]);

  @override
  String toString() =>
      'AppUpdatePersistedState(platform: $platform, version: $version, '
      'build: $build, tag: $tag, phase: $phase, operation: $operation, '
      'receivedBytes: $receivedBytes, retryCount: $retryCount, '
      'nextRetryAt: $nextRetryAt, errorCode: $errorCode, '
      'highlights: $highlights, updates: $updates, fixes: $fixes)';
}

/// [AppUpdateStore.load] 的结果。
class AppUpdateLoadResult {
  const AppUpdateLoadResult({
    this.state,
    this.recoveredFromBackup = false,
    this.unsupportedSchemaVersion,
    this.corrupt = false,
  }) : assert(!(corrupt && unsupportedSchemaVersion != null));

  /// 主备均未写入（从未保存过）。
  const AppUpdateLoadResult.empty() : this();

  /// 主备均损坏或主文件损坏且无有效备份。
  const AppUpdateLoadResult.corrupt({this.recoveredFromBackup = false})
    : state = null,
      unsupportedSchemaVersion = null,
      corrupt = true;

  /// 解析出的状态；未加载成功（缺失/损坏/未知 schema）时为 `null`。
  final AppUpdatePersistedState? state;

  /// 是否从 `.bak` 备份恢复（主文件缺失或损坏时）。
  final bool recoveredFromBackup;

  /// 顶层 `schemaVersion` 为未知整数时记录该值；否则为 `null`。
  final int? unsupportedSchemaVersion;

  /// 状态文件损坏（主备均不可用或字段非法）时为 `true`。
  final bool corrupt;

  /// 是否成功加载到状态。
  bool get hasState => state != null;

  /// 是否遇到未知 schema（数据未被覆盖或破坏）。
  bool get isUnsupportedSchema => unsupportedSchemaVersion != null;

  @override
  String toString() =>
      'AppUpdateLoadResult(hasState: $hasState, recoveredFromBackup: '
      '$recoveredFromBackup, unsupportedSchemaVersion: '
      '$unsupportedSchemaVersion, corrupt: $corrupt)';
}

/// 应用更新状态文件存储。
///
/// 路径为 `<supportDir>/app_updates/state.json`，备份为同目录
/// `state.json.bak`（由 [AtomicJsonStore] 维护）。所有读写走 [AtomicJsonStore]
/// 的串行队列，同一实例并发调用安全。
class AppUpdateStore {
  AppUpdateStore({required Directory supportDir, AtomicStoreHooks? hooks})
    : this._(AtomicJsonStore(_statePath(supportDir), hooks: hooks));

  /// 直接注入已构造的 [AtomicJsonStore]（测试或自定义路径用）。
  AppUpdateStore.fromStore(AtomicJsonStore store) : this._(store);

  AppUpdateStore._(this._store);

  /// 当前存储格式版本。
  static const int schemaVersion = 1;

  /// 状态文件所在子目录名。
  static const String directoryName = 'app_updates';

  /// 状态文件名。
  static const String fileName = 'state.json';

  final AtomicJsonStore _store;

  /// 主状态文件路径。
  String get statePath => _store.path;

  /// 备份文件路径（`$statePath.bak`）。
  String get backupPath => _store.backupPath;

  static String _statePath(Directory supportDir) {
    final separator = Platform.pathSeparator;
    final base = supportDir.path;
    final endsWithSeparator =
        base.endsWith(separator) || base.endsWith('/') || base.endsWith('\\');
    final prefix = endsWithSeparator ? base : '$base$separator';
    return '$prefix$directoryName$separator$fileName';
  }

  /// 读取状态，按主文件 → `.bak` 备份恢复；语义见库文档。
  ///
  /// 不抛 IO/格式异常：主备均损坏返回 [AppUpdateLoadResult.corrupt]；未知
  /// schema 返回 `unsupportedSchemaVersion` 标记且不改动任何文件。
  Future<AppUpdateLoadResult> load() async {
    final StoredJson stored;
    try {
      stored = await _store.read(isValid: _isUsableEnvelope);
    } on AtomicStoreCorruptException {
      return const AppUpdateLoadResult.corrupt();
    }
    if (stored.value.isEmpty) {
      return const AppUpdateLoadResult.empty();
    }
    final version = stored.schemaVersion;
    if (version == null) {
      // _isUsableEnvelope 已拒绝无 schemaVersion 的内容；防御性兜底。
      return AppUpdateLoadResult.corrupt(
        recoveredFromBackup: stored.recoveredFromBackup,
      );
    }
    if (version != schemaVersion) {
      return AppUpdateLoadResult(
        recoveredFromBackup: stored.recoveredFromBackup,
        unsupportedSchemaVersion: version,
      );
    }
    try {
      final state = AppUpdatePersistedState.fromJson(stored.value);
      return AppUpdateLoadResult(
        state: state,
        recoveredFromBackup: stored.recoveredFromBackup,
      );
    } on FormatException {
      return AppUpdateLoadResult.corrupt(
        recoveredFromBackup: stored.recoveredFromBackup,
      );
    }
  }

  /// 原子保存状态（写入前把有效旧主文件轮转为 `.bak`）。
  ///
  /// 若当前有效状态为未知 schema（非 1），抛出
  /// [UnsupportedSchemaVersionException] 且不修改文件。
  Future<void> save(AppUpdatePersistedState state) async {
    await _ensureWritableSchema();
    await _store.write(<String, Object?>{
      'schemaVersion': schemaVersion,
      ...state.toJson(),
    }, isValid: _isWritableEnvelope);
  }

  /// 清除状态：删除主文件与 `.bak` 备份。
  ///
  /// 若当前有效状态为未知 schema（非 1），抛出
  /// [UnsupportedSchemaVersionException] 且不删除文件；文件本就不存在时为空操作。
  Future<void> clear() async {
    await _ensureWritableSchema();
    for (final path in <String>[statePath, backupPath]) {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  /// 写入前检查：当前有效状态若是未知 schema 则拒绝覆盖/删除。
  Future<void> _ensureWritableSchema() async {
    final StoredJson stored;
    try {
      stored = await _store.read(isValid: _isUsableEnvelope);
    } on AtomicStoreCorruptException {
      return; // 主备均损坏：允许写入/清理覆盖损坏数据。
    }
    final found = stored.schemaVersion;
    if (stored.value.isNotEmpty && found != null && found != schemaVersion) {
      throw UnsupportedSchemaVersionException(
        found: found,
        supported: schemaVersion,
        path: statePath,
      );
    }
  }

  /// 读取校验：未知整数 schema 视为「可用」（保留给上层识别，绝不回退或覆盖）；
  /// 当前 schema 要求字段可完整解码；其余（缺 schemaVersion、字段损坏）视为
  /// 损坏以触发 `.bak` 回退。
  bool _isUsableEnvelope(Map<String, Object?> value) {
    final raw = value['schemaVersion'];
    if (raw is! int) return false;
    if (raw != schemaVersion) return true;
    try {
      AppUpdatePersistedState.fromJson(value);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// 写入轮转校验：只把当前 schema 且可解码的主文件轮转为备份。
  bool _isWritableEnvelope(Map<String, Object?> value) =>
      value['schemaVersion'] == schemaVersion && _isUsableEnvelope(value);
}

String? _readString(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is String) return raw;
  throw FormatException('字段 $key 必须是字符串，实际为 ${raw.runtimeType}');
}

int? _readInt(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is int) return raw;
  throw FormatException('字段 $key 必须是整数，实际为 ${raw.runtimeType}');
}

bool _readBool(
  Map<String, Object?> json,
  String key, {
  required bool fallback,
}) {
  final raw = json[key];
  if (raw == null) return fallback;
  if (raw is bool) return raw;
  throw FormatException('字段 $key 必须是布尔值，实际为 ${raw.runtimeType}');
}

DateTime? _readTimestamp(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true);
  throw FormatException('字段 $key 必须是 Unix 毫秒整数或 null，实际为 ${raw.runtimeType}');
}

List<String> _readStringList(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return const <String>[];
  if (raw is! List) {
    throw FormatException('字段 $key 必须是字符串数组，实际为 ${raw.runtimeType}');
  }
  final result = <String>[];
  for (final item in raw) {
    if (item is! String) {
      throw FormatException('字段 $key 的元素必须是字符串，实际为 ${item.runtimeType}');
    }
    result.add(item);
  }
  return List<String>.unmodifiable(result);
}

bool _sameStringList(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
