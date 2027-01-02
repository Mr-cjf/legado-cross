import 'dart:collection';
import 'dart:io';

import 'package:path_provider/path_provider.dart'
    show getApplicationSupportDirectory;

import '../core/logging/app_logger.dart';
import '../core/logging/log_event.dart';
import '../core/logging/log_preferences.dart';
import '../core/logging/log_sanitizer.dart';
import '../core/logging/rolling_log_sink.dart';

/// 首帧前早期缓存默认上限（事件契约 §14.3：64 条）。
const int defaultPreBootstrapCapacity = 64;

/// 只缓存这两类异常事件码（契约 §14.3）；其它事件首帧前不缓存。
bool _isEarlyCacheCode(LogCode code) =>
    code == LogCode.unhandledError || code == LogCode.bootFailed;

/// 日志引导：首帧后按授权装配落盘器，并托管首帧前早期缓存与 logger 生命周期。
///
/// 契约（`docs/versions/local-diagnostics/event-contract.md` §14、§8、§13）：
/// - **首帧前**：入口把本实例作为 [logger] 注入 `GlobalErrorCapture`；[emit]
///   只把 `UNHANDLED_ERROR`、`BOOT_FAILED` 放入内存早期缓存（上限
///   [defaultPreBootstrapCapacity] 条、按到达顺序，满则弃最旧并累计
///   [droppedPreBootstrap]），其它事件忽略；不读磁盘、不落盘、不创建任何文件。
/// - **首帧后**：入口调用 [start]。读取 `<supportDir>/logs/preferences.json`
///   的授权（经 [LogPreferences]，默认 OFF；缺失/损坏/未知 `schemaVersion` 均按
///   OFF，不覆盖原文件）：
///   - 授权 ON：构建 [RollingLogSink]（`logDirectory = <supportDir>/logs`、
///     `crashDirectory = <supportDir>/logs/crash`，契约 §2/§4）与
///     `PipelineLogger(sink, LogSanitizer.instance)`，按到达顺序回放早期缓存
///     （均写 `crash/`），随后 [emit] 直接转发给该记录器；
///   - 授权 OFF（含 `getApplicationSupportDirectory()` 不可用）：不创建 sink、
///     不产生任何事件文件，清空早期缓存，[emit] 变为空操作。
/// - **生命周期（入口独占）**：统一 logger 归本实例所有，由入口（`main.dart` /
///   装配入口）独占 [flush]/[close]；`AppServices`/`AppRuntime` 只持有
///   [logger] 透传、不关闭它。`close` 幂等：关闭后拒绝新事件并关闭 sink。
/// - **会话中切换（日志页开关）**：[setEnabled] 在首帧后按持久化授权动态启停
///   当前会话的落盘器。开启时重新读取 `preferences.json`（只认 ON，本方法自身
///   不写偏好），ON 时构建新的 sink 并回放早期缓存；关闭时立即停止接收新事件，
///   对原 sink flush/close，不删除、不改写任何已有事件文件；[close] 为终态。
///
/// 本类不依赖 UI、主题或路由；支持目录与时钟可注入以便测试（生产分别默认
/// `getApplicationSupportDirectory()` 与 `DateTime.now`）。内部任何失败都被吞掉，
/// 不影响业务，也不向调用方抛错。
class LoggingBootstrap implements AppLogger {
  LoggingBootstrap({
    Future<Directory> Function()? supportDirProvider,
    DateTime Function()? clock,
    int preBootstrapCapacity = defaultPreBootstrapCapacity,
  }) : assert(preBootstrapCapacity > 0),
       _supportDirProvider =
           supportDirProvider ?? getApplicationSupportDirectory,
       _clock = clock ?? DateTime.now,
       _preBootstrapCapacity = preBootstrapCapacity;

  final Future<Directory> Function() _supportDirProvider;
  final DateTime Function() _clock;
  final int _preBootstrapCapacity;

  final ListQueue<LogEvent> _preBootstrap = ListQueue<LogEvent>();
  _BootstrapState _state = _BootstrapState.idle;
  int _droppedPreBootstrap = 0;
  RollingLogSink? _sink;
  PipelineLogger? _activeLogger;
  Directory? _logDirectory;
  Directory? _crashDirectory;
  Directory? _supportDir;
  Future<bool>? _startFuture;
  Future<void>? _closeFuture;
  Future<void> _operationTail = Future<void>.value();

  /// 供入口（`GlobalErrorCapture`、`AppServicesConfig.logger`）注入的记录器入口。
  ///
  /// 即本实例：首帧前进入早期缓存、[start] 后转发给真实记录器或空实现。
  AppLogger get logger => this;

  /// 当前会话是否正在落盘：已 [start] 且授权为 ON、未被 [setEnabled] 关闭；
  /// [close] 之后恒为 false。
  bool get isEnabled => _state == _BootstrapState.enabled;

