/// 后台保活控制器：把用户手动开关与运行期租约汇总为「是否应当保活」，
/// 再通过 [KeepAliveService] 驱动 Android 前台服务启停。
///
/// 仅 Android 前台服务模式会真正调用 start/stop；iOS 有限后台任务与不支持的
/// 平台在状态与租约变化时只更新本地状态，不触碰原生启停。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:legado_cross/features/reader/data/reader_storage.dart';

import 'keep_alive_service.dart';

export 'keep_alive_models.dart';

/// 后台保活状态与启停控制器。
class KeepAliveController extends ChangeNotifier {
  KeepAliveController({
    required this._service,
    ReaderStorage? storage,
    this.storageKey = defaultStorageKey,
    Future<void> Function(Duration duration)? delay,
  }) : _storage = storage ?? InMemoryReaderStorage(),
       _delay = delay ?? _defaultDelay;

  /// 默认持久化键。
  static const String defaultStorageKey = 'reader.keep_alive.v1';

  /// 启动后复核原生状态的最大尝试次数（首次复核 + 重试）。
  static const int _startVerifyMaxAttempts = 3;

  /// 启动后复核原生状态的重试间隔；startForegroundService 是异步的。
  static const Duration _startVerifyRetryInterval = Duration(milliseconds: 200);

  static Future<void> _defaultDelay(Duration duration) =>
      Future<void>.delayed(duration);

  final KeepAliveService _service;
  final ReaderStorage _storage;
  final Future<void> Function(Duration duration) _delay;

  /// 持久化使用的存储键。
  final String storageKey;

  bool _manualEnabled = false;
  final Set<String> _leases = <String>{};
  KeepAliveNativeStatus? _status;
  bool _nativeRunning = false;
  String? _lastError;
  bool _busy = false;
  bool _reconcileAgain = false;
  Future<void>? _reconcileFuture;
  Future<void>? _refreshStatusFuture;
  bool _disposed = false;

  /// 用户是否手动开启后台保活。
  bool get manualEnabled => _manualEnabled;

  /// 当前持有的运行期租约（只读快照）。
  Set<String> get leases => Set<String>.unmodifiable(_leases);

  /// 是否应当运行后台保活：手动开启或任一租约持有。
  bool get shouldRun => _manualEnabled || _leases.isNotEmpty;

  /// 最近一次查询到的原生状态；尚未查询或查询失败时为 null。
  KeepAliveNativeStatus? get status => _status;

  /// 保活是否正在运行（本地跟踪，启动/停止成功后更新）。
  bool get nativeRunning => _nativeRunning;

  /// 最近一次原生调用的错误信息；成功调用后清空。
  String? get lastError => _lastError;

  /// 是否正在执行 reconcile。
  bool get busy => _busy;

