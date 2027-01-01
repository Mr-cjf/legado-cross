/// 纯 Dart `js_interpreter` 解释器（[JSInterpreter]）的跨求值复用缓存。
///
/// 每次 `evaluate` 都新建 [JSInterpreter] 会重复付出固定开销：BytecodeVM 与
/// 内建 globals 初始化、宿主桥装配，以及书源内联库 `jsLib` 的预检与首求值。
/// 本缓存按「决定解释器内注入内容」的条件复用解释器实例（容量有界、空闲
/// 过期），把这些固定开销摊到同一书源的多次求值上：
///
/// - 缓存键 [JsInterpreterCacheKey]：`(sourceKey, jsLib, enableToast,
///   enableJsoup, hasCookieBridge)`——只有这些条件全相同才复用，`jsLib`
///   不同的书源绝不共用解释器（库函数会串用），`cookie` 桥存在与否也分开；
/// - 条目 [JsInterpreterCacheEntry]：解释器实例、`jsLib` 静态预检诊断、
///   `jsLib` 声明的全局名（脚本全局清理时跳过）、在途标记与最近使用时刻；
/// - 在途（`inUse`）条目绝不并发复用：同键第二次求值回退新建**不入缓存**的
///   临时解释器（[lease] 的 `reused` 为 false 且 `cacheBusy` 计入指标），
///   绝不让两次求值共用一个 VM；
/// - 求值必须重建的一切由 `JsInterpreterEvaluator` 在每次求值时自行重建：
///   `result` / `baseUrl` / `sourceKey` / `book` / `chapter`、`java` / `org` /
///   `Packages` / `cache` / `source` / `cookie` 宿主桥、超时预算、诊断收集与
///   cleanup。本缓存只负责实例复用、生命周期与指标。
library;

import 'package:flutter/foundation.dart' show immutable, visibleForTesting;
import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';

/// 解释器缓存键：只有这些条件全相同的求值才复用同一个解释器。
///
/// - [sourceKey]：书源分区键（`cache.*` / `java.get` / `source` 桥按它分区）；
/// - [jsLib]：书源内联库原文（trim 后）——库函数装在解释器全局作用域里，
///   不同的库（含预检失败的库，其诊断文案不同）必须分开缓存；
/// - [enableToast] / [enableJsoup]：是否注入 `java.toast` no-op 桥与
///   `org.jsoup` 桥（决定解释器里是否存在 `org` 全局对象）；
/// - [hasCookieBridge]：是否注入 `cookie` 桥。跨求值不重建的注入会被上一次
///   求值留在解释器里，因此配置不同的求值器不能共用同一条目。
@immutable
class JsInterpreterCacheKey {
  const JsInterpreterCacheKey({
    required this.sourceKey,
    required this.jsLib,
    required this.enableToast,
    required this.enableJsoup,
    required this.hasCookieBridge,
  });

  /// 书源分区键（null 归一化为空串）。
  final String sourceKey;

  /// 书源内联库原文（已 trim；未配置与纯空白等价）。
  final String jsLib;

  /// 是否注入 `java.toast` / `java.longToast` 桥。
  final bool enableToast;

  /// 是否注入 `org.jsoup.Jsoup` 桥。
  final bool enableJsoup;

  /// 是否注入 `cookie.*` 桥。
  final bool hasCookieBridge;

  @override
  bool operator ==(Object other) =>
      other is JsInterpreterCacheKey &&
      other.sourceKey == sourceKey &&
      other.jsLib == jsLib &&
      other.enableToast == enableToast &&
      other.enableJsoup == enableJsoup &&
      other.hasCookieBridge == hasCookieBridge;

  @override
  int get hashCode =>
      Object.hash(sourceKey, jsLib, enableToast, enableJsoup, hasCookieBridge);

  @override
  String toString() =>
      'JsInterpreterCacheKey($sourceKey, '
      'jsLib=${jsLib.length}, toast=$enableToast, jsoup=$enableJsoup, '
      'cookie=$hasCookieBridge)';
}

/// 一条被缓存的解释器：实例 + 与首次准备绑定的库元数据 + 生命周期标记。
class JsInterpreterCacheEntry {
  JsInterpreterCacheEntry({
    required this.key,
    required this.interpreter,
    required this.libraryCode,
    required this.libraryDiagnostic,
    required this.libraryNames,
  });

  /// 所属缓存键。
  final JsInterpreterCacheKey key;

