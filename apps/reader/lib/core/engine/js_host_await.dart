/// 旧式同步宿主写法的 `await` 注入器。
///
/// 只识别以下旧式形态，且必须由 [JSParser] 语法树确证：
///
/// - 单个表达式语句：`JSON.parse(java.ajax(...))`、`String(java.ajax(...))`；
/// - 顶层语句：`let/var/const value = java.ajax(...);` 或
///   `value = java.ajax(...);`，且该语句之后还有其他顶层语句；一条声明语句
///   含多个声明器（逗号分隔）时逐个判定，例如
///   `var su = source.key, url = su + "/menu.html", html = java.ajax(url);`
///   只在 `java` 前插入 `await`，其余声明器字节不变；
/// - 顶层（或 async 函数内、可转换的顶层 IIFE 内）的
///   `java.connect(...)`、`java.head(...)`、`java.ajaxAll(...)`、
///   `java.ajaxTestAll(...)` 与 `java.startBrowserAwait(...)`：
///   `java.connect(...)` 后接成员链（`.getBody()` / `.body`）时改写为
///   `(await java.connect(...)).getBody()`，语句或普通表达式改写为
///   `await java.connect(...)`；`java.startBrowserAwait(...)` 改写为
///   `await java.startBrowserAwait(...)`；`java.head` / `java.ajaxAll` /
///   `java.ajaxTestAll` 同样注入 `await`（`java.head(...)` 后接成员链时
///   改写为 `(await java.head(...)).member`）。已是显式 `await` 的写法原样保留；
///   非 async 且不可转换的嵌套函数内不改写（fail-closed）。
/// - 同样为异步宿主成员的 `java.cacheFile` / `java.importScript` /
///   `java.downloadFile` 按同一规则注入 `await`。
/// - 另有独立入口 [adaptAsyncFunctionHostCalls]：把顶层非 async 函数声明体中的
///   `java.ajax(...)` 改为 `await java.ajax(...)`，并把受影响的函数声明转为
///   `async function`、全脚本对其裸调用前注入 `await`（仅登录脚本等显式调用方
///   使用，不改变普通 JS 规则的既有求值路径）。
///
/// `java.ajax(...)` 必须是外层包裹的唯一实参，或是单一声明/标识符直赋的
/// 完整右值；同时要求 `java` 宿主未被遮蔽、token 区间可精确定位。其余
/// 任何嵌套、多余语句、注释、字符串内容等无法证明安全的情形一律原样返回。
library;

import 'package:js_interpreter/js_interpreter.dart';

// 库函数传播与旧式单表达式适配独立；原适配器保持原有行为。
export 'js_library_await_plan.dart';

/// 在能确证为旧式同步宿主调用时，于宿主调用前插入 `await`，其余字节不变。
///
/// 解析失败、形态无法由语法树与 token 共同确证、或字符层面与预期不完全
/// 一致时，返回 [script] 原文（fail-closed，绝不改写无法证明安全的内容）。
String adaptLegacyHostExpression(String script) {
  final trimmed = script.trim();
  if (trimmed.isEmpty) return script;

  Program? program;
  try {
    program = JSParser.parseString(script);
  } catch (_) {
    program = null;
  }
  final adapted = program == null
      ? script
      : _adaptLegacyAjaxHostExpression(script, program);
  return _adaptLegacyAsyncHostCalls(adapted);
}

