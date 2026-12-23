/// Legado `@Json:` 规则使用的 JSONPath 子集实现（纯 Dart，无额外依赖）。
///
/// 支持子集：
/// - `$` 根、`$.a.b`、`$['a']`、`$["a"]`、`$[0]`、`$[-1]`
/// - `$.*` / `$[*]` 通配、`$..a` 递归下降（按 key）、`$..*`
/// - `$[0,1]` / `$['a','b']` 并集、`$[start:end]` 切片
/// - `$[?(@.field == 'x')]` 过滤：`== != > < >= <=`、存在性判断、`&&`/`||`
///
/// 不支持：脚本表达式 `(@.length-1)`、函数 `length()`、正则 `=~`。
class JsonPath {
  JsonPath._();

  static List<Object?> evaluate(Object? root, String path) {
    final steps = _parse(path);
    var current = <Object?>[root];
    for (final step in steps) {
      if (current.isEmpty) return const <Object?>[];
      current = step.apply(current);
    }
    return current;
  }

  // ---------------------------------------------------------------- parsing

  static List<_JsonStep> _parse(String path) {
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
            steps.add(_KeyStep(ident.name));
            i = ident.next;
          }
        }
      } else if (c == '[') {
        final close = _findBracketEnd(s, i);
        final inner = s.substring(i + 1, close).trim();
        i = close + 1;
        final step = _parseBracket(inner);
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

  static _JsonStep? _parseBracket(String inner) {
    if (inner.isEmpty) return null;
    if (inner == '*') return const _WildcardStep();
    if (inner.startsWith('?(') && inner.endsWith(')')) {
      return _FilterStep(inner.substring(2, inner.length - 1));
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

    if (inner.contains(':') && !inner.contains("'") && !inner.contains('"')) {
      final seg = inner.split(':');
      if (seg.length == 2 || seg.length == 3) {
        final start = seg[0].trim().isEmpty ? null : int.tryParse(seg[0].trim());
        final end = seg[1].trim().isEmpty ? null : int.tryParse(seg[1].trim());
        return _SliceStep(start, end);
      }
    }
    return null;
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
  const _FilterStep(this.expression);
  final String expression;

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

  static bool _evalFilter(String expr, Object? item) {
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

  static final RegExp _comparison = RegExp(
    r'^(@(?:\.|\[).*?)\s*(==|!=|>=|<=|>|<)\s*(.+)$',
  );

  static bool _evalAtom(String atom, Object? item) {
    final m = _comparison.firstMatch(atom);
    if (m == null) {
      // 存在性判断：@.field 或 !@.field
      var expr = atom;
      var negate = false;
      if (expr.startsWith('!')) {
        negate = true;
        expr = expr.substring(1).trim();
      }
      if (expr.startsWith('@')) {
        final value = _resolveOperand(expr, item);
        final exists = value != null && value != false && value != '';
        return negate ? !exists : exists;
      }
      return false;
    }
    final left = _resolveOperand(m.group(1)!.trim(), item);
    final op = m.group(2)!;
    final rightRaw = m.group(3)!.trim();
    final right = _resolveOperand(rightRaw, item);
    return _compare(left, op, right);
  }

  static Object? _resolveOperand(String raw, Object? item) {
    if (raw.startsWith('@')) {
      var path = raw.substring(1);
      if (!path.startsWith('.') && !path.startsWith('[')) {
        path = '.$path';
      }
      final values = JsonPath.evaluate(item, '\$$path');
      return values.isEmpty ? null : values.first;
    }
    if ((raw.startsWith("'") && raw.endsWith("'")) ||
        (raw.startsWith('"') && raw.endsWith('"'))) {
      return raw.substring(1, raw.length - 1);
    }
    if (raw == 'true') return true;
    if (raw == 'false') return false;
    if (raw == 'null') return null;
    final n = num.tryParse(raw);
    if (n != null) return n;
    return raw;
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
