/// JS 静态识别（**只识别形态与提取文本，不执行任何 JS**）。
///
/// 范围（缺口 #15 本分支口径）：
/// - 识别规则文本中的 `@js:` 后处理段、`<js>` 脚本片段、`javascript:` 地址、
///   `{{...}}` 表达式，供「动态规则提示 / 离线回放」展示；
/// - 对动态 `exploreUrl`（`<js>` 脚本）做 G()/B()/W() 调用的静态提取，
///   产出与离线夹具 `05-dynamic-explore.json` 的 `exploreItems` 一致的数据；
/// - 不执行 JS、不解析任意 JavaScript、不发起请求。
library;

import 'parse_models.dart';

/// 规则文本中静态识别到的 JS 形态。
enum JsRuleKind {
  /// 未发现 JS 形态。
  none,

  /// 规则文本含 `@js:` 后处理段（`selector@js:code`）。
  postProcess,

  /// 规则文本含 `<js>...</js>` 脚本片段。
  scriptTag,

  /// `javascript:` 协议地址。
  jsProtocol,

  /// 含 `{{...}}` 占位/表达式的规则。
  inlineExpression,
}

/// 一条规则文本的静态 JS 分析结果。仅描述形态与文本，不执行。
class JsRuleAnalysis {
  const JsRuleAnalysis({
    required this.kind,
    required this.field,
    required this.raw,
    this.selector = '',
    this.code = '',
  });

  final JsRuleKind kind;

  /// 规则字段路径（调用方传入，如 `ruleContent.content`）。
  final String field;

  /// 原始规则文本。
  final String raw;

  /// `@js:` 后处理段之前的选择器/规则部分（仅 [JsRuleKind.postProcess] 非空）。
  final String selector;

  /// 识别到的 JS 代码文本（`@js:` 之后 / `<js>` 内部 / `javascript:` 之后）。
  final String code;

  bool get hasJs => kind != JsRuleKind.none;

  /// 本分支不执行 JS；恒为 false，表示该片段仅静态识别、不可执行。
  bool get executable => false;
}

/// 动态脚本/规则前缀标记（规范小写形式；识别一律大小写不敏感）。
const String jsTagOpen = '<js>';
const String jsTagClose = '</js>';
const String jsPostProcessPrefix = '@js:';
const String jsProtocolPrefix = 'javascript:';

/// 规则文本是否以动态脚本前缀开头：`<js>` / `@js:` / `javascript:`
/// （大小写不敏感）。供 [analyzeRuleJs] 与解析层共用同一识别规则。
bool startsWithDynamicScriptPrefix(String raw) {
  final lower = raw.trim().toLowerCase();
  return lower.startsWith(jsTagOpen) ||
      lower.startsWith(jsPostProcessPrefix) ||
      lower.startsWith(jsProtocolPrefix);
}

/// 静态分析一条规则文本中的 JS 形态（不执行）。
JsRuleAnalysis analyzeRuleJs(String? rule, {String field = ''}) {
  final raw = rule ?? '';
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return JsRuleAnalysis(kind: JsRuleKind.none, field: field, raw: raw);
  }
  final lower = trimmed.toLowerCase();
  final tagIndex = lower.indexOf(jsTagOpen);
  if (tagIndex >= 0) {
    var code = trimmed.substring(tagIndex + jsTagOpen.length);
    final closeIndex = code.toLowerCase().indexOf(jsTagClose);
    if (closeIndex >= 0) code = code.substring(0, closeIndex);
    return JsRuleAnalysis(
      kind: JsRuleKind.scriptTag,
      field: field,
      raw: raw,
      code: code.trim(),
    );
  }
  final postIndex = lower.indexOf(jsPostProcessPrefix);
  if (postIndex >= 0) {
    return JsRuleAnalysis(
      kind: JsRuleKind.postProcess,
      field: field,
      raw: raw,
      selector: trimmed.substring(0, postIndex).trim(),
      code: trimmed.substring(postIndex + jsPostProcessPrefix.length).trim(),
    );
  }
  if (lower.startsWith(jsProtocolPrefix)) {
    return JsRuleAnalysis(
      kind: JsRuleKind.jsProtocol,
      field: field,
      raw: raw,
      code: trimmed.substring(jsProtocolPrefix.length).trim(),
    );
  }
  if (trimmed.contains('{{') && trimmed.contains('}}')) {
    return JsRuleAnalysis(
      kind: JsRuleKind.inlineExpression,
      field: field,
      raw: raw,
      code: trimmed,
    );
  }
  return JsRuleAnalysis(kind: JsRuleKind.none, field: field, raw: raw);
}

