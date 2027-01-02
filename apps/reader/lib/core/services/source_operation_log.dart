import 'dart:async';
import 'dart:io';

import '../contracts/rule_engine.dart' show RuleDiagnosticCode, RuleOutcome;
import '../logging/app_logger.dart';
import '../logging/log_context.dart';
import '../logging/log_event.dart';
import '../parser/parser_exception.dart';

/// 当前操作日志（内存、非持久化、纯 Dart）。
///
/// 面向“直接点开当前操作日志”的界面：调用方用 [run] 包裹一次书源操作
/// （搜索 / 发现 / 详情 / 目录 / 正文等），HTTP 等底层链路用 [mark] 或
/// [note] 追加阶段事件；界面只读取 [lines] 展示字符串，并监听 [changes] 刷新。
///
/// 隐私边界：模块只保存固定中文标签、固定短码、计数与毫秒数；为排查问题
/// 额外保存调用方显式传入的 [detail] 与堆栈摘要（[stack]）。[detail] /
/// [stack] 在写入前统一脱敏：URL 只保留 `scheme://host/…`、疑似凭据键值
/// 替换为 `***`、空白压缩并限长。模块自身绝不会把 `error.toString()` 写入
/// 日志，错误只经 [_classifyError] 映射为固定类别。调用方不得把正文、
/// Cookie 或请求头等私密内容拼进 [detail]。
///
/// 隔离：每次 [run] 用 `runZoned` 绑定一个独立操作上下文；不使用任何
/// 可变静态全局状态，晚到的异步回调只能看到自己原来的操作上下文，
/// 不会串到后续或其它实例的操作。
///
/// 文本格式（[lines] 返回的每一行）：
/// - 操作开始：`HH:mm:ss #操作号 [开始] 标签`
/// - 操作事件：`HH:mm:ss #操作号 [阶段] 短码 字段 数量ms 错误:类别`
///   有 [detail] / [stack] 时在事件行下方追加缩进续行：
///   `     ↳ 详情: …`、`     ↳ 堆栈: 帧1 | 帧2 | …`
/// - 操作结束：`HH:mm:ss #操作号 [完成|失败|部分失败|取消] 标签 耗时ms 错误:类别 零请求|未响应 n/m|记录关闭 n|HTTP n/m`
/// - 独立事件（Zone 外 [note]）：`HH:mm:ss 独立 [阶段] 短码 字段 数量 错误:类别`
///
/// HTTP 事件的固定约定（由 `LoggingSourceHttpClient` 通过 [mark] 写入）：
/// - stage：`HTTP 记录#<日志编号>` 或 `HTTP 记录关闭`；
/// - code：响应状态码（未收到响应时为 null）；
/// - field：`方法 仅主机`（不含路径、查询、片段、认证信息）；
/// - count：耗时毫秒；
/// - error：仅用于映射固定错误类别；
/// - detail（可选）：代理 / PAC / DoH 固定诊断键值
///   `proxySource=… pacFallback=… dohFallback=… dohIps=…`（仅内层客户端
///   提供请求级快照时写入）。
///
/// 记录关闭（`recording=false`）时只有一个固定事件 `HTTP 记录关闭`：不带
/// code / field / count / error。关掉记录后，主机、状态码、耗时等 HTTP
/// metadata 不得再出现在操作日志里。
///
/// 状态区分：整个操作没有任何 HTTP 事件记为「零请求」；有 HTTP 事件但
/// 日志记录关闭（只有「记录关闭」标记）记为「记录关闭」，且不计入
/// 「未响应」；已记录但没拿到响应码的才算「未响应」。三者互不混淆。
///
/// 摘要结果：抛出异常记为「失败」并带错误类别；正常返回时按操作内已明确
/// 记录的业务结果选择，优先级为「失败」（`fail` / `failed` / `error` /
/// `全部失败`）>「部分失败」（`部分失败`）>「取消」（`取消` / `cancelled`）；
/// 都没有时才是「完成」。HTTP 事件（单个请求失败可能重试成功）不参与判定。
///
/// 统一日志投影：每次 [run] 结束时，若结果为「失败」「部分失败」「取消」，
/// 追加一条统一日志事件（`SOURCE_FAILED` / `PARSE_FAILED` / `JS_FAILED`），
/// 只含契约允许字段：`taskId`（由操作号派生 `op-<操作号>`，会话内有效）、
/// 固定 `errorCategory` 与 `durationMs`；不复制 `detail` / `stack` / 文本行。
/// 「完成」不产生事件（契约无书源操作成功事件）。日志经可选的 [AppLogger]
/// 输出，默认 `NoopLogger.instance`；日志内部错误不影响业务结果。
class SourceOperationLog {
  SourceOperationLog({
    this.maxOperations = defaultMaxOperations,
    this.maxEventsPerOperation = defaultMaxEventsPerOperation,
    this.maxTextLength = defaultMaxTextLength,
    this.logger = NoopLogger.instance,
  }) : assert(maxOperations > 0, 'maxOperations 必须大于 0'),
       assert(maxEventsPerOperation > 0, 'maxEventsPerOperation 必须大于 0'),
       assert(maxTextLength >= 40, 'maxTextLength 不能小于 40');

