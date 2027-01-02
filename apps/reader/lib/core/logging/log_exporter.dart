import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'log_event.dart';

/// 诊断包顶层允许出现的键（事件契约 §8，封闭集合）。
const Set<String> logExportTopLevelKeys = <String>{
  'schemaVersion',
  'generatedAt',
  'appVersion',
  'platform',
  'counts',
  'events',
};

/// 诊断包 `counts` 允许出现的五个整数键（事件契约 §8，封闭集合）。
const Set<String> logExportCountKeys = <String>{
  'events',
  'droppedQueue',
  'droppedPreBootstrap',
  'droppedInvalid',
  'files',
};

/// 本模块事件文件命名（`logs/` 根与 `logs/crash/`），与 `rolling_log_sink` 一致。
final RegExp _appFilePattern = RegExp(r'^app-\d{8}-\d{6}-\d{3}\.jsonl$');
final RegExp _crashFilePattern = RegExp(r'^crash-\d{8}-\d{6}-\d{3}\.jsonl$');

/// 白名单被突破的标记：合法 `schemaVersion = 1` 事件不可能包含（契约 §9.4）。
const String _forbiddenMarker = '***';

/// 读取现存事件文件数的回调（可注入；生产可传 `bootstrap.sink?.countEventFiles`）。
typedef LogEventFileCounter = Future<int> Function();

int _nonNegative(int value) => value < 0 ? 0 : value;

bool _fullMatch(RegExp pattern, String value) {
  final match = pattern.firstMatch(value);
  return match != null && match.end == value.length;
}

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  return index < 0 ? normalized : normalized.substring(index + 1);
}

String _pad(int value, int width) => value.toString().padLeft(width, '0');

/// 与事件 `timestamp` 相同的 UTC 毫秒格式（契约 §1/§8）。
String _formatTimestamp(DateTime utc) {
  return '${_pad(utc.year, 4)}-${_pad(utc.month, 2)}-${_pad(utc.day, 2)}'
      'T${_pad(utc.hour, 2)}:${_pad(utc.minute, 2)}:${_pad(utc.second, 2)}'
      '.${_pad(utc.millisecond, 3)}Z';
}

/// 诊断包 `counts`（五个整数，契约 §8）。
class LogExportCounts {
  const LogExportCounts({
    required this.events,
    required this.droppedQueue,
    required this.droppedPreBootstrap,
    required this.droppedInvalid,
    required this.files,
  });

  /// 诊断包内 `events` 条数。
  final int events;

  /// 队列满载舍弃条数（`sink.droppedQueue`）。
  final int droppedQueue;

  /// 首帧前有界缓存溢出舍弃条数（`bootstrap.droppedPreBootstrap`）。
  final int droppedPreBootstrap;

  /// 校验/拒写无效条数：`sink.droppedInvalid` + 导出前二次校验丢弃条数。
  final int droppedInvalid;

  /// 导出时刻本模块命名匹配的现存事件文件总数（普通 + 异常）。
  final int files;

  /// 仅含五个整数键的有序 Map。
  Map<String, int> toJson() => SplayTreeMap<String, int>.from(<String, int>{
    'events': events,
    'droppedQueue': droppedQueue,
    'droppedPreBootstrap': droppedPreBootstrap,
    'droppedInvalid': droppedInvalid,
    'files': files,
  });
}

/// 已构建的诊断包：单个 UTF-8 JSON（无 BOM），只含白名单内容。
///
/// 顶层只含 `schemaVersion`、`generatedAt`、`appVersion`（未知/非法时省略）、
/// `platform`、`counts`、`events`；不包含任何原始 `.jsonl` 文件、偏好文件、
/// 书源/Cookie/数据库内容。
class LogExportPackage {
  LogExportPackage({
    required this.generatedAt,
    required this.platform,
    required this.appVersion,
    required this.counts,
    required List<Map<String, Object>> events,
  }) : events = List<Map<String, Object>>.unmodifiable(
         events.map((event) => Map<String, Object>.unmodifiable(event)),
       );

  /// 导出时间（UTC，ISO-8601 毫秒格式）。
  final String generatedAt;

  /// 平台类别（六端 + 未知）。
  final LogPlatform platform;

