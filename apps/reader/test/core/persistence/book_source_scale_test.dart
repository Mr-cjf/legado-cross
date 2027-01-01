/// 36MB / 9,467 条书源规模测试。
///
/// 验证大书源文件（约 36,002,139 字节、9,467 条合法书源）下的：
/// - a. 空库预览（走 `SourceImportService.previewFromFile`，即真实文件导入路径）：
///   全部为「新增」、计数正确；
/// - b. `confirmPreview` 一次性原子落盘 → 重新 open 仓库读取 9,467 条并抽样比对内容；
/// - c. `getAll()` 与单条 `save()` 耗时（宽松阈值：getAll < 1s、单条 save < 4s；
///   实测 getAll 约 1–3 ms、单条 save 约 0.9–1.2 s，阈值用于拦截 O(n²) 级回归，
///   并给并行负载下的磁盘抖动留出余量）；
/// - d. 再次导入同一文件：0 add，全部为「已存在」，确认已有条目不产生写入。
///
/// 测试会打印 `PERF ...` 行报告实测耗时。
/// 运行：`flutter test --no-pub test/core/persistence/book_source_scale_test.dart`
library;

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/persistence/persistence.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';

/// 合成夹具的目标规模：9,467 条合法书源，UTF-8 总字节数精确等于 36,002,139。
const int _sourceCount = 9467;
const int _targetFixtureBytes = 36002139;

/// 带大 `exploreUrl` 的条目数量：把基础内容之外的字节均摊到这些条目，
/// 使夹具既接近真实大书源（少量超大发现规则）又精确命中目标字节数。
const int _bigExploreCount = 120;

const int _baseLastUpdateTime = 1000;

const String _fixtureFileName = 'book_sources_scale.json';

String _idOf(int index) => index.toString().padLeft(4, '0');

/// 第 [index] 条书源的原始 JSON（`exploreUrl` 先为空串，稍后给大条目填充）。
Map<String, Object?> _rawSource(int index) {
  final id = _idOf(index);
  return <String, Object?>{
    'bookSourceUrl': 'https://scale.invalid/source/$id',
    'bookSourceName': '规模书源$id',
    'bookSourceType': 0,
    'enabled': true,
    'enabledExplore': true,
    'lastUpdateTime': _baseLastUpdateTime + index,
    'searchUrl': 'https://scale.invalid/search/$id?q={{key}}',
    'ruleSearch': <String, Object?>{
      'bookList': '.book-list',
      'name': '.name@text',
    },
    'exploreUrl': '',
  };
}

/// 生成 `length` 个 ASCII 字符 `a`（JSON 中不转义，字节数恰好增加 `length`）。
String _filler(int length) {
  const chunk = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; // 32 字节
  final buffer = StringBuffer();
  var remaining = length;
  while (remaining >= chunk.length) {
    buffer.write(chunk);
    remaining -= chunk.length;
  }
  if (remaining > 0) {
    buffer.write(chunk.substring(0, remaining));
  }
  return buffer.toString();
}

class _ScaleFixture {
  const _ScaleFixture({
    required this.file,
    required this.byteLength,
    required this.bigExploreIndexes,
    required this.bigExploreFillerLengths,
  });

  final File file;

  /// 夹具 JSON 文本的 UTF-8 字节数。
  final int byteLength;

  /// 带大 `exploreUrl` 的书源下标（其余条目的 `exploreUrl` 为空串）。
  final List<int> bigExploreIndexes;

  /// 与 [bigExploreIndexes] 一一对应的填充长度。
  final List<int> bigExploreFillerLengths;

  /// 期望的第 [index] 条 `exploreUrl` 值（大条目为填充串，其余为空串）。
  String expectedExploreUrl(int index) {
    final k = bigExploreIndexes.indexOf(index);
    return k < 0 ? '' : _filler(bigExploreFillerLengths[k]);
  }
}

