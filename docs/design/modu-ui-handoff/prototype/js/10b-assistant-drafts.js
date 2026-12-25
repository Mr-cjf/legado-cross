'use strict';

/* 10b-assistant-drafts.js
 * AI 助手补齐 · A3：书源草案卡、@ 书源引用、草案调试回传与回修、保存确认弹窗。
 * 依赖：01-data.js（state/save/escapeHTML/$/$$/sourceById/assistant 状态）、02-nav.js（toast/showDialog/closeDialog/go）、
 *       06-sources.js（renderSources/canonicalURL/cleanLabel）、
 *       10-assistant.js（会话与回合 API；本文件包装 renderAssistant / sendMessage / finishAssistantStream，不改 10-assistant.js）、
 *       10a-source-diagnostics.js（openDraftSourceDebug / draftDebugSnapshot 窄入口）。
 * 注意：经典脚本，勿改 IIFE / ES module；顶层符号只声明一次；script 顺序在 10a 之后、11-app.js 之前。
 */

/* ===================== 常量 ===================== */

const assistantDraftStatusLabels = {
  'pending-debug': '待调试',
  'pending-confirm': '待确认',
  saved: '已保存',
  discarded: '已放弃',
  superseded: '已被新版本替代'
};

const assistantDraftStepLabels = {
  ruleSearch: '搜索规则',
  ruleExplore: '发现规则',
  ruleBookInfo: '详情规则',
  ruleToc: '目录规则',
  ruleContent: '正文规则'
};

const assistantDraftRuleDefs = [
  { key: 'search', label: '搜索', test: source => !!(source && source.searchUrl && source.ruleSearch && source.ruleSearch.bookList) },
  { key: 'explore', label: '发现', test: source => !!(source && source.exploreUrl && source.ruleExplore && source.ruleExplore.bookList) },
  { key: 'detail', label: '详情', test: source => !!(source && source.ruleBookInfo && Object.keys(source.ruleBookInfo).length > 0) },
  { key: 'toc', label: '目录', test: source => !!(source && source.ruleToc && source.ruleToc.chapterList) },
  { key: 'content', label: '正文', test: source => !!(source && source.ruleContent && source.ruleContent.content) }
];

/* 离线演示夹具：与 01-data.js 的 sourceDebugCases 中 south 池（sourceUrl）对齐，调试只走演示案例，不联网。 */
const assistantDraftFixtures = {
  south: {
    name: '南窗小集',
    group: '日常',
    url: 'https://south.modu.example/',
    bookSourceType: 0,
    searchCapable: true,
    discoverCapable: false,
    searchEnabled: true,
    discoverEnabled: false,
    searchUrl: 'https://south.modu.example/search?q={{key}}',
    exploreUrl: '',
    checkKeyWord: '潮汐',
    ruleSearch: { bookList: 'class.book-list@tag.li', bookUrl: 'tag.a@href', name: 'tag.a@text', author: 'class.author@text' },
    ruleBookInfo: { name: 'class.book-name@text', author: 'class.author@text', intro: 'class.intro@text' },
    ruleToc: { chapterList: 'class.chapter-list@tag.li', chapterName: 'tag.a@text', chapterUrl: 'tag.a@href' },
    ruleContent: { content: 'id.chaptercontent@textNodes' },
    debugInput: { key: '潮汐档案', url: '' }
  }
};

/* ===================== 运行态 ===================== */

const assistantDraftDebug = { ui: null }; // 当前调试面板里的草案身份 { sessionId, draftId, version }
let assistantDraftComposerRefs = [];
let assistantDraftComposerSessionId = null;
let assistantDraftPending = null; // 已发送、等待流结束落草案的意图 { sessionId, turnId, kind, draftId, text, refs }
let assistantDraftRevise = null;  // 点过「继续让 Agent 修改」的草案 { sessionId, draftId }
let assistantDraftComposing = false;

/* ===================== 基础工具 ===================== */

function assistantDraftEsc(value) {
  return escapeHTML(value == null ? '' : String(value));
}

function assistantDraftEnsureState() {
  const a = ensureAssistantState();
  a.sessions.forEach(session => {
    if (!Array.isArray(session.drafts)) session.drafts = [];
    session.drafts = session.drafts.filter(draft => draft && typeof draft === 'object');
    session.drafts.forEach(draft => {
      if (typeof draft.id !== 'string' || !draft.id) draft.id = nextAssistantId('draft');
      if (!Array.isArray(draft.versions)) draft.versions = [];
      draft.versions = draft.versions.filter(version => version && typeof version === 'object');
      draft.versions.forEach(version => {
        if (!Number.isFinite(Number(version.version))) version.version = 1;
        version.version = Number(version.version);
        if (!assistantDraftStatusLabels[version.status]) version.status = 'pending-debug';
        if (!version.source || typeof version.source !== 'object') version.source = {};
        if (!version.ruleFlags || typeof version.ruleFlags !== 'object') version.ruleFlags = assistantDraftRuleFlags(version.source);
        if (!version.fixtureId) version.fixtureId = 'south';
        if (!('lastDebug' in version)) version.lastDebug = null;
      });
    });
  });
  return a;
}

function assistantDraftFind(session, draftId) {
  if (!session || !Array.isArray(session.drafts) || !draftId) return null;
  return session.drafts.find(draft => draft && draft.id === draftId) || null;
}

function assistantDraftLatest(draft) {
  if (!draft || !Array.isArray(draft.versions) || !draft.versions.length) return null;
  return draft.versions[draft.versions.length - 1];
}

function assistantDraftPendingCount(session) {
  if (!session || !Array.isArray(session.drafts)) return 0;
  return session.drafts.filter(draft => {
    const version = assistantDraftLatest(draft);
    return !!version && (version.status === 'pending-debug' || version.status === 'pending-confirm');
  }).length;
}

function assistantDraftRuleFlags(source) {
  const flags = {};
  assistantDraftRuleDefs.forEach(def => { flags[def.key] = !!def.test(source); });
  return flags;
}

function assistantDraftFixture(fixtureId) {
  return assistantDraftFixtures[fixtureId] || assistantDraftFixtures.south;
}

/* ===================== 源包装（不改 10-assistant.js） ===================== */

const assistantDraftBaseRenderAssistant = renderAssistant;
const assistantDraftBaseSendMessage = sendMessage;
const assistantDraftBaseFinishAssistantStream = finishAssistantStream;

