/// 受限的纯 URL 变换静态子集（**不执行任何 JS**）。
///
/// 识别书源里常见的声明式「按当前页面地址重建章节地址」脚本形态：
///
/// ```js
/// var u = String(baseUrl), m = u.match(/PREFIX([0-9]+)/), r = u;
/// if (m) { var p = u.split('/'); r = p[0] + '//' + p[2] + PATH + m[1] + SUFFIX; }
/// r;
/// ```
///
/// 语义（与脚本等价）：
/// - 源串取 `String(baseUrl)`（当前页面地址）或 `String(result)`（当前结果）；
/// - 用「字面前缀 + 数字捕获」匹配源串：**不解释正则**（前缀里的正则元字符
///   一律拒绝），匹配方式为左起第一处「字面前缀 + 至少一位数字」，无回溯；
/// - 命中时按脚本自身声明的拼接式重建地址（分段只来自源串自身与字面量）；
/// - 未命中时返回源串原值。
///
/// 严格边界：
/// - 只接受上述固定语句序列与固定拼接式；出现多余语句、尾随内容、其它分支、
///   其它正则形态、越界下标等一律判定为不支持（由上层报「能力未接入」）；
/// - 变量名、地址、前后缀全部来自脚本自身，引擎不内置任何站点/书名常量，
///   也不按内容猜测地址。
library;

class StaticUrlTransformOutcome {
  const StaticUrlTransformOutcome._({
    required this.supported,
    this.value,
    this.reason,
  });

  const StaticUrlTransformOutcome.unsupported(String reason)
    : this._(supported: false, reason: reason);

  const StaticUrlTransformOutcome.value(String value)
    : this._(supported: true, value: value);

  /// 是否识别为受支持的纯 URL 变换。
  final bool supported;

  /// 变换结果（仅 [supported] 为 true 时非空）。
  final String? value;

  /// 不支持原因（仅 [supported] 为 false 时非空）。
  final String? reason;
}

class StaticUrlTransform {
  StaticUrlTransform._();

  static const int maxScriptLength = 4096;
  static const int maxOutputLength = 65536;
  static const int maxLiteralLength = 128;

  /// 引擎提供的上下文字面量名（非书源数据）：当前页面地址 / 当前结果。
  static const String contextBaseUrl = 'baseUrl';
  static const String contextResult = 'result';

  /// 判定 [script] 是否属于受支持的纯 URL 变换子集，并给出变换结果。
  ///
  /// - [baseUrl]：当前页面地址（对应 `String(baseUrl)`）；
  /// - [result]：当前规则结果文本（对应 `String(result)`）。
  static StaticUrlTransformOutcome evaluate(
    String script, {
    required String baseUrl,
    String result = '',
  }) {
    final trimmed = script.trim();
    if (trimmed.isEmpty) {
      return const StaticUrlTransformOutcome.unsupported('脚本为空');
    }
    if (trimmed.length > maxScriptLength) {
      return const StaticUrlTransformOutcome.unsupported('脚本超出受限长度上限');
    }

    final lexed = _Lexer(trimmed).lex();
    if (lexed.error != null) {
      return StaticUrlTransformOutcome.unsupported(lexed.error!);
    }

    final _Plan plan;
    try {
      plan = _PlanParser(lexed.tokens).parse();
    } on _ParseError catch (e) {
      return StaticUrlTransformOutcome.unsupported(e.message);
    }

    final source = plan.sourceIdent == contextBaseUrl ? baseUrl : result;
    if (source.length > maxOutputLength) {
      return const StaticUrlTransformOutcome.unsupported('输入内容超出受限长度上限');
    }

    final capture = _matchDigits(source, plan.matchPrefix);
    final String output;
    if (capture == null) {
      // 未命中：脚本返回源串原值。
      output = source;
    } else {
      final parts = source.split(plan.separator);
      final buffer = StringBuffer();
      var outputLength = 0;
      for (final part in plan.parts) {
        final String piece;
        switch (part.kind) {
          case _PartKind.literal:
            piece = part.text;
          case _PartKind.source:
            piece = source;
          case _PartKind.splitIndex:
            if (part.index >= parts.length) {
              return const StaticUrlTransformOutcome.unsupported(
                '拼接式引用的分段下标越界，无法静态求值',
              );
            }
            piece = parts[part.index];
          case _PartKind.capture:
            piece = capture;
        }
        outputLength += piece.length;
        if (outputLength > maxOutputLength) {
          return const StaticUrlTransformOutcome.unsupported('输出内容超出受限长度上限');
        }
        buffer.write(piece);
      }
      output = buffer.toString();
    }

    if (output.isEmpty) {
      return const StaticUrlTransformOutcome.unsupported('变换结果为空');
    }
    if (output.length > maxOutputLength) {
      return const StaticUrlTransformOutcome.unsupported('输出内容超出受限长度上限');
    }
    if (_containsControlCharacter(output)) {
      return const StaticUrlTransformOutcome.unsupported('变换结果含控制字符');
    }
    return StaticUrlTransformOutcome.value(output);
  }

