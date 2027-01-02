/// 应用级更新管理器：检查节流、应用内下载、安装授权、失败自动重试与状态持久化恢复。
///
/// 纯逻辑层（`ChangeNotifier`）：不依赖 Widget，不自动下载、不静默安装。
/// 所有副作用（网络、下载、安装、打开外链、持久化、计时）都通过注入的
/// `AppUpdateService` / `AppUpdateStore` / 时钟 / 计时器工厂完成，便于测试。
///
/// 说明：本文件的阶段枚举是 [AppUpdateManagerPhase]，与旧对话框内的
/// `AppUpdatePhase` 是两套枚举；后者由 UI 层适配。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart'
    show getApplicationSupportDirectory;

import '../../core/persistence/atomic_json_store.dart';
import 'app_update_desktop.dart'
    show DesktopApplyResult, clearApplyResult, readApplyResult;
import 'app_update_models.dart';
import 'app_update_notifier.dart';
import 'app_update_retry.dart';
import 'app_update_store.dart';
import 'app_update_transport.dart';

/// 自动检查的最小间隔（24 小时）。
const Duration appUpdateAutoCheckInterval = Duration(hours: 24);

/// 下载进度持久化的节流间隔。
const Duration appUpdateProgressPersistInterval = Duration(milliseconds: 500);

/// 更新通知（进度）的最小刷新间隔：更短时间内的小幅进度变化合并为一次通知。
const Duration appUpdateNotificationInterval = Duration(milliseconds: 500);

/// 触发刷新更新通知所需的最小进度变化（1%）。
const double appUpdateNotificationProgressStep = 0.01;

/// 桌面替换脚本报告失败时持久化的错误码。
const String appUpdateApplyFailedErrorCode = 'installApplyFailed';

/// 确定性失败（重试必然再次失败）的错误码：不再排自动重试。
///
/// 安装包与目标版本 / 哈希不一致或安装包本身无效时，重复请求安装只会得到同样的
/// 结果，必须由用户重新检查更新（重新下载）才能恢复。
const Set<String> appUpdateTerminalErrorCodes = <String>{
  appUpdateVersionMismatchCode,
  appUpdateHashMismatchCode,
  appUpdateInvalidPackageCode,
};

/// 更新流程阶段（供 UI 渲染）。
///
/// 覆盖：idle、checking、upToDate、available、downloading、verifying、
/// readyToInstall、installing、permissionRequired、installerOpened、restarting、
/// retryWaiting、failed、cancelled、openingReleasePage、releasePageOpened。
enum AppUpdateManagerPhase {
  /// 尚未检查或没有可展示的任务。
  idle,

  /// 正在检查更新（读取当前版本 + 查询发行信息）。
  checking,

  /// 已是最新版本。
  upToDate,

  /// 发现可用新版本（等待用户确认，不自动下载）。
  available,

  /// 正在下载安装包。
  downloading,

  /// 已接收全部字节，正在校验（长度 / SHA-256）。
  verifying,

  /// 下载并校验完成，可安装。
  readyToInstall,

  /// 正在请求系统安装器 / 安装调用进行中。
  installing,

  /// Android 需要用户授予「安装未知应用」权限（独立状态，不计失败）。
  permissionRequired,

  /// 系统安装器已打开（独立状态，不计失败）。
  installerOpened,

  /// 安装完成后应用重启中（预留给桌面替换安装流程）。
  restarting,

  /// 失败后等待自动重试（2s / 5s / 10s）。
  retryWaiting,

  /// 自动重试耗尽或无法重试的失败（仍可手动重试）。
  failed,

  /// 用户取消了下载或等待中的下载重试。
  cancelled,

  /// 正在打开官方发布页 / 下载页。
  openingReleasePage,

  /// 官方发布页 / 下载页已交给系统打开（独立状态，不计失败）。
  releasePageOpened,
}

/// 失败后自动 / 手动重试对应的操作类型（同时作为持久化 `operation` 字段）。
enum AppUpdateOperation {
  check,
  download,
  install,
  openDownload,
  openReleasePage;

  /// 从持久化的操作名解析；未知或缺失返回 `null`。
  static AppUpdateOperation? fromName(String? name) {
    if (name == null) return null;
    for (final operation in values) {
      if (operation.name == name) return operation;
    }
    return null;
  }
}

/// 可取消的一次性计时器句柄。
abstract interface class AppUpdateTimerHandle {
  /// 取消计时器（幂等）。
  void cancel();
}

/// 计时器工厂：创建一个 [duration] 后触发 [callback] 的一次性计时器。
typedef AppUpdateTimerFactory =
    AppUpdateTimerHandle Function(Duration duration, void Function() callback);

final class _DartAppUpdateTimer implements AppUpdateTimerHandle {
  _DartAppUpdateTimer(Duration duration, void Function() callback)
    : _timer = Timer(duration, callback);

  final Timer _timer;

  @override
  void cancel() => _timer.cancel();
}

/// 默认计时器工厂（基于 `dart:async` 的 `Timer`）。
AppUpdateTimerHandle createAppUpdateTimer(
  Duration duration,
  void Function() callback,
) => _DartAppUpdateTimer(duration, callback);

/// 受控退出回调（桌面替换安装需要退出本进程后由脚本替换文件）。
///
/// 默认实现调用 [exit] 立即退出进程；测试注入 no-op，避免终止测试进程。
typedef AppUpdateExitApp = void Function(int code);

/// 执行系统命令的注入点（默认 [Process.run]），用于打开外部链接。
typedef AppUpdateProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

void _defaultAppUpdateExit(int code) => exit(code);

/// 应用级更新管理器。
///
/// 状态读取（[ChangeNotifier]，UI 直接监听）：
/// - [phase]、[release]、[currentVersion]、[platform]；
/// - [bytesReceived]、[totalBytes]、[progress]；
/// - [retryCount]、[nextRetryAt]、[retryRemaining]、[pendingOperation]；
/// - [errorMessage]、[errorCode]、[lastCheckedAt]；
/// - [newVersionPrompt]、[lastPromptedTag]、[userDownloadAuthorized]；
/// - [settingsRequested]、[openingSettings]；
/// - [hasDownloadedRelease]、[isBusy]、[isDownloading]、[isRetryWaiting]。
///
/// 手动动作（均为幂等、忙碌时忽略）：[initialize]、[checkNow]、[maybeAutoCheck]、
/// [download]、[cancelDownload]、[retryNow]、[install]、[openInstallSettings]、
/// [openDownload]、[openReleasePage]、[dismissNewVersion]。
class AppUpdateManager extends ChangeNotifier {
  AppUpdateManager({
    required this._service,
    required this._store,
    DateTime Function()? now,
    AppUpdateTimerFactory? timerFactory,
    this._openReleasePageHandler,
    AppUpdateExitApp? exitApp,
    AppUpdateProcessRunner? processRunner,
    Future<Directory> Function()? supportDirectoryProvider,
    AppUpdateNotifier? notifier,
  }) : _now = now ?? DateTime.now,
       _timerFactory = timerFactory ?? createAppUpdateTimer,
       _exitApp = exitApp ?? _defaultAppUpdateExit,
       _processRunner = processRunner ?? Process.run,
       _supportDirectoryProvider =
           supportDirectoryProvider ?? getApplicationSupportDirectory,
       _notifier = notifier ?? AppUpdateNotifier() {
    // 原生通知上的「取消」直接转成取消下载（未在下载时为空操作）。
    _notifier.setOnCancel(_handleNotificationCancel);
  }