renderAssistant = function assistantDraftRenderAssistant() {
  assistantDraftBaseRenderAssistant.apply(this, arguments);
  assistantDraftEnsureState();
  renderAssistantDraftCards();
};

sendMessage = function assistantDraftSendMessage(text, options) {
  const input = $('#chat-input');
  const raw = typeof text === 'string' ? text : (input ? input.value : '');
  const value = String(raw == null ? '' : raw).trim().slice(0, 1000);
  if (!value) return;
  if (blockAssistantIfReadonly('发送消息')) return;
  const beforeSession = getSelectedAssistantSession();
  const beforeTurnCount = beforeSession ? beforeSession.turns.length : 0;
  /* 有待确认草案时回合是 awaiting，A1 视为忙碌；发送前先把 awaiting 降级为 idle，避免发送被拦。 */
  if (beforeSession) assistantDraftDowngradeAwaiting(beforeSession);
  const opts = options && typeof options === 'object' ? { ...options } : {};
  if (!Array.isArray(opts.refs) && assistantDraftComposerRefs.length) {
    opts.refs = assistantDraftComposerRefs.map(ref => ({ sourceId: ref.sourceId, name: ref.name }));
  }
  const sentRefs = Array.isArray(opts.refs) ? opts.refs.map(ref => ({ sourceId: ref.sourceId, name: ref.name })) : [];
  assistantDraftBaseSendMessage(value, opts);
  const active = getSelectedAssistantSession();
  const turn = active && active.turns.length > beforeTurnCount ? active.turns[active.turns.length - 1] : null;
  if (input && input.value === '' && sentRefs.length) {
    assistantDraftComposerRefs = [];
    renderAssistantComposerChips();
  }
  if (!active || !turn) return;
  const revise = assistantDraftRevise && assistantDraftRevise.sessionId === active.id ? assistantDraftRevise : null;
  let intent = null;
  if (revise) {
    intent = { kind: 'revise', draftId: revise.draftId };
    assistantDraftRevise = null;
  } else if (/^新建书源/.test(value)) {
    intent = { kind: 'new', draftId: null };
  } else if (/^修复书源/.test(value)) {
    intent = { kind: 'repair', draftId: null };
  }
  if (intent) {
    const pending = {
      sessionId: active.id,
      turnId: turn.id,
      kind: intent.kind,
      draftId: intent.draftId,
      text: value,
      refs: sentRefs
    };
    /* 演示回复为空时流会在 sendMessage 内同步结束，此时直接落草案，不依赖 finishAssistantStream 回调。 */
    const streamDone = turn.status === 'idle' && turn.items.some(item => item && item.kind === 'message' && item.role === 'agent');
    if (streamDone) assistantDraftApplyIntent(pending);
    else assistantDraftPending = pending;
  }
};

finishAssistantStream = function assistantDraftFinishAssistantStream(runId) {
  const run = findAssistantRunByRunId(runId);
  const sessionId = run ? run.sessionId : null;
  const turnId = run ? run.turnId : null;
  assistantDraftBaseFinishAssistantStream(runId);
  const pending = assistantDraftPending;
  if (!pending || !turnId || pending.turnId !== turnId || pending.sessionId !== sessionId) return;
  assistantDraftPending = null;
  assistantDraftApplyIntent(pending);
};

/* ===================== 草案生成 / 版本 ===================== */

function assistantDraftSourceFromFixture(fixtureId, name) {
  const fixture = assistantDraftFixture(fixtureId);
  return {
    name: name || fixture.name,
    group: fixture.group,
    url: fixture.url,
    local: false,
    type: 0,
    bookSourceType: fixture.bookSourceType,
    enabled: true,
    searchCapable: fixture.searchCapable,
    discoverCapable: fixture.discoverCapable,
    searchEnabled: fixture.searchEnabled,
    discoverEnabled: fixture.discoverEnabled,
    updatedAt: Date.now(),
    inventory: [],
    sections: [],
    searchUrl: fixture.searchUrl,
    exploreUrl: fixture.exploreUrl || '',
    checkKeyWord: fixture.checkKeyWord || '',
    ruleSearch: structuredClone(fixture.ruleSearch),
    ruleBookInfo: structuredClone(fixture.ruleBookInfo),
    ruleToc: structuredClone(fixture.ruleToc),
    ruleContent: structuredClone(fixture.ruleContent)
  };
}

function assistantDraftNameFromText(text, fixture) {
  const rest = String(text || '').replace(/^新建书源\s*[:：]?\s*/, '').trim();
  if (!rest) return fixture.name;
  let candidate = rest;
  if (/^https?:\/\//i.test(candidate)) {
    try { candidate = new URL(candidate).hostname.replace(/^www\./, ''); } catch (_) { candidate = ''; }
  }
  return cleanLabel(candidate, 40) || fixture.name;
}

function assistantDraftApplyIntent(intent) {
  const session = findAssistantSession(intent.sessionId);
  if (!session) return null;
  const now = Date.now();
  const fixtureId = 'south';
  const fixture = assistantDraftFixture(fixtureId);
  let draft = intent.kind === 'revise' && intent.draftId ? assistantDraftFind(session, intent.draftId) : null;
  if (draft) {
    const previous = assistantDraftLatest(draft);
    if (!previous || previous.status === 'saved' || previous.status === 'discarded') draft = null;
  }
  let source;
  let versionNo = 1;
  if (draft) {
    const previous = assistantDraftLatest(draft);
    versionNo = Number(previous.version) + 1;
    source = structuredClone(previous.source || {});
    source.updatedAt = now;
    previous.status = 'superseded';
  } else {
    draft = { id: nextAssistantId('draft'), versions: [] };
    session.drafts.push(draft);
    if (intent.kind === 'repair' && Array.isArray(intent.refs) && intent.refs.length) {
      source = assistantDraftSourceFromFixture(fixtureId, `${intent.refs[0].name}（修复）`);
    } else {
      source = assistantDraftSourceFromFixture(fixtureId, assistantDraftNameFromText(intent.text, fixture));
    }
  }
  draft.versions.push({
    version: versionNo,
    status: 'pending-debug',
    source,
    ruleFlags: assistantDraftRuleFlags(source),
    fixtureId,
    lastDebug: null
  });
  const turn = intent.turnId ? findAssistantTurn(session, intent.turnId) : null;
  if (turn && turn.status !== 'stopped') turn.status = 'awaiting';
  session.updatedAt = now;
  save();
  renderAssistant();
  return draft;
}

