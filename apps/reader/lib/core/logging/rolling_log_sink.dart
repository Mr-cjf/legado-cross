import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_logger.dart';
import 'log_event.dart';

/// 日志落盘端统计快照（只读）。
class LogSinkStatistics {
  const LogSinkStatistics({
    required this.droppedQueue,
    required this.droppedInvalid,
    required this.droppedWriteFailure,
    required this.pending,
    this.droppedOnClose = 0,
  });

  /// 队列满载舍弃条数（导出 `counts.droppedQueue` 口径）。
  final int droppedQueue;

  /// 序列化失败/超长拒写条数（`counts.droppedInvalid` 口径）。
  final int droppedInvalid;

  /// 磁盘写入失败降级丢弃条数（不进入契约 counts，仅内部可观测）。
  final int droppedWriteFailure;

  /// 关闭/停止过程中丢弃的条数（不计入契约 `counts.droppedQueue`）。
  final int droppedOnClose;

  /// 当前队列中尚未写入的条数。
  final int pending;
}

/// 日志存储路径守卫：所有写入/清理/清空/计数共用的同一校验。
///
/// 以 [root]（应用支持目录）为可信根：根目录自身先 canonicalize（其祖先允许
/// 是系统链接，如 macOS 的 `/tmp`）；目标路径必须位于根内；途经的每一级
/// （含最终项）若存在必须是普通目录且不得是符号链接/junction。越界、链接、
/// 冻结的父级链接或非目录一律返回 null（调用方按 OFF 或写失败/清空失败处理）。
class LogStoragePathGuard {
  const LogStoragePathGuard._();

  /// 校验并返回 [target] 在 [root] 内的安全路径（已存在部分为真实路径，未存在
  /// 的尾部为已确认无链接的纯名字待创建分量）。不安全或不可用返回 null。
  static Future<String?> resolveDirectory(Directory root, String target) async {
    try {
      if (!_isWithinOrEqual(root.path, target)) return null;
      final rootReal = await root.resolveSymbolicLinks();
      if ((await FileStat.stat(rootReal)).type != FileSystemEntityType.directory) {
        return null;
      }
      final rest = target.length <= root.path.length
          ? ''
          : target.substring(root.path.length);
      final segments = rest
          .split(RegExp(r'[\\/]'))
          .where((segment) => segment.isNotEmpty)
          .toList(growable: false);
      var current = rootReal;
      for (var i = 0; i < segments.length; i++) {
        final segment = segments[i];
        if (!_isPlainSegment(segment)) return null;
        final next = RollingLogSink._joinPath(current, segment);
        final type = await FileSystemEntity.type(next, followLinks: false);
        if (type == FileSystemEntityType.link) return null;
        if (type == FileSystemEntityType.notFound) {
          var pending = next;
          for (var j = i + 1; j < segments.length; j++) {
            if (!_isPlainSegment(segments[j])) return null;
            pending = RollingLogSink._joinPath(pending, segments[j]);
          }
          return pending;
        }
        if (type != FileSystemEntityType.directory) return null;
        final resolved = await Directory(next).resolveSymbolicLinks();
        if (!_isWithinOrEqual(rootReal, resolved)) return null;
        current = resolved;
      }
      return current;
    } on Object {
      return null;
    }
  }

  /// [target] 是否为 [root] 之下（含等于）的路径（词法比较，Windows 忽略大小写）。
  static bool _isWithinOrEqual(String root, String target) {
    final r = _comparisonKey(root);
    final t = _comparisonKey(target);
    if (t == r) return true;
    final prefix = r.endsWith('/') ? r : '$r/';
    return t.startsWith(prefix);
  }

  static String _comparisonKey(String path) {
    var key = path.replaceAll('\\', '/');
    while (key.length > 1 && key.endsWith('/') && !key.endsWith(':/')) {
      key = key.substring(0, key.length - 1);
    }
    return Platform.isWindows ? key.toLowerCase() : key;
  }

