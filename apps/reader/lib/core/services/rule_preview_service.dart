/// 离线静态规则试跑服务。
///
/// 面向调试界面的「规则试跑」：只做纯静态求值（不联网、不调用 JS 引擎、
/// 不触碰宿主能力），对输入长度与规则内容做前置校验，并把引擎诊断投影为
/// 白名单结构，避免把正文、规则原文或原始异常带到界面与日志。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import '../contracts/rule_engine.dart';
import '../engine/default_rule_engine.dart';

/// 试跑结果中的一条诊断（白名单投影）。
///
/// [code] 只取 [RuleDiagnosticCode] 白名单值或试跑服务自身错误码；
/// [field] 是经过白名单过滤的规则字段名；[message] 是固定安全文案，
/// 不包含原始异常、页面正文或规则原文。
class RulePreviewDiagnostic {
  const RulePreviewDiagnostic({
    required this.code,
    required this.field,
    required this.message,
  });

  /// 错误码（白名单）。
  final String code;

  /// 规则字段名（白名单过滤后的安全形式）。
  final String field;

  /// 固定安全文案。
  final String message;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'field': field,
    'message': message,
  };
}

/// 单次离线静态试跑的结果。
class RulePreviewResult {
  const RulePreviewResult({
    required this.ok,
    this.errorCode,
    this.message,
    this.count = 0,
    this.matchType = RulePreviewService.matchTypeEmpty,
    this.length = 0,
    this.valuesPreview = const <String>[],
    this.diagnostics = const <RulePreviewDiagnostic>[],
  });

  /// 是否成功（无错误码）。
  final bool ok;

  /// 失败时的错误码；成功为 null。
  final String? errorCode;

  /// 失败时的固定安全文案；成功为 null。
  final String? message;

  /// 命中结果总数（不受预览截断影响）。
  final int count;

  /// 结果形态：`empty` | `string` | `list`。
  final String matchType;

  /// 全部命中结果的字符总数（原始长度，不受预览截断影响）。
  final int length;

  /// 结果预览（每条最多 200 字符，最多 [RulePreviewService.maxPreviewValues] 条）。
  final List<String> valuesPreview;

  /// 白名单投影后的诊断列表。
  final List<RulePreviewDiagnostic> diagnostics;

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'errorCode': errorCode,
    'message': message,
    'count': count,
    'matchType': matchType,
    'length': length,
    'valuesPreview': valuesPreview,
    'diagnostics': diagnostics
        .map((RulePreviewDiagnostic d) => d.toJson())
        .toList(growable: false),
  };
}

/// 离线静态规则试跑服务。
///
/// 只使用 [DefaultRuleEngine] 的纯 Dart 静态求值路径：不联网、不调用 JS
/// 引擎、不注册宿主能力；含 JS 语法（`<js`、`@js:`、`@js `、结尾 `@js`、`{{`）
/// 的规则直接拒绝。
class RulePreviewService {
  const RulePreviewService();

  /// 页面 HTML 的 UTF-8 字节上限（256 KiB）。
  static const int maxHtmlBytes = 256 * 1024;

  /// 规则文本的 UTF-8 字节上限（8 KiB）。
  static const int maxRuleLength = 8 * 1024;

  /// 单次试跑的超时时间。
  static const Duration previewTimeout = Duration(seconds: 2);

  /// 结果预览的最大条数（[RulePreviewResult.count] 仍为完整总数）。
  static const int maxPreviewValues = 50;

  /// 单条预览的最大长度（含省略号）。
  static const int maxPreviewValueLength = 200;

  /// 规则字段名白名单过滤后的最大长度。
  static const int maxFieldLength = 64;

  /// 参数无效（空规则/空内容、规则超长、mode 非法等）。
  static const String errorInvalidArgument = 'E_INVALID_ARGUMENT';

  /// 页面内容超过 [maxHtmlBytes]。
  static const String errorInputTooLarge = 'E_INPUT_TOO_LARGE';

  /// 规则含 JS 语法，静态试跑不执行。
  static const String errorJsNotSupported = 'E_JS_NOT_SUPPORTED';

  /// 试跑超时。
  static const String errorTimeout = RuleDiagnosticCode.timeout;

