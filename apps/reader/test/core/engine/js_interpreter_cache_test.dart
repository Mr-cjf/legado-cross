/// JS 解释器实例跨求值复用（`js_interpreter_cache.dart`）测试。
///
/// 覆盖：
/// - in-process `JsInterpreterEvaluator` 的 30 条 wordCount 批量：30 个结果
///   一致且无诊断，解释器构造次数 ≤ 2（缓存命中）；
/// - worker isolate 的 `IsolateJsEvaluator` 同样 30 条批量一致（worker 级缓存
///   在 worker 内复用解释器）；
/// - 两个 sourceKey（不同 `jsLib`）交错求值不串值，两个 key 各自命中；
/// - 缓存命中时 `book` / `chapter` 每次显式设置（缺失时清成 `undefined`）；
/// - 脚本失败后剔除缓存条目，下一次求值重建解释器；
/// - `JsInterpreterCache` 自身：同键 30 次 lease 只构造 1 个解释器、在途回退
///   绝不并发共用同一 VM、容量淘汰、空闲过期、`discard` 剔除。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:js_interpreter/js_interpreter.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/isolate_js_evaluator.dart';
import 'package:legado_cross/core/engine/js_interpreter_cache.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

/// 得奇小说书源 `jsLib` 的 `towan` 字数格式化函数（与
/// `legado_js_library_rule_test.dart` 的同名用例保持一致）。
const String _jsLib = r'''function towan(e) {
    if(!e) return;
    if (e < 1e4) {
        return e + "字";
    } else {
        return (e / 1e4).toFixed(1) + "万字";
    }
}''';

/// 另一个书源的内联库：同名 `towan`，返回值完全不同（验证不串值）。
const String _jsLibB = r'''function towan(e) {
    return "乙:" + e;
}''';

/// 列表条目字数规则（`ruleExplore.wordCount`）：对条目内 `//script/text()`
/// 的结果做 `eval`。
const String _listWordCountRule =
    "//script/text()@js:\nif(result){\n\t eval(result)\n}";

/// 第 [n] 条（1..30）列表条目：字数为 `n*10000 + 1234`，`towan` 得到
/// `n.1万字`（避开 `toFixed` 的 .5 舍入边界，期望值可在 Dart 侧直接推出）。
String _itemHtml(int n) =>
    '<div class="bookbox"><div class="bookinfo">'
    '<div class="author">字数：<script>towan(\'${n}1234\')</script>万字</div>'
    '</div></div>';

/// 30 条批量的期望结果（`towan('n1234')` → `n.1万字`）。
final List<String> _batchExpected = <String>[
  for (var n = 1; n <= 30; n++) '$n.1万字',
];

/// 跑 30 条 wordCount 批量：逐条断言无诊断且只有一条结果，返回实测结果。
Future<List<String>> _runWordCountBatch(DefaultRuleEngine engine) async {
  final results = <String>[];
  for (var n = 1; n <= 30; n++) {
    final res = await engine.evaluate(
      RuleRequest(
        rule: _listWordCountRule,
        content: _itemHtml(n),
        mode: RuleResultMode.first,
        context: const RuleContext(jsLib: _jsLib),
      ),
    );
    expect(res.diagnostics, isEmpty, reason: '第 $n 条不应产生诊断');
    expect(res.values, hasLength(1), reason: '第 $n 条应只有一条结果');
    results.add(res.values.single);
  }
  return results;
}

/// 缓存键样例（同一书源、无 jsLib）。
const JsInterpreterCacheKey _keyA = JsInterpreterCacheKey(
  sourceKey: 'source-a',
  jsLib: '',
  enableToast: false,
  enableJsoup: false,
  hasCookieBridge: false,
);

/// 另一个 sourceKey 的缓存键。
const JsInterpreterCacheKey _keyB = JsInterpreterCacheKey(
  sourceKey: 'source-b',
  jsLib: '',
  enableToast: false,
  enableJsoup: false,
  hasCookieBridge: false,
);

/// 指定 sourceKey 的缓存键。
JsInterpreterCacheKey _keyOf(String sourceKey) => JsInterpreterCacheKey(
  sourceKey: sourceKey,
  jsLib: '',
  enableToast: false,
  enableJsoup: false,
  hasCookieBridge: false,
);

/// 缓存条目样例：库元数据均为空（缓存单元测试不关心 jsLib）。
JsInterpreterCacheEntry _entryFor(
  JsInterpreterCacheKey key,
  JSInterpreter interpreter,
) => JsInterpreterCacheEntry(
  key: key,
  interpreter: interpreter,
  libraryCode: null,
  libraryDiagnostic: null,
  libraryNames: const <String>{},
);

