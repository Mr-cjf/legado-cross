import 'package:html/dom.dart' as dom;

import '../contracts/rule_engine.dart';
import 'html_document_cache.dart';
import 'regex_rule.dart';

/// CSS 选择器与 Legado 默认规则的求值（基于纯 Dart `html` 包）。
///
/// 两类入口共用 [evaluate]：
/// - 显式 CSS（`legadoDefault == false`，如 `@css:` / `@CSS:` / `@css`）：
///   按标准 CSS 选择器求值，支持 `selector@attr` 后缀提取属性。
/// - Legado 默认规则（`legadoDefault == true`，可带 `@@` 前缀）：支持
///   `class.` / `id.` / `tag.` / `text.` / `children` 步骤、`.0` 索引、负索引、
///   `[0,1,2]` 索引列表、`!0` 排除式、`[0:3]` / `[0:3:2]` 区间（**闭区间**，
///   两端都含；含负值与负步长反向，`[-1:0]` 让列表反向）以及 `@` 分段（如
///   `class.a.0@text`、`class.book-list@tag.li@text`；`@` 分段后的纯索引段
///   相当于前面是 `children`，官方明文 `head@.1@text` == `head@[1]@text` ==
///   `head@children[1]@text`）。规则最前面加 `-` 前缀使结果列表反序（官方明文，
///   如 `-tag.li`、`-:正则`）。
///
/// 支持的提取（`@attr` 或 Legado 规则的最后一段）：
/// - `text`（默认）：元素聚合文本
/// - `ownText`：元素自身直接文本节点拼接
/// - `textNodes`：元素**直接**文本节点逐个裁剪（空白字符 <= `' '`）后，非空者
///   用 `\n` 连接；不含后代元素文本（对齐 Legado `AnalyzeByJSoup` 的
///   `textNodes`）
/// - `html` / `outerHtml`：元素 outerHtml，先移除子树内的 `script` / `style`
/// - `all`：元素 outerHtml，保留 `script` / `style`（Legado `@all` 语义）
/// - `innerHtml`：元素 innerHtml
/// - `tag`：元素标签名（`localName`）
/// - 其它名称：按 HTML 属性名提取（如 `href`、`data-id`，以及含 `:` 的
///   命名空间属性 `xlink:href`、`xml:lang`、`epub:type`）
///
/// 遇到未实现的能力（如 `:has()`、`:contains()` 等不支持的 CSS 伪类，或
/// `html` 包抛出 `UnimplementedError` 的写法）时，会向 [diagnostics] 追加一条
/// `RuleDiagnosticCode.capabilityUnsupported` 诊断并在日志中说明，避免把
/// 「能力缺失」静默当成「正常无匹配」。
class CssRule {
  CssRule._();

