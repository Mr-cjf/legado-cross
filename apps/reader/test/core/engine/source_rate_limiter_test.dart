import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/source_rate_limiter.dart';

/// 可注入到 [SourceRateLimiter] 的假时钟与假定时器。
class _FakeClock {
  DateTime current = DateTime(2026, 1, 1, 12);

  final List<_FakeTimer> _timers = <_FakeTimer>[];

  int get pendingTimers => _timers.length;

  void schedule(Duration duration, void Function() callback) {
    _timers.add(_FakeTimer(current.add(duration), callback));
  }

  /// 推进时钟并按到期顺序触发定时器。
  Future<void> advance(Duration duration) async {
    final target = current.add(duration);
    while (true) {
      _timers.sort((a, b) => a.at.compareTo(b.at));
      final index = _timers.indexWhere((t) => !t.at.isAfter(target));
      if (index < 0) break;
      final timer = _timers.removeAt(index);
      current = timer.at;
      timer.callback();
      await pumpEventQueue();
    }
    current = target;
    await pumpEventQueue();
  }
}

class _FakeTimer {
  _FakeTimer(this.at, this.callback);

  final DateTime at;
  final void Function() callback;
}

/// 发起一次 acquire，完成后在 [done] 中记录 [id]（不等待）。
void _fire(
  SourceRateLimiter limiter,
  String sourceKey,
  String? concurrentRate,
  List<int> done,
  int id,
) {
  limiter.acquire(sourceKey, concurrentRate).then((_) => done.add(id));
}

