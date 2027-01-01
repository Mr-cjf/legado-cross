import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';

import 'fixtures.dart';

const DefaultBookSourceValidator _validator = DefaultBookSourceValidator();

void main() {
  group('validate(BookSource) 值约束', () {
    test('完整样本合法且无 warning', () {
      final source = BookSourceCodec.decode(fullSampleJson());
      final result = _validator.validate(source);
      expect(result.isValid, isTrue);
      expect(result.issues, isEmpty);
    });

    test('最小样本（含 searchUrl）合法且无 warning', () {
      final source = BookSourceCodec.decode(minimalSampleJson());
      final result = _validator.validate(source);
      expect(result.isValid, isTrue);
      expect(result.issues, isEmpty);
    });

    test('缺 bookSourceUrl / 空 url / 格式非法仅给 warning，不阻止导入', () {
      final cases = <String, String>{
        '': '必填字段，不能为空',
        '   ': '必填字段，不能为空',
        'not-a-url': '必须是有效的 http/https URL',
        'ftp://example.test/a': '必须是有效的 http/https URL',
        'https://': '必须是有效的 http/https URL',
        'example.test/source': '必须是有效的 http/https URL',
      };
      cases.forEach((url, expectedMessage) {
        final source = BookSource(bookSourceUrl: url, bookSourceName: 'x');
        final result = _validator.validate(source);
        expect(result.isValid, isTrue, reason: 'url="$url"');
        expect(result.errors, isEmpty, reason: 'url="$url"');
        final issue = result.warnings.singleWhere(
          (i) => i.field == 'bookSourceUrl',
          orElse: () => throw StateError('url="$url" 未报 bookSourceUrl'),
        );
        expect(issue.message, contains(expectedMessage), reason: 'url="$url"');
        expect(issue.severity, ValidationSeverity.warning, reason: 'url="$url"');
        expect(issue.formatted, startsWith('bookSourceUrl: '));
      });
    });

    test('空 bookSourceName 仅给 warning，不阻止导入', () {
      for (final name in <String>['', '   ']) {
        final source = BookSource(
          bookSourceUrl: sampleSourceUrl,
          bookSourceName: name,
        );
        final result = _validator.validate(source);
        expect(result.isValid, isTrue);
        expect(result.errors, isEmpty);
        expect(
          result.warnings.any(
            (i) => i.field == 'bookSourceName' && i.message.contains('必填'),
          ),
          isTrue,
        );
      }
    });

    test('bookSourceType 越界报错（合法范围 0–4）', () {
      for (final type in <int>[-1, 5, 99]) {
        final source = BookSource(
          bookSourceUrl: sampleSourceUrl,
          bookSourceName: '示例',
          bookSourceType: type,
        );
        final result = _validator.validate(source);
        expect(result.isValid, isFalse, reason: 'type=$type');
        expect(
          result.errors.any((i) => i.field == 'bookSourceType'),
          isTrue,
          reason: 'type=$type',
        );
      }
      for (final type in <int>[0, 1, 2, 3, 4]) {
        final source = BookSource(
          bookSourceUrl: sampleSourceUrl,
          bookSourceName: '示例',
          bookSourceType: type,
        );
        expect(_validator.validate(source).isValid, isTrue, reason: 'type=$type');
      }
    });

    test('respondTime 为负报错', () {
      final result = _validator.validate(
        BookSource(
          bookSourceUrl: sampleSourceUrl,
          bookSourceName: '示例',
          respondTime: -1,
        ),
      );
      expect(result.isValid, isFalse);
      expect(result.errors.any((i) => i.field == 'respondTime'), isTrue);
    });

    test('concurrentRate 格式校验：合法与非法', () {
      for (final rate in <String>['1000', '20/60000', '0']) {
        final result = _validator.validate(
          BookSource(
            bookSourceUrl: sampleSourceUrl,
            bookSourceName: '示例',
            concurrentRate: rate,
          ),
        );
        expect(result.isValid, isTrue, reason: 'rate=$rate');
      }
      for (final rate in <String>['abc', '20/', '/60000', '20/60/1', '-5']) {
        final result = _validator.validate(
          BookSource(
            bookSourceUrl: sampleSourceUrl,
            bookSourceName: '示例',
            concurrentRate: rate,
          ),
        );
        expect(result.isValid, isFalse, reason: 'rate=$rate');
        final issue = result.errors.singleWhere((i) => i.field == 'concurrentRate');
        expect(issue.message, contains('格式错误'));
        expect(issue.message, contains(rate));
      }
    });

    test('ruleContent.maxBatchSize 越界报错（合法范围 1–50）', () {
      for (final size in <int>[0, -1, 51]) {
        final result = _validator.validate(
          BookSource(
            bookSourceUrl: sampleSourceUrl,
            bookSourceName: '示例',
            ruleContent: ContentRule(maxBatchSize: size),
          ),
        );
        expect(result.isValid, isFalse, reason: 'size=$size');
        expect(
          result.errors.any((i) => i.field == 'ruleContent.maxBatchSize'),
          isTrue,
        );
      }
      for (final size in <int>[1, 50]) {
        final result = _validator.validate(
          BookSource(
            bookSourceUrl: sampleSourceUrl,
            bookSourceName: '示例',
            ruleContent: ContentRule(maxBatchSize: size),
          ),
        );
        expect(result.isValid, isTrue, reason: 'size=$size');
      }
    });

    test('无 searchUrl / exploreUrl / mainJs 仅给 warning，不影响合法性', () {
      final result = _validator.validate(
        BookSource(bookSourceUrl: sampleSourceUrl, bookSourceName: '示例'),
      );
      expect(result.isValid, isTrue);
      expect(result.errors, isEmpty);
      expect(result.warnings.length, 1);
      expect(result.warnings.single.field, 'searchUrl');
      expect(result.warnings.single.severity, ValidationSeverity.warning);
    });

    test('配置 mainJs 或 exploreUrl 后不产生 warning', () {
      final jsOnly = _validator.validate(
        BookSource(
          bookSourceUrl: sampleSourceUrl,
          bookSourceName: '示例',
          mainJs: '// js',
        ),
      );
      expect(jsOnly.warnings, isEmpty);

      final exploreOnly = _validator.validate(
        BookSource(
          bookSourceUrl: sampleSourceUrl,
          bookSourceName: '示例',
          exploreUrl: '[{"title":"分类","url":"https://example.test/l"}]',
        ),
      );
      expect(exploreOnly.warnings, isEmpty);
    });
  });

  group('validateJson 类型检查', () {
    test('字段类型错误给出字段名与期望/实际类型', () {
      final cases = <String, Map<String, dynamic>>{
        'bookSourceName': <String, dynamic>{'bookSourceName': 123},
        'bookSourceGroup': <String, dynamic>{'bookSourceGroup': <String>['a']},
        'enabled': <String, dynamic>{'enabled': 'yes'},
        'enabledCookieJar': <String, dynamic>{'enabledCookieJar': <int>[1]},
        'bookSourceType': <String, dynamic>{'bookSourceType': 'abc'},
        'respondTime': <String, dynamic>{'respondTime': 1.5},
        'ruleSearch': <String, dynamic>{'ruleSearch': <Object?>[]},
        'ruleToc': <String, dynamic>{'ruleToc': 'not-object'},
        'ruleSearch.name': <String, dynamic>{
          'ruleSearch': <String, dynamic>{'name': 42},
        },
        'ruleContent.content': <String, dynamic>{
          'ruleContent': <String, dynamic>{'content': <int>[1]},
        },
        'ruleContent.maxBatchSize': <String, dynamic>{
          'ruleContent': <String, dynamic>{'maxBatchSize': 'many'},
        },
        'ruleReview.enabled': <String, dynamic>{
          'ruleReview': <String, dynamic>{'enabled': 'maybe'},
        },
      };

      cases.forEach((field, patch) {
        final json = <String, dynamic>{
          ...minimalSampleJson(),
          ...patch,
        };
        final result = _validator.validateJson(json);
        expect(result.isValid, isFalse, reason: field);
        final issue = result.errors.where((i) => i.field == field).toList();
        expect(issue, isNotEmpty, reason: '未报 $field：${result.issues}');
        expect(issue.first.message, contains('字段类型错误'), reason: field);
      });
    });

    test('ruleBookInfo.status 为已识别字符串规则字段（类型错误上报字段名）', () {
      final result = _validator.validateJson(<String, dynamic>{
        ...minimalSampleJson(),
        'ruleBookInfo': <String, dynamic>{'name': 'h1@text', 'status': 42},
      });
      expect(result.isValid, isFalse);
      final issue = result.errors
          .where((i) => i.field == 'ruleBookInfo.status')
          .toList();
      expect(issue, isNotEmpty, reason: '${result.issues}');
      expect(issue.first.message, contains('字段类型错误'));

      final accepted = _validator.validateJson(<String, dynamic>{
        ...minimalSampleJson(),
        'ruleBookInfo': <String, dynamic>{
          'name': 'h1@text',
          'status': '.status@text',
        },
      });
      expect(accepted.isValid, isTrue, reason: '${accepted.issues}');
    });

    test('宽松接受：布尔 0/1、整数字符串、整数值浮点', () {
      final json = <String, dynamic>{
        ...minimalSampleJson(),
        'enabled': 0,
        'enabledExplore': '1',
        'bookSourceType': '2',
        'respondTime': '3000',
        'weight': 5.0,
        'ruleSearch': <String, dynamic>{'name': 'h3@text'},
      };
      final result = _validator.validateJson(json);
      expect(result.isValid, isTrue, reason: '${result.issues}');
    });

    test('未知字段（顶层与规则内）不报错且不影响合法性', () {
      final json = <String, dynamic>{
        ...minimalSampleJson(),
        'xFutureField': <String, dynamic>{'nested': <int>[1, 2]},
        'ruleSearch': <String, dynamic>{
          'name': 'h3@text',
          'xRuleExt': <String, dynamic>{'any': 'thing'},
        },
        'ruleReview': <String, dynamic>{
          'summaryContentRule': '.summary@text',
          'replyContentRule': <int>[1, 2, 3],
        },
      };
      final result = _validator.validateJson(json);
      expect(result.isValid, isTrue, reason: '${result.issues}');
      expect(result.issues, isEmpty);
    });

    test('非对象 JSON 报错', () {
      final result = _validator.validateJson(<Object?>[1, 2]);
      expect(result.isValid, isFalse);
      expect(result.errors.single.field, 'bookSource');
      expect(result.errors.single.message, contains('必须是 JSON 对象'));
      expect(result.errors.single.message, contains('数组'));
    });

    test('类型错误（error）与地址格式警告（warning）同时上报', () {
      final result = _validator.validateJson(<String, dynamic>{
        'bookSourceUrl': 'bad-url',
        'bookSourceName': 123,
      });
      expect(result.isValid, isFalse);
      final errorFields = result.errors.map((i) => i.field).toSet();
      expect(errorFields, contains('bookSourceName'));
      expect(errorFields, isNot(contains('bookSourceUrl')));
      final warningFields = result.warnings.map((i) => i.field).toSet();
      expect(warningFields, contains('bookSourceUrl'));
    });
  });

  group('validateAll / validateBatchJson 唯一性与序号', () {
    test('validateAll 对重复 bookSourceUrl 报错并带序号前缀', () {
      final a = BookSourceCodec.decode(fullSampleJson());
      final b = BookSourceCodec.decode(fullSampleJson());
      final result = _validator.validateAll(<BookSource>[a, b]);

      expect(result.isValid, isFalse);
      final issue = result.errors.singleWhere((i) => i.field == '[1].bookSourceUrl');
      expect(issue.message, contains('bookSourceUrl 重复'));
      expect(issue.message, contains('第 1 个书源'));
      expect(issue.message, contains(sampleSourceUrl));
    });

    test('validateAll 唯一 url 的合法书源全部通过', () {
      final sources = <BookSource>[
        BookSourceCodec.decode(fullSampleJson()),
        BookSourceCodec.decode(minimalSampleJson()),
      ];
      expect(_validator.validateAll(sources).isValid, isTrue);
    });

    test('validateBatchJson 上报非对象项与重复 url', () {
      final items = <Object?>[
        fullSampleJson(),
        'not-an-object',
        fullSampleJson(),
      ];
      final result = _validator.validateBatchJson(items);

      expect(result.isValid, isFalse);
      final nonObject = result.errors.singleWhere((i) => i.field == '[1]');
      expect(nonObject.message, contains('必须是 JSON 对象'));
      expect(nonObject.message, contains('字符串'));

      final duplicate = result.errors.singleWhere(
        (i) => i.field == '[2].bookSourceUrl',
      );
      expect(duplicate.message, contains('bookSourceUrl 重复'));
      expect(duplicate.message, contains('第 1 个书源'));
    });

    test('validateBatchJson 对合法批次返回无问题', () {
      final result = _validator.validateBatchJson(<Object?>[
        fullSampleJson(),
        minimalSampleJson(),
      ]);
      expect(result.isValid, isTrue);
      expect(result.issues, isEmpty);
    });

    test('单条书源 warning 带序号前缀', () {
      final bad = <String, dynamic>{
        'bookSourceUrl': 'bad-url',
        'bookSourceName': '示例',
      };
      final result = _validator.validateBatchJson(<Object?>[bad]);
      expect(result.isValid, isTrue);
      expect(result.errors, isEmpty);
      expect(result.warnings.any((i) => i.field == '[0].bookSourceUrl'), isTrue);
    });
  });
}
