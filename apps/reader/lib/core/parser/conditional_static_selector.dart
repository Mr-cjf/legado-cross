/// 「按 `baseUrl` 条件在两条静态选择器间二选一」的受限静态字段提取
/// （**不执行任何 JS、不解释正则**）。
///
/// 识别书源字段里常见的整段 `<js>` 形态：
///
/// ```text
/// <js>
/// if (baseUrl.match(/page\.htm\?v=2/)) {
///   result=(java.getString("card@title@text"));
/// } else {
///   result=(java.getString("entry@title@text"));
/// }
/// </js>
/// ```
///
/// 语义：条件里的正则必须是**纯字面文本**（只允许用反斜杠转义标点，其它
/// 正则元字符一律拒绝），按 `baseUrl.contains(字面文本)` 判定；命中取第一条
/// 分支的静态选择器，未命中取 `else` 分支的静态选择器。同一段文字里传入
/// 裸脚本、`<js>...</js>` 或 `@js:` 前缀均可。
///
/// 严格边界：
/// - 只接受上述 `if (baseUrl.match(/字面量/)) { ... } else { ... }` 的单一
///   语句结构；两个分支都只能是 `result = java.getString("静态选择器")`
///   （可带外层圆括号与可选分号，单/双引号均可）；
/// - 其它条件表达式、其它调用、拼接、变量、多余语句或尾随代码一律返回
///   null，不猜测替换；
/// - 条件字面量与选择器都来自脚本自身，本模块不内置任何站点/书名常量。
library;

/// 一条「按 `baseUrl` 字面条件二选一」的静态选择器规则。
class ConditionalStaticSelector {
  ConditionalStaticSelector._({
    required this.condition,
    required this.matchedSelector,
    required this.unmatchedSelector,
  });

  /// 规则文本长度上限（超限不做识别，避免大字符串扫描）。
  static const int maxScriptLength = 4096;

  /// 条件字面量、单条选择器的长度上限。
  static const int maxConditionLength = 128;
  static const int maxSelectorLength = 512;

  /// 已从正则字面量还原出的普通字面文本（不含任何正则语义）。
  final String condition;

  /// 条件命中时采用的第一条分支选择器（可能为空串：原脚本写 `getString("")`）。
  final String matchedSelector;

  /// 条件未命中时采用的 `else` 分支选择器（可能为空串）。
  final String unmatchedSelector;

  /// 尝试把 [rule] 的整段脚本识别为受限条件选择器；不匹配时返回 null。
  static ConditionalStaticSelector? tryParse(String? rule) {
    final text = rule?.trim() ?? '';
    if (text.isEmpty || text.length > maxScriptLength) return null;

    var body = text;
    final lower = body.toLowerCase();
    if (lower.startsWith('@js:')) {
      body = body.substring(4).trim();
    } else if (lower.startsWith('<js>') && lower.endsWith('</js>')) {
      body = body.substring(4, body.length - 5).trim();
    }
    if (body.isEmpty || body.length > maxScriptLength) return null;

    final parser = _ConditionalSelectorParser(body);
    final result = parser.parse();
    if (result == null || !parser.atEnd) return null;
    if (result.matchedSelector.isEmpty && result.unmatchedSelector.isEmpty) {
      return null;
    }
    return result;
  }

  /// [baseUrl] 是否包含条件字面量（不做正则匹配、大小写敏感）。
  bool matches(String baseUrl) => baseUrl.contains(condition);

  /// 按 [baseUrl] 的字面包含结果取对应分支的静态选择器（原样返回，含空串）。
  String selectorFor(String baseUrl) =>
      matches(baseUrl) ? matchedSelector : unmatchedSelector;
}

/// 单一形态的受限递归下降扫描器。
class _ConditionalSelectorParser {
  _ConditionalSelectorParser(this._text);

  final String _text;
  int _i = 0;

  bool get atEnd => _i >= _text.length;

  static const int _openParen = 0x28;
  static const int _closeParen = 0x29;
  static const int _openBrace = 0x7b;
  static const int _closeBrace = 0x7d;
  static const int _dot = 0x2e;
  static const int _equals = 0x3d;
  static const int _semicolon = 0x3b;
  static const int _slash = 0x2f;
  static const int _backslash = 0x5c;
  static const int _singleQuote = 0x27;
  static const int _doubleQuote = 0x22;

  ConditionalStaticSelector? parse() {
    _skipWs();
    if (!_takeWord('if')) return null;
    _skipWs();
    if (!_take(_openParen)) return null;
    _skipWs();
    if (!_takeWord('baseUrl')) return null;
    _skipWs();
    if (!_take(_dot)) return null;
    _skipWs();
    if (!_takeWord('match')) return null;
    _skipWs();
    if (!_take(_openParen)) return null;
    _skipWs();
    final condition = _readRegexLiteral();
    if (condition == null) return null;
    _skipWs();
    if (!_take(_closeParen)) return null;
    _skipWs();
    if (!_take(_closeParen)) return null;
    _skipWs();
    if (!_take(_openBrace)) return null;

    final matched = _parseBranch();
    if (matched == null) return null;
    _skipWs();
    if (!_take(_closeBrace)) return null;
    _skipWs();
    if (!_takeWord('else')) return null;
    _skipWs();
    if (!_take(_openBrace)) return null;

    final unmatched = _parseBranch();
    if (unmatched == null) return null;
    _skipWs();
    if (!_take(_closeBrace)) return null;

    _skipWs();
    _take(_semicolon);
    _skipWs();
    if (!atEnd) return null;

    return ConditionalStaticSelector._(
      condition: condition,
      matchedSelector: matched,
      unmatchedSelector: unmatched,
    );
  }

