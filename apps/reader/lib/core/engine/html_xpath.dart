import 'package:html/dom.dart' as dom;
import 'package:xml/xml.dart';
import 'package:xml/xpath.dart';

import '../contracts/rule_engine.dart';
import 'html_document_cache.dart';

/// XPath 规则求值（基于 `package:xml` 的 XPath 引擎）。
///
/// 兼容 `@XPath:` / `@xpath:` 前缀（前缀由上层规则引擎剥离后传入表达式）。
/// 支持 XML 文档与「HTML 当作 XML」两种输入：输入以 `<` 开头时优先按 XML
/// 解析，失败或普通 HTML 片段时用 HTML5 解析后转换为 XML 树。
///
/// 文本结果通过 [nodeToText] 提取：属性取属性值，文本 / CDATA 取内容，元素
/// 取序列化后的 XML/HTML（便于对选中条目继续执行字段规则）；注释（`XmlComment`）、处理指令（`XmlProcessing`）、
/// 文档类型（`XmlDoctype`）、XML 声明（`XmlDeclaration`）、文档节点
/// （`XmlDocument`）等无语义文本节点明确返回 `null`，由调用方跳过。
///
/// 遇到未实现或未接入的能力（如外部文档函数 `doc()` / `document()`、
/// `collection()`、`unparsed-text()`，或底层抛出 `UnimplementedError` /
/// 未知函数 / 未知变量）时，会向 [diagnostics] 追加一条
/// `RuleDiagnosticCode.capabilityUnsupported` 诊断，避免把「能力缺失」静默
/// 当成「正常无匹配」。
///
/// 解析结果按内容做 LRU 缓存（HTML 解析见 [HtmlDocumentCache]，XML 树解析 /
/// 转换见本类的 `_xmlParseCache` / `_xmlDocumentCache`），同一份内容重复求值
/// 复用同一文档实例。容量上限与 [HtmlDocumentCache] 共用：条目数
/// [HtmlDocumentCache.maxEntries]、单条长度
/// [HtmlDocumentCache.maxEntryLength]、总字符数
/// [HtmlDocumentCache.maxTotalLength]。
class HtmlXPath {
  HtmlXPath._();

  static List<String> evaluate(
    Object? content,
    String xpath, {
    required bool all,
    required List<String> logs,
    List<JsDiagnostic>? diagnostics,
    bool elementAsXml = false,
  }) {
    if (content == null) return const <String>[];
    final expr = xpath.trim();
    if (expr.isEmpty) return const <String>[];

    final blocked = _findUnsupportedFunction(expr);
    if (blocked != null) {
      _reportUnsupported(
        logs,
        diagnostics,
        capability: 'xpath:$blocked',
        message: '当前 XPath 能力未接入函数 `$blocked()`（表达式: $expr）',
      );
      return const <String>[];
    }

    final doc = _parseDocument(content.toString());
    if (doc == null) {
      logs.add('[xpath] 文档解析失败，无法执行表达式: $expr');
      return const <String>[];
    }

    final out = <String>[];
    try {
      for (final node in doc.xpath(expr)) {
        final value = nodeToText(node, elementAsXml: elementAsXml);
        if (value == null) continue;
        final trimmed = value.trim();
        if (trimmed.isEmpty) continue;
        out.add(trimmed);
        if (!all) break;
      }
    } on XPathParserException catch (e) {
      logs.add('[xpath] 表达式语法错误: $expr -> $e');
      return const <String>[];
    } on XPathEvaluationException catch (e) {
      if (_isCapabilityFailureMessage(e.toString())) {
        _reportUnsupported(
          logs,
          diagnostics,
          capability: 'xpath',
          message: '当前 XPath 能力不足，无法求值（表达式: $expr）: $e',
        );
      } else {
        logs.add('[xpath] 表达式执行失败: $expr -> $e');
      }
      return const <String>[];
    } on UnimplementedError catch (e) {
      _reportUnsupported(
        logs,
        diagnostics,
        capability: 'xpath',
        message: '当前 XPath 实现未支持该能力（表达式: $expr）: $e',
      );
      return const <String>[];
    } on UnsupportedError catch (e) {
      _reportUnsupported(
        logs,
        diagnostics,
        capability: 'xpath',
        message: '当前 XPath 实现未支持该能力（表达式: $expr）: $e',
      );
      return const <String>[];
    } catch (e) {
      logs.add('[xpath] 表达式执行失败: $expr -> $e');
      return const <String>[];
    }
    return out;
  }

