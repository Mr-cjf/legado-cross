/// JS 宿主 `cache.*` 内存桥（`getFromMemory` / `putMemory` / `deleteMemory`）。
///
/// 契约（当前实现策略，非官方文档明文）：
/// - 缓存按 [InMemoryJsHostCache] 实例持有，不跨实例共享；实例内按内部
///   `sourceKey` 分区隔离，缺 `sourceKey`（null 或空白）时只在当次桥对象内
///   可见（当次隔离，不进入实例共享区）。
/// - 键必须是字符串；值只能是字符串、布尔或有限数字（拒绝 null、NaN、
///   Infinity、Map/List/对象）。
/// - `getFromMemory(key)` 缺失返回 `null`；`putMemory(key, value)` 覆盖写入；
///   `deleteMemory(key)` 删除条目，删除不存在的键无害。
/// - 共享分区按需创建：缺失读取与删除不存在的键不会建立永久分区，删除分区
///   末项后立即回收该分区；只有成功写入才会建立分区。
/// - 键长度、值长度、分区条目数、共享分区数与总量均有上限；任何一项超限都
///   **原子拒绝**（不修改已有条目、不留下空分区），并通过 `onError` 上报
///   `E_RESOURCE_LIMIT`。共享分区数超限时不驱逐任何已有分区。
/// - 键/值类型不合法通过 `onError` 上报 `E_JS_EXCEPTION`。`onError` 只收到
///   错误码与成员名，不含键名与值（脱敏）。
library;

import '../contracts/rule_engine.dart';

/// 单个 `sourceKey` 分区（或当次桥）的条目与长度记账。
class _CacheBucket {
  final Map<String, Object> entries = <String, Object>{};
  int totalLength = 0;
}

class InMemoryJsHostCache {
  InMemoryJsHostCache({
    this.maxEntries = defaultMaxEntries,
    this.maxKeyLength = defaultMaxKeyLength,
    this.maxValueLength = defaultMaxValueLength,
    this.maxTotalLength = defaultMaxTotalLength,
    this.maxBuckets = defaultMaxBuckets,
  });

  /// 默认每个分区最多条目数。
  static const int defaultMaxEntries = 256;

  /// 默认单个键的最大长度（字符）。
  static const int defaultMaxKeyLength = 256;

  /// 默认单个值的最大长度（字符）。
  static const int defaultMaxValueLength = 4096;

  /// 默认共享区总长度上限（字符，键长度 + 值长度之和）。
  static const int defaultMaxTotalLength = 65536;

  /// 默认共享区最大分区数（有过写入的 `sourceKey` 个数）。
  static const int defaultMaxBuckets = 1024;

  final int maxEntries;
  final int maxKeyLength;
  final int maxValueLength;
  final int maxTotalLength;
  final int maxBuckets;

  final Map<String, _CacheBucket> _buckets = <String, _CacheBucket>{};
  int _totalLength = 0;

  /// 共享区当前总长度（键长度 + 值长度之和；测试/调试用）。
  int get totalLength => _totalLength;

  /// 共享区当前分区数（测试/调试用）。
  int get bucketCount => _buckets.length;

  /// 指定 `sourceKey` 分区当前条目数（测试/调试用）；缺省分区不在共享区。
  int entryCountFor(String? sourceKey) {
    final key = sourceKey?.trim() ?? '';
    if (key.isEmpty) return 0;
    return _buckets[key]?.entries.length ?? 0;
  }

  /// 导出指定内部 `sourceKey` 分区的条目快照（不可变副本）。
  ///
  /// [sourceKey] 为空/空白或分区不存在时返回空映射，不创建分区、不改任何
  /// 状态。返回值是调用时刻的副本，不随后续写入变化，也不暴露内部可变容器。
  /// 供 worker isolate 初始化同名分区（见 [replaceBucket]）。
  Map<String, Object> snapshotFor(String? sourceKey) {
    final normalized = sourceKey?.trim() ?? '';
    if (normalized.isEmpty) return const <String, Object>{};
    final bucket = _buckets[normalized];
    if (bucket == null) return const <String, Object>{};
    return Map<String, Object>.unmodifiable(
      Map<String, Object>.from(bucket.entries),
    );
  }

