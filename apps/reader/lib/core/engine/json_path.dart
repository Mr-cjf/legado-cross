import '../contracts/rule_engine.dart';

/// Legado `@Json:` 规则使用的 JSONPath 子集实现（纯 Dart，无额外依赖）。
///
/// 支持子集（来源等级标注）：
/// - `$` 根、`$.a.b`、`$['a']`、`$["a"]`、`$[0]`、`$[-1]`
///   （Jayway README 明确）
/// - `$.*` / `$[*]` 通配、`$..a` 递归下降（按 key）、`$..*`
///   （Jayway README 明确）
/// - `$[0,1]` / `$['a','b']` 并集、`$[start:end]` 切片（含负索引 `[-1:]`；
///   Jayway README 明确。带步长的切片 `[1:5:2]` 未支持，报
///   `capability: jsonpath.selector`，不静默忽略 step）
/// - 过滤 `[?(...)]`：`== != < <= > >= =~`、存在性判断、`&&`/`||`；以及
///   Jayway README 列出的单词操作符 `in`、`nin`、`subsetof`、`anyof`、
///   `noneof`、`size`、`empty`（操作符名来自 Jayway README 明确；右侧列表
///   字面量 `['a','b']` 与各操作符精确语义按机制推算，未验证）
/// - `=~` 正则比较（**仅在过滤谓词 `[?(...)]` 内可用**；Jayway README 明确
///   形式为 `[?(@.name =~ /foo.*?/i)]`）：`/pattern/flags`（flags: `i` 忽略
///   大小写、`m` 多行、`s` 点含换行）是文档明确形式；右侧写引号字符串或
///   裸模式属公开资料未说明的扩展（未验证）。注意 RFC 9535 标准没有 `=~`
///   （标准用 `match()`/`search()`），`=~` 是 Jayway/Legado 方言。
/// - 路径尾部函数（Jayway README 明确列出 `min() max() avg() stddev()
///   length() sum() keys() concat(X) append(X) first() last() index(X)`）：
///   已实现 `length() min() max() avg() sum() first() last() keys()`；
///   `stddev()`、`concat(X)`、`append(X)`、`index(X)` 未实现，报
///   `capability: jsonpath.function`。min/max/avg/sum 对非数值元素的处理、
///   first/last 对对象的处理、keys() 的返回形态（单个「键列表」值）公开
///   资料未说明，为按机制推算（未验证）；Yuedu 差异文档称 Legado 支持
///   min()/max()/avg() 属第三方说法，标注为未验证。
/// - `length()`：
///   - 路径尾部 `$.list.length()` 与过滤谓词内 `@.length()` 等价（Jayway
///     README 明确函数形式；Jayway 测试 `DeepScanTest.scan_with_a_function_filter`
///     断言 `$..*[?(@.length() > 5)]` 可用）。
///   - **无括号的 `@.length` 不是数组长度**：Jayway 路径语义里它是对字段
///     `length` 的访问（取不到就是 null），只在 Goessner 的 JS 脚本表达式
///     `(@.length-1)` 内部作为 JS 属性有意义。
///   - 对列表/字符串取长度；对对象取键数量：Jayway README 只写
///     「length of an array」，对象键数属公开资料未说明（Jayway 对象键数用
///     `keys()`）；RFC 9535 的 `length()` 才明确适用 object/string/array
///     ——未验证，保留现状。
/// - 脚本表达式（方括号下标位置，Goessner 规范经典示例
///   `$.store.book[(@.length-1)].title`）：`$[(@.length-1)]`、`$[(@.length)]`、
///   `$[(0)]`，对当前节点求值，支持 `@.length` / `@.length()` 与整数加减
///   （`+n` / `-n`）。**兼容性警告**：Jayway 2.10.0 官方声明不支持脚本
///   表达式（issue #300：「Script expressions has never been supported by
///   Jayways JsonPath implementation.」；Jayway 测试 `IssuesTest.issue_114_d`
///   断言 `$..book[(@.length-1)]` 抛 `InvalidPathException`），Legado 实际
///   求值行为无法从公开非源码资料确认；本实现按 Goessner 规范支持，属超集
///   兼容——同一书源可能在本实现成功而在 Legado 报错。与 Legado 兼容的
///   可靠写法是 Jayway 明确支持的 `[-1]`、`[-1:]` 与尾部 `length()`。
///
/// 语义待验证（公开书源格式说明未给出精确规范，按实现假设处理）：
/// - 脚本表达式仅在下标位置 `[(...)]` 求值，结果当作当前节点的下标/键使用
///   （列表按整数下标，对象按字符串键）；结果越界视为无匹配。值位置的脚本
///   求值未实现。下标位置的 `(@.length)` 求值为数组长度 → 恰好越界，通常
///   选不出元素（该用法公开资料未说明）。
/// - `=~` 右侧除 `/pattern/flags` 外也接受引号字符串或裸模式（按正则处理，
///   属公开资料未说明的扩展）。
///
/// 未支持的脚本表达式、函数、过滤操作符与方括号选择器会产出
/// `E_CAPABILITY_UNSUPPORTED` 诊断（`capability` 分别为 `jsonpath.script` /
/// `jsonpath.function` / `jsonpath.operator` / `jsonpath.selector`），并返回
/// 空结果/不匹配，不会静默当作普通键名处理。
class JsonPath {
  JsonPath._();

