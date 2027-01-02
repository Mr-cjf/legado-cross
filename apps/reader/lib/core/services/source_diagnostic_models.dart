// 书源使用期诊断模型（纯 Dart，无 Flutter 依赖）。
import 'dart:convert';

enum SourceDiagnosticStatus {
  success('success'),
  empty('empty'),
  partial('partial'),
  failure('failure'),
  cancelled('cancelled');

  const SourceDiagnosticStatus(this.wire);
  final String wire;

  static SourceDiagnosticStatus fromWire(Object? value) {
    final normalized = value?.toString().trim().toLowerCase();
    for (final status in values) {
      if (status.wire == normalized) return status;
    }
    return SourceDiagnosticStatus.failure;
  }
}

abstract final class SourceDiagnosticStages {
  static const String search = 'search';
  static const String explore = 'explore';
  static const String bookInfo = 'bookInfo';
  static const String toc = 'toc';
  static const String content = 'content';
  static const String unknown = 'unknown';
  static const Set<String> known = {search, explore, bookInfo, toc, content};

  static String normalize(Object? value) {
    final raw = value?.toString().trim();
    if (raw == null || raw.isEmpty) return unknown;
    if (known.contains(raw)) return raw;
    final lower = raw.toLowerCase();
    for (final stage in known) {
      if (stage.toLowerCase() == lower) return stage;
    }
    return unknown;
  }
}

abstract final class SourceDiagnosticOrigins {
  static const String user = 'user';
  static const String prefetch = 'prefetch';
  static const String debug = 'debug';
  static const String check = 'check';
  static const String unknown = 'unknown';
  static const Set<String> known = {user, prefetch, debug, check};

  static String normalize(Object? value) {
    final raw = value?.toString().trim().toLowerCase();
    if (raw == null || raw.isEmpty) return unknown;
    return known.contains(raw) ? raw : unknown;
  }
}

class SourceDiagnosticRequest {
  const SourceDiagnosticRequest({
    this.httpLogId,
    this.safeUrl = '',
    this.status,
    this.durationMs,
    this.attempt,
    this.page,
    this.charset,
  });

  final int? httpLogId;
  final String safeUrl;
  final int? status;
  final int? durationMs;
  final int? attempt;
  final int? page;
  final String? charset;

  Map<String, Object?> toJson() => <String, Object?>{
        'httpLogId': httpLogId,
        'safeUrl': safeUrl,
        'status': status,
        'durationMs': durationMs,
        'attempt': attempt,
        'page': page,
        'charset': charset,
      };

  factory SourceDiagnosticRequest.fromJson(Map<String, Object?> json) =>
      SourceDiagnosticRequest(
        httpLogId: _asInt(json['httpLogId']),
        safeUrl: json['safeUrl']?.toString() ?? '',
        status: _asInt(json['status']),
        durationMs: _asInt(json['durationMs']),
        attempt: _asInt(json['attempt']),
        page: _asInt(json['page']),
        charset: json['charset']?.toString(),
      );
}

class SourceDiagnosticParse {
  const SourceDiagnosticParse({
    this.field,
    this.outcome,
    this.count,
    this.empty,
    this.isComplete,
    this.errorCode,
    this.reasonCode,
    this.safeMessage,
    this.hints = const <String>[],
  });

  final String? field;
  final String? outcome;
  final int? count;
  final bool? empty;
  final bool? isComplete;
  final String? errorCode;
  final String? reasonCode;
  final String? safeMessage;
  final List<String> hints;

