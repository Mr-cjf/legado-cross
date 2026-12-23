import 'dart:convert';

import '../contracts/rule_engine.dart';
import 'css_rule.dart';
import 'html_xpath.dart';
import 'js_evaluator.dart';
import 'json_path.dart';
import 'regex_rule.dart';
import 'rule_parser.dart';

/// Legado 规则引擎的纯 Dart 实现。
///
/// 支持的规则语法子集（详见引擎目录 README/报告中的支持矩阵）：
/// - 默认规则（`@@` 可省）：HTML 走 CSS 选择器（兼容 `class.`/`id.`/`tag.`/`text.`
///   前缀与 `@attr` 后缀）；JSON 内容走 JSONPath；`//`、`/` 开头按 XPath 处理
/// - `@XPath:` / `@xpath:`、`@Json:` / `@json:`、`@css:` / `@CSS:` / `@css`
/// - `:` 正则规则、`##` 正则替换（末尾 `###` 表示替换全部）
/// - `||`（首个非空）、`&&`（拼接 / 按索引合并）、`%%`（交叉合并）
/// - `@get:` 取书源变量、`{{}}` 模板（纯变量/JSONPath 子集；注入 [JsEvaluator] 后交给 JS）
/// - `@js:` / `<js>`：委托给 [JsEvaluator]；未注入时记录"暂不支持"日志并返回空结果
class DefaultRuleEngine implements RuleEngine {
  DefaultRuleEngine({JsEvaluator? jsEvaluator}) : _js = jsEvaluator;

  final JsEvaluator? _js;

  @override
  Future<RuleResponse> evaluate(RuleRequest request) async {
    final logs = <String>[];
    final values = await _evalRule(
      request.rule,
      request.content,
      request.context,
      request.mode,
      logs,
    );
    final trimmed = values.where((v) => v.isNotEmpty).toList();
    if (request.mode == RuleResultMode.first && trimmed.length > 1) {
      return RuleResponse(values: <String>[trimmed.first], logs: logs);
    }
    return RuleResponse(values: trimmed, logs: logs);
  }

  // ------------------------------------------------------------ 组合运算

