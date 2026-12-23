/// Legado 规则字符串的结构解析辅助：`##` 替换、组合分隔符拆分、模板解析。
class RuleParser {
  RuleParser._();

  /// 拆分 `##` 正则替换后缀。
  ///
  /// 形式：`规则##正则##替换`（替换可省略，表示删除匹配）；
  /// 末尾追加 `###` 表示替换全部匹配（否则只替换第一个，与 Legado 一致）。
  static ReplacementSplit splitReplacement(String rule) {
    final idx = rule.indexOf('##');
    if (idx < 0) {
      return ReplacementSplit(rule: rule);
    }
    var body = rule.substring(0, idx);
    var rest = rule.substring(idx + 2);
    var replaceAll = false;
    if (rest.endsWith('###')) {
      replaceAll = true;
      rest = rest.substring(0, rest.length - 3);
    }
    String pattern;
    String replacement;
    final second = rest.indexOf('##');
    if (second < 0) {
      pattern = rest;
      replacement = '';
    } else {
      pattern = rest.substring(0, second);
      replacement = rest.substring(second + 2);
    }
    return ReplacementSplit(
      rule: body,
      pattern: pattern,
      replacement: replacement,
      replaceAll: replaceAll,
    );
  }

  /// 在顶层（忽略引号、括号、`{{}}` 内部）按 [separator] 拆分规则。
  static List<String> splitTopLevel(String rule, String separator) {
    final out = <String>[];
    final buf = StringBuffer();
    var bracketDepth = 0;
    var parenDepth = 0;
    var braceDepth = 0;
    String? quote;
    for (var i = 0; i < rule.length; i++) {
      final c = rule[i];
      if (quote != null) {
        buf.write(c);
        if (c == '\\' && i + 1 < rule.length) {
          i++;
          buf.write(rule[i]);
        } else if (c == quote) {
          quote = null;
        }
        continue;
      }
      if (c == '\'' || c == '"') {
        quote = c;
        buf.write(c);
        continue;
      }
      if (c == '[') {
        bracketDepth++;
      } else if (c == ']' && bracketDepth > 0) {
        bracketDepth--;
      } else if (c == '(') {
        parenDepth++;
      } else if (c == ')' && parenDepth > 0) {
        parenDepth--;
      } else if (c == '{') {
        braceDepth++;
      } else if (c == '}' && braceDepth > 0) {
        braceDepth--;
      }
      if (bracketDepth == 0 &&
          parenDepth == 0 &&
          braceDepth == 0 &&
          rule.startsWith(separator, i)) {
        out.add(buf.toString());
        buf.clear();
        i += separator.length - 1;
        continue;
      }
      buf.write(c);
    }
    out.add(buf.toString());
    return out;
  }

  /// 判断规则是否包含 `{{...}}` 模板。
  static bool hasTemplate(String rule) => rule.contains('{{') && rule.contains('}}');

  /// 提取 `<js>...</js>` 中的脚本；无则返回 null。
  static String? extractJsTag(String rule) {
    final m = RegExp(r'<js>([\s\S]*?)</js>').firstMatch(rule);
    return m?.group(1);
  }
}

/// `##` 替换拆分结果。
class ReplacementSplit {
  const ReplacementSplit({
    required this.rule,
    this.pattern,
    this.replacement = '',
    this.replaceAll = false,
  });

  final String rule;
  final String? pattern;
  final String replacement;
  final bool replaceAll;

  bool get hasReplacement => pattern != null && pattern!.isNotEmpty;
}
