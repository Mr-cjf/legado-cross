'use strict';

/* 10-assistant.js — 会话列表 + 对话核心（书源调试 workspace='source' / 阅读助手 workspace='reader'） */

const assistantStreamChunkMs = 70;
const assistantStreamChunkCount = 12;
const assistantMobileQuery = window.matchMedia ? window.matchMedia('(max-width: 599px)') : null;
const assistantSendIcon = '<svg class="icon" viewBox="0 0 24 24" fill="none" aria-hidden="true"><use href="#i-send"/></svg>';
const assistantStopIcon = '<svg class="icon" viewBox="0 0 24 24" fill="none" aria-hidden="true"><rect x="7" y="7" width="10" height="10" rx="2" fill="currentColor"/></svg>';
const assistantToolStatusIcons = {
  queued: '<svg class="icon small" viewBox="0 0 24 24" fill="none" aria-hidden="true"><circle cx="12" cy="12" r="7" stroke="currentColor" stroke-width="1.5" stroke-dasharray="2 3"/></svg>',
  running: '<svg class="icon small assistant-spin" viewBox="0 0 24 24" fill="none" aria-hidden="true"><path d="M12 5a7 7 0 1 0 7 7" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/></svg>',
  ok: '<svg class="icon small" viewBox="0 0 24 24" fill="none" aria-hidden="true"><path d="M5.5 12.5l4.2 4.2L18.5 7.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  failed: '<svg class="icon small" viewBox="0 0 24 24" fill="none" aria-hidden="true"><path d="M7 7l10 10M17 7L7 17" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg>',
  cancelled: '<svg class="icon small" viewBox="0 0 24 24" fill="none" aria-hidden="true"><circle cx="12" cy="12" r="7" stroke="currentColor" stroke-width="1.5"/><path d="M8.5 12h7" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>',
  timeout: '<svg class="icon small" viewBox="0 0 24 24" fill="none" aria-hidden="true"><circle cx="12" cy="12" r="7" stroke="currentColor" stroke-width="1.5"/><path d="M12 8.2v4l2.6 1.7" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>'
};
const assistantToolStatusLabels = {
  queued: '排队',
  running: '运行中',
  ok: '成功',
  failed: '失败',
  cancelled: '已取消',
  timeout: '超时'
};
const assistantQuickSuggestions = {
  source: [
    { label: '新建书源：<URL或站点名>', fill: '新建书源：' },
    { label: '修复书源：@选择书源+描述', fill: '修复书源：@' },
    { label: '解释为什么这个书源搜索失败：@选择书源', fill: '解释为什么这个书源搜索失败：@' }
  ]
};

let assistantWorkspace = 'reader';
let assistantReaderSuggestionsHTML = '';
let assistantRunSeq = 0;
let assistantElapsedTimer = null;
let assistantStreamTimer = null;
let assistantStreamFull = '';
let assistantStreamShown = 0;
let assistantStreamPrompt = '';
let assistantStreamBusy = false;
const assistantRuns = new Map();
const assistantExpandedTools = new Set();
const assistantExpandedToolGroups = new Set();
const assistantToolStartedAt = new Map();

/* ---------- 状态与兼容初始化 ---------- */

function ensureAssistantState() {
  if (!state.assistant || typeof state.assistant !== 'object') state.assistant = {};
  const a = state.assistant;
  if (!Array.isArray(a.sessions)) a.sessions = [];
  if (!a.selectedByWorkspace || typeof a.selectedByWorkspace !== 'object') a.selectedByWorkspace = { source: null, reader: null };
  if (!('source' in a.selectedByWorkspace)) a.selectedByWorkspace.source = null;
  if (!('reader' in a.selectedByWorkspace)) a.selectedByWorkspace.reader = null;
  if (typeof a.sourceEnterToSend !== 'boolean') a.sourceEnterToSend = true;
  if (!Array.isArray(a.modelProfiles)) a.modelProfiles = [];
  if (typeof a.activeId !== 'string' && a.activeId !== null) a.activeId = null;
  if (typeof a.demoKeyConfigured !== 'boolean') a.demoKeyConfigured = false;
  a.sessions = a.sessions.filter(session => session && typeof session === 'object' && typeof session.id === 'string');
  a.sessions.forEach(session => {
    if (session.workspace !== 'source' && session.workspace !== 'reader') session.workspace = 'reader';
    if (typeof session.title !== 'string' || !session.title) session.title = '新会话';
    if (typeof session.titleEdited !== 'boolean') session.titleEdited = false;
    if (!Number.isFinite(Number(session.createdAt))) session.createdAt = Date.now();
    if (!Number.isFinite(Number(session.updatedAt))) session.updatedAt = Number(session.createdAt) || Date.now();
    if (typeof session.contextLost !== 'boolean') session.contextLost = false;
    if (!Array.isArray(session.turns)) session.turns = [];
    if (!Array.isArray(session.drafts)) session.drafts = [];
    session.turns = session.turns.filter(turn => turn && typeof turn === 'object');
    session.turns.forEach(turn => {
      if (typeof turn.id !== 'string' || !turn.id) turn.id = nextAssistantId('turn');
      if (!['idle', 'thinking', 'tool', 'awaiting', 'stopped'].includes(turn.status)) turn.status = 'idle';
      if (!Array.isArray(turn.items)) turn.items = [];
    });
  });
  ['source', 'reader'].forEach(workspace => {
    const selected = a.selectedByWorkspace[workspace];
    const session = selected ? findAssistantSession(selected) : null;
    if (!session || session.workspace !== workspace) a.selectedByWorkspace[workspace] = null;
  });
  return a;
}

function findAssistantSession(sessionId) {
  if (!sessionId || !state.assistant || !Array.isArray(state.assistant.sessions)) return null;
  return state.assistant.sessions.find(session => session.id === sessionId) || null;
}

function findAssistantTurn(session, turnId) {
  if (!session || !Array.isArray(session.turns)) return null;
  return session.turns.find(turn => turn.id === turnId) || null;
}

function nextAssistantId(prefix) {
  return `${prefix}-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 7)}`;
}

function getSelectedAssistantSession() {
  const a = ensureAssistantState();
  const id = a.selectedByWorkspace[assistantWorkspace];
  const session = findAssistantSession(id);
  if (session && session.workspace === assistantWorkspace) return session;
  return null;
}

function sortedAssistantSessions(workspace) {
  const a = ensureAssistantState();
  return a.sessions
    .filter(session => session.workspace === workspace)
    .slice()
    .sort((left, right) => Number(right.updatedAt) - Number(left.updatedAt));
}

function getAssistantWorkspace() {
  return assistantWorkspace;
}

/* ---------- DOM 骨架（幂等补齐，A6 可落盘同结构） ---------- */