  /// 默认保留操作条数（独立事件条数同样受此上限约束）。
  static const int defaultMaxOperations = 20;

  /// 默认每个操作保留的事件条数。
  static const int defaultMaxEventsPerOperation = 24;

  /// 默认单行文本长度上限。
  static const int defaultMaxTextLength = 160;

  /// 操作标签长度上限。
  static const int maxLabelLength = 40;

  /// 阶段名长度上限。
  static const int maxStageLength = 24;

  /// 短码（HTTP 状态码 / 固定码）长度上限。
  static const int maxCodeLength = 16;

  /// 字段文本（`方法 主机` / 固定字段名）长度上限。
  static const int maxFieldLength = 56;

  /// 事件详情（[detail]）长度上限。
  static const int maxDetailLength = 400;

  /// 堆栈摘要（[stack]）长度上限。
  static const int maxStackLength = 400;

  /// 堆栈摘要保留的最大帧数。
  static const int maxStackFrames = 6;

  /// 固定错误类别：超时。
  static const String errorTimeout = '超时';

  /// 固定错误类别：DNS 解析失败。
  static const String errorDns = 'DNS';

  /// 固定错误类别：TLS / 证书握手失败。
  static const String errorTls = 'TLS';

  /// 固定错误类别：连接被重置。
  static const String errorReset = '重置';

  /// 固定错误类别：响应头接收前连接断开。
  static const String errorBeforeHeader = '响应头前断开';

  /// 固定错误类别：连接被拒绝。
  static const String errorRefused = '连接被拒绝';

  /// 固定错误类别：网络不可达。
  static const String errorUnreachable = '网络不可达';

  /// 固定错误类别：响应接收中断。
  static const String errorInterrupted = '接收中断';

  /// 固定错误类别：其它连接失败。
  static const String errorConnection = '连接失败';

  /// 固定错误类别：其它 HTTP 异常。
  static const String errorHttp = 'HTTP 异常';

  /// 固定错误类别：格式错误。
  static const String errorFormat = '格式错误';

  /// 固定错误类别：书源解析失败。
  static const String errorParser = '解析失败';

  /// 解析失败细分：超时 / 预算耗尽。
  static const String errorParserTimeout = '解析失败(超时)';

  /// 解析失败细分：网络 / HTTP。
  static const String errorParserNetwork = '解析失败(网络)';

  /// 解析失败细分：风控（HTTP 403 / 429）。
  static const String errorParserRisk = '解析失败(风控)';

  /// 解析失败细分：JS 执行异常。
  static const String errorParserJs = '解析失败(JS异常)';

  /// 解析失败细分：格式错误（JSON / 正则等）。
  static const String errorParserFormat = '解析失败(格式错误)';

  /// 解析失败细分：规则执行成功但无匹配结果。
  static const String errorParserNoMatch = '解析失败(无匹配)';

  /// 解析失败细分：所需能力未接入。
  static const String errorParserCapability = '解析失败(能力缺失)';

  /// 解析失败细分：书源缺少必需规则字段。
  static const String errorParserRuleMissing = '解析失败(规则缺失)';

  /// 固定错误类别：未归类的其它错误。
  static const String errorOther = '其他';

  /// 当前 Zone 中操作上下文的绑定键（只是键，不保存可变状态）。
  static final Object _zoneKey = Object();

  /// 保留的最大操作条数。
  final int maxOperations;

  /// 每个操作保留的最大事件条数。
  final int maxEventsPerOperation;

  /// 单行文本最大长度。
  final int maxTextLength;

  /// 统一日志记录器；未注入时为 [NoopLogger.instance]（不产生任何事件）。
  final AppLogger logger;

  final List<_Operation> _operations = <_Operation>[];
  final List<_Event> _standaloneEvents = <_Event>[];
  final StreamController<void> _changes = StreamController<void>.broadcast(
    sync: true,
  );

  int _nextOperationId = 1;
  bool _disposed = false;

  /// 日志内容变化通知（操作开始/结束、追加事件、淘汰旧操作、销毁等）。
  Stream<void> get changes => _changes.stream;