Future<_ScaleFixture> _createScaleFixture(Directory dir) async {
  final sources = <Map<String, Object?>>[
    for (var i = 0; i < _sourceCount; i++) _rawSource(i),
  ];
  // 先按空 exploreUrl 计算基础体积，再把剩余字节均摊到少量大 exploreUrl。
  final baseBytes = utf8ByteLengthOf(jsonEncode(sources));
  final extraBytes = _targetFixtureBytes - baseBytes;
  if (extraBytes <= 0) {
    throw StateError(
      '夹具目标字节数 $_targetFixtureBytes 不大于基础内容 $baseBytes 字节，无法构造。',
    );
  }

  final step = _sourceCount ~/ _bigExploreCount;
  final bigIndexes = <int>[for (var k = 0; k < _bigExploreCount; k++) k * step];
  final perEntry = extraBytes ~/ _bigExploreCount;
  final remainder = extraBytes % _bigExploreCount;
  final fillerLengths = <int>[
    for (var k = 0; k < _bigExploreCount; k++)
      perEntry + (k < remainder ? 1 : 0),
  ];
  for (var k = 0; k < _bigExploreCount; k++) {
    sources[bigIndexes[k]]['exploreUrl'] = _filler(fillerLengths[k]);
  }

  final text = jsonEncode(sources);
  final byteLength = utf8ByteLengthOf(text);
  if (byteLength != _targetFixtureBytes) {
    throw StateError('夹具体积偏差：实际 $byteLength 字节，目标 $_targetFixtureBytes 字节。');
  }
  final file = File('${dir.path}${Platform.pathSeparator}$_fixtureFileName');
  await file.writeAsString(text);
  return _ScaleFixture(
    file: file,
    byteLength: byteLength,
    bigExploreIndexes: bigIndexes,
    bigExploreFillerLengths: fillerLengths,
  );
}

/// 最小化的选择器文件替身：直接从本地夹具文件提供字节流与长度。
final class _ScalePlatformFile extends PlatformFile {
  _ScalePlatformFile(this.file);

  final File file;

  @override
  String get name => _fixtureFileName;

  @override
  Uri get uri => file.uri;

  @override
  String? get path => file.path;

  @override
  Never get xFile => throw UnimplementedError();

  @override
  int? lengthSync() => file.lengthSync();

  @override
  Future<int?> length() async => file.length();

  @override
  Future<Uint8List> readAsBytes() => file.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() async* {
    await for (final chunk in file.openRead()) {
      yield chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
    }
  }
}

/// 读取 store 文件头部若干字节（envelope 字段顺序固定为
/// `schemaVersion`、`revision`、`sources`），用于核对落盘版本。
Future<String> _readHead(String path, [int bytes = 96]) async {
  final handle = await File(path).open();
  try {
    return latin1.decode(await handle.read(bytes));
  } finally {
    await handle.close();
  }
}

void _expectSample(BookSource actual, int index, _ScaleFixture fixture) {
  final id = _idOf(index);
  final reason = 'index=$index';
  expect(
    actual.bookSourceUrl,
    'https://scale.invalid/source/$id',
    reason: '$reason bookSourceUrl',
  );
  expect(actual.bookSourceName, '规模书源$id', reason: '$reason bookSourceName');
  expect(actual.sourceKey, actual.bookSourceUrl, reason: '$reason sourceKey');
  expect(actual.bookSourceType, 0, reason: '$reason bookSourceType');
  expect(actual.enabled, isTrue, reason: '$reason enabled');
  expect(actual.enabledExplore, isTrue, reason: '$reason enabledExplore');
  expect(
    actual.lastUpdateTime,
    _baseLastUpdateTime + index,
    reason: '$reason lastUpdateTime',
  );
  expect(
    actual.searchUrl,
    'https://scale.invalid/search/$id?q={{key}}',
    reason: '$reason searchUrl',
  );
  expect(actual.ruleSearch.bookList, '.book-list', reason: '$reason bookList');
  expect(actual.ruleSearch.name, '.name@text', reason: '$reason name');
  final expectedExplore = fixture.expectedExploreUrl(index);
  if (expectedExplore.isEmpty) {
    expect(actual.exploreUrl, '', reason: '$reason exploreUrl');
  } else {
    expect(actual.exploreUrl, isNotNull, reason: '$reason exploreUrl');
    expect(
      actual.exploreUrl!.length,
      expectedExplore.length,
      reason: '$reason exploreUrl 长度',
    );
    expect(actual.exploreUrl, expectedExplore, reason: '$reason exploreUrl 内容');
  }
}

