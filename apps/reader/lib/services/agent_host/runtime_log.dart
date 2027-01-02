import 'dart:async';
import 'dart:convert';

/// 运行时日志来源。
enum RuntimeLogSource {
  /// 子进程标准输出。
  stdout,

  /// 子进程标准错误。
  stderr,
}

/// 一条已脱敏的 DSH 运行时日志。
final class RuntimeLogEntry {
  const RuntimeLogEntry({
    required this.at,
    required this.source,
    required this.text,
  });

  /// 记录时间（宿主本地时间）。
  final DateTime at;

  /// 来源（stdout / stderr）。
  final RuntimeLogSource source;

  /// 已脱敏、单行有界的日志文本。
  final String text;

  @override
  String toString() => '[${source.name}] $text';
}

/// 只读运行时日志提供方契约。
///
/// 独立于冻结的 `AgentHost` 接口：Web / Embedded 宿主实现它，控制器经
/// `is RuntimeLogProvider` 识别并订阅日志变更。
abstract interface class RuntimeLogProvider {
  /// 当前保留的运行时日志（时间升序，不可修改）。
  List<RuntimeLogEntry> get runtimeLogs;

  /// 新增日志条目的广播流（不重放历史）。
  Stream<RuntimeLogEntry> get runtimeLogEntries;
}

/// 有界环形运行时日志缓冲：条数上限 + UTF-8 文本总字节上限，超限时从最旧
/// 条目开始淘汰（保留最新尾部）。
final class RuntimeLogBuffer {
  RuntimeLogBuffer({
    this.maxEntries = defaultMaxEntries,
    this.maxBytes = defaultMaxBytes,
  }) : assert(maxEntries > 0),
       assert(maxBytes > 0);

  /// 默认保留条数上限。
  static const int defaultMaxEntries = 300;

  /// 默认保留 UTF-8 文本总字节上限（64 KiB）。
  static const int defaultMaxBytes = 64 * 1024;

  final int maxEntries;
  final int maxBytes;

  final List<RuntimeLogEntry> _entries = <RuntimeLogEntry>[];
  int _bytes = 0;

  /// 当前保留的日志（时间升序，不可修改）。
  List<RuntimeLogEntry> get entries =>
      List<RuntimeLogEntry>.unmodifiable(_entries);

  /// 当前保留日志的 UTF-8 文本总字节数。
  int get bytes => _bytes;

  /// 当前保留条数。
  int get length => _entries.length;

  bool get isEmpty => _entries.isEmpty;

  /// 追加一条日志；超限时淘汰最旧条目，至少保留刚加入的一条。
  void add(RuntimeLogEntry entry) {
    final entryBytes = utf8.encode(entry.text).length;
    _entries.add(entry);
    _bytes += entryBytes;
    while (_entries.length > 1 &&
        (_entries.length > maxEntries || _bytes > maxBytes)) {
      final removed = _entries.removeAt(0);
      _bytes -= utf8.encode(removed.text).length;
    }
  }

  /// 按顺序追加多条日志（同样受上限约束）。
  void addAll(Iterable<RuntimeLogEntry> entries) {
    for (final entry in entries) {
      add(entry);
    }
  }

  /// 清空全部条目与字节计数（只影响本缓冲，不触碰宿主进程）。
  void clear() {
    _entries.clear();
    _bytes = 0;
  }
}
