import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';

import '../../support/modu_fixtures.dart';

String _fixture(String name) => moduFixtureFile(name).readAsStringSync();

Map<String, Object?> _source({
  required String url,
  String name = '测试书源',
  String? group,
  int lastUpdateTime = 0,
  bool enabled = true,
  bool? enabledExplore,
  String? searchUrl,
  String? exploreUrl,
  String? ruleSearchBookList,
  int bookSourceType = 0,
}) => <String, Object?>{
  'bookSourceUrl': url,
  'bookSourceName': name,
  'bookSourceGroup': ?group,
  'bookSourceType': bookSourceType,
  'enabled': enabled,
  'enabledExplore': ?enabledExplore,
  'lastUpdateTime': lastUpdateTime,
  'searchUrl': ?searchUrl,
  'exploreUrl': ?exploreUrl,
  if (ruleSearchBookList != null)
    'ruleSearch': <String, Object?>{'bookList': ruleSearchBookList},
};

String _arrayJson(List<Object?> items) => jsonEncode(items);

/// 最小化的选择器文件替身：只需字节流与文件名。
base class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({required this.name, required List<Uint8List> chunks})
    : _chunks = List<Uint8List>.of(chunks);

  @override
  final String name;
  final List<Uint8List> _chunks;

  @override
  String? get path => null;

  @override
  Uri get uri => Uri.parse(
    'content://com.example.provider/document/${Uri.encodeComponent(name)}',
  );

  @override
  Never get xFile => throw UnimplementedError();

  @override
  int? lengthSync() => null;

  @override
  Future<int?> length() async => lengthSync();

  @override
  Future<Uint8List> readAsBytes() async {
    final builder = BytesBuilder(copy: false);
    for (final chunk in _chunks) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  @override
  Stream<Uint8List> readAsByteStream() async* {
    for (final chunk in _chunks) {
      yield chunk;
    }
  }
}

Uint8List _bytesOf(String text) => Uint8List.fromList(utf8.encode(text));

Uint8List _bytesWithBom(String text) =>
    Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, ...utf8.encode(text)]);

/// getAll 抛异常的仓库。
class _ThrowingGetAllRepository implements BookSourceRepository {
  @override
  Future<BookSource?> getByUrl(String bookSourceUrl) async => null;

  @override
  Future<List<BookSource>> getAll() async => throw StateError('disk offline');

  @override
  Future<void> save(BookSource source) async {}

  @override
  Future<bool> deleteByUrl(String bookSourceUrl) async => false;

  @override
  Future<ImportResult> importJson(String jsonText) async =>
      const ImportResult(imported: <BookSource>[], failures: <ImportFailure>[]);

  @override
  Future<String> exportJson({
    Iterable<String>? urls,
    bool pretty = true,
  }) async => '[]';

  @override
  Future<ValidationResult> validate(BookSource source) async =>
      const ValidationResult.empty();
}

/// 只实现基础契约、不支持批量提交的仓库（确认应明确失败且不写入）。
class _PlainRepository implements BookSourceRepository {
  final InMemoryBookSourceRepository _inner = InMemoryBookSourceRepository();

  @override
  Future<BookSource?> getByUrl(String bookSourceUrl) =>
      _inner.getByUrl(bookSourceUrl);

  @override
  Future<List<BookSource>> getAll() => _inner.getAll();

  @override
  Future<void> save(BookSource source) => _inner.save(source);

  @override
  Future<bool> deleteByUrl(String bookSourceUrl) =>
      _inner.deleteByUrl(bookSourceUrl);

  @override
  Future<ImportResult> importJson(String jsonText) =>
      _inner.importJson(jsonText);

  @override
  Future<String> exportJson({Iterable<String>? urls, bool pretty = true}) =>
      _inner.exportJson(urls: urls, pretty: pretty);

  @override
  Future<ValidationResult> validate(BookSource source) =>
      _inner.validate(source);
}

/// 批量提交直接抛异常的仓库（模拟落盘失败）。
class _FailingCommitRepository extends InMemoryBookSourceRepository {
  @override
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
  }) async => throw StateError('write failed');
}

/// 批量提交因校验失败抛异常的仓库。
class _ValidationFailCommitRepository extends InMemoryBookSourceRepository {
  @override
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
  }) async => throw const BookSourceValidationException(<ValidationIssue>[
    ValidationIssue(field: 'bookSourceName', message: '必填字段，不能为空'),
  ]);
}

