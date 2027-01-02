part of 'agent_integration_controller.dart';

// 内嵌运行时独立更新控制 / 手机伴侣配对（与 AgentIntegrationController 同库）。
//
// 设计要点：
// - 仅在 runtimeLocator 实现 RuntimeUpdateBackend 时启用，不新增构造参数；
// - 策略（manual/notify/automatic）、上次检查时间与抑制版本独立持久化到
//   reader.agent.runtimeUpdate.*，不改动 reader.agent.v2；
// - 所有网络/后端操作遵守互斥、dispose 与 generation（操作序号）检查；
// - 激活/回退均在模式队列中、持有聊天切换锁执行，先真实重启验证再切换默认版本。

const String _runtimePolicyKey = 'reader.agent.runtimeUpdate.policy';
const String _runtimeLastCheckedKey = 'reader.agent.runtimeUpdate.lastChecked';
const String _runtimeSuppressedKey = 'reader.agent.runtimeUpdate.suppressed';

const Duration _runtimeCheckInterval = Duration(hours: 24);
const Duration _runtimeRollbackProbeInterval = Duration(seconds: 30);
const Duration _runtimeBusyRetryDelay = Duration(milliseconds: 50);

/// 内嵌模式运行中仍有活跃回合/审批/提问/会话切换时的统一拒绝提示。
///
/// 更新与回退共用同一判据（聊天控制器空闲性），不再按
/// [AgentIntegrationController.embeddedWebUri] 整段阻断：空闲时允许
/// 「停宿主 → 应用/切换 → 重启宿主并验证」；不空闲时用本提示拒绝，稍后重试即可
/// （已下载的候选保留，不重复下载）。文案不暴露宿主状态、会话内容或版本信息。
const String _runtimeActiveTurnBlockedMessage =
    '当前对话尚未空闲（回合、审批、提问或会话切换进行中），请稍后重试更新';

/// 其它模式操作（切换接入模式/首装/其它更新/配对）进行中的统一拒绝提示。
const String _runtimeBusyOperationMessage = '当前有其他操作正在进行，请稍后重试更新';

/// 自动模式在宿主未就绪时的提示（自动策略仍只在宿主就绪后切换，不抢跑首装/启动）。
const String _runtimeHostNotReadyMessage = '内嵌 Agent 尚未就绪，暂时无法应用更新';

enum _RuntimeActivateOutcome { activated, notIdle, failed, cancelled }

enum _RuntimeApplyOutcome { activated, retryIdle, failed, cancelled }

class _RuntimeLaunchPlan {
  const _RuntimeLaunchPlan({this.config}) : error = null;

  const _RuntimeLaunchPlan.error(String message)
      : config = null,
        error = message;

  final ResolvedAgentLaunchConfig? config;
  final String? error;
}

class _RuntimeFallbackResult {
  const _RuntimeFallbackResult(this.runtime);

  final ResolvedRuntime runtime;
}

/// 旧宿主恢复结果：区分“宿主恢复且会话恢复”“宿主恢复但上下文/会话丢失”
/// 与“宿主恢复失败”，用于给出如实提示。
enum _RuntimeRestoreOutcome { restored, contextLost, unconfirmed, failed }

// ---------------------------------------------------------------------------
// 初始化与持久化
// ---------------------------------------------------------------------------

Future<void> _runtimeUpdateInit(AgentIntegrationController c) async {
  if (c._disposed) return;
  await _runtimeLoadPrefs(c);
  final mobile = c._mobileBackend;
  if (mobile != null) {
    try {
      final paired = await mobile.isPaired();
      if (!c._disposed) c._mobilePaired = paired;
    } catch (error) {
      debugPrint('读取手机配对状态失败：${_redactBackendError(c, error)}');
    }
  }
  if (!c._disposed) c._notify();
}

Future<void> _runtimeLoadPrefs(AgentIntegrationController c) async {
  try {
    final rawPolicy = await c.storage.readString(_runtimePolicyKey);
    if (rawPolicy != null) {
      for (final value in RuntimeUpdatePolicy.values) {
        if (value.name == rawPolicy) {
          c._runtimeUpdatePolicy = value;
          break;
        }
      }
    }
  } catch (error) {
    debugPrint('读取运行时更新策略失败：${_redactBackendError(c, error)}');
  }
  try {
    final raw = await c.storage.readString(_runtimeLastCheckedKey);
    final millis = raw == null ? null : int.tryParse(raw);
    if (millis != null) {
      c._runtimeLastChecked = DateTime.fromMillisecondsSinceEpoch(millis);
    }
  } catch (error) {
    debugPrint('读取运行时上次检查时间失败：${_redactBackendError(c, error)}');
  }
  try {
    final raw = await c.storage.readString(_runtimeSuppressedKey);
    if (raw != null && raw.trim().isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        c._suppressedAutoVersions.clear();
        decoded.forEach((key, value) {
          if (key is String &&
              value is String &&
              (value == 'failed' || value == 'manual')) {
            c._suppressedAutoVersions[key] = value;
          }
        });
      }
    }
  } catch (error) {
    debugPrint('读取运行时抑制版本失败：${_redactBackendError(c, error)}');
  }
}

Future<void> _runtimePersistPolicy(AgentIntegrationController c) async {
  try {
    await c.storage.writeString(_runtimePolicyKey, c._runtimeUpdatePolicy.name);
  } catch (error) {
    debugPrint('保存运行时更新策略失败：${_redactBackendError(c, error)}');
  }
}

Future<void> _runtimePersistLastChecked(AgentIntegrationController c) async {
  final last = c._runtimeLastChecked;
  if (last == null) return;
  try {
    await c.storage.writeString(
      _runtimeLastCheckedKey,
      last.millisecondsSinceEpoch.toString(),
    );
  } catch (error) {
    debugPrint('保存运行时上次检查时间失败：${_redactBackendError(c, error)}');
  }
}

Future<void> _runtimePersistSuppressed(AgentIntegrationController c) async {
  try {
    await c.storage.writeString(
      _runtimeSuppressedKey,
      jsonEncode(c._suppressedAutoVersions),
    );
  } catch (error) {
    debugPrint('保存运行时抑制版本失败：${_redactBackendError(c, error)}');
  }
}

Future<void> _markVersionSuppressed(
  AgentIntegrationController c,
  String version,
  String reason,
) async {
  c._suppressedAutoVersions[version] = reason;
  await _runtimePersistSuppressed(c);
}

// ---------------------------------------------------------------------------
// 策略与检查
// ---------------------------------------------------------------------------

Future<void> _runtimeSetPolicy(
  AgentIntegrationController c,
  RuntimeUpdatePolicy policy,
) async {
  if (c._disposed) return;
  if (c._runtimeUpdatePolicy == policy) return;
  c._runtimeUpdatePolicy = policy;
  c._runtimeUpdateMessage = null;
  if (policy == RuntimeUpdatePolicy.manual) {
    // 手动模式：取消自动等待且不发起任何网络请求。
    _runtimeCancelAutoWait(c);
  }
  await _runtimePersistPolicy(c);
  if (c._disposed) return;
  if (policy == RuntimeUpdatePolicy.automatic) {
    final release = c._availableRelease;
    if (release != null) {
      c._runtimeUpdateMessage = _runtimeAvailableMessage(c, release);
      if (!_isAutoSuppressed(c, release.runtimeVersion)) {
        _runtimeScheduleAutoApply(c, release.runtimeVersion);
      }
    }
  }
  c._notify();
}

Future<void> _runtimeCheck(AgentIntegrationController c) async {
  try {
    await _runtimeCheckImpl(c, manual: true);
  } catch (error) {
    if (!c._disposed) {
      c._runtimeUpdateMessage =
          '检查运行时更新失败：${_redactBackendError(c, error)}';
      c._notify();
    }
  }
}

Future<void> _runtimeBackgroundCheckOnEnter(
  AgentIntegrationController c,
) async {
  if (c._disposed || c._mode != AgentMode.embedded) return;
  if (c._updateBusy || c._mobileUnpairing) return;
  if (c._runtimeUpdatePolicy == RuntimeUpdatePolicy.manual) return;
  if (!_isCheckDue(c)) return;
  try {
    await _runtimeCheckImpl(c, manual: false);
  } catch (error) {
    if (!c._disposed) {
      c._runtimeUpdateMessage =
          '检查运行时更新失败：${_redactBackendError(c, error)}';
      c._notify();
    }
  }
}

