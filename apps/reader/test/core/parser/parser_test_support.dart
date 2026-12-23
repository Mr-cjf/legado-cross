/// 解析层测试支撑：fake RuleEngine / SourceHttpClient 与书源构造辅助。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

typedef RuleHandler = RuleResponse Function(RuleRequest request);

/// 记录所有求值请求、按 [handler] 返回固定结果的 fake 规则引擎。
class FakeRuleEngine implements RuleEngine {
  FakeRuleEngine(this.handler);

  final RuleHandler handler;
  final List<RuleRequest> requests = <RuleRequest>[];

  @override
  Future<RuleResponse> evaluate(RuleRequest request) async {
    requests.add(request);
    return handler(request);
  }

  List<RuleRequest> requestsFor(String rule) =>
      requests.where((r) => r.rule == rule).toList();
}

/// 按 URL 路由返回固定响应的 fake HTTP 客户端。
///
/// 路由值可以是：响应正文 `String`、[SourceResponse]（可模拟重定向/错误码），
/// 或 [Exception] / [Error]（模拟网络异常）。
class FakeSourceHttpClient implements SourceHttpClient {
  FakeSourceHttpClient(this.routes);

  final Map<String, Object> routes;
  final List<SourceRequest> requests = <SourceRequest>[];
  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requests.add(request);
    final entry = routes[request.url];
    if (entry == null) {
      return SourceResponse(
        url: request.url,
        statusCode: 404,
        body: 'not found',
      );
    }
    if (entry is Exception || entry is Error) {
      throw entry;
    }
    if (entry is SourceResponse) {
      return entry;
    }
    return SourceResponse(
      url: request.url,
      statusCode: 200,
      body: entry as String,
    );
  }

  @override
  void close() {
    closed = true;
  }
}

RuleResponse one(String value) => RuleResponse(values: <String>[value]);

RuleResponse many(List<String> values) => RuleResponse(values: values);

/// 以规则字符串为键的简单 handler：值可为 `RuleResponse` / `List<String>` / `String`。
RuleHandler keyedRules(Map<String, Object> rules) {
  return (request) {
    final value = rules[request.rule];
    if (value == null) return const RuleResponse();
    if (value is RuleResponse) return value;
    if (value is List<String>) return RuleResponse(values: value);
    return RuleResponse(values: <String>[value.toString()]);
  };
}

Future<ParserException> captureParserException(
  Future<void> Function() action,
) async {
  try {
    await action();
  } on ParserException catch (e) {
    return e;
  }
  fail('预期抛出 ParserException 但未抛出');
}

const String testSourceUrl = 'https://example.test';

BookSource searchSource({
  String? searchUrl = 'https://example.test/search?q={{key}}&page={{page}}',
  Map<String, dynamic>? ruleSearch,
}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': testSourceUrl,
    'bookSourceName': '测试源',
    'searchUrl': ?searchUrl,
    'ruleSearch':
        ruleSearch ??
        <String, dynamic>{
          'bookList': '.result',
          'name': 'h3@text',
          'author': '.author@text',
          'intro': '.intro@text',
          'kind': '.kind@text',
          'lastChapter': '.latest@text',
          'updateTime': '.time@text',
          'bookUrl': 'h3@href',
          'coverUrl': 'img@src',
          'wordCount': '.count@text',
        },
  });
}

BookSource exploreSource({Map<String, dynamic>? ruleExplore}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': testSourceUrl,
    'bookSourceName': '发现源',
    'exploreUrl': '[{"title":"分类","url":"/list/{{page}}.html"}]',
    'ruleExplore':
        ruleExplore ??
        <String, dynamic>{
          'bookList': '.item',
          'name': '.name@text',
          'bookUrl': '.link@href',
        },
  });
}

BookSource bookInfoSource({Map<String, dynamic>? ruleBookInfo}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': testSourceUrl,
    'bookSourceName': '详情源',
    'ruleBookInfo':
        ruleBookInfo ??
        <String, dynamic>{
          'init': '.info',
          'name': 'h1@text',
          'author': '.author@text',
          'intro': '#intro@text',
          'kind': '.kind@text',
          'lastChapter': '.latest@text',
          'updateTime': '.time@text',
          'coverUrl': 'img@src',
          'tocUrl': 'a.toc@href',
          'wordCount': '.count@text',
          'canReName': '.rename@text',
          'downloadUrls': '.download@href',
        },
  });
}

BookSource tocSource({Map<String, dynamic>? ruleToc}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': testSourceUrl,
    'bookSourceName': '目录源',
    'ruleToc':
        ruleToc ??
        <String, dynamic>{
          'chapterList': 'li.chapter',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
          'isVolume': '.volume@text',
          'isVip': '.vip@text',
          'isPay': '.pay@text',
          'updateTime': '.time@text',
          'nextTocUrl': 'a.next@href',
        },
  });
}

BookSource contentSource({Map<String, dynamic>? ruleContent}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': testSourceUrl,
    'bookSourceName': '正文源',
    'ruleContent':
        ruleContent ??
        <String, dynamic>{
          'content': '#content@html',
          'subContent': '.sub@html',
          'title': 'h1@text',
          'nextContentUrl': 'a.next@href',
          'replaceRegex': '##广告##',
          'contentBatch': '.batch@html',
          'maxBatchSize': 3,
        },
  });
}
