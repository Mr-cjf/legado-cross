'use strict';

/* 10c-assistant-embedded.js
 * AI 助手补齐 · A4：内嵌卡片（审批 / 提问）、停止并重启确认、模型配置两级对话框（列表 → 编辑）。
 * 依赖：01-data.js（state / save / escapeHTML / $ / $$）、02-nav.js（toast / showDialog / closeDialog）、
 *       10-assistant.js（state.assistant、ensureAssistantState、getSelectedAssistantSession、getAssistantWorkspace、
 *       createAssistantSession、nextAssistantId、isAssistantBusy、renderAssistant）。
 * 注意：经典脚本，勿改 IIFE / ES module；顶层符号只声明一次；不改 10-assistant.js，
 *       加载时保存原 renderAssistant 引用并赋值为「原函数 + renderEmbeddedCards()」包装。
 *       A6 接线：<script src="js/10c-assistant-embedded.js"> 放在 10b 之后、11-app.js 之前。
 */

const EMBEDDED_MODEL_PROVIDERS = ['deepseek-official', 'openai-compatible', 'deepseek'];
const EMBEDDED_REASONING_EFFORT_OPTIONS = [
  { value: '', label: '不设置' },
  { value: 'off', label: '关闭（off）' },
  { value: 'low', label: '低（low）' },
  { value: 'high', label: '高（high）' },
  { value: 'max', label: '最高（max）' }
];
const EMBEDDED_DEFAULT_PROFILE_FIELDS = {
  provider: 'deepseek-official',
  model: 'deepseek-v4-flash',
  baseURL: '',
  proxyURL: '',
  reasoningEffort: '',
  maxTokens: ''
};
const EMBEDDED_DEMO_KEY_PLACEHOLDER = 'sk-demo-…（仅演示，不保存明文）';

/* 模型配置对话框状态（不持久化）：stage 'list' | 'edit' */
const assistantEmbeddedModel = {
  stage: 'list',
  profileId: null,
  draft: null,
  advancedOpen: false,
  apiKeyInput: '',
  pendingDeleteId: null,
  pendingClearKey: false,
  pendingRestart: null
};

/* ===================== 基础工具（模型档案） ===================== */

function embeddedEnsureState() {
  const assistant = state && state.assistant;
  if (!assistant || typeof assistant !== 'object') return false;
  if (!Array.isArray(assistant.modelProfiles)) assistant.modelProfiles = [];
  if (assistant.modelProfiles.length === 0) {
    assistant.modelProfiles.push({ id: 'profile-1', provider: 'deepseek-official', model: 'deepseek-v4-flash' });
  }
  const activeExists = assistant.modelProfiles.some(profile => profile && profile.id === assistant.activeId);
  if (!activeExists) assistant.activeId = assistant.modelProfiles[0].id;
  if (typeof assistant.demoKeyConfigured !== 'boolean') assistant.demoKeyConfigured = false;
  return true;
}

function embeddedActiveProfile() {
  if (!embeddedEnsureState()) return null;
  const assistant = state.assistant;
  return assistant.modelProfiles.find(profile => profile && profile.id === assistant.activeId) || assistant.modelProfiles[0] || null;
}

function embeddedProfileName(profile) {
  if (!profile) return '';
  const name = String(profile.name == null ? '' : profile.name).trim();
  return name || String(profile.model || '').trim() || '未命名模型';
}

function embeddedProfileSummary(profile) {
  if (!profile) return '';
  return [profile.provider, profile.model].filter(Boolean).join(' · ');
}

function embeddedKeyStateText() {
  return state.assistant.demoKeyConfigured ? '已保存（不显示）' : '未填写';
}

function nextEmbeddedModelProfileId() {
  const used = new Set(state.assistant.modelProfiles.map(profile => profile && profile.id));
  let index = 1;
  while (used.has(`profile-${index}`)) index += 1;
  return `profile-${index}`;
}

function embeddedProfilesFieldEqual(a, b) {
  if (!a || !b) return false;
  const sameText = ['provider', 'model', 'baseURL', 'proxyURL', 'reasoningEffort']
    .every(key => String(a[key] == null ? '' : a[key]).trim() === String(b[key] == null ? '' : b[key]).trim());
  const sameTokens = String(a.maxTokens == null ? '' : a.maxTokens).trim() === String(b.maxTokens == null ? '' : b.maxTokens).trim();
  return sameText && sameTokens;
}

/* ===================== 模型配置：一级「模型列表」 ===================== */

function openModelProfilesDialog() {
  embeddedEnsureState();
  const ctx = assistantEmbeddedModel;
  ctx.stage = 'list';
  ctx.profileId = null;
  ctx.draft = null;
  ctx.apiKeyInput = '';
  ctx.advancedOpen = false;
  ctx.pendingDeleteId = null;
  ctx.pendingClearKey = false;
  ctx.pendingRestart = null;
  renderModelProfilesList();
}

