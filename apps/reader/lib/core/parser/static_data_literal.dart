/// 声明字段的**严格数据字面量读取器**（不执行任何脚本）。
///
/// 真实书源的 `loginUi` 等字段常写成「未加引号键的 JS 对象字面量数组」，例如
/// `[{name:'账号', type:'text'}]`：严格 JSON 解析会直接失败。本文件只接受一个
/// **纯数据**的极小子集：
///
/// - 字符串：单 / 双引号，仅允许 JSON 转义与 `\'`；禁止模板字符串、裸换行与
///   其它控制字符；
/// - 数字：JSON 十进制写法（可选负号、小数点与指数），拒绝十六进制、前导零、
///   `Infinity` / `NaN`；
/// - `true` / `false` / `null`；
/// - 数组与普通对象（键为引号字符串或普通标识符，不做任何计算）；
/// - 结构空白仅限空格、制表、换行、回车。
///
/// 子集之外的一切（函数、调用、运算、展开、注释、正则、模板字符串、标识符
/// 取值、计算属性名，以及 `__proto__` / `constructor` / `prototype` 等危险键）
/// 一律判为非法：绝不猜测、绝不求值、绝不做任何 IO。
///
/// 与 `url_utils.dart` 内部那份私有受限解析器思路一致，但此处独立实现并公开，
/// 供 UI 层读取声明字段使用。
library;

/// 解析失败的类别。调用方据此给出固定文案，绝不回显原文或异常细节。
enum StaticLiteralFailure {
  /// 输入长度超过 [StaticDataLiteral.maxLength]。
  tooLarge,

  /// 容器嵌套深度超过 [StaticDataLiteral.maxDepth]。
  tooDeep,

  /// 节点总数或单个字符串超过上限。
  tooComplex,

  /// 出现子集之外的语法（脚本、表达式、注释等）。
  unsupported,

  /// 结构不完整、字符非法或存在重复键。
  malformed,
}

/// [StaticDataLiteral.parse] 抛出的唯一异常类型。
class StaticLiteralException implements Exception {
  const StaticLiteralException(this.failure);

  final StaticLiteralFailure failure;

  /// 是否属于「声明过大 / 过深 / 过复杂」这类上限问题。
  bool get isLimitExceeded =>
      failure == StaticLiteralFailure.tooLarge ||
      failure == StaticLiteralFailure.tooDeep ||
      failure == StaticLiteralFailure.tooComplex;

  @override
  String toString() => 'StaticLiteralException($failure)';
}

/// 把一段声明文本解析成纯 Dart 数据（`Map` / `List` / `String` / `num` /
/// `bool` / `null`），不执行、不解释任何脚本语义。
class StaticDataLiteral {
  const StaticDataLiteral._();

  /// 输入长度上限（UTF-16 码元）：超限直接判为非法，避免长文本扫描。
  static const int maxLength = 64 * 1024;

  /// 容器嵌套深度上限：避免深层递归。
  static const int maxDepth = 8;

  /// 值节点总数上限：避免超大声明。
  static const int maxNodes = 512;

  /// 单个字符串（含键名）长度上限。
  static const int maxStringLength = 8192;

  /// 拒绝的原型相关危险键。
  static const Set<String> reservedKeys = {
    '__proto__',
    'constructor',
    'prototype',
  };

  /// 解析 [text]；任一子集之外的语法都会抛出 [StaticLiteralException]。
  static Object? parse(String text) => _LiteralParser(text).parse();
}

class _LiteralParser {
  _LiteralParser(this._source);

  static const StaticLiteralException _malformed = StaticLiteralException(
    StaticLiteralFailure.malformed,
  );
  static const StaticLiteralException _unsupported = StaticLiteralException(
    StaticLiteralFailure.unsupported,
  );
  static const StaticLiteralException _tooDeep = StaticLiteralException(
    StaticLiteralFailure.tooDeep,
  );
  static const StaticLiteralException _tooComplex = StaticLiteralException(
    StaticLiteralFailure.tooComplex,
  );

  static const int _quoteDouble = 0x22;
  static const int _quoteSingle = 0x27;
  static const int _backslash = 0x5c;
  static const int _openBrace = 0x7b;
  static const int _closeBrace = 0x7d;
  static const int _openBracket = 0x5b;
  static const int _closeBracket = 0x5d;
  static const int _colon = 0x3a;
  static const int _comma = 0x2c;
  static const int _minus = 0x2d;
  static const int _plus = 0x2b;
  static const int _dot = 0x2e;
  static const int _zero = 0x30;

