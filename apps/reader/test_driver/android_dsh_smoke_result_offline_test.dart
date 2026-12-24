// 离线自检：android_dsh_smoke_result.dart 的结果行判据（纯 Dart，无设备/网络/Flutter 依赖）。
//
// 运行：`dart run test_driver/android_dsh_smoke_result_offline_test.dart`
// 不进入产品 lib；不使用 package:test（reader 未依赖 test 包），失败时以非零退出码结束。

// ignore_for_file: avoid_print

import 'dart:io';

import 'android_dsh_smoke_result.dart';

var _failures = 0;
var _checks = 0;

void _expect(String label, String actual, String expected) {
  _checks += 1;
  if (actual == expected) {
    print('  ok  $label');
    return;
  }
  _failures += 1;
  print('  FAIL $label\n       expected: $expected\n       actual:   $actual');
}

void _expectTrue(String label, bool actual) {
  _checks += 1;
  if (actual) {
    print('  ok  $label');
    return;
  }
  _failures += 1;
  print('  FAIL $label (expected true)');
}

void main() {
  print('[offline] requireUpdateFromEnv 默认关，仅 1/true 开启');
  _expectTrue(
    'empty -> false',
    !AndroidDshSmokeResult.requireUpdateFromEnv(''),
  );
  _expectTrue('0 -> false', !AndroidDshSmokeResult.requireUpdateFromEnv('0'));
  _expectTrue(
    'false -> false',
    !AndroidDshSmokeResult.requireUpdateFromEnv('false'),
  );
  _expectTrue(
    'other -> false',
    !AndroidDshSmokeResult.requireUpdateFromEnv('yes'),
  );
  _expectTrue('1 -> true', AndroidDshSmokeResult.requireUpdateFromEnv('1'));
  _expectTrue(
    'true -> true',
    AndroidDshSmokeResult.requireUpdateFromEnv('true'),
  );
  _expectTrue(
    ' TRUE (trim/lower) -> true',
    AndroidDshSmokeResult.requireUpdateFromEnv(' TRUE '),
  );

  print('[offline] 非严格模式（默认）：跳过仍为兼容 PASS，同一行带固定原因');
  for (final reason in <String>[
    AndroidDshUpdateSkipReason.noBaselineVersion,
    AndroidDshUpdateSkipReason.checkError,
    AndroidDshUpdateSkipReason.noCompatibleUpdate,
  ]) {
    final line = AndroidDshSmokeResult.passOrStrictFailure(
      update: AndroidDshUpdateOutcome.skipped,
      skipReason: reason,
      requireUpdate: false,
    );
    _expect(
      'skipped/$reason',
      line,
      '[RESULT] PASS smoke=ok update=skipped reason=$reason',
    );
    _expectTrue(
      'skipped/$reason keeps compatible prefix',
      line.startsWith('[RESULT] PASS'),
    );
  }
  _expect(
    'skipped/unknown code normalized to not-run',
    AndroidDshSmokeResult.passOrStrictFailure(
      update: AndroidDshUpdateOutcome.skipped,
      skipReason: 'some raw error text',
      requireUpdate: false,
    ),
    '[RESULT] PASS smoke=ok update=skipped reason=not-run',
  );
  _expect(
    'skipped/null reason normalized to not-run',
    AndroidDshSmokeResult.passOrStrictFailure(
      update: AndroidDshUpdateOutcome.skipped,
      skipReason: null,
      requireUpdate: false,
    ),
    '[RESULT] PASS smoke=ok update=skipped reason=not-run',
  );

  print('[offline] 严格模式：跳过输出 FAIL，且不出现 PASS');
  for (final reason in <String>[
    AndroidDshUpdateSkipReason.noBaselineVersion,
    AndroidDshUpdateSkipReason.checkError,
    AndroidDshUpdateSkipReason.noCompatibleUpdate,
  ]) {
    final line = AndroidDshSmokeResult.passOrStrictFailure(
      update: AndroidDshUpdateOutcome.skipped,
      skipReason: reason,
      requireUpdate: true,
    );
    _expect(
      'strict skipped/$reason',
      line,
      '[RESULT] FAIL smoke=ok update=skipped reason=$reason '
          'requireUpdate=true',
    );
    _expectTrue('strict skipped/$reason has no PASS', !line.contains('PASS'));
    _expectTrue(
      'strict skipped/$reason keeps compatible FAIL prefix',
      line.startsWith('[RESULT] FAIL'),
    );
  }
  _expect(
    'strict skipped/unknown code normalized to not-run',
    AndroidDshSmokeResult.passOrStrictFailure(
      update: AndroidDshUpdateOutcome.skipped,
      skipReason: null,
      requireUpdate: true,
    ),
    '[RESULT] FAIL smoke=ok update=skipped reason=not-run '
        'requireUpdate=true',
  );

  print('[offline] 升级+回退全部完成：verified 在两种模式下均为 PASS');
  for (final strict in <bool>[false, true]) {
    _expect(
      'verified (requireUpdate=$strict)',
      AndroidDshSmokeResult.passOrStrictFailure(
        update: AndroidDshUpdateOutcome.verified,
        skipReason: null,
        requireUpdate: strict,
      ),
      '[RESULT] PASS smoke=ok update=verified',
    );
  }
  _expect(
    'verified ignores stale skip reason',
    AndroidDshSmokeResult.passOrStrictFailure(
      update: AndroidDshUpdateOutcome.verified,
      skipReason: AndroidDshUpdateSkipReason.checkError,
      requireUpdate: true,
    ),
    '[RESULT] PASS smoke=ok update=verified',
  );

  print('[offline] 真实失败保留兼容格式');
  _expect(
    'failure reason',
    AndroidDshSmokeResult.failure('mcp list_sources failed'),
    '[RESULT] FAIL mcp list_sources failed',
  );

  print('[offline] checks=$_checks failures=$_failures');
  if (_failures > 0) {
    exitCode = 1;
  }
}