void main() {
  group('in-process JsInterpreterEvaluator 缓存复用', () {
    test('30 条 wordCount 批量：结果一致、无诊断，解释器构造 ≤ 2 个', () async {
      final evaluator = JsInterpreterEvaluator();
      addTearDown(evaluator.close);
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final results = await _runWordCountBatch(engine);

      expect(results, _batchExpected);
      final cache = evaluator.debugInterpreterCache;
      expect(
        cache.interpreterBuilds,
        lessThanOrEqualTo(2),
        reason: '30 次求值应复用同一解释器（最多初始化阶段重建 1 次）',
      );
      expect(cache.hits, greaterThanOrEqualTo(29));
    });

    test('两个 sourceKey 交错求值不串值，两个 key 各自命中', () async {
      final evaluator = JsInterpreterEvaluator();
      addTearDown(evaluator.close);
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      for (var i = 0; i < 15; i++) {
        final a = await engine.evaluate(
          RuleRequest(
            rule: _listWordCountRule,
            content: _itemHtml(1),
            mode: RuleResultMode.first,
            context: const RuleContext(sourceKey: 'source-a', jsLib: _jsLib),
          ),
        );
        expect(a.diagnostics, isEmpty);
        expect(a.values, <String>['1.1万字'], reason: '第 $i 轮 source-a 不串值');

        final b = await engine.evaluate(
          RuleRequest(
            rule: _listWordCountRule,
            content: _itemHtml(2),
            mode: RuleResultMode.first,
            context: const RuleContext(sourceKey: 'source-b', jsLib: _jsLibB),
          ),
        );
        expect(b.diagnostics, isEmpty);
        expect(
          b.values,
          <String>['乙:21234'],
          reason: '第 $i 轮 source-b 不串值（库函数不串用）',
        );
      }

      final cache = evaluator.debugInterpreterCache;
      expect(cache.interpreterBuilds, lessThanOrEqualTo(2));
      expect(cache.size, lessThanOrEqualTo(2));
      expect(cache.evictions, 0);
    });

    test('缓存命中时 book / chapter 显式清除，不沿用上一次求值', () async {
      final evaluator = JsInterpreterEvaluator();
      addTearDown(evaluator.close);

      final withContext = await evaluator.evaluate(
        'typeof book + "|" + typeof chapter',
        context: const RuleContext(
          sourceKey: 'source-book',
          book: <String, dynamic>{'name': '书甲'},
          chapter: <String, dynamic>{'title': '第一章'},
        ),
      );
      expect(withContext.diagnostics, isEmpty);
      expect(withContext.values, <String>['object|object']);

      final without = await evaluator.evaluate(
        'typeof book + "|" + typeof chapter',
        context: const RuleContext(sourceKey: 'source-book'),
      );
      expect(without.diagnostics, isEmpty);
      expect(without.values, <String>['undefined|undefined']);

      final cache = evaluator.debugInterpreterCache;
      expect(cache.interpreterBuilds, lessThanOrEqualTo(1));
      expect(cache.hits, greaterThanOrEqualTo(1));
    });

    test('脚本失败后剔除缓存条目，下一次求值重建解释器', () async {
      final evaluator = JsInterpreterEvaluator();
      addTearDown(evaluator.close);
      final cache = evaluator.debugInterpreterCache;

      final ok = await evaluator.evaluate(
        '1 + 1',
        context: const RuleContext(sourceKey: 'source-fail'),
      );
      expect(ok.diagnostics, isEmpty);
      expect(ok.values, <String>['2']);
      expect(cache.interpreterBuilds, 1);

      final bad = await evaluator.evaluate(
        'var x = ;',
        context: const RuleContext(sourceKey: 'source-fail'),
      );
      expect(bad.diagnostics, isNotEmpty);
      expect(cache.interpreterBuilds, 1, reason: '失败这一次仍复用同一条目');

      final rebuilt = await evaluator.evaluate(
        '2 + 2',
        context: const RuleContext(sourceKey: 'source-fail'),
      );
      expect(rebuilt.diagnostics, isEmpty);
      expect(rebuilt.values, <String>['4']);
      expect(
        cache.interpreterBuilds,
        2,
        reason: '失败后条目已被剔除，下一次求值必须重建解释器',
      );
      expect(cache.size, 1);
    });
  });

  group('worker isolate 缓存复用（IsolateJsEvaluator）', () {
    test('30 条 wordCount 批量：结果与 in-process 一致且无诊断', () async {
      final evaluator = IsolateJsEvaluator();
      addTearDown(evaluator.close);
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final results = await _runWordCountBatch(engine);

      expect(results, _batchExpected);
    });
  });

  group('JsInterpreterCache', () {
    test('同键 30 次 lease/release 只构造 1 个解释器', () {
      final cache = JsInterpreterCache();
      for (var i = 0; i < 30; i++) {
        final lease = cache.lease(
          key: _keyA,
          build: (interpreter) => _entryFor(_keyA, interpreter),
        );
        expect(lease.reused, i > 0);
        cache.release(lease.entry);
      }

      expect(cache.interpreterBuilds, 1);
      expect(cache.hits, 29);
      expect(cache.misses, 1);
      expect(cache.size, 1);
      expect(cache.evictions, 0);
    });

    test('同键条目在途时回退新建临时条目：绝不并发共用同一个 VM', () {
      final cache = JsInterpreterCache();
      final first = cache.lease(
        key: _keyA,
        build: (interpreter) => _entryFor(_keyA, interpreter),
      );
      final second = cache.lease(
        key: _keyA,
        build: (interpreter) => _entryFor(_keyA, interpreter),
      );

      expect(first.reused, isFalse);
      expect(second.reused, isFalse);
      expect(identical(first.entry, second.entry), isFalse);
      expect(
        identical(first.entry.interpreter, second.entry.interpreter),
        isFalse,
      );
      expect(cache.busyFallbacks, 1);
      expect(cache.interpreterBuilds, 2);
      expect(cache.size, 1, reason: '在途回退的临时条目不入缓存');
      expect(cache.hits, 0);
    });

    test('容量上限按最近最少使用淘汰，被淘汰的键需要重建', () {
      final cache = JsInterpreterCache(capacity: 2);
      for (final source in <String>['a', 'b']) {
        final key = _keyOf(source);
        final lease = cache.lease(
          key: key,
          build: (interpreter) => _entryFor(key, interpreter),
        );
        cache.release(lease.entry);
      }
      expect(cache.size, 2);
      expect(cache.interpreterBuilds, 2);

      final keyC = _keyOf('c');
      final third = cache.lease(
        key: keyC,
        build: (interpreter) => _entryFor(keyC, interpreter),
      );
      cache.release(third.entry);
      expect(cache.size, 2);
      expect(cache.evictions, 1, reason: '最早的 source-a 条目被淘汰');
      expect(cache.interpreterBuilds, 3);

      final keyA = _keyOf('a');
      final again = cache.lease(
        key: keyA,
        build: (interpreter) => _entryFor(keyA, interpreter),
      );
      expect(again.reused, isFalse, reason: 'source-a 已被淘汰，必须重建');
      expect(cache.interpreterBuilds, 4);
      cache.release(again.entry);
      expect(cache.size, 2);
    });

    test('空闲过期（idleTimeout 为零）后 lease 重建条目', () {
      final cache = JsInterpreterCache(idleTimeout: Duration.zero);
      final lease = cache.lease(
        key: _keyA,
        build: (interpreter) => _entryFor(_keyA, interpreter),
      );
      expect(lease.reused, isFalse);
      cache.release(lease.entry);

      final second = cache.lease(
        key: _keyA,
        build: (interpreter) => _entryFor(_keyA, interpreter),
      );
      expect(second.reused, isFalse);
      expect(cache.interpreterBuilds, 2);
      expect(cache.evictions, 1);
      expect(cache.size, 1);
    });

    test('discard 剔除条目后重新 lease 会重建解释器', () {
      final cache = JsInterpreterCache();
      final first = cache.lease(
        key: _keyA,
        build: (interpreter) => _entryFor(_keyA, interpreter),
      );
      expect(cache.size, 1);

      cache.discard(first.entry);
      expect(cache.size, 0);
      expect(cache.evictions, 1);
      // release 已剔除的条目静默忽略（调用方不必判断条目是否还在缓存里）。
      cache.release(first.entry);
      expect(cache.size, 0);

      final second = cache.lease(
        key: _keyA,
        build: (interpreter) => _entryFor(_keyA, interpreter),
      );
      expect(second.reused, isFalse);
      expect(cache.interpreterBuilds, 2);
      expect(cache.size, 1);
      cache.release(second.entry);
    });

    test('不同 sourceKey / jsLib / 桥开关各自成条目，不共用解释器', () {
      final cache = JsInterpreterCache();
      final keys = <JsInterpreterCacheKey>[
        _keyA,
        _keyB,
        const JsInterpreterCacheKey(
          sourceKey: 'source-a',
          jsLib: 'function towan(e) { return e; }',
          enableToast: false,
          enableJsoup: false,
          hasCookieBridge: false,
        ),
        const JsInterpreterCacheKey(
          sourceKey: 'source-a',
          jsLib: '',
          enableToast: true,
          enableJsoup: false,
          hasCookieBridge: false,
        ),
        const JsInterpreterCacheKey(
          sourceKey: 'source-a',
          jsLib: '',
          enableToast: false,
          enableJsoup: true,
          hasCookieBridge: false,
        ),
        const JsInterpreterCacheKey(
          sourceKey: 'source-a',
          jsLib: '',
          enableToast: false,
          enableJsoup: false,
          hasCookieBridge: true,
        ),
      ];
      for (final key in keys) {
        final lease = cache.lease(key: key, build: (i) => _entryFor(key, i));
        expect(lease.reused, isFalse, reason: '键不同绝不复用其他条目的解释器');
      }
      // 6 个键各建一次；容量 3，超出后按 LRU 淘汰（全部在途时淘汰最旧在途）。
      expect(cache.interpreterBuilds, keys.length);
      expect(cache.hits, 0);
      expect(cache.size, JsInterpreterCache.defaultCapacity);
    });
  });
}
