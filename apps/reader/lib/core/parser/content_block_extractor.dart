/// 正文静态图文块提取辅助：把 `ruleContent.content` / `subContent` 的静态
/// 提取结果转换为有序 [ContentBlock] 列表。
///
/// 约束：
/// - 只处理已经提取到的正文值（不扫描整页 DOM，不抓全页资源）；
/// - HTML 片段用 `package:html` 解析（不以正则替代 HTML 解析器）；
/// - 片段解析结果按内容走 [HtmlDocumentCache.parseFragment] 的 LRU 缓存；
/// - 不执行 JS、不发起网络请求、不引入新依赖；
/// - 图片块的 `referer` 只来自书源 `header` 的 `Referer`/`Referrer` 键或
///   章节页 origin，不复制 Cookie / Authorization 等敏感请求头。
library;

import 'dart:convert';

import 'package:html/dom.dart' as dom;

import '../engine/html_document_cache.dart';
import 'body_text_normalizer.dart';
import 'content_blocks.dart';
import 'literal_image_array_rule.dart';
import 'url_utils.dart';

/// 图片 `src` 的懒加载/真实地址候选属性，按优先级读取第一个非空值。
const List<String> _imageSourceAttributes = <String>[
  'data-original',
  'data-src',
  'data-lazy-src',
  'data-url',
  'src',
];

/// 识别为图片地址的路径扩展名。
const Set<String> _imageExtensions = <String>{
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'bmp',
  'svg',
  'avif',
};

/// 解析 HTML 片段时跳过的标签内容。
const Set<String> _skipTags = <String>{
  'script',
  'style',
  'noscript',
  'template',
  'iframe',
};

/// 需要作为块边界刷新文本缓冲的块级标签。
const Set<String> _blockTags = <String>{
  'address',
  'article',
  'aside',
  'blockquote',
  'dd',
  'div',
  'dl',
  'dt',
  'figcaption',
  'figure',
  'footer',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'header',
  'hr',
  'li',
  'main',
  'nav',
  'ol',
  'p',
  'pre',
  'section',
  'table',
  'tbody',
  'td',
  'tfoot',
  'th',
  'thead',
  'tr',
  'ul',
};

final RegExp _whitespacePattern = RegExp(r'[ \t\r\n\f\u00a0]+');
final RegExp _inlineWhitespacePattern = RegExp(r'[ \t\r\f\u00a0]+');