  SourceDiagnosticParse copyWith({
    String? field,
    String? outcome,
    int? count,
    bool? empty,
    bool? isComplete,
    String? errorCode,
    String? reasonCode,
    Object? safeMessage = _unset,
    List<String>? hints,
  }) =>
      SourceDiagnosticParse(
        field: field ?? this.field,
        outcome: outcome ?? this.outcome,
        count: count ?? this.count,
        empty: empty ?? this.empty,
        isComplete: isComplete ?? this.isComplete,
        errorCode: errorCode ?? this.errorCode,
        reasonCode: reasonCode ?? this.reasonCode,
        safeMessage: identical(safeMessage, _unset)
            ? this.safeMessage
            : safeMessage as String?,
        hints: hints ?? this.hints,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'field': field,
        'outcome': outcome,
        'count': count,
        'empty': empty,
        'isComplete': isComplete,
        'errorCode': errorCode,
        'reasonCode': reasonCode,
        'safeMessage': safeMessage,
        'hints': hints,
      };

  factory SourceDiagnosticParse.fromJson(Map<String, Object?> json) =>
      SourceDiagnosticParse(
        field: json['field']?.toString(),
        outcome: json['outcome']?.toString(),
        count: _asInt(json['count']),
        empty: _asBool(json['empty']),
        isComplete: _asBool(json['isComplete']),
        errorCode: json['errorCode']?.toString(),
        reasonCode: json['reasonCode']?.toString(),
        safeMessage: json['safeMessage']?.toString(),
        hints: _asStringList(json['hints']),
      );
}

class SourceDiagnosticRecord {
  const SourceDiagnosticRecord({
    required this.id,
    required this.traceId,
    this.sourceRef,
    this.sourceKey,
    this.bookSourceUrl,
    this.sourceRevision,
    required this.stage,
    required this.origin,
    required this.at,
    required this.durationMs,
    this.requests = const <SourceDiagnosticRequest>[],
    this.parse = const SourceDiagnosticParse(),
    required this.status,
    this.truncated = false,
  });

  final String id;
  final String traceId;
  /// 对外安全引用（哈希 / 脱敏 URL），参与 toJson 与 MCP 输出。
  final String? sourceRef;
  /// 内部精确定位键（`BookSource.sourceKey`），仅进程内使用，不参与 toJson。
  final String? sourceKey;
  final String? bookSourceUrl;
  final int? sourceRevision;
  final String stage;
  final String origin;
  final DateTime at;
  final int durationMs;
  final List<SourceDiagnosticRequest> requests;
  final SourceDiagnosticParse parse;
  final SourceDiagnosticStatus status;
  final bool truncated;

  SourceDiagnosticRecord copyWith({
    String? id,
    String? traceId,
    Object? sourceRef = _unset,
    Object? sourceKey = _unset,
    Object? bookSourceUrl = _unset,
    int? sourceRevision,
    String? stage,
    String? origin,
    DateTime? at,
    int? durationMs,
    List<SourceDiagnosticRequest>? requests,
    SourceDiagnosticParse? parse,
    SourceDiagnosticStatus? status,
    bool? truncated,
  }) =>
      SourceDiagnosticRecord(
        id: id ?? this.id,
        traceId: traceId ?? this.traceId,
        sourceRef: identical(sourceRef, _unset)
            ? this.sourceRef
            : sourceRef as String?,
        sourceKey: identical(sourceKey, _unset)
            ? this.sourceKey
            : sourceKey as String?,
        bookSourceUrl: identical(bookSourceUrl, _unset)
            ? this.bookSourceUrl
            : bookSourceUrl as String?,
        sourceRevision: sourceRevision ?? this.sourceRevision,
        stage: stage ?? this.stage,
        origin: origin ?? this.origin,
        at: at ?? this.at,
        durationMs: durationMs ?? this.durationMs,
        requests: requests ?? this.requests,
        parse: parse ?? this.parse,
        status: status ?? this.status,
        truncated: truncated ?? this.truncated,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'traceId': traceId,
        'sourceRef': sourceRef,
        'bookSourceUrl': bookSourceUrl,
        'sourceRevision': sourceRevision,
        'stage': stage,
        'origin': origin,
        'at': at.toUtc().toIso8601String(),
        'durationMs': durationMs,
        'requests': requests.map((r) => r.toJson()).toList(),
        'parse': parse.toJson(),
        'status': status.wire,
        'truncated': truncated,
      };

