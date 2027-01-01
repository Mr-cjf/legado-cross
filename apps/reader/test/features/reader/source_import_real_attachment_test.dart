/// 真实 36MB 附件端到端导入测试。
///
/// 附件（只读）：
/// `/root/.dsh/attachments/v1/files/99/9941e4a12285dc997a2b7a258e6e0785f0c1d043a915e3329d02692cfa21a13c/bookSource.json`
///
/// 离线核对过的真实内容（36,002,139 字节，JSON 数组 9,467 条）：
/// - 1 条 `bookSourceUrl` 与 `bookSourceName` 都为空（index 2128）；
/// - 82 条 `bookSourceUrl` 不是有效的 http/https 地址（如「听雪聚合」「moyue://rapid」）；
/// - 745 条与同批次更早条目「规范化地址 + 去空白名称」相同（多数只差 URL 的
///   `#片段` 或结尾 `/`）；
/// - 按 Legado 全量导入口径，以上都只是校验告警：空库预览 9,467 条全部为新增。
///   判重身份为（导入原文地址去空白, 去空白名称），同址异名与同批重复条目由
///   sourceKey 变体键区分（如 5 条共享规范化地址 `https://xiyou.lfunv.com/`
///   但名称不同的书源、以及只差结尾 `/` 的 121/141 两条同名书源）；
/// - 其中 7 组共 8 条与更早条目「原文地址 + 名称」完全相同，落盘后再次导入
///   按输入顺序逐条配对为已存在。
///
/// 流程：真实附件字节流 → `previewFromFile` 预览（不写盘）→ `confirmPreview`
/// 原子落盘 → 重新 open 仓库读回并抽样比对 → 再次预览/确认的再导入语义。
///
/// 测试打印 `PERF ...` 行报告各阶段耗时与 `ProcessInfo.currentRss`。
/// 附件不存在时跳过。
/// 运行：`flutter test --no-pub test/features/reader/source_import_real_attachment_test.dart`
library;

// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/persistence/persistence.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';

const String _attachmentPath =
    '/root/.dsh/attachments/v1/files/99/'
    '9941e4a12285dc997a2b7a258e6e0785f0c1d043a915e3329d02692cfa21a13c/'
    'bookSource.json';

/// 真实附件规模与离线核对后的预览分布。
const int _expectedSourceCount = 9467;
const int _expectedByteLength = 36002139;
const int _expectedAddCount = _expectedSourceCount;

/// 附件中唯一一条 `bookSourceUrl` 与 `bookSourceName` 均为空串的条目。
const int _emptySourceIndex = 2128;
const String _emptySourceKey =
    'legado-local-variant:'
    'iCog5jeeuDrsuRb0uep5webAig2A9q0dyalCF1gkYAE';

/// 原文只差结尾 `/` 的同名样本：index 121（`https://www.blzw.cc`）占用主键，
/// index 141（`https://www.blzw.cc/`）按原始地址判重为独立新增并分配变体键。
const int _duplicateFirstIndex = 121;
const int _duplicateLaterIndex = 141;
const String _duplicateCanonicalUrl = 'https://www.blzw.cc/';
const String _duplicateLaterKey =
    'legado-local-variant:'
    'aHR0cHM6Ly93d3cuYmx6dy5jYy8'
    ':5Ly05L6j5Lit5paH572R';

/// 同址异名的 5 条书源共享规范化地址 `https://xiyou.lfunv.com/`：
/// index 3060（西柚耽美）占用主键，其余顺位分配变体键；
/// 被抽样校验的 index 4733（柚费耽美3）应使用「主键地址 + 变体键」。
const String _sharedCanonicalUrl = 'https://xiyou.lfunv.com/';
const String _sharedSampleVariantKey =
    'legado-local-variant:'
    'aHR0cHM6Ly94aXlvdS5sZnVudi5jb20v'
    ':5p-a6LS56IC9576OMw';
const String _sharedBrotherVariantKey =
    'legado-local-variant:'
    'aHR0cHM6Ly94aXlvdS5sZnVudi5jb20v'
    ':5p-a6LS56IC9576ONQ';
