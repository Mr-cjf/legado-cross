/// 旧式同步宿主写法的 `await` 注入器。
///
/// 只识别以下旧式形态，且必须由 [JSParser] 语法树确证：
///
/// - 单个表达式语句：`JSON.parse(java.ajax(...))`、`String(java.ajax(...))`；
/// - 顶层语句：`let/var/const value = java.ajax(...);` 或
///   `value = java.ajax(...);`，且该语句之后还有其他顶层语句。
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

  final Program program;
  try {
    program = JSParser.parseString(script);
  } catch (_) {
    return script;
  }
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

/// 顶层声明/赋值语句的受限扩展。
///
/// 只在以下条件全部成立时，按 `java` token 的准确起始区间插入 `await`：
/// 语句是 `let/var/const value = java.ajax(...);`（单一声明、标识符绑定）
/// 或 `value = java.ajax(...);`（标识符直赋），其后还有其他顶层语句，且
/// 整个脚本中 `java` 宿主未被遮蔽、重赋或成员改写。其余情况原样返回。
String _adaptLegacyTopLevelAssignments(String script, Program program) {
  final candidates = <IdentifierExpression>[];
  for (var index = 0; index < program.body.length; index++) {
    final host = _legacyAssignmentHost(program.body[index]);
    if (host == null) continue;
    if (!_hasFollowingStatement(program.body, index)) continue;
    candidates.add(host);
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

/// 从顶层声明或直赋语句中取出 `java.ajax(...)` 的 `java` 标识符节点。
IdentifierExpression? _legacyAssignmentHost(Statement statement) {
  if (statement is VariableDeclaration) {
    if (statement.kind != 'let' &&
        statement.kind != 'var' &&
        statement.kind != 'const') {
      return null;
    }
    if (statement.declarations.length != 1) return null;
    final declaration = statement.declarations.single;
    if (declaration.id is! IdentifierPattern) return null;
    final initializer = declaration.init;
    return initializer == null ? null : _javaAjaxHost(initializer);
  }
  if (statement is ExpressionStatement) {
    final expression = statement.expression;
    if (expression is! AssignmentExpression || expression.operator != '=') {
      return null;
    }
    if (expression.left is! IdentifierExpression) return null;
    return _javaAjaxHost(expression.right);
  }
  return null;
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