  factory SourceDiagnosticRecord.fromJson(Map<String, Object?> json) =>
      SourceDiagnosticRecord(
        id: json['id']?.toString() ?? '',
        traceId: json['traceId']?.toString() ?? '',
        sourceRef: json['sourceRef']?.toString(),
        bookSourceUrl: json['bookSourceUrl']?.toString(),
        sourceRevision: _asInt(json['sourceRevision']),
        stage: SourceDiagnosticStages.normalize(json['stage']),
        origin: SourceDiagnosticOrigins.normalize(json['origin']),
        at: DateTime.tryParse(json['at']?.toString() ?? '')?.toUtc() ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        durationMs: _asInt(json['durationMs']) ?? 0,
        requests: _asList(json['requests'])
            .map((e) => SourceDiagnosticRequest.fromJson(e))
            .toList(),
        parse: SourceDiagnosticParse.fromJson(_asMap(json['parse'])),
        status: SourceDiagnosticStatus.fromWire(json['status']),
        truncated: _asBool(json['truncated']) ?? false,
      );
}

class SourceDiagnosticPage {
  const SourceDiagnosticPage({this.records = const [], this.nextCursor});

  final List<SourceDiagnosticRecord> records;
  final String? nextCursor;

  Map<String, Object?> toJson() => <String, Object?>{
        'records': records.map((r) => r.toJson()).toList(),
        'nextCursor': nextCursor,
      };

  factory SourceDiagnosticPage.fromJson(Map<String, Object?> json) =>
      SourceDiagnosticPage(
        records: _asList(json['records'])
            .map((e) => SourceDiagnosticRecord.fromJson(e))
            .toList(),
        nextCursor: json['nextCursor']?.toString(),
      );
}

class SourceDiagnosticBucket {
  const SourceDiagnosticBucket({
    required this.key,
    required this.stage,
    this.total = 0,
    this.successes = 0,
    this.failures = 0,
    this.partials = 0,
    this.lastFailureAt,
    this.lastFailureReasonCode,
  });

  final String key;
  final String stage;
  final int total;
  final int successes;
  final int failures;
  final int partials;
  final DateTime? lastFailureAt;
  final String? lastFailureReasonCode;

  double get successRate => total == 0 ? 0 : successes / total;

  Map<String, Object?> toJson() => <String, Object?>{
        'key': key,
        'stage': stage,
        'total': total,
        'successes': successes,
        'failures': failures,
        'partials': partials,
        'lastFailureAt': lastFailureAt?.toUtc().toIso8601String(),
        'lastFailureReasonCode': lastFailureReasonCode,
      };

  factory SourceDiagnosticBucket.fromJson(Map<String, Object?> json) =>
      SourceDiagnosticBucket(
        key: json['key']?.toString() ?? '',
        stage: json['stage']?.toString() ?? '',
        total: _asInt(json['total']) ?? 0,
        successes: _asInt(json['successes']) ?? 0,
        failures: _asInt(json['failures']) ?? 0,
        partials: _asInt(json['partials']) ?? 0,
        lastFailureAt: DateTime.tryParse(json['lastFailureAt']?.toString() ?? ''),
        lastFailureReasonCode: json['lastFailureReasonCode']?.toString(),
      );
}

class SourceDiagnosticAggregation {
  const SourceDiagnosticAggregation({this.buckets = const []});

  final List<SourceDiagnosticBucket> buckets;

  Map<String, Object?> toJson() => <String, Object?>{
        'buckets': buckets.map((b) => b.toJson()).toList(),
      };

  factory SourceDiagnosticAggregation.fromJson(Map<String, Object?> json) =>
      SourceDiagnosticAggregation(
        buckets: _asList(json['buckets'])
            .map((e) => SourceDiagnosticBucket.fromJson(e))
            .toList(),
      );
}

abstract final class SourceDiagnosticSanitizer {
  static const int maxRecordBytes = 4096;
  static const int maxRequests = 10;
  static const int maxHints = 5;
  static const int maxMessageLength = 160;
  static const int maxUrlLength = 200;