  /// 在独立操作 Zone 中执行 [action]。
  ///
  /// - [label] 只允许固定中文标签（如「搜索」「目录」），不得包含任何
  ///   用户数据；超长会被截断；
  /// - 记录开始时间、递增操作号、耗时与最终状态；
  /// - 捕获异常并映射为固定错误类别，然后**原样 rethrow**，不吞异常；
  /// - 日志侧任何内部错误都不会影响 [action] 的执行与结果；
  /// - 已 [dispose] 时直接执行 [action]，不记录。
  Future<T> run<T>(String label, Future<T> Function() action) async {
    if (_disposed) return action();
    final operation = _Operation(
      id: _nextOperationId++,
      label: _clip(label, maxLabelLength),
      startedAt: DateTime.now(),
    );
    try {
      _addOperation(operation);
    } catch (_) {
      // 日志错误不得影响正常业务。
    }
    final stopwatch = Stopwatch()..start();
    try {
      final result = await runZoned<Future<T>>(
        () => action(),
        zoneValues: <Object?, Object?>{
          _zoneKey: _OperationContext(this, operation),
        },
      );
      stopwatch.stop();
      operation.finish(
        durationMs: stopwatch.elapsedMilliseconds,
        errorCategory: null,
      );
      _notify();
      _recordOperationResult(operation);
      return result;
    } catch (error) {
      stopwatch.stop();
      operation.finish(
        durationMs: stopwatch.elapsedMilliseconds,
        errorCategory: _classifyError(error),
      );
      _notify();
      _recordOperationResult(operation, error: error);
      rethrow;
    }
  }

  /// 在操作边界把结果与耗时投影为统一日志事件。
  ///
  /// 只输出固定类别与耗时，不带 `detail` / `stack` 或任何自由文本；任何
  /// 日志内部错误都被吞掉，不影响 [run] 的返回值与异常传播。
  void _recordOperationResult(_Operation operation, {Object? error}) {
    try {
      if (_disposed) return;
      final resultLabel = operation.resultLabel;
      final String fixedCategory;
      final LogLevel level;
      LogErrorCategory? explicitCategory;
      if (error != null) {
        fixedCategory = operation.errorCategory ?? errorOther;
        level = LogLevel.error;
      } else if (resultLabel == '完成') {
        // 契约没有书源操作成功事件，完成不产生统一日志事件。
        return;
      } else if (resultLabel == '取消') {
        fixedCategory = '';
        explicitCategory = LogErrorCategory.cancelled;
        level = LogLevel.warn;
      } else if (resultLabel == '失败') {
        fixedCategory = operation.failureFixedCategory() ?? errorOther;
        level = LogLevel.error;
      } else {
        // 部分失败。
        fixedCategory = operation.partialFailureFixedCategory() ?? errorOther;
        level = LogLevel.warn;
      }
      final category =
          explicitCategory ?? _logCategoryForFixedCategory(fixedCategory);
      final code = explicitCategory != null
          ? LogCode.sourceFailed
          : _logCodeForFixedCategory(fixedCategory);
      final event = _buildOperationLogEvent(
        code: code,
        level: level,
        taskId: LogContext.operationTaskId(operation.id),
        errorCategory: category,
        durationMs: operation.durationMs,
        upstreamCode: error == null ? null : _upstreamCodeForError(error),
      );
      logger.emit(event);
    } catch (_) {
      // 日志错误不得影响业务结果与异常传播。
    }
  }

  /// 追加一条阶段事件。
  ///
  /// - 当前 Zone 绑定了本实例的未结束操作时写入该操作；
  /// - 否则（Zone 外、操作已结束、已 [dispose]、或属于其它实例的 Zone）
  ///   写入独立事件，不会串到任何其它操作；
  /// - [stage] 为固定中文阶段名；[code] 为固定短码；[field] 为固定字段名
  ///   （HTTP 约定为「方法 主机」）；[count] 为数量（HTTP 为耗时毫秒）；
  ///   [error] 只用于分类，绝不输出原异常文本；
  /// - 任何日志内部错误都被吞掉，不影响正常应用逻辑。
  void note(
    String stage, {
    String? code,
    String? field,
    int? count,
    Object? error,
    String? detail,
    String? stack,
  }) {
    try {
      if (_disposed) return;
      final context = Zone.current[_zoneKey];
      if (context is _OperationContext && identical(context.log, this)) {
        if (_appendToOperation(
          context.operation,
          stage: stage,
          code: code,
          field: field,
          count: count,
          error: error,
          detail: detail,
          stack: stack,
        )) {
          return;
        }
      }
      _addStandalone(
        stage: stage,
        code: code,
        field: field,
        count: count,
        error: error,
        detail: detail,
        stack: stack,
      );
    } catch (_) {
      // 日志错误不得影响正常应用逻辑。
    }
  }

  /// 仅在当前 Zone 已绑定操作时追加阶段事件；否则静默忽略。
  ///
  /// 不创建 Zone、不保存全局当前操作；晚到的异步只能写入自己原来所属
  /// 且未结束的操作，不会串到后续操作。语义同 [note]，但 Zone 外不记录。
  static void mark(
    String stage, {
    String? code,
    String? field,
    int? count,
    Object? error,
    String? detail,
    String? stack,
  }) {
    try {
      final context = Zone.current[_zoneKey];
      if (context is! _OperationContext) return;
      context.log._markInZone(
        context.operation,
        stage: stage,
        code: code,
        field: field,
        count: count,
        error: error,
        detail: detail,
        stack: stack,
      );
    } catch (_) {
      // 日志错误不得影响正常应用逻辑。
    }
  }

