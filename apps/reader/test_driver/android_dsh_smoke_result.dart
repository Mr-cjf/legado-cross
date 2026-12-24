// Android 单 APK 内嵌 dsh 冒烟测试的终态结果辅助（纯 Dart，无 Flutter / IO / 网络依赖）。
//
// 仅被 test_driver/android_dsh_smoke.dart 与离线自检使用，不进入产品 lib，也不被 pubspec 引用。
// 终态行保留既有 `[RESULT] PASS` / `[RESULT] FAIL` 兼容前缀，并在同一行补充
// `smoke=ok update=verified` 或 `smoke=ok update=skipped reason=<固定代码>`。

/// 升级覆验结论：只有 apply 与 rollback 全部完成才允许标记 [verified]。
enum AndroidDshUpdateOutcome { verified, skipped }

/// 升级覆验跳过的固定原因代码（供 adb logcat 自动化检查匹配）。
abstract final class AndroidDshUpdateSkipReason {
  /// 未进入升级覆验（默认值；正常流程不应停留在该值）。
  static const String notRun = 'not-run';

  /// 宿主未给出基线版本，无法覆验升级。
  static const String noBaselineVersion = 'no-baseline-version';

  /// 升级检查失败（例如更新源网络不可达）。
  static const String checkError = 'check-error';

  /// 未发现兼容更新（或可用版本等于当前基线）。
  static const String noCompatibleUpdate = 'no-compatible-update';
}

abstract final class AndroidDshSmokeResult {
  /// 编译时开关：`--dart-define=ANDROID_DSH_SMOKE_REQUIRE_UPDATE=1`（也接受 `true`），默认关闭。
  static const String requireUpdateDefine = 'ANDROID_DSH_SMOKE_REQUIRE_UPDATE';

  /// 解析严格模式开关；空串/`0`/`false`/其他值均视为关闭（默认关）。
  static bool requireUpdateFromEnv(String raw) {
    final normalized = raw.trim().toLowerCase();
    return normalized == '1' || normalized == 'true';
  }

  /// 冒烟主流程正常完成（清理已结束）后的终态行，不含 `ANDROID_DSH_SMOKE ` 前缀。
  ///
  /// - 升级+回退全部完成：`[RESULT] PASS smoke=ok update=verified`
  /// - 跳过且非严格模式：`[RESULT] PASS smoke=ok update=skipped reason=<固定代码>`
  /// - 跳过且严格模式：`[RESULT] FAIL smoke=ok update=skipped reason=<固定代码> requireUpdate=true`
  ///   —— 不会先输出 PASS；真实异常由调用方按 [failure] 单独输出，不走这里。
  static String passOrStrictFailure({
    required AndroidDshUpdateOutcome update,
    required String? skipReason,
    required bool requireUpdate,
  }) {
    if (update == AndroidDshUpdateOutcome.verified) {
      return '[RESULT] PASS smoke=ok update=verified';
    }
    final reason = _fixedSkipReason(skipReason);
    if (requireUpdate) {
      return '[RESULT] FAIL smoke=ok update=skipped reason=$reason '
          'requireUpdate=true';
    }
    return '[RESULT] PASS smoke=ok update=skipped reason=$reason';
  }

  /// 真实失败 / 超时：保持既有 `[RESULT] FAIL <脱敏原因>` 兼容格式。
  static String failure(String reason) => '[RESULT] FAIL $reason';

  /// 只放行固定原因代码，未知值归一为 [AndroidDshUpdateSkipReason.notRun]。
  static String _fixedSkipReason(String? raw) {
    switch (raw) {
      case AndroidDshUpdateSkipReason.noBaselineVersion:
      case AndroidDshUpdateSkipReason.checkError:
      case AndroidDshUpdateSkipReason.noCompatibleUpdate:
        return raw!;
      default:
        return AndroidDshUpdateSkipReason.notRun;
    }
  }
}