Future<void> _runtimeCheckImpl(
  AgentIntegrationController c, {
  required bool manual,
}) async {
  final backend = c._updateBackend;
  if (backend == null || c._disposed) return;
  if (c._updateBusy || c._mobileUnpairing) return;
  if (c._mobileBackend != null) {
    final paired = await _runtimeEnsurePairedForUpdate(c, manual: manual);
    if (!paired || c._disposed) return;
  }
  if (c._updateBusy || c._mobileUnpairing) return;
  if (!manual && c._runtimeUpdatePolicy == RuntimeUpdatePolicy.manual) return;
  if (c._runtimeStateUnconfirmed) {
    if (manual) {
      c._runtimeUpdateMessage =
          '无法确认当前运行时状态，请重新连接或重试启动同步后再检查更新';
      c._notify();
    }
    return;
  }

  final op = _beginRuntimeOp(c);
  RuntimeRelease? autoCandidate;
  try {
    ResolvedRuntime? current;
    try {
      current = await backend.locate();
    } on AgentHostException catch (error) {
      if (!_isRuntimeOpStale(c, op)) {
        c._runtimeUpdateMessage =
            '检查运行时更新失败：${c._runtimeErrorText(error)}';
      }
      return;
    } catch (error) {
      if (!_isRuntimeOpStale(c, op)) {
        c._runtimeUpdateMessage =
            '检查运行时更新失败：${_redactBackendError(c, error)}';
      }
      return;
    }
    if (_isRuntimeOpStale(c, op)) return;
    if (current == null) {
      c._runtimeUpdateMessage = '未找到内嵌 Agent 运行时，无法检查更新';
      return;
    }
    // 禁止 off/external、用户 PATH/env 或未验证运行时发起网络更新。
    if (!_isManagedRuntime(current)) {
      c._runtimeUpdateMessage = '当前使用的是用户自定义或未验证的运行时，已停用网络更新';
      return;
    }
    if (!manual &&
        (c._runtimeUpdatePolicy == RuntimeUpdatePolicy.manual ||
            c._mode != AgentMode.embedded)) {
      return;
    }
    c._currentRuntimeVersion = current.version;

    RuntimeRelease? release;
    try {
      release = await backend.check(current);
    } on AgentHostException catch (error) {
      if (!_isRuntimeOpStale(c, op)) {
        c._runtimeUpdateMessage =
            '检查运行时更新失败：${c._runtimeErrorText(error)}';
      }
      return;
    } catch (error) {
      if (!_isRuntimeOpStale(c, op)) {
        c._runtimeUpdateMessage =
            '检查运行时更新失败：${_redactBackendError(c, error)}';
      }
      return;
    }
    if (_isRuntimeOpStale(c, op)) return;

    if (release != null && release.runtimeVersion == current.version) {
      release = null;
    }
    if (release != null) {
      try {
        _runtimeValidateRelease(release, mobile: c._mobileBackend != null);
      } catch (error) {
        // 检查失败或元数据无效不写“检查成功”时间。
        c._runtimeUpdateMessage =
            '检查运行时更新失败：${_redactBackendError(c, error)}';
        return;
      }
    }
    // 仅在检查成功（拿到并通过校验的结果）后记录上次检查时间。
    c._runtimeLastChecked = DateTime.now();
    await _runtimePersistLastChecked(c);
    if (_isRuntimeOpStale(c, op)) return;
    if (release != null) {
      c._availableRelease = release;
      c._availableRuntimeVersion = release.runtimeVersion;
      c._runtimeUpdateAvailable = true;
      c._runtimeUpdateMessage = _runtimeAvailableMessage(c, release);
      c._notify();
      if (c._runtimeUpdatePolicy == RuntimeUpdatePolicy.automatic &&
          !_isAutoSuppressed(c, release.runtimeVersion)) {
        autoCandidate = release;
      }
    } else {
      c._availableRelease = null;
      c._availableRuntimeVersion = null;
      c._runtimeUpdateAvailable = false;
      final currentVersion = c._currentRuntimeVersion;
      // Android 更新源按兼容性筛选候选：无更新只代表没有更新的兼容版本，
      // 不能断言已是最新版本（Windows 保持原提示）。
      final latest = c._embeddedAndroidBackend != null
          ? '已是最新兼容版本'
          : '已是最新版本';
      c._runtimeUpdateMessage = currentVersion == null
          ? latest
          : '$latest（$currentVersion）';
    }
  } finally {
    _finishRuntimeOp(c, op);
  }
  if (autoCandidate != null &&
      !c._disposed &&
      c._runtimeUpdatePolicy == RuntimeUpdatePolicy.automatic &&
      !_isAutoSuppressed(c, autoCandidate.runtimeVersion)) {
    _runtimeScheduleAutoApply(c, autoCandidate.runtimeVersion);
  }
}

// ---------------------------------------------------------------------------
// 应用更新
// ---------------------------------------------------------------------------

/// 内嵌运行中是否有活跃回合/审批/提问/会话切换（仅内嵌模式且聊天控制器存在时判定；
/// 聊天控制器未创建时没有可观测的活跃回合，视为空闲）。
bool _runtimeHasActiveTurn(AgentIntegrationController c) {
  if (c._mode != AgentMode.embedded) return false;
  final chat = c._chatController;
  if (chat == null) return false;
  return !chat.isIdleForRuntimeSwap;
}

/// 活跃回合保护：聊天未空闲时写入统一提示并返回 true，调用方必须立即返回，
/// 不得下载/替换或重启宿主。纯检测（检查更新、查询可回退版本）不调用本函数。
bool _runtimeBlockForActiveTurn(AgentIntegrationController c) {
  if (!_runtimeHasActiveTurn(c)) return false;
  if (!c._disposed) {
    c._runtimeUpdateMessage = _runtimeActiveTurnBlockedMessage;
    c._notify();
  }
  return true;
}

/// 未重启宿主（关闭/外接/内嵌未就绪）直接切换默认版本后的提示。
String _runtimeDefaultSwitchMessage(
  AgentIntegrationController c,
  String version,
) {
  if (c._mode == AgentMode.embedded) {
    return '内嵌 Agent 未就绪，已直接切换到默认运行时 $version，下次启动生效';
  }
  return '已切换到默认运行时 $version，重新启用内嵌 Agent 后生效';
}

Future<void> _runtimeApply(AgentIntegrationController c) async {
  try {
    final outcome = await _runtimeApplyManual(c);
    if (outcome == _RuntimeApplyOutcome.activated && !c._disposed) {
      await _runtimeRefreshRollbackAvailability(c, force: true);
    }
  } catch (error) {
    if (!c._disposed) {
      c._runtimeUpdateMessage =
          '更新内嵌 Agent 运行时失败：${_redactBackendError(c, error)}';
      c._notify();
    }
  }
}

Future<_RuntimeApplyOutcome> _runtimeApplyManual(
  AgentIntegrationController c,
) async {
  final backend = c._updateBackend;
  if (backend == null || c._disposed || c._webShutdownRequested) {
    return _RuntimeApplyOutcome.cancelled;
  }
  if (c._updateBusy || c._mobileUnpairing) return _RuntimeApplyOutcome.cancelled;
  if (c._runtimeStateUnconfirmed) {
    c._runtimeUpdateMessage =
        '无法确认当前运行时状态，请重新连接或重试启动同步后再更新运行时';
    c._notify();
    return _RuntimeApplyOutcome.cancelled;
  }
  // 活跃回合保护前置：有进行中的回合/审批/提问时不下载、不重启宿主，直接拒绝。
  if (_runtimeBlockForActiveTurn(c)) {
    return _RuntimeApplyOutcome.cancelled;
  }
  if (c._mobileBackend != null) {
    final paired = await _runtimeEnsurePairedForUpdate(c, manual: true);
    if (!paired || c._disposed || c._updateBusy || c._mobileUnpairing) {
      return _RuntimeApplyOutcome.cancelled;
    }
  }
  final release = c._availableRelease;
  if (release == null) {
    c._runtimeUpdateMessage = '当前没有可用的更新，请先检查更新';
    c._notify();
    return _RuntimeApplyOutcome.cancelled;
  }
  return _runtimeApplyReleaseImpl(c, automatic: false);
}

