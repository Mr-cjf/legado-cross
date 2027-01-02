import 'dart:collection';
import 'dart:convert';

/// 本地诊断日志事件契约版本（`schemaVersion`）。
///
/// 依据 `docs/versions/local-diagnostics/event-contract.md`：新增事件码、枚举值、
/// 字段或改变字段语义/范围都必须递增该版本。
const int logSchemaVersion = 1;

/// 单条 JSONL 行的最大 UTF-8 字节数（含行尾 `\n`）。
const int logMaxLineBytes = 4096;

/// `durationMs` 的截断上限（超过截断为 3600000；小于 0 拒写，见契约 6.1）。
const int logMaxDurationMs = 3600000;

/// `retryCount` 的截断上限（越过截断为 100；小于 1 省略该键）。
const int logMaxRetryCount = 100;

final RegExp _requestIdPattern = RegExp(r'^r-[0-9a-z]{8,32}$');
final RegExp _taskIdPattern = RegExp(r'^t-[0-9a-z]{8,32}$');
final RegExp _operationTaskIdPattern = RegExp(r'^op-\d{1,9}$');
final RegExp _appVersionPattern = RegExp(r'^\d+\.\d+\.\d+\+\d+$');
final RegExp _timestampPattern = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$',
);

/// 完整匹配（避免 `$` 在末尾换行符前误命中）。
bool _fullMatch(RegExp pattern, String value) {
  final match = pattern.firstMatch(value);
  return match != null && match.end == value.length;
}

/// `requestId` 格式：`^r-[0-9a-z]{8,32}$`。
bool isValidLogRequestId(String value) => _fullMatch(_requestIdPattern, value);

/// `taskId` 格式：`^t-[0-9a-z]{8,32}$` 或 `^op-\d{1,9}$`。
bool isValidLogTaskId(String value) =>
    _fullMatch(_taskIdPattern, value) ||
    _fullMatch(_operationTaskIdPattern, value);

/// `appVersion` 格式：`^\d+\.\d+\.\d+\+\d+$`。
bool isValidLogAppVersion(String value) =>
    _fullMatch(_appVersionPattern, value);

/// 事件校验失败（构造/解析被拒）。
///
/// [reason] 只含固定短码与字段名，不含任何被校验的原始值，避免敏感内容随异常
/// 进入日志或 UI。拒写路径必须捕获该异常并计入丢弃统计，不向业务抛出。
class LogValidationException implements Exception {
  const LogValidationException(this.reason);

  /// 固定原因码（不含原始值）。
  final String reason;

  @override
  String toString() => 'LogValidationException($reason)';
}

/// 日志级别（5 个，权重越大越严重）。
enum LogLevel {
  debug(0, 'debug'),
  info(1, 'info'),
  warn(2, 'warn'),
  error(3, 'error'),
  fatal(4, 'fatal');

  const LogLevel(this.weight, this.wireName);

  /// 级别权重：队列满载舍弃与最低写入级别过滤使用。
  final int weight;

  /// JSON 中的字符串值。
  final String wireName;

  static LogLevel? tryParse(Object? value) {
    if (value is! String) return null;
    for (final level in values) {
      if (level.wireName == value) return level;
    }
    return null;
  }
}

/// 日志模块（封闭，7 个）。
enum LogModule {
  app('app'),
  bootstrap('bootstrap'),
  http('http'),
  source('source'),
  parser('parser'),
  js('js'),
  performance('performance');

  const LogModule(this.wireName);

  /// JSON 中的字符串值。
  final String wireName;

  static LogModule? tryParse(Object? value) {
    if (value is! String) return null;
    for (final module in values) {
      if (module.wireName == value) return module;
    }
    return null;
  }
}

/// 固定事件码（封闭，8 个）。
enum LogCode {
  appStarted('APP_STARTED'),
  bootFailed('BOOT_FAILED'),
  httpCompleted('HTTP_COMPLETED'),
  sourceFailed('SOURCE_FAILED'),
  parseFailed('PARSE_FAILED'),
  jsFailed('JS_FAILED'),
  uiStall('UI_STALL'),
  unhandledError('UNHANDLED_ERROR');

