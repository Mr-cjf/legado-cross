/// JS 宿主 `java.*` 同步桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Java/JS 同名函数的差异在此记录）：
/// - 由 [buildJsSyncJavaBridge] 返回 `Map<String, dynamic>`，供 JS 宿主注入为
///   `java` 对象；全部成员都是同步闭包，不发起任何 IO/网络，不暴露任意
///   原生 Java 类、文件访问或网络访问。
/// - 除 `toURL(url[, baseUrl])` 可选第二参外，每个成员仅支持**一个实参**：
///   `base64Encode(str)`、`base64Decode(str)`、`encodeURI(str)`、
///   `md5Encode(str)`、`base64DecodeToByteArray(str)`、`timeFormat(time)`。
///   其他参数个数（如 flags、charset、format）属于未确认重载，明确拒绝并
///   上报 `E_CAPABILITY_UNSUPPORTED`，不猜测语义。
/// - 实参类型/取值不合法（含 null/undefined/对象或畸形输入）上报
///   `E_JS_EXCEPTION`，返回 null。
/// - `base64Encode(str)`：按 UTF-8 编码为字节后做标准 Base64（`A–Z a–z 0–9 + /`、
///   带 `=` 填充、不换行），与 `dart:convert` 的 `base64Encode` 一致。
/// - `base64Decode(str)`：单参解码同时接受标准与 URL-safe 字母表
///   （`-`→`+`、`_`→`/`）、接受无填充/多填充；跳过任何非 Base64 字母表且非
///   `=` 的字符（空白、换行、杂字符）。剩余有效字符长度 mod 4 == 1 视为畸形，
///   上报 `E_JS_EXCEPTION`；空串/仅非法字符返回空字符串。字节按 UTF-8 解码，
///   非法字节替换为 U+FFFD（对齐 Java `new String(bytes, UTF_8)` 的替换语义），
///   不抛异常。
/// - `encodeURI(str)`：采用 JavaScript `encodeURI` 的保留集合：不转义
///   `A–Z a–z 0–9 - _ . ! ~ * ' ( )` 与保留字符 `; , / ? : @ & = + $ #`；
///   其余字符按 UTF-8 字节转义为 `%XX`（大写十六进制）。因此空格 → `%20`，
///   `+` 保留原样。**这与 Java `URLEncoder.encode`（空格 → `+`、`+` → `%2B`）
///   不同**，本实现选择 encodeURI 语义并在此锁定；孤立代理码元转义为
///   `%EF%BF%BD`（U+FFFD），避免抛异常。
/// - `md5Encode(str)`：单参 String，按 UTF-8 编码后计算 MD5，返回 32 位小写
///   十六进制字符串；其他类型上报 `E_JS_EXCEPTION`。
/// - `base64DecodeToByteArray(str)`：单参 String，输入规范化与解码规则与
///   `base64Decode` 相同（接受标准/URL-safe 字母表、无填充/多填充、跳过
///   非 Base64 字母表且非 `=` 的字符，畸形长度或解码失败上报
///   `E_JS_EXCEPTION`），但返回 0–255 的**无符号字节数组**（JS 数组），不做
///   UTF-8 文本解码；空串/纯非法字符返回空数组；输出上限按字节数计。
///   **与 Java `byte[]`（-128–127 有符号字节）不同**，本实现选择无符号表示
///   并在此锁定。
/// - `timeFormat(time)`：单参毫秒时间戳，接受整数 number 或纯十进制数字
///   字符串（可带前导 `-`），按**本机本地时区**格式化为
///   `yyyy-MM-dd HH:mm:ss`（年份限 0–9999）。**仅支持默认格式**：自定义
///   format 第二参数属于未确认重载，上报 `E_CAPABILITY_UNSUPPORTED`；非法
///   类型、非数字字符串或越界时间戳上报 `E_JS_EXCEPTION`。
/// - `toURL(url[, baseUrl])`：纯计算解析 HTTP(S) 地址，返回每次调用新建的
///   只读 JS 快照对象，字段为 `href` / `origin` / `protocol` / `username` /
///   `password` / `host` / `hostname` / `port` / `pathname` / `search` /
///   `searchParams` / `hash`。`username` / `password` 恒为空串：含任何
///   userinfo（包括空 userinfo `@`）的地址直接拒绝。第二参 `baseUrl` 可选，
///   提供时必须是合法绝对 HTTP(S) 地址（无 userinfo、非空 host、合法端口），
///   并按相对地址规则解析 `url`。非 HTTP(S) 协议、缺 host、控制字符或畸形
///   地址上报 `E_JS_EXCEPTION` 并返回 null。`searchParams` 只提供
///   `get(name)` 与 `has(name)`：查询串以 `&` 分段、首个 `=` 切分键值，键值
///   按 query 组件解码（`+` → 空格、`%XX` 字节按 UTF-8 宽松解码、非法转义
///   原样保留）；同名参数取第一个，`get` 缺失返回 null、`has` 缺失返回
///   false。对象不提供任何写入、网络或任意 Java/宿主能力，JS 侧改写只作用于
///   本次副本，不影响宿主；`searchParams` 方法参数类型非法或超长同样上报
///   `E_JS_EXCEPTION` / `E_RESOURCE_LIMIT` 并返回 null。
/// - 长度上限：输入字符数超过 [maxInputLength] 或输出字符数超过
///   [maxOutputLength] 时**原子拒绝**，上报 `E_RESOURCE_LIMIT` 并返回 null，
///   不做截断（`base64DecodeToByteArray` 的输出上限按字节数计；数字时间戳
///   不适用输入字符数上限；`toURL` 的 `url` 与 `baseUrl` 分别计入输入上限，
///   输出上限按快照全部字符串字段字符数之和计）。
/// - 不提供 `toast`/`longToast`/`getString`/`getElement(s)` 等语义未确认、
///   需 UI 通道、规则上下文或任意宿主对象的成员；`toURL` 仅做上述纯计算
///   解析，不发起任何网络请求、不访问文件系统、不创建原生 Java 对象。
/// - `onError` 只收到 `(错误码, 成员名)`，不含参数原文与任何输入片段。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