  static List<String> evaluate(
    Object? content,
    String rule, {
    required bool all,
    required List<String> logs,
    bool legadoDefault = false,
    List<JsDiagnostic>? diagnostics,
    bool elementAsHtml = false,
    bool rootElementAttributes = false,
    bool legadoUrlExtractor = false,
  }) {
    if (content == null) return const <String>[];
    if (content is! String) {
      logs.add('[css] 内容不是 HTML 字符串，无法使用 CSS 规则');
      return const <String>[];
    }
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];
    dom.Document doc;
    try {
      // 同一份内容在多个字段规则间复用解析结果（LRU，见 HtmlDocumentCache）。
      doc = HtmlDocumentCache.parse(content);
    } catch (e) {
      logs.add('[css] HTML 解析失败: $e');
      return const <String>[];
    }
    if (legadoDefault) {
      // 列表反向写法①：规则最前面加 `-` 前缀（官方明文「获取列表的最前面
      // 加上负号 `-` 可以使列表倒置」，如 `-tag.li`、`-:正则`）。
      // 先按全量收集再反序，保证 first 模式取到反序后的首项（原列表末项）。
      if (trimmed.length > 1 && trimmed.startsWith('-')) {
        final body = trimmed.substring(1).trim();
        if (body.length > 1 && body.startsWith(':')) {
          final values = RegexRule.evaluate(
            content,
            body.substring(1),
            all: true,
            logs: logs,
          );
          return _reverseAndLimit(values, all);
        }
        final values = _evaluateLegado(
          doc,
          body,
          all: true,
          logs: logs,
          diagnostics: diagnostics,
          elementAsHtml: elementAsHtml,
          rootElementAttributes: rootElementAttributes && legadoUrlExtractor,
          legadoUrlExtractor: legadoUrlExtractor,
        );
        return _reverseAndLimit(values, all);
      }
      return _evaluateLegado(
        doc,
        trimmed,
        all: all,
        logs: logs,
        diagnostics: diagnostics,
        elementAsHtml: elementAsHtml,
        rootElementAttributes: rootElementAttributes,
        legadoUrlExtractor: legadoUrlExtractor,
      );
    }
    return _evaluateCss(
      doc,
      trimmed,
      all: all,
      logs: logs,
      diagnostics: diagnostics,
      elementAsHtml: elementAsHtml,
    );
  }

  /// 只返回匹配元素、不做文本/属性提取的求值入口。
  ///
  /// 规则归一化、Legado 默认规则语义、末段提取器识别、诊断与 [evaluate]
  /// 共用同一套实现；返回按命中顺序排列的 `dom.Element`（`-` 前缀规则同样
  /// 反序），供 `java.getElement` 等需要元素对象的本地桥复用。空规则、非法
  /// 内容或没有匹配时返回空列表。
  static List<dom.Element> evaluateElements(
    Object? content,
    String rule, {
    required List<String> logs,
    bool legadoDefault = false,
    List<JsDiagnostic>? diagnostics,
  }) {
    if (content == null) return const <dom.Element>[];
    if (content is! String) {
      logs.add('[css] 内容不是 HTML 字符串，无法使用 CSS 规则');
      return const <dom.Element>[];
    }
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <dom.Element>[];
    dom.Document doc;
    try {
      doc = HtmlDocumentCache.parse(content);
    } catch (e) {
      logs.add('[css] HTML 解析失败: $e');
      return const <dom.Element>[];
    }
    if (legadoDefault) {
      if (trimmed.length > 1 && trimmed.startsWith('-')) {
        final body = trimmed.substring(1).trim();
        if (body.length > 1 && body.startsWith(':')) {
          // 正则规则作用在字符串上，没有元素结果。
          return const <dom.Element>[];
        }
        final elements = _selectLegadoElements(
          doc,
          body,
          logs: logs,
          diagnostics: diagnostics,
        );
        return elements.reversed.toList();
      }
      return _selectLegadoElements(
        doc,
        trimmed,
        logs: logs,
        diagnostics: diagnostics,
      );
    }
    final parsed = _splitAttr(trimmed);
    final selector = parsed.selector.trim();
    if (selector.isEmpty) return const <dom.Element>[];
    return _queryAll(doc, selector, logs: logs, diagnostics: diagnostics);
  }

  /// 把反序后的列表按 [all] 截取：`all` 返回完整反序列表，否则仅取首项。
  static List<String> _reverseAndLimit(List<String> values, bool all) {
    if (values.isEmpty) return const <String>[];
    final reversed = values.reversed.toList();
    return all ? reversed : <String>[reversed.first];
  }

  /// 旧版公开入口：仅把开头的 `class.` / `id.` / `tag.` / `text.` 前缀转换为
  /// 标准 CSS 前缀，供遗留调用方按 CSS 使用。
  ///
  /// 注意：[evaluate] 在 `legadoDefault: true` 时已改走内置的 Legado 解析器
  /// （支持索引、`children.`、`@` 分段与真正的 `text.` / `tag.` 语义），不再
  /// 调用本方法。本方法无法表达 `text.` 的聚合文本筛选语义，仅保留旧的前缀
  /// 去除行为以兼容既有调用。
  static String convertLegadoDefaultSelector(
    String selector,
    List<String> logs,
  ) {
    var s = selector.trim();
    if (s.startsWith('class.')) {
      s = '.${s.substring(6)}';
    } else if (s.startsWith('id.')) {
      s = '#${s.substring(3)}';
    } else if (s.startsWith('tag.')) {
      s = s.substring(4);
    } else if (s.startsWith('text.')) {
      s = s.substring(5);
    }
    return s;
  }

  // ---------------------------------------------------------------------------
  // 显式 CSS 路径（`@css:` / `@CSS:` / `@css`）
  // ---------------------------------------------------------------------------

  static List<String> _evaluateCss(
    dom.Document doc,
    String rule, {
    required bool all,
    required List<String> logs,
    List<JsDiagnostic>? diagnostics,
    bool elementAsHtml = false,
  }) {
    final parsed = _splitAttr(rule);
    final selector = parsed.selector.trim();
    if (selector.isEmpty) return const <String>[];
    final elements = _queryAll(
      doc,
      selector,
      logs: logs,
      diagnostics: diagnostics,
    );
    if (elementAsHtml && parsed.attr == null) {
      return _collectElementValues(elements, all: all);
    }
    return _collectValues(elements, parsed.attr, all: all);
  }

  static _SplitRule _splitAttr(String rule) {
    var lastAt = -1;
    var bracket = 0;
    var paren = 0;
    String? quote;
    for (var i = 0; i < rule.length; i++) {
      final c = rule[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        continue;
      }
      if (c == '[') {
        bracket++;
        continue;
      }
      if (c == ']') {
        if (bracket > 0) bracket--;
        continue;
      }
      if (c == '(') {
        paren++;
        continue;
      }
      if (c == ')') {
        if (paren > 0) paren--;
        continue;
      }
      if (c == '@' && bracket == 0 && paren == 0) {
        lastAt = i;
      }
    }
    if (lastAt >= 0) {
      final attr = rule.substring(lastAt + 1).trim();
      if (attr.isNotEmpty && _attrPattern.hasMatch(attr)) {
        return _SplitRule(rule.substring(0, lastAt).trim(), attr);
      }
    }
    return _SplitRule(rule.trim(), null);
  }

  static final RegExp _attrPattern = RegExp(r'^[A-Za-z0-9_\-:]+$');

  // ---------------------------------------------------------------------------
  // Legado 默认规则路径（`@@` 前缀后的规则）
  // ---------------------------------------------------------------------------

  static List<String> _evaluateLegado(
    dom.Document doc,
    String rule, {
    required bool all,
    required List<String> logs,
    List<JsDiagnostic>? diagnostics,
    bool elementAsHtml = false,
    bool rootElementAttributes = false,
    bool legadoUrlExtractor = false,
  }) {
    final parts = _splitTopLevelAt(rule)
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return const <String>[];

    // 条目根上下文：列表规则保留的元素 HTML 交给子规则时，单段规则作用于
    // 条目根元素（唯一根）：
    // - 独立 `text` / `textNodes`（含 `@text` / `@textNodes`，顶层 `@` 分段后
    //   同为单段）取条目根元素的聚合文本 / 直接文本节点，不能当成
    //   `<text>` 标签选择器；仅在条目上下文生效，避免整页输入被拼成书名或
    //   列表模式被改错。
    // - 单段属性名（如 `title`、`href`）按根元素同名属性取值。
    if (rootElementAttributes && parts.length == 1) {
      final part = parts.single;
      final root = _singleContentRootElement(doc);
      if (root != null && (part == 'text' || part == 'textNodes')) {
        return _collectValues(<dom.Element>[root], part, all: all);
      }
      if (root != null &&
          _looksLikeAttributeName(part) &&
          _fixedExtractor(part) == null &&
          _scopeHasAttribute(<dom.Element>[root], part)) {
        return _collectValues(<dom.Element>[root], part, all: all);
      }
    }

    if (legadoUrlExtractor) {
      // URL 提取模式：末段不作为选择器，直接作为提取器作用于之前的范围。
      List<dom.Element>? scope;
      for (var i = 0; i < parts.length - 1; i++) {
        scope = _applyLegadoSelectorSegment(
          doc,
          scope,
          parts[i],
          logs: logs,
          diagnostics: diagnostics,
        );
        if (scope.isEmpty) return const <String>[];
      }
      final root = rootElementAttributes
          ? _singleContentRootElement(doc)
          : null;
      final target = scope ?? (root == null ? _rootElements(doc) : [root]);
      return _collectValues(target, parts.last, all: all);
    }

    final selection = _selectLegadoParts(
      doc,
      parts,
      logs: logs,
      diagnostics: diagnostics,
    );
    if (selection.elements.isEmpty) return const <String>[];
    if (elementAsHtml && selection.extractor == null) {
      return _collectElementValues(selection.elements, all: all);
    }
    return _collectValues(selection.elements, selection.extractor, all: all);
  }

  /// 按 Legado 分段规则逐步筛选元素，并在末段识别提取器。
  static _LegadoSelection _selectLegadoParts(
    dom.Document doc,
    List<String> parts, {
    required List<String> logs,
    List<JsDiagnostic>? diagnostics,
  }) {
    List<dom.Element>? elements;
    String? extractor;
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i];
      final isLast = i == parts.length - 1;
      if (isLast && parts.length > 1) {
        final fixed = _fixedExtractor(part);
        if (fixed != null) {
          extractor = fixed;
          break;
        }
        if (_looksLikeAttributeName(part)) {
          final scope = elements ?? _rootElements(doc);
          if (_scopeHasAttribute(scope, part)) {
            extractor = part;
            break;
          }
        }
      }
      elements = _applyLegadoSelectorSegment(
        doc,
        elements,
        part,
        logs: logs,
        diagnostics: diagnostics,
      );
      if (elements.isEmpty) {
        return _LegadoSelection(const <dom.Element>[], extractor);
      }
    }
    return _LegadoSelection(elements ?? const <dom.Element>[], extractor);
  }

  /// 只取匹配元素（不应用末段提取器），供 `java.getElement` 使用。
  static List<dom.Element> _selectLegadoElements(
    dom.Document doc,
    String rule, {
    required List<String> logs,
    List<JsDiagnostic>? diagnostics,
  }) {
    final parts = _splitTopLevelAt(rule)
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return const <dom.Element>[];
    return _selectLegadoParts(
      doc,
      parts,
      logs: logs,
      diagnostics: diagnostics,
    ).elements;
  }

  /// 列表/容器字段上下文：保留命中元素的 outerHtml 交给后续字段规则。
  static List<String> _collectElementValues(
    List<dom.Element> elements, {
    required bool all,
  }) {
    final out = <String>[];
    for (final el in elements) {
      final html = el.outerHtml;
      if (html.trim().isEmpty) continue;
      out.add(html);
      if (!all) break;
    }
    return out;
  }

  /// 元素 HTML 片段（outerHtml）被重新解析后，body 下唯一的元素即条目根。
  static dom.Element? _singleContentRootElement(dom.Document doc) {
    final body = doc.body;
    if (body == null) return null;
    final children = body.children;
    if (children.length != 1) return null;
    return children.first;
  }

  /// 把规则按顶层 `@` 拆分为分段；引号、`[...]`、`(...)` 内的 `@` 不拆分。
  static List<String> _splitTopLevelAt(String rule) {
    final parts = <String>[];
    var start = 0;
    var bracket = 0;
    var paren = 0;
    String? quote;
    for (var i = 0; i < rule.length; i++) {
      final c = rule[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        continue;
      }
      if (c == '[') {
        bracket++;
        continue;
      }
      if (c == ']') {
        if (bracket > 0) bracket--;
        continue;
      }
      if (c == '(') {
        paren++;
        continue;
      }
      if (c == ')') {
        if (paren > 0) paren--;
        continue;
      }
      if (c == '@' && bracket == 0 && paren == 0) {
        parts.add(rule.substring(start, i));
        start = i + 1;
      }
    }
    parts.add(rule.substring(start));
    return parts;
  }

  static String? _fixedExtractor(String part) {
    switch (part) {
      case 'text':
      case 'textNodes':
      case 'ownText':
      case 'html':
      case 'all':
      case 'innerHtml':
      case 'outerHtml':
      case 'tag':
        return part;
      default:
        return null;
    }
  }

  /// 末段是否像 HTML 属性名。
  ///
  /// 与显式 CSS 路径的 [_attrPattern] 保持对「属性名可含 `:`」的一致判定：
  /// XML 命名空间属性（`xlink:href`、`xml:lang`、`epub:type`）按属性名提取。
  /// 首字符仍限定为字母 / 下划线（不接受数字或 `-` 开头）：Legado 规则末段
  /// 若以数字或 `-` 开头（如 `.0`、`.1`、`-1`）是索引写法，不能当成属性名；
  /// 而 `_attrPattern` 用在 `@attr` 显式后缀位置，上下文已明确是属性名，故
  /// 两者首字符约束不同。
  static final RegExp _attributeNamePattern = RegExp(
    r'^[A-Za-z_][A-Za-z0-9_\-:]*$',
  );

  static bool _looksLikeAttributeName(String part) {
    if (part.isEmpty || part == 'children') return false;
    return _attributeNamePattern.hasMatch(part);
  }

  static bool _scopeHasAttribute(List<dom.Element> scope, String name) {
    final lower = name.toLowerCase();
    for (final el in scope) {
      for (final key in el.attributes.keys) {
        if (key.toString().toLowerCase() == lower) return true;
      }
    }
    return false;
  }

  static List<dom.Element> _applyLegadoSelectorSegment(
    dom.Document doc,
    List<dom.Element>? scope,
    String segment, {
    required List<String> logs,
    List<JsDiagnostic>? diagnostics,
  }) {
    final steps = _tryParseLegadoSelector(segment);
    if (steps == null) {
      if (_looksLikeLegadoSelector(segment)) {
        logs.add('[css] 无法解析 Legado 选择器片段: $segment');
        return const <dom.Element>[];
      }
      return _queryAll(
        doc,
        segment,
        scope: scope,
        logs: logs,
        diagnostics: diagnostics,
      );
    }
    return _applyLegadoSteps(
      doc,
      scope,
      steps,
      logs: logs,
      diagnostics: diagnostics,
    );
  }

  static List<dom.Element> _applyLegadoSteps(
    dom.Document doc,
    List<dom.Element>? scope,
    List<_LegadoStep> steps, {
    required List<String> logs,
    List<JsDiagnostic>? diagnostics,
  }) {
    List<dom.Element>? current = scope;
    var lastWasIndex = false;

    // 官方明文等价关系：`head@.1@text` 与 `head@[1]@text` 与
    // `head@children[1]@text` 等价——`@` 分段后的纯索引段相当于前面是
    // `children`，因此首个步骤是 `.N` / `[spec]` 索引时，基数取当前作用域
    // 元素的 children。排除 `!spec` 不在此列：`!` 作用于上一段得到的列表本身
    // （官方明文「`!` 是排除，后面的序号…0 是第 1 个」）。
    if (scope != null && steps.isNotEmpty && _isIndexBaseStep(steps.first)) {
      current = scope.expand((e) => e.children).toList();
    }

    List<dom.Element> source() => current ?? _rootElements(doc);

    for (final step in steps) {
      if (step is _CssStep) {
        current = _queryAll(
          doc,
          step.selector,
          scope: current,
          logs: logs,
          diagnostics: diagnostics,
        );
        lastWasIndex = false;
      } else if (step is _ClassStep) {
        current = _queryAll(
          doc,
          _classSelector(step.name),
          scope: current,
          logs: logs,
          diagnostics: diagnostics,
        );
        lastWasIndex = false;
      } else if (step is _IdStep) {
        current = _queryAll(
          doc,
          _idSelector(step.name),
          scope: current,
          logs: logs,
          diagnostics: diagnostics,
        );
        lastWasIndex = false;
      } else if (step is _TagStep) {
        current = _queryAll(
          doc,
          step.name,
          scope: current,
          logs: logs,
          diagnostics: diagnostics,
        );
        lastWasIndex = false;
      } else if (step is _TextStep) {
        current = _filterByText(doc, current, step.text);
        lastWasIndex = false;
      } else if (step is _ChildrenStep) {
        current = source().expand((e) => e.children).toList();
        lastWasIndex = false;
      } else if (step is _IndexStep) {
        final base = source();
        if (lastWasIndex && base.length == 1) {
          // `.0.1` 逐层索引：连续索引对上一个索引命中的单个元素下钻到其
          // 直接子元素再取索引。
          // 语义待验证：公开书源格式说明未找到 `.0.1` 的正式定义，此处按
          // 「逐层进入子元素」实现。
          current = _pickByIndex(base.first.children, step.index);
        } else {
          current = _pickByIndex(base, step.index);
        }
        lastWasIndex = true;
      } else if (step is _IndexBracketStep) {
        current = _applyIndexSpec(source(), step.spec);
        lastWasIndex = false;
      } else if (step is _ExcludeStep) {
        current = _applyIndexSpec(source(), '!${step.spec}');
        lastWasIndex = false;
      }
      if (current == null || current.isEmpty) return const <dom.Element>[];
    }
    return current ?? const <dom.Element>[];
  }

  /// 是否为以 children 为基数的「纯索引」步骤（`.0` / `[spec]`）；`!spec`
  /// 排除不算，它作用于当前元素列表本身。
  static bool _isIndexBaseStep(_LegadoStep step) =>
      step is _IndexStep || step is _IndexBracketStep;

  static List<dom.Element> _rootElements(dom.Document doc) {
    final root = doc.documentElement;
    return root == null ? const <dom.Element>[] : <dom.Element>[root];
  }

  static String _classSelector(String name) {
    return '[class~="${_escapeAttrValue(name)}"]';
  }

  static String _idSelector(String name) {
    return '[id="${_escapeAttrValue(name)}"]';
  }

  static String _escapeAttrValue(String value) {
    return value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
  }

  static List<dom.Element> _pickByIndex(List<dom.Element> list, int index) {
    if (list.isEmpty) return const <dom.Element>[];
    final resolved = index < 0 ? list.length + index : index;
    if (resolved < 0 || resolved >= list.length) return const <dom.Element>[];
    return <dom.Element>[list[resolved]];
  }

  /// 应用 `[spec]` 或 `!spec` 索引规格。
  ///
  /// 支持：
  /// - 单个索引（含负数，`-1` 为末尾元素；官方明文 index 支持负数）。
  /// - `,` 索引列表（如 `[0,2]`，可含负索引；官方明文 `[index,index,...]`）。
  /// - `:` 区间（`[start:end]` / `[start:end:step]`）：**闭区间（两端都含）**，
  ///   如 `[0:3]` 选中下标 0~3 共 4 个元素。该开闭语义为**交叉推出**（官方
  ///   帮助文本未明文写开闭）：① 官方明文 `end=-1` 可省略即「到末尾」，需含
  ///   末元素才自洽；② 官方明文 `[-1:0]` 可让列表反向，需两端都含才能完整
  ///   反转；③ 第三方净室实现 `Yuedu-reader` 把 `tag.dd.!0:3` 解释为
  ///   「排除 0~3」（含端点）。注意这**不同于** Jayway JSONPath 的半开
  ///   `[start:end]`（本项目 `json_path.dart` 走半开），两套语义不要混用。
  /// - 省略端点：`[start:]`（到末尾）、`[:end]`（从 0 开始）、`[:]`（全部）；
  ///   官方明文 start=0 可省、end=-1 可省，start/end/step 均支持负数。
  /// - `start > end` 且未显式给 step 时按**递减方向**遍历（`[-1:0]` 即隐式
  ///   `step = -1`），显式负 step 同理。
  /// - `!` 前缀排除：`[!0]`、`[!0:3]`（排除区间）、`[!0,2]`（混合排除）。
  ///   官方明文 `[!` 开头表示筛选方式为排除，index 可为单个索引或区间。
  ///
  /// 语义待验证：显式步长（`[0:3:2]`、`[::-1]`）与连续 `.0.1` 的确切语义
  /// 公开资料未说明，此处按「闭区间 + step 方向遍历」实现。
  static List<dom.Element> _applyIndexSpec(
    List<dom.Element> base,
    String rawSpec,
  ) {
    var spec = rawSpec.trim();
    if (spec.isEmpty) return base;
    var exclude = false;
    if (spec.startsWith('!')) {
      exclude = true;
      spec = spec.substring(1).trim();
    }
    if (spec.isEmpty) return exclude ? base : const <dom.Element>[];

    if (spec.contains(':')) {
      final parts = spec.split(':');
      if (parts.length < 2 || parts.length > 3) {
        return exclude ? base : const <dom.Element>[];
      }
      if (_isInvalidOptInt(parts[0]) || _isInvalidOptInt(parts[1])) {
        return exclude ? base : const <dom.Element>[];
      }
      if (parts.length == 3 && _isInvalidOptInt(parts[2])) {
        return exclude ? base : const <dom.Element>[];
      }
      final start = _parseOptInt(parts[0]);
      final end = _parseOptInt(parts[1]);
      final step = parts.length >= 3 ? _parseOptInt(parts[2]) : null;
      final resolved = _resolveSlice(base.length, start, end, step);
      if (exclude) {
        final excluded = resolved.toSet();
        return <dom.Element>[
          for (var i = 0; i < base.length; i++)
            if (!excluded.contains(i)) base[i],
        ];
      }
      return <dom.Element>[for (final i in resolved) base[i]];
    }

    final indices = <int>[];
    for (final token in spec.split(',')) {
      final parsed = int.tryParse(token.trim());
      if (parsed == null) {
        return exclude ? base : const <dom.Element>[];
      }
      indices.add(parsed);
    }

    if (exclude) {
      final excluded = <int>{};
      for (final idx in indices) {
        final resolved = idx < 0 ? base.length + idx : idx;
        if (resolved >= 0 && resolved < base.length) excluded.add(resolved);
      }
      return <dom.Element>[
        for (var i = 0; i < base.length; i++)
          if (!excluded.contains(i)) base[i],
      ];
    }

    final out = <dom.Element>[];
    for (final idx in indices) {
      final resolved = idx < 0 ? base.length + idx : idx;
      if (resolved >= 0 && resolved < base.length) out.add(base[resolved]);
    }
    return out;
  }

  static int? _parseOptInt(String s) {
    final t = s.trim();
    if (t.isEmpty) return null;
    return int.tryParse(t);
  }

  static bool _isInvalidOptInt(String s) {
    final t = s.trim();
    if (t.isEmpty) return false;
    return int.tryParse(t) == null;
  }

  /// 解析 `:` 区间，返回选中的下标列表（**闭区间**，两端都包含）。
  ///
  /// 语义来源等级：
  /// - 官方文档明确：index / start / end / step 都支持负数；start=0 可省、
  ///   end=-1 可省；`[-1:0]` 让列表反向。
  /// - 交叉推出（未明文）：区间为闭区间（`i <= end`），依据见
  ///   [_applyIndexSpec] 注释。
  /// - 语义待验证：显式步长 `[0:3:2]` / `[::-1]` 的确切含义公开资料未说明，
  ///   此处按「闭区间 + step 方向遍历」实现。
  ///
  /// 省略端点：正向（step > 0 或未指定且 start <= end）时 start 默认 0、
  /// end 默认 `length - 1`；反向（显式负 step，或未指定 step 且 start > end）
  /// 时 start 默认 `length - 1`、end 默认 0。负索引先归一化 `length + i`。
  static List<int> _resolveSlice(int length, int? start, int? end, int? step) {
    if (length == 0) return const <int>[];
    int normalize(int v) => v < 0 ? length + v : v;
    final s = start == null ? null : normalize(start);
    final e = end == null ? null : normalize(end);

    final int st;
    if (step != null) {
      st = step;
    } else if (s != null && e != null && s > e) {
      // `[-1:0]`：start > end 且未给 step，按递减方向遍历（隐式 step = -1）。
      st = -1;
    } else {
      st = 1;
    }
    if (st == 0) return const <int>[];

    final forward = st > 0;
    var from = s ?? (forward ? 0 : length - 1);
    var to = e ?? (forward ? length - 1 : 0);
    if (forward) {
      if (from < 0) from = 0;
      if (to > length - 1) to = length - 1;
      if (from > length - 1 || to < 0) return const <int>[];
    } else {
      if (from > length - 1) from = length - 1;
      if (to < 0) to = 0;
      if (from < 0 || to > length - 1) return const <int>[];
    }

    final out = <int>[];
    if (forward) {
      for (var i = from; i <= to; i += st) {
        out.add(i);
      }
    } else {
      for (var i = from; i >= to; i += st) {
        out.add(i);
      }
    }
    return out;
  }

  /// `text.<关键字>`：在当前范围内筛选聚合文本包含关键字的元素。
  ///
  /// 语义待验证：公开书源格式说明未细化 `text.` 的匹配方式（包含 / 等于 /
  /// 正则），此处按「元素聚合文本（全部文本节点拼接）包含关键字」实现；若
  /// 没有前置范围（规则以 `text.` 开头），则在文档所有元素中筛选。
  static List<dom.Element> _filterByText(
    dom.Document doc,
    List<dom.Element>? scope,
    String needle,
  ) {
    final candidates = scope ?? doc.querySelectorAll('*');
    return candidates.where((el) => el.text.contains(needle)).toList();
  }

  // ---------------------------------------------------------------------------
  // Legado 选择器词法解析
  // ---------------------------------------------------------------------------

  static bool _looksLikeLegadoSelector(String s) {
    if (_matchesAt(s, 0, 'class.') ||
        _matchesAt(s, 0, 'id.') ||
        _matchesAt(s, 0, 'tag.') ||
        _matchesAt(s, 0, 'text.') ||
        _matchesKeyword(s, 0, 'children')) {
      return true;
    }
    var bracket = 0;
    var paren = 0;
    String? quote;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        continue;
      }
      if (c == '(') {
        paren++;
        continue;
      }
      if (c == ')') {
        if (paren > 0) paren--;
        continue;
      }
      if (c == '[') {
        if (bracket == 0 && _indexBracketEnd(s, i) != null) return true;
        bracket++;
        continue;
      }
      if (c == ']') {
        if (bracket > 0) bracket--;
        continue;
      }
      if (bracket > 0 || paren > 0) continue;
      if (c == '.' && _isLegadoStepStartAfterDot(s, i + 1)) return true;
      if (c == '!' && _isExcludeAt(s, i)) return true;
    }
    return false;
  }

  static bool _matchesAt(String s, int pos, String token) {
    if (pos < 0 || pos + token.length > s.length) return false;
    return s.startsWith(token, pos);
  }

  static bool _matchesKeyword(String s, int pos, String keyword) {
    if (!_matchesAt(s, pos, keyword)) return false;
    final after = pos + keyword.length;
    if (after >= s.length) return true;
    final c = s[after];
    return c == '.' || c == '[' || c == '!' || c == ' ';
  }

  static bool _isDigit(String c) {
    if (c.isEmpty) return false;
    final code = c.codeUnitAt(0);
    return code >= 0x30 && code <= 0x39;
  }

  static bool _isDigitOrMinus(String s, int pos) {
    if (pos >= s.length) return false;
    final c = s[pos];
    if (_isDigit(c)) return true;
    return c == '-' && pos + 1 < s.length && _isDigit(s[pos + 1]);
  }

  /// `[` 开始是否为索引括号；是则返回 `]` 之后的位置，否则返回 null。
  static int? _indexBracketEnd(String s, int pos) {
    if (pos < 0 || pos >= s.length || s[pos] != '[') return null;
    final close = s.indexOf(']', pos + 1);
    if (close < 0) return null;
    final content = s.substring(pos + 1, close);
    if (!_isIndexSpecContent(content)) return null;
    return close + 1;
  }

  static final RegExp _indexSpecPattern = RegExp(r'^[\d\s,:\-]+$');

  static bool _isIndexSpecContent(String content) {
    var c = content.trim();
    if (c.isEmpty) return false;
    if (c.startsWith('!')) c = c.substring(1).trim();
    if (c.isEmpty) return false;
    return _indexSpecPattern.hasMatch(c);
  }

  /// `!` 后是否构成排除规格（`!0` 或 `![...]`）。
  static bool _isExcludeAt(String s, int pos) {
    if (pos < 0 || pos >= s.length || s[pos] != '!') return false;
    if (pos + 1 >= s.length) return false;
    final next = s[pos + 1];
    if (_isDigitOrMinus(s, pos + 1)) return true;
    if (next == '[') return _indexBracketEnd(s, pos + 1) != null;
    return false;
  }

  /// `.` 之后是否开始一个 Legado 结构步骤（关键词 / 索引 / 括号 / 排除）。
  static bool _isLegadoStepStartAfterDot(String s, int pos) {
    if (pos >= s.length) return false;
    if (_matchesAt(s, pos, 'class.') ||
        _matchesAt(s, pos, 'id.') ||
        _matchesAt(s, pos, 'tag.') ||
        _matchesAt(s, pos, 'text.')) {
      return true;
    }
    if (_matchesKeyword(s, pos, 'children')) return true;
    final c = s[pos];
    if (_isDigitOrMinus(s, pos)) return true;
    if (c == '[') return _indexBracketEnd(s, pos) != null;
    if (c == '!') return _isExcludeAt(s, pos);
    return false;
  }

  /// 解析 Legado 选择器片段；不是 Legado 扩展语法或无法解析时返回 null。
  static List<_LegadoStep>? _tryParseLegadoSelector(String input) {
    final s = input.trim();
    if (s.isEmpty || !_looksLikeLegadoSelector(s)) return null;
    final steps = <_LegadoStep>[];
    var i = 0;
    while (i < s.length) {
      if (s[i] == '.' && _isLegadoStepStartAfterDot(s, i + 1)) {
        i++;
        continue;
      }
      if (_matchesAt(s, i, 'class.')) {
        final nameStart = i + 6;
        final end = _scanKeywordNameEnd(s, nameStart);
        if (end == nameStart) return null;
        steps.add(_ClassStep(s.substring(nameStart, end)));
        i = end;
        continue;
      }
      if (_matchesAt(s, i, 'id.')) {
        final nameStart = i + 3;
        final end = _scanKeywordNameEnd(s, nameStart);
        if (end == nameStart) return null;
        steps.add(_IdStep(s.substring(nameStart, end)));
        i = end;
        continue;
      }
      if (_matchesAt(s, i, 'tag.')) {
        final nameStart = i + 4;
        final end = _scanTagNameEnd(s, nameStart);
        if (end == nameStart) return null;
        steps.add(_TagStep(s.substring(nameStart, end)));
        i = end;
        continue;
      }
      if (_matchesAt(s, i, 'text.')) {
        final nameStart = i + 5;
        final end = _scanKeywordNameEnd(s, nameStart);
        if (end == nameStart) return null;
        steps.add(_TextStep(s.substring(nameStart, end)));
        i = end;
        continue;
      }
      if (_matchesKeyword(s, i, 'children')) {
        steps.add(const _ChildrenStep());
        i += 8;
        continue;
      }
      if (s[i] == '!') {
        final parsed = _readExcludeSpec(s, i);
        if (parsed == null) return null;
        steps.add(_ExcludeStep(parsed.$1));
        i = parsed.$2;
        continue;
      }
      if (s[i] == '[') {
        final end = _indexBracketEnd(s, i);
        if (end == null) return null;
        steps.add(_IndexBracketStep(s.substring(i + 1, end - 1)));
        i = end;
        continue;
      }
      if (_isDigitOrMinus(s, i)) {
        var j = i;
        if (s[j] == '-') j++;
        final digitsStart = j;
        while (j < s.length && _isDigit(s[j])) {
          j++;
        }
        if (j == digitsStart) return null;
        if (j < s.length && !_isLegadoStepStartAfterDot(s, j) && s[j] != '.') {
          // 数字索引后必须是结构边界，避免把 CSS 片段中的数字当索引
          return null;
        }
        final value = int.tryParse(s.substring(i, j));
        if (value == null) return null;
        steps.add(_IndexStep(value));
        i = j;
        continue;
      }
      final end = _findCssFragmentEnd(s, i);
      if (end == i) return null;
      steps.add(_CssStep(s.substring(i, end).trim()));
      i = end;
    }
    if (steps.isEmpty) return null;
    return steps;
  }

  /// 读取 `class.` / `id.` / `text.` 后的名字，直到顶层结构边界。
  static int _scanKeywordNameEnd(String s, int start) {
    var i = start;
    var bracket = 0;
    var paren = 0;
    String? quote;
    while (i < s.length) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
        i++;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        i++;
        continue;
      }
      if (c == '(') {
        paren++;
        i++;
        continue;
      }
      if (c == ')') {
        if (paren > 0) paren--;
        i++;
        continue;
      }
      if (c == '[') {
        if (bracket == 0 && _indexBracketEnd(s, i) != null) break;
        bracket++;
        i++;
        continue;
      }
      if (c == ']') {
        if (bracket > 0) bracket--;
        i++;
        continue;
      }
      if (bracket > 0 || paren > 0) {
        i++;
        continue;
      }
      if (c == '.' && _isLegadoStepStartAfterDot(s, i + 1)) break;
      if (c == '!' && _isExcludeAt(s, i)) break;
      i++;
    }
    return i;
  }

  /// `tag.` 后的标签名：遇到 `.` / `[` / `!` / 空白即结束。
  static int _scanTagNameEnd(String s, int start) {
    var i = start;
    while (i < s.length) {
      final c = s[i];
      if (c == '.' || c == '[' || c == '!' || c == ' ') break;
      i++;
    }
    return i;
  }

  /// 扫描 CSS 片段直到下一个 Legado 结构步骤边界。
  static int _findCssFragmentEnd(String s, int start) {
    var bracket = 0;
    var paren = 0;
    String? quote;
    var i = start;
    while (i < s.length) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
        i++;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        i++;
        continue;
      }
      if (c == '(') {
        paren++;
        i++;
        continue;
      }
      if (c == ')') {
        if (paren > 0) paren--;
        i++;
        continue;
      }
      if (c == '[') {
        if (bracket == 0 && _indexBracketEnd(s, i) != null) return i;
        bracket++;
        i++;
        continue;
      }
      if (c == ']') {
        if (bracket > 0) bracket--;
        i++;
        continue;
      }
      if (bracket > 0 || paren > 0) {
        i++;
        continue;
      }
      if (c == '.' && _isLegadoStepStartAfterDot(s, i + 1)) return i;
      if (c == '!' && _isExcludeAt(s, i)) return i;
      i++;
    }
    return s.length;
  }

  /// 读取 `!` 开始的排除规格，返回（规格内容, 下一个位置）。
  static (String, int)? _readExcludeSpec(String s, int pos) {
    if (pos + 1 >= s.length) return null;
    if (s[pos + 1] == '[') {
      final end = _indexBracketEnd(s, pos + 1);
      if (end == null) return null;
      return (s.substring(pos + 2, end - 1), end);
    }
    var j = pos + 1;
    while (j < s.length) {
      final c = s[j];
      // `:` 用于 `!0:3` 这类区间排除（官方明文 `!` 后的序号可用 `:` 隔开/表示区间）。
      if (_isDigit(c) || c == '-' || c == ',' || c == ':' || c == ' ') {
        j++;
        continue;
      }
      break;
    }
    final content = s.substring(pos + 1, j).trim();
    if (content.isEmpty) return null;
    return (content, j);
  }

  // ---------------------------------------------------------------------------
  // 查询与提取
  // ---------------------------------------------------------------------------

  static List<dom.Element> _queryAll(
    dom.Document doc,
    String selector, {
    List<dom.Element>? scope,
    required List<String> logs,
    List<JsDiagnostic>? diagnostics,
  }) {
    final unsupported = _findUnsupportedPseudo(selector);
    if (unsupported != null) {
      _reportUnsupported(
        logs,
        diagnostics,
        capability: 'css-pseudo:$unsupported',
        message: '当前 CSS 选择器实现不支持伪类 `:$unsupported`（选择器: $selector）',
      );
      return const <dom.Element>[];
    }
    try {
      final matches = doc.querySelectorAll(selector);
      if (scope == null) return matches;
      if (scope.isEmpty) return const <dom.Element>[];
      final scopeSet = scope.toSet();
      return matches.where((el) => _inScope(el, scopeSet)).toList();
    } on UnimplementedError catch (e) {
      _reportUnsupported(
        logs,
        diagnostics,
        capability: 'css-selector',
        message: '当前 CSS 选择器实现不支持该写法（$selector）: $e',
      );
      return const <dom.Element>[];
    } on UnsupportedError catch (e) {
      _reportUnsupported(
        logs,
        diagnostics,
        capability: 'css-selector',
        message: '当前 CSS 选择器实现不支持该写法（$selector）: $e',
      );
      return const <dom.Element>[];
    } catch (e) {
      logs.add('[css] 选择器执行失败: $selector -> $e');
      return const <dom.Element>[];
    }
  }

  static bool _inScope(dom.Element el, Set<dom.Element> scope) {
    dom.Node? node = el;
    while (node != null) {
      if (node is dom.Element && scope.contains(node)) return true;
      node = node.parentNode;
    }
    return false;
  }

  static List<String> _collectValues(
    List<dom.Element> elements,
    String? attr, {
    required bool all,
  }) {
    final out = <String>[];
    for (final el in elements) {
      final value = _extract(el, attr);
      if (value == null) continue;
      final trimmed = value.trim();
      if (trimmed.isEmpty) continue;
      out.add(trimmed);
      if (!all) break;
    }
    return out;
  }

  static String? _extract(dom.Element el, String? attr) {
    if (attr == null || attr == 'text') return el.text;
    if (attr == 'ownText') {
      final buffer = StringBuffer();
      for (final node in el.nodes) {
        if (node is dom.Text) buffer.write(node.data);
      }
      return buffer.toString();
    }
    if (attr == 'textNodes') return _textNodes(el);
    if (attr == 'html' || attr == 'outerHtml') {
      return _htmlWithoutScriptAndStyle(el);
    }
    // Legado `@all`：outerHtml 原样返回，不移除 script / style。
    if (attr == 'all') return el.outerHtml;
    if (attr == 'innerHtml') return el.innerHtml;
    if (attr == 'tag') return el.localName ?? '';
    final direct = el.attributes[attr];
    if (direct != null) return direct;
    final lower = attr.toLowerCase();
    for (final entry in el.attributes.entries) {
      if (entry.key.toString().toLowerCase() == lower) {
        return entry.value;
      }
    }
    return null;
  }

  /// `textNodes` 提取：元素**直接**文本节点逐个裁剪（空白字符 <= `' '`）后，
  /// 非空者用 `\n` 连接（对齐 Legado `AnalyzeByJSoup` 的 `textNodes` 分支：
  /// `element.textNodes().map { it.text().trim() }.filter { it.isNotEmpty() }
  /// .joinToString("\n")`）。
  ///
  /// 只取直接文本节点，不含后代元素里的文本（后代文本由 `text` 聚合）；
  /// 没有直接文本节点时返回空串，由 [_collectValues] 过滤。
  static String _textNodes(dom.Element el) {
    final parts = <String>[];
    for (final node in el.nodes) {
      if (node is! dom.Text) continue;
      final trimmed = _trimAsciiWhitespace(node.data);
      if (trimmed.isEmpty) continue;
      parts.add(trimmed);
    }
    return parts.join('\n');
  }

  /// 对齐 Kotlin `trim { it <= ' ' }`：只裁剪 code unit <= `0x20` 的首尾字符
  /// （Dart `String.trim` 会额外裁剪 NBSP、全角空格等 Unicode 空白，范围不同）。
  static String _trimAsciiWhitespace(String input) {
    var start = 0;
    var end = input.length;
    while (start < end && input.codeUnitAt(start) <= 0x20) {
      start++;
    }
    while (end > start && input.codeUnitAt(end - 1) <= 0x20) {
      end--;
    }
    return input.substring(start, end);
  }

  /// `html` / `outerHtml` 提取：元素 outerHtml，先移除子树内的 `script` /
  /// `style`（对齐 Legado `AnalyzeByJSoup.getResultLast` 的 html 分支）。
  ///
  /// 文档实例由 [HtmlDocumentCache] 在多次求值间共享，不能原地改 DOM：在元素
  /// 深拷贝上移除后再序列化，保证同一文档上其它规则（及后续 `@all`）不受影响。
  static String _htmlWithoutScriptAndStyle(dom.Element el) {
    final clone = el.clone(true);
    for (final node in clone.querySelectorAll('script, style')) {
      node.remove();
    }
    return clone.outerHtml;
  }

  // ---------------------------------------------------------------------------
  // 能力诊断
  // ---------------------------------------------------------------------------

  static void _reportUnsupported(
    List<String> logs,
    List<JsDiagnostic>? diagnostics, {
    required String capability,
    required String message,
  }) {
    logs.add('[css] 暂不支持的能力（$capability）: $message');
    diagnostics?.add(
      JsDiagnostic(
        code: RuleDiagnosticCode.capabilityUnsupported,
        message: message,
        capability: capability,
      ),
    );
  }

  static const Set<String> _supportedPseudo = <String>{
    'root',
    'empty',
    'blank',
    'first-child',
    'last-child',
    'only-child',
    'nth-child',
    'lang',
    'not',
    'link',
    'visited',
    'before',
    'after',
    'first-line',
    'first-letter',
  };

  static bool _isPseudoChar(String c) {
    if (c.isEmpty) return false;
    final code = c.codeUnitAt(0);
    final isAlpha =
        (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A);
    final isDigit = code >= 0x30 && code <= 0x39;
    return isAlpha || isDigit || c == '-' || c == '_';
  }

  static int? _findMatchingParen(String s, int openIndex) {
    var depth = 0;
    String? quote;
    for (var i = openIndex; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        continue;
      }
      if (c == '(') depth++;
      if (c == ')') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return null;
  }

  /// 预扫描选择器中的伪类；返回第一个不受支持的伪类名（或带参数形式），
  /// 全部受支持时返回 null。
  ///
  /// `html` 包的查询引擎只实现了部分伪类，且 `:nth-child` 仅接受纯数字参数、
  /// `:not` 仅接受单个简单选择器；其余情况在这里显式诊断，避免被底层当成
  /// 「无匹配」静默返回空。
  static String? _findUnsupportedPseudo(String selector) {
    var bracket = 0;
    var paren = 0;
    String? quote;
    var i = 0;
    while (i < selector.length) {
      final c = selector[i];
      if (quote != null) {
        if (c == quote) quote = null;
        i++;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        i++;
        continue;
      }
      if (c == '[') {
        bracket++;
        i++;
        continue;
      }
      if (c == ']') {
        if (bracket > 0) bracket--;
        i++;
        continue;
      }
      if (bracket > 0) {
        i++;
        continue;
      }
      if (c == '(') {
        paren++;
        i++;
        continue;
      }
      if (c == ')') {
        if (paren > 0) paren--;
        i++;
        continue;
      }
      if (c == ':') {
        final isElement = i + 1 < selector.length && selector[i + 1] == ':';
        final start = isElement ? i + 2 : i + 1;
        var j = start;
        while (j < selector.length && _isPseudoChar(selector[j])) {
          j++;
        }
        final rawName = selector.substring(start, j);
        if (rawName.isEmpty) {
          i = j > i ? j : i + 1;
          continue;
        }
        final name = rawName.toLowerCase();
        if (!_supportedPseudo.contains(name)) {
          return name;
        }
        if (j < selector.length && selector[j] == '(') {
          final close = _findMatchingParen(selector, j);
          final arg = close == null
              ? null
              : selector.substring(j + 1, close).trim();
          if (name == 'nth-child' &&
              arg != null &&
              !RegExp(r'^\d+$').hasMatch(arg)) {
            return 'nth-child($arg)';
          }
          if (name == 'not' &&
              arg != null &&
              (arg.contains(',') ||
                  arg.contains(' ') ||
                  arg.contains('>') ||
                  arg.contains('+') ||
                  arg.contains('~') ||
                  arg.contains('('))) {
            return 'not($arg)';
          }
          if (close != null) {
            i = close + 1;
            continue;
          }
        }
        i = j;
        continue;
      }
      i++;
    }
    return null;
  }
}

