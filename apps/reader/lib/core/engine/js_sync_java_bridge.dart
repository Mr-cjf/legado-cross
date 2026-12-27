/// JS 宿主 `java.base64Encode` / `java.base64Decode` / `java.encodeURI` 同步桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Java/JS 同名函数的差异在此记录）：
/// - 由 [buildJsSyncJavaBridge] 返回 `Map<String, dynamic>`，供 JS 宿主注入为
///   `java` 对象；三个成员都是同步闭包，不发起任何 IO/网络。
/// - 参数只接受**单参 String** 调用：`java.base64Encode(str)`、
///   `java.base64Decode(str)`、`java.encodeURI(str)`。其他参数个数或形态
///   （flags、charset、`byte[]` 等）属于未确认重载，明确拒绝并上报
///   `E_CAPABILITY_UNSUPPORTED`，不猜测语义。
/// - 参数不是 String（含 null/undefined/数字/对象）上报 `E_JS_EXCEPTION`，
///   返回 null。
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
/// - 长度上限：输入字符数超过 [maxInputLength] 或输出字符数超过
///   [maxOutputLength] 时**原子拒绝**，上报 `E_RESOURCE_LIMIT` 并返回 null，
///   不做截断。
/// - `onError` 只收到 `(错误码, 成员名)`，不含参数原文与任何输入片段。
library;

import 'dart:convert';

import '../contracts/rule_engine.dart';

const Object _unset = Object();

const String _uriUnescaped =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()";
const String _uriReserved = r';/?:@&=+$,#';

/// 构造 `java` 同步桥（`base64Encode` / `base64Decode` / `encodeURI`）。
///
/// - [onError] 接收脱敏诊断：`(错误码, 成员名)`，成员名为
///   `base64Encode` / `base64Decode` / `encodeURI`。
/// - [maxInputLength] 单次调用的输入字符数上限（默认 65536）。
/// - [maxOutputLength] 单次调用的输出字符数上限（默认 262144）。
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
    if (normalized == null) {
      onError(RuleDiagnosticCode.jsException, 'base64Decode');
      return null;
    }
    if (normalized.isEmpty) return '';
    final remainder = normalized.length % 4;
    if (remainder == 1) {
      onError(RuleDiagnosticCode.jsException, 'base64Decode');
      return null;
    }
    final padded = remainder == 0
        ? normalized
        : normalized + '=' * (4 - remainder);
    List<int> bytes;
    try {
      bytes = base64.decode(padded);
    } on FormatException {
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

  return <String, dynamic>{
    'base64Encode': base64EncodeMember,
    'base64Decode': base64DecodeMember,
    'encodeURI': encodeUriMember,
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
) =>
    !identical(b, _unset) ||
    !identical(c, _unset) ||
    !identical(d, _unset) ||
    !identical(e, _unset) ||
    !identical(f, _unset) ||
    !identical(g, _unset) ||
    !identical(h, _unset);

String? _stringArg(dynamic value) => value is String ? value : null;

/// 把标准/URL-safe、带/不带填充的 Base64 文本规范化为标准字母表无填充文本。
///
/// 跳过 `=` 与任何非 Base64 字母表字符；返回 null 表示输入含不可接受内容
/// （当前实现下仅由畸形长度在调用方判定，这里不做拒绝）。
String? _normalizeBase64(String input) {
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