  final AppUpdateService _service;
  final AppUpdateStore _store;
  final DateTime Function() _now;
  final AppUpdateTimerFactory _timerFactory;
  final Future<void> Function(Uri uri)? _openReleasePageHandler;
  final AppUpdateExitApp _exitApp;
  final AppUpdateProcessRunner _processRunner;
  final Future<Directory> Function() _supportDirectoryProvider;
  final AppUpdateNotifier _notifier;

  AppUpdateManagerPhase _phase = AppUpdateManagerPhase.idle;
  AppRelease? _release;
  AppVersion? _currentVersion;
  int _bytesReceived = 0;
  int _totalBytes = 0;
  AppUpdateRetryState _retryState = AppUpdateRetry.initialState;
  AppUpdateOperation? _operation;
  String? _errorMessage;
  String? _errorCode;
  String? _lastPromptedTag;
  DateTime? _lastCheckedAt;
  bool _newVersionPrompt = false;
  bool _userDownloadAuthorized = false;
  bool _settingsRequested = false;
  bool _openingSettings = false;
  bool _initialized = false;
  bool _disposed = false;
  bool _storeWritable = true;
  int _runId = 0;
  AppUpdateTimerHandle? _retryTimer;
  DateTime? _lastProgressPersistAt;
  DateTime? _lastNotificationAt;
  double? _lastNotifiedProgress;
  Future<void>? _initializeFuture;
  Future<void> _persistQueue = Future<void>.value();

  // ---------------------------------------------------------------------------
  // 状态读取
  // ---------------------------------------------------------------------------

  /// 更新服务对应的平台。
  AppUpdatePlatform get platform => _service.platform;

  /// 当前阶段。
  AppUpdateManagerPhase get phase => _phase;

  /// 可用的新版本；没有新版本或尚未检查完成时为 `null`。
  AppRelease? get release => _release;

  /// 当前已安装版本（读取完成前为 `null`）。
  AppVersion? get currentVersion => _currentVersion;

  /// 已接收字节数。
  int get bytesReceived => _bytesReceived;

  /// 总字节数（未知时为 0）。
  int get totalBytes => _totalBytes;

  /// 下载进度（0..1；总字节数未知时为 0）。
  double get progress {
    if (_totalBytes <= 0) return 0;
    final value = _bytesReceived / _totalBytes;
    if (value.isNaN) return 0;
    return value.clamp(0.0, 1.0).toDouble();
  }

  /// 已消耗的自动重试次数（0..3）。
  int get retryCount => _retryState.retryCount;

  /// 下一次自动重试时间（UTC）；无等待时为 `null`。
  DateTime? get nextRetryAt => _retryState.nextRetryAt;

  /// 距下次自动重试的剩余等待时间；无等待返回 `null`，已到期返回 [Duration.zero]。
  Duration? get retryRemaining => AppUpdateRetry.remaining(_now(), _retryState);

  /// 自动重试最大次数（3）。
  int get maxRetries => AppUpdateRetry.maxRetries;

  /// 最近一次失败的操作（用于手动重试 [retryNow]）；无失败时为 `null`。
  AppUpdateOperation? get pendingOperation => _operation;

  /// 面向用户的中文错误说明（不含原始异常或技术细节）。
  String? get errorMessage => _errorMessage;

  /// 最近一次失败的错误码（持久化字段，不含路径或密钥）。
  String? get errorCode => _errorCode;

  /// 最近一次检查更新的时间（UTC）。
  DateTime? get lastCheckedAt => _lastCheckedAt;

  /// 是否有待主动提示的新版本（同一 tag 只提示一次；手动检查总会提示）。
  bool get newVersionPrompt => _newVersionPrompt;

  /// 最近一次已主动提示过的新版本 tag。
  String? get lastPromptedTag => _lastPromptedTag;

  /// 用户是否已明确授权下载（未授权不得自动下载）。
  bool get userDownloadAuthorized => _userDownloadAuthorized;

  /// 是否已请求过打开系统授权设置页。
  bool get settingsRequested => _settingsRequested;

  /// 是否正在打开系统授权设置页。
  bool get openingSettings => _openingSettings;

  /// 是否已完成初始化（持久化状态恢复完成）。
  bool get initialized => _initialized;

  /// 是否已有下载完成、可进入安装流程的版本。
  bool get hasDownloadedRelease =>
      _phase == AppUpdateManagerPhase.readyToInstall ||
      _phase == AppUpdateManagerPhase.installing ||
      _phase == AppUpdateManagerPhase.permissionRequired ||
      _phase == AppUpdateManagerPhase.installerOpened ||
      _phase == AppUpdateManagerPhase.restarting ||
      (_phase == AppUpdateManagerPhase.retryWaiting &&
          _operation == AppUpdateOperation.install);

  /// 是否有进行中的任务（检查 / 下载 / 校验 / 安装 / 打开外链）。
  bool get isBusy =>
      _phase == AppUpdateManagerPhase.checking ||
      _phase == AppUpdateManagerPhase.downloading ||
      _phase == AppUpdateManagerPhase.verifying ||
      _phase == AppUpdateManagerPhase.installing ||
      _phase == AppUpdateManagerPhase.restarting ||
      _phase == AppUpdateManagerPhase.openingReleasePage;

  /// 是否正在下载或校验。
  bool get isDownloading =>
      _phase == AppUpdateManagerPhase.downloading ||
      _phase == AppUpdateManagerPhase.verifying;

  /// 是否正处于自动重试等待窗口。
  bool get isRetryWaiting => _phase == AppUpdateManagerPhase.retryWaiting;

  // ---------------------------------------------------------------------------
  // 生命周期
  // ---------------------------------------------------------------------------

