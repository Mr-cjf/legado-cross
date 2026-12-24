import 'dart:convert';

import '../contracts/rule_engine.dart';
import 'css_rule.dart';
import 'html_xpath.dart';
import 'js_evaluator.dart';
import 'json_path.dart';
import 'regex_rule.dart';
import 'rule_parser.dart';

/// 支持求值会话透传的 [JsEvaluator] 扩展接口。
///
/// [JsEvaluator.evaluate] 的既有签名保持不变以兼容现有实现；需要读取
/// `RuleRequest.session` 的求值器实现本接口，规则引擎会优先调用
/// [evaluateWithSession]，否则回退到 [evaluate]。
abstract interface class SessionAwareJsEvaluator implements JsEvaluator {
  Future<JsEvaluationResult> evaluateWithSession(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
    RuleEvaluationSession? session,
  });
}

/// Legado 规则引擎的纯 Dart 实现。
///
/// 支持的规则语法子集（详见引擎目录 README/报告中的支持矩阵）：
/// - 默认规则（`@@` 可省）：HTML 走 CSS 选择器（兼容 `class.`/`id.`/`tag.`/`text.`
///   前缀与 `@attr` 后缀）；JSON 内容走 JSONPath；`//`、`/` 开头按 XPath 处理
/// - `@XPath:` / `@xpath:`、`@Json:` / `@json:`、`@css:` / `@CSS:` / `@css`
/// - `:` 正则规则、`##` 正则替换（末尾 `###` 表示替换全部）
/// - `##$##` 独立模板替换（语义待验证：`基础规则##$##模板`，基础结果作为
///   `value` 注入模板上下文；模板部分走模板求值，需要 JS 引擎而当前未接入
///   时输出 `E_CAPABILITY_UNSUPPORTED` 诊断，不静默当字面量替换）
/// - `||`（首个非空）、`&&`（拼接 / 按索引合并）、`%%`（交叉合并）
/// - `@get:` 取书源变量、`{{}}` 模板（纯变量/JSONPath 子集；注入 [JsEvaluator] 后交给 JS；
///   需要 JS 引擎而未接入时输出 `E_CAPABILITY_UNSUPPORTED` 诊断）
/// - `@js:` / `<js>`：委托给 [JsEvaluator]；未注入时记录"暂不支持"日志、
///   输出 `E_CAPABILITY_UNSUPPORTED` 诊断并返回空结果
class DefaultRuleEngine implements RuleEngine {
  DefaultRuleEngine({JsEvaluator? jsEvaluator}) : _js = jsEvaluator;

  final JsEvaluator? _js;

  @override
  Future<RuleResponse> evaluate(RuleRequest request) async {
    final logs = <String>[];
    final diagnostics = <JsDiagnostic>[];
    final values = await _evalRule(
      request.rule,
      request.content,
      request.context,
      request.mode,
      logs,
      diagnostics,
      session: request.session,
    );
    final trimmed = values.where((v) => v.isNotEmpty).toList();
    if (request.mode == RuleResultMode.first && trimmed.length > 1) {
      return RuleResponse(
        values: <String>[trimmed.first],
        logs: logs,
        diagnostics: diagnostics,
      );
    }
    return RuleResponse(values: trimmed, logs: logs, diagnostics: diagnostics);
  }

  // ------------------------------------------------------------ 组合运算

  Future<List<String>> _evalRule(
    String rule,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];