  /// 左起第一处「字面前缀 + 至少一位数字」；返回捕获的数字串。
  ///
  /// 等价于 JS 的 `src.match(/PREFIX([0-9]+)/)`：前缀为纯字面量，捕获组为
  /// `[0-9]+`（贪婪、无后续约束），因此不需要回溯。
  static String? _matchDigits(String source, String prefix) {
    if (prefix.isEmpty) return null;
    var from = 0;
    while (true) {
      final index = source.indexOf(prefix, from);
      if (index < 0) return null;
      var end = index + prefix.length;
      final digitStart = end;
      while (end < source.length && _isDigit(source.codeUnitAt(end))) {
        end++;
      }
      if (end > digitStart) return source.substring(digitStart, end);
      from = index + 1;
    }
  }

  static bool _containsControlCharacter(String value) {
    for (final code in value.codeUnits) {
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }

  static bool _isDigit(int code) => code >= 0x30 && code <= 0x39;
}

class _ParseError implements Exception {
  const _ParseError(this.message);

  final String message;
}

enum _TokKind { ident, string, number, regex, punct }

class _Tok {
  const _Tok(this.kind, this.text);

  final _TokKind kind;
  final String text;
}

class _LexResult {
  const _LexResult(this.tokens, this.error);

  final List<_Tok> tokens;
  final String? error;
}

class _Lexer {
  _Lexer(this.src);

  final String src;
  int index = 0;

  _LexResult lex() {
    final tokens = <_Tok>[];
    while (index < src.length) {
      final c = src.codeUnitAt(index);
      if (_isSpace(c)) {
        index++;
        continue;
      }
      if (_isIdentStart(c)) {
        final start = index;
        while (index < src.length && _isIdentPart(src.codeUnitAt(index))) {
          index++;
        }
        tokens.add(_Tok(_TokKind.ident, src.substring(start, index)));
        continue;
      }
      if (_isDigit(c)) {
        final start = index;
        while (index < src.length && _isDigit(src.codeUnitAt(index))) {
          index++;
        }
        tokens.add(_Tok(_TokKind.number, src.substring(start, index)));
        continue;
      }
      if (c == 0x27 || c == 0x22) {
        final decoded = _readString(c);
        if (decoded == null) {
          return const _LexResult(<_Tok>[], '字符串字面量不合法');
        }
        tokens.add(_Tok(_TokKind.string, decoded));
        continue;
      }
      if (c == 0x2F) {
        final decoded = _readRegex();
        if (decoded == null) {
          return const _LexResult(<_Tok>[], '正则字面量不合法或含标志');
        }
        tokens.add(_Tok(_TokKind.regex, decoded));
        continue;
      }
      if (_isPunct(c)) {
        tokens.add(_Tok(_TokKind.punct, String.fromCharCode(c)));
        index++;
        continue;
      }
      return const _LexResult(<_Tok>[], '脚本包含不支持的字符');
    }
    return _LexResult(tokens, null);
  }

