'use strict';

/* 10a-source-diagnostics.js
 * 规则检查（source-rules）与规则调试（source-debug）两个弹层：离线演示，不执行规则、不联网。
 * 依赖：01-data.js（数据/状态/escapeHTML/$/$$/sourceById/TUKU_OFFLINE_MARKER）、
 *       02-nav.js（openDialog/closeDialog/go/toast/region 状态块）、06-sources.js（调用 recordSourceRuleSnapshot / openMainDialogFrame）。
 * 注意：经典脚本，勿改 IIFE / ES module；顶层符号只声明一次。
 */

const RULE_VALUE_PREVIEW_LIMIT = 600;
let debugRunSeq = 0;
let diagnosticDraftDebug = null; // 草案调试虚拟书源（A3 窄入口使用；不进 state.sources、不写书源库）

const RULE_DEBUG_SCENARIOS = ['ready', 'loading', 'empty', 'error'];
const RULE_DEBUG_SCENARIO_LABELS = { ready: '命中', loading: '加载中', empty: '空结果', error: '失败' };
const RULE_DEBUG_IDLE_HINT = '请输入关键词或页面 URL，或选择下方预置场景。';
const RULE_DEBUG_EMPTY_INPUT = '请输入关键词或页面 URL';

const RULE_CHECK_FOOTER = '<button type="button" class="button outline" data-dialog-nav="source-debug">规则调试</button><button type="button" class="button primary" data-close>关闭</button>';
const RULE_DEBUG_FOOTER = '<button type="button" class="button outline" data-dialog-nav="source-rules">规则检查</button><button type="button" class="button primary" data-close>关闭</button>';

/* ===================== 基础工具 ===================== */

function ruleFieldDomId(fieldKey) {
  return String(fieldKey == null ? '' : fieldKey).replace(/[^A-Za-z0-9_-]/g, '-');
}

function formatRuleValue(value) {
  if (value === undefined || value === null) return '';
  if (typeof value === 'string') return value;
  if (typeof value === 'number' || typeof value === 'boolean') return String(value);
  try { return JSON.stringify(value, null, 2); } catch (_) { return String(value); }
}

function rulePreviewValue(text) {
  const value = String(text == null ? '' : text);
  return value.length > RULE_VALUE_PREVIEW_LIMIT ? `${value.slice(0, RULE_VALUE_PREVIEW_LIMIT)}…` : value;
}

function ruleDisplayText(text) {
  const value = String(text == null ? '' : text);
  return value.trim() === '' ? '—' : value;
}

function ruleSelectorFamilyLabel(family) {
  return { css: 'CSS', jsonpath: 'JSONPath', xpath: 'XPath', regex: '正则', js: 'JS', mixed: '混合', none: '—' }[family] || '—';
}