/// 阶段 a + b：空库预览全部 9,467 条，确认后一次性原子落盘。
Future<void> _previewAndImportScaleFixture({
  required _ScaleFixture fixture,
  required String sourcesPath,
}) async {
  final repository = await FileBookSourceRepository.open(
    AtomicJsonStore(sourcesPath),
  );
  final services = createDefaultAppServices(repository: repository);
  try {
    final service = SourceImportService(
      services,
      pickFile: () async => _ScalePlatformFile(fixture.file),
    );

    // a. 空库预览：走真实文件导入入口（64 MiB 字节上限 + 流式读取）。
    final previewWatch = Stopwatch()..start();
    final preview = await service.previewFromFile();
    previewWatch.stop();
    print(
      'PERF 空库预览 9,467 条（previewFromFile）: '
      '${previewWatch.elapsedMilliseconds} ms',
    );
    expect(preview, isNotNull);
    final items = preview!.items;
    expect(items, hasLength(_sourceCount));
    expect(
      items.every((item) => item.status == SourceImportPreviewStatus.add),
      isTrue,
      reason: '空库导入全部条目应为新增',
    );
    expect(
      items.every((item) => item.issues.isEmpty),
      isTrue,
      reason: '合法书源不应带校验问题',
    );
    expect(items.first.index, 0);
    expect(items.last.index, _sourceCount - 1);
    expect(preview.addCount, _sourceCount);
    expect(preview.updateCount, 0);
    expect(preview.existingCount, 0);
    expect(preview.conflictCount, 0);
    expect(preview.invalidCount, 0);
    expect(preview.selectableCount, _sourceCount);
    expect(preview.defaultSelectedItems, hasLength(_sourceCount));
    expect(preview.failures, isEmpty);
    expect(preview.hasExisting, isFalse);
    expect(await repository.getAll(), isEmpty);

    // b. 确认落盘：一次性批量原子提交。
    final confirmWatch = Stopwatch()..start();
    final outcome = await service.confirmPreview(
      preview,
      selectedIndexes: preview.defaultSelectedItems.map((item) => item.index),
    );
    confirmWatch.stop();
    print(
      'PERF confirmPreview 落盘 9,467 条: '
      '${confirmWatch.elapsedMilliseconds} ms',
    );
    expect(outcome.importedCount, _sourceCount);
    expect(outcome.addedCount, _sourceCount);
    expect(outcome.updatedCount, 0);
    expect(outcome.skippedCount, 0);
    expect(outcome.failedCount, 0);
    expect(outcome.totalCount, _sourceCount);
    expect(outcome.hasFailures, isFalse);
    expect(outcome.summary, '成功导入 $_sourceCount 个书源。');
    expect(repository.revision, 1);
    expect(File(sourcesPath).existsSync(), isTrue);
    expect(await repository.getAll(), hasLength(_sourceCount));
  } finally {
    services.close();
  }
}