  /// 用 [values] 整体替换指定内部 `sourceKey` 分区（worker 回放宿主写入）。
  ///
  /// 原子语义（与 `bridgeFor` 的写入容量规则一致）：
  /// - 值必须是 `String`、`bool` 或有限 `num`；`null`、`NaN`、`Infinity`、
  ///   `List` / `Map` 等一律拒绝；
  /// - 键/值长度、分区条目数、共享总量与分区数任一超限，任一值类型非法，
  ///   或 [sourceKey] 为空/空白时返回 false，且不修改任何已有条目、不创建
  ///   空分区、不驱逐任何分区；
  /// - [values] 为空时删除该分区并回收容量（幂等，返回 true）。
  bool replaceBucket(String sourceKey, Map<String, Object?> values) {
    final normalized = sourceKey.trim();
    if (normalized.isEmpty) return false;
    final existing = _buckets[normalized];
    final oldLength = existing?.totalLength ?? 0;
    final incoming = <String, Object>{};
    var newLength = 0;
    for (final entry in values.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key.length > maxKeyLength) return false;
      final normalizedValue = _validValue(value);
      // null 不是合法存储值，_validValue 对非法输入统一返回 null。
      if (normalizedValue == null) return false;
      final valueLength = _valueLength(normalizedValue);
      if (valueLength > maxValueLength) return false;
      incoming[key] = normalizedValue;
      newLength += key.length + valueLength;
    }
    if (incoming.length > maxEntries) return false;
    if (existing == null &&
        incoming.isNotEmpty &&
        _buckets.length >= maxBuckets) {
      return false;
    }
    if (newLength > maxTotalLength) return false;
    if (_totalLength - oldLength + newLength > maxTotalLength) return false;
    if (incoming.isEmpty) {
      if (existing != null) {
        _buckets.remove(normalized);
        _totalLength -= oldLength;
      }
      return true;
    }
    if (existing == null) {
      _buckets[normalized] = _CacheBucket()
        ..entries.addAll(incoming)
        ..totalLength = newLength;
    } else {
      existing.entries
        ..clear()
        ..addAll(incoming);
      existing.totalLength = newLength;
    }
    _totalLength += newLength - oldLength;
    return true;
  }

  /// 为一次求值构造 `cache` 全局对象。
  ///
  /// - [sourceKey] 为当前求值上下文的内部书源标识；为空/空白时使用当次独立
  ///   分区，桥对象销毁后不可再访问。
  /// - 共享分区按需创建：只读/删除不建立分区，删除末项后分区立即回收；
  ///   共享分区数超过 [maxBuckets] 时新分区的首次写入被原子拒绝。
  /// - [onError] 接收脱敏诊断：`(错误码, 成员名)`，成员名为
  ///   `getFromMemory` / `putMemory` / `deleteMemory`。
  Map<String, dynamic> bridgeFor(
    String? sourceKey, {
    required void Function(String code, String member) onError,
  }) {
    final normalized = sourceKey?.trim() ?? '';
    final shared = normalized.isNotEmpty;
    final ephemeral = shared ? null : _CacheBucket();

    _CacheBucket? currentBucket() =>
        shared ? _buckets[normalized] : ephemeral;

    dynamic getFromMemory([dynamic key]) {
      final name = _validKey(key);
      if (name == null) {
        onError(RuleDiagnosticCode.jsException, 'getFromMemory');
        return null;
      }
      return currentBucket()?.entries[name];
    }

    dynamic putMemory([dynamic key, dynamic value]) {
      final name = _validKey(key);
      if (name == null) {
        onError(RuleDiagnosticCode.jsException, 'putMemory');
        return null;
      }
      final normalizedValue = _validValue(value);
      if (normalizedValue == null) {
        onError(RuleDiagnosticCode.jsException, 'putMemory');
        return null;
      }
      _put(normalized, shared, ephemeral, name, normalizedValue, onError);
      return null;
    }

    dynamic deleteMemory([dynamic key]) {
      final name = _validKey(key);
      if (name == null) {
        onError(RuleDiagnosticCode.jsException, 'deleteMemory');
        return null;
      }
      final bucket = currentBucket();
      if (bucket == null) return null;
      final removed = bucket.entries.remove(name);
      if (removed != null) {
        final length = name.length + _valueLength(removed);
        bucket.totalLength -= length;
        if (shared) {
          _totalLength -= length;
          // 末项删除后回收分区，避免空分区长期占用共享区。
          if (bucket.entries.isEmpty &&
              identical(_buckets[normalized], bucket)) {
            _buckets.remove(normalized);
          }
        }
      }
      return null;
    }

    return <String, dynamic>{
      'getFromMemory': getFromMemory,
      'putMemory': putMemory,
      'deleteMemory': deleteMemory,
    };
  }

  static String? _validKey(dynamic key) => key is String ? key : null;

  /// 返回规范化后的存储值；类型不合法时返回 null。
  ///
  /// 存储值不会是 null，因此 null 可安全作为「不合法」哨兵。
  static Object? _validValue(dynamic value) {
    if (value is String) return value;
    if (value is bool) return value;
    if (value is num) return value.isFinite ? value : null;
    return null;
  }

  static int _valueLength(Object value) =>
      value is String ? value.length : value.toString().length;

  void _put(
    String sourceKey,
    bool shared,
    _CacheBucket? ephemeral,
    String key,
    Object value,
    void Function(String code, String member) onError,
  ) {
    if (key.length > maxKeyLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'putMemory');
      return;
    }
    final valueLength = _valueLength(value);
    if (valueLength > maxValueLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'putMemory');
      return;
    }
    final existingBucket = shared ? _buckets[sourceKey] : ephemeral;
    final existing = existingBucket?.entries[key];
    final oldLength = existing == null
        ? 0
        : key.length + _valueLength(existing);
    final newLength = key.length + valueLength;
    if (existing == null &&
        (existingBucket?.entries.length ?? 0) >= maxEntries) {
      onError(RuleDiagnosticCode.resourceLimit, 'putMemory');
      return;
    }
    if ((existingBucket?.totalLength ?? 0) - oldLength + newLength >
        maxTotalLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'putMemory');
      return;
    }
    if (shared && _totalLength - oldLength + newLength > maxTotalLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'putMemory');
      return;
    }
    var bucket = existingBucket;
    if (bucket == null) {
      if (shared) {
        // 分区数上限：原子拒绝新分区，不驱逐任何已有分区。
        if (_buckets.length >= maxBuckets) {
          onError(RuleDiagnosticCode.resourceLimit, 'putMemory');
          return;
        }
        bucket = _CacheBucket();
        _buckets[sourceKey] = bucket;
      } else {
        // 非共享桥在创建时已持有当次分区。
        bucket = ephemeral!;
      }
    }
    bucket.entries[key] = value;
    bucket.totalLength += newLength - oldLength;
    if (shared) _totalLength += newLength - oldLength;
  }
}