function ensureAssistantDom() {
  const layout = $('.assistant-layout');
  if (!layout) return null;
  let tabs = $('#assistant-workspace-tabs');
  if (!tabs) {
    tabs = document.createElement('div');
    tabs.id = 'assistant-workspace-tabs';
    tabs.className = 'assistant-workspaces';
    tabs.setAttribute('role', 'tablist');
    tabs.setAttribute('aria-label', '助手工作区');
    tabs.innerHTML =
      '<button type="button" class="assistant-workspace-tab" role="tab" id="assistant-tab-source" data-assistant-workspace="source">书源调试</button>' +
      '<button type="button" class="assistant-workspace-tab" role="tab" id="assistant-tab-reader" data-assistant-workspace="reader">阅读助手</button>';
    layout.insertBefore(tabs, layout.firstChild);
  }
  let body = $('#assistant-body');
  if (!body) {
    body = document.createElement('div');
    body.id = 'assistant-body';
    body.className = 'assistant-body';
    body.innerHTML =
      '<aside id="assistant-sessions" class="assistant-sessions" aria-label="会话列表">' +
        '<div class="assistant-sessions-head">' +
          '<button type="button" class="button primary assistant-new-session" id="assistant-new" data-assistant-new>新建会话</button>' +
          '<button type="button" class="text-button assistant-clear-sessions" data-assistant-clear-all>清空全部</button>' +
        '</div>' +
        '<p id="assistant-session-empty" class="assistant-session-empty">还没有会话。点「新建会话」开始，或者直接在右侧输入框发送消息。</p>' +
        '<ul id="assistant-session-list" class="assistant-session-list"></ul>' +
      '</aside>' +
      '<section id="assistant-chat" class="assistant-chat" aria-label="对话"></section>';
    layout.appendChild(body);
  }
  const chat = $('#assistant-chat');
  const welcome = $('#assistant-welcome');
  const messages = $('#messages');
  const preview = $('#assistant-stream-preview');
  const status = $('#assistant-status');
  const composerArea = $('.composer-area');
  if (welcome && welcome.parentNode !== chat) chat.appendChild(welcome);
  if (messages && messages.parentNode !== chat) chat.appendChild(messages);
  if (preview && preview.parentNode !== chat) chat.appendChild(preview);
  if (status && status.parentNode !== chat) chat.appendChild(status);
  if (composerArea && composerArea.parentNode !== chat) chat.appendChild(composerArea);
  let hint = $('#assistant-awaiting-hint');
  if (!hint) {
    hint = document.createElement('div');
    hint.id = 'assistant-awaiting-hint';
    hint.className = 'assistant-awaiting-hint';
    hint.setAttribute('role', 'status');
    hint.hidden = true;
  }
  if (composerArea) {
    if (hint.parentNode !== chat || hint.nextSibling !== composerArea) chat.insertBefore(hint, composerArea);
  } else if (hint.parentNode !== chat) {
    chat.appendChild(hint);
  }
  const submitButton = $('.composer button[type="submit"]');
  if (submitButton && !submitButton.id) submitButton.id = 'assistant-send';
  ['#assistant-stop', '#assistant-retry'].forEach(selector => {
    const legacy = $(selector);
    if (legacy) {
      legacy.hidden = true;
      legacy.setAttribute('data-legacy', 'true');
    }
  });
  const suggestions = $('#assistant-welcome .suggestions');
  if (suggestions && !assistantReaderSuggestionsHTML) assistantReaderSuggestionsHTML = suggestions.innerHTML;
  if (tabs) {
    tabs.querySelectorAll('[data-assistant-workspace]').forEach(tab => {
      const active = tab.dataset.assistantWorkspace === assistantWorkspace;
      tab.classList.toggle('active', active);
      tab.setAttribute('aria-selected', active ? 'true' : 'false');
      tab.tabIndex = active ? 0 : -1;
      tab.setAttribute('aria-controls', 'assistant-chat');
    });
  }
  return { layout, tabs, body, chat, welcome, messages, preview, status, hint, composerArea, submitButton };
}

/* ---------- 会话操作 ---------- */

function createAssistantSession(workspace, options) {
  ensureAssistantState();
  const ws = workspace === 'source' ? 'source' : 'reader';
  const now = Date.now();
  const session = {
    id: nextAssistantId('session'),
    workspace: ws,
    title: '新会话',
    titleEdited: false,
    createdAt: now,
    updatedAt: now,
    contextLost: false,
    turns: [],
    drafts: []
  };
  state.assistant.sessions.push(session);
  state.assistant.selectedByWorkspace[ws] = session.id;
  if (!options || !options.silent) {
    save();
    renderAssistant();
  }
  return session;
}

function openAssistantSession(sessionId) {
  const session = findAssistantSession(sessionId);
  if (!session) return;
  assistantWorkspace = session.workspace;
  ensureAssistantState().selectedByWorkspace[assistantWorkspace] = session.id;
  save();
  renderAssistant();
}

function deleteAssistantSession(sessionId) {
  const session = findAssistantSession(sessionId);
  if (!session) return;
  cancelAssistantRun(sessionId);
  const a = ensureAssistantState();
  a.sessions = a.sessions.filter(item => item.id !== sessionId);
  if (a.selectedByWorkspace[session.workspace] === sessionId) {
    const next = sortedAssistantSessions(session.workspace)[0];
    a.selectedByWorkspace[session.workspace] = next ? next.id : null;
  }
  save();
  renderAssistant();
}

function renameAssistantSession(sessionId, title) {
  const session = findAssistantSession(sessionId);
  if (!session) return false;
  const nextTitle = String(title == null ? '' : title).replace(/[\r\n]+/g, ' ').trim().slice(0, 60);
  if (!nextTitle) return false;
  session.title = nextTitle;
  session.titleEdited = true;
  save();
  renderAssistant();
  return true;
}

function clearAssistantSessions() {
  const a = ensureAssistantState();
  a.sessions.forEach(session => cancelAssistantRun(session.id));
  a.sessions = [];
  a.selectedByWorkspace = { source: null, reader: null };
  assistantToolStartedAt.clear();
  save();
  renderAssistant();
}

function setAssistantWorkspace(workspace) {
  const ws = workspace === 'source' ? 'source' : 'reader';
  if (assistantWorkspace === ws) return;
  assistantWorkspace = ws;
  ensureAssistantState();
  save();
  renderAssistant();
}

/* ---------- 对话框：重命名 / 删除 / 清空 ---------- */

function openAssistantRenameDialog(sessionId) {
  const session = findAssistantSession(sessionId);
  if (!session) return;
  showDialog(
    '重命名会话',
    '<p class="dialog-intro">给这段对话起一个方便回想的名字。</p>' +
    '<label class="field-label" for="assistant-rename-input">会话名称</label>' +
    `<input id="assistant-rename-input" class="field" type="text" maxlength="60" autocomplete="off" value="${escapeHTML(session.title || '新会话')}" data-assistant-rename-input="${escapeHTML(session.id)}">` +
    '<div class="dialog-actions">' +
      '<button type="button" class="button outline" data-close>取消</button>' +
      `<button type="button" class="button primary" data-assistant-rename-confirm="${escapeHTML(session.id)}">保存</button>` +
    '</div>'
  );
  const input = $('#assistant-rename-input');
  if (input) {
    input.focus({ preventScroll: true });
    input.select();
  }
}

function confirmAssistantRename() {
  const input = $('#assistant-rename-input');
  if (!input) return;
  const confirmButton = $('[data-assistant-rename-confirm]');
  const sessionId = input.getAttribute('data-assistant-rename-input') || (confirmButton ? confirmButton.dataset.assistantRenameConfirm : '');
  if (!sessionId) return;
  if (!renameAssistantSession(sessionId, input.value)) {
    toast('会话名称不能为空');
    input.focus({ preventScroll: true });
    return;
  }
  const dialog = $('#main-dialog');
  if (dialog) closeDialog(dialog);
  toast('会话已重命名');
}

function openAssistantDeleteDialog(sessionId) {
  const session = findAssistantSession(sessionId);
  if (!session) return;
  showDialog(
    '删除会话',
    `<p class="dialog-intro">确定删除会话「${escapeHTML(session.title || '新会话')}」吗？同时删除该会话全部消息与草案历史，删除后无法恢复。</p>` +
    '<div class="dialog-actions">' +
      '<button type="button" class="button outline" data-close>取消</button>' +
      `<button type="button" class="button primary assistant-danger" data-assistant-confirm-delete="${escapeHTML(session.id)}">删除</button>` +
    '</div>'
  );
}

function performAssistantDelete(sessionId) {
  const dialog = $('#main-dialog');
  if (dialog) closeDialog(dialog);
  deleteAssistantSession(sessionId);
  toast('会话已删除');
}

function openAssistantClearDialog() {
  const a = ensureAssistantState();
  if (!a.sessions.length) {
    toast('没有可清空的会话');
    return;
  }
  showDialog(
    '清空全部会话',
    `<p class="dialog-intro">确定清空全部 ${a.sessions.length} 个会话吗？所有消息、工具记录与草案历史都会一并删除，删除后无法恢复。</p>` +
    '<div class="dialog-actions">' +
      '<button type="button" class="button outline" data-close>取消</button>' +
      '<button type="button" class="button primary assistant-danger" data-assistant-confirm-clear>清空全部</button>' +
    '</div>'
  );
}

