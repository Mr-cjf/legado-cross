import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';

const String _validSourceJson =
    '{"bookSourceUrl":"https://example.test/source",'
    '"bookSourceName":"测试书源",'
    '"searchUrl":"https://example.test/s?q={{key}}"}';

String _sourceJson({
  required String url,
  required String name,
  String searchUrl = 'https://example.test/s?q={{key}}',
  String? comment,
}) =>
    '{"bookSourceUrl":"$url","bookSourceName":"$name",'
    '"searchUrl":"$searchUrl"'
    '${comment == null ? '' : ',"bookSourceComment":"$comment"'}'
    '}';

Uint8List _bytesOf(String text) => Uint8List.fromList(utf8.encode(text));

Uint8List _bytesWithBom(String text) =>
    Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, ...utf8.encode(text)]);

String _repeat(String unit, int count) =>
    List<String>.filled(count, unit).join();

/// 模拟系统选择器返回的文件：URI 为 Android SAF 的 `content://`，
/// 没有可读本地路径，只能通过字节流读取。
base class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({
    this.name = 'sources.json',
    this.filePath,
    List<Uint8List> chunks = const <Uint8List>[],
    this.knownLength,
    this.lengthError,
    this.streamError,
  }) : chunks = List<Uint8List>.of(chunks);

  @override
  final String name;

  /// 模拟本机可读路径（如 Android 选择器复制后的缓存副本）；
  /// null 表示只有 `content://` URI、没有本地路径。
  final String? filePath;

  final List<Uint8List> chunks;

  /// `lengthSync()` 返回的已知长度；null 表示提供方未知大小。
  final int? knownLength;

  /// 非 null 时 `lengthSync()` 抛出该错误。
  final Object? lengthError;

  /// 非 null 时字节流在全部数据后抛出该错误。
  final Object? streamError;

  int streamCalls = 0;
  int emittedChunks = 0;

  @override
  String? get path => filePath;

  @override
  Uri get uri => filePath != null
      ? Uri.file(filePath!)
      : Uri.parse(
          'content://com.example.provider/document/${Uri.encodeComponent(name)}',
        );

  @override
  Never get xFile => throw UnimplementedError();

  @override
  int? lengthSync() {
    if (lengthError != null) throw lengthError!;
    return knownLength;
  }

  @override
  Future<int?> length() async => lengthSync();

  @override
  Future<Uint8List> readAsBytes() async {
    final builder = BytesBuilder(copy: false);
    for (final chunk in chunks) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  @override
  Stream<Uint8List> readAsByteStream() async* {
    streamCalls++;
    for (final chunk in chunks) {
      emittedChunks++;
      yield chunk;
    }
    if (streamError != null) throw streamError!;
  }
}

/// 记录传给系统选择器的参数，并返回预置结果。
class _RecordingFilePickerPlatform extends FilePickerPlatform {
  _RecordingFilePickerPlatform({this.result});

  PlatformFile? result;
  String? dialogTitle;
  FileType? type;
  List<String>? allowedExtensions;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    this.dialogTitle = dialogTitle;
    this.type = type;
    this.allowedExtensions = allowedExtensions;
    return result;
  }
}

SourceImportService _serviceWithFile(
  AppServices services, {
  PlatformFile? file,
  int maxImportBytes = 2 * 1024 * 1024,
  int maxFileImportBytes = SourceImportService.defaultMaxFileImportBytes,
  Object? pickerError,
}) {
  return SourceImportService(
    services,
    maxImportBytes: maxImportBytes,
    maxFileImportBytes: maxFileImportBytes,
    pickFile: () async {
      if (pickerError != null) throw pickerError;
      return file;
    },
  );
}