import '../contracts/rule_engine.dart';

const Object _unset = Object();

const String _uriUnescaped =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()";
const String _uriReserved = r';/?:@&=+$,#';

/// 构造 `java` 同步桥（`base64Encode` / `base64Decode` / `encodeURI` /
/// `md5Encode` / `base64DecodeToByteArray` / `timeFormat` / `toURL`）。
///
/// - [onError] 接收脱敏诊断：`(错误码, 成员名)`，成员名为
///   `base64Encode` / `base64Decode` / `encodeURI` / `md5Encode` /
///   `base64DecodeToByteArray` / `timeFormat` / `toURL`。
/// - [maxInputLength] 单次调用的输入字符数上限（默认 65536）。
/// - [maxOutputLength] 单次调用的输出字符数（`base64DecodeToByteArray` 为
///   字节数）上限（默认 262144）。
Map<String, dynamic> buildJsSyncJavaBridge({
  required void Function(String code, String member) onError,
  int maxInputLength = 65536,
  int maxOutputLength = 262144,
}) {
  dynamic base64EncodeMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasExtraArgs(b, c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'base64Encode');
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'base64Encode');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'base64Encode');
      return null;
    }
    final encoded = base64Encode(utf8.encode(text));
    if (encoded.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'base64Encode');
      return null;
    }
    return encoded;
  }

  dynamic base64DecodeMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasExtraArgs(b, c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'base64Decode');
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'base64Decode');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'base64Decode');
      return null;
    }
    final normalized = _normalizeBase64(text);
    final bytes = _decodeBase64Bytes(normalized);
    if (bytes == null) {
      onError(RuleDiagnosticCode.jsException, 'base64Decode');
      return null;
    }
    final decoded = utf8.decode(bytes, allowMalformed: true);
    if (decoded.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'base64Decode');
      return null;
    }
    return decoded;
  }

  dynamic encodeUriMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasExtraArgs(b, c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'encodeURI');
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'encodeURI');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'encodeURI');
      return null;
    }
    final encoded = _encodeUri(text);
    if (encoded.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'encodeURI');
      return null;
    }
    return encoded;
  }

  dynamic md5EncodeMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasExtraArgs(b, c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'md5Encode');
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'md5Encode');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'md5Encode');
      return null;
    }
    final digest = crypto.md5.convert(utf8.encode(text)).toString();
    if (digest.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'md5Encode');
      return null;
    }
    return digest;
  }

  dynamic base64DecodeToByteArrayMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasExtraArgs(b, c, d, e, f, g, h)) {
      onError(
        RuleDiagnosticCode.capabilityUnsupported,
        'base64DecodeToByteArray',
      );
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'base64DecodeToByteArray');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'base64DecodeToByteArray');
      return null;
    }
    final normalized = _normalizeBase64(text);
    final bytes = _decodeBase64Bytes(normalized);
    if (bytes == null) {
      onError(RuleDiagnosticCode.jsException, 'base64DecodeToByteArray');
      return null;
    }
    if (bytes.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'base64DecodeToByteArray');
      return null;
    }
    return bytes;
  }

  dynamic timeFormatMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasExtraArgs(b, c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'timeFormat');
      return null;
    }
    if (input is String && input.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'timeFormat');
      return null;
    }
    final millis = _millisArg(input);
    if (millis == null) {
      onError(RuleDiagnosticCode.jsException, 'timeFormat');
      return null;
    }
    DateTime time;
    try {
      time = DateTime.fromMillisecondsSinceEpoch(millis);
    } on Object {
      onError(RuleDiagnosticCode.jsException, 'timeFormat');
      return null;
    }
    if (time.year < 0 || time.year > 9999) {
      onError(RuleDiagnosticCode.jsException, 'timeFormat');
      return null;
    }
    final formatted = _formatLocalDateTime(time);
    if (formatted.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'timeFormat');
      return null;
    }
    return formatted;
  }

  dynamic toUrlMember([
    dynamic input = _unset,
    dynamic base = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasTrailingArgs(c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'toURL');
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'toURL');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'toURL');
      return null;
    }
    String? baseText;
    if (!identical(base, _unset)) {
      final baseArg = _stringArg(base);
      if (baseArg == null) {
        onError(RuleDiagnosticCode.jsException, 'toURL');
        return null;
      }
      if (baseArg.length > maxInputLength) {
        onError(RuleDiagnosticCode.resourceLimit, 'toURL');
        return null;
      }
      baseText = baseArg;
    }
    final uri = _parseHttpUrlTarget(text, baseText);
    if (uri == null) {
      onError(RuleDiagnosticCode.jsException, 'toURL');
      return null;
    }
    final protocol = '${uri.scheme.toLowerCase()}:';
    final hostname = _formatUrlHostname(uri.host);
    final port = uri.hasPort ? '${uri.port}' : '';
    final host = port.isEmpty ? hostname : '$hostname:$port';
    final pathname = uri.path.isEmpty ? '/' : uri.path;
    final search = uri.query.isEmpty ? '' : '?${uri.query}';
    final hash = uri.fragment.isEmpty ? '' : '#${uri.fragment}';
    final origin = '$protocol//$host';
    final href = '$origin$pathname$search$hash';
    final outputLength =
        href.length +
        origin.length +
        protocol.length +
        host.length +
        hostname.length +
        port.length +
        pathname.length +
        search.length +
        hash.length;
    if (outputLength > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'toURL');
      return null;
    }
    return Map<String, dynamic>.unmodifiable(<String, dynamic>{
      'href': href,
      'origin': origin,
      'protocol': protocol,
      'username': '',
      'password': '',
      'host': host,
      'hostname': hostname,
      'port': port,
      'pathname': pathname,
      'search': search,
      'searchParams': _buildUrlSearchParams(
        _parseUrlSearchParams(uri.query),
        onError: onError,
        maxInputLength: maxInputLength,
        maxOutputLength: maxOutputLength,
      ),
      'hash': hash,
    });
  }

  return <String, dynamic>{
    'base64Encode': base64EncodeMember,
    'base64Decode': base64DecodeMember,
    'encodeURI': encodeUriMember,
    'md5Encode': md5EncodeMember,
    'base64DecodeToByteArray': base64DecodeToByteArrayMember,
    'timeFormat': timeFormatMember,
    'toURL': toUrlMember,
  };
}

