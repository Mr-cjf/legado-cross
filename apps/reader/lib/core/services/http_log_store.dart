import 'http_log_entry.dart';

/// 内存 HTTP 日志存储（对应兼容规范第 2 节 HTTP 日志工具语义）。
///
/// - [record] 记录时自动脱敏并截断请求/响应体；
/// - [list] 返回最近的日志（新 → 旧）；
/// - [recording] 为 false 时不再新增记录，但不清空已有记录；
/// - 超过 [maxEntries] 时滚动淘汰最旧记录。
class HttpLogStore {
  HttpLogStore({this.maxEntries = 200, this.recording = true})
    : assert(maxEntries > 0, 'maxEntries 必须大于 0');

  /// 容量上限。
  final int maxEntries;

  /// 日志记录开关；关闭不影响已有记录。
  bool recording;

  final List<HttpLogEntry> _entries = <HttpLogEntry>[];
  int _nextId = 1;

  /// 当前保存的日志条数。
  int get length => _entries.length;

  /// 记录一条 HTTP 日志；[recording] 为 false 时返回 null。
  HttpLogEntry? record({
    required String method,
    required String url,
    int? statusCode,
    required int durationMs,
    Map<String, String> requestHeaders = const <String, String>{},
    String? requestBody,
    Map<String, String> responseHeaders = const <String, String>{},
    String? responseBody,
    String? error,
    Map<String, String> metadata = const <String, String>{},
    DateTime? time,
  }) {
    if (!recording) return null;
    final entry = HttpLogEntry(
      id: _nextId++,
      time: time ?? DateTime.now(),
      method: method.toUpperCase(),
      url: url,
      statusCode: statusCode,
      durationMs: durationMs < 0 ? 0 : durationMs,
      requestHeaders: requestHeaders,
      requestBody: requestBody,
      responseHeaders: responseHeaders,
      responseBody: responseBody,
      error: error,
      metadata: metadata,
    );
    _entries.add(entry);
    while (_entries.length > maxEntries) {
      _entries.removeAt(0);
    }
    return entry;
  }

  /// 最近的 [limit] 条日志（新 → 旧）。
  List<HttpLogEntry> list({int limit = 50}) {
    if (limit <= 0 || _entries.isEmpty) return const <HttpLogEntry>[];
    final start = _entries.length > limit ? _entries.length - limit : 0;
    return _entries.sublist(start).reversed.toList(growable: false);
  }

  /// 按 id 读取单条日志；不存在返回 null。
  HttpLogEntry? get(int id) {
    for (var i = _entries.length - 1; i >= 0; i--) {
      if (_entries[i].id == id) return _entries[i];
    }
    return null;
  }

  /// 清空全部日志（不重置 id 序列）。
  void clear() => _entries.clear();
}