Future<_RuntimeApplyOutcome> _runtimeApplyReleaseImpl(
  AgentIntegrationController c, {
  required bool automatic,
}) async {
  final backend = c._updateBackend;
  if (backend == null || c._disposed || c._webShutdownRequested) {
    return _RuntimeApplyOutcome.cancelled;
  }
  final release = c._availableRelease;
  if (release == null) return _RuntimeApplyOutcome.cancelled;
  if (automatic &&
      (c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic ||
          _isAutoSuppressed(c, release.runtimeVersion))) {
    return _RuntimeApplyOutcome.cancelled;
  }
  // 手动模式在下载前二次确认活跃回合（首次检查与下载之间可能过了 await）；
  // 自动模式不在此拒绝，由下方等待空闲后重试（不打断回合）。
  if (!automatic && _runtimeBlockForActiveTurn(c)) {
    return _RuntimeApplyOutcome.cancelled;
  }
  if (c._runtimeStateUnconfirmed) {
    if (!automatic) {
      c._runtimeUpdateMessage =
          '无法确认当前运行时状态，请重新连接或重试启动同步后再更新运行时';
      c._notify();
    }
    return _RuntimeApplyOutcome.cancelled;
  }

  final op = _beginRuntimeOp(c);
  try {
    ResolvedRuntime? current;
    try {
      current = await backend.locate();
    } on AgentHostException catch (error) {
      if (!_isRuntimeOpStale(c, op)) {
        c._runtimeUpdateMessage =
            '更新运行时失败：${c._runtimeErrorText(error)}';
      }
      return _RuntimeApplyOutcome.failed;
    } catch (error) {
      if (!_isRuntimeOpStale(c, op)) {
        c._runtimeUpdateMessage =
            '更新运行时失败：${_redactBackendError(c, error)}';
      }
      return _RuntimeApplyOutcome.failed;
    }
    if (_isRuntimeOpStale(c, op)) return _RuntimeApplyOutcome.cancelled;
    if (current == null) {
      c._runtimeUpdateMessage = '未找到内嵌 Agent 运行时，无法更新';
      return _RuntimeApplyOutcome.failed;
    }
    if (!_isManagedRuntime(current)) {
      c._runtimeUpdateMessage = '当前使用的是用户自定义或未验证的运行时，已停用网络更新';
      return _RuntimeApplyOutcome.failed;
    }
    c._currentRuntimeVersion = current.version;
    if (automatic &&
        (c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic ||
            c._mode != AgentMode.embedded)) {
      return _RuntimeApplyOutcome.cancelled;
    }

    // 1. 下载/校验候选运行时（可复用已准备好的同版本候选，避免重复下载）。
    ResolvedRuntime? candidate = c._pendingCandidate;
    if (candidate == null || candidate.version != release.runtimeVersion) {
      c._updateProgress = const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        message: '正在准备运行时更新…',
      );
      c._notify();
      try {
        candidate = await backend.stage(
          release,
          onProgress: (progress) {
            if (_isRuntimeOpStale(c, op)) return;
            c._updateProgress = progress;
            final received = progress.receivedBytes;
            if (received != null) {
              c._runtimeDownloadBytes = received;
            } else if (progress.totalBytes != null) {
              c._runtimeDownloadBytes = progress.totalBytes;
            }
            c._notify();
          },
        );
      } on AgentHostException catch (error) {
        if (!_isRuntimeOpStale(c, op)) {
          // 失败后清掉失败前的残留进度（如「核对依赖 33/56」），避免界面继续把
          // 上一次进度当成当前状态显示；消息与清理统一由 finally 的
          // _finishRuntimeOp 通知一次即可，无需在此额外通知。
          _runtimeClearStaleProgress(c);
          c._runtimeUpdateMessage =
              '下载运行时更新失败：${c._runtimeErrorText(error)}';
        }
        return _RuntimeApplyOutcome.failed;
      } catch (error) {
        if (!_isRuntimeOpStale(c, op)) {
          _runtimeClearStaleProgress(c);
          c._runtimeUpdateMessage =
              '下载运行时更新失败：${_redactBackendError(c, error)}';
        }
        return _RuntimeApplyOutcome.failed;
      }
      if (_isRuntimeOpStale(c, op)) return _RuntimeApplyOutcome.cancelled;
      c._pendingCandidate = candidate;
      c._availableRuntimeVersion = release.runtimeVersion;
      c._notify();
    }
    final staged = candidate;
    c._updateProgress = null;
    c._notify();

    // 2. 空闲检查与激活：宿主运行中先停宿主再验证新宿主；关闭/外接/未就绪时
    //    直接切换默认版本。自动模式等待空闲后重试；手动未空闲明确提示。
    while (!_isRuntimeOpStale(c, op)) {
      if (automatic) {
        if (c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic ||
            c._mode != AgentMode.embedded) {
          return _RuntimeApplyOutcome.cancelled;
        }
        final idle = await _runtimeWaitForChatIdle(c);
        if (!idle || _isRuntimeOpStale(c, op)) {
          return _RuntimeApplyOutcome.cancelled;
        }
        if (c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic ||
            c._mode != AgentMode.embedded ||
            _isAutoSuppressed(c, release.runtimeVersion)) {
          return _RuntimeApplyOutcome.cancelled;
        }
      }
      final outcome = await _runtimeActivateOnQueue(
        c,
        op: op,
        current: current,
        release: release,
        candidate: staged,
        automatic: automatic,
      );
      if (_isRuntimeOpStale(c, op)) return _RuntimeApplyOutcome.cancelled;
      switch (outcome) {
        case _RuntimeActivateOutcome.activated:
          return _RuntimeApplyOutcome.activated;
        case _RuntimeActivateOutcome.failed:
          return _RuntimeApplyOutcome.failed;
        case _RuntimeActivateOutcome.cancelled:
          return _RuntimeApplyOutcome.cancelled;
        case _RuntimeActivateOutcome.notIdle:
          if (!automatic) {
            // 队列内已写入统一提示（活跃回合或其它操作进行中），此处不覆盖。
            return _RuntimeApplyOutcome.retryIdle;
          }
          // 自动模式：短暂让出后重试（受 stale / dispose 检查约束）。
          await Future<void>.delayed(_runtimeBusyRetryDelay);
          if (_isRuntimeOpStale(c, op)) return _RuntimeApplyOutcome.cancelled;
      }
    }
    return _RuntimeApplyOutcome.cancelled;
  } finally {
    _finishRuntimeOp(c, op);
  }
}

/// 未运行宿主时直接切换默认运行时版本（必须在模式队列内调用）。
///
/// 适用于关闭 / 外接 dsh / 内嵌模式下宿主未就绪（启动失败、停止中）的情况：
/// 不停止或重启宿主、不做真实启动验证，仅调用后端 `activate` 切换默认版本，
/// 成功后清空可用更新并提示生效时机；无法确认时标记需重连同步，不声称成功。
Future<_RuntimeActivateOutcome> _runtimeSwitchDefaultVersion(
  AgentIntegrationController c, {
  required int op,
  required ResolvedRuntime candidate,
}) async {
  if (_isRuntimeOpStale(c, op) || c._disposed) {
    return _RuntimeActivateOutcome.cancelled;
  }
  if (c._mobileBackend != null &&
      !await _runtimeEnsurePairedForUpdate(c, manual: true)) {
    if (!_isRuntimeOpStale(c, op) && !c._disposed) {
      c._runtimeUpdateMessage = '手机伴侣未配对或配对已失效，请重新配对后再更新';
      c._notify();
    }
    return _RuntimeActivateOutcome.failed;
  }
  if (_isRuntimeOpStale(c, op) || c._disposed) {
    return _RuntimeActivateOutcome.cancelled;
  }
  final backend = c._updateBackend;
  if (backend == null) return _RuntimeActivateOutcome.cancelled;
  try {
    await backend.activate(candidate);
  } on RuntimeStateUnconfirmedException catch (error) {
    if (_isRuntimeOpStale(c, op)) return _RuntimeActivateOutcome.cancelled;
    final text =
        '无法确认运行时切换状态，请重新连接后重试：${_redactBackendError(c, error)}';
    c._runtimeStateUnconfirmed = true;
    c._currentRuntimeVersion = null;
    c._runtimeUpdateMessage = text;
    c._chatController?.notifyHostSwapInterrupted();
    if (!c._disposed) c._notify();
    return _RuntimeActivateOutcome.failed;
  } catch (error) {
    if (!_isRuntimeOpStale(c, op)) {
      c._runtimeUpdateMessage =
          '激活新版本失败：${_runtimeLaunchFailureText(c, error)}';
      c._notify();
    }
    return _RuntimeActivateOutcome.failed;
  }
  if (c._disposed || c._webShutdownRequested) {
    return _RuntimeActivateOutcome.cancelled;
  }
  c._currentRuntimeVersion = candidate.version;
  c._runtimeUpdateAvailable = false;
  c._availableRelease = null;
  c._availableRuntimeVersion = null;
  c._pendingCandidate = null;
  c._updateProgress = null;
  c._runtimeDownloadBytes = null;
  c._suppressedAutoVersions.remove(candidate.version);
  await _runtimePersistSuppressed(c);
  if (c._disposed || c._webShutdownRequested) {
    return _RuntimeActivateOutcome.cancelled;
  }
  c._runtimeUpdateMessage = _runtimeDefaultSwitchMessage(c, candidate.version);
  c._rollbackProbedAt = null;
  c._notify();
  return _RuntimeActivateOutcome.activated;
}

