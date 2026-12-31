/// 受限的静态纯字符串 JS 子集。
///
/// 仅支持精确形式的纯字符串组合：
/// - `String(result).split(<分隔符>).join(<连接符>)`
/// - `result.split(<分隔符>).join(<连接符>)`
/// - 常量字符串字面量：`'<文本>'` / `"<文本>"`（可带结尾分号）
///
/// 其中 `<分隔符>` 只能是字符串字面量或
/// `String.fromCharCode(数字[, 数字...])`，`<连接符>` 只能是字符串字面量，
/// 脚本末尾可选一个分号。这里不执行真实 JS，不解析正则、变量、条件、
/// 查表、循环或任何额外语句。
library;

class StaticPureJsOutcome {
  const StaticPureJsOutcome._({
    required this.supported,
    this.values = const <String>[],
    this.reason,
    this.isConstantLiteral = false,
  });

  const StaticPureJsOutcome.unsupported(String reason)
    : this._(supported: false, reason: reason);

  final bool supported;
  final List<String> values;
  final String? reason;

  /// 是否来自与 `result` 无关的常量字符串字面量脚本。
  final bool isConstantLiteral;
}

class StaticPureJs {
  StaticPureJs._();

  static const int maxScriptLength = 4096;
  static const int maxTokens = 64;
  static const int maxContentLength = 262144;
  static const int maxOutputLength = 65536;
  static const int maxLiteralLength = 64;
  static const int maxSeparatorLength = 8;
  static const int maxCharCodeArgs = 4;

  static StaticPureJsOutcome evaluate(String script, {required String result}) {
    final trimmed = script.trim();
    if (trimmed.isEmpty) {
      return const StaticPureJsOutcome.unsupported('脚本为空');
    }
    if (trimmed.length > maxScriptLength) {
      return const StaticPureJsOutcome.unsupported('脚本超出受限长度上限');
    }

    final lexed = _Lexer(
      trimmed,
      maxTokens: maxTokens,
      maxLiteralLength: maxLiteralLength,
    ).lex();
    if (lexed.error != null) {
      return StaticPureJsOutcome.unsupported(lexed.error!);
    }
    if (lexed.tokens.isEmpty) {
      return const StaticPureJsOutcome.unsupported('脚本为空');
    }

    // 常量字符串字面量：脚本与 `result` 无关，可直接静态求值。
    // 必须在正文输入长度校验之前先识别，避免无关的长输入误拒常量脚本。
    final literal = _constantLiteral(lexed.tokens);
    if (literal != null) {
      if (literal.length > maxOutputLength) {
        return const StaticPureJsOutcome.unsupported('输出内容超出受限长度上限');
      }
      return StaticPureJsOutcome._(
        supported: true,
        values: <String>[literal],
        isConstantLiteral: true,
      );
    }

    if (result.length > maxContentLength) {
      return const StaticPureJsOutcome.unsupported('输入内容超出受限长度上限');
    }

    final parsed = _TemplateParser(
      lexed.tokens,
      maxSeparatorLength: maxSeparatorLength,
      maxCharCodeArgs: maxCharCodeArgs,
    ).parse();
    if (parsed.error != null) {
      return StaticPureJsOutcome.unsupported(parsed.error!);
    }

    final separator = parsed.separator!;
    final join = parsed.join!;
    if (join.length > separator.length) {
      final maxInputLength =
          (maxOutputLength * separator.length) ~/ join.length;
      if (result.length > maxInputLength) {
        return const StaticPureJsOutcome.unsupported('输出内容超出受限长度上限');
      }
    }

    final output = result.replaceAll(separator, join);
    if (output.length > maxOutputLength) {
      return const StaticPureJsOutcome.unsupported('输出内容超出受限长度上限');
    }
    return StaticPureJsOutcome._(supported: true, values: <String>[output]);
  }

  /// 识别「单个字符串字面量（可带结尾分号）」形式的常量脚本。
  ///
  /// 仅在 token 序列完全由一个字面量（及可选的 `;`）组成时返回该字面量，
  /// 其余形态一律返回 null（交给 [ _TemplateParser ] 判定为不支持）。
  static String? _constantLiteral(List<_Token> tokens) {
    if (tokens.isEmpty) return null;
    if (tokens.length > 2) return null;
    final head = tokens.first;
    if (head.kind != _TokenKind.string) return null;
    if (tokens.length == 2) {
      final tail = tokens[1];
      if (tail.kind != _TokenKind.punctuation || tail.text != ';') return null;
    }
    return head.text;
  }
}

enum _TokenKind { identifier, string, number, punctuation }

class _Token {
  const _Token(this.kind, this.text);

  final _TokenKind kind;
  final String text;
}

class _LexResult {
  const _LexResult(this.tokens, this.error);

  const _LexResult.failure(String error) : this(const <_Token>[], error);

  final List<_Token> tokens;
  final String? error;
}

class _Lexer {
  _Lexer(
    this.source, {
    required this.maxTokens,
    required this.maxLiteralLength,
  });

  final String source;
  final int maxTokens;
  final int maxLiteralLength;
  int index = 0;

