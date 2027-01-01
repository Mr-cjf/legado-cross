/// `java.getString(rule)` / `java.getElements(rule)` / `java.getElement(rule)` /
/// `java.setContent(text)` 受限本地文档桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado 同名方法的差异在此记录）：
/// - 由 [buildJsDocumentBridge] 返回 `Map<String, dynamic>`，供 JS 宿主注入
///   为 `java` 对象（或合并进现有 `java` 成员表）；全部成员是同步闭包，只对
///   本次求值的本地 HTML 文本做选择器匹配，不发起任何 IO/网络、不执行任何
///   JS、不递归调用求值器、不暴露原生对象或可变容器。
/// - 仅支持 [CssRule] 已实现的选择器：显式 CSS 用 `@css:` / `@CSS:` / `@css `
///   前缀（`legadoDefault: false`），Legado 默认规则与 `@@` 前缀走
///   `legadoDefault: true`。`@js:` / `<js>` / `{{}}` 模板、`:正则` 正则规则、
///   XPath（`//` / `/`）、JSONPath（`$`）、其它 `@` 指令、控制字符与
///   [CssRule] 上报的未支持伪类一律以 `E_CAPABILITY_UNSUPPORTED` 原子拒绝并
///   返回 null，不做降级猜测，也不把「能力缺失」当成「无匹配」。
/// - `getString(rule)`：单参 String，取首个匹配结果（`text` / 属性 / `html`
///   等提取语义完全由 [CssRule] 决定）；无匹配返回空字符串（真实空结果，
///   对齐 Legado `getString` 的 String 返回类型），输入非法或超限返回 null
///   并上报。空规则返回空字符串。
/// - `getElements(rule)`：单参 String，返回全部匹配结果的字符串数组
///   （`all: true`、`elementAsHtml: true`，结果列表不可变）：默认取每个
///   匹配元素的 outerHtml，规则末段是属性名（如 `a@href`、`@css:.x@data-id`）
///   时按 [CssRule] 的既有提取语义取该属性值；无匹配返回空数组。
///   结果数超过 [maxNodes] 或总字符数超过 [maxOutputLength] 时原子拒绝
///   （`E_RESOURCE_LIMIT`），不截断，也不返回元素对象或原生节点。
/// - `getElement(rule)`：单参 String，走与 `getElements` 相同的规则归一化与
///   [CssRule] 解析，但返回本地 Jsoup Elements 包装对象（见
///   `buildJsoupElementsObject`，只暴露 `size()` / `get(i)` / `select(css)` /
///   `text()` / `html()` / `toArray()` / `length` / `[i]` 等只读成员，不暴露
///   原生节点）。规则末段的 `@attr` / 固定提取器不改变返回的元素集合（只
///   应用选择器部分），需要取值时用 `getString` / `getElements`；无匹配返回
///   空 Elements（`size() === 0`）；结果数超过 [maxNodes] 时原子拒绝
///   （`E_RESOURCE_LIMIT`）。
/// - `setContent(text)`：单参 String，替换本次求值的文档内容并返回 null
///   （对应 Legado `void setContent`，JS 侧得到 null 而非伪造值）；仅作用于
///   当前桥实例——一次求值一个实例，内容按求值隔离，不影响其它求值或宿主
///   规则内容。非 String 或超过 [maxContentLength] 原子拒绝，原内容保持不变。
/// - 上限：[maxInputLength] 单次规则文本字符数、[maxContentLength] 文档内容
///   字符数（构造时传入的初始 `content` 超限则视为空文档，不接受）、
///   [maxOutputLength] 单次输出字符数、[maxNodes] 单次 `getElements` /
///   `getElement` 返回节点数、[maxCalls] 单次求值四个成员的合计调用数。
///   超限一律原子拒绝并上报 `E_RESOURCE_LIMIT`，不做截断。
/// - 错误脱敏：所有拒绝只向 [onError] 上报 `(错误码, 成员名)`，成员名固定为
///   `getString` / `getElements` / `getElement` / `setContent`；不含规则原文、
///   文档内容、解析日志、异常文本或堆栈。选择器解析与诊断只在桥内部消化。
/// - 多参调用（如 `getString(rule, all)`）属于未确认重载，按
///   `E_CAPABILITY_UNSUPPORTED` 拒绝；参数为 null/undefined/非字符串按
///   `E_JS_EXCEPTION` 拒绝。
library;