  /// 恢复持久化状态：未完成下载、等待重试（按 `nextRetryAt` 计算剩余等待）、
  /// 待确认安装或外链结果。
  ///
  /// - 有持久化状态时先读取当前已安装版本（[currentVersion] 不再为空）；
  /// - 持久化的候选不高于当前已安装版本（如用户已手动升级）时丢弃候选、操作、
  ///   重试与下载授权状态并回到 [AppUpdateManagerPhase.idle]，由下一次检查重新
  ///   确定是否有更新（残留候选不会再挡住检查）；
  /// - 未到期：继续等待（安排计时器）；
  /// - 已到期：立即续试一次且不重置 `retryCount`（失败时再消耗下一次预算）；
  /// - 未完成下载（downloading / verifying）中断后：发行信息有效、用户已授权
  ///   下载且重试预算未耗尽时自动续传（不重置 `retryCount`；`nextRetryAt` 未到期
  ///   按等待处理）；未授权回到 [AppUpdateManagerPhase.available]，预算耗尽或
  ///   发行信息无效时进入静态阶段（`failed` / `available` / `idle`）；
  /// - `installing` 中断回到 [AppUpdateManagerPhase.readyToInstall]；
  /// - 桌面平台仅在持久化阶段为 `restarting` / `installing`（替换流程中）时
  ///   回读 `apply_result.json`：成功清除更新状态并删除结果文件；失败进入
  ///   [AppUpdateManagerPhase.failed]（可手动重试）；其它阶段忽略并清理旧结果；
  /// - 仅 `retryWaiting` 阶段才按 `nextRetryAt` 自动续试；进行中阶段残留的
  ///   旧等待时间会被清除（保留 `retryCount`），避免重启绕过重试预算；
  /// - `retryWaiting` 缺少可用的发行信息（续试必然无法执行）时清理残留操作并
  ///   进入 [AppUpdateManagerPhase.failed]，不留下没有计时器的等待状态；
  /// - 未知 schema 的持久化文件不覆盖、不破坏（本次会话不再写入）。
  Future<void> initialize() {
    if (_initialized) return Future<void>.value();
    return _initializeFuture ??= _doInitialize();
  }

  Future<void> _doInitialize() async {
    AppUpdateLoadResult result;
    try {
      result = await _store.load();
    } catch (_) {
      result = const AppUpdateLoadResult.empty();
    }
    if (result.isUnsupportedSchema) {
      _storeWritable = false;
    }
    final hadState = result.state != null;
    var state = result.state;
    AppUpdateOperation? immediateRetry;
    Duration? pendingWait;
    AppUpdateManagerPhase? persistedPhase;
    if (state != null) {
      // 恢复前先读取当前已安装版本：用于填充 `currentVersion`（UI 不再显示「—」），
      // 并判断持久化的候选是否已被当前已安装版本追平或超越。
      _currentVersion = await _readCurrentVersionValue();
      final current = _currentVersion;
      final candidate = _releaseFromPersisted(state);
      if (candidate != null &&
          current != null &&
          !_isReleaseNewerThanInstalled(candidate, current)) {
        // 残留候选（例如用户已手动升级到 1.0.21+22，而持久化仍是 1.0.18+19）：
        // 该候选既无法安装也不该继续作为「新版本」展示，丢弃它以及跟随其上的
        // 操作 / 重试 / 授权状态，回到 idle，由下一次检查重新确定是否有更新。
        _discardStaleUpdateState();
        state = null;
      }
    }
    if (state != null) {
      _lastPromptedTag = state.lastPromptedTag;
      _lastCheckedAt = state.lastCheckedAt;
      _release = _releaseFromPersisted(state);
      _totalBytes = _release?.sizeBytes ?? (state.assetSize ?? 0);
      _bytesReceived = 0;
      _retryState = state.retryState;
      _userDownloadAuthorized = state.userDownloadAuthorized;
      _operation = AppUpdateOperation.fromName(state.operation);
      _errorCode = state.errorCode;
      if (state.errorCode != null) {
        _errorMessage = state.errorCode == appUpdateApplyFailedErrorCode
            ? '上次更新替换失败，请重新下载或重试安装'
            : _defaultErrorMessage(_operation);
      }
      persistedPhase = _parsePhase(state.phase);
      final persistedOperation = _operation;
      final canResume =
          persistedOperation != null &&
          (!_operationNeedsRelease(persistedOperation) || _release != null);
      final interruptedDownload =
          persistedPhase == AppUpdateManagerPhase.downloading ||
          persistedPhase == AppUpdateManagerPhase.verifying;
      if (persistedPhase == AppUpdateManagerPhase.retryWaiting &&
          persistedOperation != null &&
          !canResume) {
        // 等待重试但缺少可用的发行信息：续试必然无法执行，清理等待与残留操作，
        // 进入 failed（不留下没有计时器的 retryWaiting）。
        _retryState = AppUpdateRetry.onCancel(_retryState);
        _restoreStaticPhase(AppUpdateManagerPhase.failed);
        _operation = null;
      } else if (persistedPhase == AppUpdateManagerPhase.retryWaiting &&
          state.nextRetryAt != null &&
          persistedOperation != null) {
        final decision = AppUpdateRetry.resume(_now(), _retryState);
        if (decision.action == AppUpdateRetryAction.retryNow) {
          immediateRetry = persistedOperation;
          _phase = AppUpdateManagerPhase.retryWaiting;
        } else if (decision.action == AppUpdateRetryAction.wait) {
          _phase = AppUpdateManagerPhase.retryWaiting;
          pendingWait = decision.wait;
        } else {
          _retryState = AppUpdateRetry.onCancel(_retryState);
          _restoreStaticPhase(persistedPhase);
        }
      } else if (interruptedDownload && canResume) {
        // 重启后恢复未完成的下载：发行信息有效、用户已授权且重试预算未耗尽时
        // 自动续传（不重置 retryCount；nextRetryAt 未到期按等待处理）。
        _operation = AppUpdateOperation.download;
        if (!_retryState.hasBudget) {
          // 自动重试预算已耗尽：停在 failed，等待手动重试，不自动续传。
          // 进行中阶段残留的 nextRetryAt（旧版本落盘）一并清除。
          _retryState = AppUpdateRetry.onCancel(_retryState);
          _restoreStaticPhase(AppUpdateManagerPhase.failed);
        } else if (!state.userDownloadAuthorized) {
          // 用户未授权下载：回到待下载静态阶段，由用户重新发起。
          _retryState = AppUpdateRetry.onCancel(_retryState);
          _restoreStaticPhase(persistedPhase);
        } else {
          final nextRetryAt = state.nextRetryAt;
          if (nextRetryAt != null && _now().isBefore(nextRetryAt)) {
            _phase = AppUpdateManagerPhase.retryWaiting;
            pendingWait = nextRetryAt.difference(_now());
          } else {
            immediateRetry = AppUpdateOperation.download;
            _phase = AppUpdateManagerPhase.retryWaiting;
          }
        }
      } else {
        // 等待重试但缺少可恢复的操作，或进行中阶段残留旧等待时间（旧版本落盘）：
        // 清除等待但保留已消耗的 retryCount，回到静态阶段，不自动续试。
        if (state.nextRetryAt != null) {
          _retryState = AppUpdateRetry.onCancel(_retryState);
        }
        _restoreStaticPhase(persistedPhase);
      }
    }
    final applyResultHandled = await _restoreDesktopApplyResult(
      persistedPhase: persistedPhase,
    );
    if (applyResultHandled) {
      immediateRetry = null;
      pendingWait = null;
    }
    _initialized = true;
    if (hadState || applyResultHandled) {
      _persistNow();
    }
    if (pendingWait != null) {
      _scheduleRetryTimer(pendingWait);
    }
    _notify();
    if (immediateRetry != null) {
      unawaited(_runOperation(immediateRetry, resetBudget: false));
    }
  }