  static bool _isPlainSegment(String segment) {
    if (segment.isEmpty || segment == '.' || segment == '..') return false;
    if (segment.contains('/') ||
        segment.contains('\\') ||
        segment.contains('\u0000')) {
      return false;
    }
    if (Platform.isWindows) {
      if (segment.contains(':')) return false;
      final last = segment.codeUnitAt(segment.length - 1);
      if (last == 0x20 || last == 0x2E) return false;
    }
    return true;
  }
}

/// 本地诊断日志落盘端：单写者异步队列 + 滚动文件 + 清理/清空。
///
/// 依据 `docs/versions/local-diagnostics/event-contract.md`：
/// - 普通日志写 `<logDirectory>/app-<yyyyMMdd-HHmmss>-<NNN>.jsonl`，异常日志写
///   `<crashDirectory>/crash-<yyyyMMdd-HHmmss>-<NNN>.jsonl`；目录按事件 `code`
///   决定（`UNHANDLED_ERROR`、`BOOT_FAILED` → crash），与 `level` 无关；
/// - 单文件 1 MiB、普通最多 10 个、异常最多 3 个、按修改时间保留 7 天；写前轮转，
///   启动（首个写者/首次 flush）时清理；
/// - 新建文件扫描同目录同 UTC 秒现存匹配文件取最大序号 +1，不覆盖已有文件；
///   达到 [maxSequencePerSecond]（默认 999）时等待下一个 UTC 秒；
/// - 只处理本模块命名匹配的文件，不跟随符号链接、不递归删除目录；
/// - 单写者异步队列（容量 512），满载舍弃低级别事件并计数；`UNHANDLED_ERROR`、
///   `BOOT_FAILED` 与 `fatal` 事件触发限时优先 flush；
/// - 任何内部失败（序列化、磁盘、清理）都不向调用方抛错、不递归记错。
class RollingLogSink implements LogEventSink {
  RollingLogSink({
    required Directory logDirectory,
    required Directory crashDirectory,
    Directory? supportDirectory,
    DateTime Function()? clock,
    int maxFileBytes = 1024 * 1024,
    int maxNormalFiles = 10,
    int maxCrashFiles = 3,
    this.retention = const Duration(days: 7),
    int queueCapacity = 512,
    int maxSequencePerSecond = 999,
    int maxBatchRecords = 64,
    this.batchDelay = const Duration(milliseconds: 10),
    this.flushTimeout = const Duration(seconds: 3),
    this.urgentFlushTimeout = const Duration(seconds: 1),
    this.closeTimeout = const Duration(seconds: 2),
    this.sequenceWaitTimeout = const Duration(seconds: 5),
  }) : _clock = clock ?? DateTime.now,
       _maxFileBytes = maxFileBytes,
       _queueCapacity = queueCapacity,
       _maxSequence = maxSequencePerSecond,
       _maxBatchRecords = maxBatchRecords,
       assert(maxFileBytes > 0),
       assert(maxNormalFiles > 0),
       assert(maxCrashFiles > 0),
       assert(queueCapacity > 0),
       assert(maxSequencePerSecond > 0 && maxSequencePerSecond <= 999),
       assert(maxBatchRecords > 0) {
    _root = supportDirectory ?? logDirectory.parent;
    _normal = _Target(
      directory: logDirectory,
      root: _root,
      prefix: 'app',
      maxFiles: maxNormalFiles,
      pattern: RegExp(r'^app-(\d{8}-\d{6})-(\d{3})\.jsonl$'),
    );
    _crash = _Target(
      directory: crashDirectory,
      root: _root,
      prefix: 'crash',
      maxFiles: maxCrashFiles,
      pattern: RegExp(r'^crash-(\d{8}-\d{6})-(\d{3})\.jsonl$'),
    );
  }

  final DateTime Function() _clock;
  final int _maxFileBytes;
  final Duration retention;
  final Duration batchDelay;
  final Duration flushTimeout;
  final Duration urgentFlushTimeout;
  final Duration closeTimeout;
  final Duration sequenceWaitTimeout;
  final int _queueCapacity;
  final int _maxSequence;
  final int _maxBatchRecords;

  late final _Target _normal;
  late final _Target _crash;
  late final Directory _root;