  const LogCode(this.wireName);

  /// JSON 中的字符串值。
  final String wireName;

  static LogCode? tryParse(Object? value) {
    if (value is! String) return null;
    for (final code in values) {
      if (code.wireName == value) return code;
    }
    return null;
  }
}

/// 错误类别（封闭，19 个）。只描述类别，不携带异常文本、URL、路径等。
enum LogErrorCategory {
  timeout('timeout'),
  dns('dns'),
  tls('tls'),
  reset('reset'),
  beforeHeader('before_header'),
  refused('refused'),
  unreachable('unreachable'),
  interrupted('interrupted'),
  connection('connection'),
  http('http'),
  risk('risk'),
  parse('parse'),
  js('js'),
  capability('capability'),
  storage('storage'),
  permission('permission'),
  cancelled('cancelled'),
  crypto('crypto'),
  unknown('unknown');

  const LogErrorCategory(this.wireName);

  /// JSON 中的字符串值。
  final String wireName;

  static LogErrorCategory? tryParse(Object? value) {
    if (value is! String) return null;
    for (final category in values) {
      if (category.wireName == value) return category;
    }
    return null;
  }
}

/// 运行平台（六端 + 未知）。
enum LogPlatform {
  android('android'),
  ios('ios'),
  windows('windows'),
  macos('macos'),
  linux('linux'),
  harmonyos('harmonyos'),
  unknown('unknown');

  const LogPlatform(this.wireName);

  /// JSON 中的字符串值。
  final String wireName;

  static LogPlatform? tryParse(Object? value) {
    if (value is! String) return null;
    for (final platform in values) {
      if (platform.wireName == value) return platform;
    }
    return null;
  }
}

/// `upstreamCode` 白名单（封闭，26 个 `E_*` 固定码）。
///
/// 来源：`RuleDiagnosticCode`（17 个）与 `SourceWebViewErrorCode`（9 个）。
/// `platform_diagnostic.dart` 的 snake_case 诊断码不在白名单内。
enum LogUpstreamCode {
  capabilityUnsupported('E_CAPABILITY_UNSUPPORTED'),
  classUnsupported('E_CLASS_UNSUPPORTED'),
  memberUnsupported('E_MEMBER_UNSUPPORTED'),
  overloadNotFound('E_OVERLOAD_NOT_FOUND'),
  permissionDenied('E_PERMISSION_DENIED'),
  jsException('E_JS_EXCEPTION'),
  http('E_HTTP'),
  riskControl('E_RISK_CONTROL'),
  crypto('E_CRYPTO'),
  storage('E_STORAGE'),
  resourceLimit('E_RESOURCE_LIMIT'),
  timeout('E_TIMEOUT'),
  budgetExceeded('E_BUDGET_EXCEEDED'),
  hostTimeout('E_HOST_TIMEOUT'),
  cancelled('E_CANCELLED'),
  ruleMissing('E_RULE_MISSING'),
  noMatch('E_NO_MATCH'),
  webViewUnavailable('E_WEBVIEW_UNAVAILABLE'),
  webViewInvalidRequest('E_WEBVIEW_INVALID_REQUEST'),
  webViewPayloadTooLarge('E_WEBVIEW_PAYLOAD_TOO_LARGE'),
  webViewTimeout('E_WEBVIEW_TIMEOUT'),
  webViewRenderFailed('E_WEBVIEW_RENDER_FAILED'),
  webViewInvalidResponse('E_WEBVIEW_INVALID_RESPONSE'),
  webViewBrowserCancelled('E_WEBVIEW_BROWSER_CANCELLED'),
  webViewBrowserTimeout('E_WEBVIEW_BROWSER_TIMEOUT'),
  webViewBrowserUnavailable('E_WEBVIEW_BROWSER_UNAVAILABLE');

  const LogUpstreamCode(this.wireName);

  /// JSON 中的字符串值。
  final String wireName;