/* ---------- 时间与耗时 ---------- */

function formatAssistantTime(timestamp) {
  const value = Number(timestamp);
  if (!Number.isFinite(value) || value <= 0) return '';
  const diff = Date.now() - value;
  if (diff < 60000) return '刚刚';
  if (diff < 3600000) return `${Math.floor(diff / 60000)} 分钟前`;
  if (diff < 86400000) return `${Math.floor(diff / 3600000)} 小时前`;
  const date = new Date(value);
  const now = new Date();
  if (date.getFullYear() === now.getFullYear()) return `${date.getMonth() + 1}月${date.getDate()}日`;
  return `${date.getFullYear()}/${date.getMonth() + 1}/${date.getDate()}`;
}

function assistantFormatDuration(ms) {
  const seconds = Math.max(0, Number(ms) || 0) / 1000;
  return `${seconds.toFixed(1)}s`;
}

function assistantToolDurationText(tool) {
  if (!tool) return '';
  if (tool.status === 'running') {
    const started = assistantToolStartedAt.get(tool.id);
    return `运行中 ${assistantFormatDuration(started ? Date.now() - started : 0)}`;
  }
  if (tool.durationMs != null && tool.durationMs !== '' && Number.isFinite(Number(tool.durationMs))) {
    return assistantFormatDuration(tool.durationMs);
  }
  return '';
}

function updateAssistantElapsedTimer() {
  const session = getSelectedAssistantSession();
  const hasRunning = !!session && session.turns.some(turn =>
    Array.isArray(turn.items) && turn.items.some(item => item && item.kind === 'tool' && item.status === 'running')
  );
  if (hasRunning && !assistantElapsedTimer) {
    assistantElapsedTimer = setInterval(tickAssistantElapsed, 250);
  } else if (!hasRunning && assistantElapsedTimer) {
    clearInterval(assistantElapsedTimer);
    assistantElapsedTimer = null;
  }
}

function tickAssistantElapsed() {
  const session = getSelectedAssistantSession();
  if (!session) return;
  const runningTools = [];
  session.turns.forEach(turn => (turn.items || []).forEach(item => {
    if (item && item.kind === 'tool' && item.status === 'running') runningTools.push(item);
  }));
  if (!runningTools.length) {
    updateAssistantElapsedTimer();
    return;
  }
  const now = Date.now();
  runningTools.forEach(tool => {
    if (!assistantToolStartedAt.has(tool.id)) assistantToolStartedAt.set(tool.id, now);
  });
  $$('[data-assistant-elapsed]').forEach(el => {
    const toolId = el.getAttribute('data-assistant-elapsed');
    const tool = runningTools.find(item => item.id === toolId);
    if (!tool) return;
    const started = assistantToolStartedAt.get(tool.id) || now;
    el.textContent = `运行中 ${assistantFormatDuration(now - started)}`;
    el.setAttribute('data-running', 'true');
  });
}

/* ---------- 渲染：会话列表 ---------- */

function renderAssistantSessions() {
  const list = $('#assistant-session-list');
  const empty = $('#assistant-session-empty');
  if (!list || !empty) return;
  const a = ensureAssistantState();
  const sessions = sortedAssistantSessions(assistantWorkspace);
  const selectedId = a.selectedByWorkspace[assistantWorkspace];
  const clearButton = $('[data-assistant-clear-all]');
  if (clearButton) clearButton.disabled = a.sessions.length === 0;
  const tabs = $('#assistant-workspace-tabs');
  if (tabs) {
    tabs.querySelectorAll('[data-assistant-workspace]').forEach(tab => {
      const active = tab.dataset.assistantWorkspace === assistantWorkspace;
      tab.classList.toggle('active', active);
      tab.setAttribute('aria-selected', active ? 'true' : 'false');
      tab.tabIndex = active ? 0 : -1;
    });
  }
  if (!sessions.length) {
    list.innerHTML = '';
    empty.hidden = false;
    return;
  }
  empty.hidden = true;
  list.innerHTML = sessions.map(session => {
    const active = session.id === selectedId;
    const running = assistantRuns.has(session.id) || session.turns.some(turn => ['thinking', 'tool', 'awaiting'].includes(turn.status));
    return `<li class="assistant-session-item${active ? ' active' : ''}${running ? ' running' : ''}" data-assistant-session="${escapeHTML(session.id)}" data-running="${running ? 'true' : 'false'}">` +
      `<button type="button" class="assistant-session-open" data-assistant-open="${escapeHTML(session.id)}" aria-current="${active ? 'true' : 'false'}">` +
        `<span class="assistant-session-title">${escapeHTML(session.title || '新会话')}</span>` +
        `<span class="assistant-session-meta">${escapeHTML(formatAssistantTime(session.updatedAt))}${session.contextLost ? ' · <span class="assistant-session-context-lost">上下文已丢失</span>' : ''}</span>` +
      '</button>' +
      '<span class="assistant-session-actions">' +
        `<button type="button" class="assistant-session-action" data-assistant-rename="${escapeHTML(session.id)}" aria-label="重命名会话" title="重命名">重命名</button>` +
        `<button type="button" class="assistant-session-action" data-assistant-delete="${escapeHTML(session.id)}" aria-label="删除会话" title="删除">删除</button>` +
      '</span>' +
    '</li>';
  }).join('');
}

/* ---------- 渲染：欢迎区与快捷指令 ---------- */

function renderAssistantWelcome() {
  const welcome = $('#assistant-welcome');
  if (!welcome) return;
  welcome.setAttribute('data-workspace', assistantWorkspace);
  const suggestions = $('.suggestions', welcome);
  if (!suggestions) return;
  if (suggestions.getAttribute('data-workspace') === assistantWorkspace && suggestions.children.length) return;
  if (assistantWorkspace === 'source') {
    suggestions.innerHTML = assistantQuickSuggestions.source.map(item =>
      `<button type="button" class="suggestion" data-assistant-quick data-quick-fill="${escapeHTML(item.fill)}">${escapeHTML(item.label)}</button>`
    ).join('');
  } else if (assistantReaderSuggestionsHTML) {
    suggestions.innerHTML = assistantReaderSuggestionsHTML;
  }
  suggestions.setAttribute('data-workspace', assistantWorkspace);
}

/* ---------- Markdown（仅列表 / 代码块 / 简表，输入先转义） ---------- */

function assistantIsTableSeparator(line) {
  return /\|/.test(line) && /^[\s|:-]+$/.test(line) && /-/.test(line);
}

function assistantSplitTableRow(line) {
  return line.trim().replace(/^\|/, '').replace(/\|$/, '').split('|').map(cell => cell.trim());
}