  final List<_PendingRecord> _pending = <_PendingRecord>[];
  Future<void>? _writerFuture;
  Future<void>? _cleanupFuture;
  Future<void>? _closeFuture;
  Timer? _batchTimer;
  bool _accepting = true;
  bool _closed = false;
  bool _abortWaiting = false;
  bool _urgentFlushPending = false;

  int _droppedQueue = 0;
  int _droppedInvalid = 0;
  int _droppedWriteFailure = 0;
  int _droppedOnClose = 0;

  /// 队列满载舍弃条数。
  int get droppedQueue => _droppedQueue;

  /// 序列化失败/超长拒写条数。
  int get droppedInvalid => _droppedInvalid;

  /// 磁盘写入失败降级丢弃条数。
  int get droppedWriteFailure => _droppedWriteFailure;

  /// 关闭/停止过程中丢弃的条数（不计入 `droppedQueue`：后者仅表示队列满载舍弃）。
  int get droppedOnClose => _droppedOnClose;

  /// 当前队列中尚未写入的条数。
  int get pendingCount => _pending.length;

  /// 是否已关闭。
  bool get isClosed => _closed;

  /// 统计快照。
  LogSinkStatistics get statistics => LogSinkStatistics(
    droppedQueue: _droppedQueue,
    droppedInvalid: _droppedInvalid,
    droppedWriteFailure: _droppedWriteFailure,
    droppedOnClose: _droppedOnClose,
    pending: _pending.length,
  );

  static bool _isCrashCode(LogCode code) =>
      code == LogCode.unhandledError || code == LogCode.bootFailed;

  /// 入队一条事件；同步返回、从不抛错。关闭/关闭中直接忽略。
  @override
  void add(LogEvent event) {
    try {
      if (!_accepting) return;
      final Uint8List bytes;
      try {
        bytes = Uint8List.fromList(utf8.encode(event.toJsonLine()));
      } on Object {
        _droppedInvalid++;
        return;
      }
      if (bytes.isEmpty || bytes.length > logMaxLineBytes) {
        _droppedInvalid++;
        return;
      }
      final bool crash;
      try {
        crash = _isCrashCode(event.code);
      } on Object {
        return;
      }
      // 优先级：先按 level 权重（info < warn < error < fatal），同级时异常事件占先。
      final priority = event.level.weight * 2 + (crash ? 1 : 0);
      final record = _PendingRecord(
        bytes: bytes,
        priority: priority,
        isCrash: crash,
      );
      _enqueue(record);
      if (crash || event.level == LogLevel.fatal) {
        _scheduleUrgentFlush();
      } else {
        _scheduleBatchWrite();
      }
    } on Object {
      // 日志内部失败不得影响业务。
    }
  }

  void _enqueue(_PendingRecord record) {
    if (_pending.length < _queueCapacity) {
      _pending.add(record);
      return;
    }
    var lowestWeight = _pending[0].priority;
    var lowestIndex = 0;
    for (var i = 1; i < _pending.length; i++) {
      if (_pending[i].priority < lowestWeight) {
        lowestWeight = _pending[i].priority;
        lowestIndex = i;
      }
    }
    if (record.priority > lowestWeight) {
      _pending.removeAt(lowestIndex);
      _pending.add(record);
    }
    _droppedQueue++;
  }

  void _cancelBatchTimer() {
    _batchTimer?.cancel();
    _batchTimer = null;
  }

  void _scheduleBatchWrite() {
    if (_batchTimer != null || _writerFuture != null) return;
    _batchTimer = Timer(batchDelay, () {
      _batchTimer = null;
      _ensureWriter();
    });
  }

  void _scheduleUrgentFlush() {
    _cancelBatchTimer();
    _ensureWriter();
    if (_urgentFlushPending) return;
    _urgentFlushPending = true;
    unawaited(_runUrgentFlush());
  }

  Future<void> _runUrgentFlush() async {
    try {
      await _flushInternal(urgentFlushTimeout);
    } on Object {
      // 忽略
    } finally {
      _urgentFlushPending = false;
    }
  }

