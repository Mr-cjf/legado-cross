import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_patch_builder.dart';
import 'package:legado_cross/services/agent_host/agent_process_launcher.dart';

void main() {
  group('shouldSpawnViaShell', () {
    test('Windows 上 .cmd / .bat 需要 shell，.exe 直接启动', () {
      expect(shouldSpawnViaShell(r'C:\Program Files\nodejs\dsh.cmd', isWindows: true), isTrue);
      expect(shouldSpawnViaShell(r'C:\tools\dsh.BAT', isWindows: true), isTrue);
      expect(shouldSpawnViaShell(r'C:\tools\dsh.exe', isWindows: true), isFalse);
      expect(shouldSpawnViaShell('dsh', isWindows: true), isFalse);
    });

    test('非 Windows 一律直接启动（即使路径以 .cmd 结尾或显式要求）', () {
      expect(shouldSpawnViaShell('/usr/local/bin/dsh.cmd', isWindows: false), isFalse);
      expect(
        shouldSpawnViaShell('/usr/local/bin/dsh', isWindows: false, explicitlyRequested: true),
        isFalse,
      );
    });

    test('explicitlyRequested 在 Windows 上强制 shell', () {
      expect(
        shouldSpawnViaShell(r'C:\tools\dsh.exe', isWindows: true, explicitlyRequested: true),
        isTrue,
      );
    });
  });

  group('buildWindowsCmdCommandLine', () {
    test('可执行路径总加引号，普通参数原样', () {
      expect(
        buildWindowsCmdCommandLine(
          r'C:\Program Files\nodejs\dsh.cmd',
          <String>['--profile', 'sdk', '--patch', r'C:\tmp\legado-mcp.patch.yml'],
        ),
        r'"C:\Program Files\nodejs\dsh.cmd" --profile sdk --patch C:\tmp\legado-mcp.patch.yml',
      );
    });

    test('含空格或 cmd 元字符（& | ^ !）的参数加引号；% 被拒绝', () {
      expect(
        buildWindowsCmdCommandLine('dsh.cmd', <String>['a b', 'x&y', 'p|q', 'c^d', 'g!h!']),
        '"dsh.cmd" "a b" "x&y" "p|q" "c^d" "g!h!"',
      );
      for (final bad in <String>['e%f%', '100%']) {
        expect(
          () => buildWindowsCmdCommandLine('dsh.cmd', <String>[bad]),
          throwsA(
            isA<AgentHostException>().having(
              (e) => e.code,
              'code',
              AgentHostErrorCode.invalidConfig,
            ),
          ),
        );
      }
    });

    test('空参数写成双引号；含双引号、换行、百分号的参数被拒绝', () {
      expect(
        buildWindowsCmdCommandLine('dsh.cmd', <String>['', 'a b']),
        '"dsh.cmd" "" "a b"',
      );
      for (final bad in <String>['say "hi"', 'line1\nline2', 'line1\rline2', 'a\u0000b']) {
        expect(
          () => buildWindowsCmdCommandLine('dsh.cmd', <String>[bad]),
          throwsA(
            isA<AgentHostException>().having(
              (e) => e.code,
              'code',
              AgentHostErrorCode.invalidConfig,
            ),
          ),
        );
      }
      expect(
        () => buildWindowsCmdCommandLine(r'C:\Program Files\dsh "x".cmd', const <String>[]),
        throwsA(isA<AgentHostException>()),
      );
    });
  });

  group('AgentStdoutLineSplitter', () {
    test(r'按 \n 分行并去尾部 \r', () {
      final splitter = AgentStdoutLineSplitter(maxFrameBytes: 1024);
      final frames = splitter.add(utf8.encode('{"a":1}\r\n{"b":2}\n'));
      expect(frames.map((f) => f.line).toList(), <String>['{"a":1}', '{"b":2}']);
      expect(frames.every((f) => !f.oversized), isTrue);
    });

    test('跨块拼接半行并在 flush 输出无换行尾部', () {
      final splitter = AgentStdoutLineSplitter(maxFrameBytes: 1024);
      expect(splitter.add(utf8.encode('{"a":')).isEmpty, isTrue);
      expect(
        splitter.add(utf8.encode('1}\n{"b"')).map((f) => f.line).toList(),
        <String>['{"a":1}'],
      );
      expect(splitter.flush().map((f) => f.line).toList(), <String>['{"b"']);
      expect(splitter.flush(), isEmpty);
    });

    test('超长行输出 oversized 帧（截断到 maxFrameBytes）并丢弃到行尾', () {
      final splitter = AgentStdoutLineSplitter(maxFrameBytes: 10);
      final longLine = List<String>.filled(25, 'x').join();
      final frames = splitter.add(utf8.encode('$longLine\nok\n'));
      expect(frames.length, 2);
      expect(frames[0].oversized, isTrue);
      expect(utf8.encode(frames[0].line).length, 10);
      expect(frames[1].line, 'ok');
      expect(frames[1].oversized, isFalse);
    });

    test('超长行分多块到达时仍只输出一个 oversized 帧且后续行正常', () {
      final splitter = AgentStdoutLineSplitter(maxFrameBytes: 4);
      final out = <AgentStdoutFrame>[];
      out.addAll(splitter.add(utf8.encode('abcdef')));
      out.addAll(splitter.add(utf8.encode('ghij')));
      out.addAll(splitter.add(utf8.encode('\nnext\n')));
      expect(out.length, 2);
      expect(out[0].oversized, isTrue);
      expect(out[0].line, 'abcd');
      expect(out[1].line, 'next');
    });

    test('多字节 UTF-8 字符被上限截断时不崩溃（allowMalformed）', () {
      final splitter = AgentStdoutLineSplitter(maxFrameBytes: 3);
      // '中文' 的 UTF-8 为 6 字节，截到 3 字节会切在字符中间。
      final frames = splitter.add(utf8.encode('中文\nok\n'));
      expect(frames.length, 2);
      expect(frames[0].oversized, isTrue);
      expect(frames[1].line, 'ok');
    });
  });

  group('buildLegadoMcpPatch', () {
    test('生成与 legado.patch.example.yml 对齐的完整条目', () {
      final patch = buildLegadoMcpPatch(
        mcpEndpoint: 'http://127.0.0.1:1236/mcp',
        mcpToken: 'tok-123',
      );
      expect(patch, contains('- insert:'));
      expect(patch, contains('    - id: mcp-legado'));
      expect(patch, contains("      name: '@deepseek-ai/dsh-mcp-client'"));
      expect(patch, contains('      config:'));
      expect(patch, contains("        serverName: 'legado'"));
      expect(patch, contains("        transport: 'streamable-http'"));
      expect(patch, contains("        url: 'http://127.0.0.1:1236/mcp'"));
      expect(patch, contains('        headers:'));
      expect(patch, contains("          X-Legado-Token: 'tok-123'"));
      expect(patch, contains('        failOnStartupError: false'));
      expect(patch, contains('        toolCallTimeoutMs: 180000'));
      expect(patch.endsWith('180000'), isTrue);
      expect('tok-123'.allMatches(patch).length, 1);
    });

    test("单引号转义为 ''，其余字符原样", () {
      final patch = buildLegadoMcpPatch(
        mcpEndpoint: 'http://127.0.0.1:1236/mcp',
        mcpToken: "a'b''c",
        serverName: "o'k",
      );
      expect(patch, contains("X-Legado-Token: 'a''b''''c'"));
      expect(patch, contains("serverName: 'o''k'"));
    });

    test('支持自定义 toolCallTimeoutMs', () {
      final patch = buildLegadoMcpPatch(
        mcpEndpoint: 'http://127.0.0.1:1236/mcp',
        mcpToken: 't',
        toolCallTimeoutMs: 42000,
      );
      expect(patch, contains('toolCallTimeoutMs: 42000'));
    });

    test('空 token / endpoint / serverName 抛 invalidArgument', () {
      Matcher invalid() => throwsA(
            isA<AgentHostException>().having(
              (e) => e.code,
              'code',
              AgentHostErrorCode.invalidArgument,
            ),
          );
      expect(
        () => buildLegadoMcpPatch(mcpEndpoint: '  ', mcpToken: 't'),
        invalid(),
      );
      expect(
        () => buildLegadoMcpPatch(mcpEndpoint: 'http://127.0.0.1:1236/mcp', mcpToken: ''),
        invalid(),
      );
      expect(
        () => buildLegadoMcpPatch(
          mcpEndpoint: 'http://127.0.0.1:1236/mcp',
          mcpToken: 't',
          serverName: ' ',
        ),
        invalid(),
      );
    });
  });

  group('writeLegadoMcpPatchFile', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('legado_patch_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('递归创建目录并写入 legado-mcp.patch.yml', () async {
      final patchesDir = '${tempDir.path}${Platform.pathSeparator}nested${Platform.pathSeparator}patches';
      const content = '- insert:\n    - id: mcp-legado';
      final file = await writeLegadoMcpPatchFile(patchesDirectory: patchesDir, content: content);
      expect(file.path, contains('legado-mcp.patch.yml'));
      expect(await file.readAsString(), content);
      expect(Directory(patchesDir).existsSync(), isTrue);
    });

    test('二次写入覆盖旧内容且不残留 .tmp 文件', () async {
      final patchesDir = '${tempDir.path}${Platform.pathSeparator}patches';
      await writeLegadoMcpPatchFile(patchesDirectory: patchesDir, content: 'first');
      await writeLegadoMcpPatchFile(patchesDirectory: patchesDir, content: 'second');
      final file = File('$patchesDir${Platform.pathSeparator}legado-mcp.patch.yml');
      expect(await file.readAsString(), 'second');
      final leftovers = Directory(patchesDir).listSync().where((e) => e.path.contains('.tmp')).toList();
      expect(leftovers, isEmpty);
    });
  });
}