function assistantMarkdown(text) {
  const escaped = escapeHTML(String(text == null ? '' : text)).replace(/\r\n?/g, '\n');
  const lines = escaped.split('\n');
  const out = [];
  const isFence = line => /^\s*```/.test(line);
  const isListItem = line => /^\s*(?:[-*+]|\d+[.)])\s+/.test(line);
  const isTableStart = index => /\|/.test(lines[index] || '') && index + 1 < lines.length && assistantIsTableSeparator(lines[index + 1]);
  let index = 0;
  while (index < lines.length) {
    const line = lines[index];
    if (isFence(line)) {
      const lang = line.replace(/^\s*```/, '').trim().replace(/[^\w-]/g, '');
      const code = [];
      index += 1;
      while (index < lines.length && !isFence(lines[index])) {
        code.push(lines[index]);
        index += 1;
      }
      index += 1;
      out.push(`<pre class="assistant-code"><code${lang ? ` data-lang="${lang}"` : ''}>${code.join('\n')}</code></pre>`);
      continue;
    }
    if (isTableStart(index)) {
      const header = assistantSplitTableRow(line);
      index += 2;
      const rows = [];
      while (index < lines.length && /\|/.test(lines[index]) && lines[index].trim() !== '') {
        rows.push(assistantSplitTableRow(lines[index]));
        index += 1;
      }
      out.push(
        '<div class="assistant-table-wrap"><table class="assistant-table">' +
        `<thead><tr>${header.map(cell => `<th>${cell}</th>`).join('')}</tr></thead>` +
        `<tbody>${rows.map(row => `<tr>${row.map(cell => `<td>${cell}</td>`).join('')}</tr>`).join('')}</tbody>` +
        '</table></div>'
      );
      continue;
    }
    if (isListItem(line)) {
      const ordered = /^\s*\d+[.)]\s+/.test(line);
      const items = [];
      while (index < lines.length && isListItem(lines[index])) {
        items.push(lines[index].replace(/^\s*(?:[-*+]|\d+[.)])\s+/, ''));
        index += 1;
      }
      const tag = ordered ? 'ol' : 'ul';
      out.push(`<${tag} class="assistant-list">${items.map(item => `<li>${item}</li>`).join('')}</${tag}>`);
      continue;
    }
    if (line.trim() === '') {
      index += 1;
      continue;
    }
    const paragraph = [];
    while (index < lines.length && lines[index].trim() !== '' && !isFence(lines[index]) && !isListItem(lines[index]) && !isTableStart(index)) {
      paragraph.push(lines[index]);
      index += 1;
    }
    out.push(`<p>${paragraph.join('\n')}</p>`);
  }
  return out.join('');
}

/* ---------- 渲染：消息 / 工具卡 / 回合 ---------- */

function renderAssistantMessage(message) {
  const role = message.role === 'user' ? 'user' : (message.role === 'system' ? 'system' : 'agent');
  const text = String(message.text == null ? '' : message.text);
  if (!text.trim() && role !== 'user') return '';
  if (role === 'system') {
    return `<div class="assistant-system-event" data-message-id="${escapeHTML(message.id || '')}" data-role="system" role="status">${escapeHTML(text)}</div>`;
  }
  if (role === 'user') {
    const refs = Array.isArray(message.refs)
      ? message.refs.filter(ref => ref && ref.name).map(ref =>
          `<span class="assistant-ref-chip" data-source-id="${escapeHTML(ref.sourceId == null ? '' : ref.sourceId)}">@${escapeHTML(ref.name)}</span>`
        ).join('')
      : '';
    return `<div class="message user" data-message-id="${escapeHTML(message.id || '')}" data-role="user">` +
      (refs ? `<div class="assistant-message-refs">${refs}</div>` : '') +
      `<div class="assistant-message-text">${escapeHTML(text)}</div>` +
    '</div>';
  }
  return `<div class="message agent" data-message-id="${escapeHTML(message.id || '')}" data-role="agent">` +
    '<small>墨读助手 · 本地示例回答</small>' +
    `<div class="assistant-message-body">${assistantMarkdown(text)}</div>` +
  '</div>';
}

function assistantFormatStructured(value) {
  if (value == null) return '';
  if (typeof value === 'string') {
    try {
      return JSON.stringify(JSON.parse(value), null, 2);
    } catch (_) {
      return value;
    }
  }
  try {
    return JSON.stringify(value, null, 2);
  } catch (_) {
    return String(value);
  }
}

function renderAssistantTool(tool) {
  const id = String(tool.id || nextAssistantId('tool'));
  const status = ['queued', 'running', 'ok', 'failed', 'cancelled', 'timeout'].includes(tool.status) ? tool.status : 'queued';
  const label = assistantToolStatusLabels[status] || '排队';
  const expanded = assistantExpandedTools.has(id);
  if (status === 'running' && !assistantToolStartedAt.has(id)) assistantToolStartedAt.set(id, Date.now());
  const alias = tool.alias || tool.toolName || '工具';
  const durationText = assistantToolDurationText(tool);
  const argsText = assistantFormatStructured(tool.args);
  const isErrorState = status === 'failed' || status === 'timeout';
  const outputSource = isErrorState && tool.error != null && String(tool.error) !== '' ? tool.error : tool.output;
  const outputText = assistantFormatStructured(outputSource);
  const outputPlaceholder = isErrorState
    ? '（无错误信息）'
    : (status === 'running' || status === 'queued' ? '等待输出…' : '（无输出）');
  return `<div class="assistant-tool" data-tool-id="${escapeHTML(id)}" data-tool-status="${status}"${expanded ? ' data-expanded="true"' : ''}>` +
    `<button type="button" class="assistant-tool-head" data-assistant-tool-toggle="${escapeHTML(id)}" aria-expanded="${expanded ? 'true' : 'false'}">` +
      `<span class="assistant-tool-status" data-status="${status}" role="img" aria-label="${escapeHTML(label)}" title="${escapeHTML(label)}">${assistantToolStatusIcons[status]}</span>` +
      `<span class="assistant-tool-alias">${escapeHTML(alias)}</span>` +
      `<span class="assistant-tool-state-label">${escapeHTML(label)}</span>` +
      `<span class="assistant-tool-duration" data-assistant-elapsed="${escapeHTML(id)}"${status === 'running' ? ' data-running="true"' : ''}>${escapeHTML(durationText)}</span>` +
      '<svg class="icon small assistant-tool-chevron" viewBox="0 0 24 24" fill="none" aria-hidden="true"><use href="#i-right"/></svg>' +
    '</button>' +
    `<p class="assistant-tool-summary">${escapeHTML(tool.summary || '')}</p>` +
    `<div class="assistant-tool-detail"${expanded ? '' : ' hidden'}>` +
      `<p class="assistant-tool-detail-row"><span class="assistant-tool-detail-label">工具</span><span class="assistant-tool-detail-value">${escapeHTML(alias)}${tool.toolName && tool.toolName !== alias ? ` · ${escapeHTML(tool.toolName)}` : ''}</span></p>` +
      `<div class="assistant-tool-detail-row"><span class="assistant-tool-detail-label">参数</span><pre class="assistant-tool-pre">${escapeHTML(argsText || '（无参数）')}</pre></div>` +
      `<div class="assistant-tool-detail-row"><span class="assistant-tool-detail-label">${isErrorState ? '错误' : '输出'}</span><pre class="assistant-tool-pre">${escapeHTML(outputText || outputPlaceholder)}</pre></div>` +
      `<div class="assistant-tool-actions"><button type="button" class="text-button" data-assistant-copy-tool="${escapeHTML(id)}">复制</button></div>` +
    '</div>' +
  '</div>';
}

function renderAssistantToolGroup(turn, tools) {
  const groupKey = `${turn.id}:${tools[0].id}`;
  const expanded = assistantExpandedToolGroups.has(groupKey);
  return `<div class="assistant-tool-group" data-tool-group="${escapeHTML(groupKey)}">` +
    `<button type="button" class="assistant-tool-group-toggle" data-assistant-tool-group-toggle="${escapeHTML(groupKey)}" aria-expanded="${expanded ? 'true' : 'false'}">已调用 ${tools.length} 个工具</button>` +
    `<div class="assistant-tool-group-body"${expanded ? '' : ' hidden'}>${tools.map(renderAssistantTool).join('')}</div>` +
  '</div>';
}

function renderAssistantTurnItems(turn) {
  const items = Array.isArray(turn.items) ? turn.items : [];
  let html = '';
  let index = 0;
  while (index < items.length) {
    const item = items[index];
    if (!item || typeof item !== 'object') {
      index += 1;
      continue;
    }
    if (item.kind === 'tool') {
      if (item.status === 'ok') {
        let end = index;
        while (end < items.length && items[end] && items[end].kind === 'tool' && items[end].status === 'ok') end += 1;
        if (end - index >= 3) {
          html += renderAssistantToolGroup(turn, items.slice(index, end));
          index = end;
          continue;
        }
      }
      html += renderAssistantTool(item);
      index += 1;
      continue;
    }
    if (item.kind === 'message') {
      html += renderAssistantMessage(item);
      index += 1;
      continue;
    }
    // 其他单元（审批 / 提问 / 草案引用）的 kind 由对应单元自行渲染，这里跳过未知 kind
    index += 1;
  }
  return html;
}

