import '../contracts/book_source_validator.dart';
import '../engine/source_rate_limiter.dart';
import '../json_reader.dart';
import '../models/book_source.dart';
import '../models/rules.dart';

/// 默认书源校验器：字段类型、取值约束、bookSourceUrl 唯一性（error）；
/// bookSourceUrl 为空/格式非法与 bookSourceName 为空仅给 warning（对齐 Legado
/// 的全量导入口径，不阻止导入）。
///
/// 未知字段（含规则对象内的未知字段）不做类型约束，以保持向前兼容。
class DefaultBookSourceValidator implements BookSourceValidator {
  const DefaultBookSourceValidator();

  static const Set<String> _stringFields = <String>{
    'bookSourceUrl',
    'bookSourceName',
    'bookSourceGroup',
    'bookUrlPattern',
    'jsLib',
    'concurrentRate',
    'header',
    'loginUrl',
    'loginUi',
    'loginCheckJs',
    'coverDecodeJs',
    'bookSourceComment',
    'variableComment',
    'exploreUrl',
    'exploreScreen',
    'searchUrl',
    'mainJs',
  };

  static const Set<String> _boolFields = <String>{
    'enabled',
    'enabledExplore',
    'enabledCookieJar',
    'eventListener',
    'customButton',
  };

  static const Set<String> _intFields = <String>{
    'bookSourceType',
    'customOrder',
    'lastUpdateTime',
    'respondTime',
    'weight',
  };

  static const Set<String> _ruleObjectFields = <String>{
    'ruleExplore',
    'ruleSearch',
    'ruleBookInfo',
    'ruleToc',
    'ruleContent',
    'ruleReview',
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
  };

  static const Map<String, Set<String>> _ruleStringFields =
      <String, Set<String>>{
        'ruleExplore': _bookListRuleFields,
        'ruleSearch': _bookListRuleFields,
        'ruleBookInfo': _bookInfoRuleFields,
        'ruleToc': _tocRuleFields,
        'ruleContent': _contentRuleFields,
        'ruleReview': _reviewRuleFields,
      };

  @override
  ValidationResult validate(BookSource source) {
    final issues = <ValidationIssue>[];
    _validateBookSourceUrl(source.bookSourceUrl, issues);

    if (source.bookSourceName.trim().isEmpty) {
      issues.add(
        const ValidationIssue(
          field: 'bookSourceName',
          message: '必填字段，不能为空',
          severity: ValidationSeverity.warning,
        ),
      );
    }

    if (source.bookSourceType < 0 ||
        source.bookSourceType > BookSource.maxBookSourceType) {
      issues.add(
        ValidationIssue(
          field: 'bookSourceType',
          message:
              '取值必须在 0–${BookSource.maxBookSourceType} 之间'
              '（0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频），'
              '实际为 ${source.bookSourceType}',
        ),
      );
    }

    if (source.respondTime < 0) {
      issues.add(
        ValidationIssue(
          field: 'respondTime',
          message: '不能为负数，实际为 ${source.respondTime}',
        ),
      );
    }

    final rate = source.concurrentRate;
    if (rate != null &&
        rate.isNotEmpty &&
        !ConcurrentRate.hasValidFormat(rate)) {
      issues.add(
        ValidationIssue(
          field: 'concurrentRate',
          message:
              '格式错误：${_describeConcurrentRateError(rate)}；'
              '应为 "间隔毫秒" 或 "次数/时间窗口毫秒"'
              '（如 "1000" 或 "20/60000"），实际为 "$rate"',
        ),
      );
    }

    final maxBatchSize = source.ruleContent.maxBatchSize;
    if (maxBatchSize != null &&
        (maxBatchSize < 1 || maxBatchSize > ContentRule.maxBatchSizeLimit)) {
      issues.add(
        ValidationIssue(
          field: 'ruleContent.maxBatchSize',
          message:
              '取值必须在 1–${ContentRule.maxBatchSizeLimit} 之间，'
              '实际为 $maxBatchSize',
        ),
      );
    }

    if (!_hasNonEmpty(source.searchUrl) &&
        !_hasNonEmpty(source.exploreUrl) &&
        !_hasNonEmpty(source.mainJs)) {
      issues.add(
        const ValidationIssue(
          field: 'searchUrl',
          message: '未配置搜索地址（searchUrl）、发现地址（exploreUrl）或纯 JS 书源（mainJs），该源无法使用',
          severity: ValidationSeverity.warning,
        ),
      );
    }

    return ValidationResult(issues);
  }