  static List<Object?> evaluate(
    Object? root,
    String path, {
    List<String>? logs,
    List<JsDiagnostic>? diagnostics,
  }) {
    final steps = _parse(path, logs, diagnostics);
    var current = <Object?>[root];
    for (final step in steps) {
      if (current.isEmpty) return const <Object?>[];
      current = step.apply(current);
    }
    return current;
  }

  // ---------------------------------------------------------------- parsing

  static List<_JsonStep> _parse(
    String path,
    List<String>? logs,
    List<JsDiagnostic>? diagnostics,
  ) {
    final steps = <_JsonStep>[];
    final s = path.trim();
    var i = 0;
    if (s.startsWith(r'$')) {
      i = 1;
    }
    while (i < s.length) {
      final c = s[i];
      if (c == '.') {
        if (i + 1 < s.length && s[i + 1] == '.') {
          i += 2;
          if (i < s.length && s[i] == '[') {
            final close = _findBracketEnd(s, i);
            final inner = s.substring(i + 1, close).trim();
            i = close + 1;
            final names = _parseNameList(inner);
            if (names != null) {
              for (final n in names) {
                steps.add(_DescendStep(n));
              }
            }
            continue;
          }
          if (i < s.length && s[i] == '*') {
            steps.add(const _DescendWildcardStep());
            i++;
            continue;
          }
          final ident = _readIdent(s, i);
          steps.add(_DescendStep(ident.name));
          i = ident.next;
        } else {
          i++;
          if (i < s.length && s[i] == '*') {
            steps.add(const _WildcardStep());
            i++;
          } else {
            final ident = _readIdent(s, i);
            if (ident.name.isEmpty) break;
            steps.add(_stepForIdent(ident.name, logs, diagnostics));
            i = ident.next;
          }
        }
      } else if (c == '[') {
        final close = _findBracketEnd(s, i);
        final inner = s.substring(i + 1, close).trim();
        i = close + 1;
        final step = _parseBracket(inner, logs, diagnostics);
        if (step != null) steps.add(step);
      } else {
        final ident = _readIdent(s, i);
        if (ident.name.isEmpty) break;
        steps.add(_KeyStep(ident.name));
        i = ident.next;
      }
    }
    return steps;
  }

  static ({String name, int next}) _readIdent(String s, int start) {
    var i = start;
    while (i < s.length && !'.[]'.contains(s[i])) {
      i++;
    }
    return (name: s.substring(start, i).trim(), next: i);
  }

  static int _findBracketEnd(String s, int open) {
    var depth = 0;
    String? quote;
    for (var i = open; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '\'' || c == '"') {
        quote = c;
      } else if (c == '[') {
        depth++;
      } else if (c == ']') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return s.length - 1;
  }

