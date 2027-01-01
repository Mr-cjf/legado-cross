'use strict';

/* 09a-settings-tasks.js
 * 设置 · Agent 下载安装 与 应用更新：两个互不共享实例的离线任务状态模型。
 *
 * 约束：
 *   1. 不联网：没有任何网络请求、定时器轮询或系统调用，版本、体积、进度、失败原因都是演示数据。
 *   2. 不操作 DOM：本文件不读不写任何 DOM 节点，也不注册事件、不管理焦点；渲染与键盘交互在 09b-settings.js。
 *   3. 两个任务互相独立：agent 与 app 各自持有状态、进度、失败原因和操作锁，任何一个任务的变化不影响另一个。
 *   4. 全部外部输入走调用方显式回传（advance / verifyResult / permissionResult / installResult 等），便于离线评审。
 *
 * 职责：状态、进度（0..1 或 'unknown' 不定进度）、可执行动作、状态迁移、演示预设。
 * 依赖：无。经典脚本（非 ES module），顶层只导出 window.ModuSettingsTasks。
 */

(function (global) {
  'use strict';

  /* ===================== 1. 状态、阶段与动作文案 ===================== */

  const UNKNOWN = 'unknown';

  /* Agent 下载安装：未安装 → 可安装 → 下载中 → 校验中 → 下载完成 → 需要权限 → 安装中 → 已就绪 / 可更新；另有回退确认与失败。 */
  const AGENT_STATES = [
    'uninstalled',
    'installable',
    'downloading',
    'verifying',
    'downloaded',
    'permission',
    'installing',
    'ready',
    'updatable',
    'rollback',
    'failed'
  ];

  /* 应用更新：待检查 → 可更新 → 下载中 → 校验中 → 下载完成 → 需要权限 → 安装中 → 已是最新版；另有失败。 */
  const APP_STATES = ['idle', 'update', 'downloading', 'verifying', 'complete', 'permission', 'installing', 'latest', 'failed'];

  const AGENT_STATE_LABELS = {
    uninstalled: '未安装',
    installable: '可安装',
    downloading: '下载中',
    verifying: '校验中',
    downloaded: '下载完成',
    permission: '需要权限',
    installing: '安装中',
    ready: '已就绪',
    updatable: '已就绪 · 可更新',
    rollback: '回退确认',
    failed: '失败'
  };

  const APP_STATE_LABELS = {
    idle: '待检查',
    update: '可更新',
    downloading: '下载中',
    verifying: '校验中',
    complete: '下载完成',
    permission: '需要权限',
    installing: '安装中',
    latest: '已是最新版',
    failed: '失败'
  };

  /* 阶段文字：进度不定时仍能说明卡在哪一步。 */
  const STAGE_NOTES = {
    uninstalled: '等待检查安装条件',
    installable: '可下载并安装',
    downloading: '正在下载',
    verifying: '正在校验安装包',
    downloaded: '安装包已校验通过，可继续安装',
    permission: '等待系统安装权限',
    installing: '正在安装',
    ready: '运行时已就绪',
    updatable: '运行时已就绪，发现新版本',
    rollback: '等待回退确认',
    idle: '可检查应用更新',
    update: '发现新版本',
    complete: '更新包已校验通过，可安装',
    latest: '应用已是最新版',
    failed: '任务已停止，等待重试或取消'
  };

  /* 操作锁原因：锁住重复下载、切换模式与安装中的二次操作。 */
  const AGENT_LOCK_REASONS = {
    downloading: '正在下载，不能重复下载或切换模式',
    verifying: '正在校验安装包，下载按钮不可点',
    downloaded: '安装包已验证，正在继续安装流程',
    installing: '正在安装，不能重复操作',
    rollback: '等待回退确认，暂不能执行其他操作'
  };

  const APP_LOCK_REASONS = {
    downloading: '正在下载更新，不能重复下载',
    verifying: '正在校验更新包',
    complete: '更新包已就绪，等待安装',
    installing: '正在安装更新，不能重复操作'
  };

  /* 按钮动作表：只列当前状态下可点的动作。系统回调（advance / verifyResult / permissionResult / installResult）不在此表。 */
  const AGENT_ACTIONS = {
    uninstalled: ['check'],
    installable: ['download'],
    downloading: ['cancel'],
    verifying: [],
    downloaded: ['install'],
    permission: ['requestPermission'],
    installing: [],
    ready: ['checkUpdate'],
    updatable: ['download'],
    rollback: ['confirmRollback', 'cancelRollback'],
    failed: ['retry', 'cancel']
  };

  const APP_ACTIONS = {
    idle: ['checkUpdate'],
    update: ['download'],
    downloading: ['cancel'],
    verifying: [],
    complete: ['install'],
    permission: ['requestPermission'],
    installing: [],
    latest: ['checkUpdate'],
    failed: ['retry', 'cancel']
  };

  /* ===================== 2. 演示数据（离线样例，不代表真实设备） ===================== */

  const AGENT_DEMO = {
    targetVersion: '1.2.0',
    currentVersion: '1.1.0',
    baseVersion: '0.9.4',
    packageBytes: 88752128,
    downloadedBytes: 45219840,
    partialBytes: 12582912,
    hasUpdate: true
  };

  const APP_DEMO = {
    targetVersion: '3.9.0',
    currentVersion: '3.8.12',
    packageBytes: 44355174,
    downloadedBytes: 18874368,
    partialBytes: 6291456,
    hasUpdate: true
  };

  /* ===================== 3. 通用工具 ===================== */

  function clamp01(value) {
    if (typeof value !== 'number' || !Number.isFinite(value)) return 0;
    if (value <= 0) return 0;
    if (value >= 1) return 1;
    return value;
  }

  /** 下载进度：总量已知返回 0..1，总量未知返回 'unknown'（界面用不定进度）。 */
  function bytesProgress(bytes) {
    if (!bytes || typeof bytes.total !== 'number' || !Number.isFinite(bytes.total) || bytes.total <= 0) return UNKNOWN;
    return clamp01(Math.max(0, bytes.downloaded || 0) / bytes.total);
  }

  function emptyBytes() {
    return { downloaded: 0, total: null };
  }

  function copyBytes(bytes) {
    const source = bytes || {};
    return {
      downloaded: typeof source.downloaded === 'number' ? source.downloaded : 0,
      total: typeof source.total === 'number' ? source.total : null
    };
  }

  function formatBytes(count) {
    if (typeof count !== 'number' || !Number.isFinite(count) || count < 0) return '未知体积';
    const megabyte = 1024 * 1024;
    if (count >= megabyte * 100) return Math.round(count / megabyte) + ' MB';
    return (count / megabyte).toFixed(1) + ' MB';
  }

  function makeFailure(stage, code, message, retryable) {
    return {
      stage: stage,
      code: code,
      message: message,
      retryable: retryable !== false
    };
  }

  function copyFailure(failure) {
    if (!failure) return null;
    return makeFailure(failure.stage, failure.code, failure.message, failure.retryable);
  }

  function isLockedState(reasons, state) {
    return Object.prototype.hasOwnProperty.call(reasons, state);
  }

  function removeFrom(list, item) {
    const index = list.indexOf(item);
    if (index >= 0) list.splice(index, 1);
    return list;
  }

  function rejectAction(task, action) {
    const lock = task.lock;
    if (lock && lock.locked) {
      return { ok: false, action: action, reason: 'locked', message: lock.reason };
    }
    return { ok: false, action: action, reason: 'unavailable', message: '当前状态下不能执行该操作' };
  }

  function createEmitter() {
    let listeners = [];
    return {
      subscribe: function subscribe(listener) {
        if (typeof listener !== 'function') return function noop() {};
        listeners.push(listener);
        return function unsubscribe() {
          const index = listeners.indexOf(listener);
          if (index >= 0) listeners.splice(index, 1);
        };
      },
      emit: function emit(model) {
        /* 监听器抛错不能影响任务模型本身，也不能打断其他监听器。 */
        listeners.slice().forEach(function notifyOne(listener) {
          try {
            listener(model);
          } catch (error) {
            /* 忽略渲染层的异常 */
          }
        });
      },
      clear: function clear() {
        listeners = [];
      }
    };
  }

  /* ===================== 4. Agent 下载安装任务 ===================== */

  function createAgentTask(options) {
    const config = Object.assign(
      {
        cancelSupported: true,
        preset: '',
        requiresPermission: false
      },
      options || {}
    );
    const emitter = createEmitter();

    const task = {
      kind: 'agent',
      state: 'installable',
      stateLabel: AGENT_STATE_LABELS.installable,
      phase: STAGE_NOTES.installable,
      /* 0..1 或 'unknown'：总量未知与校验、授权、安装阶段都是不定进度。 */
      progress: UNKNOWN,
      indeterminate: true,
      bytes: emptyBytes(),
      totalKnown: false,
      failure: null,
      rollback: null,
      permissionDenied: false,
      permissionGranted: false,
      permissionRequests: 0,
      installAttempts: 0,
      packageValid: false,
      requiresPermission: config.requiresPermission === true,
      capabilities: { cancel: config.cancelSupported !== false },
      versions: { current: null, base: null, target: AGENT_DEMO.targetVersion },
      lock: { locked: false, reason: '' },
      focus: null,
      announcement: ''
    };

    function progressOf() {
      switch (task.state) {
        case 'downloading':
          return bytesProgress(task.bytes);
        case 'downloaded':
          return 1;
        case 'failed':
          if (task.failure && task.failure.stage === 'download') return bytesProgress(task.bytes);
          return UNKNOWN;
        default:
          return UNKNOWN;
      }
    }

    function sync() {
      task.stateLabel = AGENT_STATE_LABELS[task.state] || task.state;
      task.phase = STAGE_NOTES[task.state] || '';
      task.progress = progressOf();
      task.indeterminate = task.progress === UNKNOWN;
      task.totalKnown =
        typeof task.bytes.total === 'number' && Number.isFinite(task.bytes.total) && task.bytes.total > 0;
      task.lock = isLockedState(AGENT_LOCK_REASONS, task.state)
        ? { locked: true, reason: AGENT_LOCK_REASONS[task.state] }
        : { locked: false, reason: '' };
      /* 回退确认默认聚焦「取消」，Esc 或回车都不会改版本。 */
      task.focus = task.state === 'rollback' ? 'cancel' : null;
      task.announcement = task.stateLabel + (task.failure ? '：' + task.failure.message : '');
    }

    function emit() {
      sync();
      emitter.emit(task);
    }

    function move(nextState) {
      task.state = nextState;
      emit();
    }

    function availableActions() {
      const list = (AGENT_ACTIONS[task.state] || []).slice();
      if ((task.state === 'ready' || task.state === 'updatable') && task.versions.base) {
        list.push('requestRollback');
      }
      if (task.state === 'downloading' && !task.capabilities.cancel) {
        removeFrom(list, 'cancel');
      }
      if (task.state === 'failed' && task.failure && task.failure.retryable === false) {
        removeFrom(list, 'retry');
      }
      return list;
    }

    function actionLabel(action) {
      switch (action) {
        case 'check':
          return '检查安装条件';
        case 'download':
          return task.state === 'updatable' ? '下载并更新' : '下载并安装';
        case 'cancel':
          return task.state === 'failed' ? '稍后再说' : '取消下载';
        case 'install':
          return task.state === 'failed' ? '重试安装' : '继续安装';
        case 'requestPermission':
          return task.permissionDenied ? '重新请求权限' : '去系统设置';
        case 'retry':
          return agentRetryLabel();
        case 'checkUpdate':
          return '检查运行时更新';
        case 'requestRollback':
          return '回退版本';
        case 'confirmRollback':
          return '确认回退';
        case 'cancelRollback':
          return '取消';
        default:
          return action;
      }
    }

    function agentRetryLabel() {
      const stage = task.failure ? task.failure.stage : '';
      if (stage === 'download') return '重试下载';
      if (stage === 'verify') return '重新下载';
      if (stage === 'install') return '重试安装';
      if (stage === 'rollback') return '重新回退';
      if (stage === 'space') return '重新检查';
      return '重试';
    }

    function availableActionDetails() {
      return availableActions().map(function toDetail(action) {
        return { action: action, label: actionLabel(action) };
      });
    }

    /* ---------- 迁移：检查与下载 ---------- */

    function check(payload) {
      const data = payload || {};
      if (data.supported === false) {
        task.failure = makeFailure(
          'platform',
          typeof data.code === 'string' ? data.code : 'unsupported',
          data.message || '当前平台不支持内嵌运行时，请改用外接',
          false
        );
        task.state = 'failed';
        emit();
        return { ok: true, action: 'check', state: task.state, failure: task.failure };
      }
      if (
        typeof data.freeBytes === 'number' &&
        typeof data.requiredBytes === 'number' &&
        data.freeBytes < data.requiredBytes
      ) {
        task.failure = makeFailure('space', 'space', '存储空间不足，请先释放空间后重试', true);
        task.state = 'failed';
        emit();
        return { ok: true, action: 'check', state: task.state, failure: task.failure };
      }
      task.failure = null;
      task.versions.current = null;
      task.versions.base = null;
      move('installable');
      return { ok: true, action: 'check', state: task.state };
    }

    function startDownload(payload) {
      const data = payload || {};
      /* 总量未知：只累计已下载字节，进度为不定。 */
      const totalUnknown = data.totalUnknown === true || data.total === null;
      const total = totalUnknown
        ? null
        : typeof data.total === 'number' && data.total > 0
          ? data.total
          : AGENT_DEMO.packageBytes;
      task.bytes = { downloaded: 0, total: total };
      task.failure = null;
      task.permissionDenied = false;
      task.permissionGranted = false;
      task.permissionRequests = 0;
      task.packageValid = false;
      task.rollback = null;
      task.state = 'downloading';
      emit();
      return { ok: true, action: 'download', state: task.state, totalUnknown: totalUnknown };
    }

    function startVerify() {
      task.packageValid = false;
      task.state = 'verifying';
      emit();
    }

    /** 下载推进：传数字为累计已下载字节，或传 { downloaded } / { by } / { done: true }。 */
    function advance(payload) {
      if (task.state !== 'downloading') {
        return { ok: false, action: 'advance', reason: 'not-downloading', message: '当前没有进行中的下载' };
      }
      const data = typeof payload === 'number' ? { downloaded: payload } : payload || {};
      const downloaded = task.bytes.downloaded || 0;
      if (typeof data.downloaded === 'number' && data.downloaded >= 0) task.bytes.downloaded = data.downloaded;
      else if (typeof data.by === 'number' && data.by > 0) task.bytes.downloaded = downloaded + data.by;
      const finished = data.done === true || (task.bytes.total > 0 && task.bytes.downloaded >= task.bytes.total);
      if (finished) {
        if (task.bytes.total > 0) task.bytes.downloaded = task.bytes.total;
        startVerify();
        return { ok: true, action: 'advance', state: task.state };
      }
      emit();
      return { ok: true, action: 'advance', state: task.state, progress: task.progress };
    }

    function completeDownload() {
      if (task.state !== 'downloading') {
        return { ok: false, action: 'complete', reason: 'not-downloading', message: '当前没有进行中的下载' };
      }
      if (task.bytes.total > 0) task.bytes.downloaded = task.bytes.total;
      startVerify();
      return { ok: true, action: 'complete', state: task.state };
    }

    function cancel() {
      if (task.state === 'downloading') {
        if (!task.capabilities.cancel) {
          return { ok: false, action: 'cancel', reason: 'unsupported', message: '服务不支持取消下载' };
        }
        const back = task.versions.current ? 'updatable' : 'installable';
        task.bytes = emptyBytes();
        task.failure = null;
        task.packageValid = false;
        move(back);
        return { ok: true, action: 'cancel', state: task.state };
      }
      if (task.state === 'failed') {
        const stage = task.failure ? task.failure.stage : '';
        const back = task.versions.current
          ? stage === 'rollback'
            ? 'ready'
            : 'updatable'
          : 'installable';
        task.failure = null;
        task.bytes = emptyBytes();
        task.packageValid = false;
        move(back);
        return { ok: true, action: 'cancel', state: task.state };
      }
      return { ok: false, action: 'cancel', reason: 'unavailable', message: '当前状态下不能取消' };
    }

    /* ---------- 迁移：校验 ---------- */

    /** 校验结果回传：失败时弃用坏包，允许重新下载。 */
    function verifyResult(passed) {
      if (task.state !== 'verifying') {
        return { ok: false, action: 'verify-result', reason: 'not-verifying', message: '当前没有校验中的安装包' };
      }
      if (passed) {
        task.packageValid = true;
        task.failure = null;
        task.permissionDenied = false;
        move('downloaded');
        return { ok: true, action: 'verify-result', state: task.state };
      }
      task.packageValid = false;
      task.bytes = { downloaded: 0, total: task.bytes.total };
      task.failure = makeFailure('verify', 'checksum', '安装包校验失败，已弃用该文件', true);
      task.state = 'failed';
      emit();
      return { ok: true, action: 'verify-result', state: task.state, failure: task.failure };
    }

    /* ---------- 迁移：授权与安装 ---------- */

    function startInstall(payload) {
      const data = payload || {};
      if (!task.packageValid) {
        return { ok: false, action: 'install', reason: 'no-package', message: '没有已验证的安装包，请重新下载' };
      }
      if (typeof data.requiresPermission === 'boolean') task.requiresPermission = data.requiresPermission;
      if (task.requiresPermission && !task.permissionGranted) {
        task.permissionDenied = false;
        move('permission');
        return { ok: true, action: 'install', state: task.state, needsPermission: true };
      }
      task.installAttempts += 1;
      move('installing');
      return { ok: true, action: 'install', state: task.state };
    }

    /** 发起授权请求；被拒绝后仍留在「需要权限」，可稍后再次请求。 */
    function requestPermission() {
      if (task.state !== 'permission') {
        return { ok: false, action: 'request-permission', reason: 'not-permission', message: '当前不需要安装权限' };
      }
      task.permissionRequests += 1;
      task.permissionDenied = false;
      emit();
      return { ok: true, action: 'request-permission', state: task.state, awaiting: true };
    }

    function permissionResult(granted) {
      if (task.state !== 'permission') {
        return { ok: false, action: 'permission-result', reason: 'not-permission', message: '当前没有等待中的权限请求' };
      }
      if (!granted) {
        task.permissionDenied = true;
        task.permissionGranted = false;
        emit();
        return { ok: true, action: 'permission-result', state: task.state, denied: true };
      }
      task.permissionGranted = true;
      task.permissionDenied = false;
      task.installAttempts += 1;
      move('installing');
      return { ok: true, action: 'permission-result', state: task.state };
    }

    function installResult(ok) {
      if (task.state !== 'installing') {
        return { ok: false, action: 'install-result', reason: 'not-installing', message: '当前没有安装中的任务' };
      }
      if (ok) {
        const previous = task.versions.current;
        const installed = task.versions.target;
        task.versions.current = installed;
        task.versions.base = previous && previous !== installed ? previous : null;
        task.versions.target = installed;
        task.failure = null;
        task.packageValid = false;
        task.bytes = emptyBytes();
        task.permissionGranted = false;
        move('ready');
        return { ok: true, action: 'install-result', state: task.state, version: installed };
      }
      /* 安装失败但包仍有效：允许「重试安装」。 */
      task.failure = makeFailure('install', 'install', '安装未完成，可重试安装', true);
      task.state = 'failed';
      emit();
      return { ok: true, action: 'install-result', state: task.state, failure: task.failure };
    }

    /* ---------- 迁移：更新与回退 ---------- */

    function checkUpdate(payload) {
      const data = payload || {};
      if (!task.versions.current) {
        return { ok: false, action: 'check-update', reason: 'not-ready', message: '运行时尚未就绪，无法检查更新' };
      }
      const hasUpdate = typeof data.hasUpdate === 'boolean' ? data.hasUpdate : AGENT_DEMO.hasUpdate;
      if (hasUpdate) {
        if (typeof data.target === 'string' && data.target) task.versions.target = data.target;
        move('updatable');
      } else {
        move('ready');
      }
      return { ok: true, action: 'check-update', state: task.state, hasUpdate: hasUpdate };
    }

    function requestRollback() {
      if (!task.versions.base) {
        return { ok: false, action: 'request-rollback', reason: 'no-baseline', message: '没有可回退的上一版本' };
      }
      task.rollback = {
        from: task.versions.current,
        to: task.versions.base,
        returnState: task.state,
        confirmed: false,
        /* 默认聚焦「取消」：回车或 Esc 都不会改版本。 */
        focus: 'cancel'
      };
      move('rollback');
      return { ok: true, action: 'request-rollback', state: task.state, rollback: task.rollback };
    }

    function confirmRollback(payload) {
      const data = payload || {};
      if (task.state !== 'rollback' || !task.rollback) {
        return { ok: false, action: 'confirm-rollback', reason: 'no-rollback', message: '当前没有等待确认的回退' };
      }
      if (data.failed === true) {
        /* 服务返回失败：保留当前版本，可重新回退。 */
        task.rollback = null;
        task.failure = makeFailure(
          'rollback',
          'rollback',
          typeof data.message === 'string' && data.message ? data.message : '回退未成功，当前版本保持不变',
          true
        );
        task.state = 'failed';
        emit();
        return { ok: true, action: 'confirm-rollback', state: task.state, failure: task.failure };
      }
      const target = task.rollback.to;
      const previous = task.rollback.from;
      task.versions.current = target;
      task.versions.base = null;
      task.versions.target = target;
      task.rollback = null;
      task.failure = null;
      task.bytes = emptyBytes();
      emit();
      return { ok: true, action: 'confirm-rollback', state: 'ready', previous: previous, version: target };
    }

    function cancelRollback() {
      if (task.state !== 'rollback') {
        return { ok: false, action: 'cancel-rollback', reason: 'no-rollback', message: '当前没有等待确认的回退' };
      }
      const previous = task.rollback ? task.rollback.returnState : 'ready';
      task.rollback = null;
      /* 取消不改版本，回到进入确认前的状态。 */
      move(previous === 'updatable' ? 'updatable' : 'ready');
      return { ok: true, action: 'cancel-rollback', state: task.state };
    }

    /* ---------- 迁移：失败与重试 ---------- */

    function retry() {
      if (task.state !== 'failed' || !task.failure) {
        return { ok: false, action: 'retry', reason: 'no-failure', message: '当前没有可重试的失败' };
      }
      const failure = task.failure;
      if (failure.retryable === false) {
        return { ok: false, action: 'retry', reason: 'not-retryable', message: failure.message };
      }
      task.failure = null;
      if (failure.stage === 'space') {
        move('installable');
        return { ok: true, action: 'retry', state: task.state };
      }
      if (failure.stage === 'rollback') {
        if (!task.versions.base) {
          move('ready');
          return { ok: true, action: 'retry', state: task.state };
        }
        task.rollback = {
          from: task.versions.current,
          to: task.versions.base,
          returnState: 'ready',
          confirmed: false,
          focus: 'cancel'
        };
        move('rollback');
        return { ok: true, action: 'retry', state: task.state };
      }
      if (failure.stage === 'install' && task.packageValid) {
        /* 只有仍有效的包才重试安装。 */
        task.installAttempts += 1;
        move('installing');
        return { ok: true, action: 'retry', state: task.state };
      }
      /* 下载失败与校验失败：校验失败先弃用坏包，两者都回到下载。 */
      task.packageValid = false;
      if (failure.stage === 'verify' || !(typeof task.bytes.total === 'number' && task.bytes.total > 0)) {
        task.bytes = { downloaded: 0, total: AGENT_DEMO.packageBytes };
      }
      move('downloading');
      return { ok: true, action: 'retry', state: task.state };
    }

    /* ---------- 统一动作入口 ---------- */

    function perform(action, payload) {
      const data = payload;
      if (availableActions().indexOf(action) < 0) return rejectAction(task, action);
      switch (action) {
        case 'check':
          return check(data);
        case 'download':
          return startDownload(data);
        case 'cancel':
          return cancel();
        case 'install':
          return startInstall(data);
        case 'requestPermission':
          return requestPermission();
        case 'retry':
          return retry();
        case 'checkUpdate':
          return checkUpdate(data);
        case 'requestRollback':
          return requestRollback();
        case 'confirmRollback':
          return confirmRollback(data);
        case 'cancelRollback':
          return cancelRollback();
        default:
          return { ok: false, action: action, reason: 'unknown-action', message: '未定义的操作' };
      }
    }

    /* ---------- 对外挂载 ---------- */

    function notify() {
      sync();
      return task;
    }

    function snapshot() {
      sync();
      return {
        kind: 'agent',
        state: task.state,
        stateLabel: task.stateLabel,
        phase: task.phase,
        progress: task.progress,
        indeterminate: task.indeterminate,
        bytes: copyBytes(task.bytes),
        totalKnown: task.totalKnown,
        downloadedLabel: formatBytes(task.bytes.downloaded),
        totalLabel: task.totalKnown ? formatBytes(task.bytes.total) : '总量未知',
        failure: copyFailure(task.failure),
        lock: { locked: task.lock.locked, reason: task.lock.reason },
        focus: task.focus,
        versions: {
          current: task.versions.current,
          base: task.versions.base,
          target: task.versions.target
        },
        rollback: task.rollback ? Object.assign({}, task.rollback) : null,
        permissionDenied: task.permissionDenied,
        packageValid: task.packageValid,
        actions: availableActionDetails(),
        announcement: task.announcement
      };
    }

    function reset() {
      task.state = 'installable';
      task.bytes = emptyBytes();
      task.failure = null;
      task.rollback = null;
      task.permissionDenied = false;
      task.permissionGranted = false;
      task.permissionRequests = 0;
      task.installAttempts = 0;
      task.packageValid = false;
      task.requiresPermission = config.requiresPermission === true;
      task.versions = { current: null, base: null, target: AGENT_DEMO.targetVersion };
      task.capabilities = { cancel: config.cancelSupported !== false };
      emit();
      return { ok: true, state: task.state };
    }

    task.availableActions = availableActions;
    task.availableActionDetails = availableActionDetails;
    task.actionLabel = actionLabel;
    task.perform = perform;
    task.advance = advance;
    task.completeDownload = completeDownload;
    task.verifyResult = verifyResult;
    task.permissionResult = permissionResult;
    task.installResult = installResult;
    task.subscribe = emitter.subscribe;
    task.snapshot = snapshot;
    task.notify = notify;
    task.reset = reset;
    task.applyPreset = function applyPreset(key) {
      return applyAgentPreset(task, key);
    };

    notify();
    if (config.preset) applyAgentPreset(task, config.preset);
    return task;
  }

  /* ===================== 5. 应用更新任务 ===================== */

  function createAppTask(options) {
    const config = Object.assign(
      {
        cancelSupported: true,
        preset: '',
        requiresPermission: true
      },
      options || {}
    );
    const emitter = createEmitter();

    const task = {
      kind: 'app',
      state: 'idle',
      stateLabel: APP_STATE_LABELS.idle,
      phase: STAGE_NOTES.idle,
      /* 0..1 或 'unknown'：校验、授权与安装阶段是不定进度。 */
      progress: UNKNOWN,
      indeterminate: true,
      bytes: emptyBytes(),
      totalKnown: false,
      failure: null,
      permissionDenied: false,
      permissionGranted: false,
      permissionRequests: 0,
      installAttempts: 0,
      packageValid: false,
      requiresPermission: config.requiresPermission !== false,
      awaitingInstaller: false,
      checkCount: 0,
      capabilities: { cancel: config.cancelSupported !== false },
      versions: { current: APP_DEMO.currentVersion, base: null, target: APP_DEMO.targetVersion },
      lock: { locked: false, reason: '' },
      focus: null,
      announcement: ''
    };

    function progressOf() {
      switch (task.state) {
        case 'downloading':
          return bytesProgress(task.bytes);
        case 'complete':
          return 1;
        case 'failed':
          if (task.failure && task.failure.stage === 'download') return bytesProgress(task.bytes);
          return UNKNOWN;
        default:
          return UNKNOWN;
      }
    }

    function sync() {
      task.stateLabel = APP_STATE_LABELS[task.state] || task.state;
      task.phase = STAGE_NOTES[task.state] || '';
      task.progress = progressOf();
      task.indeterminate = task.progress === UNKNOWN;
      task.totalKnown =
        typeof task.bytes.total === 'number' && Number.isFinite(task.bytes.total) && task.bytes.total > 0;
      task.lock = isLockedState(APP_LOCK_REASONS, task.state)
        ? { locked: true, reason: APP_LOCK_REASONS[task.state] }
        : { locked: false, reason: '' };
      task.focus = null;
      task.announcement = task.stateLabel + (task.failure ? '：' + task.failure.message : '');
    }

    function emit() {
      sync();
      emitter.emit(task);
    }

    function move(nextState) {
      task.state = nextState;
      emit();
    }

    function availableActions() {
      const list = (APP_ACTIONS[task.state] || []).slice();
      if (task.state === 'downloading' && !task.capabilities.cancel) {
        removeFrom(list, 'cancel');
      }
      if (task.state === 'failed' && task.failure && task.failure.retryable === false) {
        removeFrom(list, 'retry');
      }
      return list;
    }

    function actionLabel(action) {
      switch (action) {
        case 'checkUpdate':
          return '检查应用更新';
        case 'download':
          return '下载更新';
        case 'install':
          return '安装更新';
        case 'cancel':
          return task.state === 'failed' ? '稍后再说' : '取消下载';
        case 'requestPermission':
          return task.permissionDenied ? '重新请求权限' : '去系统设置';
        case 'retry':
          return appRetryLabel();
        default:
          return action;
      }
    }

    function appRetryLabel() {
      const stage = task.failure ? task.failure.stage : '';
      if (stage === 'download') return '重试下载';
      if (stage === 'verify') return '重新下载';
      if (stage === 'install') return '重试安装';
      return '重试';
    }

    function availableActionDetails() {
      return availableActions().map(function toDetail(action) {
        return { action: action, label: actionLabel(action) };
      });
    }

    /* ---------- 迁移：检查与下载 ---------- */

    function checkUpdate(payload) {
      const data = payload || {};
      task.checkCount += 1;
      task.failure = null;
      const hasUpdate = typeof data.hasUpdate === 'boolean' ? data.hasUpdate : APP_DEMO.hasUpdate;
      if (hasUpdate) {
        if (typeof data.target === 'string' && data.target) task.versions.target = data.target;
        move('update');
      } else {
        move('latest');
      }
      return { ok: true, action: 'check-update', state: task.state, hasUpdate: hasUpdate };
    }

    /** 只有「可更新」状态接受下载点击。 */
    function startDownload(payload) {
      const data = payload || {};
      const totalUnknown = data.totalUnknown === true || data.total === null;
      const total = totalUnknown
        ? null
        : typeof data.total === 'number' && data.total > 0
          ? data.total
          : APP_DEMO.packageBytes;
      task.bytes = { downloaded: 0, total: total };
      task.failure = null;
      task.packageValid = false;
      task.permissionDenied = false;
      task.permissionGranted = false;
      task.permissionRequests = 0;
      task.awaitingInstaller = false;
      task.state = 'downloading';
      emit();
      return { ok: true, action: 'download', state: task.state, totalUnknown: totalUnknown };
    }

    function startVerify() {
      task.packageValid = false;
      task.state = 'verifying';
      emit();
    }

    function advance(payload) {
      if (task.state !== 'downloading') {
        return { ok: false, action: 'advance', reason: 'not-downloading', message: '当前没有进行中的下载' };
      }
      const data = typeof payload === 'number' ? { downloaded: payload } : payload || {};
      const downloaded = task.bytes.downloaded || 0;
      if (typeof data.downloaded === 'number' && data.downloaded >= 0) task.bytes.downloaded = data.downloaded;
      else if (typeof data.by === 'number' && data.by > 0) task.bytes.downloaded = downloaded + data.by;
      const finished = data.done === true || (task.bytes.total > 0 && task.bytes.downloaded >= task.bytes.total);
      if (finished) {
        if (task.bytes.total > 0) task.bytes.downloaded = task.bytes.total;
        startVerify();
        return { ok: true, action: 'advance', state: task.state };
      }
      emit();
      return { ok: true, action: 'advance', state: task.state, progress: task.progress };
    }

    function completeDownload() {
      if (task.state !== 'downloading') {
        return { ok: false, action: 'complete', reason: 'not-downloading', message: '当前没有进行中的下载' };
      }
      if (task.bytes.total > 0) task.bytes.downloaded = task.bytes.total;
      startVerify();
      return { ok: true, action: 'complete', state: task.state };
    }

    function cancel() {
      if (task.state === 'downloading') {
        if (!task.capabilities.cancel) {
          return { ok: false, action: 'cancel', reason: 'unsupported', message: '服务不支持取消下载' };
        }
        task.bytes = emptyBytes();
        task.failure = null;
        move('update');
        return { ok: true, action: 'cancel', state: task.state };
      }
      if (task.state === 'failed') {
        task.failure = null;
        task.bytes = emptyBytes();
        task.packageValid = false;
        move('update');
        return { ok: true, action: 'cancel', state: task.state };
      }
      return { ok: false, action: 'cancel', reason: 'unavailable', message: '当前状态下不能取消' };
    }

    /* ---------- 迁移：校验 ---------- */

    function verifyResult(passed) {
      if (task.state !== 'verifying') {
        return { ok: false, action: 'verify-result', reason: 'not-verifying', message: '当前没有校验中的更新包' };
      }
      if (passed) {
        task.packageValid = true;
        task.failure = null;
        task.permissionDenied = false;
        move('complete');
        return { ok: true, action: 'verify-result', state: task.state };
      }
      task.packageValid = false;
      task.bytes = { downloaded: 0, total: task.bytes.total };
      task.failure = makeFailure('verify', 'checksum', '更新包校验失败，已弃用该文件', true);
      task.state = 'failed';
      emit();
      return { ok: true, action: 'verify-result', state: task.state, failure: task.failure };
    }

    /* ---------- 迁移：授权与安装 ---------- */

    function startInstall(payload) {
      const data = payload || {};
      if (!task.packageValid) {
        return { ok: false, action: 'install', reason: 'no-package', message: '没有已验证的更新包，请重新下载' };
      }
      if (typeof data.requiresPermission === 'boolean') task.requiresPermission = data.requiresPermission;
      if (task.requiresPermission && !task.permissionGranted) {
        task.permissionDenied = false;
        move('permission');
        return { ok: true, action: 'install', state: task.state, needsPermission: true };
      }
      task.installAttempts += 1;
      task.awaitingInstaller = true;
      move('installing');
      return { ok: true, action: 'install', state: task.state };
    }

    function requestPermission() {
      if (task.state !== 'permission') {
        return { ok: false, action: 'request-permission', reason: 'not-permission', message: '当前不需要安装权限' };
      }
      task.permissionRequests += 1;
      task.permissionDenied = false;
      emit();
      return { ok: true, action: 'request-permission', state: task.state, awaiting: true };
    }

    function permissionResult(granted) {
      if (task.state !== 'permission') {
        return { ok: false, action: 'permission-result', reason: 'not-permission', message: '当前没有等待中的权限请求' };
      }
      if (!granted) {
        task.permissionDenied = true;
        task.permissionGranted = false;
        emit();
        return { ok: true, action: 'permission-result', state: task.state, denied: true };
      }
      task.permissionGranted = true;
      task.permissionDenied = false;
      task.installAttempts += 1;
      task.awaitingInstaller = true;
      move('installing');
      return { ok: true, action: 'permission-result', state: task.state };
    }

    /** 安装器回传或重启后核对版本：不能用「打开安装器」推断完成。 */
    function installResult(ok) {
      if (task.state !== 'installing') {
        return { ok: false, action: 'install-result', reason: 'not-installing', message: '当前没有安装中的更新' };
      }
      task.awaitingInstaller = false;
      if (ok) {
        const installed = task.versions.target;
        task.versions.current = installed;
        task.versions.target = installed;
        task.versions.base = null;
        task.failure = null;
        task.packageValid = false;
        task.bytes = emptyBytes();
        task.permissionGranted = false;
        move('latest');
        return { ok: true, action: 'install-result', state: task.state, version: installed };
      }
      task.failure = makeFailure('install', 'install', '安装未完成，可重试安装', true);
      task.state = 'failed';
      emit();
      return { ok: true, action: 'install-result', state: task.state, failure: task.failure };
    }

    /* ---------- 迁移：失败与重试 ---------- */

    function retry() {
      if (task.state !== 'failed' || !task.failure) {
        return { ok: false, action: 'retry', reason: 'no-failure', message: '当前没有可重试的失败' };
      }
      const failure = task.failure;
      if (failure.retryable === false) {
        return { ok: false, action: 'retry', reason: 'not-retryable', message: failure.message };
      }
      task.failure = null;
      if (failure.stage === 'install' && task.packageValid) {
        task.installAttempts += 1;
        task.awaitingInstaller = true;
        move('installing');
        return { ok: true, action: 'retry', state: task.state };
      }
      /* 下载与校验失败：弃用坏包，重新下载。 */
      task.packageValid = false;
      if (failure.stage === 'verify' || !(typeof task.bytes.total === 'number' && task.bytes.total > 0)) {
        task.bytes = { downloaded: 0, total: APP_DEMO.packageBytes };
      }
      move('downloading');
      return { ok: true, action: 'retry', state: task.state };
    }

    /* ---------- 统一动作入口 ---------- */

    function perform(action, payload) {
      const data = payload;
      if (availableActions().indexOf(action) < 0) return rejectAction(task, action);
      switch (action) {
        case 'checkUpdate':
          return checkUpdate(data);
        case 'download':
          return startDownload(data);
        case 'cancel':
          return cancel();
        case 'install':
          return startInstall(data);
        case 'requestPermission':
          return requestPermission();
        case 'retry':
          return retry();
        default:
          return { ok: false, action: action, reason: 'unknown-action', message: '未定义的操作' };
      }
    }

    /* ---------- 对外挂载 ---------- */

    function notify() {
      sync();
      return task;
    }

    function snapshot() {
      sync();
      return {
        kind: 'app',
        state: task.state,
        stateLabel: task.stateLabel,
        phase: task.phase,
        progress: task.progress,
        indeterminate: task.indeterminate,
        bytes: copyBytes(task.bytes),
        totalKnown: task.totalKnown,
        downloadedLabel: formatBytes(task.bytes.downloaded),
        totalLabel: task.totalKnown ? formatBytes(task.bytes.total) : '总量未知',
        failure: copyFailure(task.failure),
        lock: { locked: task.lock.locked, reason: task.lock.reason },
        focus: task.focus,
        versions: {
          current: task.versions.current,
          base: task.versions.base,
          target: task.versions.target
        },
        permissionDenied: task.permissionDenied,
        packageValid: task.packageValid,
        awaitingInstaller: task.awaitingInstaller,
        actions: availableActionDetails(),
        announcement: task.announcement
      };
    }

    function reset() {
      task.state = 'idle';
      task.bytes = emptyBytes();
      task.failure = null;
      task.permissionDenied = false;
      task.permissionGranted = false;
      task.permissionRequests = 0;
      task.installAttempts = 0;
      task.packageValid = false;
      task.awaitingInstaller = false;
      task.checkCount = 0;
      task.requiresPermission = config.requiresPermission !== false;
      task.versions = { current: APP_DEMO.currentVersion, base: null, target: APP_DEMO.targetVersion };
      task.capabilities = { cancel: config.cancelSupported !== false };
      emit();
      return { ok: true, state: task.state };
    }

    task.availableActions = availableActions;
    task.availableActionDetails = availableActionDetails;
    task.actionLabel = actionLabel;
    task.perform = perform;
    task.advance = advance;
    task.completeDownload = completeDownload;
    task.verifyResult = verifyResult;
    task.permissionResult = permissionResult;
    task.installResult = installResult;
    task.subscribe = emitter.subscribe;
    task.snapshot = snapshot;
    task.notify = notify;
    task.reset = reset;
    task.applyPreset = function applyPreset(key) {
      return applyAppPreset(task, key);
    };

    notify();
    if (config.preset) applyAppPreset(task, config.preset);
    return task;
  }

  /* ===================== 6. 演示预设（顶部「演示状态」用，不触发下载） ===================== */

  const AGENT_PRESETS = {
    uninstalled: {
      state: 'uninstalled',
      versions: { current: null, base: null }
    },
    installable: {
      state: 'installable',
      versions: { current: null, base: null }
    },
    downloading: {
      state: 'downloading',
      versions: { current: null, base: null },
      bytes: { downloaded: AGENT_DEMO.downloadedBytes, total: AGENT_DEMO.packageBytes }
    },
    'downloading-unknown': {
      state: 'downloading',
      versions: { current: null, base: null },
      bytes: { downloaded: AGENT_DEMO.partialBytes, total: null }
    },
    verifying: {
      state: 'verifying',
      versions: { current: null, base: null },
      bytes: { downloaded: AGENT_DEMO.packageBytes, total: AGENT_DEMO.packageBytes }
    },
    downloaded: {
      state: 'downloaded',
      versions: { current: null, base: null },
      bytes: { downloaded: AGENT_DEMO.packageBytes, total: AGENT_DEMO.packageBytes },
      packageValid: true
    },
    permission: {
      state: 'permission',
      versions: { current: null, base: null },
      bytes: { downloaded: AGENT_DEMO.packageBytes, total: AGENT_DEMO.packageBytes },
      packageValid: true,
      requiresPermission: true
    },
    installing: {
      state: 'installing',
      versions: { current: null, base: null },
      bytes: { downloaded: AGENT_DEMO.packageBytes, total: AGENT_DEMO.packageBytes },
      packageValid: true,
      requiresPermission: true,
      permissionGranted: true,
      installAttempts: 1
    },
    ready: {
      state: 'ready',
      versions: { current: AGENT_DEMO.currentVersion, base: AGENT_DEMO.baseVersion }
    },
    updatable: {
      state: 'updatable',
      versions: { current: AGENT_DEMO.currentVersion, base: AGENT_DEMO.baseVersion }
    },
    rollback: {
      state: 'rollback',
      versions: { current: AGENT_DEMO.currentVersion, base: AGENT_DEMO.baseVersion },
      rollback: {
        from: AGENT_DEMO.currentVersion,
        to: AGENT_DEMO.baseVersion,
        returnState: 'ready'
      }
    },
    'failed-download': {
      state: 'failed',
      versions: { current: null, base: null },
      bytes: { downloaded: AGENT_DEMO.downloadedBytes, total: AGENT_DEMO.packageBytes },
      failure: { stage: 'download', code: 'network', message: '网络中断，下载未完成，可重试下载', retryable: true }
    },
    'failed-verify': {
      state: 'failed',
      versions: { current: null, base: null },
      bytes: { downloaded: 0, total: AGENT_DEMO.packageBytes },
      failure: { stage: 'verify', code: 'checksum', message: '安装包校验失败，已弃用该文件', retryable: true }
    },
    'failed-install': {
      state: 'failed',
      versions: { current: null, base: null },
      bytes: { downloaded: AGENT_DEMO.packageBytes, total: AGENT_DEMO.packageBytes },
      packageValid: true,
      failure: { stage: 'install', code: 'install', message: '安装未完成，可重试安装', retryable: true }
    }
  };

  const APP_PRESETS = {
    idle: {
      state: 'idle',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion }
    },
    update: {
      state: 'update',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion }
    },
    downloading: {
      state: 'downloading',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: APP_DEMO.downloadedBytes, total: APP_DEMO.packageBytes }
    },
    'downloading-unknown': {
      state: 'downloading',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: APP_DEMO.partialBytes, total: null }
    },
    verifying: {
      state: 'verifying',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: APP_DEMO.packageBytes, total: APP_DEMO.packageBytes }
    },
    complete: {
      state: 'complete',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: APP_DEMO.packageBytes, total: APP_DEMO.packageBytes },
      packageValid: true
    },
    permission: {
      state: 'permission',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: APP_DEMO.packageBytes, total: APP_DEMO.packageBytes },
      packageValid: true,
      requiresPermission: true
    },
    installing: {
      state: 'installing',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: APP_DEMO.packageBytes, total: APP_DEMO.packageBytes },
      packageValid: true,
      requiresPermission: true,
      permissionGranted: true,
      installAttempts: 1
    },
    latest: {
      state: 'latest',
      versions: { current: APP_DEMO.targetVersion, target: APP_DEMO.targetVersion }
    },
    'failed-download': {
      state: 'failed',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: APP_DEMO.downloadedBytes, total: APP_DEMO.packageBytes },
      failure: { stage: 'download', code: 'network', message: '网络中断，更新未下载完成，可重试下载', retryable: true }
    },
    'failed-verify': {
      state: 'failed',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: 0, total: APP_DEMO.packageBytes },
      failure: { stage: 'verify', code: 'checksum', message: '更新包校验失败，已弃用该文件', retryable: true }
    },
    'failed-install': {
      state: 'failed',
      versions: { current: APP_DEMO.currentVersion, target: APP_DEMO.targetVersion },
      bytes: { downloaded: APP_DEMO.packageBytes, total: APP_DEMO.packageBytes },
      packageValid: true,
      failure: { stage: 'install', code: 'install', message: '安装未完成，可重试安装', retryable: true }
    }
  };

  function applyAgentPreset(task, key) {
    const preset = AGENT_PRESETS[key];
    if (!preset) {
      return { ok: false, action: 'preset', reason: 'unknown-preset', message: '未定义的演示状态：' + key };
    }
    task.state = preset.state;
    task.bytes = copyBytes(preset.bytes || emptyBytes());
    task.failure = copyFailure(preset.failure || null);
    task.packageValid = preset.packageValid === true;
    task.permissionDenied = preset.permissionDenied === true;
    task.permissionGranted = preset.permissionGranted === true;
    task.permissionRequests = 0;
    task.installAttempts = typeof preset.installAttempts === 'number' ? preset.installAttempts : 0;
    task.requiresPermission = preset.requiresPermission === true;
    task.versions = {
      current: null,
      base: null,
      target: AGENT_DEMO.targetVersion
    };
    if (preset.versions) {
      if (preset.versions.current !== undefined) task.versions.current = preset.versions.current;
      if (preset.versions.base !== undefined) task.versions.base = preset.versions.base;
      if (preset.versions.target !== undefined) task.versions.target = preset.versions.target;
    }
    task.rollback = preset.rollback
      ? {
          from: preset.rollback.from,
          to: preset.rollback.to,
          returnState: preset.rollback.returnState || 'ready',
          confirmed: false,
          /* 回退确认默认聚焦「取消」 */
          focus: 'cancel'
        }
      : null;
    task.notify();
    return { ok: true, action: 'preset', state: task.state, preset: key };
  }

  function applyAppPreset(task, key) {
    const preset = APP_PRESETS[key];
    if (!preset) {
      return { ok: false, action: 'preset', reason: 'unknown-preset', message: '未定义的演示状态：' + key };
    }
    task.state = preset.state;
    task.bytes = copyBytes(preset.bytes || emptyBytes());
    task.failure = copyFailure(preset.failure || null);
    task.packageValid = preset.packageValid === true;
    task.permissionDenied = preset.permissionDenied === true;
    task.permissionGranted = preset.permissionGranted === true;
    task.permissionRequests = 0;
    task.installAttempts = typeof preset.installAttempts === 'number' ? preset.installAttempts : 0;
    task.requiresPermission = preset.requiresPermission === true;
    task.awaitingInstaller = preset.state === 'installing';
    task.versions = {
      current: APP_DEMO.currentVersion,
      base: null,
      target: APP_DEMO.targetVersion
    };
    if (preset.versions) {
      if (preset.versions.current !== undefined) task.versions.current = preset.versions.current;
      if (preset.versions.base !== undefined) task.versions.base = preset.versions.base;
      if (preset.versions.target !== undefined) task.versions.target = preset.versions.target;
    }
    task.notify();
    return { ok: true, action: 'preset', state: task.state, preset: key };
  }

  /* ===================== 7. 「继续演示」驱动：只用于离线评审，从当前阶段往下走 ===================== */

  function demoAdvance(task) {
    if (!task) return { ok: false, action: 'demo-advance', reason: 'no-task', message: '缺少任务模型' };
    switch (task.state) {
      case 'downloading':
        return task.completeDownload();
      case 'verifying':
        return task.verifyResult(true);
      case 'downloaded':
      case 'complete':
        return task.perform('install');
      case 'permission':
        return task.permissionResult(true);
      case 'installing':
        return task.installResult(true);
      case 'rollback':
        return task.confirmRollback();
      default:
        return { ok: false, action: 'demo-advance', reason: 'nothing-to-advance', message: '当前阶段没有可继续的步骤' };
    }
  }

  /* ===================== 8. 导出 ===================== */

  function createSettingsTasks(options) {
    const config = options || {};
    return {
      agent: createAgentTask(config.agent),
      app: createAppTask(config.app)
    };
  }

  const defaults = createSettingsTasks();

  const api = {
    version: 1,
    /* 工厂：可创建互不影响的新任务实例 */
    create: createSettingsTasks,
    createAgentTask: createAgentTask,
    createAppTask: createAppTask,
    /* 默认两个独立任务（agent 与 app 各自持状态，互不共享实例） */
    tasks: defaults,
    agent: defaults.agent,
    app: defaults.app,
    /* 状态表与文案，供 09b-settings.js 渲染 */
    AGENT_STATES: AGENT_STATES.slice(),
    APP_STATES: APP_STATES.slice(),
    AGENT_STATE_LABELS: Object.assign({}, AGENT_STATE_LABELS),
    APP_STATE_LABELS: Object.assign({}, APP_STATE_LABELS),
    STAGE_NOTES: Object.assign({}, STAGE_NOTES),
    AGENT_LOCK_REASONS: Object.assign({}, AGENT_LOCK_REASONS),
    APP_LOCK_REASONS: Object.assign({}, APP_LOCK_REASONS),
    /* 演示预设键 */
    AGENT_PRESETS: Object.keys(AGENT_PRESETS),
    APP_PRESETS: Object.keys(APP_PRESETS),
    applyAgentPreset: applyAgentPreset,
    applyAppPreset: applyAppPreset,
    /* 演示推进与工具 */
    demoAdvance: demoAdvance,
    formatBytes: formatBytes,
    bytesProgress: bytesProgress
  };

  global.ModuSettingsTasks = api;

  /* Node 验收脚本可直接 require 本文件（浏览器中 module 不存在，此分支不执行）。 */
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : typeof globalThis !== 'undefined' ? globalThis : this);