  static LogUpstreamCode? tryParse(Object? value) {
    if (value is! String) return null;
    for (final code in values) {
      if (code.wireName == value) return code;
    }
    return null;
  }
}

/// 扩展字段（9 个）。枚举名即 JSON 键名。
enum LogField {
  requestId,
  taskId,
  statusCode,
  upstreamCode,
  durationMs,
  retryCount,
  errorCategory,
  platform,
  appVersion,
}

/// 事件码契约：固定模块、允许级别、每事件允许/必填扩展字段（契约第 4 节）。
extension LogCodeContract on LogCode {
  /// 该事件码的固定 `module`（模块不符即拒写）。
  LogModule get fixedModule => switch (this) {
    LogCode.appStarted => LogModule.app,
    LogCode.bootFailed => LogModule.bootstrap,
    LogCode.httpCompleted => LogModule.http,
    LogCode.sourceFailed => LogModule.source,
    LogCode.parseFailed => LogModule.parser,
    LogCode.jsFailed => LogModule.js,
    LogCode.uiStall => LogModule.performance,
    LogCode.unhandledError => LogModule.app,
  };

  /// 该事件码允许的 `level` 集合。
  Set<LogLevel> get allowedLevels => switch (this) {
    LogCode.appStarted => const <LogLevel>{LogLevel.info},
    LogCode.bootFailed => const <LogLevel>{LogLevel.error, LogLevel.fatal},
    LogCode.httpCompleted => const <LogLevel>{
      LogLevel.info,
      LogLevel.warn,
      LogLevel.error,
    },
    LogCode.sourceFailed => const <LogLevel>{LogLevel.warn, LogLevel.error},
    LogCode.parseFailed => const <LogLevel>{LogLevel.warn, LogLevel.error},
    LogCode.jsFailed => const <LogLevel>{LogLevel.warn, LogLevel.error},
    LogCode.uiStall => const <LogLevel>{LogLevel.warn},
    LogCode.unhandledError => const <LogLevel>{
      LogLevel.error,
      LogLevel.fatal,
    },
  };

  /// 该事件码允许出现的扩展字段（白名单）。
  Set<LogField> get allowedFields => switch (this) {
    LogCode.appStarted => const <LogField>{
      LogField.durationMs,
      LogField.platform,
      LogField.appVersion,
    },
    LogCode.bootFailed => const <LogField>{
      LogField.durationMs,
      LogField.errorCategory,
      LogField.platform,
      LogField.appVersion,
    },
    LogCode.httpCompleted => const <LogField>{
      LogField.requestId,
      LogField.taskId,
      LogField.statusCode,
      LogField.upstreamCode,
      LogField.durationMs,
      LogField.retryCount,
      LogField.errorCategory,
    },
    LogCode.sourceFailed => const <LogField>{
      LogField.requestId,
      LogField.taskId,
      LogField.upstreamCode,
      LogField.durationMs,
      LogField.retryCount,
      LogField.errorCategory,
    },
    LogCode.parseFailed => const <LogField>{
      LogField.requestId,
      LogField.taskId,
      LogField.upstreamCode,
      LogField.durationMs,
      LogField.errorCategory,
    },
    LogCode.jsFailed => const <LogField>{
      LogField.requestId,
      LogField.taskId,
      LogField.upstreamCode,
      LogField.durationMs,
      LogField.errorCategory,
    },
    LogCode.uiStall => const <LogField>{
      LogField.durationMs,
      LogField.platform,
      LogField.appVersion,
    },
    LogCode.unhandledError => const <LogField>{
      LogField.requestId,
      LogField.taskId,
      LogField.upstreamCode,
      LogField.errorCategory,
      LogField.platform,
      LogField.appVersion,
    },
  };