Future<_RuntimeActivateOutcome> _runtimeActivateOnQueue(
  AgentIntegrationController c, {
  required int op,
  required ResolvedRuntime current,
  required RuntimeRelease release,
  required ResolvedRuntime candidate,
  required bool automatic,
}) {
  return _runtimeEnqueueMode(c, () async {
    if (_isRuntimeOpStale(c, op) || c._disposed || c._webShutdownRequested) {
      return _RuntimeActivateOutcome.cancelled;
    }
    final embedded = c._mode == AgentMode.embedded;
    if (automatic) {
      // 自动模式：只在仍处于内嵌模式且策略仍为自动时切换。
      if (!embedded || c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic) {
        return _RuntimeActivateOutcome.cancelled;
      }
    }
    // 队列内二次空闲检查：正在进行的模式操作/安装/其他更新不抢占。
    if (c._busy || c._installingRuntime || c._mobileUnpairing) {
      if (!automatic) {
        c._runtimeUpdateMessage = _runtimeBusyOperationMessage;
        c._notify();
      }
      return _RuntimeActivateOutcome.notIdle;
    }
    final hostReady =
        embedded && c.embeddedHostState == AgentHostState.ready;
    if (!hostReady) {
      if (automatic) {
        // 自动模式仍要求宿主就绪后再切换（不抢跑首装/启动）。
        c._runtimeUpdateMessage = _runtimeHostNotReadyMessage;
        c._notify();
        return _RuntimeActivateOutcome.cancelled;
      }
      // 关闭 / 外接 / 内嵌未就绪：没有运行中的宿主可停，直接切换默认版本，
      // 下次启动内嵌 Agent 时使用新版本。
      if (_runtimeBlockForActiveTurn(c)) {
        return _RuntimeActivateOutcome.notIdle;
      }
      return _runtimeSwitchDefaultVersion(c, op: op, candidate: candidate);
    }
    // 宿主运行中：有活跃回合/审批/提问时手动拒绝并提示稍后重试，自动等待空闲。
    if (!automatic && _runtimeBlockForActiveTurn(c)) {
      return _RuntimeActivateOutcome.notIdle;
    }
    final chat = c._chatController;
    if (chat != null && !chat.tryLockForRuntimeSwap()) {
      if (!automatic) {
        c._runtimeUpdateMessage = _runtimeActiveTurnBlockedMessage;
        c._notify();
      }
      return _RuntimeActivateOutcome.notIdle;
    }
    try {
      if (_isRuntimeOpStale(c, op) ||
          c._disposed ||
          c._mode != AgentMode.embedded) {
        return _RuntimeActivateOutcome.cancelled;
      }
      if (automatic && c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic) {
        return _RuntimeActivateOutcome.cancelled;
      }
      final oldPlan = await _runtimeBuildLaunchConfig(c, current);
      if (oldPlan.config == null) {
        c._runtimeUpdateMessage =
            '准备当前运行时启动配置失败：${oldPlan.error ?? '未知错误'}';
        c._notify();
        return _RuntimeActivateOutcome.failed;
      }
      final newPlan = await _runtimeBuildLaunchConfig(c, candidate);
      if (newPlan.config == null) {
        c._runtimeUpdateMessage =
            '准备新运行时启动配置失败：${newPlan.error ?? '未知错误'}';
        c._notify();
        return _RuntimeActivateOutcome.failed;
      }
      if (_isRuntimeOpStale(c, op) ||
          c._disposed ||
          c._mode != AgentMode.embedded) {
        return _RuntimeActivateOutcome.cancelled;
      }
      if (c._mobileBackend != null &&
          !await _runtimeEnsurePairedForUpdate(c, manual: false)) {
        if (!_isRuntimeOpStale(c, op) && !c._disposed) {
          c._runtimeUpdateMessage = '手机伴侣未配对或配对已失效，请重新配对后再更新';
          c._notify();
        }
        return _RuntimeActivateOutcome.failed;
      }
      if (_isRuntimeOpStale(c, op) ||
          c._disposed ||
          c._mode != AgentMode.embedded) {
        return _RuntimeActivateOutcome.cancelled;
      }

      // 3. 用候选 ResolvedRuntime 走真实 initialize；失败则恢复旧实例与原会话。
      try {
        await c.embeddedAgentHost.restartWithConfig(newPlan.config!);
      } catch (error) {
        return await _runtimeHandleSwapFailure(
          c,
          op: op,
          error: error,
          failurePrefix: '新版本启动验证失败',
          oldConfig: oldPlan.config!,
          chat: chat,
          suppressVersion: release.runtimeVersion,
        );
      }
      if (_isRuntimeOpStale(c, op) || c._disposed) {
        return _RuntimeActivateOutcome.cancelled;
      }

      // 4. 验证通过后才切换默认版本。
      final backend = c._updateBackend;
      if (backend == null) return _RuntimeActivateOutcome.cancelled;
      try {
        await backend.activate(candidate);
      } catch (error) {
        return await _runtimeHandleSwapFailure(
          c,
          op: op,
          error: error,
          failurePrefix: '激活新版本失败',
          oldConfig: oldPlan.config!,
          chat: chat,
          suppressVersion: release.runtimeVersion,
        );
      }
      if (c._disposed) return _RuntimeActivateOutcome.cancelled;

      c._currentRuntimeVersion = candidate.version;
      c._runtimeUpdateAvailable = false;
      c._availableRelease = null;
      c._availableRuntimeVersion = null;
      c._pendingCandidate = null;
      c._updateProgress = null;
      c._runtimeDownloadBytes = null;
      c._suppressedAutoVersions.remove(candidate.version);
      await _runtimePersistSuppressed(c);
      if (c._disposed) return _RuntimeActivateOutcome.cancelled;
      if (chat != null) {
        await chat.rebindAfterHostSwap();
      }
      if (c._disposed) return _RuntimeActivateOutcome.cancelled;
      c._runtimeUpdateMessage = '已更新到运行时 ${candidate.version}';
      c._rollbackProbedAt = null;
      c._notify();
      return _RuntimeActivateOutcome.activated;
    } finally {
      chat?.unlockRuntimeSwap();
    }
  });
}

/// 恢复旧宿主：重启旧配置并重新绑定原会话。
///
/// - [restored]：旧宿主就绪且原会话在新宿主上恢复成功；
/// - [contextLost]：旧宿主已恢复，但原会话未能恢复（本地历史仍可查看，禁发）；
/// - [unconfirmed]：旧宿主恢复结果无法确认（不重试、不声称已恢复，保持会话禁发）；
/// - [failed]：旧宿主重启失败，不 rebind、不声称已恢复，保持停止与会话禁发。
Future<_RuntimeRestoreOutcome> _runtimeRestoreOldHost(
  AgentIntegrationController c,
  ResolvedAgentLaunchConfig oldConfig, {
  AgentChatController? chat,
}) async {
  try {
    await c.embeddedAgentHost.restartWithConfig(oldConfig);
  } on RuntimeStateUnconfirmedException catch (error) {
    debugPrint('恢复原内嵌 Agent 实例结果无法确认：${_redactBackendError(c, error)}');
    if (chat != null) chat.notifyHostSwapInterrupted();
    return _RuntimeRestoreOutcome.unconfirmed;
  } catch (error) {
    debugPrint('恢复原内嵌 Agent 实例失败：${_redactBackendError(c, error)}');
    if (chat != null) chat.notifyHostSwapInterrupted();
    return _RuntimeRestoreOutcome.failed;
  }
  if (chat == null || c._disposed) return _RuntimeRestoreOutcome.restored;
  try {
    await chat.rebindAfterHostSwap();
  } catch (error) {
    debugPrint('恢复原会话失败：${_redactBackendError(c, error)}');
  }
  if (c._disposed) return _RuntimeRestoreOutcome.restored;
  // 仅当旧宿主就绪、会话已重新绑定且上下文实际可用时才算恢复原会话；
  // 会话处于 lost（如 Android 不持久化）时不得声称原会话已恢复。
  if (c.embeddedAgentHost.state == AgentHostState.ready &&
      !chat.sessionUnbound &&
      !chat.contextLost) {
    return _RuntimeRestoreOutcome.restored;
  }
  return _RuntimeRestoreOutcome.contextLost;
}

/// 激活/回退/新版本验证中宿主切换失败后的统一处理。
///
/// - 切换结果无法确认（[RuntimeStateUnconfirmedException]）：不恢复、不反切、
///   不抑制版本、不声称已恢复，标记 [runtimeStateUnconfirmed] 并禁发旧会话；
/// - 其他失败：恢复旧宿主与原会话，按恢复结果如实提示；新版本验证/激活失败
///   时保留失败版本抑制（自动模式不再重试，手动检查后可手动重试）。
Future<_RuntimeActivateOutcome> _runtimeHandleSwapFailure(
  AgentIntegrationController c, {
  required int op,
  required Object error,
  required String failurePrefix,
  required ResolvedAgentLaunchConfig oldConfig,
  required AgentChatController? chat,
  required String? suppressVersion,
}) async {
  if (error is RuntimeStateUnconfirmedException) {
    if (_isRuntimeOpStale(c, op)) return _RuntimeActivateOutcome.cancelled;
    final text =
        '无法确认运行时切换状态，请重新连接后重试：${_redactBackendError(c, error)}';
    c._runtimeStateUnconfirmed = true;
    c._currentRuntimeVersion = null;
    c._runtimeUpdateMessage = text;
    chat?.notifyHostSwapInterrupted();
    if (!c._disposed) c._notify();
    return _RuntimeActivateOutcome.failed;
  }
  final failure = _runtimeLaunchFailureText(c, error);
  final restored = await _runtimeRestoreOldHost(c, oldConfig, chat: chat);
  if (_isRuntimeOpStale(c, op)) return _RuntimeActivateOutcome.cancelled;
  if (restored == _RuntimeRestoreOutcome.unconfirmed) {
    // 恢复旧实例的结果本身无法确认：不标记失败版本、不抑制、不声称恢复，
    // 禁发旧会话并允许重试/重新连接同步。
    if (!c._disposed) {
      final text = '$failurePrefix，且恢复当前版本时无法确认运行时状态，请重新连接后重试';
      c._runtimeStateUnconfirmed = true;
      c._currentRuntimeVersion = null;
      c._runtimeUpdateMessage = text;
      c._notify();
    }
    return _RuntimeActivateOutcome.failed;
  }
  if (!c._disposed) {
    final recovery = switch (restored) {
      _RuntimeRestoreOutcome.restored => '已恢复当前版本和原会话',
      _RuntimeRestoreOutcome.contextLost =>
        '已恢复当前版本，但原会话未能恢复，本地历史仍可查看，请新建会话继续',
      _RuntimeRestoreOutcome.unconfirmed => '无法确认当前运行时状态，请重新连接后重试',
      _RuntimeRestoreOutcome.failed => '恢复当前版本也失败，内嵌 Agent 已停止，请重试启动',
    };
    c._runtimeUpdateMessage = '$failurePrefix，$recovery：$failure';
    if (restored == _RuntimeRestoreOutcome.failed) {
      // 旧宿主重启失败：不声称已恢复，置可重试错误并保持停止与会话禁发。
      c._embeddedError = '$failurePrefix，$recovery：$failure';
    }
    if (suppressVersion != null) {
      await _markVersionSuppressed(c, suppressVersion, 'failed');
    }
    if (!c._disposed) c._notify();
  }
  return _RuntimeActivateOutcome.failed;
}

