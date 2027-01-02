import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/log_context.dart';
import 'package:legado_cross/core/logging/log_event.dart';

final RegExp _requestIdPattern = RegExp(r'^r-[0-9a-z]{8,32}$');
final RegExp _taskIdPattern = RegExp(r'^t-[0-9a-z]{8,32}$');

void main() {
  group('LogContext 构造与校验', () {
    test('root 上下文无 ID；空上下文与 root 相等', () {
      final root = LogContext.root();
      expect(root.taskId, isNull);
      expect(root.requestId, isNull);
      expect(root, LogContext());
      expect(root.hashCode, LogContext().hashCode);
      expect(root.toString(), 'LogContext(taskId: null, requestId: null)');
    });

    test('合法 ID 构造成功', () {
      final task = LogContext(taskId: 't-abcdefgh', requestId: 'r-12345678');
      expect(task.taskId, 't-abcdefgh');
      expect(task.requestId, 'r-12345678');
      final op = LogContext(taskId: 'op-12');
      expect(op.taskId, 'op-12');
      expect(op, isNot(task));
      expect(LogContext(taskId: 'op-12'), op);
      expect(LogContext(taskId: 'op-12').hashCode, op.hashCode);
    });

    test('非法 taskId 抛 LogValidationException（不携带原值）', () {
      for (final bad in <String>['', 't-1234567', 'op-1234567890', 'x-1234', 'https://host/']) {
        try {
          LogContext(taskId: bad);
          fail('taskId=$bad 应被拒绝');
        } on LogValidationException catch (error) {
          expect(error.reason, 'invalid_task_id');
          expect(error.toString(), isNot(contains('https://')));
        }
      }
    });

    test('非法 requestId 抛 LogValidationException', () {
      for (final bad in <String>['', 'r-1234567', 'r-ABCdefgh', 'r-1234-678']) {
        expect(
          () => LogContext(requestId: bad),
          throwsA(
            isA<LogValidationException>().having(
              (error) => error.reason,
              'reason',
              'invalid_request_id',
            ),
          ),
          reason: bad,
        );
      }
    });
  });

  group('ID 生成', () {
    test('generateTaskId 格式符合契约且不重复', () {
      final ids = <String>{};
      for (var i = 0; i < 300; i++) {
        final id = LogContext.generateTaskId();
        expect(_taskIdPattern.hasMatch(id), isTrue, reason: id);
        expect(isValidLogTaskId(id), isTrue);
        ids.add(id);
      }
      expect(ids.length, 300);
    });

    test('generateRequestId 格式符合契约且会话内唯一', () {
      final ids = <String>{};
      for (var i = 0; i < 300; i++) {
        final id = LogContext.generateRequestId();
        expect(_requestIdPattern.hasMatch(id), isTrue, reason: id);
        expect(isValidLogRequestId(id), isTrue);
        ids.add(id);
      }
      expect(ids.length, 300);
    });

    test('operationTaskId 由操作号派生 op-<n> 并有界', () {
      expect(LogContext.operationTaskId(0), 'op-0');
      expect(LogContext.operationTaskId(12), 'op-12');
      expect(LogContext.operationTaskId(999999999), 'op-999999999');
      expect(isValidLogTaskId('op-12'), isTrue);
      expect(() => LogContext.operationTaskId(-1), throwsA(isA<LogValidationException>()));
      expect(() => LogContext.operationTaskId(1000000000), throwsA(isA<LogValidationException>()));
    });

    test('生成的 ID 可直接用于事件构造', () {
      final context = LogContext(taskId: LogContext.generateTaskId())
          .forRequest(LogContext.generateRequestId());
      final event = LogEvent.httpCompleted(
        level: LogLevel.info,
        requestId: context.requestId!,
        taskId: context.taskId,
        statusCode: 200,
        durationMs: 10,
        timestamp: DateTime.utc(2027, 1, 2, 8, 30),
      );
      expect(event.requestId, context.requestId);
      expect(event.taskId, context.taskId);
      expect(event.toJsonLine(), endsWith('\n'));
    });
  });

  group('作用域派生', () {
    test('forTask 替换 taskId 且不继承 requestId', () {
      final parent = LogContext(taskId: 'op-1', requestId: 'r-abcdefgh');
      final child = parent.forTask('t-abcdefgh');
      expect(child.taskId, 't-abcdefgh');
      expect(child.requestId, isNull);
      expect(parent.taskId, 'op-1');
      expect(parent.requestId, 'r-abcdefgh');
    });

    test('forRequest 保留 taskId 并附加 requestId', () {
      final op = LogContext(taskId: 'op-12');
      final request = op.forRequest('r-7k2m9x4q');
      expect(request.taskId, 'op-12');
      expect(request.requestId, 'r-7k2m9x4q');
      expect(op.requestId, isNull);
      final replaced = request.forRequest('r-zzzzzzzz');
      expect(replaced.taskId, 'op-12');
      expect(replaced.requestId, 'r-zzzzzzzz');
    });

    test('forTask/forRequest 校验非法 ID', () {
      final ctx = LogContext(taskId: 'op-1');
      expect(() => ctx.forTask('bad'), throwsA(isA<LogValidationException>()));
      expect(() => ctx.forRequest('bad'), throwsA(isA<LogValidationException>()));
    });
  });

  group('Zone 绑定与隔离', () {
    test('作用域外 current 为 null', () {
      expect(LogContext.current, isNull);
    });

    test('run 在同步与异步等待期间都可见上下文，结束后恢复', () async {
      final context = LogContext(taskId: 'op-1', requestId: 'r-abcdefgh');
      expect(LogContext.current, isNull);
      final observed = await LogContext.run(context, () async {
        expect(LogContext.current, context);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        expect(LogContext.current, context);
        return LogContext.current;
      });
      expect(observed, context);
      expect(LogContext.current, isNull);
    });

    test('runSync 同步可见并恢复', () {
      final context = LogContext(taskId: 't-abcdefgh');
      final seen = LogContext.runSync(context, () => LogContext.current);
      expect(seen, context);
      expect(LogContext.current, isNull);
      final seenOuter = LogContext.runSync(context, () {
        return LogContext.runSync(LogContext(taskId: 'op-2'), () => LogContext.current);
      });
      expect(seenOuter, LogContext(taskId: 'op-2'));
    });

    test('嵌套作用域覆盖外层并在退出后恢复外层', () async {
      final outer = LogContext(taskId: 'op-1', requestId: 'r-abcdefgh');
      final inner = LogContext(taskId: 't-12345678');
      await LogContext.run(outer, () async {
        expect(LogContext.current, outer);
        await LogContext.run(inner, () async {
          expect(LogContext.current, inner);
          await Future<void>.delayed(Duration.zero);
          expect(LogContext.current, inner);
        });
        expect(LogContext.current, outer);
        await Future<void>.delayed(Duration.zero);
        expect(LogContext.current, outer);
      });
      expect(LogContext.current, isNull);
    });

    test('异常在作用域内可见上下文并向外传播，结束后恢复', () async {
      final context = LogContext(taskId: 'op-7');
      LogContext? seenInCatch;
      try {
        await LogContext.run(context, () async {
          await Future<void>.delayed(Duration.zero);
          expect(LogContext.current, context);
          throw StateError('boom');
        });
      } on StateError {
        seenInCatch = LogContext.current;
      }
      expect(seenInCatch, isNull);
      expect(LogContext.current, isNull);
    });

    test('并发作用域互不串扰（交错 await 验证隔离）', () async {
      final contexts = <LogContext>[
        for (var i = 0; i < 40; i++)
          LogContext(taskId: 'op-$i', requestId: 'r-${i.toString().padLeft(8, '0')}'),
      ];
      final results = await Future.wait(<Future<LogContext?>>[
        for (var i = 0; i < contexts.length; i++)
          LogContext.run(contexts[i], () async {
            for (var step = 0; step < 5; step++) {
              await Future<void>.delayed(Duration(microseconds: (i % 7) + step));
              expect(LogContext.current, contexts[i], reason: 'i=$i step=$step');
            }
            return LogContext.current;
          }),
      ]);
      for (var i = 0; i < contexts.length; i++) {
        expect(results[i], contexts[i]);
      }
      expect(LogContext.current, isNull);
    });

    test('晚到的异步回调仍看到自己原来的上下文（不串到后续操作）', () async {
      final first = LogContext(taskId: 'op-1', requestId: 'r-aaaaaaaa');
      final second = LogContext(taskId: 'op-2', requestId: 'r-bbbbbbbb');
      final lateCompleter = Completer<void>();
      LogContext? lateSeen;

      final firstFuture = LogContext.run(first, () async {
        // 安排一个在作用域结束后才触发的回调。
        Future<void>.delayed(const Duration(milliseconds: 20), () {
          lateSeen = LogContext.current;
          lateCompleter.complete();
        });
        return 'first-done';
      });
      expect(await firstFuture, 'first-done');
      expect(LogContext.current, isNull);

      final secondResult = await LogContext.run(second, () async {
        expect(LogContext.current, second);
        await lateCompleter.future;
        expect(LogContext.current, second);
        return LogContext.current;
      });
      expect(lateSeen, first);
      expect(secondResult, second);
      expect(LogContext.current, isNull);
    });

    test('run 保留 body 返回值与异常语义', () async {
      final context = LogContext(taskId: 'op-3');
      final value = await LogContext.run(context, () async {
        await Future<void>.delayed(Duration.zero);
        return 42;
      });
      expect(value, 42);
      await expectLater(
        LogContext.run<void>(context, () async {
          await Future<void>.delayed(Duration.zero);
          throw ArgumentError('bad');
        }),
        throwsA(isA<ArgumentError>()),
      );
      expect(LogContext.current, isNull);
    });

    test('Timer 回调在作用域结束后仍看到原上下文', () async {
      final context = LogContext(taskId: 'op-9');
      final completer = Completer<LogContext?>();
      await LogContext.run(context, () async {
        Timer(const Duration(milliseconds: 5), () {
          completer.complete(LogContext.current);
        });
      });
      expect(await completer.future, context);
      expect(LogContext.current, isNull);
    });
  });
}
