/// JS 宿主 `cache.*` 磁盘持久化缓存（`cache.get` / `cache.put` / `cache.delete`）。
///
/// 契约（当前实现策略，非上游源码复制；与 [InMemoryJsHostCache] 的差异在此记录）：
/// - 由 [JsDiskCache] 实例持有内存镜像，实例内按内部 `sourceKey` 分区隔离；
///   缺 `sourceKey`（null 或空白）时只在当次桥对象内可见，**不落盘**（与内存版
///   的当次隔离一致）。`sourceKey` 归一化为 `trim()` 后的字符串。
/// - 每个共享分区对应 `directory` 下一个独立 JSON 文件；文件名由 [fileNameFor]
///   生成，只含 `[A-Za-z0-9_-]` 与固定前后缀，绝不含路径分隔符，因此无法越出
///   `directory`；不同 `sourceKey` 由清洗片段 + 64 位哈希区分。
/// - 键必须是字符串；值只能是字符串、布尔或有限数字（拒绝 null、NaN、
///   Infinity、Map/List/对象）；`put(key, value, ttlSeconds)` 的第三参可选：
///   `> 0` 表示相对当前的过期秒数，省略或 `<= 0` 时回退到 [defaultTtlSeconds]
///   （为 null 表示不过期）。过期条目在读取、写入与落盘时清理。
/// - `get(key)` 缺失或已过期返回 `null`；`put` 覆盖写入；`delete` 删除条目，
///   删除不存在的键无害。
/// - 分区按需创建：缺失读取与删除不存在的键不建立分区；删除末项（或过期清理
///   后为空）立即回收分区并删除对应文件。只有成功写入才建立分区。
/// - 容量限制（键长度、值长度、分区条目数、共享区总量、共享分区数）任何一项
///   超限都**原子拒绝**（不修改已有条目、不留下空分区），并通过 `onError` 上报
///   `E_RESOURCE_LIMIT`。共享分区数超限时不驱逐任何已有分区。
/// - 键/值/ttl 类型不合法通过 `onError` 上报 `E_JS_EXCEPTION`；`onError` 只收到
///   错误码与成员名，不含键名与值（脱敏）。磁盘读写失败上报 `E_STORAGE`，并
///   记录脱敏的 [lastStorageError]。
/// - 持久化异步且串行：`put` / `delete` 立即改内存镜像并调度写盘；写盘走单条
///   串行队列，先写 `<文件>.tmp` 再 `rename` 覆盖目标文件（原子替换）。
///   写盘或删文件失败时保留待落盘/待删除标记供后续重试，但不会自动无限重试；
///   写盘期间到达的新修改优先于旧快照，旧操作完成后继续落盘最新状态。
///   落盘受打开状态保护：读取未完成或上次加载失败时，队列里的写盘任务直接
///   返回且不改动待写/待删标记（保留重试能力），因此不会用不完整的内存镜像
///   覆盖尚未读到的旧文件。
///   [open] 从磁盘加载已有分区（内存中已存在的条目优先）；读取失败时保持未
///   打开状态且不调度写盘，避免覆盖未读到的旧数据，之后可再次 [open] 重试
///   （并发调用共享同一次加载并一起等待）。加载发现过期条目时安排重写（仍有
///   内存条目）或删除（无剩余条目）对应文件。[flush] 先等待进行中的 [open]，
///   再等待队列清空，必要时补试一次，仍失败则抛出最近一次磁盘异常（脱敏诊断
///   仍经 `onError` 上报）；加载失败后 [flush] 不写盘而是抛出最近一次磁盘
///   异常，直到重新 [open] 成功后由 open 补写累积变更。[close] 等价于
///   [flush]。
/// - 缓存文件内保存 `sourceKey` 用于重启后重建分区（仅本机存储）；加载时校验
///   文件名与 `sourceKey` 一致、版本一致、条目合法，异常文件跳过并上报
///   `E_STORAGE`，不中断其他分区加载。
/// - 文件名哈希为 64 位（两个 32 位哈希拼接）用于区分同名清洗结果；若两个
///   `sourceKey` 哈希碰撞，后写入者覆盖同一文件（概率极低，未做冲突仲裁）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../contracts/rule_engine.dart';

/// 单个 `sourceKey` 分区（或当次桥）的条目与长度记账。
class _DiskBucket {
  final Map<String, _DiskEntry> entries = <String, _DiskEntry>{};
  int totalLength = 0;
}

