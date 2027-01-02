/// JS 宿主加解密对象桥：`java.createSymmetricCrypto` /
/// `java.createAsymmetricCrypto` / `java.createSign`。
///
/// 契约（与 Legado/Readori 同名成员的差异在此记录）：
/// - 由 [buildJsCryptoBridge] 返回 `Map<String, dynamic>`，供 JS 宿主注入
///   `java` 对象；全部成员同步、纯本地计算，不发起网络、不访问文件或系统
///   密钥库，也不暴露任意原生 Java 类。
/// - `createSymmetricCrypto(transformation, key[, iv])`：二至三参 String。
///   `transformation` 仅支持 `AES/ECB/PKCS5Padding`、
///   `AES/CBC/PKCS5Padding`、`AES/ECB/NoPadding`、`AES/CBC/NoPadding`
///   （`PKCS7Padding` 视为 `PKCS5Padding`，省略 mode/padding 时默认
///   `AES/ECB/PKCS5Padding`）。`key` 的 UTF-8 字节数必须为 16 / 24 / 32
///   （AES-128/192/256）。`iv` 仅在 CBC 提供且 UTF-8 字节数必须为 16；
///   ECB 不接受 IV。成功时返回新的加解密对象，方法为：
///   - `encrypt(text)`：UTF-8 加密后返回标准 Base64（带 `=` 填充）；
///   - `decrypt(text)`：输入按标准/URL-safe、带/不带填充的 Base64 解码后
///     解密，按 UTF-8 宽松解码为字符串（非法字节替换为 U+FFFD）；
///   - `encryptBase64(text)` / `decryptBase64(text)`：与 `encrypt` /
///     `decrypt` 完全等价（别名）；
///   - `encryptHex(text)`：输出小写十六进制密文；
///   - `decryptHex(text)`：输入十六进制密文，返回 UTF-8 明文。
///   不支持的 `transformation`（如 `DES` / `DESede` / `SM4`）或多余实参
///   上报 `E_CAPABILITY_UNSUPPORTED` 并返回 null。
/// - `createAsymmetricCrypto(...)` / `createSign(...)`：成员已注入但 RSA /
///   国密能力未接入（无新依赖与平台能力位），调用固定上报
///   `E_CAPABILITY_UNSUPPORTED` 并返回 null。
/// - 实参缺失或类型非法上报 `E_JS_EXCEPTION` 并返回 null；输入/输出超限
///   上报 `E_RESOURCE_LIMIT` 并原子拒绝。
/// - `onError` 只收到 `(错误码, 成员名)`，成员名为 `createSymmetricCrypto` /
///   `createAsymmetricCrypto` / `createSign`，不含参数原文与任何输入片段。
library;

import 'dart:convert';

import '../contracts/rule_engine.dart';
import 'js_sync_java_bridge.dart';

const Object _unset = Object();