Future<_RuntimeLaunchPlan> _runtimeBuildLaunchConfig(
  AgentIntegrationController c,
  ResolvedRuntime runtime,
) async {
  final layout = c._layout;
  final configStore = c._agentHostConfigStore;
  final credentialsStore = c._modelCredentialsStore;
  if (layout == null || configStore == null || credentialsStore == null) {
    return const _RuntimeLaunchPlan.error('缺少内嵌 Agent 配置存储');
  }
  try {
    final hostConfig = await configStore.read();
    final apiKey = (await credentialsStore.read(
      hostConfig.activeCredentialStorageRef,
    ))?.value;
    final credentialError = c._restrictedCredentialError(hostConfig, apiKey);
    if (credentialError != null) {
      return _RuntimeLaunchPlan.error(credentialError);
    }
    final config = buildResolvedAgentLaunchConfig(
      runtime: runtime,
      model: hostConfig.model,
      apiKey: apiKey,
      dshHome: layout.dshHomeDirectory,
      workingDirectory: layout.workspaceDirectory,
      patchesDirectory: layout.patchesDirectory,
      mcpEndpoint: 'http://127.0.0.1:${c.host.mcpPort}${c.host.mcpConfig.path}',
      mcpToken: c.credentials.current.mcpToken,
    );
    return _RuntimeLaunchPlan(config: config);
  } catch (error) {
    return _RuntimeLaunchPlan.error(_redactBackendError(c, error));
  }
}

// ---------------------------------------------------------------------------
// 手动回退
// ---------------------------------------------------------------------------

Future<void> _runtimeRollback(AgentIntegrationController c) async {
  final backend = c._updateBackend;
  if (backend == null || c._disposed || c._webShutdownRequested) return;
  if (c._updateBusy || c._mobileUnpairing) return;
  if (c._mode != AgentMode.embedded) {
    c._runtimeUpdateMessage = '请先启用内嵌 Agent 模式后再回退运行时';
    c._notify();
    return;
  }
  if (_runtimeBlockForActiveTurn(c)) {
    return;
  }
  if (c._runtimeStateUnconfirmed) {
    c._runtimeUpdateMessage =
        '无法确认当前运行时状态，请重新连接或重试启动同步后再回退运行时';
    c._notify();
    return;
  }
  try {
    if (c._mobileBackend != null) {
      final paired = await _runtimeEnsurePairedForUpdate(c, manual: true);
      if (!paired || c._disposed || c._updateBusy || c._mobileUnpairing) {
        return;
      }
    }
    if (c._updateBusy || c._mobileUnpairing) return;
    if (c._mode != AgentMode.embedded) {
      c._runtimeUpdateMessage = '请先启用内嵌 Agent 模式后再回退运行时';
      c._notify();
      return;
    }
    final op = _beginRuntimeOp(c);
    var outcome = _RuntimeActivateOutcome.cancelled;
    try {
      ResolvedRuntime? previous;
      try {
        previous = await backend.previous();
      } on AgentHostException catch (error) {
        if (!_isRuntimeOpStale(c, op)) {
          c._runtimeUpdateMessage =
              '回退运行时失败：${c._runtimeErrorText(error)}';
        }
        return;
      } catch (error) {
        if (!_isRuntimeOpStale(c, op)) {
          c._runtimeUpdateMessage =
              '回退运行时失败：${_redactBackendError(c, error)}';
        }
        return;
      }
      if (_isRuntimeOpStale(c, op)) return;
      if (previous == null) {
        c._runtimeRollbackAvailable = false;
        c._runtimeUpdateMessage = '没有可回退的运行时版本';
        c._notify();
        return;
      }
      c._runtimeRollbackAvailable = true;
      ResolvedRuntime? current;
      try {
        current = await backend.locate();
      } on AgentHostException catch (error) {
        if (!_isRuntimeOpStale(c, op)) {
          c._runtimeUpdateMessage =
              '回退运行时失败：${c._runtimeErrorText(error)}';
        }
        return;
      } catch (error) {
        if (!_isRuntimeOpStale(c, op)) {
          c._runtimeUpdateMessage =
              '回退运行时失败：${_redactBackendError(c, error)}';
        }
        return;
      }
      if (_isRuntimeOpStale(c, op)) return;
      if (current == null) {
        c._runtimeUpdateMessage = '未找到当前内嵌 Agent 运行时，无法回退';
        return;
      }
      if (!_isManagedRuntime(current)) {
        c._runtimeUpdateMessage = '当前使用的是用户自定义或未验证的运行时，已停用运行时回退';
        return;
      }
      c._currentRuntimeVersion = current.version;
      outcome = await _runtimeRollbackOnQueue(
        c,
        op: op,
        current: current,
        previous: previous,
      );
    } finally {
      _finishRuntimeOp(c, op);
    }
    if (outcome == _RuntimeActivateOutcome.activated && !c._disposed) {
      await _runtimeRefreshRollbackAvailability(c, force: true);
    }
  } catch (error) {
    if (!c._disposed) {
      c._runtimeUpdateMessage =
          '回退运行时失败：${_redactBackendError(c, error)}';
      c._notify();
    }
  }
}

