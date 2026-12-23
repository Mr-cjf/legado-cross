import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:xml/xml.dart';
import 'package:xml/xpath.dart';

/// HTML / XML 的 XPath 求值。
///
/// 策略：先用宽松的 `html` 解析器构建 DOM，再转换为 `xml` 节点树，
/// 复用 `xml` 包成熟的 XPath 引擎（谓词、轴、`text()`、`@attr` 等）。
/// 因此对不合法 HTML（未闭合标签等）也能工作；XML 内容会先尝试严格解析。
class HtmlXPath {
  HtmlXPath._();

  static final RegExp _invalidNameChars = RegExp(r'[^A-Za-z0-9_.\-:\u00B7-\uFFFF]');
  static final RegExp _invalidXmlChars = RegExp(
    '[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]',
  );

  /// 对 [content]（HTML / XML 字符串）执行 XPath，返回字符串结果列表。
  static List<String> evaluate(
    Object? content,
    String xpath, {
    required bool all,
    required List<String> logs,
  }) {
    if (content == null) return const <String>[];
    final text = content is String ? content : content.toString();
    if (text.trim().isEmpty) return const <String>[];

    XmlDocument? doc;
    if (text.trimLeft().startsWith('<?xml') ||
        text.trimLeft().startsWith('<')) {
      try {
        doc = XmlDocument.parse(text);
      } on XmlException {
        doc = null;
      }
    }
    doc ??= parseHtmlAsXml(text);

    Iterable<XmlNode> nodes;
    try {
      nodes = doc.xpath(xpath);
    } catch (e) {
      logs.add('[xpath] 表达式执行失败: $xpath -> $e');
      return const <String>[];
    }

    final out = <String>[];
    for (final node in nodes) {
      final value = nodeToText(node);
      if (value == null) continue;
      final trimmed = value.trim();
      if (trimmed.isEmpty) continue;
      out.add(trimmed);
      if (!all) break;
    }
    return out;
  }

  /// 把节点转换为字符串（元素取文本内容，属性/文本取原始值）。
  static String? nodeToText(XmlNode node) {
    if (node is XmlAttribute) return node.value;
    if (node is XmlText) return node.value;
    if (node is XmlCDATA) return node.value;
    if (node is XmlElement) return node.innerText;
    if (node is XmlComment) return null;
    return node.innerText;
  }

  /// 使用 html5 解析器解析 HTML 并转换为 `xml` 节点树。
  static XmlDocument parseHtmlAsXml(String html) {
    final fragment = html_parser.parse(html);
    final rootElement = fragment.documentElement;
    if (rootElement case final dom.Element root) {
      return XmlDocument(<XmlNode>[_convertElement(root)]);
    }
    final root = XmlElement(
      XmlName('html-root'),
      const <XmlAttribute>[],
      <XmlNode>[
        for (final node in fragment.nodes) ..._convertNode(node),
      ],
    );
    return XmlDocument(<XmlNode>[root]);
  }

  static Iterable<XmlNode> _convertNode(dom.Node node) {
    if (node is dom.Element) {
      return <XmlNode>[_convertElement(node)];
    }
    if (node is dom.Text) {
      final clean = _sanitizeText(node.data);
      return clean.isEmpty ? const <XmlNode>[] : <XmlNode>[XmlText(clean)];
    }
    if (node is dom.DocumentFragment || node is dom.Document) {
      return <XmlNode>[
        for (final child in node.nodes) ..._convertNode(child),
      ];
    }
    // 注释、DOCTYPE 等跳过（注释内容可能含 `--`，非法 XML）
    return const <XmlNode>[];
  }

  static XmlElement _convertElement(dom.Element el) {
    final name = _sanitizeName(el.localName ?? 'div');
    final attributes = <XmlAttribute>[];
    final seen = <String>{};
    el.attributes.forEach((key, value) {
      final rawName = key is dom.AttributeName
          ? (key.namespace.isEmpty ? key.name : '${key.namespace}:${key.name}')
          : key.toString();
      final attrName = _sanitizeName(rawName);
      if (seen.contains(attrName.toLowerCase())) return;
      seen.add(attrName.toLowerCase());
      attributes.add(
        XmlAttribute(XmlName(attrName), _sanitizeText(value)),
      );
    });
    final children = <XmlNode>[
      for (final child in el.nodes) ..._convertNode(child),
    ];
    return XmlElement(XmlName(name), attributes, children);
  }

  static String _sanitizeName(String name) {
    var n = name.replaceAll(_invalidNameChars, '_');
    if (n.isEmpty) return 'node';
    final first = n[0];
    if (!RegExp(r'[A-Za-z_]').hasMatch(first)) {
      n = '_$n';
    }
    return n;
  }

  static String _sanitizeText(String text) {
    return text.replaceAll(_invalidXmlChars, '');
  }
}