function renderModelProfilesList() {
  if (!embeddedEnsureState()) return;
  const assistant = state.assistant;
  const active = embeddedActiveProfile();
  const items = assistant.modelProfiles.map(profile => {
    const isActive = !!active && profile.id === active.id;
    const name = embeddedProfileName(profile);
    const pendingDelete = assistantEmbeddedModel.pendingDeleteId === profile.id;
    return `<div class="assistant-model-item" data-model-id="${escapeHTML(profile.id)}" data-active="${isActive ? 'true' : 'false'}">
        <div class="assistant-model-item-main">
          <p class="assistant-model-item-name">${escapeHTML(name)}${isActive ? ' <span class="assistant-model-badge">当前使用</span>' : ''}</p>
          <p class="assistant-model-item-meta">${escapeHTML(embeddedProfileSummary(profile))}</p>
        </div>
        <div class="assistant-model-item-actions">
          ${isActive ? '' : `<button type="button" class="button outline" data-assistant-model-use="${escapeHTML(profile.id)}">设为当前</button>`}
          <button type="button" class="button outline" data-assistant-model-edit="${escapeHTML(profile.id)}">编辑</button>
          <button type="button" class="button outline" data-assistant-model-delete="${escapeHTML(profile.id)}">删除</button>
        </div>
        ${pendingDelete ? `<div class="assistant-model-delete-confirm" role="alert">
          <p>将删除「${escapeHTML(name)}」；不会删除已保存的 API Key。</p>
          <div class="assistant-model-delete-confirm-actions">
            <button type="button" class="button outline" data-assistant-model-delete-cancel>取消</button>
            <button type="button" class="button primary" data-assistant-model-delete-confirm data-model-confirm-id="${escapeHTML(profile.id)}">删除</button>
          </div>
        </div>` : ''}
      </div>`;
  }).join('');
  const activeText = active ? `${embeddedProfileName(active)} · ${embeddedProfileSummary(active)}` : '未配置';
  showDialog('模型配置', `<div class="assistant-model-dialog" data-stage="list" data-model-active-id="${escapeHTML(assistant.activeId || '')}">
      <p class="dialog-intro">当前使用：<strong>${escapeHTML(activeText)}</strong></p>
      <div class="assistant-model-list" role="list">
        ${items || '<p class="assistant-model-empty">尚未添加模型配置。</p>'}
      </div>
      <div class="assistant-model-dialog-footer">
        <button type="button" class="button outline" data-assistant-model-add>添加模型</button>
        <button type="button" class="button primary" data-assistant-model-close>完成</button>
      </div>
      <p class="assistant-model-dialog-note">API Key 以明文保存在本机应用数据目录，请勿共享该目录。</p>
    </div>`);
  assistantEmbeddedModel.stage = 'list';
  const mainDialog = $('#main-dialog');
  if (mainDialog) mainDialog.dataset.stage = 'list';
}

/* ===================== 模型配置：二级「编辑 / 添加」 ===================== */

function openModelProfileEditor(profileId) {
  embeddedEnsureState();
  const ctx = assistantEmbeddedModel;
  ctx.pendingDeleteId = null;
  ctx.pendingClearKey = false;
  ctx.apiKeyInput = '';
  ctx.advancedOpen = false;
  if (profileId) {
    const profile = state.assistant.modelProfiles.find(item => item && item.id === profileId);
    if (!profile) {
      toast('未找到该模型配置');
      return;
    }
    ctx.profileId = profile.id;
    ctx.draft = {
      provider: profile.provider || '',
      model: profile.model || '',
      baseURL: profile.baseURL || '',
      proxyURL: profile.proxyURL || '',
      reasoningEffort: profile.reasoningEffort || '',
      maxTokens: profile.maxTokens == null ? '' : String(profile.maxTokens)
    };
  } else {
    ctx.profileId = null;
    ctx.draft = { ...EMBEDDED_DEFAULT_PROFILE_FIELDS };
  }
  renderModelProfileEditor();
}

function renderModelProfileEditor() {
  const ctx = assistantEmbeddedModel;
  const draft = ctx.draft || {};
  const isNew = !ctx.profileId;
  const keyStored = !!state.assistant.demoKeyConfigured && !ctx.pendingClearKey;
  const keyState = ctx.pendingClearKey
    ? '保存后清除已保存的 API Key'
    : (keyStored ? '已保存（不显示）' : '未填写');
  const keyPlaceholder = keyStored ? '留空沿用已保存的 Key' : EMBEDDED_DEMO_KEY_PLACEHOLDER;
  const reasoningOptions = EMBEDDED_REASONING_EFFORT_OPTIONS.map(option => (
    `<option value="${escapeHTML(option.value)}"${option.value === String(draft.reasoningEffort || '') ? ' selected' : ''}>${escapeHTML(option.label)}</option>`
  )).join('');
  const providerOptions = EMBEDDED_MODEL_PROVIDERS.map(value => `<option value="${escapeHTML(value)}"></option>`).join('');
  showDialog(isNew ? '添加模型' : '编辑模型', `<div class="assistant-model-dialog" data-stage="edit" data-model-id="${escapeHTML(ctx.profileId || '')}">
      <div class="assistant-model-field">
        <label for="assistant-model-provider">Provider</label>
        <input class="field" id="assistant-model-provider" type="text" list="assistant-model-provider-options" data-model-field="provider" value="${escapeHTML(draft.provider || '')}" placeholder="deepseek-official" autocomplete="off">
        <datalist id="assistant-model-provider-options">${providerOptions}</datalist>
      </div>
      <div class="assistant-model-field">
        <label for="assistant-model-model">Model</label>
        <input class="field" id="assistant-model-model" type="text" data-model-field="model" value="${escapeHTML(draft.model || '')}" placeholder="deepseek-v4-flash" autocomplete="off">
      </div>
      <button type="button" class="assistant-model-advanced-toggle" data-assistant-model-advanced-toggle aria-expanded="${ctx.advancedOpen ? 'true' : 'false'}">高级设置</button>
      <div class="assistant-model-advanced"${ctx.advancedOpen ? '' : ' hidden'}>
        <div class="assistant-model-field">
          <label for="assistant-model-base-url">Base URL</label>
          <input class="field" id="assistant-model-base-url" type="text" data-model-field="baseURL" value="${escapeHTML(draft.baseURL || '')}" placeholder="留空使用默认地址">
        </div>
        <div class="assistant-model-field">
          <label for="assistant-model-proxy-url">代理 URL</label>
          <input class="field" id="assistant-model-proxy-url" type="text" data-model-field="proxyURL" value="${escapeHTML(draft.proxyURL || '')}" placeholder="留空不使用代理">
        </div>
        <div class="assistant-model-field">
          <label for="assistant-model-reasoning">推理强度</label>
          <select class="field" id="assistant-model-reasoning" data-model-field="reasoningEffort">${reasoningOptions}</select>
        </div>
        <div class="assistant-model-field">
          <label for="assistant-model-max-tokens">Max Tokens</label>
          <input class="field" id="assistant-model-max-tokens" type="text" inputmode="numeric" data-model-field="maxTokens" value="${escapeHTML(draft.maxTokens == null ? '' : String(draft.maxTokens))}" placeholder="留空使用默认值">
        </div>
      </div>
      <div class="assistant-model-field assistant-model-key-field">
        <label for="assistant-model-api-key">API Key</label>
        <input class="field" id="assistant-model-api-key" type="password" autocomplete="off" spellcheck="false" data-assistant-model-key-input value="${escapeHTML(ctx.apiKeyInput || '')}" placeholder="${escapeHTML(keyPlaceholder)}">
        <p class="assistant-model-key-state">${escapeHTML(keyState)}</p>
        ${keyStored ? '<button type="button" class="text-button" data-assistant-model-clear-key>清除 API Key</button>' : ''}
      </div>
      <div class="assistant-model-dialog-footer">
        <button type="button" class="button outline" data-assistant-model-back>返回</button>
        <button type="button" class="button primary" data-assistant-model-save>保存</button>
      </div>
    </div>`);
  ctx.stage = 'edit';
  const mainDialog = $('#main-dialog');
  if (mainDialog) mainDialog.dataset.stage = 'edit';
}