  /// 应用版本号；未知或格式非法时为 null（诊断包中省略该键）。
  final String? appVersion;

  /// 丢弃统计。
  final LogExportCounts counts;

  /// 已通过二次白名单校验的事件对象（键按字典序、null 不写键）。
  final List<Map<String, Object>> events;

  /// 诊断包 JSON 对象（顶层键按字典序）。
  Map<String, Object> toJson() {
    final raw = <String, Object>{
      'schemaVersion': logSchemaVersion,
      'generatedAt': generatedAt,
      'platform': platform.wireName,
      'counts': counts.toJson(),
      'events': events,
    };
    if (appVersion != null) raw['appVersion'] = appVersion!;
    return SplayTreeMap<String, Object>.from(raw);
  }

  /// 诊断包 JSON 文本。
  String toText() => jsonEncode(toJson());

  /// 诊断包 UTF-8 字节（无 BOM）。
  Uint8List toBytes() => Uint8List.fromList(utf8.encode(toText()));
}

/// 诊断包导出器：从落盘事件文件重建白名单单 JSON（事件契约 §8、§9、§13）。
///
/// 导出前对每条待导出事件按同一白名单**重新解析并重建**（`LogEvent.fromJson`）：
/// - 损坏行、非对象行、未知/禁止键、不允许字段、非法枚举/格式、旧
///   `schemaVersion` 一律整条丢弃并计入导出统计 `droppedInvalid`；
/// - 不做“忽略未知键后接受”的宽容读取；
/// - 诊断包只包含白名单事件与统计元信息，不打包原 `.jsonl`、`preferences.json`
///   或任何数据库内容。
///
/// `counts` 口径：
/// - `droppedQueue` ← 入参 `sinkDroppedQueue`（`sink.droppedQueue`）；
/// - `droppedPreBootstrap` ← 入参 `preBootstrapDropped`
///   （`bootstrap.droppedPreBootstrap`）；
/// - `droppedInvalid` ← 入参 `sinkDroppedInvalid`（`sink.droppedInvalid`）+ 本次
///   导出前二次校验丢弃条数；
/// - `files` ← 入参 `countEventFiles` 回调的返回值（生产传
///   `bootstrap.sink?.countEventFiles`），未提供时按契约 §8 的命名规则扫描
///   [logDirectory] 根与 [crashDirectory] 计算（仅普通文件，不跟随符号链接）。
///
/// 调用方应在导出前 `flush` 落盘器，使已入队事件可见；本类只读文件、不修改
/// 任何日志或配置。
class LogExporter {
  LogExporter({
    required this.logDirectory,
    required this.crashDirectory,
    required this.platform,
    this.appVersion,
    DateTime Function()? clock,
    this.sinkDroppedQueue = 0,
    this.sinkDroppedInvalid = 0,
    this.preBootstrapDropped = 0,
    this.countEventFiles,
  }) : _clock = clock ?? DateTime.now;

  /// 普通日志目录（`<supportDir>/logs`）。
  final Directory logDirectory;

  /// 异常日志目录（`<supportDir>/logs/crash`）。
  final Directory crashDirectory;

  /// 平台类别（写入诊断包顶层 `platform`）。
  final LogPlatform platform;

  /// 应用版本号（格式非法或为 null 时诊断包省略该键）。
  final String? appVersion;

  /// 队列满载舍弃条数（`sink.droppedQueue`）。
  final int sinkDroppedQueue;

  /// 校验/拒写无效条数（`sink.droppedInvalid`）。
  final int sinkDroppedInvalid;

  /// 首帧前早期缓存溢出舍弃条数（`bootstrap.droppedPreBootstrap`）。
  final int preBootstrapDropped;

  final DateTime Function() _clock;

  /// 可选的现存事件文件数回调（生产传 `bootstrap.sink?.countEventFiles`）；
  /// 为 null 时按契约 §8 的命名规则扫描两个目录计算。
  final LogEventFileCounter? countEventFiles;