  final String _source;
  int _pos = 0;
  int _depth = 0;
  int _nodes = 0;

  Object? parse() {
    if (_source.length > StaticDataLiteral.maxLength) {
      throw const StaticLiteralException(StaticLiteralFailure.tooLarge);
    }
    _skipWhitespace();
    final value = _parseValue();
    _skipWhitespace();
    if (_pos != _source.length) throw _malformed;
    return value;
  }

  Object? _parseValue() {
    _skipWhitespace();
    final char = _peek;
    if (char == null) throw _malformed;
    _countNode();
    if (char == _openBrace) return _parseObject();
    if (char == _openBracket) return _parseArray();
    if (char == _quoteDouble || char == _quoteSingle) return _parseString(char);
    if (char == _minus || _isDigit(char)) return _parseNumber();
    if (_isIdentifierStart(char)) return _parseWord();
    throw _unsupported;
  }

  Map<String, Object?> _parseObject() {
    _enterContainer();
    try {
      _pos++;
      final result = <String, Object?>{};
      _skipWhitespace();
      if (_peek == _closeBrace) {
        _pos++;
        return result;
      }
      while (true) {
        _skipWhitespace();
        final key = _parseKey();
        _skipWhitespace();
        if (_peek != _colon) throw _malformed;
        _pos++;
        // 重复键会引入「后写覆盖」的歧义，直接拒绝。
        if (result.containsKey(key)) throw _malformed;
        result[key] = _parseValue();
        _skipWhitespace();
        final next = _peek;
        if (next == _comma) {
          _pos++;
          _skipWhitespace();
          // 拒绝尾随逗号，保持严格子集。
          if (_peek == _closeBrace) throw _malformed;
          continue;
        }
        if (next == _closeBrace) {
          _pos++;
          return result;
        }
        throw _malformed;
      }
    } finally {
      _depth--;
    }
  }

  List<Object?> _parseArray() {
    _enterContainer();
    try {
      _pos++;
      final result = <Object?>[];
      _skipWhitespace();
      if (_peek == _closeBracket) {
        _pos++;
        return result;
      }
      while (true) {
        result.add(_parseValue());
        _skipWhitespace();
        final next = _peek;
        if (next == _comma) {
          _pos++;
          _skipWhitespace();
          if (_peek == _closeBracket) throw _malformed;
          continue;
        }
        if (next == _closeBracket) {
          _pos++;
          return result;
        }
        throw _malformed;
      }
    } finally {
      _depth--;
    }
  }

  String _parseKey() {
    final char = _peek;
    if (char == null) throw _malformed;
    final String key;
    if (char == _quoteDouble || char == _quoteSingle) {
      key = _parseString(char);
    } else if (_isIdentifierStart(char)) {
      final start = _pos;
      while (true) {
        final next = _peek;
        if (next == null || !_isIdentifierPart(next)) break;
        _pos++;
      }
      key = _source.substring(start, _pos);
    } else {
      throw _unsupported;
    }
    if (key.length > StaticDataLiteral.maxStringLength) throw _tooComplex;
    if (StaticDataLiteral.reservedKeys.contains(key)) throw _unsupported;
    return key;
  }

  String _parseString(int quote) {
    _pos++;
    final out = StringBuffer();
    while (true) {
      final char = _peek;
      if (char == null) throw _malformed;
      if (char == quote) {
        _pos++;
        return out.toString();
      }
      if (char == _backslash) {
        _pos++;
        _parseEscape(out);
        continue;
      }
      // 裸控制字符（含未转义换行）在 JSON / JS 字符串中都不允许。
      if (char < 0x20 || char == 0x7f) throw _malformed;
      _pos++;
      out.writeCharCode(char);
      if (out.length > StaticDataLiteral.maxStringLength) throw _tooComplex;
    }
  }