  _LexResult lex() {
    final tokens = <_Token>[];
    while (index < source.length) {
      final c = source.codeUnitAt(index);
      if (_isWhitespace(c)) {
        index++;
        continue;
      }
      if (tokens.length >= maxTokens) {
        return const _LexResult.failure('脚本 token 数超出受限上限');
      }
      if (_isIdentifierStart(c)) {
        tokens.add(_Token(_TokenKind.identifier, _readIdentifier()));
        continue;
      }
      if (_isDigit(c)) {
        tokens.add(_Token(_TokenKind.number, _readNumber()));
        continue;
      }
      if (c == 0x27 || c == 0x22) {
        final decoded = _readString(c);
        if (decoded.error != null) {
          return _LexResult.failure(decoded.error!);
        }
        tokens.add(_Token(_TokenKind.string, decoded.value!));
        continue;
      }
      if (_isPunctuation(c)) {
        tokens.add(_Token(_TokenKind.punctuation, String.fromCharCode(c)));
        index++;
        continue;
      }
      return const _LexResult.failure('脚本包含不支持的字符或运算符');
    }
    return _LexResult(tokens, null);
  }

  String _readIdentifier() {
    final start = index;
    while (index < source.length &&
        _isIdentifierPart(source.codeUnitAt(index))) {
      index++;
    }
    return source.substring(start, index);
  }

  String _readNumber() {
    final start = index;
    while (index < source.length && _isDigit(source.codeUnitAt(index))) {
      index++;
    }
    return source.substring(start, index);
  }

  _DecodedString _readString(int quote) {
    index++;
    final buffer = StringBuffer();
    while (index < source.length) {
      final c = source.codeUnitAt(index);
      if (c == quote) {
        index++;
        return _DecodedString(buffer.toString(), null);
      }
      if (c == 0x0A || c == 0x0D) {
        return const _DecodedString.failure('字符串字面量不合法');
      }
      if (buffer.length >= maxLiteralLength) {
        return const _DecodedString.failure('字符串字面量超出受限长度上限');
      }
      if (c != 0x5C) {
        buffer.writeCharCode(c);
        index++;
        continue;
      }

      index++;
      if (index >= source.length) {
        return const _DecodedString.failure('字符串字面量不合法');
      }
      final escaped = source.codeUnitAt(index);
      switch (escaped) {
        case 0x27:
        case 0x22:
        case 0x5C:
        case 0x2F:
          buffer.writeCharCode(escaped);
          index++;
          break;
        case 0x6E: // n
          buffer.writeCharCode(0x0A);
          index++;
          break;
        case 0x72: // r
          buffer.writeCharCode(0x0D);
          index++;
          break;
        case 0x74: // t
          buffer.writeCharCode(0x09);
          index++;
          break;
        case 0x62: // b
          buffer.writeCharCode(0x08);
          index++;
          break;
        case 0x66: // f
          buffer.writeCharCode(0x0C);
          index++;
          break;
        case 0x76: // v
          buffer.writeCharCode(0x0B);
          index++;
          break;
        case 0x30: // 0
          buffer.writeCharCode(0x00);
          index++;
          break;
        case 0x78: // x
          final hex = _readHexEscape(index + 1, 2);
          if (hex == null) {
            return const _DecodedString.failure('字符串转义不受支持');
          }
          buffer.writeCharCode(hex);
          index += 3;
          break;
        case 0x75: // u
          final hex = _readHexEscape(index + 1, 4);
          if (hex == null) {
            return const _DecodedString.failure('字符串转义不受支持');
          }
          buffer.writeCharCode(hex);
          index += 5;
          break;
        default:
          return const _DecodedString.failure('字符串转义不受支持');
      }
    }
    return const _DecodedString.failure('字符串字面量不合法');
  }

  /// 读取 [count] 位严格十六进制数字（不接受正负号、空白或前缀）。
  int? _readHexEscape(int start, int count) {
    if (start + count > source.length) {
      return null;
    }
    var value = 0;
    for (var i = 0; i < count; i++) {
      final c = source.codeUnitAt(start + i);
      final int digit;
      if (c >= 0x30 && c <= 0x39) {
        digit = c - 0x30;
      } else if (c >= 0x41 && c <= 0x46) {
        digit = c - 0x41 + 10;
      } else if (c >= 0x61 && c <= 0x66) {
        digit = c - 0x61 + 10;
      } else {
        return null;
      }
      value = value * 16 + digit;
    }
    return value;
  }

  static bool _isWhitespace(int c) {
    return c == 0x20 ||
        c == 0x09 ||
        c == 0x0A ||
        c == 0x0D ||
        c == 0x0C ||
        c == 0x0B;
  }

  static bool _isIdentifierStart(int c) {
    return (c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A) ||
        c == 0x5F ||
        c == 0x24;
  }

  static bool _isIdentifierPart(int c) {
    return _isIdentifierStart(c) || _isDigit(c);
  }

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  static bool _isPunctuation(int c) {
    return c == 0x28 || // (
        c == 0x29 || // )
        c == 0x2E || // .
        c == 0x2C || // ,
        c == 0x3B; // ;
  }
}

class _DecodedString {
  const _DecodedString(this.value, this.error);

