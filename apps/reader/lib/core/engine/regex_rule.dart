/// `:` 正则规则、`##` 正则替换与 `replaceRegex` 规则的实现。
///
/// `replaceRegex`（Legado `ContentRule.replaceRegex`）在 Legado 中走
/// `AnalyzeRule.getString`，因此除 `##pattern##replacement`、`##pattern##`、
/// `/pattern/flags`（无捕获组展开的字面量替换）外，还支持 `@js:` /
/// `<js>...</js>` 脚本形态：脚本全局 `result` 为当前正文文本，脚本返回的
/// 字符串即替换后的正文（见 [applyReplaceRule]）。
class RegexRule {
  RegexRule._();

  /// 已编译正则缓存上限：超限即整体清空后重新缓存（单个书源的规则 pattern
  /// 数量有限，64 条足以覆盖一轮解析）。
  static const int _maxCacheSize = 64;

  /// 已编译正则缓存（pattern → `dotAll` 正则）。`RegExp` 不可变，同一
  /// isolate 内可安全复用，避免每个条目重复编译规则带来的主线程开销。
  static final Map<String, RegExp> _cache = <String, RegExp>{};

  /// 替换串中的捕获组引用（`$1` 与 `${1}`）。
  static final RegExp _replacementGroupRef = RegExp(r'\$(\d+)|\$\{(\d+)\}');

  /// 取（必要时编译并缓存）[pattern] 对应的正则，语法错误时抛出。
  static RegExp _compiled(String pattern) {
    final cached = _cache[pattern];
    if (cached != null) return cached;
    final reg = RegExp(pattern, dotAll: true);
    if (_cache.length >= _maxCacheSize) _cache.clear();
    _cache[pattern] = reg;
    return reg;
  }

  /// 执行 `:pattern` 正则规则。
  ///
  /// 有捕获组时取第 1 组，否则取整个匹配；[all] 为 false 时只取第一个匹配。
  static List<String> evaluate(
    Object? content,
    String pattern, {
    required bool all,
    required List<String> logs,
  }) {
    if (content == null) return const <String>[];
    final text = content is String ? content : content.toString();
    if (pattern.isEmpty) return const <String>[];
    final RegExp reg;
    try {
      reg = _compiled(pattern);
    } catch (e) {
      logs.add('[regex] 正则语法错误: $pattern -> $e');
      return const <String>[];
    }
    final out = <String>[];
    for (final match in reg.allMatches(text)) {
      final value = match.groupCount >= 1
          ? (match.group(1) ?? match.group(0) ?? '')
          : (match.group(0) ?? '');
      final trimmed = value.trim();
      if (trimmed.isEmpty) continue;
      out.add(trimmed);
      if (!all) break;
    }
    return out;
  }

  /// 对结果字符串执行 `##` 正则替换。
  ///
  /// 替换串支持 `$1`..`$9` 与 `${1}` 形式的捕获组引用；
  /// [replaceAll] 为 false 时只替换第一个匹配（与 Legado 一致）。
  static String replace(
    String input,
    String pattern,
    String replacement, {
    required bool replaceAll,
    required List<String> logs,
  }) {
    if (pattern.isEmpty) return input;
    final RegExp reg;
    try {
      reg = _compiled(pattern);
    } catch (e) {
      logs.add('[replace] 正则语法错误: $pattern -> $e');
      return input;
    }
    String expand(Match match) {
      if (!replacement.contains(r'$')) return replacement;
      return replacement.replaceAllMapped(_replacementGroupRef, (m) {
        final idx = int.tryParse(m.group(1) ?? m.group(2) ?? '');
        if (idx == null || idx < 0 || idx > match.groupCount) return '';
        return match.group(idx) ?? '';
      });
    }

    try {
      return replaceAll
          ? input.replaceAllMapped(reg, expand)
          : input.replaceFirstMapped(reg, expand);
    } catch (e) {
      logs.add('[replace] 替换执行失败: $pattern -> $e');
      return input;
    }
  }

  /// 取 `@js:` / `<js>...</js>` 形态 `replaceRegex` 里的脚本；非 JS 形态返回
  /// null。
  ///
  /// 与规则引擎路由一致，只认 `@js:` 前缀（`@js` 后必须有冒号）与
  /// `<js>...</js>` 标签，不接受 `@js` 裸前缀。
  static String? jsScriptOf(String rule) {
    final trimmed = rule.trim();
    if (trimmed.startsWith('@js:')) return trimmed.substring(4);
    if (trimmed.startsWith('<js>')) {
      final close = trimmed.lastIndexOf('</js>');
      if (close < 0) return trimmed.substring(4);
      return trimmed.substring(4, close);
    }
    return null;
  }

