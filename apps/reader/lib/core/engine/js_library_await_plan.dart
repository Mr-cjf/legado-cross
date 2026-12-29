/// 内联函数库的有限单次 await 传播；只解析，不执行，不重放来源代码。
library;

import 'package:js_interpreter/js_interpreter.dart';

enum LibraryAwaitStatus { unchanged, rewritten, rejected }

class LibraryAwaitPlan {
  const LibraryAwaitPlan._(
    this.status,
    this.code,
    this.asyncNames,
    this.diagnostic, {
    this.scriptLine,
    this.scriptCol,
  });

  final LibraryAwaitStatus status;
  final String? code;

  /// 被转换的顶层导出名；不包含嵌套闭包的局部名称。
  final Set<String> asyncNames;

  /// 固定诊断码，绝不携带来源片段或解析器异常。
  final String? diagnostic;
  final int? scriptLine;
  final int? scriptCol;
}

/// 调用方必须向上传递此异常，不能把规划拒绝当作空取值成功。
class LibraryAwaitRejected implements Exception {
  const LibraryAwaitRejected(
    this.diagnostic, {
    this.scriptLine,
    this.scriptCol,
  });
  final String diagnostic;
  final int? scriptLine;
  final int? scriptCol;

  @override
  String toString() => diagnostic;
}

/// 必须在原有同步声明预检通过之后使用；不是放宽任意 async 输入的入口。
LibraryAwaitPlan planLibraryAwait(String source, Iterable<String> entryNames) {
  try {
    return _Planner(source).plan(entryNames);
  } catch (_) {
    return const LibraryAwaitPlan._(
      LibraryAwaitStatus.rejected,
      null,
      <String>{},
      'JS_LIB_AWAIT_STATIC_ANALYSIS',
    );
  }
}

class _Binding {
  _Binding({this.target});
  final _Function? target;
  final List<(Expression, _Scope)> values = [];
}

class _Scope {
  _Scope(this.parent, {this.functionBoundary = false});
  final _Scope? parent;
  final bool functionBoundary;
  final Map<String, _Binding> bindings = {};
  (int, int)? range;

  _Binding? lookup(String name) => bindings[name] ?? parent?.lookup(name);

  _Scope get variableScope =>
      functionBoundary ? this : parent?.variableScope ?? this;
}

typedef _AliasEscapeSite = ({int? line, int? col, String kind});

class _Function {
  _Function(this.node, this.parent) {
    scope = _Scope(parent?.bodyScope, functionBoundary: true);
    bodyScope = _Scope(scope);
  }
  final FunctionDeclaration node;
  final _Function? parent;
  late final _Scope scope;
  late final _Scope bodyScope;
  final Map<ASTNode, _Scope> scopes = {};
  final List<(IdentifierExpression, Expression)> aliasWrites = [];
  final Map<String, _Function> children = {};
  final Set<String> bindings = {};
  final List<CallExpression> calls = [];
  final List<IdentifierExpression> references = [];
  final Map<IdentifierExpression, _Binding> hostInitializers = {};
  final List<MemberExpression> members = [];
  final List<Expression> writes = [];
  final Map<CallExpression, _Function> edges = {};
  final Set<_Function> escapes = {};
  _AliasEscapeSite? escapeSite;
  _AliasEscapeSite? aliasHazardSite;
  final Set<CallExpression> seeds = {};
  final Set<String> mappingEscapes = {};
  String? hazard;
  bool usesMapping = false;
  bool potentialSeed = false;
  bool opaque = false;
  bool dynamicLibraryLookup = false;
}

class _Planner {
  _Planner(this.source);
  final String source;
  late List<Token> tokens;
  final Map<int, int> pairs = {};
  final Map<String, _Function> exports = {};
  final Set<String> topBindings = {};
  final List<_Function> functions = [];

  LibraryAwaitPlan _unchanged() => LibraryAwaitPlan._(
    LibraryAwaitStatus.unchanged,
    source,
    const <String>{},
    null,
  );

