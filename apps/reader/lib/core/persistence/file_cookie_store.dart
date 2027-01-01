import 'dart:async';

import '../contracts/source_http_client.dart';
import '../engine/in_memory_cookie_store.dart';
import 'atomic_json_store.dart';

/// 支持显式落盘（flush）的 Cookie 存储。
///
/// 供需要等待持久化完成的调用方（草案确认、关闭前收尾等）面向接口使用。
abstract interface class PersistableCookieStore implements CookieStore {
  /// 等待内存中的变更全部持久化；写盘失败时抛出（sticky 语义由实现决定）。
  Future<void> flush();

  /// 当前全部 Cookie 记录的只读快照（含会话 Cookie；worker 快照用）。
  ///
  /// 返回值是调用时刻的副本，不随后续写入变化，也不暴露内部可变容器。
  List<StoredCookie> snapshot();
}

/// 文件化 Cookie 存储：保留 [CookieStore] 同步调用方式，异步排队持久化。
///
/// - 文件为 `cookies.v1.json`：`{schemaVersion:1, cookies:[{name,value,domain,path,secure,expiresAt?}]}`，
///   `expiresAt` 为毫秒绝对时间；
/// - 仅持久化非会话 Cookie（有 [StoredCookie.expires]）；会话 Cookie 随进程消失；
/// - 每次持久化都不保留旧备份（`retainBackup: false`），确保 [clear] 清理后的凭据
///   不会从备份复活；
/// - 读取逐条容错：单条坏记录只跳过并告警，不清空其余有效记录；结构损坏或存在坏记录
///   时尝试用 `.bak` 补缺（主文件优先），主备都不可用时才清空；
/// - 清空写回失败、备份不可用、坏记录跳过都通过 [onWarning] 上报，不静默；
/// - 写盘失败后 [flush] 持续报错（错误 sticky），直到某次写盘真正成功。
class FileCookieStore implements PersistableCookieStore {
  FileCookieStore._(
    this._store,
    this._delegate, {
    required this.recoveredFromBackup,
    required this.clearedCorruptData,
    this.openWarning,
    this.onWarning,
  });

  /// 当前 envelope 版本。
  static const int schemaVersion = 1;

  final AtomicJsonStore _store;
  final InMemoryCookieStore _delegate;

  /// 打开时是否从有效备份恢复。
  final bool recoveredFromBackup;

  /// 打开时是否因主备文件都不可用而清空了数据。
  final bool clearedCorruptData;

  /// 打开时产生的告警文本（多条以 `；` 连接；无告警为 null）。
  final String? openWarning;

  /// 告警回调（打开损坏文件、跳过坏记录、清空写回失败时触发）。
  final void Function(String message)? onWarning;

  Future<void> _queue = Future<void>.value();
  bool _writeScheduled = false;
  bool _dirty = false;
  Object? _lastError;
  StackTrace? _lastErrorStack;

  /// 打开存储并加载 Cookie。
  ///
  /// - 未知 `schemaVersion` 抛 [UnsupportedSchemaVersionException]（不静默覆盖）；
  /// - 坏记录逐条跳过并告警；
  /// - 主备都不可解析时清空并告警（[clearedCorruptData] 为 true）。
  static Future<FileCookieStore> open(
    AtomicJsonStore store, {
    void Function(String message)? onWarning,
  }) async {
    final warnings = <String>[];
    void warn(String message) {
      warnings.add(message);
      onWarning?.call(message);
    }

    String? openedWarning() =>
        warnings.isEmpty ? null : warnings.join('；');

    final StoredJson primary;
    try {
      primary = await store.read(isValid: _envelopeReadable);
    } on AtomicStoreCorruptException catch (error) {
      return _openCleared(store, onWarning, warnings, warn, '$error');
    }

    if (primary.value.isEmpty) {
      // 主备都不存在：全新存储，不告警也不写文件。
      return FileCookieStore._(
        store,
        InMemoryCookieStore(),
        recoveredFromBackup: false,
        clearedCorruptData: false,
        onWarning: onWarning,
      );
    }

    final Object? rawVersion = primary.value['schemaVersion'];
    if (rawVersion is int && rawVersion != schemaVersion) {
      throw UnsupportedSchemaVersionException(
        found: rawVersion,
        supported: schemaVersion,
        path: store.path,
      );
    }

    final now = DateTime.now();
    final records = <StoredCookie>[];
    final seen = <String>{};
    final skipped = _loadRecords(
      primary.value['cookies'],
      records,
      seen,
      now,
      warn,
    );

    if (!primary.recoveredFromBackup && skipped > 0) {
      // 存在坏记录：用备份补缺（主文件已加载的记录优先，备份只补缺失键）。
      // 仅在主文件确实有坏记录时才合并，避免把已清理的旧凭据从备份带回。
      StoredJson? backup;
      try {
        backup = await store.readBackup(isValid: _envelopeReadable);
      } on AtomicStoreCorruptException catch (error) {
        warn('Cookie 备份不可用：$error');
        backup = null;
      }
      if (backup != null) {
        _loadRecords(backup.value['cookies'], records, seen, now, warn);
      }
    }

    final delegate = InMemoryCookieStore()..restoreAll(records);
    return FileCookieStore._(
      store,
      delegate,
      recoveredFromBackup: primary.recoveredFromBackup,
      clearedCorruptData: false,
      openWarning: openedWarning(),
      onWarning: onWarning,
    );
  }