  /// 该事件码必填的扩展字段。
  Set<LogField> get requiredFields => switch (this) {
    LogCode.appStarted => const <LogField>{},
    LogCode.bootFailed => const <LogField>{LogField.errorCategory},
    LogCode.httpCompleted => const <LogField>{
      LogField.requestId,
      LogField.statusCode,
      LogField.durationMs,
    },
    LogCode.sourceFailed => const <LogField>{
      LogField.taskId,
      LogField.errorCategory,
    },
    LogCode.parseFailed => const <LogField>{
      LogField.taskId,
      LogField.errorCategory,
    },
    LogCode.jsFailed => const <LogField>{
      LogField.taskId,
      LogField.errorCategory,
    },
    LogCode.uiStall => const <LogField>{LogField.durationMs},
    LogCode.unhandledError => const <LogField>{LogField.errorCategory},
  };
}

/// 结构化日志事件（不可变，纯 Dart）。
///
/// 只承载契约第 3 节列出的 5 个公共字段与 9 个扩展字段；不存在 `message` /
/// `extra` 等任意自由字段入口。每个事件码有固定 `module`、允许级别与允许字段；
/// 构造与解析都按契约第 4、6 节校验：
/// - 不允许的字段、必填缺失、枚举非法、格式不符、`statusCode` 越界 → 抛
///   [LogValidationException]（整条拒写）；
/// - `durationMs` 小于 0 拒写，超过 3600000 截断为 3600000；`retryCount` 大于
///   100 截断为 100、小于 1 省略该键（不写 0）；
/// - 序列化：键按字典序、null 不写键、单行 JSON（`\n` 结尾），UTF-8 字节数
///   超过 [logMaxLineBytes] 时 [toJsonLine] 抛 [LogValidationException]。
///
/// 事件码 → 工厂方法：
/// - [LogEvent.appStarted]（`APP_STARTED`，固定 `info`）
/// - [LogEvent.bootFailed]（`BOOT_FAILED`，`error`/`fatal`）
/// - [LogEvent.httpCompleted]（`HTTP_COMPLETED`，`info`/`warn`/`error`）
/// - [LogEvent.sourceFailed]（`SOURCE_FAILED`，`warn`/`error`）
/// - [LogEvent.parseFailed]（`PARSE_FAILED`，`warn`/`error`）
/// - [LogEvent.jsFailed]（`JS_FAILED`，`warn`/`error`）
/// - [LogEvent.uiStall]（`UI_STALL`，固定 `warn`）
/// - [LogEvent.unhandledError]（`UNHANDLED_ERROR`，`error`/`fatal`）
class LogEvent {
  LogEvent._({
    required this.code,
    required this.level,
    required this.timestamp,
    required this.requestId,
    required this.taskId,
    required this.statusCode,
    required this.upstreamCode,
    required this.durationMs,
    required this.retryCount,
    required this.errorCategory,
    required this.platform,
    required this.appVersion,
  });

  /// 契约版本（当前仅允许 `1`）。
  static const int schemaVersion = logSchemaVersion;

  /// 单行最大 UTF-8 字节数（含行尾 `\n`）。
  static const int maxLineBytes = logMaxLineBytes;

  /// 固定事件码。
  final LogCode code;

  /// 级别；必须属于 [LogCodeContract.allowedLevels]。
  final LogLevel level;

  /// UTC 时间，已截断到毫秒精度。
  final DateTime timestamp;

  /// 事件码对应的固定模块。
  LogModule get module => code.fixedModule;

  /// 可选：HTTP 逻辑请求标识（`r-…`）。
  final String? requestId;

  /// 可选：书源操作/后台任务标识（`t-…` 或 `op-<n>`）。
  final String? taskId;

  /// 可选：HTTP 状态码（0 或 100–599）。
  final int? statusCode;

  /// 可选：上游固定错误码（白名单 26 个）。
  final LogUpstreamCode? upstreamCode;

  /// 可选：耗时毫秒（规范化为 0–3600000）。
  final int? durationMs;

  /// 可选：已重试次数（规范化为 null 或 1–100）。
  final int? retryCount;

  /// 可选：固定错误类别。
  final LogErrorCategory? errorCategory;

  /// 可选：运行平台。
  final LogPlatform? platform;

  /// 可选：应用版本号（`x.y.z+b`）。
  final String? appVersion;