  void _ensureWriter() {
    if (_closed) return;
    if (_writerFuture != null) return;
    _writerFuture = _runWriter();
  }

  Future<void> _runWriter() async {
    var aborted = false;
    try {
      // 让出一次微任务，合并同一同步批次内入队的事件。
      await Future<void>.value();
      await _ensureStartupCleanup();
      while (_pending.isNotEmpty) {
        if (_closed) break;
        final batch = _takeBatch();
        if (batch.isEmpty) break;
        await _writeBatch(batch);
      }
    } on Object {
      aborted = true;
    } finally {
      _writerFuture = null;
      if (!aborted &&
          _pending.isNotEmpty &&
          _accepting &&
          !_closed &&
          _batchTimer == null) {
        _scheduleBatchWrite();
      }
    }
  }

  List<_PendingRecord> _takeBatch() {
    final n = _pending.length < _maxBatchRecords
        ? _pending.length
        : _maxBatchRecords;
    final batch = _pending.sublist(0, n);
    _pending.removeRange(0, n);
    return batch;
  }

  Future<void> _writeBatch(List<_PendingRecord> batch) async {
    final normal = <_PendingRecord>[];
    final crash = <_PendingRecord>[];
    for (final record in batch) {
      if (record.isCrash) {
        crash.add(record);
      } else {
        normal.add(record);
      }
    }
    await _appendRecords(_normal, normal);
    await _appendRecords(_crash, crash);
  }

  Future<void> _appendRecords(_Target target, List<_PendingRecord> records) async {
    if (records.isEmpty) return;
    var index = 0;
    while (index < records.length) {
      if (_closed) {
        _droppedOnClose += records.length - index;
        return;
      }
      _ActiveFile? active;
      var startSize = 0;
      try {
        active = await _ensureActiveFile(target);
        // 写前轮转：当前文件已有内容且放不下下一条时，滚动到新文件。
        if (active.size > 0 &&
            active.size + records[index].length > _maxFileBytes) {
          await _closeTarget(target);
          active = await _ensureActiveFile(target);
        }
        startSize = active.size;
        final builder = BytesBuilder(copy: false);
        while (index < records.length &&
            startSize + builder.length + records[index].length <=
                _maxFileBytes) {
          builder.add(records[index].bytes);
          index++;
        }
        if (builder.isEmpty) {
          // 单条超过单文件上限（正常不会发生）：仍写入空文件，避免死循环。
          builder.add(records[index].bytes);
          index++;
        }
        final data = builder.takeBytes();
        await active.raf.writeFrom(data);
        active.size = startSize + data.length;
      } on _SequenceWaitAborted catch (aborted) {
        if (aborted.onClose) {
          _droppedOnClose += records.length - index;
        } else {
          _droppedQueue += records.length - index;
        }
        return;
      } on Object {
        _droppedWriteFailure += records.length - index;
        await _recoverAfterWriteFailure(target, active, startSize);
        return;
      }
    }
  }

  Future<void> _recoverAfterWriteFailure(
    _Target target,
    _ActiveFile? active,
    int startSize,
  ) async {
    if (active != null) {
      try {
        final length = await active.raf.length();
        if (length > startSize) {
          await active.raf.truncate(startSize);
        }
      } on Object {
        // 忽略
      }
      try {
        await active.raf.close();
      } on Object {
        // 忽略
      }
    }
    target.active = null;
  }

  Future<_ActiveFile> _ensureActiveFile(_Target target) async {
    final active = target.active;
    if (active != null) return active;
    final created = await _createFile(target);
    target.active = created;
    return created;
  }

