'use strict';

    function applyTheme() {
      document.documentElement.dataset.theme=state.theme;
      $('meta[name="theme-color"]').content=state.theme==='dark'?'#13201b':'#f8f7f3';
      $$('[data-action="theme"]').forEach(button=>{if(button.classList.contains('icon-button'))button.innerHTML=icon(state.theme==='dark'?'sun':'moon');button.setAttribute('aria-label',state.theme==='dark'?'切换日间模式':'切换夜间模式');button.title=button.getAttribute('aria-label');});
      $('#theme-state').textContent=state.theme==='dark'?'已开启':'未开启';
    }
    function toggleTheme() {state.theme=state.theme==='dark'?'light':'dark';applyTheme();save();}
    function showSort() {
      const options=[['recent','最近阅读'],['title','书名顺序'],['progress','阅读进度']];
      showDialog('书架排序',`<p class="dialog-intro">用你习惯的方式，安放每一本书。</p>${options.map(([key,title])=>`<button class="choice-row" data-sort="${key}">${title}<span class="check-slot">${state.sort===key?icon('check','small'):''}</span></button>`).join('')}`);
    }
    // 接入六态：data-state 用英文键，文案用 connectionStates 中的中文。
    const connectionStateKeys = {
      disconnected: '未连接',
      idle: '未连接',
      connecting: '连接中',
      connected: '已连接',
      degraded: '降级',
      reconnecting: '断线重连',
      error: '错误',
    };
    // 三个本地服务状态各自独立，不强制同步。
    const connectionRuntime = { state: 'idle', services: { mcp: 'idle', debug: 'idle', web: 'idle' } };

    function connectionStateText(key) { return connectionStateKeys[key] || connectionStateKeys.idle; }

    function setConnectionState(key) {
      const stateKey = connectionStateKeys[key] ? key : 'idle';
      connectionRuntime.state = stateKey;
      const node = $('#connection-state');
      if (node) {
        node.textContent = connectionStateText(stateKey);
        node.dataset.state = stateKey;
      }
      return stateKey;
    }

    function setServiceState(serviceId, key) {
      if (!connectionServices.some(service => service.id === serviceId)) return null;
      const stateKey = connectionStateKeys[key] ? key : 'idle';
      connectionRuntime.services[serviceId] = stateKey;
      const node = $(`#service-${serviceId}`);
      if (node) {
        node.textContent = connectionStateText(stateKey);
        node.dataset.state = stateKey;
      }
      return stateKey;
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
      connectionServices.forEach(service => {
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
      return panel;
    }

    function syncConnectionPanel(panel) {
      const note = panel.querySelector('#connection-demo-note');
      if (note) note.textContent = connectionDemoNote;
      const stateNode = panel.querySelector('#connection-state');
      if (stateNode) {
        stateNode.textContent = connectionStateText(connectionRuntime.state);
        stateNode.dataset.state = connectionRuntime.state;
      }
      panel.querySelectorAll('.service-state-row').forEach(row => {
        const node = row.querySelector('.service-state');
        const service = connectionServices.find(item => item.id === node?.dataset.service);
        if (!service) return;
        const label = row.querySelector('span');
        if (label && label !== node) label.textContent = `${service.label} ${service.address}`;
        const stateKey = connectionRuntime.services[service.id] || 'idle';
        if (node) {
          node.textContent = connectionStateText(stateKey);
          node.dataset.state = stateKey;
        }
      });
      return panel;
    }

    function showConnection() {
      const labels={embedded:'内嵌助手',external:'外部 Agent',off:'暂不开启'};
      const notes={embedded:'由应用管理独立运行时，在应用内配置模型后使用。当前页面不启动运行时，也不读取任何本机凭据。',external:'连接已运行的外部 Agent。正式应用可通过本地 MCP 接入，当前页面仅保存所选模式，不开启端口。',off:'保持纯粹的离线阅读，随时可以回到这里重新开启。'};
      const keptPanel = $('#connection-panel');
      if (keptPanel) {
        keptPanel.hidden = true;
        if (keptPanel.parentElement) keptPanel.parentElement.removeChild(keptPanel);
      }
      showDialog('Agent 接入',`<p class="dialog-intro">为阅读多添一位同行者。选择你习惯的接入方式。</p><div class="mode-options">${Object.entries(labels).map(([key,label])=>`<button class="mode-option ${state.agentMode===key?'active':''}" data-agent-mode="${key}" aria-pressed="${state.agentMode===key}">${label}</button>`).join('')}</div><div class="connection-note"><strong>${labels[state.agentMode]||labels.embedded}</strong>${notes[state.agentMode]||notes.embedded}</div><p class="info-note">${icon('info','small')}<span>尚未连接服务。这里的接入选择只用于本地体验，不会访问网络或保存 API 密钥。</span></p><div class="dialog-actions"><button class="button outline" data-action="runtime-update">检查运行时更新</button><button class="button primary" data-close>记住选择</button></div>`);
      const content = $('#dialog-content');
      const modeOptions = content ? content.querySelector('.mode-options') : null;
      if (!content || !modeOptions) return;
      const panel = keptPanel || createConnectionPanel();
      syncConnectionPanel(panel);
      panel.hidden = false;
      content.insertBefore(panel, modeOptions);
    }
    function showUpdate(runtime=false) {showDialog(runtime?'运行时更新':'应用更新',`<div style="color:var(--green);margin:13px 0 18px">${icon('update')}</div><p class="detail-intro">当前未连接${runtime?'运行时管理':'应用更新'}服务，无法检查新版本。</p><p class="dialog-intro" style="margin-top:14px">你可以继续体验书架与离线阅读。正式应用中的更新会在你确认后再下载。</p><div class="dialog-actions"><button class="button primary" data-close>知道了</button></div>`);}