/// 是否存在多余实参（未确认重载）：任一可选参数被显式传入即视为重载调用。
bool _hasExtraArgs(
  dynamic b,
  dynamic c,
  dynamic d,
  dynamic e,
  dynamic f,
  dynamic g,
  dynamic h,
) => !identical(b, _unset) || _hasTrailingArgs(c, d, e, f, g, h);

/// 是否存在第三个及之后的多余实参（仅 `toURL` 允许 url 与可选 baseUrl 两参）。
bool _hasTrailingArgs(
  dynamic c,
  dynamic d,
  dynamic e,
  dynamic f,
  dynamic g,
  dynamic h,
) =>
    !identical(c, _unset) ||
    !identical(d, _unset) ||
    !identical(e, _unset) ||
    !identical(f, _unset) ||
    !identical(g, _unset) ||
    !identical(h, _unset);

String? _stringArg(dynamic value) => value is String ? value : null;

/// 把标准/URL-safe、带/不带填充的 Base64 文本规范化为标准字母表无填充文本。
/// 跳过 `=` 与任何非 Base64 字母表字符。
String _normalizeBase64(String input) {
  final buffer = StringBuffer();
  for (final unit in input.codeUnits) {
    if ((unit >= 0x41 && unit <= 0x5A) ||
        (unit >= 0x61 && unit <= 0x7A) ||
        (unit >= 0x30 && unit <= 0x39)) {
      buffer.writeCharCode(unit);
    } else if (unit == 0x2B || unit == 0x2F) {
      // '+' 或 '/'
      buffer.writeCharCode(unit);
    } else if (unit == 0x2D) {
      // '-' → '+'
      buffer.writeCharCode(0x2B);
    } else if (unit == 0x5F) {
      // '_' → '/'
      buffer.writeCharCode(0x2F);
    }
    // 其余（'='、空白、换行、杂字符）跳过。
  }
  return buffer.toString();
}