  Future<_ActiveFile> _createFile(_Target target) async {
    final safeDir = await _resolveTargetDir(target);
    if (safeDir == null) {
      throw FileSystemException(
        'unsafe log directory',
        target.directory.path,
      );
    }
    final dir = Directory(safeDir);
    final dirType = await FileSystemEntity.type(safeDir, followLinks: false);
    if (dirType == FileSystemEntityType.notFound) {
      await dir.create(recursive: true);
    } else if (dirType != FileSystemEntityType.directory) {
      throw FileSystemException('log directory is not a directory', dir.path);
    }
    final waitStopwatch = Stopwatch()..start();
    while (true) {
      if (_closed && _abortWaiting) {
        throw const _SequenceWaitAborted(onClose: true);
      }
      final now = _clock().toUtc();
      final secondKey = _formatSecondKey(now);
      final files = await _scanEventFilesAt(target, safeDir);
      var maxSeq = 0;
      for (final f in files) {
        if (f.secondKey == secondKey && f.sequence > maxSeq) {
          maxSeq = f.sequence;
        }
      }
      final next = maxSeq + 1;
      if (next > _maxSequence) {
        final moved = await _waitForNextSecond(secondKey, waitStopwatch);
        if (!moved) {
          throw _SequenceWaitAborted(onClose: _closed || _abortWaiting);
        }
        continue;
      }
      final name =
          '${target.prefix}-$secondKey-${next.toString().padLeft(3, '0')}.jsonl';
      final file = File(_joinPath(safeDir, name));
      try {
        await file.create(exclusive: true);
      } on FileSystemException {
        if (await file.exists()) continue;
        rethrow;
      }
      final raf = await file.open(mode: FileMode.append);
      return _ActiveFile(raf: raf, name: name);
    }
  }

  Future<bool> _waitForNextSecond(
    String secondKey,
    Stopwatch waited,
  ) async {
    while (true) {
      if (_abortWaiting || _closed) return false;
      if (waited.elapsed >= sequenceWaitTimeout) return false;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (_abortWaiting || _closed) return false;
      if (_formatSecondKey(_clock().toUtc()) != secondKey) return true;
    }
  }

  Future<void> _closeTarget(_Target target) async {
    final active = target.active;
    target.active = null;
    if (active == null) return;
    try {
      await active.raf.flush();
    } on Object {
      // 忽略
    }
    try {
      await active.raf.close();
    } on Object {
      // 忽略
    }
  }

  Future<void> _ensureStartupCleanup() {
    return _cleanupFuture ??= _runStartupCleanup();
  }

  Future<void> _runStartupCleanup() async {
    try {
      await cleanUp();
    } on Object {
      // 清理失败不阻断写入/业务
    }
  }

  /// 刷新已入队事件；限时（默认 [flushTimeout]），超时或失败不抛出。
  @override
  Future<void> flush({Duration? timeout}) async {
    if (_closed) return;
    final limit = timeout ?? flushTimeout;
    if (limit <= Duration.zero) return;
    final watch = Stopwatch()..start();
    try {
      _cancelBatchTimer();
      if (_pending.isNotEmpty) _ensureWriter();
      await _ensureStartupCleanup().timeout(
        limit,
        onTimeout: () {},
      );
      _ensureWriter();
      final writer = _writerFuture;
      if (writer == null) return;
      final remaining = limit - watch.elapsed;
      if (remaining <= Duration.zero) return;
      await writer.timeout(remaining, onTimeout: () {});
    } on Object {
      // 落盘失败不向业务抛出
    }
  }

  Future<void> _flushInternal(Duration limit) async {
    if (_closed || limit <= Duration.zero) return;
    final watch = Stopwatch()..start();
    try {
      _cancelBatchTimer();
      if (_pending.isNotEmpty) _ensureWriter();
      await _ensureStartupCleanup().timeout(limit, onTimeout: () {});
      _ensureWriter();
      final writer = _writerFuture;
      if (writer == null) return;
      final remaining = limit - watch.elapsed;
      if (remaining <= Duration.zero) return;
      await writer.timeout(remaining, onTimeout: () {});
    } on Object {
      // 忽略
    }
  }

  /// 关闭：限时排空队列（默认 [closeTimeout]），打断等待、丢弃残余、
  /// 关闭文件句柄；幂等、不抛错。关闭后 [add] 被忽略。
  @override
  Future<void> close({Duration? timeout}) {
    if (_closed) return Future<void>.value();
    return _closeFuture ??= _closeInternal(timeout ?? closeTimeout);
  }

