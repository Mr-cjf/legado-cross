import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/services/agent/source_rule_patch.dart';

BookSource _baseSource({String url = 'https://example.test'}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': url,
    'bookSourceName': '原源',
    'bookSourceGroup': '分组',
    'enabled': true,
    'header': '{"X":"0"}',
    'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'author': '.author@text',
      'bookUrl': 'h3@href',
      'coverUrl': 'img@src',
    },
    'ruleBookInfo': <String, dynamic>{
      'init': '.info',
      'name': 'h1@text',
      'tocUrl': 'a.toc@href',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': 'li.chapter',
      'chapterName': 'a@text',
      'chapterUrl': 'a@href',
    },
    'ruleContent': <String, dynamic>{
      'content': '#content@html',
      'title': 'h1@text',
    },
    'ruleReview': <String, dynamic>{'reviewUrl': '/review', 'enabled': true},
    'futureField': <String, dynamic>{'keep': true},
  });
}

void main() {
  group('SourceRulePatch 解析与白名单', () {
    test('接受规则对象部分补丁、点号路径与标量字段，并规范化合并', () {
      final patch = SourceRulePatch.parse(<String, dynamic>{
        'ruleSearch': <String, dynamic>{'name': 'h4@text'},
        'ruleSearch.author': '.writer@text',
        'ruleContent.content': '#article@html',
        'searchUrl': 'https://example.test/s?q={{key}}',
        'header': null,
        'ruleContent.maxBatchSize': 20,
        'ruleReview.enabled': false,
      });
      expect(
        patch.fields,
        containsAll(<String>[
          'ruleSearch',
          'ruleContent',
          'searchUrl',
          'header',
          'ruleReview',
        ]),
      );
      final json = patch.toJson();
      expect((json['ruleSearch'] as Map)['name'], 'h4@text');
      expect((json['ruleSearch'] as Map)['author'], '.writer@text');
      expect((json['ruleContent'] as Map)['content'], '#article@html');
      expect((json['ruleContent'] as Map)['maxBatchSize'], 20);
      expect((json['ruleReview'] as Map)['enabled'], false);
      expect(json.containsKey('header'), isTrue);
      expect(json['header'], isNull);
    });

    test('非白名单字段（身份/名称/启用/排序/未知）一律拒绝', () {
      final cases = <Map<String, dynamic>>[
        <String, dynamic>{'bookSourceUrl': 'https://evil.test'},
        <String, dynamic>{'bookSourceName': '改名'},
        <String, dynamic>{'sourceKey': 'https://evil.test'},
        <String, dynamic>{'_sourceKey': 'x'},
        <String, dynamic>{'enabled': false},
        <String, dynamic>{'enabledExplore': false},
        <String, dynamic>{'customOrder': 1},
        <String, dynamic>{'weight': 3},
        <String, dynamic>{'bookSourceGroup': '改分组'},
        <String, dynamic>{'futureField': 'x'},
        <String, dynamic>{'ruleSearch.bookSourceUrl': 'x'},
        <String, dynamic>{'ruleSearch': <String, dynamic>{'unknown': 'x'}},
        <String, dynamic>{'ruleReview.deleteUrl.sub': 'x'},
      ];
      for (final raw in cases) {
        expect(
          () => SourceRulePatch.parse(raw),
          throwsA(isA<SourceRulePatchException>()),
          reason: '应拒绝: $raw',
        );
      }
    });

    test('空补丁、空对象与类型不符一律拒绝', () {
      final cases = <Map<String, dynamic>>[
        <String, dynamic>{},
        <String, dynamic>{'ruleSearch': <String, dynamic>{}},
        <String, dynamic>{'ruleSearch': 'x'},
        <String, dynamic>{'ruleSearch': 1},
        <String, dynamic>{'searchUrl': 1},
        <String, dynamic>{'ruleSearch.name': 123},
        <String, dynamic>{'ruleContent.maxBatchSize': '20'},
        <String, dynamic>{'ruleReview.enabled': 'yes'},
        <String, dynamic>{'ruleReview.enabled': null},
        <String, dynamic>{'ruleSearch.name.x': 'x'},
        <String, dynamic>{'searchUrl.sub': 'x'},
        <String, dynamic>{'  ': 'x'},
      ];
      for (final raw in cases) {
        expect(
          () => SourceRulePatch.parse(raw),
          throwsA(isA<SourceRulePatchException>()),
          reason: '应拒绝: $raw',
        );
      }
    });
  });

  group('SourceRulePatch 基于原源合并', () {
    test('只覆盖补丁列出的字段：规则对象内与对象外的未列字段保持原样', () {
      final base = _baseSource();
      final patch = SourceRulePatch.parse(<String, dynamic>{
        'ruleSearch': <String, dynamic>{'name': 'h4@text'},
        'ruleContent.content': '#article@html',
        'searchUrl': 'https://example.test/s?q={{key}}',
      });
      final merged = patch.applyTo(base);

      expect(merged.bookSourceUrl, base.bookSourceUrl);
      expect(merged.bookSourceName, '原源');
      expect(merged.bookSourceGroup, '分组');
      expect(merged.enabled, isTrue);
      expect(merged.header, '{"X":"0"}');
      expect(merged.searchUrl, 'https://example.test/s?q={{key}}');
      expect(merged.ruleSearch.name, 'h4@text');
      expect(merged.ruleSearch.bookList, '.result');
      expect(merged.ruleSearch.author, '.author@text');
      expect(merged.ruleSearch.bookUrl, 'h3@href');
      expect(merged.ruleSearch.coverUrl, 'img@src');
      expect(merged.ruleContent.content, '#article@html');
      expect(merged.ruleContent.title, 'h1@text');
      expect(merged.ruleToc.chapterList, 'li.chapter');
      expect(merged.ruleBookInfo.init, '.info');
      expect(merged.ruleReview.reviewUrl, '/review');
      expect(merged.ruleReview.enabled, isTrue);
      expect(merged.extra['futureField'], <String, dynamic>{'keep': true});
      // 原源对象本身不被改动。
      expect(base.ruleSearch.name, 'h3@text');
      expect(base.ruleContent.content, '#content@html');
      expect(base.searchUrl, 'https://example.test/search?q={{key}}&page={{page}}');
    });

    test('补丁值为 null 时清除原字段', () {
      final base = _baseSource();
      final patch = SourceRulePatch.parse(<String, dynamic>{
        'header': null,
        'ruleSearch.author': null,
        'ruleToc.chapterName': null,
      });
      final merged = patch.applyTo(base);
      expect(merged.header, isNull);
      expect(merged.ruleSearch.author, isNull);
      expect(merged.ruleSearch.name, 'h3@text');
      expect(merged.ruleToc.chapterName, isNull);
      expect(merged.ruleToc.chapterList, 'li.chapter');
    });

    test('最终身份字段强制来自原源，保留内部 sourceKey 与导入原文', () {
      final base = _baseSource().copyWith(
        sourceKey: 'legado-local-variant:abc',
        rawBookSourceUrl: ' https://example.test ',
      );
      final patch = SourceRulePatch.parse(<String, dynamic>{
        'ruleSearch.name': 'h4@text',
      });
      final merged = patch.applyTo(base);
      expect(merged.bookSourceUrl, 'https://example.test');
      expect(merged.bookSourceName, '原源');
      expect(merged.sourceKey, 'legado-local-variant:abc');
      expect(merged.rawBookSourceUrl, ' https://example.test ');
      expect(merged.ruleSearch.name, 'h4@text');
    });
  });
}
