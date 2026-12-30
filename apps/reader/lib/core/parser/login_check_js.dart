/// 书源 `loginCheckJs` 的脚本包裹与结果信封解析（纯 Dart，不执行 JS）。
///
/// Legado 的 `loginCheckJs` 把 `result` 当作响应对象使用（`result.body()` /
/// `result.url()`），而本实现的 JS 求值器只把响应正文注入为字符串全局
/// `result`。本模块负责两件事：
///
/// - [buildLoginCheckJsScript]：把用户脚本改写为可回写响应的包裹形态——
///   先做 token 级改写（跳过字符串、模板、注释与正则字面量）把
///   `result.body()` / `result.url()` 改成属性访问，再把脚本放进 async
///   函数内执行，并以 JSON 信封返回脚本对响应的修改（`kind` 判别）；
/// - [decodeLoginCheckJsOutcome]：解析信封；无值、非法 JSON 或未知 `kind`
///   一律返回 null，由调用方降级为原响应。
library;

import 'dart:convert';

/// `loginCheckJs` 回写结果：null 字段表示「保持原响应对应字段不变」。
class LoginCheckJsOutcome {
  const LoginCheckJsOutcome({
    this.body,
    this.url,
    this.statusCode,
    this.contentType,
    this.charset,
  });

  /// 替换后的响应正文；null 表示正文不变。
  final String? body;

  /// 替换后的响应 URL；null 表示 URL 不变。
  final String? url;

  final int? statusCode;
  final String? contentType;
  final String? charset;

  /// 没有任何字段需要回写（`kind: original` 或空信封）。
  bool get isEmpty =>
      body == null &&
      url == null &&
      statusCode == null &&
      contentType == null &&
      charset == null;
}

/// 把用户 `loginCheckJs` 代码改写为「包裹后的完整脚本」。
///
/// 包裹后的脚本把响应对象注入为 `result`（`{body, url}`），执行用户代码后
/// 以 JSON 信封返回修改：`kind: original`（未改）、`kind: text`（脚本返回
/// 字符串，仅替换正文）、`kind: response`（`result` 被替换为带 `body` /
/// `url` 的对象，如 `java.connect(url)` 的返回值，回写正文与 URL 等字段）。
///
/// [url] 是当前响应地址，作为 `result.url` 的初始值。
String buildLoginCheckJsScript({required String script, required String url}) {
  final rewritten = rewriteLoginCheckMembers(script);
  final urlLiteral = _jsStringLiteral(url);
  return '''
(async function(){
  var __oldBody = result;
  var __oldUrl = $urlLiteral;
  result = {body: __oldBody, url: __oldUrl};
  var __initial = result;
  var __returned = await (async function(){
$rewritten
    return result;
  })();
  var __r = (__returned === undefined) ? result : __returned;
  var __env;
  if (__r === __initial && __r !== null && __r.body === __oldBody &&
      __r.url === __oldUrl) {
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
      charset: (typeof __r.charset === 'string') ? __r.charset : null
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
    return LoginCheckJsOutcome(
      body: body,
      url: url,
      statusCode: statusCode is int ? statusCode : null,
      contentType: contentType is String ? contentType : null,
      charset: charset is String ? charset : null,
    );
  }
  return null;
}

/// token 级改写：把 `result.body()` / `result.url()` 改成属性访问。
///
/// 只改写 `result` 后紧跟 `.body()` 或 `.url()`（允许空白）的形态；字符串、
/// 模板字面量、行/块注释与正则字面量内的同名文本原样保留，`x.result.body()`
/// 这类属性访问不改写。改写是保守的：无法确证时原样输出。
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
        final call = _matchMemberCall(script, end);
        if (call != null) {
          out.write('result.${call.member}');
          index = call.end;
          previous = call.member[call.member.length - 1];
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

/// 匹配 `result` 之后的 `.body()` / `.url()`（允许空白），返回成员名与新游标。
({String member, int end})? _matchMemberCall(String script, int start) {
  final length = script.length;
  var cursor = _skipSpaces(script, start);
  if (cursor >= length || script[cursor] != '.') return null;
  cursor = _skipSpaces(script, cursor + 1);
  final nameStart = cursor;
  while (cursor < length && _isIdentifierPart(script[cursor])) {
    cursor++;
  }
  final member = script.substring(nameStart, cursor);
  if (member != 'body' && member != 'url') return null;
  cursor = _skipSpaces(script, cursor);
  if (cursor >= length || script[cursor] != '(') return null;
  cursor = _skipSpaces(script, cursor + 1);
  if (cursor >= length || script[cursor] != ')') return null;
  return (member: member, end: cursor + 1);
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
