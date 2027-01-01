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

String _repeat(String unit, int count) =>
    List<String>.filled(count, unit).join();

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

    test('非法地址不抛异常，回退返回去空白后的原文', () {
      expect(
        canonicalSourceUrl('ftp://example.test/'),
        'ftp://example.test/',
      );
      expect(
        canonicalSourceUrl('example.test/source'),
        'example.test/source',
      );
      expect(
        canonicalSourceUrl('  https://user:pass@example.test/  '),
        'https://user:pass@example.test/',
      );
      expect(canonicalSourceUrl('https://'), 'https://');
      expect(canonicalSourceUrl('   '), '');
      expect(canonicalSourceUrl(''), '');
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

    test('fixture 03：能力判定与空名称态（空名称按 Legado 口径仍为新增）', () async {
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
      expect(missingName.status, SourceImportPreviewStatus.add);
      expect(missingName.statusLabel, '新增');
      expect(missingName.isSelectable, isTrue);
      expect(missingName.defaultSelected, isTrue);
      expect(missingName.source, isNotNull);
      expect(missingName.rawUrl, 'https://missing-name.invalid');
      expect(missingName.displayUrl, 'https://missing-name.invalid/');
      expect(missingName.displayName, 'missing-name.invalid');
      expect(missingName.issues, isEmpty);
      expect(missingName.failure, isNull);

      expect(preview.addCount, 4);
      expect(preview.invalidCount, 0);
      expect(preview.selectableCount, 4);
      expect(preview.defaultSelectedItems, hasLength(4));
      expect(preview.failures, isEmpty);
      expect(await services.repository.getAll(), isEmpty);
    });

    test('混合状态与输入顺序：按原始地址+名称判重，无冲突状态', () async {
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
      // 带导入原文的记录按原文判重：原文写法不同（大小写、片段）视为独立书源。
      // （无原文旧记录按规范化地址认领的行为由后续专用用例覆盖。）
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(url: 'https://example.test/up', name: '本地更新'),
          'lastUpdateTime': 100,
          'searchUrl': 'https://example.test/s?q={{key}}',
        }).copyWith(rawBookSourceUrl: 'https://example.test/up'),
      );

      final json = _arrayJson(<Object?>[
        _source(
          url: 'https://example.test/new',
          name: '新增',
          lastUpdateTime: 200,
        ),
        _source(
          url: 'https://example.test/old',
          name: '本地旧',
          lastUpdateTime: 50,
        ),
        _source(
          url: 'https://EXAMPLE.test/up#frag',
          name: '本地更新',
          lastUpdateTime: 200,
        ),
        _source(
          url: 'https://example.test/dup',
          name: '重复一',
          lastUpdateTime: 200,
        ),
        _source(
          url: 'https://example.test/dup',
          name: '重复一',
          lastUpdateTime: 200,
        ),
        _source(url: 'https://example.test/bad', name: ''),
        42,
        _source(
          url: 'https://user:pass@example.test/sec',
          name: '带凭据',
          searchUrl: 'https://example.test/s?q={{key}}',
        ),
        _source(
          url: 'https://example.test/type',
          name: '坏类型',
          bookSourceType: 9,
        ),
      ]);

      final preview = await SourceImportService(services).previewJsonText(json);

      expect(
        preview.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.existing,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.invalid,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.invalid,
        ],
      );
      expect(
        preview.items.map((item) => item.index).toList(),
        <int>[0, 1, 2, 3, 4, 5, 6, 7, 8],
      );
      expect(preview.addCount, 6);
      expect(preview.updateCount, 0);
      expect(preview.existingCount, 1);
      expect(preview.conflictCount, 0);
      expect(preview.invalidCount, 2);
      expect(preview.selectableCount, 7);

      // 已存在附带仓库已有书源，默认不勾选。
      expect(preview.items[1].existing!.bookSourceName, '本地旧');
      expect(preview.items[1].defaultSelected, isFalse);

      // 原始地址写法不同（大小写、片段）即视为独立书源：同规范地址已有记录
      // 仍作为新增变体，分配独立本地键并保留导入原文。
      final rawDifferent = preview.items[2];
      expect(rawDifferent.status, SourceImportPreviewStatus.add);
      expect(rawDifferent.existing, isNull);
      expect(rawDifferent.defaultSelected, isTrue);
      expect(rawDifferent.source!.bookSourceUrl, 'https://example.test/up');
      expect(
        rawDifferent.source!.rawBookSourceUrl,
        'https://EXAMPLE.test/up#frag',
      );
      expect(rawDifferent.source!.sourceKey, isNot('https://example.test/up'));

      // 批内同原文同名的重复条目全部可导入：首个占主键，后续为同站变体键。
      final dupFirst = preview.items[3];
      final dupLater = preview.items[4];
      expect(dupFirst.source!.sourceKey, 'https://example.test/dup');
      expect(dupLater.isSelectable, isTrue);
      expect(dupLater.defaultSelected, isTrue);
      expect(dupLater.issues, isEmpty);
      expect(dupLater.source!.sourceKey, isNot(dupFirst.source!.sourceKey));
      expect(dupLater.source!.rawBookSourceUrl, 'https://example.test/dup');

      // 空名称只给 warning，仍按原样新增。
      final emptyName = preview.items[5];
      expect(emptyName.isSelectable, isTrue);
      expect(emptyName.source!.bookSourceName, '');
      expect(emptyName.displayName, 'example.test');
      expect(emptyName.issues, isEmpty);

      // 带用户名密码的地址不再拒绝，原文保留（仅校验告警）。
      final credentials = preview.items[7];
      expect(credentials.isSelectable, isTrue);
      expect(
        credentials.source!.bookSourceUrl,
        'https://user:pass@example.test/sec',
      );
      expect(
        credentials.source!.rawBookSourceUrl,
        'https://user:pass@example.test/sec',
      );

      // 字段取值错误仍是无效条目，不进入可勾选集合。
      final badType = preview.items[8];
      expect(badType.status, SourceImportPreviewStatus.invalid);
      expect(badType.source, isNull);
      expect(badType.issues.single.field, 'bookSourceType');
      expect(preview.failures, hasLength(2));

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

      // 非法地址只给 warning：不再作为无效项，也不把原文放进预览问题。
      final secret = await service.previewJsonText(
        '{"bookSourceUrl":"raw-secret-token-123","bookSourceName":"书源"}',
      );
      expect(secret.items.single.status, SourceImportPreviewStatus.add);
      expect(secret.items.single.issues, isEmpty);
      expect(secret.items.single.source!.bookSourceUrl, 'raw-secret-token-123');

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

    test('文本体积按 UTF-8 字节数判定：中文码元数未超阈值仍按字节拒绝', () async {
      const prefix =
          '{"bookSourceUrl":"https://example.test/utf8",'
          '"bookSourceName":"书源",';
      const comment = '中';
      final body = _repeat(comment, 40);
      final text = '$prefix"bookSourceComment":"$body",'
          '"searchUrl":"https://example.test/s?q={{key}}"}';
      final tokenLength = text.length;
      final byteLength = utf8ByteLengthOf(text);
      expect(tokenLength, lessThan(byteLength));

      // 阈值取 UTF-16 码元数：旧口径会放行，字节口径必须拒绝。
      final limited = SourceImportService(
        services,
        maxImportBytes: tokenLength,
      );
      await expectLater(
        limited.previewJsonText(text),
        throwsA(
          isA<SourceImportException>()
              .having((e) => e.canRetry, 'canRetry', isFalse)
              .having((e) => e.message, 'message', contains('过大'))
              // 报出的体积是 UTF-8 字节数（261），不是 UTF-16 码元数（177）。
              .having(
                (e) => e.message,
                'message',
                contains('书源内容过大（$byteLength 字节）'),
              )
              .having(
                (e) => e.message,
                'message',
                isNot(contains('书源内容过大（$tokenLength 字节）')),
              ),
        ),
      );
      expect(await services.repository.getAll(), isEmpty);

      // 阈值恰好等于 UTF-8 字节数时同一内容通过（边界含等号）。
      final exact = await SourceImportService(
        services,
        maxImportBytes: byteLength,
      ).previewJsonText(text);
      expect(exact.items.single.status, SourceImportPreviewStatus.add);
      expect(exact.items.single.source!.bookSourceComment, body);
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

    test('同址异名与同批重复条目分别规划独立 sourceKey', () async {
      final preview = await SourceImportService(services).previewJsonText(
        _arrayJson(<Object?>[
          _source(
            url: 'https://example.test/multi/',
            name: '留白书局#2',
            lastUpdateTime: 200,
          ),
          _source(
            url: 'HTTPS://EXAMPLE.TEST/multi/#frag',
            name: '留白书局#3',
            lastUpdateTime: 200,
          ),
          _source(
            url: 'https://example.test/multi/#other',
            name: '留白书局#4',
            lastUpdateTime: 200,
          ),
          _source(
            url: 'https://EXAMPLE.TEST/multi/#same',
            name: '留白书局#2',
            lastUpdateTime: 300,
          ),
        ]),
      );

      expect(
        preview.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
        ],
      );
      expect(preview.addCount, 4);
      expect(preview.conflictCount, 0);
      final keys = preview.items
          .map((item) => item.source!.sourceKey)
          .toList();
      expect(keys.toSet(), hasLength(4));
      expect(keys.first, 'https://example.test/multi/');
      expect(keys[1], isNot(keys.first));
      expect(keys[2], isNot(keys.first));
      expect(keys[2], isNot(keys[1]));
      expect(keys[3], isNot(keys.first));
      expect(keys[3], isNot(keys[1]));
      expect(keys[3], isNot(keys[2]));
      expect(preview.items[3].isSelectable, isTrue);
      expect(preview.items[3].defaultSelected, isTrue);
      expect(preview.items[3].issues, isEmpty);
      expect(
        preview.items[3].source!.rawBookSourceUrl,
        'https://EXAMPLE.TEST/multi/#same',
      );
      expect(await services.repository.getAll(), isEmpty);
    });

    test('已有旧非规范地址单一源时，新增同址异名不沿用旧书源键', () async {
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(url: 'https://legacy.example.test', name: '旧书店'),
          'lastUpdateTime': 100,
        }),
      );
      final preview = await SourceImportService(services).previewJsonText(
        jsonEncode(<String, dynamic>{
          ..._source(
            url: 'https://LEGACY.EXAMPLE.TEST/',
            name: '新书店',
            lastUpdateTime: 200,
          ),
        }),
      );

      expect(preview.items.single.status, SourceImportPreviewStatus.add);
      expect(preview.items.single.existing, isNull);
      final source = preview.items.single.source!;
      expect(source.bookSourceUrl, 'https://legacy.example.test/');
      expect(source.sourceKey, 'https://legacy.example.test/');
      expect(source.sourceKey, isNot('https://legacy.example.test'));
      expect(await services.repository.getAll(), hasLength(1));
    });

    test('旧记录无导入原文时按规范化地址认领：升级后再次导入同一条目不重复', () async {
      // 旧版本落盘的记录：bookSourceUrl 已是规范化形式，没有 rawBookSourceUrl。
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(
            url: 'https://x.test/',
            name: '旧书源',
            lastUpdateTime: 100,
          ),
        }),
      );
      final service = SourceImportService(services);

      // incoming 原文不带结尾斜杠，raw 直接匹配未命中，由规范化地址认领旧记录。
      final existing = await service.previewJsonText(
        jsonEncode(
          _source(url: 'https://x.test', name: '旧书源', lastUpdateTime: 50),
        ),
      );
      expect(existing.items.single.status, SourceImportPreviewStatus.existing);
      expect(existing.items.single.existing!.sourceKey, 'https://x.test/');
      expect(existing.items.single.sourceKey, 'https://x.test/');
      expect(existing.addCount, 0);
      expect(existing.existingCount, 1);

      // 传入较新 lastUpdateTime 时认领为可更新，仍不新增。
      final update = await service.previewJsonText(
        jsonEncode(
          _source(url: 'https://x.test', name: '旧书源', lastUpdateTime: 200),
        ),
      );
      expect(update.items.single.status, SourceImportPreviewStatus.update);
      expect(update.items.single.existing!.sourceKey, 'https://x.test/');
      expect(update.items.single.sourceKey, 'https://x.test/');
      expect(update.addCount, 0);
      expect(update.updateCount, 1);
      expect(await services.repository.getAll(), hasLength(1));

      // 同 canonical + name 两条 incoming：第一条认领旧记录，第二条按变体新增。
      final pair = await service.previewJsonText(
        _arrayJson(<Object?>[
          _source(url: 'https://x.test', name: '旧书源', lastUpdateTime: 200),
          _source(url: 'https://x.test/', name: '旧书源', lastUpdateTime: 200),
        ]),
      );
      expect(
        pair.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.update,
          SourceImportPreviewStatus.add,
        ],
      );
      expect(pair.items[0].existing!.sourceKey, 'https://x.test/');
      expect(pair.items[0].sourceKey, 'https://x.test/');
      expect(pair.items[1].existing, isNull);
      expect(pair.items[1].source!.rawBookSourceUrl, 'https://x.test/');
      expect(pair.items[1].sourceKey, isNot('https://x.test/'));
      expect(pair.addCount, 1);
      expect(pair.updateCount, 1);
      expect(await services.repository.getAll(), hasLength(1));
    });

    test('旧记录认领键包含名称：同规范化地址异名仍新增，不误认领', () async {
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(
            url: 'https://x.test/',
            name: '旧书源',
            lastUpdateTime: 100,
          ),
        }),
      );
      final preview = await SourceImportService(services).previewJsonText(
        jsonEncode(
          _source(
            url: 'https://x.test',
            name: '异名书源',
            lastUpdateTime: 200,
          ),
        ),
      );
      expect(preview.items.single.status, SourceImportPreviewStatus.add);
      expect(preview.items.single.existing, isNull);
      expect(preview.addCount, 1);
      expect(await services.repository.getAll(), hasLength(1));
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
        _arrayJson(<Object?>[
          _source(url: 'https://example.test/ok', name: '可导入'),
          42,
        ]),
      );
      expect(preview.items[1].status, SourceImportPreviewStatus.invalid);

      await expectLater(
        service.confirmPreview(preview, selectedIndexes: const <int>[]),
        throwsA(
          isA<SourceImportException>()
              .having((e) => e.message, 'message', contains('请勾选至少一个'))
              .having((e) => e.canRetry, 'canRetry', isFalse),
        ),
      );
      await expectLater(
        service.confirmPreview(preview, selectedIndexes: <int>[1]),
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
        _arrayJson(<Object?>[
          _source(
            url: 'https://search-only.invalid',
            name: '仅搜索测试源',
            lastUpdateTime: 1735000001000,
            searchUrl: 'https://search-only.invalid/s?q={{key}}',
            ruleSearchBookList: 'class.book-list@tag.li',
          ),
          _source(
            url: 'https://explore-only.invalid',
            name: '仅发现测试源',
            lastUpdateTime: 1735000002000,
            exploreUrl: '[{"title":"全部","url":"/all"}]',
          ),
          _source(
            url: 'https://missing-rule.invalid',
            name: '有地址缺规则测试源',
            lastUpdateTime: 1735000003000,
            searchUrl: 'https://missing-rule.invalid/s?q={{key}}',
          ),
          _source(
            url: 'https://bad-type.invalid',
            name: '字段取值错误测试源',
            lastUpdateTime: 1735000004000,
            bookSourceType: 9,
          ),
        ]),
      );
      expect(
        preview.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.invalid,
        ],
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

    test('变更勾选后只写入新勾选集合，未勾选项分别计数', () async {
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
      expect(first.skippedCount, 3);
      expect(first.failedCount, 0);
      expect(first.totalCount, 4);
      expect(first.summary, '成功新增 1 个，跳过 3 个。');
      expect(
        (await services.repository.getAll())
            .map((s) => s.bookSourceUrl)
            .toList(),
        <String>['https://search-only.invalid/'],
      );

      final secondPreview = await service.previewJsonText(fixture);
      expect(secondPreview.items[0].status, SourceImportPreviewStatus.existing);
      final second = await service.confirmPreview(
        secondPreview,
        selectedIndexes: <int>[1],
      );
      expect(second.importedCount, 1);
      expect(second.addedCount, 1);
      expect(second.updatedCount, 0);
      expect(second.skippedCount, 3);
      expect(second.failedCount, 0);
      expect(second.totalCount, 4);
      expect(second.summary, '成功新增 1 个，跳过 3 个。');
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

    test('同原文同名批内重复条目落盘后再次导入逐条配对为已存在', () async {
      final service = SourceImportService(services);
      final package = _arrayJson(<Object?>[
        _source(
          url: 'https://example.test/dup',
          name: '重复源',
          lastUpdateTime: 100,
          ruleSearchBookList: 'class.first',
        ),
        _source(
          url: 'https://example.test/dup',
          name: '重复源',
          lastUpdateTime: 300,
          ruleSearchBookList: 'class.second',
        ),
      ]);
      final preview = await service.previewJsonText(package);
      expect(
        preview.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
        ],
      );
      final firstKey = preview.items[0].source!.sourceKey;
      final secondKey = preview.items[1].source!.sourceKey;
      expect(firstKey, 'https://example.test/dup');
      expect(secondKey, isNot(firstKey));

      final outcome = await service.confirmPreview(
        preview,
        selectedIndexes: <int>[0, 1],
      );
      expect(outcome.addedCount, 2);
      expect(outcome.skippedCount, 0);
      expect(await services.repository.getAll(), hasLength(2));

      // 再次导入同一批：两条各自命中自己的记录，即使第 2 条更新时间较新也不
      // 触发更新，默认勾选为空。
      final again = await service.previewJsonText(package);
      expect(
        again.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.existing,
          SourceImportPreviewStatus.existing,
        ],
      );
      expect(again.items[0].sourceKey, firstKey);
      expect(again.items[1].sourceKey, secondKey);
      expect(again.defaultSelectedItems, isEmpty);

      final skipped = await service.confirmPreview(
        again,
        selectedIndexes: <int>[0, 1],
      );
      expect(skipped.importedCount, 0);
      expect(skipped.skippedCount, 2);
      expect(skipped.failedCount, 0);
      expect(skipped.summary, '跳过 2 个。');
      final all = await services.repository.getAll();
      expect(all, hasLength(2));
      final byKey = <String, BookSource>{
        for (final source in all) source.sourceKey: source,
      };
      expect(byKey[firstKey]!.ruleSearch.bookList, 'class.first');
      expect(byKey[secondKey]!.ruleSearch.bookList, 'class.second');
      expect(byKey[secondKey]!.lastUpdateTime, 300);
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

    test('旧记录无内部原文时按书源地址判重，同原文更新原地覆盖并保留原文', () async {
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
          url: 'https://legacy.example.test',
          name: '本地名',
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
      expect(plainAll.single.sourceKey, 'https://legacy.example.test');
      expect(plainAll.single.bookSourceName, '本地名');
      expect(plainAll.single.bookSourceGroup, '导入组');
      expect(plainAll.single.lastUpdateTime, 200);
      expect(plainAll.single.rawBookSourceUrl, 'https://legacy.example.test');

      // 更新后再次导入同一原文：仍按原文判重为已存在（原文在更新时保留）。
      final againPreview = await plainService.previewJsonText(incoming);
      expect(
        againPreview.items.single.status,
        SourceImportPreviewStatus.existing,
      );
      expect(
        againPreview.items.single.existing!.sourceKey,
        'https://legacy.example.test',
      );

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

    test('旧记录保留非规范 URL（大写主机名与 fragment）时，同原文更新原地覆盖', () async {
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
          url: 'HTTPS://Example.TEST/Upper#frag',
          name: '本地大写源',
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
      expect(plainAll.single.sourceKey, 'HTTPS://Example.TEST/Upper#frag');
      expect(plainAll.single.bookSourceName, '本地大写源');
      expect(plainAll.single.lastUpdateTime, 200);
      expect(
        plainAll.single.rawBookSourceUrl,
        'HTTPS://Example.TEST/Upper#frag',
      );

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
          name: '本地名',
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

    test('同址异名可同批/分批导入且互不覆盖，重复导入不产生多份', () async {
      final service = SourceImportService(services);
      const canonical = 'https://example.test/multi/';
      final package = _arrayJson(<Object?>[
        _source(
          url: 'https://example.test/multi/',
          name: '留白书局#2',
          group: '新组',
          lastUpdateTime: 200,
        ),
        _source(
          url: 'HTTPS://EXAMPLE.TEST/multi/#frag',
          name: '留白书局#3',
          group: '新组',
          lastUpdateTime: 300,
        ),
      ]);

      final preview = await service.previewJsonText(package);
      expect(
        preview.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.add,
        ],
      );
      expect(preview.items[0].source!.sourceKey, canonical);
      expect(preview.items[1].source!.bookSourceUrl, canonical);
      final previewVariantKey = preview.items[1].source!.sourceKey;
      expect(previewVariantKey, isNot(canonical));

      // 只选同址异名的第 2 条也能导入，并成为该规范地址的首个占用者。
      final partial = await service.confirmPreview(
        preview,
        selectedIndexes: <int>[1],
      );
      expect(partial.importedCount, 1);
      expect(partial.addedCount, 1);
      expect(partial.updatedCount, 0);
      expect(partial.itemResults, hasLength(1));
      final partialItem = partial.itemResults.single;
      expect(partialItem.action, SourceImportItemAction.added);
      expect(partialItem.sourceKey, canonical);
      expect(partialItem.sourceKey, isNot(previewVariantKey));
      expect(partialItem.source.sourceKey, canonical);
      expect(partialItem.source.bookSourceName, '留白书局#3');
      final afterPartial = await services.repository.getAll();
      expect(afterPartial, hasLength(1));
      expect(afterPartial.single.bookSourceName, '留白书局#3');
      expect(afterPartial.single.bookSourceUrl, canonical);
      expect(afterPartial.single.sourceKey, canonical);

      // 再预览同一包：已导入的 #3 为已有且默认不勾选；#2 仍可新增。
      final secondPreview = await service.previewJsonText(package);
      expect(
        secondPreview.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.add,
          SourceImportPreviewStatus.existing,
        ],
      );
      expect(secondPreview.items[1].source!.sourceKey, canonical);
      final secondKey = secondPreview.items[0].source!.sourceKey;
      expect(secondKey, isNot(canonical));
      expect(secondPreview.items[0].defaultSelected, isTrue);
      expect(secondPreview.items[1].defaultSelected, isFalse);

      final added = await service.confirmPreview(
        secondPreview,
        selectedIndexes: <int>[0],
      );
      expect(added.importedCount, 1);
      expect(added.addedCount, 1);
      expect(added.itemResults, hasLength(1));
      expect(added.itemResults.single.action, SourceImportItemAction.added);
      expect(added.itemResults.single.sourceKey, secondKey);
      expect(added.itemResults.single.source.sourceKey, secondKey);
      expect(added.itemResults.single.source.bookSourceName, '留白书局#2');
      final afterSplit = await services.repository.getAll();
      expect(afterSplit, hasLength(2));
      final byName = <String, BookSource>{
        for (final source in afterSplit) source.bookSourceName: source,
      };
      expect(byName['留白书局#2']!.bookSourceUrl, canonical);
      expect(byName['留白书局#2']!.sourceKey, secondKey);
      expect(byName['留白书局#2']!.sourceKey, isNot(canonical));
      expect(byName['留白书局#3']!.sourceKey, canonical);
      expect(byName['留白书局#3']!.lastUpdateTime, 300);

      // 同一包再次预览：两条均识别为已有，显式确认也不产生重复。
      final thirdPreview = await service.previewJsonText(package);
      expect(
        thirdPreview.items.map((item) => item.status).toList(),
        <SourceImportPreviewStatus>[
          SourceImportPreviewStatus.existing,
          SourceImportPreviewStatus.existing,
        ],
      );
      expect(thirdPreview.defaultSelectedItems, isEmpty);
      expect(thirdPreview.items[0].source!.sourceKey, secondKey);
      expect(thirdPreview.items[1].source!.sourceKey, canonical);
      final again = await service.confirmPreview(
        thirdPreview,
        selectedIndexes: <int>[0, 1],
      );
      expect(again.importedCount, 0);
      expect(again.addedCount, 0);
      expect(again.updatedCount, 0);
      expect(again.skippedCount, 2);
      expect(again.itemResults.map((item) => item.sourceKey).toList(), <String>[
        secondKey,
        canonical,
      ]);
      expect(
        again.itemResults.map((item) => item.action).toList(),
        everyElement(SourceImportItemAction.skipped),
      );
      expect(await services.repository.getAll(), hasLength(2));
    });

    test('同址异名单独导入与同名更新互不覆盖，旧记录保持原 sourceKey', () async {
      final service = SourceImportService(services);
      const canonical = 'https://legacy.example.test/';
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(
            url: 'https://legacy.example.test',
            name: '旧书店',
            group: '旧组',
            lastUpdateTime: 100,
          ),
        }),
      );
      const oldKey = 'https://legacy.example.test';
      expect((await services.repository.getAll()).single.sourceKey, oldKey);

      // 同址异名作为独立新源导入，不改旧记录，也不沿用旧记录键。
      final addPreview = await service.previewJsonText(
        jsonEncode(<String, dynamic>{
          ..._source(
            url: 'https://LEGACY.EXAMPLE.TEST/',
            name: '新书店',
            group: '新组',
            lastUpdateTime: 200,
          ),
        }),
      );
      expect(addPreview.items.single.status, SourceImportPreviewStatus.add);
      expect(addPreview.items.single.source!.sourceKey, canonical);
      final addOutcome = await service.confirmPreview(
        addPreview,
        selectedIndexes: <int>[0],
      );
      expect(addOutcome.addedCount, 1);
      var all = await services.repository.getAll();
      expect(all, hasLength(2));
      final oldAfterAdd = all.singleWhere((s) => s.bookSourceName == '旧书店');
      expect(oldAfterAdd.sourceKey, oldKey);
      expect(oldAfterAdd.bookSourceUrl, 'https://legacy.example.test');
      expect(oldAfterAdd.bookSourceGroup, '旧组');
      expect(oldAfterAdd.lastUpdateTime, 100);
      final newAfterAdd = all.singleWhere((s) => s.bookSourceName == '新书店');
      expect(newAfterAdd.sourceKey, canonical);
      expect(newAfterAdd.bookSourceUrl, canonical);
      expect(newAfterAdd.bookSourceGroup, '新组');
      expect(newAfterAdd.lastUpdateTime, 200);

      // 只更新异名新源：同名命中新源键，旧记录保持不变。
      final updatePreview = await service.previewJsonText(
        jsonEncode(<String, dynamic>{
          ..._source(
            url: 'https://LEGACY.EXAMPLE.TEST/',
            name: '新书店',
            group: '改后组',
            lastUpdateTime: 300,
          ),
        }),
      );
      expect(
        updatePreview.items.single.status,
        SourceImportPreviewStatus.update,
      );
      expect(updatePreview.items.single.existing!.sourceKey, canonical);
      expect(updatePreview.items.single.source!.sourceKey, canonical);
      final updateOutcome = await service.confirmPreview(
        updatePreview,
        selectedIndexes: <int>[0],
      );
      expect(updateOutcome.importedCount, 1);
      expect(updateOutcome.addedCount, 0);
      expect(updateOutcome.updatedCount, 1);
      all = await services.repository.getAll();
      expect(all, hasLength(2));
      final oldAfterNewUpdate = all.singleWhere(
        (s) => s.bookSourceName == '旧书店',
      );
      expect(oldAfterNewUpdate.sourceKey, oldKey);
      expect(oldAfterNewUpdate.bookSourceUrl, 'https://legacy.example.test');
      expect(oldAfterNewUpdate.bookSourceGroup, '旧组');
      expect(oldAfterNewUpdate.lastUpdateTime, 100);
      final newAfterUpdate = all.singleWhere((s) => s.bookSourceName == '新书店');
      expect(newAfterUpdate.sourceKey, canonical);
      expect(newAfterUpdate.bookSourceGroup, '改后组');
      expect(newAfterUpdate.lastUpdateTime, 300);
      expect(
        newAfterUpdate.rawBookSourceUrl,
        'https://LEGACY.EXAMPLE.TEST/',
      );

      // 再只更新旧记录：沿用它原有的 URL 与键，新记录不受影响。
      final oldUpdatePreview = await service.previewJsonText(
        jsonEncode(<String, dynamic>{
          ..._source(
            url: 'https://legacy.example.test',
            name: '旧书店',
            group: '旧新组',
            lastUpdateTime: 250,
          ),
        }),
      );
      expect(
        oldUpdatePreview.items.single.status,
        SourceImportPreviewStatus.update,
      );
      expect(oldUpdatePreview.items.single.existing!.sourceKey, oldKey);
      expect(oldUpdatePreview.items.single.source!.sourceKey, oldKey);
      final oldUpdateOutcome = await service.confirmPreview(
        oldUpdatePreview,
        selectedIndexes: <int>[0],
      );
      expect(oldUpdateOutcome.addedCount, 0);
      expect(oldUpdateOutcome.updatedCount, 1);
      all = await services.repository.getAll();
      expect(all, hasLength(2));
      final oldAfterOldUpdate = all.singleWhere(
        (s) => s.bookSourceName == '旧书店',
      );
      expect(oldAfterOldUpdate.sourceKey, oldKey);
      expect(oldAfterOldUpdate.bookSourceUrl, 'https://legacy.example.test');
      expect(oldAfterOldUpdate.bookSourceGroup, '旧新组');
      expect(oldAfterOldUpdate.lastUpdateTime, 250);
      final newAfterOldUpdate = all.singleWhere(
        (s) => s.bookSourceName == '新书店',
      );
      expect(newAfterOldUpdate.sourceKey, canonical);
      expect(newAfterOldUpdate.bookSourceGroup, '改后组');
      expect(newAfterOldUpdate.lastUpdateTime, 300);
    });

    test('过期预览并发提交：异名不被覆盖，同名不产生重复', () async {
      final service = SourceImportService(services);
      const canonical = 'https://example.test/stale/';
      final stalePreview = await service.previewJsonText(
        jsonEncode(<String, dynamic>{
          ..._source(url: canonical, name: '原源', lastUpdateTime: 200),
        }),
      );
      expect(stalePreview.items.single.status, SourceImportPreviewStatus.add);
      expect(stalePreview.items.single.source!.sourceKey, canonical);

      // 预览之后、确认之前，并发保存了同规范地址的异名书源。
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(url: canonical, name: '并发源', lastUpdateTime: 150),
        }),
      );

      final outcome = await service.confirmPreview(
        stalePreview,
        selectedIndexes: <int>[0],
      );
      expect(outcome.importedCount, 1);
      expect(outcome.addedCount, 1);
      expect(outcome.updatedCount, 0);
      final all = await services.repository.getAll();
      expect(all, hasLength(2));
      final concurrent = all.singleWhere((s) => s.bookSourceName == '并发源');
      expect(concurrent.sourceKey, canonical);
      expect(concurrent.bookSourceUrl, canonical);
      expect(concurrent.lastUpdateTime, 150);
      final stale = all.singleWhere((s) => s.bookSourceName == '原源');
      expect(stale.sourceKey, isNot(canonical));
      expect(stale.bookSourceUrl, canonical);
      expect(stale.lastUpdateTime, 200);
      expect(outcome.itemResults, hasLength(1));
      expect(outcome.itemResults.single.action, SourceImportItemAction.added);
      expect(outcome.itemResults.single.sourceKey, stale.sourceKey);
      expect(outcome.itemResults.single.sourceKey, isNot(canonical));
      expect(outcome.itemResults.single.source.sourceKey, stale.sourceKey);

      // 同一场景但并发保存的是同名书源：确认应更新原记录而非新增重复项。
      final other = createDefaultAppServices();
      final otherService = SourceImportService(other);
      const raceCanonical = 'https://example.test/race/';
      final racePreview = await otherService.previewJsonText(
        jsonEncode(<String, dynamic>{
          ..._source(url: raceCanonical, name: '同名源', lastUpdateTime: 200),
        }),
      );
      expect(racePreview.items.single.status, SourceImportPreviewStatus.add);
      expect(racePreview.items.single.source!.sourceKey, raceCanonical);
      await other.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(url: raceCanonical, name: '同名源', lastUpdateTime: 100),
        }),
      );

      final raceOutcome = await otherService.confirmPreview(
        racePreview,
        selectedIndexes: <int>[0],
      );
      expect(raceOutcome.importedCount, 1);
      expect(raceOutcome.addedCount, 0);
      expect(raceOutcome.updatedCount, 1);
      final raceAll = await other.repository.getAll();
      expect(raceAll, hasLength(1));
      expect(raceAll.single.bookSourceName, '同名源');
      expect(raceAll.single.sourceKey, raceCanonical);
      expect(raceAll.single.lastUpdateTime, 200);
      expect(raceOutcome.itemResults, hasLength(1));
      expect(
        raceOutcome.itemResults.single.action,
        SourceImportItemAction.updated,
      );
      expect(raceOutcome.itemResults.single.sourceKey, raceCanonical);
      expect(raceOutcome.itemResults.single.source.sourceKey, raceCanonical);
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

    test('旧记录认领确认：更新旧记录并补写导入原文，再次导入为已存在', () async {
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          ..._source(
            url: 'https://x.test/',
            name: '旧书源',
            group: '旧组',
            lastUpdateTime: 100,
          ),
        }),
      );
      final service = SourceImportService(services);
      final incoming = jsonEncode(
        _source(
          url: 'https://x.test',
          name: '旧书源',
          group: '新组',
          lastUpdateTime: 200,
        ),
      );
      final preview = await service.previewJsonText(incoming);
      expect(preview.items.single.status, SourceImportPreviewStatus.update);
      expect(preview.items.single.source!.sourceKey, 'https://x.test/');

      final outcome = await service.confirmPreview(
        preview,
        selectedIndexes: <int>[0],
      );
      expect(outcome.addedCount, 0);
      expect(outcome.updatedCount, 1);
      final all = await services.repository.getAll();
      expect(all, hasLength(1));
      expect(all.single.sourceKey, 'https://x.test/');
      expect(all.single.bookSourceUrl, 'https://x.test/');
      expect(all.single.rawBookSourceUrl, 'https://x.test');
      expect(all.single.bookSourceGroup, '新组');
      expect(all.single.lastUpdateTime, 200);

      // 再次导入同一原文：直接按原文匹配为已存在，不重复新增。
      final again = await service.previewJsonText(incoming);
      expect(again.items.single.status, SourceImportPreviewStatus.existing);
      expect(again.items.single.sourceKey, 'https://x.test/');
      expect(again.addCount, 0);
      expect(await services.repository.getAll(), hasLength(1));
    });
  });
}