function classifyRuleSelector(value) {
  const text = String(value == null ? '' : value).trim();
  if (!text) return 'none';
  const hasJs = /@js:|<js>/i.test(text);
  const hasJson = /@json:/i.test(text) || /(^|\|\|)\s*\$/.test(text) || /\$\.|\$\[/.test(text);
  const hasXpath = /@xpath:/i.test(text) || /(^|\|\|)\s*\/\//.test(text);
  const hasRegex = /##/.test(text);
  const hasCss = /(^|\|\|)\s*(class\.|tag\.|id\.|text\.|children\.|children|\.|#|\[|[A-Za-z][\w-]*@)/.test(text);
  const families = [];
  if (hasCss) families.push('css');
  if (hasJson) families.push('jsonpath');
  if (hasXpath) families.push('xpath');
  if (hasRegex) families.push('regex');
  if (hasJs) families.push('js');
  if (families.length > 1) return 'mixed';
  if (families.length === 1) return families[0];
  return 'none';
}

function sourceRuleStateLabel(state) {
  const labels = {
    ok: '已提供',
    'empty-object': '空对象',
    'empty-field': '关键字段缺失',
    unprovided: '未提供',
    unretained: sourceDebugCopy.retainedNote,
  };
  return labels[state] || labels.unprovided;
}

function classifyRuleFieldState(groupState, valueText, isKeyField) {
  if (groupState === 'unretained' || groupState === 'empty-object' || groupState === 'unprovided') return groupState;
  const text = String(valueText == null ? '' : valueText);
  if (text.trim() === '') return isKeyField ? 'empty-field' : 'unprovided';
  return 'ok';
}

/* ===================== 规则快照与四态分类 ===================== */

function recordSourceRuleSnapshot(rawSource, source) {
  const raw = rawSource && typeof rawSource === 'object' ? rawSource : {};
  const built = source && typeof source === 'object' ? source : {};
  const present = [];
  const retained = [];
  const dropped = [];
  sourceRuleObjectDefs.forEach(def => {
    if (!Object.prototype.hasOwnProperty.call(raw, def.key)) return;
    const rawValue = raw[def.key];
    if (!rawValue || typeof rawValue !== 'object') return;
    present.push(def.key);
    const builtValue = built[def.key];
    if (builtValue !== undefined && builtValue !== null && typeof builtValue === 'object') retained.push(def.key);
    else dropped.push(def.key);
  });
  const snapshot = { present: [...present], retained: [...retained], dropped: [...dropped], open: false };
  if (built.url) {
    sourceRuleSnapshots[built.url] = snapshot;
    sourceImportRead[built.url] = { present: [...present], retained: [...retained], dropped: [...dropped], open: false };
  }
  return { present: [...present], retained: [...retained], dropped: [...dropped], open: false };
}

function ensureSourceRuleSnapshot(source) {
  if (!source || !source.url) return { present: [], retained: [], dropped: [], open: false };
  const stored = sourceRuleSnapshots[source.url];
  if (stored && typeof stored === 'object') return stored;
  const present = [];
  const retained = [];
  sourceRuleObjectDefs.forEach(def => {
    if (!Object.prototype.hasOwnProperty.call(source, def.key)) return;
    const value = source[def.key];
    if (!value || typeof value !== 'object') return;
    present.push(def.key);
    if (Object.keys(value).length > 0) retained.push(def.key);
  });
  const snapshot = { present, retained, dropped: [], open: false };
  sourceRuleSnapshots[source.url] = snapshot;
  return snapshot;
}

function classifySourceRuleState(source, groupKey, snapshot) {
  const value = source ? source[groupKey] : undefined;
  const hasValue = !!source && Object.prototype.hasOwnProperty.call(source, groupKey) && value !== undefined && value !== null && typeof value === 'object';
  if (!hasValue) {
    const snap = snapshot || (source && source.url ? sourceRuleSnapshots[source.url] : null);
    if (snap && Array.isArray(snap.present) && snap.present.includes(groupKey)) return 'unretained';
    return 'unprovided';
  }
  if (Object.keys(value).length === 0) return 'empty-object';
  const def = sourceRuleObjectDefs.find(item => item.key === groupKey);
  if (def) {
    const keyValue = value[def.keyField];
    if (typeof keyValue !== 'string' || !keyValue.trim()) return 'empty-field';
  }
  return 'ok';
}

/* ===================== 主对话框框架 ===================== */

function openMainDialogFrame(mode, title, bodyHtml, footerHtml, options = {}) {
  const dialog = $('#main-dialog');
  if (!dialog) return null;
  const resolvedMode = String(mode == null ? '' : mode);
  const sourceId = options.sourceId === undefined || options.sourceId === null ? '' : String(options.sourceId);
  if (!dialog.open) dialog._legadoReturnFocus = document.activeElement || null;
  dialog.dataset.mode = resolvedMode;
  if (sourceId) dialog.dataset.sourceId = sourceId; else delete dialog.dataset.sourceId;
  if (resolvedMode !== 'source-debug') delete dialog.dataset.stage;
  const titleEl = $('#dialog-title');
  if (titleEl) titleEl.textContent = title == null ? '' : String(title);
  const contentEl = $('#dialog-content');
  if (contentEl) {
    contentEl.innerHTML = `${bodyHtml == null ? '' : bodyHtml}<div class="dialog-actions" data-dialog-footer="${escapeHTML(resolvedMode)}">${footerHtml == null ? '' : footerHtml}</div>`;
  }
  const removeFromShelf = $('#detail-remove-from-shelf');
  if (removeFromShelf) removeFromShelf.hidden = true;
  if (options.autoOpen !== false && !dialog.open) openDialog('#main-dialog');
  return dialog;
}

function resetMainDialogFrame() {
  const dialog = $('#main-dialog');
  if (!dialog) return;
  dialog.addEventListener('close', () => {
    if (dialog.open) return;
    const mode = dialog.dataset.mode;
    if (!['source-rules', 'source-debug', 'import-review'].includes(mode)) return;
    const returnFocus = (sourceRuleSession && sourceRuleSession.returnFocus) || dialog._legadoReturnFocus || null;
    delete dialog.dataset.mode;
    delete dialog.dataset.sourceId;
    delete dialog.dataset.stage;
    sourceRuleSession = null;
    sourceReplayScenario = null;
    diagnosticDraftDebug = null;
    dialog._legadoReturnFocus = null;
    const contentEl = $('#dialog-content');
    if (contentEl) contentEl.innerHTML = '';
    const titleEl = $('#dialog-title');
    if (titleEl) titleEl.textContent = '';
    if (returnFocus && document.contains(returnFocus) && typeof returnFocus.focus === 'function') returnFocus.focus();
    else {
      const fallback = $('[data-nav="sources"]');
      if (fallback && typeof fallback.focus === 'function') fallback.focus();
    }
  });
}

function diagnosticReturnFocus(sourceId) {
  const triggers = $$('[data-source-menu][data-source-id]');
  const matched = triggers.find(node => node.dataset.sourceId === sourceId);
  if (matched) return matched;
  const active = document.activeElement;
  if (active && active !== document.body && active !== document.documentElement) return active;
  return $('[data-nav="sources"]') || null;
}

function diagnosticFocusFirst(dialog) {
  const scope = dialog ? (dialog.querySelector('#dialog-content') || dialog) : null;
  if (!scope) return false;
  const selector = 'button:not([disabled]), [href], input:not([disabled]):not([type="hidden"]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';
  const candidate = $$(selector, scope).find(node => !node.hidden && !node.closest('[hidden]'));
  if (!candidate || typeof candidate.focus !== 'function') return false;
  candidate.focus({ preventScroll: true });
  return true;
}

function diagnosticResolveSource(id) {
  if (diagnosticDraftDebug && diagnosticDraftDebug.source && diagnosticDraftDebug.source.id === id) return diagnosticDraftDebug.source;
  return sourceById(id);
}

/* ===================== 主线 / 案例池 / 匹配 ===================== */

function resolveDebugMainline(source) {
  if (!source) return null;
  if (source.id === 'south') return 'text';
  if (source.offlineSample === true && source.sampleMarker === TUKU_OFFLINE_MARKER) return 'image';
  return null;
}

function debugCasePool(source) {
  if (!source) return [];
  const byUrl = sourceDebugCases.filter(item => item.sourceUrl === source.url);
  if (byUrl.length) return byUrl;
  const mainline = resolveDebugMainline(source);
  if (mainline) return sourceDebugCases.filter(item => item.mainline === mainline);
  return [];
}

function diagnosticPrefillKey(source) {
  const first = debugCasePool(source).find(item => item.match && typeof item.match.key === 'string' && item.match.key.trim() !== '');
  return first ? first.match.key : '';
}

function debugExpandTemplate(template, input) {
  const key = String(input && input.key != null ? input.key : '').trim();
  return String(template == null ? '' : template)
    .replace(/\{\{\s*key\s*\}\}/g, key || '（空）')
    .replace(/\{\{\s*page\s*\}\}/g, '1');
}

function matchSourceDebugCase(source, input) {
  if (!source) return null;
  const key = String(input && input.key != null ? input.key : '').trim().normalize('NFC');
  const url = String(input && input.url != null ? input.url : '').trim().normalize('NFC');
  if (!key && !url) return null;
  const pool = debugCasePool(source);
  const expanded = value => String(value == null ? '' : value).replace(/\{\{\s*key\s*\}\}/g, key);
  if (url) {
    const urlHits = pool.filter(item => {
      if (!item.match || typeof item.match.urlContains !== 'string') return false;
      const needle = expanded(item.match.urlContains);
      return needle !== '' && url.includes(needle);
    });
    if (urlHits.length) {
      urlHits.sort((a, b) => expanded(b.match.urlContains).length - expanded(a.match.urlContains).length);
      return urlHits[0];
    }
    const exactUrl = pool.find(item => item.match && typeof item.match.url === 'string' && expanded(item.match.url) === url);
    if (exactUrl) return exactUrl;
  }
  if (key) {
    const exactKey = pool.find(item => item.match && item.match.key === key);
    if (exactKey) return exactKey;
    const keyHits = pool.filter(item => item.match && typeof item.match.keyIncludes === 'string' && key.includes(item.match.keyIncludes));
    if (keyHits.length) {
      keyHits.sort((a, b) => b.match.keyIncludes.length - a.match.keyIncludes.length);
      return keyHits[0];
    }
  }
  return null;
}

/* ===================== 统计记录 ===================== */

function ensureSourceCheckStats(sourceId) {
  const existing = sourceId ? sourceCheckStats[sourceId] : null;
  const stats = existing && typeof existing === 'object' ? existing : { runs: 0, failures: 0, lastRunId: null };
  if (typeof stats.runs !== 'number') stats.runs = 0;
  if (typeof stats.failures !== 'number') stats.failures = 0;
  if (stats.lastRunId === undefined) stats.lastRunId = null;
  if (sourceId) sourceCheckStats[sourceId] = stats;
  return stats;
}

function sourceCheckStatsText(sourceId) {
  const stats = sourceId ? sourceCheckStats[sourceId] : null;
  if (!stats || !stats.runs) return '离线演示：尚未运行';
  return `离线演示：运行 ${stats.runs} 次，失败 ${stats.failures} 次`;
}

function refreshRuleCheckStatsDom() {
  const node = $('#rule-check-stats');
  if (!node || !sourceRuleSession) return;
  node.textContent = sourceCheckStatsText(sourceRuleSession.sourceId);
}

function recordSourceCheckFailure(sourceId, runId) {
  if (!sourceId) return;
  const stats = ensureSourceCheckStats(sourceId);
  if (runId && stats.lastRunId === runId) return;
  stats.runs += 1;
  stats.failures += 1;
  stats.lastRunId = runId || null;
  refreshRuleCheckStatsDom();
}

function recordSourceCheckRun(sourceId, runId) {
  if (!sourceId) return;
  const stats = ensureSourceCheckStats(sourceId);
  if (runId && stats.lastRunId === runId) return;
  stats.runs += 1;
  stats.lastRunId = runId || null;
  refreshRuleCheckStatsDom();
}

/* ===================== 规则检查渲染 ===================== */

function diagnosticStatusInfo(source) {
  if (source && source.enabled === false) return { key: 'disabled', text: sourceDebugCopy.disabledNote };
  if (!source || !source.searchCapable) return { key: 'no-search', text: sourceDebugCopy.noSearchNote };
  return { key: 'enabled', text: '已启用 · 仅静态读取已保存字段' };
}

function ruleFieldGroupFieldKey(field) {
  if (field.raw && field.raw !== '—') return field.raw;
  if (field.app && field.app !== '—') return field.app;
  return 'field';
}

function ruleFieldGroupValue(source, field) {
  if (!source) return '';
  const rawKey = field.raw && field.raw !== '—' ? field.raw : '';
  if (rawKey) {
    if (rawKey.includes(' / ')) {
      const parts = rawKey.split('/').map(part => part.trim()).filter(Boolean);
      return parts
        .filter(part => source[part] !== undefined && source[part] !== null && source[part] !== '')
        .map(part => `${part}=${formatRuleValue(source[part])}`)
        .join(' · ');
    }
    if (Object.prototype.hasOwnProperty.call(source, rawKey) && source[rawKey] !== undefined) return source[rawKey];
  }
  const appKey = field.app && field.app !== '—' ? field.app : '';
  if (appKey && Object.prototype.hasOwnProperty.call(source, appKey) && source[appKey] !== undefined) return source[appKey];
  return '';
}

function ruleKeyFieldSelector(source, groupKey) {
  const def = sourceRuleObjectDefs.find(item => item.key === groupKey);
  const obj = source ? source[groupKey] : null;
  if (!def || !obj || typeof obj !== 'object') return '';
  const keyValue = obj[def.keyField];
  return typeof keyValue === 'string' ? keyValue : '';
}

function ruleFieldRowHtml(options) {
  const fieldKey = String(options.fieldKey == null ? '' : options.fieldKey);
  const state = options.state;
  const family = options.family && options.family !== 'none' ? options.family : 'none';
  const domId = ruleFieldDomId(fieldKey);
  const value = String(options.valueText == null ? '' : options.valueText);
  const overLimit = value.length > RULE_VALUE_PREVIEW_LIMIT;
  const shown = overLimit ? rulePreviewValue(value) : value;
  const appRaw = options.app == null ? '' : String(options.app);
  const appMissing = appRaw === '' || appRaw === '—' || appRaw === '—（未保存）';
  const chip = family !== 'none' ? `<span class="rule-selector-chip">${escapeHTML(ruleSelectorFamilyLabel(family))}</span>` : '';
  return `<div class="rule-field" data-rule-field="${escapeHTML(fieldKey)}" data-rule-state="${state}" data-selector-family="${family}">`
    + `<span class="rule-field-legado">${escapeHTML(options.legado == null ? '' : options.legado)}</span>`
    + `<span class="rule-field-app">${appMissing ? '—（未保存）' : escapeHTML(appRaw)}</span>`
    + chip
    + `<span class="rule-state-badge" data-rule-state="${state}">${escapeHTML(sourceRuleStateLabel(state))}</span>`
    + `<pre class="rule-value" id="rule-value-${domId}" data-rule-value-field="${domId}"${overLimit ? ` data-rule-full="${escapeHTML(value)}"` : ''}>${escapeHTML(shown)}</pre>`
    + (overLimit ? `<button type="button" class="rule-snippet-toggle" data-rule-expand="${domId}" aria-controls="rule-value-${domId}" aria-expanded="false">展开全文</button>` : '')
    + `</div>`;
}

function renderRuleFieldGroups(source) {
  return sourceFieldGroups.map(group => {
    const rows = group.fields.map(field => {
      const fieldKey = ruleFieldGroupFieldKey(field);
      const legado = field.raw && field.raw !== '—' ? field.raw : '—（仅 app）';
      const app = field.app && field.app !== '—' ? field.app : '';
      if (group.key === 'rules') {
        const state = classifySourceRuleState(source, field.raw);
        const rawValue = source ? source[field.raw] : undefined;
        let valueText = '—';
        if (state === 'unretained') valueText = sourceDebugCopy.retainedNote;
        else if (state !== 'unprovided') valueText = ruleDisplayText(formatRuleValue(rawValue));
        const family = classifyRuleSelector(ruleKeyFieldSelector(source, field.raw));
        return ruleFieldRowHtml({ fieldKey, legado, app, state, valueText, family });
      }
      const text = formatRuleValue(ruleFieldGroupValue(source, field));
      const state = text.trim() === '' ? 'unprovided' : 'ok';
      const valueText = state === 'ok' ? text : '—';
      const family = (fieldKey === 'searchUrl' || fieldKey === 'exploreUrl') ? classifyRuleSelector(text) : 'none';
      return ruleFieldRowHtml({ fieldKey, legado, app, state, valueText, family });
    }).join('');
    return `<div class="rule-field-group" data-field-group="${escapeHTML(group.key)}"><h3>${escapeHTML(group.title)}</h3>${rows}</div>`;
  }).join('');
}

function renderRuleObjectGroups(source, session, snapshot) {
  const openGroups = session && session.openGroups ? session.openGroups : new Set();
  return sourceRuleObjectDefs.map(def => {
    const state = classifySourceRuleState(source, def.key, snapshot);
    const open = openGroups.has(def.key);
    const rawObject = source && source[def.key] && typeof source[def.key] === 'object' ? source[def.key] : null;
    const rows = def.fields.map(fieldName => {
      const fieldKey = `${def.key}.${fieldName}`;
      const rawValue = rawObject ? rawObject[fieldName] : undefined;
      const text = formatRuleValue(rawValue);
      const fieldState = classifyRuleFieldState(state, text, fieldName === def.keyField);
      let valueText = ruleDisplayText(text);
      if (fieldState === 'unretained') valueText = sourceDebugCopy.retainedNote;
      else if (fieldState === 'empty-object' || fieldState === 'unprovided') valueText = '—';
      const family = rawValue === undefined ? 'none' : classifyRuleSelector(typeof rawValue === 'string' ? rawValue : text);
      return ruleFieldRowHtml({ fieldKey, legado: fieldName, app: `${def.key}.${fieldName}`, state: fieldState, valueText, family });
    }).join('');
    return `<section class="rule-group" data-rule-group="${def.key}" data-rule-state="${state}">`
      + `<button type="button" class="rule-group-toggle" data-rule-toggle="${def.key}" aria-expanded="${open ? 'true' : 'false'}" aria-controls="rule-group-${def.key}">`
        + `<span class="rule-group-title">${escapeHTML(def.title)}</span>`
        + `<span class="quiet">${escapeHTML(def.key)}</span>`
        + `<span class="rule-group-caret" aria-hidden="true">${open ? '收起' : '展开'}</span>`
        + `<span class="rule-state-badge" data-rule-state="${state}">${escapeHTML(sourceRuleStateLabel(state))}</span>`
      + `</button>`
      + `<div class="rule-group-body" id="rule-group-${def.key}" data-rule-group-body${open ? '' : ' hidden'}>${rows}</div>`
      + `</section>`;
  }).join('');
}

function renderRuleCheck(source, session) {
  const status = diagnosticStatusInfo(source);
  const mainline = resolveDebugMainline(source);
  const snapshot = ensureSourceRuleSnapshot(source);
  const shortcuts = mainline
    ? `<div class="debug-scenarios" data-rule-shortcuts role="group" aria-label="预置场景快捷入口"><span class="quiet">预置场景 · 在规则调试中查看</span>`
      + RULE_DEBUG_SCENARIOS.map(stage => `<button type="button" data-replay-scenario="${stage}" data-replay-target="source-debug">${escapeHTML(RULE_DEBUG_SCENARIO_LABELS[stage])}</button>`).join('')
      + `</div>`
    : '';
  return `<div id="rule-check" class="rule-check" data-source-id="${escapeHTML(source.id)}" data-mode="source-rules">`
    + `<p class="diagnostic-banner">离线静态检查 · 不执行规则、不联网</p>`
    + `<div id="rule-source-status" class="source-status-banner" data-source-status="${status.key}">${escapeHTML(status.text)}</div>`
    + shortcuts
    + `<p id="rule-check-stats" class="rule-check-stats">${escapeHTML(sourceCheckStatsText(source.id))}</p>`
    + `<div class="rule-check-toolbar"><button type="button" class="text-button" data-rule-action="expand-all">全部展开</button><button type="button" class="text-button" data-rule-action="collapse-all">全部收起</button></div>`
    + `<div id="rule-field-groups">${renderRuleFieldGroups(source)}</div>`
    + `<div id="rule-object-groups">${renderRuleObjectGroups(source, session, snapshot)}</div>`
    + `</div>`;
}

/* ===================== 规则调试渲染 ===================== */

function renderRuleDebug(source, session) {
  const status = diagnosticStatusInfo(source);
  const mainline = resolveDebugMainline(source);
  const input = session && session.input ? session.input : { key: '', url: '' };
  const scenarios = mainline
    ? RULE_DEBUG_SCENARIOS.map(stage => `<button type="button" data-replay-scenario="${stage}" title="查看${escapeHTML(RULE_DEBUG_SCENARIO_LABELS[stage])}演示">${escapeHTML(RULE_DEBUG_SCENARIO_LABELS[stage])}</button>`).join('')
    : `<p class="quiet">${escapeHTML(sourceDebugCopy.unknownSourceNote)}</p>`;
  return `<div id="rule-debug" class="rule-debug" data-source-id="${escapeHTML(source.id)}" data-stage="idle">`
    + `<p class="diagnostic-badge" id="rule-debug-badge">${escapeHTML(sourceDebugCopy.badge)}</p>`
    + `<div id="rule-source-status" class="source-status-banner" data-source-status="${status.key}">${escapeHTML(status.text)}</div>`
    + `<div id="rule-debug-controls" role="group" aria-label="演示输入与操作">`
      + `<label for="rule-debug-key">关键词<input id="rule-debug-key" data-debug-input="key" type="text" autocomplete="off" spellcheck="false" value="${escapeHTML(input.key == null ? '' : input.key)}"></label>`
      + `<label for="rule-debug-url">页面 URL<input id="rule-debug-url" data-debug-input="url" type="text" inputmode="url" autocomplete="off" spellcheck="false" value="${escapeHTML(input.url == null ? '' : input.url)}"></label>`
      + `<button type="button" class="button primary" data-debug-action="run">运行</button>`
      + `<button type="button" class="button outline" data-debug-action="clear">清空</button>`
    + `</div>`
    + `<p id="rule-debug-note"></p>`
    + `<div id="rule-debug-stage"><div class="region-status" role="status" aria-live="polite" hidden><span class="region-spinner" aria-hidden="true"></span><span class="region-status-text"></span></div></div>`
    + `<div id="rule-debug-result" hidden><h3 id="rule-debug-result-head"></h3><ol id="rule-debug-steps" class="debug-steps"></ol></div>`
    + `<div id="rule-debug-scenarios" class="debug-scenarios" role="group" aria-label="预置场景">${scenarios}</div>`
    + `</div>`;
}

function debugStepStateLabel(state) {
  return { ok: '通过', empty: '空结果', failed: '失败', unknown: '未知' }[state] || '未知';
}

function debugStepHtml(step, state, title, bodyHtml) {
  return `<li class="debug-step" data-debug-step="${step}" data-step-state="${state}">`
    + `<div class="debug-step-head"><strong>${escapeHTML(title)}</strong> <span class="diagnostic-badge">${escapeHTML(debugStepStateLabel(state))}</span></div>`
    + bodyHtml
    + `</li>`;
}

function debugCodeBlockHtml(domId, code, label) {
  const text = String(code == null ? '' : code);
  if (!text) return '';
  const overLimit = text.length > RULE_VALUE_PREVIEW_LIMIT;
  const shown = overLimit ? rulePreviewValue(text) : text;
  const button = overLimit ? `<button type="button" class="rule-snippet-toggle" data-rule-expand="${domId}" aria-controls="rule-value-${domId}" aria-expanded="false">展开全文</button>` : '';
  return `<pre id="rule-value-${domId}"${label ? ` aria-label="${escapeHTML(label)}"` : ''}${overLimit ? ` data-rule-full="${escapeHTML(text)}"` : ''}>${escapeHTML(shown)}</pre>${button}`;
}

function renderRuleDebugSteps(source, session, matched, outcome) {
  if (!matched) return '';
  const input = session && session.input ? session.input : { key: '', url: '' };
  const key = String(input.key == null ? '' : input.key).trim();
  const url = String(input.url == null ? '' : input.url).trim();
  const steps = [];

  steps.push(debugStepHtml('input', 'ok', '输入',
    `<p>来源：${escapeHTML(source.name)}（${escapeHTML(source.url)}）</p>`
    + `<p>关键词：<code>${escapeHTML(key || '（空）')}</code> · 页面 URL：<code>${escapeHTML(url || '（空）')}</code></p>`));

  const request = matched.request && typeof matched.request === 'object' ? matched.request : {};
  const headerEntries = Object.entries(request.headers && typeof request.headers === 'object' ? request.headers : {});
  const requestRows = [
    `<tr><th>方法</th><td>${escapeHTML(request.method || 'GET')}</td></tr>`,
    `<tr><th>地址</th><td>${escapeHTML(debugExpandTemplate(request.url || '', input))}</td></tr>`,
    `<tr><th>请求头</th><td>${headerEntries.length ? headerEntries.map(([name, value]) => `${escapeHTML(name)}: ${escapeHTML(String(value))}`).join('<br>') : '（无）'}</td></tr>`,
  ];
  if (request.body) requestRows.push(`<tr><th>请求体</th><td>${escapeHTML(debugExpandTemplate(request.body, input))}</td></tr>`);
  if (request.charset) requestRows.push(`<tr><th>编码</th><td>${escapeHTML(String(request.charset))}</td></tr>`);
  if (request.webView) requestRows.push(`<tr><th>WebView</th><td>是（仅描述，不启动 WebView）</td></tr>`);
  if (request.concurrentRate) requestRows.push(`<tr><th>并发</th><td>${escapeHTML(String(request.concurrentRate))}</td></tr>`);
  steps.push(debugStepHtml('request', outcome === 'failed' ? 'failed' : 'ok', '请求描述',
    `<p>${escapeHTML(sourceDebugCopy.requestNotSent)}</p><table><tbody>${requestRows.join('')}</tbody></table>`));

  const snippet = matched.snippet && typeof matched.snippet === 'object' ? matched.snippet : {};
  steps.push(debugStepHtml('snippet', outcome, '页面片段',
    `<p>${escapeHTML(snippet.label || '演示片段')}${snippet.origin ? ` · ${escapeHTML(snippet.origin)}` : ''}</p>`
    + debugCodeBlockHtml('debug-snippet', snippet.text || '', '页面片段')));

  const hit = matched.hit && typeof matched.hit === 'object' ? matched.hit : {};
  const hitSelector = String(hit.selector == null ? '' : hit.selector);
  const hitFamily = classifyRuleSelector(hitSelector);
  steps.push(debugStepHtml('hit', outcome, '选择器命中',
    `<p>规则字段：<code>${escapeHTML(hit.field || '—')}</code>${hitFamily !== 'none' ? ` <span class="rule-selector-chip">${escapeHTML(ruleSelectorFamilyLabel(hitFamily))}</span>` : ''}</p>`
    + `<p>选择器：<code>${escapeHTML(hitSelector || '—')}</code></p>`
    + `<p>命中摘要：${escapeHTML(hit.value || '—')}</p>`));

  const post = matched.postprocess && typeof matched.postprocess === 'object' ? matched.postprocess : {};
  const postCode = String(post.code == null ? '' : post.code);
  const postState = outcome === 'empty' ? 'empty' : outcome === 'failed' ? 'failed' : 'ok';
  const postHasCode = postCode !== '';
  steps.push(debugStepHtml('postprocess', postState, '后处理',
    `<p>${escapeHTML(post.summary || '无后处理')}</p>`
    + (postHasCode ? `<p>${escapeHTML(sourceDebugCopy.jsNotExecuted)}</p>` : '')
    + debugCodeBlockHtml('debug-postprocess', postCode, '后处理代码')));

  const final = matched.final && typeof matched.final === 'object' ? matched.final : {};
  const finalItems = Array.isArray(final.items) ? final.items : [];
  steps.push(debugStepHtml('final', outcome, final.label || '最终结果',
    `<p>${escapeHTML(final.value || '—')}</p>`
    + (finalItems.length ? `<ul>${finalItems.map(item => `<li>${escapeHTML(typeof item === 'string' ? item : formatRuleValue(item))}</li>`).join('')}</ul>` : '')));

  return steps.join('');
}

function debugStateNote(matched, state) {
  if (state === 'ok') return `已命中预置案例（${matched.id}）。`;
  if (state === 'empty') return `已命中预置案例（${matched.id}），返回结果为空。`;
  if (state === 'failed') return `已命中预置案例（${matched.id}），演示失败。`;
  return '';
}

function debugResultHead(matched, state) {
  if (state === 'ok') return '演示结果 · 6 步离线摘要';
  if (state === 'empty') return '演示结果 · 空结果';
  if (state === 'failed') {
    const reason = matched && matched.failure && matched.failure.reason ? matched.failure.reason : '未取得结果';
    return `演示失败 · ${reason}`;
  }
  return '演示结果';
}

function applyDebugView(source, session, dialog) {
  const root = dialog || $('#main-dialog');
  const debugRoot = root ? (root.querySelector('#rule-debug') || $('#rule-debug')) : $('#rule-debug');
  if (!session || !debugRoot) return;
  const stageHost = debugRoot.querySelector('#rule-debug-stage');
  const resultEl = debugRoot.querySelector('#rule-debug-result');
  const headEl = debugRoot.querySelector('#rule-debug-result-head');
  const stepsEl = debugRoot.querySelector('#rule-debug-steps');
  const noteEl = debugRoot.querySelector('#rule-debug-note');
  const state = session.resultState || 'idle';
  debugRoot.dataset.stage = state;
  if (root) root.dataset.stage = state;
  if (stageHost) {
    clearRegionStatus(stageHost, 0);
    clearRegionState(stageHost, 0);
  }
  if (noteEl) noteEl.textContent = '';
  if (resultEl) resultEl.hidden = true;
  if (stepsEl) stepsEl.innerHTML = '';
  if (headEl) headEl.textContent = '';

  if (state === 'loading') {
    if (stageHost) setRegionLoading(stageHost, 0);
    if (noteEl) noteEl.textContent = sourceDebugCopy.loading;
    return;
  }
  if (state === 'ok' || state === 'empty' || state === 'failed') {
    const matched = session.lastCase;
    if (!matched) {
      session.resultState = 'idle';
      if (root) root.dataset.stage = 'idle';
      debugRoot.dataset.stage = 'idle';
      if (noteEl) noteEl.textContent = session.idlePrompt || RULE_DEBUG_IDLE_HINT;
      return;
    }
    if (state === 'empty' && stageHost) setRegionEmpty(stageHost, sourceDebugCopy.empty, 0);
    if (state === 'failed' && stageHost) {
      setRegionError(stageHost, {
        message: sourceDebugCopy.failed,
        cacheNote: matched.failure && matched.failure.reason ? matched.failure.reason : '',
        onRetry: () => runRuleDebugCase({ retry: true }),
      }, 0);
    }
    if (noteEl) noteEl.textContent = debugStateNote(matched, state);
    if (headEl) headEl.textContent = debugResultHead(matched, state);
    if (resultEl) resultEl.hidden = false;
    if (stepsEl) stepsEl.innerHTML = renderRuleDebugSteps(source, session, matched, state);
    return;
  }
  if (state === 'unknown') {
    if (noteEl) noteEl.textContent = sourceDebugCopy.unknown;
    return;
  }
  if (noteEl) noteEl.textContent = session.idlePrompt || RULE_DEBUG_IDLE_HINT;
}

/* ===================== 会话 / 场景 / 运行 ===================== */

function diagnosticSessionCreate(source, mode, returnFocus) {
  return {
    sourceId: source.id,
    mode,
    openGroups: new Set(['ruleSearch']),
    input: { key: diagnosticPrefillKey(source), url: '' },
    runId: null,
    resultState: 'idle',
    lastCase: null,
    idlePrompt: RULE_DEBUG_IDLE_HINT,
    scrollTop: 0,
    returnFocus: returnFocus || null,
  };
}

function diagnosticSessionSyncFromDom(session, dialog) {
  if (!session) return;
  const root = dialog || $('#main-dialog');
  if (!root) return;
  const keyInput = root.querySelector('#rule-debug-key');
  const urlInput = root.querySelector('#rule-debug-url');
  if (keyInput && urlInput) session.input = { key: keyInput.value, url: urlInput.value };
}

function debugInputsSync(session) {
  if (!session) return;
  const keyInput = $('#rule-debug-key');
  const urlInput = $('#rule-debug-url');
  if (keyInput) keyInput.value = session.input.key == null ? '' : session.input.key;
  if (urlInput) urlInput.value = session.input.url == null ? '' : session.input.url;
}

function setReplayScenario(stage, sourceId) {
  const normalized = RULE_DEBUG_SCENARIOS.includes(stage) ? stage : null;
  const resolvedSourceId = sourceId || (sourceRuleSession && sourceRuleSession.sourceId) || null;
  sourceReplayScenario = normalized && resolvedSourceId ? { sourceId: resolvedSourceId, stage: normalized } : null;
  return sourceReplayScenario;
}

function takePendingReplayScenario(sourceId) {
  const pending = sourceReplayScenario;
  if (!pending || !pending.stage) return null;
  if (sourceId && pending.sourceId && pending.sourceId !== sourceId) return null;
  sourceReplayScenario = null;
  return RULE_DEBUG_SCENARIOS.includes(pending.stage) ? pending.stage : null;
}

function debugScenarioCase(source, outcome) {
  return debugCasePool(source).find(item => item.outcome === outcome) || null;
}

function debugRunIdNext() {
  return `diag-${Date.now().toString(36)}-${++debugRunSeq}`;
}

function runRuleDebugScenario(source, session, scenario) {
  if (!source || !session) return false;
  const dialog = $('#main-dialog');
  const stage = RULE_DEBUG_SCENARIOS.includes(scenario) ? scenario : 'ready';

  if (stage === 'loading') {
    session.runId = debugRunIdNext();
    session.resultState = 'loading';
    session.lastCase = null;
    applyDebugView(source, session, dialog);
    const emptyCase = debugScenarioCase(source, 'empty');
    if (!emptyCase) return true;
    session.input = { key: String(emptyCase.input && emptyCase.input.key != null ? emptyCase.input.key : ''), url: String(emptyCase.input && emptyCase.input.url != null ? emptyCase.input.url : '') };
    debugInputsSync(session);
    session.runId = debugRunIdNext();
    session.resultState = 'empty';
    session.lastCase = emptyCase;
    session.idlePrompt = RULE_DEBUG_IDLE_HINT;
    recordSourceCheckRun(source.id, session.runId);
    applyDebugView(source, session, dialog);
    return true;
  }

  if (stage === 'empty' || stage === 'error') {
    const outcome = stage === 'empty' ? 'empty' : 'failed';
    const picked = debugScenarioCase(source, outcome);
    if (!picked) return false;
    session.input = { key: String(picked.input && picked.input.key != null ? picked.input.key : ''), url: String(picked.input && picked.input.url != null ? picked.input.url : '') };
    debugInputsSync(session);
    session.runId = debugRunIdNext();
    session.resultState = outcome === 'empty' ? 'empty' : 'failed';
    session.lastCase = picked;
    session.idlePrompt = RULE_DEBUG_IDLE_HINT;
    if (outcome === 'failed') recordSourceCheckFailure(source.id, session.runId);
    else recordSourceCheckRun(source.id, session.runId);
    applyDebugView(source, session, dialog);
    return true;
  }

  // ready：用当前输入运行；输入为空时退回该源第一个通过案例
  let matched = matchSourceDebugCase(source, session.input);
  if (matched && matched.outcome === 'failed') matched = null;
  if (!matched) {
    const blank = !String(session.input.key || '').trim() && !String(session.input.url || '').trim();
    if (blank) {
      const fallback = debugScenarioCase(source, 'ok');
      if (fallback) {
        session.input = { key: String(fallback.input && fallback.input.key != null ? fallback.input.key : ''), url: String(fallback.input && fallback.input.url != null ? fallback.input.url : '') };
        debugInputsSync(session);
        matched = fallback;
      }
    }
  }
  session.runId = debugRunIdNext();
  session.idlePrompt = RULE_DEBUG_IDLE_HINT;
  if (!matched) {
    session.resultState = 'unknown';
    session.lastCase = null;
    applyDebugView(source, session, dialog);
    return false;
  }
  session.lastCase = matched;
  session.resultState = matched.outcome === 'empty' ? 'empty' : 'ok';
  recordSourceCheckRun(source.id, session.runId);
  applyDebugView(source, session, dialog);
  return true;
}

function runRuleDebugCase(options = {}) {
  const session = sourceRuleSession;
  if (!session) return false;
  const source = diagnosticResolveSource(session.sourceId);
  if (!source) return false;
  const dialog = $('#main-dialog');
  if (options && RULE_DEBUG_SCENARIOS.includes(options.scenario)) {
    return runRuleDebugScenario(source, session, options.scenario);
  }
  diagnosticSessionSyncFromDom(session, dialog);
  const key = String(session.input.key == null ? '' : session.input.key).trim().normalize('NFC');
  const url = String(session.input.url == null ? '' : session.input.url).trim().normalize('NFC');
  session.input = { key, url };
  debugInputsSync(session);
  if (!key && !url) {
    session.runId = null;
    session.resultState = 'idle';
    session.lastCase = null;
    session.idlePrompt = RULE_DEBUG_EMPTY_INPUT;
    applyDebugView(source, session, dialog);
    return false;
  }
  session.idlePrompt = RULE_DEBUG_IDLE_HINT;
  const runId = debugRunIdNext();
  session.runId = runId;
  const matched = matchSourceDebugCase(source, session.input);
  if (!matched) {
    session.resultState = 'unknown';
    session.lastCase = null;
    applyDebugView(source, session, dialog);
    return false;
  }
  session.lastCase = matched;
  const outcome = matched.outcome === 'failed' ? 'failed' : matched.outcome === 'empty' ? 'empty' : 'ok';
  session.resultState = outcome;
  if (outcome === 'failed') recordSourceCheckFailure(source.id, runId);
  else recordSourceCheckRun(source.id, runId);
  applyDebugView(source, session, dialog);
  return true;
}

function clearRuleDebugInputs() {
  const session = sourceRuleSession;
  if (!session) return;
  const source = diagnosticResolveSource(session.sourceId);
  const dialog = $('#main-dialog');
  session.input = { key: '', url: '' };
  debugInputsSync(session);
  session.runId = null;
  session.resultState = 'idle';
  session.lastCase = null;
  session.idlePrompt = RULE_DEBUG_IDLE_HINT;
  if (source) applyDebugView(source, session, dialog);
  const keyInput = $('#rule-debug-key');
  if (keyInput && typeof keyInput.focus === 'function') keyInput.focus({ preventScroll: true });
}

/* ===================== 打开 / 切换 ===================== */

function openRuleCheck(sourceId) {
  return openDiagnosticDialog('source-rules', sourceId);
}

function openRuleDebug(sourceId) {
  return openDiagnosticDialog('source-debug', sourceId);
}

function openDiagnosticDialog(mode, sourceId) {
  const source = sourceById(sourceId);
  if (!source) {
    toast('未找到该书源');
    return false;
  }
  const dialog = $('#main-dialog');
  if (!dialog) return false;
  const existing = sourceRuleSession && sourceRuleSession.sourceId === source.id ? sourceRuleSession : null;
  const returnFocus = existing && existing.returnFocus ? existing.returnFocus : diagnosticReturnFocus(source.id);
  sourceRuleSession = existing || diagnosticSessionCreate(source, mode, returnFocus);
  sourceRuleSession.mode = mode;
  sourceRuleSession.returnFocus = returnFocus;
  if (mode === 'source-rules') {
    openMainDialogFrame('source-rules', `规则检查 · ${source.name}`, renderRuleCheck(source, sourceRuleSession), RULE_CHECK_FOOTER, { sourceId: source.id });
  } else {
    const pendingScenario = takePendingReplayScenario(source.id);
    openMainDialogFrame('source-debug', `规则调试 · ${source.name}`, renderRuleDebug(source, sourceRuleSession), RULE_DEBUG_FOOTER, { sourceId: source.id });
    applyDebugView(source, sourceRuleSession, dialog);
    if (pendingScenario) runRuleDebugScenario(source, sourceRuleSession, pendingScenario);
  }
  diagnosticFocusFirst(dialog);
  return true;
}

function switchMainDialogMode(mode, options = {}) {
  if (mode !== 'source-rules' && mode !== 'source-debug') return false;
  const session = sourceRuleSession;
  if (!session) return false;
  const source = sourceById(session.sourceId);
  if (!source) return false;
  const dialog = $('#main-dialog');
  if (!dialog) return false;
  const body = dialog.querySelector('.dialog-body') || $('#dialog-content');
  const capturedScroll = body ? body.scrollTop : 0;
  const restoreScroll = options && typeof options.scrollTop === 'number' ? options.scrollTop : capturedScroll;
  diagnosticSessionSyncFromDom(session, dialog);
  session.mode = mode;
  session.scrollTop = restoreScroll;
  if (mode === 'source-rules') {
    openMainDialogFrame('source-rules', `规则检查 · ${source.name}`, renderRuleCheck(source, session), RULE_CHECK_FOOTER, { sourceId: source.id });
  } else {
    openMainDialogFrame('source-debug', `规则调试 · ${source.name}`, renderRuleDebug(source, session), RULE_DEBUG_FOOTER, { sourceId: source.id });
    applyDebugView(source, session, dialog);
    const pendingScenario = takePendingReplayScenario(source.id);
    if (pendingScenario) runRuleDebugScenario(source, session, pendingScenario);
  }
  const nextBody = dialog.querySelector('.dialog-body') || $('#dialog-content');
  if (nextBody) nextBody.scrollTop = restoreScroll;
  diagnosticFocusFirst(dialog);
  return true;
}

/* ===================== 交互（规则分组 / 展开 / 导入预览） ===================== */

function toggleRuleValueExpanded(button) {
  const expanded = button.getAttribute('aria-expanded') === 'true';
  const next = !expanded;
  button.setAttribute('aria-expanded', String(next));
  button.textContent = next ? '收起' : '展开全文';
  const controls = button.getAttribute('aria-controls');
  const pre = controls ? document.getElementById(controls) : null;
  if (!pre) return;
  const full = pre.dataset.ruleFull;
  if (full === undefined || full === null) return;
  pre.textContent = next ? full : rulePreviewValue(full);
}

function syncRuleGroupDom(session) {
  if (!session) return;
  $$('#rule-object-groups .rule-group[data-rule-group]').forEach(section => {
    const key = section.dataset.ruleGroup;
    const open = session.openGroups.has(key);
    const toggle = section.querySelector('[data-rule-toggle]');
    const body = section.querySelector('[data-rule-group-body]');
    const caret = toggle ? toggle.querySelector('.rule-group-caret') : null;
    if (toggle) toggle.setAttribute('aria-expanded', String(open));
    if (caret) caret.textContent = open ? '收起' : '展开';
    if (body) body.hidden = !open;
  });
}

function toggleRuleGroup(session, groupKey) {
  if (!session || !groupKey) return;
  if (session.openGroups.has(groupKey)) session.openGroups.delete(groupKey);
  else session.openGroups.add(groupKey);
  syncRuleGroupDom(session);
}

function applyRuleGroupAction(session, action) {
  if (!session) return;
  const keys = sourceRuleObjectDefs.map(def => def.key);
  if (action === 'expand-all') keys.forEach(key => session.openGroups.add(key));
  else if (action === 'collapse-all') keys.forEach(key => session.openGroups.delete(key));
  else return;
  syncRuleGroupDom(session);
}

function importPreviewContentHtml(item) {
  const source = item && item.source ? item.source : {};
  const read = item && item.read && typeof item.read === 'object' ? item.read : { present: [], retained: [], dropped: [], open: false };
  const rows = sourceRuleObjectDefs.map(def => {
    const state = classifySourceRuleState(source, def.key, read);
    return `<tr><td><code>${escapeHTML(def.key)}</code></td><td>${escapeHTML(sourceRuleStateLabel(state))}</td></tr>`;
  }).join('');
  const meta = [
    `名称：${source.name || '—'}`,
    source.group ? `分组：${source.group}` : '',
    source.searchUrl ? '搜索地址：已提供' : '搜索地址：未提供',
    source.enabled === false ? '已停用' : '已启用',
  ].filter(Boolean).join(' · ');
  return `<p><strong>${escapeHTML(source.name || '未命名书源')}</strong> · ${escapeHTML(source.url || '')}</p>`
    + `<p class="quiet">${escapeHTML(meta)}</p>`
    + `<table><caption>规则对象保留情况（静态摘要，未连接验证）</caption><thead><tr><th>规则对象</th><th>状态</th></tr></thead><tbody>${rows}</tbody></table>`;
}

function toggleImportPreview(button) {
  const index = Number(button.dataset.importPreview);
  const item = Number.isInteger(index) && pendingImport ? pendingImport[index] : null;
  if (!item) return;
  const row = button.closest('.import-review-item') || button.closest('[data-import-row]');
  const panel = row ? row.querySelector('[data-import-panel]') : document.getElementById(`import-preview-${index}`);
  if (!panel) return;
  const next = button.getAttribute('aria-expanded') !== 'true';
  button.setAttribute('aria-expanded', String(next));
  button.textContent = next ? '收起' : '预览';
  panel.hidden = !next;
  if (row) row.dataset.importOpen = String(next);
  if (!item.read || typeof item.read !== 'object') item.read = { present: [], retained: [], dropped: [], open: false };
  item.read.open = next;
  if (next) panel.innerHTML = importPreviewContentHtml(item);
  else panel.innerHTML = '';
}

/* ===================== 事件委托 ===================== */

function handleDiagnosticClick(event) {
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;
  const dialog = target.closest('#main-dialog');

  const groupToggle = target.closest('[data-rule-toggle]');
  if (groupToggle && dialog && sourceRuleSession) {
    event.preventDefault();
    toggleRuleGroup(sourceRuleSession, groupToggle.dataset.ruleToggle);
    return;
  }

  const ruleAction = target.closest('[data-rule-action]');
  if (ruleAction && dialog && sourceRuleSession) {
    event.preventDefault();
    applyRuleGroupAction(sourceRuleSession, ruleAction.dataset.ruleAction);
    return;
  }

  const expandButton = target.closest('[data-rule-expand]');
  if (expandButton) {
    event.preventDefault();
    toggleRuleValueExpanded(expandButton);
    return;
  }

  const replayButton = target.closest('[data-replay-scenario]');
  if (replayButton && dialog && sourceRuleSession) {
    event.preventDefault();
    const scenario = replayButton.dataset.replayScenario;
    const source = sourceById(sourceRuleSession.sourceId);
    if (!source || !RULE_DEBUG_SCENARIOS.includes(scenario)) return;
    const replayTarget = replayButton.dataset.replayTarget || 'source-debug';
    setReplayScenario(scenario, source.id);
    if (dialog.dataset.mode === 'source-debug') {
      const stage = takePendingReplayScenario(source.id) || scenario;
      runRuleDebugScenario(source, sourceRuleSession, stage);
    } else if (replayTarget === 'source-debug') {
      if (!switchMainDialogMode('source-debug', { scrollTop: 0 })) sourceReplayScenario = null;
    } else {
      sourceReplayScenario = null;
    }
    return;
  }

  const debugAction = target.closest('[data-debug-action]');
  if (debugAction) {
    event.preventDefault();
    const action = debugAction.dataset.debugAction;
    if (action === 'run') runRuleDebugCase();
    else if (action === 'clear') clearRuleDebugInputs();
    return;
  }

  const navButton = target.closest('[data-dialog-nav]');
  if (navButton) {
    const destination = navButton.dataset.dialogNav;
    if (destination === 'source-rules' || destination === 'source-debug') {
      event.preventDefault();
      switchMainDialogMode(destination);
      return;
    }
    if (dialog && dialog.id === 'main-dialog') {
      event.preventDefault();
      closeDialog(dialog);
      if (destination && typeof go === 'function') go(destination);
    }
    return;
  }

  const previewButton = target.closest('[data-import-preview]');
  if (previewButton) {
    event.preventDefault();
    toggleImportPreview(previewButton);
    return;
  }
}

function handleDiagnosticKeydown(event) {
  if (event.key !== 'Enter' || event.isComposing) return;
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;
  if (target.id === 'rule-debug-key' || target.id === 'rule-debug-url' || target.closest('[data-debug-input]')) {
    event.preventDefault();
    runRuleDebugCase();
  }
}

function handleDiagnosticChange(event) {
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;
  if (!target.closest('[data-debug-input]')) return;
  if (!sourceRuleSession) return;
  diagnosticSessionSyncFromDom(sourceRuleSession, $('#main-dialog'));
}

function bindDiagnosticInteractions() {
  document.addEventListener('click', handleDiagnosticClick);
  document.addEventListener('keydown', handleDiagnosticKeydown);
  document.addEventListener('change', handleDiagnosticChange);
}

/* ===================== 草案调试窄入口（A3 草案卡使用；虚拟书源只存在于会话内，不进书源库） ===================== */

function openDraftSourceDebug(options = {}) {
  const source = options && options.source ? options.source : null;
  const dialog = $('#main-dialog');
  if (!source || !source.id || !source.url || !dialog) return false;
  const returnFocus = document.activeElement || null;
  const session = diagnosticSessionCreate(source, 'source-debug', returnFocus);
  session.draft = {
    sessionId: options.sessionId ? String(options.sessionId) : '',
    draftId: options.draftId ? String(options.draftId) : '',
    version: Number(options.version) || 1,
    fixtureId: options.fixtureId ? String(options.fixtureId) : ''
  };
  if (options.input && typeof options.input === 'object') {
    session.input = {
      key: String(options.input.key == null ? '' : options.input.key),
      url: String(options.input.url == null ? '' : options.input.url)
    };
  }
  diagnosticDraftDebug = { source, session };
  sourceRuleSession = session;
  const footer = '<button type="button" class="button primary" data-draft-debug-send>发送结果给 Agent</button><button type="button" class="button outline" data-close>关闭</button>';
  openMainDialogFrame('source-debug', `规则调试 · 草案 v${session.draft.version} · ${source.name || '书源草案'}`, renderRuleDebug(source, session), footer, { sourceId: source.id });
  applyDebugView(source, session, dialog);
  diagnosticFocusFirst(dialog);
  return true;
}

function draftDebugSnapshot() {
  if (!diagnosticDraftDebug || !sourceRuleSession || sourceRuleSession !== diagnosticDraftDebug.session) return null;
  const session = sourceRuleSession;
  const draft = session.draft || {};
  return {
    sessionId: draft.sessionId || '',
    draftId: draft.draftId || '',
    version: Number(draft.version) || 1,
    fixtureId: draft.fixtureId || '',
    input: { key: session.input ? session.input.key : '', url: session.input ? session.input.url : '' },
    resultState: session.resultState || 'idle',
    runId: session.runId || null,
    lastCase: session.lastCase || null,
    failure: session.lastCase && session.lastCase.failure ? { ...session.lastCase.failure } : null
  };
}

/* ===================== 启动 ===================== */

resetMainDialogFrame();
bindDiagnosticInteractions();