  Future<void> _closeInternal(Duration timeout) async {
    _accepting = false;
    _cancelBatchTimer();
    final watch = Stopwatch()..start();

    // 阶段 1：限时排空已入队事件。
    try {
      await _ensureStartupCleanup().timeout(timeout, onTimeout: () {});
    } on Object {
      // 忽略
    }
    if (_pending.isNotEmpty || _writerFuture != null) {
      _ensureWriter();
      final writer = _writerFuture;
      if (writer != null) {
        final remaining = timeout - watch.elapsed;
        if (remaining > Duration.zero) {
          try {
            await writer.timeout(remaining, onTimeout: () {});
          } on Object {
            // 忽略
          }
        }
      }
    }

    // 阶段 2：停止写者、打断等待、丢弃残余。
    _closed = true;
    _abortWaiting = true;
    final writer = _writerFuture;
    if (writer != null) {
      final remaining = timeout - watch.elapsed;
      final grace = remaining > const Duration(milliseconds: 100)
          ? const Duration(milliseconds: 100)
          : (remaining > Duration.zero
                ? remaining
                : const Duration(milliseconds: 20));
      try {
        await writer.timeout(grace, onTimeout: () {});
      } on Object {
        // 忽略
      }
    }
    if (_pending.isNotEmpty) {
      _droppedOnClose += _pending.length;
      _pending.clear();
    }
    _writerFuture = null;
    await _closeTarget(_normal);
    await _closeTarget(_crash);
    _abortWaiting = false;
  }

  /// 执行清理：按修改时间保留 [retention]，按数量上限淘汰（最旧优先）。
  /// 只处理本模块命名匹配的文件，不跟随符号链接、不递归删目录；从不抛错。
  Future<void> cleanUp() async {
    for (final target in <_Target>[_normal, _crash]) {
      try {
        await _cleanTarget(target);
      } on Object {
        // 清理失败不阻断
      }
    }
  }

  Future<void> _cleanTarget(_Target target) async {
    final files = await _scanEventFiles(target);
    if (files.isEmpty) return;
    final cutoff = _clock().toUtc().subtract(retention);
    final kept = <_EventFile>[];
    for (final f in files) {
      var expired = false;
      try {
        final stat = await f.file.stat();
        expired = stat.modified.toUtc().isBefore(cutoff);
      } on Object {
        expired = false;
      }
      if (expired) {
        await _deleteEventFile(target, f);
      } else {
        kept.add(f);
      }
    }
    kept.sort((a, b) {
      final bySecond = a.secondKey.compareTo(b.secondKey);
      if (bySecond != 0) return bySecond;
      return a.sequence.compareTo(b.sequence);
    });
    final excess = kept.length - target.maxFiles;
    if (excess > 0) {
      for (var i = 0; i < excess; i++) {
        await _deleteEventFile(target, kept[i]);
      }
    }
  }

  Future<bool> _deleteEventFile(_Target target, _EventFile ef) async {
    if (target.active?.name == ef.name) return false;
    try {
      final type = await FileSystemEntity.type(
        ef.file.path,
        followLinks: false,
      );
      if (type != FileSystemEntityType.file) return false;
      await ef.file.delete();
      return true;
    } on Object {
      return false;
    }
  }

  /// 显式清空：只移除本模块命名匹配的事件文件（与清理/写入同一路径校验）。
  ///
  /// 返回是否真的清空成功：目录校验失败（如 `logs`/`logs/crash` 是符号链接、
  /// 越界或不可用）、扫描失败、删除失败或清空后仍有残留匹配文件都返回 false；
  /// 失败时不会跟随链接，也不会报告成功。
  Future<bool> clear() async {
    var ok = true;
    for (final target in <_Target>[_normal, _crash]) {
      try {
        await _closeTarget(target);
        final safeDir = await _resolveTargetDir(target);
        if (safeDir == null) {
          ok = false;
          continue;
        }
        final files = await _scanEventFilesAt(target, safeDir);
        for (final f in files) {
          if (!await _deleteEventFile(target, f)) ok = false;
        }
        if ((await _scanEventFilesAt(target, safeDir)).isNotEmpty) ok = false;
      } on Object {
        ok = false;
      }
    }
    return ok;
  }

