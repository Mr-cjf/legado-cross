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
  if (c._mode != AgentMode.embedded) {
    if (manual) {
      c._runtimeUpdateMessage = '请先启用内嵌 Agent 模式后再检查运行时更新';
      c._notify();
    }
    return;
  }
  if (c._mobileBackend != null) {
    final paired = await _runtimeEnsurePairedForUpdate(c, manual: manual);
    if (!paired || c._disposed || c._mode != AgentMode.embedded) return;
  }
  if (c._updateBusy || c._mobileUnpairing) return;
  if (!manual && c._runtimeUpdatePolicy == RuntimeUpdatePolicy.manual) return;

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
    c._runtimeLastChecked = DateTime.now();
    await _runtimePersistLastChecked(c);
    if (_isRuntimeOpStale(c, op)) return;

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
        c._runtimeUpdateMessage =
            '检查运行时更新失败：${_redactBackendError(c, error)}';
        return;
      }
    }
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
      c._runtimeUpdateMessage = currentVersion == null
          ? '已是最新版本'
          : '已是最新版本（$currentVersion）';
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
  if (backend == null || c._disposed) return _RuntimeApplyOutcome.cancelled;
  if (c._updateBusy || c._mobileUnpairing) return _RuntimeApplyOutcome.cancelled;
  if (c._mode != AgentMode.embedded) {
    c._runtimeUpdateMessage = '请先启用内嵌 Agent 模式后再更新运行时';
    c._notify();
    return _RuntimeApplyOutcome.cancelled;
  }
  if (c._mobileBackend != null) {
    final paired = await _runtimeEnsurePairedForUpdate(c, manual: true);
    if (!paired || c._disposed || c._updateBusy || c._mobileUnpairing) {
      return _RuntimeApplyOutcome.cancelled;
    }
    if (c._mode != AgentMode.embedded) {
      c._runtimeUpdateMessage = '请先启用内嵌 Agent 模式后再更新运行时';
      c._notify();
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
  if (backend == null || c._disposed) return _RuntimeApplyOutcome.cancelled;
  final release = c._availableRelease;
  if (release == null) return _RuntimeApplyOutcome.cancelled;
  if (automatic &&
      (c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic ||
          _isAutoSuppressed(c, release.runtimeVersion))) {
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
          c._runtimeUpdateMessage =
              '下载运行时更新失败：${c._runtimeErrorText(error)}';
        }
        return _RuntimeApplyOutcome.failed;
      } catch (error) {
        if (!_isRuntimeOpStale(c, op)) {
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

    // 2. 空闲检查与激活：自动模式等待空闲后重试；手动未空闲明确提示。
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
            c._runtimeUpdateMessage =
                '当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再应用更新';
            c._notify();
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

Future<_RuntimeActivateOutcome> _runtimeActivateOnQueue(
  AgentIntegrationController c, {
  required int op,
  required ResolvedRuntime current,
  required RuntimeRelease release,
  required ResolvedRuntime candidate,
  required bool automatic,
}) {
  return _runtimeEnqueueMode(c, () async {
    if (_isRuntimeOpStale(c, op)) return _RuntimeActivateOutcome.cancelled;
    if (c._disposed || c._mode != AgentMode.embedded) {
      return _RuntimeActivateOutcome.cancelled;
    }
    if (automatic && c._runtimeUpdatePolicy != RuntimeUpdatePolicy.automatic) {
      return _RuntimeActivateOutcome.cancelled;
    }
    // 队列内二次空闲检查：正在进行的模式操作/安装/其他更新不抢占。
    if (c._busy || c._installingRuntime || c._mobileUnpairing) {
      return _RuntimeActivateOutcome.notIdle;
    }
    if (c.embeddedHostState != AgentHostState.ready) {
      c._runtimeUpdateMessage = '内嵌 Agent 尚未就绪，暂时无法应用更新';
      c._notify();
      return _RuntimeActivateOutcome.cancelled;
    }
    final chat = c._chatController;
    if (chat != null && !chat.tryLockForRuntimeSwap()) {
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
        final failure = _runtimeLaunchFailureText(c, error);
        final restored = await _runtimeRestoreOldHost(
          c,
          oldPlan.config!,
          chat: chat,
        );
        if (!c._disposed) {
          c._runtimeUpdateMessage =
              '新版本启动验证失败，已恢复当前版本${restored ? '和原会话' : ''}：$failure';
          await _markVersionSuppressed(c, release.runtimeVersion, 'failed');
          if (!c._disposed) c._notify();
        }
        return _RuntimeActivateOutcome.failed;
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
        final failure = _redactBackendError(c, error);
        final restored = await _runtimeRestoreOldHost(
          c,
          oldPlan.config!,
          chat: chat,
        );
        if (!c._disposed) {
          c._runtimeUpdateMessage =
              '激活新版本失败，已恢复当前版本${restored ? '和原会话' : ''}：$failure';
          await _markVersionSuppressed(c, release.runtimeVersion, 'failed');
          if (!c._disposed) c._notify();
        }
        return _RuntimeActivateOutcome.failed;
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

Future<bool> _runtimeRestoreOldHost(
  AgentIntegrationController c,
  ResolvedAgentLaunchConfig oldConfig, {
  AgentChatController? chat,
}) async {
  try {
    await c.embeddedAgentHost.restartWithConfig(oldConfig);
    if (chat != null) await chat.rebindAfterHostSwap();
    return true;
  } catch (error) {
    debugPrint('恢复原内嵌 Agent 实例失败：${_redactBackendError(c, error)}');
    if (chat != null && !c._disposed) {
      try {
        await chat.rebindAfterHostSwap();
      } catch (rebindError) {
        debugPrint('恢复原会话失败：${_redactBackendError(c, rebindError)}');
      }
    }
    return false;
  }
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
      hostConfig.model.credentialRef,
    ))?.value;
    if (c._mobileBackend != null &&
        hostConfig.model.credentialRef !=
            AgentModelConfig.defaultCredentialRef &&
        apiKey != null &&
        apiKey.trim().isNotEmpty) {
      return const _RuntimeLaunchPlan.error(
        '当前手机伴侣只支持默认 DEEPSEEK_API_KEY，请改用默认凭据',
      );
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
  if (backend == null || c._disposed) return;
  if (c._updateBusy || c._mobileUnpairing) return;
  if (c._mode != AgentMode.embedded) {
    c._runtimeUpdateMessage = '请先启用内嵌 Agent 模式后再回退运行时';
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
    if (_isRuntimeOpStale(c, op) || c._disposed || c._mode != AgentMode.embedded) {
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
      c._runtimeUpdateMessage = '当前对话或会话切换尚未空闲，请空闲后再回退运行时';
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
        final failure = _runtimeLaunchFailureText(c, error);
        final restored = await _runtimeRestoreOldHost(
          c,
          oldPlan.config!,
          chat: chat,
        );
        if (!c._disposed) {
          c._runtimeUpdateMessage =
              '回退运行时启动失败，已恢复当前版本${restored ? '和原会话' : ''}：$failure';
          c._notify();
        }
        return _RuntimeActivateOutcome.failed;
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
        final failure = _redactBackendError(c, error);
        final restored = await _runtimeRestoreOldHost(
          c,
          oldPlan.config!,
          chat: chat,
        );
        if (!c._disposed) {
          c._runtimeUpdateMessage =
              '回退运行时失败，已恢复当前版本${restored ? '和原会话' : ''}：$failure';
          c._notify();
        }
        return _RuntimeActivateOutcome.failed;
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
      c._runtimeUpdateMessage = '已回退到运行时 ${target.version}';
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
    c._mobilePaired = false;
    c._embeddedError = '检查手机配对状态失败：${_redactBackendError(c, error)}';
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
  final op = _beginRuntimeOp(c);
  var paired = false;
  try {
    await mobile.pair(trimmed);
    if (_isRuntimeOpStale(c, op)) return;
    c._mobilePaired = true;
    c._runtimeUpdateMessage = '手机伴侣配对成功';
    paired = true;
    c._notify();
  } catch (error) {
    if (_isRuntimeOpStale(c, op)) return;
    try {
      c._mobilePaired = await mobile.isPaired();
    } catch (_) {
      // 配对状态读取失败时保留原值，错误文案已提示。
    }
    if (!_isRuntimeOpStale(c, op)) {
      // 错误提示不得回显配对码等凭证。
      c._runtimeUpdateMessage =
          '配对失败：${_redactBackendError(c, error, secret: trimmed)}';
      c._notify();
    }
  } finally {
    _finishRuntimeOp(c, op);
  }
  if (!paired || c._disposed) return;
  // 配对成功后若处于内嵌模式且宿主尚未启动，自动引导内嵌启动（共用模式队列）。
  if (c._mode == AgentMode.embedded &&
      c.embeddedHostState != AgentHostState.ready) {
    await c._enqueueMode(() async {
      if (c._disposed || c._mode != AgentMode.embedded) return;
      if (c.embeddedHostState == AgentHostState.ready) return;
      if (c._busy || c._installingRuntime || c._mobileUnpairing) return;
      c._busy = true;
      c._embeddedError = null;
      c._notify();
      try {
        await c._startEmbedded();
      } finally {
        c._busy = false;
        c._notify();
      }
    });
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
  if (c._disposed) return;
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
  if (c._disposed || c._autoApplyPending) return;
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
  while (!c._disposed) {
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
    if (c._updateBusy) {
      await Future<void>.delayed(_runtimeBusyRetryDelay);
      continue;
    }
    return _runtimeApplyReleaseImpl(c, automatic: true);
  }
  return _RuntimeApplyOutcome.cancelled;
}

Future<bool> _runtimeWaitForChatIdle(AgentIntegrationController c) {
  final chat = c._chatController;
  if (c._disposed || c._mode != AgentMode.embedded) {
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
    if (c._disposed || c._mode != AgentMode.embedded) {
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
  if (c._disposed || c._mode != AgentMode.embedded) {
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

Future<ResolvedRuntime?> _runtimeFallbackAfterStartFailure(
  AgentIntegrationController c, {
  required ResolvedRuntime runtime,
  required AgentHostException error,
}) async {
  final backend = c._updateBackend;
  if (backend == null || c._disposed) return null;
  if (!_isManagedRuntime(runtime)) return null;
  switch (error.code) {
    case AgentHostErrorCode.invalidConfig:
    case AgentHostErrorCode.invalidArgument:
    case AgentHostErrorCode.hostClosed:
      return null;
    default:
      break;
  }
  if (c._mobileUnpairing) return null;
  if (c._mobileBackend != null &&
      !await _runtimeEnsurePairedForUpdate(c, manual: false)) {
    return null;
  }
  if (c._disposed || c._mobileUnpairing) return null;
  ResolvedRuntime? previous;
  try {
    previous = await backend.previous();
  } catch (previousError) {
    debugPrint('冷启动回退读取上一版本失败：${_redactBackendError(c, previousError)}');
    return null;
  }
  if (c._disposed || previous == null) return null;
  if (previous.version == runtime.version) return null;
  if (!_isManagedRuntime(previous)) return null;
  final plan = await _runtimeBuildLaunchConfig(c, previous);
  if (plan.config == null) {
    debugPrint('冷启动回退构建配置失败：${plan.error}');
    return null;
  }
  try {
    await c.embeddedAgentHost.start(plan.config!);
  } catch (fallbackError) {
    debugPrint('冷启动回退启动旧版本失败：${_redactBackendError(c, fallbackError)}');
    return null;
  }
  if (c._disposed) return null;
  ResolvedRuntime activePrevious = previous;
  var rolledOk = false;
  try {
    final rolled = await backend.rollback();
    if (rolled != null) activePrevious = rolled;
    rolledOk = true;
  } catch (rollbackError) {
    debugPrint('冷启动回退切换默认版本失败：${_redactBackendError(c, rollbackError)}');
  }
  if (c._disposed) return null;
  final chat = c._chatController;
  if (chat != null) {
    try {
      await chat.rebindAfterHostSwap();
    } catch (rebindError) {
      debugPrint('冷启动回退后恢复会话失败：${_redactBackendError(c, rebindError)}');
    }
  }
  if (c._disposed) return null;
  // 失败版本自动模式不再重试；手动检查后仍可由用户主动重试。
  await _markVersionSuppressed(c, runtime.version, 'failed');
  if (c._disposed) return null;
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
  return activePrevious;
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
    c._disposed || c._runtimeOpSeq != id;

void _finishRuntimeOp(AgentIntegrationController c, int id) {
  if (c._runtimeOpSeq == id) {
    c._updateBusy = false;
    c._updateProgress = null;
  }
  if (!c._disposed) c._notify();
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
/// 桌面端沿用 [RuntimeRelease.validate]（官方 PyPI wheel 约束）；手机伴侣的
/// 运行时为 Android 原生制品，不映射桌面 wheel，故只校验字段自洽与安全边界。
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