  /// 从存储恢复手动开关，刷新原生状态并同步启停。
  Future<void> load() async {
    final raw = await _storage.readString(storageKey);
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['manualEnabled'] is bool) {
          _manualEnabled = decoded['manualEnabled'] as bool;
        }
      } catch (_) {
        // 存储内容损坏时按默认值处理。
      }
    }
    _notify();
    await refreshStatus();
    await reconcile();
  }

  /// 更新手动开关并持久化，随后同步启停。
  Future<void> setManualEnabled(bool value) async {
    if (_manualEnabled != value) {
      _manualEnabled = value;
      _notify();
    }
    await _persist();
    await reconcile();
  }

  /// 获取一个租约；同一 owner 重复获取幂等。
  Future<void> acquireLease(String owner) async {
    // 集合未变化时不通知监听者也不重复 reconcile。
    if (!_leases.add(owner)) return;
    _notify();
    await reconcile();
  }

  /// 释放一个租约；同一 owner 重复释放幂等。
  Future<void> releaseLease(String owner) async {
    // 集合未变化时不通知监听者也不重复 reconcile。
    if (!_leases.remove(owner)) return;
    _notify();
    await reconcile();
  }

  /// 按当前 [shouldRun] 与原生状态同步启停。
  ///
  /// 重入时标记 `_reconcileAgain` 并返回进行中的同一 Future，由那一轮循环到
  /// 状态稳定，调用方可 await 到最终完成。
  Future<void> reconcile() {
    if (_disposed) return Future<void>.value();
    final active = _reconcileFuture;
    if (active != null) {
      _reconcileAgain = true;
      return active;
    }
    // 先登记 in-flight Future 再启动循环：`_setBusy(true)` 的首次通知中
    // 监听回调若重入 reconcile()，会复用同一 Future 而不是启动第二个循环。
    final completer = Completer<void>();
    _reconcileFuture = completer.future;
    unawaited(
      _runReconcileLoop().then(
        (_) => completer.complete(),
        onError: (Object error, StackTrace stackTrace) {
          completer.completeError(error, stackTrace);
        },
      ),
    );
    return completer.future;
  }

  Future<void> _runReconcileLoop() async {
    _setBusy(true);
    try {
      do {
        _reconcileAgain = false;
        await _reconcileOnce();
      } while (_reconcileAgain && !_disposed);
    } finally {
      _reconcileFuture = null;
      _setBusy(false);
    }
  }

  Future<void> _reconcileOnce() async {
    if (_disposed) return;
    if (_status == null) {
      await refreshStatus();
    }
    final current = _status;
    if (current == null) return;
    if (current.support != KeepAlivePlatformSupport.androidForegroundService) {
      return;
    }
    if (shouldRun && !_nativeRunning) {
      try {
        final started = await _service.start();
        if (_disposed) return;
        if (!started) {
          // 原生未接受启动请求时不能静默，交由界面提示用户。
          _setError('原生未接受启动请求');
          return;
        }
        // start 返回 true 不代表前台服务真的在运行：再查一次原生状态复核。
        // startForegroundService 是异步的，立即查询可能仍非 running，
        // 因此未确认运行时短暂等待后重试若干次。
        var verified = await _service.status();
        if (_disposed) return;
        var attempts = 1;
        while (!verified.running && attempts < _startVerifyMaxAttempts) {
          await _delay(_startVerifyRetryInterval);
          if (_disposed) return;
          verified = await _service.status();
          if (_disposed) return;
          attempts++;
        }
        _status = verified;
        _nativeRunning = verified.running;
        if (verified.running) {
          _lastError = null;
        } else {
          _lastError = '保活服务启动后复核仍未运行，请检查通知权限与系统后台限制。';
        }
        _notify();
      } on PlatformException catch (error) {
        if (_disposed) return;
        _setError(_describe(error));
      } on MissingPluginException catch (error) {
        if (_disposed) return;
        _setError(_describe(error));
      }
    } else if (!shouldRun && _nativeRunning) {
      try {
        final stopped = await _service.stop();
        if (_disposed) return;
        if (stopped) {
          _nativeRunning = false;
          _lastError = null;
          _notify();
        } else {
          // stop 未被原生确认：以状态复核为准，避免本地长期显示「运行中」。
          final verified = await _service.status();
          if (_disposed) return;
          _status = verified;
          _nativeRunning = verified.running;
          _lastError = verified.running
              ? '保活服务停止后复核仍在运行，请稍后重试或到系统设置中停止应用。'
              : null;
          _notify();
        }
      } on PlatformException catch (error) {
        if (_disposed) return;
        _setError(_describe(error));
        await _refreshAfterStopFailure();
      } on MissingPluginException catch (error) {
        if (_disposed) return;
        _setError(_describe(error));
        await _refreshAfterStopFailure();
      }
    }
  }

  /// stop 失败后尽最大努力复核原生运行状态；同步本地标记但保留原错误。
  Future<void> _refreshAfterStopFailure() async {
    try {
      final verified = await _service.status();
      if (_disposed) return;
      _status = verified;
      _nativeRunning = verified.running;
      _notify();
    } on PlatformException {
      // 复核也失败时保留 stop 的错误信息。
    } on MissingPluginException {
      // 复核也失败时保留 stop 的错误信息。
    }
  }

  /// 查询原生状态并同步 [nativeRunning]。
  ///
  /// 已有查询在途时复用同一个查询 Future，避免连续调用时旧结果覆盖新结果。
  Future<void> refreshStatus() {
    if (_disposed) return Future<void>.value();
    final active = _refreshStatusFuture;
    if (active != null) return active;
    final next = _refreshStatusOnce().whenComplete(() {
      _refreshStatusFuture = null;
    });
    _refreshStatusFuture = next;
    return next;
  }

  Future<void> _refreshStatusOnce() async {
    try {
      final next = await _service.status();
      if (_disposed) return;
      _status = next;
      _nativeRunning = next.running;
      _lastError = null;
      _notify();
    } on PlatformException catch (error) {
      if (_disposed) return;
      _setError(_describe(error));
    } on MissingPluginException catch (error) {
      if (_disposed) return;
      _setError(_describe(error));
    }
  }

  /// 先刷新原生状态再对齐启停（设置页「刷新状态」）。
  Future<void> refreshAndReconcile() async {
    await refreshStatus();
    await reconcile();
  }

  /// 请求通知权限（Android 13+），完成后刷新状态并对齐启停。
  Future<void> requestNotificationPermission() async {
    if (_disposed) return;
    try {
      await _service.requestNotificationPermission();
    } on PlatformException catch (error) {
      if (_disposed) return;
      _setError(_describe(error));
      return;
    } on MissingPluginException catch (error) {
      if (_disposed) return;
      _setError(_describe(error));
      return;
    }
    if (_disposed) return;
    await refreshStatus();
    if (_disposed) return;
    await reconcile();
  }

  /// 请求忽略电池优化；失败返回 false 并记录 [lastError]。
  Future<bool> requestIgnoreBatteryOptimization() =>
      _runAction(_service.requestIgnoreBatteryOptimization);

  /// 打开系统通知设置页；失败返回 false 并记录 [lastError]。
  Future<bool> openNotificationSettings() =>
      _runAction(_service.openNotificationSettings);

  /// 打开应用详情设置页；失败返回 false 并记录 [lastError]。
  Future<bool> openAppSettings() => _runAction(_service.openAppSettings);

  /// 打开厂商自启动管理入口；失败返回 false 并记录 [lastError]。
  Future<bool> openAutoStartSettings() =>
      _runAction(_service.openAutoStartSettings);

  Future<bool> _runAction(Future<bool> Function() action) async {
    if (_disposed) return false;
    try {
      return await action();
    } on PlatformException catch (error) {
      if (_disposed) return false;
      _setError(_describe(error));
      return false;
    } on MissingPluginException catch (error) {
      if (_disposed) return false;
      _setError(_describe(error));
      return false;
    }
  }

  Future<void> _persist() async {
    try {
      Map<String, Object?> data = <String, Object?>{};
      final raw = await _storage.readString(storageKey);
      if (raw != null) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            data = Map<String, Object?>.from(decoded);
          }
        } catch (_) {
          // 损坏的旧值按空对象覆盖。
        }
      }
      data['manualEnabled'] = _manualEnabled;
      await _storage.writeString(storageKey, jsonEncode(data));
    } catch (error) {
      // 存储异常不阻断开关变更与后续 reconcile，转为可见错误。
      if (_disposed) return;
      _setError('保存后台保活设置失败：${_describe(error)}');
    }
  }

  void _setError(String message) {
    _lastError = message;
    _notify();
  }

  void _setBusy(bool value) {
    if (_busy == value) return;
    _busy = value;
    _notify();
  }

  String _describe(Object error) {
    if (error is PlatformException) {
      final message = error.message;
      if (message != null && message.trim().isNotEmpty) return message.trim();
      return error.code;
    }
    if (error is MissingPluginException) {
      final message = error.message;
      if (message != null && message.trim().isNotEmpty) return message.trim();
      return '原生通道不可用';
    }
    return error.toString();
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