  /// 供界面直接展示的文本行。
  ///
  /// 新的操作在上，操作内按时序排列（开始 → 事件 → 结束）；无数据时
  /// 返回 `const <String>[]`。独立事件在最上方，按新 → 旧排列。
  ///
  /// [filter] 非空时按操作 label 包含匹配，仅输出 label 包含该子串的
  /// 操作（连同其全部行）；此时独立事件（无操作 label）不输出。
  List<String> lines({String? filter}) {
    try {
      if (_disposed) return const <String>[];
      final keyword = filter?.trim();
      final hasFilter = keyword != null && keyword.isNotEmpty;
      final result = <String>[];
      if (!hasFilter) {
        for (final event in _standaloneEvents.reversed) {
          result.addAll(_formatEvent(operationId: null, event: event));
        }
      }
      for (final operation in _operations.reversed) {
        if (hasFilter && !operation.label.contains(keyword)) continue;
        result.addAll(_formatOperation(operation));
      }
      if (result.isEmpty) return const <String>[];
      return List<String>.unmodifiable(result);
    } catch (_) {
      // 日志错误不得影响界面读取。
      return const <String>[];
    }
  }

  /// 释放变更流并清空内容；幂等。之后 [lines] 返回 `const <String>[]`，
  /// [run] 仍执行原动作但不记录。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _operations.clear();
    _standaloneEvents.clear();
    try {
      _changes.close();
    } catch (_) {
      // 忽略关闭错误。
    }
  }

  /// 构造可写入 [note] / [mark] 的 `detail` 错误摘要。
  ///
  /// [ParserException] 只取结构化字段（kind / phase / field / 诊断码 /
  /// 状态码 / message）；其它异常只取类型名与消息。写入日志前还会由
  /// `_cleanDetail` 统一脱敏（URL 只留主机、凭据键值打码、限长）。
  /// [prefix] 用于标注失败发生的上下文（如书源序号与名称）。
  static String describeError(Object error, {String? prefix}) {
    final parts = <String>[];
    final head = prefix?.trim();
    if (head != null && head.isNotEmpty) parts.add(head);
    if (error is ParserException) {
      parts.add('kind=${error.kind.name}');
      parts.add('phase=${error.phase}');
      final field = error.field;
      if (field != null && field.isNotEmpty) parts.add('field=$field');
      final code = error.diagnostic?.code;
      if (code != null && code.isNotEmpty) parts.add('code=$code');
      final reason = _safeReasonCode(error.diagnostic?.reasonCode);
      if (reason != null) parts.add('reason=$reason');
      final status = error.statusCode;
      if (status != null) parts.add('status=$status');
      parts.add('msg=${error.message}');
    } else {
      parts.add('type=${error.runtimeType}');
      parts.add('msg=$error');
    }
    return parts.join(' ');
  }

  /// 日志可显示的原因码白名单（22 个固定枚举）。
  ///
  /// 白名单之外的取值一律记为 `unknown`，避免把脚本或异常原文写进日志。
  static const Set<String> _loggableReasonCodes = <String>{
    'destination_unverified',
    'transport_failed',
    'timeout',
    'dns',
    'tls',
    'connect',
    'closed',
    'unknown',
    'private_network_denied',
    'origin_denied',
    'redirect_denied',
    'header_not_allowed',
    'sensitive_header_denied',
    'response_not_publishable',
    'invalid_request',
    'unsupported_bridge',
    'request_limit',
    'request_body_too_large',
    'response_too_large',
    'cancelled',
    'risk_control',
    'challenge',
  };

  static String? _safeReasonCode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    return _loggableReasonCodes.contains(raw) ? raw : 'unknown';
  }

  // -------------------------------------------------------------------------
  // 内部实现
  // -------------------------------------------------------------------------

  void _markInZone(
    _Operation operation, {
    required String stage,
    String? code,
    String? field,
    int? count,
    Object? error,
    String? detail,
    String? stack,
  }) {
    if (_disposed) return;
    _appendToOperation(
      operation,
      stage: stage,
      code: code,
      field: field,
      count: count,
      error: error,
      detail: detail,
      stack: stack,
    );
  }

  bool _appendToOperation(
    _Operation operation, {
    required String stage,
    String? code,
    String? field,
    int? count,
    Object? error,
    String? detail,
    String? stack,
  }) {
    if (_disposed || operation.finished || operation.detached) return false;
    final event = _buildEvent(
      stage: stage,
      code: code,
      field: field,
      count: count,
      error: error,
      detail: detail,
      stack: stack,
    );
    if (operation.events.length >= maxEventsPerOperation) {
      operation.events.removeAt(0);
      operation.droppedEvents += 1;
    }
    operation.events.add(event);
    operation.observe(event);
    _notify();
    return true;
  }

  void _addStandalone({
    required String stage,
    String? code,
    String? field,
    int? count,
    Object? error,
    String? detail,
    String? stack,
  }) {
    _standaloneEvents.add(
      _buildEvent(
        stage: stage,
        code: code,
        field: field,
        count: count,
        error: error,
        detail: detail,
        stack: stack,
      ),
    );
    while (_standaloneEvents.length > maxOperations) {
      _standaloneEvents.removeAt(0);
    }
    _notify();
  }

  void _addOperation(_Operation operation) {
    _operations.add(operation);
    while (_operations.length > maxOperations) {
      final evicted = _operations.removeAt(0);
      evicted.detached = true;
    }
    _notify();
  }

  _Event _buildEvent({
    required String stage,
    String? code,
    String? field,
    int? count,
    Object? error,
    String? detail,
    String? stack,
  }) {
    return _Event(
      time: DateTime.now(),
      stage: _clip(stage, maxStageLength),
      code: code == null ? null : _clip(code, maxCodeLength),
      field: field == null ? null : _clip(field, maxFieldLength),
      count: count,
      errorCategory: error == null ? null : _classifyError(error),
      detail: _cleanDetail(detail),
      stack: _summarizeStack(stack),
    );
  }

  void _notify() {
    try {
      if (_changes.isClosed) return;
      _changes.add(null);
    } catch (_) {
      // 监听方异常或流已关闭时忽略，不影响业务。
    }
  }

  List<String> _formatOperation(_Operation operation) {
    final startTime = _formatTime(operation.startedAt);
    final result = <String>[
      _clip(
        '$startTime #${operation.id} [开始] ${operation.label}',
        maxTextLength,
      ),
    ];
    if (operation.droppedEvents > 0) {
      result.add(
        _clip(
          '$startTime #${operation.id} '
          '[事件截断] 已省略 ${operation.droppedEvents} 条',
          maxTextLength,
        ),
      );
    }
    for (final event in operation.events) {
      result.addAll(_formatEvent(operationId: operation.id, event: event));
    }
    if (operation.finished) {
      result.add(_formatSummary(operation));
    } else {
      result.add(
        _clip(
          '${_formatTime(DateTime.now())} #${operation.id} '
          '[进行中] ${operation.label}',
          maxTextLength,
        ),
      );
    }
    return result;
  }

  List<String> _formatEvent({
    required int? operationId,
    required _Event event,
  }) {
    final buffer = StringBuffer()
      ..write(_formatTime(event.time))
      ..write(' ')
      ..write(operationId == null ? '独立' : '#$operationId')
      ..write(' [${event.stage}]');
    final code = event.code;
    if (code != null && code.isNotEmpty) {
      buffer.write(' $code');
    }
    final field = event.field;
    if (field != null && field.isNotEmpty) {
      buffer.write(' $field');
    }
    final count = event.count;
    if (count != null) {
      buffer.write(event.isHttp ? ' ${count}ms' : ' 数量 $count');
    }
    final errorCategory = event.errorCategory;
    if (errorCategory != null) {
      buffer.write(' 错误:$errorCategory');
    }
    final lines = <String>[_clip(buffer.toString(), maxTextLength)];
    final detail = event.detail;
    if (detail != null && detail.isNotEmpty) {
      lines.add('     ↳ 详情: $detail');
    }
    final stack = event.stack;
    if (stack != null && stack.isNotEmpty) {
      lines.add('     ↳ 堆栈: $stack');
    }
    return lines;
  }

  String _formatSummary(_Operation operation) {
    final timeText = _formatTime(operation.finishedAt ?? operation.startedAt);
    final buffer = StringBuffer()
      ..write(timeText)
      ..write(' #${operation.id} ')
      ..write('[${operation.resultLabel}]')
      ..write(' ${operation.label} ${operation.durationMs}ms');
    final errorCategory = operation.errorCategory;
    if (errorCategory != null) {
      buffer.write(' 错误:$errorCategory');
    }
    if (operation.httpAttempts == 0) {
      buffer.write(' 零请求');
    } else {
      // 记录关闭的事件没有响应码，属于「未记录」而不是「未响应」。
      final missing =
          operation.httpAttempts -
          operation.httpResponded -
          operation.httpClosed;
      if (missing > 0) {
        buffer.write(' 未响应 $missing/${operation.httpAttempts}');
      }
      if (operation.httpClosed > 0) {
        buffer.write(' 记录关闭 ${operation.httpClosed}');
      }
      if (missing == 0 && operation.httpClosed == 0) {
        buffer.write(
          ' HTTP ${operation.httpResponded}/${operation.httpAttempts}',
        );
      }
    }
    return _clip(buffer.toString(), maxTextLength);
  }

  static String _formatTime(DateTime time) {
    final hour = time.hour.toString().padLeft(2, '0');
    final minute = time.minute.toString().padLeft(2, '0');
    final second = time.second.toString().padLeft(2, '0');
    return '$hour:$minute:$second';
  }
}

