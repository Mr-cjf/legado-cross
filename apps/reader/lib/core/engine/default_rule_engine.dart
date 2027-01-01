import 'dart:async';
import 'dart:convert';

import '../contracts/rule_engine.dart';
import '../parser/conditional_static_selector.dart';
import '../services/http_log_sanitizer.dart';
import 'css_rule.dart';
import 'html_xpath.dart';
import 'js_evaluator.dart';
import 'js_execution_context.dart';
import 'js_execution_evaluator.dart';
import 'json_path.dart';
import 'regex_rule.dart';
import 'rule_parser.dart';
import 'static_pure_js.dart';
import 'static_url_transform.dart';

/// `@js:` / `<js>` 路由：规则前缀（若有）、脚本正文、未闭合说明与标记类型。
typedef _JsRoute = ({
  String? baseRule,
  String script,
  String? incompleteReason,
  String kind,
});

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
/// - `||`（首个非空）、`&&`（标量拼接 / 按索引合并；列表容器上下文按分支
///   顺序追加）、`%%`（交叉合并）
/// - `@get:` 取书源变量、`{{}}` 模板（纯变量/JSONPath 子集；注入 [JsEvaluator] 后交给 JS；
///   需要 JS 引擎而未接入时输出 `E_CAPABILITY_UNSUPPORTED` 诊断）
/// - `@js:` / `<js>` / `base@js:`：委托给 [JsEvaluator]；未注入时先尝试
///   受限静态子集（含按当前页面 URL 选择分支），子集外记录"暂不支持"
///   日志、输出 `E_CAPABILITY_UNSUPPORTED` 诊断并返回空结果
class DefaultRuleEngine implements JsExecutionRuleEngine {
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
      execution: request.execution,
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

  @override
  JsExecutionContext? beginJsExecution({
    Duration budget = const Duration(seconds: 30),
  }) {
    final evaluator = _js;
    if (evaluator is JsExecutionEvaluator) {
      return evaluator.beginExecution(budget: budget);
    }
    return null;
  }

  @override
  Future<RuleResponse> evaluateWithExecution(RuleRequest request) =>
      evaluate(request);

  // ------------------------------------------------------------ 组合运算

  Future<List<String>> _evalRule(
    String rule,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
    JsExecutionContext? execution,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];