/// 把顶层非 async 函数声明体中的 `java.ajax(...)` 改写为 `await java.ajax(...)`。
///
/// Legado 登录脚本常写成 `function login(){ ... java.ajax(...) ... }`，再由
/// 按钮动作 `login()` 触发；这类函数体内的调用不满足 [adaptLegacyHostExpression]
/// 的「顶层赋值 / 单表达式」形态，同步取到的是 Promise 而不是正文。本函数：
///
/// - 找出顶层 `function name(...) { ... }` 声明体（含嵌套层级）中的
///   `java.ajax(...)` 调用，给未显式 `await` 的调用注入 `await`；
/// - 把承载这些调用的顶层非 async 函数声明改写为 `async function`；
/// - 对全脚本（含追加的按钮动作脚本）中这些函数的裸调用前注入 `await`；
///   若调用位于另一个顶层非 async 函数内，则递归把该函数也 async 化；
///   `await` 位于顶层语句时由求值器的顶层 `await` 支持执行；
/// - 语法定证失败（生成器、嵌套非 async 闭包内调用、函数名被当值使用 /
///   重声明、被 `new` 构造等）一律 fail-closed 返回原文；改写结果必须能被
///   解析器接受，否则同样返回原文。
///
/// 仅处理 `java.ajax`，不改变 [adaptLegacyHostExpression] 对其它宿主成员的
/// 既有行为；由登录脚本等调用方显式启用。
String adaptAsyncFunctionHostCalls(String script) {
  if (script.trim().isEmpty) return script;
  final List<Token> rawTokens;
  try {
    rawTokens = JSLexer(script).tokenize();
  } catch (_) {
    return script;
  }
  final tokens = <Token>[
    for (final token in rawTokens)
      if (token.type != TokenType.singleLineComment &&
          token.type != TokenType.multiLineComment &&
          token.type != TokenType.eof)
        token,
  ];
  if (tokens.isEmpty) return script;
  if (!_javaHostUnshadowed(tokens)) return script;

  final pairs = <int, int>{};
  final reversePairs = <int, int>{};
  final stack = <int>[];
  for (var index = 0; index < tokens.length; index++) {
    final type = tokens[index].type;
    if (type == TokenType.leftParen ||
        type == TokenType.leftBracket ||
        type == TokenType.leftBrace) {
      stack.add(index);
    } else if (type == TokenType.rightParen ||
        type == TokenType.rightBracket ||
        type == TokenType.rightBrace) {
      if (stack.isEmpty) return script;
      final open = stack.removeLast();
      final expected = switch (tokens[open].type) {
        TokenType.leftParen => TokenType.rightParen,
        TokenType.leftBracket => TokenType.rightBracket,
        _ => TokenType.rightBrace,
      };
      if (type != expected) return script;
      pairs[open] = index;
      reversePairs[index] = open;
    }
  }
  if (stack.isNotEmpty) return script;

  // 每个 token 的花括号深度（`{` 自身仍按进入前深度计）。
  final depth = List<int>.filled(tokens.length, 0);
  var braceDepth = 0;
  for (var index = 0; index < tokens.length; index++) {
    final type = tokens[index].type;
    if (type == TokenType.rightBrace) braceDepth -= 1;
    depth[index] = braceDepth;
    if (type == TokenType.leftBrace) braceDepth += 1;
  }
  if (braceDepth != 0) return script;

  bool isAsyncBefore(int index) =>
      index > 0 && tokens[index - 1].type == TokenType.keywordAsync;

  final scopes = <_AsyncHostScope>[];
  for (var index = 0; index < tokens.length; index++) {
    final token = tokens[index];
    if (token.type == TokenType.keywordFunction) {
      var cursor = index + 1;
      if (cursor < tokens.length && tokens[cursor].type == TokenType.multiply) {
        // 生成器函数体不参与改写（fail-closed，避免破坏 yield 语义）。
        return script;
      }
      var nameIndex = -1;
      if (cursor < tokens.length &&
          tokens[cursor].type == TokenType.identifier) {
        nameIndex = cursor;
        cursor++;
      }
      if (cursor >= tokens.length ||
          tokens[cursor].type != TokenType.leftParen) {
        continue;
      }
      final closeParen = pairs[cursor];
      if (closeParen == null || closeParen + 1 >= tokens.length) continue;
      if (tokens[closeParen + 1].type != TokenType.leftBrace) continue;
      final end = pairs[closeParen + 1];
      if (end == null) continue;
      scopes.add(
        _AsyncHostScope(
          start: isAsyncBefore(index) ? index - 1 : index,
          keywordIndex: index,
          functionNameIndex: nameIndex,
          end: end,
          isAsync: isAsyncBefore(index),
          topLevelDeclaration: depth[index] == 0 && nameIndex >= 0,
          name: nameIndex >= 0 ? tokens[nameIndex].lexeme : null,
        ),
      );
      continue;
    }
    if (token.type == TokenType.arrow) {
      int start;
      var isAsync = false;
      if (index > 0 && tokens[index - 1].type == TokenType.rightParen) {
        final open = reversePairs[index - 1];
        if (open == null) continue;
        start = open;
        isAsync = isAsyncBefore(open);
      } else if (index > 0 && tokens[index - 1].type == TokenType.identifier) {
        start = index - 1;
        isAsync = isAsyncBefore(start);
      } else {
        continue;
      }
      int end;
      if (index + 1 < tokens.length &&
          tokens[index + 1].type == TokenType.leftBrace) {
        final closeBrace = pairs[index + 1];
        if (closeBrace == null) continue;
        end = closeBrace;
      } else {
        var cursor = index + 1;
        var localDepth = 0;
        while (cursor < tokens.length) {
          final type = tokens[cursor].type;
          if (type == TokenType.leftParen ||
              type == TokenType.leftBracket ||
              type == TokenType.leftBrace) {
            localDepth++;
          } else if (type == TokenType.rightParen ||
              type == TokenType.rightBracket ||
              type == TokenType.rightBrace) {
            if (localDepth == 0) break;
            localDepth--;
          } else if (localDepth == 0 &&
              (type == TokenType.semicolon ||
                  type == TokenType.comma ||
                  type == TokenType.colon)) {
            break;
          }
          cursor++;
        }
        if (cursor >= tokens.length || cursor - 1 < index + 1) continue;
        end = cursor - 1;
      }
      scopes.add(
        _AsyncHostScope(
          start: start,
          keywordIndex: -1,
          functionNameIndex: -1,
          end: end,
          isAsync: isAsync,
          topLevelDeclaration: false,
          name: null,
        ),
      );
      continue;
    }
    if (token.type == TokenType.identifier &&
        index + 1 < tokens.length &&
        tokens[index + 1].type == TokenType.leftParen) {
      // 对象/类方法简写 `name(...) { ... }`：只用于标记非 async 作用域。
      final closeParen = pairs[index + 1];
      if (closeParen == null || closeParen + 1 >= tokens.length) continue;
      if (tokens[closeParen + 1].type != TokenType.leftBrace) continue;
      final end = pairs[closeParen + 1];
      if (end == null) continue;
      final prev = index > 0 ? tokens[index - 1].type : null;
      if (prev != TokenType.leftBrace &&
          prev != TokenType.comma &&
          prev != TokenType.rightBrace &&
          prev != TokenType.semicolon &&
          prev != TokenType.keywordStatic &&
          prev != TokenType.keywordGet &&
          prev != TokenType.keywordSet &&
          prev != TokenType.keywordAsync) {
        continue;
      }
      scopes.add(
        _AsyncHostScope(
          start: index,
          keywordIndex: -1,
          functionNameIndex: -1,
          end: end,
          isAsync: isAsyncBefore(index),
          topLevelDeclaration: false,
          name: null,
        ),
      );
    }
  }

  _AsyncHostScope? innermost(int index) {
    _AsyncHostScope? found;
    for (final scope in scopes) {
      if (index < scope.start || index > scope.end) continue;
      if (found == null ||
          (scope.end - scope.start) < (found.end - found.start)) {
        found = scope;
      }
    }
    return found;
  }

  final insertBefore = <int, String>{};
  final insertAfter = <int, String>{};
  bool addBefore(int tokenIndex, String text) {
    final existing = insertBefore[tokenIndex];
    if (existing != null) return existing == text;
    insertBefore[tokenIndex] = text;
    return true;
  }

  // 第一轮：定位函数体（含嵌套层级）中的 `java.ajax(...)`。
  for (var index = 0; index + 4 < tokens.length; index++) {
    final token = tokens[index];
    if (token.type != TokenType.identifier ||
        token.lexeme != 'java' ||
        token.hasUnicodeEscape) {
      continue;
    }
    if (index > 0 && tokens[index - 1].type == TokenType.dot) continue;
    if (tokens[index + 1].type != TokenType.dot) continue;
    if (tokens[index + 2].type != TokenType.identifier ||
        tokens[index + 2].lexeme != 'ajax') {
      continue;
    }
    if (tokens[index + 3].type != TokenType.leftParen) continue;
    final closeParen = pairs[index + 3];
    if (closeParen == null) continue;
    final awaited = index > 0 && tokens[index - 1].type == TokenType.keywordAwait;
    final scope = innermost(index);
    if (scope == null) continue; // 顶层调用：交给既有适配器
    if (!scope.topLevelDeclaration) {
      if (!scope.isAsync) return script;
      if (!awaited) {
        if (!addBefore(index, 'await ')) return script;
      }
      continue;
    }
    if (!scope.isAsync) scope.convert = true;
    if (awaited) continue;
    final next = closeParen + 1 < tokens.length ? tokens[closeParen + 1] : null;
    final needsWrap =
        next != null &&
        (next.type == TokenType.dot ||
            next.type == TokenType.optionalChaining ||
            next.type == TokenType.leftBracket);
    if (!addBefore(index, needsWrap ? '(await ' : 'await ')) return script;
    if (needsWrap) {
      final existing = insertAfter[closeParen];
      if (existing != null && existing != ')') return script;
      insertAfter[closeParen] = ')';
    }
  }

  // 第二轮：把 async 化后的函数名传播到全脚本的裸调用点。
  var changed = true;
  while (changed) {
    changed = false;
    final names = <String>{
      for (final scope in scopes)
        if (scope.convert && scope.name != null) scope.name!,
    };
    if (names.isEmpty) break;
    for (var index = 0; index < tokens.length; index++) {
      final token = tokens[index];
      if (token.type != TokenType.identifier ||
          token.hasUnicodeEscape ||
          !names.contains(token.lexeme)) {
        continue;
      }
      // 函数声明自身的名字。
      if (scopes.any((scope) => scope.functionNameIndex == index)) continue;
      // 成员访问 `obj.name` / `obj?.name`：不是脚本内函数。
      if (index > 0 &&
          (tokens[index - 1].type == TokenType.dot ||
              tokens[index - 1].type == TokenType.optionalChaining)) {
        continue;
      }
      final isCall =
          index + 1 < tokens.length &&
          tokens[index + 1].type == TokenType.leftParen;
      if (!isCall) {
        // 被当值使用、重声明、属性键等无法证明安全的情形：fail-closed。
        return script;
      }
      if (index > 0 && tokens[index - 1].type == TokenType.keywordNew) {
        return script;
      }
      final awaited =
          index > 0 && tokens[index - 1].type == TokenType.keywordAwait;
      final scope = innermost(index);
      if (scope == null) {
        if (!awaited && !addBefore(index, 'await ')) return script;
        continue;
      }
      if (scope.topLevelDeclaration) {
        if (!scope.isAsync && !scope.convert) {
          scope.convert = true;
          changed = true;
        }
        if (!awaited && !addBefore(index, 'await ')) return script;
        continue;
      }
      if (!scope.isAsync) return script;
      if (!awaited && !addBefore(index, 'await ')) return script;
    }
  }

  final edits = <(int, String)>[];
  for (final entry in insertBefore.entries) {
    edits.add((tokens[entry.key].start, entry.value));
  }
  for (final entry in insertAfter.entries) {
    edits.add((tokens[entry.key].end, entry.value));
  }
  for (final scope in scopes) {
    if (!scope.convert) continue;
    edits.add((tokens[scope.keywordIndex].start, 'async '));
  }
  if (edits.isEmpty) return script;
  final merged = <int, String>{};
  for (final edit in edits) {
    final existing = merged[edit.$1];
    if (existing != null && existing != edit.$2) return script;
    merged[edit.$1] = edit.$2;
  }
  final offsets = merged.keys.toList()..sort((a, b) => b.compareTo(a));
  var adapted = script;
  for (final offset in offsets) {
    adapted = adapted.replaceRange(offset, offset, merged[offset]!);
  }
  if (!_parsesAsScript(adapted)) return script;
  return adapted;
}

