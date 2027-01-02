import 'dart:async';
import 'dart:io';

import '../contracts/source_http_client.dart';
import '../engine/dart_io_source_http_client.dart';
import '../logging/app_logger.dart';
import '../logging/log_context.dart';
import '../logging/log_event.dart';
import 'http_log_store.dart';
import 'source_diagnostic_context.dart';
import 'source_diagnostic_models.dart';
import 'source_operation_log.dart';

/// 带日志记录的 [SourceHttpClient] 装饰器。
///
/// 包装任意内层客户端，每次 [send] 结束时（含异常）向 [logStore] 记录一条日志，
/// 脱敏与截断由 [HttpLogStore] 完成。
///
/// 同时在既有 `logStore.record` 之后，向当前操作 Zone（[SourceOperationLog]）
/// 追加一条 HTTP 事件：只包含请求方法、仅主机（不含路径 / 查询 / 片段 /
/// 认证信息）、响应状态码、耗时毫秒、记录编号或「记录关闭」状态，以及由异常
/// 映射的固定错误类别；不读取也不呈现 Cookie、请求/响应头、正文、完整 URL
/// 和原异常文本。日志侧任何错误都会被吞掉，不影响正常请求。
///
/// 若内层客户端提供请求级诊断快照（[SourceRequestDiagnosticsProvider]），
/// 把本次请求的固定枚举/计数（`proxySource` / `pacFallback` /
/// `dohFallback` / `dohIps` / 可选 `proxyStatus`）写入
/// [HttpLogEntry.metadata] 与 HTTP 事件的详情行；只写白名单字段，不写代理
/// 主机等敏感信息。
///
/// 例外是记录开关关闭（`recording=false`）：此时只写一条固定的「记录关闭」
/// 标记，方法、主机、状态码、耗时与错误分类一律不写，避免关掉记录后仍从
/// 操作日志里泄漏 HTTP metadata（诊断 metadata 同样不写）。
///
/// 当请求处于 [SourceDiagnosticContext] 的操作 Zone 内且本次请求实际产生了
/// HTTP 记录编号时，还会向该上下文追加一条 [SourceDiagnosticRequest]：
/// 仅含记录编号、脱敏 URL（[SourceDiagnosticSanitizer.safeUrl]）、状态码与
/// 耗时；记录关闭时不追加（不采集 HTTP 元数据）。
///
/// 可选注入 [AppLogger] 后，每次成功写入 [HttpLogStore] 的请求还会向统一
/// 结构化日志投影一条 `HTTP_COMPLETED` 摘要事件：只写契约允许的
/// `requestId` / `taskId` / `statusCode` / `durationMs` / `errorCategory`，
/// 绝不复制完整 [HttpLogEntry]、URL、方法、请求头、正文或异常文本。默认
/// [NoopLogger.instance] 不产生任何事件；`recording=false` 时同样不投影。
class LoggingSourceHttpClient implements SourceHttpClient {
  LoggingSourceHttpClient({
    required this.inner,
    required this.logStore,
    AppLogger? logger,
  }) : logger = logger ?? NoopLogger.instance;

  final SourceHttpClient inner;
  final HttpLogStore logStore;

  /// 统一结构化日志记录器（默认 [NoopLogger.instance]，未启用时无副作用）。
  final AppLogger logger;