/// 操作日志的固定错误分类：只返回固定中文类别，绝不返回原异常文本。
String _classifyError(Object error) {
  try {
    if (error is TimeoutException) return SourceOperationLog.errorTimeout;
    if (error is HandshakeException) return SourceOperationLog.errorTls;
    if (error is TlsException) return SourceOperationLog.errorTls;
    if (error is SocketException) {
      final osError = error.osError;
      if (osError != null) {
        final code = osError.errorCode;
        if (code == 110) return SourceOperationLog.errorTimeout;
        if (code == 111) return SourceOperationLog.errorRefused;
        if (code == 104 || code == 32 || code == 54) {
          return SourceOperationLog.errorReset;
        }
        if (code == 101 || code == 113) {
          return SourceOperationLog.errorUnreachable;
        }
      }
      final message = error.message.toLowerCase();
      if (message.contains('header')) {
        return SourceOperationLog.errorBeforeHeader;
      }
      if (message.contains('failed host lookup') ||
          message.contains('no address associated') ||
          message.contains('nodename nor servname') ||
          message.contains('name or service not known') ||
          message.contains('temporary failure in name resolution')) {
        return SourceOperationLog.errorDns;
      }
      if (message.contains('connection reset') ||
          message.contains('reset by peer')) {
        return SourceOperationLog.errorReset;
      }
      if (message.contains('connection refused')) {
        return SourceOperationLog.errorRefused;
      }
      if (message.contains('network is unreachable') ||
          message.contains('no route to host')) {
        return SourceOperationLog.errorUnreachable;
      }
      if (message.contains('timed out') || message.contains('timeout')) {
        return SourceOperationLog.errorTimeout;
      }
      return SourceOperationLog.errorConnection;
    }
    if (error is HttpException) {
      final message = error.message.toLowerCase();
      if (message.contains('header')) {
        return SourceOperationLog.errorBeforeHeader;
      }
      if (message.contains('connection closed') ||
          message.contains('connection terminated') ||
          message.contains('broken pipe')) {
        return SourceOperationLog.errorInterrupted;
      }
      return SourceOperationLog.errorHttp;
    }
    if (error is FormatException) return SourceOperationLog.errorFormat;
    if (error is ParserException) return _classifyParserError(error);
    final typeName = error.runtimeType.toString();
    if (typeName.contains('ParserException')) {
      return SourceOperationLog.errorParser;
    }
    return SourceOperationLog.errorOther;
  } catch (_) {
    return SourceOperationLog.errorOther;
  }
}

