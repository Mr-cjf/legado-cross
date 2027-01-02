/// Legado `java.importScript(url)`：拉取远程脚本并在当前解释器执行。
///
/// 契约（当前实现策略，非上游源码复制）：
/// - 复用 [JsHttpBridge] 的受限 GET（仅公网 HTTP(S) 目标、逐跳重定向校验、
///   超时与响应大小上限）；未注入 HTTP 桥（无安全上下文）时上报
///   `E_CAPABILITY_UNSUPPORTED` 并返回 null，不降级为无校验网络访问。
/// - 拉取到的脚本先经 [JsLibraryScope.wrap] 静态预检与保留名检查（只接受
///   有名同步函数声明与受限字面量绑定，有界长度/个数），不通过时上报
///   `E_CAPABILITY_UNSUPPORTED` 并返回 null；预检通过后按原始源码在当前
///   解释器全局作用域同步执行（与书源 jsLib 注入口径一致），返回执行结果。
/// - 单次求值最多调用 [maxCallsPerEvaluation] 次，脚本长度不超过
///   [maxScriptLength] 字符；超限按 `E_RESOURCE_LIMIT` 拒绝。
/// - 执行失败（脚本异常、全局重复声明等）上报 `E_JS_EXCEPTION` 并返回 null，
///   不重放脚本、不回显异常原文。
/// - 每次成功预检并执行都会调用 `onImported`，求值器据此在本次求值结束后
///   剔除解释器缓存条目，避免远程脚本声明的全局名污染后续求值。
/// - 脱敏诊断：`onError` 只收到 `(错误码, 固定成员名)`，不含 URL 与脚本内容。
library;

import 'dart:async';

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import 'js_execution_context.dart';
import 'js_http_bridge.dart';
import 'js_library_scope.dart';

class JsImportScriptBridge {
  JsImportScriptBridge({
    required this.execution,
    required this.onError,
    required this.onImported,
    this.httpBridge,
    this.maxCallsPerEvaluation = defaultMaxCallsPerEvaluation,
    this.maxScriptLength = defaultMaxScriptLength,
    this.maxUrlLength = defaultMaxUrlLength,
  });

  /// 每次求值允许的 `importScript` 调用次数上限。
  static const int defaultMaxCallsPerEvaluation = 8;

  /// 远程脚本的最大长度（字符，与 `JsLibraryScope.maxLibraryLength` 一致）。
  static const int defaultMaxScriptLength = JsLibraryScope.maxLibraryLength;

  /// 单个 URL 的最大长度（字符）。
  static const int defaultMaxUrlLength = 8192;

  /// 本次求值的共享执行预算。
  final JsExecutionContext execution;

  /// 脱敏诊断回调：只收到 `(错误码, 固定成员名)`。
  final void Function(String code, String member) onError;

  /// 远程脚本成功预检并执行时的通知（求值器据此剔除解释器缓存条目）。
  final void Function() onImported;

  /// 本次求值的受限 HTTP 桥；为 null 时按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
  final JsHttpBridge? httpBridge;
  final int maxCallsPerEvaluation;
  final int maxScriptLength;
  final int maxUrlLength;

  int _calls = 0;
  JSRuntime? _runtime;

  /// 作为 [JsAsyncHandler] 绑定到 `java.importScript`。
  Future<Object?> handle(List<Object?> args) async {
    execution.checkActive();
    final runtime = JSRuntime.current ?? _runtime;
    if (runtime != null) _runtime = runtime;
    if (runtime == null) {
      onError(RuleDiagnosticCode.jsException, 'importScript');
      return null;
    }
    if (_calls >= maxCallsPerEvaluation) {
      onError(RuleDiagnosticCode.resourceLimit, 'importScript');
      return null;
    }
    _calls++;
    if (args.length != 1) {
      onError(RuleDiagnosticCode.jsException, 'importScript');
      return null;
    }
    final url = _validUrl(args[0]);
    if (url == null) {
      onError(RuleDiagnosticCode.jsException, 'importScript');
      return null;
    }
    final bridge = httpBridge;
    if (bridge == null) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'importScript');
      return null;
    }
    final Uri target;
    try {
      target = bridge.resolve(url);
    } on JsHttpBridgeException catch (error) {
      onError(error.diagnosticCode, 'importScript');
      return null;
    }
    final SourceResponse response;
    try {
      response = await bridge.fetch(target);
    } on JsHttpBridgeException catch (error) {
      onError(error.diagnosticCode, 'importScript');
      return null;
    } catch (_) {
      onError(RuleDiagnosticCode.http, 'importScript');
      return null;
    }
    if (!response.isSuccess) {
      onError(RuleDiagnosticCode.http, 'importScript');
      return null;
    }
    final source = response.body.trim();
    if (source.isEmpty) {
      onError(RuleDiagnosticCode.jsException, 'importScript');
      return null;
    }
    if (source.length > maxScriptLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'importScript');
      return null;
    }
    final wrapped = JsLibraryScope.wrap(source);
    if (!wrapped.ok || JsLibraryScope.hasReservedIdentifiers(wrapped)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'importScript');
      return null;
    }
    execution.checkActive();
    onImported();
    final previous = JSRuntime.current;
    final changed = !identical(previous, runtime);
    if (changed) JSRuntime.setCurrent(runtime);
    try {
      return runtime.evalCode(source);
    } catch (_) {
      onError(RuleDiagnosticCode.jsException, 'importScript');
      return null;
    } finally {
      if (changed && identical(JSRuntime.current, runtime)) {
        JSRuntime.setCurrent(previous);
      }
    }
  }

  String? _validUrl(dynamic raw) {
    if (raw is! String) return null;
    final url = raw.trim();
    if (url.isEmpty || url.length > maxUrlLength) return null;
    for (var index = 0; index < url.length; index++) {
      final code = url.codeUnitAt(index);
      if (code < 0x20 || code == 0x7f) return null;
    }
    return url;
  }
}