  static _JsonStep? _parseBracket(
    String inner,
    List<String>? logs,
    List<JsDiagnostic>? diagnostics,
  ) {
    if (inner.isEmpty) return null;
    if (inner == '*') return const _WildcardStep();
    if (inner.startsWith('?(') && inner.endsWith(')')) {
      return _FilterStep(inner.substring(2, inner.length - 1), logs, diagnostics);
    }
    // 脚本表达式：`[(...)]`，对当前节点求值（结果作为下标/键）。
    if (inner.startsWith('(') && inner.endsWith(')')) {
      final script = inner.substring(1, inner.length - 1).trim();
      if (_isSupportedScriptExpr(script)) {
        return _ScriptStep(script);
      }
      _report(
        logs,
        diagnostics,
        RuleDiagnosticCode.capabilityUnsupported,
        '[jsonpath] 脚本表达式暂不支持: ($script)',
        capability: 'jsonpath.script',
      );
      return const _EmptyStep();
    }
    final names = _parseNameList(inner);
    if (names != null) return _KeysStep(names);

    // 整数下标 / 并集 / 切片
    final parts = _splitTopLevel(inner, ',');
    final indices = <int>[];
    var allInts = true;
    for (final p in parts) {
      final v = int.tryParse(p.trim());
      if (v == null) {
        allInts = false;
        break;
      }
      indices.add(v);
    }
    if (allInts && indices.isNotEmpty) return _IndexStep(indices);

    // 切片 `[start:end]`（Jayway README 明确；负索引 `[-1:]` 同样支持）。
    // 步长切片 `[start:end:step]` 与非整数边界未支持：落到下方统一报
    // `capability: jsonpath.selector`，不静默忽略 step。
    if (inner.contains(':') && !inner.contains("'") && !inner.contains('"')) {
      final seg = inner.split(':');
      if (seg.length == 2 || seg.length == 3) {
        final step = seg.length == 3 ? seg[2].trim() : '';
        final startRaw = seg[0].trim();
        final endRaw = seg[1].trim();
        final start = startRaw.isEmpty ? null : int.tryParse(startRaw);
        final end = endRaw.isEmpty ? null : int.tryParse(endRaw);
        final validBounds =
            (startRaw.isEmpty || start != null) &&
            (endRaw.isEmpty || end != null);
        if (step.isEmpty && validBounds) return _SliceStep(start, end);
      }
    }
    _report(
      logs,
      diagnostics,
      RuleDiagnosticCode.capabilityUnsupported,
      '[jsonpath] 方括号选择器暂不支持: [$inner]',
      capability: 'jsonpath.selector',
    );
    return const _EmptyStep();
  }

  /// 函数调用语法：`name()` 或 `name(args)`。
  static final RegExp _functionCall = RegExp(
    r'^([A-Za-z_$][A-Za-z0-9_$]*)\(([^()]*)\)$',
  );

  /// 已实现的零参尾部函数（Jayway README 明确列出的函数名；不含
  /// `length()`，它走 [_LengthStep]）。`stddev()` 与带参的
  /// `concat(X)`/`append(X)`/`index(X)` 未实现，报 `jsonpath.function`。
  static const Set<String> _supportedFunctions = <String>{
    'min',
    'max',
    'avg',
    'sum',
    'first',
    'last',
    'keys',
  };

  static _JsonStep _stepForIdent(
    String name,
    List<String>? logs,
    List<JsDiagnostic>? diagnostics,
  ) {
    final fn = _functionCall.firstMatch(name);
    if (fn == null) return _KeyStep(name);
    final fnName = fn.group(1)!;
    final args = fn.group(2)!.trim();
    if (args.isEmpty) {
      if (fnName == 'length') return const _LengthStep();
      if (_supportedFunctions.contains(fnName)) return _FunctionStep(fnName);
    }
    // 未支持函数必须报 `capability: jsonpath.function`，不得静默当作普通键名。
    _report(
      logs,
      diagnostics,
      RuleDiagnosticCode.capabilityUnsupported,
      '[jsonpath] 函数暂不支持: $name',
      capability: 'jsonpath.function',
    );
    return const _EmptyStep();
  }

  /// 记录一条诊断（同码同文案去重）并写入日志。
  static void _report(
    List<String>? logs,
    List<JsDiagnostic>? diagnostics,
    String code,
    String message, {
    required String capability,
  }) {
    if (logs != null && !logs.contains(message)) logs.add(message);
    if (diagnostics == null) return;
    for (final d in diagnostics) {
      if (d.code == code && d.message == message) return;
    }
    diagnostics.add(
      JsDiagnostic(code: code, message: message, capability: capability),
    );
  }

  /// 节点长度：列表/字符串取长度，对象取键数量。
  ///
  /// 来源等级：Jayway README 对 `length()` 只写「length of an array」；
  /// 对象取键数量属公开资料未说明（Jayway 对象键数用 `keys()`）；只有
  /// RFC 9535 的 `length()` 才明确适用于 object/string/array——未验证，
  /// 保留现状。
  static int? _lengthOf(Object? node) {
    if (node is List) return node.length;
    if (node is String) return node.length;
    if (node is Map) return node.length;
    return null;
  }

