import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';

import 'fixtures.dart';

void main() {
  late InMemoryBookSourceRepository repo;

  setUp(() {
    repo = InMemoryBookSourceRepository();
  });

  group('importJson', () {
    test('导入单个书源对象', () async {
      final result = await repo.importJson(jsonEncode(fullSampleJson()));

      expect(result.hasFailures, isFalse);
      expect(result.importedCount, 1);
      expect(result.imported.single.bookSourceUrl, sampleSourceUrl);

      final saved = await repo.getByUrl(sampleSourceUrl);
      expect(saved, isNotNull);
      expect(saved!.bookSourceName, '示例书源');
      expect(saved.ruleSearch.checkKeyWord, '示例');
      expect(saved.extra['xFutureFlag'], 'keep-me');
    });

    test('导入书源数组：合法项全部保存，顺序保持', () async {
      final text = jsonEncode(<Object?>[fullSampleJson(), minimalSampleJson()]);
      final result = await repo.importJson(text);

      expect(result.hasFailures, isFalse);
      expect(result.importedCount, 2);
      final all = await repo.getAll();
      expect(
        all.map((s) => s.bookSourceUrl).toList(),
        equals(<String>[sampleSourceUrl, sampleSourceUrlB]),
      );
    });

    test('数组中的非法项进入 failures，不中断其他项导入', () async {
      final text = jsonEncode(<Object?>[
        fullSampleJson(),
        <String, dynamic>{'bookSourceUrl': 'bad-url', 'bookSourceName': '坏源'},
        <String, dynamic>{
          'bookSourceUrl': 'https://example.test/s3',
          'bookSourceName': 123,
        },
        minimalSampleJson(),
      ]);
      final result = await repo.importJson(text);

      expect(result.importedCount, 2);
      expect(result.failureCount, 2);
      expect(result.hasFailures, isTrue);

      final badUrl = result.failures[0];
      expect(badUrl.index, 1);
      expect(badUrl.bookSourceUrl, 'bad-url');
      expect(badUrl.issues.any((i) => i.field == 'bookSourceUrl'), isTrue);
      expect(badUrl.summary, contains('第 2 项（bad-url）'));
      expect(badUrl.summary, contains('bookSourceUrl'));

      final badName = result.failures[1];
      expect(badName.index, 2);
      expect(badName.issues.any((i) => i.field == 'bookSourceName'), isTrue);
      expect(badName.issues.first.message, contains('字段类型错误'));

      expect(await repo.getByUrl(sampleSourceUrl), isNotNull);
      expect(await repo.getByUrl(sampleSourceUrlB), isNotNull);
      expect(await repo.getByUrl('bad-url'), isNull);
      expect(await repo.getByUrl('https://example.test/s3'), isNull);
    });

    test('非对象数组项进入 failures 并标注序号', () async {
      final text = jsonEncode(<Object?>['not-an-object', minimalSampleJson()]);
      final result = await repo.importJson(text);

      expect(result.importedCount, 1);
      expect(result.failureCount, 1);
      final failure = result.failures.single;
      expect(failure.index, 0);
      expect(failure.bookSourceUrl, isNull);
      expect(failure.issues.single.field, 'bookSource');
      expect(failure.issues.single.message, contains('必须是 JSON 对象'));
      expect(failure.issues.single.message, contains('字符串'));
      expect(failure.summary, startsWith('第 1 项 校验失败'));
    });

    test('同批次内重复 bookSourceUrl：后续项失败，首项成功', () async {
      final text = jsonEncode(<Object?>[fullSampleJson(), fullSampleJson()]);
      final result = await repo.importJson(text);

      expect(result.importedCount, 1);
      expect(result.failureCount, 1);
      final failure = result.failures.single;
      expect(failure.index, 1);
      expect(failure.bookSourceUrl, sampleSourceUrl);
      expect(failure.issues.single.field, 'bookSourceUrl');
      expect(failure.issues.single.message, contains('bookSourceUrl 重复'));
      expect(failure.issues.single.message, contains('第 1 项'));
    });

    test('同址同名再次导入更新规则字段并保持原键，不新增条目', () async {
      await repo.importJson(jsonEncode(minimalSampleJson()));
      final updated = <String, dynamic>{
        ...minimalSampleJson(),
        'searchUrl': 'https://example.test/s-updated?q={{key}}',
        'ruleSearch': <String, dynamic>{'bookList': '.updated'},
      };
      final result = await repo.importJson(jsonEncode(updated));

      expect(result.importedCount, 1);
      expect(result.hasFailures, isFalse);
      final all = await repo.getAll();
      expect(all.length, 1);
      expect(all.single.bookSourceName, '最小书源');
      expect(all.single.sourceKey, sampleSourceUrlB);
      expect(all.single.searchUrl, 'https://example.test/s-updated?q={{key}}');
      expect(all.single.ruleSearch.bookList, '.updated');
    });

    test('空数组导入无导入无失败', () async {
      final result = await repo.importJson('[]');
      expect(result.importedCount, 0);
      expect(result.hasFailures, isFalse);
      expect(await repo.getAll(), isEmpty);
    });

    test('非法 JSON 文本抛出 BookSourceFormatException', () async {
      expect(
        () => repo.importJson('{broken'),
        throwsA(isA<BookSourceFormatException>()),
      );
    });

    test('顶层非对象/数组抛出 BookSourceFormatException', () async {
      expect(
        () => repo.importJson('123'),
        throwsA(
          isA<BookSourceFormatException>().having(
            (e) => e.message,
            'message',
            contains('顶层结构必须是书源对象'),
          ),
        ),
      );
    });

    test('导入失败不会写入仓库', () async {
      final result = await repo.importJson(
        jsonEncode(<String, dynamic>{
          'bookSourceUrl': sampleSourceUrl,
          'bookSourceName': '',
        }),
      );
      expect(result.hasFailures, isTrue);
      expect(await repo.getAll(), isEmpty);
    });
  });

  group('exportJson', () {
    test('导出后重新解析与仓库内容语义相等', () async {
      await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson(), minimalSampleJson()]),
      );

      final text = await repo.exportJson();
      final decoded = BookSourceCodec.decodeMany(text);
      final all = await repo.getAll();

      expect(decoded.length, 2);
      expect(
        decoded.map((s) => s.toJson()).toList(),
        equals(all.map((s) => s.toJson()).toList()),
      );
    });

    test('按 urls 过滤导出，不存在的 url 忽略', () async {
      await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson(), minimalSampleJson()]),
      );

      final text = await repo.exportJson(
        urls: <String>[sampleSourceUrlB, 'https://example.test/not-found'],
      );
      final decoded = BookSourceCodec.decodeMany(text);

      expect(decoded.length, 1);
      expect(decoded.single.bookSourceUrl, sampleSourceUrlB);
    });

    test('pretty=false 输出紧凑 JSON 数组', () async {
      await repo.importJson(jsonEncode(minimalSampleJson()));
      final text = await repo.exportJson(pretty: false);

      expect(text.contains('\n'), isFalse);
      expect(
        BookSourceCodec.decodeMany(text).single.bookSourceUrl,
        sampleSourceUrlB,
      );
    });

    test('空仓库导出为空数组', () async {
      final text = await repo.exportJson();
      expect(jsonDecode(text), isEmpty);
    });
  });

  group('存取与校验', () {
    test('save 合法书源成功并可读回', () async {
      final source = BookSourceCodec.decode(fullSampleJson());
      await repo.save(source);

      final loaded = await repo.getByUrl(sampleSourceUrl);
      expect(loaded!.toJson(), equals(source.toJson()));
    });

    test('save 非法书源抛出 BookSourceValidationException，message 含字段与原因', () async {
      final source = BookSource(bookSourceUrl: 'bad-url', bookSourceName: '');

      await expectLater(
        () => repo.save(source),
        throwsA(
          isA<BookSourceValidationException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('bookSourceUrl'),
              contains('bookSourceName'),
              contains('必填字段'),
            ),
          ),
        ),
      );
      expect(await repo.getAll(), isEmpty);
    });

    test('deleteByUrl 返回是否实际删除', () async {
      await repo.importJson(jsonEncode(fullSampleJson()));

      expect(await repo.deleteByUrl(sampleSourceUrl), isTrue);
      expect(await repo.deleteByUrl(sampleSourceUrl), isFalse);
      expect(await repo.getByUrl(sampleSourceUrl), isNull);
    });

    test('getByUrl 不存在返回 null', () async {
      expect(await repo.getByUrl('https://example.test/missing'), isNull);
    });

    test('validate 委托给校验器', () async {
      final ok = await repo.validate(
        BookSource(bookSourceUrl: sampleSourceUrl, bookSourceName: '示例'),
      );
      expect(ok.isValid, isTrue);

      final bad = await repo.validate(
        BookSource(bookSourceUrl: '', bookSourceName: ''),
      );
      expect(bad.isValid, isFalse);
      expect(bad.errors.map((i) => i.field), contains('bookSourceUrl'));
    });

    test('initialSources 预置书源，getAll 保持顺序', () async {
      final seeded = InMemoryBookSourceRepository(
        initialSources: <BookSource>[
          BookSourceCodec.decode(fullSampleJson()),
          BookSourceCodec.decode(minimalSampleJson()),
        ],
      );
      final all = await seeded.getAll();
      expect(
        all.map((s) => s.bookSourceUrl).toList(),
        equals(<String>[sampleSourceUrl, sampleSourceUrlB]),
      );
    });

    test('自定义校验器可替换默认实现', () async {
      final custom = _RejectAllValidator();
      final customRepo = InMemoryBookSourceRepository(validator: custom);

      final result = await customRepo.importJson(
        jsonEncode(minimalSampleJson()),
      );
      expect(result.hasFailures, isTrue);
      expect(result.failures.single.issues.single.message, '自定义校验拒绝');
    });
  });
}

class _RejectAllValidator implements BookSourceValidator {
  @override
  ValidationResult validate(BookSource source) => const ValidationResult(
    <ValidationIssue>[ValidationIssue(field: 'custom', message: '自定义校验拒绝')],
  );

  @override
  ValidationResult validateJson(Object? rawJson) =>
      validate(BookSource(bookSourceUrl: '', bookSourceName: ''));

  @override
  ValidationResult validateAll(Iterable<BookSource> sources) =>
      const ValidationResult.empty();

  @override
  ValidationResult validateBatchJson(List<Object?> rawItems) =>
      const ValidationResult.empty();
}