  /// 主备 envelope 是否可读（未知 `schemaVersion` 也视为可读，交由上层拒绝覆盖）。
  static bool _envelopeReadable(Map<String, Object?> value) {
    if (value.isEmpty) return false;
    final version = value['schemaVersion'];
    if (version is int && version != schemaVersion) return true;
    return version == schemaVersion && value['cookies'] is List;
  }

  /// 逐条解析记录，跳过坏记录并告警；返回跳过的条数。
  static int _loadRecords(
    Object? raw,
    List<StoredCookie> out,
    Set<String> seen,
    DateTime now,
    void Function(String message) warn,
  ) {
    if (raw is! List) {
      warn('cookies 不是数组，已忽略');
      return 1;
    }
    var skipped = 0;
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! Map) {
        skipped++;
        warn('cookies[$i] 不是 JSON 对象，已跳过');
        continue;
      }
      final StoredCookie record;
      try {
        record = StoredCookie.fromJson(Map<String, Object?>.from(item));
      } catch (error) {
        // 宽捕获：任何解析异常都只影响该条记录。
        skipped++;
        final detail = error is FormatException ? error.message : '$error';
        warn('cookies[$i] 非法，已跳过：$detail');
        continue;
      }
      if (record.expires == null) continue; // 会话 Cookie 不跨重启。
      if (record.isExpired(now)) continue;
      if (!seen.add(InMemoryCookieStore.storedCookieKey(record))) continue;
      out.add(record);
    }
    return skipped;
  }

  static Future<FileCookieStore> _openCleared(
    AtomicJsonStore store,
    void Function(String message)? onWarning,
    List<String> warnings,
    void Function(String message) warn,
    String reason,
  ) async {
    final message = 'Cookie 存储损坏，已清空：$reason';
    warn(message);
    try {
      await store.write(
        <String, Object?>{'schemaVersion': schemaVersion, 'cookies': <Object?>[]},
        retainBackup: false,
      );
    } catch (error) {
      // 内存已清空，下次写入会覆盖；但写回失败必须上报，不静默。
      warn('Cookie 清空写回失败（内存已清空，稍后写入会重试）：$error');
    }
    return FileCookieStore._(
      store,
      InMemoryCookieStore(),
      recoveredFromBackup: false,
      clearedCorruptData: true,
      openWarning: warnings.join('；'),
      onWarning: onWarning,
    );
  }

  /// 当前保存的 Cookie 数量（测试/调试用）。
  int get length => _delegate.length;

  /// 当前全部 Cookie 记录的只读快照（含会话 Cookie；委托底层内存存储）。
  @override
  List<StoredCookie> snapshot() => _delegate.snapshot();

  @override
  String? getCookieHeader(String url) => _delegate.getCookieHeader(url);

  @override
  void saveFromResponse(String url, List<String> setCookieHeaders) {
    _delegate.saveFromResponse(url, setCookieHeaders);
    _schedulePersist();
  }

  @override
  void replaceCookies(String url, List<String> setCookieHeaders) {
    _delegate.replaceCookies(url, setCookieHeaders);
    _schedulePersist();
  }

  @override
  void clear(String url) {
    _delegate.clear(url);
    _schedulePersist();
  }

  /// 等待持久化追上当前内存状态；未追上（写盘失败）时抛出该错误。
  ///
  /// 错误是 sticky 的：只有某次写盘真正成功才清除，因此第二次 [flush] 不会
  /// 在磁盘仍落后时假成功；失败也允许重试。
  @override
  Future<void> flush() async {
    await _drain();
    if (_dirty) {
      _schedulePersist();
      await _drain();
    }
    final error = _lastError;
    if (error != null) {
      final stack = _lastErrorStack;
      if (stack != null) Error.throwWithStackTrace(error, stack);
      throw error;
    }
  }

  Future<void> _drain() async {
    while (true) {
      final pending = _queue;
      await pending;
      if (identical(_queue, pending) && !_writeScheduled) return;
    }
  }

  void _schedulePersist() {
    _dirty = true;
    if (_writeScheduled) return;
    _writeScheduled = true;
    _queue = _queue.then((_) async {
      try {
        while (_dirty) {
          _dirty = false;
          try {
            await _writeSnapshot();
            _lastError = null;
            _lastErrorStack = null;
          } catch (error, stack) {
            _lastError = error;
            _lastErrorStack = stack;
            // 磁盘未追平内存：保持 dirty 供下次 flush/写入重试。
            _dirty = true;
            break;
          }
        }
      } finally {
        _writeScheduled = false;
      }
    });
  }

  Future<void> _writeSnapshot() async {
    final now = DateTime.now();
    final records = <StoredCookie>[
      for (final cookie in _delegate.snapshot())
        if (cookie.expires != null && !cookie.isExpired(now)) cookie,
    ];
    final envelope = <String, Object?>{
      'schemaVersion': schemaVersion,
      'cookies': <Object?>[for (final record in records) record.toJson()],
    };
    await _store.write(
      envelope,
      retainBackup: false,
      isValid: _envelopeReadable,
    );
  }
}