  /// 执行一条 `replaceRegex` 规则（Legado `ContentRule.replaceRegex` 语义）。
  ///
  /// - `@js:` / `<js>` 形态：调用 [runJs]，脚本以 [input] 为 `result`；脚本
  ///   返回的字符串（可为空串，表示正文被全部过滤）作为替换后的正文。
  ///   [runJs] 抛错、返回 null，或未注入 [runJs] 时**保留原文**并记日志
  ///   （`degraded: true`），避免 JS 失败把整章正文吞掉；此时不产出用于
  ///   报错的 `error`。
  /// - `##pattern##replacement`、`##pattern##`、`/pattern/flags`（`i`/`m`/
  ///   `s`）与裸正则形态：与正文解析现有实现一致，`replaceAll` 字面量替换
  ///   （不展开 `$1`）；`replacement` 缺省为空串（删除匹配）。
  /// - 正则语法错误时保留原文并记日志，同时把异常放进 `error`，由调用方按
  ///   既有 `invalidFormat` 诊断风格报错。
  static Future<ReplaceRegexResult> applyReplaceRule(
    String input,
    String rule, {
    required List<String> logs,
    Future<String?> Function(String script, String result)? runJs,
  }) async {
    final script = jsScriptOf(rule);
    if (script != null) {
      if (runJs == null) {
        logs.add('[replace] 未注入 JS 求值器，@js: 替换规则已跳过，保留原文');
        return ReplaceRegexResult(input, degraded: true);
      }
      try {
        final value = await runJs(script, input);
        if (value == null) {
          logs.add('[replace] @js: 替换脚本执行失败，保留原文');
          return ReplaceRegexResult(input, degraded: true);
        }
        return ReplaceRegexResult(value);
      } catch (e) {
        logs.add('[replace] @js: 替换脚本执行失败，保留原文: $e');
        return ReplaceRegexResult(input, degraded: true);
      }
    }
    return _applyRegexRule(input, rule.trim(), logs);
  }

  /// 非 JS 形态的 `replaceRegex`：`##pattern##replacement`、`##pattern##`、
  /// `/pattern/flags` 与裸正则。
  static ReplaceRegexResult _applyRegexRule(
    String input,
    String rule,
    List<String> logs,
  ) {
    if (rule.isEmpty) return ReplaceRegexResult(input);
    var expr = rule;
    var replacement = '';
    var caseSensitive = true;
    var multiLine = false;
    var dotAll = false;
    if (rule.startsWith('##')) {
      // ##pattern##replacement 形式（replacement 可省，省略即删除匹配）。
      final parts = rule.split('##');
      expr = parts.length >= 2 ? parts[1] : '';
      replacement = parts.length >= 3 ? parts.sublist(2).join('##') : '';
    } else if (rule.startsWith('/') && rule.lastIndexOf('/') > 0) {
      final last = rule.lastIndexOf('/');
      expr = rule.substring(1, last);
      final flags = rule.substring(last + 1);
      caseSensitive = !flags.contains('i');
      multiLine = flags.contains('m');
      dotAll = flags.contains('s');
    }
    try {
      final reg = RegExp(
        expr,
        caseSensitive: caseSensitive,
        multiLine: multiLine,
        dotAll: dotAll,
      );
      return ReplaceRegexResult(input.replaceAll(reg, replacement));
    } catch (e) {
      logs.add('[replace] 正则语法错误: $rule -> $e');
      return ReplaceRegexResult(input, error: e);
    }
  }
}

/// `replaceRegex` 规则的求值结果。
class ReplaceRegexResult {
  const ReplaceRegexResult(this.text, {this.degraded = false, this.error});

  /// 替换后的正文；执行失败时为原文。
  final String text;

  /// JS 脚本未执行成功（未注入求值器 / 抛错 / 返回 null），已保留原文，
  /// 正文仍可正常展示。
  final bool degraded;

  /// 规则本身非法（正则语法错误等），由调用方按既有 `invalidFormat` 报错。
  final Object? error;
}