void main() {
  group('ConcurrentRate 解析', () {
    test('合法与非法格式', () {
      expect(ConcurrentRate.hasValidFormat('1000'), isTrue);
      expect(ConcurrentRate.hasValidFormat('20/60000'), isTrue);
      expect(ConcurrentRate.hasValidFormat(''), isFalse);
      expect(ConcurrentRate.hasValidFormat('1/2/3'), isFalse);
      expect(ConcurrentRate.hasValidFormat('abc'), isFalse);
      expect(ConcurrentRate.hasValidFormat('-1'), isFalse);

      expect(ConcurrentRate.tryParse(null), isNull);
      expect(ConcurrentRate.tryParse(''), isNull);
      expect(ConcurrentRate.tryParse('1/2/3'), isNull);
      expect(ConcurrentRate.tryParse('abc'), isNull);
      expect(ConcurrentRate.tryParse('99999999999999999999999999'), isNull);
    });

    test('单值解析与边界语义（按机制推算，未在真机验证）', () {
      final rate = ConcurrentRate.tryParse('1000')!;
      expect(rate.intervalMs, 1000);
      expect(rate.maxRequests, isNull);
      expect(rate.windowMs, isNull);
      expect(rate.isUnlimited, isFalse);

      // 单值 0：间隔为 0，恒重置 → 等效不限速。
      expect(ConcurrentRate.tryParse('0')!.isUnlimited, isTrue);
    });

    test('M/N 解析：0/N 不是不限速，M/0 是不限速', () {
      final rate = ConcurrentRate.tryParse('20/60000')!;
      expect(rate.maxRequests, 20);
      expect(rate.windowMs, 60000);
      expect(rate.isUnlimited, isFalse);

      // 0/N 按机制推算为每 N ms 放行 1 次，不是不限速。
      expect(ConcurrentRate.tryParse('0/60000')!.isUnlimited, isFalse);

      // M/0 按机制推算为不限速。
      expect(ConcurrentRate.tryParse('20/0')!.isUnlimited, isTrue);
      expect(ConcurrentRate.tryParse('0/0')!.isUnlimited, isTrue);
    });
  });

  group('单值 N：相邻两次发起间隔 >= N ms', () {
    test('第二次发起等待到 N，与 action 时长无关', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      final base = clock.current;
      final started = <DateTime>[];
      final actionGate = Completer<void>();

      // 第一次在 t=0 发起，action 一直挂起不完成。
      final first = limiter.run<String>('src', '100', () async {
        started.add(clock.current);
        await actionGate.future;
        return 'ok';
      });
      await pumpEventQueue();
      expect(started, [base]);

      // action 尚未完成也不影响第二次预约：仍从上次发起时刻起算。
      final done = <int>[];
      _fire(limiter, 'src', '100', done, 0);
      await pumpEventQueue();
      expect(done, isEmpty);

      await clock.advance(const Duration(milliseconds: 99));
      expect(done, isEmpty);
      await clock.advance(const Duration(milliseconds: 1));
      expect(done, [0]);
      expect(clock.current.difference(base).inMilliseconds, 100);

      actionGate.complete();
      expect(await first, 'ok');
    });
  });

  group('M/N 固定窗口（按机制推算，未在真机验证）', () {
    test('窗口内第 1..M 次立即放行，第 M+1 次等到 time + N', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      final done = <int>[];
      for (var i = 0; i < 3; i++) {
        _fire(limiter, 'src', '2/100', done, i);
      }
      await pumpEventQueue();
      expect(done, [0, 1]);
      expect(clock.pendingTimers, 1);

      await clock.advance(const Duration(milliseconds: 99));
      expect(done, [0, 1]);
      await clock.advance(const Duration(milliseconds: 1));
      expect(done, [0, 1, 2]);
    });

    test('跨窗口边界突刺：t=0 发 M 次、t=N 再发 M 次，2M 次全部放行', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      final done = <int>[];
      _fire(limiter, 'src', '2/100', done, 0);
      _fire(limiter, 'src', '2/100', done, 1);
      await pumpEventQueue();
      expect(done, [0, 1]);

      await clock.advance(const Duration(milliseconds: 100));
      _fire(limiter, 'src', '2/100', done, 2);
      _fire(limiter, 'src', '2/100', done, 3);
      await pumpEventQueue();
      // 固定窗口：新窗口锚定在 t=N，与上一窗口无关，全部立即放行。
      expect(done, [0, 1, 2, 3]);
      expect(clock.pendingTimers, 0);
    });

    test('请求分散时仍按固定窗口对齐（与滑动窗口的关键差异）', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      final done = <int>[];
      _fire(limiter, 'src', '2/100', done, 0);
      await clock.advance(const Duration(milliseconds: 50));
      _fire(limiter, 'src', '2/100', done, 1);
      await pumpEventQueue();
      expect(done, [0, 1]);

      // 滑动窗口会把 t=50 计入 [0,100) 内的残留配额而拦截 t=100 的请求；
      // 固定窗口在 t=100 整体重置，t=100 可再次立即放行 2 次。
      await clock.advance(const Duration(milliseconds: 50));
      _fire(limiter, 'src', '2/100', done, 2);
      _fire(limiter, 'src', '2/100', done, 3);
      await pumpEventQueue();
      expect(done, [0, 1, 2, 3]);
    });

    test('窗口到期重置：now >= time + interval 时重置 time = now', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      final base = clock.current;
      final done = <int>[];
      _fire(limiter, 'src', '2/100', done, 0);
      _fire(limiter, 'src', '2/100', done, 1);
      await pumpEventQueue();
      expect(done, [0, 1]);

      // 窗口在 base+100ms 到期；base+150ms 到达时重置并立即放行。
      await clock.advance(const Duration(milliseconds: 150));
      final later = <int>[];
      _fire(limiter, 'src', '2/100', later, 0);
      _fire(limiter, 'src', '2/100', later, 1);
      await pumpEventQueue();
      expect(later, [0, 1]);

      // 新窗口锚定在 base+150ms，第 3 次需等到 base+250ms。
      _fire(limiter, 'src', '2/100', later, 2);
      await pumpEventQueue();
      expect(later, [0, 1]);
      await clock.advance(const Duration(milliseconds: 99));
      expect(later, [0, 1]);
      await clock.advance(const Duration(milliseconds: 1));
      expect(later, [0, 1, 2]);
      expect(
        clock.current.difference(base).inMilliseconds,
        250,
      );
    });

    test('窗口锚定在窗口内首个请求的发起时刻', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      final base = clock.current;
      await clock.advance(const Duration(milliseconds: 20));

      final done = <int>[];
      _fire(limiter, 'src', '2/100', done, 0);
      _fire(limiter, 'src', '2/100', done, 1);
      await pumpEventQueue();
      expect(done, [0, 1]);

      // 窗口锚定在 base+20ms，第 3 次等到 base+120ms（不是 base+100ms）。
      _fire(limiter, 'src', '2/100', done, 2);
      await pumpEventQueue();
      expect(done, [0, 1]);
      await clock.advance(const Duration(milliseconds: 99)); // base+119
      expect(done, [0, 1]);
      await clock.advance(const Duration(milliseconds: 1)); // base+120
      expect(done, [0, 1, 2]);
      expect(clock.current.difference(base).inMilliseconds, 120);
    });
  });

  group('边界语义（官方文档未定义，按机制推算，未在真机验证）', () {
    test('0/N = 每 N ms 放行 1 次', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      final base = clock.current;
      final done = <int>[];
      _fire(limiter, 'src', '0/100', done, 0);
      _fire(limiter, 'src', '0/100', done, 1);
      _fire(limiter, 'src', '0/100', done, 2);
      await pumpEventQueue();
      expect(done, [0]);

      await clock.advance(const Duration(milliseconds: 100));
      expect(done, [0, 1]);
      await clock.advance(const Duration(milliseconds: 100));
      expect(done, [0, 1, 2]);
      expect(clock.current.difference(base).inMilliseconds, 200);
    });

    test('单值 0 与 M/0 等效不限速', () async {
      for (final rate in <String>['0', '20/0', '0/0']) {
        final clock = _FakeClock();
        final limiter = SourceRateLimiter(
          now: () => clock.current,
          schedule: clock.schedule,
        );
        final done = <int>[];
        for (var i = 0; i < 5; i++) {
          _fire(limiter, 'src', rate, done, i);
        }
        await pumpEventQueue();
        expect(done, [0, 1, 2, 3, 4], reason: 'rate=$rate');
        expect(clock.pendingTimers, 0, reason: 'rate=$rate');
      }
    });
  });

  group('并行与预约撤销', () {
    test('配额内多个请求同时在飞', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      final started = <int>[];
      final gates = <Completer<void>>[Completer<void>(), Completer<void>()];
      final runs = <Future<void>>[];
      for (var i = 0; i < 2; i++) {
        final id = i;
        runs.add(
          limiter.run<void>('src', '2/1000', () async {
            started.add(id);
            await gates[id].future;
          }),
        );
      }
      await pumpEventQueue();
      // 两个请求都已在执行且未完成。
      expect(started, [0, 1]);

      // 配额已满，第三个请求需要等待。
      final done = <int>[];
      _fire(limiter, 'src', '2/1000', done, 2);
      await pumpEventQueue();
      expect(done, isEmpty);

      gates[0].complete();
      gates[1].complete();
      await Future.wait(runs);
      // 前两个 action 结束不释放窗口配额，第三个仍等到 t=1000ms。
      expect(done, isEmpty);
      await clock.advance(const Duration(milliseconds: 1000));
      expect(done, [2]);
    });

    test('等待期取消：撤销预约并重抛，不永久阻塞后续请求', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      await limiter.acquire('src', '100');

      final cancel = Completer<void>();
      Object? error;
      final waiting = limiter
          .acquire('src', '100', cancelSignal: cancel.future)
          .then<void>((_) {}, onError: (Object e) {
            error = e;
          });
      await pumpEventQueue();
      expect(error, isNull);

      cancel.complete();
      await waiting;
      expect(error, isA<SourceRateCancelledException>());

      final done = <int>[];
      _fire(limiter, 'src', '100', done, 0);
      await pumpEventQueue();
      expect(done, isEmpty);
      await clock.advance(const Duration(milliseconds: 100));
      expect(done, [0]);
    });

    test('等待超时：抛 TimeoutException，不阻塞后续请求', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      await limiter.acquire('src', '100');

      await expectLater(
        limiter.acquire('src', '100', timeout: const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );

      final done = <int>[];
      _fire(limiter, 'src', '100', done, 0);
      await pumpEventQueue();
      expect(done, isEmpty);
      await clock.advance(const Duration(milliseconds: 100));
      expect(done, [0]);
    });

    test('action 抛异常时预约按时间自然过期', () async {
      final clock = _FakeClock();
      final limiter = SourceRateLimiter(
        now: () => clock.current,
        schedule: clock.schedule,
      );
      await expectLater(
        limiter.run<void>('src', '100', () async {
          throw StateError('boom');
        }),
        throwsA(isA<StateError>()),
      );

      final done = <int>[];
      _fire(limiter, 'src', '100', done, 0);
      await pumpEventQueue();
      expect(done, isEmpty);
      await clock.advance(const Duration(milliseconds: 100));
      expect(done, [0]);
    });
  });
}
