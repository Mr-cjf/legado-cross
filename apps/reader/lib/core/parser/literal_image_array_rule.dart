/// 「页面内 JSON 字面量图片数组」的受限静态提取（**不执行任何 JS**）。
///
/// 部分图片源的 `ruleContent.content` 是整段 `@js:` 脚本：它通过
/// `indexOf('<键名>')` 找到页面内联 JSON 里的字符串数组，再用
/// `indexOf('[')` / `indexOf(']')` 界定区间并按逗号切分，最后把每个条目
/// 拼成 `<img src=...>` 输出。本文件只做**保守的通用静态意图识别**：
/// - 仅认可同时出现「按键名定位 `[...]` 区间并 split」与「构造 `<img` 输出」
///   两类字面量的脚本形态；
/// - 不执行脚本、不解析任意 JavaScript、不扫描页面其它位置的图片。
///
/// 命中后只按 `jsonDecode` 读取该键的 JSON 字符串数组字面量，按原顺序返回
/// http(s) 地址。严格边界见各常量。
library;

import 'dart:convert';

/// 静态识别出的一条「页面内 JSON 字面量图片数组」规则。
class LiteralImageArrayRule {
  LiteralImageArrayRule._(this.key);

  /// 规则文本的最大长度（超限不做识别，避免大字符串扫描）。
  static const int maxRuleLength = 65536;

  static const int maxKeyLength = 64;
  static const int maxItems = 512;
  static const int maxItemLength = 2048;
  static const int maxArrayTextLength = 131072;

  /// 识别「数组解析」意图时向后查看的最大字符数。
  static const int intentWindow = 512;

  /// 规则文本中允许出现的候选键名数量上限（超出则放弃识别）。
  static const int maxCandidateKeys = 32;

  /// 页面中尝试定位该键的数组字面量的次数上限。
  static const int maxArrayCandidates = 64;

  /// 从静态识别出的页面内联 JSON 对象键名。
  final String key;