/// 函数体 `java.ajax` 自动 `await` 分析用的作用域与转换标记。
class _AsyncHostScope {
  _AsyncHostScope({
    required this.start,
    required this.keywordIndex,
    required this.functionNameIndex,
    required this.end,
    required this.isAsync,
    required this.topLevelDeclaration,
    required this.name,
  });

  final int start;
  final int keywordIndex;
  final int functionNameIndex;
  final int end;
  final bool isAsync;
  final bool topLevelDeclaration;
  final String? name;

  /// 需要改写为 `async function`（仅顶层非 async 函数声明）。
  bool convert = false;
}

/// 既有 `java.ajax(...)` 适配（单表达式包裹与顶层赋值），行为保持不变。
String _adaptLegacyAjaxHostExpression(String script, Program program) {
  final trimmed = script.trim();
  if (program.body.length != 1) {
    return _adaptLegacyTopLevelAssignments(script, program);
  }
  final statement = program.body.single;
  if (statement is! ExpressionStatement) return script;
  final shape = _detectLegacyShape(statement.expression);
  if (shape == null) return script;

  var core = trimmed;
  if (core.endsWith(';')) {
    core = core.substring(0, core.length - 1).trimRight();
  }

  final prefix = switch (shape) {
    _LegacyShape.jsonParse => 'JSON.parse',
    _LegacyShape.stringWrapper => 'String',
  };
  if (!core.startsWith(prefix)) return script;
  var index = _skipWhitespace(core, prefix.length);
  if (index >= core.length || core[index] != '(') return script;
  index = _skipWhitespace(core, index + 1);

  if (!core.startsWith('java', index)) return script;
  final javaStart = index;
  index = _skipWhitespace(core, javaStart + 'java'.length);
  if (index >= core.length || core[index] != '.') return script;
  index = _skipWhitespace(core, index + 1);
  if (!core.startsWith('ajax', index)) return script;
  index = _skipWhitespace(core, index + 'ajax'.length);
  if (index >= core.length || core[index] != '(') return script;

  var depth = 0;
  var cursor = index;
  for (; cursor < core.length; cursor++) {
    final char = core[cursor];
    if (char == '(') {
      depth++;
    } else if (char == ')') {
      depth--;
      if (depth == 0) break;
    }
  }
  if (cursor >= core.length || depth != 0) return script;

  var tail = _skipWhitespace(core, cursor + 1);
  if (tail >= core.length || core[tail] != ')') return script;
  tail = _skipWhitespace(core, tail + 1);
  if (tail != core.length) return script;

  final insertAt = (script.length - script.trimLeft().length) + javaStart;
  return '${script.substring(0, insertAt)}await ${script.substring(insertAt)}';
}

