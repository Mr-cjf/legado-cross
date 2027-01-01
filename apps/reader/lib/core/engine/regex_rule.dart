/// `:` 正则规则与 `##` 正则替换的实现。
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
      return replacement.replaceAllMapped(
        _replacementGroupRef,
        (m) {
          final idx = int.tryParse(m.group(1) ?? m.group(2) ?? '');
          if (idx == null || idx < 0 || idx > match.groupCount) return '';
          return match.group(idx) ?? '';
        },
      );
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
}