function assistantDraftAppendVersion(session, draft, previousVersion) {
  const now = Date.now();
  previousVersion.status = 'superseded';
  const source = structuredClone(previousVersion.source || {});
  source.updatedAt = now;
  const next = {
    version: Number(previousVersion.version) + 1,
    status: 'pending-debug',
    source,
    ruleFlags: assistantDraftRuleFlags(source),
    fixtureId: previousVersion.fixtureId || 'south',
    lastDebug: null
  };
  draft.versions.push(next);
  session.updatedAt = now;
  save();
  renderAssistant();
  return next;
}

function assistantDraftDowngradeAwaiting(session) {
  if (!session || assistantRuns.has(session.id)) return;
  if (session.turns.some(turn => turn && (turn.status === 'thinking' || turn.status === 'tool'))) return;
  let changed = false;
  session.turns.forEach(turn => {
    if (!turn || turn.status !== 'awaiting') return;
    /* 待审批 / 待回答的回合不能降级，仍需用户先处理 */
    if (assistantTurnHasPendingApproval(turn) || assistantTurnHasPendingQuestion(turn)) return;
    turn.status = 'idle';
    changed = true;
  });
  if (changed) save();
}

function assistantDraftMarkTurnsIdle(session) {
  if (!session || assistantDraftPendingCount(session) > 0) return;
  let changed = false;
  session.turns.forEach(turn => {
    if (!turn || turn.status !== 'awaiting') return;
    if (assistantTurnHasPendingApproval(turn) || assistantTurnHasPendingQuestion(turn)) return;
    turn.status = 'idle';
    changed = true;
  });
  if (changed) save();
}

/* ===================== 草案卡渲染 ===================== */

function assistantDraftRuleTagsHtml(flags) {
  return assistantDraftRuleDefs.map(def => {
    const configured = !!(flags && flags[def.key]);
    return `<li class="assistant-rule-tag" data-rule="${def.key}" data-state="${configured ? 'configured' : 'missing'}">${def.label}：${configured ? '✓ 已配置' : '— 未配置'}</li>`;
  }).join('');
}

function assistantDraftCheckText(debug) {
  if (!debug) return '尚未调试';
  if (debug.status === 'passed') return `通过${debug.summary ? ' · ' + debug.summary : ''}`;
  if (debug.status === 'empty') return `${debug.step || '调试'}返回空结果`;
  return `${debug.step || '调试'}失败`;
}

function assistantDraftCardHtml(session, draft, version, options) {
  const opts = options && typeof options === 'object' ? options : {};
  const isLatest = opts.latest === true;
  const status = version.status || 'pending-debug';
  const source = version.source || {};
  const flags = version.ruleFlags || assistantDraftRuleFlags(source);
  const debug = version.lastDebug || null;
  const passed = !!(debug && debug.status === 'passed');
  const failed = !!(debug && (debug.status === 'failed' || debug.status === 'empty'));
  const activeStatus = status === 'pending-debug' || status === 'pending-confirm';
  const sessionId = session ? session.id : '';
  const draftId = draft ? draft.id : '';
  const versionNo = Number(version.version) || 1;
  let actionsHtml = '';
  if (isLatest && activeStatus) {
    actionsHtml = '<div class="assistant-draft-actions">'
      + `<button type="button" class="button outline" data-draft-debug="${assistantDraftEsc(draftId)}">打开调试</button>`
      + (failed ? `<button type="button" class="button primary assistant-draft-resend" data-draft-resend="${assistantDraftEsc(draftId)}">发送结果给 Agent</button>` : '')
      + `<button type="button" class="button ${passed ? 'primary' : 'outline'}" data-draft-save="${assistantDraftEsc(draftId)}"${passed ? '' : ' disabled aria-disabled="true" title="请先通过调试"'}>保存书源</button>`
      + `<button type="button" class="button outline" data-draft-revise="${assistantDraftEsc(draftId)}">继续让 Agent 修改</button>`
      + '</div>';
  } else if (isLatest && status === 'saved') {
    const savedId = version.savedSourceId || '';
    actionsHtml = '<div class="assistant-draft-actions">'
      + '<button type="button" class="button outline" data-nav="sources">在书源中查看</button>'
      + (savedId ? `<button type="button" class="button primary" data-search-source="${assistantDraftEsc(savedId)}">去搜索测试</button>` : '')
      + '</div>';
  }
  const discardHtml = isLatest && activeStatus
    ? `<button type="button" class="text-button assistant-draft-discard" data-draft-discard="${assistantDraftEsc(draftId)}">放弃此草案</button>`
    : '';
  return `<div class="assistant-draft-card" data-draft-id="${assistantDraftEsc(draftId)}" data-draft-version="${versionNo}" data-draft-status="${assistantDraftEsc(status)}" data-draft-session="${assistantDraftEsc(sessionId)}">`
    + '<div class="assistant-draft-head">'
    + `<span class="assistant-draft-title">书源草案 v${versionNo}</span>`
    + `<span class="assistant-draft-badge" data-status="${assistantDraftEsc(status)}">${assistantDraftEsc(assistantDraftStatusLabels[status] || status)}</span>`
    + discardHtml
    + '</div>'
    + '<div class="assistant-draft-body">'
    + `<p class="assistant-draft-name">名称：${assistantDraftEsc(source.name || '未命名书源')}</p>`
    + `<p class="assistant-draft-url">URL：${assistantDraftEsc(source.url || '—')}</p>`
    + `<ul class="assistant-draft-rules">${assistantDraftRuleTagsHtml(flags)}</ul>`
    + `<p class="assistant-draft-check" data-state="${assistantDraftEsc(debug ? debug.status : 'none')}">校验摘要：${assistantDraftEsc(assistantDraftCheckText(debug))}</p>`
    + (failed ? `<p class="assistant-draft-failure" data-state="failed">失败步骤：${assistantDraftEsc(debug.step || '调试')} · ${assistantDraftEsc((debug.failure && debug.failure.reason) || '未取得结果')}</p>` : '')
    + '</div>'
    + actionsHtml
    + '</div>';
}

