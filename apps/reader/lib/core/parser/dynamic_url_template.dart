/// 有界动态 URL 模板展开（搜索与发现分类共用，不执行任意 JS）。
///
/// 白名单仅支持：
/// - `{{key}}`：搜索关键词，按 [Uri.encodeComponent] 编码；
/// - `{{page}}`：页码；
/// - `{{source.getBookSourceUrl()}}`：当前书源地址原值（不补斜杠、不 trim）。
///
/// 其它任何 `{{...}}` 表达式一律拒绝并给出固定安全原因，不猜测取值；展开为
/// 单遍扫描，插入的值不会再次作为模板解释。
library;

/// 单次展开允许的最大模板长度。
const int maxDynamicUrlTemplateLength = 16384;

/// 单次展开允许的最大动态表达式数量。
const int maxDynamicUrlTemplateCount = 64;

/// 展开结果的长度上限。
const int maxDynamicExpandedLength = 16384;

/// 来源地址占位符用于地址开头却无分界拼接、导致主机改变时的固定原因。
const String _sourceStartHostBoundaryReason = '来源地址占位符用于地址开头时不能直接拼接改变书源主机';

/// 动态 URL 模板展开失败；[reason] 为可展示给界面的固定安全原因。
class DynamicUrlTemplateException implements Exception {
  const DynamicUrlTemplateException(this.reason);

  final String reason;

  @override
  String toString() => 'DynamicUrlTemplateException: $reason';
}

final RegExp _bookSourceUrlMethodPattern = RegExp(
  r'^source\s*\.\s*getBookSourceUrl\s*\(\s*\)$',
);

final RegExp _dynamicScriptUrlPattern = RegExp(
  r'^\s*(?:@js:|<js>|javascript:)',
  caseSensitive: false,
);

/// [value] 是否为已知的脚本地址前缀（`@js:` / `<js>` / `javascript:`）。
bool isDynamicScriptUrlTemplate(String value) =>
    _dynamicScriptUrlPattern.hasMatch(value);

/// 以白名单方式展开动态 URL 模板。
///
/// 已知占位符：
/// - `{{key}}`（要求 [key] 非空）；
/// - `{{page}}`（要求 [page] 非空）；
/// - `{{source.getBookSourceUrl()}}`（要求 [bookSourceUrl] 为合法来源地址）。
///
/// 未知表达式抛出 [DynamicUrlTemplateException]；插入的来源地址值本身会被
/// 校验（http/https、无 userInfo、无控制字符、不含 `,` 与花括号、无首尾空白），
/// 防止其被当作尾随选项或注入内容。
///
/// 来源地址占位符位于地址开头（之前仅有空白）时，若展开后会改变书源原主机
/// （例如来源 `https://example.test` 无尾斜线却直接拼接 `search`），拒绝并
/// 给出固定安全原因；不自动补斜杠、不限制正常的分界拼接。
String expandUrlTemplateWithContext(
  String template, {
  String? key,
  int? page,
  String? bookSourceUrl,
}) {
  if (template.length > maxDynamicUrlTemplateLength) {
    throw const DynamicUrlTemplateException('地址模板过长');
  }
  final output = StringBuffer();
  var count = 0;
  var cursor = 0;
  var sourceAtStart = false;
  var sourceAtStartHost = '';
  while (cursor < template.length) {
    final open = template.indexOf('{{', cursor);
    if (open < 0) {
      output.write(template.substring(cursor));
      break;
    }
    final literal = template.substring(cursor, open);
    output.write(literal);
    final close = template.indexOf('}}', open + 2);
    if (close < 0) {
      throw const DynamicUrlTemplateException('地址模板含未闭合的动态表达式');
    }
    final inner = template.substring(open + 2, close).trim();
    count++;
    if (count > maxDynamicUrlTemplateCount) {
      throw const DynamicUrlTemplateException('地址模板的动态表达式数量过多');
    }
    final expandedValue = _expandPlaceholder(
      inner,
      key: key,
      page: page,
      bookSourceUrl: bookSourceUrl,
    );
    if (!sourceAtStart &&
        _bookSourceUrlMethodPattern.hasMatch(inner) &&
        template.substring(0, open).trim().isEmpty) {
      sourceAtStart = true;
      sourceAtStartHost = Uri.tryParse(expandedValue)?.host.toLowerCase() ?? '';
    }
    output.write(expandedValue);
    if (output.length > maxDynamicExpandedLength) {
      throw const DynamicUrlTemplateException('地址模板展开结果过长');
    }
    cursor = close + 2;
  }
  if (output.length > maxDynamicExpandedLength) {
    throw const DynamicUrlTemplateException('地址模板展开结果过长');
  }
  final result = output.toString();
  if (result.contains('{{')) {
    throw const DynamicUrlTemplateException('地址模板展开后仍包含未展开的占位符');
  }
  if (sourceAtStart && _changesSourceHost(result.trim(), sourceAtStartHost)) {
    throw const DynamicUrlTemplateException(_sourceStartHostBoundaryReason);
  }
  return result;
}