  // 脚本表达式（Goessner JS 脚本风格）：仅在方括号下标位置 `[(...)]` 内
  // 求值，`@` 指当前节点。此处的 `@.length` 是 JS 属性访问，合法；与路径
  // 步骤/过滤谓词位置「访问当前节点 length 字段」的语义不同。
  //
  // 兼容性警告：Jayway 2.10.0 官方声明不支持脚本表达式（issue #300），
  // Legado 实际行为无法从公开非源码资料确认；本实现按 Goessner 规范支持，
  // 属超集兼容——同一书源可能在本实现成功而在 Legado 报错。与 Legado 兼容
  // 的可靠写法是 Jayway 明确支持的 `[-1]`、`[-1:]` 与尾部 `length()`。
  //
  // 上下文区分：脚本表达式只在下标位置求值；下标位置 `(@.length)` 求值为
  // 数组长度 → 恰好越界，通常选不出元素（该用法公开资料未说明）；值位置
  // 的脚本求值未实现。
  static final RegExp _scriptLengthPattern = RegExp(
    r'^@\.length(?:\(\))?(?:\s*[+-]\s*\d+)*$',
  );

  static bool _isSupportedScriptExpr(String expr) {
    final trimmed = expr.trim();
    if (int.tryParse(trimmed) != null) return true;
    return _scriptLengthPattern.hasMatch(trimmed);
  }

  /// 求值脚本表达式（仅下标位置）：支持整数字面量、`@.length` /
  /// `@.length()` 及其 `+n` / `-n` 整数加减（按机制推算的最小可用子集，
  /// 未验证）。
  static Object? _evalScriptExpr(String expr, Object? node) {
    final trimmed = expr.trim();
    final direct = int.tryParse(trimmed);
    if (direct != null) return direct;
    final match = RegExp(
      r'^@\.length(?:\(\))?((?:\s*[+-]\s*\d+)*)$',
    ).firstMatch(trimmed);
    if (match == null) return null;
    var length = _lengthOf(node);
    if (length == null) return null;
    final terms = match.group(1) ?? '';
    for (final term in RegExp(r'([+-])\s*(\d+)').allMatches(terms)) {
      final value = int.parse(term.group(2)!);
      length = term.group(1) == '-' ? length! - value : length! + value;
    }
    return length;
  }

  static List<String>? _parseNameList(String inner) {
    final parts = _splitTopLevel(inner, ',');
    final names = <String>[];
    for (final raw in parts) {
      final p = raw.trim();
      if (p.length >= 2 &&
          ((p.startsWith("'") && p.endsWith("'")) ||
              (p.startsWith('"') && p.endsWith('"')))) {
        names.add(p.substring(1, p.length - 1));
      } else {
        return null;
      }
    }
    return names.isEmpty ? null : names;
  }

  static List<String> _splitTopLevel(String s, String sep) {
    final out = <String>[];
    final buf = StringBuffer();
    var depth = 0;
    String? quote;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        buf.write(c);
        if (c == quote) quote = null;
        continue;
      }
      if (c == '\'' || c == '"') {
        quote = c;
        buf.write(c);
      } else if (c == '(' || c == '[') {
        depth++;
        buf.write(c);
      } else if (c == ')' || c == ']') {
        depth--;
        buf.write(c);
      } else if (depth == 0 && s.startsWith(sep, i)) {
        out.add(buf.toString());
        buf.clear();
        i += sep.length - 1;
      } else {
        buf.write(c);
      }
    }
    out.add(buf.toString());
    return out;
  }
}

// ------------------------------------------------------------------ steps

sealed class _JsonStep {
  const _JsonStep();
  List<Object?> apply(List<Object?> current);
}

class _KeyStep extends _JsonStep {
  const _KeyStep(this.key);
  final String key;

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      if (node is Map && node.containsKey(key)) {
        out.add(node[key]);
      }
    }
    return out;
  }
}

class _WildcardStep extends _JsonStep {
  const _WildcardStep();

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      if (node is Map) {
        out.addAll(node.values);
      } else if (node is List) {
        out.addAll(node);
      }
    }
    return out;
  }
}

class _IndexStep extends _JsonStep {
  const _IndexStep(this.indices);
  final List<int> indices;

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      if (node is List) {
        for (final idx in indices) {
          final real = idx < 0 ? node.length + idx : idx;
          if (real >= 0 && real < node.length) out.add(node[real]);
        }
      }
    }
    return out;
  }
}