  /// `APP_STARTED`：应用首帧完成，固定 `info`。
  factory LogEvent.appStarted({
    DateTime? timestamp,
    int? durationMs,
    LogPlatform? platform,
    String? appVersion,
  }) {
    return _build(
      code: LogCode.appStarted,
      level: LogLevel.info,
      timestamp: timestamp,
      durationMs: durationMs,
      platform: platform,
      appVersion: appVersion,
    );
  }

  /// `BOOT_FAILED`：启动装配失败；`level` 只允许 `error`/`fatal`；
  /// `errorCategory` 必填。
  factory LogEvent.bootFailed({
    required LogLevel level,
    required LogErrorCategory errorCategory,
    DateTime? timestamp,
    int? durationMs,
    LogPlatform? platform,
    String? appVersion,
  }) {
    return _build(
      code: LogCode.bootFailed,
      level: level,
      timestamp: timestamp,
      durationMs: durationMs,
      errorCategory: errorCategory,
      platform: platform,
      appVersion: appVersion,
    );
  }

  /// `HTTP_COMPLETED`：一次 HTTP 逻辑请求结束；`level` 只允许
  /// `info`/`warn`/`error`；`requestId`、`statusCode`、`durationMs` 必填。
  factory LogEvent.httpCompleted({
    required LogLevel level,
    required String requestId,
    required int statusCode,
    required int durationMs,
    DateTime? timestamp,
    String? taskId,
    LogUpstreamCode? upstreamCode,
    int? retryCount,
    LogErrorCategory? errorCategory,
  }) {
    return _build(
      code: LogCode.httpCompleted,
      level: level,
      timestamp: timestamp,
      requestId: requestId,
      taskId: taskId,
      statusCode: statusCode,
      upstreamCode: upstreamCode,
      durationMs: durationMs,
      retryCount: retryCount,
      errorCategory: errorCategory,
    );
  }

  /// `SOURCE_FAILED`：书源操作失败；`level` 只允许 `warn`/`error`；
  /// `taskId`、`errorCategory` 必填。
  factory LogEvent.sourceFailed({
    required LogLevel level,
    required String taskId,
    required LogErrorCategory errorCategory,
    DateTime? timestamp,
    String? requestId,
    LogUpstreamCode? upstreamCode,
    int? durationMs,
    int? retryCount,
  }) {
    return _build(
      code: LogCode.sourceFailed,
      level: level,
      timestamp: timestamp,
      requestId: requestId,
      taskId: taskId,
      upstreamCode: upstreamCode,
      durationMs: durationMs,
      retryCount: retryCount,
      errorCategory: errorCategory,
    );
  }

  /// `PARSE_FAILED`：规则/正文解析失败；`level` 只允许 `warn`/`error`；
  /// `taskId`、`errorCategory` 必填。
  factory LogEvent.parseFailed({
    required LogLevel level,
    required String taskId,
    required LogErrorCategory errorCategory,
    DateTime? timestamp,
    String? requestId,
    LogUpstreamCode? upstreamCode,
    int? durationMs,
  }) {
    return _build(
      code: LogCode.parseFailed,
      level: level,
      timestamp: timestamp,
      requestId: requestId,
      taskId: taskId,
      upstreamCode: upstreamCode,
      durationMs: durationMs,
      errorCategory: errorCategory,
    );
  }

  /// `JS_FAILED`：JS 规则/脚本执行失败；`level` 只允许 `warn`/`error`；
  /// `taskId`、`errorCategory` 必填。
  factory LogEvent.jsFailed({
    required LogLevel level,
    required String taskId,
    required LogErrorCategory errorCategory,
    DateTime? timestamp,
    String? requestId,
    LogUpstreamCode? upstreamCode,
    int? durationMs,
  }) {
    return _build(
      code: LogCode.jsFailed,
      level: level,
      timestamp: timestamp,
      requestId: requestId,
      taskId: taskId,
      upstreamCode: upstreamCode,
      durationMs: durationMs,
      errorCategory: errorCategory,
    );
  }