/// `java.connect(...)` 与 `java.startBrowserAwait(...)` 的自动 `await` 注入。
///
/// 仅用词法 token + 括号配对定位，拒绝字符串/注释中的同名文本；`java` 宿主
/// 必须未被遮蔽。调用位于顶层或 async 函数内才改写；位于非 async 函数内时
/// 只有可安全转换的顶层 IIFE 才改写（在 `function`/箭头前插入 `async `）。
/// 改写结果必须可被解析器接受，否则 fail-closed 返回原文。
String _adaptLegacyAsyncHostCalls(String script) {
  if (!_parsesAsScript(script)) return script;
  final List<Token> rawTokens;
  try {
    rawTokens = JSLexer(script).tokenize();
  } catch (_) {
    return script;
  }
  final tokens = <Token>[
    for (final token in rawTokens)
      if (token.type != TokenType.singleLineComment &&
          token.type != TokenType.multiLineComment &&
          token.type != TokenType.eof)
        token,
  ];
  if (tokens.isEmpty) return script;
  if (!_javaHostUnshadowed(tokens)) return script;

  final pairs = <int, int>{};
  final reversePairs = <int, int>{};
  final stack = <int>[];
  for (var index = 0; index < tokens.length; index++) {
    final type = tokens[index].type;
    if (type == TokenType.leftParen ||
        type == TokenType.leftBracket ||
        type == TokenType.leftBrace) {
      stack.add(index);
    } else if (type == TokenType.rightParen ||
        type == TokenType.rightBracket ||
        type == TokenType.rightBrace) {
      if (stack.isEmpty) return script;
      final open = stack.removeLast();
      final expected = switch (tokens[open].type) {
        TokenType.leftParen => TokenType.rightParen,
        TokenType.leftBracket => TokenType.rightBracket,
        _ => TokenType.rightBrace,
      };
      if (type != expected) return script;
      pairs[open] = index;
      reversePairs[index] = open;
    }
  }
  if (stack.isNotEmpty) return script;

  bool isAsyncBefore(int index) =>
      index > 0 && tokens[index - 1].type == TokenType.keywordAsync;

  final scopes = <_HostFunctionScope>[];
  for (var index = 0; index < tokens.length; index++) {
    final token = tokens[index];
    if (token.type == TokenType.keywordFunction) {
      var cursor = index + 1;
      var generator = false;
      if (cursor < tokens.length && tokens[cursor].type == TokenType.multiply) {
        generator = true;
        cursor++;
      }
      if (cursor < tokens.length &&
          tokens[cursor].type == TokenType.identifier) {
        cursor++;
      }
      if (cursor >= tokens.length ||
          tokens[cursor].type != TokenType.leftParen) {
        continue;
      }
      final closeParen = pairs[cursor];
      if (closeParen == null || closeParen + 1 >= tokens.length) continue;
      if (tokens[closeParen + 1].type != TokenType.leftBrace) continue;
      final end = pairs[closeParen + 1];
      if (end == null) continue;
      scopes.add(
        _HostFunctionScope(
          start: index,
          insertAt: index,
          end: end,
          isAsync: !generator && isAsyncBefore(index),
          convertible: !generator && !isAsyncBefore(index),
        ),
      );
      continue;
    }
    if (token.type == TokenType.arrow) {
      int start;
      var isAsync = false;
      if (index > 0 && tokens[index - 1].type == TokenType.rightParen) {
        final open = reversePairs[index - 1];
        if (open == null) continue;
        start = open;
        isAsync = isAsyncBefore(open);
      } else if (index > 0 && tokens[index - 1].type == TokenType.identifier) {
        start = index - 1;
        isAsync = isAsyncBefore(start);
      } else {
        continue;
      }
      int end;
      if (index + 1 < tokens.length &&
          tokens[index + 1].type == TokenType.leftBrace) {
        final closeBrace = pairs[index + 1];
        if (closeBrace == null) continue;
        end = closeBrace;
      } else {
        var cursor = index + 1;
        var depth = 0;
        while (cursor < tokens.length) {
          final type = tokens[cursor].type;
          if (type == TokenType.leftParen ||
              type == TokenType.leftBracket ||
              type == TokenType.leftBrace) {
            depth++;
          } else if (type == TokenType.rightParen ||
              type == TokenType.rightBracket ||
              type == TokenType.rightBrace) {
            if (depth == 0) break;
            depth--;
          } else if (depth == 0 &&
              (type == TokenType.semicolon ||
                  type == TokenType.comma ||
                  type == TokenType.colon)) {
            break;
          }
          cursor++;
        }
        if (cursor >= tokens.length || cursor - 1 < index + 1) continue;
        end = cursor - 1;
      }
      scopes.add(
        _HostFunctionScope(
          start: start,
          insertAt: start,
          end: end,
          isAsync: isAsync,
          convertible: false,
        ),
      );
      continue;
    }
    if (token.type == TokenType.identifier &&
        index + 1 < tokens.length &&
        tokens[index + 1].type == TokenType.leftParen) {
      // 对象/类方法简写 `name(...) { ... }`：只用于标记非 async 作用域。
      final closeParen = pairs[index + 1];
      if (closeParen == null || closeParen + 1 >= tokens.length) continue;
      if (tokens[closeParen + 1].type != TokenType.leftBrace) continue;
      final end = pairs[closeParen + 1];
      if (end == null) continue;
      final prev = index > 0 ? tokens[index - 1].type : null;
      if (prev != TokenType.leftBrace &&
          prev != TokenType.comma &&
          prev != TokenType.rightBrace &&
          prev != TokenType.semicolon &&
          prev != TokenType.keywordStatic &&
          prev != TokenType.keywordGet &&
          prev != TokenType.keywordSet &&
          prev != TokenType.keywordAsync) {
        continue;
      }
      scopes.add(
        _HostFunctionScope(
          start: index,
          insertAt: index,
          end: end,
          isAsync: isAsyncBefore(index),
          convertible: false,
        ),
      );
    }
  }

  _HostFunctionScope? convertibleRoot;
  for (final scope in scopes) {
    if (!scope.convertible) continue;
    var prefixEnd = scope.insertAt;
    if (prefixEnd > 0 && tokens[prefixEnd - 1].type == TokenType.keywordAsync) {
      prefixEnd--;
    }
    // IIFE 必须是最后一个顶层表达式语句：`(` 要么位于脚本开头，要么紧跟
    // 前一条顶层语句的分号（如 `java.longToast(...);\n(function(){...})()`）。
    if (prefixEnd < 1 || tokens[prefixEnd - 1].type != TokenType.leftParen) {
      continue;
    }
    final parenStart = prefixEnd - 1;
    if (parenStart > 0 && tokens[parenStart - 1].type != TokenType.semicolon) {
      continue;
    }
    final afterBrace = scope.end + 1;
    if (afterBrace + 2 >= tokens.length) continue;
    if (tokens[afterBrace].type != TokenType.rightParen ||
        tokens[afterBrace + 1].type != TokenType.leftParen ||
        tokens[afterBrace + 2].type != TokenType.rightParen) {
      continue;
    }
    var tail = afterBrace + 3;
    if (tail < tokens.length && tokens[tail].type == TokenType.semicolon) {
      tail++;
    }
    if (tail != tokens.length) continue;
    convertibleRoot = scope;
    break;
  }

  final inserts = <int, String>{};
  bool insert(int offset, String text) {
    final existing = inserts[offset];
    if (existing != null) return existing == text;
    inserts[offset] = text;
    return true;
  }

  var convertRoot = false;
  var found = false;
  for (var index = 0; index + 3 < tokens.length; index++) {
    final token = tokens[index];
    if (token.type != TokenType.identifier ||
        token.lexeme != 'java' ||
        token.hasUnicodeEscape) {
      continue;
    }
    if (index > 0 && tokens[index - 1].type == TokenType.dot) continue;
    if (tokens[index + 1].type != TokenType.dot) continue;
    final member = tokens[index + 2];
    if (member.type != TokenType.identifier ||
        !_asyncHostMembers.contains(member.lexeme)) {
      continue;
    }
    if (tokens[index + 3].type != TokenType.leftParen) continue;
    final closeParen = pairs[index + 3];
    if (closeParen == null) continue;
    // 已有显式 await 的调用不重复注入。
    if (index > 0 && tokens[index - 1].type == TokenType.keywordAwait) {
      continue;
    }
    _HostFunctionScope? innermost;
    for (final scope in scopes) {
      if (index < scope.start || index > scope.end) continue;
      if (innermost == null ||
          (scope.end - scope.start) < (innermost.end - innermost.start)) {
        innermost = scope;
      }
    }
    if (innermost != null && !innermost.isAsync) {
      if (!identical(innermost, convertibleRoot)) continue;
      convertRoot = true;
    }
    final next = closeParen + 1 < tokens.length ? tokens[closeParen + 1] : null;
    final needsWrap =
        next != null &&
        (next.type == TokenType.dot ||
            next.type == TokenType.optionalChaining ||
            next.type == TokenType.leftBracket);
    if (!insert(token.start, needsWrap ? '(await ' : 'await ')) {
      return script;
    }
    if (needsWrap && !insert(tokens[closeParen].end, ')')) return script;
    found = true;
  }
  if (!found) return script;
  if (convertRoot) {
    final root = convertibleRoot!;
    if (!insert(tokens[root.insertAt].start, 'async ')) return script;
  }

  var adapted = script;
  final offsets = inserts.keys.toList()..sort((a, b) => b.compareTo(a));
  for (final offset in offsets) {
    adapted = adapted.replaceRange(offset, offset, inserts[offset]!);
  }
  if (!_parsesAsScript(adapted)) return script;
  return adapted;
}