  String? _readString(int quote) {
    index++;
    final buffer = StringBuffer();
    while (index < src.length) {
      final c = src.codeUnitAt(index);
      if (c == quote) {
        index++;
        return buffer.toString();
      }
      if (c == 0x0A || c == 0x0D) {
        return null;
      }
      if (buffer.length >= StaticUrlTransform.maxLiteralLength) {
        return null;
      }
      if (c != 0x5C) {
        buffer.writeCharCode(c);
        index++;
        continue;
      }
      index++;
      if (index >= src.length) return null;
      final escaped = src.codeUnitAt(index);
      switch (escaped) {
        case 0x27:
        case 0x22:
        case 0x5C:
        case 0x2F:
          buffer.writeCharCode(escaped);
          index++;
        case 0x6E:
          buffer.writeCharCode(0x0A);
          index++;
        case 0x72:
          buffer.writeCharCode(0x0D);
          index++;
        case 0x74:
          buffer.writeCharCode(0x09);
          index++;
        default:
          return null;
      }
    }
    return null;
  }

  /// 读取正则字面量内容（不含首尾 `/`）；仅支持无标志、无转义的纯字面量。
  String? _readRegex() {
    index++;
    final buffer = StringBuffer();
    while (index < src.length) {
      final c = src.codeUnitAt(index);
      if (c == 0x2F) {
        index++;
        if (index < src.length && _isIdentPart(src.codeUnitAt(index))) {
          // 带标志的正则一律拒绝（不做标志语义解释）。
          return null;
        }
        return buffer.toString();
      }
      if (c == 0x5C) {
        // 转义序列不在纯字面量子集内，拒绝。
        return null;
      }
      if (c == 0x0A || c == 0x0D) {
        return null;
      }
      if (buffer.length >= StaticUrlTransform.maxLiteralLength) {
        return null;
      }
      buffer.writeCharCode(c);
      index++;
    }
    return null;
  }

  static bool _isSpace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C;

  static bool _isIdentStart(int c) =>
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x5F ||
      c == 0x24;

  static bool _isIdentPart(int c) => _isIdentStart(c) || _isDigit(c);

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  static bool _isPunct(int c) =>
      c == 0x28 || // (
      c == 0x29 || // )
      c == 0x5B || // [
      c == 0x5D || // ]
      c == 0x7B || // {
      c == 0x7D || // }
      c == 0x2E || // .
      c == 0x2C || // ,
      c == 0x3B || // ;
      c == 0x3D || // =
      c == 0x2B; // +
}

enum _PartKind { literal, source, splitIndex, capture }

class _Part {
  const _Part.literal(this.text) : kind = _PartKind.literal, index = 0;

  const _Part.source() : kind = _PartKind.source, text = '', index = 0;

  const _Part.splitIndex(int value)
    : kind = _PartKind.splitIndex,
      text = '',
      index = value;

  const _Part.capture() : kind = _PartKind.capture, text = '', index = 0;

  final _PartKind kind;
  final String text;
  final int index;
}

class _Plan {
  const _Plan({
    required this.sourceIdent,
    required this.matchPrefix,
    required this.separator,
    required this.parts,
  });

  /// 源串标识：`baseUrl` 或 `result`。
  final String sourceIdent;

  /// 匹配用的字面前缀。
  final String matchPrefix;

  /// `split` 分隔符。
  final String separator;

  /// 命中时的拼接式。
  final List<_Part> parts;
}

/// 严格按固定语句序列解析：任何偏差都判定为不支持。
class _PlanParser {
  _PlanParser(this.tokens);

  final List<_Tok> tokens;
  int pos = 0;

