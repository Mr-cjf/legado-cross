/// 静态外部源的共享判定（不访问网络、不写盘）。
///
/// 导入的示例书源若把 `bookSourceUrl` 指向 RFC 2606 保留的 `.invalid`
/// 顶级域，则它不指向任何真实服务：真实客户端只做静态识别与记录，
/// 不应对其发起搜索 / 发现等联网请求。判定只看主机名是否落在保留域下，
/// 不识别任何具体夹具、站点名或注释文案；真实域名（含相似后缀）不受影响。
///
/// 离线回放数据不在此处豁免：仓库当前没有主机为 `.invalid` 的真正本地
/// 回放样本（04 回放夹具是真实域名，本就不会进入保留域分支），也尚未
/// 有可供 core 层复用的 `OfflineSample.isReplay` 数据契约。因此仅凭
/// `BookSource.extra` 里任意 truthy 的 `offlineSample` / `sampleMarker` /
/// `replayPathPrefix`（含 bool、数字、残缺映射等）都不应绕过静态拦截；
/// 若将来引入 `.invalid` 的本地回放样本，应在更高层按真实回放契约判定，
/// 或在此处复用该契约后再排除。
library;

import 'book_source.dart';

/// 保留的无效顶级域（含前导点，用于后缀匹配）。
const String _reservedInvalidSuffix = '.invalid';

/// [url] 是否为指向保留域名 `.invalid` 的合法 HTTP(S) 地址。
///
/// 供只持有 URL 字符串的入口（如封面加载入口）直接复用，与
/// [isStaticExternalSource] 使用同一套规范化与校验口径。
///
/// 规范化规则：trim 后解析；仅接受 `http` / `https`（scheme 大小写不敏感）；
/// 拒绝带 Username/Password 的地址；主机小写、去掉一个末尾点、忽略端口；
/// 主机名各标签非空、首尾不为连字符、不含空白/控制字符，ASCII 标签仅允许
/// 字母、数字与连字符（非 ASCII 标签按 IDN 放行）。规范化后主机为 `invalid`
/// 或以 `.invalid` 结尾时返回 `true`。
bool isReservedInvalidUrl(String url) {
  final host = _normalizedHost(url);
  if (host == null) {
    return false;
  }
  return host == 'invalid' || host.endsWith(_reservedInvalidSuffix);
}

/// 是否为不提供真实服务的静态外部源。
///
/// 目前等价于 [isReservedInvalidUrl] 对 [BookSource.bookSourceUrl] 的判定：
/// 主机落在保留域名 `.invalid` 下即为静态外部源，不论 `extra` 中携带何种
/// 回放标记；真实域名（包括 `invalid.com`、`notinvalid`、
/// `liubai.invalid.example.com` 等相似后缀）与非法地址一律返回 `false`。
bool isStaticExternalSource(BookSource source) =>
    isReservedInvalidUrl(source.bookSourceUrl);

/// 解析并规范化主机名；地址不合法或非 HTTP(S) 时返回 `null`。
String? _normalizedHost(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null) {
    return null;
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return null;
  }
  if (uri.userInfo.isNotEmpty) {
    return null;
  }
  if (uri.host.isEmpty) {
    return null;
  }
  var host = uri.host.toLowerCase();
  if (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty || !_isValidHostname(host)) {
    return null;
  }
  return host;
}

/// 主机名是否合法：点分标签非空、不以连字符开头或结尾、不含控制字符与
/// 空白；ASCII 标签只允许字母、数字与连字符（非 ASCII 标签按 IDN 放行）。
bool _isValidHostname(String host) {
  for (final label in host.split('.')) {
    if (label.isEmpty) {
      return false;
    }
    if (label.startsWith('-') || label.endsWith('-')) {
      return false;
    }
    for (final rune in label.runes) {
      if (rune <= 0x20 || rune == 0x7f) {
        return false;
      }
      if (rune < 0x80) {
        final isDigit = rune >= 0x30 && rune <= 0x39;
        final isLower = rune >= 0x61 && rune <= 0x7a;
        if (!isDigit && !isLower && rune != 0x2d) {
          return false;
        }
      }
    }
  }
  return true;
}