/// 解析失败细分：按 kind / phase / 诊断码 / 五态结果给出可定位类别。
String _classifyParserError(ParserException error) {
  final outcome = error.outcome;
  final code = error.diagnostic?.code;
  if (outcome == RuleOutcome.timeout || error.cause is TimeoutException) {
    return SourceOperationLog.errorParserTimeout;
  }
  if (outcome == RuleOutcome.capabilityUnsupported) {
    return SourceOperationLog.errorParserCapability;
  }
  if (outcome == RuleOutcome.ruleMissing) {
    return SourceOperationLog.errorParserRuleMissing;
  }
  if (outcome == RuleOutcome.noMatch) {
    return SourceOperationLog.errorParserNoMatch;
  }
  if (code == RuleDiagnosticCode.riskControl ||
      RuleDiagnosticCode.isRiskControlStatus(error.statusCode)) {
    return SourceOperationLog.errorParserRisk;
  }
  if (error.kind == ParserErrorKind.http || code == RuleDiagnosticCode.http) {
    return SourceOperationLog.errorParserNetwork;
  }
  if (error.kind == ParserErrorKind.invalidFormat) {
    return SourceOperationLog.errorParserFormat;
  }
  if (code != null && RuleDiagnosticCode.isTimeoutOrCancelled(code)) {
    return SourceOperationLog.errorParserTimeout;
  }
  if (code != null && RuleDiagnosticCode.isUnsupported(code)) {
    return SourceOperationLog.errorParserCapability;
  }
  if (error.kind == ParserErrorKind.ruleEvaluation) {
    return SourceOperationLog.errorParserJs;
  }
  return SourceOperationLog.errorParser;
}

final RegExp _whitespacePattern = RegExp(r'\s+');

final RegExp _urlPattern = RegExp(r'https?://[^\s<>"\)\]}]+');

final RegExp _credentialPattern = RegExp(
  r'''\b(token|password|passwd|pwd|secret|cookie|authorization|session|credential|api[_-]?key|access[_-]?key|key)\b\s*[=:]\s*[^\s&;，。"']+''',
  caseSensitive: false,
);

final RegExp _controlPattern = RegExp(r'[\x00-\x1F\x7F]');

/// 压缩空白并截断到 [max] 个 UTF-16 码元（不切断代理对）。
String _clip(String value, int max) {
  final compact = value.replaceAll(_whitespacePattern, ' ').trim();
  if (compact.length <= max) return compact;
  if (max <= 0) return '';
  var end = max - 1;
  if (end > 0) {
    final unit = compact.codeUnitAt(end - 1);
    if (unit >= 0xD800 && unit <= 0xDBFF) end -= 1;
  }
  return '${compact.substring(0, end)}…';
}