  /// 现存本模块命名匹配的事件文件总数（`counts.files` 口径）。
  Future<int> countEventFiles() async {
    var count = 0;
    for (final target in <_Target>[_normal, _crash]) {
      try {
        count += (await _scanEventFiles(target)).length;
      } on Object {
        // 忽略
      }
    }
    return count;
  }

  Future<List<_EventFile>> _scanEventFiles(_Target target) async {
    final safeDir = await _resolveTargetDir(target);
    if (safeDir == null) return <_EventFile>[];
    try {
      return await _scanEventFilesAt(target, safeDir);
    } on Object {
      // 目录不可读等：返回已扫描部分
      return <_EventFile>[];
    }
  }

  /// 在已通过 [LogStoragePathGuard] 校验的安全目录内扫描匹配的普通事件文件。
  /// 目录不可读、扫描失败或（校验后）不是目录时抛出，由调用方决定降级或报失败。
  Future<List<_EventFile>> _scanEventFilesAt(
    _Target target,
    String safeDir,
  ) async {
    final result = <_EventFile>[];
    final dirType = await FileSystemEntity.type(safeDir, followLinks: false);
    if (dirType == FileSystemEntityType.notFound) return result;
    if (dirType != FileSystemEntityType.directory) {
      throw FileSystemException('log directory is not a directory', safeDir);
    }
    final dir = Directory(safeDir);
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = _basename(entity.path);
      final match = target.pattern.firstMatch(name);
      if (match == null || match.end != name.length) continue;
      final seq = int.tryParse(match.group(2)!);
      if (seq == null) continue;
      final entityType = await FileSystemEntity.type(
        entity.path,
        followLinks: false,
      );
      if (entityType != FileSystemEntityType.file) continue;
      result.add(
        _EventFile(
          file: entity,
          name: name,
          secondKey: match.group(1)!,
          sequence: seq,
        ),
      );
    }
    return result;
  }

  /// 目标目录的唯一安全校验入口：写入、清理、清空、计数都经此解析。
  Future<String?> _resolveTargetDir(_Target target) async {
    try {
      return await LogStoragePathGuard.resolveDirectory(
        target.root,
        target.directory.path,
      );
    } on Object {
      return null;
    }
  }

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index < 0 ? normalized : normalized.substring(index + 1);
  }

  static String _joinPath(String dir, String name) {
    if (dir.endsWith('/') || dir.endsWith('\\')) return '$dir$name';
    return '$dir${Platform.pathSeparator}$name';
  }

  static String _pad(int value, int width) =>
      value.toString().padLeft(width, '0');

  static String _formatSecondKey(DateTime utc) {
    return '${_pad(utc.year, 4)}${_pad(utc.month, 2)}${_pad(utc.day, 2)}'
        '-${_pad(utc.hour, 2)}${_pad(utc.minute, 2)}${_pad(utc.second, 2)}';
  }
}

class _Target {
  _Target({
    required this.directory,
    required this.root,
    required this.prefix,
    required this.maxFiles,
    required this.pattern,
  });

  final Directory directory;
  final Directory root;
  final String prefix;
  final int maxFiles;
  final RegExp pattern;
  _ActiveFile? active;
}

class _ActiveFile {
  _ActiveFile({required this.raf, required this.name});

  final RandomAccessFile raf;
  final String name;
  int size = 0;
}

class _EventFile {
  _EventFile({
    required this.file,
    required this.name,
    required this.secondKey,
    required this.sequence,
  });

  final File file;
  final String name;
  final String secondKey;
  final int sequence;
}

class _PendingRecord {
  _PendingRecord({
    required this.bytes,
    required this.priority,
    required this.isCrash,
  });

  final Uint8List bytes;
  final int priority;
  final bool isCrash;

  int get length => bytes.length;
}

class _SequenceWaitAborted implements Exception {
  const _SequenceWaitAborted({required this.onClose});

  /// 是否由关闭/停止打断（此类丢弃不计入队列满载 `droppedQueue`）。
  final bool onClose;
}
