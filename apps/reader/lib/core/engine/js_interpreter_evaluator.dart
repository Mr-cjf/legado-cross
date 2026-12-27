/// 基于纯 Dart `js_interpreter` 的 [JsEvaluator] 实现。
///
/// 只提供 Legado JS 规则的最小执行能力：
/// - 全局 `result`（当前规则内容）、`baseUrl`、`sourceKey`；
/// - `java.log(...)` 日志桥，写入 [JsEvaluationResult.logs]；
/// - 模板 `{{表达式}}` 转为 JS 模板字符串求值。
///
/// 不实现 `java.*` 宿主调用、`source.*` 书源变量、网络访问或定时器；
/// 脚本触发未实现的宿主能力时以 `E_JS_EXCEPTION` 诊断返回。
library;

import 'dart:convert';

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import 'js_evaluator.dart';

const Object _unset = Object();

class JsInterpreterEvaluator implements JsEvaluator {
  const JsInterpreterEvaluator();

  /// 单条脚本的最大长度（字符）。
  static const int maxScriptLength = 65536;

  /// 单次求值结果的最大总长度（字符）。
  static const int maxOutputLength = 262144;

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    final logs = <String>[];
    final stopwatch = Stopwatch()..start();
    if (script.length > maxScriptLength) {
      return JsEvaluationResult(
        diagnostics: <JsDiagnostic>[
          JsDiagnostic(
            code: RuleDiagnosticCode.resourceLimit,
            message: '[js] 脚本超出长度上限（$maxScriptLength）',
            capability: 'js',
            elapsedMs: stopwatch.elapsedMilliseconds,
          ),
        ],
      );
    }

    final interpreter = JSInterpreter();
    interpreter.setGlobal('result', _contentText(content));
    interpreter.setGlobal('baseUrl', context.baseUrl);
    interpreter.setGlobal('sourceKey', context.sourceKey ?? '');
    interpreter.setGlobal('java', <String, dynamic>{'log': _logBridge(logs)});

    final code = asTemplate ? _templateToJs(script) : script;
    dynamic value;
    try {
      value = interpreter.evalToDart(code);
    } on JSSyntaxError catch (error) {
      if (!asTemplate && _isTopLevelReturn(error)) {
        // Legado 的 Rhino 脚本允许顶层 `return`；js_interpreter 只允许
        // 函数内 return，这里包一层 IIFE 重试。
        try {
          value = interpreter.evalToDart('(function(){\n$script\n})()');
        } catch (retryError) {
          return _failure(logs, retryError, stopwatch);
        }
      } else {
        return _failure(logs, error, stopwatch);
      }
    } catch (error) {
      return _failure(logs, error, stopwatch);
    }

    final values = _toValues(value);
    final totalLength = values.fold<int>(0, (sum, v) => sum + v.length);
    if (totalLength > maxOutputLength) {
      return JsEvaluationResult(
        logs: logs,
        diagnostics: <JsDiagnostic>[
          JsDiagnostic(
            code: RuleDiagnosticCode.resourceLimit,
            message: '[js] 求值结果超出长度上限（$maxOutputLength）',
            capability: 'js',
            elapsedMs: stopwatch.elapsedMilliseconds,
          ),
        ],
      );
    }
    return JsEvaluationResult(values: values, logs: logs);
  }

  static bool _isTopLevelReturn(JSSyntaxError error) =>
      error.toString().contains('Return statement outside function');

  static JsEvaluationResult _failure(
    List<String> logs,
    Object error,
    Stopwatch stopwatch,
  ) {
    final message = '[js] JS 执行失败: $error';
    return JsEvaluationResult(
      logs: <String>[...logs, message],
      diagnostics: <JsDiagnostic>[
        JsDiagnostic(
          code: RuleDiagnosticCode.jsException,
          message: message,
          capability: 'js',
          elapsedMs: stopwatch.elapsedMilliseconds,
        ),
      ],
    );
  }

  static String _contentText(Object? content) {
    if (content == null) return '';
    if (content is String) return content;
    try {
      return jsonEncode(content);
    } catch (_) {
      return content.toString();
    }
  }

  /// `java.log(...)` 日志桥：按调用顺序收集参数并格式化。
  static dynamic _logBridge(List<String> logs) {
    dynamic log([
      dynamic a = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
      dynamic e = _unset,
      dynamic f = _unset,
      dynamic g = _unset,
      dynamic h = _unset,
    ]) {
      final parts = <String>[];
      for (final arg in <dynamic>[a, b, c, d, e, f, g, h]) {
        if (identical(arg, _unset)) break;
        parts.add(_stringifyValue(arg));
      }
      logs.add(parts.join(' '));
      return null;
    }

    return log;
  }

  /// 把含 `{{表达式}}` 的规则模板转为 JS 模板字符串；无模板时按普通脚本执行。
  static String _templateToJs(String template) {
    if (!template.contains('{{')) return template;
    final buffer = StringBuffer('`');
    var last = 0;
    for (final match in RegExp(r'\{\{([\s\S]*?)\}\}').allMatches(template)) {
      buffer.write(_escapeTemplateText(template.substring(last, match.start)));
      buffer.write(r'${');
      buffer.write(match.group(1)!.trim());
      buffer.write('}');
      last = match.end;
    }
    buffer.write(_escapeTemplateText(template.substring(last)));
    buffer.write('`');
    return buffer.toString();
  }

  static String _escapeTemplateText(String text) => text
      .replaceAll(r'\', r'\\')
      .replaceAll('`', r'\`')
      .replaceAll(r'${', r'\${');

  static List<String> _toValues(dynamic value) {
    if (value == null) return const <String>[];
    if (value is String) {
      return value.isEmpty ? const <String>[] : <String>[value];
    }
    if (value is num) return <String>[_formatNumber(value)];
    if (value is bool) return <String>[value ? 'true' : 'false'];
    if (value is List) {
      final out = <String>[];
      for (final item in value) {
        out.addAll(_toValues(item));
      }
      return out;
    }
    if (value is Map) {
      final normalized = <String, dynamic>{};
      for (final entry in value.entries) {
        normalized[entry.key.toString()] = _normalizeJson(entry.value);
      }
      try {
        return <String>[jsonEncode(normalized)];
      } catch (_) {
        return <String>[normalized.toString()];
      }
    }
    return <String>[_stringifyValue(value)];
  }

  static dynamic _normalizeJson(dynamic value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is List) return value.map(_normalizeJson).toList();
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _normalizeJson(entry.value),
      };
    }
    return value.toString();
  }

  static String _stringifyValue(dynamic value) {
    if (value == null) return 'null';
    if (value is String) return value;
    if (value is num) return _formatNumber(value);
    if (value is bool) return value ? 'true' : 'false';
    if (value is List || value is Map) {
      try {
        return jsonEncode(_normalizeJson(value));
      } catch (_) {
        return value.toString();
      }
    }
    return value.toString();
  }

  /// JS 数字的字符串形式：整数不带 `.0`（`1.0` → `1`），与 JS `String(n)` 一致。
  static String _formatNumber(num value) {
    if (value.isNaN) return 'NaN';
    if (value.isInfinite) return value > 0 ? 'Infinity' : '-Infinity';
    if (value == value.truncateToDouble()) return value.toInt().toString();
    return value.toString();
  }
}