  static final RegExp _methodPattern = RegExp(r'^[A-Z]{1,10}$');
  static final RegExp _hostSafePattern = RegExp(r'[^A-Za-z0-9.\-:\[\]]');

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    // 契约第 7 节：requestId 在每次逻辑请求开始时生成一次，并绑定到当前
    // Zone，供本次请求内的其它事件复用。未启用统一日志（Noop）或记录关闭
    // 时保持原样执行：不创建上下文、不产生事件。
    if (logger is NoopLogger) {
      return _send(request);
    }
    if (!_isRecording()) {
      return _send(request);
    }
    String? requestId;
    LogContext? requestContext;
    try {
      requestId = LogContext.generateRequestId();
      final parent = LogContext.current ?? LogContext.root();
      requestContext = parent.forRequest(requestId);
    } catch (_) {
      // 关联 ID 生成失败不得影响正常请求。
      requestId = null;
      requestContext = null;
    }
    if (requestContext == null) {
      return _send(request);
    }
    return LogContext.run(
      requestContext,
      () => _send(request, requestId: requestId),
    );
  }

  /// 真正的请求发送与既有 HTTP 日志记录流程。
  ///
  /// [send] 只在需要时外包一层 [LogContext] 作用域，不改变请求/响应或
  /// 异常抛出语义。
  Future<SourceResponse> _send(
    SourceRequest request, {
    String? requestId,
  }) async {
    final stopwatch = Stopwatch()..start();
    final SourceResponse response;
    try {
      response = await inner.send(request);
    } catch (error) {
      stopwatch.stop();
      // `_record` 前后的固定耗时标记：只写固定中文文案与毫秒数，
      // 不含任何请求数据。
      final recordWatch = Stopwatch()..start();
      SourceOperationLog.mark('HTTP 记录 开始');
      _record(
        request: request,
        statusCode: null,
        durationMs: stopwatch.elapsedMilliseconds,
        error: error,
        diagnostics: _takeDiagnostics(request),
        requestId: requestId,
      );
      recordWatch.stop();
      SourceOperationLog.mark(
        'HTTP 记录 完成',
        count: recordWatch.elapsedMilliseconds,
      );
      rethrow;
    }
    // 记录动作在 try/catch 之外：日志侧任何异常都不可能被当成请求异常重抛，
    // 也不会覆盖内层客户端已经返回的响应。
    stopwatch.stop();
    final recordWatch = Stopwatch()..start();
    SourceOperationLog.mark('HTTP 记录 开始');
    _record(
      request: request,
      statusCode: response.statusCode,
      durationMs: stopwatch.elapsedMilliseconds,
      responseHeaders: response.headers,
      responseBody: _responseBody(response),
      diagnostics: _takeDiagnostics(request),
      requestId: requestId,
    );
    recordWatch.stop();
    SourceOperationLog.mark(
      'HTTP 记录 完成',
      count: recordWatch.elapsedMilliseconds,
    );
    return response;
  }

  /// 先写既有 [HttpLogStore]，再向当前操作 Zone 记一条脱敏 HTTP 事件。
  ///
  /// 两段刻意解耦：存储侧异常只影响「记录编号」，当前 Zone 的 HTTP 事件仍然
  /// 写入（编号位置显示「记录关闭」）。否则一次请求可能因为日志存储异常而在
  /// 所属操作里完全消失，被误判成「零请求」。
  ///
  /// 记录开关关闭（`recording=false`）时完全不同：只写一条固定的「记录关闭」
  /// 事件，**不写**请求方法、主机、状态码、耗时和错误分类——关掉记录后不应
  /// 还能从操作日志里读到 HTTP metadata。这样「记录已关闭」与「未发请求」
  /// 仍然可区分（前者有 HTTP 事件，后者是「零请求」）。
  ///
  /// 记录编号 / 关闭状态 / 错误分类都来自日志侧结果；任何异常都被吞掉，
  /// 不得影响正常请求/响应流程，也不改变内层客户端抛出的原异常。
  void _record({
    required SourceRequest request,
    required int? statusCode,
    required int durationMs,
    Map<String, String> responseHeaders = const <String, String>{},
    String? responseBody,
    Object? error,
    SourceRequestDiagnostics? diagnostics,
    String? requestId,
  }) {
    // 记录关闭：只留固定标记，方法 / 主机 / 状态码 / 耗时一律不落日志。
    if (!_isRecording()) {
      _markClosedOnly();
      return;
    }
    final field = _requestField(request);
    final metadata = _diagnosticsMetadata(diagnostics);
    int? httpLogId;
    String recordTag;
    var recorded = false;
    try {
      final entry = logStore.record(
        method: request.method,
        url: request.url,
        statusCode: statusCode,
        durationMs: durationMs,
        requestHeaders: request.headers,
        requestBody: _requestBody(request),
        responseHeaders: responseHeaders,
        responseBody: responseBody,
        error: error?.toString(),
        metadata: metadata ?? const <String, String>{},
      );
      httpLogId = entry?.id;
      recordTag = entry == null ? _recordClosed : '记录#${entry.id}';
      recorded = entry != null;
    } catch (_) {
      // 存储侧异常不得连带吞掉操作日志事件。
      recordTag = _recordClosed;
    }
    if (recorded) {
      _emitCompletedEvent(
        requestId: requestId,
        statusCode: statusCode,
        durationMs: durationMs,
        error: error,
      );
    }
    try {
      SourceOperationLog.mark(
        '$_httpStagePrefix$recordTag',
        code: statusCode?.toString(),
        field: field,
        count: durationMs,
        error: error,
        detail: metadata == null ? null : _formatMetadata(metadata),
      );
    } catch (_) {
      // 日志错误不得影响正常请求/响应流程。
    }
    if (httpLogId != null) {
      _addDiagnosticRequest(
        httpLogId: httpLogId,
        request: request,
        statusCode: statusCode,
        durationMs: durationMs,
      );
    }
  }

  /// 把一次已成功写入 [HttpLogStore] 的请求投影为 `HTTP_COMPLETED` 摘要事件。
  ///
  /// 只写契约白名单字段（`requestId`、`taskId`、`statusCode`、`durationMs`、
  /// `errorCategory`），不复制 [HttpLogEntry]、URL、方法、请求/响应头、正文、
  /// metadata 或异常文本。级别按契约 6.4：
  /// - 无响应（`statusCode == null`）→ `statusCode: 0`、`error`，错误类别取
  ///   既有固定类别映射（无映射为 `unknown`）；
  /// - 4xx/5xx → `warn`，`errorCategory: http`；
  /// - 其余 → `info`，省略错误类别。
  ///
  /// 统一日志属于旁路：事件构造、校验或 `logger.emit` 的异常全部吞掉，不影响
  /// 请求结果、既有 HTTP 日志或原异常抛出语义。
  void _emitCompletedEvent({
    required String? requestId,
    required int? statusCode,
    required int durationMs,
    required Object? error,
  }) {
    if (logger is NoopLogger) return;
    try {
      final effectiveStatus = statusCode ?? 0;
      final LogLevel level;
      final LogErrorCategory? errorCategory;
      if (effectiveStatus == 0) {
        level = LogLevel.error;
        errorCategory = _categoryForError(error);
      } else if (effectiveStatus >= 400 && effectiveStatus <= 599) {
        level = LogLevel.warn;
        errorCategory = LogErrorCategory.http;
      } else {
        level = LogLevel.info;
        errorCategory = null;
      }
      final context = LogContext.current;
      final event = LogEvent.httpCompleted(
        level: level,
        // 只使用本次请求开始时生成的 requestId；记录在请求中途被打开时
        // 才回退到新生成，绝不借用外层作用域的 requestId。
        requestId: requestId ?? LogContext.generateRequestId(),
        statusCode: effectiveStatus,
        durationMs: durationMs,
        taskId: context?.taskId,
        errorCategory: errorCategory,
      );
      logger.emit(event);
    } catch (_) {
      // 统一日志失败不得影响正常请求/响应流程。
    }
  }

  /// 按契约 6.2/6.4 把既有 `SourceOperationLog` 固定错误类别映射为
  /// [LogErrorCategory]（分类规则与 `source_operation_log.dart` 的
  /// `_classifyError` 保持一致）；只返回固定枚举，绝不返回异常文本。
  static LogErrorCategory _categoryForError(Object? error) {
    if (error == null) return LogErrorCategory.unknown;
    if (error is TimeoutException) return LogErrorCategory.timeout;
    if (error is HandshakeException || error is TlsException) {
      return LogErrorCategory.tls;
    }
    if (error is SocketException) {
      final osError = error.osError;
      if (osError != null) {
        final code = osError.errorCode;
        if (code == 110) return LogErrorCategory.timeout;
        if (code == 111) return LogErrorCategory.refused;
        if (code == 104 || code == 32 || code == 54) {
          return LogErrorCategory.reset;
        }
        if (code == 101 || code == 113) {
          return LogErrorCategory.unreachable;
        }
      }
      final message = error.message.toLowerCase();
      if (message.contains('header')) return LogErrorCategory.beforeHeader;
      if (message.contains('failed host lookup') ||
          message.contains('no address associated') ||
          message.contains('nodename nor servname') ||
          message.contains('name or service not known') ||
          message.contains('temporary failure in name resolution')) {
        return LogErrorCategory.dns;
      }
      if (message.contains('connection reset') ||
          message.contains('reset by peer')) {
        return LogErrorCategory.reset;
      }
      if (message.contains('connection refused')) {
        return LogErrorCategory.refused;
      }
      if (message.contains('network is unreachable') ||
          message.contains('no route to host')) {
        return LogErrorCategory.unreachable;
      }
      if (message.contains('timed out') || message.contains('timeout')) {
        return LogErrorCategory.timeout;
      }
      return LogErrorCategory.connection;
    }
    if (error is HttpException) {
      final message = error.message.toLowerCase();
      if (message.contains('header')) return LogErrorCategory.beforeHeader;
      if (message.contains('connection closed') ||
          message.contains('connection terminated') ||
          message.contains('broken pipe')) {
        return LogErrorCategory.interrupted;
      }
      return LogErrorCategory.http;
    }
    if (error is FormatException) return LogErrorCategory.parse;
    return LogErrorCategory.unknown;
  }

  /// 把本次请求的脱敏线索追加到当前操作诊断上下文；无上下文时不做任何事。
  ///
  /// 仅在 HTTP 记录开启并实际生成记录编号时调用（记录关闭时不采集 HTTP
  /// 元数据）。请求级未携带重试次数与页码，`attempt` / `page` 保持 null。
  /// 诊断侧任何异常都被吞掉，不影响既有日志与请求流程。
  void _addDiagnosticRequest({
    required int httpLogId,
    required SourceRequest request,
    required int? statusCode,
    required int durationMs,
  }) {
    try {
      final context = SourceDiagnosticContext.current;
      if (context == null) return;
      context.addRequest(
        SourceDiagnosticRequest(
          httpLogId: httpLogId,
          safeUrl: SourceDiagnosticSanitizer.safeUrl(request.url),
          status: statusCode,
          durationMs: durationMs,
          attempt: null,
          page: null,
        ),
      );
    } catch (_) {
      // 诊断错误不得影响正常请求/响应流程。
    }
  }

  /// 操作日志 HTTP 事件的固定阶段前缀（`SourceOperationLog` 以此识别 HTTP 事件）。
  static const String _httpStagePrefix = 'HTTP ';

  /// 没有记录编号时的固定状态文本（存储关闭或存储侧失败）。
  static const String _recordClosed = '记录关闭';

  /// 合法代理来源枚举。
  static const Set<String> _proxySourceValues = <String>{
    'explicit',
    'system',
    'none',
  };

  /// 合法 DoH 兜底状态枚举。
  static const Set<String> _dohFallbackValues = <String>{
    'none',
    'used',
    'success',
    'failed',
  };

  /// 合法系统代理读取状态枚举（后加字段；未设置/非法值时不输出该字段）。
  static const Set<String> _proxyStatusValues = <String>{
    'configured',
    'unconfigured',
    'unavailable',
    'planned',
  };

  /// 读取并消费内层客户端的请求级诊断快照；内层不提供或读取失败时返回 null。
  SourceRequestDiagnostics? _takeDiagnostics(SourceRequest request) {
    try {
      final client = inner;
      if (client is! SourceRequestDiagnosticsProvider) return null;
      return client.takeDiagnostics(request);
    } catch (_) {
      return null;
    }
  }

  /// 固定诊断 metadata：只输出白名单枚举与计数，未知取值退化为 `unknown`，
  /// 避免把内层实现细节或敏感文本写进日志；后加的 `proxyStatus` 为空/未设置
  /// 或不在白名单时不输出该字段，保持既有字段顺序与文案不变。
  static Map<String, String>? _diagnosticsMetadata(
    SourceRequestDiagnostics? diagnostics,
  ) {
    if (diagnostics == null) return null;
    final proxySource = _proxySourceValues.contains(diagnostics.proxySource)
        ? diagnostics.proxySource
        : 'unknown';
    final dohFallback = _dohFallbackValues.contains(diagnostics.dohFallback)
        ? diagnostics.dohFallback
        : 'unknown';
    final dohIps = diagnostics.dohIps < 0 ? 0 : diagnostics.dohIps;
    final metadata = <String, String>{
      'proxySource': proxySource,
      'pacFallback': diagnostics.pacFallback ? 'true' : 'false',
      'dohFallback': dohFallback,
      'dohIps': dohIps.toString(),
    };
    // `proxyStatus` 追加在 metadata 尾部；有值才输出，不得改变现有字段顺序。
    final proxyStatus = diagnostics.proxyStatus;
    if (proxyStatus != null && _proxyStatusValues.contains(proxyStatus)) {
      metadata['proxyStatus'] = proxyStatus;
    }
    return metadata;
  }

  /// 把固定 metadata 拼成操作日志详情行的 `key=value` 文本。
  static String _formatMetadata(Map<String, String> metadata) {
    final buffer = StringBuffer();
    for (final entry in metadata.entries) {
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer
        ..write(entry.key)
        ..write('=')
        ..write(entry.value);
    }
    return buffer.toString();
  }

  /// 读取记录开关；读取本身失败按「关闭」处理，宁可少记也不泄漏 metadata。
  bool _isRecording() {
    try {
      return logStore.recording;
    } catch (_) {
      return false;
    }
  }

  /// 只写固定的「记录关闭」事件：不含方法、主机、状态码、耗时与错误分类。
  void _markClosedOnly() {
    try {
      SourceOperationLog.mark('$_httpStagePrefix$_recordClosed');
    } catch (_) {
      // 日志错误不得影响正常请求/响应流程。
    }
  }

  /// HTTP 事件字段：`方法 仅主机`，不含任何路径、查询、片段、认证信息。
  static String _requestField(SourceRequest request) {
    try {
      return '${_methodLabel(request.method)} ${_hostOnly(request.url)}';
    } catch (_) {
      return 'HTTP 未知主机';
    }
  }

  static String _methodLabel(String method) {
    final upper = method.toUpperCase();
    return _methodPattern.hasMatch(upper) ? upper : 'HTTP';
  }

  /// 只取主机名（不含完整 URL 的路径 / 参数 / 用户信息）。
  static String _hostOnly(String url) {
    try {
      final host = Uri.tryParse(url)?.host ?? '';
      if (host.isEmpty) return '未知主机';
      final cleaned = host.replaceAll(_hostSafePattern, '?');
      if (cleaned.length > 48) return '${cleaned.substring(0, 47)}…';
      return cleaned;
    } catch (_) {
      return '未知主机';
    }
  }

  @override
  void close() => inner.close();

  static String? _requestBody(SourceRequest request) {
    final bytes = request.bodyBytes;
    if (bytes != null) return '<二进制 ${bytes.length} 字节>';
    return request.body;
  }

  static String? _responseBody(SourceResponse response) {
    if (response.body.isNotEmpty) return response.body;
    final bytes = response.bodyBytes;
    if (bytes != null && bytes.isNotEmpty) {
      return '<二进制 ${bytes.length} 字节>';
    }
    return response.body;
  }
}