function assistantDraftItemHtml(session, draft) {
  const versions = Array.isArray(draft.versions) ? draft.versions : [];
  const latest = versions[versions.length - 1];
  if (!latest) return '';
  const older = versions.slice(0, -1);
  const history = older.length
    ? `<details class="assistant-draft-history"><summary>历史版本（${older.length}）</summary>${older.map(version => assistantDraftCardHtml(session, draft, version, {})).join('')}</details>`
    : '';
  return `<div class="assistant-draft-item" data-draft-item="${assistantDraftEsc(draft.id)}">`
    + assistantDraftCardHtml(session, draft, latest, { latest: true })
    + history
    + '</div>';
}

function assistantDraftSyncAwaiting(session) {
  renderAssistantAwaitingHint(session);
  const pending = session ? assistantDraftPendingCount(session) : 0;
  const blocked = !!session && (assistantSessionPendingApprovals(session) > 0 || assistantSessionPendingQuestions(session) > 0);
  const sendButton = $('#assistant-send');
  if (sendButton && session && pending && !blocked && sendButton.dataset.mode === 'stop') {
    const busy = assistantRuns.has(session.id) || session.turns.some(turn => turn && (turn.status === 'thinking' || turn.status === 'tool'));
    if (!busy) {
      sendButton.dataset.mode = 'send';
      sendButton.innerHTML = assistantSendIcon;
      sendButton.setAttribute('aria-label', '发送消息');
      sendButton.title = '发送消息';
      sendButton.disabled = assistantConnectionReadonly();
    }
  }
}

function renderAssistantDraftCards() {
  assistantDraftEnsureComposerDom();
  const session = getSelectedAssistantSession();
  const sessionId = session ? session.id : null;
  if (sessionId !== assistantDraftComposerSessionId) {
    assistantDraftComposerSessionId = sessionId;
    assistantDraftComposerRefs = [];
    assistantDraftRevise = null;
    hideAssistantSourcePicker();
  }
  renderAssistantComposerChips();
  const messagesEl = $('#messages');
  if (messagesEl && session) {
    const drafts = (session.drafts || []).filter(draft => draft && Array.isArray(draft.versions) && draft.versions.length);
    const html = drafts.map(draft => assistantDraftItemHtml(session, draft)).join('');
    if (html) messagesEl.insertAdjacentHTML('beforeend', html);
  }
  assistantDraftSyncAwaiting(session);
}

/* ===================== @ 书源引用（选择器 + 可移除 chip） ===================== */

function assistantDraftEnsureComposerDom() {
  const composerArea = $('.composer-area');
  const form = $('#chat-form') || $('.composer');
  if (!composerArea || !form) return;
  if (!$('#assistant-source-picker')) {
    const picker = document.createElement('div');
    picker.id = 'assistant-source-picker';
    picker.className = 'assistant-source-picker';
    picker.hidden = true;
    picker.setAttribute('role', 'listbox');
    picker.setAttribute('aria-label', '选择要引用的书源');
    composerArea.insertBefore(picker, form);
  }
  if (!$('#assistant-ref-chips')) {
    const chips = document.createElement('div');
    chips.id = 'assistant-ref-chips';
    chips.className = 'assistant-ref-chips';
    chips.hidden = true;
    composerArea.insertBefore(chips, form);
  }
}

function renderAssistantSourcePicker() {
  const picker = $('#assistant-source-picker');
  if (!picker) return;
  const sources = (state.sources || []).filter(source => source && typeof source === 'object');
  if (!sources.length) {
    picker.innerHTML = '<p class="quiet">还没有可用书源，可以先到书源页导入。</p>';
    return;
  }
  picker.innerHTML = sources.map(source =>
    `<button type="button" class="assistant-source-pick" role="option" aria-selected="false" tabindex="-1" data-assistant-ref-pick="${assistantDraftEsc(source.id)}">`
    + `<span class="assistant-source-pick-name">${assistantDraftEsc(source.name || source.url || '书源')}</span>`
    + `<span class="quiet">${assistantDraftEsc(source.group || '未分组')}</span>`
    + '</button>'
  ).join('');
}

function assistantDraftSourceOptions() {
  const picker = $('#assistant-source-picker');
  if (!picker || picker.hidden) return [];
  return Array.from(picker.querySelectorAll('[data-assistant-ref-pick]'));
}

function assistantDraftPickerSelect(options, index) {
  options.forEach((option, i) => option.setAttribute('aria-selected', i === index ? 'true' : 'false'));
}

function assistantDraftPickerStep(delta) {
  const options = assistantDraftSourceOptions();
  if (!options.length) return;
  const current = options.indexOf(document.activeElement);
  const next = current < 0 ? (delta > 0 ? 0 : options.length - 1) : (current + delta + options.length) % options.length;
  assistantDraftPickerSelect(options, next);
  const target = options[next];
  if (typeof target.focus === 'function') target.focus({ preventScroll: true });
  if (typeof target.scrollIntoView === 'function') target.scrollIntoView({ block: 'nearest' });
}

function showAssistantSourcePicker() {
  const picker = $('#assistant-source-picker');
  if (!picker) return;
  renderAssistantSourcePicker();
  picker.hidden = false;
  picker.dataset.open = 'true';
  assistantDraftPickerSelect(assistantDraftSourceOptions(), 0);
}

function hideAssistantSourcePicker() {
  const picker = $('#assistant-source-picker');
  if (!picker) return;
  picker.hidden = true;
  delete picker.dataset.open;
}

function handleAssistantRefInput(event) {
  const input = event && event.target && event.target.id === 'chat-input' ? event.target : $('#chat-input');
  if (!input) return;
  if (event && event.isComposing) return;
  if (assistantDraftComposing) return;
  if (/@$/.test(input.value)) showAssistantSourcePicker();
  else hideAssistantSourcePicker();
}

function renderAssistantComposerChips() {
  const chips = $('#assistant-ref-chips');
  if (!chips) return;
  const refs = assistantDraftComposerRefs;
  chips.hidden = refs.length === 0;
  chips.innerHTML = refs.map(ref =>
    `<span class="assistant-ref-chip" data-source-id="${assistantDraftEsc(ref.sourceId)}">@${assistantDraftEsc(ref.name)}`
    + `<button type="button" class="assistant-ref-remove" data-assistant-ref-remove="${assistantDraftEsc(ref.sourceId)}" aria-label="移除引用 ${assistantDraftEsc(ref.name)}" title="移除引用">×</button>`
    + '</span>'
  ).join('');
}

