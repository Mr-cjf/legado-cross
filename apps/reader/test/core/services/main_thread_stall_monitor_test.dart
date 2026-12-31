import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/main_thread_stall_monitor.dart';

void main() {
  group('MainThreadStallMonitor', () {
    test('默认配置为 500ms 心跳 / 1000ms 阈值 / 30 秒 20 条，start 后进入运行态', () {
      final monitor = MainThreadStallMonitor();
      addTearDown(monitor.dispose);

      expect(monitor.period, const Duration(milliseconds: 500));
      expect(monitor.threshold, const Duration(milliseconds: 1000));
      expect(monitor.maxLogsPerWindow, 20);
      expect(monitor.logWindow, const Duration(seconds: 30));
      expect(monitor.isRunning, isFalse);

      monitor.start();
      expect(monitor.isRunning, isTrue);
    });

    test('短周期心跳间隔未超过阈值时不触发回调', () async {
      final stalls = <int>[];
      final monitor = MainThreadStallMonitor(
        period: const Duration(milliseconds: 5),
        threshold: const Duration(milliseconds: 500),
        onStall: stalls.add,
      );
      addTearDown(monitor.dispose);

      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(stalls, isEmpty);
    });

    test('相邻心跳间隔严格大于阈值时触发，并带回停顿毫秒', () async {
      // 注入时钟：每次读取都前进 120ms，模拟心跳被阻塞 120ms 后才到达。
      var now = DateTime(2026, 1, 1);
      final stalls = <int>[];
      final monitor = MainThreadStallMonitor(
        period: const Duration(milliseconds: 5),
        threshold: const Duration(milliseconds: 100),
        onStall: stalls.add,
        clock: () => now = now.add(const Duration(milliseconds: 120)),
      );
      addTearDown(monitor.dispose);

      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(stalls, isNotEmpty);
      expect(stalls.every((ms) => ms == 120), isTrue);
    });

    test('间隔恰好等于阈值不触发（仅严格大于才记）', () async {
      var now = DateTime(2026, 1, 1);
      final stalls = <int>[];
      final monitor = MainThreadStallMonitor(
        period: const Duration(milliseconds: 5),
        threshold: const Duration(milliseconds: 100),
        onStall: stalls.add,
        clock: () => now = now.add(const Duration(milliseconds: 100)),
      );
      addTearDown(monitor.dispose);

      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(stalls, isEmpty);
    });

    test('默认窗口内有界：30 秒内最多 20 条，窗口滑出后恢复记录', () async {
      // 每次读取时钟前进 50ms（> 10ms 阈值），远小于 30 秒窗口，
      // 于是持续卡顿只受条数上限约束。
      var step = const Duration(milliseconds: 50);
      var now = DateTime(2026, 1, 1);
      final stalls = <int>[];
      final monitor = MainThreadStallMonitor(
        period: const Duration(milliseconds: 1),
        threshold: const Duration(milliseconds: 10),
        onStall: stalls.add,
        clock: () => now = now.add(step),
      );
      addTearDown(monitor.dispose);

      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(stalls.length, 20, reason: '30 秒窗口内最多输出 20 条');
      expect(stalls.every((ms) => ms == 50), isTrue);

      // 下一次心跳跨过整个窗口：旧记录全部滑出，恢复记录。
      step = const Duration(seconds: 31);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(stalls.length, greaterThan(20));
    });

    test('start / dispose 幂等，dispose 后不再触发回调', () async {
      var now = DateTime(2026, 1, 1);
      final stalls = <int>[];
      final monitor = MainThreadStallMonitor(
        period: const Duration(milliseconds: 2),
        threshold: const Duration(milliseconds: 10),
        onStall: stalls.add,
        clock: () => now = now.add(const Duration(milliseconds: 50)),
      );

      monitor.start();
      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final before = stalls.length;
      expect(before, greaterThan(0));

      monitor.dispose();
      monitor.dispose();
      expect(monitor.isRunning, isFalse);
      monitor.start();
      expect(monitor.isRunning, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(stalls.length, before);
    });

    test('回调抛异常不影响后续心跳继续记录', () async {
      var now = DateTime(2026, 1, 1);
      var calls = 0;
      final monitor = MainThreadStallMonitor(
        period: const Duration(milliseconds: 2),
        threshold: const Duration(milliseconds: 10),
        onStall: (ms) {
          calls += 1;
          throw StateError('落点异常');
        },
        clock: () => now = now.add(const Duration(milliseconds: 50)),
      );
      addTearDown(monitor.dispose);

      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(calls, greaterThan(1));
    });
  });
}
