import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// CSS 选择器规则求值（基于纯 Dart `html` 包）。
///
/// 支持 `selector@attr` 后缀提取属性：
/// - `@text`（默认）：元素文本（trim 后）
/// - `@html`：outerHtml
/// - `@innerHtml`：innerHtml
/// - 其它名称：按属性名提取（如 `@href`、`@data-id`、`@src`）
class CssRule {
  CssRule._();

  static List<String> evaluate(
    Object? content,
    String rule, {
    required bool all,
    required List<String> logs,
    bool legadoDefault = false,
  }) {
    if (content == null) return const <String>[];
    if (content is! String) {
      logs.add('[css] 内容不是 HTML 字符串，无法使用 CSS 规则');
      return const <String>[];
    }
    final parsed = _splitAttr(rule.trim());
    var selector = parsed.selector.trim();
    if (selector.isEmpty) return const <String>[];
    if (legadoDefault) {
      selector = convertLegadoDefaultSelector(selector, logs);
      if (selector.isEmpty) return const <String>[];
    }

    dom.Document? doc;
    try {
      doc = html_parser.parse(content);
      final elements = doc.querySelectorAll(selector);
      final out = <String>[];
      for (final el in elements) {
        final value = _extract(el, parsed.attr);
        if (value == null) continue;
        final trimmed = value.trim();
        if (trimmed.isEmpty) continue;
        out.add(trimmed);
        if (!all) break;
      }
      return out;
    } catch (e) {
      logs.add('[css] 选择器执行失败: $selector -> $e');
      return const <String>[];
    }
  }

  /// 把 Legado 默认规则写法（Jsoup 风格）转换为标准 CSS 选择器：
  /// `class.x` -> `.x`，`id.x` -> `#x`，`tag.x` -> `x`，`text.x` -> `x`。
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
    if (RegExp(r'\.\d+(\D|$)').hasMatch(s)) {
      logs.add('[css] Legado 索引写法（如 .0）暂不支持: $s');
    }
    return s;
  }

  /// 拆分 `selector@attr`：从末尾找不在 `[]`/引号内的 `@`。
  static ({String selector, String? attr}) _splitAttr(String rule) {
    var bracketDepth = 0;
    String? quote;
    for (var i = rule.length - 1; i >= 0; i--) {
      final c = rule[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '\'' || c == '"') {
        quote = c;
      } else if (c == ']') {
        bracketDepth++;
      } else if (c == '[') {
        if (bracketDepth > 0) bracketDepth--;
      } else if (c == '@' && bracketDepth == 0) {
        final attr = rule.substring(i + 1).trim();
        if (attr.isEmpty) return (selector: rule, attr: null);
        if (!RegExp(r'^[A-Za-z0-9_\-:]+$').hasMatch(attr)) {
          return (selector: rule, attr: null);
        }
        return (selector: rule.substring(0, i), attr: attr);
      }
    }
    return (selector: rule, attr: null);
  }

  static String? _extract(dom.Element el, String? attr) {
    if (attr == null || attr == 'text') return el.text;
    if (attr == 'html') return el.outerHtml;
    if (attr == 'innerHtml') return el.innerHtml;
    if (attr == 'ownText') {
      return el.nodes
          .whereType<dom.Text>()
          .map((n) => n.data)
          .join();
    }
    final direct = el.attributes[attr];
    if (direct != null) return direct;
    final lower = attr.toLowerCase();
    for (final entry in el.attributes.entries) {
      if (entry.key.toString().toLowerCase() == lower) {
        return entry.value.toString();
      }
    }
    return null;
  }
}
