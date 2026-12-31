import 'dart:async';

import '../contracts/book_source_repository.dart';
import '../contracts/rule_engine.dart';
import '../models/book_source.dart';
import '../parser/parser.dart';
import '../parser/verify_search_keywords.dart';

/// 书源可用性校验状态（四段汇总）。
enum SourceCheckStatus {
  /// 校验执行且失败。
  failed,

  /// 校验执行且通过。
  passed,

  /// 无法校验（书源不存在、纯 JS 书源、未配置可校验入口等）。
  unverifiable,

  /// 未完成（超时、取消、超过单次上限等）。
  unfinished,
}

/// 单个书源的校验结果。
class SourceCheckOutcome {
  const SourceCheckOutcome({
    required this.bookSourceUrl,
    required this.status,
    this.reason,
    this.durationMs = 0,
  });

  final String bookSourceUrl;
  final SourceCheckStatus status;
  final String? reason;
  final int durationMs;

  String get statusLabel => switch (status) {
    SourceCheckStatus.failed => '失败',
    SourceCheckStatus.passed => '通过',
    SourceCheckStatus.unverifiable => '无法校验',
    SourceCheckStatus.unfinished => '未完成',
  };
}

/// 批量校验报告：提供分段结果与「失败 / 通过 / 无法校验 / 未完成」四段汇总文本。
class SourceCheckReport {
  const SourceCheckReport({required this.outcomes});

  final List<SourceCheckOutcome> outcomes;

  List<SourceCheckOutcome> get failed => _byStatus(SourceCheckStatus.failed);
  List<SourceCheckOutcome> get passed => _byStatus(SourceCheckStatus.passed);
  List<SourceCheckOutcome> get unverifiable =>
      _byStatus(SourceCheckStatus.unverifiable);
  List<SourceCheckOutcome> get unfinished =>
      _byStatus(SourceCheckStatus.unfinished);

  List<SourceCheckOutcome> _byStatus(SourceCheckStatus status) =>
      outcomes.where((item) => item.status == status).toList(growable: false);

  /// 四段汇总文本（对应 MCP `check_source` 文本输出）。
  String get summaryText {
    final buffer = StringBuffer();
    void section(String title, List<SourceCheckOutcome> items) {
      buffer.writeln('$title（${items.length}）：');
      for (final item in items) {
        final reason = item.reason;
        if (reason == null || reason.isEmpty) {
          buffer.writeln('- ${item.bookSourceUrl}');
        } else {
          buffer.writeln('- ${item.bookSourceUrl}：$reason');
        }
      }
    }

    section('失败', failed);
    section('通过', passed);
    section('无法校验', unverifiable);
    section('未完成', unfinished);
    return buffer.toString().trimRight();
  }
}

/// 书源可用性校验服务：基于书源搜索 / 发现入口做真实解析校验，
/// 输出「失败 / 通过 / 无法校验 / 未完成」四段汇总（对应 MCP `check_source`）。
class SourceChecker {
  SourceChecker({
    required this.repository,
    required this.parser,
    this.maxUrls = 50,
    String searchKeyword = '',
    this.perSourceTimeout = const Duration(seconds: 20),
  }) : assert(maxUrls > 0, 'maxUrls 必须大于 0'),
       assert(perSourceTimeout > Duration.zero, 'perSourceTimeout 必须大于 0'),
       searchKeyword = _effectiveSearchKeyword(searchKeyword);

  final BookSourceRepository repository;
  final SourceParser parser;

  /// 单次校验最多处理的地址数量（兼容规范：最多 50）。
  final int maxUrls;

  /// 搜索校验使用的关键词（构造时已取有效值）。
  ///
  /// 显式传入的非空关键词优先；为空时从 [kVerifySearchKeywords] 随机取一个
  /// （见 [pickVerifyKeyword]），保证字段始终非空。
  final String searchKeyword;

  /// 单个书源的校验超时。
  final Duration perSourceTimeout;

  /// 批量校验 [bookSourceUrls]，最多处理 [maxUrls] 个（超出部分记为未完成）。
  ///
  /// - [onOutcome]：每个书源校验完成后回调；
  /// - [onLog]：每个书源校验完成后输出一行进度文本；
  /// - [isCancelled]：返回 true 时剩余地址记为未完成；
  /// - [timeout]：整体校验超时，超时后剩余地址记为未完成。
  Future<SourceCheckReport> check(
    Iterable<String> bookSourceUrls, {
    void Function(SourceCheckOutcome outcome)? onOutcome,
    void Function(String line)? onLog,
    bool Function()? isCancelled,
    Duration? timeout,
  }) async {
    final urls = bookSourceUrls
        .map((url) => url.trim())
        .where((url) => url.isNotEmpty)
        .toList(growable: false);
    final outcomes = <SourceCheckOutcome>[];
    final stopwatch = Stopwatch()..start();

    for (var i = 0; i < urls.length; i++) {
      final url = urls[i];
      SourceCheckOutcome outcome;
      if (i >= maxUrls) {
        outcome = SourceCheckOutcome(
          bookSourceUrl: url,
          status: SourceCheckStatus.unfinished,
          reason: '超过单次校验上限（$maxUrls）',
        );
      } else if (isCancelled?.call() ?? false) {
        outcome = SourceCheckOutcome(
          bookSourceUrl: url,
          status: SourceCheckStatus.unfinished,
          reason: '校验已取消',
        );
      } else {
        var effectiveTimeout = perSourceTimeout;
        if (timeout != null) {
          final remaining = timeout - stopwatch.elapsed;
          if (remaining <= Duration.zero) {
            outcome = SourceCheckOutcome(
              bookSourceUrl: url,
              status: SourceCheckStatus.unfinished,
              reason: '整体校验超时',
            );
            outcomes.add(outcome);
            onOutcome?.call(outcome);
            onLog?.call(_outcomeLine(outcome));
            continue;
          }
          if (remaining < effectiveTimeout) effectiveTimeout = remaining;
        }
        outcome = await _checkOne(url, effectiveTimeout);
      }
      outcomes.add(outcome);
      onOutcome?.call(outcome);
      onLog?.call(_outcomeLine(outcome));
    }
    return SourceCheckReport(outcomes: outcomes);
  }

