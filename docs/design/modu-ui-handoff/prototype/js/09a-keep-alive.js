'use strict';

// 两份设置稿共用同一个离线样例。场景只模拟系统回传，不读取设备或写入用户偏好。
function createKeepAliveDemo(onChange) {
  const panel = document.createElement('div');
  panel.className = 'keep-alive';
  panel.innerHTML = `
    <button type="button" role="switch" aria-checked="false" aria-describedby="keep-help">
      后台保活<span aria-hidden="true"></span>
    </button>
    <p id="keep-help"></p>
    <dl>
      <div><dt>保活服务状态</dt><dd id="keep-service" role="status"></dd></div>
      <div><dt>通知权限</dt><dd id="keep-permission"></dd></div>
      <div><dt>电池优化</dt><dd id="keep-battery"></dd></div>
    </dl>
    <p id="keep-notice" role="status"></p>
    <div class="keep-actions">
      <button type="button" class="button outline" data-keep="notify">申请通知权限</button>
      <button type="button" class="button outline" data-keep="battery">忽略电池优化</button>
      <button type="button" class="button outline" data-keep="app">应用设置</button>
      <button type="button" class="button outline" data-keep="auto">自启动设置</button>
    </div>
    <p id="keep-feedback" role="status"></p>
    <label class="keep-preview">离线演示
      <select id="keep-scene" aria-label="后台保活演示场景">
        <option value="android">Android</option><option value="task">Android · 任务进行中</option>
        <option value="blocked">Android · 启动受限</option><option value="ios">iOS</option><option value="desktop">桌面</option>
      </select>
    </label>
    <dialog aria-labelledby="keep-title" aria-describedby="keep-prompt">
      <h3 id="keep-title"></h3><p id="keep-prompt"></p>
      <div class="keep-actions">
        <button type="button" class="button outline" data-keep="decline" autofocus>模拟拒绝</button>
        <button type="button" class="button primary" data-keep="allow">模拟允许</button>
      </div>
    </dialog>`;

  const find = selector => panel.querySelector(selector);
  const scene = find('#keep-scene'), toggle = find('[role="switch"]'), dialog = find('dialog');
  const notify = find('[data-keep="notify"]'), battery = find('[data-keep="battery"]');
  const service = find('#keep-service'), feedback = find('#keep-feedback');
  let manual = false, permission = '未授权', ignored = false;

  function refresh(message = '') {
    const ios = scene.value === 'ios', desktop = scene.value === 'desktop';
    const automatic = scene.value === 'task', blocked = scene.value === 'blocked' && manual;
    toggle.disabled = ios || desktop;
    toggle.setAttribute('aria-checked', String(manual));
    find('#keep-help').textContent = ios ? 'iOS 仅提供系统允许的有限后台时间，不能长期保活。'
      : desktop ? '桌面端不支持后台保活。'
      : 'Android 通过前台服务长期保活，系统仍可能停止服务。开启后可能增加耗电。';
    service.textContent = ios ? '仅有限后台时间' : desktop ? '不支持' : automatic ? '运行中（任务需要）'
      : manual && !blocked ? '运行中' : '未运行';
    find('#keep-permission').textContent = toggle.disabled ? '不适用' : permission;
    find('#keep-battery').textContent = toggle.disabled ? '不适用' : ignored ? '已忽略' : '未忽略';
    find('.keep-actions').hidden = toggle.disabled;
    notify.textContent = permission === '未授权' ? '申请通知权限' : '打开通知设置';
    battery.disabled = ignored;
    find('#keep-notice').textContent = toggle.disabled || permission === '已允许' ? ''
      : '未允许通知，通知栏可能看不到保活提示。服务是否运行请看上方状态。';
    feedback.textContent = blocked ? '系统限制了服务启动。已保留开关设置，回到前台后重试。' : message;
    feedback.classList.toggle('keep-error', blocked);
  }

  scene.onchange = () => { manual = false; permission = '未授权'; ignored = false; refresh(); onChange(); };
  toggle.onclick = () => { manual = !manual; refresh(); onChange(); };
  notify.onclick = battery.onclick = event => {
    const isNotice = event.currentTarget === notify;
    find('#keep-title').textContent = event.currentTarget.textContent;
    find('#keep-prompt').textContent = isNotice ? '模拟系统返回：是否允许显示保活通知？'
      : '模拟系统返回：是否允许忽略电池优化？这可能增加耗电。';
    find('[data-keep="decline"]').textContent = isNotice && permission !== '未授权' ? '模拟关闭通知' : '模拟拒绝';
    dialog.showModal();
    dialog.onclick = choice => {
      const decision = choice.target.dataset.keep;
      if (decision !== 'allow' && decision !== 'decline') return;
      const allowed = decision === 'allow';
      dialog.close();
      if (isNotice) permission = allowed ? '已允许' : '已拒绝';
      else ignored = allowed;
      refresh(isNotice ? `通知权限：${permission}。` : ignored ? '已忽略电池优化。' : '仍在使用电池优化，可稍后再试。');
      if (battery.disabled && !isNotice) find('[data-keep="app"]').focus();
    };
  };
  find('[data-keep="app"]').onclick = () => refresh('模拟从应用设置返回，通知权限与电池优化未更改。');
  find('[data-keep="auto"]').onclick = () => refresh('无法打开自启动设置，请在系统设置中搜索「自启动」。');
  refresh();
  return { panel, get summary() { return service.textContent; } };
}