  /// `UI_STALL`：主线程帧卡顿，固定 `warn`；`durationMs` 必填。
  factory LogEvent.uiStall({
    required int durationMs,
    DateTime? timestamp,
    LogPlatform? platform,
    String? appVersion,
  }) {
    return _build(
      code: LogCode.uiStall,
      level: LogLevel.warn,
      timestamp: timestamp,
      durationMs: durationMs,
      platform: platform,
      appVersion: appVersion,
    );
  }

  /// `UNHANDLED_ERROR`：未捕获异常；`level` 只允许 `error`/`fatal`；
  /// `errorCategory` 必填。
  factory LogEvent.unhandledError({
    required LogLevel level,
    required LogErrorCategory errorCategory,
    DateTime? timestamp,
    String? requestId,
    String? taskId,
    LogUpstreamCode? upstreamCode,
    LogPlatform? platform,
    String? appVersion,
  }) {
    return _build(
      code: LogCode.unhandledError,
      level: level,
      timestamp: timestamp,
      requestId: requestId,
      taskId: taskId,
      upstreamCode: upstreamCode,
      errorCategory: errorCategory,
      platform: platform,
      appVersion: appVersion,
    );
  }

  /// 校验并构造（所有工厂与 [fromJson] 共用的唯一校验入口）。
  static LogEvent _build({
    required LogCode code,
    required LogLevel level,
    DateTime? timestamp,
    String? requestId,
    String? taskId,
    int? statusCode,
    LogUpstreamCode? upstreamCode,
    int? durationMs,
    int? retryCount,
    LogErrorCategory? errorCategory,
    LogPlatform? platform,
    String? appVersion,
  }) {
    if (!code.allowedLevels.contains(level)) {
      throw const LogValidationException('level_not_allowed_for_code');
    }
    final provided = <LogField, Object?>{
      LogField.requestId: requestId,
      LogField.taskId: taskId,
      LogField.statusCode: statusCode,
      LogField.upstreamCode: upstreamCode,
      LogField.durationMs: durationMs,
      LogField.retryCount: retryCount,
      LogField.errorCategory: errorCategory,
      LogField.platform: platform,
      LogField.appVersion: appVersion,
    };
    for (final entry in provided.entries) {
      if (entry.value != null && !code.allowedFields.contains(entry.key)) {
        throw LogValidationException(
          'field_not_allowed_for_code:${entry.key.name}',
        );
      }
    }
    for (final field in code.requiredFields) {
      if (provided[field] == null) {
        throw LogValidationException('missing_required_field:${field.name}');
      }
    }
    if (requestId != null && !isValidLogRequestId(requestId)) {
      throw const LogValidationException('invalid_request_id');
    }
    if (taskId != null && !isValidLogTaskId(taskId)) {
      throw const LogValidationException('invalid_task_id');
    }
    if (statusCode != null &&
        statusCode != 0 &&
        (statusCode < 100 || statusCode > 599)) {
      throw const LogValidationException('invalid_status_code');
    }
    if (appVersion != null && !isValidLogAppVersion(appVersion)) {
      throw const LogValidationException('invalid_app_version');
    }
    if (durationMs != null && durationMs < 0) {
      throw const LogValidationException('invalid_duration_ms');
    }
    final int? normalizedDuration = durationMs == null
        ? null
        : durationMs > logMaxDurationMs
        ? logMaxDurationMs
        : durationMs;
    final int? normalizedRetry = retryCount == null || retryCount < 1
        ? null
        : retryCount > logMaxRetryCount
        ? logMaxRetryCount
        : retryCount;
    final normalizedTimestamp = _normalizeTimestamp(timestamp);
    return LogEvent._(
      code: code,
      level: level,
      timestamp: normalizedTimestamp,
      requestId: requestId,
      taskId: taskId,
      statusCode: statusCode,
      upstreamCode: upstreamCode,
      durationMs: normalizedDuration,
      retryCount: normalizedRetry,
      errorCategory: errorCategory,
      platform: platform,
      appVersion: appVersion,
    );
  }

