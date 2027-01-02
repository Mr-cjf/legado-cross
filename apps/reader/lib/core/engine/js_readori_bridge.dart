/// Readori 隐式全局变量与 `java` 宿主扩展成员桥（P2）。
///
/// 契约（当前实现策略，非上游源码复制；与 Readori / Legado 同名成员的差异
/// 在此记录）：
/// - [buildReadoriImplicitGlobals] 只从本次求值的 [RuleContext]（以及调用方
///   传入的 Cookie 文本）做纯投影：不读磁盘、不发网络请求、不持有任何存储。
///   取不到的字段一律空串（`variables` / `headers` 为空对象），不伪造、不补
///   默认值，也不 trim 真实空串以外的内容：
///   - `input` / `previousResult`：规则上一步结果（`RuleContext.src`，缺失空串）；
///   - `url`：当前规则页面地址（`RuleContext.baseUrl`）；
///   - `sourceUrl`：书源真实地址（`RuleContext.sourceUrl`，缺失回退内部
///     `sourceKey`）；
///   - `variables`：规则变量只读快照（字符串原样、数字 / 布尔 `toString()`、
///     其余 JSON 编码，无法编码时为空串；空键忽略）；
///   - `cookieHeader` / `cookieString`：调用方传入的 Cookie 请求头文本（无
///     Cookie 时为空串，当前两者同源同值）；
///   - `bookName` / `bookAuthor`：`RuleContext.book` 投影的 `name` / `author`；
///   - `chapterUrl` / `chapterTitle`：`RuleContext.chapter` 投影的 `url` /
///     `title`；`chapterUrl` 按 `book` / `chapter` / `chapters` 同一口径剥离
///     URL authority 段的 userinfo 凭据；`chapterTitle` 缺失时回退全局 `title`；
///   - `headers`：书源公开请求头快照（`RuleContext.sourceHeaders`，敏感头按
///     既有口径已过滤；不把 Cookie / Authorization 等凭据头复制进该对象）。
/// - [buildJsSpeakGlobals]：`speakText` / `speakVoice` / `speakSpeed` 三个朗读
///   全局的默认值（空串 / 空串 / 1）。当前**未接入 TTS 宿主**，三者只是每次
///   求值重新注入的普通全局变量：脚本写值只作用于本次求值的 JS 全局，不产生
///   朗读、不跨求值保留、不上报诊断。
/// - [JsHostExtBridge] 提供 `java.getUserAgent()` / `java.deviceID()` /
///   `java.copyText(text)` / `java.startBrowserDp(url[, title])`：
///   - `getUserAgent()`：零参，返回本次求值的 UA 文本（书源公开头 `User-Agent`，
///     缺失回落默认 UA 常量，与验证窗口同口径 [pickAwaitUserAgent]），不联网、
///     不伪造客户端提示头；多余实参按 `E_CAPABILITY_UNSUPPORTED` 上报；
///   - `deviceID()`：零参，返回调用方注入的设备标识文本；未注入时为空串（本
///     仓库当前没有设备标识平台通道，不伪造设备号）；多余实参按
///     `E_CAPABILITY_UNSUPPORTED` 上报；
///   - `copyText(text)`：只有显式注入 [onCopyText] 回调时才执行复制，否则按
///     `E_CAPABILITY_UNSUPPORTED` 拒绝并返回 null；实参须为单个 String 且不超
///     [maxJsCopyTextLength] 字符（非 String 按 `E_JS_EXCEPTION`，超长按
///     `E_RESOURCE_LIMIT`），缺少实参或多余实参按未确认重载 `E_CAPABILITY_UNSUPPORTED`；
///   - `startBrowserDp(url[, title])`：只有显式注入 [onStartBrowserDp] 回调时
///     才打开，否则按 `E_CAPABILITY_UNSUPPORTED` 拒绝并返回 null；`url` 须为
///     无 userinfo 的 http(s) 绝对地址（非 String / 非法地址按 `E_JS_EXCEPTION`），
///     可选 `title` 为 String 且不超 [maxJsStartBrowserTitleLength] 字符（超长
///     按 `E_RESOURCE_LIMIT`），多余实参按 `E_CAPABILITY_UNSUPPORTED`；
///   - 诊断只上报 `(错误码, 固定成员名)`，不回显 URL / 文本 / 标题 / 设备号；
///     回调异常被吞掉，不改变脚本求值结果。
library;