/// 写入日志前的统一脱敏：URL 只保留 `scheme://host:port/…`，凭据键值打码，
/// 控制字符转空格。
String _sanitize(String value) {
  var text = value.replaceAllMapped(_urlPattern, (match) {
    final raw = match.group(0)!;
    final uri = Uri.tryParse(raw);
    final host = uri?.host ?? '';
    if (host.isEmpty) return '[链接]';
    final rawScheme = uri?.scheme ?? '';
    final scheme = rawScheme.isEmpty ? 'http' : rawScheme;
    final port = uri != null && uri.hasPort ? ':${uri.port}' : '';
    return '$scheme://$host$port/…';
  });
  text = text.replaceAllMapped(
    _credentialPattern,
    (match) => '${match.group(1)}=***',
  );
  return text.replaceAll(_controlPattern, ' ');
}

String? _cleanDetail(String? detail) {
  if (detail == null) return null;
  final text = _clip(_sanitize(detail), SourceOperationLog.maxDetailLength);
  return text.isEmpty ? null : text;
}

/// 堆栈摘要：只保留前 [SourceOperationLog.maxStackFrames] 帧并脱敏。
String? _summarizeStack(String? stack) {
  if (stack == null) return null;
  final frames = stack
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .take(SourceOperationLog.maxStackFrames)
      .toList();
  if (frames.isEmpty) return null;
  final text = _clip(
    _sanitize(frames.join(' | ')),
    SourceOperationLog.maxStackLength,
  );
  return text.isEmpty ? null : text;
}

class _Operation {
  _Operation({required this.id, required this.label, required this.startedAt});

  final int id;
  final String label;
  final DateTime startedAt;

  DateTime? finishedAt;
  int durationMs = 0;
  String? errorCategory;
  bool finished = false;
  bool detached = false;
  int droppedEvents = 0;
  int httpAttempts = 0;
  int httpResponded = 0;
  int httpClosed = 0;
  final List<_Event> events = <_Event>[];

  void finish({required int durationMs, required String? errorCategory}) {
    finished = true;
    finishedAt = DateTime.now();
    this.durationMs = durationMs < 0 ? 0 : durationMs;
    this.errorCategory = errorCategory;
  }

  /// 明确记录业务失败事件的固定短码。
  static const Set<String> _failureCodes = <String>{
    'fail',
    'failed',
    'error',
    '全部失败',
  };

  /// 明确记录操作取消的固定短码。
  static const Set<String> _cancelledCodes = <String>{'cancelled', '取消'};

  /// 摘要结果标签：不能只凭 Future 正常返回判完成；HTTP 事件不参与判定，
  /// 避免把失败后重试成功的单个请求误报为失败。
  String get resultLabel {
    if (errorCategory != null) return '失败';
    var hasPartialFailure = false;
    var hasCancelled = false;
    for (final event in events) {
      if (event.isHttp) continue;
      final code = event.code;
      if (code == null || code.isEmpty) continue;
      if (_failureCodes.contains(code)) return '失败';
      if (code == '部分失败') {
        hasPartialFailure = true;
      } else if (_cancelledCodes.contains(code)) {
        hasCancelled = true;
      }
    }
    if (hasPartialFailure) return '部分失败';
    if (hasCancelled) return '取消';
    return '完成';
  }

  /// 明确标记失败的固定事件的中文错误类别（没有则回退「其他」）。
  String? failureFixedCategory() {
    for (final event in events) {
      if (event.isHttp) continue;
      final code = event.code;
      if (code == null || code.isEmpty) continue;
      if (_failureCodes.contains(code)) {
        return event.errorCategory ?? SourceOperationLog.errorOther;
      }
    }
    return null;
  }

  /// 明确标记部分失败的事件的中文错误类别（没有则回退「其他」）。
  String? partialFailureFixedCategory() {
    for (final event in events) {
      if (event.isHttp) continue;
      if (event.code == '部分失败') {
        return event.errorCategory ?? SourceOperationLog.errorOther;
      }
    }
    return null;
  }

  void observe(_Event event) {
    if (!event.isHttp) return;
    httpAttempts += 1;
    if (event.httpResponded) httpResponded += 1;
    if (event.httpClosed) httpClosed += 1;
  }
}

class _Event {
  _Event({
    required this.time,
    required this.stage,
    this.code,
    this.field,
    this.count,
    this.errorCategory,
    this.detail,
    this.stack,
  });

  final DateTime time;
  final String stage;
  final String? code;
  final String? field;
  final int? count;
  final String? errorCategory;
  final String? detail;
  final String? stack;