class _KeysStep extends _JsonStep {
  const _KeysStep(this.keys);
  final List<String> keys;

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      if (node is Map) {
        for (final k in keys) {
          if (node.containsKey(k)) out.add(node[k]);
        }
      }
    }
    return out;
  }
}

class _SliceStep extends _JsonStep {
  const _SliceStep(this.start, this.end);
  final int? start;
  final int? end;

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      if (node is List) {
        var s = start ?? 0;
        var e = end ?? node.length;
        if (s < 0) s = node.length + s;
        if (e < 0) e = node.length + e;
        s = s.clamp(0, node.length);
        e = e.clamp(0, node.length);
        if (s < e) out.addAll(node.sublist(s, e));
      }
    }
    return out;
  }
}

class _DescendStep extends _JsonStep {
  const _DescendStep(this.key);
  final String key;

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      _collect(node, out);
    }
    return out;
  }

  void _collect(Object? node, List<Object?> out) {
    if (node is Map) {
      if (node.containsKey(key)) out.add(node[key]);
      for (final v in node.values) {
        _collect(v, out);
      }
    } else if (node is List) {
      for (final v in node) {
        _collect(v, out);
      }
    }
  }
}

class _DescendWildcardStep extends _JsonStep {
  const _DescendWildcardStep();

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    void collect(Object? node) {
      if (node is Map) {
        for (final v in node.values) {
          out.add(v);
          collect(v);
        }
      } else if (node is List) {
        for (final v in node) {
          out.add(v);
          collect(v);
        }
      }
    }

    for (final node in current) {
      collect(node);
    }
    return out;
  }
}