  LibraryAwaitPlan _reject(String code, {_AliasEscapeSite? site}) =>
      LibraryAwaitPlan._(
        LibraryAwaitStatus.rejected,
        null,
        const <String>{},
        code,
        scriptLine: site?.line,
        scriptCol: site?.col,
      );

  LibraryAwaitPlan plan(Iterable<String> entries) {
    final program = JSParser.parseString(source);
    tokens = JSLexer(source).tokenize();
    _pairTokens();
    for (final statement in program.body) {
      if (statement is FunctionDeclaration) {
        // 与库包装相同：同一词法层级按最后声明解析。
        exports[statement.id.name] = _Function(statement, null);
      } else if (statement is VariableDeclaration) {
        for (final declaration in statement.declarations) {
          if (declaration.id is IdentifierPattern) {
            topBindings.add((declaration.id as IdentifierPattern).name);
          }
        }
      }
    }
    for (final function in exports.values) {
      _discover(function);
    }
    for (final function in functions) {
      for (final parameter in function.node.params) {
        _scan(parameter.defaultValue, function);
      }
      _scan(function.node.body, function);
    }
    // 所有声明（包括后置声明）收集完再解析，不能让扫描顺序改变遮蔽。
    for (final function in functions) {
      for (final (left, right) in function.aliasWrites) {
        final scope = function.scopes[left]!;
        scope.lookup(left.name)?.values.add((right, scope));
      }
    }
    for (final function in functions) {
      _link(function);
      if (function.opaque) _linkOpaque(function);
    }

    final roots = <_Function>{};
    for (final name in entries) {
      final function = exports[name];
      if (function != null) roots.add(function);
    }
    final reachable = <_Function>{};
    void reach(_Function function) {
      if (!reachable.add(function)) return;
      for (final target in function.edges.values) {
        reach(target);
      }
      for (final target in function.escapes) {
        reach(target);
      }
    }

    for (final root in roots) {
      reach(root);
    }
    final affected = reachable
        .where((f) => f.seeds.isNotEmpty || f.potentialSeed)
        .toSet();
    var changed = true;
    while (changed) {
      changed = false;
      for (final function in reachable) {
        if (function.edges.values.any(affected.contains) ||
            function.escapes.any(affected.contains)) {
          if (affected.add(function)) changed = true;
        }
      }
    }
    final affectedRoots = roots.where(affected.contains).toSet();
    if (affectedRoots.isEmpty) return _unchanged();

    // 无种子入口不参加严格检查，避免无关动态库函数破坏旧可用源。
    reachable.clear();
    for (final root in affectedRoots) {
      reach(root);
    }
    for (final root in affectedRoots) {
      // 入口按零实参调用；普通 Identifier 形参在零实参时等价为 undefined。
      // 默认值、解构与 rest 仍固定拒绝，避免改变参数初始化或求值。
      if (root.node.params.any(
        (parameter) =>
            parameter.name == null ||
            parameter.isDestructuring ||
            parameter.defaultValue != null ||
            parameter.isRest,
      )) {
        return _reject('JS_LIB_AWAIT_ENTRY_ARITY');
      }
    }
    final protected = <String>{'java', 'Packages', ...exports.keys};
    if (topBindings.contains('java') || topBindings.contains('Packages')) {
      return _reject('JS_LIB_AWAIT_SHADOWED_BINDING');
    }
    for (final function in reachable) {
      if (function.hazard != null) {
        return _reject(
          function.hazard!,
          site: function.hazard == 'JS_LIB_AWAIT_ALIAS_ESCAPE'
              ? function.aliasHazardSite
              : null,
        );
      }
      if (function.node is AsyncFunctionDeclaration ||
          function.node.isGenerator) {
        return _reject('JS_LIB_AWAIT_SOURCE_ASYNC');
      }
      // 简单参数/局部绑定也不得遮蔽其可见的函数或固定宿主。
      final visible = <String>{...protected};
      for (_Function? scope = function; scope != null; scope = scope.parent) {
        visible.addAll(scope.children.keys);
      }
      if (function.bindings.any(visible.contains)) {
        return _reject('JS_LIB_AWAIT_SHADOWED_BINDING');
      }
      if (function.escapes.isNotEmpty) {
        return _reject('JS_LIB_AWAIT_ALIAS_ESCAPE', site: function.escapeSite);
      }
      for (final write in function.writes) {
        final root = _root(write);
        if (root is ThisExpression ||
            root is IdentifierExpression && visible.contains(root.name)) {
          return _reject('JS_LIB_AWAIT_REASSIGNMENT');
        }
      }
    }

    // this 只有映射入口和 this.name() 边可以证明；裸调用不得冒充映射 receiver。
    for (final function in reachable) {
      if (!function.usesMapping) continue;
      if (function.parent != null) {
        return _reject('JS_LIB_AWAIT_DYNAMIC_RECEIVER');
      }
      for (final caller in reachable) {
        for (final edge in caller.edges.entries) {
          if (edge.value == function && !_isThisCall(edge.key)) {
            return _reject('JS_LIB_AWAIT_DYNAMIC_RECEIVER');
          }
        }
      }
    }
    // 所有潜在递归都固定拒绝，不依赖运行时深度或重放探测。
    final visiting = <_Function>{};
    final visited = <_Function>{};
    bool cycle(_Function function) {
      if (visiting.contains(function)) return true;
      if (!visited.add(function)) return false;
      visiting.add(function);
      for (final next in function.edges.values) {
        if (cycle(next)) return true;
      }
      visiting.remove(function);
      return false;
    }

    if (affectedRoots.any(cycle)) return _reject('JS_LIB_AWAIT_RECURSION');

    final inserts = <int, String>{};
    void insert(int offset, String value) {
      if (inserts.containsKey(offset)) {
        throw const FormatException('JS_LIB_AWAIT_AMBIGUOUS_LOCATION');
      }
      inserts[offset] = value;
    }

    for (final function in affected) {
      if (!reachable.contains(function)) continue;
      final start = _tokenAt(function.node);
      if (tokens[start].lexeme != 'function') {
        return _reject('JS_LIB_AWAIT_AMBIGUOUS_LOCATION');
      }
      insert(tokens[start].start, 'async ');
      for (final call in function.calls) {
        if (!function.seeds.contains(call) &&
            !affected.contains(function.edges[call])) {
          continue;
        }
        final range = _callRange(call);
        insert(range.$1, '(await ');
        insert(range.$2, ')');
      }
    }
    var code = source;
    final offsets = inserts.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final offset in offsets) {
      code = code.replaceRange(offset, offset, inserts[offset]!);
    }
    // 仅用 token 原区间插入；重解析验证，不从 AST.toString() 重建源码。
    JSParser.parseString(code);
    return LibraryAwaitPlan._(
      LibraryAwaitStatus.rewritten,
      code,
      Set<String>.unmodifiable(
        exports.entries
            .where((entry) => affected.contains(entry.value))
            .map((entry) => entry.key),
      ),
      null,
    );
  }

  void _discover(_Function function) {
    functions.add(function);
    for (final parameter in function.node.params) {
      final name = parameter.name;
      if (name == null || parameter.defaultValue != null || parameter.isRest) {
        function.hazard = 'JS_LIB_AWAIT_UNSUPPORTED_BINDING';
      }
      if (name != null) {
        function.bindings.add(name.name);
        function.scope.bindings[name.name] = _Binding();
      }
    }
    for (final statement in function.node.body.body) {
      if (statement is FunctionDeclaration) {
        function.children[statement.id.name] = _Function(statement, function);
      }
    }
    for (final child in function.children.values) {
      function.bodyScope.bindings[child.node.id.name] = _Binding(target: child);
      _discover(child);
    }
  }

  _Function? _resolve(_Scope scope, String name) {
    final binding = scope.lookup(name);
    if (binding != null) return binding.target;
    if (topBindings.contains(name)) return null;
    return exports[name];
  }

  /// 只保留固定宿主及简单变量/赋值链来源；来源有分歧也不猜测执行结果。
  Set<String> _hostPaths(
    Expression expression,
    _Scope scope, [
    Set<_Binding>? visiting,
  ]) {
    if (expression is IdentifierExpression) {
      return _hostNamePaths(expression.name, scope, visiting);
    }
    if (expression is MemberExpression &&
        !expression.computed &&
        expression.property is IdentifierExpression) {
      final member = (expression.property as IdentifierExpression).name;
      return {
        for (final path in _hostPaths(expression.object, scope, visiting))
          '$path.$member',
      };
    }
    if (expression is ConditionalExpression) {
      return {
        ..._hostPaths(expression.consequent, scope, visiting),
        ..._hostPaths(expression.alternate, scope, visiting),
      };
    }
    return {};
  }

  Set<String> _hostNamePaths(
    String name,
    _Scope scope, [
    Set<_Binding>? visiting,
  ]) {
    final binding = scope.lookup(name);
    if (binding == null) {
      return !topBindings.contains(name) &&
              (name == 'java' || name == 'Packages')
          ? {name}
          : {};
    }
    final seen = visiting ?? <_Binding>{};
    if (!seen.add(binding)) return {};
    final paths = <String>{};
    for (final (value, origin) in binding.values) {
      paths.addAll(_hostPaths(value, origin, seen));
    }
    seen.remove(binding);
    return paths;
  }

  void _link(_Function function) {
    final directCallees = <IdentifierExpression>{};
    for (final call in function.calls) {
      final callee = call.callee;
      final path = _path(callee);
      final scope = function.scopes[call]!;
      final hostPaths = _hostPaths(callee, scope);
      if (hostPaths.any(_isSeedPath)) {
        if (_isSeedPath(path) &&
            hostPaths.length == 1 &&
            hostPaths.single == path) {
          function.seeds.add(call);
        } else {
          function.potentialSeed = true;
          function.hazard = 'JS_LIB_AWAIT_HOST_ESCAPE';
        }
      } else if (callee is IdentifierExpression) {
        directCallees.add(callee);
        final target = _resolve(scope, callee.name);
        if (target != null) function.edges[call] = target;
        if (scope.lookup(callee.name) != null && target == null) {
          function.hazard = 'JS_LIB_AWAIT_DYNAMIC_CALLEE';
        }
      } else if (_isThisCall(call)) {
        function.usesMapping = true;
        final member = callee as MemberExpression;
        final target = exports[(member.property as IdentifierExpression).name];
        if (target != null) {
          function.edges[call] = target;
        } else {
          function.hazard = 'JS_LIB_AWAIT_DYNAMIC_RECEIVER';
        }
      } else if (path == null) {
        function.hazard = 'JS_LIB_AWAIT_DYNAMIC_RECEIVER';
      }
      if (path == 'eval' ||
          path == 'Function' ||
          path?.endsWith('.eval') == true ||
          path?.endsWith('.call') == true ||
          path?.endsWith('.apply') == true ||
          path?.endsWith('.bind') == true) {
        function.hazard = 'JS_LIB_AWAIT_DYNAMIC_EVAL_OR_ALIAS';
        function.dynamicLibraryLookup = true;
      }
    }
    for (final member in function.members) {
      if (_hostPaths(member, function.scopes[member]!).any(_isSeedPath)) {
        function.potentialSeed = true;
        function.hazard = 'JS_LIB_AWAIT_HOST_ESCAPE';
      }
    }
    for (final reference in function.references) {
      if (directCallees.contains(reference)) continue;
      final scope = function.scopes[reference]!;
      final target = _resolve(scope, reference.name);
      final binding = function.hostInitializers[reference];
      final paths = _hostPaths(reference, scope);
      // 只豁免绑定记录证明的固定宿主初始化引用，不豁免后续使用。
      if (target == null &&
          binding != null &&
          binding.values.length == 1 &&
          identical(binding.values.single.$1, reference) &&
          paths.length == 1 &&
          paths.single == reference.name &&
          !functions.any(
            (owner) => owner.writes.any(
              (write) =>
                  write is IdentifierExpression &&
                  identical(owner.scopes[write]?.lookup(write.name), binding),
            ),
          )) {
        continue;
      }
      if (target != null) {
        function.escapes.add(target);
        // 仅在确实建立 escape 边时记录；不借用函数声明或其他引用的位置。
        function.escapeSite ??= (
          line: reference.line,
          col: reference.column,
          kind: 'function_reference',
        );
      }
      if (reference.name == 'java' ||
          reference.name == 'Packages' ||
          reference.name == 'eval' ||
          reference.name == 'Function') {
        function.hazard = 'JS_LIB_AWAIT_HOST_ESCAPE';
      }
    }
    for (final name in function.mappingEscapes) {
      final target = exports[name];
      if (target != null) function.escapes.add(target);
    }
    if (function.dynamicLibraryLookup) {
      function.escapes.addAll(exports.values);
    }
  }

  /// 不支持的 AST 结构可能隐藏调用。只用词法 token 发现潜在依赖并拒绝，
  /// 不对其做猜测性改写，也不扫描不相连的顶层函数或字符串内容。
  void _linkOpaque(_Function function) {
    final start = _tokenAt(function.node.body);
    final end = pairs[start];
    if (end == null) throw const FormatException();
    final excluded = <(int, int)>[];
    for (final statement in function.node.body.body) {
      if (statement is FunctionDeclaration) {
        final begin = _tokenAt(statement);
        final body = _tokenAt(statement.body);
        final finish = pairs[body];
        if (finish == null) throw const FormatException();
        excluded.add((begin, finish));
      }
    }
    for (var index = start; index <= end; index++) {
      if (excluded.any((range) => index >= range.$1 && index <= range.$2)) {
        continue;
      }
      final token = tokens[index];
      if (token.type != TokenType.identifier || token.hasUnicodeEscape) {
        continue;
      }
      var scope = function.bodyScope;
      var width = end - start + 1;
      for (final candidate in function.scopes.values) {
        final range = candidate.range;
        if (range != null &&
            index >= range.$1 &&
            index <= range.$2 &&
            range.$2 - range.$1 < width) {
          scope = candidate;
          width = range.$2 - range.$1;
        }
      }
      for (final entry in function.scopes.entries) {
        if (entry.key.line == token.line && entry.key.column == token.column) {
          scope = entry.value;
          break;
        }
      }
      final target = _resolve(scope, token.lexeme);
      if (target != null) function.escapes.add(target);
      final origins = _hostNamePaths(token.lexeme, scope);
      if (origins.isNotEmpty) {
        final parts = <String>[];
        var cursor = index + 1;
        while (cursor + 1 <= end &&
            tokens[cursor].type == TokenType.dot &&
            tokens[cursor + 1].type == TokenType.identifier) {
          parts.add(tokens[cursor + 1].lexeme);
          cursor += 2;
        }
        if (origins.any(
          (origin) => _isSeedPath([origin, ...parts].join('.')),
        )) {
          function.potentialSeed = true;
        }
      }
    }
  }

  void _scan(ASTNode? node, _Function function, [_Scope? lexicalScope]) {
    if (node == null) return;
    var scope = lexicalScope ?? function.scope;
    function.scopes[node] = scope;
    void scan(ASTNode? child) => _scan(child, function, scope);
    void many(Iterable<ASTNode?> children) {
      for (final child in children) {
        scan(child);
      }
    }

    if (node is BlockStatement) {
      scope = identical(node, function.node.body)
          ? function.bodyScope
          : _Scope(scope);
      final start = _tokenAt(node);
      final end = pairs[start];
      if (end == null) throw const FormatException();
      scope.range = (start, end);
      function.scopes[node] = scope;
      many(node.body);
    } else if (node is FunctionDeclaration) {
      if (!function.children.values.any(
        (child) => identical(child.node, node),
      )) {
        // 被最后声明覆盖的同层旧声明不执行，也不分析旧函数体。
        if (function.node.body.body.contains(node)) return;
        scope.bindings.putIfAbsent(node.id.name, _Binding.new);
        function.hazard = 'JS_LIB_AWAIT_BLOCK_FUNCTION';
        // 块内函数虽不改写，其参数和 var 也不能泄漏到声明所在块。
        scope = _Scope(scope, functionBoundary: true);
        for (final parameter in node.params) {
          final name = parameter.name;
          if (name != null) scope.bindings[name.name] = _Binding();
        }
        for (final parameter in node.params) {
          scan(parameter.defaultValue);
        }
        scan(node.body);
      }
    } else if (node is FunctionExpression || node is ArrowFunctionExpression) {
      function.hazard = 'JS_LIB_AWAIT_DYNAMIC_CLOSURE';
      scope = _Scope(scope, functionBoundary: true);
      final parameters = node is FunctionExpression
          ? node.params
          : (node as ArrowFunctionExpression).params;
      for (final parameter in parameters) {
        final name = parameter.name;
        if (name != null) scope.bindings[name.name] = _Binding();
      }
      // 先收齐参数，再扫描默认值，保持整组参数的词法遮蔽。
      for (final parameter in parameters) {
        scan(parameter.defaultValue);
      }
      if (node is FunctionExpression) scan(node.body);
      if (node is ArrowFunctionExpression && node.body is ASTNode) {
        scan(node.body as ASTNode);
      }
    } else if (node is ExpressionStatement) {
      scan(node.expression);
    } else if (node is VariableDeclaration) {
      for (final declaration in node.declarations) {
        final id = declaration.id;
        if (id is IdentifierPattern) {
          function.bindings.add(id.name);
          final owner = node.kind == 'var' ? scope.variableScope : scope;
          final binding = owner.bindings.putIfAbsent(id.name, _Binding.new);
          function.scopes[id] = scope;
          if (declaration.init != null) {
            binding.values.add((declaration.init!, scope));
            if (declaration.init is IdentifierExpression) {
              function.hostInitializers[declaration.init
                      as IdentifierExpression] =
                  binding;
            }
          }
        } else {
          function.hazard = 'JS_LIB_AWAIT_UNSUPPORTED_BINDING';
        }
        scan(declaration.init);
      }
    } else if (node is CallExpression) {
      function.calls.add(node);
      // 固定成员链由 _link 连同别名来源检查，不能因跳过 receiver 而漏种子。
      if (_path(node.callee) == null && !_isThisCall(node)) {
        scan(node.callee);
      } else if (node.callee is IdentifierExpression) {
        scan(node.callee);
      }
      many(node.arguments);
    } else if (node is IdentifierExpression) {
      function.references.add(node);
    } else if (node is ThisExpression) {
      function.hazard = 'JS_LIB_AWAIT_ALIAS_ESCAPE';
      function.aliasHazardSite ??= (
        line: node.line,
        col: node.column,
        kind: 'mapping_receiver',
      );
      function.dynamicLibraryLookup = true;
    } else if (node is MemberExpression) {
      function.members.add(node);
      if (node.object is ThisExpression) {
        function.hazard = 'JS_LIB_AWAIT_ALIAS_ESCAPE';
        function.aliasHazardSite ??= (
          line: node.line,
          col: node.column,
          kind: 'mapping_member',
        );
        if (!node.computed && node.property is IdentifierExpression) {
          function.mappingEscapes.add(
            (node.property as IdentifierExpression).name,
          );
          return;
        }
      }
      scan(node.object);
      if (node.computed) scan(node.property);
    } else if (node is AssignmentExpression) {
      function.writes.add(node.left);
      if (node.left is IdentifierExpression) {
        function.aliasWrites.add((
          node.left as IdentifierExpression,
          node.right,
        ));
      }
      scan(node.left);
      scan(node.right);
    } else if (node is UnaryExpression) {
      if (node.operator == '++' ||
          node.operator == '--' ||
          node.operator == 'delete') {
        function.writes.add(node.operand);
      }
      scan(node.operand);
    } else if (node is BinaryExpression) {
      scan(node.left);
      scan(node.right);
    } else if (node is ConditionalExpression) {
      scan(node.test);
      scan(node.consequent);
      scan(node.alternate);
    } else if (node is NullishCoalescingExpression) {
      scan(node.left);
      scan(node.right);
    } else if (node is SequenceExpression) {
      many(node.expressions);
    } else if (node is ArrayExpression) {
      many(node.elements);
    } else if (node is ObjectExpression) {
      for (final property in node.properties) {
        if (property is ObjectProperty) {
          if (property.computed) scan(property.key);
          scan(property.value);
        } else if (property is ASTNode) {
          scan(property);
        } else {
          function.hazard = 'JS_LIB_AWAIT_UNSUPPORTED_NODE';
        }
      }
    } else if (node is SpreadElement) {
      scan(node.argument);
    } else if (node is IfStatement) {
      scan(node.test);
      scan(node.consequent);
      scan(node.alternate);
    } else if (node is WhileStatement) {
      scan(node.test);
      scan(node.body);
    } else if (node is DoWhileStatement) {
      scan(node.body);
      scan(node.test);
    } else if (node is ForStatement) {
      scope = _Scope(scope);
      scan(node.init);
      scan(node.test);
      scan(node.update);
      scan(node.body);
    } else if (node is ForInStatement) {
      scope = _Scope(scope);
      scan(node.left);
      scan(node.right);
      scan(node.body);
      if (node.left is Expression) function.writes.add(node.left as Expression);
    } else if (node is ForOfStatement) {
      scope = _Scope(scope);
      scan(node.left);
      scan(node.right);
      scan(node.body);
      if (node.left is Expression) function.writes.add(node.left as Expression);
    } else if (node is ReturnStatement) {
      // 子调用本身包 (await ...)，包括 return，保证 finally 不抢先执行。
      scan(node.argument);
    } else if (node is ThrowStatement) {
      scan(node.argument);
    } else if (node is TryStatement) {
      scan(node.block);
      scan(node.handler);
      scan(node.finalizer);
    } else if (node is CatchClause) {
      scope = _Scope(scope);
      if (node.param != null) {
        function.bindings.add(node.param!.name);
        scope.bindings[node.param!.name] = _Binding();
      }
      if (node.paramPattern != null) {
        function.hazard = 'JS_LIB_AWAIT_UNSUPPORTED_BINDING';
      }
      scan(node.body);
    } else if (node is SwitchStatement) {
      scan(node.discriminant);
      scope = _Scope(scope);
      many(node.cases);
    } else if (node is SwitchCase) {
      scan(node.test);
      many(node.consequent);
    } else if (node is LabeledStatement) {
      scan(node.body);
    } else if (node is AwaitExpression) {
      function.hazard = 'JS_LIB_AWAIT_SOURCE_ASYNC';
      scan(node.argument);
    } else if (node is TemplateLiteralExpression) {
      if (node.expressions.isNotEmpty) {
        // 插值表达式的位置不是原 token 流的可靠区间，不在模板内插入 await。
        function.hazard = 'JS_LIB_AWAIT_AMBIGUOUS_LOCATION';
        many(node.expressions);
      }
    } else if (node is TaggedTemplateExpression) {
      function.hazard = 'JS_LIB_AWAIT_DYNAMIC_CALLEE';
      scan(node.tag);
      scan(node.quasi);
    } else if (node is OptionalChainingExpression) {
      function.hazard = 'JS_LIB_AWAIT_DYNAMIC_RECEIVER';
      scan(node.object);
      scan(node.property);
    } else if (node is WithStatement) {
      function.hazard = 'JS_LIB_AWAIT_DYNAMIC_RECEIVER';
      scan(node.object);
      scan(node.body);
    } else if (node is NewExpression) {
      if (_path(node.callee) == 'Function') {
        function.hazard = 'JS_LIB_AWAIT_DYNAMIC_EVAL_OR_ALIAS';
        function.dynamicLibraryLookup = true;
      }
      scan(node.callee);
      many(node.arguments);
    } else if (node is! LiteralExpression &&
        node is! RegexLiteralExpression &&
        node is! EmptyStatement &&
        node is! BreakStatement &&
        node is! ContinueStatement) {
      // 未实现遍历的节点不能悄悄隐藏种子：仅候选路径内作 token 安全兜底。
      function.hazard = 'JS_LIB_AWAIT_UNSUPPORTED_NODE';
      function.opaque = true;
    }
  }

  int _tokenAt(ASTNode node) {
    final matches = <int>[];
    for (var index = 0; index < tokens.length; index++) {
      final token = tokens[index];
      if (token.line == node.line && token.column == node.column) {
        matches.add(index);
      }
    }
    if (matches.length != 1 || tokens[matches.single].hasUnicodeEscape) {
      throw const FormatException('JS_LIB_AWAIT_AMBIGUOUS_LOCATION');
    }
    return matches.single;
  }

  void _pairTokens() {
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
        if (stack.isEmpty) throw const FormatException();
        final open = stack.removeLast();
        final expected = switch (tokens[open].type) {
          TokenType.leftParen => TokenType.rightParen,
          TokenType.leftBracket => TokenType.rightBracket,
          _ => TokenType.rightBrace,
        };
        if (type != expected) throw const FormatException();
        pairs[open] = index;
      }
    }
    if (stack.isNotEmpty) throw const FormatException();
  }

  (int, int) _callRange(CallExpression call) {
    final parts =
        _path(call.callee)?.split('.') ??
        (_isThisCall(call)
            ? <String>[
                'this',
                ((call.callee as MemberExpression).property
                        as IdentifierExpression)
                    .name,
              ]
            : null);
    if (parts == null) throw const FormatException();
    final start = _tokenAt(call);
    var cursor = start;
    for (var part = 0; part < parts.length; part++) {
      if (part > 0) {
        if (tokens[cursor++].type != TokenType.dot) {
          throw const FormatException();
        }
      }
      final token = tokens[cursor++];
      if (token.hasUnicodeEscape ||
          token.lexeme != parts[part] ||
          source.substring(token.start, token.end) != parts[part]) {
        throw const FormatException();
      }
    }
    if (tokens[cursor].type != TokenType.leftParen || pairs[cursor] == null) {
      throw const FormatException();
    }
    return (tokens[start].start, tokens[pairs[cursor]!].end);
  }
}

String? _path(Expression expression) {
  if (expression is IdentifierExpression) return expression.name;
  if (expression is MemberExpression &&
      !expression.computed &&
      expression.property is IdentifierExpression) {
    final parent = _path(expression.object);
    if (parent != null) {
      return '$parent.${(expression.property as IdentifierExpression).name}';
    }
  }
  return null;
}

Expression _root(Expression expression) =>
    expression is MemberExpression ? _root(expression.object) : expression;

bool _isThisCall(CallExpression call) {
  final callee = call.callee;
  return callee is MemberExpression &&
      !callee.computed &&
      callee.object is ThisExpression &&
      callee.property is IdentifierExpression;
}

bool _isSeedPath(String? path) =>
    path == 'java.ajax' ||
    path == 'java.connect' ||
    path == 'java.post' ||
    path == 'java.get' ||
    path == 'Packages.java.lang.Thread.sleep';
