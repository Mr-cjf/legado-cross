/// `java.getString(rule)` / `java.getStringList(rule)` / `java.getElements(rule)` /
/// `java.getElement(rule)` / `java.setContent(text)` 受限本地文档桥。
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
/// - `getString(rule)` / `getString(rule, mContent)` / `getString(rule, mContent, isUrl)` /
///   `getString(rule, unescape)`：取首个匹配结果（`text` / 属性 / `html`
///   等提取语义完全由 [CssRule] 决定）。第二参为 String 时按 mContent 在独立
///   本地 DOM 上求值（只作用于本次调用，不改写桥的当前文档内容）；第二参为
///   布尔时表示 unescape（true 对结果按 HTML4 实体反转义；单参等价 false，
///   保持既有输出）；第三参 `isUrl` 为 true 时把结果按当前 baseUrl 解析为绝对
///   地址（纯本地计算，不抓取地址、不联网；无 baseUrl 或解析失败原样返回）。
///   无匹配返回空字符串（真实空结果，对齐 Legado `getString` 的 String 返回
///   类型），输入非法或超限返回 null 并上报。空规则返回空字符串。
/// - `getStringList(rule[, mContent][, isUrl])`：参数形态与提取语义同
///   `getString`（`all: true`、`elementAsHtml: false`），返回全部匹配结果的
///   不可变字符串数组；无匹配返回空数组；结果数超过 [maxNodes] 或总字符数
///   超过 [maxOutputLength] 时原子拒绝（`E_RESOURCE_LIMIT`），不截断。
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
/// - `setContent(text[, baseUrl])`：第一参 String，替换本次求值的文档内容并
///   返回 null（对应 Legado `void setContent`，JS 侧得到 null 而非伪造值）；
///   可选第二参 String 同时更新本次求值的基准地址（供后续 `isUrl` 相对解析
///   使用；空串清除基准）。仅作用于当前桥实例——一次求值一个实例，内容按
///   求值隔离，不影响其它求值或宿主规则内容。非 String 或超限原子拒绝，
///   原内容与基准保持不变。
/// - 上限：[maxInputLength] 单次规则文本字符数（`setContent` 的 baseUrl 同限）、
///   [maxContentLength] 文档内容字符数（构造时传入的初始 `content` 超限则视为
///   空文档，不接受；`mContent` 形参同样按此限校验）、[maxOutputLength] 单次
///   输出字符数、[maxNodes] 单次 `getStringList` / `getElements` / `getElement`
///   返回节点数、[maxCalls] 单次求值五个成员的合计调用数。
///   超限一律原子拒绝并上报 `E_RESOURCE_LIMIT`，不做截断。
/// - 错误脱敏：所有拒绝只向 [onError] 上报 `(错误码, 成员名)`，成员名固定为
///   `getString` / `getStringList` / `getElements` / `getElement` / `setContent`；
///   不含规则原文、文档内容、解析日志、异常文本或堆栈。选择器解析与诊断只在
///   桥内部消化。
/// - 多参口径：`getString` / `getStringList` 第二参接受 String（mContent）或
///   布尔（unescape 形态，只接受两个实参），第三参接受布尔（isUrl，仅与
///   mContent / 缺省形态搭配）；其余未确认重载（第四、五参与以上，或
///   unescape 形态仍带更多实参）按 `E_CAPABILITY_UNSUPPORTED` 拒绝。规则参数
///   为 null/undefined/非字符串、可选参数类型不符（如第三参非布尔）按
///   `E_JS_EXCEPTION` 拒绝；第二参缺省或 null/undefined 视为未指定 mContent。
///   `setContent` 第三参及以后按未确认重载拒绝，baseUrl 非 String 按
///   `E_JS_EXCEPTION` 拒绝。
library;

import 'package:html/dom.dart' as dom;

import '../contracts/rule_engine.dart';
import '../parser/html_formatter.dart';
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

/// 单次 `getStringList` / `getElements` 返回节点数默认上限。
const int defaultMaxNodes = 200;

/// 单次求值五个成员合计调用数默认上限。
const int defaultMaxCalls = 64;