const Set<String> _asyncHostMembers = <String>{
  'connect',
  'head',
  'ajaxAll',
  'ajaxTestAll',
  'startBrowserAwait',
  // `cacheFile`（受限 HTTP 下载 + 本地缓存文件）与 `importScript`（拉取并
  // 执行远程脚本）在宿主侧是异步实现，旧式同步写法需要自动 `await`。
  // `downloadFile`（受限 HTTP 下载 + 写入白名单内路径）同为异步实现。
  'cacheFile',
  'importScript',
  'downloadFile',
};

class _HostFunctionScope {
  const _HostFunctionScope({
    required this.start,
    required this.insertAt,
    required this.end,
    required this.isAsync,
    required this.convertible,
  });

  final int start;
  final int insertAt;
  final int end;
  final bool isAsync;
  final bool convertible;
}

/// 校验代码可解析：普通脚本（允许顶层 await）或求值器重试时使用的 async
/// 函数包裹形态（允许顶层 return）任一成立即可。
bool _parsesAsScript(String code) {
  try {
    JSParser.parseString(code, allowTopLevelAwait: true);
    return true;
  } catch (_) {
    // 尝试顶层 return 兼容形态。
  }
  try {
    JSParser.parseString('(async function(){\n$code\n})');
    return true;
  } catch (_) {
    return false;
  }
}