  @override
  ValidationResult validateJson(Object? rawJson) {
    if (rawJson is! Map) {
      return ValidationResult(<ValidationIssue>[
        ValidationIssue(
          field: 'bookSource',
          message: '书源必须是 JSON 对象，实际为 ${describeJsonType(rawJson)}',
        ),
      ]);
    }
    final json = Map<String, dynamic>.from(rawJson);
    return validateParsedJson(json, BookSource.fromJson(json));
  }

  /// 与 [validateJson] 等价，但复用调用方已解析出的书源模型，避免每条书源
  /// 重复执行一次 [BookSource.fromJson]。
  ///
  /// [json] 必须是解析出 [source] 的那份原始 JSON 对象（顶层字段类型检查以它
  /// 为准）；[source] 可以是它的等价模型（例如地址已规范化的副本）。
  /// 返回的 issues 与 [validateJson] 完全一致。
  ValidationResult validateParsedJson(
    Map<String, dynamic> json,
    BookSource source,
  ) {
    final issues = <ValidationIssue>[];
    _checkTopLevelTypes(json, issues);
    issues.addAll(validate(source).issues);
    return ValidationResult(issues);
  }

  @override
  ValidationResult validateAll(Iterable<BookSource> sources) {
    final issues = <ValidationIssue>[];
    final seenUrls = <String, int>{};
    var index = 0;
    for (final source in sources) {
      final prefix = '[$index]';
      final result = validate(source);
      for (final issue in result.issues) {
        issues.add(
          ValidationIssue(
            field: '$prefix.${issue.field}',
            message: issue.message,
            severity: issue.severity,
          ),
        );
      }
      final url = source.bookSourceUrl;
      if (url.trim().isNotEmpty) {
        final firstIndex = seenUrls[url];
        if (firstIndex != null) {
          issues.add(
            ValidationIssue(
              field: '$prefix.bookSourceUrl',
              message: 'bookSourceUrl 重复（与第 ${firstIndex + 1} 个书源相同：$url）',
            ),
          );
        } else {
          seenUrls[url] = index;
        }
      }
      index++;
    }
    return ValidationResult(issues);
  }

  @override
  ValidationResult validateBatchJson(List<Object?> rawItems) {
    final issues = <ValidationIssue>[];
    final seenUrls = <String, int>{};
    for (var i = 0; i < rawItems.length; i++) {
      final raw = rawItems[i];
      final prefix = '[$i]';
      if (raw is! Map) {
        issues.add(
          ValidationIssue(
            field: prefix,
            message: '书源必须是 JSON 对象，实际为 ${describeJsonType(raw)}',
          ),
        );
        continue;
      }
      final json = Map<String, dynamic>.from(raw);
      final result = validateJson(json);
      for (final issue in result.issues) {
        issues.add(
          ValidationIssue(
            field: '$prefix.${issue.field}',
            message: issue.message,
            severity: issue.severity,
          ),
        );
      }
      final url = json['bookSourceUrl'];
      if (url is String && url.trim().isNotEmpty) {
        final firstIndex = seenUrls[url];
        if (firstIndex != null) {
          issues.add(
            ValidationIssue(
              field: '$prefix.bookSourceUrl',
              message: 'bookSourceUrl 重复（与第 ${firstIndex + 1} 个书源相同：$url）',
            ),
          );
        } else {
          seenUrls[url] = i;
        }
      }
    }
    return ValidationResult(issues);
  }