  /// 是否已关闭（[close] 之后为 true）。
  bool get isClosed => _state == _BootstrapState.closed;

  /// 首帧前有界缓存溢出舍弃的累计条数（导出 `counts.droppedPreBootstrap` 口径）。
  int get droppedPreBootstrap => _droppedPreBootstrap;

  /// 当前仍在早期缓存中的事件条数。
  int get pendingPreBootstrapCount => _preBootstrap.length;

  /// 当前生效的落盘端：仅 ON 时非 null（切换 OFF 后置空）；[close] 时若仍有
  /// 生效落盘端，仍返回原实例以便查询状态（[RollingLogSink.isClosed] 为 true）。
  RollingLogSink? get sink => _sink;

  /// 普通事件日志目录 `<supportDir>/logs`（仅 ON 时非 null，切换 OFF 后置空）。
  Directory? get logDirectory => _logDirectory;

  /// 异常事件日志目录 `<supportDir>/logs/crash`（仅 ON 时非 null，切换 OFF 后置空）。
  Directory? get crashDirectory => _crashDirectory;

  /// 首帧后调用：读取授权并装配落盘器，返回是否启用（ON 为 true）。
  ///
  /// 幂等：重复调用返回同一个结果，不重复构建 sink、不重复回放早期缓存。
  /// 目录不可用（如 HarmonyOS / 插件缺失）、偏好缺失或损坏一律按 OFF 返回
  /// false，不创建 sink、不产生事件文件、不抛错。
  Future<bool> start() {
    if (_state == _BootstrapState.closed) return Future<bool>.value(false);
    return _startFuture ??= _enqueue(_start);
  }

  Future<bool> _start() async {
    if (_state == _BootstrapState.closed) return false;
    _state = _BootstrapState.starting;
    final Directory supportDir;
    try {
      supportDir = await _supportDirProvider();
    } on Object {
      // 目录不可用按 OFF 行为运行，不把目录获取失败当作开启落盘（契约 §13）。
      _finishDisabled();
      return false;
    }
    _supportDir = supportDir;
    if (_state == _BootstrapState.closed) {
      _preBootstrap.clear();
      return false;
    }
    bool enabled;
    try {
      enabled = await LogPreferences(supportDir: supportDir).load();
    } on Object {
      enabled = false;
    }
    if (_state == _BootstrapState.closed) {
      _preBootstrap.clear();
      return false;
    }
    if (!enabled) {
      // OFF：清空早期缓存、不创建 sink、不产生事件文件。
      _finishDisabled();
      return false;
    }
    if (!await _activate(supportDir)) {
      // 装配失败按 OFF 行为运行，不影响业务。
      _finishDisabled();
      return false;
    }
    return true;
  }

  /// 会话中按日志页开关启停当前落盘器，返回操作完成后的 [isEnabled]。
  ///
  /// **不写偏好**：调用方先经 [LogPreferences.setRecording] 持久化授权，成功
  /// 后再调用本方法使切换立即生效；持久化失败时不要调用，运行状态保持原值。
  /// - `true`：重新读取持久化授权，仅当其为 ON 时才构建新 sink 并回放早期缓存；
  ///   未启动（[start] 之前）、目录不可用、偏好为 OFF/损坏、构造失败或已
  ///   [close] 时保持 OFF，不创建 sink、不产生事件文件；
  /// - `false`：立即停止接收新事件（之后 [emit] 丢弃），对原 sink flush/close；
  ///   不删除、不改写任何已有事件文件；
  /// - 幂等：重复请求同一状态不重复构建或关闭；[close] 之后不可再开启。
  Future<bool> setEnabled(bool enabled) {
    if (_state == _BootstrapState.closed) return Future<bool>.value(false);
    if (_startFuture == null) return Future<bool>.value(isEnabled);
    return _enqueue<bool>(() async {
      if (enabled) return _enable();
      await _disable();
      return false;
    });
  }

  Future<bool> _enable() async {
    if (_state == _BootstrapState.closed) return false;
    if (_state == _BootstrapState.enabled) return true;
    if (_state == _BootstrapState.idle ||
        _state == _BootstrapState.starting) {
      return false;
    }
    Directory supportDir;
    final cached = _supportDir;
    if (cached != null) {
      supportDir = cached;
    } else {
      try {
        supportDir = await _supportDirProvider();
      } on Object {
        return false;
      }
      if (_state == _BootstrapState.closed) return false;
      _supportDir = supportDir;
    }
    bool authorized;
    try {
      authorized = await LogPreferences(supportDir: supportDir).load();
    } on Object {
      authorized = false;
    }
    if (_state == _BootstrapState.closed) return false;
    if (!authorized) return false;
    if (await _activate(supportDir)) return true;
    _finishDisabled();
    return false;
  }