/// 顶层声明/赋值语句的受限扩展。
///
/// 只在以下条件全部成立时，按 `java` token 的准确起始区间插入 `await`：
/// 语句是 `let/var/const value = java.ajax(...);`（标识符绑定的声明器，一条
/// 语句可含多个逗号分隔的声明器，逐个判定）或 `value = java.ajax(...);`
/// （标识符直赋），其后还有其他顶层语句，且整个脚本中 `java` 宿主未被遮蔽、
/// 重赋或成员改写。其余情况原样返回。
String _adaptLegacyTopLevelAssignments(String script, Program program) {
  final candidates = <IdentifierExpression>[];
  for (var index = 0; index < program.body.length; index++) {
    final hosts = _legacyAssignmentHosts(program.body[index]);
    if (hosts.isEmpty) continue;
    if (!_hasFollowingStatement(program.body, index)) continue;
    candidates.addAll(hosts);
  }
  if (candidates.isEmpty) return script;

  final List<Token> tokens;
  try {
    tokens = JSLexer(script).tokenize();
  } catch (_) {
    return script;
  }
  if (!_javaHostUnshadowed(tokens)) return script;

  final offsets = <int>{};
  for (final host in candidates) {
    final tokenIndex = _findJavaTokenIndex(tokens, host.line, host.column);
    if (tokenIndex == null) return script;
    final token = tokens[tokenIndex];
    if (token.start < 0 ||
        token.end > script.length ||
        token.hasUnicodeEscape ||
        script.substring(token.start, token.end) != 'java') {
      return script;
    }
    if (tokenIndex + 2 >= tokens.length ||
        tokens[tokenIndex + 1].type != TokenType.dot ||
        tokens[tokenIndex + 2].type != TokenType.identifier ||
        tokens[tokenIndex + 2].lexeme != 'ajax') {
      return script;
    }
    // 已经有 await 的调用不重复注入。
    if (tokenIndex > 0 &&
        tokens[tokenIndex - 1].type == TokenType.keywordAwait) {
      continue;
    }
    offsets.add(token.start);
  }
  if (offsets.isEmpty) return script;

  final ordered = offsets.toList()..sort((a, b) => b.compareTo(a));
  var adapted = script;
  for (final offset in ordered) {
    adapted =
        '${adapted.substring(0, offset)}await ${adapted.substring(offset)}';
  }
  return adapted;
}