const int _sharedFirstIndex = 3060; // 西柚耽美（主键）
const int _sharedSecondIndex = 4103; // 柚费耽美5（第一个变体键）
const int _sharedSampleIndex = 4733; // 柚费耽美3（抽样）
const String _sharedFirstEntryName = '西柚耽美';
const String _sharedSecondEntryName = '柚费耽美5';
const String _sharedSampleEntryName = '柚费耽美3';

/// 与原始附件字段逐一核对过的抽样条目。
typedef _Sample = ({
  int index,
  String canonicalUrl,
  String sourceKey,
  String name,
  String? group,
  int type,
  int lastUpdateTime,
  int customOrder,
});

const List<_Sample> _samples = <_Sample>[
  (
    index: 0,
    canonicalUrl: 'https://www.wnacg.com/',
    sourceKey: 'https://www.wnacg.com/',
    name: '🌐绅士漫画◎辞晨◎',
    group: '18漫画',
    type: 2,
    lastUpdateTime: 1798326481795,
    customOrder: -99856,
  ),
  (
    index: 1,
    canonicalUrl: 'https://www.tuku.cc/',
    sourceKey: 'https://www.tuku.cc/',
    name: '图库漫画',
    group: '漫画',
    type: 2,
    lastUpdateTime: 1780321285166,
    customOrder: -99823,
  ),
  (
    index: 28,
    canonicalUrl: 'https://jable02.net/',
    sourceKey: 'https://jable02.net/',
    name: 'Jable🔞',
    group: '视频,R18',
    type: 4,
    lastUpdateTime: 1795501680272,
    customOrder: 0,
  ),
  (
    index: 63,
    canonicalUrl: 'https://www.527txt.com/',
    sourceKey: 'https://www.527txt.com/',
    name: '爱去小说（导入）',
    group: '小说书源',
    type: 3,
    lastUpdateTime: 1721025470121,
    customOrder: 19,
  ),
  (
    index: 375,
    canonicalUrl: 'https://music.liuzhijin.cn-kuwo/',
    sourceKey: 'https://music.liuzhijin.cn-kuwo/',
    name: '📻 酷我音乐',
    group: '小说书源',
    type: 1,
    lastUpdateTime: 1683032141738,
    customOrder: 304,
  ),
  (
    index: 4733,
    canonicalUrl: 'https://xiyou.lfunv.com/',
    sourceKey: _sharedSampleVariantKey,
    name: '柚费耽美3',
    group: '小说书源',
    type: 0,
    lastUpdateTime: 1700202776057,
    customOrder: 4785,
  ),
  (
    index: 9466,
    canonicalUrl: 'https://www.texasreadyblog.net/',
    sourceKey: 'https://www.texasreadyblog.net/',
    name: '🚭 800小说',
    group: '小说书源',
    type: 0,
    lastUpdateTime: 1724552925725,
    customOrder: 14017,
  ),
];

