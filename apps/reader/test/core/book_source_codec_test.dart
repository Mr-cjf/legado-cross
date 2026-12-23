import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';

import 'fixtures.dart';

void main() {
  group('BookSourceCodec 往返', () {
    test('完整样本 decode -> encode -> decode 语义相等', () {
      final original = BookSourceCodec.decode(fullSampleJson());
      final encoded = BookSourceCodec.encode(original);
      final decoded = BookSourceCodec.decode(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(encoded)) as Map),
      );

      expect(decoded.toJson(), equals(original.toJson()));
      expect(decoded.bookSourceName, '示例书源');
      expect(decoded.bookSourceGroup, '示例,测试');
      expect(decoded.bookSourceType, 0);
      expect(decoded.enabled, isTrue);
      expect(decoded.enabledExplore, isFalse);
      expect(decoded.concurrentRate, '20/60000');
      expect(decoded.respondTime, 5000);
      expect(decoded.weight, 10);
      expect(decoded.eventListener, isTrue);
      expect(decoded.customButton, isTrue);
      expect(decoded.mainJs, '// 纯 JS 入口（示例）');
      expect(decoded.ruleSearch.checkKeyWord, '示例');
      expect(decoded.ruleSearch.bookList, '.result');
      expect(decoded.ruleBookInfo.canReName, '1');
      expect(decoded.ruleToc.preUpdateJs, 'log("toc");');
      expect(decoded.ruleContent.contentBatch, '.batch@html');
      expect(decoded.ruleContent.maxBatchSize, 30);
      expect(decoded.ruleReview.reviewUrl, 'https://example.test/review?book={{bookUrl}}');
      expect(decoded.ruleReview.enabled, isTrue);
    });

    test('encodeMany / decodeMany 文本往返（pretty 与 compact）', () {
      final sources = <BookSource>[
        BookSourceCodec.decode(fullSampleJson()),
        BookSourceCodec.decode(minimalSampleJson()),
      ];

      for (final pretty in <bool>[true, false]) {
        final text = BookSourceCodec.encodeMany(sources, pretty: pretty);
        expect(text.trimLeft().startsWith('['), isTrue);
        final decoded = BookSourceCodec.decodeMany(text);
        expect(decoded.length, 2);
        expect(
          decoded.map((s) => s.toJson()).toList(),
          equals(sources.map((s) => s.toJson()).toList()),
        );
      }
    });

    test('空列表导出为空数组文本', () {
      final text = BookSourceCodec.encodeMany(const <BookSource>[]);
      expect(BookSourceCodec.decodeMany(text), isEmpty);
    });
  });

  group('BookSourceCodec 未知字段与默认值', () {
    test('顶层未知字段保存在 extra 并原样写回', () {
      final source = BookSourceCodec.decode(fullSampleJson());
      expect(source.extra.keys, containsAll(<String>['xFutureField', 'xFutureFlag']));
      expect(source.extra['xFutureFlag'], 'keep-me');

      final json = BookSourceCodec.encode(source);
      expect(json['xFutureField'], equals(<String, dynamic>{'nested': <int>[1, 2, 3]}));
      expect(json['xFutureFlag'], 'keep-me');
    });

    test('规则对象内未知字段（含 ReviewRule 的 summary/reply 系列）原样保留', () {
      final source = BookSourceCodec.decode(fullSampleJson());
      final json = BookSourceCodec.encode(source);

      final ruleSearch = json['ruleSearch'] as Map<String, dynamic>;
      expect(ruleSearch['xRuleExt'], 'keep-rule-ext');

      final ruleReview = json['ruleReview'] as Map<String, dynamic>;
      expect(ruleReview['summaryContentRule'], '.summary@text');
      expect(ruleReview['replyContentRule'], '.reply@text');
    });

    test('缺失字段取 Legado 默认值', () {
      final source = BookSourceCodec.decode(<String, dynamic>{
        'bookSourceUrl': 'https://example.test/source/defaults',
      });

      expect(source.bookSourceName, '');
      expect(source.bookSourceType, 0);
      expect(source.enabled, isTrue);
      expect(source.enabledExplore, isTrue);
      expect(source.enabledCookieJar, isTrue);
      expect(source.customOrder, 0);
      expect(source.lastUpdateTime, 0);
      expect(source.respondTime, BookSource.defaultRespondTime);
      expect(source.respondTime, 180000);
      expect(source.weight, 0);
      expect(source.eventListener, isFalse);
      expect(source.customButton, isFalse);
      expect(source.ruleSearch, isA<BookListRule>());
      expect(source.ruleSearch.bookList, isNull);
      expect(source.ruleBookInfo.name, isNull);
      expect(source.ruleToc.chapterList, isNull);
      expect(source.ruleContent.content, isNull);
      expect(source.ruleReview.enabled, isTrue);
      expect(source.extra, isEmpty);
    });

    test('宽松类型：0/1 与数字字符串可转换为 bool/int', () {
      final source = BookSourceCodec.decode(<String, dynamic>{
        'bookSourceUrl': 'https://example.test/source/loose',
        'bookSourceName': '宽松类型',
        'enabled': 0,
        'enabledExplore': '1',
        'enabledCookieJar': 'false',
        'bookSourceType': '2',
        'respondTime': '3000',
        'weight': 5.0,
      });

      expect(source.enabled, isFalse);
      expect(source.enabledExplore, isTrue);
      expect(source.enabledCookieJar, isFalse);
      expect(source.bookSourceType, 2);
      expect(source.respondTime, 3000);
      expect(source.weight, 5);
    });

    test('toJson 省略值为 null 的可空字段', () {
      final json = BookSourceCodec.encode(
        BookSourceCodec.decode(minimalSampleJson()),
      );
      expect(json.containsKey('bookSourceGroup'), isFalse);
      expect(json.containsKey('jsLib'), isFalse);
      expect(json.containsKey('mainJs'), isFalse);
      expect(json['enabled'], isTrue);
      expect(json['respondTime'], 180000);
    });
  });

  group('BookSourceCodec 非法输入', () {
    test('非法 JSON 抛出 BookSourceFormatException', () {
      expect(
        () => BookSourceCodec.decodeRawList('{not json'),
        throwsA(isA<BookSourceFormatException>()),
      );
    });

    test('顶层不是对象/数组抛出 BookSourceFormatException 且说明实际类型', () {
      for (final text in <String>['123', '"text"', 'true', 'null']) {
        expect(
          () => BookSourceCodec.decodeRawList(text),
          throwsA(
            isA<BookSourceFormatException>().having(
              (e) => e.message,
              'message',
              contains('顶层结构必须是书源对象'),
            ),
          ),
        );
      }
    });

    test('decodeRawList 支持单对象与数组', () {
      expect(BookSourceCodec.decodeRawList('{"bookSourceUrl":"a"}').length, 1);
      expect(BookSourceCodec.decodeRawList('[]'), isEmpty);
      expect(BookSourceCodec.decodeRawList('[{"a":1},{"b":2}]').length, 2);
    });

    test('decodeMany 对数组中的非对象项抛错并带序号', () {
      expect(
        () => BookSourceCodec.decodeMany('[{"bookSourceUrl":"https://a.test"}, 42]'),
        throwsA(
          isA<BookSourceFormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('第 2 项'), contains('数字')),
          ),
        ),
      );
    });

    test('decodeItem 对非对象项抛错', () {
      expect(
        () => BookSourceCodec.decodeItem(<Object?>[1]),
        throwsA(isA<BookSourceFormatException>()),
      );
    });
  });
}