  /// 读取桌面替换脚本写入的 `apply_result.json`，把上次替换结果反映到状态。
  ///
  /// 仅当持久化阶段处于桌面替换流程中（`restarting` / `installing`）时才回读；
  /// 返回 `true` 表示读到了结果并已覆盖内存状态（结果文件随后被清理）；
  /// 非桌面平台、非替换流程阶段、目录不可用、文件不存在或损坏时返回 `false`
  /// （非替换流程阶段会清理遗留的旧结果文件，避免覆盖当前阶段）。
  Future<bool> _restoreDesktopApplyResult({
    required AppUpdateManagerPhase? persistedPhase,
  }) async {
    if (_service.platform.installMethod !=
        AppUpdateInstallMethod.desktopReplace) {
      return false;
    }
    final Directory supportDir;
    try {
      supportDir = await _supportDirectoryProvider();
    } catch (_) {
      return false;
    }
    final inDesktopApplyFlow =
        persistedPhase == AppUpdateManagerPhase.restarting ||
        persistedPhase == AppUpdateManagerPhase.installing;
    if (!inDesktopApplyFlow) {
      // 非桌面替换流程中的遗留结果文件：忽略并清理，不覆盖当前阶段。
      try {
        await clearApplyResult(supportDir);
      } catch (_) {
        // 清理失败不影响当前状态恢复。
      }
      return false;
    }
    DesktopApplyResult? result;
    try {
      result = await readApplyResult(supportDir);
    } catch (_) {
      result = null;
    }
    if (result == null) return false;
    if (result.isSuccess) {
      // 替换成功：本次启动的是新版本，清除上一次更新任务的状态。
      _release = null;
      _bytesReceived = 0;
      _totalBytes = 0;
      _operation = null;
      _retryState = AppUpdateRetry.initialState;
      _errorMessage = null;
      _errorCode = null;
      _newVersionPrompt = false;
      _userDownloadAuthorized = false;
      _phase = AppUpdateManagerPhase.idle;
    } else {
      // 替换失败：展示脚本给出的中文原因并保留手动重试入口（不自动重试）。
      _phase = AppUpdateManagerPhase.failed;
      _operation = AppUpdateOperation.install;
      _errorMessage = _sanitizeApplyError(result.error);
      _errorCode = appUpdateApplyFailedErrorCode;
      _retryState = AppUpdateRetry.initialState;
      _newVersionPrompt = false;
    }
    try {
      await clearApplyResult(supportDir);
    } catch (_) {
      // 清理失败不影响状态恢复；下次启动会重复读取同一结果（幂等）。
    }
    return true;
  }