/* ===================== 草案调试（10a 窄入口 + 结果回传） ===================== */

function openAssistantDraftDebug(sessionId, draftId) {
  const session = findAssistantSession(sessionId);
  const draft = session ? assistantDraftFind(session, draftId) : null;
  const version = draft ? assistantDraftLatest(draft) : null;
  if (!session || !draft || !version) { toast('未找到该草案'); return; }
  if (version.status !== 'pending-debug' && version.status !== 'pending-confirm') { toast('该草案已不可调试'); return; }
  if (typeof openDraftSourceDebug !== 'function') { toast('调试面板暂不可用'); return; }
  const fixtureId = version.fixtureId || 'south';
  const fixture = assistantDraftFixture(fixtureId);
  const source = structuredClone(version.source || {});
  /* 虚拟 id + 夹具 URL：只在调试会话内使用，不写 state.sources，也不污染已保存书源统计。 */
  source.id = `draft-debug-${draft.id}-v${version.version}`;
  source.url = fixture.url;
  const input = version.lastDebug && version.lastDebug.params
    ? { key: version.lastDebug.params.key || '', url: version.lastDebug.params.url || '' }
    : { key: (fixture.debugInput && fixture.debugInput.key) || '', url: (fixture.debugInput && fixture.debugInput.url) || '' };
  const opened = openDraftSourceDebug({ sessionId: session.id, draftId: draft.id, version: version.version, fixtureId, source, input });
  if (opened) assistantDraftDebug.ui = { sessionId: session.id, draftId: draft.id, version: version.version };
  else toast('调试面板打开失败');
}

function assistantDraftDebugStep(field) {
  const key = String(field || '').split('.')[0];
  return assistantDraftStepLabels[key] || '调试';
}

function assistantDraftLastDebugFromSnapshot(snap) {
  const state = snap ? snap.resultState : '';
  const status = state === 'ok' ? 'passed' : state === 'empty' ? 'empty' : 'failed';
  const matched = snap && snap.lastCase ? snap.lastCase : null;
  const field = matched && matched.hit ? matched.hit.field : '';
  const step = assistantDraftDebugStep(field);
  let summary = '';
  if (matched && matched.final) {
    summary = String(matched.final.value || '');
    if (!summary && Array.isArray(matched.final.items)) summary = matched.final.items.join('、');
  }
  const failure = matched && matched.failure ? { reason: String(matched.failure.reason || '') } : null;
  return {
    status,
    caseId: matched && matched.id ? String(matched.id) : '',
    step,
    summary,
    failure,
    params: { key: snap && snap.input ? snap.input.key : '', url: snap && snap.input ? snap.input.url : '' },
    runId: snap ? snap.runId : null,
    at: Date.now()
  };
}

function assistantDraftSyncDebug() {
  const ui = assistantDraftDebug.ui;
  if (!ui || typeof draftDebugSnapshot !== 'function') return;
  const snap = draftDebugSnapshot();
  if (!snap || snap.draftId !== ui.draftId || snap.sessionId !== ui.sessionId) return;
  if (!['ok', 'empty', 'failed'].includes(snap.resultState)) return;
  const session = findAssistantSession(ui.sessionId);
  const draft = session ? assistantDraftFind(session, ui.draftId) : null;
  const version = draft ? draft.versions.find(item => Number(item.version) === Number(ui.version)) : null;
  if (!session || !draft || !version) return;
  if (version.status === 'saved' || version.status === 'discarded' || version.status === 'superseded') return;
  if (version.lastDebug && version.lastDebug.runId === snap.runId) return;
  version.lastDebug = assistantDraftLastDebugFromSnapshot(snap);
  version.status = version.lastDebug.status === 'passed' ? 'pending-confirm' : 'pending-debug';
  session.updatedAt = Date.now();
  save();
  renderAssistant();
}

function appendDraftSystemMessage(session, text) {
  const now = Date.now();
  const turn = [...session.turns].reverse().find(item => item && Array.isArray(item.items));
  const message = { id: nextAssistantId('msg'), kind: 'message', role: 'system', text, at: now };
  if (turn) {
    turn.items.push(message);
    if (turn.status !== 'stopped') turn.status = 'awaiting';
  } else {
    session.turns.push({ id: nextAssistantId('turn'), status: 'awaiting', items: [message] });
  }
  session.updatedAt = now;
}

function assistantDraftDebugReturnLabel(lastDebug) {
  if (!lastDebug) return '未运行';
  if (lastDebug.status === 'passed') return '全部通过';
  if (lastDebug.status === 'empty') return '结果为空';
  return `${lastDebug.step || '调试'}失败`;
}

function assistantDraftSendDebugReturn(snap) {
  const session = findAssistantSession(snap.sessionId);
  const draft = session ? assistantDraftFind(session, snap.draftId) : null;
  if (!session || !draft) { toast('原会话已不存在，无法回传调试结果'); return; }
  const version = draft.versions.find(item => Number(item.version) === Number(snap.version));
  if (!version) { toast('未找到对应的草案版本'); return; }
  if (version.status === 'saved' || version.status === 'discarded' || version.status === 'superseded') { toast('该草案版本已结束，未重复发送'); return; }
  if (!['ok', 'empty', 'failed'].includes(snap.resultState)) { toast('请先运行一次调试，再发送结果给 Agent'); return; }
  const lastDebug = assistantDraftLastDebugFromSnapshot(snap);
  if (version.lastDebugReturnRunId && lastDebug.runId && version.lastDebugReturnRunId === lastDebug.runId) { toast('该调试结果已发送'); return; }
  version.lastDebug = lastDebug;
  version.lastDebugReturnRunId = lastDebug.runId;
  session.updatedAt = Date.now();
  appendDraftSystemMessage(session, `已发送调试结果（v${version.version} · ${assistantDraftDebugReturnLabel(lastDebug)}）`);
  if (lastDebug.status === 'passed') {
    version.status = 'pending-confirm';
    save();
    renderAssistant();
    toast('调试通过，草案等待确认');
    return;
  }
  assistantDraftAppendVersion(session, draft, version);
  toast('已发送调试结果，Agent 生成了新版本草案');
}