  /// 复用的解释器实例。
  final JSInterpreter interpreter;

  /// 书源内联库源码（仅在首次求值时装入一次；命中时不重复求值）。
  ///
  /// 外部 JSON 映射 URL 形态的 jsLib 需要先拉取再内联，拉取在条目建立后的
  /// 异步阶段完成并回填（[libraryDiagnostic] / [libraryNames] 同步回填），
  /// 因此不是 final；命中复用的条目保持首次回填的结果。
  String? libraryCode;

  /// 书源内联库静态预检诊断（未配置/通过预检时为 null）；每次求值都要重新
  /// 追加到本次诊断列表，不跨求值共享。外部 jsLib 拉取失败后的诊断同样在
  /// 此保存。
  JsDiagnostic? libraryDiagnostic;

  /// 书源内联库声明的全局名（顶层函数/常量声明）：脚本全局清理时跳过它们，
  /// 否则会把库函数一并删掉。
  Set<String> libraryNames;

  /// 库源码是否已装入本解释器的全局作用域（只在首次使用时求值一次）。
  bool libraryLoaded = false;

  /// 是否有一次求值正在使用本条目（在途期间不并发复用）。
  bool inUse = false;

  /// 最近一次使用时刻（缓存内单调时钟，毫秒）。
  int lastUsedAtMs = 0;
}

/// 一次 [JsInterpreterCache.lease] 的结果：本次可用的条目 + 是否命中缓存。
@immutable
class JsInterpreterLease {
  const JsInterpreterLease({required this.entry, required this.reused});

  /// 本次求值使用的条目（命中条目或新建条目/临时条目）。
  final JsInterpreterCacheEntry entry;

  /// 是否命中复用（false：新建，且可能因在途冲突而不入缓存）。
  final bool reused;
}

/// 解释器复用缓存（容量有界、空闲过期、在途不并发复用）。
///
/// 默认容量 [defaultCapacity]（3）与空闲上限 [defaultIdleTimeout]（30 秒）：
/// 同一书源的 explore 批量求值始终命中同一条目；两个书源交错求值时两条目
/// 并存；超过空闲上限或容量上限的条目按最近最少使用淘汰。
class JsInterpreterCache {
  JsInterpreterCache({
    this.capacity = defaultCapacity,
    this.idleTimeout = defaultIdleTimeout,
  });

  /// 默认容量：允许「当前书源 + 一两个并存书源」同时缓存。
  static const int defaultCapacity = 3;

  /// 默认空闲上限：条目闲置超过该时长即淘汰，避免长期占住 VM 与库函数。
  static const Duration defaultIdleTimeout = Duration(seconds: 30);

  /// 最大条目数；为 0 时等价于不缓存（每次求值都用临时解释器）。
  final int capacity;

  /// 空闲上限；条目闲置（未在途）达到该时长即淘汰。
  final Duration idleTimeout;

  final Stopwatch _clock = Stopwatch()..start();
  final Map<JsInterpreterCacheKey, JsInterpreterCacheEntry> _entries =
      <JsInterpreterCacheKey, JsInterpreterCacheEntry>{};

  int _hits = 0;
  int _misses = 0;
  int _busyFallbacks = 0;
  int _builds = 0;
  int _evictions = 0;

  static int _builtInterpreters = 0;

  /// 当前缓存条目数。
  int get size => _entries.length;

  /// 命中缓存复用（含在途冲突后的回退不计）的次数。
  @visibleForTesting
  int get hits => _hits;

  /// 同键无可用条目而新建并写入缓存的次数。
  @visibleForTesting
  int get misses => _misses;

  /// 同键条目正在被另一次求值占用、本次回退新建临时解释器的次数。
  @visibleForTesting
  int get busyFallbacks => _busyFallbacks;

  /// 解释器构造次数（命中复用不计；未命中/在途回退各建一个）。
  @visibleForTesting
  int get interpreterBuilds => _builds;

  /// 因空闲过期或容量上限被剔除的条目数。
  @visibleForTesting
  int get evictions => _evictions;

  /// 本 isolate 内所有缓存实例累计构造的解释器个数。
  ///
  /// worker isolate 内运行的求值器计数只在该 isolate 可见；在本 isolate 内
  /// 直接驱动 worker 入口的测试用它断言 worker 侧复用次数。
  @visibleForTesting
  static int get debugBuiltInterpreters => _builtInterpreters;

  /// 把累计构造计数清零（测试用）。
  @visibleForTesting
  static void debugResetBuiltInterpreters() => _builtInterpreters = 0;