  _Plan parse() {
    // var <src> = String(<ctx>), <m> = <src>.match(/P([0-9]+)/), <r> = <src>;
    _expectKeyword('var');
    final srcVar = _takeIdent();
    _expectPunct('=');
    _expectKeyword('String');
    _expectPunct('(');
    final ctxIdent = _takeIdent();
    if (ctxIdent != StaticUrlTransform.contextBaseUrl &&
        ctxIdent != StaticUrlTransform.contextResult) {
      throw const _ParseError('源串仅支持 baseUrl 或 result');
    }
    _expectPunct(')');

    _expectPunct(',');
    final matchVar = _takeIdent();
    _expectPunct('=');
    final matchSrc = _takeIdent();
    if (matchSrc != srcVar) {
      throw const _ParseError('match 的源串必须是同一源串变量');
    }
    _expectPunct('.');
    _expectKeyword('match');
    _expectPunct('(');
    final matchPrefix = _takeRegexPrefix();
    _expectPunct(')');

    _expectPunct(',');
    final resultVar = _takeIdent();
    _expectPunct('=');
    final fallbackSrc = _takeIdent();
    if (fallbackSrc != srcVar) {
      throw const _ParseError('兜底值必须是同一源串变量');
    }
    _expectPunct(';');

    // if (<m>) { var <p> = <src>.split('<sep>'); <r> = <concat>; }
    _expectKeyword('if');
    _expectPunct('(');
    final condVar = _takeIdent();
    if (condVar != matchVar) {
      throw const _ParseError('条件必须是匹配结果变量');
    }
    _expectPunct(')');
    _expectPunct('{');

    _expectKeyword('var');
    final splitVar = _takeIdent();
    if (srcVar == matchVar ||
        srcVar == resultVar ||
        srcVar == splitVar ||
        matchVar == resultVar ||
        matchVar == splitVar ||
        resultVar == splitVar) {
      throw const _ParseError('源串、匹配、结果与 split 数组的变量名不得重名');
    }
    _expectPunct('=');
    final splitSrc = _takeIdent();
    if (splitSrc != srcVar) {
      throw const _ParseError('split 的源串必须是同一源串变量');
    }
    _expectPunct('.');
    _expectKeyword('split');
    _expectPunct('(');
    final separator = _takeString();
    _expectPunct(')');
    _expectPunct(';');

    final assignVar = _takeIdent();
    if (assignVar != resultVar) {
      throw const _ParseError('分支内的赋值目标必须是兜底变量');
    }
    _expectPunct('=');
    final parts = _parseConcat(
      srcVar: srcVar,
      resultVar: resultVar,
      splitVar: splitVar,
      matchVar: matchVar,
    );
    _expectPunct(';');

    _expectPunct('}');

    // 末尾表达式：<r>;
    final tailVar = _takeIdent();
    if (tailVar != resultVar) {
      throw const _ParseError('末尾表达式必须是结果变量');
    }
    if (_isPunct(';')) {
      pos++;
    }
    if (pos != tokens.length) {
      throw const _ParseError('仅支持精确的声明式 URL 变换脚本，拒绝多余语句');
    }
    if (separator.isEmpty) {
      throw const _ParseError('split 分隔符不能为空');
    }

    return _Plan(
      sourceIdent: ctxIdent,
      matchPrefix: matchPrefix,
      separator: separator,
      parts: parts,
    );
  }

