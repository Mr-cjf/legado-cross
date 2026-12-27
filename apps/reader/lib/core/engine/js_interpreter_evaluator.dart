/// 基于纯 Dart `js_interpreter` 的 [JsEvaluator] 实现。
///
/// 只提供 Legado JS 规则的最小执行能力：
/// - 全局 `result`（当前规则内容）、`baseUrl`、`sourceKey`；
/// - `java.log(...)` 日志桥，写入 [JsEvaluationResult.logs]；
/// - `java.base64Encode` / `java.base64Decode` / `java.encodeURI` 同步桥
///   （见 [buildJsSyncJavaBridge]）；
/// - `cache.getFromMemory` / `cache.putMemory` / `cache.deleteMemory` 内存桥
///   （见 [InMemoryJsHostCache]，按内部 `sourceKey` 分区）；
/// - `source` 只读书源快照（见 [buildJsSourceBridge]，取自 [RuleContext] 的
///   `sourceUrl` / `sourceVariable` / `sourceHeaders`）；
/// - `cookie` 最小桥：`cookie.getCookie(url)`、`cookie.setCookie(url, value)`、
///   `cookie.removeCookie(url)`（仅注入 [cookieStore] 时提供，见 [_cookieBridge]）；
/// - 模板 `{{表达式}}` 转为 JS 模板字符串求值。
///
/// 不实现 `java.ajax` / `java.connect` 等异步或网络类宿主调用、磁盘缓存、
/// WebView、`source.*` 写回与定时器；脚本触发未实现的宿主能力时以
/// `E_JS_EXCEPTION` 诊断返回，宿主桥拒绝的调用以对应错误码进入诊断。
library;

import 'dart:convert';

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import 'in_memory_js_host_cache.dart';
import 'js_evaluator.dart';
import 'js_source_bridge.dart';
import 'js_sync_java_bridge.dart';

const Object _unset = Object();

class JsInterpreterEvaluator implements JsEvaluator {
  const JsInterpreterEvaluator({this.cookieStore, this.jsHostCache});

  /// `cookie.*` 桥使用的 Cookie 存储。
  ///
  /// 为 null 时不注入 `cookie` 全局对象（脚本引用 `cookie` 会得到
  /// `E_JS_EXCEPTION` 诊断），避免 Cookie 调用被静默吞掉。
  final CookieStore? cookieStore;

  /// `cache.*` 桥使用的进程内缓存。
  ///
  /// 为 null 时回退到类级默认实例（见 [_defaultHostCache]）：同一进程内
  /// 多次求值共享，按内部 `sourceKey` 分区隔离。需要更严格隔离时由调用方
  /// 显式注入独立实例（`createDefaultAppServices` 即为同一服务实例共享一份）。
  final InMemoryJsHostCache? jsHostCache;

  /// 未显式注入 [jsHostCache] 时使用的默认缓存。
  static final InMemoryJsHostCache _defaultHostCache = InMemoryJsHostCache();

  /// 单条脚本的最大长度（字符）。
  static const int maxScriptLength = 65536;

  /// 单次求值结果的最大总长度（字符）。
  static const int maxOutputLength = 262144;

  /// 单次求值最多收集的宿主诊断条数。
  ///
  /// 宿主桥拒绝调用时按 `(错误码, 成员名)` 去重后收集；达到上限后不再追加，
  /// 只在结果末尾附加一条脱敏的截断说明（不含成员名与参数原文），防止脚本
  /// 循环非法调用造成无界内存增长。
  static const int maxHostDiagnostics = 16;

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    final logs = <String>[];
    // 宿主桥拒绝调用时收集的脱敏诊断（只含错误码与成员名）。
    //
    // 有界：按 `(错误码, 成员名)` 去重，最多收集 [maxHostDiagnostics] 条；
    // 超出后只记录一次截断标记，并在结果中附加一条脱敏的截断诊断，防止
    // 脚本循环非法调用造成无界内存增长。
    final hostDiagnostics = <JsDiagnostic>[];
    final seenHostErrors = <String>{};
    var hostDiagnosticsTruncated = false;
    final stopwatch = Stopwatch()..start();
    void onHostError(String code, String member) {
      if (!seenHostErrors.add('$code\u0000$member')) return;
      if (hostDiagnostics.length >= maxHostDiagnostics) {
        hostDiagnosticsTruncated = true;
        return;
      }
      hostDiagnostics.add(
        JsDiagnostic(
          code: code,
          message: '[js] 宿主成员 $member 拒绝了本次调用',
          capability: 'js',
          member: member,
          elapsedMs: stopwatch.elapsedMilliseconds,
        ),
      );
    }

