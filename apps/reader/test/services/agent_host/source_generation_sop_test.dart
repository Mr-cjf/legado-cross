import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/source_generation_sop.dart';

void main() {
  late Directory temp;
  late String dshHome;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('source-gen-sop-test-');
    dshHome = '${temp.path}/dsh-home';
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  String forwardSlashes(String path) => path.replaceAll('\\', '/');

  group('sourceGenerationSop 文本', () {
    test('首行是管理标记，UTF-8 大小在 8–12KB 合理区间，覆盖关键约束', () {
      final bytes = utf8.encode(sourceGenerationSop);
      expect(bytes.length, greaterThanOrEqualTo(8 * 1024));
      expect(bytes.length, lessThanOrEqualTo(12 * 1024));
      expect(
        sourceGenerationSop.split('\n').first,
        sourceGenerationSopManagedMarker,
      );
      expect(
        sourceGenerationSop.startsWith(sourceGenerationSopManagedMarker),
        isTrue,
      );
      expect(isManagedSourceGenerationSop(sourceGenerationSop), isTrue);
      expect(isManagedSourceGenerationSop('# 用户文件\n'), isFalse);

      for (final needle in <String>[
        'fetch_page',
        'analyze_html',
        'save_source',
        'debug_source',
        'browser_open',
        'browser_snapshot',
        'browser_eval_js',
        'list_pending_browser_requests',
        'claim_browser_request',
        'Agent 接入',
        'delete_sources',
        'eval_js',
        'E_FETCH',
        'E_INVALID_URL',
        'E_INVALID_ARGUMENT',
        'E_SSRF_BLOCKED',
        'E_REDIRECT_LIMIT',
        'E_CHALLENGE_REQUIRED',
        'baseUrl',
        'verified',
        'stages',
        'logs',
        '候选验证未通过',
        '同一阶段最多修复 2 次',
        '同一错误签名连续出现 2 次',
        '不可信数据',
        '没有只读沙箱',
        'document.cookie',
        'localStorage',
        'sessionStorage',
        'XMLHttpRequest',
        'WebSocket',
        'sendBeacon',
        'window.open',
        'location=',
        '403/429',
        'Cloudflare',
      ]) {
        expect(sourceGenerationSop, contains(needle), reason: needle);
      }
      // 不得提及实际不存在的错误码：analyze_html 无 errorCode；debug_source
      // 返回 verified/stages/logs 与失败文本，不定义 E_VERIFY_* 等专属错误码；
      // fetch_page 的 E_FETCH 也不描述「非 http(s)、响应过大」。
      for (final bogus in <String>[
        'E_JS_REQUIRED',
        'E_PARSE_EMPTY',
        'E_VERIFY_SEARCH',
        'E_VERIFY_BOOKINFO',
        'E_VERIFY_TOC',
        'E_VERIFY_CONTENT',
        'E_DRAFT_STALE',
        'E_RETRY_EXCEEDED',
        '响应过大',
      ]) {
        expect(sourceGenerationSop, isNot(contains(bogus)), reason: bogus);
      }
    });
  });

  group('writeSourceGenerationSop', () {
    test('目录不存在时递归创建并写入受管 SOP', () async {
      expect(Directory(dshHome).existsSync(), isFalse);

      final result = await writeSourceGenerationSop(dshHome: dshHome);

      expect(result.status, SourceGenerationSopWriteStatus.written);
      expect(result.succeeded, isTrue);
      expect(result.error, isNull);
      expect(result.backupPath, isNull);
      final target = File('$dshHome/$sourceGenerationSopFileName');
      expect(result.targetPath, forwardSlashes(target.path));
      expect(target.existsSync(), isTrue);
      final content = target.readAsStringSync();
      expect(content, sourceGenerationSop);
      expect(content.split('\n').first, sourceGenerationSopManagedMarker);
      expect(
        File('$dshHome/$sourceGenerationSopBackupFileName').existsSync(),
        isFalse,
      );
      // 原子写不残留临时文件。
      final leftovers = temp
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('内容相同 → 幂等跳过（unchanged），不产生备份', () async {
      final first = await writeSourceGenerationSop(dshHome: dshHome);
      expect(first.status, SourceGenerationSopWriteStatus.written);

      final second = await writeSourceGenerationSop(dshHome: dshHome);

      expect(second.status, SourceGenerationSopWriteStatus.unchanged);
      expect(second.succeeded, isTrue);
      expect(second.backupPath, isNull);
      expect(second.error, isNull);
      final target = File('$dshHome/$sourceGenerationSopFileName');
      expect(target.readAsStringSync(), sourceGenerationSop);
      expect(
        File('$dshHome/$sourceGenerationSopBackupFileName').existsSync(),
        isFalse,
      );
    });

    test('已存在无标记用户文件 → 先备份 AGENTS.md.bak，再覆盖为目标 SOP', () async {
      Directory(dshHome).createSync(recursive: true);
      const userContent = '# 我的自定义 AGENTS\n\n用户自己的说明。\n';
      final target = File('$dshHome/$sourceGenerationSopFileName');
      target.writeAsStringSync(userContent);

      final result = await writeSourceGenerationSop(dshHome: dshHome);

      expect(result.status, SourceGenerationSopWriteStatus.written);
      final backup = File('$dshHome/$sourceGenerationSopBackupFileName');
      expect(result.backupPath, forwardSlashes(backup.path));
      expect(backup.existsSync(), isTrue);
      expect(backup.readAsStringSync(), userContent);
      final content = target.readAsStringSync();
      expect(content, sourceGenerationSop);
      expect(content.split('\n').first, sourceGenerationSopManagedMarker);
    });

    test('已存在旧版受管文件 → 直接覆盖，不产生/不修改 .bak', () async {
      Directory(dshHome).createSync(recursive: true);
      final target = File('$dshHome/$sourceGenerationSopFileName');
      target.writeAsStringSync(
        '$sourceGenerationSopManagedMarker\n# 旧版本 SOP 内容\n',
      );
      final backup = File('$dshHome/$sourceGenerationSopBackupFileName');
      backup.writeAsStringSync('已有备份内容');

      final result = await writeSourceGenerationSop(dshHome: dshHome);

      expect(result.status, SourceGenerationSopWriteStatus.written);
      expect(result.backupPath, isNull);
      expect(target.readAsStringSync(), sourceGenerationSop);
      expect(backup.readAsStringSync(), '已有备份内容');
    });

    test('备份失败（.bak 被目录占用）→ 返回 failed 且不覆盖用户原文件', () async {
      Directory(dshHome).createSync(recursive: true);
      const userContent = '# 用户文件，不能被破坏\n';
      final target = File('$dshHome/$sourceGenerationSopFileName');
      target.writeAsStringSync(userContent);
      Directory('$dshHome/$sourceGenerationSopBackupFileName').createSync();

      final result = await writeSourceGenerationSop(dshHome: dshHome);

      expect(result.status, SourceGenerationSopWriteStatus.failed);
      expect(result.error, isNotNull);
      expect(target.readAsStringSync(), userContent);
    });

    test('写入失败（目标路径被目录占用）→ 返回 failed 结果而不抛异常', () async {
      Directory(dshHome).createSync(recursive: true);
      Directory('$dshHome/$sourceGenerationSopFileName').createSync();

      final result = await writeSourceGenerationSop(dshHome: dshHome);

      expect(result.status, SourceGenerationSopWriteStatus.failed);
      expect(result.succeeded, isFalse);
      expect(result.error, isNotNull);
    });

    test('dshHome 为空 → 返回 failed 结果而不抛异常', () async {
      final result = await writeSourceGenerationSop(dshHome: '   ');
      expect(result.status, SourceGenerationSopWriteStatus.failed);
      expect(result.succeeded, isFalse);
      expect(result.error, isNotNull);
    });

    test('自定义 sopText 同样幂等，且内容逐字节写入', () async {
      const custom = '$sourceGenerationSopManagedMarker\n自定义 SOP\n';
      final first = await writeSourceGenerationSop(
        dshHome: dshHome,
        sopText: custom,
      );
      expect(first.status, SourceGenerationSopWriteStatus.written);
      expect(
        File('$dshHome/$sourceGenerationSopFileName').readAsStringSync(),
        custom,
      );

      final second = await writeSourceGenerationSop(
        dshHome: dshHome,
        sopText: custom,
      );
      expect(second.status, SourceGenerationSopWriteStatus.unchanged);
    });
  });
}