class _FilterStep extends _JsonStep {
  const _FilterStep(this.expression, this.logs, this.diagnostics);
  final String expression;
  final List<String>? logs;
  final List<JsDiagnostic>? diagnostics;

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      if (node is List) {
        for (final item in node) {
          if (_evalFilter(expression, item)) out.add(item);
        }
      } else if (node is Map) {
        for (final item in node.values) {
          if (_evalFilter(expression, item)) out.add(item);
        }
      }
    }
    return out;
  }

  bool _evalFilter(String expr, Object? item) {
    final trimmed = expr.trim();
    final orParts = _splitLogical(trimmed, '||');
    if (orParts.length > 1) {
      return orParts.any((p) => _evalFilter(p, item));
    }
    final andParts = _splitLogical(trimmed, '&&');
    if (andParts.length > 1) {
      return andParts.every((p) => _evalFilter(p, item));
    }
    return _evalAtom(trimmed, item);
  }

  static List<String> _splitLogical(String s, String sep) {
    final out = <String>[];
    final buf = StringBuffer();
    String? quote;
    var depth = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        buf.write(c);
        if (c == quote) quote = null;
        continue;
      }
      if (c == '\'' || c == '"') {
        quote = c;
        buf.write(c);
      } else if (c == '(' || c == '[') {
        depth++;
        buf.write(c);
      } else if (c == ')' || c == ']') {
        depth--;
        buf.write(c);
      } else if (depth == 0 && s.startsWith(sep, i)) {
        out.add(buf.toString());
        buf.clear();
        i += sep.length - 1;
      } else {
        buf.write(c);
      }
    }
    out.add(buf.toString());
    return out;
  }

  /// 过滤谓词单词操作符（Jayway README 明确列出操作符名；右侧列表字面量
  /// `['a','b']` 与各操作符精确语义公开资料未说明，按机制推算，未验证）。
  static const Set<String> _wordOperators = <String>{
    'in',
    'nin',
    'subsetof',
    'anyof',
    'noneof',
    'size',
    'empty',
  };

  /// 在顶层（引号与括号之外）定位比较操作符。
  ///
  /// 符号操作符（`== != >= <= =~ > <`）来自 Jayway README 明确；
  /// 单词操作符要求前后为空白（如 `@.a in ['x']`）。
  static ({String op, int start, int end})? _findOperator(String s) {
    String? quote;
    var depth = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '\'' || c == '"') {
        quote = c;
        continue;
      }
      if (c == '[' || c == '(') {
        depth++;
        continue;
      }
      if (c == ']' || c == ')') {
        depth--;
        continue;
      }
      if (depth != 0) continue;
      for (final sym in const <String>['==', '!=', '>=', '<=', '=~', '>', '<']) {
        if (s.startsWith(sym, i)) {
          return (op: sym, start: i, end: i + sym.length);
        }
      }
      for (final word in const <String>[
        'subsetof',
        'anyof',
        'noneof',
        'nin',
        'in',
        'size',
        'empty',
      ]) {
        if (s.startsWith(word, i)) {
          final before = i > 0 && _isSpace(s[i - 1]);
          final afterPos = i + word.length;
          final after = afterPos == s.length || _isSpace(s[afterPos]);
          if (before && after) {
            return (op: word, start: i, end: afterPos);
          }
        }
      }
    }
    return null;
  }

  static bool _isSpace(String c) => c == ' ' || c == '\t';

  /// 是否存在顶层空白（引号与方括号之外）。
  static bool _hasTopLevelWhitespace(String s) {
    String? quote;
    var depth = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '\'' || c == '"') {
        quote = c;
      } else if (c == '[' || c == '(') {
        depth++;
      } else if (c == ']' || c == ')') {
        depth--;
      } else if (depth == 0 && _isSpace(c)) {
        return true;
      }
    }
    return false;
  }

  bool _evalAtom(String atom, Object? item) {
    final opPos = _findOperator(atom);
    if (opPos == null) {
      // 存在性判断：@.field 或 !@.field
      var expr = atom;
      var negate = false;
      if (expr.startsWith('!')) {
        negate = true;
        expr = expr.substring(1).trim();
      }
      if (expr.startsWith('@') && !_hasTopLevelWhitespace(expr)) {
        final value = _resolveOperand(expr, item);
        final exists = value != null && value != false && value != '';
        return negate ? !exists : exists;
      }
      // 含未识别操作符的表达式：报诊断，不得静默当作存在性判断/无匹配。
      JsonPath._report(
        logs,
        diagnostics,
        RuleDiagnosticCode.capabilityUnsupported,
        '[jsonpath] 过滤操作符暂不支持: $atom',
        capability: 'jsonpath.operator',
      );
      return false;
    }
    final leftRaw = atom.substring(0, opPos.start).trim();
    final op = opPos.op;
    final rightRaw = atom.substring(opPos.end).trim();
    if (!leftRaw.startsWith('@')) {
      JsonPath._report(
        logs,
        diagnostics,
        RuleDiagnosticCode.capabilityUnsupported,
        '[jsonpath] 过滤表达式暂不支持: $atom',
        capability: 'jsonpath.operator',
      );
      return false;
    }
    final left = _resolveOperand(leftRaw, item);
    if (op == '=~') {
      // `=~` 仅在过滤谓词 `[?(...)]` 内有效（Jayway README 明确）。
      return _regexMatch(left, rightRaw);
    }
    if (_wordOperators.contains(op)) {
      return _evalWordOperator(op, left, rightRaw, item);
    }
    final right = _resolveOperand(rightRaw, item);
    return _compare(left, op, right);
  }

  /// 单词操作符求值（`in nin size empty subsetof anyof noneof`）。
  ///
  /// 来源等级：操作符名来自 Jayway README 明确；右侧列表字面量 `['a','b']`
  /// 语法、左侧标量按单元素集合处理、`size` 复用 `length()` 的长度口径、
  /// `empty` 判定 null/空字符串/空列表/空对象，均属按机制推算（未验证）。
  bool _evalWordOperator(
    String op,
    Object? left,
    String rightRaw,
    Object? item,
  ) {
    if (op == 'size') {
      if (rightRaw.isEmpty) return false;
      final size = JsonPath._lengthOf(left);
      final right = _resolveOperand(rightRaw, item);
      if (size == null || right is! num) return false;
      return size == right;
    }
    if (op == 'empty') {
      final isEmpty =
          left == null ||
          (left is String && left.isEmpty) ||
          (left is List && left.isEmpty) ||
          (left is Map && left.isEmpty);
      if (rightRaw.isEmpty) return isEmpty;
      final right = _resolveOperand(rightRaw, item);
      final expect = right == true || right == 'true';
      return isEmpty == expect;
    }
    final list = _resolveList(rightRaw, item);
    if (list == null) return false;
    bool inList(Object? e) => list.any((r) => _compare(e, '==', r));
    if (op == 'in' || op == 'nin') {
      final found = left != null && inList(left);
      return op == 'in' ? found : !found;
    }
    final elements = left is List ? left : <Object?>[left];
    switch (op) {
      case 'subsetof':
        return elements.every(inList);
      case 'anyof':
        return elements.any(inList);
      case 'noneof':
        return !elements.any(inList);
      default:
        return false;
    }
  }

  /// 解析列表操作数：`['a','b']` 字面量，或求值为列表的 `@.field` 路径；
  /// 其它值按单元素集合处理（语法与语义按机制推算，未验证）。
  List<Object?>? _resolveList(String raw, Object? item) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      final inner = trimmed.substring(1, trimmed.length - 1).trim();
      if (inner.isEmpty) return const <Object?>[];
      return JsonPath._splitTopLevel(inner, ',')
          .map((p) => _resolveOperand(p, item))
          .toList();
    }
    if (trimmed.isEmpty) return null;
    final value = _resolveOperand(trimmed, item);
    if (value is List) return value;
    return <Object?>[value];
  }

  /// `=~` 正则比较（仅在过滤谓词 `[?(...)]` 内由 [_evalAtom] 调用）。
  ///
  /// 来源等级：`/pattern/flags`（flags: i/m/s）是 Jayway README 明确形式
  /// （`[?(@.name =~ /foo.*?/i)]`），且 `=~` 属 Jayway/Legado 方言而非
  /// RFC 9535 标准（标准用 `match()`/`search()`）；引号字符串与裸模式形式
  /// 属公开资料未说明的扩展（未验证，按正则处理）。
  bool _regexMatch(Object? left, String rightRaw) {
    if (left == null) return false;
    String pattern;
    var caseSensitive = true;
    var multiLine = false;
    var dotAll = false;
    if (rightRaw.startsWith('/')) {
      final last = rightRaw.lastIndexOf('/');
      if (last <= 0) {
        logs?.add('[jsonpath] 正则表达式非法: $rightRaw');
        return false;
      }
      pattern = rightRaw.substring(1, last);
      final flags = rightRaw.substring(last + 1);
      caseSensitive = !flags.contains('i');
      multiLine = flags.contains('m');
      dotAll = flags.contains('s');
    } else if ((rightRaw.startsWith("'") && rightRaw.endsWith("'")) ||
        (rightRaw.startsWith('"') && rightRaw.endsWith('"'))) {
      pattern = rightRaw.substring(1, rightRaw.length - 1);
    } else {
      pattern = rightRaw;
    }
    try {
      final reg = RegExp(
        pattern,
        caseSensitive: caseSensitive,
        multiLine: multiLine,
        dotAll: dotAll,
      );
      return reg.hasMatch(_stringify(left));
    } catch (e) {
      logs?.add('[jsonpath] 正则语法错误: $pattern -> $e');
      return false;
    }
  }

  Object? _resolveOperand(String raw, Object? item) {
    final trimmed = raw.trim();
    // 只有带括号的 `@.length()` 走 `length()` 函数（Jayway README 明确函数
    // 形式）；无括号的 `@.length` 是对字段 `length` 的访问，走下方通用路径
    // （取不到就是 null，不得兜底成数组长度）。
    if (trimmed.startsWith('@')) {
      var path = trimmed.substring(1);
      if (!path.startsWith('.') && !path.startsWith('[')) {
        path = '.$path';
      }
      final values = JsonPath.evaluate(
        item,
        '\$$path',
        logs: logs,
        diagnostics: diagnostics,
      );
      return values.isEmpty ? null : values.first;
    }
    if ((trimmed.startsWith("'") && trimmed.endsWith("'")) ||
        (trimmed.startsWith('"') && trimmed.endsWith('"'))) {
      return trimmed.substring(1, trimmed.length - 1);
    }
    if (trimmed == 'true') return true;
    if (trimmed == 'false') return false;
    if (trimmed == 'null') return null;
    final n = num.tryParse(trimmed);
    if (n != null) return n;
    return trimmed;
  }

  static bool _compare(Object? left, String op, Object? right) {
    if (op == '==' || op == '!=') {
      bool eq;
      if (left is num && right is num) {
        eq = left == right;
      } else if (left is bool || right is bool) {
        eq = left == right;
      } else {
        eq = _stringify(left) == _stringify(right);
      }
      return op == '==' ? eq : !eq;
    }
    int cmp;
    if (left is num && right is num) {
      cmp = left.compareTo(right);
    } else {
      cmp = _stringify(left).compareTo(_stringify(right));
    }
    return switch (op) {
      '>' => cmp > 0,
      '>=' => cmp >= 0,
      '<' => cmp < 0,
      '<=' => cmp <= 0,
      _ => false,
    };
  }

  static String _stringify(Object? v) {
    if (v == null) return '';
    if (v is String) return v;
    return v.toString();
  }
}

