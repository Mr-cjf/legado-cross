/// URL 模板展开与相对地址解析工具。
library;

final RegExp _pagePattern = RegExp(r'\{\{\s*page\s*\}\}');
final RegExp _keyPattern = RegExp(r'\{\{\s*key\s*\}\}');

/// 展开书源 URL 模板：支持 `{{key}}`（URL 编码）与 `{{page}}`。
String expandUrlTemplate(
  String template, {
  String? key,
  int? page,
  bool encodeKey = true,
}) {
  var result = template;
  if (page != null) {
    result = result.replaceAll(_pagePattern, '$page');
  }
  if (key != null) {
    final encoded = encodeKey ? Uri.encodeComponent(key) : key;
    result = result.replaceAll(_keyPattern, encoded);
  }
  return result;
}

/// 将 [ref] 解析为绝对 URL；[baseUrl] 无法解析为绝对地址时原样返回 [ref]。
String resolveUrl(String baseUrl, String ref) {
  final value = ref.trim();
  if (value.isEmpty) return baseUrl;
  final lower = value.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return value;
  }
  final base = Uri.tryParse(baseUrl.trim());
  if (base == null || !base.hasScheme) return value;
  return base.resolve(value).toString();
}
