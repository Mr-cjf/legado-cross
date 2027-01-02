/// 书源登录脚本执行：动态 `loginUi` 求值与登录按钮动作执行（对齐 Legado）。
///
/// 与受限的「书源操作（本地）」会话不同，这里的登录动作运行在**完整**
/// [JsEvaluator] 上（具备 HTTP、Cookie、书源变量、登录态持久存储等全部
/// 宿主桥），因此可以执行 `java.ajax`、`source.putLoginHeader` 等真实登录
/// 逻辑。执行仍受求值器自身的长度 / 预算 / 诊断边界约束。
///
/// 按钮动作按 Legado 方式拼接为：
///
/// ```text
/// result = {"用户名":"...","密码":"..."};
/// <loginUrl 脚本文本>
/// <按钮 action 脚本文本>
/// ```
///
/// `result` 为所有 text / password 控件的输入值映射（key 为控件 name）。
/// `loginUrl` 为空或为 http(s) 外部网页地址时不做脚本执行，返回可读的
/// 降级提示（外部登录页请走「在浏览器打开登录页」）。
library;

import 'dart:convert';

import '../contracts/rule_engine.dart';
import '../models/book_source.dart';
import '../parser/url_utils.dart';
import 'js_evaluator.dart';
import 'js_execution_context.dart';
import 'js_execution_evaluator.dart';
import 'js_host_await.dart';

/// v2 登录界面协议（`loginUi` 为 `{version:2,...}` 对象）的专用提示。
const String _v2LoginUiMessage =
    '此书源的登录界面使用 v2 协议（version 2），当前版本暂不支持；'
    '请改用静态表单 JSON 数组，或返回表单数组的脚本。';

/// 动态 `loginUi` 求值结果：就绪的表单 JSON 或可读错误。
class JsSourceLoginUiResult {
  const JsSourceLoginUiResult.ready(String value) : json = value, error = null;

  const JsSourceLoginUiResult.failed(String message)
    : json = null,
      error = message;

  /// 可交给 `SourceLoginForm` 渲染的表单声明（JSON 数组文本）；失败时为 null。
  final String? json;

  /// 失败时可读、脱敏的提示；成功时为 null。
  final String? error;

  bool get ok => error == null;
}

/// 登录按钮动作执行结果。
class JsSourceLoginActionResult {
  const JsSourceLoginActionResult._(this.ok, this.message);

  const JsSourceLoginActionResult.ok([String message = '登录脚本已执行。'])
    : this._(true, message);

  const JsSourceLoginActionResult.failed(String message)
    : this._(false, message);

  final bool ok;

  /// 可读、脱敏的结果提示（不回显脚本、输入值、URL 或凭据）。
  final String message;
}

/// 书源登录界面与登录脚本的求值入口。
class JsSourceLoginScript {
  /// 组合后登录脚本的最大长度（与求值器单条脚本上限一致）。
  static const int maxScriptLength = 65536;

  /// `loginUi` 声明 / 动态求值结果的最大长度。
  static const int maxUiLength = 65536;

  /// 书源 header 中允许进入 [RuleContext.sourceHeaders] 的公开配置项
  /// （与解析层同一白名单口径）。
  static const Set<String> _publicSourceHeaderNames = <String>{
    'user-agent',
    'accept',
    'accept-language',
    'accept-encoding',
    'content-type',
    'content-language',
    'cache-control',
    'pragma',
  };

  /// 书源是否声明了登录入口（`loginUi` 或 `loginUrl` 任一非空）。
  static bool hasLoginEntry(BookSource source) =>
      (source.loginUi?.trim().isNotEmpty ?? false) ||
      (source.loginUrl?.trim().isNotEmpty ?? false);

  /// `loginUrl` 是否为外部网页登录地址（http / https）。
  static bool isExternalWebLogin(String? loginUrl) {
    final value = loginUrl?.trim().toLowerCase() ?? '';
    return value.startsWith('https://') || value.startsWith('http://');
  }

  /// 登录脚本求值上下文：等价于解析层 `_sourceContext` 的书源快照子集，
  /// 页面地址取书源地址，不含书籍 / 章节 / 规则变量。
  static RuleContext loginRuleContext(BookSource source) {
    final loginUrl = source.loginUrl;
    final variable = source.extra['variable'];
    final jsLib = source.jsLib;
    return RuleContext(
      baseUrl: source.bookSourceUrl,
      sourceKey: source.sourceKey,
      sourceUrl: source.bookSourceUrl,
      sourceVariable: variable is String && variable.trim().isNotEmpty
          ? variable
          : null,
      sourceHeaders: _publicHeaders(source.header),
      sourceEnabledCookieJar: source.enabledCookieJar,
      sourceLoginUrl: loginUrl != null && loginUrl.trim().isNotEmpty
          ? loginUrl
          : null,
      sourceName: source.bookSourceName.trim().isNotEmpty
          ? source.bookSourceName
          : null,
      jsLib: jsLib != null && jsLib.trim().isNotEmpty ? jsLib : null,
    );
  }