  /// 读取现存事件文件并导出诊断包；从不抛出（读取失败按空/跳过处理）。
  Future<LogExportPackage> export() async {
    final lines = <String>[];
    var scannedFiles = 0;
    scannedFiles += await _collectLines(logDirectory, _appFilePattern, lines);
    scannedFiles += await _collectLines(
      crashDirectory,
      _crashFilePattern,
      lines,
    );
    var files = scannedFiles;
    final counter = countEventFiles;
    if (counter != null) {
      try {
        files = _nonNegative(await counter());
      } on Object {
        files = scannedFiles;
      }
    }
    return buildFromRawEvents(lines, files: files);
  }

  /// 由原始待导出记录构建诊断包（导出前二次白名单校验的唯一入口）。
  ///
  /// [rawEvents] 每项可以是：
  /// - [LogEvent]：经 `toJson()` 后重新走 `fromJson` 校验；
  /// - `String`：一行 JSON 文本（文件行或注入的原始行）；
  /// - `Map`：已解码的 JSON 对象（模拟绕过写入直接注入的事件）；
  /// 其它类型或解析失败一律计入 `droppedInvalid`。
  ///
  /// 空白字符串行（文件尾换行等）直接跳过、不计无效。[files] 为
  /// `counts.files` 的取值。
  LogExportPackage buildFromRawEvents(
    Iterable<Object?> rawEvents, {
    required int files,
  }) {
    final events = <Map<String, Object>>[];
    var droppedAtExport = 0;
    for (final raw in rawEvents) {
      final event = _rebuildEvent(raw);
      if (event == null) {
        droppedAtExport++;
        continue;
      }
      try {
        final line = event.toJsonLine();
        if (line.contains(_forbiddenMarker)) {
          droppedAtExport++;
          continue;
        }
        events.add(event.toJson());
      } on Object {
        droppedAtExport++;
      }
    }
    final now = _clock().toUtc();
    final safeNow = now.year < 0 || now.year > 9999 ? DateTime.utc(1970) : now;
    final version = appVersion;
    return LogExportPackage(
      generatedAt: _formatTimestamp(safeNow),
      platform: platform,
      appVersion: version != null && isValidLogAppVersion(version)
          ? version
          : null,
      counts: LogExportCounts(
        events: events.length,
        droppedQueue: _nonNegative(sinkDroppedQueue),
        droppedPreBootstrap: _nonNegative(preBootstrapDropped),
        droppedInvalid: _nonNegative(sinkDroppedInvalid) + droppedAtExport,
        files: _nonNegative(files),
      ),
      events: events,
    );
  }

  LogEvent? _rebuildEvent(Object? raw) {
    try {
      if (raw is LogEvent) {
        return LogEvent.fromJson(raw.toJson());
      }
      if (raw is String) {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) return null;
        return _fromDecodedMap(decoded);
      }
      if (raw is Map) return _fromDecodedMap(raw);
      return null;
    } on Object {
      return null;
    }
  }

  LogEvent? _fromDecodedMap(Map<dynamic, dynamic> map) {
    final typed = <String, Object?>{};
    for (final entry in map.entries) {
      final key = entry.key;
      if (key is! String) return null;
      typed[key] = entry.value;
    }
    try {
      return LogEvent.fromJson(typed);
    } on Object {
      return null;
    }
  }

  /// 读取一个目录下本模块命名匹配的普通文件行（按文件名排序），返回匹配文件数。
  Future<int> _collectLines(
    Directory directory,
    RegExp pattern,
    List<String> out,
  ) async {
    var count = 0;
    try {
      final dirType = await FileSystemEntity.type(
        directory.path,
        followLinks: false,
      );
      if (dirType != FileSystemEntityType.directory) return 0;
      final entries = await directory.list(followLinks: false).toList();
      entries.sort((a, b) => _basename(a.path).compareTo(_basename(b.path)));
      for (final entity in entries) {
        final name = _basename(entity.path);
        if (!_fullMatch(pattern, name)) continue;
        final entityType = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (entityType != FileSystemEntityType.file) continue;
        count++;
        try {
          final bytes = await File(entity.path).readAsBytes();
          final text = utf8.decode(bytes, allowMalformed: true);
          for (final line in text.split('\n')) {
            if (line.trim().isEmpty) continue;
            out.add(line);
          }
        } on Object {
          // 读取失败：跳过该文件内容（文件计数仍按现存匹配文件计入）。
        }
      }
    } on Object {
      // 目录不可读：忽略。
    }
    return count;
  }
}
