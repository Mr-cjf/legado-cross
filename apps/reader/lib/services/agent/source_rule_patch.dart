import '../../core/models/book_source.dart';

/// 规则补丁非法（字段不在白名单、类型不符或补丁为空）时抛出。
class SourceRulePatchException implements Exception {
  const SourceRulePatchException(this.message);

  final String message;

  @override
  String toString() => '规则补丁非法：$message';
}

/// 基于原书源的「定向规则补丁」：只允许修改规则相关字段，禁止改书源身份、
/// 名称、启用状态、排序等字段，避免 AI 借修复之名改动其他书源或目标身份。
///
/// 支持两种写法（可混用）：
/// - 规则对象整体（部分字段）补丁：`{'ruleSearch': {'name': 'h3@text'}}`
///   —— 只覆盖列出的子字段，其余子字段沿用原源；
/// - 点号路径补丁：`{'ruleSearch.name': 'h3@text', 'ruleContent.content': '#c@html'}`
///   —— 等价于上面的部分补丁。
///
/// 值为 `null` 表示清除该字段（规则子字段从原源规则对象中移除）。
///
/// 合并永远以正式库原源为基线：未在补丁内出现的字段（含 bookSourceUrl、
/// bookSourceName、sourceKey 及所有未知扩展字段）保持原源取值。
class SourceRulePatch {
  SourceRulePatch._(this._fields);

  /// 规范化后的补丁：顶层字段名 →（标量值 | 规则子字段 Map）。
  final Map<String, Object?> _fields;

  /// 允许直接打补丁的标量字段（值为 String 或 null）。
  static const Set<String> allowedScalarFields = <String>{
    'searchUrl',
    'exploreUrl',
    'header',
    'jsLib',
    'mainJs',
    'bookUrlPattern',
  };

  static const Set<String> _bookListRuleFields = <String>{
    'checkKeyWord',
    'bookList',
    'name',
    'author',
    'intro',
    'kind',
    'lastChapter',
    'updateTime',
    'bookUrl',
    'coverUrl',
    'wordCount',
  };

  static const Set<String> _bookInfoRuleFields = <String>{
    'init',
    'name',
    'author',
    'intro',
    'status',
    'kind',
    'lastChapter',
    'updateTime',
    'coverUrl',
    'tocUrl',
    'wordCount',
    'canReName',
    'downloadUrls',
  };

  static const Set<String> _tocRuleFields = <String>{
    'preUpdateJs',
    'chapterList',
    'chapterName',
    'chapterUrl',
    'formatJs',
    'isVolume',
    'isVip',
    'isPay',
    'updateTime',
    'nextTocUrl',
  };

  static const Set<String> _contentRuleFields = <String>{
    'content',
    'subContent',
    'title',
    'nextContentUrl',
    'webJs',
    'sourceRegex',
    'replaceRegex',
    'imageStyle',
    'imageDecode',
    'payAction',
    'callBackJs',
    'contentBatch',
    'maxBatchSize',
  };

  static const Set<String> _reviewRuleFields = <String>{
    'reviewUrl',
    'avatarRule',
    'contentRule',
    'postTimeRule',
    'reviewQuoteUrl',
    'voteUpUrl',
    'voteDownUrl',
    'postReviewUrl',
    'postQuoteUrl',
    'deleteUrl',
    'enabled',
  };

  /// 允许打补丁的规则对象字段 → 其允许的子字段白名单。
  static const Map<String, Set<String>> allowedRuleFields =
      <String, Set<String>>{
        'ruleSearch': _bookListRuleFields,
        'ruleExplore': _bookListRuleFields,
        'ruleBookInfo': _bookInfoRuleFields,
        'ruleToc': _tocRuleFields,
        'ruleContent': _contentRuleFields,
        'ruleReview': _reviewRuleFields,
      };