  /// 解析拼接式：字面量 / 源串 / 分段下标 / 数字捕获，以 `+` 连接。
  List<_Part> _parseConcat({
    required String srcVar,
    required String resultVar,
    required String splitVar,
    required String matchVar,
  }) {
    final parts = <_Part>[];
    while (true) {
      final token = _peek();
      if (token == null) {
        throw const _ParseError('拼接式不完整');
      }
      if (token.kind == _TokKind.string) {
        pos++;
        parts.add(_Part.literal(token.text));
      } else if (token.kind == _TokKind.ident) {
        pos++;
        final name = token.text;
        if (_isPunct('[')) {
          pos++;
          final indexToken = _peek();
          if (indexToken == null || indexToken.kind != _TokKind.number) {
            throw const _ParseError('下标仅支持数字字面量');
          }
          pos++;
          final index = int.tryParse(indexToken.text);
          if (index == null || index < 0) {
            throw const _ParseError('下标超出受限范围');
          }
          _expectPunct(']');
          if (name == splitVar) {
            parts.add(_Part.splitIndex(index));
          } else if (name == matchVar) {
            if (index != 1) {
              throw const _ParseError('匹配结果仅支持取第 1 个捕获组');
            }
            parts.add(_Part.capture());
          } else {
            throw const _ParseError('下标引用了未知变量');
          }
        } else if (name == srcVar || name == resultVar) {
          // 兜底变量在分支赋值前仍是源串。
          parts.add(_Part.source());
        } else {
          throw const _ParseError('拼接式仅支持源串变量、split 分段下标与匹配捕获组');
        }
      } else {
        throw const _ParseError('拼接式仅支持字符串字面量与已知变量');
      }
      if (_isPunct('+')) {
        pos++;
        continue;
      }
      break;
    }
    if (parts.isEmpty) {
      throw const _ParseError('拼接式为空');
    }
    return parts;
  }

  /// 读取正则字面量：必须是「纯字面前缀 + 捕获组 `([0-9]+)`」。
  String _takeRegexPrefix() {
    final token = _peek();
    if (token == null || token.kind != _TokKind.regex) {
      throw const _ParseError('match 仅支持正则字面量');
    }
    pos++;
    final body = token.text;
    final groupStart = body.indexOf('(');
    if (groupStart < 0) {
      throw const _ParseError('正则必须包含数字捕获组');
    }
    if (!body.endsWith(')')) {
      throw const _ParseError('正则必须以捕获组结尾');
    }
    final prefix = body.substring(0, groupStart);
    final group = body.substring(groupStart + 1, body.length - 1);
    if (group != '[0-9]+') {
      throw const _ParseError('捕获组仅支持 [0-9]+');
    }
    if (prefix.isEmpty) {
      throw const _ParseError('匹配前缀不能为空');
    }
    for (final code in prefix.codeUnits) {
      if (_isRegexMeta(code)) {
        throw const _ParseError('匹配前缀仅支持纯字面量，不解释正则元字符');
      }
    }
    return prefix;
  }

  static bool _isRegexMeta(int code) {
    const String metas = r'\.^$|?*+()[]{}';
    return metas.codeUnits.contains(code);
  }

  _Tok? _peek() => pos < tokens.length ? tokens[pos] : null;

  void _expectPunct(String text) {
    final token = _peek();
    if (token == null || token.kind != _TokKind.punct || token.text != text) {
      throw _ParseError('脚本结构不符合受支持的声明式 URL 变换形态');
    }
    pos++;
  }

  void _expectKeyword(String text) {
    final token = _peek();
    if (token == null || token.kind != _TokKind.ident || token.text != text) {
      throw _ParseError('脚本结构不符合受支持的声明式 URL 变换形态');
    }
    pos++;
  }

  String _takeIdent() {
    final token = _peek();
    if (token == null || token.kind != _TokKind.ident) {
      throw const _ParseError('脚本结构不符合受支持的声明式 URL 变换形态');
    }
    pos++;
    return token.text;
  }

  String _takeString() {
    final token = _peek();
    if (token == null || token.kind != _TokKind.string) {
      throw const _ParseError('split 分隔符仅支持字符串字面量');
    }
    pos++;
    return token.text;
  }

  bool _isPunct(String text) {
    final token = _peek();
    return token != null && token.kind == _TokKind.punct && token.text == text;
  }
}