function renderAssistantTurnStatus(turn) {
  if (!turn) return '';
  if (turn.status === 'thinking') {
    return `<div class="assistant-turn-status" data-turn-status="thinking" role="status">` +
      '<span class="assistant-typing" aria-hidden="true"><span></span><span></span><span></span></span>' +
      '<span class="assistant-turn-label">思考中…</span></div>';
  }
  if (turn.status === 'tool') {
    const runningTool = [...turn.items].reverse().find(item => item && item.kind === 'tool' && (item.status === 'running' || item.status === 'queued'));
    const label = runningTool ? `正在调用工具：${runningTool.alias || runningTool.toolName || '工具'}` : '正在调用工具…';
    return `<div class="assistant-turn-status" data-turn-status="tool" role="status">` +
      '<span class="assistant-typing" aria-hidden="true"><span></span><span></span><span></span></span>' +
      `<span class="assistant-turn-label">${escapeHTML(label)}</span></div>`;
  }
  if (turn.status === 'awaiting') {
    const kind = assistantTurnAwaitingKind(turn);
    const label = kind === 'approval' ? '等待确认工具审批' : (kind === 'question' ? '等待回答问题' : '等待确认草案');
    return `<div class="assistant-turn-status" data-turn-status="awaiting" data-awaiting-kind="${kind}" role="status"><span class="assistant-turn-label">${label}</span></div>`;
  }
  if (turn.status === 'stopped') {
    const canRetry = turn.items.some(item => item && item.kind === 'message' && item.role === 'user');
    return `<div class="assistant-turn-stopped" data-turn-status="stopped">` +
      (canRetry ? `<button type="button" class="text-button assistant-retry-inline" data-assistant-retry="${escapeHTML(turn.id)}">重试</button>` : '') +
    '</div>';
  }
  return '';
}

function renderAssistantSessionMessages(session) {
  const turns = Array.isArray(session.turns) ? session.turns : [];
  return turns.map(turn => {
    if (!turn || !Array.isArray(turn.items)) return '';
    const itemsHtml = renderAssistantTurnItems(turn);
    const statusHtml = renderAssistantTurnStatus(turn);
    if (!itemsHtml && !statusHtml) return '';
    return `<div class="assistant-turn" data-turn-id="${escapeHTML(turn.id)}" data-turn-status="${escapeHTML(turn.status || 'idle')}">${itemsHtml}${statusHtml}</div>`;
  }).join('');
}

function isAssistantTurnActive(turn) {
  return !!turn && ['thinking', 'tool', 'awaiting'].includes(turn.status);
}

/* 待办类型：草案 / 审批 / 提问共用 awaiting，按实际待办决定提示、发送限制与状态迁移 */
function assistantTurnHasPendingApproval(turn) {
  return !!turn && Array.isArray(turn.items) && turn.items.some(item => item && item.kind === 'approval' && (!item.status || item.status === 'pending'));
}

function assistantTurnHasPendingQuestion(turn) {
  return !!turn && Array.isArray(turn.items) && turn.items.some(item => item && item.kind === 'question' && (!item.status || item.status === 'pending'));
}

function assistantTurnAwaitingKind(turn) {
  if (assistantTurnHasPendingApproval(turn)) return 'approval';
  if (assistantTurnHasPendingQuestion(turn)) return 'question';
  return 'draft';
}

function assistantSessionPendingApprovals(session) {
  if (!session || !Array.isArray(session.turns)) return 0;
  let count = 0;
  session.turns.forEach(turn => {
    if (!turn || !Array.isArray(turn.items)) return;
    turn.items.forEach(item => {
      if (item && item.kind === 'approval' && (!item.status || item.status === 'pending')) count += 1;
    });
  });
  return count;
}

function assistantSessionPendingQuestions(session) {
  if (!session || !Array.isArray(session.turns)) return 0;
  let count = 0;
  session.turns.forEach(turn => {
    if (!turn || !Array.isArray(turn.items)) return;
    turn.items.forEach(item => {
      if (item && item.kind === 'question' && (!item.status || item.status === 'pending')) count += 1;
    });
  });
  return count;
}

function assistantSessionPendingDrafts(session) {
  if (!session || !Array.isArray(session.drafts)) return 0;
  return session.drafts.filter(draft => {
    const versions = Array.isArray(draft && draft.versions) ? draft.versions : [];
    const latest = versions[versions.length - 1];
    return !!latest && (latest.status === 'pending-debug' || latest.status === 'pending-confirm');
  }).length;
}

function renderAssistantAwaitingHint(session) {
  const hintEl = $('#assistant-awaiting-hint');
  if (!hintEl) return;
  if (!session) {
    hintEl.hidden = true;
    hintEl.textContent = '';
    return;
  }
  const drafts = assistantSessionPendingDrafts(session);
  const approvals = assistantSessionPendingApprovals(session);
  const questions = assistantSessionPendingQuestions(session);
  const parts = [];
  if (drafts) parts.push(`有 ${drafts} 个草案等待确认`);
  if (approvals) parts.push(`有 ${approvals} 个工具调用等待审批`);
  if (questions) parts.push(`有 ${questions} 个提问等待回答`);
  if (!parts.length && session.turns.some(turn => turn && turn.status === 'awaiting')) {
    parts.push('有 1 个草案等待确认');
  }
  const text = parts.join(' · ');
  hintEl.hidden = !text;
  hintEl.textContent = text;
}

function assistantConnectionReadonly() {
  const layout = $('.assistant-layout') || $('#view-assistant');
  const raw = layout && layout.dataset ? layout.dataset.connectionReadonly : '';
  if (raw === 'true') return true;
  if (raw === 'false') return false;
  if (typeof normalizeAgentMode === 'function' && typeof effectiveConnectionState === 'function') {
    const mode = normalizeAgentMode();
    const stateKey = effectiveConnectionState();
    return !(mode !== 'off' && (stateKey === 'connected' || stateKey === 'degraded'));
  }
  return false;
}

function blockAssistantIfReadonly(actionLabel) {
  if (!assistantConnectionReadonly()) return false;
  toast(`当前会话只读，连接后才能${actionLabel || '发送消息'}`);
  return true;
}

function isAssistantBusy() {
  const session = getSelectedAssistantSession();
  if (!session) return false;
  if (assistantRuns.has(session.id)) return true;
  return session.turns.some(turn => isAssistantTurnActive(turn));
}

/* 09 连接刷新会禁用发送按钮；运行中复用为「停止」时需保持可点击 */
function ensureAssistantSendStopGuard(button) {
  if (!button || button.dataset.stopGuard === 'true' || typeof MutationObserver !== 'function') return;
  button.dataset.stopGuard = 'true';
  const observer = new MutationObserver(() => {
    if (button.dataset.mode === 'stop' && button.disabled) button.disabled = false;
  });
  observer.observe(button, { attributes: true, attributeFilter: ['disabled'] });
}

function updateAssistantSendButton() {
  const button = $('#assistant-send');
  if (!button) return;
  ensureAssistantSendStopGuard(button);
  const busy = isAssistantBusy();
  const mode = busy ? 'stop' : 'send';
  if (button.dataset.mode !== mode) {
    button.dataset.mode = mode;
    if (busy) {
      button.innerHTML = assistantStopIcon;
      button.setAttribute('aria-label', '停止生成');
      button.title = '停止生成';
    } else {
      button.innerHTML = assistantSendIcon;
      button.setAttribute('aria-label', '发送消息');
      button.title = '发送消息';
    }
  }
  const disabled = !busy && assistantConnectionReadonly();
  if (button.disabled !== disabled) button.disabled = disabled;
}

