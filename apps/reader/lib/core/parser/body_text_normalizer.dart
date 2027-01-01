/// 正文文本规范化统一入口：内联 JSON 片段提取 + 转义解码 + HTML 清洗。
///
/// 正文可能来自多条路径（纯文本正文、图文块文本、旧缓存兜底读取），规则
/// 必须一致，避免同一种转义在文本路径被处理、在块路径被原样展示：
/// 1. 内联 JSON 片段提取（[extractJsonContentField]）：命中时只取 `content`
///    值（该值已解过 JSON 字符串转义，只再解一次字面 `\uXXXX`）；未命中时
///    按 [normalizeEscapedBody] 解转义（仅含 `\/` 或 `\"` 才做 JSON 转义
///    解码）；
/// 2. HTML 清洗：解码后仍像 HTML（[HtmlFormatter.looksLikeHtml]）时转成分段
///    纯文本，纯文本（含 `a<b` 比较符）原样返回。
library;

import 'html_formatter.dart';
import 'json_content_extractor.dart';
import 'unicode_escapes.dart';

/// 把一段原始正文文本规范化为可渲染的纯文本。
///
/// 只处理文本内容；图片块（[ContentBlock.typeImage]）不应调用本函数。
String normalizeBodyText(String text) {
  final extracted = extractJsonContentField(text);
  final decoded = extracted != null
      ? decodeUnicodeEscapes(extracted)
      : normalizeEscapedBody(text);
  if (!HtmlFormatter.looksLikeHtml(decoded)) return decoded;
  return HtmlFormatter.format(decoded);
}
