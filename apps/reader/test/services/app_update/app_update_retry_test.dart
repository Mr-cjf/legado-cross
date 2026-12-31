import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_retry.dart';

void main() {
  final t0 = DateTime.utc(2027, 1, 1, 12, 0, 0);

  group('等待序列与常量', () {
    test('等待序列为 2s / 5s / 10s，最多重试 3 次', () {
      expect(AppUpdateRetry.maxRetries, 3);
      expect(appUpdateMaxRetries, 3);
      expect(AppUpdateRetry.delays, const <Duration>[
        Duration(seconds: 2),
        Duration(seconds: 5),
        Duration(seconds: 10),
      ]);
      expect(appUpdateRetryDelays, AppUpdateRetry.delays);
      expect(AppUpdateRetry.initialState, const AppUpdateRetryState());
      expect(AppUpdateRetry.exhaustedState.retryCount, 3);
      expect(AppUpdateRetry.exhaustedState.nextRetryAt, isNull);
    });
  });

  group('onFailure 退避与耗尽', () {
    test('第 1 次失败：retryCount 0→1，等待 2s', () {
      final decision = AppUpdateRetry.onFailure(
        t0,
        AppUpdateRetryState.initial,
      );
      expect(decision.action, AppUpdateRetryAction.wait);
      expect(decision.isWait, isTrue);
      expect(decision.wait, const Duration(seconds: 2));
      expect(decision.state.retryCount, 1);
      expect(decision.state.nextRetryAt, t0.add(const Duration(seconds: 2)));
      expect(decision.state.isWaiting, isTrue);
      expect(decision.state.isExhausted, isFalse);
    });

    test('第 2 次失败：retryCount 1→2，等待 5s', () {
      final state = AppUpdateRetryState(
        retryCount: 1,
        nextRetryAt: t0.add(const Duration(seconds: 2)),
      );
      final failureAt = t0.add(const Duration(seconds: 2));
      final decision = AppUpdateRetry.onFailure(failureAt, state);
      expect(decision.action, AppUpdateRetryAction.wait);
      expect(decision.wait, const Duration(seconds: 5));
      expect(decision.state.retryCount, 2);
      expect(
        decision.state.nextRetryAt,
        failureAt.add(const Duration(seconds: 5)),
      );
    });

    test('第 3 次失败：retryCount 2→3，等待 10s', () {
      final state = AppUpdateRetryState(
        retryCount: 2,
        nextRetryAt: t0.add(const Duration(seconds: 5)),
      );
      final failureAt = t0.add(const Duration(seconds: 7));
      final decision = AppUpdateRetry.onFailure(failureAt, state);
      expect(decision.action, AppUpdateRetryAction.wait);
      expect(decision.wait, const Duration(seconds: 10));
      expect(decision.state.retryCount, 3);
      expect(
        decision.state.nextRetryAt,
        failureAt.add(const Duration(seconds: 10)),
      );
      // 第 3 次重试已排期等待，尚未耗尽。
      expect(decision.state.hasBudget, isFalse);
      expect(decision.state.isExhausted, isFalse);
    });

    test('第 3 次自动重试再次失败：预算耗尽，清除等待', () {
      final state = AppUpdateRetryState(
        retryCount: 3,
        nextRetryAt: t0.add(const Duration(seconds: 10)),
      );
      final failureAt = t0.add(const Duration(seconds: 10));
      final decision = AppUpdateRetry.onFailure(failureAt, state);
      expect(decision.action, AppUpdateRetryAction.exhausted);
      expect(decision.isExhausted, isTrue);
      expect(decision.wait, isNull);
      expect(decision.state.retryCount, 3);
      expect(decision.state.nextRetryAt, isNull);
      expect(decision.state.isExhausted, isTrue);
      expect(AppUpdateRetry.isExhausted(decision.state), isTrue);
    });

    test('耗尽后再次 onFailure 仍返回耗尽，不增加 retryCount', () {
      final decision = AppUpdateRetry.onFailure(
        t0,
        AppUpdateRetry.exhaustedState,
      );
      expect(decision.action, AppUpdateRetryAction.exhausted);
      expect(decision.state, AppUpdateRetry.exhaustedState);
      expect(decision.state.retryCount, 3);
      expect(decision.state.nextRetryAt, isNull);
    });

    test('retryCount=3 但仍有等待时 onFailure 视为耗尽并清除等待', () {
      final state = AppUpdateRetryState(
        retryCount: 3,
        nextRetryAt: t0.add(const Duration(seconds: 10)),
      );
      final decision = AppUpdateRetry.onFailure(t0, state);
      expect(decision.action, AppUpdateRetryAction.exhausted);
      expect(decision.state.nextRetryAt, isNull);
      expect(decision.state.isExhausted, isTrue);
    });

    test('onSuccess / reset 重置预算与等待', () {
      final waiting = AppUpdateRetryState(
        retryCount: 2,
        nextRetryAt: t0.add(const Duration(seconds: 5)),
      );
      expect(AppUpdateRetry.onSuccess(waiting), AppUpdateRetryState.initial);
      expect(AppUpdateRetry.reset(), AppUpdateRetryState.initial);
      expect(AppUpdateRetry.onSuccess(waiting).retryCount, 0);
      expect(AppUpdateRetry.onSuccess(waiting).nextRetryAt, isNull);
      expect(AppUpdateRetry.onSuccess(waiting).hasBudget, isTrue);
    });

    test('onCancel 只清除 nextRetryAt，不恢复预算', () {
      final waiting = AppUpdateRetryState(
        retryCount: 2,
        nextRetryAt: t0.add(const Duration(seconds: 5)),
      );
      final canceled = AppUpdateRetry.onCancel(waiting);
      expect(canceled.retryCount, 2);
      expect(canceled.nextRetryAt, isNull);
      expect(canceled.hasBudget, isTrue);
      expect(canceled.isWaiting, isFalse);

      // 无等待时取消为空操作（耗尽状态保持耗尽）。
      expect(
        AppUpdateRetry.onCancel(AppUpdateRetry.exhaustedState),
        AppUpdateRetry.exhaustedState,
      );
      expect(
        AppUpdateRetry.onCancel(AppUpdateRetryState.initial),
        AppUpdateRetryState.initial,
      );
    });

    test('取消等待后再次失败按剩余预算继续退避', () {
      final waiting = AppUpdateRetryState(
        retryCount: 1,
        nextRetryAt: t0.add(const Duration(seconds: 2)),
      );
      final canceled = AppUpdateRetry.onCancel(waiting);
      final decision = AppUpdateRetry.onFailure(t0, canceled);
      expect(decision.action, AppUpdateRetryAction.wait);
      expect(decision.wait, const Duration(seconds: 5));
      expect(decision.state.retryCount, 2);
      expect(decision.state.nextRetryAt, t0.add(const Duration(seconds: 5)));
    });

    test('retryCount=3 取消后视为耗尽', () {
      final waiting = AppUpdateRetryState(
        retryCount: 3,
        nextRetryAt: t0.add(const Duration(seconds: 10)),
      );
      final canceled = AppUpdateRetry.onCancel(waiting);
      expect(canceled.retryCount, 3);
      expect(canceled.nextRetryAt, isNull);
      expect(canceled.isExhausted, isTrue);
    });
  });

  group('resume 恢复', () {
    test('无等待返回 none（初始与耗尽均无等待）', () {
      final initial = AppUpdateRetry.resume(t0, AppUpdateRetryState.initial);
      expect(initial.action, AppUpdateRetryAction.none);
      expect(initial.isNone, isTrue);
      expect(initial.wait, isNull);
      expect(initial.state, AppUpdateRetryState.initial);

      final exhausted = AppUpdateRetry.resume(
        t0,
        AppUpdateRetry.exhaustedState,
      );
      expect(exhausted.action, AppUpdateRetryAction.none);
      expect(exhausted.state, AppUpdateRetry.exhaustedState);
      expect(exhausted.state.isExhausted, isTrue);
    });

    test('未到期返回剩余等待时长，状态不变', () {
      final state = AppUpdateRetryState(
        retryCount: 1,
        nextRetryAt: t0.add(const Duration(seconds: 2)),
      );
      final decision = AppUpdateRetry.resume(
        t0.add(const Duration(milliseconds: 500)),
        state,
      );
      expect(decision.action, AppUpdateRetryAction.wait);
      expect(decision.wait, const Duration(milliseconds: 1500));
      expect(decision.state, state);
      expect(AppUpdateRetry.remaining(t0, state), const Duration(seconds: 2));
    });

    test('到期（now == nextRetryAt）立即续试，不增加 retryCount 不重置预算', () {
      final state = AppUpdateRetryState(
        retryCount: 2,
        nextRetryAt: t0.add(const Duration(seconds: 5)),
      );
      final due = t0.add(const Duration(seconds: 5));
      final decision = AppUpdateRetry.resume(due, state);
      expect(decision.action, AppUpdateRetryAction.retryNow);
      expect(decision.isRetryNow, isTrue);
      expect(decision.wait, isNull);
      expect(decision.state, state);
      expect(decision.state.retryCount, 2);
      expect(decision.state.nextRetryAt, due);
      expect(decision.state.hasBudget, isTrue);
    });

    test('超过到期时间立即续试', () {
      final state = AppUpdateRetryState(
        retryCount: 1,
        nextRetryAt: t0.add(const Duration(seconds: 2)),
      );
      final decision = AppUpdateRetry.resume(
        t0.add(const Duration(seconds: 30)),
        state,
      );
      expect(decision.action, AppUpdateRetryAction.retryNow);
      expect(decision.state, state);
    });

    test('重启后未到期：等待剩余时间，不重置预算', () {
      // 第一次失败发生在 t0：等待到 t0+2s。
      final firstFailure = AppUpdateRetry.onFailure(
        t0,
        AppUpdateRetryState.initial,
      );
      expect(firstFailure.state.retryCount, 1);

      // 应用在 t0+1s 重启恢复：还剩 1s 等待。
      final resumed = AppUpdateRetry.resume(
        t0.add(const Duration(seconds: 1)),
        firstFailure.state,
      );
      expect(resumed.action, AppUpdateRetryAction.wait);
      expect(resumed.wait, const Duration(seconds: 1));
      expect(resumed.state.retryCount, 1);
      expect(resumed.state.nextRetryAt, t0.add(const Duration(seconds: 2)));
    });

    test('完整重启恢复链路：续试失败消耗下一次预算，最终耗尽', () {
      // 失败 1（t0）→ 第 1 次重试等待 2s。
      final f1 = AppUpdateRetry.onFailure(t0, AppUpdateRetryState.initial);
      expect(f1.action, AppUpdateRetryAction.wait);
      expect(f1.wait, const Duration(seconds: 2));
      expect(f1.state.retryCount, 1);
      expect(f1.state.nextRetryAt, t0.add(const Duration(seconds: 2)));

      // 重启恢复：t0+1s 未到期 → 等待 1s；t0+2s 到期 → 立即续试。
      final r1 = AppUpdateRetry.resume(
        t0.add(const Duration(seconds: 1)),
        f1.state,
      );
      expect(r1.action, AppUpdateRetryAction.wait);
      expect(r1.wait, const Duration(seconds: 1));
      final due1 = t0.add(const Duration(seconds: 2));
      final attempt1 = AppUpdateRetry.resume(due1, f1.state);
      expect(attempt1.action, AppUpdateRetryAction.retryNow);
      expect(attempt1.state.retryCount, 1);

      // 第 1 次重试失败（t0+2s）→ 第 2 次重试等待 5s。
      final f2 = AppUpdateRetry.onFailure(due1, attempt1.state);
      expect(f2.action, AppUpdateRetryAction.wait);
      expect(f2.wait, const Duration(seconds: 5));
      expect(f2.state.retryCount, 2);
      expect(f2.state.nextRetryAt, due1.add(const Duration(seconds: 5)));

      // 第 2 次重试到期续试并失败（t0+7s）→ 第 3 次重试等待 10s。
      final due2 = due1.add(const Duration(seconds: 5));
      final attempt2 = AppUpdateRetry.resume(due2, f2.state);
      expect(attempt2.action, AppUpdateRetryAction.retryNow);
      expect(attempt2.state.retryCount, 2);
      final f3 = AppUpdateRetry.onFailure(due2, attempt2.state);
      expect(f3.action, AppUpdateRetryAction.wait);
      expect(f3.wait, const Duration(seconds: 10));
      expect(f3.state.retryCount, 3);
      expect(f3.state.nextRetryAt, due2.add(const Duration(seconds: 10)));

      // 第 3 次重试到期续试并失败（t0+17s）→ 耗尽。
      final due3 = due2.add(const Duration(seconds: 10));
      final attempt3 = AppUpdateRetry.resume(due3, f3.state);
      expect(attempt3.action, AppUpdateRetryAction.retryNow);
      expect(attempt3.state.retryCount, 3);
      final f4 = AppUpdateRetry.onFailure(due3, attempt3.state);
      expect(f4.action, AppUpdateRetryAction.exhausted);
      expect(f4.state.isExhausted, isTrue);
      expect(f4.state.retryCount, 3);
      expect(f4.state.nextRetryAt, isNull);

      // 耗尽后恢复：无等待 → 无重试。
      final afterExhausted = AppUpdateRetry.resume(
        due3.add(const Duration(minutes: 1)),
        f4.state,
      );
      expect(afterExhausted.action, AppUpdateRetryAction.none);
      expect(afterExhausted.state.isExhausted, isTrue);
    });

    test('remaining 计算剩余时间，到期返回零，无等待返回 null', () {
      final state = AppUpdateRetryState(
        retryCount: 1,
        nextRetryAt: t0.add(const Duration(seconds: 5)),
      );
      expect(
        AppUpdateRetry.remaining(t0.add(const Duration(seconds: 2)), state),
        const Duration(seconds: 3),
      );
      expect(
        AppUpdateRetry.remaining(t0.add(const Duration(seconds: 5)), state),
        Duration.zero,
      );
      expect(
        AppUpdateRetry.remaining(t0.add(const Duration(seconds: 6)), state),
        Duration.zero,
      );
      expect(AppUpdateRetry.remaining(t0, AppUpdateRetryState.initial), isNull);
    });
  });

  group('状态序列化', () {
    test('toJson 使用 retryCount 与 Unix 毫秒 nextRetryAt', () {
      final state = AppUpdateRetryState(
        retryCount: 2,
        nextRetryAt: t0.add(const Duration(seconds: 5)),
      );
      expect(state.toJson(), <String, Object?>{
        'retryCount': 2,
        'nextRetryAt': t0
            .add(const Duration(seconds: 5))
            .millisecondsSinceEpoch,
      });
      expect(AppUpdateRetryState.initial.toJson(), <String, Object?>{
        'retryCount': 0,
        'nextRetryAt': null,
      });
    });

    test('round-trip 相等，解码为 UTC', () {
      final state = AppUpdateRetryState(
        retryCount: 3,
        nextRetryAt: t0.add(const Duration(seconds: 10)),
      );
      final decoded = AppUpdateRetryState.fromJson(state.toJson());
      expect(decoded, state);
      expect(decoded.retryCount, 3);
      expect(decoded.nextRetryAt!.isUtc, isTrue);
      expect(
        decoded.nextRetryAt!.millisecondsSinceEpoch,
        state.nextRetryAt!.millisecondsSinceEpoch,
      );

      final noWait = AppUpdateRetryState.fromJson(
        AppUpdateRetryState.initial.toJson(),
      );
      expect(noWait, AppUpdateRetryState.initial);
      expect(noWait.nextRetryAt, isNull);
    });

    test('缺失字段安全默认、未知字段忽略', () {
      final state = AppUpdateRetryState.fromJson(<String, Object?>{
        'unknown': 'ignored',
      });
      expect(state, AppUpdateRetryState.initial);
      expect(state.retryCount, 0);
      expect(state.nextRetryAt, isNull);

      final nulls = AppUpdateRetryState.fromJson(<String, Object?>{
        'retryCount': null,
        'nextRetryAt': null,
      });
      expect(nulls, AppUpdateRetryState.initial);
    });

    test('类型错误或 retryCount 越界抛 FormatException', () {
      expect(
        () =>
            AppUpdateRetryState.fromJson(<String, Object?>{'retryCount': '1'}),
        throwsFormatException,
      );
      expect(
        () => AppUpdateRetryState.fromJson(<String, Object?>{'retryCount': 4}),
        throwsFormatException,
      );
      expect(
        () => AppUpdateRetryState.fromJson(<String, Object?>{'retryCount': -1}),
        throwsFormatException,
      );
      expect(
        () => AppUpdateRetryState.fromJson(<String, Object?>{
          'nextRetryAt': '2027-01-01T12:00:02Z',
        }),
        throwsFormatException,
      );
      expect(
        () =>
            AppUpdateRetryState.fromJson(<String, Object?>{'nextRetryAt': 1.5}),
        throwsFormatException,
      );
    });

    test('copyWith 覆盖 retryCount 并可清空 nextRetryAt', () {
      final state = AppUpdateRetryState(
        retryCount: 1,
        nextRetryAt: t0.add(const Duration(seconds: 2)),
      );
      final more = state.copyWith(retryCount: 2);
      expect(more.retryCount, 2);
      expect(more.nextRetryAt, state.nextRetryAt);

      final cleared = state.copyWith(nextRetryAt: null);
      expect(cleared.retryCount, 1);
      expect(cleared.nextRetryAt, isNull);
    });
  });

  group('决策相等性与状态不变量', () {
    test('相同输入的决策相等', () {
      final first = AppUpdateRetry.onFailure(t0, AppUpdateRetryState.initial);
      final second = AppUpdateRetry.onFailure(t0, AppUpdateRetryState.initial);
      expect(first, second);
      expect(first.hashCode, second.hashCode);
      expect(first.toString(), contains('AppUpdateRetryDecision'));
    });

    test('retryCount 与剩余预算、耗尽判定', () {
      expect(const AppUpdateRetryState(retryCount: 0).remainingAttempts, 3);
      expect(const AppUpdateRetryState(retryCount: 1).remainingAttempts, 2);
      expect(const AppUpdateRetryState(retryCount: 2).remainingAttempts, 1);
      expect(const AppUpdateRetryState(retryCount: 3).remainingAttempts, 0);
      expect(const AppUpdateRetryState(retryCount: 3).isExhausted, isTrue);
      expect(
        AppUpdateRetryState(
          retryCount: 3,
          nextRetryAt: t0.add(const Duration(seconds: 10)),
        ).isExhausted,
        isFalse,
      );
      expect(const AppUpdateRetryState(retryCount: 2).isExhausted, isFalse);
    });
  });
}