  /// 严格解析：未知/不允许的键、缺必填、非法枚举/格式、`schemaVersion != 1`
  /// 一律抛 [LogValidationException]（整条无效，用于写入前重建与导出二次校验）。
  ///
  /// 注意：这里不采用“读取方忽略未知键”的宽容模式；需要宽容读取的外部读取方
  /// 应自行过滤，本方法只服务白名单校验。
  static LogEvent fromJson(Map<String, Object?> json) {
    final code = LogCode.tryParse(json['code']);
    if (code == null) {
      throw const LogValidationException('invalid_code');
    }
    final allowedKeys = <String>{
      'schemaVersion',
      'timestamp',
      'level',
      'module',
      'code',
      for (final field in code.allowedFields) field.name,
    };
    for (final key in json.keys) {
      if (!allowedKeys.contains(key)) {
        throw const LogValidationException('unknown_or_disallowed_field');
      }
    }
    final schemaVersionRaw = json['schemaVersion'];
    if (schemaVersionRaw is! int || schemaVersionRaw != logSchemaVersion) {
      throw const LogValidationException('invalid_schema_version');
    }
    final module = LogModule.tryParse(json['module']);
    if (module == null || module != code.fixedModule) {
      throw const LogValidationException('invalid_module');
    }
    final level = LogLevel.tryParse(json['level']);
    if (level == null) {
      throw const LogValidationException('invalid_level');
    }
    final timestampRaw = json['timestamp'];
    if (timestampRaw is! String || !_fullMatch(_timestampPattern, timestampRaw)) {
      throw const LogValidationException('invalid_timestamp');
    }
    final DateTime parsed;
    try {
      parsed = DateTime.parse(timestampRaw);
    } on FormatException {
      throw const LogValidationException('invalid_timestamp');
    }
    if (_formatTimestamp(parsed.toUtc()) != timestampRaw) {
      throw const LogValidationException('invalid_timestamp');
    }
    return _build(
      code: code,
      level: level,
      timestamp: parsed,
      requestId: _readString(json, LogField.requestId),
      taskId: _readString(json, LogField.taskId),
      statusCode: _readInt(json, LogField.statusCode),
      upstreamCode: _readUpstreamCode(json),
      durationMs: _readInt(json, LogField.durationMs),
      retryCount: _readInt(json, LogField.retryCount),
      errorCategory: _readErrorCategory(json),
      platform: _readPlatform(json),
      appVersion: _readString(json, LogField.appVersion),
    );
  }