/// 动态 `exploreUrl` 静态提取出的发现条目（与夹具 `exploreItems` 对应）。
class JsExploreEntry {
  const JsExploreEntry({
    required this.type,
    required this.title,
    this.url = '',
    this.action = '',
    this.style = const <String, dynamic>{},
  });

  final ExploreEntryType type;
  final String title;
  final String url;
  final String action;

  /// 静态映射的 `style`（按夹具 G/B/W 约定）。
  final Map<String, dynamic> style;
}

const Map<String, dynamic> _titleStyle = <String, dynamic>{
  'layout_flexBasisPercent': 1,
  'layout_wrapBefore': true,
  'layout_justifySelf': 'flex_start',
};

const Map<String, dynamic> _entryStyle = <String, dynamic>{
  'layout_flexBasisPercent': 0.23,
};

/// 从 `<js>` 动态发现脚本静态提取分类条目。
///
/// 识别约定（夹具 05 的 `G()/B()/W()` 形态）：
/// - `var X = '...'` / `var X = String.fromCharCode(39)` 一类的字符串常量；
/// - `G(title)` → 分组标题；`B(title, relUrl)` → 分类链接（`url` 为 `U` 变量
///   前缀 + `relUrl`）；`W(title, action)` → 维护按钮（`action` 为静态字符串拼接结果）；
/// - 参数表达式只支持字符串字面量、字符串常量、`+` 拼接、
///   `String.fromCharCode(n)` 与括号；无法静态求值的调用跳过（例如函数声明）。
/// 不执行任何 JS。
List<JsExploreEntry> extractJsExploreEntries(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <JsExploreEntry>[];
  final analysis = analyzeRuleJs(raw);
  final rawSrc = analysis.kind == JsRuleKind.scriptTag ? analysis.code : raw;
  if (rawSrc.isEmpty) return const <JsExploreEntry>[];
  // 注释先等长替换为空格（字符串字面量原样保留、下标不变），
  // 注释内的 G()/B()/W() 调用与变量声明不再参与提取。
  final src = _stripJsComments(rawSrc);
  final vars = _collectStringVars(src);
  final entries = <JsExploreEntry>[];
  var i = 0;
  while (i < src.length) {
    final ch = src[i];
    if (ch == "'" || ch == '"' || ch == '`') {
      final end = _skipStringLiteral(src, i);
      if (end < 0) break;
      i = end;
      continue;
    }
    if (ch == 'G' || ch == 'B' || ch == 'W') {
      final prev = i == 0 ? '' : src[i - 1];
      if (!_isIdentPart(prev) && prev != '.') {
        var j = i + 1;
        while (j < src.length && _isSpace(src[j])) {
          j++;
        }
        if (j < src.length && src[j] == '(') {
          final call = _parseCallArgs(src, j + 1);
          if (call != null) {
            final entry = _buildExploreEntry(ch, call.args, vars);
            if (entry != null) entries.add(entry);
            i = call.end;
            continue;
          }
        }
      }
    }
    i++;
  }
  return entries;
}

JsExploreEntry? _buildExploreEntry(
  String fn,
  List<String> args,
  Map<String, String> vars,
) {
  switch (fn) {
    case 'G':
      if (args.length != 1) return null;
      final title = _evalStringExpr(args[0], vars);
      if (title == null) return null;
      return JsExploreEntry(
        type: ExploreEntryType.title,
        title: title,
        style: _titleStyle,
      );
    case 'B':
      if (args.length != 2) return null;
      final title = _evalStringExpr(args[0], vars);
      final relative = _evalStringExpr(args[1], vars);
      if (title == null || relative == null) return null;
      final base = vars['U'] ?? '';
      return JsExploreEntry(
        type: ExploreEntryType.link,
        title: title,
        url: '$base$relative',
        style: _entryStyle,
      );
    case 'W':
      if (args.length != 2) return null;
      final title = _evalStringExpr(args[0], vars);
      final action = _evalStringExpr(args[1], vars);
      if (title == null || action == null) return null;
      return JsExploreEntry(
        type: ExploreEntryType.button,
        title: title,
        action: action,
        style: _entryStyle,
      );
  }
  return null;
}

/// 字符串感知地收集 `var` / `let` / `const` 字符串常量赋值。
///
/// 赋值表达式允许跨行，且在字符串字面量内部的分号/括号不会被误判为
/// 语句结束；注释应由调用方先经 [_stripJsComments] 剔除。
Map<String, String> _collectStringVars(String src) {
  final vars = <String, String>{};
  var i = 0;
  while (i < src.length) {
    final ch = src[i];
    if (ch == "'" || ch == '"' || ch == '`') {
      final end = _skipStringLiteral(src, i);
      if (end < 0) break;
      i = end;
      continue;
    }
    if (_isIdentStart(ch)) {
      final start = i;
      while (i < src.length && _isIdentPart(src[i])) {
        i++;
      }
      final word = src.substring(start, i);
      if (word == 'var' || word == 'let' || word == 'const') {
        i = _tryReadVarAssignment(src, i, vars);
      }
      continue;
    }
    i++;
  }
  return vars;
}