    // `||`：首个非空分支
    final orParts = RuleParser.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final result = await _evalRule(
          part,
          content,
          ctx,
          mode,
          logs,
          diagnostics,
          session: session,
        );
        if (result.isNotEmpty) {
          logs.add('[||] 命中分支: ${part.trim()}');
          return result;
        }
      }
      logs.add('[||] 所有分支结果均为空: $trimmed');
      return const <String>[];
    }

    // `&&`：拼接合并
    final andParts = RuleParser.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      return _evalAnd(
        andParts,
        content,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
      );
    }

    // `%%`：交叉合并
    final crossParts = RuleParser.splitTopLevel(trimmed, '%%');
    if (crossParts.length > 1) {
      return _evalCross(
        crossParts,
        content,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
      );
    }

    return _evalSegment(
      trimmed,
      content,
      ctx,
      mode,
      logs,
      diagnostics,
      session: session,
    );
  }

  Future<List<String>> _evalAnd(
    List<String> parts,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
  }) async {
    if (mode == RuleResultMode.first) {
      final joined = StringBuffer();
      for (final part in parts) {
        final result = await _evalRule(
          part,
          content,
          ctx,
          RuleResultMode.first,
          logs,
          diagnostics,
          session: session,
        );
        if (result.isNotEmpty) joined.write(result.first);
      }
      final text = joined.toString();
      return text.isEmpty ? const <String>[] : <String>[text];
    }
    final results = <List<String>>[];
    for (final part in parts) {
      results.add(
        await _evalRule(
          part,
          content,
          ctx,
          RuleResultMode.all,
          logs,
          diagnostics,
          session: session,
        ),
      );
    }
    final maxLength = results.fold<int>(
      0,
      (max, list) => list.length > max ? list.length : max,
    );
    final out = <String>[];
    for (var i = 0; i < maxLength; i++) {
      final buf = StringBuffer();
      for (final list in results) {
        if (i < list.length) buf.write(list[i]);
      }
      final text = buf.toString();
      if (text.isNotEmpty) out.add(text);
    }
    return out;
  }

  Future<List<String>> _evalCross(
    List<String> parts,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
  }) async {
    var acc = <String>[''];
    for (final part in parts) {
      final list = await _evalRule(
        part,
        content,
        ctx,
        RuleResultMode.all,
        logs,
        diagnostics,
        session: session,
      );
      if (list.isEmpty) return const <String>[];
      final next = <String>[];
      for (final a in acc) {
        for (final b in list) {
          next.add('$a$b');
        }
      }
      acc = next;
    }
    acc = acc.where((v) => v.isNotEmpty).toList();
    if (mode == RuleResultMode.first && acc.length > 1) {
      return <String>[acc.first];
    }
    return acc;
  }

  // ------------------------------------------------------------ 单段求值

  Future<List<String>> _evalSegment(
    String rule,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
  }) async {
    // `##$##` 独立模板语法：先于普通 `##` 替换识别。
    final templateParts = RuleParser.splitTopLevel(rule, r'##$##');
    if (templateParts.length > 1) {
      final baseRule = templateParts.first.trim();
      final template = templateParts.sublist(1).join(r'##$##');
      final baseValues = await _evalBase(
        baseRule,
        content,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
      );
      return _evalDollarTemplate(
        baseValues,
        template,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
      );
    }

    final split = RuleParser.splitReplacement(rule);
    final baseRule = split.rule.trim();
    var values = await _evalBase(
      baseRule,
      content,
      ctx,
      mode,
      logs,
      diagnostics,
      session: session,
    );
    if (split.hasReplacement) {
      values = values
          .map(
            (v) => RegexRule.replace(
              v,
              split.pattern!,
              split.replacement,
              replaceAll: split.replaceAll,
              logs: logs,
            ),
          )
          .toList();
    }
    return values;
  }

  Future<List<String>> _evalBase(
    String rule,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
  }) async {
    if (rule.isEmpty) {
      if (content is String && content.isNotEmpty) return <String>[content];
      return const <String>[];
    }
    final all = mode == RuleResultMode.all;

    // JS 规则
    if (rule.startsWith('@js:') || rule.contains('<js>')) {
      final script = rule.startsWith('@js:')
          ? rule.substring(4)
          : (RuleParser.extractJsTag(rule) ?? rule);
      return _evalJs(
        script,
        content,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
      );
    }

    // `@get:` 取书源变量
    if (rule.startsWith('@get:')) {
      var key = rule.substring(5).trim();
      if (key.startsWith('{') && key.endsWith('}')) {
        key = key.substring(1, key.length - 1).trim();
      }
      if ((key.startsWith("'") && key.endsWith("'")) ||
          (key.startsWith('"') && key.endsWith('"'))) {
        key = key.substring(1, key.length - 1);
      }
      if (ctx.variables.containsKey(key)) {
        final value = _stringify(ctx.variables[key]);
        return value.isEmpty ? const <String>[] : <String>[value];
      }
      logs.add('[@get] 变量不存在: $key');
      return const <String>[];
    }

    // 模板 `{{}}`
    if (RuleParser.hasTemplate(rule)) {
      final evaluator = _js;
      if (evaluator != null) {
        return _evalTemplateJs(
          evaluator,
          rule,
          content,
          ctx,
          mode,
          logs,
          diagnostics,
          session: session,
        );
      }
      return _evalTemplate(rule, ctx, mode, logs, diagnostics);
    }

    // 显式前缀
    if (rule.startsWith('@XPath:')) {
      return _evalXPath(rule.substring(7), content, all, logs, diagnostics);
    }
    if (rule.startsWith('@xpath:')) {
      return _evalXPath(rule.substring(7), content, all, logs, diagnostics);
    }
    if (rule.startsWith('@Json:')) {
      return _evalJson(rule.substring(6), content, all, logs, diagnostics);
    }
    if (rule.startsWith('@json:')) {
      return _evalJson(rule.substring(6), content, all, logs, diagnostics);
    }
    if (rule.startsWith('@css:')) {
      return CssRule.evaluate(
        content,
        rule.substring(5),
        all: all,
        logs: logs,
        diagnostics: diagnostics,
      );
    }
    if (rule.startsWith('@CSS:')) {
      return CssRule.evaluate(
        content,
        rule.substring(5),
        all: all,
        logs: logs,
        diagnostics: diagnostics,
      );
    }
    if (rule == '@css' || rule.startsWith('@css ')) {
      return CssRule.evaluate(
        content,
        rule.length > 4 ? rule.substring(5) : '',
        all: all,
        logs: logs,
        diagnostics: diagnostics,
      );
    }
    if (rule.startsWith(':')) {
      return RegexRule.evaluate(
        content,
        rule.substring(1),
        all: all,
        logs: logs,
      );
    }

    // 默认规则（`@@` 可省）
    final defaultRule = rule.startsWith('@@') ? rule.substring(2) : rule;
    return _evalDefault(
      defaultRule.trim(),
      content,
      all,
      logs,
      diagnostics,
    );
  }

  Future<List<String>> _evalJs(
    String script,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    bool asTemplate = false,
    RuleEvaluationSession? session,
  }) async {
    final evaluator = _js;
    if (evaluator == null) {
      logs.add(
        '[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持'
        '（规则: ${script.length > 60 ? '${script.substring(0, 60)}...' : script}）',
      );
      _addDiagnostic(
        diagnostics,
        const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持',
          capability: 'js',
        ),
      );
      return const <String>[];
    }
    try {
      final result = await _invokeJs(
        evaluator,
        script,
        content: content,
        context: ctx,
        asTemplate: asTemplate,
        session: session,
      );
      logs.addAll(result.logs);
      for (final diagnostic in result.diagnostics) {
        _addDiagnostic(diagnostics, diagnostic);
      }
      var values = result.values;
      if (mode == RuleResultMode.first && values.length > 1) {
        values = <String>[values.first];
      }
      return values;
    } catch (e) {
      logs.add('[js] JS 执行失败: $e');
      _addDiagnostic(
        diagnostics,
        JsDiagnostic(
          code: RuleDiagnosticCode.jsException,
          message: '[js] JS 执行失败: $e',
          capability: 'js',
        ),
      );
      return const <String>[];
    }
  }

  /// 调用 [evaluator]：支持会话透传的实现优先走 `evaluateWithSession`，
  /// 其余实现保持原有 `evaluate` 签名调用。
  Future<JsEvaluationResult> _invokeJs(
    JsEvaluator evaluator,
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
    RuleEvaluationSession? session,
  }) {
    if (evaluator is SessionAwareJsEvaluator) {
      return evaluator.evaluateWithSession(
        script,
        content: content,
        context: context,
        asTemplate: asTemplate,
        session: session,
      );
    }
    return evaluator.evaluate(
      script,
      content: content,
      context: context,
      asTemplate: asTemplate,
    );
  }

  // ------------------------------------------------------------ 各类规则

  List<String> _evalXPath(
    String xpath,
    Object? content,
    bool all,
    List<String> logs,
    List<JsDiagnostic> diagnostics,
  ) {
    if (content == null) return const <String>[];
    if (content is! String) {
      logs.add('[xpath] 内容不是 HTML/XML 字符串');
      return const <String>[];
    }
    final expr = xpath.trim();
    if (expr.isEmpty) return const <String>[];
    return HtmlXPath.evaluate(
      content,
      expr,
      all: all,
      logs: logs,
      diagnostics: diagnostics,
    );
  }

  List<String> _evalJson(
    String path,
    Object? content,
    bool all,
    List<String> logs,
    List<JsDiagnostic> diagnostics,
  ) {
    Object? root = content;
    if (content is String) {
      final text = content.trim();
      if (text.isEmpty) return const <String>[];
      try {
        root = jsonDecode(text);
      } catch (e) {
        logs.add('[json] 内容不是合法 JSON: $e');
        return const <String>[];
      }
    }
    if (root == null) return const <String>[];
    var expr = path.trim();
    if (expr.isEmpty) return const <String>[];
    if (!expr.startsWith(r'$')) expr = '\$.$expr';
    final values = JsonPath.evaluate(
          root,
          expr,
          logs: logs,
          diagnostics: diagnostics,
        )
        .map(_stringify)
        .where((v) => v.isNotEmpty)
        .toList();
    if (!all && values.length > 1) return <String>[values.first];
    return values;
  }

  List<String> _evalDefault(
    String rule,
    Object? content,
    bool all,
    List<String> logs,
    List<JsDiagnostic> diagnostics,
  ) {
    if (content == null) return const <String>[];
    if (rule.isEmpty) {
      final text = _stringify(content);
      return text.isEmpty ? const <String>[] : <String>[text];
    }

    // JSON 内容优先走 JSONPath
    Object? json;
    if (content is Map || content is List) {
      json = content;
    } else if (content is String) {
      final text = content.trim();
      if (text.startsWith('{') || text.startsWith('[')) {
        try {
          json = jsonDecode(text);
        } catch (_) {
          json = null;
        }
      }
    }
    if (json != null) {
      final expr = rule.startsWith(r'$') ? rule : '\$.$rule';
      final values = JsonPath.evaluate(
            json,
            expr,
            logs: logs,
            diagnostics: diagnostics,
          )
          .map(_stringify)
          .where((v) => v.isNotEmpty)
          .toList();
      if (!all && values.length > 1) return <String>[values.first];
      return values;
    }

    if (content is String) {
      if (rule.startsWith('//') || rule.startsWith('/')) {
        return HtmlXPath.evaluate(
          content,
          rule,
          all: all,
          logs: logs,
          diagnostics: diagnostics,
        );
      }
      if (rule.startsWith(r'$')) {
        logs.add('[json] 内容不是合法 JSON，无法执行 JSONPath: $rule');
        return const <String>[];
      }
      return CssRule.evaluate(
        content,
        rule,
        all: all,
        logs: logs,
        legadoDefault: true,
        diagnostics: diagnostics,
      );
    }

    // 其它标量内容：仅支持 @text / text
    if (rule == '@text' || rule == 'text') {
      final text = _stringify(content);
      return text.isEmpty ? const <String>[] : <String>[text];
    }
    return const <String>[];
  }

  // ------------------------------------------------------------ 模板子集

  List<String> _evalTemplate(
    String rule,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics,
  ) {
    final trimmed = rule.trim();
    final single = RegExp(r'^\{\{([\s\S]*)\}\}$').firstMatch(trimmed);
    if (single != null && !single.group(1)!.contains('}}')) {
      final result = _resolveTemplateExpr(
        single.group(1)!.trim(),
        ctx,
        logs,
        diagnostics,
      );
      if (!result.resolved) return const <String>[];
      final raw = result.value;
      if (raw is List) {
        final values = raw
            .map(_stringify)
            .where((v) => v.isNotEmpty)
            .toList();
        if (mode == RuleResultMode.first && values.length > 1) {
          return <String>[values.first];
        }
        return values;
      }
      final text = _stringify(raw);
      return text.isEmpty ? const <String>[] : <String>[text];
    }

    final buf = StringBuffer();
    var last = 0;
    for (final m in RegExp(r'\{\{([\s\S]*?)\}\}').allMatches(trimmed)) {
      final result = _resolveTemplateExpr(
        m.group(1)!.trim(),
        ctx,
        logs,
        diagnostics,
      );
      if (!result.resolved) return const <String>[];
      buf.write(trimmed.substring(last, m.start));
      buf.write(_stringify(result.value));
      last = m.end;
    }
    buf.write(trimmed.substring(last));
    final text = buf.toString();
    return text.isEmpty ? const <String>[] : <String>[text];
  }

  /// 解析模板表达式。
  ///
  /// 返回 `resolved == false` 表示该表达式需要 JS 引擎或属于当前纯 Dart
  /// 子集未支持的语法；此时已写入 `E_CAPABILITY_UNSUPPORTED`（capability: `js`）
  /// 诊断，调用方必须返回空结果，不能静默当作字面量或空字符串。
  ({bool resolved, Object? value}) _resolveTemplateExpr(
    String expr,
    RuleContext ctx,
    List<String> logs,
    List<JsDiagnostic> diagnostics,
  ) {
    if (expr.isEmpty) return (resolved: true, value: null);
    if (expr.startsWith(r'$')) {
      final values = JsonPath.evaluate(
        ctx.variables,
        expr,
        logs: logs,
        diagnostics: diagnostics,
      );
      return (resolved: true, value: values.isEmpty ? null : values.first);
    }
    if ((expr.startsWith("'") && expr.endsWith("'")) ||
        (expr.startsWith('"') && expr.endsWith('"'))) {
      return (resolved: true, value: expr.substring(1, expr.length - 1));
    }
    if (expr == 'baseUrl') return (resolved: true, value: ctx.baseUrl);
    if (expr == 'sourceKey') return (resolved: true, value: ctx.sourceKey);
    final getVar = RegExp(
      r'''^source\.getVariable\(\s*['"](.+?)['"]\s*\)$''',
    ).firstMatch(expr);
    if (getVar != null) {
      return (resolved: true, value: ctx.variables[getVar.group(1)]);
    }
    if (ctx.variables.containsKey(expr)) {
      return (resolved: true, value: ctx.variables[expr]);
    }
    if (num.tryParse(expr) != null) return (resolved: true, value: expr);
    if (expr == 'true' || expr == 'false') {
      return (resolved: true, value: expr);
    }
    logs.add('[template] 表达式暂不支持: {{$expr}}');
    _addDiagnostic(
      diagnostics,
      JsDiagnostic(
        code: RuleDiagnosticCode.capabilityUnsupported,
        message: '[template] 表达式需要 JS 引擎: {{$expr}}',
        capability: 'js',
      ),
    );
    return (resolved: false, value: null);
  }

  /// 经 [JsEvaluator] 执行模板（`{{}}` / `##$##`）。
  ///
  /// 与 `_evalJs` 独立：透传求值器返回的结构化诊断（`E_CAPABILITY_UNSUPPORTED`
  /// 等），避免模板需要 JS 引擎时诊断被丢弃。
  Future<List<String>> _evalTemplateJs(
    JsEvaluator evaluator,
    String template,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
  }) async {
    try {
      final result = await _invokeJs(
        evaluator,
        template,
        content: content,
        context: ctx,
        asTemplate: true,
        session: session,
      );
      logs.addAll(result.logs);
      for (final diagnostic in result.diagnostics) {
        _addDiagnostic(diagnostics, diagnostic);
      }
      var values = result.values;
      if (mode == RuleResultMode.first && values.length > 1) {
        values = <String>[values.first];
      }
      return values;
    } catch (e) {
      logs.add('[js] JS 执行失败: $e');
      _addDiagnostic(
        diagnostics,
        JsDiagnostic(
          code: RuleDiagnosticCode.jsException,
          message: '[js] JS 执行失败: $e',
          capability: 'js',
        ),
      );
      return const <String>[];
    }
  }

  /// `##$##` 独立模板替换：基础结果逐项作为 `value` 注入模板上下文。
  ///
  /// 语义待验证（公开书源格式说明未确认 `##$##` 的精确语义，按实现假设）：
  /// - 形式为 `基础规则##$##模板`，先求值基础规则，再用模板结果替换输出；
  /// - 模板含 `{{}}` 时按 `{{}}` 模板求值（当前基础值可用 `{{value}}` 读取）；
  ///   模板不含 `{{}}` 时整体作为模板表达式求值；
  /// - 模板部分需要 JS 引擎而当前不可用时输出 `E_CAPABILITY_UNSUPPORTED`
  ///   （capability: `js`）诊断并返回空结果，不静默当字面量替换。
  Future<List<String>> _evalDollarTemplate(
    List<String> baseValues,
    String template,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
  }) async {
    if (baseValues.isEmpty) return const <String>[];
    final payload = template.trim();
    if (payload.isEmpty) return baseValues;
    final out = <String>[];
    final evaluator = _js;
    for (final baseValue in baseValues) {
      final baseCtx = ctx.withVariable('value', baseValue);
      if (evaluator != null) {
        out.addAll(
          await _evalTemplateJs(
            evaluator,
            payload,
            baseValue,
            baseCtx,
            mode,
            logs,
            diagnostics,
            session: session,
          ),
        );
        continue;
      }
      if (RuleParser.hasTemplate(payload)) {
        out.addAll(_evalTemplate(payload, baseCtx, mode, logs, diagnostics));
        continue;
      }
      final result = _resolveTemplateExpr(payload, baseCtx, logs, diagnostics);
      if (!result.resolved) continue;
      final text = _stringify(result.value);
      if (text.isNotEmpty) out.add(text);
    }
    final filtered = out.where((v) => v.isNotEmpty).toList();
    if (mode == RuleResultMode.first && filtered.length > 1) {
      return <String>[filtered.first];
    }
    return filtered;
  }

  static void _addDiagnostic(
    List<JsDiagnostic> diagnostics,
    JsDiagnostic diagnostic,
  ) {
    for (final existing in diagnostics) {
      if (existing.code == diagnostic.code &&
          existing.message == diagnostic.message) {
        return;
      }
    }
    diagnostics.add(diagnostic);
  }

  static String _stringify(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is num || value is bool) return value.toString();
    try {
      return jsonEncode(value);
    } catch (_) {
      return value.toString();
    }
  }
}