import 'dart:convert';

import '../contracts/rule_engine.dart';
import '../parser/browser_await_target.dart' show pickAwaitUserAgent;
import 'js_reading_context.dart' show stripJsUrlCredentials;

/// 未传入实参的哨兵（与显式传入的 null / undefined 区分）。
const Object _unset = Object();

/// `java.copyText` 单次复制文本上限（字符）。
const int maxJsCopyTextLength = 4096;

/// `java.startBrowserDp` 标题上限（字符）。
const int maxJsStartBrowserTitleLength = 256;

/// 取投影 map 的字符串字段；缺失或非字符串时为空串。
String _mapText(Map<String, dynamic>? source, String key) {
  final value = source == null ? null : source[key];
  return value is String ? value : '';
}

/// 规则变量值的 JS 文本化口径（字符串原样；数字 / 布尔 `toString()`；
/// 其余 JSON 编码，无法编码时为空串）。
String _implicitText(Object? value) {
  if (value == null) return '';
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  try {
    return jsonEncode(value);
  } catch (_) {
    return '';
  }
}

/// 构造 Readori 隐式全局变量快照（纯投影，不含 IO）。
///
/// - [context]：本次求值的规则上下文；缺失字段分别投影为空串 / 空对象。
/// - [cookieText]：调用方从 Cookie 存储（或请求头）读取的 Cookie 文本；
///   无 Cookie 时传空串。本模块不访问 Cookie 存储。
Map<String, Object?> buildReadoriImplicitGlobals({
  required RuleContext context,
  String cookieText = '',
}) {
  final cookie = cookieText.trim();
  final variables = <String, Object?>{};
  context.variables.forEach((key, value) {
    if (key.trim().isEmpty) return;
    variables[key] = _implicitText(value);
  });
  final chapterTitle = _mapText(context.chapter, 'title');
  final src = context.src ?? '';
  return <String, Object?>{
    'input': src,
    'previousResult': src,
    'url': context.baseUrl,
    'sourceUrl': context.sourceUrl ?? context.sourceKey ?? '',
    'variables': variables,
    'headers': <String, String>{...context.sourceHeaders},
    'cookieHeader': cookie,
    'cookieString': cookie,
    'bookName': _mapText(context.book, 'name'),
    'bookAuthor': _mapText(context.book, 'author'),
    'chapterUrl': stripJsUrlCredentials(_mapText(context.chapter, 'url')),
    'chapterTitle': chapterTitle.isNotEmpty
        ? chapterTitle
        : (context.title ?? ''),
  };
}

/// 构造朗读相关全局 `speakText` / `speakVoice` / `speakSpeed` 的默认值。
///
/// 当前未接入 TTS 宿主：只在每次求值重新注入默认值，脚本写值只影响本次求值
/// 的 JS 全局，不产生朗读、不跨求值保留。
Map<String, Object?> buildJsSpeakGlobals() => <String, Object?>{
  'speakText': '',
  'speakVoice': '',
  'speakSpeed': 1,
};

/// `java` 宿主扩展成员桥：`getUserAgent` / `deviceID` / `copyText` /
/// `startBrowserDp`。
///
/// 全部成员为同步闭包；`copyText` 与 `startBrowserDp` 默认关闭（未注入回调
/// 时按 `E_CAPABILITY_UNSUPPORTED` 拒绝，不降级为 no-op），只有调用方显式注入
/// 回调时才真正执行。
class JsHostExtBridge {
  const JsHostExtBridge({
    Map<String, String>? headers,
    String? userAgent,
    this.deviceId = '',
    this.onCopyText,
    this.onStartBrowserDp,
  }) :
       // ignore: prefer_initializing_formals
       _userAgent = userAgent,
       // ignore: prefer_initializing_formals
       _headers = headers;