function resendAssistantDraftFailure(sessionId, draftId) {
  const session = findAssistantSession(sessionId);
  const draft = session ? assistantDraftFind(session, draftId) : null;
  const version = draft ? assistantDraftLatest(draft) : null;
  if (!session || !draft || !version) return;
  if (!version.lastDebug || !['failed', 'empty'].includes(version.lastDebug.status)) { toast('没有可回传的失败结果，请先打开调试'); return; }
  if (version.status !== 'pending-debug' && version.status !== 'pending-confirm') return;
  appendDraftSystemMessage(session, `已发送调试结果（v${version.version} · ${assistantDraftDebugReturnLabel(version.lastDebug)}）`);
  assistantDraftAppendVersion(session, draft, version);
  toast('已发送调试结果，Agent 生成了新版本草案');
}

/* ===================== 保存确认弹窗 ===================== */

function assistantDraftFindConflict(name, url) {
  const sources = state.sources || [];
  const byName = name ? sources.find(source => source && source.name === name) : null;
  if (byName) return byName;
  const byUrl = url ? sources.find(source => source && source.url === url) : null;
  return byUrl || null;
}

function assistantDraftAvailableCopyName(base) {
  const taken = new Set((state.sources || []).map(source => source && source.name).filter(Boolean));
  let index = 1;
  let candidate = `${base} 副本`;
  while (taken.has(candidate)) {
    index += 1;
    candidate = `${base} 副本 ${index}`;
  }
  return candidate;
}

function assistantDraftNewSourceId() {
  return `external-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 7)}`;
}

function openAssistantDraftSaveDialog(sessionId, draftId) {
  const session = findAssistantSession(sessionId);
  const draft = session ? assistantDraftFind(session, draftId) : null;
  const version = draft ? assistantDraftLatest(draft) : null;
  if (!session || !draft || !version) { toast('未找到该草案'); return; }
  if (version.status !== 'pending-debug' && version.status !== 'pending-confirm') { toast('该草案当前不可保存'); return; }
  if (!version.lastDebug || version.lastDebug.status !== 'passed') { toast('请先通过调试'); return; }
  const source = version.source || {};
  const flags = version.ruleFlags || assistantDraftRuleFlags(source);
  const rulesHtml = assistantDraftRuleDefs.map(def => {
    const configured = !!(flags && flags[def.key]);
    return `<span class="tag assistant-draft-rule-tag" data-rule="${def.key}" data-state="${configured ? 'configured' : 'missing'}">${def.label}：${configured ? '✓ 已配置' : '— 未配置'}</span>`;
  }).join('');
  const conflict = assistantDraftFindConflict(source.name || '', source.url || '');
  const conflictNote = conflict
    ? (conflict.name === (source.name || '') ? '同名' : '') + (conflict.url === (source.url || '') ? '同地址' : '') || '同名或同地址'
    : '';
  const conflictHtml = conflict
    ? '<div class="assistant-draft-conflict" id="draft-save-conflict">'
      + `<p class="quiet">书源库中已存在${assistantDraftEsc(conflictNote)}的书源：${assistantDraftEsc(conflict.name)}（${assistantDraftEsc(conflict.url)}）</p>`
      + '<div class="assistant-draft-conflict-options" role="radiogroup" aria-label="冲突处理方式">'
      + '<label><input type="radio" name="draft-save-conflict" value="new" checked> 新建（保留现有书源，另存一条）</label>'
      + `<label><input type="radio" name="draft-save-conflict" value="overwrite"> 覆盖同名书源（保留书源 ID，覆盖「${assistantDraftEsc(conflict.name)}」）</label>`
      + '<label><input type="radio" name="draft-save-conflict" value="copy"> 另存为副本（自动加后缀，可改名）</label>'
      + '</div>'
      + '</div>'
    : '';
  const html = `<div class="assistant-draft-save" data-draft-save-form data-session-id="${assistantDraftEsc(session.id)}" data-draft-id="${assistantDraftEsc(draft.id)}" data-draft-version="${Number(version.version) || 1}">`
    + '<p class="dialog-intro">确认后才会写入书源库；未确认前的调试与草案不会改动已保存书源。</p>'
    + '<label class="field-label" for="draft-save-name">书源名称</label>'
    + `<input id="draft-save-name" class="field" type="text" maxlength="80" autocomplete="off" value="${assistantDraftEsc(source.name || '')}">`
    + '<label class="field-label" for="draft-save-url">URL</label>'
    + `<input id="draft-save-url" class="field" type="text" autocomplete="off" value="${assistantDraftEsc(source.url || '')}">`
    + '<label class="field-label" for="draft-save-group">分组</label>'
    + `<input id="draft-save-group" class="field" type="text" maxlength="40" autocomplete="off" value="${assistantDraftEsc(source.group || '未分组')}">`
    + `<div class="assistant-draft-save-rules"><span class="quiet">规则标签</span>${rulesHtml}</div>`
    + conflictHtml
    + '<p class="field-error" id="draft-save-error" role="alert"></p>'
    + '<div class="dialog-actions"><button type="button" class="button outline" data-close>取消</button><button type="button" class="button primary" data-draft-save-confirm>保存</button></div>'
    + '</div>';
  showDialog('保存书源', html);
  const nameInput = $('#draft-save-name');
  if (nameInput) {
    nameInput.focus({ preventScroll: true });
    nameInput.select();
  }
}