  void _parseEscape(StringBuffer out) {
    final char = _peek;
    if (char == null) throw _malformed;
    _pos++;
    if (char == 0x75) {
      _writeUnicodeEscape(out);
      return;
    }
    final decoded = switch (char) {
      0x22 => '"',
      0x27 => "'",
      0x5c => r'\',
      0x2f => '/',
      0x62 => '\b',
      0x66 => '\f',
      0x6e => '\n',
      0x72 => '\r',
      0x74 => '\t',
      _ => null,
    };
    if (decoded == null) throw _unsupported;
    out.write(decoded);
  }

  void _writeUnicodeEscape(StringBuffer out) {
    final unit = _readHexUnit();
    if (unit >= 0xd800 && unit <= 0xdbff) {
      // 高代理项必须紧跟 `\uXXXX` 低代理项，避免产生孤立代理项。
      if (_peek != _backslash) throw _malformed;
      _pos++;
      if (_peek != 0x75) throw _malformed;
      _pos++;
      final low = _readHexUnit();
      if (low < 0xdc00 || low > 0xdfff) throw _malformed;
      out.writeCharCode(0x10000 + ((unit - 0xd800) << 10) + (low - 0xdc00));
      return;
    }
    if (unit >= 0xdc00 && unit <= 0xdfff) throw _malformed;
    out.writeCharCode(unit);
  }

  int _readHexUnit() {
    var value = 0;
    for (var i = 0; i < 4; i++) {
      final char = _peek;
      if (char == null) throw _malformed;
      final digit = _hexValue(char);
      if (digit < 0) throw _malformed;
      value = value * 16 + digit;
      _pos++;
    }
    return value;
  }

  num _parseNumber() {
    final start = _pos;
    if (_peek == _minus) _pos++;
    final first = _peek;
    if (first == null || !_isDigit(first)) throw _malformed;
    if (first == _zero) {
      _pos++;
      final next = _peek;
      if (next != null && _isDigit(next)) throw _malformed;
    } else {
      _consumeDigits();
    }
    if (_peek == _dot) {
      _pos++;
      final digit = _peek;
      if (digit == null || !_isDigit(digit)) throw _malformed;
      _consumeDigits();
    }
    final exponent = _peek;
    if (exponent == 0x65 || exponent == 0x45) {
      _pos++;
      final sign = _peek;
      if (sign == _plus || sign == _minus) _pos++;
      final digit = _peek;
      if (digit == null || !_isDigit(digit)) throw _malformed;
      _consumeDigits();
    }
    final value = num.tryParse(_source.substring(start, _pos));
    if (value == null || !value.isFinite) throw _malformed;
    return value;
  }

  void _consumeDigits() {
    while (true) {
      final char = _peek;
      if (char == null || !_isDigit(char)) return;
      _pos++;
    }
  }

  Object? _parseWord() {
    final start = _pos;
    while (true) {
      final char = _peek;
      if (char == null || !_isIdentifierPart(char)) break;
      _pos++;
    }
    final word = _source.substring(start, _pos);
    if (word == 'true') return true;
    if (word == 'false') return false;
    if (word == 'null') return null;
    // 裸标识符（例如变量名或函数引用）不属于数据字面量。
    throw _unsupported;
  }

  void _countNode() {
    _nodes++;
    if (_nodes > StaticDataLiteral.maxNodes) throw _tooComplex;
  }

  void _enterContainer() {
    if (_depth >= StaticDataLiteral.maxDepth) throw _tooDeep;
    _depth++;
  }

  int? get _peek => _pos < _source.length ? _source.codeUnitAt(_pos) : null;

  void _skipWhitespace() {
    while (true) {
      final char = _peek;
      if (char == 0x20 || char == 0x09 || char == 0x0a || char == 0x0d) {
        _pos++;
        continue;
      }
      return;
    }
  }

  static bool _isDigit(int char) => char >= 0x30 && char <= 0x39;

  static bool _isIdentifierStart(int char) =>
      (char >= 0x41 && char <= 0x5a) ||
      (char >= 0x61 && char <= 0x7a) ||
      char == 0x5f ||
      char == 0x24;

  static bool _isIdentifierPart(int char) =>
      _isIdentifierStart(char) || _isDigit(char);

  static int _hexValue(int char) {
    if (char >= 0x30 && char <= 0x39) return char - 0x30;
    if (char >= 0x41 && char <= 0x46) return char - 0x41 + 10;
    if (char >= 0x61 && char <= 0x66) return char - 0x61 + 10;
    return -1;
  }
}
