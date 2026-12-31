import 'package:js_interpreter/js_interpreter.dart';

import 'js_async_host.dart';
import 'js_execution_context.dart';

const Duration _sleepSafetyLimit = Duration(seconds: 30);

/// 构造只开放 `Packages.java.lang.Thread.sleep(ms)` 的只读宿主对象。
JSObject createPackagesSleepBridge({
  required JsAsyncHost host,
  required JsExecutionContext execution,
}) {
  final thread = JSObject();
  thread.defineProperty(
    'sleep',
    PropertyDescriptor(
      value: host.bind('Packages.java.lang.Thread.sleep', (args) async {
        if (args.length != 1 || args.single is! num) {
          throw StateError('E_SLEEP_ARGUMENT');
        }
        final milliseconds = args.single! as num;
        if (!milliseconds.isFinite ||
            milliseconds < 0 ||
            milliseconds != milliseconds.truncateToDouble()) {
          throw StateError('E_SLEEP_ARGUMENT');
        }
        if (milliseconds > _sleepSafetyLimit.inMilliseconds) {
          throw StateError('E_SLEEP_LIMIT');
        }

        execution.checkActive();
        final duration = Duration(milliseconds: milliseconds.toInt());
        if (duration > execution.remaining) {
          throw StateError('E_SLEEP_BUDGET');
        }
        await execution.sleep(duration);
        return null;
      }),
      writable: false,
      enumerable: true,
      configurable: false,
    ),
  );

  final lang = JSObject();
  lang.defineProperty(
    'Thread',
    PropertyDescriptor(
      value: thread,
      writable: false,
      enumerable: true,
      configurable: false,
    ),
  );

  final java = JSObject();
  java.defineProperty(
    'lang',
    PropertyDescriptor(
      value: lang,
      writable: false,
      enumerable: true,
      configurable: false,
    ),
  );

  final packages = JSObject();
  packages.defineProperty(
    'java',
    PropertyDescriptor(
      value: java,
      writable: false,
      enumerable: true,
      configurable: false,
    ),
  );
  return packages;
}