import 'package:html/dom.dart' as dom;

import '../contracts/rule_engine.dart';
import 'css_rule.dart';
import 'js_jsoup_bridge.dart';

/// 未传入实参的哨兵（与显式传入的 null/undefined 区分）。
const Object _unset = Object();

/// 单次规则文本默认上限（字符）。
const int defaultMaxInputLength = 4096;

/// 文档内容默认上限（字符）。
const int defaultMaxContentLength = 262144;

/// 单次输出默认上限（字符）。
const int defaultMaxOutputLength = 262144;

/// 单次 `getElements` 返回节点数默认上限。
const int defaultMaxNodes = 200;

/// 单次求值四个成员合计调用数默认上限。
const int defaultMaxCalls = 64;

/// 构造 `java.getString` / `java.getElements` / `java.getElement` /
/// `java.setContent` 受限本地桥。
///
/// - [content]：本次求值的初始文档内容；仅接受 String，其余类型或超长按空
///   文档处理（不伪造内容）。
/// - [onError]：脱敏诊断回调，只收到 `(错误码, 成员名)`。
/// - 各上限必须为正数，否则构造时抛 [ArgumentError]。
Map<String, dynamic> buildJsDocumentBridge({
  Object? content,
  required void Function(String code, String member) onError,
  int maxInputLength = defaultMaxInputLength,
  int maxContentLength = defaultMaxContentLength,
  int maxOutputLength = defaultMaxOutputLength,
  int maxNodes = defaultMaxNodes,
  int maxCalls = defaultMaxCalls,
}) {
  return JsDocumentBridge(
    content: content,
    onError: onError,
    maxInputLength: maxInputLength,
    maxContentLength: maxContentLength,
    maxOutputLength: maxOutputLength,
    maxNodes: maxNodes,
    maxCalls: maxCalls,
  ).hostMethods;
}

/// 单次求值的本地文档会话：持有内容副本、调用计数与受限成员表。
///
/// 一个求值新建一个实例；不共享任何可变状态，内容与计数按求值隔离。
class JsDocumentBridge {
  JsDocumentBridge({
    Object? content,
    required this.onError,
    this.maxInputLength = defaultMaxInputLength,
    this.maxContentLength = defaultMaxContentLength,
    this.maxOutputLength = defaultMaxOutputLength,
    this.maxNodes = defaultMaxNodes,
    this.maxCalls = defaultMaxCalls,
  }) : _content = content is String && content.length <= maxContentLength
           ? content
           : null {
    if (maxInputLength <= 0 ||
        maxContentLength <= 0 ||
        maxOutputLength <= 0 ||
        maxNodes <= 0 ||
        maxCalls <= 0) {
      throw ArgumentError('JsDocumentBridge 的上限参数必须为正数');
    }
  }

  /// 脱敏诊断回调：只收到 `(错误码, 成员名)`。
  final void Function(String code, String member) onError;

  /// 单次规则文本字符数上限。
  final int maxInputLength;

  /// 文档内容字符数上限。
  final int maxContentLength;

  /// 单次输出字符数上限。
  final int maxOutputLength;

  /// 单次 `getElements` / `getElement` 返回节点数上限。
  final int maxNodes;

  /// 单次求值四个成员的合计调用数上限。
  final int maxCalls;

  String? _content;
  int _calls = 0;

  /// 本次求值已消耗的调用次数。
  int get callsUsed => _calls;