  Future<void> _disable() async {
    // 已 OFF / 已关闭：幂等，无副作用。
    if (_state != _BootstrapState.enabled) return;
    _state = _BootstrapState.disabled;
    _preBootstrap.clear();
    final logger = _activeLogger;
    _activeLogger = null;
    _sink = null;
    _logDirectory = null;
    _crashDirectory = null;
    if (logger == null) return;
    try {
      await logger.flush();
    } on Object {
      // 落盘失败不向业务抛出。
    }
    try {
      await logger.close();
    } on Object {
      // 关闭失败不向业务抛出。
    }
  }

  /// 构建 sink/记录器并切到 enabled，随后按到达顺序回放早期缓存（均写
  /// crash/，契约 §14.4）；构造失败返回 false 且不改动当前状态。
  ///
  /// 装配前对 `<supportDir>/logs` 与 `<supportDir>/logs/crash` 做同一路径校验
  /// （canonicalize 根目录、完整路径必须位于 support 内、沿途不得是符号链接/
  /// junction）；越界或链接一律不装配（按 OFF 行为运行）。
  Future<bool> _activate(Directory supportDir) async {
    final Directory logDirectory;
    final Directory crashDirectory;
    final RollingLogSink sink;
    final PipelineLogger logger;
    try {
      final rawLogDirectory = _joinPath(
        supportDir.path,
        LogPreferences.directoryName,
      );
      final rawCrashDirectory = _joinPath(rawLogDirectory, 'crash');
      if (await LogStoragePathGuard.resolveDirectory(
            supportDir,
            rawLogDirectory,
          ) ==
          null) {
        return false;
      }
      if (await LogStoragePathGuard.resolveDirectory(
            supportDir,
            rawCrashDirectory,
          ) ==
          null) {
        return false;
      }
      logDirectory = Directory(rawLogDirectory);
      crashDirectory = Directory(rawCrashDirectory);
      sink = RollingLogSink(
        logDirectory: logDirectory,
        crashDirectory: crashDirectory,
        supportDirectory: supportDir,
        clock: _clock,
      );
      logger = PipelineLogger(
        sink: sink,
        sanitizer: LogSanitizer.instance,
      );
    } on Object {
      return false;
    }
    _sink = sink;
    _activeLogger = logger;
    _logDirectory = logDirectory;
    _crashDirectory = crashDirectory;
    _state = _BootstrapState.enabled;
    final pending = List<LogEvent>.of(_preBootstrap);
    _preBootstrap.clear();
    for (final event in pending) {
      logger.emit(event);
    }
    return true;
  }

  /// 串行执行状态迁移（start / setEnabled / close），避免并发切换互相覆盖。
  Future<T> _enqueue<T>(Future<T> Function() action) {
    final result = _operationTail.then((_) => action());
    _operationTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  void _finishDisabled() {
    _preBootstrap.clear();
    if (_state != _BootstrapState.closed) {
      _state = _BootstrapState.disabled;
    }
  }

  @override
  void emit(LogEvent event) {
    try {
      final state = _state;
      if (state == _BootstrapState.enabled) {
        _activeLogger?.emit(event);
      } else if (state == _BootstrapState.idle ||
          state == _BootstrapState.starting) {
        _cachePreBootstrap(event);
      }
      // disabled / closed：丢弃（授权 OFF 或已关闭，不落盘任何事件）。
    } on Object {
      // 日志内部失败不得影响业务。
    }
  }

  void _cachePreBootstrap(LogEvent event) {
    if (!_isEarlyCacheCode(event.code)) return;
    if (_preBootstrap.length >= _preBootstrapCapacity) {
      _preBootstrap.removeFirst();
      _droppedPreBootstrap++;
    }
    _preBootstrap.addLast(event);
  }

  @override
  Future<void> flush() async {
    final logger = _activeLogger;
    if (logger == null) return;
    try {
      await logger.flush();
    } on Object {
      // 落盘失败不向业务抛出。
    }
  }

  @override
  Future<void> close() {
    if (_state != _BootstrapState.closed) {
      // 同步标记终态：关闭后立即拒绝新事件，且不可再 start / setEnabled。
      _state = _BootstrapState.closed;
      _preBootstrap.clear();
    }
    return _closeFuture ??= _enqueue(_close);
  }

  Future<void> _close() async {
    _state = _BootstrapState.closed;
    _preBootstrap.clear();
    final logger = _activeLogger;
    _activeLogger = null;
    if (logger == null) return;
    try {
      await logger.flush();
    } on Object {
      // 落盘失败不向业务抛出。
    }
    try {
      await logger.close();
    } on Object {
      // 关闭失败不向业务抛出。
    }
  }
}

enum _BootstrapState { idle, starting, enabled, disabled, closed }

String _joinPath(String base, String child) {
  final separator = Platform.pathSeparator;
  final endsWithSeparator =
      base.endsWith(separator) || base.endsWith('/') || base.endsWith('\\');
  return endsWithSeparator ? '$base$child' : '$base$separator$child';
}