function renderAssistantChat() {
  const messagesEl = $('#messages');
  const welcome = $('#assistant-welcome');
  if (!messagesEl || !welcome) return;
  const session = getSelectedAssistantSession();
  const hasConversation = !!session && session.turns.some(turn => Array.isArray(turn.items) && turn.items.length > 0);
  welcome.hidden = hasConversation;
  renderAssistantWelcome();
  messagesEl.innerHTML = session ? renderAssistantSessionMessages(session) : '';
  const previewEl = $('#assistant-stream-preview');
  if (previewEl) {
    const run = session ? assistantRuns.get(session.id) : null;
    if (run && run.shown > 0) {
      previewEl.hidden = false;
      previewEl.textContent = run.full.slice(0, run.shown);
    } else {
      previewEl.hidden = true;
      previewEl.textContent = '';
    }
  }
  renderAssistantAwaitingHint(session);
  updateAssistantSendButton();
  updateAssistantElapsedTimer();
}

function renderAssistant() {
  ensureAssistantState();
  const dom = ensureAssistantDom();
  if (!dom) return;
  renderAssistantSessions();
  renderAssistantChat();
}

function setAssistantStatus(text) {
  const status = $('#assistant-status');
  if (status) status.textContent = text || '';
}

/* ---------- 流式演示与运行管理 ---------- */

function findAssistantRunByRunId(runId) {
  for (const run of assistantRuns.values()) {
    if (run.runId === runId) return run;
  }
  return null;
}

function cancelAssistantRun(sessionId) {
  if (!sessionId) return null;
  const run = assistantRuns.get(sessionId);
  if (!run) return null;
  clearTimeout(run.timer);
  assistantRuns.delete(sessionId);
  return run;
}

function clearAssistantPreview() {
  const preview = $('#assistant-stream-preview');
  if (preview) {
    preview.hidden = true;
    preview.textContent = '';
  }
}

function abortAssistantStream() {
  const session = getSelectedAssistantSession();
  if (session) cancelAssistantRun(session.id);
  assistantStreamBusy = false;
  assistantStreamTimer = null;
  clearAssistantPreview();
}

function abortAssistantRuns(reason) {
  ensureAssistantState();
  const text = reason === 'disconnect' ? '连接已断开，会话已停止' : '会话已停止';
  state.assistant.sessions.forEach(session => {
    cancelAssistantRun(session.id);
    session.turns.forEach(turn => {
      if (turn.status === 'thinking' || turn.status === 'tool') {
        turn.status = 'stopped';
        turn.items.push({ id: nextAssistantId('msg'), kind: 'message', role: 'system', text, at: Date.now() });
      }
    });
  });
  assistantStreamBusy = false;
  assistantStreamTimer = null;
  assistantToolStartedAt.clear();
  save();
  renderAssistant();
}

function assistantReplyFor(value) {
  const text = String(value || '');
  if (/待读|没读|未读|整理/.test(text)) {
    let pending = [];
    try {
      pending = shelfBooks().filter(book => Number(bookState(book).progress || 0) === 0).map(book => book.title);
    } catch (_) {
      pending = [];
    }
    const list = pending.length
      ? pending.map((title, index) => `${index + 1}. ${title}`).join('\n')
      : '当前书架里没有待读书目。';
    return `帮你把书架里还没读的书整理好了：\n\n${list}\n\n建议先挑一本开篇节奏轻快的，读几章后再决定要不要继续。`;
  }
  if (/推荐|安静|睡前/.test(text)) {
    return '想找一本安静一点的书，可以这样挑：\n\n- 篇幅不长、章节短的书，夜里读起来压力更小\n- 带一点自然与日常气息的故事，收尾不激烈\n- 先读前两章，确认文字节奏合拍再继续\n\n书架里的《雾港来信》就是一个稳妥的选择。';
  }
  if (/雾港|回顾|故事/.test(text)) {
    return '《雾港来信》目前读到「灯塔与旧信」一节：主角沿着退潮后的礁石找到一封没有寄件人的信，信里提到了多年前的一次船难。\n\n接下来可以留意：\n- 信纸上的邮戳日期与船难是否对得上\n- 灯塔看守人为什么一直没有离开港口\n\n你可以直接接着读，读完这一章我们再看下一步。';
  }
  return `收到，关于「${text.slice(0, 40)}」我先按本地示例的方式回应：\n\n1. 这段内容只保存在当前浏览器里，没有发送到任何服务。\n2. 你可以继续追问书的细节，我在书架上找到对应内容后会给你更具体的回答。\n3. 想把结果写进阅读流程，可以切到书源调试工作区，用工具去检查书源。`;
}

function sendMessage(text, options) {
  ensureAssistantState();
  const input = $('#chat-input');
  const raw = typeof text === 'string' ? text : (input ? input.value : '');
  const value = String(raw == null ? '' : raw).trim().slice(0, 1000);
  if (!value) return;
  if (blockAssistantIfReadonly('发送消息')) return;
  if (isAssistantBusy()) {
    const busySession = getSelectedAssistantSession();
    if (busySession && !assistantRuns.has(busySession.id) &&
      (assistantSessionPendingApprovals(busySession) || assistantSessionPendingQuestions(busySession))) {
      toast('请先处理待确认的工具审批或提问');
    }
    return;
  }
  let session = getSelectedAssistantSession();
  if (!session) session = createAssistantSession(assistantWorkspace, { silent: true });
  const firstUserMessage = !session.turns.some(turn =>
    (turn.items || []).some(item => item && item.kind === 'message' && item.role === 'user')
  );
  const now = Date.now();
  const refs = options && Array.isArray(options.refs)
    ? options.refs
        .filter(ref => ref && typeof ref === 'object' && ref.name)
        .map(ref => ({ sourceId: ref.sourceId != null ? String(ref.sourceId) : '', name: String(ref.name) }))
        .slice(0, 8)
    : null;
  const userItem = { id: nextAssistantId('msg'), kind: 'message', role: 'user', text: value, at: now };
  if (refs && refs.length) userItem.refs = refs;
  const turn = { id: nextAssistantId('turn'), status: 'thinking', items: [userItem] };
  session.turns.push(turn);
  if (firstUserMessage && !session.titleEdited) {
    session.title = Array.from(value.replace(/\s+/g, ' ').trim()).slice(0, 32).join('') || '新会话';
  }
  session.updatedAt = now;
  if (input) {
    input.value = '';
    resizeAssistantInput();
  }
  assistantStreamPrompt = value;
  save();
  renderAssistant();
  startAssistantStream(assistantReplyFor(value), { sessionId: session.id, turnId: turn.id });
}

function startAssistantStream(reply, target) {
  ensureAssistantState();
  let session = target && target.sessionId ? findAssistantSession(target.sessionId) : null;
  let turn = null;
  if (session && target && target.turnId) turn = findAssistantTurn(session, target.turnId);
  if (!session) {
    session = getSelectedAssistantSession();
    if (!session) session = createAssistantSession(assistantWorkspace, { silent: true });
  }
  if (!turn && session.turns.length) turn = session.turns[session.turns.length - 1];
  if (!turn) {
    turn = { id: nextAssistantId('turn'), status: 'thinking', items: [] };
    session.turns.push(turn);
  }
  cancelAssistantRun(session.id);
  const runId = ++assistantRunSeq;
  const full = String(reply == null ? '' : reply);
  const run = {
    runId,
    sessionId: session.id,
    turnId: turn.id,
    timer: null,
    full,
    shown: 0,
    chunkSize: Math.max(4, Math.ceil(full.length / assistantStreamChunkCount))
  };
  assistantRuns.set(session.id, run);
  assistantStreamBusy = true;
  assistantStreamFull = full;
  assistantStreamShown = 0;
  turn.status = 'thinking';
  session.updatedAt = Date.now();
  save();
  renderAssistant();
  if (!full.length) {
    finishAssistantStream(runId);
    return run;
  }
  const schedule = () => {
    const active = assistantRuns.get(session.id);
    if (!active || active.runId !== runId) return;
    const liveSession = findAssistantSession(run.sessionId);
    const liveTurn = liveSession ? findAssistantTurn(liveSession, run.turnId) : null;
    if (!liveSession || !liveTurn) {
      cancelAssistantRun(run.sessionId);
      renderAssistant();
      return;
    }
    run.shown = Math.min(run.full.length, run.shown + run.chunkSize);
    assistantStreamShown = run.shown;
    const selected = getSelectedAssistantSession();
    if (selected && selected.id === liveSession.id) {
      const preview = $('#assistant-stream-preview');
      if (preview) {
        preview.hidden = false;
        preview.textContent = run.full.slice(0, run.shown);
      }
    }
    if (run.shown >= run.full.length) {
      finishAssistantStream(runId);
      return;
    }
    run.timer = setTimeout(schedule, assistantStreamChunkMs);
    assistantStreamTimer = run.timer;
  };
  run.timer = setTimeout(schedule, assistantStreamChunkMs);
  assistantStreamTimer = run.timer;
  return run;
}

