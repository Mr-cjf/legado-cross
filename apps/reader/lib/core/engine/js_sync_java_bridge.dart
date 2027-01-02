/// JS 宿主 `java.*` 同步桥。
///
/// 契约（当前实现策略，非上游源码复制；与 Java/JS 同名函数的差异在此记录）：
/// - 由 [buildJsSyncJavaBridge] 返回 `Map<String, dynamic>`，供 JS 宿主注入为
///   `java` 对象；全部成员都是同步闭包，不发起任何 IO/网络，不暴露任意
///   原生 Java 类、文件访问或网络访问。
/// - 参数个数固定为下列契约形式：`base64Encode(str)`、`base64Decode(str)`、
///   `encodeURI(str)`、`md5Encode(str)`、`base64DecodeToByteArray(str)`、
///   `timeFormat(time)` 仅支持**一个实参**；`toURL(url[, baseUrl])` 可选
///   第二参；`digestHex(algorithm, input)` 需两个实参；`randomUUID()` 零参；
///   `aesBase64DecodeToString(base64, key[, transformationOrIv[, iv]])`
///   二至四参（详见下方各成员说明）。其他参数个数属于未确认重载，明确拒绝
///   并上报 `E_CAPABILITY_UNSUPPORTED`，不猜测语义。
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
/// - `hexDecodeToString(hex)`：单参 String，按十六进制把文本解码为字节，再按
///   UTF-8 宽松解码为字符串（非法字节替换为 U+FFFD，不抛异常）。接受大小写
///   十六进制数字，忽略空白与任何非十六进制字符；忽略可选的 `0x` / `0X`
///   前缀（去掉首尾空白后判断）。有效十六进制字符数为奇数视为畸形，上报
///   `E_JS_EXCEPTION` 并返回 null；空串/无有效十六进制字符返回空字符串。
///   多余实参上报 `E_CAPABILITY_UNSUPPORTED`；实参缺失或非 String 上报
///   `E_JS_EXCEPTION`；输入/输出超限上报 `E_RESOURCE_LIMIT`。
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
/// - `digestHex(algorithm, input)`：两参 String，按 UTF-8 编码 `input` 后计算
///   摘要，返回小写十六进制字符串。`algorithm` 忽略大小写与 `-`/`_`
///   分隔符，支持 `md5`、`sha`/`sha1`、`sha224`、`sha256`、`sha384`、
///   `sha512`；其他算法或多余实参上报 `E_CAPABILITY_UNSUPPORTED`。实参缺失
///   或类型非法上报 `E_JS_EXCEPTION`，输入/输出超限上报 `E_RESOURCE_LIMIT`。
/// - `randomUUID()`：零参，返回小写 RFC 4122 UUID v4（版本位 `4`、变体位
///   `8`–`b`）字符串（36 字符）。传入任何实参上报
///   `E_CAPABILITY_UNSUPPORTED`；平台不提供安全随机源时上报
///   `E_JS_EXCEPTION` 并返回 null。
/// - `aesBase64DecodeToString(base64, key[, transformationOrIv[, iv]])`：
///   二至四参 String。`base64` 输入规范化与解码规则与 `base64Decode` 相同，
///   解密后按 UTF-8 宽松解码为字符串（非法字节替换为 U+FFFD）。`key` 的
///   UTF-8 字节数必须为 16 / 24 / 32（AES-128/192/256）。第三参为含 `/` 的
///   transformation 时（`AES/ECB/PKCS5Padding`、`AES/CBC/PKCS5Padding`、
///   `AES/ECB/NoPadding`、`AES/CBC/NoPadding`，`PKCS7Padding` 视为
///   `PKCS5Padding`），第四参为 CBC 的 IV；第三参不含 `/` 时按 IV 处理
///   （等价 `AES/CBC/PKCS5Padding` + 该 IV），此时不接受第四参。省略第三参
///   默认 `AES/ECB/PKCS5Padding`。ECB 不接受 IV；CBC 缺少 IV、IV 非 16 字节、
///   key 长度非法、密文为空或非 16 字节整块、Base64 畸形、PKCS#7 填充非法
///   均上报 `E_JS_EXCEPTION` 并返回 null；不支持的 transformation 或多余
///   实参上报 `E_CAPABILITY_UNSUPPORTED`；输入/输出超限上报
///   `E_RESOURCE_LIMIT`。**该成员只做本地 AES 解密**，不联网、不访问文件
///   或密钥库。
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
/// - `t2s(str)` / `s2t(str)`：单参，基于 OpenCC 全量数据（`TSCharacters` +
///   `TSPhrases` / `STCharacters` + `STPhrases`，每行取首个候选值）做
///   繁体→简体 / 简体→繁体转换：最长短语优先，未命中回退字符级映射，仍未
///   命中保留原字符（英文、数字、标点原样）。String 原样，其他非 null 值按
///   `toString()` 转换（贴近 Rhino 对 Java `String` 实参的宽松转换）；null /
///   undefined（缺参）上报 `E_JS_EXCEPTION`。多余实参上报
///   `E_CAPABILITY_UNSUPPORTED`；输入/输出长度超限上报 `E_RESOURCE_LIMIT`。
///   词典在首次调用时懒解压一次并进程内缓存，纯计算、不访问文件与网络。
/// - 长度上限：输入字符数超过 [maxInputLength] 或输出字符数超过
///   [maxOutputLength] 时**原子拒绝**，上报 `E_RESOURCE_LIMIT` 并返回 null，
///   不做截断（`base64DecodeToByteArray` 的输出上限按字节数计；数字时间戳
///   不适用输入字符数上限；`toURL` 的 `url` 与 `baseUrl` 分别计入输入上限，
///   输出上限按快照全部字符串字段字符数之和计）。
/// - 不提供 `toast`/`longToast`/`getString`/`getElement(s)` 等语义未确认、
///   需 UI 通道、规则上下文或任意宿主对象的成员；`toURL` 仅做上述纯计算
///   解析，不发起任何网络请求、不访问文件系统、不创建原生 Java 对象。
/// - `md5Encode16(str)`：单参 String，返回 32 位 MD5 的中间 16 位（小写
///   十六进制，等价 `md5Encode` 输出的第 8–23 位）；其他类型上报
///   `E_JS_EXCEPTION`。
/// - `digestBase64Str(algorithm, input)`：与 `digestHex` 相同的算法白名单、
///   参数个数与超限校验，输出改为摘要字节的标准 Base64（带 `=` 填充）。
/// - `HMacHex(algorithm, input, key)` / `HMacBase64(algorithm, input, key)`：
///   三参 String，算法白名单同 `digestHex`，输出分别为小写十六进制与标准
///   Base64 的 HMAC。算法名位置允许前置或后置：按「首个能被识别的算法名」
///   定位 `algorithm`，其余两个实参按出现顺序依次作为 `input`、`key`；
///   三个实参均无法识别为算法名上报 `E_CAPABILITY_UNSUPPORTED`。
/// - `timeFormatUTC(time)`：参数口径与上限同 `timeFormat`，按 **UTC**
///   输出 `yyyy-MM-dd HH:mm:ss`。
/// - `toNumChapter(str)`：单参 String，从「第 N 章 / 中文数字」取首个数字
///   （阿拉伯数字连串或中文数字串，支持 `十百千万` 组合与全角数字），返回
///   整数；无法识别返回 0。输入超限上报 `E_RESOURCE_LIMIT`。
/// - `htmlFormat(html[, redirectUrl])`：单参时等价 `HtmlFormatter.format`
///   （删除标签、还原实体）；提供 `redirectUrl`（合法绝对 HTTP(S) 地址）时
///   等价 `formatKeepImg`，并把保留的 `<img src>` 相对地址按该地址解析为
///   绝对 URL（解析失败原样保留）。多余实参上报
///   `E_CAPABILITY_UNSUPPORTED`。
/// - `getWebViewUA()`：零参，按 `pickAwaitUserAgent` 口径返回书源请求头的
///   `User-Agent`（缺失/空白回落内置默认 UA）。
/// - `androidId()` / `getVerificationCode()`：成员已注入但平台能力通道未
///   接入，调用固定上报 `E_CAPABILITY_UNSUPPORTED` 并返回 null，不读取任何
///   设备标识或弹出验证码界面。
/// - `onError` 只收到 `(错误码, 成员名)`，不含参数原文与任何输入片段。
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;

