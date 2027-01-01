import 'dart:async';
import 'dart:math';

import '../contracts/book_source_repository.dart';
import '../persistence/file_book_source_repository.dart';
import 'source_diagnostic_models.dart';
import 'source_diagnostic_store.dart';

/// 读取书源仓库当前 revision（仅支持修订号的仓库返回非 null；内存替身返回 null）。
int? sourceRepositoryRevision(BookSourceRepository repository) =>
    repository is FileBookSourceRepository ? repository.revision : null;

/// 基于 Zone 的逐源操作诊断上下文：traceId 贯穿一次逐源操作，每个阶段生成独立 diagnosticId。
///
/// - [sourceKey]：内部精确书源键（`BookSource.sourceKey`），只用于进程内定位，
///   不参与序列化；
/// - [sourceRef]：对外安全引用（默认由 [sourceKey] 单向哈希得到，或调用方显式传入
///   已脱敏的值），参与 toJson 与 MCP 输出。
class SourceDiagnosticContext {
  SourceDiagnosticContext({
    required this.store,
    String? traceId,
    String? sourceRef,
    String? sourceKey,
    this.bookSourceUrl,
    this.sourceRevision,
    this.origin = SourceDiagnosticOrigins.user,
  }) : traceId = traceId ?? _newTraceId(),
       _sourceRef = _nonEmpty(sourceRef),
       sourceKey = _nonEmpty(sourceKey);

  static const Object _zoneKey = #legadoSourceDiagnosticContext;

  static int _traceSequence = 0;
  static final Random _traceRandom = Random();

  static String _newTraceId() {
    _traceSequence += 1;
    final micros = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final seq = _traceSequence.toRadixString(36);
    final salt = _traceRandom.nextInt(0x7FFFFFFF).toRadixString(36);
    return 'trace-$micros-$seq-$salt';
  }

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  final SourceDiagnosticStore store;
  final String traceId;

  final String? _sourceRef;

  /// 内部精确书源键（不序列化）。
  final String? sourceKey;

  /// 对外安全书源引用。
  String? get sourceRef =>
      _sourceRef ??
      (sourceKey == null
          ? null
          : SourceDiagnosticSanitizer.safeSourceRef(sourceKey));

  final String? bookSourceUrl;
  final int? sourceRevision;
  final String origin;

  final List<SourceDiagnosticRequest> _pendingRequests = <SourceDiagnosticRequest>[];
  int _sequence = 0;

  static SourceDiagnosticContext? get current {
    final value = Zone.current[_zoneKey];
    return value is SourceDiagnosticContext ? value : null;
  }

  static T run<T>(SourceDiagnosticContext context, T Function() body) =>
      runZoned(body, zoneValues: <Object, Object?>{_zoneKey: context});

  static Future<T> runAsync<T>(
    SourceDiagnosticContext context,
    Future<T> Function() body,
  ) =>
      runZoned(body, zoneValues: <Object, Object?>{_zoneKey: context});

  /// 添加当前操作的 HTTP 请求线索（供 LoggingSourceHttpClient 调用）。
  void addRequest(SourceDiagnosticRequest request) {
    _pendingRequests.add(request);
  }

  List<SourceDiagnosticRequest> takeRequests() {
    final taken = List<SourceDiagnosticRequest>.of(_pendingRequests);
    _pendingRequests.clear();
    return taken;
  }

  /// 记录一个阶段结果；requests 为 null 时使用 pending 请求列表。
  SourceDiagnosticRecord? recordStage({
    required String stage,
    required SourceDiagnosticStatus status,
    int durationMs = 0,
    List<SourceDiagnosticRequest>? requests,
    SourceDiagnosticParse parse = const SourceDiagnosticParse(),
  }) {
    _sequence += 1;
    final normalizedStage = SourceDiagnosticStages.normalize(stage);
    final record = SourceDiagnosticRecord(
      id: '$traceId-$normalizedStage-$_sequence',
      traceId: traceId,
      sourceRef: sourceRef,
      sourceKey: sourceKey,
      bookSourceUrl: bookSourceUrl == null
          ? null
          : SourceDiagnosticSanitizer.safeUrl(bookSourceUrl),
      sourceRevision: sourceRevision,
      stage: normalizedStage,
      origin: SourceDiagnosticOrigins.normalize(origin),
      at: DateTime.now().toUtc(),
      durationMs: durationMs < 0 ? 0 : durationMs,
      requests: requests ?? takeRequests(),
      parse: parse,
      status: status,
    );
    if (requests != null) takeRequests();
    return store.record(record);
  }
}