function finishAssistantStream(runId) {
  const run = findAssistantRunByRunId(runId);
  if (!run) return;
  clearTimeout(run.timer);
  assistantRuns.delete(run.sessionId);
  assistantStreamBusy = false;
  assistantStreamTimer = null;
  const session = findAssistantSession(run.sessionId);
  const turn = session ? findAssistantTurn(session, run.turnId) : null;
  if (!session || !turn) {
    renderAssistant();
    return;
  }
  turn.items.push({ id: nextAssistantId('msg'), kind: 'message', role: 'agent', text: run.full, at: Date.now() });
  turn.status = 'idle';
  session.updatedAt = Date.now();
  save();
  setAssistantStatus('回答已完成 · 本地示例，未发送到任何服务');
  renderAssistant();
}

function stopAssistantStream() {
  const session = getSelectedAssistantSession();
  if (!session) {
    assistantStreamBusy = false;
    assistantStreamTimer = null;
    clearAssistantPreview();
    renderAssistant();
    return;
  }
  const run = cancelAssistantRun(session.id);
  assistantStreamBusy = false;
  assistantStreamTimer = null;
  if (run) {
    const turn = findAssistantTurn(session, run.turnId);
    const partial = run.shown > 0 ? run.full.slice(0, run.shown) : '';
    if (turn) {
      if (partial) {
        turn.items.push({ id: nextAssistantId('msg'), kind: 'message', role: 'agent', text: partial, at: Date.now() });
      }
      turn.items.push({ id: nextAssistantId('msg'), kind: 'message', role: 'system', text: '会话已停止', at: Date.now() });
      turn.status = 'stopped';
      session.updatedAt = Date.now();
      save();
      clearAssistantPreview();
      setAssistantStatus('已停止生成');
      renderAssistant();
      return;
    }
  }
  let stopped = false;
  session.turns.forEach(turn => {
    if (turn.status === 'thinking' || turn.status === 'tool' || turn.status === 'awaiting') {
      turn.status = 'stopped';
      turn.items.push({ id: nextAssistantId('msg'), kind: 'message', role: 'system', text: '会话已停止', at: Date.now() });
      stopped = true;
    }
  });
  if (stopped) {
    session.updatedAt = Date.now();
    save();
    setAssistantStatus('已停止生成');
  }
  clearAssistantPreview();
  renderAssistant();
}

function failAssistantStream(runId) {
  const run = findAssistantRunByRunId(runId);
  if (!run) return;
  clearTimeout(run.timer);
  assistantRuns.delete(run.sessionId);
  assistantStreamBusy = false;
  assistantStreamTimer = null;
  const session = findAssistantSession(run.sessionId);
  const turn = session ? findAssistantTurn(session, run.turnId) : null;
  if (session && turn) {
    turn.status = 'stopped';
    turn.items.push({ id: nextAssistantId('msg'), kind: 'message', role: 'system', text: '生成失败，请重试', at: Date.now() });
    session.updatedAt = Date.now();
    save();
  }
  clearAssistantPreview();
  setAssistantStatus('生成失败');
  renderAssistant();
}

function retryAssistantStream(turnId) {
  ensureAssistantState();
  if (blockAssistantIfReadonly('重试')) return;
  const session = getSelectedAssistantSession();
  if (!session) return;
  let turn = turnId ? findAssistantTurn(session, turnId) : null;
  if (!turn) {
    turn = [...session.turns].reverse().find(item => item.status === 'stopped' || item.status === 'idle') || null;
  }
  if (!turn) return;
  if (turn.status === 'thinking' || turn.status === 'tool') return;
  while (turn.items.length) {
    const last = turn.items[turn.items.length - 1];
    if (last && last.kind === 'message' && last.role === 'system') {
      turn.items.pop();
      continue;
    }
    if (last && last.kind === 'message' && last.role === 'agent') {
      turn.items.pop();
      continue;
    }
    break;
  }
  const userMessage = [...turn.items].reverse().find(item => item && item.kind === 'message' && item.role === 'user');
  if (!userMessage || !String(userMessage.text || '').trim()) return;
  const prompt = String(userMessage.text).trim();
  assistantStreamPrompt = prompt;
  session.updatedAt = Date.now();
  save();
  startAssistantStream(assistantReplyFor(prompt), { sessionId: session.id, turnId: turn.id });
}

function appendAssistantMessage(text) {
  const value = String(text == null ? '' : text).trim();
  if (!value) return;
  const session = getSelectedAssistantSession();
  if (!session) {
    renderAssistant();
    return;
  }
  const turn = [...session.turns].reverse().find(item => item && item.status !== 'stopped' && Array.isArray(item.items));
  const item = { id: nextAssistantId('msg'), kind: 'message', role: 'agent', text: value, at: Date.now() };
  if (turn) {
    turn.items.push(item);
  } else {
    session.turns.push({ id: nextAssistantId('turn'), status: 'idle', items: [item] });
  }
  session.updatedAt = Date.now();
  save();
  renderAssistant();
}

/* ---------- 工具卡与快捷指令交互 ---------- */

function findAssistantToolById(session, toolId) {
  if (!session || !toolId) return null;
  for (const turn of session.turns) {
    const found = (turn.items || []).find(item => item && item.kind === 'tool' && item.id === toolId);
    if (found) return found;
  }
  return null;
}

function assistantToolCopyText(tool) {
  if (!tool) return '';
  if (tool.error != null && String(tool.error) !== '' && (tool.status === 'failed' || tool.status === 'timeout')) return String(tool.error);
  if (tool.output != null && String(tool.output) !== '') return typeof tool.output === 'string' ? tool.output : assistantFormatStructured(tool.output);
  if (tool.error != null && String(tool.error) !== '') return String(tool.error);
  if (tool.args != null) return typeof tool.args === 'string' ? tool.args : assistantFormatStructured(tool.args);
  return tool.summary ? String(tool.summary) : '';
}

function fallbackCopyAssistantText(text, done) {
  try {
    const area = document.createElement('textarea');
    area.value = text;
    area.setAttribute('readonly', '');
    area.style.position = 'fixed';
    area.style.opacity = '0';
    document.body.appendChild(area);
    area.select();
    const ok = document.execCommand('copy');
    area.remove();
    if (ok) done();
    else toast('复制失败，请手动选择文本');
  } catch (_) {
    toast('复制失败，请手动选择文本');
  }
}

function copyAssistantTool(toolId) {
  const session = getSelectedAssistantSession();
  const tool = session ? findAssistantToolById(session, toolId) : null;
  if (!tool) return;
  const text = assistantToolCopyText(tool);
  if (!text) {
    toast('没有可复制的内容');
    return;
  }
  const done = () => toast('已复制工具结果');
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(text).then(done).catch(() => fallbackCopyAssistantText(text, done));
  } else {
    fallbackCopyAssistantText(text, done);
  }
}