/// 解码规范化后的 Base64 文本（无填充）为字节；空串返回空字节表，畸形返回
/// null（有效长度 mod 4 == 1 或解码失败）。
List<int>? _decodeBase64Bytes(String normalized) {
  if (normalized.isEmpty) return const <int>[];
  final remainder = normalized.length % 4;
  if (remainder == 1) return null;
  final padded = remainder == 0
      ? normalized
      : normalized + '=' * (4 - remainder);
  try {
    return base64.decode(padded);
  } on FormatException {
    return null;
  }
}

/// 解析毫秒时间戳实参：整数 number 或纯十进制数字字符串（可带前导 `-`）。
///
/// 其余类型、非有限/非整数 number、非纯数字字符串返回 null。
int? _millisArg(dynamic value) {
  if (value is int) return value;
  if (value is double) {
    if (!value.isFinite || value != value.truncateToDouble()) return null;
    return value.toInt();
  }
  if (value is String) {
    if (!RegExp(r'^-?\d+$').hasMatch(value)) return null;
    return int.tryParse(value);
  }
  return null;
}

/// 本地时区 `yyyy-MM-dd HH:mm:ss` 格式化。
String _formatLocalDateTime(DateTime time) {
  String pad(int value, int width) => value.toString().padLeft(width, '0');
  return '${pad(time.year, 4)}-${pad(time.month, 2)}-${pad(time.day, 2)} '
      '${pad(time.hour, 2)}:${pad(time.minute, 2)}:${pad(time.second, 2)}';
}

