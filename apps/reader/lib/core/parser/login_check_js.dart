/// 书源 `loginCheckJs` 的脚本包裹与结果信封解析（纯 Dart，不执行 JS）。
///
/// Legado 的 `loginCheckJs` 把 `result` 当作响应对象使用（`result.body()` /
/// `result.url()` / `result.headers()` / `result.code()` / `result.message()` /
/// `result.isSuccessful()`），而本实现的 JS 求值器只把响应正文注入为字符串
/// 全局 `result`。本模块负责两件事：
///
/// - [buildLoginCheckJsScript]：把用户脚本改写为可回写响应的包裹形态——
///   先做 token 级改写（跳过字符串、模板、注释与正则字面量）把
///   `result.body()` / `result.url()` / `result.headers()` 改成属性访问，
///   把 `result.code()` / `result.code` 改成 `result.statusCode`，把
///   `result.message()` / `result.message` 与
///   `result.isSuccessful()` / `result.isSuccessful` 改成调用注入的辅助函数；
///   再把脚本放进 async 函数内执行，并以 JSON 信封返回脚本对响应的修改
///   （`kind` 判别）；
/// - [decodeLoginCheckJsOutcome]：解析信封；无值、非法 JSON 或未知 `kind`
///   一律返回 null，由调用方降级为原响应。
library;

import 'dart:convert';

/// `loginCheckJs` 降级为原响应时使用的固定诊断码。
///
/// 只在脚本未注入、执行失败、结果信封非法（无值 / 非法 JSON / 未知 `kind`）
/// 时产生；诊断只携带固定文案与状态信息，不含响应正文、URL 或任何凭据。
/// 脚本合法执行且未修改响应（`kind: original`）不产生该诊断。
///
/// 取值长度控制在操作日志短码上限（16）之内，保证日志行完整可见。
const String loginCheckFailedCode = 'E_LOGIN_CHECK';

/// `loginCheckJs` 回写结果：null 字段表示「保持原响应对应字段不变」。
class LoginCheckJsOutcome {
  const LoginCheckJsOutcome({
    this.body,
    this.url,
    this.statusCode,
    this.contentType,
    this.charset,
    this.headers,
    this.message,
  });

  /// 替换后的响应正文；null 表示正文不变。
  final String? body;

  /// 替换后的响应 URL；null 表示 URL 不变。
  final String? url;

  final int? statusCode;
  final String? contentType;
  final String? charset;

  /// 替换后的响应头；null 表示响应头不变。
  final Map<String, String>? headers;

  /// 脚本回传的提示信息（仅记录，不回写响应字段）。
  final String? message;

  /// 没有任何字段需要回写（`kind: original` 或空信封）。
  bool get isEmpty =>
      body == null &&
      url == null &&
      statusCode == null &&
      contentType == null &&
      charset == null &&
      headers == null;
}

/// 把用户 `loginCheckJs` 代码改写为「包裹后的完整脚本」。
///
/// 包裹后的脚本把响应对象注入为 `result`（`{body, url, statusCode, headers,
/// message}`），执行用户代码后以 JSON 信封返回修改：`kind: original`（未改）、
/// `kind: text`（脚本返回字符串，仅替换正文）、`kind: response`（`result`
/// 被替换为带 `body` / `url` 的对象，如 `java.connect(url)` 的返回值，回写
/// 正文、URL、状态码、响应头等字段）。
///
/// [url] 是当前响应地址，作为 `result.url` 的初始值；[statusCode] 是当前
/// HTTP 状态码，作为 `result.statusCode` 的初始值；[headers] 必须是**已过滤**
/// 的公开响应头，作为 `result.headers` 的初始值；[message] 作为
/// `result.message` 的初始值（默认空串）。
String buildLoginCheckJsScript({
  required String script,
  required String url,
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
  String message = '',
}) {
  final rewritten = rewriteLoginCheckMembers(script);
  final urlLiteral = _jsStringLiteral(url);
  final headersLiteral = _jsStringLiteral(jsonEncode(headers));
  final messageLiteral = _jsStringLiteral(message);
  return '''
(async function(){
  var __oldBody = result;
  var __oldUrl = $urlLiteral;
  var __oldStatusCode = $statusCode;
  var __oldMessage = $messageLiteral;
  var __oldHeaders = JSON.parse($headersLiteral);
  var __oldHeadersJson = JSON.stringify(__oldHeaders);
  result = {
    body: __oldBody,
    url: __oldUrl,
    statusCode: __oldStatusCode,
    headers: __oldHeaders,
    message: __oldMessage
  };
  var __initial = result;
  var __loginSuccess = function(r) {
    if (r === null || typeof r !== 'object') return false;
    var s = r.statusCode;
    return typeof s === 'number' && s >= 200 && s < 300;
  };
  var __loginMessage = function(r) {
    if (r === null || typeof r !== 'object') return '';
    var m = r.message;
    return (typeof m === 'string') ? m : '';
  };
  var __returned = await (async function(){
$rewritten
    return result;
  })();
  var __r = (__returned === undefined) ? result : __returned;
  var __env;
  if (__r === __initial && __r !== null && __r.body === __oldBody &&
      __r.url === __oldUrl && __r.statusCode === __oldStatusCode &&
      __r.message === __oldMessage &&
      JSON.stringify(__r.headers) === __oldHeadersJson) {
    __env = {kind: 'original'};
  } else if (typeof __r === 'string') {
    __env = {kind: 'text', body: __r};
  } else if (__r !== null && typeof __r === 'object' &&
      typeof __r.body === 'string' && typeof __r.url === 'string') {
    __env = {
      kind: 'response',
      body: __r.body,
      url: __r.url,
      statusCode: (typeof __r.statusCode === 'number') ? __r.statusCode : null,
      contentType: (typeof __r.contentType === 'string') ? __r.contentType : null,
      charset: (typeof __r.charset === 'string') ? __r.charset : null,
      headers: (__r.headers !== null && typeof __r.headers === 'object' &&
          !Array.isArray(__r.headers)) ? __r.headers : null,
      message: (typeof __r.message === 'string') ? __r.message : null
    };
  } else {
    __env = {kind: 'original'};
  }
  return JSON.stringify(__env);
})()''';
}