function toggleAssistantTool(button) {
  const id = button.getAttribute('data-assistant-tool-toggle');
  if (!id) return;
  const expanded = !assistantExpandedTools.has(id);
  if (expanded) assistantExpandedTools.add(id);
  else assistantExpandedTools.delete(id);
  button.setAttribute('aria-expanded', expanded ? 'true' : 'false');
  const card = button.closest('.assistant-tool');
  if (!card) return;
  if (expanded) card.setAttribute('data-expanded', 'true');
  else card.removeAttribute('data-expanded');
  const detail = card.querySelector('.assistant-tool-detail');
  if (detail) detail.hidden = !expanded;
}

function toggleAssistantToolGroup(button) {
  const key = button.getAttribute('data-assistant-tool-group-toggle');
  if (!key) return;
  const expanded = !assistantExpandedToolGroups.has(key);
  if (expanded) assistantExpandedToolGroups.add(key);
  else assistantExpandedToolGroups.delete(key);
  button.setAttribute('aria-expanded', expanded ? 'true' : 'false');
  const group = button.closest('.assistant-tool-group');
  const body = group ? group.querySelector('.assistant-tool-group-body') : null;
  if (body) body.hidden = !expanded;
}

function useAssistantQuickSuggestion(fill) {
  const input = $('#chat-input');
  if (!input) return;
  input.value = fill || '';
  input.focus({ preventScroll: true });
  resizeAssistantInput();
  try {
    input.setSelectionRange(input.value.length, input.value.length);
  } catch (_) {}
  input.dispatchEvent(new Event('input', { bubbles: true }));
}

/* ---------- 输入框：自适应 / 键盘 / 手机与桌面差异 ---------- */

function assistantIsMobileLayout() {
  if (assistantMobileQuery) return assistantMobileQuery.matches;
  return window.innerWidth <= 599;
}

function resizeAssistantInput() {
  const input = $('#chat-input');
  if (!input) return;
  const style = getComputedStyle(input);
  const lineHeight = parseFloat(style.lineHeight) || 21.6;
  const padding = (parseFloat(style.paddingTop) || 0) + (parseFloat(style.paddingBottom) || 0);
  const maxLines = assistantIsMobileLayout() ? 5 : 8;
  const maxHeight = Math.ceil(lineHeight * maxLines + padding);
  const minHeight = parseFloat(style.minHeight) || 44;
  input.style.maxHeight = `${maxHeight}px`;
  input.style.height = 'auto';
  const scrollHeight = input.scrollHeight;
  const next = Math.max(minHeight, Math.min(scrollHeight, maxHeight));
  const isBorderBox = style.boxSizing === 'border-box';
  input.style.height = `${isBorderBox ? next : Math.max(0, next - padding)}px`;
  input.style.overflowY = scrollHeight > maxHeight ? 'auto' : 'hidden';
}

function handleAssistantInputKeydown(event) {
  if (event.key !== 'Enter') return;
  if (event.isComposing || event.keyCode === 229) {
    // IME 组合输入优先，不发送也不吞掉默认字节
    event.stopImmediatePropagation();
    return;
  }
  if (event.ctrlKey || event.metaKey) {
    event.preventDefault();
    event.stopImmediatePropagation();
    if (isAssistantBusy()) stopAssistantStream();
    else sendMessage();
    return;
  }
  if (assistantIsMobileLayout()) {
    // 手机：回车换行，点发送
    event.stopImmediatePropagation();
    return;
  }
  if (event.shiftKey) {
    event.stopImmediatePropagation();
    return;
  }
  const enterSends = state.assistant ? state.assistant.sourceEnterToSend !== false : true;
  if (!enterSends) {
    event.stopImmediatePropagation();
    return;
  }
  event.preventDefault();
  event.stopImmediatePropagation();
  sendMessage();
}

/* ---------- 全局事件绑定与初始化 ---------- */

document.addEventListener('click', event => {
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;
  const workspaceTab = target.closest('[data-assistant-workspace]');
  if (workspaceTab) {
    setAssistantWorkspace(workspaceTab.dataset.assistantWorkspace);
    return;
  }
  if (target.closest('[data-assistant-new]')) {
    createAssistantSession(assistantWorkspace);
    const input = $('#chat-input');
    if (input) input.focus({ preventScroll: true });
    return;
  }
  const openButton = target.closest('[data-assistant-open]');
  if (openButton) {
    openAssistantSession(openButton.dataset.assistantOpen);
    return;
  }
  const renameButton = target.closest('[data-assistant-rename]');
  if (renameButton) {
    openAssistantRenameDialog(renameButton.dataset.assistantRename);
    return;
  }
  const deleteButton = target.closest('[data-assistant-delete]');
  if (deleteButton) {
    openAssistantDeleteDialog(deleteButton.dataset.assistantDelete);
    return;
  }
  if (target.closest('[data-assistant-clear-all]')) {
    openAssistantClearDialog();
    return;
  }
  if (target.closest('[data-assistant-rename-confirm]')) {
    confirmAssistantRename();
    return;
  }
  const confirmDelete = target.closest('[data-assistant-confirm-delete]');
  if (confirmDelete) {
    performAssistantDelete(confirmDelete.dataset.assistantConfirmDelete);
    return;
  }
  if (target.closest('[data-assistant-confirm-clear]')) {
    const dialog = $('#main-dialog');
    if (dialog) closeDialog(dialog);
    clearAssistantSessions();
    toast('已清空全部会话');
    return;
  }
  const toolToggle = target.closest('[data-assistant-tool-toggle]');
  if (toolToggle) {
    toggleAssistantTool(toolToggle);
    return;
  }
  const groupToggle = target.closest('[data-assistant-tool-group-toggle]');
  if (groupToggle) {
    toggleAssistantToolGroup(groupToggle);
    return;
  }
  const copyTool = target.closest('[data-assistant-copy-tool]');
  if (copyTool) {
    copyAssistantTool(copyTool.dataset.assistantCopyTool);
    return;
  }
  const retryButton = target.closest('[data-assistant-retry]');
  if (retryButton) {
    retryAssistantStream(retryButton.dataset.assistantRetry);
    return;
  }
  const quickButton = target.closest('[data-assistant-quick]');
  if (quickButton) {
    useAssistantQuickSuggestion(quickButton.dataset.quickFill || '');
    return;
  }
  const navButton = target.closest('[data-nav="assistant"]');
  if (navButton) {
    requestAnimationFrame(() => renderAssistant());
  }
});

document.addEventListener('keydown', event => {
  if (event.key !== 'Enter') return;
  const target = event.target;
  if (target && target.id === 'assistant-rename-input') {
    event.preventDefault();
    confirmAssistantRename();
  }
});

(function initAssistant() {
  ensureAssistantState();
  ensureAssistantDom();
  const input = $('#chat-input');
  if (input) {
    input.addEventListener('keydown', handleAssistantInputKeydown);
    input.addEventListener('input', resizeAssistantInput);
  }
  const sendButton = $('#assistant-send');
  if (sendButton) {
    sendButton.addEventListener('click', event => {
      if (sendButton.dataset.mode === 'stop') {
        event.preventDefault();
        event.stopImmediatePropagation();
        stopAssistantStream();
      }
    }, true);
  }
  const legacyStop = $('#assistant-stop');
  if (legacyStop) legacyStop.addEventListener('click', stopAssistantStream);
  const legacyRetry = $('#assistant-retry');
  if (legacyRetry) legacyRetry.addEventListener('click', () => retryAssistantStream());
  window.addEventListener('resize', resizeAssistantInput);
  if (assistantMobileQuery) {
    if (assistantMobileQuery.addEventListener) assistantMobileQuery.addEventListener('change', resizeAssistantInput);
    else if (assistantMobileQuery.addListener) assistantMobileQuery.addListener(resizeAssistantInput);
  }
  renderAssistant();
  resizeAssistantInput();
})();