/// 单页正文提取值 → 有序图文块（静态）。
///
/// - [values] 按提取顺序传入（已 trim、去空）；
/// - [pageUrl] 当前页 URL，用于把相对图片地址解析为绝对地址；
/// - [referer] 当前页图片 Referer（已按 [imageRefererForPage] 净化）；
/// - [selector] 产生这些值的静态规则/选择器；
/// - [imageSourceHint] 裸图片地址列表的来源形态（[ContentBlockSources]）；
/// - [seenImageSrcs] 跨页共享的已输出图片 `src` 集合，用于去重（同图不重复追加）。
List<ContentBlock> buildPageContentBlocks({
  required List<String> values,
  required String pageUrl,
  required String referer,
  required String selector,
  required String imageSourceHint,
  required Set<String> seenImageSrcs,
}) {
  final out = <ContentBlock>[];
  final textBuffer = StringBuffer();

  void pushTextBlock(String text) {
    final normalized = _normalizeBlockText(text);
    if (normalized.isEmpty) return;
    if (out.isNotEmpty && out.last.isText) {
      out[out.length - 1] = ContentBlock(
        type: ContentBlock.typeText,
        text: '${out.last.text}\n$normalized',
      );
    } else {
      out.add(ContentBlock(type: ContentBlock.typeText, text: normalized));
    }
  }

  void flushText() {
    final text = textBuffer.toString();
    textBuffer.clear();
    pushTextBlock(text);
  }

  void addImage(String rawSrc, {String alt = '', required String source}) {
    flushText();
    final src = rawSrc.trim();
    if (src.isEmpty) return;
    final resolved = _resolveImageSrc(pageUrl, src);
    if (resolved.isEmpty) return;
    if (!seenImageSrcs.add(resolved)) return;
    final lower = resolved.toLowerCase();
    final encoding =
        lower.startsWith('data:image/') && lower.contains(';base64,')
        ? 'base64-data-url'
        : '';
    out.add(
      ContentBlock(
        type: ContentBlock.typeImage,
        src: resolved,
        source: source,
        selector: selector,
        referer: referer,
        encoding: encoding,
        alt: alt.trim(),
      ),
    );
  }

  void visit(dom.Node node) {
    if (node is dom.Text) {
      final collapsed = node.text.replaceAll(_whitespacePattern, ' ');
      if (collapsed.isEmpty) return;
      if (textBuffer.isEmpty) {
        final trimmed = collapsed.trimLeft();
        if (trimmed.isNotEmpty) textBuffer.write(trimmed);
      } else {
        textBuffer.write(collapsed);
      }
      return;
    }
    if (node is dom.Element) {
      final tag = (node.localName ?? '').toLowerCase();
      if (_skipTags.contains(tag)) return;
      if (tag == 'img' || tag == 'amp-img') {
        final src = _pickImageSource(node);
        if (src.isNotEmpty) {
          addImage(
            src,
            alt: node.attributes['alt'] ?? '',
            source: ContentBlockSources.domHtml,
          );
        }
        return;
      }
      if (tag == 'br') {
        textBuffer.write('\n');
        return;
      }
      final isBlock = _blockTags.contains(tag);
      if (isBlock) flushText();
      for (final child in node.nodes) {
        visit(child);
      }
      if (isBlock) flushText();
      return;
    }
    if (node is dom.DocumentFragment || node is dom.Document) {
      for (final child in node.nodes) {
        visit(child);
      }
    }
  }

  for (final rawValue in values) {
    final value = rawValue.trim();
    if (value.isEmpty) continue;
    // 字面量数组已给出独立的图片地址，每项无需文件扩展名，也无需再次拆分。
    if (imageSourceHint == ContentBlockSources.literalArray &&
        LiteralImageArrayRule.isAllowedLiteralImageUrl(rawValue)) {
      addImage(value, source: imageSourceHint);
      continue;
    }
    // 1) 内嵌图片的 HTML 片段：交给 HTML 解析器按文档顺序遍历。
    if (value.contains('<')) {
      dom.DocumentFragment? fragment;
      try {
        // 仅按默认 container 解析：正文片段不依赖 table 等自定义容器上下文。
        fragment = HtmlDocumentCache.parseFragment(value);
      } catch (_) {
        fragment = null;
      }
      if (fragment != null && _containsImageElement(fragment)) {
        visit(fragment);
        continue;
      }
    }
    // 2) 裸图片地址（单值或空白分隔的图片列表）；data URL 整体视为一个地址。
    final lowerValue = value.toLowerCase();
    if (lowerValue.startsWith('data:image/')) {
      addImage(value, source: imageSourceHint);
      continue;
    }
    final tokens = value
        .split(_whitespacePattern)
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    if (tokens.isNotEmpty && tokens.every(isImageReferenceToken)) {
      for (final token in tokens) {
        addImage(token, source: imageSourceHint);
      }
      continue;
    }
    // 3) 普通文本：保留原换行结构。
    flushText();
    pushTextBlock(value.replaceAll(_inlineWhitespacePattern, ' '));
  }
  flushText();
  return out;
}

/// 在解析后的片段中查找 `img` / `amp-img` 元素（深度优先、文档顺序）。
bool _containsImageElement(dom.Node root) {
  bool walk(dom.Node node) {
    if (node is dom.Element) {
      final tag = (node.localName ?? '').toLowerCase();
      if (tag == 'img' || tag == 'amp-img') return true;
      if (_skipTags.contains(tag)) return false;
      for (final child in node.nodes) {
        if (walk(child)) return true;
      }
      return false;
    }
    if (node is dom.DocumentFragment || node is dom.Document) {
      for (final child in node.nodes) {
        if (walk(child)) return true;
      }
    }
    return false;
  }

  return walk(root);
}

String _pickImageSource(dom.Element element) {
  for (final attr in _imageSourceAttributes) {
    final value = element.attributes[attr]?.toString().trim() ?? '';
    if (value.isNotEmpty) return value;
  }
  return '';
}