    // `||`：首个非空分支
    final orParts = _splitRuleTopLevel(trimmed, '||');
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
          execution: execution,
        );
        if (result.any((value) => value.isNotEmpty)) {
          logs.add('[||] 命中分支: ${part.trim()}');
          return result;
        }
      }
      logs.add('[||] 所有分支结果均为空: $trimmed');
      return const <String>[];
    }

    // `&&`：拼接合并
    final andParts = _splitRuleTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      return _evalAnd(
        andParts,
        content,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
        execution: execution,
      );
    }

    // `%%`：交叉合并
    final crossParts = _splitRuleTopLevel(trimmed, '%%');
    if (crossParts.length > 1) {
      return _evalCross(
        crossParts,
        content,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
        execution: execution,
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
      execution: execution,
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
    JsExecutionContext? execution,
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
          execution: execution,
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
          execution: execution,
        ),
      );
    }
    // 列表容器上下文（bookList / chapterList 等）：`&&` 按分支出现顺序追加，
    // 每个分支命中的容器条目完整保留（对应 Legado `getElements` 语义）。
    // 标量字段上下文不进入此分支，保持原有按索引拼接行为不变。
    if (_isListContainerContext(ctx)) {
      final out = <String>[];
      for (final list in results) {
        for (final value in list) {
          if (value.isNotEmpty) out.add(value);
        }
      }
      return out;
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

  /// 当前求值是否处于「列表容器」上下文（bookList / chapterList / init 等）。
  ///
  /// 解析层通过 [RuleContext.cssElementAsHtml] / [RuleContext.xpathElementAsXml]
  /// 标记容器字段：命中元素以原始 HTML/XML 保留，交给后续条目字段继续解析；
  /// 单值字段（name、author 等）该标记为 false，走标量规则语义。
  static bool _isListContainerContext(RuleContext ctx) =>
      ctx.cssElementAsHtml || ctx.xpathElementAsXml;

  Future<List<String>> _evalCross(
    List<String> parts,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
    JsExecutionContext? execution,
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
        execution: execution,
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

  /// 在顶层拆分组合符，同时保护引号、括号、`##` 替换与 JS 脚本字面量。
  ///
  /// `@js:` / `<js>` 内部自带的顶层逻辑运算只有在右侧是下一个书源规则段
  ///（以 `@` 或 `<js>` 开头）时才作为外层组合符拆开。
  List<String> _splitRuleTopLevel(String rule, String separator) {
    final out = <String>[];
    final buf = StringBuffer();
    var depth = 0;
    String? quote;
    var inAtJs = false;
    var i = 0;

    while (i < rule.length) {
      final c = rule[i];

      if (inAtJs) {
        final literalEnd = RuleParser.skipJsLiteral(rule, i);
        if (literalEnd != null) {
          buf.write(rule.substring(i, literalEnd));
          i = literalEnd;
          continue;
        }
        if (c == '\\' && i + 1 < rule.length) {
          buf.write(rule.substring(i, i + 2));
          i += 2;
          continue;
        }
        if (c == '(' || c == '[' || c == '{') {
          depth++;
          buf.write(c);
          i++;
          continue;
        }
        if (c == ')' || c == ']' || c == '}') {
          if (depth > 0) depth--;
          buf.write(c);
          i++;
          continue;
        }
        if (depth == 0 && rule.startsWith(separator, i)) {
          if (separator == r'##$##' ||
              _isRuleContinuation(rule, i + separator.length)) {
            out.add(buf.toString());
            buf.clear();
            i += separator.length;
            depth = 0;
            inAtJs = false;
            continue;
          }
        }
        if (depth == 0 && rule.startsWith('##', i)) {
          buf.write(rule.substring(i));
          break;
        }
        buf.write(c);
        i++;
        continue;
      }

      if (quote != null) {
        buf.write(c);
        if (c == '\\' && i + 1 < rule.length) {
          i++;
          buf.write(rule[i]);
        } else if (c == quote) {
          quote = null;
        }
        i++;
        continue;
      }
      if (c == "'" || c == '"') {
        quote = c;
        buf.write(c);
        i++;
        continue;
      }
      if (c == '(' || c == '[' || c == '{') {
        depth++;
        buf.write(c);
        i++;
        continue;
      }
      if (c == ')' || c == ']' || c == '}') {
        if (depth > 0) depth--;
        buf.write(c);
        i++;
        continue;
      }
      if (depth == 0 && rule.startsWith('@js:', i)) {
        inAtJs = true;
        buf.write('@js:');
        i += 4;
        continue;
      }
      if (depth == 0 && rule.startsWith('<js>', i)) {
        final close = RuleParser.findJsTagEnd(rule, i + 4);
        final end = close < 0 ? rule.length : close + 5;
        buf.write(rule.substring(i, end));
        i = end;
        continue;
      }
      if (depth == 0 && rule.startsWith(separator, i)) {
        out.add(buf.toString());
        buf.clear();
        i += separator.length;
        continue;
      }
      if (depth == 0 && rule.startsWith('##', i)) {
        buf.write(rule.substring(i));
        break;
      }
      buf.write(c);
      i++;
    }

    out.add(buf.toString());
    return out;
  }

  bool _isTextOrAttributeXPath(String rule) {
    final r = rule.trim();
    return RegExp(r'/(?:text\(\)|@[A-Za-z_][A-Za-z0-9_:.-]*)$').hasMatch(r);
  }

  bool _isRuleContinuation(String rule, int start) {
    var i = start;
    while (i < rule.length) {
      final cu = rule.codeUnitAt(i);
      if (cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0D) {
        i++;
      } else {
        break;
      }
    }
    if (i >= rule.length) return false;
    return rule[i] == '@' || rule.startsWith('<js>', i);
  }

  ReplacementSplit _splitReplacementRule(String rule) {
    final idx = _findReplacementStart(rule);
    if (idx < 0) {
      return ReplacementSplit(rule: rule);
    }
    var body = rule.substring(0, idx);
    var rest = rule.substring(idx + 2);
    var replaceAll = false;
    if (rest.endsWith('###')) {
      replaceAll = true;
      rest = rest.substring(0, rest.length - 3);
    }
    String pattern;
    String replacement;
    final second = rest.indexOf('##');
    if (second < 0) {
      pattern = rest;
      replacement = '';
    } else {
      pattern = rest.substring(0, second);
      replacement = rest.substring(second + 2);
    }
    return ReplacementSplit(
      rule: body,
      pattern: pattern,
      replacement: replacement,
      replaceAll: replaceAll,
    );
  }

  int _findReplacementStart(String rule) {
    var depth = 0;
    String? quote;
    var inAtJs = false;
    var i = 0;
    while (i < rule.length) {
      final c = rule[i];
      if (inAtJs) {
        final literalEnd = RuleParser.skipJsLiteral(rule, i);
        if (literalEnd != null) {
          i = literalEnd;
          continue;
        }
      }
      if (quote != null) {
        if (c == '\\' && i + 1 < rule.length) {
          i += 2;
          continue;
        }
        if (c == quote) quote = null;
        i++;
        continue;
      }
      if (c == "'" || c == '"' || c == '`') {
        quote = c;
        i++;
        continue;
      }
      if (c == '(' || c == '[' || c == '{') {
        depth++;
        i++;
        continue;
      }
      if (c == ')' || c == ']' || c == '}') {
        if (depth > 0) depth--;
        i++;
        continue;
      }
      if (depth == 0 && !inAtJs && rule.startsWith('@js:', i)) {
        inAtJs = true;
        i += 4;
        continue;
      }
      if (depth == 0 && !inAtJs && rule.startsWith('<js>', i)) {
        final close = RuleParser.findJsTagEnd(rule, i + 4);
        if (close < 0) return -1;
        i = close + 5;
        continue;
      }
      if (depth == 0 && rule.startsWith('##', i)) {
        return i;
      }
      i++;
    }
    return -1;
  }

  _JsRoute? _findJsRoute(String rule) {
    var depth = 0;
    String? quote;
    var i = 0;
    while (i < rule.length) {
      final c = rule[i];
      if (quote != null) {
        if (c == '\\' && i + 1 < rule.length) {
          i += 2;
          continue;
        }
        if (c == quote) quote = null;
        i++;
        continue;
      }
      if (c == "'" || c == '"') {
        quote = c;
        i++;
        continue;
      }
      if (c == '(' || c == '[' || c == '{') {
        depth++;
        i++;
        continue;
      }
      if (c == ')' || c == ']' || c == '}') {
        if (depth > 0) depth--;
        i++;
        continue;
      }
      if (depth == 0 && rule.startsWith('##', i)) return null;
      if (depth == 0 && rule.startsWith('@js:', i)) {
        final base = rule.substring(0, i).trim();
        return (
          baseRule: base.isEmpty ? null : base,
          script: rule.substring(i + 4),
          incompleteReason: null,
          kind: '@js',
        );
      }
      if (depth == 0 && rule.startsWith('<js>', i)) {
        final close = RuleParser.findJsTagEnd(rule, i + 4);
        return (
          baseRule: null,
          script: close < 0 ? rule : rule.substring(i + 4, close),
          incompleteReason: _jsTagIncompleteReason(rule, i, close),
          kind: '<js>',
        );
      }
      i++;
    }
    return null;
  }

  /// `<js>...</js>` 必须完整消费整个表达式：标签外不能有前缀或非空尾随
  /// 代码（多个 `<js>` 标签同样属于尾随代码）。返回 null 表示完整。
  String? _jsTagIncompleteReason(String rule, int start, int close) {
    if (close < 0) return '缺少 </js> 闭合标签';
    if (rule.substring(0, start).trim().isNotEmpty) {
      return '<js> 标签前存在未被消费的代码';
    }
    if (rule.substring(close + 5).trim().isNotEmpty) {
      return '<js> 标签后存在非空尾随代码或其它 <js> 标签';
    }
    return null;
  }

  Future<List<String>> _evalJsRoute(
    _JsRoute route,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
    JsExecutionContext? execution,
  }) async {
    if (_js == null && route.incompleteReason != null) {
      logs.add(
        '[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持'
        '（${route.incompleteReason}）',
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
    final baseRule = route.baseRule;
    // 路由已剥去一层 JS 标记，这里只识别裸 if，拒绝重复包裹。
    if (_js == null &&
        baseRule == null &&
        route.script.trimLeft().startsWith('if')) {
      final conditional = ConditionalStaticSelector.tryParse(route.script);
      if (conditional != null) {
        final selector = conditional.selectorFor(ctx.baseUrl).trim();
        if (selector.isEmpty) return const <String>[];
        // 分支是普通规则，避免把内嵌 JS 再送回静态条件路由。
        if (_findJsRoute(selector) == null) {
          return _evalRule(
            selector,
            content,
            ctx,
            mode,
            logs,
            diagnostics,
            session: session,
            execution: execution,
          );
        }
      }
    }
    Object? jsContent = content;
    if (baseRule != null) {
      final baseMode =
          _js == null &&
              mode == RuleResultMode.first &&
              !_isTextOrAttributeXPath(baseRule)
          ? RuleResultMode.first
          : RuleResultMode.all;
      final baseValues = await _evalRule(
        baseRule,
        content,
        ctx.withXPathElementAsXml(false),
        baseMode,
        logs,
        diagnostics,
        session: session,
        execution: execution,
      );
      if (baseValues.isEmpty) {
        if (_js == null) {
          // 未注入 evaluator 时仍要对脚本做受限静态判定，避免复杂脚本静默为空。
          await _evalJs(
            route.script,
            '',
            ctx,
            mode,
            logs,
            diagnostics,
            session: session,
            execution: execution,
            ruleLabel: _jsRouteLabel(route),
          );
        }
        return const <String>[];
      }
      // 未注入 evaluator 的列表结果逐项后处理；外部 evaluator 保持历史兼容，
      // 以换行拼接后的整体文本作为 result。
      if (_js == null && mode == RuleResultMode.all) {
        final out = <String>[];
        for (final baseValue in baseValues) {
          out.addAll(
            await _evalJs(
              route.script,
              baseValue,
              ctx,
              RuleResultMode.first,
              logs,
              diagnostics,
              session: session,
              execution: execution,
              ruleLabel: _jsRouteLabel(route),
            ),
          );
        }
        return out;
      }
      jsContent = baseValues.join('\n');
    }
    return _evalJs(
      route.script,
      jsContent,
      ctx,
      mode,
      logs,
      diagnostics,
      session: session,
      execution: execution,
      ruleLabel: _jsRouteLabel(route),
    );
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
    JsExecutionContext? execution,
  }) async {
    // `##$##` 独立模板语法：先于普通 `##` 替换识别。
    //
    // 真实书源的 `##$##` 也可能是合法 `##pattern##replacement`：`$` 是正则
    // 结尾锚点，替换文本是 URL 尾随选项（`,{...}`，可含单引号 JS 字面量），
    // 用于把请求选项追加到地址末尾。带选择器前缀的这类规则必须优先走现有
    // 正则替换，替换结果再由 URL 解析层按既有路径拆分地址与尾选项，不能把
    // 尾选项当模板表达式求值。
    if (!_isUrlOptionDollarReplacement(rule)) {
      final templateParts = _splitRuleTopLevel(rule, r'##$##');
      if (templateParts.length > 1) {
        final baseRule = templateParts.first.trim();
        final template = templateParts.sublist(1).join(r'##$##');
        final baseValues = await _evalSegmentBase(
          baseRule,
          content,
          ctx,
          mode,
          logs,
          diagnostics,
          session: session,
          execution: execution,
        );
        return _evalDollarTemplate(
          baseValues,
          template,
          ctx,
          mode,
          logs,
          diagnostics,
          session: session,
          execution: execution,
        );
      }
    }

    final split = _splitReplacementRule(rule);
    final baseRule = split.rule.trim();
    var values = await _evalSegmentBase(
      baseRule,
      content,
      ctx,
      mode,
      logs,
      diagnostics,
      session: session,
      execution: execution,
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

  /// 规则是否为「带选择器前缀的 `##$##<URL 尾随选项>`」形式。
  ///
  /// 该形式整体是合法 `##pattern##replacement`：pattern 为 `$`（正则结尾
  /// 锚点），replacement 是 `,{...}` 形式的请求选项（真实书源常用单引号 JS
  /// 字面量）。这里只做形态判定，不解析选项内容、不改写引号；替换得到的
  /// `<地址>,{...}` 仍由 URL 解析层按既有路径校验与拆分。未命中时保持原有
  /// `##$##` 模板求值及其诊断不变。
  bool _isUrlOptionDollarReplacement(String rule) {
    final split = _splitReplacementRule(rule);
    if (!split.hasReplacement || split.pattern != r'$') return false;
    if (split.rule.trim().isEmpty) return false;
    return _isUrlOptionSuffix(split.replacement);
  }

  /// `,{...}` 形态判定：`$` 替换后追加到地址末尾的 URL 尾随选项。
  bool _isUrlOptionSuffix(String replacement) {
    final text = replacement.trimLeft();
    if (!text.startsWith(',')) return false;
    var i = 1;
    while (i < text.length &&
        _isOptionStructuralWhitespace(text.codeUnitAt(i))) {
      i++;
    }
    return i < text.length && text[i] == '{' && text.endsWith('}');
  }

  static bool _isOptionStructuralWhitespace(int unit) =>
      unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d;

  Future<List<String>> _evalSegmentBase(
    String rule,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
    JsExecutionContext? execution,
  }) async {
    final route = _findJsRoute(rule);
    if (route != null) {
      return _evalJsRoute(
        route,
        content,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
        execution: execution,
      );
    }
    return _evalBase(
      rule,
      content,
      ctx,
      mode,
      logs,
      diagnostics,
      session: session,
      execution: execution,
    );
  }

  Future<List<String>> _evalBase(
    String rule,
    Object? content,
    RuleContext ctx,
    RuleResultMode mode,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    RuleEvaluationSession? session,
    JsExecutionContext? execution,
  }) async {
    if (rule.isEmpty) {
      if (content is String && content.isNotEmpty) return <String>[content];
      return const <String>[];
    }
    final all = mode == RuleResultMode.all;

    // JS 规则（引号/括号内的 @js: 与 <js> 不触发）
    final jsRoute = _findJsRoute(rule);
    if (jsRoute != null) {
      return _evalJsRoute(
        jsRoute,
        content,
        ctx,
        mode,
        logs,
        diagnostics,
        session: session,
        execution: execution,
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
          execution: execution,
          ruleLabel: '模板',
        );
      }
      return _evalTemplate(rule, ctx, mode, logs, diagnostics);
    }

    // 显式前缀
    if (rule.startsWith('@XPath:')) {
      return _evalXPath(
        rule.substring(7),
        content,
        all,
        logs,
        diagnostics,
        elementAsXml: ctx.xpathElementAsXml,
      );
    }
    if (rule.startsWith('@xpath:')) {
      return _evalXPath(
        rule.substring(7),
        content,
        all,
        logs,
        diagnostics,
        elementAsXml: ctx.xpathElementAsXml,
      );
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
        elementAsHtml: ctx.cssElementAsHtml,
      );
    }
    if (rule.startsWith('@CSS:')) {
      return CssRule.evaluate(
        content,
        rule.substring(5),
        all: all,
        logs: logs,
        diagnostics: diagnostics,
        elementAsHtml: ctx.cssElementAsHtml,
      );
    }
    if (rule == '@css' || rule.startsWith('@css ')) {
      return CssRule.evaluate(
        content,
        rule.length > 4 ? rule.substring(5) : '',
        all: all,
        logs: logs,
        diagnostics: diagnostics,
        elementAsHtml: ctx.cssElementAsHtml,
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
      elementAsXml: ctx.xpathElementAsXml,
      elementAsHtml: ctx.cssElementAsHtml,
      rootElementAttributes: ctx.rootElementAttributes,
      legadoUrlExtractor: ctx.legadoUrlExtractor,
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
    JsExecutionContext? execution,
    String? ruleLabel,
  }) async {
    final evaluator = _js;
    if (evaluator == null) {
      if (!asTemplate) {
        // 只有真实字符串才是 JS 的 `result`；Map / List 等对象的 JSON
        // 序列化文本不是 String(result) 的 JS 语义，不能拿来字符串匹配。
        final hasStringResult = content is String;
        final resultText = hasStringResult ? content : '';
        final staticOutcome = StaticPureJs.evaluate(script, result: resultText);
        if (staticOutcome.supported &&
            (hasStringResult || staticOutcome.isConstantLiteral)) {
          var values = staticOutcome.values;
          if (mode == RuleResultMode.first && values.length > 1) {
            values = <String>[values.first];
          }
          return values;
        }
        // 受限的纯 URL 变换子集：声明式「按当前页面地址重建地址」脚本。
        final urlOutcome = StaticUrlTransform.evaluate(
          script,
          baseUrl: ctx.baseUrl,
          result: resultText,
        );
        if (urlOutcome.supported) {
          return <String>[urlOutcome.value ?? ''];
        }
        logs.add(
          '[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持'
          '（${staticOutcome.reason ?? (staticOutcome.supported ? 'String(result) 仅支持真实字符串内容' : '脚本不在受限静态纯函数模板内')}）',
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
      logs.add('[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持');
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
        execution: execution,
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
      final message = _jsFailureMessage(e, ruleLabel: ruleLabel);
      logs.add(message);
      _addDiagnostic(
        diagnostics,
        JsDiagnostic(
          code: RuleDiagnosticCode.jsException,
          message: message,
          capability: 'js',
          errorType: _safeJsErrorType(e),
        ),
      );
      return const <String>[];
    }
  }

  /// 调用 [evaluator]：
  /// - 提供共享 [execution] 时，仅支持 `evaluateWithExecution` 的实现可执行；
  ///   其余实现固定拒绝，不能丢失预算后回退同步路径；
  /// - 未提供 [execution] 时保持旧路径：会话透传实现走 `evaluateWithSession`，
  ///   其余实现走原有 `evaluate` 签名调用。
  Future<JsEvaluationResult> _invokeJs(
    JsEvaluator evaluator,
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
    RuleEvaluationSession? session,
    JsExecutionContext? execution,
  }) {
    if (execution != null) {
      if (evaluator is JsExecutionEvaluator) {
        return evaluator.evaluateWithExecution(
          script,
          content: content,
          context: context,
          execution: execution,
          asTemplate: asTemplate,
        );
      }
      return Future<JsEvaluationResult>.value(
        const JsEvaluationResult(
          diagnostics: <JsDiagnostic>[
            JsDiagnostic(
              code: RuleDiagnosticCode.capabilityUnsupported,
              message: '[js] 当前 JS 求值器不支持共享执行预算，已拒绝执行',
              capability: 'js',
              errorType: 'ASYNC_UNSAFE',
            ),
          ],
        ),
      );
    }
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
    List<JsDiagnostic> diagnostics, {
    bool elementAsXml = false,
  }) {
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
      elementAsXml: elementAsXml,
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
    ).map(_stringify).where((v) => v.isNotEmpty).toList();
    if (!all && values.length > 1) return <String>[values.first];
    return values;
  }

  List<String> _evalDefault(
    String rule,
    Object? content,
    bool all,
    List<String> logs,
    List<JsDiagnostic> diagnostics, {
    bool elementAsXml = false,
    bool elementAsHtml = false,
    bool rootElementAttributes = false,
    bool legadoUrlExtractor = false,
  }) {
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
      ).map(_stringify).where((v) => v.isNotEmpty).toList();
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
          elementAsXml: elementAsXml,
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
        elementAsHtml: elementAsHtml,
        rootElementAttributes: rootElementAttributes,
        legadoUrlExtractor: legadoUrlExtractor,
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
        final values = raw.map(_stringify).where((v) => v.isNotEmpty).toList();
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
    final getVar = RegExp(r'''^source\.getVariable\(\s*['"](.+?)['"]\s*\)$''')
        .firstMatch(expr);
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
    JsExecutionContext? execution,
    String? ruleLabel,
  }) async {
    try {
      final result = await _invokeJs(
        evaluator,
        template,
        content: content,
        context: ctx,
        asTemplate: true,
        session: session,
        execution: execution,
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
      final message = _jsFailureMessage(e, ruleLabel: ruleLabel);
      logs.add(message);
      _addDiagnostic(
        diagnostics,
        JsDiagnostic(
          code: RuleDiagnosticCode.jsException,
          message: message,
          capability: 'js',
          errorType: _safeJsErrorType(e),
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
    JsExecutionContext? execution,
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
            execution: execution,
            ruleLabel: r'##$## 模板',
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

  /// JS 求值失败消息：规则名（若有）+ 脱敏异常类型与简要信息。
  ///
  /// 异常原文可能携带脚本正文、URL 查询串与凭据：只保留截断后的摘要，
  /// 不回显完整规则脚本或异常栈；错误码仍固定为
  /// [RuleDiagnosticCode.jsException]。
  static String _jsFailureMessage(Object error, {String? ruleLabel}) {
    final type = _safeJsErrorType(error);
    String raw;
    try {
      raw = error.toString();
    } catch (_) {
      raw = '';
    }
    final detail = _safeDiagnosticFragment(raw, maxLength: 200);
    final label = ruleLabel?.trim() ?? '';
    final prefix = label.isEmpty ? '[js] JS 执行失败' : '[js] JS 执行失败（规则: $label）';
    if (detail == null) return '$prefix: $type（详情已脱敏）';
    return '$prefix: $type: $detail';
  }

  /// 脱敏异常类型：仅输出契约允许的固定分类，不暴露任意异常类名或泛型参数。
  static String _safeJsErrorType(Object error) {
    if (error is TimeoutException) return 'TimeoutException';
    if (error is TypeError) return 'TypeError';
    if (error is RangeError) return 'RangeError';
    if (error is Error) return 'Error';
    return 'other';
  }

  /// 诊断文本的安全摘要：去脚本正文、换行、URL 查询串/凭据并限长。
  ///
  /// 只用于定位，绝不回显完整规则脚本或异常栈。
  static String? _safeDiagnosticFragment(
    String? raw, {
    required int maxLength,
  }) {
    var text = raw?.trim() ?? '';
    if (text.isEmpty) return null;
    // 先截断超长异常文本，避免对整段异常栈做正则扫描。
    if (text.length > 4000) text = text.substring(0, 4000);
    // 脚本标记及其后的正文不进入日志/诊断（`@js:` / `<js>` / `</js>`）。
    final marker = _jsScriptMarker.firstMatch(text);
    if (marker != null) text = text.substring(0, marker.start);
    // 模板正文 `{{...}}` 视为脚本，整段丢弃。
    text = text.replaceAll(_inlineTemplate, ' ');
    // 残余的脚本特征文本（函数体、箭头函数、变量声明）整体舍弃。
    if (_scriptLikeFragment.hasMatch(text)) text = '';
    text = text.replaceAll(_whitespaceRun, ' ').trim();
    // URL 的凭据与查询串/片段不进入消息（保留 scheme://host/path）。
    text = text.replaceAllMapped(_urlUserInfo, (match) => '${match[1]}***@');
    text = text.replaceAllMapped(
      _urlQueryOrFragment,
      (match) => '${match[1]}?***',
    );
    text = HttpLogSanitizer.redactBody(text).trim();
    if (text.isEmpty) return null;
    if (text.length <= maxLength) return text;
    return '${text.substring(0, maxLength)}…';
  }

  /// `@js:` / `<js>` 规则名（若有前缀规则）+ 标记类型。
  static String _jsRouteLabel(_JsRoute route) {
    final base = _safeDiagnosticFragment(route.baseRule, maxLength: 60);
    return base == null ? route.kind : '$base ${route.kind}';
  }

  static final RegExp _jsScriptMarker = RegExp(r'@js:|<js>|</js>');
  static final RegExp _inlineTemplate = RegExp(r'\{\{[\s\S]*?\}\}');
  static final RegExp _scriptLikeFragment = RegExp(
    r'function\s*\(|=>|\b(?:var|let|const|return)\s|===|!==',
  );
  static final RegExp _whitespaceRun = RegExp(r'\s+');
  static final RegExp _urlUserInfo = RegExp(
    r'([A-Za-z][A-Za-z0-9+.\-]*://)[^\s/?#@]+@',
  );
  static final RegExp _urlQueryOrFragment = RegExp(
    r'([A-Za-z][A-Za-z0-9+.\-]*://[^\s?#]+)[?#][^\s]*',
  );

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