  /// 试跑执行失败（未预期异常或未知错误码）。
  static const String errorPreviewFailed = 'E_PREVIEW_FAILED';

  /// 结果形态：无命中。
  static const String matchTypeEmpty = 'empty';

  /// 结果形态：单值（`mode` 为 `first` 且非空）。
  static const String matchTypeString = 'string';

  /// 结果形态：列表（`mode` 为 `all` 且非空）。
  static const String matchTypeList = 'list';

  static const Set<String> _diagnosticCodeWhitelist = <String>{
    RuleDiagnosticCode.capabilityUnsupported,
    RuleDiagnosticCode.classUnsupported,
    RuleDiagnosticCode.memberUnsupported,
    RuleDiagnosticCode.overloadNotFound,
    RuleDiagnosticCode.permissionDenied,
    RuleDiagnosticCode.jsException,
    RuleDiagnosticCode.http,
    RuleDiagnosticCode.riskControl,
    RuleDiagnosticCode.crypto,
    RuleDiagnosticCode.storage,
    RuleDiagnosticCode.resourceLimit,
    RuleDiagnosticCode.timeout,
    RuleDiagnosticCode.budgetExceeded,
    RuleDiagnosticCode.hostTimeout,
    RuleDiagnosticCode.cancelled,
    RuleDiagnosticCode.ruleMissing,
    RuleDiagnosticCode.noMatch,
  };

  static const Map<String, String> _safeMessages = <String, String>{
    errorInvalidArgument: '规则试跑参数无效：规则或页面内容为空，或超出长度限制',
    errorInputTooLarge: '页面内容超过 256 KiB，已拒绝试跑',
    errorJsNotSupported: '规则包含 JS 语法，离线静态试跑不支持执行 JS',
    errorTimeout: '规则试跑超过 2 秒，已终止',
    errorPreviewFailed: '规则试跑失败，未返回可用结果',
    RuleDiagnosticCode.capabilityUnsupported: '规则依赖当前静态试跑未接入的能力，未执行',
    RuleDiagnosticCode.classUnsupported: '规则依赖当前静态试跑未接入的宿主类',
    RuleDiagnosticCode.memberUnsupported: '规则依赖当前静态试跑未接入的宿主成员',
    RuleDiagnosticCode.overloadNotFound: '规则调用的宿主成员重载不存在',
    RuleDiagnosticCode.permissionDenied: '规则访问的宿主能力权限不足',
    RuleDiagnosticCode.jsException: '规则中的 JS 执行失败',
    RuleDiagnosticCode.http: '规则内的网络请求失败（静态试跑不联网）',
    RuleDiagnosticCode.riskControl: '规则内的请求触发站点风控',
    RuleDiagnosticCode.crypto: '规则中的加解密能力执行失败',
    RuleDiagnosticCode.storage: '规则中的存储能力执行失败',
    RuleDiagnosticCode.resourceLimit: '规则求值超出资源限制',
    RuleDiagnosticCode.budgetExceeded: '规则求值预算耗尽',
    RuleDiagnosticCode.hostTimeout: '规则调用的宿主能力超时',
    RuleDiagnosticCode.cancelled: '规则求值被取消',
    RuleDiagnosticCode.ruleMissing: '未配置该规则字段',
    RuleDiagnosticCode.noMatch: '规则已执行但没有匹配结果',
  };