  /// 申请本次求值使用的解释器条目。
  ///
  /// - 命中且空闲：复用并标记在途；
  /// - 未命中：用 [build] 新建解释器条目、标记在途并写入缓存（容量已满时
  ///   按最近最少使用淘汰）；
  /// - 同键已有在途条目：本次回退新建**不入缓存**的临时条目，绝不共用同一
  ///   个 VM（调用方据此在结束时只释放、不改写缓存）。
  ///
  /// 新建一律计入 [interpreterBuilds] 与 [JsInterpreterCache.debugBuiltInterpreters]。
  JsInterpreterLease lease({
    required JsInterpreterCacheKey key,
    required JsInterpreterCacheEntry Function(JSInterpreter interpreter) build,
  }) {
    _purgeIdle();
    final existing = _entries[key];
    if (existing != null && !existing.inUse) {
      existing
        ..inUse = true
        ..lastUsedAtMs = _clock.elapsedMilliseconds;
      _hits++;
      return JsInterpreterLease(entry: existing, reused: true);
    }
    final interpreter = JSInterpreter();
    _builds++;
    _builtInterpreters++;
    final created = build(interpreter)
      ..inUse = true
      ..lastUsedAtMs = _clock.elapsedMilliseconds;
    if (existing != null) {
      // 在途冲突：本次只拿到临时条目，绝不顶掉正在使用的条目。
      _busyFallbacks++;
      return JsInterpreterLease(entry: created, reused: false);
    }
    _misses++;
    if (capacity > 0) {
      _store(key, created);
    }
    return JsInterpreterLease(entry: created, reused: false);
  }

  /// 释放条目：清除在途标记并刷新最近使用时刻。
  ///
  /// 条目已被剔除（[discard] / 淘汰 / [clear]）时静默忽略，因此调用方不必
  /// 判断条目是否仍在缓存中。
  void release(JsInterpreterCacheEntry entry) {
    if (!entry.inUse) return;
    entry.inUse = false;
    entry.lastUsedAtMs = _clock.elapsedMilliseconds;
  }

  /// 剔除条目：本次求值被停止、失败或库函数被脚本遮蔽时不再复用该解释器。
  ///
  /// 半途停止的求值可能留下悬挂帧与残留 Promise；被脚本改写过的全局作用域
  /// 也无法安全恢复，因此一律重建，绝不复用被污染的解释器。
  void discard(JsInterpreterCacheEntry entry) {
    entry.inUse = false;
    if (identical(_entries[entry.key], entry)) {
      _entries.remove(entry.key);
      _evictions++;
    }
  }

  /// 清空全部条目（缓存生命周期结束时调用）。
  void clear() {
    for (final entry in _entries.values) {
      entry.inUse = false;
    }
    _entries.clear();
  }

  void _store(JsInterpreterCacheKey key, JsInterpreterCacheEntry entry) {
    _entries.remove(key);
    while (_entries.length >= capacity) {
      final victim = _leastRecentlyUsedKey();
      if (victim == null) break;
      _entries.remove(victim);
      _evictions++;
    }
    _entries[key] = entry;
  }

  /// 最近最少使用的键：优先淘汰空闲条目，全部在途时才淘汰最旧在途条目。
  JsInterpreterCacheKey? _leastRecentlyUsedKey() {
    JsInterpreterCacheKey? idleKey;
    var idleAt = 0;
    JsInterpreterCacheKey? busyKey;
    var busyAt = 0;
    _entries.forEach((key, entry) {
      if (entry.inUse) {
        if (busyKey == null || entry.lastUsedAtMs < busyAt) {
          busyKey = key;
          busyAt = entry.lastUsedAtMs;
        }
        return;
      }
      if (idleKey == null || entry.lastUsedAtMs < idleAt) {
        idleKey = key;
        idleAt = entry.lastUsedAtMs;
      }
    });
    return idleKey ?? busyKey;
  }

  void _purgeIdle() {
    if (_entries.isEmpty) return;
    final now = _clock.elapsedMilliseconds;
    final stale = <JsInterpreterCacheKey>[];
    _entries.forEach((key, entry) {
      if (entry.inUse) return;
      if (now - entry.lastUsedAtMs >= idleTimeout.inMilliseconds) {
        stale.add(key);
      }
    });
    for (final key in stale) {
      _entries.remove(key);
      _evictions++;
    }
  }
}