  /// 交给 JS 宿主注入的成员表：仅这四个受限成员，无其它键。
  Map<String, dynamic> get hostMethods => <String, dynamic>{
    'getString': getString,
    'getElements': getElements,
    'getElement': getElement,
    'setContent': setContent,
  };

  /// `java.getString(rule)`：取首个匹配结果；无匹配返回空字符串。
  dynamic getString([
    dynamic rule = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
  ]) {
    const member = 'getString';
    if (_hasExtraArgs(b, c, d, e)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    if (!_consumeCall(member)) return null;
    final prepared = _prepareRule(rule, member);
    if (prepared == null) return null;
    final values = _evaluate(
      prepared,
      member,
      all: false,
      elementAsHtml: false,
    );
    if (values == null) return null;
    if (values.isEmpty) return '';
    final value = values.first;
    if (value.length > maxOutputLength) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    return value;
  }

  /// `java.getElements(rule)`：返回匹配元素的 outerHtml 字符串数组。
  dynamic getElements([
    dynamic rule = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
  ]) {
    const member = 'getElements';
    if (_hasExtraArgs(b, c, d, e)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    if (!_consumeCall(member)) return null;
    final prepared = _prepareRule(rule, member);
    if (prepared == null) return null;
    final values = _evaluate(prepared, member, all: true, elementAsHtml: true);
    if (values == null) return null;
    if (values.length > maxNodes) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    var total = 0;
    for (final value in values) {
      total += value.length;
      if (total > maxOutputLength) {
        return _reject(RuleDiagnosticCode.resourceLimit, member);
      }
    }
    return List<String>.unmodifiable(values);
  }

  /// `java.getElement(rule)`：返回匹配元素的 Jsoup Elements 包装对象。
  dynamic getElement([
    dynamic rule = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
  ]) {
    const member = 'getElement';
    if (_hasExtraArgs(b, c, d, e)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    if (!_consumeCall(member)) return null;
    final prepared = _prepareRule(rule, member);
    if (prepared == null) return null;
    final elements = _evaluateElements(prepared, member);
    if (elements == null) return null;
    if (elements.length > maxNodes) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    return buildJsoupElementsObject(elements);
  }

  /// `java.setContent(text)`：替换本次求值的文档内容，返回 null。
  dynamic setContent([
    dynamic text = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
  ]) {
    const member = 'setContent';
    if (_hasExtraArgs(b, c, d, e)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    if (!_consumeCall(member)) return null;
    if (text is! String) {
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    if (text.length > maxContentLength) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    _content = text;
    return null;
  }

  /// 消耗一次调用预算；超限上报 `E_RESOURCE_LIMIT` 并返回 false。
  bool _consumeCall(String member) {
    if (_calls >= maxCalls) {
      _reject(RuleDiagnosticCode.resourceLimit, member);
      return false;
    }
    _calls++;
    return true;
  }

  /// 校验并归一化规则：仅放行本地 DOM 选择器，其余明确拒绝。
  _PreparedRule? _prepareRule(dynamic rule, String member) {
    if (rule is! String) {
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    if (rule.length > maxInputLength) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    final trimmed = rule.trim();
    if (trimmed.isEmpty) {
      return const _PreparedRule('', legadoDefault: true);
    }
    if (_hasControlCharacters(trimmed)) {
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    if (_hasScriptMarkers(trimmed)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    // 显式 CSS 前缀：交给 CssRule 的标准 CSS 路径。
    if (trimmed.startsWith('@css:') || trimmed.startsWith('@CSS:')) {
      return _PreparedRule(trimmed.substring(5).trim(), legadoDefault: false);
    }
    if (trimmed == '@css' || trimmed.startsWith('@css ')) {
      final body = trimmed.length > 4 ? trimmed.substring(5).trim() : '';
      return _PreparedRule(body, legadoDefault: false);
    }
    // Legado 默认规则（`@@` 可省）。
    if (trimmed.startsWith('@@')) {
      return _PreparedRule(trimmed.substring(2).trim(), legadoDefault: true);
    }
    // 其它 `@` 指令与正则 / XPath / JSONPath / 模板前缀：未支持，明确拒绝。
    if (trimmed.startsWith('@') ||
        trimmed.startsWith(':') ||
        trimmed.startsWith('/') ||
        trimmed.startsWith(r'$')) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    return _PreparedRule(trimmed, legadoDefault: true);
  }

  /// 调用 [CssRule.evaluate] 并把未支持 / 失败日志映射为脱敏拒绝。
  List<String>? _evaluate(
    _PreparedRule prepared,
    String member, {
    required bool all,
    required bool elementAsHtml,
  }) {
    if (prepared.rule.isEmpty) return const <String>[];
    final content = _content;
    if (content == null) return const <String>[];
    final logs = <String>[];
    final diagnostics = <JsDiagnostic>[];
    final List<String> values;
    try {
      values = CssRule.evaluate(
        content,
        prepared.rule,
        all: all,
        logs: logs,
        legadoDefault: prepared.legadoDefault,
        diagnostics: diagnostics,
        elementAsHtml: elementAsHtml,
      );
    } catch (_) {
      // 底层异常文本一律不外传。
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    if (diagnostics.any(
      (d) => d.code == RuleDiagnosticCode.capabilityUnsupported,
    )) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    if (logs.any(_isUnsupportedLog)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    if (logs.any(_isFailureLog)) {
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    return values;
  }

  /// 调用 [CssRule.evaluateElements] 并把未支持 / 失败日志映射为脱敏拒绝。
  List<dom.Element>? _evaluateElements(_PreparedRule prepared, String member) {
    if (prepared.rule.isEmpty) return const <dom.Element>[];
    final content = _content;
    if (content == null) return const <dom.Element>[];
    final logs = <String>[];
    final diagnostics = <JsDiagnostic>[];
    final List<dom.Element> elements;
    try {
      elements = CssRule.evaluateElements(
        content,
        prepared.rule,
        logs: logs,
        legadoDefault: prepared.legadoDefault,
        diagnostics: diagnostics,
      );
    } catch (_) {
      // 底层异常文本一律不外传。
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    if (diagnostics.any(
      (d) => d.code == RuleDiagnosticCode.capabilityUnsupported,
    )) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    if (logs.any(_isUnsupportedLog)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    if (logs.any(_isFailureLog)) {
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    return elements;
  }

  /// 上报脱敏诊断并返回 null（不泄露任何输入片段与底层文本）。
  Null _reject(String code, String member) {
    try {
      onError(code, member);
    } catch (_) {
      // 诊断回调异常不影响拒绝结果。
    }
    return null;
  }

  /// 规则是否携带脚本 / 模板痕迹（不递归执行脚本，直接拒绝）。
  static bool _hasScriptMarkers(String rule) {
    final lower = rule.toLowerCase();
    if (lower.contains('<js') ||
        lower.contains('</js') ||
        lower.contains('@js:') ||
        lower.contains('@js ') ||
        lower.endsWith('@js')) {
      return true;
    }
    return rule.contains('{{') || rule.contains('}}');
  }

  static bool _isUnsupportedLog(String log) =>
      log.contains('无法解析 Legado 选择器片段') || log.contains('暂不支持的能力');

  static bool _isFailureLog(String log) =>
      log.contains('选择器执行失败') ||
      log.contains('HTML 解析失败') ||
      log.contains('内容不是 HTML 字符串');

  static bool _hasControlCharacters(String value) {
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }
}

/// 是否存在多余实参（未确认重载）：任一可选参数被显式传入即视为重载调用。
bool _hasExtraArgs(dynamic b, dynamic c, dynamic d, dynamic e) =>
    !identical(b, _unset) ||
    !identical(c, _unset) ||
    !identical(d, _unset) ||
    !identical(e, _unset);

/// 归一化后的规则与求值路径。
class _PreparedRule {
  const _PreparedRule(this.rule, {required this.legadoDefault});

  final String rule;
  final bool legadoDefault;
}