  const _DecodedString.failure(String error) : this(null, error);

  final String? value;
  final String? error;
}

class _ParsedTemplate {
  const _ParsedTemplate({this.separator, this.join, this.error});

  const _ParsedTemplate.failure(String error) : this(error: error);

  final String? separator;
  final String? join;
  final String? error;
}

class _TemplateParser {
  _TemplateParser(
    this.tokens, {
    required this.maxSeparatorLength,
    required this.maxCharCodeArgs,
  });

  final List<_Token> tokens;
  final int maxSeparatorLength;
  final int maxCharCodeArgs;
  int pos = 0;

  _ParsedTemplate parse() {
    if (_isIdentifier('String')) {
      pos++;
      if (!_takePunctuation('(') ||
          !_takeIdentifier('result') ||
          !_takePunctuation(')')) {
        return const _ParsedTemplate.failure(
          '仅支持 String(result).split(...).join(...) 或 result.split(...).join(...)',
        );
      }
    } else if (_isIdentifier('result')) {
      pos++;
    } else {
      return const _ParsedTemplate.failure(
        '仅支持 String(result).split(...).join(...) 或 result.split(...).join(...)',
      );
    }

    if (!_takePunctuation('.') ||
        !_takeIdentifier('split') ||
        !_takePunctuation('(')) {
      return const _ParsedTemplate.failure('仅支持 split 后接 join 的纯字符串组合');
    }

    final String separator;
    if (_isIdentifier('String')) {
      pos++;
      if (!_takePunctuation('.') ||
          !_takeIdentifier('fromCharCode') ||
          !_takePunctuation('(')) {
        return const _ParsedTemplate.failure(
          'split 分隔符仅支持字符串字面量或 String.fromCharCode(...)',
        );
      }
      final codes = <int>[];
      if (_isPunctuation(')')) {
        return const _ParsedTemplate.failure('String.fromCharCode 至少需要一个字符码');
      }
      while (true) {
        final token = _peek();
        if (token == null || token.kind != _TokenKind.number) {
          return const _ParsedTemplate.failure('String.fromCharCode 仅支持数字字面量');
        }
        pos++;
        final code = int.tryParse(token.text);
        if (code == null || code < 0 || code > 0xFFFF) {
          return const _ParsedTemplate.failure('String.fromCharCode 字符码超出受限范围');
        }
        codes.add(code);
        if (codes.length > maxCharCodeArgs) {
          return const _ParsedTemplate.failure(
            'String.fromCharCode 参数个数超出受限上限',
          );
        }
        if (_takePunctuation(',')) {
          if (_isPunctuation(')')) {
            return const _ParsedTemplate.failure('String.fromCharCode 参数格式不合法');
          }
          continue;
        }
        break;
      }
      if (!_takePunctuation(')')) {
        return const _ParsedTemplate.failure('String.fromCharCode 参数格式不合法');
      }
      separator = String.fromCharCodes(codes);
    } else {
      final literal = _takeString();
      if (literal == null) {
        return const _ParsedTemplate.failure(
          'split 分隔符仅支持字符串字面量或 String.fromCharCode(...)',
        );
      }
      separator = literal;
    }

    if (!_takePunctuation(')') ||
        !_takePunctuation('.') ||
        !_takeIdentifier('join') ||
        !_takePunctuation('(')) {
      return const _ParsedTemplate.failure('仅支持 split 后接 join 的纯字符串组合');
    }
    final join = _takeString();
    if (join == null) {
      return const _ParsedTemplate.failure('join 连接符仅支持字符串字面量');
    }
    if (!_takePunctuation(')')) {
      return const _ParsedTemplate.failure('join 连接符仅支持字符串字面量');
    }
    if (_isPunctuation(';')) {
      pos++;
    }
    if (pos != tokens.length) {
      return const _ParsedTemplate.failure(
        '仅支持精确的 split(...).join(...) 组合，拒绝额外语句或未知语法',
      );
    }
    if (separator.isEmpty) {
      return const _ParsedTemplate.failure('split 分隔符不能为空');
    }
    if (separator.length > maxSeparatorLength) {
      return const _ParsedTemplate.failure('split 分隔符超出受限长度上限');
    }
    return _ParsedTemplate(separator: separator, join: join);
  }

  _Token? _peek() {
    if (pos >= tokens.length) {
      return null;
    }
    return tokens[pos];
  }

  bool _isIdentifier(String text) {
    final token = _peek();
    return token != null &&
        token.kind == _TokenKind.identifier &&
        token.text == text;
  }

  bool _isPunctuation(String text) {
    final token = _peek();
    return token != null &&
        token.kind == _TokenKind.punctuation &&
        token.text == text;
  }

  bool _takeIdentifier(String text) {
    if (!_isIdentifier(text)) {
      return false;
    }
    pos++;
    return true;
  }

  bool _takePunctuation(String text) {
    if (!_isPunctuation(text)) {
      return false;
    }
    pos++;
    return true;
  }

  String? _takeString() {
    final token = _peek();
    if (token == null || token.kind != _TokenKind.string) {
      return null;
    }
    pos++;
    return token.text;
  }
}
