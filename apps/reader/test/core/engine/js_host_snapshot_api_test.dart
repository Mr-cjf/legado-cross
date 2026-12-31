/// 宿主存储快照 API 测试：`JsRuleVariables`、`InMemoryJsHostCache` 与
/// `FileCookieStore`。
///
/// 覆盖：
/// - 按源导出不可变快照；缺源/空白/已关闭返回空；旧快照不随后续写入变化；
/// - 整体替换的容量记账与原子拒绝（空白键、超长、条目数、分区数、总量、
///   非法值类型）；
/// - 空映射删除分区并回收容量；空白 `sourceKey` 拒绝；替换后既有视图/桥
///   立即可见；
/// - `FileCookieStore.snapshot()` 委托底层内存存储（含会话 Cookie），并已通过
///   `PersistableCookieStore` 接口暴露。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/in_memory_js_host_cache.dart';
import 'package:legado_cross/core/engine/js_rule_variables.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/core/persistence/file_cookie_store.dart';

void main() {
  group('JsRuleVariables 快照 API', () {
    test('snapshotFor 按源导出不可变副本，缺源/空白/已关闭返回空', () {
      final variables = JsRuleVariables();
      final viewA = variables.bind('source-a');
      final viewB = variables.bind('source-b');
      expect(viewA.put('k1', 'v1'), JsRuleVariableWriteResult.written);
      expect(viewA.put('k2', 'v2'), JsRuleVariableWriteResult.written);
      expect(viewB.put('k1', 'other'), JsRuleVariableWriteResult.written);

      final snapshotA = variables.snapshotFor('source-a');
      expect(snapshotA, <String, String>{'k1': 'v1', 'k2': 'v2'});
      expect(variables.snapshotFor('source-b'), <String, String>{
        'k1': 'other',
      });
      expect(variables.snapshotFor('missing'), isEmpty);
      expect(variables.snapshotFor(null), isEmpty);
      expect(variables.snapshotFor('   '), isEmpty);
      expect(() => snapshotA['k3'] = 'x', throwsUnsupportedError);

      // 旧快照不随后续写入变化；新快照反映最新值。
      expect(viewA.put('k1', 'v1-new'), JsRuleVariableWriteResult.written);
      expect(variables.snapshotFor('source-a'), <String, String>{
        'k1': 'v1-new',
        'k2': 'v2',
      });
      expect(snapshotA['k1'], 'v1');

      // 空白 sourceKey 的临时视图不进共享区，也不出现在快照里。
      final ephemeral = variables.bind('  ');
      expect(ephemeral.put('temp', 't'), JsRuleVariableWriteResult.written);
      expect(variables.snapshotFor('  '), isEmpty);
      expect(variables.sourceCount, 2);

      variables.close();
      expect(variables.snapshotFor('source-a'), isEmpty);
    });

    test('replaceSource 整体替换源分区并正确记账', () {
      final variables = JsRuleVariables();
      final view = variables.bind('source-a');
      expect(
        variables.replaceSource('source-a', <String, String>{'old': 'v'}),
        isTrue,
      );
      expect(view.get('old'), 'v');

      expect(
        variables.replaceSource('source-a', <String, String>{
          'k1': 'v1',
          'k2': 'v2',
        }),
        isTrue,
      );
      expect(variables.snapshotFor('source-a'), <String, String>{
        'k1': 'v1',
        'k2': 'v2',
      });
      expect(view.get('old'), isNull);
      expect(view.get('k1'), 'v1');
      expect(variables.totalLength, 8);
      expect(variables.sourceCount, 1);

      expect(
        variables.replaceSource('source-b', <String, String>{'x': 'y'}),
        isTrue,
      );
      expect(variables.sourceCount, 2);
      expect(variables.totalLength, 10);

      // 空映射删除分区并回收容量（缺分区幂等）。
      expect(
        variables.replaceSource('source-a', const <String, String>{}),
        isTrue,
      );
      expect(variables.sourceCount, 1);
      expect(variables.snapshotFor('source-a'), isEmpty);
      expect(view.get('k1'), isNull);
      expect(variables.totalLength, 2);

      expect(
        variables.replaceSource('missing', const <String, String>{}),
        isTrue,
      );
      expect(variables.sourceCount, 1);
      expect(variables.totalLength, 2);
    });

    test('replaceSource 超限原子拒绝且不改既有状态', () {
      final variables = JsRuleVariables(
        maxEntries: 2,
        maxKeyLength: 4,
        maxValueLength: 4,
        maxTotalLength: 12,
        maxSources: 2,
      );
      expect(
        variables.replaceSource('source-a', <String, String>{'k1': 'v1'}),
        isTrue,
      );
      final before = variables.snapshotFor('source-a');
      final beforeTotal = variables.totalLength;

      // 空白键、键超长、值超长、条目数超限。
      expect(
        variables.replaceSource('source-a', <String, String>{'  ': 'v'}),
        isFalse,
      );
      expect(
        variables.replaceSource('source-a', <String, String>{'12345': 'v'}),
        isFalse,
      );
      expect(
        variables.replaceSource('source-a', <String, String>{'k': '12345'}),
        isFalse,
      );
      expect(
        variables.replaceSource('source-a', <String, String>{
          'k1': 'v1',
          'k2': 'v2',
          'k3': 'v3',
        }),
        isFalse,
      );
      expect(variables.snapshotFor('source-a'), before);
      expect(variables.totalLength, beforeTotal);
      expect(variables.sourceCount, 1);
      expect(variables.snapshotFor('source-b'), isEmpty);
    });

    test('replaceSource 总量超限原子拒绝（同源与跨源）', () {
      final variables = JsRuleVariables(maxTotalLength: 8);
      expect(
        variables.replaceSource('source-a', <String, String>{
          'k1': 'v1',
          'k2': 'v2',
        }),
        isTrue,
      );
      expect(variables.totalLength, 8);

      expect(
        variables.replaceSource('source-a', <String, String>{
          'k1': 'v1',
          'k2': 'v2',
          'k3': 'v3',
        }),
        isFalse,
      );
      expect(
        variables.replaceSource('source-b', <String, String>{'k': 'v'}),
        isFalse,
      );
      expect(variables.snapshotFor('source-a'), <String, String>{
        'k1': 'v1',
        'k2': 'v2',
      });
      expect(variables.snapshotFor('source-b'), isEmpty);
      expect(variables.totalLength, 8);
      expect(variables.sourceCount, 1);
    });

    test('replaceSource 校验源数与空白键/已关闭状态', () {
      final variables = JsRuleVariables(maxSources: 1);
      expect(
        variables.replaceSource('source-a', <String, String>{'k': 'v'}),
        isTrue,
      );
      expect(
        variables.replaceSource('source-b', <String, String>{'k': 'v'}),
        isFalse,
      );
      expect(variables.sourceCount, 1);
      expect(variables.snapshotFor('source-b'), isEmpty);

      expect(
        variables.replaceSource('   ', <String, String>{'k': 'v'}),
        isFalse,
      );
      expect(variables.sourceCount, 1);

      variables.close();
      expect(
        variables.replaceSource('source-a', <String, String>{'k': 'v'}),
        isFalse,
      );
      expect(variables.snapshotFor('source-a'), isEmpty);
    });
  });

  group('InMemoryJsHostCache 快照 API', () {
    test('snapshotFor 按源导出不可变副本，缺源/空白返回空', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];
      final bridgeA = cache.bridgeFor(
        'source-a',
        onError: (c, m) => errors.add('$c:$m'),
      );
      final bridgeB = cache.bridgeFor(
        'source-b',
        onError: (c, m) => errors.add('$c:$m'),
      );
      bridgeA['putMemory']('count', 3);
      bridgeA['putMemory']('label', 'x');
      bridgeB['putMemory']('count', 9);

      final snapshotA = cache.snapshotFor('source-a');
      expect(snapshotA, <String, Object>{'count': 3, 'label': 'x'});
      expect(cache.snapshotFor('source-b'), <String, Object>{'count': 9});
      expect(cache.snapshotFor('missing'), isEmpty);
      expect(cache.snapshotFor(null), isEmpty);
      expect(cache.snapshotFor('   '), isEmpty);
      expect(() => snapshotA['x'] = 1, throwsUnsupportedError);

      bridgeA['putMemory']('count', 4);
      expect(cache.snapshotFor('source-a'), <String, Object>{
        'count': 4,
        'label': 'x',
      });
      expect(snapshotA['count'], 3);
      expect(errors, isEmpty);
    });

    test('replaceBucket 整体替换分区并正确记账', () {
      final cache = InMemoryJsHostCache();
      final errors = <String>[];
      final bridge = cache.bridgeFor(
        'source-a',
        onError: (c, m) => errors.add('$c:$m'),
      );
      bridge['putMemory']('old', 'v');

      expect(
        cache.replaceBucket('source-a', <String, Object?>{
          'count': 3,
          'flag': true,
          'label': 'x',
        }),
        isTrue,
      );
      expect(cache.snapshotFor('source-a'), <String, Object>{
        'count': 3,
        'flag': true,
        'label': 'x',
      });
      expect(bridge['getFromMemory']('old'), isNull);
      expect(bridge['getFromMemory']('count'), 3);
      expect(cache.entryCountFor('source-a'), 3);
      expect(cache.bucketCount, 1);
      expect(cache.totalLength, 20);

      expect(
        cache.replaceBucket('source-b', <String, Object?>{'k': 'v'}),
        isTrue,
      );
      expect(cache.bucketCount, 2);
      expect(cache.totalLength, 22);

      // 空映射删除分区并回收容量（缺分区幂等）。
      expect(
        cache.replaceBucket('source-a', const <String, Object?>{}),
        isTrue,
      );
      expect(cache.bucketCount, 1);
      expect(cache.snapshotFor('source-a'), isEmpty);
      expect(cache.totalLength, 2);
      expect(bridge['getFromMemory']('count'), isNull);

      expect(cache.replaceBucket('missing', const <String, Object?>{}), isTrue);
      expect(cache.bucketCount, 1);
      expect(errors, isEmpty);
    });

    test('replaceBucket 拒绝非法值与超限且不改既有状态', () {
      final cache = InMemoryJsHostCache(
        maxEntries: 2,
        maxKeyLength: 4,
        maxValueLength: 4,
        maxTotalLength: 16,
        maxBuckets: 1,
      );
      expect(
        cache.replaceBucket('source-a', <String, Object?>{'k1': 'v1'}),
        isTrue,
      );
      final before = cache.snapshotFor('source-a');
      final beforeTotal = cache.totalLength;

      expect(
        cache.replaceBucket('source-a', <String, Object?>{'k': null}),
        isFalse,
      );
      expect(
        cache.replaceBucket('source-a', <String, Object?>{
          'k': <Object?>[1],
        }),
        isFalse,
      );
      expect(
        cache.replaceBucket('source-a', <String, Object?>{
          'k': <String, Object?>{'x': 1},
        }),
        isFalse,
      );
      expect(
        cache.replaceBucket('source-a', <String, Object?>{'k': double.nan}),
        isFalse,
      );
      expect(
        cache.replaceBucket('source-a', <String, Object?>{
          'k': double.infinity,
        }),
        isFalse,
      );
      expect(
        cache.replaceBucket('source-a', <String, Object?>{'12345': 'v'}),
        isFalse,
      );
      expect(
        cache.replaceBucket('source-a', <String, Object?>{'k': '12345'}),
        isFalse,
      );
      expect(
        cache.replaceBucket('source-a', <String, Object?>{
          'k1': 'v1',
          'k2': 'v2',
          'k3': 'v3',
        }),
        isFalse,
      );
      expect(cache.snapshotFor('source-a'), before);
      expect(cache.totalLength, beforeTotal);
      expect(cache.bucketCount, 1);
      expect(cache.entryCountFor('source-a'), 1);

      // 新分区超限（maxBuckets=1）与空白 sourceKey 拒绝。
      expect(
        cache.replaceBucket('source-b', <String, Object?>{'k': 'v'}),
        isFalse,
      );
      expect(cache.bucketCount, 1);
      expect(cache.snapshotFor('source-b'), isEmpty);
      expect(cache.replaceBucket('   ', <String, Object?>{'k': 'v'}), isFalse);
      expect(cache.replaceBucket('   ', const <String, Object?>{}), isFalse);
      expect(cache.bucketCount, 1);
    });

    test('replaceBucket 总量超限原子拒绝（同源与跨源）', () {
      final cache = InMemoryJsHostCache(maxTotalLength: 8);
      expect(
        cache.replaceBucket('source-a', <String, Object?>{
          'k1': 'v1',
          'k2': 'v2',
        }),
        isTrue,
      );
      expect(cache.totalLength, 8);

      expect(
        cache.replaceBucket('source-a', <String, Object?>{
          'k1': 'v1',
          'k2': 'v2',
          'k3': 'v3',
        }),
        isFalse,
      );
      expect(
        cache.replaceBucket('source-b', <String, Object?>{'k': 'v'}),
        isFalse,
      );
      expect(cache.snapshotFor('source-a'), <String, Object>{
        'k1': 'v1',
        'k2': 'v2',
      });
      expect(cache.snapshotFor('source-b'), isEmpty);
      expect(cache.totalLength, 8);
      expect(cache.bucketCount, 1);
    });
  });

  group('FileCookieStore 快照 API', () {
    late Directory tempDir;
    late String cookiesPath;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('legado_cookie_snap_');
      cookiesPath = '${tempDir.path}${Platform.pathSeparator}cookies.v1.json';
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('snapshot 委托底层内存存储，包含会话 Cookie 且不随后续写入变化', () async {
      final store = await FileCookieStore.open(AtomicJsonStore(cookiesPath));
      store.saveFromResponse('https://example.test/path', <String>[
        'session=abc; Path=/',
        'persist=xyz; Path=/; Max-Age=3600',
      ]);
      final snapshot = store.snapshot();
      expect(snapshot.map((cookie) => cookie.name).toSet(), <String>{
        'session',
        'persist',
      });
      final session = snapshot.firstWhere((cookie) => cookie.name == 'session');
      expect(session.expires, isNull);
      expect(session.value, 'abc');
      final persist = snapshot.firstWhere((cookie) => cookie.name == 'persist');
      expect(persist.expires, isNotNull);
      expect(persist.secure, isFalse);
      expect(() => snapshot.clear(), throwsUnsupportedError);

      store.clear('https://example.test/');
      expect(store.snapshot(), isEmpty);
      expect(snapshot.length, 2);
      await store.flush();
    });

    test('通过 PersistableCookieStore 接口暴露 snapshot', () async {
      final FileCookieStore store = await FileCookieStore.open(
        AtomicJsonStore(cookiesPath),
      );
      final PersistableCookieStore persistable = store;
      expect(persistable.snapshot(), isEmpty);

      store.saveFromResponse('https://example.test/', <String>[
        'sid=1; Path=/',
      ]);
      expect(persistable.snapshot().single.name, 'sid');
      expect(persistable.snapshot().single.value, '1');
      await store.flush();
    });
  });
}
