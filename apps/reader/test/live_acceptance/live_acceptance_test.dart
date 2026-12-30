// 真实联网验收的 flutter test 入口。
//
// 为什么不是纯 `dart run`：本包是 Flutter 包（pubspec 依赖 flutter SDK 与
// flutter_test），仓库里没有独立的 Dart SDK 可用（PATH 上无 `dart`），
// 而 `flutter pub run tool/...` 的启动开销大且不易在 CI 里做断言；
// 用 `flutter test` 才能稳定跑在同一套测试基线上。
//
// 门控：只有设置 LEGADO_LIVE_ACCEPTANCE=1 才会真正联网；否则整条用例跳过，
// 因此默认的 `flutter test` 不会打外部站点。
// 书源：由 LEGADO_ACCEPTANCE_SOURCE 指向的 JSON 文件提供（真实书源不入库）。
//
// 用法：
//   LEGADO_LIVE_ACCEPTANCE=1 LEGADO_ACCEPTANCE_SOURCE=/tmp/icu-source.json \
//     flutter test test/live_acceptance/live_acceptance_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/live_acceptance/run.dart' as harness;

const String kEnvGate = 'LEGADO_LIVE_ACCEPTANCE';
const String kEnvSource = harness.kEnvSource;

void main() {
  final gate = Platform.environment[kEnvGate]?.trim() ?? '';
  final sourcePath = Platform.environment[kEnvSource]?.trim() ?? '';

  test(
    '真实书源端到端验收：explore → exploreBooks → search → bookInfo → toc → content',
    () async {
      final summary = await harness.runAcceptance(
        harness.parseArgs(<String>[
          '--source',
          sourcePath,
          '--max-attempts',
          '10',
          '--timeout-ms',
          '90000',
        ]),
      );

      // 摘要落盘便于事后核对数值（不写仓库，落系统临时目录）。
      final outPath =
          '${Directory.systemTemp.path}${Platform.pathSeparator}'
          'legado_live_acceptance.json';
      await File(
        outPath,
      ).writeAsString('${const JsonEncoder.withIndent('  ').convert(summary)}\n');
      // ignore: avoid_print
      print('JSON 摘要已写入: $outPath');

      final values = summary['values'] as Map<String, Object?>? ?? const {};
      final steps = (summary['steps'] as List<Object?>? ?? const [])
          .cast<Map<String, Object?>>();
      final failures = (summary['failures'] as List<Object?>? ?? const [])
          .cast<String>();

      // 逐项断言，失败时能直接看出是哪条阈值没过。
      expect(
        values['exploreCategories'] ?? 0,
        greaterThanOrEqualTo(harness.kMinCategories),
        reason: 'explore 分类数未达阈值',
      );
      expect(
        values['exploreBooks'] ?? 0,
        greaterThanOrEqualTo(harness.kMinExploreBooks),
        reason: 'exploreBooks 书单条数未达阈值',
      );
      expect(
        values['searchResults'] ?? 0,
        greaterThanOrEqualTo(harness.kMinSearchResults),
        reason: 'search 结果条数未达阈值',
      );
      expect(
        (values['bookInfoName'] as String? ?? '').trim(),
        isNotEmpty,
        reason: 'bookInfo name 为空',
      );
      expect(
        (values['bookInfoCoverUrl'] as String? ?? '').trim(),
        isNotEmpty,
        reason: 'bookInfo coverUrl 为空',
      );
      expect(
        values['tocChapters'] ?? 0,
        greaterThanOrEqualTo(harness.kMinTocChapters),
        reason: 'toc 章节数未达阈值',
      );
      expect(
        values['contentImageBlocks'] ?? 0,
        greaterThan(0),
        reason: 'content 未识别出图片块',
      );
      expect(failures, isEmpty, reason: 'failures 非空：${failures.join(' | ')}');
      expect(steps.every((s) => s['ok'] == true), isTrue, reason: '存在未通过步骤');
    },
    skip: gate == '1' && sourcePath.isNotEmpty
        ? false
        : '未开启门控：需设置 $kEnvGate=1 与 $kEnvSource=<书源 JSON 路径>',
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
