/// JS 宿主 `cache.*` 内存桥（[InMemoryJsHostCache]）测试。
///
/// 覆盖：
/// - 按实例持有、按内部 `sourceKey` 分区隔离；缺标识只在当次桥可见；
/// - `getFromMemory` 缺失返回 null、`putMemory` 覆盖、`deleteMemory` 删除；
/// - 键类型/值类型校验与 `E_JS_EXCEPTION` 脱敏上报；
/// - 键长、值长、条目数、总量上限，超限原子拒绝并上报 `E_RESOURCE_LIMIT`；
/// - 共享分区按需创建、删除末项回收、海量只读 `sourceKey` 不占分区；
/// - 共享分区数上限原子拒绝新分区且不驱逐已有分区；
/// - 通过 js_interpreter 的 JS 往返调用可用。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:js_interpreter/js_interpreter.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/in_memory_js_host_cache.dart';

void main() {
  group('InMemoryJsHostCache', () {
    test('按 sourceKey 分区隔离，缺标识只在当次可见', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];

      final a = cache.bridgeFor(
        'src-a',
        onError: (c, m) => errors.add('$c:$m'),
      );
      final b = cache.bridgeFor(
        'src-b',
        onError: (c, m) => errors.add('$c:$m'),
      );
      a['putMemory']('k', 'va');

      expect(a['getFromMemory']('k'), 'va');
      expect(b['getFromMemory']('k'), isNull);

      // 缺标识（null / 空白）只在当次桥对象内可见。
      final ephemeral = cache.bridgeFor(
        null,
        onError: (c, m) => errors.add('$c:$m'),
      );
      ephemeral['putMemory']('k', 'temp');
      expect(ephemeral['getFromMemory']('k'), 'temp');
      expect(a['getFromMemory']('k'), 'va');
      expect(
        cache.bridgeFor(
          '',
          onError: (c, m) => errors.add('$c:$m'),
        )['getFromMemory']('k'),
        isNull,
      );
      expect(cache.entryCountFor(null), 0);
      expect(cache.entryCountFor('src-a'), 1);
      expect(cache.entryCountFor('src-b'), 0);
      expect(errors, isEmpty);
    });

    test('缺失返回 null、覆盖写入、删除无害', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];
      final bridge = cache.bridgeFor(
        's',
        onError: (c, m) => errors.add('$c:$m'),
      );

      expect(bridge['getFromMemory']('missing'), isNull);
      bridge['putMemory']('k', 'v1');
      bridge['putMemory']('k', 'v2');
      expect(bridge['getFromMemory']('k'), 'v2');
      bridge['deleteMemory']('k');
      expect(bridge['getFromMemory']('k'), isNull);
      bridge['deleteMemory']('k');
      bridge['deleteMemory']('never');
      expect(cache.entryCountFor('s'), 0);
      expect(cache.totalLength, 0);
      expect(errors, isEmpty);
    });

    test('支持字符串、布尔与有限数字值', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];
      final bridge = cache.bridgeFor(
        's',
        onError: (c, m) => errors.add('$c:$m'),
      );

      bridge['putMemory']('s', 'text');
      bridge['putMemory']('b', true);
      bridge['putMemory']('i', 42);
      bridge['putMemory']('d', 1.5);

      expect(bridge['getFromMemory']('s'), 'text');
      expect(bridge['getFromMemory']('b'), isTrue);
      expect(bridge['getFromMemory']('i'), 42);
      expect(bridge['getFromMemory']('d'), 1.5);
      expect(errors, isEmpty);
    });

    test('非法键/值类型上报脱敏 E_JS_EXCEPTION 且不写入', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];
      final bridge = cache.bridgeFor(
        's',
        onError: (c, m) => errors.add('$c:$m'),
      );

      bridge['putMemory'](1, 'v');
      bridge['putMemory']('k', null);
      bridge['putMemory']('k', <String, dynamic>{'a': 1});
      bridge['putMemory']('k', <dynamic>[1]);
      bridge['putMemory']('k', double.nan);
      bridge['putMemory']('k', double.infinity);
      bridge['getFromMemory'](null);
      bridge['deleteMemory'](2);

      expect(cache.entryCountFor('s'), 0);
      expect(cache.totalLength, 0);
      expect(errors, <String>[
        '${RuleDiagnosticCode.jsException}:putMemory',
        '${RuleDiagnosticCode.jsException}:putMemory',
        '${RuleDiagnosticCode.jsException}:putMemory',
        '${RuleDiagnosticCode.jsException}:putMemory',
        '${RuleDiagnosticCode.jsException}:putMemory',
        '${RuleDiagnosticCode.jsException}:putMemory',
        '${RuleDiagnosticCode.jsException}:getFromMemory',
        '${RuleDiagnosticCode.jsException}:deleteMemory',
      ]);
      // 脱敏：错误回调只含错误码与成员名，不含键/值。
      expect(errors.every((e) => !e.contains('k') && !e.contains('v')), isTrue);
    });

    test('键长/值长/条目数/总量超限原子拒绝并上报 E_RESOURCE_LIMIT', () {
      final cache = InMemoryJsHostCache(
        maxEntries: 2,
        maxKeyLength: 4,
        maxValueLength: 5,
        maxTotalLength: 12,
      );
      final errors = <String>[];
      final bridge = cache.bridgeFor(
        's',
        onError: (c, m) => errors.add('$c:$m'),
      );

      bridge['putMemory']('toolong', 'v'); // 键超长
      expect(cache.entryCountFor('s'), 0);

      bridge['putMemory']('k', '123456'); // 值超长
      expect(cache.entryCountFor('s'), 0);

      bridge['putMemory']('k', '12345'); // 键 1 + 值 5 = 6
      expect(cache.totalLength, 6);

      // 覆盖同一键：1 + 5 = 6，总量不变，不触发上限。
      bridge['putMemory']('k', 'abcde');
      expect(cache.totalLength, 6);
      expect(cache.entryCountFor('s'), 1);

      bridge['putMemory']('a', 'b'); // 6 + 2 = 8
      expect(cache.entryCountFor('s'), 2);
      expect(cache.totalLength, 8);

      // 条目数上限：新键被拒绝且不影响已有条目。
      bridge['putMemory']('c', 'd');
      expect(cache.entryCountFor('s'), 2);
      expect(cache.totalLength, 8);
      expect(bridge['getFromMemory']('c'), isNull);
      expect(bridge['getFromMemory']('a'), 'b');

      // 总量上限：覆盖写超限被拒绝且保留旧值。
      bridge['putMemory']('a', '123456'); // 值超长先触发值上限
      expect(bridge['getFromMemory']('a'), 'b');
      expect(cache.totalLength, 8);

      expect(
        errors,
        everyElement('${RuleDiagnosticCode.resourceLimit}:putMemory'),
      );
      expect(errors.length, 4);
    });

    test('总量上限在覆盖写时原子拒绝，不同分区共享总量', () {
      final cache = InMemoryJsHostCache(
        maxEntries: 10,
        maxKeyLength: 16,
        maxValueLength: 16,
        maxTotalLength: 10,
      );
      final errors = <String>[];
      final a = cache.bridgeFor('a', onError: (c, m) => errors.add('$c:$m'));
      final b = cache.bridgeFor('b', onError: (c, m) => errors.add('$c:$m'));

      a['putMemory']('k', '1234'); // 5
      b['putMemory']('k', '1234'); // 5，总计 10
      expect(cache.totalLength, 10);

      a['putMemory']('k', '12345'); // 覆盖后 6，总计 11 超限
      expect(a['getFromMemory']('k'), '1234');
      expect(cache.totalLength, 10);
      expect(errors, <String>['${RuleDiagnosticCode.resourceLimit}:putMemory']);

      a['deleteMemory']('k'); // 释放 5，剩余 b 的 5
      expect(cache.totalLength, 5);
      a['putMemory']('k', '12345'); // 5 + 6 = 11 仍超限
      expect(a['getFromMemory']('k'), isNull);
      a['putMemory']('k', '1234'); // 5 + 5 = 10 恰好在上限内
      expect(a['getFromMemory']('k'), '1234');
      expect(cache.totalLength, 10);
    });

    test('JS 往返：getFromMemory/putMemory/deleteMemory 可经 js_interpreter 调用', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];
      final interpreter = JSInterpreter();
      interpreter.setGlobal(
        'cache',
        cache.bridgeFor('s', onError: (c, m) => errors.add('$c:$m')),
      );

      interpreter.evalToDart('cache.putMemory("k", "v")');
      expect(interpreter.evalToDart('cache.getFromMemory("k")'), 'v');
      interpreter.evalToDart('cache.putMemory("n", 7)');
      expect(interpreter.evalToDart('cache.getFromMemory("n")'), 7);
      interpreter.evalToDart('cache.deleteMemory("k")');
      expect(interpreter.evalToDart('cache.getFromMemory("k")'), isNull);
      expect(errors, isEmpty);
      expect(cache.entryCountFor('s'), 1);
    });

    test('缺失读取与删除不建立共享分区，成功写入才建桶', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];
      final bridge = cache.bridgeFor(
        'never-written',
        onError: (c, m) => errors.add('$c:$m'),
      );

      expect(bridge['getFromMemory']('k'), isNull);
      bridge['deleteMemory']('k');
      bridge['deleteMemory']('never');
      expect(cache.entryCountFor('never-written'), 0);
      expect(cache.bucketCount, 0);
      expect(cache.totalLength, 0);
      expect(errors, isEmpty);

      bridge['putMemory']('k', 'v');
      expect(cache.bucketCount, 1);
      expect(cache.entryCountFor('never-written'), 1);
      expect(cache.totalLength, 2);
    });

    test('删除末项回收共享分区，桥对象可再次写入重建', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];
      final bridge = cache.bridgeFor(
        's',
        onError: (c, m) => errors.add('$c:$m'),
      );

      bridge['putMemory']('k', 'v');
      expect(cache.bucketCount, 1);
      bridge['deleteMemory']('k');
      expect(cache.entryCountFor('s'), 0);
      expect(cache.bucketCount, 0);
      expect(cache.totalLength, 0);

      // 回收后同一桥对象再次写入会重新建分区并正确计数。
      bridge['putMemory']('k2', 'v2');
      expect(cache.bucketCount, 1);
      expect(bridge['getFromMemory']('k2'), 'v2');
      expect(cache.totalLength, 4);
      expect(errors, isEmpty);
    });

    test('非法类型与超限写入不建立共享分区', () {
      final cache = InMemoryJsHostCache(maxKeyLength: 2, maxValueLength: 2);
      final errors = <String>[];
      final bridge = cache.bridgeFor(
        'fresh',
        onError: (c, m) => errors.add('$c:$m'),
      );

      bridge['putMemory']('toolong', 'v');
      bridge['putMemory']('k', 'toolong');
      bridge['putMemory']('k', <dynamic>[1]);
      expect(cache.bucketCount, 0);
      expect(cache.totalLength, 0);
      expect(errors, <String>[
        '${RuleDiagnosticCode.resourceLimit}:putMemory',
        '${RuleDiagnosticCode.resourceLimit}:putMemory',
        '${RuleDiagnosticCode.jsException}:putMemory',
      ]);
    });

    test('共享分区数超限时原子拒绝新分区，不驱逐已有分区', () {
      final cache = InMemoryJsHostCache(maxBuckets: 2);
      final errors = <String>[];
      final a = cache.bridgeFor('a', onError: (c, m) => errors.add('$c:$m'));
      final b = cache.bridgeFor('b', onError: (c, m) => errors.add('$c:$m'));
      final c = cache.bridgeFor('c', onError: (c, m) => errors.add('$c:$m'));

      a['putMemory']('k', '1');
      b['putMemory']('k', '2');
      expect(cache.bucketCount, 2);

      c['putMemory']('k', '3');
      expect(errors, <String>['${RuleDiagnosticCode.resourceLimit}:putMemory']);
      expect(cache.bucketCount, 2);
      expect(cache.entryCountFor('c'), 0);
      expect(c['getFromMemory']('k'), isNull);
      expect(a['getFromMemory']('k'), '1');
      expect(b['getFromMemory']('k'), '2');

      // 未建分区的读取/删除不占分区，也不报错。
      expect(c['getFromMemory']('k'), isNull);
      c['deleteMemory']('k');
      expect(errors.length, 1);
      expect(cache.bucketCount, 2);

      // 已有分区继续写入不受分区数上限影响。
      b['putMemory']('k2', '4');
      expect(cache.bucketCount, 2);
      expect(b['getFromMemory']('k2'), '4');

      // 已有分区删除末项后回收，空出的分区名额可被新分区使用。
      a['deleteMemory']('k');
      expect(cache.bucketCount, 1);
      c['putMemory']('k', '3');
      expect(cache.bucketCount, 2);
      expect(c['getFromMemory']('k'), '3');
      expect(b['getFromMemory']('k'), '2');
    });

    test('海量从未命中的 sourceKey 不占用分区名额', () {
      final cache = InMemoryJsHostCache(maxBuckets: 2);
      final errors = <String>[];
      for (var i = 0; i < 500; i++) {
        final bridge = cache.bridgeFor(
          'source-$i',
          onError: (c, m) => errors.add('$c:$m'),
        );
        expect(bridge['getFromMemory']('k'), isNull);
        bridge['deleteMemory']('k');
      }
      expect(cache.bucketCount, 0);
      expect(errors, isEmpty);

      final a = cache.bridgeFor('a', onError: (c, m) => errors.add('$c:$m'));
      final b = cache.bridgeFor('b', onError: (c, m) => errors.add('$c:$m'));
      a['putMemory']('k', '1');
      b['putMemory']('k', '2');
      expect(cache.bucketCount, 2);
      expect(errors, isEmpty);
    });
  });
}