  static final RegExp _keyPattern = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]{0,63}$');

  /// 尝试从 [rule] 的 `@js:` / `<js>` 脚本中静态识别「字面量图片数组提取」
  /// 意图并返回对应规则。
  ///
  /// 只认可保守的通用形态；不匹配或无法确认时返回 null，绝不猜测。
  static LiteralImageArrayRule? tryParse(String? rule) {
    final text = rule?.trim() ?? '';
    if (text.isEmpty || text.length > maxRuleLength) return null;
    final script = _scriptBody(text);
    if (script == null || script.isEmpty) return null;
    final key = _detectKey(script);
    if (key == null) return null;
    return LiteralImageArrayRule._(key);
  }

  /// 取 `@js:` 后或 `<js>...</js>` 内的脚本文本；其它规则返回 null。
  static String? _scriptBody(String text) {
    final lower = text.toLowerCase();
    if (lower.startsWith('@js:')) {
      return text.substring(4);
    }
    if (lower.startsWith('<js>') && lower.endsWith('</js>')) {
      return text.substring(4, text.length - 5);
    }
    return null;
  }

  /// 从脚本中识别唯一的「数组键名」候选。
  ///
  /// 要求同时存在：
  /// - 输出意图：脚本字面量含 `<img`，并调用 `push(` 与 `join(`；
  /// - 数组解析意图：`indexOf('<键名>')` 之后 [intentWindow] 内出现
  ///   `indexOf('[')`、`indexOf(']')`、`substring(` 与 `split(`。
  /// 候选不唯一时放弃（返回 null），避免误抓。
  static String? _detectKey(String script) {
    if (!_hasImageOutputIntent(script)) return null;
    final candidates = <String>{};
    for (final call in _iterIndexOfStringCalls(script)) {
      if (candidates.contains(call.value)) continue;
      if (!_keyPattern.hasMatch(call.value)) continue;
      if (!_looksLikeArraySliceParse(script, call.end)) continue;
      candidates.add(call.value);
      if (candidates.length > maxCandidateKeys) return null;
    }
    if (candidates.length != 1) return null;
    return candidates.first;
  }

  /// 脚本是否有「构造 `<img` 文本并输出」的明确意图。
  static bool _hasImageOutputIntent(String script) {
    return _containsStringLiteralContaining(script, '<img') &&
        script.contains('push(') &&
        script.contains('join(');
  }

  /// 是否存在「取 `[`…`]` 区间再 `substring` / `split`」的数组解析形态。
  static bool _looksLikeArraySliceParse(String script, int from) {
    final end = from + intentWindow < script.length
        ? from + intentWindow
        : script.length;
    final window = script.substring(from, end);
    return _hasIndexOfLiteral(window, '[') &&
        _hasIndexOfLiteral(window, ']') &&
        window.contains('substring(') &&
        window.contains('split(');
  }

  static bool _hasIndexOfLiteral(String text, String literal) {
    for (final call in _iterIndexOfStringCalls(text)) {
      if (call.value == literal) return true;
    }
    return false;
  }

  /// 遍历 `indexOf('<字符串字面量>'...)` 调用，产出字面量文本与结束下标。
  static Iterable<({String value, int end})> _iterIndexOfStringCalls(
    String script,
  ) sync* {
    var i = 0;
    while (i < script.length) {
      final at = script.indexOf('indexOf', i);
      if (at < 0) return;
      i = at + 7;
      if (at > 0 && _isIdentPart(script.codeUnitAt(at - 1))) continue;
      final call = _readIndexOfStringArg(script, i);
      if (call != null) yield call;
    }
  }

  /// 读取 `indexOf(` 后的首个字符串字面量参数；不是该形态返回 null。
  static ({String value, int end})? _readIndexOfStringArg(
    String script,
    int from,
  ) {
    var i = from;
    while (i < script.length && _isJsWhitespace(script.codeUnitAt(i))) {
      i++;
    }
    if (i >= script.length || script.codeUnitAt(i) != 0x28) return null; // (
    i++;
    while (i < script.length && _isJsWhitespace(script.codeUnitAt(i))) {
      i++;
    }
    if (i >= script.length) return null;
    final quote = script.codeUnitAt(i);
    if (quote != 0x27 && quote != 0x22) return null; // ' or "
    i++;
    final start = i;
    while (i < script.length) {
      final c = script.codeUnitAt(i);
      if (c == 0x5C) {
        i += 2;
        continue;
      }
      if (c == quote) {
        return (value: script.substring(start, i), end: i + 1);
      }
      i++;
    }
    return null;
  }

  /// 脚本的字符串字面量（单/双/反引号）中是否包含 [needle]（大小写不敏感）。
  static bool _containsStringLiteralContaining(String script, String needle) {
    final lowerNeedle = needle.toLowerCase();
    var i = 0;
    while (i < script.length) {
      final c = script.codeUnitAt(i);
      if (c != 0x27 && c != 0x22 && c != 0x60) {
        i++;
        continue;
      }
      final quote = c;
      i++;
      final start = i;
      while (i < script.length) {
        final ch = script.codeUnitAt(i);
        if (ch == 0x5C) {
          i += 2;
          continue;
        }
        if (ch == quote) break;
        i++;
      }
      if (i < script.length) {
        if (script.substring(start, i).toLowerCase().contains(lowerNeedle)) {
          return true;
        }
        i++;
      }
    }
    return false;
  }

  /// 从 [html] 提取该键的字面量图片数组（按原顺序）。
  LiteralImageArrayExtraction extract(String html) {
    if (key.isEmpty ||
        key.length > maxKeyLength ||
        !_keyPattern.hasMatch(key)) {
      return const LiteralImageArrayExtraction._(
        values: <String>[],
        error: '字面量图片数组规则的键名非法',
      );
    }
    final quotedKey = '"$key"';
    var from = 0;
    var attempts = 0;
    while (attempts < maxArrayCandidates) {
      attempts++;
      final keyIndex = html.indexOf(quotedKey, from);
      if (keyIndex < 0) break;
      from = keyIndex + 1;
      var i = keyIndex + quotedKey.length;
      i = _skipWhitespace(html, i);
      if (i >= html.length || html.codeUnitAt(i) != 0x3A) continue; // ':'
      i = _skipWhitespace(html, i + 1);
      if (i >= html.length || html.codeUnitAt(i) != 0x5B) continue; // '['
      final end = _findArrayEnd(html, i);
      if (end < 0) continue;
      if (end - i + 1 > maxArrayTextLength) {
        return const LiteralImageArrayExtraction._(
          values: <String>[],
          error: '字面量图片数组文本超出长度上限',
          limitExceeded: true,
        );
      }
      final raw = html.substring(i, end + 1);
      final Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        continue;
      }
      if (decoded is! List) continue;
      if (decoded.length > maxItems) {
        return const LiteralImageArrayExtraction._(
          values: <String>[],
          error: '字面量图片数组条数超出上限',
          limitExceeded: true,
        );
      }
      final values = <String>[];
      var rejected = 0;
      for (final item in decoded) {
        if (item is! String) {
          rejected++;
          continue;
        }
        if (!isAllowedLiteralImageUrl(item)) {
          rejected++;
          continue;
        }
        values.add(item);
      }
      return LiteralImageArrayExtraction._(
        values: List<String>.unmodifiable(values),
        rejected: rejected,
      );
    }
    return const LiteralImageArrayExtraction._(values: <String>[]);
  }

  /// 是否是可接受的图片地址：只允许 http/https 绝对地址、无控制字符、
  /// 长度受限。
  static bool isAllowedLiteralImageUrl(String value) {
    if (value.isEmpty || value.length > maxItemLength) return false;
    for (final code in value.codeUnits) {
      if (code < 0x20 || code == 0x7f) return false;
    }
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    final scheme = uri.scheme.toLowerCase();
    return scheme == 'http' || scheme == 'https';
  }

  static bool _isJsWhitespace(int c) {
    return c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d;
  }

  static bool _isIdentPart(int c) {
    return (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        (c >= 0x30 && c <= 0x39) ||
        c == 0x5f ||
        c == 0x24;
  }

  static int _skipWhitespace(String text, int i) {
    while (i < text.length) {
      final c = text.codeUnitAt(i);
      if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
        i++;
        continue;
      }
      break;
    }
    return i;
  }

  /// 从 `[` 起找配对的 `]`（字符串感知）；未闭合返回 -1。
  static int _findArrayEnd(String text, int start) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    var i = start;
    while (i < text.length) {
      final c = text.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == 0x5C) {
          escaped = true;
        } else if (c == 0x22) {
          inString = false;
        }
        i++;
        continue;
      }
      if (c == 0x22) {
        inString = true;
      } else if (c == 0x5B || c == 0x7B) {
        depth++;
      } else if (c == 0x5D || c == 0x7D) {
        depth--;
        if (depth == 0) return c == 0x5D ? i : -1;
        if (depth < 0) return -1;
      }
      i++;
    }
    return -1;
  }
}

/// [LiteralImageArrayRule.extract] 的结果。
class LiteralImageArrayExtraction {
  const LiteralImageArrayExtraction._({
    required this.values,
    this.error = '',
    this.limitExceeded = false,
    this.rejected = 0,
  });

  /// 按原顺序通过的图片地址。
  final List<String> values;

  /// 失败原因（空串表示没有错误；未找到该键时也为空）。
  final String error;

  /// 是否因数量/长度上限被拒绝。
  final bool limitExceeded;

  /// 被拒绝的条目数（非字符串、非 http(s) 协议、含控制字符等）。
  final int rejected;
}