/// 单条缓存条目：值与绝对过期时刻（毫秒；null 表示不过期）。
class _DiskEntry {
  _DiskEntry(this.value, this.expiresAtMs);

  final Object value;
  final int? expiresAtMs;

  bool isExpired(int nowMs) {
    final expires = expiresAtMs;
    return expires != null && nowMs >= expires;
  }
}

class JsDiskCache {
  JsDiskCache({
    required this.directory,
    this.maxEntries = defaultMaxEntries,
    this.maxKeyLength = defaultMaxKeyLength,
    this.maxValueLength = defaultMaxValueLength,
    this.maxTotalLength = defaultMaxTotalLength,
    this.maxBuckets = defaultMaxBuckets,
    this.defaultTtlSeconds,
    this.onError,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// 缓存文件所在目录（由调用方决定，通常为应用缓存子目录）。
  final Directory directory;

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

  /// 缓存文件名前缀。
  static const String filePrefix = 'js_cache_';

  /// 缓存文件名后缀。
  static const String fileSuffix = '.json';

  /// 文件缓存（`java.cacheFile` / `java.cacheContent`）的文件名前缀。
  ///
  /// 与分区缓存文件（[filePrefix]）前缀不同，[open] 的分区加载只识别
  /// `js_cache_` 前缀，因此两类文件互不混淆、互不覆盖。
  static const String fileCachePrefix = 'file_cache_';

  /// 文件缓存文件名后缀。
  static const String fileCacheSuffix = '.cache';

  /// 文件名中 `sourceKey` 清洗片段的最大长度（字符）。
  static const int maxFileStemLength = 32;

  /// 缓存文件格式版本号。
  static const int formatVersion = 1;

  final int maxEntries;
  final int maxKeyLength;
  final int maxValueLength;
  final int maxTotalLength;
  final int maxBuckets;

  /// 未显式指定 ttl（或 ttl `<= 0`）时使用的默认过期秒数；null 表示不过期。
  final int? defaultTtlSeconds;

  /// 异步路径（[open] / 写盘）失败时的脱敏诊断回调：`(错误码, 成员名)`。
  final void Function(String code, String member)? onError;

  final DateTime Function() _clock;

  final Map<String, _DiskBucket> _buckets = <String, _DiskBucket>{};
  int _totalLength = 0;

  /// 待落盘的分区键集合（本次内存变更尚未写盘）。
  final Set<String> _dirtyBuckets = <String>{};

  /// 待删除缓存文件的分区键集合（分区已回收）。
  final Set<String> _pendingDeletes = <String>{};

  /// 每个分区最新修改代次（单调递增），用于识别落盘期间到达的新修改。
  final Map<String, int> _revisions = <String, int>{};
  int _revisionSeq = 0;

  /// 单条串行队列：所有磁盘任务（open / 写盘 / 删除）依次执行。
  Future<void> _queue = Future<void>.value();
  bool _persistScheduled = false;
  bool _opened = false;

  /// 是否尝试过 [open] 但加载失败（内存镜像可能不完整）。
  ///
  /// 该状态一直持续到重新 [open] 成功：期间任何落盘调度都被拒绝，避免用
  /// 不完整的镜像覆盖磁盘上尚未读到的旧数据；待写/待删标记保留，重新打开
  /// 成功后再落盘。
  bool _openFailed = false;

  /// 进行中的 [open]（并发调用共享同一次加载；结束后清理以允许失败重试）。
  Future<void>? _opening;
  String? _lastStorageError;
  Object? _lastStorageFailure;
  StackTrace? _lastStorageFailureStack;

  /// 是否已完成 [open]（重复调用幂等）。
  bool get isOpened => _opened;

  /// 最近一次磁盘失败的脱敏错误码（不含键名与值）；无失败时为 null。
  String? get lastStorageError => _lastStorageError;

  /// 共享区当前总长度（键长度 + 值长度之和；测试/调试用）。
  int get totalLength => _totalLength;

  /// 共享区当前分区数（测试/调试用）。
  int get bucketCount => _buckets.length;

  /// 是否有尚未写盘的变更（测试/调试用）。
  bool get hasPendingWrites =>
      _dirtyBuckets.isNotEmpty || _pendingDeletes.isNotEmpty;

  /// 指定 `sourceKey` 分区当前条目数（缺省分区不在共享区；测试/调试用）。
  int entryCountFor(String? sourceKey) {
    final key = sourceKey?.trim() ?? '';
    if (key.isEmpty) return 0;
    return _buckets[key]?.entries.length ?? 0;
  }

  /// 生成 `sourceKey` 对应的安全缓存文件名（不含路径分隔符）。
  ///
  /// 规则：固定前缀 + 清洗片段（非 `[A-Za-z0-9_-]` 字符替换为 `_`，最长
  /// [maxFileStemLength] 字符）+ 64 位哈希 + 固定后缀。输入空白时返回 `''`
  /// （空白 `sourceKey` 不落盘）。
  static String fileNameFor(String sourceKey) {
    if (sourceKey.trim().isEmpty) return '';
    final buffer = StringBuffer();
    var written = 0;
    for (final unit in sourceKey.codeUnits) {
      if (written >= maxFileStemLength) break;
      final safe =
          (unit >= 0x30 && unit <= 0x39) || // 0-9
          (unit >= 0x41 && unit <= 0x5A) || // A-Z
          (unit >= 0x61 && unit <= 0x7A) || // a-z
          unit == 0x2D || // -
          unit == 0x5F; // _
      buffer.writeCharCode(safe ? unit : 0x5F);
      written++;
    }
    return '$filePrefix${buffer.toString()}_${_hashHex(sourceKey)}$fileSuffix';
  }

  /// 生成 URL 对应的安全文件缓存文件名（不含路径分隔符与 URL 原文）。
  ///
  /// 规则：固定前缀 + URL 的 64 位哈希 + 固定后缀。输入空白时返回 `''`；
  /// 同一 URL（trim 后）始终映射到同一文件名，供 `java.cacheFile` 与
  /// `java.cacheContent` 共享同一缓存文件。
  static String cacheFileNameFor(String url) {
    final normalized = url.trim();
    if (normalized.isEmpty) return '';
    return '$fileCachePrefix${_hashHex(normalized)}$fileCacheSuffix';
  }

  /// 当前内存镜像快照（按 `sourceKey` 分区，已过滤过期条目；副本，不暴露内部容器）。
  Map<String, Map<String, Object>> memorySnapshot() {
    final nowMs = _nowMs();
    final snapshot = <String, Map<String, Object>>{};
    _buckets.forEach((sourceKey, bucket) {
      final entries = <String, Object>{};
      bucket.entries.forEach((key, entry) {
        if (!entry.isExpired(nowMs)) entries[key] = entry.value;
      });
      if (entries.isNotEmpty) snapshot[sourceKey] = entries;
    });
    return snapshot;
  }

  /// 指定 `sourceKey` 分区的内存快照（已过滤过期条目；缺省/空白返回空映射）。
  Map<String, Object> snapshotFor(String? sourceKey) {
    final normalized = sourceKey?.trim() ?? '';
    if (normalized.isEmpty) return <String, Object>{};
    final bucket = _buckets[normalized];
    if (bucket == null) return <String, Object>{};
    final nowMs = _nowMs();
    final entries = <String, Object>{};
    bucket.entries.forEach((key, entry) {
      if (!entry.isExpired(nowMs)) entries[key] = entry.value;
    });
    return entries;
  }

  /// 指定 `sourceKey` 分区条目在 TTL 语义下的快照：`key -> (value, 剩余毫秒)`。
  ///
  /// 与 [snapshotFor] 相同：用实例自身时钟过滤过期条目，返回副本、不暴露内部
  /// 容器；额外带出每条剩余的过期毫秒数（`null` 表示不过期）。供 isolate
  /// worker 播种带 TTL 的影子分区，避免 `put(k, v, ttl)` 的过期语义在跨
  /// isolate 传递时丢失（参见 `js_worker_protocol.dart` 的
  /// `JsDiskCacheEntry`）。
  Map<String, ({Object value, int? remainingTtlMs})> ttlSnapshotFor(
    String? sourceKey,
  ) {
    final normalized = sourceKey?.trim() ?? '';
    if (normalized.isEmpty) {
      return <String, ({Object value, int? remainingTtlMs})>{};
    }
    final bucket = _buckets[normalized];
    if (bucket == null) return <String, ({Object value, int? remainingTtlMs})>{};
    final nowMs = _nowMs();
    final entries = <String, ({Object value, int? remainingTtlMs})>{};
    bucket.entries.forEach((key, entry) {
      if (entry.isExpired(nowMs)) return;
      final expiresAtMs = entry.expiresAtMs;
      entries[key] = (
        value: entry.value,
        remainingTtlMs: expiresAtMs == null ? null : expiresAtMs - nowMs,
      );
    });
    return entries;
  }

  /// 为一次求值构造 `cache` 全局对象（同步方法表 `get` / `put` / `delete`）。
  ///
  /// - [sourceKey] 为当前求值上下文的内部书源标识；为空/空白时使用当次独立
  ///   分区（不落盘），桥对象销毁后不可再访问。
  /// - 共享分区按需创建：只读/删除不建立分区，删除末项后分区立即回收并删文件；
  ///   共享分区数超过 [maxBuckets] 时新分区的首次写入被原子拒绝。
  /// - [onError] 接收脱敏诊断：`(错误码, 成员名)`，成员名为 `get` / `put` / `delete`。
  Map<String, dynamic> bridgeFor(
    String? sourceKey, {
    required void Function(String code, String member) onError,
  }) {
    final normalized = sourceKey?.trim() ?? '';
    final shared = normalized.isNotEmpty;
    final ephemeral = shared ? null : _DiskBucket();

    _DiskBucket? currentBucket() => shared ? _buckets[normalized] : ephemeral;

    dynamic get([dynamic key]) {
      if (key is! String) {
        onError(RuleDiagnosticCode.jsException, 'get');
        return null;
      }
      final bucket = currentBucket();
      if (bucket == null) return null;
      final entry = bucket.entries[key];
      if (entry == null) return null;
      final nowMs = _nowMs();
      if (entry.isExpired(nowMs)) {
        _pruneExpired(normalized, shared, bucket, nowMs, markDirty: true);
        return null;
      }
      return entry.value;
    }

    dynamic put([dynamic key, dynamic value, dynamic ttlSeconds]) {
      if (key is! String) {
        onError(RuleDiagnosticCode.jsException, 'put');
        return null;
      }
      final normalizedValue = _validValue(value);
      if (normalizedValue == null) {
        onError(RuleDiagnosticCode.jsException, 'put');
        return null;
      }
      final nowMs = _nowMs();
      final ttl = _resolveTtl(ttlSeconds, nowMs);
      if (!ttl.$2) {
        onError(RuleDiagnosticCode.jsException, 'put');
        return null;
      }
      _put(
        normalized,
        shared,
        ephemeral,
        key,
        normalizedValue,
        ttl.$1,
        nowMs,
        onError,
      );
      return null;
    }

    dynamic delete([dynamic key]) {
      if (key is! String) {
        onError(RuleDiagnosticCode.jsException, 'delete');
        return null;
      }
      final bucket = currentBucket();
      if (bucket == null) return null;
      final removed = bucket.entries.remove(key);
      if (removed != null) {
        final length = key.length + _valueLength(removed.value);
        bucket.totalLength -= length;
        if (shared) {
          _totalLength -= length;
          // 末项删除后回收分区，避免空分区长期占用共享区与磁盘文件。
          if (bucket.entries.isEmpty &&
              identical(_buckets[normalized], bucket)) {
            _buckets.remove(normalized);
            _markDeleted(normalized);
          } else {
            _markDirty(normalized);
          }
        }
      }
      return null;
    }

    return <String, dynamic>{'get': get, 'put': put, 'delete': delete};
  }

  /// 从 [directory] 加载已有分区（幂等；加载期间内存已有条目优先）。
  ///
  /// 读取失败时保持未打开状态，不调度写盘；之后再次调用会重试加载。并发的
  /// 调用共享同一次加载并一起等待结果。
  Future<void> open() {
    if (_opened) return Future<void>.value();
    final inFlight = _opening;
    if (inFlight != null) return inFlight;
    final completer = Completer<void>();
    _opening = completer.future;
    _enqueue(() async {
      try {
        if (_opened) return;
        final loaded = await _loadFromDirectory();
        // 读取失败时不标记已打开，也不调度写盘：内存镜像可能不完整，写盘会
        // 覆盖尚未读到的旧分区。待 _opening 清理后可由调用方重试 open。
        if (!loaded) return;
        _opened = true;
        _openFailed = false;
        // open 之前积累的内存变更与启动扫描发现的过期重写/删除，在加载完成后
        // 统一落盘（内存条目优先）。
        if (hasPendingWrites) _schedulePersist();
      } finally {
        // 未成功打开（加载失败或异常）时进入失败态：之后的落盘调度一律被拒，
        // 直到重新 open 成功，避免写盘覆盖尚未读入的旧分区。
        if (!_opened) _openFailed = true;
        if (identical(_opening, completer.future)) _opening = null;
        if (!completer.isCompleted) completer.complete();
      }
    }, member: 'open');
    return completer.future;
  }

  /// 等待队列中所有写盘任务完成，并补调度尚未写盘的变更。
  ///
  /// 先与进行中的 [open] 一起等待：读取未完成时不写盘（open 成功后由其统一
  /// 调度）。上次 [open] 失败时内存镜像可能缺少尚未读到的旧条目，此时拒绝
  /// 写盘并抛出最近一次磁盘异常，待写/待删标记保留给重新 [open] 成功后的
  /// 调度，因此不会用部分数据覆盖旧盘，也不吞错。
  ///
  /// 从未 [open] 就调用仍会直接把当前内存镜像写入磁盘（不读取已有磁盘内容）。
  /// 若上次落盘失败仍有待落盘变更，会补试一次；仍失败则抛出最近一次磁盘
  /// 异常（同时已通过 `onError` 上报脱敏 `E_STORAGE`），不会无限循环重试。
  Future<void> flush() async {
    // 并发 close（或多个 flush）：等待必要的 open，也覆盖等待期间新发起的 open。
    while (true) {
      final opening = _opening;
      if (opening == null) break;
      await opening;
      if (_opened || _openFailed) break;
    }
    if (!_opened && _openFailed && hasPendingWrites) {
      // 加载失败且存在待写变更：写入会覆盖尚未读到的旧分区，这里取消本轮
      // 写盘（待写/待删标记保留，重新 open 成功后由 open 补写）并抛出最近一次
      // 磁盘异常，不静默吞掉；open 失败本身已通过 `onError` 上报。
      // 没有待写变更时无需写盘，不把读取失败升级为 flush 失败。
      _throwLastStorageFailure();
    }
    if (hasPendingWrites) _schedulePersist();
    await _drainQueue();
    if (hasPendingWrites) {
      // 上一次调度可能因失败提前结束：补试一次，仍失败则报告。
      _schedulePersist();
      await _drainQueue();
    }
    if (hasPendingWrites) _throwLastStorageFailure();
  }

  /// 抛出最近一次磁盘失败（脱敏诊断已由 `onError` 上报）；无记录时用状态错误。
  Never _throwLastStorageFailure() {
    final error = _lastStorageFailure;
    final stack = _lastStorageFailureStack;
    if (error != null) {
      if (stack != null) Error.throwWithStackTrace(error, stack);
      throw error;
    }
    throw StateError('JsDiskCache.flush 未能完成落盘');
  }

  Future<void> _drainQueue() async {
    while (true) {
      final pending = _queue;
      await pending;
      if (identical(pending, _queue) && !_persistScheduled) return;
    }
  }

  /// 关闭缓存：等价于 [flush]（实例仍可继续使用）。
  Future<void> close() => flush();

  // ------------------------------------------------------------ 内部：写入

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

  /// 解析 ttl 参数：返回 `(过期时刻毫秒或 null, 是否合法)`。
  (int?, bool) _resolveTtl(dynamic ttlSeconds, int nowMs) {
    if (ttlSeconds == null) {
      final fallback = defaultTtlSeconds;
      return (fallback == null ? null : nowMs + fallback * 1000, true);
    }
    if (ttlSeconds is! num || !ttlSeconds.isFinite) return (null, false);
    if (ttlSeconds <= 0) {
      final fallback = defaultTtlSeconds;
      return (fallback == null ? null : nowMs + fallback * 1000, true);
    }
    return (nowMs + (ttlSeconds * 1000).round(), true);
  }

  void _put(
    String sourceKey,
    bool shared,
    _DiskBucket? ephemeral,
    String key,
    Object value,
    int? expiresAtMs,
    int nowMs,
    void Function(String code, String member) onError,
  ) {
    if (key.length > maxKeyLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'put');
      return;
    }
    final valueLength = _valueLength(value);
    if (valueLength > maxValueLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'put');
      return;
    }
    var bucket = shared ? _buckets[sourceKey] : ephemeral;
    // 先清掉本分区的过期条目：它们逻辑上已不存在，清理不改变可观察内容，
    // 但能让容量记账准确（不会把过期条目算进配额）。
    if (bucket != null) {
      _pruneExpired(sourceKey, shared, bucket, nowMs, markDirty: false);
      if (shared) bucket = _buckets[sourceKey];
    }
    final existing = bucket?.entries[key];
    final oldLength = existing == null
        ? 0
        : key.length + _valueLength(existing.value);
    final newLength = key.length + valueLength;
    if (existing == null && (bucket?.entries.length ?? 0) >= maxEntries) {
      onError(RuleDiagnosticCode.resourceLimit, 'put');
      return;
    }
    if ((bucket?.totalLength ?? 0) - oldLength + newLength > maxTotalLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'put');
      return;
    }
    if (shared && _totalLength - oldLength + newLength > maxTotalLength) {
      onError(RuleDiagnosticCode.resourceLimit, 'put');
      return;
    }
    if (bucket == null) {
      if (shared) {
        // 分区数上限：原子拒绝新分区，不驱逐任何已有分区。
        if (_buckets.length >= maxBuckets) {
          onError(RuleDiagnosticCode.resourceLimit, 'put');
          return;
        }
        bucket = _DiskBucket();
        _buckets[sourceKey] = bucket;
      } else {
        // 非共享桥在创建时已持有当次分区。
        bucket = ephemeral!;
      }
    }
    bucket.entries[key] = _DiskEntry(value, expiresAtMs);
    bucket.totalLength += newLength - oldLength;
    if (shared) {
      _totalLength += newLength - oldLength;
      _markDirty(sourceKey);
    }
  }

  /// 清理分区内已过期条目；共享分区清空后立即回收（[markDirty] 为 true 时调度删文件）。
  void _pruneExpired(
    String sourceKey,
    bool shared,
    _DiskBucket bucket,
    int nowMs, {
    required bool markDirty,
  }) {
    final expired = <String>[];
    bucket.entries.forEach((key, entry) {
      if (entry.isExpired(nowMs)) expired.add(key);
    });
    if (expired.isEmpty) return;
    for (final key in expired) {
      final removed = bucket.entries.remove(key);
      if (removed == null) continue;
      final length = key.length + _valueLength(removed.value);
      bucket.totalLength -= length;
      if (shared) _totalLength -= length;
    }
    if (!shared) return;
    if (bucket.entries.isEmpty) {
      if (identical(_buckets[sourceKey], bucket)) _buckets.remove(sourceKey);
      if (markDirty) _markDeleted(sourceKey);
    } else if (markDirty) {
      _markDirty(sourceKey);
    }
  }

  // -------------------------------------------------------- 内部：持久化队列

  int _nowMs() => _clock().millisecondsSinceEpoch;

  void _markDirty(String sourceKey) {
    if (sourceKey.isEmpty) return;
    _revisions[sourceKey] = ++_revisionSeq;
    _dirtyBuckets.add(sourceKey);
    _pendingDeletes.remove(sourceKey);
    // open 之前不写盘：先加载磁盘内容，避免内存镜像覆盖尚未读入的条目。
    if (_opened) _schedulePersist();
  }

  void _markDeleted(String sourceKey) {
    if (sourceKey.isEmpty) return;
    _revisions[sourceKey] = ++_revisionSeq;
    _dirtyBuckets.remove(sourceKey);
    _pendingDeletes.add(sourceKey);
    if (_opened) _schedulePersist();
  }

  /// 把磁盘任务挂到单条串行队列尾部；异常转为脱敏 `E_STORAGE` 诊断。
  Future<void> _enqueue(
    Future<void> Function() task, {
    String member = 'persist',
  }) {
    final next = _queue.then((_) async {
      try {
        await task();
      } catch (error, stack) {
        _recordStorageError(member, error, stack);
      }
    });
    _queue = next;
    return next;
  }

  /// 调度一次写盘（已有排队的写盘任务时复用：它在执行时会取走全部脏分区）。
  ///
  /// 失败项保留在待处理集合中供后续写入或 [flush] 重试；本轮跳过已失败且
  /// 没有新修改的分区，避免无限循环。写盘期间到达的新修改优先处理。
  void _schedulePersist() {
    if (_persistScheduled) return;
    _persistScheduled = true;
    _enqueue(() async {
      try {
        await _runPersist();
      } finally {
        _persistScheduled = false;
      }
    });
  }

  int _revisionOf(String sourceKey) => _revisions[sourceKey] ?? 0;

  String? _nextRetryable(Set<String> keys, Map<String, int> failedRevisions) {
    for (final key in keys) {
      if (failedRevisions[key] != _revisionOf(key)) return key;
    }
    return null;
  }

  Future<void> _runPersist() async {
    // 状态保护（兜底所有调度路径）：读取尚未完成或上次加载失败时，写盘会把
    // 不完整的镜像落到磁盘、覆盖尚未读到的旧分区。这里直接返回，且不改动
    // 待写/待删集合，标记留给重新 open 成功后的调度或后续 flush。
    if (!_opened && (_openFailed || _opening != null)) return;
    final failedRevisions = <String, int>{};
    while (true) {
      // 删除优先，保持与旧实现一致的顺序；失败项跳过，等待下一次调度。
      final deleteKey = _nextRetryable(_pendingDeletes, failedRevisions);
      final dirtyKey = deleteKey == null
          ? _nextRetryable(_dirtyBuckets, failedRevisions)
          : null;
      if (deleteKey != null) {
        final revision = _revisionOf(deleteKey);
        _pendingDeletes.remove(deleteKey);
        var ok = false;
        try {
          ok = await _deleteBucketFile(deleteKey, 'persist');
        } catch (error, stack) {
          _recordStorageError('persist', error, stack);
        }
        if (ok) {
          // 期间没有新修改才清理代次；有新修改则集合中已有最新意图。
          if (_revisionOf(deleteKey) == revision) _revisions.remove(deleteKey);
        } else {
          // 无新修改时恢复待删除；若期间已改为写入等新意图，以新意图为准。
          if (_revisionOf(deleteKey) == revision) {
            _pendingDeletes.add(deleteKey);
          }
          failedRevisions[deleteKey] = revision;
        }
      } else if (dirtyKey != null) {
        final revision = _revisionOf(dirtyKey);
        _dirtyBuckets.remove(dirtyKey);
        var ok = false;
        try {
          ok = await _writeBucketFile(dirtyKey);
        } catch (error, stack) {
          _recordStorageError('persist', error, stack);
        }
        if (ok) {
          if (_revisionOf(dirtyKey) == revision) _revisions.remove(dirtyKey);
        } else {
          if (_revisionOf(dirtyKey) == revision) {
            _dirtyBuckets.add(dirtyKey);
          }
          failedRevisions[dirtyKey] = revision;
        }
      } else {
        break;
      }
    }
  }

  File _fileFor(String sourceKey) {
    final name = fileNameFor(sourceKey);
    return File('${directory.path}${Platform.pathSeparator}$name');
  }

  Future<bool> _writeBucketFile(String sourceKey) async {
    final bucket = _buckets[sourceKey];
    if (bucket == null) {
      return _deleteBucketFile(sourceKey, 'persist');
    }
    final nowMs = _nowMs();
    _pruneExpired(sourceKey, true, bucket, nowMs, markDirty: false);
    final current = _buckets[sourceKey];
    if (current == null) {
      return _deleteBucketFile(sourceKey, 'persist');
    }
    final entries = <String, Object?>{};
    current.entries.forEach((key, entry) {
      entries[key] = <String, Object?>{
        'v': entry.value,
        'e': entry.expiresAtMs,
      };
    });
    final payload = jsonEncode(<String, Object?>{
      'version': formatVersion,
      'sourceKey': sourceKey,
      'entries': entries,
    });
    try {
      await directory.create(recursive: true);
      final file = _fileFor(sourceKey);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(payload, flush: true);
      // 先写临时文件再重命名，保证目标文件要么是旧内容要么是完整新内容。
      await tmp.rename(file.path);
      return true;
    } catch (error, stack) {
      _recordStorageError('persist', error, stack);
      return false;
    }
  }

  Future<bool> _deleteBucketFile(String sourceKey, String member) async {
    final name = fileNameFor(sourceKey);
    if (name.isEmpty) return true;
    try {
      final file = _fileFor(sourceKey);
      // 不用 File.exists()：目标被同名目录占位时 exists() 为 false 会被误判为
      // 已删除；这里按实体类型判断，不存在视为已达成，其余尝试删除并在失败时
      // 返回 false 供重试。
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return true;
      await file.delete();
      return true;
    } catch (error, stack) {
      _recordStorageError(member, error, stack);
      return false;
    }
  }

  // ------------------------------------------------------------ 内部：加载

  Future<bool> _loadFromDirectory() async {
    try {
      if (!await directory.exists()) return true;
    } catch (_) {
      _recordStorageError('open');
      return false;
    }
    List<FileSystemEntity> entities;
    try {
      entities = await directory.list(followLinks: false).toList();
    } catch (_) {
      _recordStorageError('open');
      return false;
    }
    final nowMs = _nowMs();
    var loaded = true;
    for (final entity in entities) {
      if (entity is! File) continue;
      final name = entity.path.split(RegExp(r'[/\\]')).last;
      if (!name.startsWith(filePrefix) || !name.endsWith(fileSuffix)) continue;
      if (!await _loadBucketFile(entity, name, nowMs)) loaded = false;
    }
    return loaded;
  }

  /// 返回是否无需重试：读取 I/O 失败返回 false（保持未打开）；文件内容损坏
  /// 则跳过并返回 true，不中断其他分区加载。
  Future<bool> _loadBucketFile(File file, String name, int nowMs) async {
    String text;
    try {
      text = await file.readAsString();
    } catch (_) {
      _recordStorageError('open');
      return false;
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      _recordStorageError('open');
      return true;
    }
    if (decoded is! Map) {
      _recordStorageError('open');
      return true;
    }
    final sourceKeyRaw = decoded['sourceKey'];
    final version = decoded['version'];
    final entriesRaw = decoded['entries'];
    if (sourceKeyRaw is! String ||
        version != formatVersion ||
        entriesRaw is! Map) {
      _recordStorageError('open');
      return true;
    }
    final sourceKey = sourceKeyRaw.trim();
    // 校验文件名与 sourceKey 匹配，拒绝被改名/伪造指向其他分区的文件。
    if (sourceKey.isEmpty || fileNameFor(sourceKey) != name) {
      _recordStorageError('open');
      return true;
    }
    final existingBucket = _buckets[sourceKey];
    if (existingBucket == null && _buckets.length >= maxBuckets) {
      _reportLoadLimit();
      return true;
    }
    var bucket = existingBucket;
    var sawExpired = false;
    for (final item in entriesRaw.entries) {
      final key = item.key;
      if (key is! String) continue;
      final raw = item.value;
      if (raw is! Map) continue;
      final value = _validValue(raw['v']);
      if (value == null) continue;
      final rawExpires = raw['e'];
      int? expiresAtMs;
      if (rawExpires is num && rawExpires.isFinite) {
        expiresAtMs = rawExpires.toInt();
      } else if (rawExpires != null) {
        continue;
      }
      if (expiresAtMs != null && nowMs >= expiresAtMs) {
        sawExpired = true;
        continue;
      }
      if (key.length > maxKeyLength) continue;
      final valueLength = _valueLength(value);
      if (valueLength > maxValueLength) continue;
      final target = bucket ??= _DiskBucket();
      // 内存已有条目优先（例如 open 之前已经写入的条目）。
      if (target.entries.containsKey(key)) continue;
      if (target.entries.length >= maxEntries) {
        _reportLoadLimit();
        continue;
      }
      final newLength = key.length + valueLength;
      if (target.totalLength + newLength > maxTotalLength ||
          _totalLength + newLength > maxTotalLength) {
        _reportLoadLimit();
        continue;
      }
      target.entries[key] = _DiskEntry(value, expiresAtMs);
      target.totalLength += newLength;
      _totalLength += newLength;
      _buckets[sourceKey] = target;
    }
    if (sawExpired) {
      // 启动扫描发现过期条目：有剩余内存条目则重写磁盘（去掉过期项），
      // 否则删除对应文件。open 结束前 _opened 为 false，由 open 统一调度。
      if (_buckets.containsKey(sourceKey)) {
        _markDirty(sourceKey);
      } else {
        _markDeleted(sourceKey);
      }
    }
    return true;
  }

  void _reportLoadLimit() {
    onError?.call(RuleDiagnosticCode.resourceLimit, 'open');
  }

  void _recordStorageError(String member, [Object? error, StackTrace? stack]) {
    _lastStorageError = RuleDiagnosticCode.storage;
    if (error != null) {
      _lastStorageFailure = error;
      _lastStorageFailureStack = stack;
    }
    onError?.call(RuleDiagnosticCode.storage, member);
  }

  /// 64 位哈希（两个 32 位变体拼接），用于区分清洗后同名的 `sourceKey`。
  static String _hashHex(String input) {
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (final unit in input.codeUnits) {
      h1 ^= unit;
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 = (h2 * 0x85EBCA6B + unit) & 0xFFFFFFFF;
    }
    return h1.toRadixString(16).padLeft(8, '0') +
        h2.toRadixString(16).padLeft(8, '0');
  }
}