/// 判断单个 token 是否是可静态识别的图片地址。
///
/// 识别规则：`data:image/` 前缀，或路径扩展名属于常见图片格式（忽略查询串
/// 与片段）；无扩展名的图片接口地址无法与普通链接区分，不据此判为图片。
bool isImageReferenceToken(String token) {
  final value = token.trim();
  if (value.isEmpty || value.contains(' ')) return false;
  final lower = value.toLowerCase();
  if (lower.startsWith('data:image/')) return true;
  final Uri? uri;
  try {
    uri = Uri.tryParse(value);
  } catch (_) {
    return false;
  }
  if (uri == null || (uri.hasScheme && uri.scheme == 'data')) return false;
  final path = uri.path.toLowerCase();
  final dot = path.lastIndexOf('.');
  if (dot < 0 || dot == path.length - 1) return false;
  return _imageExtensions.contains(path.substring(dot + 1));
}

/// 解析图片地址：`data:` URI 原样保留，其余按当前页 URL 解析为绝对地址。
String _resolveImageSrc(String pageUrl, String rawSrc) {
  final value = rawSrc.trim();
  if (value.isEmpty) return '';
  if (value.toLowerCase().startsWith('data:')) return value;
  return resolveUrl(pageUrl, value);
}

String _normalizeBlockText(String raw) {
  final lines = <String>[];
  // 文字块走与纯文本正文同一套规范化（内联 JSON 片段提取 + 转义解码 +
  // HTML 清洗），再按行折叠空白；`\u000a` 与 `<br\/>` 解码出的换行与原文
  // 换行一样参与分段。图片块不经过本函数。
  for (final line in normalizeBodyText(raw).split('\n')) {
    final collapsed = line.replaceAll(_inlineWhitespacePattern, ' ').trim();
    if (collapsed.isNotEmpty) lines.add(collapsed);
  }
  return lines.join('\n');
}

/// 由静态规则文本推断裸图片地址列表的来源形态。
///
/// JSON 规则（`@json:` 前缀或 `$` JSONPath）记为 `api-json`；其余（选择器
/// 提取属性、`@js` 拼接 `<img>` 的静态部分）记为 `attr-js`。
String imageSourceKindHint(String staticRule) {
  final lower = staticRule.trim().toLowerCase();
  if (LiteralImageArrayRule.tryParse(staticRule) != null) {
    return ContentBlockSources.literalArray;
  }
  if (lower.startsWith('@json:') ||
      lower.startsWith(r'$') ||
      lower.contains('@json:')) {
    return ContentBlockSources.apiJson;
  }
  return ContentBlockSources.attrJs;
}

/// 从书源 `header` JSON 文本中读取并净化 `Referer`/`Referrer`。
///
/// 仅读取该键；其他请求头（Cookie、Authorization 等）不进入任何块字段。
/// header 不是合法 JSON 或缺少该键时返回 null。
String? parseImageRefererHeader(String? rawHeader) {
  final text = rawHeader?.trim() ?? '';
  if (text.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  for (final entry in decoded.entries) {
    final key = entry.key.toString().trim().toLowerCase();
    if (key != 'referer' && key != 'referrer') continue;
    final value = entry.value;
    if (value is! String && value is! num && value is! bool) continue;
    final sanitized = sanitizeImageReferer(value.toString());
    if (sanitized.isNotEmpty) return sanitized;
  }
  return null;
}

/// 当前页图片 Referer：优先书源 header 的 Referer，否则回退到页面 origin。
String imageRefererForPage(String? sourceHeader, String pageUrl) {
  final fromHeader = parseImageRefererHeader(sourceHeader);
  if (fromHeader != null && fromHeader.isNotEmpty) return fromHeader;
  final uri = Uri.tryParse(pageUrl.trim());
  if (uri == null || uri.host.isEmpty) return '';
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return '';
  final authority = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  return '$scheme://$authority/';
}

/// 净化 Referer：只保留 `scheme://host[:port]/path`，丢弃 userinfo、查询串
/// 与片段（避免把 token 等敏感参数带入图片块）。
String sanitizeImageReferer(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return '';
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty) return '';
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return '';
  final authority = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  var path = uri.path;
  if (path.isEmpty) path = '/';
  return '$scheme://$authority$path';
}