    // 返回对外诊断列表：截断时附加一条不含成员名与参数原文的说明。
    List<JsDiagnostic> hostDiagnosticList() {
      if (!hostDiagnosticsTruncated) return hostDiagnostics;
      return <JsDiagnostic>[
        ...hostDiagnostics,
        JsDiagnostic(
          code: RuleDiagnosticCode.resourceLimit,
          message: '[js] 宿主拒绝调用过多，诊断已截断（上限 $maxHostDiagnostics 条）',
          capability: 'js',
          elapsedMs: stopwatch.elapsedMilliseconds,
        ),
      ];
    }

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
    interpreter.setGlobal('java', <String, dynamic>{
      'log': _logBridge(logs),
      ...buildJsSyncJavaBridge(onError: onHostError),
    });
    interpreter.setGlobal(
      'cache',
      (jsHostCache ?? _defaultHostCache).bridgeFor(
        context.sourceKey,
        onError: onHostError,
      ),
    );
    interpreter.setGlobal(
      'source',
      buildJsSourceBridge(
        bookSourceUrl: context.sourceUrl ?? context.sourceKey ?? '',
        variable: context.sourceVariable,
        baseUrl: context.baseUrl,
        sourceKey: context.sourceKey,
        headers: context.sourceHeaders,
      ),
    );
    final store = cookieStore;
    if (store != null) {
      interpreter.setGlobal('cookie', _cookieBridge(store, context.baseUrl));
    }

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
          return _failure(logs, retryError, stopwatch, hostDiagnosticList());
        }
      } else {
        return _failure(logs, error, stopwatch, hostDiagnosticList());
      }
    } catch (error) {
      return _failure(logs, error, stopwatch, hostDiagnosticList());
    }

    final values = _toValues(value);
    final totalLength = values.fold<int>(0, (sum, v) => sum + v.length);
    if (totalLength > maxOutputLength) {
      return JsEvaluationResult(
        logs: logs,
        diagnostics: <JsDiagnostic>[
          ...hostDiagnosticList(),
          JsDiagnostic(
            code: RuleDiagnosticCode.resourceLimit,
            message: '[js] 求值结果超出长度上限（$maxOutputLength）',
            capability: 'js',
            elapsedMs: stopwatch.elapsedMilliseconds,
          ),
        ],
      );
    }
    return JsEvaluationResult(
      values: values,
      logs: logs,
      diagnostics: hostDiagnosticList(),
    );
  }

  static bool _isTopLevelReturn(JSSyntaxError error) =>
      error.toString().contains('Return statement outside function');

  static JsEvaluationResult _failure(
    List<String> logs,
    Object error,
    Stopwatch stopwatch,
    List<JsDiagnostic> hostDiagnostics,
  ) {
    final message = '[js] JS 执行失败: $error';
    return JsEvaluationResult(
      logs: <String>[...logs, message],
      diagnostics: <JsDiagnostic>[
        ...hostDiagnostics,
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

  /// `cookie.*` 最小桥（对应规范中 `cookie.getCookie` / `setCookie` /
  /// `removeCookie`）。
  ///
  /// 官方帮助文档只确证方法名与参数形态（`cookie.getCookie(url)`、
  /// `cookie.setCookie(url, value)`、`cookie.removeCookie(url)`），未确证返回值
  /// 类型与属性细节；以下均为**当前实现策略**（并非官方明文）：
  ///
  /// - `getCookie(url)`：返回 [CookieStore.getCookieHeader] 得到的请求头文本
  ///   （`a=1; b=2` 形态）；无 Cookie 时返回空字符串 `''`，不返回 null。
  /// - `setCookie(url, value)`：把 `value` 当作**一条** `Set-Cookie` 行原样交给
  ///   [CookieStore.saveFromResponse]（`name=value` 加可选 `; Path=/`、`; Domain=`
  ///   等属性），复用现有 Set-Cookie 解析与校验，不额外补写属性；需要写多条
  ///   Cookie 时按条多次调用。`value` 缺失/为空时不写入。
  /// - `removeCookie(url)`：调用 [CookieStore.clear] 清除该 URL 域下的 Cookie。
  /// - `url` 省略/为空字符串时回退到当前规则的 `baseUrl`；两者都为空时不读不写。
  ///
  /// 底层 [CookieStore] 按域名/路径共享、没有书源分区，因此桥接后的 Cookie
  /// 与其他 HTTP 请求共用同一存储。
  static Map<String, dynamic> _cookieBridge(CookieStore store, String baseUrl) {
    String resolveUrl(dynamic url) {
      final text = url == null ? '' : _stringifyValue(url).trim();
      return text.isEmpty ? baseUrl.trim() : text;
    }

    dynamic getCookie([dynamic url]) {
      final target = resolveUrl(url);
      if (target.isEmpty) return '';
      return store.getCookieHeader(target) ?? '';
    }

    dynamic setCookie([dynamic url, dynamic value]) {
      final target = resolveUrl(url);
      final text = value == null ? '' : _stringifyValue(value).trim();
      if (target.isEmpty || text.isEmpty) return null;
      store.saveFromResponse(target, <String>[text]);
      return null;
    }

    dynamic removeCookie([dynamic url]) {
      final target = resolveUrl(url);
      if (target.isEmpty) return null;
      store.clear(target);
      return null;
    }

    return <String, dynamic>{
      'getCookie': getCookie,
      'setCookie': setCookie,
      'removeCookie': removeCookie,
    };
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