  /// 校验并规范化一份补丁；非法时抛 [SourceRulePatchException]。
  factory SourceRulePatch.parse(Map<String, dynamic> raw) {
    if (raw.isEmpty) {
      throw const SourceRulePatchException('规则补丁不能为空');
    }
    final fields = <String, Object?>{};
    for (final entry in raw.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) {
        throw const SourceRulePatchException('规则补丁字段名不能为空');
      }
      final dot = key.indexOf('.');
      final root = dot < 0 ? key : key.substring(0, dot);
      final sub = dot < 0 ? null : key.substring(dot + 1);
      if (sub != null && (sub.isEmpty || sub.contains('.'))) {
        throw SourceRulePatchException('规则补丁字段路径非法：$key');
      }
      if (allowedScalarFields.contains(root)) {
        if (sub != null) {
          throw SourceRulePatchException('字段 $root 不支持子字段写法：$key');
        }
        final value = entry.value;
        if (value != null && value is! String) {
          throw SourceRulePatchException('字段 $root 的值必须是字符串或 null');
        }
        fields[root] = value as String?;
        continue;
      }
      final ruleFields = allowedRuleFields[root];
      if (ruleFields == null) {
        throw SourceRulePatchException(
          '字段 $key 不在修复白名单内（禁止修改书源身份、名称、启用状态、排序等字段）',
        );
      }
      final Map<String, Object?> normalized;
      if (sub != null) {
        normalized = <String, Object?>{
          sub: _validateRuleValue(root, sub, entry.value, ruleFields),
        };
      } else {
        final value = entry.value;
        if (value is! Map) {
          throw SourceRulePatchException('字段 $root 的值必须是对象（子字段补丁）');
        }
        normalized = <String, Object?>{};
        for (final subEntry in value.entries) {
          final subKey = subEntry.key;
          if (subKey is! String || !ruleFields.contains(subKey)) {
            throw SourceRulePatchException(
              '字段 $root.$subKey 不在修复白名单内（允许字段：${ruleFields.join('、')}）',
            );
          }
          normalized[subKey] = _validateRuleValue(
            root,
            subKey,
            subEntry.value,
            ruleFields,
          );
        }
        if (normalized.isEmpty) {
          throw SourceRulePatchException('字段 $root 的补丁不能为空对象');
        }
      }
      final existing = fields[root];
      if (existing is Map<String, Object?>) {
        existing.addAll(normalized);
      } else {
        fields[root] = normalized;
      }
    }
    return SourceRulePatch._(fields);
  }

  static Object? _validateRuleValue(
    String root,
    String subKey,
    Object? value,
    Set<String> ruleFields,
  ) {
    if (!ruleFields.contains(subKey)) {
      throw SourceRulePatchException('字段 $root.$subKey 不在修复白名单内');
    }
    if (root == 'ruleContent' && subKey == 'maxBatchSize') {
      if (value != null && value is! int) {
        throw const SourceRulePatchException('字段 ruleContent.maxBatchSize 的值必须是整数或 null');
      }
      return value as int?;
    }
    if (root == 'ruleReview' && subKey == 'enabled') {
      if (value is! bool) {
        throw const SourceRulePatchException('字段 ruleReview.enabled 的值必须是布尔值');
      }
      return value;
    }
    if (value != null && value is! String) {
      throw SourceRulePatchException('字段 $root.$subKey 的值必须是字符串或 null');
    }
    return value as String?;
  }

  /// 补丁涉及的顶层字段（按规范化后的键）。
  List<String> get fields => _fields.keys.toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
    for (final entry in _fields.entries)
      entry.key: entry.value is Map<String, Object?>
          ? Map<String, dynamic>.from(entry.value! as Map<String, Object?>)
          : entry.value,
  };

  /// 以 [base] 为基线合并本补丁，返回新的候选书源。
  ///
  /// 身份（bookSourceUrl / bookSourceName / 内部 sourceKey 与导入原文）始终取自
  /// [base]，补丁无法改动它们。
  BookSource applyTo(BookSource base) {
    final merged = Map<String, dynamic>.from(base.toJson());
    for (final entry in _fields.entries) {
      final key = entry.key;
      final value = entry.value;
      if (value is Map<String, Object?>) {
        final current = merged[key];
        final ruleMap = current is Map
            ? Map<String, dynamic>.from(current)
            : <String, dynamic>{};
        for (final sub in value.entries) {
          if (sub.value == null) {
            ruleMap.remove(sub.key);
          } else {
            ruleMap[sub.key] = sub.value;
          }
        }
        merged[key] = ruleMap;
      } else if (value == null) {
        merged.remove(key);
      } else {
        merged[key] = value;
      }
    }
    // 身份字段强制还原为原源取值，杜绝借补丁替换目标。
    merged['bookSourceUrl'] = base.bookSourceUrl;
    merged['bookSourceName'] = base.bookSourceName;
    final parsed = BookSource.fromJson(merged);
    return parsed.copyWith(
      sourceKey: base.sourceKey,
      rawBookSourceUrl: base.rawBookSourceUrl,
    );
  }
}