/// JavaScript `encodeURI` 保留集合下的 UTF-8 百分号转义。
String _encodeUri(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    if (rune >= 0xD800 && rune <= 0xDFFF) {
      // 孤立代理码元：按 U+FFFD 的 UTF-8 字节转义，避免 utf8.encode 抛错。
      buffer.write('%EF%BF%BD');
      continue;
    }
    if (rune < 0x80) {
      final ch = String.fromCharCode(rune);
      if (_uriUnescaped.contains(ch) || _uriReserved.contains(ch)) {
        buffer.write(ch);
        continue;
      }
      buffer.write('%');
      buffer.write(rune.toRadixString(16).toUpperCase().padLeft(2, '0'));
      continue;
    }
    final bytes = utf8.encode(String.fromCharCodes(<int>[rune]));
    for (final byte in bytes) {
      buffer.write('%');
      buffer.write(byte.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
  }
  return buffer.toString();
}

/// 解析并校验 `toURL(url[, baseUrl])` 目标：仅允许绝对 HTTP(S) URL，
/// 拒绝 userinfo（含空 userinfo `@`）、控制字符与非法端口；无效返回 null。
Uri? _parseHttpUrlTarget(String rawUrl, String? rawBase) {
  if (_containsControlChars(rawUrl)) return null;
  if (rawBase != null && _containsControlChars(rawBase)) return null;
  final parsedUrl = _tryParseUri(rawUrl);
  if (parsedUrl == null) return null;
  if (_uriTextHasUserInfo(rawUrl, parsedUrl)) return null;
  final Uri? base;
  if (rawBase == null) {
    base = null;
  } else {
    final parsedBase = _tryParseUri(rawBase);
    if (parsedBase == null || !_isHttpUri(parsedBase)) return null;
    if (_uriTextHasUserInfo(rawBase, parsedBase)) return null;
    base = parsedBase;
  }
  final Uri target;
  if (base == null) {
    target = parsedUrl;
  } else {
    try {
      target = base.resolveUri(parsedUrl);
    } on Object {
      return null;
    }
  }
  if (!_isHttpUri(target)) return null;
  if (_uriTextHasUserInfo(target.toString(), target)) return null;
  return target;
}

bool _isHttpUri(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (uri.host.isEmpty) return false;
  if (uri.hasPort && (uri.port < 0 || uri.port > 65535)) return false;
  return true;
}

bool _containsControlChars(String value) {
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code < 0x20 || code == 0x7f) return true;
  }
  return false;
}

Uri? _tryParseUri(String raw) {
  try {
    return Uri.tryParse(raw);
  } on Object {
    return null;
  }
}

/// 判定地址文本的 authority 是否带 userinfo（包括空 userinfo `@`）。
///
/// `Uri.authority` 重建时会丢掉空 userinfo，因此同时检查原始文本。
bool _uriTextHasUserInfo(String raw, Uri parsed) {
  if (parsed.userInfo.isNotEmpty) return true;
  final int start;
  if (raw.startsWith('//')) {
    start = 2;
  } else {
    final schemeEnd = raw.indexOf(':');
    if (schemeEnd <= 0 ||
        !_isSchemePrefix(raw, schemeEnd) ||
        !raw.startsWith('//', schemeEnd + 1)) {
      return false;
    }
    start = schemeEnd + 3;
  }
  for (var i = start; i < raw.length; i++) {
    final code = raw.codeUnitAt(i);
    if (code == 0x2f || code == 0x3f || code == 0x23) break;
    if (code == 0x40) return true;
  }
  return false;
}

bool _isSchemePrefix(String raw, int end) {
  final first = raw.codeUnitAt(0);
  if (!((first >= 0x41 && first <= 0x5a) || (first >= 0x61 && first <= 0x7a))) {
    return false;
  }
  for (var i = 1; i < end; i++) {
    final code = raw.codeUnitAt(i);
    final isLetter =
        (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a);
    final isDigit = code >= 0x30 && code <= 0x39;
    if (!isLetter && !isDigit && code != 0x2b && code != 0x2d && code != 0x2e) {
      return false;
    }
  }
  return true;
}

/// 输出 hostname：Dart `Uri.host` 会去掉 IPv6 方括号，这里补回以贴近 URL。
String _formatUrlHostname(String host) {
  if (host.contains(':') && !(host.startsWith('[') && host.endsWith(']'))) {
    return '[$host]';
  }
  return host;
}

/// 解析查询串为按出现顺序排列的解码键值对（跳过空分段，仅按 `&` 分段）。
List<MapEntry<String, String>> _parseUrlSearchParams(String query) {
  if (query.isEmpty) return const <MapEntry<String, String>>[];
  final pairs = <MapEntry<String, String>>[];
  for (final segment in query.split('&')) {
    if (segment.isEmpty) continue;
    final separator = segment.indexOf('=');
    final rawName = separator < 0 ? segment : segment.substring(0, separator);
    final rawValue = separator < 0 ? '' : segment.substring(separator + 1);
    pairs.add(
      MapEntry<String, String>(
        _decodeQueryComponent(rawName),
        _decodeQueryComponent(rawValue),
      ),
    );
  }
  return pairs;
}