  /// 合法 XML 文本的解析结果缓存（解析失败不入缓存）。
  static final ContentLruCache<XmlDocument> _xmlParseCache =
      ContentLruCache<XmlDocument>();

  /// HTML 转 XML 树的转换结果缓存。
  static final ContentLruCache<XmlDocument> _xmlDocumentCache =
      ContentLruCache<XmlDocument>();

  static int _xmlParseCount = 0;
  static int _xmlConvertCount = 0;

  /// 真正调用 `XmlDocument.parse` 的次数（XML 解析缓存命中不计入；解析失败
  /// 的尝试也计入，因为确实发起了一次解析）。
  static int get debugXmlParseCount => _xmlParseCount;

  /// 真正执行 HTML→XML 转换的次数（转换缓存命中不计入）。
  static int get debugXmlConvertCount => _xmlConvertCount;

  static XmlDocument? _parseDocument(String text) {
    final trimmed = text.trimLeft();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('<?xml') || trimmed.startsWith('<')) {
      final parsed = _parseXml(text);
      if (parsed != null) return parsed;
      // 不是合法 XML（例如普通 HTML 片段），回退到 HTML 转 XML 树
    }
    try {
      return parseHtmlAsXml(text);
    } catch (_) {
      return null;
    }
  }

  /// 按 XML 解析并缓存成功结果；失败返回 null（由调用方回退 HTML 路径）。
  static XmlDocument? _parseXml(String text) {
    final cached = _xmlParseCache.lookup(text);
    if (cached != null) return cached;
    _xmlParseCount++;
    try {
      final parsed = XmlDocument.parse(text);
      _xmlParseCache.store(text, parsed);
      return parsed;
    } catch (_) {
      return null;
    }
  }

  /// 把 HTML 字符串解析为 XML 树：注释丢弃，标签名与属性名做合法性清洗，
  /// 文本节点去除 XML 非法控制字符。
  ///
  /// HTML 解析本身由 [HtmlDocumentCache] 按内容复用；转换出的 [XmlDocument]
  /// 也按同一文本做 LRU 缓存（命中返回同一实例），避免同一份内容被反复转换。
  /// 容量上限与 [HtmlDocumentCache] 一致（条目数、单条长度、总字符数），超长
  /// 或空内容不写入缓存。缓存结果只用于只读查询 / 序列化。
  static XmlDocument parseHtmlAsXml(String html) {
    final cached = _xmlDocumentCache.lookup(html);
    if (cached != null) return cached;
    _xmlConvertCount++;
    final document = HtmlDocumentCache.parse(html);
    final root = document.documentElement;
    final parsed = root == null
        ? XmlDocument(<XmlNode>[XmlElement(XmlName('root'))])
        : XmlDocument(<XmlNode>[_convertElement(root, isRoot: true)]);
    _xmlDocumentCache.store(html, parsed);
    return parsed;
  }

  static XmlElement _convertElement(dom.Element el, {bool isRoot = false}) {
    final name = isRoot ? 'html' : _sanitizeName(el.localName ?? '');
    final attributes = <XmlAttribute>[];
    el.attributes.forEach((key, value) {
      attributes.add(
        XmlAttribute(
          XmlName(_sanitizeName(key.toString())),
          _sanitizeText(value),
        ),
      );
    });
    final children = <XmlNode>[];
    for (final node in el.nodes) {
      final converted = _convertNode(node);
      if (converted != null) children.add(converted);
    }
    return XmlElement(XmlName(name), attributes, children);
  }

  static XmlNode? _convertNode(dom.Node node) {
    if (node is dom.Text) {
      final data = _sanitizeText(node.data);
      return data.isEmpty ? null : XmlText(data);
    }
    if (node is dom.Element) {
      return _convertElement(node);
    }
    // 注释、文档类型等在 XPath 场景下忽略
    return null;
  }

  static final RegExp _invalidNameChars = RegExp(
    r'[^A-Za-z0-9_.\-:\u00B7-\uFFFF]',
  );

  static final RegExp _invalidTextChars = RegExp(
    r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]',
  );

  static String _sanitizeName(String raw) {
    var name = raw.replaceAll(_invalidNameChars, '_');
    if (name.isEmpty) return 'node';
    final first = name.codeUnitAt(0);
    final isAlpha =
        (first >= 0x41 && first <= 0x5A) ||
        (first >= 0x61 && first <= 0x7A) ||
        first == 0x5F;
    if (!isAlpha) name = '_$name';
    return name;
  }

  static String _sanitizeText(String raw) {
    return raw.replaceAll(_invalidTextChars, '');
  }

  /// 取 XPath 节点的文本值；无文本语义的节点返回 `null`。
  ///
  /// 有意行为：属性取属性值、文本与 CDATA 取内容；元素节点在
  /// [elementAsXml] 为 true 时取序列化后的 XML/HTML（列表/容器字段选中的
  /// 条目元素作为后续字段规则的内容），否则取元素文本（标量字段不应把标签
  /// 当作取值）；其余节点（注释、处理指令、文档类型等）返回 `null` 由调用方
  /// 跳过（[HtmlXPath.evaluate] 中对 `null` 与 trim 后空串一视同仁地
  /// `continue`）。且 [parseHtmlAsXml] 的 `_convertNode` 不产出
  /// PI/Doctype/注释节点。
  static String? nodeToText(XmlNode node, {bool elementAsXml = false}) {
    if (node is XmlAttribute) return node.value;
    if (node is XmlText) return node.value;
    if (node is XmlCDATA) return node.value;
    if (node is XmlElement) {
      return elementAsXml ? node.toXmlString() : node.innerText;
    }
    if (node is XmlComment) return null;
    if (node is XmlProcessing) return null;
    if (node is XmlDoctype) return null;
    if (node is XmlDeclaration) return null;
    if (node is XmlDocument) return null;
    // 兜底：其它未知节点类型同样跳过（有意返回 null，见方法注释）。
    return null;
  }

  // ---------------------------------------------------------------------------
  // 能力诊断
  // ---------------------------------------------------------------------------

  /// 当前未接入的外部资源函数（会触发文件/网络访问或加载外部模块）。
  static const Set<String> _unsupportedFunctionNames = <String>{
    'doc',
    'document',
    'doc-available',
    'collection',
    'uri-collection',
    'unparsed-text',
    'unparsed-text-available',
    'unparsed-text-lines',
    'transform',
    'load-xquery-module',
    'environment-variable',
    'available-environment-variables',
  };

  static final RegExp _functionCallPattern = RegExp(
    r'(?<![A-Za-z0-9_\-:])(?:[A-Za-z_][A-Za-z0-9_\-]*:)?([A-Za-z_][A-Za-z0-9_\-]*)\s*\(',
  );

  static String? _findUnsupportedFunction(String expr) {
    // 去掉字符串字面量，避免引号内的内容被误判为函数调用
    final stripped = expr.replaceAll(RegExp("'[^']*'|\"[^\"]*\""), "''");
    for (final match in _functionCallPattern.allMatches(stripped)) {
      final name = match.group(1)!.toLowerCase();
      if (_unsupportedFunctionNames.contains(name)) return name;
    }
    return null;
  }

  static bool _isCapabilityFailureMessage(String message) {
    final lower = message.toLowerCase();
    return lower.contains('unknown function') ||
        lower.contains('undeclared function') ||
        lower.contains('unknown variable') ||
        lower.contains('undeclared variable') ||
        lower.contains('not implemented') ||
        lower.contains('unsupported');
  }

  static void _reportUnsupported(
    List<String> logs,
    List<JsDiagnostic>? diagnostics, {
    required String capability,
    required String message,
  }) {
    logs.add('[xpath] 暂不支持的能力（$capability）: $message');
    diagnostics?.add(
      JsDiagnostic(
        code: RuleDiagnosticCode.capabilityUnsupported,
        message: message,
        capability: capability,
      ),
    );
  }
}