  /// 宽容包装：非法输入返回 null，不抛出。
  static LogEvent? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final map = <String, Object?>{};
    for (final entry in json.entries) {
      final key = entry.key;
      if (key is! String) return null;
      map[key] = entry.value;
    }
    try {
      return fromJson(map);
    } on LogValidationException {
      return null;
    } on Object {
      return null;
    }
  }

  /// 解析一行 JSONL（允许行尾换行）；失败返回 null，不抛出。
  static LogEvent? tryParseJsonLine(String line) {
    try {
      final decoded = jsonDecode(line);
      return tryFromJson(decoded);
    } on Object {
      return null;
    }
  }

  static String? _readString(Map<String, Object?> json, LogField field) {
    if (!json.containsKey(field.name)) return null;
    final value = json[field.name];
    if (value is String) return value;
    throw LogValidationException('invalid_field:${field.name}');
  }

  static int? _readInt(Map<String, Object?> json, LogField field) {
    if (!json.containsKey(field.name)) return null;
    final value = json[field.name];
    if (value is int) return value;
    throw LogValidationException('invalid_field:${field.name}');
  }

  static LogUpstreamCode? _readUpstreamCode(Map<String, Object?> json) {
    final raw = _readString(json, LogField.upstreamCode);
    if (raw == null) return null;
    final parsed = LogUpstreamCode.tryParse(raw);
    if (parsed == null) {
      throw const LogValidationException('invalid_field:upstreamCode');
    }
    return parsed;
  }

  static LogErrorCategory? _readErrorCategory(Map<String, Object?> json) {
    final raw = _readString(json, LogField.errorCategory);
    if (raw == null) return null;
    final parsed = LogErrorCategory.tryParse(raw);
    if (parsed == null) {
      throw const LogValidationException('invalid_field:errorCategory');
    }
    return parsed;
  }

  static LogPlatform? _readPlatform(Map<String, Object?> json) {
    final raw = _readString(json, LogField.platform);
    if (raw == null) return null;
    final parsed = LogPlatform.tryParse(raw);
    if (parsed == null) {
      throw const LogValidationException('invalid_field:platform');
    }
    return parsed;
  }

  static DateTime _normalizeTimestamp(DateTime? input) {
    final utc = (input ?? DateTime.now()).toUtc();
    if (utc.year < 0 || utc.year > 9999) {
      throw const LogValidationException('timestamp_out_of_range');
    }
    return DateTime.utc(
      utc.year,
      utc.month,
      utc.day,
      utc.hour,
      utc.minute,
      utc.second,
      utc.millisecond,
    );
  }

  static String _pad(int value, int width) =>
      value.toString().padLeft(width, '0');

  static String _formatTimestamp(DateTime utc) {
    return '${_pad(utc.year, 4)}-${_pad(utc.month, 2)}-${_pad(utc.day, 2)}'
        'T${_pad(utc.hour, 2)}:${_pad(utc.minute, 2)}:${_pad(utc.second, 2)}'
        '.${_pad(utc.millisecond, 3)}Z';
  }

  /// 契约字段的 JSON 对象：键按字典序、null 不写键、值为原始类型。
  ///
  /// 每次返回一个新的有序 Map；修改它不影响事件本身。
  Map<String, Object> toJson() {
    final raw = <String, Object>{
      'schemaVersion': logSchemaVersion,
      'timestamp': _formatTimestamp(timestamp),
      'level': level.wireName,
      'module': module.wireName,
      'code': code.wireName,
    };
    if (requestId != null) raw['requestId'] = requestId!;
    if (taskId != null) raw['taskId'] = taskId!;
    if (statusCode != null) raw['statusCode'] = statusCode!;
    if (upstreamCode != null) raw['upstreamCode'] = upstreamCode!.wireName;
    if (durationMs != null) raw['durationMs'] = durationMs!;
    if (retryCount != null) raw['retryCount'] = retryCount!;
    if (errorCategory != null) raw['errorCategory'] = errorCategory!.wireName;
    if (platform != null) raw['platform'] = platform!.wireName;
    if (appVersion != null) raw['appVersion'] = appVersion!;
    return SplayTreeMap<String, Object>.from(raw);
  }

  /// 序列化为单行 JSONL 文本（字典序键、紧凑、以 `\n` 结尾、无 BOM）。
  ///
  /// 序列化后单行（含行尾 `\n`）的 UTF-8 字节数超过 [logMaxLineBytes] 时抛出
  /// [LogValidationException]（整条拒写，不做字段截断）。
  String toJsonLine() {
    final line = '${jsonEncode(toJson())}\n';
    if (utf8.encode(line).length > logMaxLineBytes) {
      throw const LogValidationException('line_exceeds_max_bytes');
    }
    return line;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LogEvent &&
        other.code == code &&
        other.level == level &&
        other.timestamp == timestamp &&
        other.requestId == requestId &&
        other.taskId == taskId &&
        other.statusCode == statusCode &&
        other.upstreamCode == upstreamCode &&
        other.durationMs == durationMs &&
        other.retryCount == retryCount &&
        other.errorCategory == errorCategory &&
        other.platform == platform &&
        other.appVersion == appVersion;
  }

  @override
  int get hashCode => Object.hash(
    code,
    level,
    timestamp,
    requestId,
    taskId,
    statusCode,
    upstreamCode,
    durationMs,
    retryCount,
    errorCategory,
    platform,
    appVersion,
  );

  @override
  String toString() => 'LogEvent(${code.wireName}, ${level.wireName})';
}