  /// `result=(java.getString("..."))` 或 `result=java.getString("...");`。
  String? _parseBranch() {
    _skipWs();
    if (!_takeWord('result')) return null;
    _skipWs();
    if (!_take(_equals)) return null;
    _skipWs();

    var wrapped = false;
    if (_take(_openParen)) {
      wrapped = true;
      _skipWs();
    }
    final selector = _parseGetStringCall();
    if (selector == null) return null;
    if (wrapped) {
      _skipWs();
      if (!_take(_closeParen)) return null;
    }
    _skipWs();
    _take(_semicolon);
    return selector;
  }

  /// `java.getString("静态选择器")`（只允许一个字符串字面量参数）。
  String? _parseGetStringCall() {
    if (!_takeWord('java')) return null;
    _skipWs();
    if (!_take(_dot)) return null;
    _skipWs();
    if (!_takeWord('getString')) return null;
    _skipWs();
    if (!_take(_openParen)) return null;
    _skipWs();
    final selector = _readStringLiteral();
    if (selector == null) return null;
    _skipWs();
    if (!_take(_closeParen)) return null;
    return selector;
  }

  /// 读取 `/.../` 正则字面量：只接受可还原为普通字面文本的写法。
  String? _readRegexLiteral() {
    if (!_take(_slash)) return null;
    final start = _i;
    var escaped = false;
    while (_i < _text.length) {
      final c = _text.codeUnitAt(_i);
      if (c == 0x0a || c == 0x0d) return null;
      if (escaped) {
        escaped = false;
        _i++;
        continue;
      }
      if (c == _backslash) {
        escaped = true;
        _i++;
        continue;
      }
      if (c == _slash) break;
      _i++;
    }
    if (atEnd || _text.codeUnitAt(_i) != _slash) return null;
    final body = _text.substring(start, _i);
    _i++; // 闭合 /
    return _decodeRegexBody(body);
  }

  /// 把「只含字面文本」的正则体还原为普通字符串；含正则语义则返回 null。
  static String? _decodeRegexBody(String body) {
    final buffer = StringBuffer();
    for (var i = 0; i < body.length; i++) {
      final c = body.codeUnitAt(i);
      if (c == _backslash) {
        if (i + 1 >= body.length) return null;
        final next = body.codeUnitAt(i + 1);
        // `\d` `\w` `\s` 等转义字母属于正则语义，不做近似翻译。
        if (_isAsciiLetterOrDigit(next)) return null;
        if (next < 0x20 || next == 0x7f) return null;
        buffer.writeCharCode(next);
        i++;
        continue;
      }
      if (_isRegexMetachar(c)) return null;
      if (c < 0x20 || c == 0x7f) return null;
      buffer.writeCharCode(c);
    }
    final literal = buffer.toString();
    if (literal.isEmpty ||
        literal.length > ConditionalStaticSelector.maxConditionLength) {
      return null;
    }
    return literal;
  }

  static bool _isRegexMetachar(int c) {
    // 未转义时带正则含义的字符；一律不解释，直接拒绝。
    return c == 0x5e || // ^
        c == 0x24 || // $
        c == 0x2e || // .
        c == 0x2a || // *
        c == 0x2b || // +
        c == 0x3f || // ?
        c == 0x28 || // (
        c == 0x29 || // )
        c == 0x5b || // [
        c == 0x5d || // ]
        c == 0x7b || // {
        c == 0x7d || // }
        c == 0x7c; // |
  }

  static bool _isAsciiLetterOrDigit(int c) {
    return (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        (c >= 0x30 && c <= 0x39);
  }

  String? _readStringLiteral() {
    if (_i >= _text.length) return null;
    final quote = _text.codeUnitAt(_i);
    if (quote != _singleQuote && quote != _doubleQuote) return null;
    _i++;
    final buffer = StringBuffer();
    while (_i < _text.length) {
      final c = _text.codeUnitAt(_i);
      if (c == quote) {
        _i++;
        final value = buffer.toString();
        if (value.length > ConditionalStaticSelector.maxSelectorLength) {
          return null;
        }
        return value;
      }
      if (c == 0x0a || c == 0x0d || c < 0x20 || c == 0x7f) return null;
      if (c == _backslash) {
        if (_i + 1 >= _text.length) return null;
        final next = _text.codeUnitAt(_i + 1);
        if (next != _backslash && next != quote) return null;
        buffer.writeCharCode(next);
        _i += 2;
        continue;
      }
      buffer.writeCharCode(c);
      _i++;
    }
    return null;
  }

  void _skipWs() {
    while (_i < _text.length) {
      final c = _text.codeUnitAt(_i);
      if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
        _i++;
        continue;
      }
      break;
    }
  }

  bool _take(int code) {
    if (_i < _text.length && _text.codeUnitAt(_i) == code) {
      _i++;
      return true;
    }
    return false;
  }

  bool _takeWord(String word) {
    if (!_text.startsWith(word, _i)) return false;
    final after = _i + word.length;
    if (after < _text.length && _isIdentPart(_text.codeUnitAt(after))) {
      return false;
    }
    _i = after;
    return true;
  }

  static bool _isIdentPart(int c) {
    return _isAsciiLetterOrDigit(c) || c == 0x5f || c == 0x24;
  }
}