  /// 是否 HTTP 事件：只认 `LoggingSourceHttpClient` 写入的两种固定阶段
  /// （`HTTP 记录#<编号>` 与 `HTTP 记录关闭`）。记录耗时用的
  /// `HTTP 记录 开始` / `HTTP 记录 完成` 同样以 `HTTP` 开头，但它们是
  /// 普通阶段事件，不计入 attempts / 未响应 / 记录关闭的统计。
  bool get isHttp =>
      stage == 'HTTP 记录关闭' || stage.startsWith('HTTP 记录#');

  bool get httpClosed => isHttp && stage.contains('记录关闭');

  bool get httpResponded => isHttp && code != null && code!.isNotEmpty;
}

class _OperationContext {
  _OperationContext(this.log, this.operation);

  final SourceOperationLog log;
  final _Operation operation;
}

// ---------------------------------------------------------------------------
// 统一日志投影：中文固定类别 → 契约 errorCategory / 事件码（event-contract §6.2）
// ---------------------------------------------------------------------------

/// 既有中文固定类别 → 契约 `errorCategory`。
LogErrorCategory _logCategoryForFixedCategory(String category) {
  switch (category) {
    case SourceOperationLog.errorTimeout:
    case SourceOperationLog.errorParserTimeout:
      return LogErrorCategory.timeout;
    case SourceOperationLog.errorDns:
      return LogErrorCategory.dns;
    case SourceOperationLog.errorTls:
      return LogErrorCategory.tls;
    case SourceOperationLog.errorReset:
      return LogErrorCategory.reset;
    case SourceOperationLog.errorBeforeHeader:
      return LogErrorCategory.beforeHeader;
    case SourceOperationLog.errorRefused:
      return LogErrorCategory.refused;
    case SourceOperationLog.errorUnreachable:
      return LogErrorCategory.unreachable;
    case SourceOperationLog.errorInterrupted:
      return LogErrorCategory.interrupted;
    case SourceOperationLog.errorConnection:
      return LogErrorCategory.connection;
    case SourceOperationLog.errorHttp:
    case SourceOperationLog.errorParserNetwork:
      return LogErrorCategory.http;
    case SourceOperationLog.errorParserRisk:
      return LogErrorCategory.risk;
    case SourceOperationLog.errorFormat:
    case SourceOperationLog.errorParser:
    case SourceOperationLog.errorParserFormat:
    case SourceOperationLog.errorParserNoMatch:
    case SourceOperationLog.errorParserRuleMissing:
      return LogErrorCategory.parse;
    case SourceOperationLog.errorParserJs:
      return LogErrorCategory.js;
    case SourceOperationLog.errorParserCapability:
      return LogErrorCategory.capability;
    case SourceOperationLog.errorOther:
    default:
      return LogErrorCategory.unknown;
  }
}

/// 既有中文固定类别 → 事件码：解析类走 `PARSE_FAILED` / `JS_FAILED`，其余
/// 归 `SOURCE_FAILED`。
LogCode _logCodeForFixedCategory(String category) {
  switch (category) {
    case SourceOperationLog.errorParserJs:
      return LogCode.jsFailed;
    case SourceOperationLog.errorFormat:
    case SourceOperationLog.errorParser:
    case SourceOperationLog.errorParserTimeout:
    case SourceOperationLog.errorParserNetwork:
    case SourceOperationLog.errorParserRisk:
    case SourceOperationLog.errorParserFormat:
    case SourceOperationLog.errorParserNoMatch:
    case SourceOperationLog.errorParserCapability:
    case SourceOperationLog.errorParserRuleMissing:
      return LogCode.parseFailed;
    default:
      return LogCode.sourceFailed;
  }
}

/// 异常携带的结构化诊断码（仅白名单内 `E_*`）→ `upstreamCode`；其它一律不写。
LogUpstreamCode? _upstreamCodeForError(Object error) {
  try {
    if (error is ParserException) {
      final code = error.diagnostic?.code;
      if (code != null) return LogUpstreamCode.tryParse(code);
    }
  } catch (_) {
    // 读取诊断字段失败时不写 upstreamCode。
  }
  return null;
}

/// 按事件码调用对应强类型工厂（只传契约允许的字段）。
LogEvent _buildOperationLogEvent({
  required LogCode code,
  required LogLevel level,
  required String taskId,
  required LogErrorCategory errorCategory,
  required int durationMs,
  LogUpstreamCode? upstreamCode,
}) {
  switch (code) {
    case LogCode.jsFailed:
      return LogEvent.jsFailed(
        level: level,
        taskId: taskId,
        errorCategory: errorCategory,
        upstreamCode: upstreamCode,
        durationMs: durationMs,
      );
    case LogCode.parseFailed:
      return LogEvent.parseFailed(
        level: level,
        taskId: taskId,
        errorCategory: errorCategory,
        upstreamCode: upstreamCode,
        durationMs: durationMs,
      );
    case LogCode.sourceFailed:
      return LogEvent.sourceFailed(
        level: level,
        taskId: taskId,
        errorCategory: errorCategory,
        upstreamCode: upstreamCode,
        durationMs: durationMs,
      );
    default:
      throw const LogValidationException('unsupported_code');
  }
}