/// 从顶层声明或直赋语句中取出全部 `java.ajax(...)` 的 `java` 标识符节点。
///
/// 一条 `let`/`var`/`const` 语句可以含多个逗号分隔的声明器；每个声明器独立
/// 判定，只有「标识符绑定 + 初始化式恰为 `java.ajax(...)`」的声明器参与改写
/// （例如 `var su = source.key, url = su + "/menu.html", html = java.ajax(url);`
/// 只改写含 `java.ajax` 的那个声明器）。解构等非标识符绑定的声明器不参与
/// 改写，也不阻止同一语句中其它声明器被改写。返回顺序为源码出现顺序。
List<IdentifierExpression> _legacyAssignmentHosts(Statement statement) {
  if (statement is VariableDeclaration) {
    if (statement.kind != 'let' &&
        statement.kind != 'var' &&
        statement.kind != 'const') {
      return const <IdentifierExpression>[];
    }
    final hosts = <IdentifierExpression>[];
    for (final declaration in statement.declarations) {
      if (declaration.id is! IdentifierPattern) continue;
      final initializer = declaration.init;
      if (initializer == null) continue;
      final host = _javaAjaxHost(initializer);
      if (host != null) hosts.add(host);
    }
    return hosts;
  }
  if (statement is ExpressionStatement) {
    final expression = statement.expression;
    if (expression is! AssignmentExpression || expression.operator != '=') {
      return const <IdentifierExpression>[];
    }
    if (expression.left is! IdentifierExpression) {
      return const <IdentifierExpression>[];
    }
    final host = _javaAjaxHost(expression.right);
    return host == null
        ? const <IdentifierExpression>[]
        : <IdentifierExpression>[host];
  }
  return const <IdentifierExpression>[];
}