/// 构造 `java` 加解密对象桥。
///
/// - [onError] 接收脱敏诊断：`(错误码, 成员名)`。
/// - [maxInputLength] 单次调用的输入字符数上限（默认 65536）。
/// - [maxOutputLength] 单次调用的输出字符数/字节数上限（默认 262144）。
Map<String, dynamic> buildJsCryptoBridge({
  required void Function(String code, String member) onError,
  int maxInputLength = 65536,
  int maxOutputLength = 262144,
}) {
  dynamic createSymmetricCryptoMember([
    dynamic transformation = _unset,
    dynamic key = _unset,
    dynamic iv = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasTrailingArgs(_unset, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'createSymmetricCrypto');
      return null;
    }
    final transformationText = _stringArg(transformation);
    final keyText = _stringArg(key);
    if (transformationText == null || keyText == null) {
      onError(RuleDiagnosticCode.jsException, 'createSymmetricCrypto');
      return null;
    }
    if (transformationText.length > maxInputLength ||
        keyText.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'createSymmetricCrypto');
      return null;
    }
    String? ivText;
    if (!identical(iv, _unset)) {
      final parsedIv = _stringArg(iv);
      if (parsedIv == null) {
        onError(RuleDiagnosticCode.jsException, 'createSymmetricCrypto');
        return null;
      }
      if (parsedIv.length > maxInputLength) {
        onError(RuleDiagnosticCode.resourceLimit, 'createSymmetricCrypto');
        return null;
      }
      ivText = parsedIv;
    }
    final spec = _parseAesTransformation(transformationText);
    if (spec == null) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'createSymmetricCrypto');
      return null;
    }
    final keyBytes = utf8.encode(keyText);
    if (keyBytes.length != 16 && keyBytes.length != 24 && keyBytes.length != 32) {
      onError(RuleDiagnosticCode.jsException, 'createSymmetricCrypto');
      return null;
    }
    List<int>? ivBytes;
    if (spec.cbc) {
      if (ivText == null) {
        onError(RuleDiagnosticCode.jsException, 'createSymmetricCrypto');
        return null;
      }
      ivBytes = utf8.encode(ivText);
      if (ivBytes.length != 16) {
        onError(RuleDiagnosticCode.jsException, 'createSymmetricCrypto');
        return null;
      }
    } else if (ivText != null) {
      // ECB 不接受 IV。
      onError(RuleDiagnosticCode.jsException, 'createSymmetricCrypto');
      return null;
    }
    return _buildSymmetricObject(
      keyBytes: keyBytes,
      ivBytes: ivBytes,
      spec: spec,
      onError: onError,
      maxInputLength: maxInputLength,
      maxOutputLength: maxOutputLength,
    );
  }

  dynamic createAsymmetricCryptoMember([
    dynamic a = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    onError(
      RuleDiagnosticCode.capabilityUnsupported,
      'createAsymmetricCrypto',
    );
    return null;
  }

  dynamic createSignMember([
    dynamic a = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    onError(RuleDiagnosticCode.capabilityUnsupported, 'createSign');
    return null;
  }

  return <String, dynamic>{
    'createSymmetricCrypto': createSymmetricCryptoMember,
    'createAsymmetricCrypto': createAsymmetricCryptoMember,
    'createSign': createSignMember,
  };
}

/// 构造对称加解密对象（只暴露 6 个本地加解密方法）。
Map<String, dynamic> _buildSymmetricObject({
  required List<int> keyBytes,
  required List<int>? ivBytes,
  required ({bool cbc, bool padding}) spec,
  required void Function(String code, String member) onError,
  required int maxInputLength,
  required int maxOutputLength,
}) {
  const member = 'createSymmetricCrypto';

  dynamic encryptMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) => _symmetricEncrypt(
    input: input,
    extra: _hasExtraArgs(b, c, d, e, f, g, h),
    keyBytes: keyBytes,
    ivBytes: ivBytes,
    spec: spec,
    hex: false,
    onError: onError,
    maxInputLength: maxInputLength,
    maxOutputLength: maxOutputLength,
    member: member,
  );

  dynamic decryptMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) => _symmetricDecrypt(
    input: input,
    extra: _hasExtraArgs(b, c, d, e, f, g, h),
    keyBytes: keyBytes,
    ivBytes: ivBytes,
    spec: spec,
    hex: false,
    onError: onError,
    maxInputLength: maxInputLength,
    maxOutputLength: maxOutputLength,
    member: member,
  );

  dynamic encryptHexMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) => _symmetricEncrypt(
    input: input,
    extra: _hasExtraArgs(b, c, d, e, f, g, h),
    keyBytes: keyBytes,
    ivBytes: ivBytes,
    spec: spec,
    hex: true,
    onError: onError,
    maxInputLength: maxInputLength,
    maxOutputLength: maxOutputLength,
    member: member,
  );

  dynamic decryptHexMember([
    dynamic input = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) => _symmetricDecrypt(
    input: input,
    extra: _hasExtraArgs(b, c, d, e, f, g, h),
    keyBytes: keyBytes,
    ivBytes: ivBytes,
    spec: spec,
    hex: true,
    onError: onError,
    maxInputLength: maxInputLength,
    maxOutputLength: maxOutputLength,
    member: member,
  );

  return Map<String, dynamic>.unmodifiable(<String, dynamic>{
    'encrypt': encryptMember,
    'decrypt': decryptMember,
    'encryptBase64': encryptMember,
    'decryptBase64': decryptMember,
    'encryptHex': encryptHexMember,
    'decryptHex': decryptHexMember,
  });
}

dynamic _symmetricEncrypt({
  required dynamic input,
  required bool extra,
  required List<int> keyBytes,
  required List<int>? ivBytes,
  required ({bool cbc, bool padding}) spec,
  required bool hex,
  required void Function(String code, String member) onError,
  required int maxInputLength,
  required int maxOutputLength,
  required String member,
}) {
  if (extra) {
    onError(RuleDiagnosticCode.capabilityUnsupported, member);
    return null;
  }
  final text = _stringArg(input);
  if (text == null) {
    onError(RuleDiagnosticCode.jsException, member);
    return null;
  }
  if (text.length > maxInputLength) {
    onError(RuleDiagnosticCode.resourceLimit, member);
    return null;
  }
  final cipher = aesTransformBytes(
    utf8.encode(text),
    keyBytes,
    encrypt: true,
    cbc: spec.cbc,
    pkcs7: spec.padding,
    ivBytes: ivBytes,
  );
  if (cipher == null) {
    onError(RuleDiagnosticCode.jsException, member);
    return null;
  }
  final output = hex ? _bytesToHex(cipher) : base64Encode(cipher);
  if (output.length > maxOutputLength) {
    onError(RuleDiagnosticCode.resourceLimit, member);
    return null;
  }
  return output;
}