class _SplitRule {
  const _SplitRule(this.selector, this.attr);

  final String selector;
  final String? attr;
}

/// Legado 规则选择结果：命中元素与末段识别出的提取器（无则 null）。
class _LegadoSelection {
  const _LegadoSelection(this.elements, this.extractor);

  final List<dom.Element> elements;
  final String? extractor;
}

sealed class _LegadoStep {
  const _LegadoStep();
}

class _CssStep extends _LegadoStep {
  const _CssStep(this.selector);

  final String selector;
}

class _ClassStep extends _LegadoStep {
  const _ClassStep(this.name);

  final String name;
}

class _IdStep extends _LegadoStep {
  const _IdStep(this.name);

  final String name;
}

class _TagStep extends _LegadoStep {
  const _TagStep(this.name);

  final String name;
}

class _TextStep extends _LegadoStep {
  const _TextStep(this.text);

  final String text;
}

class _ChildrenStep extends _LegadoStep {
  const _ChildrenStep();
}

class _IndexStep extends _LegadoStep {
  const _IndexStep(this.index);

  final int index;
}

class _IndexBracketStep extends _LegadoStep {
  const _IndexBracketStep(this.spec);

  final String spec;
}

class _ExcludeStep extends _LegadoStep {
  const _ExcludeStep(this.spec);

  final String spec;
}