Future<_RuntimeActivateOutcome> _runtimeRollbackOnQueue(
  AgentIntegrationController c, {
  required int op,
  required ResolvedRuntime current,
  required ResolvedRuntime previous,
}) {
  return _runtimeEnqueueMode(c, () async {
    if (_isRuntimeOpStale(c, op) ||
        c._disposed ||
        c._webShutdownRequested ||
        c._mode != AgentMode.embedded) {
      return _RuntimeActivateOutcome.cancelled;
    }
    // 活跃回合二次保护：查询/准备启动配置期间聊天可能重新忙碌，
    // 有进行中的回合/审批/提问时绝不重启宿主（restartWithConfig）。
    if (_runtimeBlockForActiveTurn(c)) {
      return _RuntimeActivateOutcome.cancelled;
    }
    if (c._busy || c._installingRuntime || c._mobileUnpairing) {
      c._runtimeUpdateMessage = '当前有其他操作正在进行，请空闲后再回退运行时';
      c._notify();
      return _RuntimeActivateOutcome.notIdle;
    }
    if (c.embeddedHostState != AgentHostState.ready) {
      c._runtimeUpdateMessage = '内嵌 Agent 尚未就绪，暂时无法回退运行时';
      c._notify();
      return _RuntimeActivateOutcome.cancelled;
    }
    final chat = c._chatController;
    if (chat != null && !chat.tryLockForRuntimeSwap()) {
      c._runtimeUpdateMessage = _runtimeActiveTurnBlockedMessage;
      c._notify();
      return _RuntimeActivateOutcome.notIdle;
    }
    try {
      if (_isRuntimeOpStale(c, op) || c._disposed || c._mode != AgentMode.embedded) {
        return _RuntimeActivateOutcome.cancelled;
      }
      final oldPlan = await _runtimeBuildLaunchConfig(c, current);
      if (oldPlan.config == null) {
        c._runtimeUpdateMessage =
            '准备当前运行时启动配置失败：${oldPlan.error ?? '未知错误'}';
        c._notify();
        return _RuntimeActivateOutcome.failed;
      }
      final targetPlan = await _runtimeBuildLaunchConfig(c, previous);
      if (targetPlan.config == null) {
        c._runtimeUpdateMessage =
            '准备回退运行时启动配置失败：${targetPlan.error ?? '未知错误'}';
        c._notify();
        return _RuntimeActivateOutcome.failed;
      }
      if (_isRuntimeOpStale(c, op) || c._disposed || c._mode != AgentMode.embedded) {
        return _RuntimeActivateOutcome.cancelled;
      }
      if (c._mobileBackend != null &&
          !await _runtimeEnsurePairedForUpdate(c, manual: false)) {
        if (!_isRuntimeOpStale(c, op) && !c._disposed) {
          c._runtimeUpdateMessage = '手机伴侣未配对或配对已失效，请重新配对后再回退';
          c._notify();
        }
        return _RuntimeActivateOutcome.failed;
      }
      if (_isRuntimeOpStale(c, op) || c._disposed || c._mode != AgentMode.embedded) {
        return _RuntimeActivateOutcome.cancelled;
      }

      // 1. 先启动 previous 并验证 initialize 成功。
      try {
        await c.embeddedAgentHost.restartWithConfig(targetPlan.config!);
      } catch (error) {
        return await _runtimeHandleSwapFailure(
          c,
          op: op,
          error: error,
          failurePrefix: '回退运行时启动失败',
          oldConfig: oldPlan.config!,
          chat: chat,
          suppressVersion: null,
        );
      }
      if (_isRuntimeOpStale(c, op) || c._disposed) {
        return _RuntimeActivateOutcome.cancelled;
      }

      // 2. 启动成功后才切换默认版本。
      final backend = c._updateBackend;
      if (backend == null) return _RuntimeActivateOutcome.cancelled;
      ResolvedRuntime? rolled;
      try {
        rolled = await backend.rollback();
      } catch (error) {
        return await _runtimeHandleSwapFailure(
          c,
          op: op,
          error: error,
          failurePrefix: '回退运行时失败',
          oldConfig: oldPlan.config!,
          chat: chat,
          suppressVersion: null,
        );
      }
      if (c._disposed) return _RuntimeActivateOutcome.cancelled;

      final target = rolled ?? previous;
      // 手工回退的版本不自动升回（手动检查后可手动重试）。
      c._suppressedAutoVersions[current.version] = 'manual';
      await _runtimePersistSuppressed(c);
      if (c._disposed) return _RuntimeActivateOutcome.cancelled;
      c._currentRuntimeVersion = target.version;
      c._runtimeUpdateAvailable = false;
      c._availableRelease = null;
      c._availableRuntimeVersion = null;
      c._pendingCandidate = null;
      c._runtimeDownloadBytes = null;
      c._updateProgress = null;
      if (chat != null) {
        await chat.rebindAfterHostSwap();
      }
      if (c._disposed) return _RuntimeActivateOutcome.cancelled;
      final sessionLost =
          chat != null && (chat.sessionUnbound || chat.contextLost);
      c._runtimeUpdateMessage = sessionLost
          ? '已回退到运行时 ${target.version}，原会话未能恢复，本地历史仍可查看，请新建会话继续'
          : '已回退到运行时 ${target.version}';
      c._rollbackProbedAt = null;
      c._notify();
      return _RuntimeActivateOutcome.activated;
    } finally {
      chat?.unlockRuntimeSwap();
    }
  });
}

Future<void> _runtimeRefreshRollbackAvailability(
  AgentIntegrationController c, {
  bool force = false,
}) async {
  final backend = c._updateBackend;
  if (backend == null || c._disposed || c._mobileUnpairing) return;
  if (c._mode != AgentMode.embedded) return;
  if (c._runtimeStateUnconfirmed) return;
  if (c._updateBusy && !force) return;
  final now = DateTime.now();
  final last = c._rollbackProbedAt;
  if (!force &&
      last != null &&
      now.difference(last) < _runtimeRollbackProbeInterval) {
    return;
  }
  c._rollbackProbedAt = now;
  final token = c._runtimeOpSeq;
  try {
    final previous = await backend.previous();
    if (c._disposed || c._runtimeOpSeq != token) return;
    if (c._mode != AgentMode.embedded) return;
    final available = previous != null;
    if (available != c._runtimeRollbackAvailable) {
      c._runtimeRollbackAvailable = available;
      c._notify();
    }
  } catch (error) {
    if (c._disposed || c._runtimeOpSeq != token) return;
    debugPrint('读取可回退运行时失败：${_redactBackendError(c, error)}');
  }
}

// ---------------------------------------------------------------------------
// 手机配对
// ---------------------------------------------------------------------------

Future<void> _runtimeMobileStartGate(AgentIntegrationController c) async {
  final mobile = c._mobileBackend;
  if (mobile == null) return;
  if (c._mobileUnpairing) {
    c._mobilePaired = false;
    c._embeddedError = '正在解除手机伴侣配对，请稍候';
    return;
  }
  try {
    final paired = await mobile.isPaired();
    if (c._disposed) return;
    c._mobilePaired = paired;
    if (!paired) {
      c._embeddedError = '尚未与手机伴侣配对，请先输入配对码完成配对';
    }
  } catch (error) {
    if (c._disposed) return;
    // 通信失败不等同于未配对：保留既有配对状态，只提示无法确认。
    c._embeddedError =
        '无法确认手机配对状态：${_redactBackendError(c, error)}，请稍后重试';
  }
}

Future<bool> _runtimeEnsurePairedForUpdate(
  AgentIntegrationController c, {
  required bool manual,
}) async {
  final mobile = c._mobileBackend;
  if (mobile == null) return true;
  try {
    final paired = await mobile.isPaired();
    if (c._disposed) return false;
    c._mobilePaired = paired;
    if (!paired) {
      if (manual) {
        c._runtimeUpdateMessage = '尚未与手机伴侣配对，请先完成配对';
        c._notify();
      }
      return false;
    }
    return true;
  } catch (error) {
    if (!c._disposed && manual) {
      c._runtimeUpdateMessage =
          '检查手机配对状态失败：${_redactBackendError(c, error)}';
      c._notify();
    }
    return false;
  }
}

Future<void> _runtimePairMobile(
  AgentIntegrationController c,
  String code,
) async {
  final mobile = c._mobileBackend;
  if (mobile == null) {
    if (c._disposed) return;
    c._runtimeUpdateMessage = '当前设备无需手机配对';
    c._notify();
    return;
  }
  if (c._disposed || c._updateBusy || c._mobileUnpairing) return;
  final trimmed = code.trim();
  if (trimmed.isEmpty) {
    c._runtimeUpdateMessage = '请输入配对码';
    c._notify();
    return;
  }
  // 重新配对后需要按新配对重启/启动内嵌宿主：先确认对话空闲并持锁，避免打断回合。
  final chat = c._mode == AgentMode.embedded ? c._chatController : null;
  var chatLocked = false;
  if (chat != null) {
    if (!chat.tryLockForHostSwap()) {
      c._runtimeUpdateMessage =
          '当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再重新配对';
      c._notify();
      return;
    }
    chatLocked = true;
  }
  final op = _beginRuntimeOp(c);
  var paired = false;
  try {
    await mobile.pair(trimmed);
    if (_isRuntimeOpStale(c, op)) return;
    c._mobilePaired = true;
    c._runtimeStateUnconfirmed = false;
    c._runtimeUpdateMessage = '手机伴侣配对成功';
    paired = true;
    c._notify();
  } catch (error) {
    if (!_isRuntimeOpStale(c, op)) {
      // 配对失败不改写配对状态（保留原值），错误提示不得回显配对码等凭证。
      c._runtimeUpdateMessage =
          '配对失败：${_redactBackendError(c, error, secret: trimmed)}';
      c._notify();
    }
  } finally {
    _finishRuntimeOp(c, op);
  }
  try {
    if (!paired || c._disposed) return;
    // 配对成功后按需要启动/重启内嵌宿主（共用模式队列；切换锁仍由本次流程持有）。
    if (c._mode == AgentMode.embedded) {
      await c._enqueueMode(() async {
        if (c._disposed || c._mode != AgentMode.embedded) return;
        if (c._mobileUnpairing) return;
        if (c._busy || c._installingRuntime) return;
        final ready = c.embeddedHostState == AgentHostState.ready;
        c._busy = true;
        c._embeddedError = null;
        c._notify();
        try {
          await c._startEmbedded(
            restartIfReady: ready,
            chatLockHeld: true,
            coldStart: !ready,
          );
        } finally {
          c._busy = false;
          c._notify();
        }
      });
    }
  } finally {
    if (chatLocked && !c._disposed) chat!.unlockRuntimeSwap();
  }
}