/// 解析 [buildLoginCheckJsScript] 产出的信封。
///
/// [values] 为 JS 求值结果列表，取第一条解析；无值、非法 JSON、非对象或
/// 未知 `kind` 返回 null（调用方据此降级为原响应）。
LoginCheckJsOutcome? decodeLoginCheckJsOutcome(List<String> values) {
  if (values.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(values.first);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final kind = decoded['kind'];
  if (kind == 'original') return const LoginCheckJsOutcome();
  if (kind == 'text') {
    final body = decoded['body'];
    if (body is! String) return null;
    return LoginCheckJsOutcome(body: body);
  }
  if (kind == 'response') {
    final body = decoded['body'];
    final url = decoded['url'];
    if (body is! String || url is! String) return null;
    final statusCode = decoded['statusCode'];
    final contentType = decoded['contentType'];
    final charset = decoded['charset'];
    final message = decoded['message'];
    return LoginCheckJsOutcome(
      body: body,
      url: url,
      statusCode: statusCode is int ? statusCode : null,
      contentType: contentType is String ? contentType : null,
      charset: charset is String ? charset : null,
      headers: _decodeHeaders(decoded['headers']),
      message: message is String ? message : null,
    );
  }
  return null;
}

/// 解析信封里的响应头对象：仅保留字符串键与字符串值，其余忽略。
Map<String, String>? _decodeHeaders(Object? raw) {
  if (raw is! Map) return null;
  final headers = <String, String>{};
  raw.forEach((key, value) {
    if (key is String && value is String) headers[key] = value;
  });
  return headers;
}

/// token 级改写：把 Legado 响应对象成员改成属性访问或辅助函数调用。
///
/// 改写规则：`result.body()` / `result.url()` / `result.headers()` →
/// `result.<member>`；`result.code()` / `result.code` → `result.statusCode`；
/// `result.isSuccessful()` / `result.isSuccessful` → `__loginSuccess(result)`；
/// `result.message()` / `result.message` → `__loginMessage(result)`。
/// 字符串、模板字面量、行/块注释与正则字面量内的同名文本原样保留，
/// `x.result.body()` 这类属性访问不改写。改写是保守的：无法确证时原样输出。
String rewriteLoginCheckMembers(String script) {
  final out = StringBuffer();
  var index = 0;
  final length = script.length;
  // 上一个有效字符：用于标识符边界与正则字面量判定。
  var previous = '';
  while (index < length) {
    final char = script[index];
    if (char == "'" || char == '"' || char == '`') {
      final end = _skipQuoted(script, index, char);
      out.write(script.substring(index, end));
      index = end;
      previous = char;
      continue;
    }
    if (char == '/' && index + 1 < length) {
      final next = script[index + 1];
      if (next == '/') {
        var end = script.indexOf('\n', index);
        if (end < 0) end = length;
        out.write(script.substring(index, end));
        index = end;
        continue;
      }
      if (next == '*') {
        final close = script.indexOf('*/', index + 2);
        final end = close < 0 ? length : close + 2;
        out.write(script.substring(index, end));
        index = end;
        continue;
      }
      if (_regexAllowedAfter(previous)) {
        final end = _skipRegexLiteral(script, index);
        if (end > index) {
          out.write(script.substring(index, end));
          index = end;
          previous = '/';
          continue;
        }
      }
    }
    if (_isIdentifierStart(char)) {
      var end = index + 1;
      while (end < length && _isIdentifierPart(script[end])) {
        end++;
      }
      final identifier = script.substring(index, end);
      if (identifier == 'result' && previous != '.') {
        final access = _matchMemberAccess(script, end);
        if (access != null) {
          out.write(access.replacement);
          index = access.end;
          previous = access.replacement[access.replacement.length - 1];
          continue;
        }
      }
      out.write(identifier);
      index = end;
      previous = identifier[identifier.length - 1];
      continue;
    }
    out.write(char);
    if (char.trim().isNotEmpty) previous = char;
    index++;
  }
  return out.toString();
}

/// 匹配 `result` 之后的响应对象成员访问（允许空白），返回替换文本与新游标。
({String replacement, int end})? _matchMemberAccess(String script, int start) {
  final length = script.length;
  var cursor = _skipSpaces(script, start);
  if (cursor >= length || script[cursor] != '.') return null;
  cursor = _skipSpaces(script, cursor + 1);
  final nameStart = cursor;
  while (cursor < length && _isIdentifierPart(script[cursor])) {
    cursor++;
  }
  final member = script.substring(nameStart, cursor);
  final nameEnd = cursor;
  final callStart = _skipSpaces(script, cursor);
  final hasOpenParen = callStart < length && script[callStart] == '(';
  var callEnd = -1;
  if (hasOpenParen) {
    final close = _skipSpaces(script, callStart + 1);
    if (close < length && script[close] == ')') callEnd = close + 1;
  }
  final hasCall = callEnd > 0;
  // 非空参调用形态无法确认语义，保守不改写。
  if (hasOpenParen && !hasCall) return null;
  switch (member) {
    case 'body':
    case 'url':
    case 'headers':
      if (!hasCall) return null;
      return (replacement: 'result.$member', end: callEnd);
    case 'code':
      return (
        replacement: 'result.statusCode',
        end: hasCall ? callEnd : nameEnd,
      );
    case 'isSuccessful':
      if (!hasCall && _isAssignment(script, nameEnd)) return null;
      return (
        replacement: '__loginSuccess(result)',
        end: hasCall ? callEnd : nameEnd,
      );
    case 'message':
      if (!hasCall && _isAssignment(script, nameEnd)) return null;
      return (
        replacement: '__loginMessage(result)',
        end: hasCall ? callEnd : nameEnd,
      );
  }
  return null;
}

/// 成员名之后是否为赋值（`=` 且不是 `==`）；赋值形态不改写为函数调用。
bool _isAssignment(String script, int start) {
  final cursor = _skipSpaces(script, start);
  if (cursor >= script.length || script[cursor] != '=') return false;
  final next = cursor + 1 < script.length ? script[cursor + 1] : '';
  return next != '=';
}

int _skipSpaces(String script, int start) {
  var cursor = start;
  while (cursor < script.length) {
    final char = script[cursor];
    if (char != ' ' && char != '\t' && char != '\n' && char != '\r') break;
    cursor++;
  }
  return cursor;
}

/// 跳过字符串/模板字面量，返回闭合引号之后的位置（未闭合时返回末尾）。
int _skipQuoted(String script, int start, String quote) {
  var cursor = start + 1;
  final length = script.length;
  while (cursor < length) {
    final char = script[cursor];
    if (char == r'\') {
      cursor += 2;
      continue;
    }
    if (char == quote) return cursor + 1;
    cursor++;
  }
  return length;
}

/// `/` 是否可能开始一个正则字面量：前一个有效字符处于表达式起始位置。
bool _regexAllowedAfter(String previous) {
  if (previous.isEmpty) return true;
  const allowed = '=(,:[!&|?{};+-*%~^<>';
  return allowed.contains(previous);
}

/// 跳过正则字面量（含字符类与转义），返回闭合 `/` 与标志之后的位置。
///
/// 遇到换行说明这不是正则字面量（返回 [start]，由调用方按普通字符处理）。
int _skipRegexLiteral(String script, int start) {
  var cursor = start + 1;
  final length = script.length;
  var inClass = false;
  while (cursor < length) {
    final char = script[cursor];
    if (char == r'\') {
      cursor += 2;
      continue;
    }
    if (char == '\n' || char == '\r') return start;
    if (char == '[') {
      inClass = true;
      cursor++;
      continue;
    }
    if (char == ']') {
      inClass = false;
      cursor++;
      continue;
    }
    if (char == '/' && !inClass) {
      cursor++;
      while (cursor < length && _isIdentifierPart(script[cursor])) {
        cursor++;
      }
      return cursor;
    }
    cursor++;
  }
  return start;
}

bool _isIdentifierStart(String char) {
  final code = char.codeUnitAt(0);
  return (code >= 0x41 && code <= 0x5a) ||
      (code >= 0x61 && code <= 0x7a) ||
      code == 0x24 ||
      code == 0x5f ||
      code >= 0x80;
}

bool _isIdentifierPart(String char) {
  final code = char.codeUnitAt(0);
  return _isIdentifierStart(char) || (code >= 0x30 && code <= 0x39);
}

/// JS 双引号字符串字面量：JSON 转义后再转义行分隔符。
String _jsStringLiteral(String text) => jsonEncode(text)
    .replaceAll('\u2028', r'\u2028')
    .replaceAll('\u2029', r'\u2029');