void main() {
  group('canonicalSourceUrl', () {
    test('根地址补尾斜杠并规范化主机与协议', () {
      expect(
        canonicalSourceUrl('https://liubai.invalid'),
        'https://liubai.invalid/',
      );
      expect(
        canonicalSourceUrl(' HTTPS://Example.TEST/Source#frag '),
        'https://example.test/Source',
      );
      expect(
        canonicalSourceUrl('http://example.test:8080/a/b?x=1#y'),
        'http://example.test:8080/a/b?x=1',
      );
    });

    test('非 http/https、缺主机与带用户名密码被拒绝', () {
      expect(
        () => canonicalSourceUrl('ftp://example.test/'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('http:// 或 https://'),
          ),
        ),
      );
      expect(
        () => canonicalSourceUrl('example.test/source'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => canonicalSourceUrl('https://user:pass@example.test/'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('用户名或密码'),
          ),
        ),
      );
    });
  });

  group('导入预览（不写盘）', () {
    late AppServices services;

    setUp(() {
      services = createDefaultAppServices();
    });

    test('fixture 01：新增、规范化 URL、能力与展示字段、默认勾选且不写仓库', () async {
      final service = SourceImportService(services);
      final preview = await service.previewJsonText(
        _fixture('01-liubai-single.json'),
      );

      expect(preview.items, hasLength(1));
      final item = preview.items.single;
      expect(item.index, 0);
      expect(item.status, SourceImportPreviewStatus.add);
      expect(item.statusLabel, '新增');
      expect(item.source!.bookSourceUrl, 'https://liubai.invalid/');
      expect(item.existing, isNull);
      expect(item.hasExisting, isFalse);
      expect(item.isSelectable, isTrue);
      expect(item.defaultSelected, isTrue);
      expect(item.displayName, '留白书局');
      expect(item.displayUrl, 'https://liubai.invalid/');
      expect(item.typeLabel, '文本');
      expect(item.enabled, isTrue);
      expect(item.enabledLabel, '已启用');
      expect(item.searchCapable, isTrue);
      expect(item.discoverCapable, isTrue);
      expect(item.searchEnabled, isTrue);
      // fixture 01 显式 enabledExplore=false。
      expect(item.discoverEnabled, isFalse);
      expect(preview.addCount, 1);
      expect(preview.updateCount, 0);
      expect(preview.existingCount, 0);
      expect(preview.conflictCount, 0);
      expect(preview.invalidCount, 0);
      expect(preview.selectableCount, 1);
      expect(preview.defaultSelectedItems, hasLength(1));
      expect(preview.hasExisting, isFalse);
      expect(preview.failures, isEmpty);

      expect(await services.repository.getAll(), isEmpty);
    });

    test('fixture 02：无已有源为新增，有较旧已有源为可更新，时间不较新为已存在', () async {
      final service = SourceImportService(services);
      final fixture02 = _fixture('02-liubai-update.json');

      final fresh = await service.previewJsonText(fixture02);
      expect(fresh.items.single.status, SourceImportPreviewStatus.add);
      expect(fresh.items.single.existing, isNull);

      await services.repository.save(
        BookSource.fromJson(
          jsonDecode(_fixture('01-liubai-single.json')) as Map<String, dynamic>,
        ),
      );
      final update = await service.previewJsonText(fixture02);
      expect(update.items.single.status, SourceImportPreviewStatus.update);
      expect(update.items.single.statusLabel, '可更新');
      expect(update.items.single.defaultSelected, isTrue);
      expect(update.items.single.hasExisting, isTrue);
      expect(update.items.single.existing!.bookSourceName, '留白书局');
      expect(update.hasExisting, isTrue);

      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ...jsonDecode(_fixture('02-liubai-update.json'))
              as Map<String, dynamic>,
          'lastUpdateTime': 1735000000000,
        }),
      );
      final existing = await service.previewJsonText(fixture02);
      expect(existing.items.single.status, SourceImportPreviewStatus.existing);
      expect(existing.items.single.statusLabel, '已存在');
      expect(existing.items.single.defaultSelected, isFalse);
      expect(existing.items.single.isSelectable, isTrue);
      expect(existing.existingCount, 1);
      expect(existing.defaultSelectedItems, isEmpty);
    });

    test('fixture 03：能力判定与空名称态（按 Flutter 校验为无效）', () async {
      final service = SourceImportService(services);
      final preview = await service.previewJsonText(
        _fixture('03-mixed-batch.json'),
      );

      expect(preview.items, hasLength(4));
      final searchOnly = preview.items[0];
      expect(searchOnly.status, SourceImportPreviewStatus.add);
      expect(searchOnly.displayName, '仅搜索测试源');
      expect(searchOnly.source!.bookSourceUrl, 'https://search-only.invalid/');
      expect(searchOnly.searchCapable, isTrue);
      expect(searchOnly.discoverCapable, isFalse);
      expect(searchOnly.typeLabel, '文本');
      expect(searchOnly.enabledLabel, '已启用');

      final exploreOnly = preview.items[1];
      expect(exploreOnly.status, SourceImportPreviewStatus.add);
      expect(exploreOnly.searchCapable, isFalse);
      expect(exploreOnly.discoverCapable, isTrue);
      expect(exploreOnly.searchEnabled, isFalse);
      expect(exploreOnly.discoverEnabled, isTrue);

      final missingRule = preview.items[2];
      expect(missingRule.status, SourceImportPreviewStatus.add);
      expect(missingRule.searchCapable, isFalse);
      expect(missingRule.discoverCapable, isFalse);
      expect(missingRule.searchEnabled, isFalse);
      expect(missingRule.discoverEnabled, isFalse);
      expect(missingRule.enabledLabel, '已启用');

      final missingName = preview.items[3];
      expect(missingName.status, SourceImportPreviewStatus.invalid);
      expect(missingName.statusLabel, '无效');
      expect(missingName.isSelectable, isFalse);
      expect(missingName.defaultSelected, isFalse);
      expect(missingName.source, isNull);
      expect(missingName.rawUrl, 'https://missing-name.invalid');
      expect(missingName.displayUrl, 'https://missing-name.invalid');
      expect(missingName.displayName, 'missing-name.invalid');
      expect(missingName.issues, isNotEmpty);
      expect(missingName.failure, isNotNull);
      expect(missingName.failure!.index, 3);

      expect(preview.addCount, 3);
      expect(preview.invalidCount, 1);
      expect(preview.selectableCount, 3);
      expect(preview.defaultSelectedItems, hasLength(3));
      expect(preview.failures, hasLength(1));
      expect(await services.repository.getAll(), isEmpty);
    });

    test('混合状态与输入顺序：新增/已存在/可更新/冲突/无效', () async {
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(
            url: 'https://example.test/old',
            name: '本地旧',
            group: '本地组',
          ),
          'lastUpdateTime': 100,
          'searchUrl': 'https://example.test/s?q={{key}}',
        }),
      );
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(url: 'https://example.test/up', name: '本地更新'),
          'lastUpdateTime': 100,
          'searchUrl': 'https://example.test/s?q={{key}}',
        }),
      );

      final json = _arrayJson(<Object?>[
        _source(
          url: 'https://example.test/new',
          name: '新增',
          lastUpdateTime: 200,
        ),
        _source(
          url: 'https://example.test/old',
          name: '导入旧',
          lastUpdateTime: 50,
        ),
        _source(
          url: 'https://EXAMPLE.test/up#frag',
          name: '导入更新',
          lastUpdateTime: 200,
        ),
        _source(
          url: 'https://example.test/dup',
          name: '重复一',
          lastUpdateTime: 200,
        ),
        _source(
          url: 'HTTPS://EXAMPLE.TEST/dup#x',
          name: '重复二',
          lastUpdateTime: 200,
        ),
        _source(url: 'https://example.test/bad', name: ''),
        42,
        _source(
          url: 'https://user:pass@example.test/sec',
          name: '带凭据',
          searchUrl: 'https://example.test/s?q={{key}}',
        ),
      ]);

      final preview = await SourceImportService(services).previewJsonText(json);

      expect(
        preview.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.existing,
          SourceImportPreviewStatus.update,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.conflict,
          SourceImportPreviewStatus.invalid,
          SourceImportPreviewStatus.invalid,
          SourceImportPreviewStatus.invalid,
        ],
      );
      expect(preview.items.map((item) => item.index).toList(), <int>[
        0,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
      ]);
      expect(preview.addCount, 2);
      expect(preview.updateCount, 1);
      expect(preview.existingCount, 1);
      expect(preview.conflictCount, 1);
      expect(preview.invalidCount, 3);
      expect(preview.selectableCount, 4);

      // 已存在 / 可更新附带仓库已有书源；已存在默认不勾选。
      expect(preview.items[1].existing!.bookSourceName, '本地旧');
      expect(preview.items[1].defaultSelected, isFalse);
      expect(
        preview.items[2].existing!.bookSourceUrl,
        'https://example.test/up',
      );
      expect(preview.items[2].defaultSelected, isTrue);
      expect(preview.items[2].source!.bookSourceUrl, 'https://example.test/up');

      // 冲突条目：保留首项，后续项为冲突且不可勾选。
      expect(preview.items[4].isSelectable, isFalse);
      expect(preview.items[4].rawUrl, 'https://example.test/dup');
      expect(preview.items[4].issues.single.message, contains('重复'));
      expect(preview.items[4].issues.single.message, contains('第 4 项'));

      // 带用户名密码的地址被拒绝，且不回显凭据。
      expect(preview.items[7].status, SourceImportPreviewStatus.invalid);
      expect(preview.items[7].issues.single.message, isNot(contains('pass')));
      expect(preview.failures, hasLength(4));

      // 预览全程不写盘：仓库仍只有预置的两条。
      expect(await services.repository.getAll(), hasLength(2));
    });

    test('空/非法输入与体积上限', () async {
      final service = SourceImportService(services);
      await expectLater(
        service.previewJsonText(''),
        throwsA(
          isA<SourceImportException>()
              .having((e) => e.message, 'message', contains('空'))
              .having((e) => e.canRetry, 'canRetry', isFalse),
        ),
      );
      await expectLater(
        service.previewJsonText('   \n '),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('空'),
          ),
        ),
      );
      await expectLater(
        service.previewJsonText('{broken'),
        throwsA(
          isA<SourceImportException>()
              .having((e) => e.message, 'message', contains('格式'))
              .having((e) => e.canRetry, 'canRetry', isFalse),
        ),
      );
      await expectLater(
        service.previewJsonText('[]'),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('没有在内容中找到任何书源'),
          ),
        ),
      );
      await expectLater(
        service.previewFromInput('   '),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('请输入'),
          ),
        ),
      );

      // 合法 JSON 但不是书源 → 作为单个无效条目返回（不抛异常）。
      final notSource = await service.previewJsonText('{"hello":"world"}');
      expect(notSource.items, hasLength(1));
      expect(notSource.items.single.status, SourceImportPreviewStatus.invalid);
      expect(notSource.items.single.isSelectable, isFalse);
      expect(notSource.selectableCount, 0);

      // 校验错误不泄露字段原始值。
      final secret = await service.previewJsonText(
        '{"bookSourceUrl":"raw-secret-token-123","bookSourceName":"书源"}',
      );
      expect(secret.items.single.status, SourceImportPreviewStatus.invalid);
      expect(
        secret.items.single.issues.map((issue) => issue.formatted).join('；'),
        isNot(contains('raw-secret-token-123')),
      );

      // 体积上限。
      final limited = SourceImportService(services, maxImportBytes: 10);
      await expectLater(
        limited.previewJsonText('{"bookSourceUrl":"https://example.test/a"}'),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('过大'),
          ),
        ),
      );
      expect(await services.repository.getAll(), isEmpty);
    });

    test('图片书源类型标签为「图片」', () async {
      final preview = await SourceImportService(services).previewJsonText(
        jsonEncode(
          _source(
            url: 'https://example.test/image',
            name: '图片源',
            bookSourceType: 2,
          ),
        ),
      );
      expect(preview.items.single.typeLabel, '图片');
    });

    test('previewFromFile：取消返回 null、扩展名过滤、正常预览不写盘', () async {
      final cancelled = await SourceImportService(
        services,
        pickFile: () async => null,
      ).previewFromFile();
      expect(cancelled, isNull);
      expect(await services.repository.getAll(), isEmpty);

      await expectLater(
        SourceImportService(
          services,
          pickFile: () async => _FakePlatformFile(
            name: 'sources.xml',
            chunks: <Uint8List>[_bytesOf(_fixture('01-liubai-single.json'))],
          ),
        ).previewFromFile(),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('.json'),
          ),
        ),
      );

      final preview = await SourceImportService(
        services,
        pickFile: () async => _FakePlatformFile(
          name: 'liubai.txt',
          chunks: <Uint8List>[_bytesWithBom(_fixture('01-liubai-single.json'))],
        ),
      ).previewFromFile();
      expect(preview, isNotNull);
      expect(preview!.items.single.status, SourceImportPreviewStatus.add);
      expect(
        preview.items.single.source!.bookSourceUrl,
        'https://liubai.invalid/',
      );
      expect(await services.repository.getAll(), isEmpty);
    });

    test('仓库读取失败：预览抛出友好异常', () async {
      final failing = createDefaultAppServices(
        repository: _ThrowingGetAllRepository(),
      );
      await expectLater(
        SourceImportService(failing)
            .previewJsonText(_fixture('01-liubai-single.json')),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('读取现有书源'),
          ),
        ),
      );
    });
  });

  group('确认落盘', () {
    late AppServices services;

    setUp(() {
      services = createDefaultAppServices();
    });

    test('未勾选任何条目 / 勾选无效项 / 未知序号均不写盘', () async {
      final service = SourceImportService(services);
      final preview = await service.previewJsonText(
        _fixture('03-mixed-batch.json'),
      );

      await expectLater(
        service.confirmPreview(preview, selectedIndexes: const <int>[]),
        throwsA(
          isA<SourceImportException>()
              .having((e) => e.message, 'message', contains('请勾选至少一个'))
              .having((e) => e.canRetry, 'canRetry', isFalse),
        ),
      );
      await expectLater(
        service.confirmPreview(preview, selectedIndexes: <int>[3]),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        service.confirmPreview(preview, selectedIndexes: <int>[99]),
        throwsA(isA<ArgumentError>()),
      );
      expect(await services.repository.getAll(), isEmpty);
    });

    test('确认后写盘：规范化 URL、分组与规则落位', () async {
      final service = SourceImportService(services);
      final preview = await service.previewJsonText(
        _fixture('01-liubai-single.json'),
      );

      final outcome = await service.confirmPreview(
        preview,
        selectedIndexes: preview.defaultSelectedItems.map((item) => item.index),
      );

      expect(outcome.importedCount, 1);
      expect(outcome.failedCount, 0);
      expect(outcome.totalCount, 1);
      expect(outcome.addedCount, 1);
      expect(outcome.updatedCount, 0);
      expect(outcome.skippedCount, 0);
      expect(outcome.hasFailures, isFalse);
      expect(outcome.summary, '成功导入 1 个书源。');

      final all = await services.repository.getAll();
      expect(all, hasLength(1));
      final saved = all.single;
      expect(saved.bookSourceUrl, 'https://liubai.invalid/');
      expect(saved.bookSourceName, '留白书局');
      expect(saved.bookSourceGroup, '随笔');
      expect(saved.enabled, isTrue);
      expect(saved.enabledExplore, isFalse);
      expect(saved.lastUpdateTime, 1700000000000);
      expect(saved.ruleSearch.bookList, 'class.book-list@tag.li');
    });

    test('只写入勾选条目，未勾选合法项不落盘；无效项进入失败摘要', () async {
      final service = SourceImportService(services);
      final preview = await service.previewJsonText(
        _fixture('03-mixed-batch.json'),
      );

      final outcome = await service.confirmPreview(
        preview,
        selectedIndexes: <int>[0, 2],
      );

      expect(outcome.importedCount, 2);
      expect(outcome.addedCount, 2);
      expect(outcome.updatedCount, 0);
      expect(outcome.skippedCount, 1);
      expect(outcome.failedCount, 1);
      expect(outcome.totalCount, 4);
      expect(outcome.hasFailures, isTrue);
      expect(outcome.messages, hasLength(1));
      expect(outcome.messages.single, contains('第 4 个'));
      expect(outcome.summary, '成功新增 2 个，失败 1 个，跳过 1 个。');

      final urls = (await services.repository.getAll())
          .map((source) => source.bookSourceUrl)
          .toList();
      expect(urls, <String>[
        'https://search-only.invalid/',
        'https://missing-rule.invalid/',
      ]);
    });

    test('变更勾选后只写入新勾选集合，未勾选与失败分别计数', () async {
      final service = SourceImportService(services);
      final fixture = _fixture('03-mixed-batch.json');

      final firstPreview = await service.previewJsonText(fixture);
      final first = await service.confirmPreview(
        firstPreview,
        selectedIndexes: <int>[0],
      );
      expect(first.importedCount, 1);
      expect(first.addedCount, 1);
      expect(first.updatedCount, 0);
      expect(first.skippedCount, 2);
      expect(first.failedCount, 1);
      expect(first.totalCount, 4);
      expect(first.summary, '成功新增 1 个，失败 1 个，跳过 2 个。');
      expect(
        (await services.repository.getAll())
            .map((s) => s.bookSourceUrl)
            .toList(),
        <String>['https://search-only.invalid/'],
      );

      final secondPreview = await service.previewJsonText(fixture);
      final second = await service.confirmPreview(
        secondPreview,
        selectedIndexes: <int>[1],
      );
      expect(second.importedCount, 1);
      expect(second.addedCount, 1);
      expect(second.updatedCount, 0);
      expect(second.skippedCount, 2);
      expect(second.failedCount, 1);
      expect(second.totalCount, 4);
      expect(second.summary, '成功新增 1 个，失败 1 个，跳过 2 个。');
      expect(
        (await services.repository.getAll())
            .map((s) => s.bookSourceUrl)
            .toSet(),
        <String>{
          'https://search-only.invalid/',
          'https://explore-only.invalid/',
        },
      );
    });

    test('重复导入：已有同址同时间默认不勾选；确认不产生重复条目', () async {
      final service = SourceImportService(services);
      final fixture01 = _fixture('01-liubai-single.json');

      final first = await service.previewJsonText(fixture01);
      await service.confirmPreview(first, selectedIndexes: <int>[0]);

      final second = await service.previewJsonText(fixture01);
      expect(second.items.single.status, SourceImportPreviewStatus.existing);
      expect(second.items.single.defaultSelected, isFalse);
      expect(
        second.items.single.existing!.bookSourceUrl,
        'https://liubai.invalid/',
      );
      expect(second.defaultSelectedItems, isEmpty);

      // 默认勾选集合为空 → 确认被拒绝。
      await expectLater(
        service.confirmPreview(
          second,
          selectedIndexes: second.defaultSelectedItems.map(
            (item) => item.index,
          ),
        ),
        throwsA(isA<SourceImportException>()),
      );

      // 显式勾选已存在项：内容无变化实际写入为 0，不能把勾选数算作成功。
      final confirmAgain = await service.confirmPreview(
        second,
        selectedIndexes: <int>[0],
      );
      expect(confirmAgain.importedCount, 0);
      expect(confirmAgain.addedCount, 0);
      expect(confirmAgain.updatedCount, 0);
      expect(confirmAgain.skippedCount, 1);
      expect(confirmAgain.failedCount, 0);
      expect(confirmAgain.totalCount, 1);
      expect(confirmAgain.summary, '跳过 1 个。');
      final all = await services.repository.getAll();
      expect(all, hasLength(1));
      expect(all.single.bookSourceUrl, 'https://liubai.invalid/');
      expect(all.single.lastUpdateTime, 1700000000000);
    });

    test('保留本地名称/分组/开关：verify 开关取交集、时间取较新', () async {
      final service = SourceImportService(services);
      final preview01 = await service.previewJsonText(
        _fixture('01-liubai-single.json'),
      );
      await service.confirmPreview(preview01, selectedIndexes: <int>[0]);

      final preview02 = await service.previewJsonText(
        _fixture('02-liubai-update.json'),
      );
      expect(preview02.items.single.status, SourceImportPreviewStatus.update);
      expect(preview02.hasExisting, isTrue);

      final outcome = await service.confirmPreview(
        preview02,
        selectedIndexes: <int>[0],
        preserveLocal: true,
      );
      expect(outcome.importedCount, 1);
      expect(outcome.addedCount, 0);
      expect(outcome.updatedCount, 1);
      expect(outcome.skippedCount, 0);
      expect(outcome.failedCount, 0);
      expect(outcome.summary, '成功更新 1 个。');

      final saved = (await services.repository.getAll()).single;
      // 本地名称、分组保留；搜索开关保持开启（已有开启且新源具备搜索能力），
      // 发现开关保持关闭（已有关闭）；时间取较新。
      expect(saved.bookSourceName, '留白书局');
      expect(saved.bookSourceGroup, '随笔');
      expect(saved.enabled, isTrue);
      expect(saved.enabledExplore, isFalse);
      expect(saved.lastUpdateTime, 1735000000000);
      expect(saved.bookSourceUrl, 'https://liubai.invalid/');
    });

    test('不保留本地时采用新值（名称/分组/开关/时间）', () async {
      final other = createDefaultAppServices();
      final service = SourceImportService(other);
      final preview01 = await service.previewJsonText(
        _fixture('01-liubai-single.json'),
      );
      await service.confirmPreview(preview01, selectedIndexes: <int>[0]);

      final preview02 = await service.previewJsonText(
        _fixture('02-liubai-update.json'),
      );
      await service.confirmPreview(preview02, selectedIndexes: <int>[0]);

      final saved = (await other.repository.getAll()).single;
      expect(saved.bookSourceName, '留白书局');
      expect(saved.bookSourceGroup, '旧书');
      expect(saved.enabled, isFalse);
      expect(saved.enabledExplore, isTrue);
      expect(saved.lastUpdateTime, 1735000000000);
      expect(saved.bookSourceUrl, 'https://liubai.invalid/');
    });

    test('既有非规范 URL（缺尾斜杠）更新时原地覆盖，不产生重复书源', () async {
      Future<AppServices> seeded() async {
        final seededServices = createDefaultAppServices();
        await seededServices.repository.save(
          BookSource.fromJson(<String, dynamic>{
            ..._source(
              url: 'https://legacy.example.test',
              name: '本地名',
              group: '本地组',
              enabled: true,
              enabledExplore: true,
              lastUpdateTime: 100,
              searchUrl: 'https://example.test/s?q={{key}}',
              ruleSearchBookList: 'class.old',
            ),
          }),
        );
        return seededServices;
      }

      final incoming = jsonEncode(<String, dynamic>{
        ..._source(
          url: 'https://LEGACY.EXAMPLE.TEST/',
          name: '导入新名',
          group: '导入组',
          enabled: true,
          enabledExplore: true,
          lastUpdateTime: 200,
          searchUrl: 'https://example.test/new?q={{key}}',
          ruleSearchBookList: 'class.new',
        ),
      });

      // 默认（不保留本地）：名称/分组用新值，URL 沿用仓库旧值。
      final plain = await seeded();
      final plainService = SourceImportService(plain);
      final plainPreview = await plainService.previewJsonText(incoming);
      expect(
        plainPreview.items.single.status,
        SourceImportPreviewStatus.update,
      );
      expect(
        plainPreview.items.single.existing!.bookSourceUrl,
        'https://legacy.example.test',
      );
      expect(
        plainPreview.items.single.source!.bookSourceUrl,
        'https://legacy.example.test/',
      );

      final plainOutcome = await plainService.confirmPreview(
        plainPreview,
        selectedIndexes: <int>[0],
      );
      expect(plainOutcome.importedCount, 1);
      expect(plainOutcome.addedCount, 0);
      expect(plainOutcome.updatedCount, 1);
      expect(plainOutcome.skippedCount, 0);
      expect(plainOutcome.summary, '成功更新 1 个。');
      final plainAll = await plain.repository.getAll();
      expect(plainAll, hasLength(1));
      expect(plainAll.single.bookSourceUrl, 'https://legacy.example.test');
      expect(plainAll.single.bookSourceName, '导入新名');
      expect(plainAll.single.bookSourceGroup, '导入组');
      expect(plainAll.single.lastUpdateTime, 200);

      // 保留本地：名称/分组保留旧值，URL 仍沿用仓库旧值。
      final kept = await seeded();
      final keptService = SourceImportService(kept);
      final keptPreview = await keptService.previewJsonText(incoming);
      expect(keptPreview.items.single.status, SourceImportPreviewStatus.update);
      await keptService.confirmPreview(
        keptPreview,
        selectedIndexes: <int>[0],
        preserveLocal: true,
      );
      final keptAll = await kept.repository.getAll();
      expect(keptAll, hasLength(1));
      expect(keptAll.single.bookSourceUrl, 'https://legacy.example.test');
      expect(keptAll.single.bookSourceName, '本地名');
      expect(keptAll.single.bookSourceGroup, '本地组');
      expect(keptAll.single.lastUpdateTime, 200);
    });

    test('既有非规范 URL（大写主机名与 fragment）更新时原地覆盖，不产生重复书源', () async {
      Future<AppServices> seeded() async {
        final seededServices = createDefaultAppServices();
        await seededServices.repository.save(
          BookSource.fromJson(<String, dynamic>{
            ..._source(
              url: 'HTTPS://Example.TEST/Upper#frag',
              name: '本地大写源',
              group: '本地组',
              enabled: true,
              enabledExplore: true,
              lastUpdateTime: 100,
              searchUrl: 'https://example.test/s?q={{key}}',
              ruleSearchBookList: 'class.old',
            ),
          }),
        );
        return seededServices;
      }

      final incoming = jsonEncode(<String, dynamic>{
        ..._source(
          url: 'https://example.test/Upper',
          name: '导入新名',
          group: '导入组',
          enabled: true,
          enabledExplore: true,
          lastUpdateTime: 200,
          searchUrl: 'https://example.test/new?q={{key}}',
          ruleSearchBookList: 'class.new',
        ),
      });

      // 默认（不保留本地）。
      final plain = await seeded();
      final plainService = SourceImportService(plain);
      final plainPreview = await plainService.previewJsonText(incoming);
      expect(
        plainPreview.items.single.status,
        SourceImportPreviewStatus.update,
      );
      expect(
        plainPreview.items.single.existing!.bookSourceUrl,
        'HTTPS://Example.TEST/Upper#frag',
      );
      await plainService.confirmPreview(
        plainPreview,
        selectedIndexes: <int>[0],
      );
      final plainAll = await plain.repository.getAll();
      expect(plainAll, hasLength(1));
      expect(plainAll.single.bookSourceUrl, 'HTTPS://Example.TEST/Upper#frag');
      expect(plainAll.single.bookSourceName, '导入新名');
      expect(plainAll.single.lastUpdateTime, 200);

      // 保留本地。
      final kept = await seeded();
      final keptService = SourceImportService(kept);
      final keptPreview = await keptService.previewJsonText(incoming);
      expect(keptPreview.items.single.status, SourceImportPreviewStatus.update);
      await keptService.confirmPreview(
        keptPreview,
        selectedIndexes: <int>[0],
        preserveLocal: true,
      );
      final keptAll = await kept.repository.getAll();
      expect(keptAll, hasLength(1));
      expect(keptAll.single.bookSourceUrl, 'HTTPS://Example.TEST/Upper#frag');
      expect(keptAll.single.bookSourceName, '本地大写源');
      expect(keptAll.single.bookSourceGroup, '本地组');
      expect(keptAll.single.lastUpdateTime, 200);
    });

    test('保留本地时新源能力缺失会关闭对应开关', () async {
      final other = createDefaultAppServices();
      final service = SourceImportService(other);
      final existing = BookSource.fromJson(<String, dynamic>{
        ..._source(
          url: 'https://example.test/keep',
          name: '本地名',
          group: '本地组',
          enabled: true,
          enabledExplore: true,
          searchUrl: 'https://example.test/s?q={{key}}',
          ruleSearchBookList: 'class.list',
          exploreUrl: '[{"title":"全部","url":"/all"}]',
        ),
        'lastUpdateTime': 500,
      });
      await other.repository.save(existing);

      // 新源仅保留搜索结构，去掉发现入口。
      final incoming = jsonEncode(<String, dynamic>{
        ..._source(
          url: 'https://example.test/keep',
          name: '新名',
          group: '新组',
          enabled: true,
          enabledExplore: true,
          searchUrl: 'https://example.test/new?q={{key}}',
          ruleSearchBookList: 'class.list',
        ),
        'lastUpdateTime': 400,
      });
      final preview = await service.previewJsonText(incoming);
      expect(preview.items.single.status, SourceImportPreviewStatus.existing);

      await service.confirmPreview(
        preview,
        selectedIndexes: <int>[0],
        preserveLocal: true,
      );
      final saved = (await other.repository.getAll()).single;
      expect(saved.bookSourceName, '本地名');
      expect(saved.bookSourceGroup, '本地组');
      expect(saved.enabled, isTrue);
      expect(saved.enabledExplore, isFalse);
      // 旧源 500 较新 → 保留 500。
      expect(saved.lastUpdateTime, 500);
    });

    test('批量提交失败 / 校验失败 / 仓库不支持批量时明确报错且不写盘', () async {
      final preview = await SourceImportService(createDefaultAppServices())
          .previewJsonText(_fixture('01-liubai-single.json'));

      final failing = createDefaultAppServices(
        repository: _FailingCommitRepository(),
      );
      final failingService = SourceImportService(failing);
      final failingPreview = await failingService.previewJsonText(
        _fixture('01-liubai-single.json'),
      );
      await expectLater(
        failingService.confirmPreview(
          failingPreview,
          selectedIndexes: <int>[0],
        ),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('保存书源时出现异常'),
          ),
        ),
      );
      expect(await failing.repository.getAll(), isEmpty);

      final invalid = createDefaultAppServices(
        repository: _ValidationFailCommitRepository(),
      );
      final invalidService = SourceImportService(invalid);
      final invalidPreview = await invalidService.previewJsonText(
        _fixture('01-liubai-single.json'),
      );
      await expectLater(
        invalidService.confirmPreview(
          invalidPreview,
          selectedIndexes: <int>[0],
        ),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('校验'),
          ),
        ),
      );
      expect(await invalid.repository.getAll(), isEmpty);

      final plain = createDefaultAppServices(repository: _PlainRepository());
      final plainService = SourceImportService(plain);
      final plainPreview = await plainService.previewJsonText(
        _fixture('01-liubai-single.json'),
      );
      await expectLater(
        plainService.confirmPreview(plainPreview, selectedIndexes: <int>[0]),
        throwsA(
          isA<SourceImportException>().having(
            (e) => e.message,
            'message',
            contains('不支持批量保存'),
          ),
        ),
      );
      expect(await plain.repository.getAll(), isEmpty);

      // 未使用的 preview 也不应影响任何仓库状态。
      expect(preview.items.single.status, SourceImportPreviewStatus.add);
    });
  });
}