function toggleEmbeddedModelAdvanced() {
  const ctx = assistantEmbeddedModel;
  ctx.advancedOpen = !ctx.advancedOpen;
  const toggle = $('[data-assistant-model-advanced-toggle]');
  const panel = $('.assistant-model-advanced');
  if (toggle) toggle.setAttribute('aria-expanded', ctx.advancedOpen ? 'true' : 'false');
  if (panel) panel.hidden = !ctx.advancedOpen;
}

function readEmbeddedModelDraft() {
  const ctx = assistantEmbeddedModel;
  const draft = ctx.draft || {};
  ['provider', 'model', 'baseURL', 'proxyURL', 'reasoningEffort', 'maxTokens'].forEach(field => {
    const input = document.querySelector(`[data-model-field="${field}"]`);
    if (input) draft[field] = input.value;
  });
  const keyInput = $('#assistant-model-api-key');
  if (keyInput) ctx.apiKeyInput = keyInput.value;
  ctx.draft = draft;
  return draft;
}

function validateEmbeddedModelDraft(draft) {
  const provider = String(draft.provider == null ? '' : draft.provider).trim();
  const model = String(draft.model == null ? '' : draft.model).trim();
  if (!provider) return { field: 'provider', message: '请填写 Provider' };
  if (!model) return { field: 'model', message: '请填写 Model' };
  const baseURL = String(draft.baseURL == null ? '' : draft.baseURL).trim();
  if (baseURL && !/^https?:\/\//i.test(baseURL)) return { field: 'baseURL', message: 'Base URL 需以 http:// 或 https:// 开头' };
  const proxyURL = String(draft.proxyURL == null ? '' : draft.proxyURL).trim();
  if (proxyURL && !/^https?:\/\//i.test(proxyURL)) return { field: 'proxyURL', message: '代理 URL 需以 http:// 或 https:// 开头' };
  const maxTokensRaw = String(draft.maxTokens == null ? '' : draft.maxTokens).trim();
  if (maxTokensRaw && (!/^\d+$/.test(maxTokensRaw) || Number(maxTokensRaw) <= 0)) return { field: 'maxTokens', message: 'Max Tokens 需为正整数' };
  const reasoningEffort = EMBEDDED_REASONING_EFFORT_OPTIONS.some(option => option.value === String(draft.reasoningEffort || ''))
    ? String(draft.reasoningEffort || '')
    : '';
  return {
    values: {
      provider,
      model,
      baseURL,
      proxyURL,
      reasoningEffort,
      maxTokens: maxTokensRaw ? Number(maxTokensRaw) : undefined
    }
  };
}

function focusEmbeddedModelField(field, message) {
  toast(message);
  const ctx = assistantEmbeddedModel;
  if (['baseURL', 'proxyURL', 'maxTokens'].includes(field) && !ctx.advancedOpen) toggleEmbeddedModelAdvanced();
  const input = document.querySelector(`[data-model-field="${field}"]`);
  if (input) input.focus();
}

function applyEmbeddedModelFieldValues(existing, values) {
  existing.provider = values.provider;
  existing.model = values.model;
  if (values.baseURL) existing.baseURL = values.baseURL; else delete existing.baseURL;
  if (values.proxyURL) existing.proxyURL = values.proxyURL; else delete existing.proxyURL;
  if (values.reasoningEffort) existing.reasoningEffort = values.reasoningEffort; else delete existing.reasoningEffort;
  if (values.maxTokens != null) existing.maxTokens = values.maxTokens; else delete existing.maxTokens;
}

function saveEmbeddedModelProfile() {
  const ctx = assistantEmbeddedModel;
  if (!ctx || ctx.stage !== 'edit') return;
  const draft = readEmbeddedModelDraft();
  const result = validateEmbeddedModelDraft(draft);
  if (result.message) {
    focusEmbeddedModelField(result.field, result.message);
    return;
  }
  const values = result.values;
  const assistant = state.assistant;
  const newKey = String(ctx.apiKeyInput || '').trim();
  const pendingClearKey = !!ctx.pendingClearKey;
  const keyChanged = pendingClearKey || newKey !== '';
  const isNew = !ctx.profileId;
  const targetProfileId = isNew ? nextEmbeddedModelProfileId() : ctx.profileId;
  const existing = isNew ? null : assistant.modelProfiles.find(item => item && item.id === targetProfileId);
  if (!isNew && !existing) {
    toast('未找到该模型配置，请返回重试');
    return;
  }
  const changed = isNew || !embeddedProfilesFieldEqual(existing, values) || keyChanged;
  const needRestart = !isNew && assistant.activeId === targetProfileId && changed;

  const applyChanges = () => {
    if (isNew) {
      const profile = { id: targetProfileId, ...values };
      assistant.modelProfiles.push(profile);
    } else {
      applyEmbeddedModelFieldValues(existing, values);
    }
    if (pendingClearKey) assistant.demoKeyConfigured = false;
    else if (newKey !== '') assistant.demoKeyConfigured = true;
    save();
  };

  const backToList = () => {
    ctx.stage = 'list';
    ctx.profileId = null;
    ctx.draft = null;
    ctx.apiKeyInput = '';
    ctx.advancedOpen = false;
    ctx.pendingClearKey = false;
    renderModelProfilesList();
  };

  if (needRestart) {
    requestEmbeddedRestartConfirm(
      applyChanges,
      () => renderModelProfileEditor()
    );
    return;
  }
  applyChanges();
  toast('模型配置已保存');
  backToList();
}

function useEmbeddedModelProfile(profileId) {
  if (!embeddedEnsureState()) return;
  const assistant = state.assistant;
  if (assistant.activeId === profileId) return;
  const target = assistant.modelProfiles.find(item => item && item.id === profileId);
  if (!target) {
    toast('未找到该模型配置');
    return;
  }
  requestEmbeddedRestartConfirm(
    () => {
      assistant.activeId = profileId;
      save();
    },
    () => {
      assistantEmbeddedModel.stage = 'list';
      renderModelProfilesList();
      toast('未切换模型配置');
    }
  );
}

function requestDeleteEmbeddedModelProfile(profileId) {
  if (!embeddedEnsureState()) return;
  if (state.assistant.modelProfiles.length <= 1) {
    toast('至少保留一个模型配置');
    return;
  }
  assistantEmbeddedModel.pendingDeleteId = profileId;
  renderModelProfilesList();
}

function cancelDeleteEmbeddedModelProfile() {
  assistantEmbeddedModel.pendingDeleteId = null;
  renderModelProfilesList();
}

function confirmDeleteEmbeddedModelProfile(profileId) {
  if (!embeddedEnsureState()) return;
  const assistant = state.assistant;
  const ctx = assistantEmbeddedModel;
  const targetId = profileId || ctx.pendingDeleteId || '';
  ctx.pendingDeleteId = null;
  if (assistant.modelProfiles.length <= 1) {
    toast('至少保留一个模型配置');
    renderModelProfilesList();
    return;
  }
  const index = assistant.modelProfiles.findIndex(item => item && item.id === targetId);
  if (index < 0) {
    toast('未找到该模型配置');
    renderModelProfilesList();
    return;
  }
  const deletingActive = assistant.activeId === targetId;
  const applyDelete = () => {
    assistant.modelProfiles.splice(index, 1);
    if (deletingActive) {
      const fallback = assistant.modelProfiles[0];
      assistant.activeId = fallback ? fallback.id : null;
    }
    save();
  };
  if (!deletingActive) {
    applyDelete();
    toast('模型配置已保存');
    renderModelProfilesList();
    return;
  }
  requestEmbeddedRestartConfirm(
    applyDelete,
    () => {
      ctx.stage = 'list';
      renderModelProfilesList();
    }
  );
}

function openEmbeddedClearKeyConfirm() {
  const ctx = assistantEmbeddedModel;
  if (!ctx || ctx.stage !== 'edit' || !state.assistant.demoKeyConfigured) return;
  const keyInput = $('#assistant-model-api-key');
  if (keyInput) ctx.apiKeyInput = keyInput.value;
  showDialog('清除 API Key', `<div class="assistant-model-clear-confirm">
      <p class="dialog-intro">清除后所有模型配置将共用「未填写」状态，需要重新输入 API Key 才能调用模型。已保存的 API Key 不会保留。</p>
      <div class="dialog-actions">
        <button type="button" class="button outline" data-assistant-model-clear-cancel>取消</button>
        <button type="button" class="button primary" data-assistant-model-clear-confirm>清除 API Key</button>
      </div>
    </div>`);
}

function backToEmbeddedModelList() {
  const ctx = assistantEmbeddedModel;
  ctx.stage = 'list';
  ctx.profileId = null;
  ctx.draft = null;
  ctx.apiKeyInput = '';
  ctx.advancedOpen = false;
  ctx.pendingClearKey = false;
  ctx.pendingDeleteId = null;
  renderModelProfilesList();
}

/* ===================== 停止并重启确认（模拟） ===================== */

function requestEmbeddedRestartConfirm(apply, onCancel) {
  const session = embeddedCurrentSession();
  const busy = typeof isAssistantBusy === 'function'
    ? isAssistantBusy()
    : !!(session && Array.isArray(session.turns) && session.turns.some(turn => turn && ['thinking', 'tool', 'awaiting'].includes(turn.status)));
  const detail = busy
    ? '确认后会中断当前回合并停止并重启内嵌 Agent，当前会话上下文会丢失，本地历史仍可查看、可新建会话继续。'
    : '确认后会停止并重启内嵌 Agent，当前会话上下文会丢失，本地历史仍可查看、可新建会话继续。';
  assistantEmbeddedModel.pendingRestart = { apply: apply || null, onCancel: onCancel || null };
  showDialog('停止并重启内嵌 Agent', `<div class="assistant-restart-confirm">
      <p class="dialog-intro">${escapeHTML(detail)}</p>
      <div class="dialog-actions">
        <button type="button" class="button outline" data-assistant-restart-cancel>取消</button>
        <button type="button" class="button primary" data-assistant-restart-confirm>停止并重启</button>
      </div>
    </div>`);
}

function confirmEmbeddedRestart() {
  const pending = assistantEmbeddedModel.pendingRestart;
  if (!pending) return;
  assistantEmbeddedModel.pendingRestart = null;
  if (typeof pending.apply === 'function') pending.apply();
  markAssistantSessionContextLost();
  const dialog = $('#main-dialog');
  if (dialog) closeDialog(dialog);
  renderAssistant();
  toast('已保存，正在重启内嵌 Agent…');
}

function cancelEmbeddedRestart() {
  const pending = assistantEmbeddedModel.pendingRestart;
  if (!pending) return;
  assistantEmbeddedModel.pendingRestart = null;
  if (typeof pending.onCancel === 'function') pending.onCancel();
}

function markAssistantSessionContextLost() {
  const session = embeddedCurrentSession();
  if (!session) return null;
  session.contextLost = true;
  const turns = Array.isArray(session.turns) ? session.turns : (session.turns = []);
  let interrupted = false;
  turns.forEach(turn => {
    if (turn && ['thinking', 'tool', 'awaiting'].includes(turn.status)) {
      turn.status = 'stopped';
      interrupted = true;
    }
  });
  const text = interrupted
    ? '已中断当前回合，会话上下文已丢失，本地历史仍可查看，请新建会话继续'
    : '内嵌 Agent 已重启，会话上下文已丢失，本地历史仍可查看，请新建会话继续';
  const message = { id: nextAssistantId('msg'), kind: 'message', role: 'system', text, at: Date.now() };
  const lastTurn = turns[turns.length - 1];
  if (lastTurn) {
    if (!Array.isArray(lastTurn.items)) lastTurn.items = [];
    lastTurn.items.push(message);
  } else {
    turns.push({ id: nextAssistantId('turn'), status: 'idle', items: [message] });
  }
  session.updatedAt = Date.now();
  save();
  return session;
}

/* ===================== 内嵌卡片：审批 / 提问 ===================== */

function embeddedCurrentSession() {
  return typeof getSelectedAssistantSession === 'function' ? getSelectedAssistantSession() : null;
}

function embeddedFindTurn(turnId) {
  const session = embeddedCurrentSession();
  if (!session || !Array.isArray(session.turns)) return null;
  return session.turns.find(turn => turn && turn.id === turnId) || null;
}

function embeddedFindItem(turn, kind, itemId) {
  if (!turn || !Array.isArray(turn.items)) return null;
  return turn.items.find(item => item && item.kind === kind && item.id === itemId) || null;
}

function findEmbeddedTurnElement(messages, turnId) {
  if (!messages) return null;
  const nodes = messages.querySelectorAll('.assistant-turn');
  for (let index = 0; index < nodes.length; index += 1) {
    if (nodes[index].dataset.turnId === turnId) return nodes[index];
  }
  return null;
}

function embeddedApprovalHtml(turn, item) {
  const status = ['pending', 'allowed', 'rejected'].includes(item.status) ? item.status : 'pending';
  const toolLabel = item.alias
    ? `${item.alias}（${item.toolName || 'tool'}）`
    : (item.toolName || '未知工具');
  const statusText = status === 'allowed' ? '已允许一次' : (status === 'rejected' ? '已拒绝' : '');
  const summary = item.summary ? `<p class="assistant-approval-summary">${escapeHTML(item.summary)}</p>` : '';
  const body = status === 'pending'
    ? `<div class="assistant-approval-actions">
        <button type="button" class="button primary" data-assistant-approval-allow data-approval-turn="${escapeHTML(turn.id)}">允许一次</button>
        <button type="button" class="button outline" data-assistant-approval-deny data-approval-turn="${escapeHTML(turn.id)}">拒绝</button>
      </div>`
    : `<p class="assistant-approval-result" role="status">${escapeHTML(statusText)}</p>`;
  return `<div class="assistant-approval" data-embedded-card data-approval-id="${escapeHTML(item.id)}" data-approval-status="${status}">
    <p class="assistant-approval-head"><span class="assistant-approval-title">工具审批</span><span class="assistant-approval-tool">${escapeHTML(toolLabel)}</span></p>
    ${summary}
    ${body}
  </div>`;
}

function embeddedQuestionHtml(turn, item) {
  const status = ['pending', 'submitted', 'cancelled'].includes(item.status) ? item.status : 'pending';
  const multiple = !!item.multiple;
  const selected = Array.isArray(item.selected) ? item.selected : [];
  const options = Array.isArray(item.options) ? item.options : [];
  const promptId = `assistant-question-prompt-${escapeHTML(item.id)}`;
  const optionsHtml = options.map(option => {
    const active = selected.includes(option.id);
    const role = multiple ? 'checkbox' : 'radio';
    return `<button type="button" class="assistant-question-option" role="${role}" aria-checked="${active ? 'true' : 'false'}" data-assistant-question-option="${escapeHTML(option.id)}" data-question-turn="${escapeHTML(turn.id)}">${escapeHTML(option.label)}</button>`;
  }).join('');
  const textId = `assistant-question-text-${escapeHTML(item.id)}`;
  const body = status === 'pending'
    ? `<label class="assistant-question-text-label" for="${textId}">补充说明（可选）</label>
      <textarea class="assistant-question-text" id="${textId}" rows="2" data-assistant-question-text data-question-turn="${escapeHTML(turn.id)}" placeholder="补充你想说明的内容">${escapeHTML(item.text || '')}</textarea>
      <div class="assistant-question-actions">
        <button type="button" class="button primary" data-assistant-question-submit data-question-turn="${escapeHTML(turn.id)}">提交</button>
        <button type="button" class="button outline" data-assistant-question-cancel data-question-turn="${escapeHTML(turn.id)}">取消</button>
      </div>`
    : `<p class="assistant-question-result" role="status">${status === 'submitted' ? `已提交：${escapeHTML(item.answer || '')}` : '已取消回答'}</p>`;
  return `<div class="assistant-question" data-embedded-card data-question-id="${escapeHTML(item.id)}" data-question-status="${status}" data-question-multiple="${multiple ? 'true' : 'false'}">
    <p class="assistant-question-prompt" id="${promptId}">${escapeHTML(item.question || '请选择')}</p>
    <div class="assistant-question-options" role="${multiple ? 'group' : 'radiogroup'}" aria-labelledby="${promptId}">${optionsHtml}</div>
    ${body}
  </div>`;
}

function renderEmbeddedCards() {
  const messages = $('#messages');
  if (!messages) return;
  messages.querySelectorAll('[data-embedded-card]').forEach(node => node.remove());
  const session = embeddedCurrentSession();
  if (!session) return;

  if (session.contextLost && !messages.querySelector('.assistant-context-lost')) {
    const notice = document.createElement('div');
    notice.className = 'assistant-context-lost';
    notice.setAttribute('data-embedded-card', '');
    notice.setAttribute('role', 'status');
    notice.textContent = '上下文已丢失，本地历史仍可查看，可新建会话继续。';
    messages.insertBefore(notice, messages.firstChild);
  }

  const turns = Array.isArray(session.turns) ? session.turns : [];
  turns.forEach(turn => {
    if (!turn || !Array.isArray(turn.items)) return;
    const cardItems = turn.items.filter(item => item && (item.kind === 'approval' || item.kind === 'question'));
    if (cardItems.length === 0) return;
    let turnEl = findEmbeddedTurnElement(messages, turn.id);
    if (!turnEl) {
      turnEl = document.createElement('div');
      turnEl.className = 'assistant-turn';
      turnEl.dataset.turnId = turn.id;
      turnEl.dataset.turnStatus = turn.status || 'idle';
      messages.appendChild(turnEl);
    }
    cardItems.forEach(item => {
      const wrapper = document.createElement('div');
      wrapper.innerHTML = item.kind === 'approval'
        ? embeddedApprovalHtml(turn, item)
        : embeddedQuestionHtml(turn, item);
      const node = wrapper.firstElementChild;
      if (node) turnEl.appendChild(node);
    });
  });
}

function decideEmbeddedApproval(turnId, approvalId, decision) {
  const turn = embeddedFindTurn(turnId);
  if (!turn) return;
  const item = embeddedFindItem(turn, 'approval', approvalId);
  if (!item || (item.status && item.status !== 'pending')) return;
  const allowed = decision === 'allow';
  item.status = allowed ? 'allowed' : 'rejected';
  item.decidedAt = Date.now();
  if (turn.status === 'awaiting' && !assistantTurnHasPendingApproval(turn) && !assistantTurnHasPendingQuestion(turn)) turn.status = 'idle';
  const label = item.alias || item.toolName || '工具';
  if (!Array.isArray(turn.items)) turn.items = [];
  turn.items.push({
    id: nextAssistantId('msg'),
    kind: 'message',
    role: 'system',
    text: allowed ? `已允许一次：${label}` : `已拒绝：${label}，未调用该工具`,
    at: Date.now()
  });
  const session = embeddedCurrentSession();
  if (session) session.updatedAt = Date.now();
  save();
  renderAssistant();
  toast(allowed ? '已允许一次' : '已拒绝');
}

function embeddedQuestionContext(textarea) {
  if (!textarea) return null;
  const card = textarea.closest('.assistant-question');
  if (!card) return null;
  const questionId = card.dataset.questionId || '';
  const turnId = textarea.dataset.questionTurn || '';
  const turn = embeddedFindTurn(turnId);
  if (!turn) return null;
  const item = embeddedFindItem(turn, 'question', questionId);
  if (!item) return null;
  return { card, turn, item, turnId, questionId };
}

function syncEmbeddedQuestionText(card) {
  if (!card) return;
  const textarea = card.querySelector('[data-assistant-question-text]');
  if (!textarea) return;
  const context = embeddedQuestionContext(textarea);
  if (context && (!context.item.status || context.item.status === 'pending')) {
    context.item.status = 'pending';
    context.item.text = textarea.value;
    save();
  }
}

function toggleEmbeddedQuestionOption(button) {
  const card = button.closest('.assistant-question');
  if (!card) return;
  const turnId = button.dataset.questionTurn || '';
  const questionId = card.dataset.questionId || '';
  const optionId = button.dataset.assistantQuestionOption || '';
  const turn = embeddedFindTurn(turnId);
  if (!turn) return;
  const item = embeddedFindItem(turn, 'question', questionId);
  if (!item || (item.status && item.status !== 'pending')) return;
  item.status = 'pending';
  const multiple = !!item.multiple;
  const selected = Array.isArray(item.selected) ? item.selected.slice() : [];
  const active = selected.includes(optionId);
  const nextSelected = multiple
    ? (active ? selected.filter(id => id !== optionId) : selected.concat(optionId))
    : (active ? [] : [optionId]);
  item.selected = nextSelected;
  card.querySelectorAll('[data-assistant-question-option]').forEach(node => {
    const checked = nextSelected.includes(node.dataset.assistantQuestionOption || '');
    node.setAttribute('aria-checked', checked ? 'true' : 'false');
  });
  const session = embeddedCurrentSession();
  if (session) session.updatedAt = Date.now();
  save();
}

function submitEmbeddedQuestion(turnId, questionId) {
  const turn = embeddedFindTurn(turnId);
  if (!turn) return;
  const item = embeddedFindItem(turn, 'question', questionId);
  if (!item || (item.status && item.status !== 'pending')) return;
  const optionLabels = (Array.isArray(item.selected) ? item.selected : []).map(id => {
    const option = (Array.isArray(item.options) ? item.options : []).find(entry => entry && entry.id === id);
    return option ? option.label : id;
  });
  const text = String(item.text == null ? '' : item.text).trim();
  if (optionLabels.length === 0 && text === '') {
    toast('请选择选项或填写补充说明');
    return;
  }
  const parts = [];
  if (optionLabels.length > 0) parts.push(optionLabels.join(item.multiple ? '、' : ''));
  if (text) parts.push(text);
  const answer = parts.join('；');
  item.status = 'submitted';
  item.answer = answer;
  item.submittedAt = Date.now();
  item.text = text;
  if (turn.status === 'awaiting' && !assistantTurnHasPendingApproval(turn) && !assistantTurnHasPendingQuestion(turn)) turn.status = 'idle';
  if (!Array.isArray(turn.items)) turn.items = [];
  turn.items.push({ id: nextAssistantId('msg'), kind: 'message', role: 'user', text: answer, at: Date.now() });
  const session = embeddedCurrentSession();
  if (session) session.updatedAt = Date.now();
  save();
  renderAssistant();
  toast('已提交回答');
}

function cancelEmbeddedQuestion(turnId, questionId) {
  const turn = embeddedFindTurn(turnId);
  if (!turn) return;
  const item = embeddedFindItem(turn, 'question', questionId);
  if (!item || (item.status && item.status !== 'pending')) return;
  item.status = 'cancelled';
  item.cancelledAt = Date.now();
  if (turn.status === 'awaiting' && !assistantTurnHasPendingApproval(turn) && !assistantTurnHasPendingQuestion(turn)) turn.status = 'idle';
  if (!Array.isArray(turn.items)) turn.items = [];
  turn.items.push({ id: nextAssistantId('msg'), kind: 'message', role: 'system', text: '已取消回答', at: Date.now() });
  const session = embeddedCurrentSession();
  if (session) session.updatedAt = Date.now();
  save();
  renderAssistant();
  toast('已取消回答');
}

/* ===================== 演示入口（供 A6 接线 / 控制台调用） ===================== */

function embeddedEnsureDemoSession() {
  ensureAssistantState();
  let session = embeddedCurrentSession();
  if (!session) {
    const workspace = typeof getAssistantWorkspace === 'function' ? getAssistantWorkspace() : 'reader';
    session = createAssistantSession(workspace, { silent: true });
  }
  if (!session) return null;
  if (!Array.isArray(session.turns)) session.turns = [];
  return session;
}

function demoAssistantApproval() {
  const session = embeddedEnsureDemoSession();
  if (!session) return;
  const now = Date.now();
  session.turns.push({
    id: nextAssistantId('turn'),
    status: 'awaiting',
    items: [
      { id: nextAssistantId('msg'), kind: 'message', role: 'user', text: '帮我检查当前书源能否搜索', at: now },
      {
        id: nextAssistantId('approval'),
        kind: 'approval',
        toolName: 'list_sources',
        alias: '列出本地书源',
        summary: '读取本地书源列表（只读操作，不会修改书源）',
        status: 'pending',
        at: now
      }
    ]
  });
  session.updatedAt = now;
  save();
  renderAssistant();
  toast('已插入演示审批卡');
}

function demoAssistantQuestion(multiple = false) {
  const session = embeddedEnsureDemoSession();
  if (!session) return;
  const now = Date.now();
  const options = [
    { id: 'progress', label: '按阅读进度' },
    { id: 'title', label: '按书名顺序' },
    { id: 'pending', label: '只列待读的书' }
  ];
  session.turns.push({
    id: nextAssistantId('turn'),
    status: 'awaiting',
    items: [
      { id: nextAssistantId('msg'), kind: 'message', role: 'user', text: '帮我整理未读的书', at: now },
      {
        id: nextAssistantId('question'),
        kind: 'question',
        question: multiple ? '你想用哪些方式整理书架？（可多选）' : '你想按哪种方式整理书架？',
        multiple: !!multiple,
        options,
        selected: [],
        text: '',
        status: 'pending',
        at: now
      }
    ]
  });
  session.updatedAt = now;
  save();
  renderAssistant();
  toast(multiple ? '已插入演示多选提问卡' : '已插入演示提问卡');
}

/* ===================== 入口与事件绑定 ===================== */

function ensureEmbeddedAssistantEntry() {
  const head = $('.assistant-head');
  if (!head || $('#assistant-model-open')) return;
  const button = document.createElement('button');
  button.type = 'button';
  button.id = 'assistant-model-open';
  button.className = 'button outline';
  button.setAttribute('data-assistant-model-open', '');
  button.textContent = '模型配置';
  head.appendChild(button);
}

function handleEmbeddedClick(event) {
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;

  if (target.closest('[data-assistant-model-open]')) {
    openModelProfilesDialog();
    return;
  }
  const button = target.closest('button');
  if (!button) return;

  if (button.hasAttribute('data-assistant-model-add')) {
    openModelProfileEditor(null);
    return;
  }
  if (button.hasAttribute('data-assistant-model-close')) {
    const dialog = button.closest('dialog');
    if (dialog) closeDialog(dialog);
    return;
  }
  if (button.dataset.assistantModelEdit) {
    openModelProfileEditor(button.dataset.assistantModelEdit);
    return;
  }
  if (button.dataset.assistantModelUse) {
    useEmbeddedModelProfile(button.dataset.assistantModelUse);
    return;
  }
  if (button.dataset.assistantModelDelete) {
    requestDeleteEmbeddedModelProfile(button.dataset.assistantModelDelete);
    return;
  }
  if (button.hasAttribute('data-assistant-model-delete-cancel')) {
    cancelDeleteEmbeddedModelProfile();
    return;
  }
  if (button.hasAttribute('data-assistant-model-delete-confirm')) {
    confirmDeleteEmbeddedModelProfile(button.dataset.modelConfirmId || assistantEmbeddedModel.pendingDeleteId);
    return;
  }
  if (button.hasAttribute('data-assistant-model-advanced-toggle')) {
    toggleEmbeddedModelAdvanced();
    return;
  }
  if (button.hasAttribute('data-assistant-model-clear-key')) {
    openEmbeddedClearKeyConfirm();
    return;
  }
  if (button.hasAttribute('data-assistant-model-clear-confirm')) {
    assistantEmbeddedModel.pendingClearKey = true;
    assistantEmbeddedModel.apiKeyInput = '';
    renderModelProfileEditor();
    toast('已标记清除，保存后生效');
    return;
  }
  if (button.hasAttribute('data-assistant-model-clear-cancel')) {
    renderModelProfileEditor();
    return;
  }
  if (button.hasAttribute('data-assistant-model-back')) {
    backToEmbeddedModelList();
    return;
  }
  if (button.hasAttribute('data-assistant-model-save')) {
    saveEmbeddedModelProfile();
    return;
  }
  if (button.hasAttribute('data-assistant-restart-confirm')) {
    confirmEmbeddedRestart();
    return;
  }
  if (button.hasAttribute('data-assistant-restart-cancel')) {
    cancelEmbeddedRestart();
    return;
  }
  if (button.hasAttribute('data-assistant-approval-allow') || button.hasAttribute('data-assistant-approval-deny')) {
    const card = button.closest('.assistant-approval');
    const approvalId = card ? card.dataset.approvalId || '' : '';
    const turnId = button.dataset.approvalTurn || '';
    if (approvalId) decideEmbeddedApproval(turnId, approvalId, button.hasAttribute('data-assistant-approval-allow') ? 'allow' : 'deny');
    return;
  }
  if (button.hasAttribute('data-assistant-question-option')) {
    toggleEmbeddedQuestionOption(button);
    return;
  }
  if (button.hasAttribute('data-assistant-question-submit')) {
    const card = button.closest('.assistant-question');
    if (!card) return;
    syncEmbeddedQuestionText(card);
    submitEmbeddedQuestion(button.dataset.questionTurn || '', card.dataset.questionId || '');
    return;
  }
  if (button.hasAttribute('data-assistant-question-cancel')) {
    const card = button.closest('.assistant-question');
    if (!card) return;
    cancelEmbeddedQuestion(button.dataset.questionTurn || '', card.dataset.questionId || '');
    return;
  }
}

function handleEmbeddedInput(event) {
  const target = event.target;
  if (!(target instanceof HTMLElement)) return;
  if (target.matches('[data-assistant-question-text]')) {
    const context = embeddedQuestionContext(target);
    if (context && (!context.item.status || context.item.status === 'pending')) {
      context.item.status = 'pending';
      context.item.text = target.value;
      save();
    }
    return;
  }
  if (target.matches('[data-model-field]')) {
    const ctx = assistantEmbeddedModel;
    if (ctx && ctx.stage === 'edit' && ctx.draft) ctx.draft[target.dataset.modelField] = target.value;
    return;
  }
  if (target.id === 'assistant-model-api-key') {
    assistantEmbeddedModel.apiKeyInput = target.value;
  }
}

function handleEmbeddedChange(event) {
  const target = event.target;
  if (!(target instanceof HTMLElement)) return;
  if (target.matches('select[data-model-field]')) {
    const ctx = assistantEmbeddedModel;
    if (ctx && ctx.stage === 'edit' && ctx.draft) ctx.draft[target.dataset.modelField] = target.value;
  }
}

/* 包装 renderAssistant：原函数 + 内嵌卡片渲染（不修改 10-assistant.js） */
const assistantEmbeddedRenderBase = renderAssistant;
renderAssistant = function assistantEmbeddedRenderWrapper() {
  assistantEmbeddedRenderBase();
  renderEmbeddedCards();
};

(function initAssistantEmbedded() {
  embeddedEnsureState();
  ensureEmbeddedAssistantEntry();
  document.addEventListener('click', handleEmbeddedClick);
  document.addEventListener('input', handleEmbeddedInput);
  document.addEventListener('change', handleEmbeddedChange);
  renderAssistant();
})();