void main() {
  late AppServices services;

  setUp(() {
    services = createDefaultAppServices();
  });

  group('从本地文件导入书源', () {
    test('取消选择返回 null 且不写入书源', () async {
      final outcome = await _serviceWithFile(
        services,
        file: null,
      ).pickAndImportFile();

      expect(outcome, isNull);
      expect(await services.repository.getAll(), isEmpty);
    });

    test('从 content:// 文件读取单书源 JSON 并导入', () async {
      final file = _FakePlatformFile(
        name: 'legado_book.json',
        chunks: <Uint8List>[_bytesOf(_validSourceJson)],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
      ).pickAndImportFile();

      expect(outcome, isNotNull);
      expect(outcome!.importedCount, 1);
      expect(outcome.failedCount, 0);
      expect(outcome.summary, '成功导入 1 个书源。');
      expect(file.path, isNull);
      expect(file.streamCalls, 1);
      final all = await services.repository.getAll();
      expect(all.single.bookSourceUrl, 'https://example.test/source');
      expect(all.single.bookSourceName, '测试书源');
    });

    test('.txt 文件带 BOM 的中文书源数组可以一次导入', () async {
      final first = _sourceJson(
        url: 'https://example.test/a-source',
        name: '书源甲',
      );
      final second = _sourceJson(
        url: 'https://example.test/b-source',
        name: '书源乙',
      );
      final payload = _bytesWithBom('[$first,$second]');
      final half = payload.length ~/ 2;
      final file = _FakePlatformFile(
        name: '书源列表.txt',
        chunks: <Uint8List>[
          Uint8List.sublistView(payload, 0, half),
          Uint8List.sublistView(payload, half),
        ],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
      ).pickAndImportFile();

      expect(outcome!.importedCount, 2);
      expect(outcome.totalCount, 2);
      expect(outcome.hasFailures, isFalse);
      final names = (await services.repository.getAll())
          .map((source) => source.bookSourceName)
          .toSet();
      expect(names, <String>{'书源甲', '书源乙'});
    });

    test('部分失败时覆盖同址同名已有书源并返回失败摘要', () async {
      await services.repository.save(
        BookSource.fromJson(<String, dynamic>{
          'bookSourceUrl': 'https://example.test/a',
          'bookSourceName': '同名书源',
          'searchUrl': 'https://example.test/old?q={{key}}',
          'bookSourceComment': '旧规则',
        }),
      );
      final json =
          '[${_sourceJson(url: 'https://example.test/a', name: '同名书源', searchUrl: 'https://example.test/new?q={{key}}', comment: '新规则')},'
          '${_sourceJson(url: 'https://example.test/b', name: '书源乙')},'
          '{"bookSourceUrl":"https://example.test/bad","bookSourceName":"坏书源","bookSourceType":9}]';
      final file = _FakePlatformFile(
        name: 'mixed.json',
        chunks: <Uint8List>[_bytesOf(json)],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
      ).pickAndImportFile();

      expect(outcome!.importedCount, 2);
      expect(outcome.failedCount, 1);
      expect(outcome.totalCount, 3);
      expect(outcome.hasFailures, isTrue);
      expect(outcome.messages, hasLength(1));
      expect(outcome.messages.single, contains('第 3 个'));

      final all = await services.repository.getAll();
      expect(all, hasLength(2));
      final byUrl = <String, BookSource>{
        for (final source in all) source.bookSourceUrl: source,
      };
      final updated = byUrl['https://example.test/a']!;
      expect(updated.bookSourceName, '同名书源');
      expect(updated.sourceKey, 'https://example.test/a');
      expect(updated.searchUrl, 'https://example.test/new?q={{key}}');
      expect(updated.bookSourceComment, '新规则');
      expect(byUrl.containsKey('https://example.test/b'), isTrue);
      expect(byUrl.containsKey('https://example.test/bad'), isFalse);
    });

    test('同批同址同名重复沿用现有规则：先到生效、后者计入失败', () async {
      final json =
          '[${_sourceJson(url: 'https://example.test/dup', name: '同名书源', searchUrl: 'https://example.test/first?q={{key}}', comment: '第一次')},'
          '${_sourceJson(url: 'https://example.test/dup', name: '同名书源', searchUrl: 'https://example.test/second?q={{key}}', comment: '第二次')}]';
      final file = _FakePlatformFile(
        name: 'duplicate.json',
        chunks: <Uint8List>[_bytesOf(json)],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
      ).pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(outcome.failedCount, 1);
      expect(outcome.totalCount, 2);
      expect(outcome.messages.single, contains('重复'));
      final all = await services.repository.getAll();
      expect(all, hasLength(1));
      expect(all.single.bookSourceName, '同名书源');
      expect(all.single.searchUrl, 'https://example.test/first?q={{key}}');
      expect(all.single.bookSourceComment, '第一次');
    });

    test('同址异名书源经文件导入全部保留并可重复导入', () async {
      final json =
          '[${_sourceJson(url: 'https://example.test/same', name: '同址甲', comment: '甲规则')},'
          '${_sourceJson(url: 'https://example.test/same', name: '同址乙', comment: '乙规则')}]';

      final firstOutcome = await _serviceWithFile(
        services,
        file: _FakePlatformFile(
          name: 'same-url.json',
          chunks: <Uint8List>[_bytesOf(json)],
        ),
      ).pickAndImportFile();

      expect(firstOutcome!.importedCount, 2);
      expect(firstOutcome.failedCount, 0);
      expect(firstOutcome.totalCount, 2);
      expect(firstOutcome.hasFailures, isFalse);

      final afterFirst = await services.repository.getAll();
      expect(afterFirst, hasLength(2));
      expect(
        afterFirst.every(
          (source) => source.bookSourceUrl == 'https://example.test/same',
        ),
        isTrue,
      );
      final firstByName = <String, BookSource>{
        for (final source in afterFirst) source.bookSourceName: source,
      };
      expect(firstByName.keys.toSet(), <String>{'同址甲', '同址乙'});
      expect(firstByName['同址甲']!.bookSourceComment, '甲规则');
      expect(firstByName['同址乙']!.bookSourceComment, '乙规则');
      expect(
        firstByName.values.map((source) => source.sourceKey).toSet(),
        hasLength(2),
      );

      final secondOutcome = await _serviceWithFile(
        services,
        file: _FakePlatformFile(
          name: 'same-url.json',
          chunks: <Uint8List>[_bytesOf(json)],
        ),
      ).pickAndImportFile();

      expect(secondOutcome!.importedCount, 2);
      expect(secondOutcome.failedCount, 0);
      expect(secondOutcome.totalCount, 2);
      expect(secondOutcome.hasFailures, isFalse);

      final afterSecond = await services.repository.getAll();
      expect(afterSecond, hasLength(2));
      final secondByName = <String, BookSource>{
        for (final source in afterSecond) source.bookSourceName: source,
      };
      expect(secondByName.keys.toSet(), <String>{'同址甲', '同址乙'});
      expect(secondByName['同址甲']!.bookSourceComment, '甲规则');
      expect(secondByName['同址乙']!.bookSourceComment, '乙规则');
      expect(
        secondByName.values.map((source) => source.sourceKey).toSet(),
        firstByName.values.map((source) => source.sourceKey).toSet(),
      );
    });

    test('手动粘贴入口保持原有行为与 2 MiB 上限，文件导入不受其影响', () async {
      final manualLimit = _validSourceJson.length + 10;
      final manualOnly = SourceImportService(
        services,
        maxImportBytes: manualLimit,
      );
      final validOutcome = await manualOnly.importFromInput(_validSourceJson);
      expect(validOutcome.importedCount, 1);

      final base = _sourceJson(
        url: 'https://example.test/source',
        name: '测试书源',
      );
      final padded =
          '${base.substring(0, base.length - 1)},'
          '"bookSourceComment":"${_repeat(' ', 200)}"}';
      expect(padded.length, greaterThan(manualLimit));
      await expectLater(
        manualOnly.importFromInput(padded),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('过大')),
        ),
      );

      final fileOutcome = await SourceImportService(
        services,
        maxImportBytes: manualLimit,
        pickFile: () async => _FakePlatformFile(
          name: 'padded.txt',
          chunks: <Uint8List>[_bytesOf(padded)],
        ),
      ).pickAndImportFile();
      expect(fileOutcome!.importedCount, 1);
      expect(fileOutcome.hasFailures, isFalse);
    });

    test('默认上限为 64 MiB，超过原 2 MiB 的文件可以正常导入', () async {
      final manualOnly = SourceImportService(services);
      expect(manualOnly.maxImportBytes, 2 * 1024 * 1024);
      expect(manualOnly.maxFileImportBytes, 64 * 1024 * 1024);

      final comment = _repeat('a', 2 * 1024 * 1024 + 1024);
      final text =
          '{"bookSourceUrl":"https://example.test/big","bookSourceName":"大文件书源",'
          '"bookSourceComment":"$comment",'
          '"searchUrl":"https://example.test/s?q={{key}}"}';
      final bytes = _bytesOf(text);
      expect(bytes.length, greaterThan(2 * 1024 * 1024));
      expect(bytes.length, lessThan(64 * 1024 * 1024));
      final file = _FakePlatformFile(
        name: 'big.json',
        chunks: <Uint8List>[bytes],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
      ).pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(file.streamCalls, 1);
      final all = await services.repository.getAll();
      expect(all.single.bookSourceUrl, 'https://example.test/big');
      expect(all.single.bookSourceComment, comment);
    });
  });

  group('sourceKey 线性分配', () {
    test('allocateSourceKeyInto 结果与 allocateSourceKey 一致并登记新键', () {
      const url = 'https://example.test/same';
      final occupied = <String>{url};

      final first = BookSource.allocateSourceKeyInto(url, '甲', occupied);
      expect(first, BookSource.allocateSourceKey(url, '甲', <String>[url]));

      final second = BookSource.allocateSourceKeyInto(url, '甲', occupied);
      expect(
        second,
        BookSource.allocateSourceKey(url, '甲', <String>[url, first]),
      );
      expect(second, '$first~2');
      expect(occupied, <String>{url, first, second});
    });

    test('allocateSourceKey 不写入传入的已占用键集合', () {
      const url = 'https://example.test/same';
      final occupied = <String>{url};
      final key = BookSource.allocateSourceKey(url, '甲', occupied);
      expect(key, isNot(url));
      expect(occupied, <String>{url});
    });
  });

  group('文件名扩展名过滤', () {
    test('错误后缀的文件在读取前被拦截，即使内容合法', () async {
      const names = <String>[
        'sources.xml',
        'sources.zip',
        'sources',
        '.json',
        'sources.',
      ];
      for (final name in names) {
        final file = _FakePlatformFile(
          name: name,
          chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        );
        await expectLater(
          _serviceWithFile(services, file: file).pickAndImportFile(),
          throwsA(
            isA<SourceImportException>()
                .having((error) => error.canRetry, 'canRetry', isFalse)
                .having((error) => error.detail, 'detail', isNull)
                .having((error) => error.message, 'message', contains('.json'))
                .having((error) => error.message, 'message', contains('.txt')),
          ),
          reason: name,
        );
        expect(file.streamCalls, 0, reason: name);
      }
      expect(await services.repository.getAll(), isEmpty);
    });

    test('扩展名忽略大小写：.JSON 与 .TxT 可导入', () async {
      final upper = _FakePlatformFile(
        name: 'SOURCES.JSON',
        chunks: <Uint8List>[
          _bytesOf(
            _sourceJson(url: 'https://example.test/upper', name: '大写扩展名'),
          ),
        ],
      );
      final first = await _serviceWithFile(
        services,
        file: upper,
      ).pickAndImportFile();
      expect(first!.importedCount, 1);

      final mixed = _FakePlatformFile(
        name: '书源列表.TxT',
        chunks: <Uint8List>[
          _bytesOf(
            _sourceJson(url: 'https://example.test/mixed', name: '混合扩展名'),
          ),
        ],
      );
      final second = await _serviceWithFile(
        services,
        file: mixed,
      ).pickAndImportFile();
      expect(second!.importedCount, 1);
      expect((await services.repository.getAll()), hasLength(2));
    });

    test('文件名不可用（为空）时跳过后缀检查，仍按内容校验导入', () async {
      final file = _FakePlatformFile(
        name: '',
        chunks: <Uint8List>[_bytesOf(_validSourceJson)],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
      ).pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(file.path, isNull);
    });
  });

  group('文件校验与错误提示', () {
    test('空文件、仅 BOM、仅空白都提示内容为空', () async {
      final cases = <String, List<Uint8List>>{
        '无内容': <Uint8List>[],
        '仅 BOM': <Uint8List>[_bytesWithBom('')],
        '仅空白': <Uint8List>[_bytesOf('  \n\t ')],
      };
      for (final entry in cases.entries) {
        final outcome = _serviceWithFile(
          services,
          file: _FakePlatformFile(name: 'empty.txt', chunks: entry.value),
        );
        await expectLater(
          outcome.pickAndImportFile(),
          throwsA(
            isA<SourceImportException>()
                .having((error) => error.canRetry, 'canRetry', isFalse)
                .having((error) => error.message, 'message', contains('空')),
          ),
          reason: entry.key,
        );
      }
      expect(await services.repository.getAll(), isEmpty);
    });

    test('非法 UTF-8 字节提示编码错误', () async {
      final file = _FakePlatformFile(
        name: 'broken.json',
        chunks: <Uint8List>[
          Uint8List.fromList(<int>[0x7B, 0xFF, 0xFE, 0xFD, 0x7D]),
        ],
      );

      await expectLater(
        _serviceWithFile(services, file: file).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('UTF-8')),
        ),
      );
      expect(await services.repository.getAll(), isEmpty);
    });

    test('文件里只有裸 URL 时按非法 JSON 拒绝且不发起网络请求', () async {
      const url = 'https://example.test/secret-sources.json';
      final file = _FakePlatformFile(
        name: 'only_url.json',
        chunks: <Uint8List>[_bytesOf(url)],
      );

      await expectLater(
        _serviceWithFile(services, file: file).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('格式'))
              .having(
                (error) => '$error',
                'text',
                isNot(contains('example.test')),
              ),
        ),
      );
      expect(services.httpLogStore.length, 0);
      expect(await services.repository.getAll(), isEmpty);
    });

    test('损坏 JSON 提示格式错误且不回显源文本', () async {
      final file = _FakePlatformFile(
        name: 'broken.json',
        chunks: <Uint8List>[_bytesOf('{这不是 JSON 内容')],
      );

      await expectLater(
        _serviceWithFile(services, file: file).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.message, 'message', contains('格式'))
              .having((error) => error.detail, 'detail', isNull)
              .having(
                (error) => '$error',
                'text',
                isNot(contains('这不是 JSON 内容')),
              ),
        ),
      );
      expect(await services.repository.getAll(), isEmpty);
    });

    test('合法 JSON 对象缺少书源字段时按 Legado 全量口径原样导入', () async {
      final file = _FakePlatformFile(
        name: 'not_source.json',
        chunks: <Uint8List>[_bytesOf('{"hello":"world"}')],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
      ).pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(outcome.failedCount, 0);
      expect(outcome.hasFailures, isFalse);
      final all = await services.repository.getAll();
      expect(all, hasLength(1));
      expect(all.single.bookSourceUrl, '');
      expect(all.single.bookSourceName, '');
    });

    test('校验错误不展示底层原始字段值', () async {
      const secret = 'raw-secret-token-123';
      final file = _FakePlatformFile(
        name: 'raw_error.json',
        chunks: <Uint8List>[
          _bytesOf(
            '{"bookSourceUrl":"https://example.test/raw",'
            '"bookSourceName":"书源","concurrentRate":"$secret"}',
          ),
        ],
      );

      await expectLater(
        _serviceWithFile(services, file: file).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.detail, 'detail', isNull)
              .having((error) => error.message, 'message', contains('校验'))
              .having((error) => '$error', 'text', isNot(contains(secret))),
        ),
      );
      expect(await services.repository.getAll(), isEmpty);
    });

    test('数组里的非对象条目计入部分失败', () async {
      final file = _FakePlatformFile(
        name: 'partial.json',
        chunks: <Uint8List>[_bytesOf('[$_validSourceJson, 42]')],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
      ).pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(outcome.failedCount, 1);
      expect(outcome.totalCount, 2);
      expect((await services.repository.getAll()), hasLength(1));
    });

    test('选择器不可用时提示友好且不泄漏异常与路径', () async {
      final service = _serviceWithFile(
        services,
        pickerError: Exception('MissingPluginException /secret/user/path'),
      );

      await expectLater(
        service.pickAndImportFile(),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.detail, 'detail', isNull)
              .having((error) => error.message, 'message', contains('文件选择器'))
              .having(
                (error) => '$error',
                'text',
                allOf(
                  isNot(contains('secret')),
                  isNot(contains('MissingPluginException')),
                ),
              ),
        ),
      );
    });

    test('读取长度异常时提示读取失败且不泄漏路径', () async {
      final file = _FakePlatformFile(
        name: 'unreadable.json',
        lengthError: Exception('PathNotFoundException: C:/secret/source.json'),
      );

      await expectLater(
        _serviceWithFile(services, file: file).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.detail, 'detail', isNull)
              .having((error) => error.message, 'message', contains('读取文件失败'))
              .having(
                (error) => '$error',
                'text',
                allOf(
                  isNot(contains('secret')),
                  isNot(contains('PathNotFoundException')),
                ),
              ),
        ),
      );
    });

    test('字节流读取异常时提示读取失败且不泄漏路径', () async {
      final file = _FakePlatformFile(
        name: 'unreadable.json',
        chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        streamError: StateError('provider failed /secret/doc'),
      );

      await expectLater(
        _serviceWithFile(services, file: file).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('读取文件失败'))
              .having(
                (error) => '$error',
                'text',
                allOf(isNot(contains('secret')), isNot(contains('provider'))),
              ),
        ),
      );
      expect(await services.repository.getAll(), isEmpty);
    });
  });

  group('文件大小上限', () {
    test('已知长度超限时直接拒绝且不读取字节流', () async {
      final file = _FakePlatformFile(
        name: 'too_large.json',
        knownLength: 101,
        chunks: <Uint8List>[_bytesOf(_validSourceJson)],
      );

      await expectLater(
        _serviceWithFile(
          services,
          file: file,
          maxFileImportBytes: 100,
        ).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('过大')),
        ),
      );
      expect(file.streamCalls, 0);
      expect(await services.repository.getAll(), isEmpty);
    });

    test('未知大小时按流累计，超限立即中断且不信任提供方长度', () async {
      final chunks = List<Uint8List>.generate(
        10,
        (_) => Uint8List(20),
        growable: false,
      );
      // 提供方谎报长度为 10 字节，实际流有 200 字节。
      final file = _FakePlatformFile(
        name: 'lying.json',
        knownLength: 10,
        chunks: chunks,
      );

      await expectLater(
        _serviceWithFile(
          services,
          file: file,
          maxFileImportBytes: 60,
        ).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>().having(
            (error) => error.message,
            'message',
            contains('过大'),
          ),
        ),
      );
      expect(file.streamCalls, 1);
      expect(file.emittedChunks, lessThan(chunks.length));
      expect(await services.repository.getAll(), isEmpty);
    });

    test('未知大小按流读取时，超限同样中断', () async {
      final chunks = List<Uint8List>.generate(
        10,
        (_) => Uint8List(20),
        growable: false,
      );
      final file = _FakePlatformFile(name: 'stream.json', chunks: chunks);

      await expectLater(
        _serviceWithFile(
          services,
          file: file,
          maxFileImportBytes: 60,
        ).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>().having(
            (error) => error.message,
            'message',
            contains('过大'),
          ),
        ),
      );
      expect(file.emittedChunks, lessThan(chunks.length));
      expect(await services.repository.getAll(), isEmpty);
    });

    test('恰好在阈值内的文件可以导入', () async {
      const limit = 256;
      final base = _bytesOf(_validSourceJson);
      expect(base.length, lessThan(limit));
      final text = '$_validSourceJson${_repeat(' ', limit - base.length)}';
      final bytes = _bytesOf(text);
      expect(bytes.length, limit);
      final file = _FakePlatformFile(
        name: 'exact.json',
        knownLength: limit,
        chunks: <Uint8List>[bytes],
      );

      final outcome = await _serviceWithFile(
        services,
        file: file,
        maxFileImportBytes: limit,
      ).pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect((await services.repository.getAll()), hasLength(1));
    });

    test('超过阈值一个字节的文件被拒绝且无副作用', () async {
      const limit = 256;
      final base = _bytesOf(_validSourceJson);
      final text = '$_validSourceJson${_repeat(' ', limit + 1 - base.length)}';
      final file = _FakePlatformFile(
        name: 'over.json',
        chunks: <Uint8List>[_bytesOf(text)],
      );

      await expectLater(
        _serviceWithFile(
          services,
          file: file,
          maxFileImportBytes: limit,
        ).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>().having(
            (error) => error.message,
            'message',
            contains('过大'),
          ),
        ),
      );
      expect(await services.repository.getAll(), isEmpty);
    });
  });

  group('系统文件选择器默认实现', () {
    late FilePickerPlatform original;

    setUp(() {
      original = FilePickerPlatform.instance;
    });

    tearDown(() {
      FilePickerPlatform.instance = original;
      debugDefaultTargetPlatformOverride = null;
    });

    test('非 Android 平台只允许选择 json 与 txt 文件，取消时返回 null', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final platform = _RecordingFilePickerPlatform();
      FilePickerPlatform.instance = platform;

      final outcome = await SourceImportService(services).pickAndImportFile();

      expect(outcome, isNull);
      expect(platform.type, FileType.custom);
      expect(platform.allowedExtensions, <String>['json', 'txt']);
      expect(platform.dialogTitle, isNotEmpty);
    });

    test('Android 平台不传扩展名过滤，避免 MIME 误判隐藏有效 JSON', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final platform = _RecordingFilePickerPlatform();
      FilePickerPlatform.instance = platform;

      final outcome = await SourceImportService(services).pickAndImportFile();

      expect(outcome, isNull);
      expect(platform.type, FileType.any);
      expect(platform.allowedExtensions, isNull);
      expect(platform.dialogTitle, isNotEmpty);
    });

    test('系统选择器选中的文件按 JSON 导入', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final platform = _RecordingFilePickerPlatform(
        result: _FakePlatformFile(
          name: 'picked.txt',
          chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        ),
      );
      FilePickerPlatform.instance = platform;

      final outcome = await SourceImportService(services).pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect((await services.repository.getAll()), hasLength(1));
    });
  });

  group('Android 选择器缓存副本清理', () {
    const uuid = '123e4567-e89b-42d3-a456-426614174000';
    late FilePickerPlatform original;
    late Directory cacheRoot;

    setUp(() async {
      original = FilePickerPlatform.instance;
      cacheRoot = await Directory.systemTemp.createTemp('legado_source_pick_');
    });

    tearDown(() async {
      FilePickerPlatform.instance = original;
      debugDefaultTargetPlatformOverride = null;
      if (await cacheRoot.exists()) {
        await cacheRoot.delete(recursive: true);
      }
    });

    String pickerCachePath(String uuidDir, String name) =>
        '${cacheRoot.path}${Platform.pathSeparator}file_picker'
        '${Platform.pathSeparator}$uuidDir${Platform.pathSeparator}$name';

    Future<File> createCachedCopy({
      String uuidDir = uuid,
      String name = 'source.json',
    }) async {
      final file = File(pickerCachePath(uuidDir, name));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(_bytesOf(_validSourceJson));
      return file;
    }

    SourceImportService defaultPickerService({
      int maxFileImportBytes = SourceImportService.defaultMaxFileImportBytes,
    }) {
      return SourceImportService(
        services,
        maxFileImportBytes: maxFileImportBytes,
        cacheDirectoryProvider: () async => cacheRoot,
      );
    }

    void useAndroidPicker(PlatformFile? result) {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      FilePickerPlatform.instance = _RecordingFilePickerPlatform(
        result: result,
      );
    }

    test('Android 默认选择器成功导入后只删除本次副本与空 UUID 目录', () async {
      final copy = await createCachedCopy();
      final sibling = await createCachedCopy(
        uuidDir: '223e4567-e89b-42d3-a456-426614174000',
      );
      final otherCache = File(
        '${cacheRoot.path}${Platform.pathSeparator}original.json',
      );
      await otherCache.writeAsBytes(_bytesOf('other'));
      final pickerRoot = Directory(
        '${cacheRoot.path}${Platform.pathSeparator}file_picker',
      );
      useAndroidPicker(
        _FakePlatformFile(
          name: 'source.json',
          filePath: copy.path,
          chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        ),
      );

      final outcome = await defaultPickerService().pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(await copy.exists(), isFalse);
      expect(await copy.parent.exists(), isFalse);
      expect(await sibling.exists(), isTrue);
      expect(await otherCache.exists(), isTrue);
      expect(await pickerRoot.exists(), isTrue);
    });

    test('导入校验失败时同样清理本次副本', () async {
      final copy = await createCachedCopy(name: 'broken.json');
      useAndroidPicker(
        _FakePlatformFile(
          name: 'broken.json',
          filePath: copy.path,
          chunks: <Uint8List>[_bytesOf('{broken')],
        ),
      );

      await expectLater(
        defaultPickerService().pickAndImportFile(),
        throwsA(isA<SourceImportException>()),
      );
      expect(await copy.exists(), isFalse);
      expect(await copy.parent.exists(), isFalse);
    });

    test('超限拒绝后同样清理本次副本', () async {
      final copy = await createCachedCopy(name: 'too_large.json');
      useAndroidPicker(
        _FakePlatformFile(
          name: 'too_large.json',
          filePath: copy.path,
          knownLength: 999,
          chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        ),
      );

      await expectLater(
        defaultPickerService(maxFileImportBytes: 100).pickAndImportFile(),
        throwsA(
          isA<SourceImportException>().having(
            (error) => error.message,
            'message',
            contains('过大'),
          ),
        ),
      );
      expect(await copy.exists(), isFalse);
      expect(await copy.parent.exists(), isFalse);
    });

    test('注入的选择回调返回的缓存形状文件不会被删除', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final copy = await createCachedCopy();
      final service = SourceImportService(
        services,
        pickFile: () async => _FakePlatformFile(
          name: 'source.json',
          filePath: copy.path,
          chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        ),
      );

      final outcome = await service.pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(await copy.exists(), isTrue);
    });

    test('非 Android 平台的默认选择器不执行清理', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final copy = await createCachedCopy();
      final platform = _RecordingFilePickerPlatform(
        result: _FakePlatformFile(
          name: 'source.json',
          filePath: copy.path,
          chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        ),
      );
      FilePickerPlatform.instance = platform;

      final outcome = await defaultPickerService().pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(platform.type, FileType.custom);
      expect(await copy.exists(), isTrue);
    });

    test('非 UUID 目录、缓存根之外、目录路径与越界路径都不会被删除', () async {
      final wrongUuid = await createCachedCopy(uuidDir: 'not-a-uuid');
      final sep = Platform.pathSeparator;
      final outsideRoot = await Directory.systemTemp.createTemp(
        'legado_source_outside_',
      );
      addTearDown(() => outsideRoot.delete(recursive: true));
      final outsideCopy = File(
        '${outsideRoot.path}${sep}file_picker$sep$uuid${sep}source.json',
      );
      await outsideCopy.parent.create(recursive: true);
      await outsideCopy.writeAsBytes(_bytesOf(_validSourceJson));
      final directoryTarget = Directory(pickerCachePath(uuid, 'as-dir.json'));
      await directoryTarget.create(recursive: true);
      final escape = File('${cacheRoot.path}${sep}escape.json');
      await escape.writeAsBytes(_bytesOf(_validSourceJson));
      final traversal = pickerCachePath(
        uuid,
        'x',
      ).replaceFirst('${sep}x', '$sep..$sep..$sep..${sep}escape.json');

      final cases = <({String name, String path})>[
        (name: 'source.json', path: wrongUuid.path),
        (name: 'source.json', path: outsideCopy.path),
        (name: 'as-dir.json', path: directoryTarget.path),
        (name: 'escape.json', path: traversal),
      ];
      for (final item in cases) {
        useAndroidPicker(
          _FakePlatformFile(
            name: item.name,
            filePath: item.path,
            chunks: <Uint8List>[_bytesOf(_validSourceJson)],
          ),
        );
        final outcome = await defaultPickerService().pickAndImportFile();
        expect(outcome!.importedCount, 1, reason: item.path);
      }

      expect(await wrongUuid.exists(), isTrue);
      expect(await outsideCopy.exists(), isTrue);
      expect(await directoryTarget.exists(), isTrue);
      expect(await escape.exists(), isTrue);
    });

    test('不跟随符号链接删除链路上或其后的文件', () async {
      final sep = Platform.pathSeparator;
      final linkParent = Directory(
        '${cacheRoot.path}${sep}file_picker$sep$uuid',
      );
      await linkParent.create(recursive: true);
      final target = File('${cacheRoot.path}${sep}target.json');
      await target.writeAsBytes(_bytesOf(_validSourceJson));
      final link = Link('${linkParent.path}${sep}source.json');
      try {
        await link.create(target.path);
      } on FileSystemException {
        return;
      } on UnsupportedError {
        return;
      }
      useAndroidPicker(
        _FakePlatformFile(
          name: 'source.json',
          filePath: link.path,
          chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        ),
      );

      final outcome = await defaultPickerService().pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(await target.exists(), isTrue);
      expect(
        await FileSystemEntity.type(link.path, followLinks: false),
        FileSystemEntityType.link,
      );
      expect(await linkParent.exists(), isTrue);
    });

    test('读取缓存目录失败不影响导入结果', () async {
      final copy = await createCachedCopy();
      useAndroidPicker(
        _FakePlatformFile(
          name: 'source.json',
          filePath: copy.path,
          chunks: <Uint8List>[_bytesOf(_validSourceJson)],
        ),
      );
      final service = SourceImportService(
        services,
        cacheDirectoryProvider: () async => throw StateError('no cache'),
      );

      final outcome = await service.pickAndImportFile();

      expect(outcome!.importedCount, 1);
      expect(await copy.exists(), isTrue);
    });
  });
}