  String _sanitizeApplyError(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isNotEmpty && RegExp(r'[\u4e00-\u9fff]').hasMatch(cleaned)) {
      return cleaned.length > 100 ? '${cleaned.substring(0, 100)}…' : cleaned;
    }
    return _defaultErrorMessage(AppUpdateOperation.install);
  }

  AppUpdateManagerPhase? _parsePhase(String? name) {
    if (name == null) return null;
    for (final phase in AppUpdateManagerPhase.values) {
      if (phase.name == name) return phase;
    }
    return null;
  }

  AppRelease? _releaseFromPersisted(AppUpdatePersistedState state) {
    final version = state.version;
    final tag = state.tag;
    final size = state.assetSize;
    final sha = state.assetSha256;
    final assetName = state.assetName ?? _service.platform.assetName;
    if (version == null ||
        tag == null ||
        size == null ||
        size <= 0 ||
        sha == null ||
        assetName == null) {
      return null;
    }
    if (!isValidAppReleaseTag(tag)) return null;
    final notes = AppReleaseNotes(
      highlights: state.highlights,
      updates: state.updates,
      fixes: state.fixes,
    );
    try {
      return AppRelease(
        version: AppVersion(version, state.build),
        tag: tag,
        url: Uri.parse(appUpdateAssetUrl(tag, assetName)),
        sizeBytes: size,
        sha256: sha,
        notes: notes.isEmpty ? null : notes,
      );
    } catch (_) {
      return null;
    }
  }

  /// 读取当前已安装版本；读取失败返回 `null`（不打断状态恢复）。
  Future<AppVersion?> _readCurrentVersionValue() async {
    try {
      return await _service.currentVersion();
    } catch (_) {
      return null;
    }
  }

  /// 持久化的候选是否比当前已安装版本更新（可安装）。
  ///
  /// 版本信息无效或无法比较（如 Android 构建号未递增）视为「不更新」：这类候选
  /// 无法安装，不应继续占据「新版本」位置。
  bool _isReleaseNewerThanInstalled(AppRelease candidate, AppVersion current) {
    try {
      return isAppUpdateNewer(
        platform: _service.platform,
        candidate: candidate.version,
        current: current,
      );
    } on AppUpdateException {
      return false;
    }
  }

  /// 丢弃残留的更新任务状态（持久化的候选不高于当前已安装版本）。
  ///
  /// 清空候选发行信息、下载进度、待重做操作、重试预算与下载授权，回到
  /// [AppUpdateManagerPhase.idle]，等待下一次检查重新确定是否有更新。已下载的
  /// 安装包不在此删除：下载器按资产身份与固定路径写入，下一次下载会覆盖它。
  void _discardStaleUpdateState() {
    _release = null;
    _bytesReceived = 0;
    _totalBytes = 0;
    _operation = null;
    _retryState = AppUpdateRetry.initialState;
    _errorMessage = null;
    _errorCode = null;
    _newVersionPrompt = false;
    _userDownloadAuthorized = false;
    _phase = AppUpdateManagerPhase.idle;
    _dismissUpdateNotification();
  }

  void _restoreStaticPhase(AppUpdateManagerPhase? persisted) {
    _newVersionPrompt = false;
    final hasRelease = _release != null;
    switch (persisted) {
      case AppUpdateManagerPhase.available:
        _phase = hasRelease
            ? AppUpdateManagerPhase.available
            : AppUpdateManagerPhase.idle;
        if (hasRelease) {
          _newVersionPrompt = _release!.tag != _lastPromptedTag;
        }
      case AppUpdateManagerPhase.upToDate:
        _phase = AppUpdateManagerPhase.upToDate;
      case AppUpdateManagerPhase.readyToInstall:
        _phase = hasRelease
            ? AppUpdateManagerPhase.readyToInstall
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.permissionRequired:
        _phase = hasRelease
            ? AppUpdateManagerPhase.permissionRequired
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.installerOpened:
        _phase = hasRelease
            ? AppUpdateManagerPhase.installerOpened
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.releasePageOpened:
        _phase = hasRelease
            ? AppUpdateManagerPhase.releasePageOpened
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.failed:
        _phase = AppUpdateManagerPhase.failed;
        _errorMessage = _defaultErrorMessage(_operation);
      case AppUpdateManagerPhase.cancelled:
        _phase = hasRelease
            ? AppUpdateManagerPhase.cancelled
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.downloading:
      case AppUpdateManagerPhase.verifying:
        // 未被自动续传的下载中断（未授权 / 发行信息无效）：回到待下载状态，
        // 由用户重新发起。
        _phase = hasRelease
            ? AppUpdateManagerPhase.available
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.openingReleasePage:
        // 外链请求被中断：回到待下载状态，由用户重新发起。
        _phase = hasRelease
            ? AppUpdateManagerPhase.available
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.installing:
        // 安装器启动过程被中断：回到「已下载可安装」，由用户重新确认。
        _phase = hasRelease
            ? AppUpdateManagerPhase.readyToInstall
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.restarting:
        _phase = hasRelease
            ? AppUpdateManagerPhase.readyToInstall
            : AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.checking:
        _phase = AppUpdateManagerPhase.idle;
      case AppUpdateManagerPhase.retryWaiting:
        // 等待重试但缺少 nextRetryAt（异常数据）：保留手动重试入口。
        _phase = _operation != null
            ? AppUpdateManagerPhase.failed
            : AppUpdateManagerPhase.idle;
        if (_phase == AppUpdateManagerPhase.failed) {
          _errorMessage = _defaultErrorMessage(_operation);
        }
      case AppUpdateManagerPhase.idle:
      case null:
        _phase = AppUpdateManagerPhase.idle;
    }
    if (_phase == AppUpdateManagerPhase.readyToInstall ||
        _phase == AppUpdateManagerPhase.permissionRequired ||
        _phase == AppUpdateManagerPhase.installerOpened ||
        _phase == AppUpdateManagerPhase.restarting) {
      _bytesReceived = _totalBytes;
    }
    if (_phase != AppUpdateManagerPhase.failed) {
      _operation = null;
    }
  }

  @override
  void dispose() {
    // 注意：dispose 绝不取消正在进行的下载（下载由服务层继续，迟到结果被忽略）。
    _disposed = true;
    _runId++;
    _clearRetryTimer();
    _dismissUpdateNotification();
    _notifier.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 手动动作
  // ---------------------------------------------------------------------------

  /// 立即检查更新（用户点击入口时 `manual: true`）。
  ///
  /// 不受 24 小时自动检查节流限制；重置重试预算并立即执行。
  /// `manual: true` 时发现同一版本也会重新提示（用户主动请求）。
  ///
  /// 已有下载完成、可进入安装流程（含 `readyToInstall` / `permissionRequired` /
  /// `installerOpened` / `restarting` 及等待中的安装重试）时忽略，不覆盖安装
  /// 上下文（守卫不依赖 UI 对话框）。
  Future<void> checkNow({bool manual = false}) async {
    if (_disposed) return;
    if (!_initialized) {
      await initialize();
    }
    if (_disposed || isBusy) return;
    if (hasDownloadedRelease) return;
    await _runOperation(
      AppUpdateOperation.check,
      resetBudget: true,
      forcePrompt: manual,
    );
  }

  /// 自动检查入口（首帧 / 前台恢复 / 24h 周期由 [AppUpdateScheduler] 调用）。
  ///
  /// - 有进行中任务（检查 / 下载 / 安装 / 打开外链）时跳过；
  /// - 等待中的自动重试到期则立即续试一次（不重置 `retryCount`）；未到期不检查；
  /// - 24 小时内已检查过则跳过；
  /// - 发现新版本只进入 [AppUpdateManagerPhase.available] 提示，不自动下载；
  /// - 同一 tag 只主动提示一次（`lastPromptedTag`）。
  Future<void> maybeAutoCheck() async {
    if (_disposed) return;
    if (!_initialized) {
      await initialize();
    }
    if (_disposed || isBusy) return;

    final pending = _operation;
    if (_retryState.nextRetryAt != null) {
      if (pending == null) {
        _retryState = AppUpdateRetry.onCancel(_retryState);
      } else {
        final decision = AppUpdateRetry.resume(_now(), _retryState);
        switch (decision.action) {
          case AppUpdateRetryAction.retryNow:
            await _runOperation(pending, resetBudget: false);
            return;
          case AppUpdateRetryAction.wait:
            _scheduleRetryTimer(decision.wait!);
            return;
          case AppUpdateRetryAction.none:
          case AppUpdateRetryAction.exhausted:
            break;
        }
      }
    }
    if (_phase == AppUpdateManagerPhase.retryWaiting) return;
    if (hasDownloadedRelease) return;

    final last = _lastCheckedAt;
    final now = _now();
    if (last != null && now.isBefore(last.add(appUpdateAutoCheckInterval))) {
      return;
    }
    await _runOperation(AppUpdateOperation.check, resetBudget: true);
  }

  /// 用户点击「下载更新」：下载当前 [release] 并校验。
  ///
  /// 没有可用版本时先检查一次；不会自动下载。
  Future<void> download() async {
    if (_disposed) return;
    if (!_initialized) {
      await initialize();
    }
    if (_disposed || isBusy) return;
    if (hasDownloadedRelease) return;
    if (_release == null) {
      await checkNow(manual: true);
      if (_disposed || _release == null || isBusy) return;
      if (hasDownloadedRelease) return;
    }
    await _runOperation(AppUpdateOperation.download, resetBudget: true);
  }

  /// 用户取消下载（或取消等待中的下载重试）：撤掉计时器，进入 `cancelled`。
  ///
  /// 取消只清除等待时间、保留已消耗的 `retryCount`；不恢复重试预算。
  Future<void> cancelDownload() async {
    if (_disposed) return;
    final downloading =
        _phase == AppUpdateManagerPhase.downloading ||
        _phase == AppUpdateManagerPhase.verifying;
    final retryDownload =
        _phase == AppUpdateManagerPhase.retryWaiting &&
        _operation == AppUpdateOperation.download;
    if (!downloading && !retryDownload) return;
    _runId++;
    _clearRetryTimer();
    if (downloading) {
      try {
        _service.cancelDownload();
      } catch (_) {
        // 取消底层下载失败也回到 cancelled；旧结果因 runId 变化被丢弃。
      }
    }
    _retryState = AppUpdateRetry.onCancel(_retryState);
    _operation = null;
    _errorMessage = null;
    _errorCode = null;
    _bytesReceived = 0;
    _totalBytes = _release?.sizeBytes ?? 0;
    _userDownloadAuthorized = false;
    _phase = AppUpdateManagerPhase.cancelled;
    _dismissUpdateNotification();
    _persistNow();
    _notify();
  }

  /// 手动重试（自动重试耗尽后）：重置重试预算并立即执行上一次失败的操作。
  Future<void> retryNow() async {
    if (_disposed) return;
    if (!_initialized) {
      await initialize();
    }
    if (_disposed || isBusy) return;
    if (_phase != AppUpdateManagerPhase.failed &&
        _phase != AppUpdateManagerPhase.retryWaiting) {
      return;
    }
    final operation = _operation;
    if (operation == null ||
        (_operationNeedsRelease(operation) && _release == null)) {
      // 缺少可重放的操作或发行信息（如持久化数据不完整）：原操作无法执行，
      // 改为重新检查更新，避免「重试」按钮空转。
      await checkNow(manual: true);
      return;
    }
    await _runOperation(operation, resetBudget: true);
  }

  /// 请求系统安装已下载并校验的更新包。
  ///
  /// 仅在已下载完成（`readyToInstall` / `permissionRequired` / `installerOpened`
  /// 或等待中的安装重试）时生效，不自动下载。
  Future<void> install() async {
    if (_disposed) return;
    if (!_initialized) {
      await initialize();
    }
    if (_disposed || isBusy) return;
    if (_release == null) return;
    if (!hasDownloadedRelease) return;
    await _runOperation(AppUpdateOperation.install, resetBudget: true);
  }

  /// 打开「安装未知应用」权限设置（Android）。
  ///
  /// 只由用户点击触发；调用失败不计入自动重试，停留在 `permissionRequired`
  /// 并展示 [errorMessage]，用户可再次点击。
  Future<void> openInstallSettings() async {
    if (_disposed || _openingSettings) return;
    if (_phase != AppUpdateManagerPhase.permissionRequired) return;
    _openingSettings = true;
    _errorMessage = null;
    _notify();
    String? failure;
    try {
      await _service.openInstallSettings();
    } catch (error) {
      failure = _messageFor(
        error,
        '无法打开系统设置，请手动前往系统设置，为阅读开启「安装未知应用」权限。',
      );
    }
    _openingSettings = false;
    if (_disposed) return;
    _settingsRequested = true;
    if (failure != null) {
      _errorMessage = failure;
    }
    _notify();
  }

  /// Windows：交给系统打开官方下载页（ZIP），由用户手动下载安装。
  Future<void> openDownload() async {
    if (_disposed) return;
    if (!_initialized) {
      await initialize();
    }
    if (_disposed || isBusy) return;
    if (_release == null) return;
    if (hasDownloadedRelease) return;
    await _runOperation(AppUpdateOperation.openDownload, resetBudget: true);
  }

  /// 打开官方 GitHub release 发布页（externalReleasePage 平台 / 通用外链入口）。
  ///
  /// 优先使用构造注入的 `openReleasePageHandler`；未注入时按当前桌面/Android
  /// 平台命令打开默认浏览器。
  Future<void> openReleasePage() async {
    if (_disposed) return;
    if (!_initialized) {
      await initialize();
    }
    if (_disposed || isBusy) return;
    if (_release == null) return;
    if (hasDownloadedRelease) return;
    await _runOperation(AppUpdateOperation.openReleasePage, resetBudget: true);
  }

  /// 关闭新版提示：记录 `lastPromptedTag`，清空 [newVersionPrompt]。
  Future<void> dismissNewVersion() async {
    if (_disposed) return;
    final rel = _release;
    if (rel != null) {
      _lastPromptedTag = rel.tag;
    }
    _newVersionPrompt = false;
    _persistNow();
    _notify();
  }

  // ---------------------------------------------------------------------------
  // 内部：操作执行与重试
  // ---------------------------------------------------------------------------

  bool _isCurrentRun(int run) => !_disposed && run == _runId;

  /// 该操作是否需要可用的发行信息（`check` 不需要）。
  bool _operationNeedsRelease(AppUpdateOperation operation) =>
      operation != AppUpdateOperation.check;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _runOperation(
    AppUpdateOperation operation, {
    required bool resetBudget,
    bool forcePrompt = false,
  }) async {
    if (_disposed) return;
    // 桌面替换已进入重启阶段：不再启动任何新操作，避免跳过受控退出流程。
    if (_phase == AppUpdateManagerPhase.restarting) return;
    if (_operationNeedsRelease(operation) && _release == null) return;
    final run = ++_runId;
    _clearRetryTimer();
    if (resetBudget) {
      _retryState = AppUpdateRetry.reset();
    } else if (_retryState.nextRetryAt != null) {
      // 开始一次新尝试：清除已到期的等待时间，保留已消耗的 retryCount。
      // 这样尝试进行中落盘的快照不含 nextRetryAt，重启后不会再次立即续试。
      _retryState = AppUpdateRetry.onCancel(_retryState);
    }
    _operation = operation;
    _errorMessage = null;
    _errorCode = null;
    switch (operation) {
      case AppUpdateOperation.check:
        _phase = AppUpdateManagerPhase.checking;
        _lastCheckedAt = _now();
      case AppUpdateOperation.download:
        _phase = AppUpdateManagerPhase.downloading;
        _bytesReceived = 0;
        _totalBytes = _release?.sizeBytes ?? 0;
        _lastProgressPersistAt = null;
        _lastNotificationAt = null;
        _lastNotifiedProgress = null;
        _userDownloadAuthorized = true;
      case AppUpdateOperation.install:
        _phase = AppUpdateManagerPhase.installing;
        _dismissUpdateNotification();
      case AppUpdateOperation.openDownload:
      case AppUpdateOperation.openReleasePage:
        _phase = AppUpdateManagerPhase.openingReleasePage;
    }
    _persistNow();
    _notify();
    try {
      switch (operation) {
        case AppUpdateOperation.check:
          await _performCheck(run, forcePrompt: forcePrompt);
        case AppUpdateOperation.download:
          await _performDownload(run, _release!);
        case AppUpdateOperation.install:
          await _performInstall(run, _release!);
        case AppUpdateOperation.openDownload:
          await _performOpenDownload(run, _release!);
        case AppUpdateOperation.openReleasePage:
          await _performOpenReleasePage(run, _release!);
      }
    } catch (error) {
      if (!_isCurrentRun(run)) return;
      _handleFailure(operation, error);
    }
  }

  Future<void> _performCheck(int run, {required bool forcePrompt}) async {
    final current = await _service.currentVersion();
    if (!_isCurrentRun(run)) return;
    _currentVersion = current;
    _notify();
    final found = await _service.check(current);
    if (!_isCurrentRun(run)) return;
    _handleSuccess();
    if (found == null) {
      _release = null;
      _bytesReceived = 0;
      _totalBytes = 0;
      _newVersionPrompt = false;
      _userDownloadAuthorized = false;
      _phase = AppUpdateManagerPhase.upToDate;
    } else {
      _release = found;
      _bytesReceived = 0;
      _totalBytes = found.sizeBytes;
      _userDownloadAuthorized = false;
      final alreadyPrompted = _lastPromptedTag == found.tag;
      _newVersionPrompt = forcePrompt || !alreadyPrompted;
      if (_newVersionPrompt) {
        _lastPromptedTag = found.tag;
      }
      _phase = AppUpdateManagerPhase.available;
    }
    _persistNow();
    _notify();
  }

  Future<void> _performDownload(int run, AppRelease target) async {
    _notifyUpdateProgress(force: true);
    await _service.download(
      target,
      onProgress: (received, total) {
        if (!_isCurrentRun(run)) return;
        if (_phase != AppUpdateManagerPhase.downloading &&
            _phase != AppUpdateManagerPhase.verifying) {
          return;
        }
        final wasVerifying = _phase == AppUpdateManagerPhase.verifying;
        final resolvedTotal = total > 0 ? total : target.sizeBytes;
        final clampedReceived = received < 0 ? 0 : received;
        _bytesReceived = clampedReceived;
        _totalBytes = resolvedTotal > 0 ? resolvedTotal : 0;
        if (_totalBytes > 0 && _bytesReceived >= _totalBytes) {
          _phase = AppUpdateManagerPhase.verifying;
        }
        final verifying = _phase == AppUpdateManagerPhase.verifying;
        _maybePersistProgress();
        _notifyUpdateProgress(
          indeterminate: verifying,
          force: verifying && !wasVerifying,
        );
        _notify();
      },
    );
    if (!_isCurrentRun(run)) return;
    final verifiedTotal = target.sizeBytes;
    _totalBytes = verifiedTotal;
    _bytesReceived = verifiedTotal;
    _handleSuccess();
    _phase = AppUpdateManagerPhase.readyToInstall;
    _notifyUpdateComplete(target);
    _persistNow();
    _notify();
  }

  Future<void> _performInstall(int run, AppRelease target) async {
    final status = await _service.install(target);
    if (!_isCurrentRun(run)) return;
    _handleSuccess();
    _settingsRequested = false;
    switch (status) {
      case AppInstallStatus.permissionRequired:
        _phase = AppUpdateManagerPhase.permissionRequired;
        _persistNow();
        _notify();
      case AppInstallStatus.installerOpened:
        if (_service.platform.installMethod ==
            AppUpdateInstallMethod.desktopReplace) {
          // 桌面替换：脚本已分离启动并等待本进程退出；先持久化 restarting，
          // 待写入落盘后受控退出，由脚本完成文件替换并写 apply_result。
          _phase = AppUpdateManagerPhase.restarting;
          _persistNow();
          _notify();
          await flushPersistence();
          if (!_isCurrentRun(run) || _disposed) return;
          _exitApp(0);
          return;
        }
        _phase = AppUpdateManagerPhase.installerOpened;
        _persistNow();
        _notify();
    }
  }

  Future<void> _performOpenDownload(int run, AppRelease target) async {
    await _service.openDownload(target);
    if (!_isCurrentRun(run)) return;
    _handleSuccess();
    _phase = AppUpdateManagerPhase.releasePageOpened;
    _persistNow();
    _notify();
  }

  Future<void> _performOpenReleasePage(int run, AppRelease target) async {
    final handler = _openReleasePageHandler;
    final uri = appUpdateReleasePageUri(target.tag);
    if (handler != null) {
      await handler(uri);
    } else {
      await _openUriWithSystem(uri);
    }
    if (!_isCurrentRun(run)) return;
    _handleSuccess();
    _phase = AppUpdateManagerPhase.releasePageOpened;
    _persistNow();
    _notify();
  }

  /// 默认外部打开实现：按桌面 / Android 平台命令调用系统默认浏览器。
  Future<void> _openUriWithSystem(Uri uri) async {
    final String executable;
    final List<String> arguments;
    if (Platform.isWindows) {
      executable = 'cmd';
      arguments = <String>['/c', 'start', '', uri.toString()];
    } else if (Platform.isMacOS) {
      executable = 'open';
      arguments = <String>[uri.toString()];
    } else if (Platform.isLinux) {
      executable = 'xdg-open';
      arguments = <String>[uri.toString()];
    } else if (Platform.isAndroid) {
      executable = 'am';
      arguments = <String>[
        'start',
        '-a',
        'android.intent.action.VIEW',
        '-d',
        uri.toString(),
      ];
    } else {
      throw const AppUpdateException('当前平台不支持打开发布页面');
    }
    final ProcessResult result;
    try {
      result = await _processRunner(executable, arguments);
    } catch (_) {
      throw const AppUpdateException('无法打开发布页面，请稍后重试');
    }
    if (result.exitCode != 0) {
      // 非 0 退出码（含非 Android 分支）同样视为失败，进入自动重试。
      throw const AppUpdateException('无法打开发布页面，请稍后重试');
    }
  }

  void _handleSuccess() {
    _clearRetryTimer();
    _retryState = AppUpdateRetry.onSuccess(_retryState);
    _operation = null;
  }

  void _handleFailure(AppUpdateOperation operation, Object error) {
    _errorMessage = _messageFor(error, _defaultErrorMessage(operation));
    _errorCode = _errorCodeFor(operation, error);
    _operation = operation;
    if (_isTerminalFailure(error)) {
      // 确定性失败（版本不一致 / 哈希不符 / 安装包无效）：重试只会得到同样的
      // 结果，不再排自动重试。清空重试状态与残留的候选版本（已下载安装包随之
      // 失效），保留错误文案与操作：用户点「重试」时因缺少候选版本会自动重新
      // 检查更新，从而拿到与当前版本匹配的新发行版重新下载。
      _clearRetryTimer();
      _retryState = AppUpdateRetry.reset();
      _release = null;
      _bytesReceived = 0;
      _totalBytes = 0;
      _userDownloadAuthorized = false;
      _phase = AppUpdateManagerPhase.failed;
      _notifyUpdateFailure(operation);
      _persistNow();
      _notify();
      return;
    }
    final decision = AppUpdateRetry.onFailure(_now(), _retryState);
    _retryState = decision.state;
    switch (decision.action) {
      case AppUpdateRetryAction.wait:
        _phase = AppUpdateManagerPhase.retryWaiting;
        _scheduleRetryTimer(decision.wait!);
      case AppUpdateRetryAction.exhausted:
        _phase = AppUpdateManagerPhase.failed;
        _clearRetryTimer();
      case AppUpdateRetryAction.retryNow:
      case AppUpdateRetryAction.none:
        _phase = AppUpdateManagerPhase.failed;
    }
    _notifyUpdateFailure(operation);
    _persistNow();
    _notify();
  }

  /// 该失败是否为确定性失败（重试必然再次失败，见 [appUpdateTerminalErrorCodes]）。
  bool _isTerminalFailure(Object error) {
    final code = error is AppUpdateException ? error.code : null;
    return code != null && appUpdateTerminalErrorCodes.contains(code);
  }

  void _scheduleRetryTimer(Duration delay) {
    _retryTimer?.cancel();
    final duration = delay.isNegative ? Duration.zero : delay;
    _retryTimer = _timerFactory(duration, () {
      _retryTimer = null;
      _onRetryTimerFired();
    });
  }

  void _clearRetryTimer() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _onRetryTimerFired() {
    if (_disposed) return;
    if (_phase != AppUpdateManagerPhase.retryWaiting) return;
    final operation = _operation;
    if (operation == null) return;
    if (_operationNeedsRelease(operation) && _release == null) {
      // 缺少可用的发行信息：续试无法执行，清理残留并进入 failed（不留无计时器状态）。
      _retryState = AppUpdateRetry.onCancel(_retryState);
      _restoreStaticPhase(AppUpdateManagerPhase.failed);
      _operation = null;
      _persistNow();
      _notify();
      return;
    }
    if (_retryState.nextRetryAt == null) return;
    final decision = AppUpdateRetry.resume(_now(), _retryState);
    if (decision.action == AppUpdateRetryAction.wait) {
      _scheduleRetryTimer(decision.wait!);
      return;
    }
    if (decision.action != AppUpdateRetryAction.retryNow) return;
    // 到期续试一次：不重置 retryCount / 预算；失败时由 onFailure 消耗下一次预算。
    unawaited(_runOperation(operation, resetBudget: false));
  }

  String _messageFor(Object error, String fallback) {
    if (error is AppUpdateException) {
      final cleaned = error.message.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (cleaned.isNotEmpty && RegExp(r'[\u4e00-\u9fff]').hasMatch(cleaned)) {
        return cleaned.length > 100 ? '${cleaned.substring(0, 100)}…' : cleaned;
      }
    }
    return fallback;
  }

  String _defaultErrorMessage(AppUpdateOperation? operation) {
    switch (operation) {
      case AppUpdateOperation.check:
      case null:
        return '检查更新失败，请检查网络后重试';
      case AppUpdateOperation.download:
        return '下载更新失败，请检查网络后重试';
      case AppUpdateOperation.install:
        return '无法开始安装，请稍后重试';
      case AppUpdateOperation.openDownload:
        return '无法打开下载页面，请稍后重试';
      case AppUpdateOperation.openReleasePage:
        return '无法打开发布页面，请稍后重试';
    }
  }

  String _errorCodeFor(AppUpdateOperation operation, Object error) {
    if (error is AppUpdateException) {
      if (error.code == appUpdateServiceLimitedCode) {
        return appUpdateServiceLimitedCode;
      }
      final message = error.message;
      if (message.contains('校验')) return 'verifyFailed';
      if (message.contains('超时')) return 'timeout';
      if (message.contains('网络')) return 'network';
      if (message.contains('大小不符')) return 'sizeMismatch';
      if (message.contains('签名')) return 'signatureMismatch';
      if (message.contains('尚未下载') || message.contains('先下载')) {
        return 'notDownloaded';
      }
    }
    return operation.name;
  }

  // ---------------------------------------------------------------------------
  // 内部：系统通知
  // ---------------------------------------------------------------------------

  /// 通知正文里的版本文本（无候选版本时为空串）。
  String _notificationVersionLabel() {
    final version = _release?.version;
    return version == null ? '' : 'v$version';
  }

  /// 展示 / 刷新下载进度通知。
  ///
  /// 节流：距上次通知不足 [appUpdateNotificationInterval] 且进度变化不足
  /// [appUpdateNotificationProgressStep] 时合并为不通知；[force] 为 `true`
  /// （下载开始、进入校验、阶段变化）时无视节流立即刷新。
  void _notifyUpdateProgress({bool indeterminate = false, bool force = false}) {
    final now = _now();
    final value = progress;
    if (!force) {
      final lastAt = _lastNotificationAt;
      final lastValue = _lastNotifiedProgress;
      final elapsed = lastAt == null ? null : now.difference(lastAt);
      final timeReady =
          elapsed == null ||
          elapsed.isNegative ||
          elapsed >= appUpdateNotificationInterval;
      final progressReady =
          indeterminate ||
          lastValue == null ||
          (value - lastValue).abs() >= appUpdateNotificationProgressStep;
      if (!timeReady && !progressReady) return;
    }
    _lastNotificationAt = now;
    _lastNotifiedProgress = value;
    final label = _notificationVersionLabel();
    final percent = (value * 100).round().clamp(0, 100);
    final String body;
    if (indeterminate) {
      body = label.isEmpty ? '正在校验安装包…' : '$label 正在校验安装包…';
    } else {
      body = label.isEmpty ? '下载进度 $percent%' : '$label 下载进度 $percent%';
    }
    unawaited(
      _notifier.showProgress(
        title: indeterminate ? '正在校验更新' : '正在下载更新',
        body: body,
        progress: indeterminate ? null : value,
        indeterminate: indeterminate,
        cancellable: true,
      ),
    );
  }

  /// 下载并校验完成：展示完成通知。
  void _notifyUpdateComplete(AppRelease target) {
    _lastNotificationAt = null;
    _lastNotifiedProgress = null;
    unawaited(
      _notifier.showComplete(
        title: '更新已下载完成',
        body: 'v${target.version} 已下载完成，点击安装',
      ),
    );
  }

  /// 下载失败：展示失败通知（非下载操作不提示）。
  void _notifyUpdateFailure(AppUpdateOperation operation) {
    if (operation != AppUpdateOperation.download) return;
    final message = _errorMessage ?? _defaultErrorMessage(operation);
    final label = _notificationVersionLabel();
    unawaited(
      _notifier.showFailed(
        title: '更新下载失败',
        body: label.isEmpty ? message : '$label $message',
      ),
    );
  }

  /// 清除更新通知并重置节流状态。
  void _dismissUpdateNotification() {
    _lastNotificationAt = null;
    _lastNotifiedProgress = null;
    unawaited(_notifier.dismiss());
  }

  /// 原生通知上的「取消」回调：转成取消下载。
  void _handleNotificationCancel() {
    if (_disposed) return;
    unawaited(cancelDownload());
  }

  // ---------------------------------------------------------------------------
  // 内部：持久化
  // ---------------------------------------------------------------------------

  /// 等待所有已排队的持久化写入完成（测试与退出前使用）。
  Future<void> flushPersistence() => _persistQueue;

  void _persistNow() {
    if (_disposed || !_storeWritable) return;
    final snapshot = _snapshot();
    _persistQueue = _persistQueue.then((_) => _writeSnapshot(snapshot));
  }

  Future<void> _writeSnapshot(AppUpdatePersistedState snapshot) async {
    if (!_storeWritable) return;
    try {
      await _store.save(snapshot);
    } on UnsupportedSchemaVersionException {
      _storeWritable = false;
    } catch (_) {
      // 持久化失败不影响更新流程；状态仍在内存中。
    }
  }

  void _maybePersistProgress() {
    final now = _now();
    final last = _lastProgressPersistAt;
    if (last == null ||
        now.difference(last).isNegative ||
        now.difference(last) >= appUpdateProgressPersistInterval) {
      _lastProgressPersistAt = now;
      _persistNow();
    }
  }

  AppUpdatePersistedState _snapshot() {
    final rel = _release;
    final notes = rel?.notes;
    return AppUpdatePersistedState(
      platform: _service.platform.name,
      version: rel?.version.version,
      build: rel?.version.build,
      tag: rel?.tag,
      assetName: rel == null ? null : _assetNameFor(rel),
      assetSize: rel?.sizeBytes,
      assetSha256: rel?.sha256,
      receivedBytes: _bytesReceived,
      phase: _phase.name,
      operation: _operation?.name,
      userDownloadAuthorized: _userDownloadAuthorized,
      retryCount: _retryState.retryCount,
      nextRetryAt: _retryState.nextRetryAt,
      lastCheckedAt: _lastCheckedAt,
      lastPromptedTag: _lastPromptedTag,
      errorCode: _errorCode,
      highlights: notes?.highlights ?? const <String>[],
      updates: notes?.updates ?? const <String>[],
      fixes: notes?.fixes ?? const <String>[],
    );
  }

  String? _assetNameFor(AppRelease release) {
    final platformAsset = _service.platform.assetName;
    if (platformAsset != null) return platformAsset;
    final segments = release.url.pathSegments;
    return segments.isEmpty ? null : segments.last;
  }
}
