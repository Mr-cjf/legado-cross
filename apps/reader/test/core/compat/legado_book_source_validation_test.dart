/// Legado 书源兼容性夹具的全量静态导入验证。
///
/// 目的：把 `fixtures/legado_book_source_201.json.gz` 解压后的 201 条书源逐项
/// decode 为 [BookSource] 后交给项目现有的 [DefaultBookSourceValidator] 做静态
/// 校验，并记录每项的分类（accepted / acceptedWithWarnings / rejected）与诊断
/// 信息（字段 + 级别 + 原因）；另用内存仓库 [InMemoryBookSourceRepository] 的
/// 真实导入路径 `importJson` 交叉验证批量导入结果。
///
/// 限制（重要）：
/// - 这里只做静态字段/格式/取值校验，不执行任何规则或脚本、不发起任何网络
///   请求、不写入磁盘；
/// - 本测试不断言 201 条书源全部合法或可以运行，只断言「201 条都被处理且没有
///   未捕获异常」，并如实记录当前校验器的分类快照（3 条被拒、85 条带 warning）；
/// - 分类快照与具体索引/字段是当前夹具 + 当前校验器行为的回归基线；若校验器
///   规则有意调整，需要同步更新这里的快照数字。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';

/// 定位 `test/core/compat/fixtures/legado_book_source_201.json.gz`。
///
/// 从当前目录逐层向上查找，兼容从仓库根或 `apps/reader` 运行测试。
File _fixtureFile() {
  const maxUpwardLevels = 12;
  final relative = <String>[
    'apps',
    'reader',
    'test',
    'core',
    'compat',
    'fixtures',
    'legado_book_source_201.json.gz',
  ];
  final readerRelative = <String>[
    'test',
    'core',
    'compat',
    'fixtures',
    'legado_book_source_201.json.gz',
  ];
  var directory = Directory.current.absolute;
  for (var level = 0; level < maxUpwardLevels; level++) {
    for (final segments in <List<String>>[relative, readerRelative]) {
      final candidate = File(
        <String>[directory.path, ...segments].join(Platform.pathSeparator),
      );
      if (candidate.existsSync()) return candidate;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  throw StateError(
    '找不到书源兼容性夹具 legado_book_source_201.json.gz：'
    '已从 ${Directory.current.path} 向上查找 $maxUpwardLevels 层。',
  );
}

/// 读取并解压夹具，返回 201 条原始 JSON 对象。
List<Map<String, dynamic>> _loadRawItems() {
  final bytes = _fixtureFile().readAsBytesSync();
  final decoded = jsonDecode(utf8.decode(gzip.decode(bytes)));
  expect(decoded, isA<List<dynamic>>());
  return (decoded as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList(growable: false);
}

/// 单条书源的静态校验分类。
enum _Verdict {
  /// 无任何 error / warning。
  accepted('accepted'),

  /// 无 error，但存在 warning（不影响 isValid，例如未配置搜索入口）。
  acceptedWithWarnings('accepted(warnings)'),

  /// 存在至少一条 error，导入校验会拒绝该条目。
  rejected('rejected'),

  /// decode 或 validate 过程中抛出未捕获异常（预期为 0）。
  uncaughtError('uncaught-error');

  const _Verdict(this.label);

  final String label;
}

/// 单条书源的静态校验记录：索引、标识、分类与全部诊断信息。
final class _SourceValidationRecord {
  const _SourceValidationRecord({
    required this.index,
    required this.bookSourceUrl,
    required this.bookSourceName,
    required this.verdict,
    required this.diagnostics,
  });

  final int index;
  final String bookSourceUrl;
  final String bookSourceName;
  final _Verdict verdict;
  final List<String> diagnostics;

  String describe() {
    final details = diagnostics.isEmpty ? '' : ' :: ${diagnostics.join(' | ')}';
    return '[$index] ${verdict.label} url="$bookSourceUrl" '
        'name="$bookSourceName"$details';
  }
}

/// 对单条原始书源执行 decode + [DefaultBookSourceValidator.validate] 并分类。
///
/// 任何 decode / validate 异常都会被捕获为 [_Verdict.uncaughtError] 记录，
/// 由测试断言其数量为 0，确保测试本身不会因意外异常中断而漏掉后续条目。
_SourceValidationRecord _classify(
  DefaultBookSourceValidator validator,
  int index,
  Map<String, dynamic> raw,
) {
  String url = '';
  String name = '';
  try {
    final source = BookSourceCodec.decode(raw);
    url = source.bookSourceUrl;
    name = source.bookSourceName;
    final result = validator.validate(source);
    final diagnostics = <String>[
      for (final issue in result.issues)
        '${issue.severity.name}:${issue.field}: ${issue.message}',
    ];
    final verdict = result.errors.isNotEmpty
        ? _Verdict.rejected
        : result.warnings.isNotEmpty
        ? _Verdict.acceptedWithWarnings
        : _Verdict.accepted;
    return _SourceValidationRecord(
      index: index,
      bookSourceUrl: url,
      bookSourceName: name,
      verdict: verdict,
      diagnostics: diagnostics,
    );
  } catch (error) {
    return _SourceValidationRecord(
      index: index,
      bookSourceUrl: url,
      bookSourceName: name,
      verdict: _Verdict.uncaughtError,
      diagnostics: <String>['exception: $error'],
    );
  }
}

String _formatRecords(List<_SourceValidationRecord> records) =>
    records.map((record) => record.describe()).join('\n');

void main() {
  late List<Map<String, dynamic>> rawItems;

  setUpAll(() {
    rawItems = _loadRawItems();
  });

  group('Legado 书源兼容性夹具（全量静态导入验证）', () {
    test('逐项交给 DefaultBookSourceValidator 分类：201 条全部处理且无未捕获异常', () {
      const validator = DefaultBookSourceValidator();
      final records = <_SourceValidationRecord>[
        for (var i = 0; i < rawItems.length; i++)
          _classify(validator, i, rawItems[i]),
      ];
      printOnFailure('逐项静态校验记录：\n${_formatRecords(records)}');

      // 201 条逐项都产生了记录（无遗漏、无重复索引）。
      expect(records.length, 201);
      expect(records.map((record) => record.index).toSet(), <int>{
        for (var i = 0; i < 201; i++) i,
      });

      // 不允许任何未捕获异常。
      final uncaught = records
          .where((record) => record.verdict == _Verdict.uncaughtError)
          .toList(growable: false);
      expect(
        uncaught,
        isEmpty,
        reason: '静态校验不得抛出未捕获异常：\n${_formatRecords(uncaught)}',
      );

      // 分类与诊断级别必须自洽。
      for (final record in records) {
        switch (record.verdict) {
          case _Verdict.accepted:
            expect(record.diagnostics, isEmpty, reason: record.describe());
          case _Verdict.acceptedWithWarnings:
            expect(
              record.diagnostics.every((d) => d.startsWith('warning:')),
              isTrue,
              reason: record.describe(),
            );
          case _Verdict.rejected:
            expect(
              record.diagnostics.any((d) => d.startsWith('error:')),
              isTrue,
              reason: record.describe(),
            );
          case _Verdict.uncaughtError:
            break;
        }
      }

      // 当前静态校验器对夹具的分类快照（回归基线，不代表书源合法或可运行）。
      final counts = <_Verdict, int>{
        for (final verdict in _Verdict.values) verdict: 0,
      };
      for (final record in records) {
        counts[record.verdict] = counts[record.verdict]! + 1;
      }
      expect(counts[_Verdict.accepted], 113);
      expect(counts[_Verdict.acceptedWithWarnings], 85);
      expect(counts[_Verdict.rejected], 3);
      expect(counts[_Verdict.uncaughtError], 0);

      // 被拒的 3 条：夹具原始 bookSourceUrl 不是合法 http/https URL。
      final rejected = records
          .where((record) => record.verdict == _Verdict.rejected)
          .toList(growable: false);
      expect(rejected.map((record) => record.index).toSet(), <int>{5, 34, 93});
      for (final record in rejected) {
        expect(
          record.diagnostics.any((d) => d.startsWith('error:bookSourceUrl:')),
          isTrue,
          reason: record.describe(),
        );
      }

      // 全部 warning 都来自未配置搜索/发现/纯 JS 入口的 searchUrl 提示。
      final warningDiagnostics = <String>[
        for (final record in records)
          for (final diagnostic in record.diagnostics)
            if (diagnostic.startsWith('warning:')) diagnostic,
      ];
      expect(warningDiagnostics.length, 87);
      expect(
        warningDiagnostics.every((d) => d.startsWith('warning:searchUrl:')),
        isTrue,
      );

      // 记录摘要（成功时也可见，便于人工核对分类分布）。
      debugPrint(
        '[legado-compat-201] total=201 accepted=113 '
        'acceptedWithWarnings=85 rejected=3 uncaught=0 '
        'rejectedIndexes={5, 34, 93}',
      );
    });

    test('validateAll / validateBatchJson 与逐项分类一致且无未捕获异常', () {
      const validator = DefaultBookSourceValidator();
      final sources = <BookSource>[
        for (final raw in rawItems) BookSourceCodec.decode(raw),
      ];

      final ValidationResult allResult;
      final ValidationResult batchResult;
      try {
        allResult = validator.validateAll(sources);
        batchResult = validator.validateBatchJson(rawItems);
      } catch (error) {
        fail('批量校验 API 不得抛出未捕获异常：$error');
      }

      // 逐项汇总的 error / warning 数量与批量 API 一致。
      final perItem = <_SourceValidationRecord>[
        for (var i = 0; i < rawItems.length; i++)
          _classify(validator, i, rawItems[i]),
      ];
      final perItemErrors = perItem
          .expand((record) => record.diagnostics)
          .where((d) => d.startsWith('error:'))
          .length;
      final perItemWarnings = perItem
          .expand((record) => record.diagnostics)
          .where((d) => d.startsWith('warning:'))
          .length;
      expect(perItemErrors, 3);
      expect(perItemWarnings, 87);

      expect(allResult.errors.length, perItemErrors);
      expect(allResult.warnings.length, perItemWarnings);
      expect(batchResult.errors.length, perItemErrors);
      expect(batchResult.warnings.length, perItemWarnings);
      expect(allResult.issues.length, perItemErrors + perItemWarnings);
      expect(batchResult.issues.length, perItemErrors + perItemWarnings);

      // 批量 API 的字段路径带 `[索引].` 前缀，且两套批量 API 结果一致。
      expect(
        batchResult.issues.map((issue) => issue.formatted).toList(),
        allResult.issues.map((issue) => issue.formatted).toList(),
      );
      expect(
        allResult.issues.every(
          (issue) => RegExp(r'^\[\d+\]\.').hasMatch(issue.field),
        ),
        isTrue,
      );
    });

    test('内存仓库 importJson 处理全部 201 条，导入结果与静态分类一致', () async {
      final text = utf8.decode(gzip.decode(_fixtureFile().readAsBytesSync()));
      final repository = InMemoryBookSourceRepository();
      final ImportResult result;
      try {
        result = await repository.importJson(text);
      } catch (error) {
        fail('导入校验服务不得抛出未捕获异常：$error');
      }

      // 201 条全部被导入流程处理：成功 + 失败 = 201。
      expect(result.importedCount + result.failureCount, 201);
      expect(result.importedCount, 198);
      expect(result.failureCount, 3);

      // 失败项与逐项静态校验的 rejected 分类完全一致。
      const validator = DefaultBookSourceValidator();
      final rejectedIndexes = <int>{
        for (var i = 0; i < rawItems.length; i++)
          if (_classify(validator, i, rawItems[i]).verdict == _Verdict.rejected)
            i,
      };
      expect(rejectedIndexes, <int>{5, 34, 93});
      expect(
        result.failures.map((failure) => failure.index).toSet(),
        rejectedIndexes,
      );
      expect(result.importedCount, 201 - rejectedIndexes.length);

      // 每条失败项都带 bookSourceUrl 的 error 诊断。
      for (final failure in result.failures) {
        expect(
          failure.issues.any(
            (issue) =>
                issue.field == 'bookSourceUrl' &&
                issue.severity == ValidationSeverity.error,
          ),
          isTrue,
          reason: failure.summary,
        );
      }

      // warning 不影响导入：带 warning 的 85 条与无诊断的 113 条全部导入成功。
      final imported = await repository.getAll();
      expect(imported.length, 198);
    });
  });
}