void main() {
  late Directory tempDir;
  late String sourcesPath;
  late _ScaleFixture fixture;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'legado_book_source_scale_',
    );
    sourcesPath = '${tempDir.path}${Platform.pathSeparator}sources.v1.json';
    fixture = await _createScaleFixture(tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('9,467 条 / 约 36MB 书源：预览、确认落盘、重开读取、读写耗时与重复导入去重', () async {
    expect(fixture.byteLength, _targetFixtureBytes);
    expect(await fixture.file.length(), _targetFixtureBytes);
    expect(fixture.bigExploreIndexes, hasLength(_bigExploreCount));

    // a + b：空库预览并确认落盘。
    await _previewAndImportScaleFixture(
      fixture: fixture,
      sourcesPath: sourcesPath,
    );

    // b（续）：重新 open 仓库读取 9,467 条，抽样比对内容。
    final reopenWatch = Stopwatch()..start();
    final reopened = await FileBookSourceRepository.open(
      AtomicJsonStore(sourcesPath),
    );
    reopenWatch.stop();
    print(
      'PERF 重新 open 仓库（36MB 级 envelope）: '
      '${reopenWatch.elapsedMilliseconds} ms',
    );
    expect(reopened.revision, 1);
    expect(reopened.recoveredFromBackup, isFalse);

    // c（其一）：getAll() 耗时；同时把列表用于重开后的内容抽样。
    final getAllWatch = Stopwatch()..start();
    final all = await reopened.getAll();
    getAllWatch.stop();
    print('PERF getAll() 9,467 条: ${getAllWatch.elapsedMilliseconds} ms');
    expect(all, hasLength(_sourceCount));
    expect(
      getAllWatch.elapsedMilliseconds,
      lessThan(1000),
      reason: 'getAll() 在 9,467 条规模下应远小于 1s（无深拷贝）',
    );

    for (final index in <int>[
      0,
      1,
      4733,
      fixture.bigExploreIndexes[60],
      _sourceCount - 1,
    ]) {
      _expectSample(all[index], index, fixture);
    }

    // c（其二）：单条 save() 耗时（9,467 条规模下重写整份 envelope）。
    const updatedIndex = 5;
    final updatedBefore = all[updatedIndex];
    final updatedSource = updatedBefore.copyWith(
      lastUpdateTime: updatedBefore.lastUpdateTime + 1,
    );
    final saveWatch = Stopwatch()..start();
    await reopened.save(updatedSource);
    saveWatch.stop();
    print(
      'PERF save() 单条（9,467 条规模重写 envelope）: '
      '${saveWatch.elapsedMilliseconds} ms',
    );
    expect(
      saveWatch.elapsedMilliseconds,
      lessThan(4000),
      reason: '单条 save() 在 9,467 条规模下应小于 4s（实测约 0.9–1.2s）',
    );
    expect(reopened.revision, 2);
    expect(await _readHead(sourcesPath), contains('"revision":2'));
    final reloadedSource = (await reopened.getByUrl(
      updatedSource.bookSourceUrl,
    ))!;
    expect(reloadedSource.lastUpdateTime, updatedSource.lastUpdateTime);
    expect(reloadedSource.bookSourceName, '规模书源${_idOf(updatedIndex)}');
    expect(reloadedSource.exploreUrl, '');

    // d. 再导入同一文件：0 add、全部「已存在」（同 lastUpdateTime 不触发更新）。
    final reopenedServices = createDefaultAppServices(repository: reopened);
    addTearDown(reopenedServices.close);
    final secondService = SourceImportService(
      reopenedServices,
      pickFile: () async => _ScalePlatformFile(fixture.file),
    );

    final secondPreviewWatch = Stopwatch()..start();
    final secondPreview = await secondService.previewFromFile();
    secondPreviewWatch.stop();
    print(
      'PERF 再次预览同一文件 9,467 条: '
      '${secondPreviewWatch.elapsedMilliseconds} ms',
    );
    expect(secondPreview, isNotNull);
    expect(secondPreview!.addCount, 0);
    expect(secondPreview.updateCount, 0);
    expect(secondPreview.existingCount, _sourceCount);
    expect(secondPreview.conflictCount, 0);
    expect(secondPreview.invalidCount, 0);
    expect(secondPreview.selectableCount, _sourceCount);
    expect(secondPreview.defaultSelectedItems, isEmpty);
    expect(secondPreview.failures, isEmpty);
    expect(
      secondPreview.items.every(
        (item) => item.status == SourceImportPreviewStatus.existing,
      ),
      isTrue,
      reason: '同文件再导入应全部识别为已存在',
    );
    expect(secondPreview.items[updatedIndex].existing, isNotNull);
    expect(
      secondPreview.items[updatedIndex].existing!.lastUpdateTime,
      updatedSource.lastUpdateTime,
    );
    // 命令式确认已存在条目：内容无变化，实际写入为 0（全部 skipped）。
    final reimportWatch = Stopwatch()..start();
    final again = await secondService.confirmPreview(
      secondPreview,
      selectedIndexes: <int>[0, 3, _sourceCount - 1],
    );
    reimportWatch.stop();
    print(
      'PERF 再次确认 3 条已存在书源: '
      '${reimportWatch.elapsedMilliseconds} ms',
    );
    expect(again.importedCount, 0);
    expect(again.addedCount, 0);
    expect(again.updatedCount, 0);
    expect(again.failedCount, 0);
    expect(again.skippedCount, _sourceCount);
    expect(again.totalCount, _sourceCount);
    expect(again.summary, '跳过 $_sourceCount 个。');
    expect(again.itemResults, hasLength(3));
    expect(
      again.itemResults.map((item) => item.action).toList(),
      <SourceImportItemAction>[
        SourceImportItemAction.skipped,
        SourceImportItemAction.skipped,
        SourceImportItemAction.skipped,
      ],
    );
    expect(again.itemResults.map((item) => item.sourceKey).toList(), <String>[
      'https://scale.invalid/source/0000',
      'https://scale.invalid/source/0003',
      'https://scale.invalid/source/${_idOf(_sourceCount - 1)}',
    ]);
    // 无变化不写盘：revision 保持 2，仓库仍为 9,467 条。
    expect(reopened.revision, 2);
    expect(await _readHead(sourcesPath), contains('"revision":2'));
    expect(await reopened.getAll(), hasLength(_sourceCount));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