/// 未支持选择器/脚本/函数时的占位步骤：直接结束求值（返回空）。
class _EmptyStep extends _JsonStep {
  const _EmptyStep();

  @override
  List<Object?> apply(List<Object?> current) => const <Object?>[];
}

/// `length()` 函数步骤：路径尾部函数形式（Jayway README 明确），对当前
/// 节点取长度。
///
/// 对对象取键数量属公开资料未说明（Jayway 文档只写 length of an array，对象
/// 用 `keys()`；RFC 9535 的 `length()` 才明确适用 object/string/array）
/// ——未验证，保留现状。
class _LengthStep extends _JsonStep {
  const _LengthStep();

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      final len = JsonPath._lengthOf(node);
      if (len != null) out.add(len);
    }
    return out;
  }
}

/// 路径尾部函数步骤：`min() max() avg() sum() first() last() keys()`。
///
/// 来源等级：函数名与零参形式来自 Jayway README 明确列出（Yuedu 差异文档
/// 称 Legado 支持 `min()/max()/avg()` 属第三方说法，未验证）。各函数在
/// 非预期节点类型上的行为公开资料未说明，按机制推算（未验证）：
/// - `min/max/avg/sum`：仅处理列表节点，按数值元素计算并跳过非数值元素；
///   无数值元素则无输出
/// - `first/last`：仅处理非空列表
/// - `keys`：仅处理对象节点，返回单个「键列表」值
class _FunctionStep extends _JsonStep {
  const _FunctionStep(this.name);
  final String name;

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      if (node is List) {
        switch (name) {
          case 'first':
            if (node.isNotEmpty) out.add(node.first);
          case 'last':
            if (node.isNotEmpty) out.add(node.last);
          case 'min':
          case 'max':
          case 'avg':
          case 'sum':
            final nums = node.whereType<num>().toList();
            if (nums.isEmpty) break;
            if (name == 'min' || name == 'max') {
              var result = nums.first;
              for (final n in nums.skip(1)) {
                final better = name == 'min' ? n < result : n > result;
                if (better) result = n;
              }
              out.add(result);
            } else {
              num total = nums.first;
              for (final n in nums.skip(1)) {
                total = total + n;
              }
              out.add(name == 'avg' ? total / nums.length : total);
            }
          default:
            break;
        }
      } else if (node is Map && name == 'keys') {
        out.add(node.keys.toList());
      }
    }
    return out;
  }
}

