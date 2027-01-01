'use strict';

/* 09b-settings.js
 * 设置 · 统一设置页渲染与交互（最小可用版，配合 09a-settings-tasks.js 的状态模型）。
 *
 * 约束：
 *   1. 只读取 window.ModuSettingsTasks 和 createKeepAliveDemo；
 *      任务模型缺失时只渲染静态说明，不抛错。
 *   2. 不联网：没有网络请求、轮询或系统调用；下载/校验的进度推进只发生在本地定时器里，用于离线演示。
 *   3. 不创建也不改动 #connection-panel，不改 09a 的任务状态模型。
 *   4. 各组面板用 hidden 显隐：桌面（≥1200）为目录 + 详情两栏，手机/平板先看目录再进入单组详情。
 */

(function (global) {
  'use strict';

  var GROUPS = ['appearance', 'nav', 'agent', 'app', 'keep-alive', 'data', 'about'];
  var keepAlive = null;
  var TASK_GROUPS = ['agent', 'app'];
  var BUSY_STATES = ['downloading', 'verifying', 'downloaded', 'complete', 'permission', 'installing'];
  var ADVANCE_STATES = ['downloading', 'verifying', 'permission', 'installing'];

  function selectOne(selector, root) {
    return (root || document).querySelector(selector);
  }

  function selectAll(selector, root) {
    return Array.prototype.slice.call((root || document).querySelectorAll(selector));
  }

  function escapeHTML(value) {
    return String(value == null ? '' : value).replace(/[&<>"']/g, function (character) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[character];
    });
  }

  function svgIcon(name, cls) {
    return '<svg class="icon' + (cls ? ' ' + cls : '') + '" aria-hidden="true"><use href="#i-' + name + '"/></svg>';
  }

  /* ===================== 外部数据读取（全部容错） ===================== */

  function getApi() {
    var api = global.ModuSettingsTasks || null;
    if (!api) {
      try {
        if (typeof ModuSettingsTasks !== 'undefined') api = ModuSettingsTasks;
      } catch (_) {
        api = null;
      }
    }
    return api || null;
  }

  function readState() {
    try {
      if (typeof state === 'object' && state) return state;
    } catch (_) {
      /* 01-data.js 未加载时保持 null */
    }
    return null;
  }

  function taskModel(kind) {
    if (TASK_GROUPS.indexOf(kind) < 0) return null;
    var api = getApi();
    if (!api) return null;
    var task = kind === 'agent' ? api.agent : api.app;
    return task && typeof task.snapshot === 'function' ? task : null;
  }

  function snapshotOf(kind) {
    var task = taskModel(kind);
    if (!task) return null;
    try {
      return task.snapshot();
    } catch (_) {
      return null;
    }
  }

  function handLabel() {
    return document.documentElement.dataset.hand === 'right' ? '右手模式' : '左手模式';
  }

  /* ===================== 静态信息行（外观 / 导航 / 数据 / 关于） ===================== */

  function infoRow(iconName, title, copy, trailing) {
    return (
      '<div class="settings-row">' +
      svgIcon(iconName) +
      '<div><strong>' + escapeHTML(title) + '</strong>' +
      (copy ? '<p>' + escapeHTML(copy) + '</p>' : '') +
      '</div>' +
      (trailing ? '<span class="trailing">' + escapeHTML(trailing) + '</span>' : '') +
      '</div>'
    );
  }

  function staticMarkup(group) {
    var appState = readState();
    var settings = appState && appState.settings ? appState.settings : {};

    if (group === 'appearance') {
      var sizeText = typeof settings.size === 'number' ? settings.size + ' px' : '默认';
      var fontText = settings.font === 'sans' ? '无衬线' : '衬线';
      return (
        infoRow('moon', '当前主题', '深色与浅色一键切换，偏好保存在本机。', appState && appState.theme === 'dark' ? '已开启' : '未开启') +
        infoRow('type', '阅读样式', '字号、行距与字体沿用阅读页设置。', sizeText + ' · ' + fontText) +
        infoRow('source', '演示书库', '仅离线原型提供的七本原创小书。', '7 本')
      );
    }

    if (group === 'nav') {
      return (
        infoRow('sidebar', '当前手别', '左右手模式决定侧栏与返回方向。', handLabel()) +
        infoRow('info', '悬浮抽屉', '菜单、边缘把手与横滑三种呼出方式。', '边缘 24 px')
      );
    }

    if (group === 'data') {
      var count = appState && Array.isArray(appState.sources) ? appState.sources.length : 0;
      return (
        infoRow('source', '已配置书源', '导入与启停在书源管理完成。', count ? count + ' 个' : '演示数据') +
        infoRow('info', '缓存与清理', '本原型不写入缓存目录，清理流程仅作示意。', '演示')
      );
    }

    if (group === 'about') {
      var appSnap = snapshotOf('app');
      var agentSnap = snapshotOf('agent');
      var appVersion = appSnap && appSnap.versions && appSnap.versions.current ? appSnap.versions.current : '演示版';
      var runtimeVersion =
        agentSnap && agentSnap.versions && agentSnap.versions.current ? agentSnap.versions.current : '未安装';
      return (
        infoRow('info', '应用版本', '版本号来自离线演示任务。', appVersion) +
        infoRow('spark', '运行时版本', '内嵌运行时在「Agent 与运行时」组单独管理。', runtimeVersion) +
        infoRow('source', '离线原型', '不访问网络，不读取本机凭据。', '不联网')
      );
    }

    return '';
  }

  function renderStatic(group) {
    var host = mountFor(group);
    if (!host) return;
    host.innerHTML = staticMarkup(group);
  }

  function mountFor(group) {
    return selectOne('[data-settings-mount="' + group + '"]');
  }

  /* ===================== 任务卡（Agent 运行时 / 应用更新） ===================== */

  function fallbackCard(kind) {
    var isAgent = kind === 'agent';
    return (
      '<article class="settings-task" data-settings-task="' + kind + '" data-state="uninstalled">' +
      '<p class="settings-task-state">静态说明</p>' +
      '<h4>' + (isAgent ? '内嵌 dsh 运行时' : '墨读应用更新') + '</h4>' +
      '<p>' + (isAgent ? '尚未加载任务模型，仅显示静态说明；下载、安装与回退暂不可用。' : '尚未加载任务模型，仅显示静态说明；检查与安装暂不可用。') + '</p>' +
      '</article>'
    );
  }

  function taskCardMarkup(kind, snap) {
    var isAgent = kind === 'agent';
    var state = String((snap && snap.state) || '');
    var label = String((snap && snap.stateLabel) || state || '未知状态');
    var progress = snap ? snap.progress : null;
    var known = typeof progress === 'number' && isFinite(progress);
    var percent = known ? Math.max(0, Math.min(100, Math.round(progress * 100))) : null;
    var stateText = label + (percent === null ? '' : ' · ' + percent + '%');
    var title = isAgent ? '内嵌 dsh 运行时' : '墨读应用更新';
    var body = [];

    if (snap && snap.phase) body.push('<p>' + escapeHTML(snap.phase) + '</p>');

    var versions = (snap && snap.versions) || {};
    var versionParts = [];
    if (versions.current) versionParts.push('当前 ' + versions.current);
    if (isAgent && versions.base) versionParts.push('基线 ' + versions.base);
    if (versions.target && versions.target !== versions.current) versionParts.push('目标 ' + versions.target);
    if (versionParts.length) body.push('<p>' + escapeHTML(versionParts.join(' · ')) + '</p>');

    var failure = snap && snap.failure;
    var showBar =
      BUSY_STATES.indexOf(state) >= 0 || (state === 'failed' && failure && failure.stage === 'download');
    if (showBar) {
      var barLabel = isAgent ? '运行时下载与安装进度' : '应用更新进度';
      if (known) {
        body.push(
          '<div role="progressbar" aria-label="' + barLabel + '" aria-valuemin="0" aria-valuemax="100" aria-valuenow="' +
            percent + '" aria-valuetext="' + percent + '%"><span style="width:' + percent + '%"></span></div>'
        );
      } else {
        body.push(
          '<div role="progressbar" aria-label="' + barLabel + '" aria-valuemin="0" aria-valuemax="100"><span></span></div>'
        );
      }
    }

    var bytes = (snap && snap.bytes) || { downloaded: 0, total: null };
    if (snap && (bytes.downloaded > 0 || snap.totalKnown)) {
      var downloadedLabel = snap.downloadedLabel || '未知体积';
      var totalLabel = snap.totalLabel || '总量未知';
      body.push('<p>已下载 ' + escapeHTML(downloadedLabel) + ' / ' + escapeHTML(totalLabel) + '</p>');
    }

    if (failure && failure.message) body.push('<p role="alert">' + escapeHTML(failure.message) + '</p>');

    if (snap && snap.lock && snap.lock.locked && snap.lock.reason) {
      body.push('<p>' + escapeHTML(snap.lock.reason) + '</p>');
    }

    if (snap && snap.rollback && snap.rollback.from && snap.rollback.to) {
      body.push(
        '<p>' + escapeHTML('将从 ' + snap.rollback.from + ' 回退到 ' + snap.rollback.to + '，确认后重新启动运行时生效。') + '</p>'
      );
    }

    var actions = snap && Array.isArray(snap.actions) ? snap.actions : [];
    var primary = actions.length ? actions[0].action : '';
    if (state === 'rollback') primary = 'cancelRollback';
    var buttons = actions.map(function (item) {
      return (
        '<button type="button" class="button' + (item.action === primary ? ' primary' : '') +
        '" data-task-action="' + escapeHTML(item.action) + '">' + escapeHTML(item.label || item.action) + '</button>'
      );
    });
    if (ADVANCE_STATES.indexOf(state) >= 0) {
      buttons.push(
        '<button type="button" class="button outline" data-task-advance="' + kind + '">继续演示</button>'
      );
    }
    if (buttons.length) body.push('<div class="settings-actions">' + buttons.join('') + '</div>');

    return (
      '<article class="settings-task" data-settings-task="' + kind + '" data-state="' + escapeHTML(state) + '">' +
      '<p class="settings-task-state" role="status">' + escapeHTML(stateText) + '</p>' +
      '<h4>' + title + '</h4>' +
      body.join('') +
      '</article>'
    );
  }

  function renderTask(kind) {
    var host = mountFor(kind);
    if (!host) return;
    var snap = snapshotOf(kind);
    host.innerHTML = snap ? taskCardMarkup(kind, snap) : fallbackCard(kind);
  }

  /* ===================== 离线演示推进（只动本地定时器，不联网） ===================== */

  var timers = { agent: null, app: null };
  var steps = { agent: 0, app: 0 };

  function clearTimer(kind) {
    if (timers[kind]) {
      clearTimeout(timers[kind]);
      timers[kind] = null;
    }
    steps[kind] = 0;
  }

  function drive(kind) {
    var task = taskModel(kind);
    if (!task) return;
    var snap;
    try {
      snap = task.snapshot();
    } catch (_) {
      return;
    }
    clearTimer(kind);
    if (steps[kind] > 60) return;

    if (snap.state === 'downloading') {
      var total =
        snap.bytes && typeof snap.bytes.total === 'number' && snap.bytes.total > 0 ? snap.bytes.total : 0;
      steps[kind] += 1;
      timers[kind] = setTimeout(function () {
        timers[kind] = null;
        try {
          if (total > 0) task.advance({ by: Math.max(1, Math.round(total * 0.16)) });
          else task.completeDownload();
        } catch (_) {
          /* 忽略推进异常 */
        }
        drive(kind);
      }, 240);
      return;
    }

    if (snap.state === 'verifying') {
      steps[kind] += 1;
      timers[kind] = setTimeout(function () {
        timers[kind] = null;
        try {
          task.verifyResult(true);
        } catch (_) {
          /* 忽略校验回传异常 */
        }
        drive(kind);
      }, 420);
    }
  }

  function notify(message) {
    try {
      if (typeof toast === 'function') toast(message);
    } catch (_) {
      /* 没有 toast 时静默 */
    }
  }

  function handleResult(kind, result) {
    if (!result || result.ok !== false) {
      drive(kind);
      return;
    }
    clearTimer(kind);
    if (result.message) notify(result.message);
  }

  function performAction(button) {
    var card = button.closest('[data-settings-task]');
    var kind = card ? card.getAttribute('data-settings-task') : '';
    var task = taskModel(kind);
    if (!task || typeof task.perform !== 'function') return;
    clearTimer(kind);
    var result;
    try {
      result = task.perform(button.getAttribute('data-task-action'));
    } catch (_) {
      result = { ok: false, message: '操作未完成' };
    }
    /* 09a 的 confirmRollback 返回值里已标记 ready，但模型没有把状态写回；这里按返回值校正，避免停在回退确认。 */
    if (result && result.ok === true && button.getAttribute('data-task-action') === 'confirmRollback' &&
        result.state && task.state !== result.state) {
      try {
        task.state = result.state;
        if (typeof task.notify === 'function') task.notify();
      } catch (_) {
        /* 忽略状态补偿异常 */
      }
      renderTask(kind);
      updateIndexStatus();
    }
    handleResult(kind, result);
  }

  function advanceTask(button) {
    var kind = button.getAttribute('data-task-advance');
    var api = getApi();
    var task = taskModel(kind);
    if (!api || typeof api.demoAdvance !== 'function' || !task) return;
    clearTimer(kind);
    var result;
    try {
      result = api.demoAdvance(task);
    } catch (_) {
      result = { ok: false, message: '演示推进失败' };
    }
    handleResult(kind, result);
  }

  /* ===================== 目录状态与面板切换 ===================== */

  var panels = [];
  var indexEl = null;
  var backButton = null;
  var activeGroup = 'appearance';
  var listMode = true;
  var wideQuery = null;
  var started = false;

  function isWide() {
    return wideQuery ? wideQuery.matches : true;
  }

  function panelFor(group) {
    for (var i = 0; i < panels.length; i += 1) {
      if (panels[i].getAttribute('data-settings-panel') === group) return panels[i];
    }
    return null;
  }

  function groupStatus(group) {
    var appState = readState();
    if (group === 'appearance') return appState && appState.theme === 'dark' ? '已开启' : '未开启';
    if (group === 'nav') return handLabel();
    if (group === 'keep-alive') return keepAlive.summary;
    if (group === 'agent') {
      var agentSnap = snapshotOf('agent');
      return agentSnap ? String(agentSnap.stateLabel || '') : '运行时演示';
    }
    if (group === 'app') {
      var appSnap = snapshotOf('app');
      return appSnap ? String(appSnap.stateLabel || '') : '更新演示';
    }
    if (group === 'data') {
      var count = appState && Array.isArray(appState.sources) ? appState.sources.length : 0;
      return count ? count + ' 个书源' : '书源与数据';
    }
    if (group === 'about') {
      var aboutSnap = snapshotOf('app');
      return aboutSnap && aboutSnap.versions && aboutSnap.versions.current ? aboutSnap.versions.current : '演示版';
    }
    return '';
  }

  function updateIndexStatus() {
    GROUPS.forEach(function (group) {
      if (!indexEl) return;
      var item = selectOne('[data-settings-group="' + group + '"]', indexEl);
      if (!item) return;
      var slot = selectOne('[data-settings-status]', item);
      if (!slot) return;
      var text = groupStatus(group);
      if (slot.textContent !== text) slot.textContent = text;
    });
  }

  function applyVisibility() {
    var wide = isWide();
    var showDetail = wide || !listMode;

    panels.forEach(function (panel) {
      var group = panel.getAttribute('data-settings-panel');
      panel.hidden = !(showDetail && group === activeGroup);
    });

    if (indexEl) indexEl.hidden = !wide && showDetail;

    var active = panelFor(activeGroup);
    if (!wide && showDetail && active && backButton) {
      if (backButton.parentNode !== active || active.firstChild !== backButton) {
        active.insertBefore(backButton, active.firstChild);
      }
    } else if (backButton && backButton.parentNode) {
      backButton.parentNode.removeChild(backButton);
    }

    GROUPS.forEach(function (group) {
      if (!indexEl) return;
      var button = selectOne('[data-settings-group="' + group + '"]', indexEl);
      if (!button) return;
      if (group === activeGroup) button.setAttribute('aria-current', 'true');
      else button.removeAttribute('aria-current');
    });
  }

  function focusNode(node) {
    if (!node || typeof node.focus !== 'function') return;
    try {
      node.focus({ preventScroll: true });
    } catch (_) {
      try {
        node.focus();
      } catch (__) {
        /* 忽略焦点异常 */
      }
    }
  }

  function setGroup(group) {
    if (GROUPS.indexOf(group) < 0) return;
    activeGroup = group;
    listMode = false;
    if (TASK_GROUPS.indexOf(group) >= 0) {
      renderTask(group);
      updateIndexStatus();
    }
    applyVisibility();
    if (!isWide()) {
      var active = panelFor(group);
      var heading = active ? selectOne('h3', active) : null;
      if (heading) {
        heading.setAttribute('tabindex', '-1');
        focusNode(heading);
      }
    }
  }

  function showList() {
    listMode = true;
    applyVisibility();
    if (indexEl) focusNode(selectOne('[data-settings-group="' + activeGroup + '"]', indexEl));
  }

  /* ===================== 事件与初始化 ===================== */

  function bindGlobalClicks() {
    document.addEventListener('click', function (event) {
      var target = event.target && event.target.closest ? event.target : null;
      if (!target) return;

      var indexButton = target.closest('[data-settings-group]');
      if (indexButton && (!indexEl || indexEl.contains(indexButton))) {
        event.preventDefault();
        setGroup(indexButton.getAttribute('data-settings-group'));
        return;
      }

      if (target.closest('[data-settings-back]')) {
        event.preventDefault();
        showList();
        return;
      }

      var actionButton = target.closest('[data-task-action]');
      if (actionButton) {
        event.preventDefault();
        performAction(actionButton);
        return;
      }

      var advanceButton = target.closest('[data-task-advance]');
      if (advanceButton) {
        event.preventDefault();
        advanceTask(advanceButton);
      }
    });
  }

  function observeAppearance() {
    if (typeof MutationObserver !== 'function' || !document.documentElement) return;
    try {
      new MutationObserver(function () {
        renderStatic('appearance');
        renderStatic('nav');
        updateIndexStatus();
      }).observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme', 'data-hand'] });
    } catch (_) {
      /* 忽略观察器异常 */
    }
  }

  function bindTasks() {
    TASK_GROUPS.forEach(function (kind) {
      var task = taskModel(kind);
      if (!task || typeof task.subscribe !== 'function') return;
      task.subscribe(function () {
        renderTask(kind);
        updateIndexStatus();
      });
    });
  }

  function init() {
    if (started) return;
    started = true;

    indexEl = document.getElementById('settings-index');
    panels = selectAll('[data-settings-panel]');
    if (!panels.length) return;

    wideQuery = typeof global.matchMedia === 'function' ? global.matchMedia('(min-width:1200px)') : null;
    if (wideQuery) {
      var onChange = function () {
        listMode = !isWide();
        applyVisibility();
      };
      if (typeof wideQuery.addEventListener === 'function') wideQuery.addEventListener('change', onChange);
      else if (typeof wideQuery.addListener === 'function') wideQuery.addListener(onChange);
    }
    listMode = !isWide();

    backButton = document.createElement('button');
    backButton.type = 'button';
    backButton.className = 'settings-back';
    backButton.setAttribute('data-settings-back', '');
    backButton.innerHTML = svgIcon('back', 'small') + '<span>设置分组</span>';

    keepAlive = createKeepAliveDemo(updateIndexStatus);
    mountFor('keep-alive').appendChild(keepAlive.panel);
    ['appearance', 'nav', 'data', 'about'].forEach(renderStatic);
    renderTask('agent');
    renderTask('app');
    bindTasks();

    updateIndexStatus();
    applyVisibility();
    bindGlobalClicks();
    observeAppearance();
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
})(typeof window !== 'undefined' ? window : globalThis);