Future<void> _runtimeUnpairMobile(AgentIntegrationController c) {
  return _runtimeEnqueueMode(c, () async {
    if (c._disposed) return;
    final mobile = c._mobileBackend;
    if (mobile == null) return;
    if (c._updateBusy) {
      c._runtimeUpdateMessage = '更新操作进行中，请稍后再解除配对';
      c._notify();
      return;
    }
    c._mobileUnpairing = true;
    c._updateBusy = true;
    c._runtimeUpdateMessage = null;
    c._notify();
    try {
      // 1. 先停止内嵌宿主并取消在途更新/自动重试，确保解除后不再重连。
      await c._leaveEmbedded();
      if (c._disposed) return;
      c._updateBusy = true;
      // 2. 解除配对；配对码不会被保存到普通设置，也不会回显。
      await mobile.unpair();
      if (c._disposed) return;
      c._mobilePaired = false;
      c._currentRuntimeVersion = null;
      c._runtimeUpdateAvailable = false;
      c._availableRelease = null;
      c._availableRuntimeVersion = null;
      c._pendingCandidate = null;
      c._runtimeDownloadBytes = null;
      c._updateProgress = null;
      c._suppressedAutoVersions.clear();
      await _runtimePersistSuppressed(c);
      if (c._disposed) return;
      c._embeddedError = '已解除配对，请重新输入配对码配对后再启动内嵌 Agent';
      c._runtimeUpdateMessage = '已解除手机伴侣配对';
    } catch (error) {
      if (!c._disposed) {
        c._runtimeUpdateMessage =
            '解除配对失败：${_redactBackendError(c, error)}';
        c._embeddedError = '内嵌 Agent 已停止；解除配对失败，请重试解除配对';
        try {
          c._mobilePaired = await mobile.isPaired();
        } catch (_) {
          // 保持原值。
        }
      }
    } finally {
      c._mobileUnpairing = false;
      if (!c._disposed) {
        c._updateBusy = false;
        c._notify();
      }
    }
  });
}

// ---------------------------------------------------------------------------
// 宿主就绪 / 离开 / 释放钩子
// ---------------------------------------------------------------------------

Future<void> _runtimeUpdateOnHostReady(
  AgentIntegrationController c,
  ResolvedRuntime runtime,
) async {
  if (c._disposed || c._runtimeStateUnconfirmed) return;
  try {
    final backend = c._updateBackend;
    if (backend == null) return;
    var changed = false;
    if (c._currentRuntimeVersion != runtime.version) {
      c._currentRuntimeVersion = runtime.version;
      changed = true;
    }
    if (c._mobileBackend != null && !c._mobilePaired) {
      // 能成功启动说明手机伴侣配对有效。
      c._mobilePaired = true;
      changed = true;
    }
    if (changed) c._notify();
    await _runtimeRefreshRollbackAvailability(c);
    if (c._disposed) return;
    if (c._mode != AgentMode.embedded) return;
    // 每 24 小时首次进入内嵌：异步查询提示，不阻塞启动。
    if (c._runtimeUpdatePolicy != RuntimeUpdatePolicy.manual) {
      if (_isCheckDue(c)) {
        unawaited(_runtimeBackgroundCheckOnEnter(c));
      } else if (c._runtimeUpdatePolicy == RuntimeUpdatePolicy.automatic) {
        final release = c._availableRelease;
        if (release != null && !_isAutoSuppressed(c, release.runtimeVersion)) {
          _runtimeScheduleAutoApply(c, release.runtimeVersion);
        }
      }
    }
  } catch (error) {
    debugPrint('刷新运行时更新状态失败：${_redactBackendError(c, error)}');
  }
}

void _runtimeUpdateOnLeaveEmbedded(AgentIntegrationController c) {
  // 使在途 check/stage/激活失效，避免离开后继续改状态或重试。
  c._runtimeOpSeq++;
  if (!c._mobileUnpairing) {
    c._updateBusy = false;
  }
  c._updateProgress = null;
  c._runtimeDownloadBytes = null;
  c._pendingCandidate = null;
  c._runtimeStateUnconfirmed = false;
  c._autoApplyPending = false;
  c._rollbackProbedAt = null;
  c._runtimeRollbackAvailable = false;
  _runtimeCancelAutoWait(c);
  if (!c._disposed) c._notify();
}

void _runtimeUpdateOnDispose(AgentIntegrationController c) {
  c._runtimeOpSeq++;
  c._autoApplyPending = false;
  _runtimeCancelAutoWait(c);
}

Future<void> _runtimeScheduleAutoApplyWithRefresh(
  AgentIntegrationController c,
  String version,
) async {
  final outcome = await _runtimeAutoApplyImpl(c, version);
  if (outcome == _RuntimeApplyOutcome.activated && !c._disposed) {
    await _runtimeRefreshRollbackAvailability(c, force: true);
  }
}

void _runtimeScheduleAutoApply(
  AgentIntegrationController c,
  String version,
) {
  if (c._disposed || c._webShutdownRequested || c._autoApplyPending) return;
  if (c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic) return;
  if (_isAutoSuppressed(c, version)) return;
  c._autoApplyPending = true;
  unawaited(
    _runtimeScheduleAutoApplyWithRefresh(c, version)
        .catchError((Object error, StackTrace stack) {
      debugPrint('自动更新运行时失败：${_redactBackendError(c, error)}');
    }).whenComplete(() {
      c._autoApplyPending = false;
    }),
  );
}

Future<_RuntimeApplyOutcome> _runtimeAutoApplyImpl(
  AgentIntegrationController c,
  String version,
) async {
  while (!c._disposed && !c._webShutdownRequested) {
    if (c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic) {
      return _RuntimeApplyOutcome.cancelled;
    }
    if (_isAutoSuppressed(c, version)) return _RuntimeApplyOutcome.cancelled;
    if (c._mode != AgentMode.embedded) return _RuntimeApplyOutcome.cancelled;
    if (c._mobileUnpairing) return _RuntimeApplyOutcome.cancelled;
    final release = c._availableRelease;
    if (release == null || release.runtimeVersion != version) {
      return _RuntimeApplyOutcome.cancelled;
    }
    // 首装/启动或其它模式操作进行中：自动更新不抢跑，等待其结束。
    if (c._updateBusy || c._busy || c._installingRuntime) {
      await Future<void>.delayed(_runtimeBusyRetryDelay);
      continue;
    }
    return _runtimeApplyReleaseImpl(c, automatic: true);
  }
  return _RuntimeApplyOutcome.cancelled;
}

Future<bool> _runtimeWaitForChatIdle(AgentIntegrationController c) {
  final chat = c._chatController;
  bool unavailable() =>
      c._disposed || c._webShutdownRequested || c._mode != AgentMode.embedded;
  if (unavailable()) {
    return Future<bool>.value(false);
  }
  if (chat == null) return Future<bool>.value(true);
  if (chat.isIdleForRuntimeSwap) return Future<bool>.value(true);
  _runtimeCancelAutoWait(c);
  final completer = Completer<bool>();
  c._autoWaitCancel = completer;
  late void Function() listener;
  void cleanup() {
    chat.removeListener(listener);
    if (identical(c._autoWaitCancel, completer)) c._autoWaitCancel = null;
  }

  listener = () {
    if (completer.isCompleted) {
      chat.removeListener(listener);
      return;
    }
    if (unavailable()) {
      cleanup();
      if (!completer.isCompleted) completer.complete(false);
      return;
    }
    if (chat.isIdleForRuntimeSwap) {
      cleanup();
      if (!completer.isCompleted) completer.complete(true);
    }
  };
  chat.addListener(listener);
  // 挂载监听后复查一次，避免错过状态变化瞬间。
  if (unavailable()) {
    cleanup();
    if (!completer.isCompleted) completer.complete(false);
  } else if (chat.isIdleForRuntimeSwap) {
    cleanup();
    if (!completer.isCompleted) completer.complete(true);
  }
  return completer.future;
}

void _runtimeCancelAutoWait(AgentIntegrationController c) {
  final waiter = c._autoWaitCancel;
  c._autoWaitCancel = null;
  if (waiter != null && !waiter.isCompleted) waiter.complete(false);
}

// ---------------------------------------------------------------------------
// 冷启动握手失败的 previous 回退
// ---------------------------------------------------------------------------