String _mib(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

int _rssMiB() => ProcessInfo.currentRss ~/ (1024 * 1024);

void _perf(String label, Stopwatch watch, {int? rssBefore}) {
  final rss = _rssMiB();
  final delta = rssBefore == null ? '' : '（RSS 变化 ${rss - rssBefore} MiB）';
  print('PERF $label: ${watch.elapsedMilliseconds} ms，RSS=$rss MiB$delta');
}

/// 真实附件作为系统选择器返回的文件：按字节流读取，不复制文件。
final class _AttachmentPlatformFile extends PlatformFile {
  _AttachmentPlatformFile(this.file);

  final File file;

  @override
  String get name => 'bookSource.json';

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

/// 校验一条抽样书源（预览产物或重新 open 读回的对象）与原始附件一致。
void _expectSample(BookSource actual, _Sample sample, String stage) {
  final reason = '$stage index=${sample.index}';
  expect(actual.bookSourceUrl, sample.canonicalUrl, reason: '$reason url');
  expect(actual.sourceKey, sample.sourceKey, reason: '$reason sourceKey');
  expect(actual.bookSourceName, sample.name, reason: '$reason name');
  expect(actual.bookSourceGroup, sample.group, reason: '$reason group');
  expect(actual.bookSourceType, sample.type, reason: '$reason type');
  expect(actual.lastUpdateTime, sample.lastUpdateTime, reason: '$reason mtime');
  expect(actual.customOrder, sample.customOrder, reason: '$reason customOrder');
  expect(actual.enabled, isTrue, reason: '$reason enabled');
  expect(actual.enabledExplore, isTrue, reason: '$reason enabledExplore');
}

/// 构造旧版本导入后的旧样式库：无 `rawBookSourceUrl`、`bookSourceUrl` 为
/// 规范化形式，按（规范化地址, 去空白名称）去重，并跳过旧版校验拒绝的条目
/// （`bookSourceUrl` 不是有效 http/https 或名称为空）。
({List<BookSource> sources, Set<String> keys}) _buildLegacyStyleSources(
  List<Object?> rawItems,
) {
  final sources = <BookSource>[];
  final keys = <String>{};
  final seenPairs = <String>{};
  final occupiedKeys = <String>{};
  for (final raw in rawItems) {
    if (raw is! Map) continue;
    final json = Map<String, dynamic>.from(raw);
    final rawUrl = json['bookSourceUrl'];
    final rawName = json['bookSourceName'];
    if (rawUrl is! String || rawName is! String) continue;
    final name = rawName.trim();
    final trimmedUrl = rawUrl.trim();
    if (name.isEmpty || trimmedUrl.isEmpty) continue;
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      continue;
    }
    final canonical = canonicalSourceUrl(rawUrl);
    if (!seenPairs.add('$canonical\u0000$name')) continue;
    final source = BookSource.fromJson(<String, dynamic>{
      ...json,
      'bookSourceUrl': canonical,
    });
    final key = BookSource.allocateSourceKeyInto(
      canonical,
      name,
      occupiedKeys,
    );
    sources.add(source.copyWith(sourceKey: key));
    keys.add(key);
  }
  return (sources: sources, keys: keys);
}

void main() {
  final attachment = File(_attachmentPath);
  final skipReason = attachment.existsSync()
      ? null
      : '真实附件不存在：$_attachmentPath';

  test(
    '真实 36MB bookSource.json：预览 → confirmPreview → 重新 open 读回 → 再导入',
    () async {
      final totalWatch = Stopwatch()..start();
      print('PERF 起点 RSS=${_rssMiB()} MiB');

      expect(attachment.existsSync(), isTrue);
      expect(await attachment.length(), _expectedByteLength);

      final tempDir = await Directory.systemTemp.createTemp(
        'legado_real_attachment_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final sourcesPath =
          '${tempDir.path}${Platform.pathSeparator}sources.v1.json';

      final openWatch = Stopwatch()..start();
      final repository = await FileBookSourceRepository.open(
        AtomicJsonStore(sourcesPath),
      );
      openWatch.stop();
      _perf('空库 open 仓库', openWatch);
      final services = createDefaultAppServices(repository: repository);
      addTearDown(services.close);

      final service = SourceImportService(
        services,
        pickFile: () async => _AttachmentPlatformFile(attachment),
      );

      // 阶段 a：真实文件字节流 → 预览（不写盘）。
      final rssBeforePreview = _rssMiB();
      final previewWatch = Stopwatch()..start();
      final preview = await service.previewFromFile();
      previewWatch.stop();
      _perf(
        'previewFromFile（36MB 真实文件）',
        previewWatch,
        rssBefore: rssBeforePreview,
      );
      expect(preview, isNotNull);
      final items = preview!.items;
      expect(items, hasLength(_expectedSourceCount));
      expect(items.first.index, 0);
      expect(items.last.index, _expectedSourceCount - 1);
      for (var i = 0; i < items.length; i++) {
        if (items[i].index != i) {
          fail('预览条目序号错位：第 $i 项 index=${items[i].index}');
        }
      }

      final counts = <SourceImportPreviewStatus, int>{
        for (final status in SourceImportPreviewStatus.values) status: 0,
      };
      for (final item in items) {
        counts[item.status] = counts[item.status]! + 1;
      }
      print(
        'PERF 预览状态分布: '
        'add=${counts[SourceImportPreviewStatus.add]} '
        'update=${counts[SourceImportPreviewStatus.update]} '
        'existing=${counts[SourceImportPreviewStatus.existing]} '
        'invalid=${counts[SourceImportPreviewStatus.invalid]}',
      );
      expect(preview.addCount, _expectedAddCount);
      expect(preview.updateCount, 0);
      expect(preview.existingCount, 0);
      expect(preview.conflictCount, 0);
      expect(preview.invalidCount, 0);
      expect(preview.selectableCount, _expectedAddCount);
      expect(preview.defaultSelectedItems, hasLength(_expectedAddCount));
      expect(preview.failures, isEmpty);
      expect(preview.hasExisting, isFalse);
      expect(await repository.getAll(), isEmpty, reason: '预览不得写盘');

      // 全量不变量：全部条目均为新增、可勾选且默认勾选，键唯一并保留导入原文。
      final addKeys = <String>{};
      var addWithIssues = 0;
      var variantKeyCount = 0;
      var rawMissing = 0;
      for (final item in items) {
        switch (item.status) {
          case SourceImportPreviewStatus.add:
            if (item.source == null || item.sourceKey == null) {
              fail('新增项缺少 source：index=${item.index}');
            }
            if (item.issues.isNotEmpty) addWithIssues++;
            if (!item.isSelectable || !item.defaultSelected) {
              fail('新增项应可勾选且默认勾选：index=${item.index}');
            }
            if (item.source!.rawBookSourceUrl == null) rawMissing++;
            if (item.sourceKey != item.source!.bookSourceUrl) {
              variantKeyCount++;
            }
            addKeys.add(item.sourceKey!);
          case SourceImportPreviewStatus.invalid:
            fail('空库预览不应出现无效项：index=${item.index}');
          case SourceImportPreviewStatus.update:
          case SourceImportPreviewStatus.existing:
            fail('空库预览不应出现 ${item.status}：index=${item.index}');
        }
      }
      expect(addWithIssues, 0, reason: '新增项不应带校验问题');
      expect(rawMissing, 0, reason: '新增项应保留导入原文用于再次判重');
      expect(
        addKeys,
        hasLength(_expectedAddCount),
        reason: '新增项 sourceKey 应唯一',
      );
      // 同址异名与同批重复条目共享规范地址，各自分配不同的变体键。
      print('PERF 变体键条目数: $variantKeyCount');
      expect(variantKeyCount, greaterThan(0), reason: '同址条目应使用变体键');

      // 空 url/name 那一项：按 Legado 全量口径仍为新增，使用摘要生成的本地键。
      final emptyItem = items[_emptySourceIndex];
      expect(emptyItem.status, SourceImportPreviewStatus.add);
      expect(emptyItem.source, isNotNull);
      expect(emptyItem.isSelectable, isTrue);
      expect(emptyItem.defaultSelected, isTrue);
      expect(emptyItem.sourceKey, _emptySourceKey);
      expect(emptyItem.rawUrl, '');
      expect(emptyItem.source!.bookSourceUrl, '');
      expect(emptyItem.source!.rawBookSourceUrl, '');
      expect(emptyItem.source!.bookSourceName, '');
      expect(emptyItem.issues, isEmpty);
      expect(
        preview.defaultSelectedItems.map((i) => i.index),
        contains(_emptySourceIndex),
      );

      // 原文只差结尾 `/` 的同名条目（121/141）：按原始地址判重均为新增，
      // 后到条目分配变体键并保留各自原文。
      final duplicateFirst = items[_duplicateFirstIndex];
      expect(duplicateFirst.status, SourceImportPreviewStatus.add);
      expect(duplicateFirst.source!.sourceKey, _duplicateCanonicalUrl);
      expect(duplicateFirst.source!.bookSourceName, '伴侣中文网');
      expect(duplicateFirst.source!.rawBookSourceUrl, 'https://www.blzw.cc');
      final duplicateLater = items[_duplicateLaterIndex];
      expect(duplicateLater.status, SourceImportPreviewStatus.add);
      expect(duplicateLater.isSelectable, isTrue);
      expect(duplicateLater.defaultSelected, isTrue);
      expect(duplicateLater.sourceKey, _duplicateLaterKey);
      expect(duplicateLater.source!.bookSourceUrl, _duplicateCanonicalUrl);
      expect(duplicateLater.source!.rawBookSourceUrl, 'https://www.blzw.cc/');
      expect(duplicateLater.issues, isEmpty);

      // 同址异名：主键由首个条目占用，后续条目使用变体键。
      expect(items[_sharedFirstIndex].status, SourceImportPreviewStatus.add);
      expect(items[_sharedFirstIndex].source!.sourceKey, _sharedCanonicalUrl);
      expect(
        items[_sharedFirstIndex].source!.bookSourceName,
        _sharedFirstEntryName,
      );
      expect(items[_sharedSecondIndex].status, SourceImportPreviewStatus.add);
      expect(
        items[_sharedSecondIndex].source!.sourceKey,
        _sharedBrotherVariantKey,
      );
      expect(
        items[_sharedSecondIndex].source!.bookSourceName,
        _sharedSecondEntryName,
      );
      expect(items[_sharedSampleIndex].status, SourceImportPreviewStatus.add);
      expect(
        items[_sharedSampleIndex].source!.sourceKey,
        _sharedSampleVariantKey,
      );
      expect(
        items[_sharedSampleIndex].source!.bookSourceName,
        _sharedSampleEntryName,
      );

      // 与原始附件字段核对的抽样（预览产物）。
      for (final sample in _samples) {
        final item = items[sample.index];
        expect(
          item.status,
          SourceImportPreviewStatus.add,
          reason: 'index=${sample.index}',
        );
        final source = item.source!;
        expect(item.sourceKey, sample.sourceKey);
        _expectSample(source, sample, '预览');
      }
      // 大字段抽样：长探索规则与多行搜索脚本完整保留。
      final first = items[0].source!;
      expect(
        first.searchUrl,
        '{{getUrl()}}q/index.php?q={{key}}&m=&f=_all&syn=yes&s=create_time_DESC<,&p={{page}}>',
      );
      expect(
        first.bookSourceComment,
        '//2025.3.3 by.◎辞晨◎\n//防倒卖，请在登录UI界面输入作者名：\n辞晨',
      );
      expect(items[1].source!.exploreUrl?.length, 26912);

      // 阶段 b：confirmPreview 一次性原子落盘（勾选全部可选项）。
      final selectableItems = preview.selectableItems;
      final selectedIndexes = selectableItems
          .map((item) => item.index)
          .toList(growable: false);
      expect(selectedIndexes, hasLength(_expectedAddCount));
      final rssBeforeConfirm = _rssMiB();
      final confirmWatch = Stopwatch()..start();
      final outcome = await service.confirmPreview(
        preview,
        selectedIndexes: selectedIndexes,
      );
      confirmWatch.stop();
      _perf(
        'confirmPreview（${selectableItems.length} 条）',
        confirmWatch,
        rssBefore: rssBeforeConfirm,
      );
      expect(outcome.importedCount, _expectedAddCount);
      expect(outcome.addedCount, _expectedAddCount);
      expect(outcome.updatedCount, 0);
      expect(outcome.skippedCount, 0);
      expect(outcome.failedCount, 0);
      expect(outcome.totalCount, _expectedSourceCount);
      expect(outcome.hasFailures, isFalse);
      expect(outcome.summary, '成功导入 9467 个书源。');
      expect(outcome.messages, isEmpty);
      expect(repository.revision, 1);
      expect(File(sourcesPath).existsSync(), isTrue);

      // 阶段 c：重新 open 读回并抽样比对。
      final reopenWatch = Stopwatch()..start();
      final reopened = await FileBookSourceRepository.open(
        AtomicJsonStore(sourcesPath),
      );
      reopenWatch.stop();
      _perf('重新 open 仓库（落盘 envelope）', reopenWatch);
      expect(reopened.revision, 1);
      expect(reopened.recoveredFromBackup, isFalse);

      final getAllWatch = Stopwatch()..start();
      final all = await reopened.getAll();
      getAllWatch.stop();
      _perf(
        'getAll()（${all.length} 条）',
        getAllWatch,
        rssBefore: rssBeforeConfirm,
      );
      expect(all, hasLength(_expectedAddCount));
      final byKey = <String, BookSource>{
        for (final source in all) source.sourceKey: source,
      };
      expect(byKey, hasLength(_expectedAddCount));

      for (final sample in _samples) {
        final expected = items[sample.index].source!;
        final actual = byKey[sample.sourceKey];
        expect(actual, isNotNull, reason: 'index=${sample.index} 读回缺失');
        _expectSample(actual!, sample, '读回');
        expect(actual.bookSourceUrl, expected.bookSourceUrl);
        expect(actual.bookSourceName, expected.bookSourceName);
        expect(actual.searchUrl, expected.searchUrl);
        expect(actual.exploreUrl, expected.exploreUrl);
        expect(actual.header, expected.header);
        expect(actual.bookSourceComment, expected.bookSourceComment);
        expect(actual.ruleSearch.bookList, expected.ruleSearch.bookList);
        expect(actual.ruleSearch.bookUrl, expected.ruleSearch.bookUrl);
        expect(actual.ruleSearch.name, expected.ruleSearch.name);
      }
      // 原文只差结尾 `/` 的两条同名书源都已入库：键不同、原文各自保留。
      expect(byKey[_duplicateCanonicalUrl], isNotNull);
      expect(byKey[_duplicateLaterKey], isNotNull);
      expect(
        all.where((source) => source.bookSourceName == '伴侣中文网'),
        hasLength(2),
      );
      expect(
        byKey[_duplicateCanonicalUrl]!.rawBookSourceUrl,
        'https://www.blzw.cc',
      );
      expect(
        byKey[_duplicateLaterKey]!.rawBookSourceUrl,
        'https://www.blzw.cc/',
      );
      // 空 url/name 条目也已落盘，读回后仍使用摘要生成的本地键。
      expect(byKey[_emptySourceKey], isNotNull);
      expect(byKey[_emptySourceKey]!.bookSourceUrl, '');
      expect(byKey[_emptySourceKey]!.rawBookSourceUrl, '');
      expect(
        all.where((source) => source.bookSourceUrl == _sharedCanonicalUrl),
        hasLength(5),
        reason: '同址异名的 5 条书源应全部保留',
      );

      // 阶段 d：再次预览同一文件 → 全部 9,467 条「已存在」（含同原文同名重复条目）。
      final secondServices = createDefaultAppServices(repository: reopened);
      addTearDown(secondServices.close);
      final secondService = SourceImportService(
        secondServices,
        pickFile: () async => _AttachmentPlatformFile(attachment),
      );
      final secondPreviewWatch = Stopwatch()..start();
      final secondPreview = await secondService.previewFromFile();
      secondPreviewWatch.stop();
      _perf(
        '再次 previewFromFile（已存在 ${selectableItems.length} 条）',
        secondPreviewWatch,
      );
      expect(secondPreview, isNotNull);
      expect(secondPreview!.items, hasLength(_expectedSourceCount));
      expect(secondPreview.addCount, 0);
      expect(secondPreview.updateCount, 0);
      expect(secondPreview.existingCount, _expectedSourceCount);
      expect(secondPreview.conflictCount, 0);
      expect(secondPreview.invalidCount, 0);
      expect(secondPreview.selectableCount, _expectedSourceCount);
      expect(secondPreview.defaultSelectedItems, isEmpty);
      expect(secondPreview.failures, isEmpty);
      expect(
        secondPreview.items[_emptySourceIndex].status,
        SourceImportPreviewStatus.existing,
      );
      expect(
        secondPreview.items[_emptySourceIndex].existing!.sourceKey,
        _emptySourceKey,
      );
      expect(
        secondPreview.items[_duplicateFirstIndex].status,
        SourceImportPreviewStatus.existing,
      );
      expect(
        secondPreview.items[_duplicateFirstIndex].existing!.sourceKey,
        _duplicateCanonicalUrl,
      );
      expect(
        secondPreview.items[_duplicateLaterIndex].status,
        SourceImportPreviewStatus.existing,
      );
      expect(
        secondPreview.items[_duplicateLaterIndex].existing!.sourceKey,
        _duplicateLaterKey,
      );
      for (final sample in _samples) {
        final item = secondPreview.items[sample.index];
        expect(
          item.status,
          SourceImportPreviewStatus.existing,
          reason: 'index=${sample.index}',
        );
        expect(item.sourceKey, sample.sourceKey);
        expect(item.existing!.lastUpdateTime, sample.lastUpdateTime);
        expect(item.defaultSelected, isFalse);
      }

      // 命令式确认已存在条目：内容无变化，实际写入为 0（全部 skipped）。
      final againWatch = Stopwatch()..start();
      final again = await secondService.confirmPreview(
        secondPreview,
        selectedIndexes: <int>[
          _samples.first.index,
          _duplicateFirstIndex,
          _sharedSampleIndex,
          _samples.last.index,
        ],
      );
      againWatch.stop();
      _perf('再次确认 4 条已存在书源', againWatch);
      expect(again.importedCount, 0);
      expect(again.addedCount, 0);
      expect(again.updatedCount, 0);
      expect(again.skippedCount, _expectedSourceCount);
      expect(again.failedCount, 0);
      expect(again.totalCount, _expectedSourceCount);
      expect(again.summary, '跳过 9467 个。');
      expect(again.messages, isEmpty);
      expect(
        again.itemResults.map((item) => item.action).toList(),
        List<SourceImportItemAction>.filled(4, SourceImportItemAction.skipped),
      );
      expect(again.itemResults.map((item) => item.sourceKey).toList(), <String>[
        'https://www.wnacg.com/',
        _duplicateCanonicalUrl,
        _sharedSampleVariantKey,
        'https://www.texasreadyblog.net/',
      ]);
      // 无变化不写盘：revision 保持 1，仓库仍为 9,467 条。
      expect(reopened.revision, 1);
      expect(await reopened.getAll(), hasLength(_expectedSourceCount));

      totalWatch.stop();
      print('PERF 全流程总耗时: ${totalWatch.elapsedMilliseconds} ms');
      print(
        'PERF 结束 RSS=${_rssMiB()} MiB'
        '（currentRss=${_mib(ProcessInfo.currentRss)} MiB）',
      );
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    '升级场景：旧样式库（无 rawBookSourceUrl）再次导入同一文件不重复',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'legado_real_attachment_legacy_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final sourcesPath =
          '${tempDir.path}${Platform.pathSeparator}sources.v1.json';
      final repository = await FileBookSourceRepository.open(
        AtomicJsonStore(sourcesPath),
      );
      final services = createDefaultAppServices(repository: repository);
      addTearDown(services.close);

      // 旧版本导入后的旧样式库：bookSourceUrl 规范化、无 rawBookSourceUrl。
      final parseWatch = Stopwatch()..start();
      final rawItems = BookSourceCodec.decodeRawList(
        await attachment.readAsString(),
      );
      final legacy = _buildLegacyStyleSources(rawItems);
      rawItems.clear();
      parseWatch.stop();
      print(
        'PERF 构造旧样式库: ${parseWatch.elapsedMilliseconds} ms，'
        '条数=${legacy.sources.length}',
      );
      expect(legacy.sources.length, lessThan(_expectedSourceCount));
      expect(
        legacy.sources.every((source) => source.rawBookSourceUrl == null),
        isTrue,
        reason: '旧样式库记录不应携带导入原文',
      );
      final legacyKeys = legacy.keys;

      final seedWatch = Stopwatch()..start();
      await repository.commitBatch(upserts: legacy.sources);
      seedWatch.stop();
      _perf('写入旧样式库（${legacy.sources.length} 条）', seedWatch);
      legacy.sources.clear();
      expect((await repository.getAll()).length, legacyKeys.length);

      // 新代码预览同一真实附件：每条旧记录被恰好一条 incoming 认领
      // （existing/update），其余条目（同 canonical+name 变体与旧版校验拒绝
      // 的条目）按 add 新增，不产生重复。
      final service = SourceImportService(
        services,
        pickFile: () async => _AttachmentPlatformFile(attachment),
      );
      final preview = await service.previewFromFile();
      expect(preview, isNotNull);
      expect(preview!.items, hasLength(_expectedSourceCount));
      expect(preview.invalidCount, 0);
      final expectedAdd = _expectedSourceCount - legacyKeys.length;
      print(
        'PERF 升级预览: add=${preview.addCount} '
        'update=${preview.updateCount} existing=${preview.existingCount} '
        'invalid=${preview.invalidCount} 旧库=${legacyKeys.length}',
      );
      expect(preview.addCount, expectedAdd);
      expect(preview.updateCount + preview.existingCount, legacyKeys.length);

      final claimedKeys = <String>{};
      for (final item in preview.items) {
        if (item.status == SourceImportPreviewStatus.add) {
          expect(item.existing, isNull, reason: 'index=${item.index}');
          continue;
        }
        if (item.status == SourceImportPreviewStatus.invalid) continue;
        final existing = item.existing;
        expect(existing, isNotNull, reason: 'index=${item.index}');
        expect(
          existing!.rawBookSourceUrl,
          isNull,
          reason: 'index=${item.index} 应认领无原文旧记录',
        );
        expect(
          item.sourceKey,
          existing.sourceKey,
          reason: 'index=${item.index} 应沿用旧记录键',
        );
        expect(
          claimedKeys.add(existing.sourceKey),
          isTrue,
          reason: '旧记录被重复认领：${existing.sourceKey}',
        );
      }
      expect(claimedKeys, legacyKeys);

      // 样本：旧库中保留的抽样条目全部认领为已存在（时间不较新），键一致。
      for (final sample in _samples) {
        final item = preview.items[sample.index];
        expect(
          item.status,
          SourceImportPreviewStatus.existing,
          reason: 'index=${sample.index}',
        );
        expect(item.sourceKey, sample.sourceKey);
        expect(item.existing!.sourceKey, sample.sourceKey);
      }
      // 同址异名的 5 条旧记录各自按原键认领。
      expect(
        preview.items[_sharedFirstIndex].existing!.sourceKey,
        _sharedCanonicalUrl,
      );
      expect(
        preview.items[_sharedSecondIndex].existing!.sourceKey,
        _sharedBrotherVariantKey,
      );
      expect(
        preview.items[_sharedSampleIndex].existing!.sourceKey,
        _sharedSampleVariantKey,
      );
      // 同 canonical+name 的后续变体（index 141）认领不到旧记录，按变体键新增。
      expect(
        preview.items[_duplicateFirstIndex].status,
        SourceImportPreviewStatus.existing,
      );
      expect(
        preview.items[_duplicateFirstIndex].existing!.sourceKey,
        _duplicateCanonicalUrl,
      );
      expect(
        preview.items[_duplicateLaterIndex].status,
        SourceImportPreviewStatus.add,
      );
      expect(preview.items[_duplicateLaterIndex].existing, isNull);
      expect(preview.items[_duplicateLaterIndex].sourceKey, _duplicateLaterKey);
      // 旧版校验拒绝的空 url/name 与非法 URL 条目：新代码按 add 新增。
      expect(
        preview.items[_emptySourceIndex].status,
        SourceImportPreviewStatus.add,
      );
      expect(preview.items[_emptySourceIndex].sourceKey, _emptySourceKey);
      expect(preview.items[40].status, SourceImportPreviewStatus.add);
      expect(preview.items[40].existing, isNull);

      // 确认全部可选项：旧记录被更新（补写导入原文）而不新增，其余按 add 落盘。
      final confirmWatch = Stopwatch()..start();
      final outcome = await service.confirmPreview(
        preview,
        selectedIndexes: preview.selectableItems.map((item) => item.index),
      );
      confirmWatch.stop();
      _perf('升级确认（${preview.selectableCount} 条）', confirmWatch);
      expect(outcome.failedCount, 0);
      expect(outcome.addedCount, expectedAdd);
      expect(outcome.updatedCount, legacyKeys.length);
      expect(outcome.skippedCount, 0);
      expect(outcome.importedCount, _expectedSourceCount);
      expect(outcome.totalCount, _expectedSourceCount);

      final all = await repository.getAll();
      expect(all, hasLength(_expectedSourceCount));
      final byKey = <String, BookSource>{
        for (final source in all) source.sourceKey: source,
      };
      expect(byKey, hasLength(_expectedSourceCount));
      for (final key in legacyKeys) {
        expect(byKey[key], isNotNull, reason: '旧记录键丢失：$key');
        expect(
          byKey[key]!.rawBookSourceUrl,
          isNotNull,
          reason: '旧记录更新后应补写导入原文：$key',
        );
      }
      // 原文只差结尾 `/` 的两条同名书源：旧记录 121 保留原键与原原文，141 为变体新增。
      expect(
        byKey[_duplicateCanonicalUrl]!.rawBookSourceUrl,
        'https://www.blzw.cc',
      );
      expect(
        byKey[_duplicateLaterKey]!.rawBookSourceUrl,
        'https://www.blzw.cc/',
      );

      // 落盘后再次导入同一文件：全部 9,467 条均为已存在，不再新增。
      final again = await service.previewFromFile();
      expect(again, isNotNull);
      expect(again!.addCount, 0);
      expect(again.existingCount, _expectedSourceCount);
      expect(again.invalidCount, 0);
      expect(await repository.getAll(), hasLength(_expectedSourceCount));
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