  static const Map<String, String> _messages = <String, String>{
    'E_RULE_MISSING': '书源规则缺少必需字段',
    'E_NO_MATCH': '规则未匹配到内容',
    'E_EMPTY_RESULT': '解析结果为空',
    'E_HTTP': '站点请求失败',
    'E_TIMEOUT': '请求超时',
    'E_RISK_CONTROL': '触发站点风控或人机验证',
    'E_CAPABILITY_UNSUPPORTED': '当前平台不支持该规则能力',
    'E_JS_EXCEPTION': 'JS 规则执行失败',
  };

  static const Map<String, String> _reasonMessages = <String, String>{
    'challenge': '触发站点风控或人机验证',
    'captcha': '需要人机验证',
    'login': '需要登录',
  };

  static const Set<String> _fields = <String>{
    'searchUrl', 'bookList', 'name', 'author', 'bookUrl', 'tocUrl',
    'chapterList', 'chapterName', 'chapterUrl', 'content', 'init', 'intro',
    'kind', 'lastChapter', 'updateTime', 'coverUrl', 'wordCount', 'status',
    'nextTocUrl', 'subContent', 'webJs', 'sourceRegex', 'replaceRegex',
    'imageStyle', 'checkKeyWord', 'downloadUrls', 'canReName',
  };