dynamic _symmetricDecrypt({
  required dynamic input,
  required bool extra,
  required List<int> keyBytes,
  required List<int>? ivBytes,
  required ({bool cbc, bool padding}) spec,
  required bool hex,
  required void Function(String code, String member) onError,
  required int maxInputLength,
  required int maxOutputLength,
  required String member,
}) {
  if (extra) {
    onError(RuleDiagnosticCode.capabilityUnsupported, member);
    return null;
  }
  final text = _stringArg(input);
  if (text == null) {
    onError(RuleDiagnosticCode.jsException, member);
    return null;
  }
  if (text.length > maxInputLength) {
    onError(RuleDiagnosticCode.resourceLimit, member);
    return null;
  }
  final cipher = hex ? _decodeHexBytes(text) : _decodeBase64Bytes(text);
  if (cipher == null) {
    onError(RuleDiagnosticCode.jsException, member);
    return null;
  }
  final plain = aesTransformBytes(
    cipher,
    keyBytes,
    encrypt: false,
    cbc: spec.cbc,
    pkcs7: spec.padding,
    ivBytes: ivBytes,
  );
  if (plain == null) {
    onError(RuleDiagnosticCode.jsException, member);
    return null;
  }
  final decoded = utf8.decode(plain, allowMalformed: true);
  if (decoded.length > maxOutputLength) {
    onError(RuleDiagnosticCode.resourceLimit, member);
    return null;
  }
  return decoded;
}

/// 解析 AES transformation：返回 `(cbc, padding)`；不支持的形式返回 null。
({bool cbc, bool padding})? _parseAesTransformation(String raw) {
  final parts = raw
      .trim()
      .split('/')
      .map((part) => part.trim().toUpperCase())
      .toList(growable: false);
  if (parts.isEmpty || parts.first != 'AES') return null;
  if (parts.length > 3) return null;
  final mode = parts.length >= 2 && parts[1].isNotEmpty ? parts[1] : 'ECB';
  final padding = parts.length >= 3 && parts[2].isNotEmpty
      ? parts[2]
      : 'PKCS5PADDING';
  final bool cbc;
  switch (mode) {
    case 'ECB':
      cbc = false;
      break;
    case 'CBC':
      cbc = true;
      break;
    default:
      return null;
  }
  final bool pad;
  switch (padding) {
    case 'PKCS5PADDING':
    case 'PKCS7PADDING':
      pad = true;
      break;
    case 'NOPADDING':
      pad = false;
      break;
    default:
      return null;
  }
  return (cbc: cbc, padding: pad);
}

String? _stringArg(dynamic value) => value is String ? value : null;

bool _hasExtraArgs(
  dynamic b,
  dynamic c,
  dynamic d,
  dynamic e,
  dynamic f,
  dynamic g,
  dynamic h,
) =>
    !identical(b, _unset) || _hasTrailingArgs(c, d, e, f, g, h);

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

String _bytesToHex(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write((byte & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// 十六进制文本宽松解码：忽略非十六进制字符与可选 `0x` 前缀；奇数长度按
/// 畸形返回 null。
List<int>? _decodeHexBytes(String input) {
  var text = input.trim();
  if (text.length >= 2 &&
      text.codeUnitAt(0) == 0x30 &&
      (text.codeUnitAt(1) == 0x78 || text.codeUnitAt(1) == 0x58)) {
    text = text.substring(2);
  }
  final digits = <int>[];
  for (var i = 0; i < text.length; i++) {
    final code = text.codeUnitAt(i);
    final int value;
    if (code >= 0x30 && code <= 0x39) {
      value = code - 0x30;
    } else if (code >= 0x41 && code <= 0x46) {
      value = code - 0x41 + 10;
    } else if (code >= 0x61 && code <= 0x66) {
      value = code - 0x61 + 10;
    } else {
      continue;
    }
    digits.add(value);
  }
  if (digits.length.isOdd) return null;
  final bytes = <int>[];
  for (var i = 0; i < digits.length; i += 2) {
    bytes.add((digits[i] << 4) | digits[i + 1]);
  }
  return bytes;
}

/// Base64 文本宽松解码：接受标准/URL-safe 字母表、忽略非字母表字符（含
/// `=` 与空白），有效长度 mod 4 == 1 视为畸形返回 null。
List<int>? _decodeBase64Bytes(String input) {
  final buffer = StringBuffer();
  for (final unit in input.codeUnits) {
    if ((unit >= 0x41 && unit <= 0x5A) ||
        (unit >= 0x61 && unit <= 0x7A) ||
        (unit >= 0x30 && unit <= 0x39)) {
      buffer.writeCharCode(unit);
    } else if (unit == 0x2B || unit == 0x2F) {
      buffer.writeCharCode(unit);
    } else if (unit == 0x2D) {
      buffer.writeCharCode(0x2B);
    } else if (unit == 0x5F) {
      buffer.writeCharCode(0x2F);
    }
  }
  final normalized = buffer.toString();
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