  /// 对 [rule] 在 [html] 上做一次离线静态试跑。
  ///
  /// - [rule]：Legado 规则字符串；空或超过 [maxRuleLength] 字节返回
  ///   [errorInvalidArgument]；含 `<js`、`@js:`、`@js `、结尾 `@js`、`{{` 返回
  ///   [errorJsNotSupported]。
  /// - [field]：规则字段名（如 `name`、`bookList`），诊断中只保留白名单字符。
  /// - [html]：页面内容；空返回 [errorInvalidArgument]，UTF-8 超过
  ///   [maxHtmlBytes] 返回 [errorInputTooLarge]。
  /// - [baseUrl]：相对地址解析基准，默认空字符串。
  /// - [mode]：`first`（默认，单值）或 `all`（列表）；其它值返回
  ///   [errorInvalidArgument]。
  ///
  /// 求值在后台 isolate 中进行（不支持 isolate 的平台退化为当前 isolate），
  /// 超过 [previewTimeout] 返回 [errorTimeout]，未预期异常返回
  /// [errorPreviewFailed]。任何失败都不会把原始异常、正文或规则原文带出。
  /// 超时后后台 isolate 会被立即 kill，不再继续占用 CPU。
  Future<RulePreviewResult> preview({
    required String rule,
    required String field,
    required String html,
    String? baseUrl,
    String? mode,
  }) async {
    final safeField = _sanitizeField(field);
    if (rule.trim().isEmpty || html.trim().isEmpty) {
      return _failure(errorInvalidArgument, safeField);
    }
    if (utf8.encode(rule).length > maxRuleLength) {
      return _failure(errorInvalidArgument, safeField);
    }
    if (utf8.encode(html).length > maxHtmlBytes) {
      return _failure(errorInputTooLarge, safeField);
    }
    if (_containsJsSyntax(rule)) {
      return _failure(errorJsNotSupported, safeField);
    }
    final resultMode = _parseMode(mode);
    if (resultMode == null) {
      return _failure(errorInvalidArgument, safeField);
    }
    final request = RuleRequest(
      rule: rule,
      content: html,
      context: RuleContext(baseUrl: baseUrl ?? ''),
      mode: resultMode,
    );
    try {
      final response = await _evaluate(request);
      return _fromResponse(response, safeField, resultMode);
    } on TimeoutException {
      return _failure(errorTimeout, safeField);
    } catch (_) {
      return _failure(errorPreviewFailed, safeField);
    }
  }

  /// 在后台 isolate 中执行静态求值；平台不支持 isolate 时退化为当前 isolate。
  ///
  /// 只传递纯 Dart 的 [RuleRequest]（不含 JS 求值器、宿主能力或会话对象），
  /// 在 isolate 内新建 [DefaultRuleEngine]，因此求值无共享可变状态。
  /// 使用 [Isolate.spawn] 而非 [Isolate.run]，超时后可立即 kill 后台 isolate。
  Future<RuleResponse> _evaluate(RuleRequest request) async {
    final resultPort = ReceivePort();
    final Isolate isolate;
    try {
      isolate = await Isolate.spawn<_PreviewTask>(
        _runPreviewTask,
        _PreviewTask(request: request, sendPort: resultPort.sendPort),
      );
    } on UnsupportedError {
      resultPort.close();
      return DefaultRuleEngine().evaluate(request).timeout(previewTimeout);
    }
    final completer = Completer<RuleResponse>();
    final subscription = resultPort.listen((Object? message) {
      if (completer.isCompleted) return;
      if (message is RuleResponse) {
        completer.complete(message);
      } else {
        // isolate 内求值抛错时回传 null（原始异常不外传）。
        completer.completeError(StateError('规则试跑 isolate 未返回结果'));
      }
    });
    final timer = Timer(previewTimeout, () {
      if (completer.isCompleted) return;
      // 立即终止后台 isolate，避免灾难性正则回溯等继续占用 CPU。
      isolate.kill(priority: Isolate.immediate);
      completer.completeError(TimeoutException('规则试跑超时', previewTimeout));
    });
    try {
      return await completer.future;
    } finally {
      timer.cancel();
      await subscription.cancel();
      resultPort.close();
    }
  }

  RulePreviewResult _fromResponse(
    RuleResponse response,
    String field,
    RuleResultMode mode,
  ) {
    final values = response.values;
    final diagnostics = <RulePreviewDiagnostic>[];
    for (final diagnostic in response.diagnostics) {
      final code = _safeDiagnosticCode(diagnostic.code);
      diagnostics.add(
        RulePreviewDiagnostic(
          code: code,
          field: field,
          message: _messageFor(code),
        ),
      );
    }

    String? errorCode;
    final outcome = response.outcome;
    if (outcome != RuleOutcome.matched && outcome != RuleOutcome.noMatch) {
      String? firstErrorCode;
      for (final diagnostic in response.diagnostics) {
        if (RuleDiagnosticCode.isError(diagnostic.code)) {
          firstErrorCode = _safeDiagnosticCode(diagnostic.code);
          break;
        }
      }
      errorCode = firstErrorCode ?? _outcomeErrorCode(outcome);
    }

    final previews = <String>[];
    for (final value in values) {
      if (previews.length >= maxPreviewValues) break;
      previews.add(_truncatePreview(value));
    }
    var totalLength = 0;
    for (final value in values) {
      totalLength += value.length;
    }
    final matchType = values.isEmpty
        ? matchTypeEmpty
        : (mode == RuleResultMode.all ? matchTypeList : matchTypeString);

    return RulePreviewResult(
      ok: errorCode == null,
      errorCode: errorCode,
      message: errorCode == null ? null : _messageFor(errorCode),
      count: values.length,
      matchType: matchType,
      length: totalLength,
      valuesPreview: previews,
      diagnostics: diagnostics,
    );
  }