  static String safeUrl(Object? raw) {
    final text = raw?.toString().trim() ?? '';
    if (text.isEmpty) return '';
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) return '';
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return '';
    final path = uri.pathSegments.isEmpty
        ? ''
        : '/${uri.pathSegments.map((s) => s.isEmpty ? '' : '…').join('/')}';
    final url = '$scheme://${uri.host}$path';
    return url.length > maxUrlLength ? url.substring(0, maxUrlLength) : url;
  }

  /// 对外安全书源引用：对内部 sourceKey 做单向哈希（不可逆、不含原始路径 /
  /// query / token），同源稳定，供查询过滤与展示；精确定位只用内部 sourceKey。
  static String safeSourceRef(Object? rawSourceKey) {
    final text = rawSourceKey?.toString().trim() ?? '';
    if (text.isEmpty) return '';
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (final unit in utf8.encode(text)) {
      h1 = ((h1 ^ unit) * 0x01000193) & 0xFFFFFFFF;
      h2 = ((h2 * 31) + unit) & 0xFFFFFFFF;
    }
    String hex(int value) => value.toRadixString(16).padLeft(8, '0');
    return 'src-${hex(h1)}${hex(h2)}';
  }

  static String safeMessage(Object? errorCode, {Object? reasonCode}) {
    final code = errorCode?.toString().trim().toUpperCase();
    if (code != null && _messages.containsKey(code)) return _messages[code]!;
    final reason = reasonCode?.toString().trim().toLowerCase();
    if (reason != null && _reasonMessages.containsKey(reason)) {
      return _reasonMessages[reason]!;
    }
    return '解析失败';
  }

  static String? sanitizeErrorCode(Object? raw) => _code(raw);
  static String? sanitizeReasonCode(Object? raw) => _code(raw);

  static String? _code(Object? raw) {
    final text = raw?.toString().trim() ?? '';
    if (text.isEmpty || text.length > 40) return null;
    final valid = RegExp(r'^[A-Za-z][A-Za-z0-9_]*$');
    return valid.hasMatch(text) ? text : null;
  }

  static String sanitizeStage(Object? raw) => SourceDiagnosticStages.normalize(raw);
  static String sanitizeOrigin(Object? raw) => SourceDiagnosticOrigins.normalize(raw);

  static String? sanitizeField(Object? raw) {
    final text = raw?.toString().trim() ?? '';
    if (text.isEmpty) return null;
    return _fields.contains(text) ? text : null;
  }

  static SourceDiagnosticRecord fitToLimit(
    SourceDiagnosticRecord record, {
    int maxBytes = maxRecordBytes,
  }) {
    // 先做硬性字段截断（无论当前字节数是否超限）：条数、条长、消息长度都设上限。
    final cappedRequests =
        record.requests.take(maxRequests).toList(growable: false);
    final cappedHints = record.parse.hints
        .take(maxHints)
        .map((h) => _truncate(h, 80) ?? '')
        .toList(growable: false);
    final cappedMessage = _truncate(
      record.parse.safeMessage,
      maxMessageLength,
    );
    final parseTrimmed = cappedMessage != record.parse.safeMessage ||
        !_sameStrings(cappedHints, record.parse.hints);
    var current = record.copyWith(
      requests: cappedRequests,
      parse: record.parse.copyWith(
        safeMessage: cappedMessage,
        hints: cappedHints,
      ),
      truncated: record.truncated ||
          cappedRequests.length != record.requests.length ||
          parseTrimmed,
    );
    if (_encodedLength(current) <= maxBytes) return current;
    current = current.copyWith(
      requests: const <SourceDiagnosticRequest>[],
      truncated: true,
    );
    if (_encodedLength(current) <= maxBytes) return current;
    current = current.copyWith(
      parse: current.parse.copyWith(safeMessage: null, hints: const <String>[]),
    );
    if (_encodedLength(current) <= maxBytes) return current;
    current = current.copyWith(
      bookSourceUrl: _truncate(current.bookSourceUrl, 120),
      sourceRef: _truncate(current.sourceRef, 80),
      truncated: true,
    );
    if (_encodedLength(current) <= maxBytes) return current;
    // 最终兜底：去掉所有可变长标识字段，只保留 id / traceId / 状态骨架。
    return current.copyWith(
      bookSourceUrl: null,
      sourceRef: null,
      sourceKey: null,
      parse: SourceDiagnosticParse(
        count: current.parse.count,
        empty: current.parse.empty,
        isComplete: current.parse.isComplete,
        hints: const <String>[],
      ),
      truncated: true,
    );
  }

  static int _encodedLength(SourceDiagnosticRecord record) =>
      utf8.encode(jsonEncode(record.toJson())).length;

  static bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String? _truncate(String? value, int max) {
    if (value == null) return null;
    if (max <= 0) return '';
    if (value.length <= max) return value;
    var end = max;
    // 不切断代理对：若截断点前一个 code unit 是高代理项，整体丢弃该字符。
    final lastUnit = value.codeUnitAt(end - 1);
    if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) end -= 1;
    return value.substring(0, end);
  }
}

/// 解析层错误类别 → 诊断错误码（`E_*`）映射：没有结构化诊断码时使用。
abstract final class SourceDiagnosticErrorCodes {
  static const Map<String, String> _byKind = <String, String>{
    'http': 'E_HTTP',
    'ruleMissing': 'E_RULE_MISSING',
    'timeout': 'E_TIMEOUT',
    'emptyResult': 'E_EMPTY_RESULT',
    'ruleEvaluation': 'E_NO_MATCH',
  };

  static String? fromKind(Object? kind) {
    final name = kind?.toString().trim() ?? '';
    if (name.isEmpty) return null;
    return _byKind[name] ?? _byKind[name.toLowerCase()];
  }
}

/// copyWith 哨兵：区分「未传参」与「显式传 null（清空字段）」。
const Object _unset = Object();

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool? _asBool(Object? value) {
  if (value is bool) return value;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == 'true') return true;
    if (lower == 'false') return false;
  }
  return null;
}

List<String> _asStringList(Object? value) {
  if (value is! List) return const <String>[];
  return value.map((e) => e.toString()).toList();
}

List<Map<String, Object?>> _asList(Object? value) {
  if (value is! List) return const <Map<String, Object?>>[];
  return value.whereType<Map>().map(_asMap).toList();
}

Map<String, Object?> _asMap(Object? value) {
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), v));
  }
  return const <String, Object?>{};
}
