import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/android_sdk_profile.dart';

void main() {
  test('Android 兼容 patch 使用官方 - id + disabled 语法，仅禁用固定条目', () {
    final patch = buildAndroidSdkCompatPatch().replaceAll('\r\n', '\n');
    expect(
      androidSdkDisabledEntryIds,
      containsAll(<String>[
        'sessions',
        'session-checkpoint-policy',
        'pty',
        'terminal-bash',
        'terminal-pwsh',
        'persistent-bash',
        'persistent-pwsh',
        'tool-fs',
        'sandbox',
        'sandbox-policy',
        'subprocess',
        'jobs',
        'attachment-local',
        'session-log-deepseek',
        'plugin-package-inventory-deepseek',
        'working-directory-context',
      ]),
    );
    for (final id in androidSdkDisabledEntryIds) {
      expect(patch, contains('- id: $id\n  disabled: true'));
    }
    final idLines = RegExp(
      r'^- id: ',
      multiLine: true,
    ).allMatches(patch).length;
    expect(idLines, androidSdkDisabledEntryIds.length);
    expect(patch, isNot(contains('- set:')));
    expect(patch, isNot(contains('insert')));
    expect(patch, isNot(contains('config:')));
    expect(patch, isNot(contains('X-Legado-Token')));
  });

  test('writeAndroidSdkCompatPatch 递归建目录并原子覆盖目标', () async {
    final tempDir = Directory.systemTemp.createTempSync(
      'legado_android_sdk_profile_test_',
    );
    addTearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {
        // 忽略清理失败。
      }
    });
    final patchesDirectory =
        '${tempDir.path.replaceAll('\\', '/')}/nested/patches';
    final target = File('$patchesDirectory/$androidSdkCompatPatchFileName');

    final first = await writeAndroidSdkCompatPatch(
      patchesDirectory: patchesDirectory,
    );
    expect(first.path.replaceAll('\\', '/'), target.path);
    expect(first.existsSync(), isTrue);
    expect(first.readAsStringSync(), buildAndroidSdkCompatPatch());

    target.writeAsStringSync('stale');
    final second = await writeAndroidSdkCompatPatch(
      patchesDirectory: '$patchesDirectory/',
    );
    expect(second.path.replaceAll('\\', '/'), target.path);
    expect(second.readAsStringSync(), buildAndroidSdkCompatPatch());
    final leftovers = Directory(patchesDirectory)
        .listSync()
        .where((entry) => entry.path.endsWith('.tmp'));
    expect(leftovers, isEmpty);
  });
}