  static RulePreviewResult _failure(String code, String field) {
    final message = _messageFor(code);
    return RulePreviewResult(
      ok: false,
      errorCode: code,
      message: message,
      diagnostics: <RulePreviewDiagnostic>[
        RulePreviewDiagnostic(code: code, field: field, message: message),
      ],
    );
  }

  static String _outcomeErrorCode(RuleOutcome outcome) => switch (outcome) {
    RuleOutcome.ruleMissing => RuleDiagnosticCode.ruleMissing,
    RuleOutcome.timeout => errorTimeout,
    RuleOutcome.capabilityUnsupported ||
    RuleOutcome.executionError ||
    RuleOutcome.matched ||
    RuleOutcome.noMatch => errorPreviewFailed,
  };

  static String _safeDiagnosticCode(String code) =>
      _diagnosticCodeWhitelist.contains(code) ? code : errorPreviewFailed;

  static String _messageFor(String code) =>
      _safeMessages[code] ?? _safeMessages[errorPreviewFailed]!;

  /// 规则是否含 JS 语法标记（只判断规则文本，不扫描页面内容）。
  static bool _containsJsSyntax(String rule) {
    final lower = rule.toLowerCase();
    return lower.contains('<js') ||
        lower.contains('@js:') ||
        lower.contains('@js ') ||
        lower.endsWith('@js') ||
        rule.contains('{{');
  }

  static RuleResultMode? _parseMode(String? mode) {
    if (mode == null) return RuleResultMode.first;
    final normalized = mode.trim().toLowerCase();
    if (normalized.isEmpty ||
        normalized == 'first' ||
        normalized == matchTypeString) {
      return RuleResultMode.first;
    }
    if (normalized == 'all' || normalized == matchTypeList) {
      return RuleResultMode.all;
    }
    return null;
  }

  /// 字段名白名单：仅保留 `[A-Za-z0-9_.-]`，最长 [maxFieldLength] 字符。
  static String _sanitizeField(String field) {
    final buffer = StringBuffer();
    for (final unit in field.trim().codeUnits) {
      final allowed =
          (unit >= 0x30 && unit <= 0x39) ||
          (unit >= 0x41 && unit <= 0x5A) ||
          (unit >= 0x61 && unit <= 0x7A) ||
          unit == 0x2E ||
          unit == 0x5F ||
          unit == 0x2D;
      if (!allowed) continue;
      buffer.writeCharCode(unit);
      if (buffer.length >= maxFieldLength) break;
    }
    return buffer.isEmpty ? 'unknown' : buffer.toString();
  }

  /// 截断预览值到 [maxPreviewValueLength] 字符（含末尾省略号），避免切断代理对。
  static String _truncatePreview(String value) {
    if (value.length <= maxPreviewValueLength) return value;
    var end = maxPreviewValueLength - 1;
    if (end > 0) {
      final lastUnit = value.codeUnitAt(end - 1);
      if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) end -= 1;
    }
    return '${value.substring(0, end)}…';
  }
}

/// 传给后台 isolate 的试跑任务（只含纯 Dart 数据）。
class _PreviewTask {
  const _PreviewTask({required this.request, required this.sendPort});

  final RuleRequest request;
  final SendPort sendPort;
}

/// 后台 isolate 入口：静态求值并回传结果；任何异常都以「无结果退出」处理。
Future<void> _runPreviewTask(_PreviewTask task) async {
  try {
    final response = await DefaultRuleEngine().evaluate(task.request);
    task.sendPort.send(response);
  } catch (_) {
    // 原始异常不外传；回传 null，由主 isolate 判定为失败。
    task.sendPort.send(null);
  }
}