Future<_RuntimeFallbackResult?> _runtimeFallbackAfterStartFailure(
  AgentIntegrationController c, {
  required ResolvedRuntime runtime,
  required AgentHostException error,
}) async {
  final backend = c._updateBackend;
  if (backend == null || c._disposed) return null;
  if (error is RuntimeStateUnconfirmedException) return null;
  // 仅冷启动遇到明确的当前版本故障（协议不兼容 / 运行时不可用）才自动恢复；
  // 超时、hostBusy、临时离线、未知通信或配置故障不降级、不永久抑制版本。
  switch (error.code) {
    case AgentHostErrorCode.protocolIncompatible:
    case AgentHostErrorCode.runtimeUnavailable:
      break;
    default:
      return null;
  }
  if (!_isManagedRuntime(runtime)) return null;
  if (c._mobileUnpairing) return null;
  if (c._mobileBackend != null &&
      !await _runtimeEnsurePairedForUpdate(c, manual: false)) {
    return null;
  }
  if (c._disposed || c._mobileUnpairing) return null;
  final op = _beginRuntimeOp(c);
  try {
    ResolvedRuntime? previous;
    try {
      previous = await backend.previous();
    } catch (previousError) {
      if (!_isRuntimeOpStale(c, op)) {
        debugPrint(
            '冷启动回退读取上一版本失败：${_redactBackendError(c, previousError)}');
      }
      return null;
    }
    if (_isRuntimeOpStale(c, op) || previous == null) return null;
    if (previous.version == runtime.version) return null;
    if (!_isManagedRuntime(previous)) return null;
    final plan = await _runtimeBuildLaunchConfig(c, previous);
    if (_isRuntimeOpStale(c, op)) return null;
    if (plan.config == null) {
      debugPrint('冷启动回退构建配置失败：${plan.error}');
      return null;
    }
    try {
      await c.embeddedAgentHost.start(plan.config!);
    } on RuntimeStateUnconfirmedException catch (fallbackUncertain) {
      if (_isRuntimeOpStale(c, op)) return null;
      final text =
          '无法确认内嵌 Agent 运行时状态，请重新连接后重试：${_redactBackendError(c, fallbackUncertain)}';
      c._runtimeStateUnconfirmed = true;
      c._currentRuntimeVersion = null;
      c._runtimeUpdateMessage = text;
      c._embeddedError = text;
      c._chatController?.notifyHostSwapInterrupted();
      if (!c._disposed) c._notify();
      return null;
    } catch (fallbackError) {
      if (!_isRuntimeOpStale(c, op)) {
        debugPrint(
            '冷启动回退启动旧版本失败：${_redactBackendError(c, fallbackError)}');
      }
      return null;
    }
    if (_isRuntimeOpStale(c, op)) return null;
    ResolvedRuntime activePrevious = previous;
    var rolledOk = false;
    try {
      final rolled = await backend.rollback();
      if (rolled != null) activePrevious = rolled;
      rolledOk = true;
    } on RuntimeStateUnconfirmedException catch (rollbackUncertain) {
      // 旧版本已启动但默认版本切换无法确认：不声称已回退、不抑制版本，
      // 禁发旧会话，等待重试/重新连接同步。
      if (_isRuntimeOpStale(c, op)) return null;
      final text =
          '无法确认运行时切换状态，请重新连接后重试：${_redactBackendError(c, rollbackUncertain)}';
      c._runtimeStateUnconfirmed = true;
      c._currentRuntimeVersion = null;
      c._runtimeUpdateMessage = text;
      c._embeddedError = text;
      c._chatController?.notifyHostSwapInterrupted();
      if (!c._disposed) c._notify();
      return null;
    } catch (rollbackError) {
      if (!_isRuntimeOpStale(c, op)) {
        debugPrint(
            '冷启动回退切换默认版本失败：${_redactBackendError(c, rollbackError)}');
      }
    }
    if (_isRuntimeOpStale(c, op)) return null;
    final chat = c._chatController;
    if (chat != null) {
      try {
        await chat.rebindAfterHostSwap();
      } catch (rebindError) {
        debugPrint('冷启动回退后恢复会话失败：${_redactBackendError(c, rebindError)}');
      }
    }
    if (_isRuntimeOpStale(c, op)) return null;
    // 失败版本自动模式不再重试；手动检查后仍可由用户主动重试。
    await _markVersionSuppressed(c, runtime.version, 'failed');
    if (_isRuntimeOpStale(c, op)) return null;
    c._runtimeUpdateMessage =
        '新版本 ${runtime.version} 启动失败，已回退到上一版本 ${activePrevious.version} 运行；自动模式不会重试该版本';
    c._currentRuntimeVersion = activePrevious.version;
    if (rolledOk) {
      c._rollbackProbedAt = null;
      c._runtimeRollbackAvailable = true;
    } else {
      c._rollbackProbedAt = DateTime.now();
      c._runtimeRollbackAvailable = false;
    }
    c._notify();
    return _RuntimeFallbackResult(activePrevious);
  } finally {
    _finishRuntimeOp(c, op);
  }
}

// ---------------------------------------------------------------------------
// 通用工具
// ---------------------------------------------------------------------------

/// 与模式队列串行但保留返回值的入队（单次失败不毒化队列）。
Future<T> _runtimeEnqueueMode<T>(
  AgentIntegrationController c,
  Future<T> Function() action,
) {
  final result = c._modeQueue.then((_) => action());
  c._modeQueue = result.then<void>(
    (_) {},
    onError: (Object error, StackTrace stack) {},
  );
  return result;
}

int _beginRuntimeOp(AgentIntegrationController c) {
  final id = ++c._runtimeOpSeq;
  c._updateBusy = true;
  c._runtimeUpdateMessage = null;
  c._updateProgress = null;
  c._runtimeDownloadBytes = null;
  c._notify();
  return id;
}

bool _isRuntimeOpStale(AgentIntegrationController c, int id) =>
    c._disposed || c._webShutdownRequested || c._runtimeOpSeq != id;

void _finishRuntimeOp(AgentIntegrationController c, int id) {
  if (c._runtimeOpSeq == id) {
    c._updateBusy = false;
    c._updateProgress = null;
    c._runtimeDownloadBytes = null;
  }
  if (!c._disposed) c._notify();
}

/// 清掉失败/结束后的残留进度与下载字节。
///
/// 失败前最后一条进度（例如「核对依赖 33/56」）只描述失败前的瞬时状态；失败后
/// 必须清空，否则界面会继续显示旧进度，误判更新仍在进行或已部分完成。
void _runtimeClearStaleProgress(AgentIntegrationController c) {
  c._updateProgress = null;
  c._runtimeDownloadBytes = null;
}

bool _isManagedRuntime(ResolvedRuntime runtime) =>
    runtime.source == AgentRuntimeSource.downloaded &&
    runtime.verification == AgentRuntimeVerification.verified;

final RegExp _runtimeVersionPattern = RegExp(
  r'^(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})'
  r'(?:-rc\.(?:0|[1-9][0-9]{0,8}))?$',
);
final RegExp _runtimeDistributionPattern = RegExp(
  r'^(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})'
  r'(?:rc(?:0|[1-9][0-9]{0,8}))?$',
);
final RegExp _runtimeSha256Pattern = RegExp(r'^[0-9a-f]{64}$');

/// 校验更新检查返回的发行版元数据。
///
/// 桌面端与 Android 单 APK 内嵌运行时沿用 [RuntimeRelease.validate]（严格校验，
/// 含 [RuntimeRelease.androidNpm] 的 npm 包约束）；仅旧手机伴侣的运行时为
/// Android 原生制品、不映射桌面 wheel，故只校验字段自洽与安全边界。
void _runtimeValidateRelease(RuntimeRelease release, {required bool mobile}) {
  if (!mobile) {
    release.validate();
    return;
  }
  if (!_runtimeVersionPattern.hasMatch(release.runtimeVersion)) {
    throw FormatException('runtimeVersion 无效：${release.runtimeVersion}');
  }
  if (!_runtimeDistributionPattern.hasMatch(release.distributionVersion)) {
    throw FormatException(
      'distributionVersion 无效：${release.distributionVersion}',
    );
  }
  if (!_runtimeSha256Pattern.hasMatch(release.sha256)) {
    throw const FormatException('sha256 无效');
  }
  if (release.sizeBytes <= 0 ||
      release.sizeBytes > RuntimeRelease.maxArtifactSizeBytes) {
    throw const FormatException('sizeBytes 无效');
  }
  if (release.platform.trim().isEmpty || release.arch.trim().isEmpty) {
    throw const FormatException('platform/arch 无效');
  }
  final uri = release.uri;
  if (uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
    throw const FormatException('uri 无效');
  }
}

bool _isAutoSuppressed(AgentIntegrationController c, String version) =>
    c._suppressedAutoVersions.containsKey(version);

bool _isCheckDue(AgentIntegrationController c) {
  final last = c._runtimeLastChecked;
  if (last == null) return true;
  return DateTime.now().difference(last) >= _runtimeCheckInterval;
}

String _runtimeAvailableMessage(
  AgentIntegrationController c,
  RuntimeRelease release,
) {
  final current = c._currentRuntimeVersion;
  final suffix = current == null ? '' : '（当前 $current）';
  if (_isAutoSuppressed(c, release.runtimeVersion)) {
    return '发现新版本 ${release.runtimeVersion}$suffix，该版本曾失败或已回退，自动模式不会升级；可手动更新或在手动模式重试';
  }
  switch (c._runtimeUpdatePolicy) {
    case RuntimeUpdatePolicy.automatic:
      return '发现新版本 ${release.runtimeVersion}$suffix，空闲时将自动更新';
    case RuntimeUpdatePolicy.notify:
    case RuntimeUpdatePolicy.manual:
      return '发现新版本 ${release.runtimeVersion}$suffix，可手动更新';
  }
}

String _runtimeLaunchFailureText(
  AgentIntegrationController c,
  Object error,
) {
  if (error is AgentHostException) return c._launchErrorText(error);
  return _redactBackendError(c, error);
}

String _redactBackendError(
  AgentIntegrationController c,
  Object error, {
  String? secret,
}) {
  var text = c._redact(AgentIntegrationController._friendly(error));
  if (secret != null && secret.isNotEmpty) {
    text = text.split(secret).join('***');
  }
  return text;
}