/// query 组件宽松解码：`+` → 空格，合法 `%XX` 按字节解码，非法转义原样
/// 保留，字节按 UTF-8 宽松解码（非法字节替换为 U+FFFD），不抛异常。
String _decodeQueryComponent(String input) {
  if (input.isEmpty) return input;
  var needsDecode = false;
  for (var i = 0; i < input.length; i++) {
    final code = input.codeUnitAt(i);
    if (code == 0x25 || code == 0x2b || code > 0x7f) {
      needsDecode = true;
      break;
    }
  }
  if (!needsDecode) return input;
  final bytes = <int>[];
  for (var i = 0; i < input.length; i++) {
    final code = input.codeUnitAt(i);
    if (code == 0x2b) {
      bytes.add(0x20);
      continue;
    }
    if (code == 0x25 && i + 2 < input.length) {
      final high = _hexDigit(input.codeUnitAt(i + 1));
      final low = _hexDigit(input.codeUnitAt(i + 2));
      if (high >= 0 && low >= 0) {
        bytes.add((high << 4) | low);
        i += 2;
        continue;
      }
    }
    if (code < 0x80) {
      bytes.add(code);
      continue;
    }
    if (code >= 0xd800 && code <= 0xdbff && i + 1 < input.length) {
      final tail = input.codeUnitAt(i + 1);
      if (tail >= 0xdc00 && tail <= 0xdfff) {
        final rune = 0x10000 + ((code - 0xd800) << 10) + (tail - 0xdc00);
        bytes.addAll(utf8.encode(String.fromCharCode(rune)));
        i++;
        continue;
      }
    }
    if (code >= 0xd800 && code <= 0xdfff) {
      bytes.addAll(const <int>[0xef, 0xbf, 0xbd]);
      continue;
    }
    bytes.addAll(utf8.encode(String.fromCharCode(code)));
  }
  return utf8.decode(bytes, allowMalformed: true);
}

int _hexDigit(int code) {
  if (code >= 0x30 && code <= 0x39) return code - 0x30;
  if (code >= 0x41 && code <= 0x46) return code - 0x41 + 10;
  if (code >= 0x61 && code <= 0x66) return code - 0x61 + 10;
  return -1;
}

/// 构造只读 `searchParams` 快照对象；仅提供 `get(name)` 与 `has(name)`。
Map<String, dynamic> _buildUrlSearchParams(
  List<MapEntry<String, String>> pairs, {
  required void Function(String code, String member) onError,
  required int maxInputLength,
  required int maxOutputLength,
}) {
  dynamic getParam([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    final name = _urlSearchParamName(
      input,
      b,
      c,
      d,
      e,
      f,
      g,
      h,
      onError: onError,
      maxInputLength: maxInputLength,
    );
    if (name == null) return null;
    for (final pair in pairs) {
      if (pair.key == name) {
        if (pair.value.length > maxOutputLength) {
          onError(RuleDiagnosticCode.resourceLimit, 'toURL');
          return null;
        }
        return pair.value;
      }
    }
    return null;
  }

  dynamic hasParam([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    final name = _urlSearchParamName(
      input,
      b,
      c,
      d,
      e,
      f,
      g,
      h,
      onError: onError,
      maxInputLength: maxInputLength,
    );
    if (name == null) return null;
    for (final pair in pairs) {
      if (pair.key == name) return true;
    }
    return false;
  }

  return Map<String, dynamic>.unmodifiable(<String, dynamic>{
    'get': getParam,
    'has': hasParam,
  });
}

String? _urlSearchParamName(
  dynamic input,
  dynamic b,
  dynamic c,
  dynamic d,
  dynamic e,
  dynamic f,
  dynamic g,
  dynamic h, {
  required void Function(String code, String member) onError,
  required int maxInputLength,
}) {
  if (_hasExtraArgs(b, c, d, e, f, g, h)) {
    onError(RuleDiagnosticCode.capabilityUnsupported, 'toURL');
    return null;
  }
  final name = _stringArg(input);
  if (name == null) {
    onError(RuleDiagnosticCode.jsException, 'toURL');
    return null;
  }
  if (name.length > maxInputLength) {
    onError(RuleDiagnosticCode.resourceLimit, 'toURL');
    return null;
  }
  return name;
}