import '../contracts/rule_engine.dart';
import '../parser/browser_await_target.dart';
import '../parser/html_formatter.dart';
import 'opencc_converter.dart';

const Object _unset = Object();

const String _uriUnescaped =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()";
const String _uriReserved = r';/?:@&=+$,#';

/// 构造 `java` 同步桥（`base64Encode` / `base64Decode` / `hexDecodeToString` /
/// `encodeURI` / `md5Encode` / `base64DecodeToByteArray` / `timeFormat` /
/// `toURL` / `digestHex` / `randomUUID` / `aesBase64DecodeToString` / `t2s` /
/// `s2t` / `md5Encode16` / `digestBase64Str` / `HMacHex` / `HMacBase64` /
/// `timeFormatUTC` / `toNumChapter` / `htmlFormat` / `getWebViewUA` /
/// `androidId` / `getVerificationCode`）。
///
/// - [onError] 接收脱敏诊断：`(错误码, 成员名)`，成员名为
///   `base64Encode` / `base64Decode` / `hexDecodeToString` / `encodeURI` /
///   `md5Encode` / `base64DecodeToByteArray` / `timeFormat` / `toURL` /
///   `digestHex` / `randomUUID` / `aesBase64DecodeToString` / `t2s` /
///   `s2t` / `md5Encode16` / `digestBase64Str` / `HMacHex` / `HMacBase64` /
///   `timeFormatUTC` / `toNumChapter` / `htmlFormat` / `getWebViewUA` /
///   `androidId` / `getVerificationCode`。
/// - [maxInputLength] 单次调用的输入字符数上限（默认 65536）。
/// - [maxOutputLength] 单次调用的输出字符数（`base64DecodeToByteArray` 为
///   字节数）上限（默认 262144）。
/// - [userAgentHeaders] 书源请求头快照，仅用于 `getWebViewUA` 的 UA 选取
///   （默认空表即回落内置默认 UA）。
Map<String, dynamic> buildJsSyncJavaBridge({
  required void Function(String code, String member) onError,
  int maxInputLength = 65536,
  int maxOutputLength = 262144,
  Map<String, String> userAgentHeaders = const <String, String>{},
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

  dynamic hexDecodeToStringMember([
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
      onError(RuleDiagnosticCode.capabilityUnsupported, 'hexDecodeToString');
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'hexDecodeToString');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'hexDecodeToString');
      return null;
    }
    final bytes = _decodeHexBytes(text);
    if (bytes == null) {
      onError(RuleDiagnosticCode.jsException, 'hexDecodeToString');
      return null;
    }
    final decoded = utf8.decode(bytes, allowMalformed: true);
    if (decoded.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'hexDecodeToString');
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
    final formatted = _formatDateTime(time);
    if (formatted.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'timeFormat');
      return null;
    }
    return formatted;
  }

  dynamic digestHexMember([
    dynamic algorithm = _unset,
    dynamic input = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasTrailingArgs(c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'digestHex');
      return null;
    }
    final algorithmName = _stringArg(algorithm);
    final text = _stringArg(input);
    if (algorithmName == null || text == null) {
      onError(RuleDiagnosticCode.jsException, 'digestHex');
      return null;
    }
    if (algorithmName.length > maxInputLength ||
        text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'digestHex');
      return null;
    }
    final hash = _digestForName(algorithmName);
    if (hash == null) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'digestHex');
      return null;
    }
    final digest = hash.convert(utf8.encode(text)).toString();
    if (digest.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'digestHex');
      return null;
    }
    return digest;
  }

  dynamic randomUuidMember([
    dynamic a = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (!identical(a, _unset) ||
        _hasExtraArgs(b, c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'randomUUID');
      return null;
    }
    final uuid = _randomUuidV4();
    if (uuid == null) {
      onError(RuleDiagnosticCode.jsException, 'randomUUID');
      return null;
    }
    if (uuid.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'randomUUID');
      return null;
    }
    return uuid;
  }

  dynamic aesBase64DecodeToStringMember([
    dynamic input = _unset,
    dynamic key = _unset,
    dynamic third = _unset,
    dynamic fourth = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (!identical(e, _unset) ||
        !identical(f, _unset) ||
        !identical(g, _unset) ||
        !identical(h, _unset)) {
      onError(
        RuleDiagnosticCode.capabilityUnsupported,
        'aesBase64DecodeToString',
      );
      return null;
    }
    final text = _stringArg(input);
    final keyText = _stringArg(key);
    if (text == null || keyText == null) {
      onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
      return null;
    }
    if (text.length > maxInputLength || keyText.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'aesBase64DecodeToString');
      return null;
    }
    var transformation = 'AES/ECB/PKCS5Padding';
    String? ivText;
    if (!identical(third, _unset)) {
      final thirdText = _stringArg(third);
      if (thirdText == null) {
        onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
        return null;
      }
      if (thirdText.length > maxInputLength) {
        onError(RuleDiagnosticCode.resourceLimit, 'aesBase64DecodeToString');
        return null;
      }
      if (thirdText.contains('/')) {
        transformation = thirdText;
        if (!identical(fourth, _unset)) {
          final fourthText = _stringArg(fourth);
          if (fourthText == null) {
            onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
            return null;
          }
          if (fourthText.length > maxInputLength) {
            onError(
              RuleDiagnosticCode.resourceLimit,
              'aesBase64DecodeToString',
            );
            return null;
          }
          ivText = fourthText;
        }
      } else {
        // 不含 `/` 的第三参按 IV 处理：等价 AES/CBC/PKCS5Padding + 该 IV。
        if (!identical(fourth, _unset)) {
          onError(
            RuleDiagnosticCode.capabilityUnsupported,
            'aesBase64DecodeToString',
          );
          return null;
        }
        transformation = 'AES/CBC/PKCS5Padding';
        ivText = thirdText;
      }
    } else if (!identical(fourth, _unset)) {
      onError(
        RuleDiagnosticCode.capabilityUnsupported,
        'aesBase64DecodeToString',
      );
      return null;
    }
    final spec = _parseAesTransformation(transformation);
    if (spec == null) {
      onError(
        RuleDiagnosticCode.capabilityUnsupported,
        'aesBase64DecodeToString',
      );
      return null;
    }
    final keyBytes = utf8.encode(keyText);
    if (keyBytes.length != 16 &&
        keyBytes.length != 24 &&
        keyBytes.length != 32) {
      onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
      return null;
    }
    List<int>? ivBytes;
    if (spec.cbc) {
      if (ivText == null) {
        onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
        return null;
      }
      ivBytes = utf8.encode(ivText);
      if (ivBytes.length != 16) {
        onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
        return null;
      }
    } else if (ivText != null) {
      // ECB 不接受 IV。
      onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
      return null;
    }
    final normalized = _normalizeBase64(text);
    final cipherBytes = _decodeBase64Bytes(normalized);
    if (cipherBytes == null ||
        cipherBytes.isEmpty ||
        cipherBytes.length % 16 != 0) {
      onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
      return null;
    }
    final plain = _aesDecryptBytes(
      cipherBytes,
      keyBytes,
      ivBytes,
      pkcs7: spec.padding,
    );
    if (plain == null) {
      onError(RuleDiagnosticCode.jsException, 'aesBase64DecodeToString');
      return null;
    }
    final decoded = utf8.decode(plain, allowMalformed: true);
    if (decoded.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'aesBase64DecodeToString');
      return null;
    }
    return decoded;
  }

  dynamic t2sMember([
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
      onError(RuleDiagnosticCode.capabilityUnsupported, 't2s');
      return null;
    }
    final text = _coerceStringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 't2s');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 't2s');
      return null;
    }
    final converted = OpenccConverter.t2s(text);
    if (converted.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 't2s');
      return null;
    }
    return converted;
  }

  dynamic s2tMember([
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
      onError(RuleDiagnosticCode.capabilityUnsupported, 's2t');
      return null;
    }
    final text = _coerceStringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 's2t');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 's2t');
      return null;
    }
    final converted = OpenccConverter.s2t(text);
    if (converted.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 's2t');
      return null;
    }
    return converted;
  }

  dynamic md5Encode16Member([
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
      onError(RuleDiagnosticCode.capabilityUnsupported, 'md5Encode16');
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'md5Encode16');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'md5Encode16');
      return null;
    }
    final digest = crypto.md5.convert(utf8.encode(text)).toString();
    final middle = digest.substring(8, 24);
    if (middle.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'md5Encode16');
      return null;
    }
    return middle;
  }

  dynamic digestBase64StrMember([
    dynamic algorithm = _unset,
    dynamic input = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasTrailingArgs(c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'digestBase64Str');
      return null;
    }
    final algorithmName = _stringArg(algorithm);
    final text = _stringArg(input);
    if (algorithmName == null || text == null) {
      onError(RuleDiagnosticCode.jsException, 'digestBase64Str');
      return null;
    }
    if (algorithmName.length > maxInputLength ||
        text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'digestBase64Str');
      return null;
    }
    final hash = _digestForName(algorithmName);
    if (hash == null) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'digestBase64Str');
      return null;
    }
    final encoded = base64Encode(hash.convert(utf8.encode(text)).bytes);
    if (encoded.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'digestBase64Str');
      return null;
    }
    return encoded;
  }

  dynamic hMacHexMember([
    dynamic first = _unset,
    dynamic second = _unset,
    dynamic third = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) => _hmacMember(
    member: 'HMacHex',
    arguments: <dynamic>[first, second, third],
    hasExtra: _hasTrailingArgs(_unset, d, e, f, g, h),
    hex: true,
    onError: onError,
    maxInputLength: maxInputLength,
    maxOutputLength: maxOutputLength,
  );

  dynamic hMacBase64Member([
    dynamic first = _unset,
    dynamic second = _unset,
    dynamic third = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) => _hmacMember(
    member: 'HMacBase64',
    arguments: <dynamic>[first, second, third],
    hasExtra: _hasTrailingArgs(_unset, d, e, f, g, h),
    hex: false,
    onError: onError,
    maxInputLength: maxInputLength,
    maxOutputLength: maxOutputLength,
  );

  dynamic timeFormatUtcMember([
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
      onError(RuleDiagnosticCode.capabilityUnsupported, 'timeFormatUTC');
      return null;
    }
    if (input is String && input.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'timeFormatUTC');
      return null;
    }
    final millis = _millisArg(input);
    if (millis == null) {
      onError(RuleDiagnosticCode.jsException, 'timeFormatUTC');
      return null;
    }
    DateTime time;
    try {
      time = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
    } on Object {
      onError(RuleDiagnosticCode.jsException, 'timeFormatUTC');
      return null;
    }
    if (time.year < 0 || time.year > 9999) {
      onError(RuleDiagnosticCode.jsException, 'timeFormatUTC');
      return null;
    }
    final formatted = _formatDateTime(time);
    if (formatted.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'timeFormatUTC');
      return null;
    }
    return formatted;
  }

  dynamic toNumChapterMember([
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
      onError(RuleDiagnosticCode.capabilityUnsupported, 'toNumChapter');
      return null;
    }
    final text = _stringArg(input);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, 'toNumChapter');
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'toNumChapter');
      return null;
    }
    return _chapterNumber(text);
  }

  dynamic htmlFormatMember([
    dynamic input = _unset,
    dynamic redirect = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (_hasTrailingArgs(c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'htmlFormat');
      return null;
    }
    final html = _stringArg(input);
    if (html == null) {
      onError(RuleDiagnosticCode.jsException, 'htmlFormat');
      return null;
    }
    if (html.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'htmlFormat');
      return null;
    }
    if (identical(redirect, _unset)) {
      final formatted = HtmlFormatter.format(html);
      if (formatted.length > maxOutputLength) {
        onError(RuleDiagnosticCode.resourceLimit, 'htmlFormat');
        return null;
      }
      return formatted;
    }
    final redirectText = _stringArg(redirect);
    if (redirectText == null) {
      onError(RuleDiagnosticCode.jsException, 'htmlFormat');
      return null;
    }
    if (redirectText.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'htmlFormat');
      return null;
    }
    final parsed = _tryParseUri(redirectText);
    if (parsed == null ||
        !_isHttpUri(parsed) ||
        _containsControlChars(redirectText) ||
        _uriTextHasUserInfo(redirectText, parsed)) {
      onError(RuleDiagnosticCode.jsException, 'htmlFormat');
      return null;
    }
    final formatted = _rewriteHtmlImageLinks(
      HtmlFormatter.formatKeepImg(html),
      parsed,
    );
    if (formatted.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'htmlFormat');
      return null;
    }
    return formatted;
  }

  dynamic getWebViewUAMember([
    dynamic a = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    if (!identical(a, _unset) || _hasExtraArgs(b, c, d, e, f, g, h)) {
      onError(RuleDiagnosticCode.capabilityUnsupported, 'getWebViewUA');
      return null;
    }
    final ua = pickAwaitUserAgent(userAgentHeaders);
    if (ua.length > maxOutputLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'getWebViewUA');
      return null;
    }
    return ua;
  }

  dynamic androidIdMember([
    dynamic a = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    onError(RuleDiagnosticCode.capabilityUnsupported, 'androidId');
    return null;
  }

  dynamic getVerificationCodeMember([
    dynamic a = _unset,
    dynamic b = _unset,
    dynamic c = _unset,
    dynamic d = _unset,
    dynamic e = _unset,
    dynamic f = _unset,
    dynamic g = _unset,
    dynamic h = _unset,
  ]) {
    onError(RuleDiagnosticCode.capabilityUnsupported, 'getVerificationCode');
    return null;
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
    'hexDecodeToString': hexDecodeToStringMember,
    'encodeURI': encodeUriMember,
    'md5Encode': md5EncodeMember,
    'base64DecodeToByteArray': base64DecodeToByteArrayMember,
    'timeFormat': timeFormatMember,
    'toURL': toUrlMember,
    'digestHex': digestHexMember,
    'randomUUID': randomUuidMember,
    'aesBase64DecodeToString': aesBase64DecodeToStringMember,
    't2s': t2sMember,
    's2t': s2tMember,
    'md5Encode16': md5Encode16Member,
    'digestBase64Str': digestBase64StrMember,
    'HMacHex': hMacHexMember,
    'HMacBase64': hMacBase64Member,
    'timeFormatUTC': timeFormatUtcMember,
    'toNumChapter': toNumChapterMember,
    'htmlFormat': htmlFormatMember,
    'getWebViewUA': getWebViewUAMember,
    'androidId': androidIdMember,
    'getVerificationCode': getVerificationCodeMember,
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

/// 实参宽松转字符串（`t2s` / `s2t` 用）：String 原样，其他非 null 值按
/// `toString()`；缺参（`_unset`）与 null/undefined 返回 null 由调用方报错。
String? _coerceStringArg(dynamic value) {
  if (identical(value, _unset) || value == null) return null;
  return value is String ? value : value.toString();
}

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

/// `yyyy-MM-dd HH:mm:ss` 格式化（时区由 [time] 自身决定）。
String _formatDateTime(DateTime time) {
  String pad(int value, int width) => value.toString().padLeft(width, '0');
  return '${pad(time.year, 4)}-${pad(time.month, 2)}-${pad(time.day, 2)} '
      '${pad(time.hour, 2)}:${pad(time.minute, 2)}:${pad(time.second, 2)}';
}

/// `HMacHex` / `HMacBase64` 共用实现。
///
/// 三个实参中按「首个能被 `_digestForName` 识别的名称」定位算法，其余两个
/// 按出现顺序作为 `input` 与 `key`（支持算法名前置与后置两种常见顺序）。
/// 识别不出算法时按未支持能力上报并返回 null。
dynamic _hmacMember({
  required String member,
  required List<dynamic> arguments,
  required bool hasExtra,
  required bool hex,
  required void Function(String code, String member) onError,
  required int maxInputLength,
  required int maxOutputLength,
}) {
  if (hasExtra) {
    onError(RuleDiagnosticCode.capabilityUnsupported, member);
    return null;
  }
  final texts = <String>[];
  for (final raw in arguments) {
    final text = _stringArg(raw);
    if (text == null) {
      onError(RuleDiagnosticCode.jsException, member);
      return null;
    }
    if (text.length > maxInputLength) {
      onError(RuleDiagnosticCode.resourceLimit, member);
      return null;
    }
    texts.add(text);
  }
  var algorithmIndex = -1;
  crypto.Hash? hash;
  for (var index = 0; index < texts.length; index++) {
    final candidate = _digestForName(texts[index]);
    if (candidate != null) {
      algorithmIndex = index;
      hash = candidate;
      break;
    }
  }
  if (algorithmIndex < 0 || hash == null) {
    onError(RuleDiagnosticCode.capabilityUnsupported, member);
    return null;
  }
  final rest = <String>[
    for (var index = 0; index < texts.length; index++)
      if (index != algorithmIndex) texts[index],
  ];
  final mac = crypto.Hmac(hash, utf8.encode(rest[1]));
  final digest = mac.convert(utf8.encode(rest[0]));
  final output = hex ? digest.toString() : base64Encode(digest.bytes);
  if (output.length > maxOutputLength) {
    onError(RuleDiagnosticCode.resourceLimit, member);
    return null;
  }
  return output;
}

/// 从「第 N 章 / 中文数字」中取首个可识别数字并转成整数；识别不到返回 0。
///
/// 优先取首个阿拉伯数字连串（含全角数字），否则取首个中文数字串
/// （`零〇一二三四五六七八九十百千万` 与对应大写）。中文数字按位权
/// （十/百/千/万）累加，兼容 `一百二十三`、`十二`、`两千` 等写法。
int _chapterNumber(String text) {
  for (var i = 0; i < text.length; i++) {
    final code = text.codeUnitAt(i);
    final ascii = code >= 0x30 && code <= 0x39;
    final fullWidth = code >= 0xff10 && code <= 0xff19;
    if (!ascii && !fullWidth) continue;
    var end = i;
    final buffer = StringBuffer();
    while (end < text.length) {
      final current = text.codeUnitAt(end);
      if (current >= 0x30 && current <= 0x39) {
        buffer.writeCharCode(current);
      } else if (current >= 0xff10 && current <= 0xff19) {
        buffer.writeCharCode(current - 0xff10 + 0x30);
      } else {
        break;
      }
      end++;
    }
    final parsed = int.tryParse(buffer.toString());
    if (parsed != null) return parsed;
    i = end;
  }
  var start = -1;
  var end = -1;
  for (var i = 0; i < text.length; i++) {
    if (_chineseDigitValue(text[i]) >= 0 || _chineseUnitValue(text[i]) > 0) {
      if (start < 0) start = i;
      end = i + 1;
      continue;
    }
    if (start >= 0) break;
  }
  if (start < 0) return 0;
  return _parseChineseNumber(text.substring(start, end));
}

const Map<String, int> _chineseDigits = <String, int>{
  '零': 0,
  '〇': 0,
  '一': 1,
  '壹': 1,
  '二': 2,
  '贰': 2,
  '两': 2,
  '兩': 2,
  '三': 3,
  '叁': 3,
  '四': 4,
  '肆': 4,
  '五': 5,
  '伍': 5,
  '六': 6,
  '陆': 6,
  '七': 7,
  '柒': 7,
  '八': 8,
  '捌': 8,
  '九': 9,
  '玖': 9,
};

const Map<String, int> _chineseUnits = <String, int>{
  '十': 10,
  '拾': 10,
  '百': 100,
  '佰': 100,
  '千': 1000,
  '仟': 1000,
};

int _chineseDigitValue(String ch) => _chineseDigits[ch] ?? -1;

int _chineseUnitValue(String ch) => _chineseUnits[ch] ?? 0;

/// 解析中文数字串（不含「万」以上量级），返回整数；无法解析返回 0。
int _parseChineseNumber(String text) {
  if (text.isEmpty) return 0;
  var total = 0;
  var section = 0;
  var number = -1;
  for (final ch in text.split('')) {
    final digit = _chineseDigitValue(ch);
    if (digit >= 0) {
      number = digit;
      continue;
    }
    final unit = _chineseUnitValue(ch);
    if (unit > 0) {
      final current = number < 0 ? 1 : number;
      section += current * unit;
      number = -1;
      continue;
    }
    if (ch == '万' || ch == '萬') {
      var current = section;
      if (number >= 0) current += number;
      if (current == 0) current = 1;
      total += current * 10000;
      section = 0;
      number = -1;
    }
  }
  var result = total + section;
  if (number >= 0) result += number;
  return result;
}

final RegExp _imgSrcPattern = RegExp(
  r'''(<img\b[^>]*?\bsrc\s*=\s*)("([^"]*)"|'([^']*)'|([^\s>]+))''',
  caseSensitive: false,
);

/// 把保留的 `<img src>` 相对地址解析为绝对 URL；绝对地址与非 URL 原样保留。
String _rewriteHtmlImageLinks(String html, Uri base) {
  return html.replaceAllMapped(_imgSrcPattern, (match) {
    final prefix = match.group(1) ?? '';
    final double = match.group(3);
    final single = match.group(4);
    final bare = match.group(5);
    final value = double ?? single ?? bare ?? '';
    final trimmed = value.trim();
    if (trimmed.isEmpty) return match.group(0) ?? '';
    final parsed = _tryParseUri(trimmed);
    if (parsed == null) return match.group(0) ?? '';
    if (parsed.hasScheme || trimmed.startsWith('//')) {
      return match.group(0) ?? '';
    }
    String resolved;
    try {
      resolved = base.resolveUri(parsed).toString();
    } on Object {
      return match.group(0) ?? '';
    }
    final String render;
    if (double != null) {
      render = '"$resolved"';
    } else if (single != null) {
      render = "'$resolved'";
    } else {
      render = resolved;
    }
    return '$prefix$render';
  });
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

/// 十六进制文本 → 字节（`hexDecodeToString` 用）。
///
/// 忽略首尾空白与可选的 `0x` / `0X` 前缀，跳过任何非十六进制字符；有效
/// 十六进制字符数为奇数视为畸形，返回 null。
List<int>? _decodeHexBytes(String input) {
  var text = input.trim();
  if (text.length >= 2 &&
      text.codeUnitAt(0) == 0x30 &&
      (text.codeUnitAt(1) == 0x78 || text.codeUnitAt(1) == 0x58)) {
    text = text.substring(2);
  }
  final digits = <int>[];
  for (var i = 0; i < text.length; i++) {
    final value = _hexDigit(text.codeUnitAt(i));
    if (value >= 0) digits.add(value);
  }
  if (digits.length.isOdd) return null;
  final bytes = <int>[];
  for (var i = 0; i < digits.length; i += 2) {
    bytes.add((digits[i] << 4) | digits[i + 1]);
  }
  return bytes;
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

/// 按名称解析 `digestHex` 的摘要算法：忽略大小写与 `-`/`_` 分隔符。
///
/// 仅允许固定白名单；未知算法返回 null（由调用方上报
/// `E_CAPABILITY_UNSUPPORTED`）。
crypto.Hash? _digestForName(String raw) {
  final normalized = raw
      .trim()
      .toLowerCase()
      .replaceAll('-', '')
      .replaceAll('_', '');
  return switch (normalized) {
    'md5' => crypto.md5,
    'sha' || 'sha1' => crypto.sha1,
    'sha224' => crypto.sha224,
    'sha256' => crypto.sha256,
    'sha384' => crypto.sha384,
    'sha512' => crypto.sha512,
    _ => null,
  };
}

/// 生成小写 RFC 4122 UUID v4；平台缺少安全随机源时返回 null。
String? _randomUuidV4() {
  try {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    // 版本位固定 4，变体位固定 10xx（8–b）。
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  } on Object {
    return null;
  }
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

/// 本地 AES 解密（ECB / CBC，PKCS#7 或 NoPadding）；填充非法时返回 null。
///
/// `cipherBytes` 必须为非空且长度为 16 的倍数，`keyBytes` 必须为 16/24/32
/// 字节，`ivBytes` 仅在 CBC 时提供且为 16 字节（由调用方预先校验）。
List<int>? _aesDecryptBytes(
  List<int> cipherBytes,
  List<int> keyBytes,
  List<int>? ivBytes, {
  required bool pkcs7,
}) {
  final decryptor = _AesBlockDecryptor(keyBytes);
  final plain = <int>[];
  if (ivBytes == null) {
    for (var offset = 0; offset < cipherBytes.length; offset += 16) {
      plain.addAll(
        decryptor.decryptBlock(cipherBytes.sublist(offset, offset + 16)),
      );
    }
  } else {
    var previous = List<int>.of(ivBytes);
    for (var offset = 0; offset < cipherBytes.length; offset += 16) {
      final block = cipherBytes.sublist(offset, offset + 16);
      final decrypted = decryptor.decryptBlock(block);
      for (var index = 0; index < 16; index++) {
        plain.add(decrypted[index] ^ previous[index]);
      }
      previous = block;
    }
  }
  if (!pkcs7) return plain;
  if (plain.isEmpty) return null;
  final pad = plain.last;
  if (pad < 1 || pad > 16 || pad > plain.length) return null;
  for (var index = plain.length - pad; index < plain.length; index++) {
    if (plain[index] != pad) return null;
  }
  return plain.sublist(0, plain.length - pad);
}

/// 单块 AES 解密（FIPS-197 逆密码），支持 128/192/256 位密钥。
class _AesBlockDecryptor {
  _AesBlockDecryptor(List<int> key)
    : _roundKeys = _expandAesKey(key),
      _rounds = key.length ~/ 4 + 6;

  final List<List<int>> _roundKeys;
  final int _rounds;

  List<int> decryptBlock(List<int> block) {
    final state = List<int>.of(block);
    _addRoundKey(state, _roundKeys[_rounds]);
    for (var round = _rounds - 1; round >= 1; round--) {
      _invShiftRows(state);
      _invSubBytes(state);
      _addRoundKey(state, _roundKeys[round]);
      _invMixColumns(state);
    }
    _invShiftRows(state);
    _invSubBytes(state);
    _addRoundKey(state, _roundKeys[0]);
    return state;
  }
}

/// 本地 AES 加解密引擎（ECB / CBC，PKCS#7 或 NoPadding），供
/// `js_crypto_bridge.dart` 的 `createSymmetricCrypto` 复用同一块实现。
///
/// - [input]：加密时为明文，解密时为密文；ECB/CBC 按 16 字节分组。
/// - [keyBytes]：必须为 16 / 24 / 32 字节（AES-128/192/256）。
/// - [ivBytes]：仅 [cbc] 时允许提供且必须为 16 字节；ECB 传 IV 返回 null。
/// - 解密 PKCS#7 填充非法、NoPadding 输入非 16 字节整数倍、密钥或 IV 长度
///   非法时返回 null；不抛异常。
List<int>? aesTransformBytes(
  List<int> input,
  List<int> keyBytes, {
  required bool encrypt,
  required bool cbc,
  required bool pkcs7,
  List<int>? ivBytes,
}) {
  if (keyBytes.length != 16 &&
      keyBytes.length != 24 &&
      keyBytes.length != 32) {
    return null;
  }
  final iv = ivBytes;
  if (cbc) {
    if (iv == null || iv.length != 16) return null;
  } else if (iv != null) {
    return null;
  }
  if (encrypt) {
    var padded = input;
    if (pkcs7) {
      final pad = 16 - (input.length % 16);
      padded = <int>[
        ...input,
        ...List<int>.filled(pad, pad),
      ];
    } else if (input.isEmpty || input.length % 16 != 0) {
      return null;
    }
    final encryptor = _AesBlockEncryptor(keyBytes);
    final out = <int>[];
    if (!cbc) {
      for (var offset = 0; offset < padded.length; offset += 16) {
        out.addAll(encryptor.encryptBlock(padded.sublist(offset, offset + 16)));
      }
      return out;
    }
    var previous = List<int>.of(iv!);
    for (var offset = 0; offset < padded.length; offset += 16) {
      final block = padded.sublist(offset, offset + 16);
      final xored = <int>[
        for (var index = 0; index < 16; index++) block[index] ^ previous[index],
      ];
      final encrypted = encryptor.encryptBlock(xored);
      out.addAll(encrypted);
      previous = encrypted;
    }
    return out;
  }
  if (input.isEmpty || input.length % 16 != 0) return null;
  return _aesDecryptBytes(
    input,
    keyBytes,
    cbc ? iv : null,
    pkcs7: pkcs7,
  );
}

/// 单块 AES 加密（FIPS-197 正密码），支持 128/192/256 位密钥。
class _AesBlockEncryptor {
  _AesBlockEncryptor(List<int> key)
    : _roundKeys = _expandAesKey(key),
      _rounds = key.length ~/ 4 + 6;

  final List<List<int>> _roundKeys;
  final int _rounds;

  List<int> encryptBlock(List<int> block) {
    final state = List<int>.of(block);
    _addRoundKey(state, _roundKeys[0]);
    for (var round = 1; round < _rounds; round++) {
      _subBytes(state);
      _shiftRows(state);
      _mixColumns(state);
      _addRoundKey(state, _roundKeys[round]);
    }
    _subBytes(state);
    _shiftRows(state);
    _addRoundKey(state, _roundKeys[_rounds]);
    return state;
  }
}

void _subBytes(List<int> state) {
  for (var i = 0; i < 16; i++) {
    state[i] = _aesSbox[state[i]];
  }
}

void _shiftRows(List<int> state) {
  for (var row = 1; row < 4; row++) {
    final original = <int>[
      for (var col = 0; col < 4; col++) state[4 * col + row],
    ];
    for (var col = 0; col < 4; col++) {
      state[4 * col + row] = original[(col + row) & 3];
    }
  }
}

void _mixColumns(List<int> state) {
  for (var col = 0; col < 4; col++) {
    final base = 4 * col;
    final a0 = state[base];
    final a1 = state[base + 1];
    final a2 = state[base + 2];
    final a3 = state[base + 3];
    state[base] =
        _gfMultiply(a0, 0x02) ^
        _gfMultiply(a1, 0x03) ^
        a2 ^
        a3;
    state[base + 1] =
        a0 ^
        _gfMultiply(a1, 0x02) ^
        _gfMultiply(a2, 0x03) ^
        a3;
    state[base + 2] =
        a0 ^
        a1 ^
        _gfMultiply(a2, 0x02) ^
        _gfMultiply(a3, 0x03);
    state[base + 3] =
        _gfMultiply(a0, 0x03) ^
        a1 ^
        a2 ^
        _gfMultiply(a3, 0x02);
  }
}

/// AES S 盒（按 GF(2^8) 逆元 + 仿射变换生成，避免手写表出错）。
final List<int> _aesSbox = _buildAesSbox();

/// AES 逆 S 盒（由 S 盒反演得到）。
final List<int> _aesInverseSbox = _buildInverseAesSbox(_aesSbox);

List<int> _buildAesSbox() {
  final sbox = List<int>.filled(256, 0);
  for (var x = 0; x < 256; x++) {
    final inverse = x == 0 ? 0 : _gfPower(x, 254);
    sbox[x] =
        inverse ^
        _rotateLeft8(inverse, 1) ^
        _rotateLeft8(inverse, 2) ^
        _rotateLeft8(inverse, 3) ^
        _rotateLeft8(inverse, 4) ^
        0x63;
  }
  return sbox;
}

List<int> _buildInverseAesSbox(List<int> sbox) {
  final inverse = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    inverse[sbox[i]] = i;
  }
  return inverse;
}

/// AES 密钥扩展，返回 Nr+1 个 16 字节轮密钥。
List<List<int>> _expandAesKey(List<int> key) {
  final nk = key.length ~/ 4;
  final rounds = nk + 6;
  final totalWords = 4 * (rounds + 1);
  final words = List<List<int>>.generate(
    totalWords,
    (_) => List<int>.filled(4, 0),
  );
  for (var i = 0; i < nk; i++) {
    words[i] = <int>[
      key[4 * i],
      key[4 * i + 1],
      key[4 * i + 2],
      key[4 * i + 3],
    ];
  }
  var rcon = 0x01;
  for (var i = nk; i < totalWords; i++) {
    var temp = List<int>.of(words[i - 1]);
    if (i % nk == 0) {
      temp = <int>[temp[1], temp[2], temp[3], temp[0]];
      for (var j = 0; j < 4; j++) {
        temp[j] = _aesSbox[temp[j]];
      }
      temp[0] ^= rcon;
      rcon = _gfMultiply(rcon, 2);
    } else if (nk > 6 && i % nk == 4) {
      for (var j = 0; j < 4; j++) {
        temp[j] = _aesSbox[temp[j]];
      }
    }
    final previous = words[i - nk];
    words[i] = <int>[
      previous[0] ^ temp[0],
      previous[1] ^ temp[1],
      previous[2] ^ temp[2],
      previous[3] ^ temp[3],
    ];
  }
  final roundKeys = <List<int>>[];
  for (var round = 0; round <= rounds; round++) {
    roundKeys.add(<int>[
      ...words[4 * round],
      ...words[4 * round + 1],
      ...words[4 * round + 2],
      ...words[4 * round + 3],
    ]);
  }
  return roundKeys;
}

void _addRoundKey(List<int> state, List<int> roundKey) {
  for (var i = 0; i < 16; i++) {
    state[i] ^= roundKey[i];
  }
}

void _invSubBytes(List<int> state) {
  for (var i = 0; i < 16; i++) {
    state[i] = _aesInverseSbox[state[i]];
  }
}

void _invShiftRows(List<int> state) {
  for (var row = 1; row < 4; row++) {
    final original = <int>[
      for (var col = 0; col < 4; col++) state[4 * col + row],
    ];
    for (var col = 0; col < 4; col++) {
      state[4 * col + row] = original[(col - row) & 3];
    }
  }
}

void _invMixColumns(List<int> state) {
  for (var col = 0; col < 4; col++) {
    final base = 4 * col;
    final a0 = state[base];
    final a1 = state[base + 1];
    final a2 = state[base + 2];
    final a3 = state[base + 3];
    state[base] =
        _gfMultiply(a0, 0x0e) ^
        _gfMultiply(a1, 0x0b) ^
        _gfMultiply(a2, 0x0d) ^
        _gfMultiply(a3, 0x09);
    state[base + 1] =
        _gfMultiply(a0, 0x09) ^
        _gfMultiply(a1, 0x0e) ^
        _gfMultiply(a2, 0x0b) ^
        _gfMultiply(a3, 0x0d);
    state[base + 2] =
        _gfMultiply(a0, 0x0d) ^
        _gfMultiply(a1, 0x09) ^
        _gfMultiply(a2, 0x0e) ^
        _gfMultiply(a3, 0x0b);
    state[base + 3] =
        _gfMultiply(a0, 0x0b) ^
        _gfMultiply(a1, 0x0d) ^
        _gfMultiply(a2, 0x09) ^
        _gfMultiply(a3, 0x0e);
  }
}

/// GF(2^8) 乘法，既约多项式 x^8 + x^4 + x^3 + x + 1（0x11b）。
int _gfMultiply(int a, int b) {
  var left = a & 0xff;
  var right = b & 0xff;
  var product = 0;
  for (var i = 0; i < 8; i++) {
    if (right & 1 != 0) product ^= left;
    final highBit = left & 0x80;
    left = (left << 1) & 0xff;
    if (highBit != 0) left ^= 0x1b;
    right >>= 1;
  }
  return product;
}

int _gfPower(int base, int exponent) {
  var result = 1;
  var current = base & 0xff;
  var remaining = exponent;
  while (remaining > 0) {
    if (remaining & 1 != 0) result = _gfMultiply(result, current);
    current = _gfMultiply(current, current);
    remaining >>= 1;
  }
  return result;
}

int _rotateLeft8(int value, int shift) =>
    ((value << shift) | (value >> (8 - shift))) & 0xff;