/// 尝试从 [pos]（声明关键字之后）读取 `name = expr;` 形式的赋值；
/// 无论是否成功，都返回继续扫描的下标（保证不倒退）。
int _tryReadVarAssignment(String src, int pos, Map<String, String> vars) {
  var i = pos;
  while (i < src.length && _isSpace(src[i])) {
    i++;
  }
  if (i >= src.length || !_isIdentStart(src[i])) return i;
  final nameStart = i;
  while (i < src.length && _isIdentPart(src[i])) {
    i++;
  }
  final name = src.substring(nameStart, i);
  while (i < src.length && _isSpace(src[i])) {
    i++;
  }
  if (i >= src.length || src[i] != '=') return i;
  if (i + 1 < src.length && src[i + 1] == '=') return i; // `==` 比较不是赋值
  i++;
  final exprStart = i;
  var depth = 0;
  while (i < src.length) {
    final ch = src[i];
    if (ch == "'" || ch == '"' || ch == '`') {
      final end = _skipStringLiteral(src, i);
      if (end < 0) {
        i = src.length;
        break;
      }
      i = end;
      continue;
    }
    if (ch == '(' || ch == '[' || ch == '{') {
      depth++;
      i++;
      continue;
    }
    if (ch == ')' || ch == ']' || ch == '}') {
      if (depth == 0) break;
      depth--;
      i++;
      continue;
    }
    if (ch == ';' && depth == 0) break;
    i++;
  }
  final expr = src.substring(exprStart, i).trim();
  if (expr.isNotEmpty) {
    final value = _evalStringExpr(expr, vars);
    if (value != null) vars[name] = value;
  }
  return i;
}