  static void _validateBookSourceUrl(String url, List<ValidationIssue> issues) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      issues.add(
        const ValidationIssue(
          field: 'bookSourceUrl',
          message: '必填字段，不能为空',
          severity: ValidationSeverity.warning,
        ),
      );
      return;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      issues.add(
        ValidationIssue(
          field: 'bookSourceUrl',
          message: '必须是有效的 http/https URL（含协议与主机名），实际为 "$url"',
          severity: ValidationSeverity.warning,
        ),
      );
    }
  }

  static void _checkTopLevelTypes(
    Map<String, dynamic> json,
    List<ValidationIssue> issues,
  ) {
    for (final entry in json.entries) {
      final key = entry.key;
      final value = entry.value;
      if (value == null) continue;
      if (_stringFields.contains(key)) {
        if (value is! String) {
          issues.add(
            ValidationIssue(
              field: key,
              message: '字段类型错误：应为字符串，实际为 ${describeJsonType(value)}',
            ),
          );
        }
      } else if (_boolFields.contains(key)) {
        if (!_isBoolLike(value)) {
          issues.add(
            ValidationIssue(
              field: key,
              message: '字段类型错误：应为布尔值，实际为 ${describeJsonType(value)}',
            ),
          );
        }
      } else if (_intFields.contains(key)) {
        if (!_isIntLike(value)) {
          issues.add(
            ValidationIssue(
              field: key,
              message: '字段类型错误：应为整数，实际为 ${describeJsonType(value)}',
            ),
          );
        }
      } else if (_ruleObjectFields.contains(key)) {
        if (value is! Map) {
          issues.add(
            ValidationIssue(
              field: key,
              message: '字段类型错误：规则应为 JSON 对象，实际为 ${describeJsonType(value)}',
            ),
          );
        } else {
          _checkRuleTypes(key, Map<String, dynamic>.from(value), issues);
        }
      }
    }
  }

  static void _checkRuleTypes(
    String ruleKey,
    Map<String, dynamic> ruleJson,
    List<ValidationIssue> issues,
  ) {
    final stringFields = _ruleStringFields[ruleKey]!;
    for (final entry in ruleJson.entries) {
      final key = entry.key;
      final value = entry.value;
      if (value == null) continue;
      if (stringFields.contains(key)) {
        if (value is! String) {
          issues.add(
            ValidationIssue(
              field: '$ruleKey.$key',
              message: '字段类型错误：应为字符串，实际为 ${describeJsonType(value)}',
            ),
          );
        }
      } else if (ruleKey == 'ruleContent' && key == 'maxBatchSize') {
        if (!_isIntLike(value)) {
          issues.add(
            ValidationIssue(
              field: '$ruleKey.$key',
              message: '字段类型错误：应为整数，实际为 ${describeJsonType(value)}',
            ),
          );
        }
      } else if (ruleKey == 'ruleReview' && key == 'enabled') {
        if (!_isBoolLike(value)) {
          issues.add(
            ValidationIssue(
              field: '$ruleKey.$key',
              message: '字段类型错误：应为布尔值，实际为 ${describeJsonType(value)}',
            ),
          );
        }
      }
      // 其余为未知字段（含 ReviewRule 的 summary*/reviewDetail*/detail*/reply* 系列），
      // 不做类型约束，原样保留。
    }
  }

  /// 给出 `concurrentRate` 非法格式的具体原因（只用于报错文案，不改变判定）。
  static String _describeConcurrentRateError(String raw) {
    if (raw.trim().isEmpty) return '内容不能为空白';
    if (raw.contains('-')) return '不能包含负号';
    final slashCount = '/'.allMatches(raw).length;
    if (slashCount > 1) return '只能使用一个 "/" 分隔次数与时间窗口';
    if (slashCount == 1) {
      final parts = raw.split('/');
      if (parts[0].isEmpty) return '"/" 前缺少次数';
      if (parts[1].isEmpty) return '"/" 后缺少时间窗口毫秒数';
    }
    if (RegExp(r'[^0-9/]').hasMatch(raw)) return '只能包含数字与 "/"';
    return '应为纯数字，或 "次数/时间窗口毫秒" 形式';
  }

  static bool _isBoolLike(Object value) {
    if (value is bool) return true;
    if (value is num) return value == 0 || value == 1;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      return normalized == 'true' ||
          normalized == 'false' ||
          normalized == '0' ||
          normalized == '1';
    }
    return false;
  }

  static bool _isIntLike(Object value) {
    if (value is int) return true;
    if (value is num) return value == value.truncateToDouble();
    if (value is String) return int.tryParse(value.trim()) != null;
    return false;
  }

  static bool _hasNonEmpty(String? value) =>
      value != null && value.trim().isNotEmpty;
}