  /// 解析表单声明：静态 JSON（`[` 开头）原样返回；其余形式用完整求值器
  /// 求值并校验返回的是 JSON 数组。
  static Future<JsSourceLoginUiResult> loadLoginUi({
    required JsEvaluator? evaluator,
    required BookSource source,
    JsExecutionContext? execution,
  }) async {
    final raw = source.loginUi?.trim() ?? '';
    if (raw.isEmpty) {
      return const JsSourceLoginUiResult.failed('此书源没有声明登录界面（loginUi）。');
    }
    if (raw.length > maxUiLength) {
      return const JsSourceLoginUiResult.failed('登录界面声明过大，已停止加载。');
    }
    if (raw.startsWith('[')) {
      // 静态 JSON 路径不变：不执行、不联网，直接交给表单解析。
      return JsSourceLoginUiResult.ready(raw);
    }
    if (raw.startsWith('{')) {
      // Legado v2 动态登录界面协议是 JSON 对象（`{"version":2,...}`），不是
      // JS 脚本；直接交给 JS 求值会报误导性的语法错误，这里给出专用提示。
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final version = decoded['version'];
          if (version == 2 || version == '2') {
            return const JsSourceLoginUiResult.failed(_v2LoginUiMessage);
          }
          return const JsSourceLoginUiResult.failed(
            '登录界面声明不是表单数组（静态 JSON 需以 [ 开头）。',
          );
        }
      } catch (_) {
        // 不是合法 JSON 对象：继续按 JS 脚本求值。
      }
    }
    final ev = evaluator;
    if (ev == null) {
      return const JsSourceLoginUiResult.failed('当前入口未接入脚本执行能力，无法加载动态登录界面。');
    }
    final script = unwrapScript(raw);
    if (script.isEmpty) {
      return const JsSourceLoginUiResult.failed('登录界面脚本为空，无法加载登录界面。');
    }
    if (script.length > maxScriptLength) {
      return const JsSourceLoginUiResult.failed('登录界面脚本过长，已停止加载。');
    }
    // 动态界面脚本也可能在函数体内调用 `java.ajax`：与登录动作同一口径注入
    // `await` / `async function`；无法安全改写时原样返回。
    final adapted = adaptAsyncFunctionHostCalls(script);
    if (adapted.length > maxScriptLength) {
      return const JsSourceLoginUiResult.failed('登录界面脚本过长，已停止加载。');
    }
    final JsEvaluationResult result;
    try {
      result = await _evaluateScript(
        evaluator: ev,
        script: adapted,
        context: loginRuleContext(source),
        execution: execution,
      );
    } catch (_) {
      return const JsSourceLoginUiResult.failed('登录界面脚本执行失败，无法加载登录界面。');
    }
    if (result.diagnostics.any((item) => item.isError)) {
      return const JsSourceLoginUiResult.failed('登录界面脚本执行失败，无法加载登录界面。');
    }
    final values = result.values;
    if (values.isEmpty) {
      return const JsSourceLoginUiResult.failed('登录界面脚本未返回表单声明。');
    }
    // JS 数组返回值会被求值器展开成多条 JSON 文本（每个对象一条）：重新合并
    // 为表单数组后解析；单一字符串仍走原有解析。
    var text = values.length == 1
        ? values.single.trim()
        : '[${values.map((value) => value.trim()).join(',')}]';
    if (text.isEmpty) {
      return const JsSourceLoginUiResult.failed('登录界面脚本返回了空的表单声明。');
    }
    try {
      Object? decoded = jsonDecode(text);
      if (decoded is String) {
        // 脚本返回的是已序列化的 JSON 字符串：再解一层。
        text = decoded.trim();
        decoded = jsonDecode(text);
      }
      if (decoded is Map) {
        final version = decoded['version'];
        if (version == 2 || version == '2') {
          return const JsSourceLoginUiResult.failed(_v2LoginUiMessage);
        }
        if (decoded.containsKey('name') || decoded.containsKey('type')) {
          // 单个控件对象：包成表单数组。
          text = '[$text]';
          decoded = jsonDecode(text);
        }
      }
      if (decoded is! List || decoded.any((item) => item is! Map)) {
        return const JsSourceLoginUiResult.failed('登录界面脚本返回的不是表单数组。');
      }
    } catch (_) {
      return const JsSourceLoginUiResult.failed('登录界面脚本返回的登录界面不是有效的 JSON。');
    }
    if (text.length > maxUiLength) {
      return const JsSourceLoginUiResult.failed('登录界面声明过大，已停止加载。');
    }
    return JsSourceLoginUiResult.ready(text);
  }

  /// 执行登录按钮动作：在完整求值器上运行 `loginUrl + action`，`result`
  /// 为所有输入控件的值映射。
  static Future<JsSourceLoginActionResult> runAction({
    required JsEvaluator? evaluator,
    required BookSource source,
    required String action,
    required Map<String, String> values,
    JsExecutionContext? execution,
  }) async {
    final actionScript = unwrapScript(action);
    final rawLoginUrl = source.loginUrl?.trim() ?? '';
    if (rawLoginUrl.isNotEmpty && isExternalWebLogin(rawLoginUrl)) {
      return const JsSourceLoginActionResult.failed(
        '书源登录地址是外部网页，应用内无法执行该按钮的登录脚本；请使用「在浏览器打开登录页」。',
      );
    }
    // 只有按钮 action、没有 loginUrl 的书源同样可以执行动作；仅当两者都为空
    // 时才失败。
    final loginScript = rawLoginUrl.isEmpty ? '' : unwrapScript(rawLoginUrl);
    if (loginScript.isEmpty && actionScript.isEmpty) {
      return const JsSourceLoginActionResult.failed('书源登录脚本为空，无法执行。');
    }
    final ev = evaluator;
    if (ev == null) {
      return const JsSourceLoginActionResult.failed('当前入口未接入脚本执行能力，无法执行登录脚本。');
    }
    final resultJson = jsonEncode(values)
        .replaceAll('\u2028', '\\u2028')
        .replaceAll('\u2029', '\\u2029');
    // Legado 登录脚本按 Map 使用 `result.get(key)`：给纯 JSON 结果对象补上
    // `get` / `has` 方法（闭包捕获对象本身，不依赖调用时的 `this`）。键值由
    // jsonEncode 转义，中文与特殊字符键保持合法 JS 对象字面量。
    final rawScript =
        'result = (function(o){o.get = function(k){return o[k];};'
        'o.has = function(k){return o[k] !== undefined;};'
        'return o;})($resultJson);\n'
        '$loginScript'
        '${actionScript.isEmpty ? '' : '\n$actionScript'}';
    // 函数体内的 `java.ajax(...)` 自动注入 `await`（并把承载它的顶层函数
    // async 化、传播 `await` 到裸调用点）；无法安全改写时原样返回。
    final script = adaptAsyncFunctionHostCalls(rawScript);
    if (script.length > maxScriptLength) {
      return const JsSourceLoginActionResult.failed('登录脚本过长，无法执行。');
    }
    final JsEvaluationResult result;
    try {
      result = await _evaluateScript(
        evaluator: ev,
        script: script,
        context: loginRuleContext(source),
        execution: execution,
      );
    } catch (_) {
      return const JsSourceLoginActionResult.failed('登录脚本执行失败，请稍后重试。');
    }
    final errors = result.diagnostics
        .where((item) => item.isError)
        .toList(growable: false);
    if (errors.isNotEmpty) {
      final timedOut = errors.any(
        (item) => RuleDiagnosticCode.isTimeoutOrCancelled(item.code),
      );
      return JsSourceLoginActionResult.failed(
        timedOut ? '登录脚本执行超时，请检查网络后重试。' : '登录脚本执行失败，请检查书源登录脚本与网络后重试。',
      );
    }
    return const JsSourceLoginActionResult.ok();
  }

  /// 去掉 `@js:` / `<js>...</js>` 外壳，得到纯脚本正文；其余文本原样返回。
  static String unwrapScript(String raw) {
    final text = raw.trim();
    final lower = text.toLowerCase();
    if (lower.startsWith('@js:')) return text.substring(4).trim();
    if (lower.startsWith('<js>')) {
      var body = text.substring(4);
      // 只在文本以 `</js>` 结尾时剥离闭合标签：脚本字符串字面量里的
      // `</js>` 不再被误当闭合位置。
      final right = body.trimRight();
      if (right.toLowerCase().endsWith('</js>')) {
        body = right.substring(0, right.length - '</js>'.length);
      }
      return body.trim();
    }
    return text;
  }


  /// 在注入 [execution] 时借用调用方上下文求值（可被取消 / 打断）；普通
  /// [JsEvaluator] 或不传上下文时走既有 [JsEvaluator.evaluate]。
  static Future<JsEvaluationResult> _evaluateScript({
    required JsEvaluator evaluator,
    required String script,
    required RuleContext context,
    JsExecutionContext? execution,
  }) {
    final exec = execution;
    if (exec != null && evaluator is JsExecutionEvaluator) {
      return evaluator.evaluateWithExecution(
        script,
        context: context,
        execution: exec,
      );
    }
    return evaluator.evaluate(script, context: context);
  }

  static Map<String, String> _publicHeaders(String? raw) {
    final text = raw?.trim() ?? '';
    if (text.isEmpty) return const <String, String>{};
    if (text.startsWith('@js:') || text.startsWith('<js>')) {
      return const <String, String>{};
    }
    try {
      final parsed = parseSourceHeaders(raw, phase: 'sourceLogin');
      final filtered = <String, String>{};
      for (final entry in parsed.entries) {
        if (_publicSourceHeaderNames.contains(entry.key.toLowerCase())) {
          filtered[entry.key] = entry.value;
        }
      }
      return filtered.isEmpty
          ? const <String, String>{}
          : Map<String, String>.unmodifiable(filtered);
    } catch (_) {
      return const <String, String>{};
    }
  }
}