/// 将 JS 的 `//` 行注释与 `/* */` 块注释等长替换为空格（换行保留），
/// 字符串字面量（含反引号模板串）内内容原样保留。等长替换保证下标映射不变。
String _stripJsComments(String src) {
  final out = StringBuffer();
  var i = 0;
  while (i < src.length) {
    final ch = src[i];
    if (ch == "'" || ch == '"' || ch == '`') {
      final end = _skipStringLiteral(src, i);
      if (end < 0) {
        out.write(src.substring(i));
        break;
      }
      out.write(src.substring(i, end));
      i = end;
      continue;
    }
    if (ch == '/' && i + 1 < src.length) {
      final next = src[i + 1];
      if (next == '/') {
        var j = i + 2;
        while (j < src.length && src[j] != '\n' && src[j] != '\r') {
          j++;
        }
        out.write(_blankComment(src.substring(i, j)));
        i = j;
        continue;
      }
      if (next == '*') {
        var j = i + 2;
        while (j + 1 < src.length && !(src[j] == '*' && src[j + 1] == '/')) {
          j++;
        }
        final end = j + 1 < src.length ? j + 2 : src.length;
        out.write(_blankComment(src.substring(i, end)));
        i = end;
        continue;
      }
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

String _blankComment(String segment) {
  final buffer = StringBuffer();
  for (var i = 0; i < segment.length; i++) {
    final ch = segment[i];
    buffer.write(ch == '\n' || ch == '\r' ? ch : ' ');
  }
  return buffer.toString();
}

({List<String> args, int end})? _parseCallArgs(String src, int start) {
  final args = <String>[];
  var depth = 0;
  var argStart = start;
  var i = start;
  while (i < src.length) {
    final ch = src[i];
    if (ch == "'" || ch == '"' || ch == '`') {
      final end = _skipStringLiteral(src, i);
      if (end < 0) return null;
      i = end;
      continue;
    }
    if (ch == '(') {
      depth++;
      i++;
      continue;
    }
    if (ch == ')') {
      if (depth == 0) {
        final raw = src.substring(argStart, i).trim();
        if (raw.isNotEmpty) args.add(raw);
        return (args: args, end: i + 1);
      }
      depth--;
      i++;
      continue;
    }
    if (ch == ',' && depth == 0) {
      args.add(src.substring(argStart, i).trim());
      argStart = i + 1;
      i++;
      continue;
    }
    i++;
  }
  return null;
}

/// 跳过从 [start] 处引号开始的字符串字面量，返回闭合引号后的下标。
/// 未闭合返回 -1。
int _skipStringLiteral(String src, int start) {
  final quote = src[start];
  var i = start + 1;
  while (i < src.length) {
    final ch = src[i];
    if (ch == '\\' && i + 1 < src.length) {
      i += 2;
      continue;
    }
    if (ch == quote) return i + 1;
    i++;
  }
  return -1;
}

String? _evalStringExpr(String expr, Map<String, String> vars) {
  final parser = _StaticExprParser(expr, vars);
  final value = parser.parseConcat();
  if (value == null) return null;
  parser.skipSpaces();
  if (!parser.isAtEnd) return null;
  return value;
}

class _StaticExprParser {
  _StaticExprParser(this.source, this.vars);

  final String source;
  final Map<String, String> vars;
  int _pos = 0;

  bool get isAtEnd => _pos >= source.length;

  void skipSpaces() {
    while (_pos < source.length && _isSpace(source[_pos])) {
      _pos++;
    }
  }

  String? parseConcat() {
    final first = _parseTerm();
    if (first == null) return null;
    final buffer = StringBuffer(first);
    while (true) {
      skipSpaces();
      if (_pos >= source.length || source[_pos] != '+') break;
      _pos++;
      final next = _parseTerm();
      if (next == null) return null;
      buffer.write(next);
    }
    return buffer.toString();
  }

  String? _parseTerm() {
    skipSpaces();
    if (_pos >= source.length) return null;
    final ch = source[_pos];
    if (ch == '(') {
      _pos++;
      final inner = parseConcat();
      if (inner == null) return null;
      skipSpaces();
      if (_pos >= source.length || source[_pos] != ')') return null;
      _pos++;
      return inner;
    }
    if (ch == "'" || ch == '"') return _parseStringLiteral(ch);
    if (_isDigit(ch)) {
      final start = _pos;
      while (_pos < source.length && _isDigit(source[_pos])) {
        _pos++;
      }
      return source.substring(start, _pos);
    }
    if (_isIdentStart(ch)) {
      final start = _pos;
      while (_pos < source.length && _isIdentPart(source[_pos])) {
        _pos++;
      }
      final ident = source.substring(start, _pos);
      skipSpaces();
      if (_pos < source.length && source[_pos] == '.') {
        return _parseMemberCall(ident);
      }
      return vars[ident];
    }
    return null;
  }

  /// 仅支持 `String.fromCharCode(...)` 静态求值。
  String? _parseMemberCall(String target) {
    if (target != 'String') return null;
    _pos++; // '.'
    skipSpaces();
    final memberStart = _pos;
    while (_pos < source.length && _isIdentPart(source[_pos])) {
      _pos++;
    }
    final member = source.substring(memberStart, _pos);
    if (member != 'fromCharCode') return null;
    skipSpaces();
    if (_pos >= source.length || source[_pos] != '(') return null;
    _pos++;
    final buffer = StringBuffer();
    var expectValue = true;
    while (true) {
      skipSpaces();
      if (_pos >= source.length) return null;
      if (source[_pos] == ')') {
        _pos++;
        break;
      }
      if (!expectValue) {
        if (source[_pos] != ',') return null;
        _pos++;
        expectValue = true;
        continue;
      }
      final code = _parseIntLiteral();
      if (code == null) return null;
      buffer.writeCharCode(code);
      expectValue = false;
    }
    return buffer.toString();
  }

  int? _parseIntLiteral() {
    skipSpaces();
    if (_pos >= source.length || !_isDigit(source[_pos])) return null;
    final start = _pos;
    while (_pos < source.length && _isDigit(source[_pos])) {
      _pos++;
    }
    return int.tryParse(source.substring(start, _pos));
  }

  String? _parseStringLiteral(String quote) {
    _pos++; // 起始引号
    final buffer = StringBuffer();
    while (_pos < source.length) {
      final ch = source[_pos++];
      if (ch == quote) return buffer.toString();
      if (ch == '\\' && _pos < source.length) {
        final escaped = source[_pos++];
        switch (escaped) {
          case 'n':
            buffer.write('\n');
          case 't':
            buffer.write('\t');
          case 'r':
            buffer.write('\r');
          default:
            buffer.write(escaped);
        }
        continue;
      }
      buffer.write(ch);
    }
    return null;
  }
}

bool _isSpace(String ch) =>
    ch == ' ' ||
    ch == '\t' ||
    ch == '\n' ||
    ch == '\r' ||
    ch == '\u00a0' ||
    ch == '\u3000';

bool _isDigit(String ch) {
  final code = ch.codeUnitAt(0);
  return code >= 0x30 && code <= 0x39;
}

bool _isIdentStart(String ch) {
  final code = ch.codeUnitAt(0);
  return (code >= 0x41 && code <= 0x5a) ||
      (code >= 0x61 && code <= 0x7a) ||
      code == 0x5f ||
      code == 0x24;
}

bool _isIdentPart(String ch) {
  if (ch.isEmpty) return false;
  final code = ch.codeUnitAt(0);
  return _isIdentStart(ch) || (code >= 0x30 && code <= 0x39);
}