/// 其后是否还有其他顶层语句（忽略空语句）。
bool _hasFollowingStatement(List<Statement> body, int index) {
  for (var cursor = index + 1; cursor < body.length; cursor++) {
    if (body[cursor] is! EmptyStatement) return true;
  }
  return false;
}

/// 在 token 流中按 AST 行列定位 `java` 标识符。
int? _findJavaTokenIndex(List<Token> tokens, int line, int column) {
  for (var index = 0; index < tokens.length; index++) {
    final token = tokens[index];
    if (token.line != line || token.column != column) continue;
    if (token.type != TokenType.identifier || token.lexeme != 'java') {
      return null;
    }
    if (token.hasUnicodeEscape) return null;
    return index;
  }
  return null;
}

/// `java` 宿主可信且未被遮蔽：只允许非计算成员访问起点，且不得被声明、
/// 重赋、删除或改写成员。
bool _javaHostUnshadowed(List<Token> tokens) {
  for (var index = 0; index < tokens.length; index++) {
    final token = tokens[index];
    if (token.type != TokenType.identifier || token.lexeme != 'java') {
      continue;
    }
    if (token.hasUnicodeEscape) return false;

    final previous = index > 0 ? tokens[index - 1] : null;
    if (previous != null && previous.type == TokenType.dot) {
      continue;
    }
    if (previous != null && previous.type == TokenType.keywordDelete) {
      return false;
    }

    final next = index + 1 < tokens.length ? tokens[index + 1] : null;
    if (next != null && next.type == TokenType.colon) {
      continue;
    }
    if (next == null || next.type != TokenType.dot) return false;

    final member = index + 2 < tokens.length ? tokens[index + 2] : null;
    if (member == null || member.type != TokenType.identifier) return false;
    final afterMember = index + 3 < tokens.length ? tokens[index + 3] : null;
    if (afterMember != null && _isWriteOperator(afterMember)) return false;
  }
  return true;
}

bool _isWriteOperator(Token token) {
  return switch (token.type) {
    TokenType.assign ||
    TokenType.plusAssign ||
    TokenType.minusAssign ||
    TokenType.multiplyAssign ||
    TokenType.divideAssign ||
    TokenType.moduloAssign ||
    TokenType.exponentAssign ||
    TokenType.andAssign ||
    TokenType.orAssign ||
    TokenType.nullishCoalescingAssign ||
    TokenType.bitwiseAndAssign ||
    TokenType.bitwiseOrAssign ||
    TokenType.bitwiseXorAssign ||
    TokenType.leftShiftAssign ||
    TokenType.rightShiftAssign ||
    TokenType.unsignedRightShiftAssign ||
    TokenType.increment ||
    TokenType.decrement => true,
    _ => false,
  };
}

/// 旧式写法可识别的两种外层包裹形态。
enum _LegacyShape { jsonParse, stringWrapper }

/// 语法树判定：外层包裹 + 唯一实参恰为 `java.ajax(...)` 调用。
_LegacyShape? _detectLegacyShape(Expression expression) {
  if (expression is! CallExpression || expression.arguments.length != 1) {
    return null;
  }
  final argument = expression.arguments.single;
  if (!_isJavaAjaxCall(argument)) return null;

  final callee = expression.callee;
  if (callee is IdentifierExpression) {
    return callee.name == 'String' ? _LegacyShape.stringWrapper : null;
  }
  if (callee is MemberExpression &&
      !callee.computed &&
      _isIdentifier(callee.object, 'JSON') &&
      _isIdentifier(callee.property, 'parse')) {
    return _LegacyShape.jsonParse;
  }
  return null;
}

/// `java.ajax(...)`：非计算成员访问，对象与属性均为固定标识符。
bool _isJavaAjaxCall(Expression expression) =>
    _javaAjaxHost(expression) != null;

/// `java.ajax(...)` 中的 `java` 标识符节点。
IdentifierExpression? _javaAjaxHost(Expression expression) {
  if (expression is! CallExpression) return null;
  final callee = expression.callee;
  if (callee is! MemberExpression || callee.computed) return null;
  if (!_isIdentifier(callee.property, 'ajax')) return null;
  final object = callee.object;
  return object is IdentifierExpression && object.name == 'java'
      ? object
      : null;
}

bool _isIdentifier(Expression expression, String name) =>
    expression is IdentifierExpression && expression.name == name;

int _skipWhitespace(String source, int index) {
  var cursor = index;
  while (cursor < source.length) {
    final char = source[cursor];
    if (char != ' ' && char != '\t' && char != '\n' && char != '\r') break;
    cursor++;
  }
  return cursor;
}