  Future<List<String>> _evalRule(
    String rule,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
  ) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];

    // `||`：首个非空分支
    final orParts = RuleParser.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final result = await _evalRule(part, content, ctx, mode, logs);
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
      return _evalAnd(andParts, content, ctx, mode, logs);
    }

    // `%%`：交叉合并
    final crossParts = RuleParser.splitTopLevel(trimmed, '%%');
    if (crossParts.length > 1) {
      return _evalCross(crossParts, content, ctx, mode, logs);
    }

    return _evalSegment(trimmed, content, ctx, mode, logs);
  }

  Future<List<String>> _evalAnd(
    List<String> parts,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
  ) async {
    if (mode == RuleResultMode.first) {
      final joined = StringBuffer();
      for (final part in parts) {
        final result = await _evalRule(
          part,
          content,
          ctx,
          RuleResultMode.first,
          logs,
        );
        if (result.isNotEmpty) joined.write(result.first);
      }
      final text = joined.toString();
      return text.isEmpty ? const <String>[] : <String>[text];
    }
    final results = <List<String>>[];
    for (final part in parts) {
      results.add(
        await _evalRule(part, content, ctx, RuleResultMode.all, logs),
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
  ) async {
    var acc = <String>[''];
    for (final part in parts) {
      final list = await _evalRule(
        part,
        content,
        ctx,
        RuleResultMode.all,
        logs,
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
  ) async {
    final split = RuleParser.splitReplacement(rule);
    final baseRule = split.rule.trim();
    var values = await _evalBase(baseRule, content, ctx, mode, logs);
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
  ) async {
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
      return _evalJs(script, content, ctx, mode, logs);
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
      if (_js != null) {
        return _evalJs(rule, content, ctx, mode, logs, asTemplate: true);
      }
      return _evalTemplate(rule, ctx, mode, logs);
    }

    // 显式前缀
    if (rule.startsWith('@XPath:')) {
      return _evalXPath(rule.substring(7), content, all, logs);
    }
    if (rule.startsWith('@xpath:')) {
      return _evalXPath(rule.substring(7), content, all, logs);
    }
    if (rule.startsWith('@Json:')) {
      return _evalJson(rule.substring(6), content, all, logs);
    }
    if (rule.startsWith('@json:')) {
      return _evalJson(rule.substring(6), content, all, logs);
    }
    if (rule.startsWith('@css:')) {
      return CssRule.evaluate(
        content,
        rule.substring(5),
        all: all,
        logs: logs,
      );
    }
    if (rule.startsWith('@CSS:')) {
      return CssRule.evaluate(
        content,
        rule.substring(5),
        all: all,
        logs: logs,
      );
    }
    if (rule == '@css' || rule.startsWith('@css ')) {
      return CssRule.evaluate(
        content,
        rule.length > 4 ? rule.substring(5) : '',
        all: all,
        logs: logs,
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
    return _evalDefault(defaultRule.trim(), content, all, logs);
  }

  Future<List<String>> _evalJs(
    String script,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs, {
    bool asTemplate = false,
  }) async {
    final evaluator = _js;
    if (evaluator == null) {
      logs.add(
        '[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持'
        '（规则: ${script.length > 60 ? '${script.substring(0, 60)}...' : script}）',
      );
      return const <String>[];
    }
    try {
      final result = await evaluator.evaluate(
        script,
        content: content,
        context: ctx,
        asTemplate: asTemplate,
      );
      logs.addAll(result.logs);
      var values = result.values;
      if (mode == RuleResultMode.first && values.length > 1) {
        values = <String>[values.first];
      }
      return values;
    } catch (e) {
      logs.add('[js] JS 执行失败: $e');
      return const <String>[];
    }
  }

  // ------------------------------------------------------------ 各类规则

  List<String> _evalXPath(
    String xpath,
    Object? content,
    bool all,
    List<String> logs,
  ) {
    if (content == null) return const <String>[];
    if (content is! String) {
      logs.add('[xpath] 内容不是 HTML/XML 字符串');
      return const <String>[];
    }
    final expr = xpath.trim();
    if (expr.isEmpty) return const <String>[];
    return HtmlXPath.evaluate(content, expr, all: all, logs: logs);
  }

  List<String> _evalJson(
    String path,
    Object? content,
    bool all,
    List<String> logs,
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
    final values = JsonPath.evaluate(root, expr)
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
      final values = JsonPath.evaluate(json, expr)
          .map(_stringify)
          .where((v) => v.isNotEmpty)
          .toList();
      if (!all && values.length > 1) return <String>[values.first];
      return values;
    }

    if (content is String) {
      if (rule.startsWith('//') || rule.startsWith('/')) {
        return HtmlXPath.evaluate(content, rule, all: all, logs: logs);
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
  ) {
    final trimmed = rule.trim();
    final single = RegExp(r'^\{\{([\s\S]*)\}\}$').firstMatch(trimmed);
    if (single != null && !single.group(1)!.contains('}}')) {
      final raw = _resolveTemplateExpr(single.group(1)!.trim(), ctx, logs);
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
      buf.write(trimmed.substring(last, m.start));
      final raw = _resolveTemplateExpr(m.group(1)!.trim(), ctx, logs);
      buf.write(_stringify(raw));
      last = m.end;
    }
    buf.write(trimmed.substring(last));
    final text = buf.toString();
    return text.isEmpty ? const <String>[] : <String>[text];
  }

  Object? _resolveTemplateExpr(String expr, RuleContext ctx, List<String> logs) {
    if (expr.isEmpty) return null;
    if (expr.startsWith(r'$')) {
      final values = JsonPath.evaluate(ctx.variables, expr);
      return values.isEmpty ? null : values.first;
    }
    if ((expr.startsWith("'") && expr.endsWith("'")) ||
        (expr.startsWith('"') && expr.endsWith('"'))) {
      return expr.substring(1, expr.length - 1);
    }
    if (expr == 'baseUrl') return ctx.baseUrl;
    if (expr == 'sourceKey') return ctx.sourceKey;
    final getVar = RegExp(
      r'''^source\.getVariable\(\s*['"](.+?)['"]\s*\)$''',
    ).firstMatch(expr);
    if (getVar != null) {
      return ctx.variables[getVar.group(1)];
    }
    if (ctx.variables.containsKey(expr)) {
      return ctx.variables[expr];
    }
    if (num.tryParse(expr) != null) return expr;
    if (expr == 'true' || expr == 'false') return expr;
    logs.add('[template] 表达式暂不支持: {{$expr}}');
    return null;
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
