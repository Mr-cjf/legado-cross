/// 调试 WebSocket 协议常量、握手令牌与首消息解析（兼容规范第 3 节）。
library;

import 'dart:convert';

/// WebSocket 路由（对应兼容规范第 3 节）。
class WsRoutes {
  WsRoutes._();

  static const String bookSourceDebug = '/bookSourceDebug';
  static const String rssSourceDebug = '/rssSourceDebug';
  static const String searchBook = '/searchBook';

  /// 全部已注册路由；其余路径返回 404 `WebSocket route not found`。
  static const Set<String> all = <String>{
    bookSourceDebug,
    rssSourceDebug,
    searchBook,
  };
}

/// 握手子协议第一项固定为 `legado`。
const String wsLegadoProtocol = 'legado';

/// 令牌子协议前缀；完整形态 `legado.token.<base64url(令牌 UTF-8)>`（无填充）。
const String wsTokenProtocolPrefix = 'legado.token.';

/// 未知路由响应正文。
const String wsRouteNotFoundBody = 'WebSocket route not found';

/// 令牌缺失或错误响应正文。
const String wsTokenInvalidBody = 'Web 书源访问令牌未配置或不正确';

/// `Host` / `Origin` 校验失败响应正文（不泄露校验细节）。
const String wsAccessForbiddenBody = 'Forbidden';

/// 连接数达到上限响应正文。
const String wsTooManyConnectionsBody = '连接数已达上限';

/// 关闭原因（对应兼容规范第 3 节）。
const String wsCloseReasonAuthTimeout = '认证超时';
const String wsCloseReasonAuthFormatError = '认证数据格式错误';
const String wsCloseReasonDebugFinished = '调试结束';
const String wsCloseReasonDebugFailed = '调试失败';
const String wsCloseReasonDebugConnectionError = '调试连接异常';
const String wsCloseReasonSearchFinished = 'Search finish';
const String wsCloseReasonSearchFailed = '搜索失败';
const String wsCloseReasonMessageTooLarge = '消息过大';
const String wsCloseReasonServerStopped = '服务停止';

/// 首消息缺少 key / tag（或 key）时的提示。
const String wsInputEmptyMessage = 'The input content cannot be empty';

/// 书源不存在提示。
const String wsBookSourceNotFoundMessage = '书源不存在';

/// 订阅源不存在提示。
const String wsRssSourceNotFoundMessage = '订阅源不存在';

/// 由访问令牌生成握手子协议令牌值；令牌空白时返回 null。
String? buildWsTokenProtocol(String? token) {
  final normalized = token?.trim();
  if (normalized == null || normalized.isEmpty) return null;
  final encoded = base64Url.encode(utf8.encode(normalized)).replaceAll('=', '');
  return '$wsTokenProtocolPrefix$encoded';
}

/// 校验 `Sec-WebSocket-Protocol` 请求头是否满足规范。
///
/// - 令牌保护关闭：第一项必须为 `legado`；
/// - 令牌保护开启：必须恰好两项，第一项为 `legado`，第二项为
///   `legado.token.<base64url(令牌 UTF-8)>`（无填充）。
bool hasValidWsProtocol(
  String? headerValue, {
  String? accessToken,
  bool tokenRequired = true,
}) {
  if (headerValue == null) return false;
  final protocols = headerValue
      .split(',')
      .map((item) => item.trim())
      .toList(growable: false);
  if (!tokenRequired) {
    return protocols.isNotEmpty && protocols.first == wsLegadoProtocol;
  }
  final expected = buildWsTokenProtocol(accessToken);
  if (expected == null) return false;
  if (protocols.length != 2 || protocols.first != wsLegadoProtocol) {
    return false;
  }
  return _constantTimeEquals(expected, protocols.last);
}

bool _constantTimeEquals(String expected, String actual) {
  final a = utf8.encode(expected);
  final b = utf8.encode(actual);
  var diff = a.length ^ b.length;
  final length = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// 解析首条消息 JSON 对象为 `{key, tag}` 映射。
///
/// - 非法 JSON、顶层不是对象、`key` 非 String（null 允许）、`tag` 非
///   String（null 允许）时返回 null（对应上游 `认证数据格式错误`）；
/// - 其余额外字段任意 JSON 类型一律忽略；
/// - `tag` 去除首尾空白，空白视为 null。
Map<String, String?>? parseWsMessageObject(String payload) {
  final Object? decoded;
  try {
    decoded = jsonDecode(payload);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final rawKey = decoded['key'];
  if (rawKey != null && rawKey is! String) return null;
  final rawTag = decoded['tag'];
  if (rawTag != null && rawTag is! String) return null;
  final trimmedTag = rawTag is String ? rawTag.trim() : null;
  return <String, String?>{
    'key': rawKey as String?,
    'tag': trimmedTag == null || trimmedTag.isEmpty ? null : trimmedTag,
  };
}

/// 判断字符串是否为空白（null 视为空白）。
bool isBlank(String? value) => value == null || value.trim().isEmpty;