  static const String memberGetUserAgent = 'getUserAgent';
  static const String memberDeviceID = 'deviceID';
  static const String memberCopyText = 'copyText';
  static const String memberStartBrowserDp = 'startBrowserDp';

  /// 书源公开请求头快照（UA 选取回退用；不做 IO）。
  final Map<String, String>? _headers;

  /// 显式注入的 UA 文本；为 null 时按 [_headers] 与默认 UA 常量推导。
  final String? _userAgent;

  /// 设备标识文本；未注入时为空串（不伪造设备号）。
  final String deviceId;

  /// `java.copyText` 的剪贴板写入回调；未注入时该成员默认关闭。
  final void Function(String text)? onCopyText;

  /// `java.startBrowserDp` 的外部浏览器打开回调；未注入时该成员默认关闭。
  final void Function(String url, String? title)? onStartBrowserDp;

  /// 本次求值的 UA 文本：显式注入优先，其次书源公开头 `User-Agent`，
  /// 缺失回退默认 UA 常量（与验证窗口 [pickAwaitUserAgent] 同口径）。
  String get userAgent {
    final injected = _userAgent;
    if (injected != null && injected.trim().isNotEmpty) return injected.trim();
    return pickAwaitUserAgent(_headers ?? const <String, String>{});
  }

  /// 构造 `java` 对象上的四个成员；[onError] 只收到 `(错误码, 成员名)`。
  Map<String, dynamic> buildMembers({
    required void Function(String code, String member) onError,
  }) {
    dynamic zeroArg(String member, String value) {
      return ([dynamic a = _unset, dynamic b = _unset, dynamic c = _unset]) {
        if (!identical(a, _unset) ||
            !identical(b, _unset) ||
            !identical(c, _unset)) {
          onError(RuleDiagnosticCode.capabilityUnsupported, member);
          return null;
        }
        return value;
      };
    }

    dynamic copyTextMember([
      dynamic text = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
    ]) {
      const member = memberCopyText;
      if (identical(text, _unset)) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      }
      if (!identical(b, _unset) ||
          !identical(c, _unset) ||
          !identical(d, _unset)) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      }
      final copy = onCopyText;
      if (copy == null) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      }
      if (text is! String) {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      if (text.length > maxJsCopyTextLength) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      try {
        copy(text);
      } catch (_) {
        // 回调异常不改变脚本求值结果。
      }
      return null;
    }

    dynamic startBrowserDpMember([
      dynamic rawUrl = _unset,
      dynamic rawTitle = _unset,
      dynamic c = _unset,
    ]) {
      const member = memberStartBrowserDp;
      if (identical(rawUrl, _unset)) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      }
      if (!identical(c, _unset)) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      }
      final open = onStartBrowserDp;
      if (open == null) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      }
      if (rawUrl is! String || !_isUsableHttpUrl(rawUrl.trim())) {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      String? title;
      if (!identical(rawTitle, _unset) && rawTitle != null) {
        if (rawTitle is! String) {
          onError(RuleDiagnosticCode.jsException, member);
          return null;
        }
        if (rawTitle.length > maxJsStartBrowserTitleLength) {
          onError(RuleDiagnosticCode.resourceLimit, member);
          return null;
        }
        title = rawTitle;
      }
      try {
        open(rawUrl.trim(), title);
      } catch (_) {
        // 回调异常不改变脚本求值结果。
      }
      return null;
    }

    return <String, dynamic>{
      memberGetUserAgent: zeroArg(memberGetUserAgent, userAgent),
      memberDeviceID: zeroArg(memberDeviceID, deviceId),
      memberCopyText: copyTextMember,
      memberStartBrowserDp: startBrowserDpMember,
    };
  }

  /// 是否为无 userinfo 的 http(s) 绝对地址（端口有效、host 非空）。
  static bool _isUsableHttpUrl(String raw) {
    if (raw.isEmpty) return false;
    final uri = Uri.tryParse(raw);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;
    return true;
  }
}