/// 脚本表达式步骤：`[(...)]`，仅在下标位置对当前节点求值，结果作为下标/键。
///
/// 来源等级：Goessner 原规范经典示例 `$.store.book[(@.length-1)].title`
/// （脚本表达式）。**兼容性警告**：Jayway 2.10.0 官方声明不支持脚本表达式
/// （issue #300），Legado 实际行为无法从公开非源码资料确认；本实现按
/// Goessner 规范支持，属超集兼容——同一书源可能在本实现成功而在 Legado
/// 报错。与 Legado 兼容的可靠写法是 Jayway 明确支持的 `[-1]`、`[-1:]` 与
/// 路径尾部 `length()`。
///
/// 语义待验证：结果按当前节点类型解释——列表用整数下标（支持负下标），
/// 对象用字符串键；越界或类型不匹配视为无匹配。值位置的脚本求值未实现；
/// 下标位置的 `(@.length)` 求值为数组长度 → 恰好越界，通常选不出元素
/// （该用法公开资料未说明）。
class _ScriptStep extends _JsonStep {
  const _ScriptStep(this.expression);
  final String expression;

  @override
  List<Object?> apply(List<Object?> current) {
    final out = <Object?>[];
    for (final node in current) {
      final value = JsonPath._evalScriptExpr(expression, node);
      if (value == null) continue;
      if (node is List && value is int) {
        final real = value < 0 ? node.length + value : value;
        if (real >= 0 && real < node.length) out.add(node[real]);
      } else if (node is Map && value is String) {
        if (node.containsKey(value)) out.add(node[value]);
      }
    }
    return out;
  }
}