function confirmAssistantDraftSave() {
  const form = $('[data-draft-save-form]');
  if (!form) return;
  const errorEl = $('#draft-save-error');
  const fail = message => { if (errorEl) errorEl.textContent = message; };
  const sessionId = form.getAttribute('data-session-id');
  const draftId = form.getAttribute('data-draft-id');
  const versionNo = Number(form.getAttribute('data-draft-version'));
  const session = findAssistantSession(sessionId);
  const draft = session ? assistantDraftFind(session, draftId) : null;
  const version = draft ? draft.versions.find(item => Number(item.version) === versionNo) : null;
  const latest = draft ? assistantDraftLatest(draft) : null;
  if (!session || !draft || !version) { fail('草案已不存在，请关闭后重试。'); return; }
  if (latest !== version || (version.status !== 'pending-confirm' && version.status !== 'pending-debug')) {
    fail('草案版本或状态已变化，请关闭后重新确认。');
    return;
  }
  if (!version.lastDebug || version.lastDebug.status !== 'passed') { fail('请先通过调试再保存。'); return; }
  const nameInput = $('#draft-save-name');
  const urlInput = $('#draft-save-url');
  const groupInput = $('#draft-save-group');
  const name = cleanLabel(nameInput ? nameInput.value : '', 80);
  if (!name) {
    fail('书源名称不能为空。');
    if (nameInput) nameInput.focus({ preventScroll: true });
    return;
  }
  let url = '';
  try {
    url = canonicalURL(urlInput ? urlInput.value : '');
  } catch (error) {
    fail((error && error.message) || '书源地址无效。');
    if (urlInput) urlInput.focus({ preventScroll: true });
    return;
  }
  const group = cleanLabel(groupInput ? groupInput.value : '', 40) || '未分组';
  const choiceInput = form.querySelector('input[name="draft-save-conflict"]:checked');
  const choice = choiceInput ? choiceInput.value : '';
  if (conflictMissingChoice(choice)) {
    fail('书源库中出现了同名或同地址书源，请关闭后重新确认冲突处理方式。');
    return;
  }
  const conflict = assistantDraftFindConflict(name, url);
  if (!conflict && choice === 'overwrite') { fail('当前没有可覆盖的同名书源，请选择「新建」或「另存为副本」。'); return; }
  if (conflict && !choice) { fail('书源库中出现了同名或同地址书源，请关闭后重新确认冲突处理方式。'); return; }
  let savedSourceId = '';
  let savedName = name;
  try {
    if (choice === 'overwrite') {
      const index = (state.sources || []).findIndex(source => source && source.id === conflict.id);
      if (index < 0) { fail('要覆盖的书源已变化，请关闭后重新确认。'); return; }
      const existing = state.sources[index];
      const nextSource = { ...structuredClone(version.source || {}), id: existing.id, name, url, group, updatedAt: Date.now() };
      state.sources[index] = nextSource;
      savedSourceId = existing.id;
      savedName = nextSource.name;
    } else if (choice === 'copy') {
      const copyName = assistantDraftAvailableCopyName(name);
      const nextSource = { ...structuredClone(version.source || {}), id: assistantDraftNewSourceId(), name: copyName, url, group, updatedAt: Date.now() };
      state.sources.push(nextSource);
      savedSourceId = nextSource.id;
      savedName = copyName;
    } else {
      const nextSource = { ...structuredClone(version.source || {}), id: assistantDraftNewSourceId(), name, url, group, updatedAt: Date.now() };
      state.sources.push(nextSource);
      savedSourceId = nextSource.id;
      savedName = nextSource.name;
    }
  } catch (error) {
    fail((error && error.message) || '保存失败，请重试。');
    return;
  }
  /* 一次写入：书源库 + 草案徽章 */
  version.status = 'saved';
  version.savedSourceId = savedSourceId;
  version.source = { ...(version.source || {}), name: savedName, url, group };
  session.updatedAt = Date.now();
  assistantDraftMarkTurnsIdle(session);
  save();
  const dialog = $('#main-dialog');
  if (dialog) closeDialog(dialog);
  if (typeof renderSources === 'function') renderSources();
  renderAssistant();
  toast(`已保存书源「${savedName}」`);
}

/* 表单里有冲突单选项，但用户尚未选择（或选项缺失）。 */
function conflictMissingChoice(choice) {
  const form = $('[data-draft-save-form]');
  if (!form) return false;
  const hasRadios = !!form.querySelector('input[name="draft-save-conflict"]');
  return hasRadios && !choice;
}

/* ===================== 放弃草案 / 继续修改 ===================== */

function openAssistantDraftDiscardDialog(sessionId, draftId) {
  const session = findAssistantSession(sessionId);
  const draft = session ? assistantDraftFind(session, draftId) : null;
  const version = draft ? assistantDraftLatest(draft) : null;
  if (!session || !draft || !version) return;
  if (version.status !== 'pending-debug' && version.status !== 'pending-confirm') { toast('该草案已不可放弃'); return; }
  showDialog(
    '放弃草案',
    `<p class="dialog-intro">确定放弃「${assistantDraftEsc((version.source && version.source.name) || '书源草案')}」v${Number(version.version) || 1} 吗？放弃后草案不可再保存，也不会写入书源库。</p>`
    + '<div class="dialog-actions"><button type="button" class="button outline" data-close>取消</button>'
    + `<button type="button" class="button primary" data-draft-discard-confirm="${assistantDraftEsc(draft.id)}" data-draft-discard-session="${assistantDraftEsc(session.id)}">放弃此草案</button></div>`
  );
}

function confirmAssistantDraftDiscard(draftId, sessionId) {
  const dialog = $('#main-dialog');
  if (dialog) closeDialog(dialog);
  const session = findAssistantSession(sessionId);
  const draft = session ? assistantDraftFind(session, draftId) : null;
  const version = draft ? assistantDraftLatest(draft) : null;
  if (!session || !draft || !version) return;
  if (version.status !== 'pending-debug' && version.status !== 'pending-confirm') { toast('该草案已不可放弃'); return; }
  version.status = 'discarded';
  session.updatedAt = Date.now();
  assistantDraftMarkTurnsIdle(session);
  save();
  renderAssistant();
  toast('已放弃草案');
}

function useAssistantDraftRevise(sessionId, draftId) {
  const session = findAssistantSession(sessionId);
  const draft = session ? assistantDraftFind(session, draftId) : null;
  const version = draft ? assistantDraftLatest(draft) : null;
  if (!session || !draft || !version) return;
  if (version.status !== 'pending-debug' && version.status !== 'pending-confirm') return;
  assistantDraftRevise = { sessionId: session.id, draftId: draft.id };
  if (typeof useAssistantQuickSuggestion === 'function') useAssistantQuickSuggestion('请修改以下问题：');
}

/* ===================== 事件 ===================== */

function assistantDraftCardSessionId(button) {
  const card = button ? button.closest('.assistant-draft-card[data-draft-id]') : null;
  if (card && card.getAttribute('data-draft-session')) return card.getAttribute('data-draft-session');
  const session = getSelectedAssistantSession();
  return session ? session.id : '';
}