/// 展开结果的主机（不含端口）是否与来源原主机不同；解析失败或无法取到
/// 主机时视为已改变，避免无分界拼接把路径字符并入主机名。
bool _changesSourceHost(String expanded, String sourceHost) {
  const schemeMark = '://';
  final mark = expanded.indexOf(schemeMark);
  if (mark < 0) return true;
  final authorityStart = mark + schemeMark.length;
  var authorityEnd = authorityStart;
  while (authorityEnd < expanded.length) {
    final unit = expanded.codeUnitAt(authorityEnd);
    // 遇到路径、查询、片段、尾随选项或空白即结束 authority 段。
    if (unit == 0x2f || // /
        unit == 0x3f || // ?
        unit == 0x23 || // #
        unit == 0x2c || // ,
        unit <= 0x20 ||
        unit == 0x7f) {
      break;
    }
    authorityEnd++;
  }
  final authority = expanded.substring(authorityStart, authorityEnd);
  if (authority.isEmpty) return true;
  final host = Uri.tryParse('http://$authority')?.host.toLowerCase();
  return host == null || host.isEmpty || host != sourceHost;
}

String _expandPlaceholder(
  String inner, {
  String? key,
  int? page,
  String? bookSourceUrl,
}) {
  if (inner == 'key') {
    if (key == null) {
      throw const DynamicUrlTemplateException('当前上下文不能展开搜索关键词占位符');
    }
    // 编码后的长度不小于原文；先拦截超大关键词，避免在编码阶段做无谓分配。
    if (key.length > maxDynamicExpandedLength) {
      throw const DynamicUrlTemplateException('地址模板展开结果过长');
    }
    return Uri.encodeComponent(key);
  }
  if (inner == 'page') {
    if (page == null) {
      throw const DynamicUrlTemplateException('当前上下文不能展开页码占位符');
    }
    return '$page';
  }
  if (_bookSourceUrlMethodPattern.hasMatch(inner)) {
    return _bookSourceUrlValue(bookSourceUrl);
  }
  throw const DynamicUrlTemplateException('地址模板含暂不支持的占位符');
}

String _bookSourceUrlValue(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    throw const DynamicUrlTemplateException('缺少书源地址，无法展开来源地址占位符');
  }
  if (raw != raw.trim() ||
      raw.contains(',') ||
      raw.contains('{') ||
      raw.contains('}') ||
      _hasControlCharacter(raw)) {
    throw const DynamicUrlTemplateException('书源地址无效，无法展开来源地址占位符');
  }
  final uri = Uri.tryParse(raw);
  final scheme = uri?.scheme.toLowerCase();
  if (uri == null ||
      (scheme != 'http' && scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const DynamicUrlTemplateException('书源地址无效，无法展开来源地址占位符');
  }
  return raw;
}

bool _hasControlCharacter(String value) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) {
      return true;
    }
  }
  return false;
}