  String _outcomeLine(SourceCheckOutcome outcome) {
    final reason = outcome.reason;
    final suffix = reason == null || reason.isEmpty ? '' : '：$reason';
    return '${outcome.bookSourceUrl} -> ${outcome.statusLabel}$suffix';
  }

  Future<SourceCheckOutcome> _checkOne(String url, Duration timeout) async {
    final stopwatch = Stopwatch()..start();
    SourceCheckOutcome result(SourceCheckStatus status, [String? reason]) =>
        SourceCheckOutcome(
          bookSourceUrl: url,
          status: status,
          reason: reason,
          durationMs: stopwatch.elapsedMilliseconds,
        );

    BookSource? source;
    try {
      source = await repository.getByUrl(url);
    } catch (error) {
      return result(SourceCheckStatus.failed, '读取书源失败: $error');
    }
    if (source == null) {
      return result(SourceCheckStatus.unverifiable, '书源不存在');
    }

    final hasSearchUrl = _nonEmpty(source.searchUrl);
    final hasSearchRule = _nonEmpty(source.ruleSearch.bookList);
    final hasSearch = hasSearchUrl && hasSearchRule;
    final hasExplore = _nonEmpty(source.exploreUrl);

    if (!hasSearch && !hasExplore) {
      if (_nonEmpty(source.mainJs)) {
        return result(SourceCheckStatus.unverifiable, '纯 JS 书源暂不支持校验');
      }
      if (hasSearchUrl && !hasSearchRule) {
        return result(
          SourceCheckStatus.failed,
          'searchUrl 已配置但缺少 ruleSearch.bookList',
        );
      }
      return result(SourceCheckStatus.unverifiable, '未配置搜索或发现地址，无法校验');
    }

    final failures = <String>[];
    var allFailuresAreTimeout = true;

    void recordFailure(String label, Object error) {
      if (_outcomeOf(error) == RuleOutcome.timeout) {
        failures.add('$label超时（${timeout.inMilliseconds}ms）');
      } else {
        allFailuresAreTimeout = false;
        failures.add('$label失败: ${_describe(error)}');
      }
    }

    if (hasSearch) {
      try {
        await parser.search(source, searchKeyword).timeout(timeout);
        return result(SourceCheckStatus.passed);
      } on TimeoutException catch (error) {
        recordFailure('搜索校验', error);
      } catch (error) {
        recordFailure('搜索校验', error);
      }
    }

    if (hasExplore) {
      try {
        final categories = await parser.parseExploreUrlAsync(source);
        final category = categories.firstWhere(
          (item) => item.url.trim().isNotEmpty,
          orElse: () => categories.first,
        );
        await parser.exploreBooks(source, category).timeout(timeout);
        return result(SourceCheckStatus.passed);
      } on TimeoutException catch (error) {
        recordFailure('发现校验', error);
      } catch (error) {
        recordFailure('发现校验', error);
      }
    }

    if (failures.isEmpty) {
      return result(SourceCheckStatus.unverifiable, '未配置可校验的入口');
    }
    if (allFailuresAreTimeout) {
      return result(SourceCheckStatus.unfinished, failures.join('；'));
    }
    return result(SourceCheckStatus.failed, failures.join('；'));
  }

  static bool _nonEmpty(String? value) =>
      value != null && value.trim().isNotEmpty;

  /// 规范化搜索校验关键词：显式传入优先，空则从词表随机取词。
  static String _effectiveSearchKeyword(String raw) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? pickVerifyKeyword() : trimmed;
  }

  /// 按结构化结果判别异常态，不依赖错误文案。
  static RuleOutcome _outcomeOf(Object error) {
    if (error is TimeoutException) return RuleOutcome.timeout;
    if (error is ParserException) return error.outcome;
    return RuleOutcome.executionError;
  }

  static String _describe(Object error) {
    if (error is ParserException) {
      final field = error.field;
      final message = field == null
          ? error.message
          : '${error.message}（字段: $field）';
      final status = error.statusCode;
      // 只在风控状态码（403 / 429）时追加标注，保持既有失败文案不变。
      if (RuleDiagnosticCode.isRiskControlStatus(status)) {
        return '$message（风控：$status）';
      }
      return message;
    }
    return error.toString();
  }
}