/// 构造 `java.getString` / `java.getStringList` / `java.getElements` /
/// `java.getElement` / `java.setContent` 受限本地桥。
///
/// - [content]：本次求值的初始文档内容；仅接受 String，其余类型或超长按空
///   文档处理（不伪造内容）。
/// - [baseUrl]：本次求值的初始基准地址（相对 URL 解析用）；仅接受长度不超过
///   [maxInputLength] 且不含控制字符的 String，否则视为无基准。
/// - [onError]：脱敏诊断回调，只收到 `(错误码, 成员名)`。
/// - 各上限必须为正数，否则构造时抛 [ArgumentError]。
Map<String, dynamic> buildJsDocumentBridge({
  Object? content,
  String? baseUrl,
  required void Function(String code, String member) onError,
  int maxInputLength = defaultMaxInputLength,
  int maxContentLength = defaultMaxContentLength,
  int maxOutputLength = defaultMaxOutputLength,
  int maxNodes = defaultMaxNodes,
  int maxCalls = defaultMaxCalls,
}) {
  return JsDocumentBridge(
    content: content,
    baseUrl: baseUrl,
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
    String? baseUrl,
    required this.onError,
    this.maxInputLength = defaultMaxInputLength,
    this.maxContentLength = defaultMaxContentLength,
    this.maxOutputLength = defaultMaxOutputLength,
    this.maxNodes = defaultMaxNodes,
    this.maxCalls = defaultMaxCalls,
  }) : _content = content is String && content.length <= maxContentLength
           ? content
           : null,
       _baseUrl =
           baseUrl != null &&
               baseUrl.isNotEmpty &&
               baseUrl.length <= maxInputLength &&
               !_hasControlCharacters(baseUrl)
           ? baseUrl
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

  /// 单次 `getStringList` / `getElements` / `getElement` 返回节点数上限。
  final int maxNodes;

  /// 单次求值五个成员的合计调用数上限。
  final int maxCalls;

  String? _content;

  /// 当前文档基准地址（相对 URL 解析用）；构造时传入，可由 `setContent`
  /// 第二参更新。
  String? _baseUrl;

  int _calls = 0;

  /// 本次求值已消耗的调用次数。
  int get callsUsed => _calls;

  /// 交给 JS 宿主注入的成员表：仅这五个受限成员，无其它键。
  Map<String, dynamic> get hostMethods => <String, dynamic>{
    'getString': getString,
    'getStringList': getStringList,
    'getElements': getElements,
    'getElement': getElement,
    'setContent': setContent,
  };

  /// `java.getString(rule[, mContent][, isUrl])` /
  /// `java.getString(rule, unescape)`：取首个匹配结果；无匹配返回空字符串。
  dynamic getString([
    dynamic rule = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
  ]) {
    const member = 'getString';
    final args = _parseAnalyzeArgs(b, c, d, e, member);
    if (args == null) return null;
    if (!_consumeCall(member)) return null;
    final prepared = _prepareRule(rule, member);
    if (prepared == null) return null;
    final override = args.content;
    if (override != null && override.length > maxContentLength) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    final values = _evaluate(
      prepared,
      member,
      all: false,
      elementAsHtml: false,
      contentOverride: override,
    );
    if (values == null) return null;
    if (values.isEmpty) return '';
    final value = _postProcess(values.first, args);
    if (value.length > maxOutputLength) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    return value;
  }

  /// `java.getStringList(rule[, mContent][, isUrl])`：返回全部匹配结果的
  /// 不可变字符串数组；无匹配返回空数组。
  dynamic getStringList([
    dynamic rule = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
  ]) {
    const member = 'getStringList';
    final args = _parseAnalyzeArgs(b, c, d, e, member);
    if (args == null) return null;
    if (!_consumeCall(member)) return null;
    final prepared = _prepareRule(rule, member);
    if (prepared == null) return null;
    final override = args.content;
    if (override != null && override.length > maxContentLength) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    final values = _evaluate(
      prepared,
      member,
      all: true,
      elementAsHtml: false,
      contentOverride: override,
    );
    if (values == null) return null;
    if (values.length > maxNodes) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    final results = <String>[];
    var total = 0;
    for (final value in values) {
      final processed = _postProcess(value, args);
      total += processed.length;
      if (total > maxOutputLength) {
        return _reject(RuleDiagnosticCode.resourceLimit, member);
      }
      results.add(processed);
    }
    return List<String>.unmodifiable(results);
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

  /// `java.setContent(text[, baseUrl])`：替换本次求值的文档内容与可选基准
  /// 地址，返回 null。
  dynamic setContent([
    dynamic text = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
  ]) {
    const member = 'setContent';
    if (!identical(c, _unset) ||
        !identical(d, _unset) ||
        !identical(e, _unset)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    final base = identical(b, _unset) ? null : b;
    if (base != null && base is! String) {
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    if (!_consumeCall(member)) return null;
    if (text is! String) {
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    if (text.length > maxContentLength) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    if (base is String && base.length > maxInputLength) {
      return _reject(RuleDiagnosticCode.resourceLimit, member);
    }
    if (base is String) {
      _baseUrl = base.isEmpty ? null : base;
    }
    _content = text;
    return null;
  }

  /// 解析 `getString` / `getStringList` 的可选实参形态；非法形态按既有脱敏
  /// 口径上报并返回 null。
  _AnalyzeArgs? _parseAnalyzeArgs(
    dynamic b,
    dynamic c,
    dynamic d,
    dynamic e,
    String member,
  ) {
    // 第四、五参是未确认重载：一律明确拒绝。
    if (!identical(d, _unset) || !identical(e, _unset)) {
      return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
    }
    final second = identical(b, _unset) ? null : b;
    final third = identical(c, _unset) ? null : c;
    if (second is String) {
      // mContent 形态：第三参只能是 isUrl 布尔。
      if (third == null) return _AnalyzeArgs(content: second);
      if (third is bool) return _AnalyzeArgs(content: second, isUrl: third);
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    if (second is bool) {
      // 两参 unescape 形态：只接受两个实参。
      if (third != null) {
        return _reject(RuleDiagnosticCode.capabilityUnsupported, member);
      }
      return _AnalyzeArgs(unescape: second);
    }
    if (second != null) {
      return _reject(RuleDiagnosticCode.jsException, member);
    }
    // 第二参缺省或 null/undefined：视为未指定 mContent，第三参只能是 isUrl。
    if (third == null) return const _AnalyzeArgs();
    if (third is bool) return _AnalyzeArgs(isUrl: third);
    return _reject(RuleDiagnosticCode.jsException, member);
  }

  /// 结果后处理：按实参形态做 HTML4 实体反转义与相对 URL 绝对化。
  String _postProcess(String value, _AnalyzeArgs args) {
    var result = value;
    if (args.unescape) {
      result = HtmlFormatter.unescapeHtmlEntities(result);
    }
    if (args.isUrl) {
      result = _resolveUrl(result);
    }
    return result;
  }

  /// 把相对地址按当前基准解析为绝对地址；纯本地计算，不联网、不抓取内容。
  /// 已是绝对地址、无基准或解析失败时原样返回（不伪造、不抛错）。
  String _resolveUrl(String value) {
    if (value.isEmpty) return value;
    final base = _baseUrl;
    if (base == null || base.isEmpty) return value;
    try {
      final parsed = Uri.parse(value);
      if (parsed.hasScheme) return value;
      final baseUri = Uri.parse(base);
      if (!baseUri.hasScheme) return value;
      return baseUri.resolveUri(parsed).toString();
    } catch (_) {
      return value;
    }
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
    String? contentOverride,
  }) {
    if (prepared.rule.isEmpty) return const <String>[];
    final content = contentOverride ?? _content;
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

/// 解析后的 `getString` / `getStringList` 可选实参形态。
class _AnalyzeArgs {
  const _AnalyzeArgs({this.content, this.unescape = false, this.isUrl = false});

  /// mContent（第二参 String）；null 表示未指定、沿用桥的当前文档。
  final String? content;

  /// 两参形态的 unescape 开关：true 时结果按 HTML4 实体反转义。
  final bool unescape;

  /// 第三参 isUrl：true 时结果按当前 baseUrl 解析为绝对地址。
  final bool isUrl;
}