function pickAssistantSource(sourceId) {
  const source = sourceById(sourceId);
  if (!source) return;
  const input = $('#chat-input');
  if (input) {
    input.value = input.value.replace(/@$/, '');
    if (typeof resizeAssistantInput === 'function') resizeAssistantInput();
    if (typeof input.focus === 'function') input.focus({ preventScroll: true });
  }
  if (!assistantDraftComposerRefs.some(ref => ref.sourceId === String(source.id))) {
    if (assistantDraftComposerRefs.length >= 8) toast('一次最多引用 8 个书源');
    else assistantDraftComposerRefs.push({ sourceId: String(source.id), name: String(source.name || source.url || '书源') });
  }
  hideAssistantSourcePicker();
  renderAssistantComposerChips();
}

function handleAssistantDraftClick(event) {
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;
  /* 10a 的 document click 监听更早注册，调试已在其回调里跑完；这里同步结果回草案。 */
  assistantDraftSyncDebug();

  const pickButton = target.closest('[data-assistant-ref-pick]');
  if (pickButton) {
    pickAssistantSource(pickButton.getAttribute('data-assistant-ref-pick'));
    event.preventDefault();
    return;
  }

  const removeButton = target.closest('[data-assistant-ref-remove]');
  if (removeButton) {
    const id = removeButton.getAttribute('data-assistant-ref-remove');
    assistantDraftComposerRefs = assistantDraftComposerRefs.filter(ref => ref.sourceId !== id);
    renderAssistantComposerChips();
    event.preventDefault();
    return;
  }

  const saveConfirm = target.closest('[data-draft-save-confirm]');
  if (saveConfirm) {
    event.preventDefault();
    confirmAssistantDraftSave();
    return;
  }

  const discardConfirm = target.closest('[data-draft-discard-confirm]');
  if (discardConfirm) {
    event.preventDefault();
    confirmAssistantDraftDiscard(discardConfirm.getAttribute('data-draft-discard-confirm'), discardConfirm.getAttribute('data-draft-discard-session'));
    return;
  }

  const debugSend = target.closest('[data-draft-debug-send]');
  if (debugSend) {
    event.preventDefault();
    assistantDraftSyncDebug();
    const snap = typeof draftDebugSnapshot === 'function' ? draftDebugSnapshot() : null;
    if (!snap || !['ok', 'empty', 'failed'].includes(snap.resultState)) { toast('请先运行一次调试，再发送结果给 Agent'); return; }
    const dialog = $('#main-dialog');
    if (dialog) closeDialog(dialog);
    assistantDraftDebug.ui = null;
    assistantDraftSendDebugReturn(snap);
    return;
  }

  const debugButton = target.closest('[data-draft-debug]');
  if (debugButton) {
    event.preventDefault();
    openAssistantDraftDebug(assistantDraftCardSessionId(debugButton), debugButton.getAttribute('data-draft-debug'));
    return;
  }

  const saveButton = target.closest('[data-draft-save]');
  if (saveButton) {
    event.preventDefault();
    openAssistantDraftSaveDialog(assistantDraftCardSessionId(saveButton), saveButton.getAttribute('data-draft-save'));
    return;
  }

  const reviseButton = target.closest('[data-draft-revise]');
  if (reviseButton) {
    event.preventDefault();
    useAssistantDraftRevise(assistantDraftCardSessionId(reviseButton), reviseButton.getAttribute('data-draft-revise'));
    return;
  }

  const resendButton = target.closest('[data-draft-resend]');
  if (resendButton) {
    event.preventDefault();
    resendAssistantDraftFailure(assistantDraftCardSessionId(resendButton), resendButton.getAttribute('data-draft-resend'));
    return;
  }

  const discardButton = target.closest('[data-draft-discard]');
  if (discardButton) {
    event.preventDefault();
    openAssistantDraftDiscardDialog(assistantDraftCardSessionId(discardButton), discardButton.getAttribute('data-draft-discard'));
    return;
  }

  const picker = $('#assistant-source-picker');
  if (picker && !picker.hidden && !target.closest('#assistant-source-picker') && !target.closest('#chat-input')) {
    hideAssistantSourcePicker();
  }
}

function handleAssistantDraftKeydown(event) {
  if (event.key !== 'Enter' || event.isComposing) return;
  assistantDraftSyncDebug();
}

function handleAssistantSourcePickerKeydown(event) {
  const picker = $('#assistant-source-picker');
  if (!picker || picker.hidden || event.isComposing) return;
  const target = event.target instanceof Element ? event.target : null;
  const inInput = !!target && target.id === 'chat-input';
  const inPicker = !!target && !!target.closest('#assistant-source-picker');
  if (!inInput && !inPicker) return;
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    event.preventDefault();
    event.stopPropagation();
    assistantDraftPickerStep(event.key === 'ArrowDown' ? 1 : -1);
    return;
  }
  if (event.key === 'Escape') {
    event.preventDefault();
    event.stopPropagation();
    hideAssistantSourcePicker();
    const input = $('#chat-input');
    if (input) input.focus({ preventScroll: true });
    return;
  }
  if (event.key === 'Enter' && inInput) {
    const options = assistantDraftSourceOptions();
    if (!options.length) return;
    event.preventDefault();
    event.stopPropagation();
    const active = options.find(option => option.getAttribute('aria-selected') === 'true') || options[0];
    pickAssistantSource(active.getAttribute('data-assistant-ref-pick'));
  }
}

/* ===================== 启动 ===================== */

(function initAssistantDrafts() {
  assistantDraftEnsureState();
  assistantDraftEnsureComposerDom();
  const input = $('#chat-input');
  if (input) {
    input.addEventListener('compositionstart', () => { assistantDraftComposing = true; });
    input.addEventListener('compositionend', () => {
      assistantDraftComposing = false;
      handleAssistantRefInput({ target: input });
    });
    input.addEventListener('input', handleAssistantRefInput);
  }
  const dialog = $('#main-dialog');
  if (dialog) {
    dialog.addEventListener('close', () => {
      assistantDraftDebug.ui = null;
      hideAssistantSourcePicker();
    });
  }
  document.addEventListener('click', handleAssistantDraftClick);
  document.addEventListener('keydown', handleAssistantDraftKeydown);
  document.addEventListener('keydown', handleAssistantSourcePickerKeydown, true);
  renderAssistant();
})();
