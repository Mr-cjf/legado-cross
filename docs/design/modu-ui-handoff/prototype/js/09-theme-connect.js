'use strict';

    function applyTheme() {
      document.documentElement.dataset.theme=state.theme;
      $('meta[name="theme-color"]').content=state.theme==='dark'?'#13201b':'#f8f7f3';
      $$('[data-action="theme"]').forEach(button=>{if(button.classList.contains('icon-button'))button.innerHTML=icon(state.theme==='dark'?'sun':'moon');button.setAttribute('aria-label',state.theme==='dark'?'切换日间模式':'切换夜间模式');button.title=button.getAttribute('aria-label');});
      $('#theme-state').textContent=state.theme==='dark'?'已开启':'未开启';
    }
    // 昼夜主题圆形揭示：旧快照不动，仅裁剪 ::view-transition-new(root)，550ms cubic-bezier(.38,0,.22,1)。
    // 减少动效、缺少 document.startViewTransition 或伪元素动画不可用时直接切换；连点跳过旧过渡。
    const themeMotionQuery=window.matchMedia?window.matchMedia('(prefers-reduced-motion: reduce)'):{matches:false};
    let themeRequested=state.theme,themeReveal=null,themeRevision=0;
    function settleTheme(next) {themeRequested=next;state.theme=next;applyTheme();save();}
    function stopThemeReveal() {if(themeReveal){try{themeReveal.skipTransition();}catch(_){}}themeReveal=null;}
    function endThemeRevealForMotion() {
      if(!themeMotionQuery.matches||!themeReveal)return;
      ++themeRevision;
      stopThemeReveal();
      if(state.theme!==themeRequested)settleTheme(themeRequested);else applyTheme();
    }
    function toggleTheme(trigger) {
      const id=++themeRevision,next=themeRequested==='dark'?'light':'dark';
      themeRequested=next;
      stopThemeReveal();
      if(themeMotionQuery.matches||typeof document.startViewTransition!=='function'||next===state.theme){settleTheme(next);return;}
      const button=trigger&&trigger.currentTarget?trigger.currentTarget:trigger;
      const rect=button&&button.getBoundingClientRect?button.getBoundingClientRect():{left:innerWidth/2,top:innerHeight/2,width:0,height:0};
      const x=rect.left+rect.width/2,y=rect.top+rect.height/2;
      const radius=Math.ceil(Math.hypot(Math.max(x,innerWidth-x),Math.max(y,innerHeight-y)))+4;
      const circle=r=>`circle(${r}px at ${x}px ${y}px)`;
      let transition;
      try{transition=document.startViewTransition(()=>{if(id===themeRevision)settleTheme(themeRequested);});}
      catch(_){settleTheme(next);return;}
      themeReveal=transition;
      transition.ready.then(()=>{
        if(id!==themeRevision||themeMotionQuery.matches)return;
        const reveal=document.documentElement.animate({clipPath:[circle(0),circle(radius)]},{duration:550,easing:'cubic-bezier(.38,0,.22,1)',pseudoElement:'::view-transition-new(root)'});
        if(reveal?.effect?.pseudoElement!=='::view-transition-new(root)'){reveal?.cancel();stopThemeReveal();applyTheme();}
      }).catch(()=>{
        if(id!==themeRevision)return;
        stopThemeReveal();
        if(state.theme!==themeRequested)settleTheme(themeRequested);else applyTheme();
      });
      const clear=()=>{if(themeReveal===transition)themeReveal=null;};
      transition.finished.then(clear,clear);
    }
    if(themeMotionQuery.addEventListener)themeMotionQuery.addEventListener('change',endThemeRevealForMotion);
    else if(themeMotionQuery.addListener)themeMotionQuery.addListener(endThemeRevealForMotion);
    function showSort() {
      const options=[['recent','最近阅读'],['title','书名顺序'],['progress','阅读进度']];
      showDialog('书架排序',`<p class="dialog-intro">用你习惯的方式，安放每一本书。</p>${options.map(([key,title])=>`<button class="choice-row" data-sort="${key}">${title}<span class="check-slot">${state.sort===key?icon('check','small'):''}</span></button>`).join('')}`);
    }

    // 接入三态：文案「关闭 / 外接 dsh / 内嵌 dsh」，data-agent-mode 的取值仍是 off | external | embedded。
    const agentModeLabels = { off: '关闭', external: '外接 dsh', embedded: '内嵌 dsh' };
    const agentModeNotes = {
      off: '保持纯粹的离线阅读，随时可以回到这里重新开启。会话页只读，不能发送消息。',
      external: '连接已运行的外接 dsh。正式应用可通过本地 MCP 接入，当前页面仅保存所选模式，不开启端口。',
      embedded: '由应用管理独立运行时，在应用内配置模型后使用。当前页面不启动运行时，也不读取任何本机凭据。',
    };
    function normalizeAgentMode() {
      const mode = state && typeof state.agentMode === 'string' ? state.agentMode : '';
      return Object.prototype.hasOwnProperty.call(agentModeLabels, mode) ? mode : 'off';
    }
    function connectionModeLabel(mode) { return agentModeLabels[mode] || agentModeLabels.off; }

    // 接入六态：data-state 用英文键，文案用 connectionStateKeys 中的中文（连接成功/失败等为离线演示）。
    const connectionStateKeys = {
      disconnected: '未连接',
      idle: '未连接',
      connecting: '连接中',
      connected: '已连接',
      degraded: '降级',
      reconnecting: '断开重连中',
      error: '连接失败',
    };
    // 本地服务状态各自独立，不强制同步；Web 1234 未实现，界面不展示。
    const hiddenConnectionServices = ['web'];
    function visibleConnectionServices() {
      return connectionServices.filter(service => !hiddenConnectionServices.includes(service.id));
    }
    function readStoredConnection() {
      const stored = state && state.connection && typeof state.connection === 'object' ? state.connection : null;
      const stateKey = stored && connectionStateKeys[stored.state] ? stored.state : 'idle';
      const services = { mcp: 'idle', debug: 'idle', web: 'idle' };
      if (stored && stored.services && typeof stored.services === 'object') {
        Object.keys(services).forEach(id => {
          const value = stored.services[id];
          if (connectionStateKeys[value]) services[id] = value;
        });
      }
      return { state: stateKey, services };
    }
    const connectionRuntime = Object.assign({ mode: normalizeAgentMode() }, readStoredConnection());

    function connectionStateText(key) { return connectionStateKeys[key] || connectionStateKeys.idle; }

    function effectiveConnectionState() {
      if (normalizeAgentMode() === 'off') return 'disconnected';
      const stateKey = connectionRuntime.state;
      return connectionStateKeys[stateKey] ? stateKey : 'idle';
    }

    function persistConnectionRuntime() {
      state.connection = { state: connectionRuntime.state, services: Object.assign({}, connectionRuntime.services) };
      save();
    }

    // 连接中 → 已连接用定时器模拟；模式切换、重试或再次触发时取消过时回调。
    let connectionTimer = null;
    let connectionGeneration = 0;
    function clearConnectionTimer() {
      if (connectionTimer !== null) {
        clearTimeout(connectionTimer);
        connectionTimer = null;
      }
      connectionGeneration += 1;
    }
    function scheduleConnectionStep(delay, callback) {
      clearConnectionTimer();
      const generation = connectionGeneration;
      connectionTimer = setTimeout(() => {
        connectionTimer = null;
        if (generation !== connectionGeneration) return;
        callback();
      }, delay);
    }

    function renderConnectionChrome() {
      renderSourceConnection();
      renderAssistantConnection();
      const panel = document.querySelector('#connection-panel');
      if (panel) syncConnectionPanel(panel);
    }

    function applyConnectionState(stateKey, serviceMap) {
      const nextState = connectionStateKeys[stateKey] ? stateKey : 'idle';
      connectionRuntime.state = nextState;
      if (serviceMap) {
        Object.keys(serviceMap).forEach(id => {
          if (Object.prototype.hasOwnProperty.call(connectionRuntime.services, id) && connectionStateKeys[serviceMap[id]]) {
            connectionRuntime.services[id] = serviceMap[id];
          }
        });
      }
      persistConnectionRuntime();
      renderConnectionChrome();
      return nextState;
    }

    function setConnectionState(key) {
      return applyConnectionState(key, null);
    }

    function setServiceState(serviceId, key) {
      if (!connectionServices.some(service => service.id === serviceId)) return null;
      const stateKey = connectionStateKeys[key] ? key : 'idle';
      connectionRuntime.services[serviceId] = stateKey;
      persistConnectionRuntime();
      renderConnectionChrome();
      return stateKey;
    }

    function createConnectionDemoActions() {
      const actions = document.createElement('div');
      actions.id = 'connection-demo-actions';
      actions.className = 'connection-demo-actions';
      actions.style.display = 'flex';
      actions.style.flexWrap = 'wrap';
      actions.style.gap = '8px';
      [['success', '连接成功'], ['fail', '连接失败'], ['degraded', '降级'], ['reconnecting', '断开重连']].forEach(([action, label]) => {
        const button = document.createElement('button');
        button.type = 'button';
        button.className = 'button outline';
        button.dataset.connectionDemo = action;
        button.textContent = label;
        actions.appendChild(button);
      });
      return actions;
    }

    function ensureConnectionDemoActions(panel) {
      let actions = panel.querySelector('#connection-demo-actions');
      if (!actions) {
        actions = createConnectionDemoActions();
        panel.appendChild(actions);
      }
      const disabled = normalizeAgentMode() === 'off';
      actions.querySelectorAll('[data-connection-demo]').forEach(button => { button.disabled = disabled; });
      return actions;
    }

    function createConnectionPanel() {
      const panel = document.createElement('div');
      panel.id = 'connection-panel';
      panel.className = 'connection-panel';
      panel.hidden = true;
      const note = document.createElement('p');
      note.id = 'connection-demo-note';
      note.className = 'connection-demo-note';
      panel.appendChild(note);
      const stateNode = document.createElement('p');
      stateNode.id = 'connection-state';
      stateNode.className = 'connection-state';
      stateNode.setAttribute('role', 'status');
      stateNode.setAttribute('aria-live', 'polite');
      panel.appendChild(stateNode);
      visibleConnectionServices().forEach(service => {
        const row = document.createElement('p');
        row.className = 'service-state-row';
        const label = document.createElement('span');
        row.appendChild(label);
        const node = document.createElement('span');
        node.className = 'service-state';
        node.dataset.service = service.id;
        node.id = `service-${service.id}`;
        row.appendChild(node);
        panel.appendChild(row);
      });
      panel.appendChild(createConnectionDemoActions());
      return panel;
    }

    function syncConnectionPanel(panel) {
      const note = panel.querySelector('#connection-demo-note');
      if (note) note.textContent = connectionDemoNote;
      const stateNode = panel.querySelector('#connection-state');
      const currentState = effectiveConnectionState();
      if (stateNode) {
        stateNode.textContent = connectionStateText(currentState);
        stateNode.dataset.state = currentState;
      }
      const services = visibleConnectionServices();
      panel.querySelectorAll('.service-state-row').forEach(row => {
        const node = row.querySelector('.service-state');
        const service = services.find(item => item.id === node?.dataset.service);
        if (!service) {
          row.remove();
          return;
        }
        const label = row.querySelector('span');
        if (label && label !== node) label.textContent = `${service.label} ${service.address}`;
        const stateKey = connectionRuntime.services[service.id] || 'idle';
        if (node) {
          node.textContent = connectionStateText(stateKey);
          node.dataset.state = stateKey;
        }
      });
      ensureConnectionDemoActions(panel);
      return panel;
    }

    // 接入演示（纯本地，不发真实请求）：成功 / 失败 / 降级 / 断开重连 / 重试 / 离线演示。
    function runConnectionDemo(action) {
      if (normalizeAgentMode() === 'off') {
        renderConnectionChrome();
        return;
      }
      switch (action) {
        case 'success':
        case 'retry':
          clearConnectionTimer();
          applyConnectionState('connecting', { mcp: 'connecting', debug: 'connecting' });
          scheduleConnectionStep(900, () => {
            applyConnectionState('connected', { mcp: 'connected', debug: 'connected' });
          });
          break;
        case 'fail':
          clearConnectionTimer();
          applyConnectionState('error', { mcp: 'error', debug: 'error' });
          break;
        case 'degraded':
          clearConnectionTimer();
          applyConnectionState('degraded', { mcp: 'connected', debug: 'degraded' });
          break;
        case 'reconnecting':
          clearConnectionTimer();
          applyConnectionState('reconnecting', { mcp: 'reconnecting', debug: 'reconnecting' });
          if (typeof abortAssistantRuns === 'function') abortAssistantRuns('disconnect');
          renderConnectionChrome();
          break;
        case 'offline':
          clearConnectionTimer();
          applyConnectionState('disconnected', { mcp: 'disconnected', debug: 'disconnected' });
          break;
        default:
          break;
      }
    }

    function connectionHeadText(mode, stateKey) {
      if (mode === 'off') return 'Agent 接入已关闭 · 本地示例';
      if (stateKey === 'reconnecting') return '连接断开，正在重连…';
      return `${connectionModeLabel(mode)} · ${connectionStateText(stateKey)}`;
    }

    function connectionNoteText(mode, stateKey) {
      if (stateKey === 'reconnecting') return '连接断开，正在重连…';
      if (mode === 'off') return 'Agent 接入已关闭，会话只读，不能发送消息。';
      if (stateKey === 'error') return '连接失败，请检查 dsh 已启动后重试。';
      if (stateKey === 'connecting') return '正在连接…';
      if (stateKey === 'degraded') return '部分服务降级，会话仍可使用。';
      if (stateKey === 'connected') return '';
      return mode === 'embedded'
        ? '内嵌 dsh 尚未启动，会话只读，不能发送消息。'
        : '外接 dsh 尚未连接，会话只读，不能发送消息。';
    }

    // 书源页常驻连接状态 + 外接 dsh 未连接说明卡（三步 + 离线演示）。
    function ensureSourceConnectionNodes() {
      const view = document.querySelector('#view-sources');
      if (!view) return null;
      let status = document.querySelector('#source-connection-status');
      if (!status) {
        status = document.createElement('p');
        status.id = 'source-connection-status';
        status.className = 'connection-state source-connection-status';
        status.setAttribute('role', 'status');
        status.setAttribute('aria-live', 'polite');
        const intro = view.querySelector('.section-intro');
        if (intro && intro.parentElement === view) intro.insertAdjacentElement('afterend', status);
        else view.insertBefore(status, view.firstChild);
      }
      let card = document.querySelector('#source-connection-card');
      if (!card) {
        card = document.createElement('div');
        card.id = 'source-connection-card';
        card.className = 'connection-demo-note source-connection-card';
        card.hidden = true;
        card.innerHTML = '<p class="source-connection-title">外接 dsh 尚未连接</p>'
          + '<ol class="source-connection-steps"><li>选择外接 dsh</li><li>启动 dsh</li><li>重试</li></ol>'
          + '<div class="source-connection-actions"><button type="button" class="button primary" data-connection-demo="retry">重试</button><button type="button" class="button outline" data-connection-demo="offline">离线演示</button></div>';
        if (status.parentElement) status.insertAdjacentElement('afterend', card);
        else view.appendChild(card);
      }
      return { view, status, card };
    }

    function renderSourceConnection() {
      const nodes = ensureSourceConnectionNodes();
      if (!nodes) return;
      const mode = normalizeAgentMode();
      const stateKey = effectiveConnectionState();
      nodes.status.textContent = mode === 'off'
        ? 'Agent 接入：关闭 · 离线阅读'
        : `${connectionModeLabel(mode)} · ${connectionStateText(stateKey)}`;
      nodes.status.dataset.state = stateKey;
      nodes.status.dataset.agentMode = mode;
      const showCard = mode === 'external' && stateKey !== 'connected' && stateKey !== 'degraded';
      nodes.card.hidden = !showCard;
    }

    // 会话页常驻连接状态：更新助手头部文案，断连/关闭时禁用输入并展示只读提示。
    function assistantHeadNode() {
      return document.querySelector('#assistant-head')
        || document.querySelector('#view-assistant .assistant-head')
        || document.querySelector('.assistant-head');
    }

    function ensureAssistantConnectionNote() {
      let note = document.querySelector('#assistant-connection-note');
      if (note) return note;
      const chat = document.querySelector('#assistant-chat');
      const area = document.querySelector('#view-assistant .composer-area') || document.querySelector('.composer-area');
      if (!chat || !area) return null;
      note = document.createElement('p');
      note.id = 'assistant-connection-note';
      note.className = 'assistant-status assistant-connection-note';
      note.setAttribute('role', 'status');
      note.setAttribute('aria-live', 'polite');
      note.hidden = true;
      if (area.parentElement === chat) chat.insertBefore(note, area);
      else chat.appendChild(note);
      return note;
    }

    function renderAssistantConnection() {
      const mode = normalizeAgentMode();
      const stateKey = effectiveConnectionState();
      const head = assistantHeadNode();
      if (head) {
        if (!head.id) head.id = 'assistant-head';
        head.dataset.state = stateKey;
        head.dataset.agentMode = mode;
        const text = connectionHeadText(mode, stateKey);
        const title = head.querySelector('p');
        if (title) title.innerHTML = `<span class="state-dot"></span>${escapeHTML(text)}`;
        else head.textContent = text;
      }
      const canSend = mode !== 'off' && (stateKey === 'connected' || stateKey === 'degraded');
      const input = document.querySelector('#chat-input');
      if (input) input.disabled = !canSend;
      const send = document.querySelector('#assistant-send') || document.querySelector('.composer button[type="submit"]');
      if (send) send.disabled = !canSend;
      const layout = document.querySelector('.assistant-layout') || document.querySelector('#view-assistant');
      if (layout) {
        layout.dataset.connectionState = stateKey;
        layout.dataset.connectionReadonly = canSend ? 'false' : 'true';
        layout.dataset.agentMode = mode;
      }
      const note = ensureAssistantConnectionNote();
      if (note) {
        const noteText = connectionNoteText(mode, stateKey);
        note.textContent = noteText;
        note.hidden = !noteText;
      }
    }

    // 设置模块接线：09b-settings.js 是自包含 IIFE、不导出 API；切到 profile 视图后点击 #settings-index
    // 对应项，交给 09b 的 document 级 click 委托切换分组（不重复创建 #connection-panel，不联网）。
    function openSettingsGroup(group, options) {
      const settings = options || {};
      if (typeof go === 'function') go('profile');
      const index = document.getElementById('settings-index');
      const item = index ? index.querySelector('[data-settings-group="' + group + '"]') : null;
      if (item) item.click();
      const panel = document.querySelector('[data-settings-panel="' + group + '"]');
      if (!panel) return null;
      const task = settings.task ? panel.querySelector('[data-settings-task="' + settings.task + '"]') : null;
      const target = task || panel;
      if (task) {
        task.setAttribute('tabindex', '-1');
        try { task.focus({ preventScroll: true }); } catch (_) {}
      }
      // go() 会在下一帧滚回视图记录位置；等它执行后再滚动，避免把目标卡滚出视口。
      requestAnimationFrame(() => {
        try { target.scrollIntoView({ block: task ? 'center' : 'start' }); } catch (_) {}
      });
      return target;
    }

    // 旧「Agent 接入」弹窗保留兼容；当前无调用方（data-agent-mode 按钮只在旧弹窗内生成）。
    function showConnectionDialog() {
      const mode = normalizeAgentMode();
      if (connectionRuntime.mode !== mode) {
        clearConnectionTimer();
        connectionRuntime.mode = mode;
        connectionRuntime.state = 'idle';
        connectionRuntime.services = { mcp: 'idle', debug: 'idle', web: 'idle' };
        persistConnectionRuntime();
      }
      const labels = agentModeLabels;
      const notes = agentModeNotes;
      const keptPanel = $('#connection-panel');
      if (keptPanel) {
        keptPanel.hidden = true;
        if (keptPanel.parentElement) keptPanel.parentElement.removeChild(keptPanel);
      }
      showDialog('Agent 接入',`<p class="dialog-intro">为阅读多添一位同行者。选择你习惯的接入方式。</p><div class="mode-options">${Object.entries(labels).map(([key,label])=>`<button class="mode-option ${mode===key?'active':''}" data-agent-mode="${key}" aria-pressed="${mode===key}">${label}</button>`).join('')}</div><div class="connection-note"><strong>${labels[mode]}</strong>${notes[mode]}</div><p class="info-note">${icon('info','small')}<span>尚未连接服务。这里的接入选择只用于本地体验，不会访问网络或保存 API 密钥。</span></p><div class="dialog-actions"><button class="button outline" data-action="runtime-update">检查运行时更新</button><button class="button primary" data-close>记住选择</button></div>`);
      const content = $('#dialog-content');
      const modeOptions = content ? content.querySelector('.mode-options') : null;
      if (!content || !modeOptions) return;
      const panel = keptPanel || createConnectionPanel();
      syncConnectionPanel(panel);
      panel.hidden = false;
      content.insertBefore(panel, modeOptions);
      renderConnectionChrome();
    }

    // connect 动作：收敛到「设置 → Agent 与运行时」分组。
    function showConnection() { return openSettingsGroup('agent'); }

    document.addEventListener('click', event => {
      const target = event.target instanceof Element ? event.target : null;
      if (!target) return;
      const demo = target.closest('[data-connection-demo]');
      if (!demo) return;
      event.preventDefault();
      runConnectionDemo(demo.dataset.connectionDemo);
    });

    function initConnectionChrome() {
      connectionRuntime.mode = normalizeAgentMode();
      renderConnectionChrome();
    }
    if (document.readyState === 'complete') setTimeout(initConnectionChrome, 0);
    else window.addEventListener('load', initConnectionChrome);

    // runtime-update 定位 Agent 组的运行时卡；update 打开应用更新组，两类更新分列。
    function showUpdate(runtime=false) {
      return runtime
        ? openSettingsGroup('agent',{task:'agent'})
        : openSettingsGroup('app',{task:'app'});
    }

    // 旧更新提示弹窗保留兼容；当前无调用方（update / runtime-update 均改走设置分组）。
    function showUpdateDialog(runtime=false) {showDialog(runtime?'运行时更新':'应用更新',`<div style="color:var(--green);margin:13px 0 18px">${icon('update')}</div><p class="detail-intro">当前未连接${runtime?'运行时管理':'应用更新'}服务，无法检查新版本。</p><p class="dialog-intro" style="margin-top:14px">你可以继续体验书架与离线阅读。正式应用中的更新会在你确认后再下载。</p><div class="dialog-actions"><button class="button primary" data-close>知道了</button></div>`);}
