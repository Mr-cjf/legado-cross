'use strict';

    function openImport() {
      pendingImport=null;
      clearSourceImportError();
      showDialog('添加书源',`<p class="dialog-intro">选择 JSON / TXT 文件，或粘贴书源配置。先识别结构，再由你确认保存。</p><button class="file-pick" id="choose-source-file">${icon('import','small')}从文件导入 JSON / TXT</button><div class="divider-label">或粘贴书源内容</div><label class="sr-only" for="source-content">书源 JSON 或地址</label><textarea class="field" id="source-content" spellcheck="false" placeholder='[{"bookSourceName":"我的书源",\n  "bookSourceUrl":"https://example.com"}]'></textarea><p class="field-error" id="import-error" role="alert"></p><div class="dialog-actions"><button class="button outline" data-close>暂不添加</button><button class="button primary" id="confirm-import">识别并预览</button></div><button class="detail-return" data-action="sample-import">${icon('source','small')}先试用含本地书籍的示例书源</button><p class="quiet import-privacy">此页只保存名称、地址、分组与识别结果。原始配置不会写入存储；规则不会执行，也不会请求站点。</p>`);
    }
    const cleanLabel = (value,max=80) => String(value??'').replace(/[\u0000-\u001f]/g,' ').trim().slice(0,max);
    const canonicalURL = value => {const url=new URL(String(value).trim());if(!['http:','https:'].includes(url.protocol))throw new Error('书源地址需要以 http:// 或 https:// 开头。');if(url.username||url.password)throw new Error('书源地址不能包含用户名或密码。');url.hash='';return url.href;};
    // Read only declarative metadata; imported JavaScript and network rules are never evaluated.
    function parseExplore(value) {
      let entries=value;
      if(typeof entries==='string'){const text=entries.trim();if(!text)return {sections:[],dynamic:false};try{entries=JSON.parse(text);}catch(_){return {sections:[],dynamic:true};}}
      if(!Array.isArray(entries))return {sections:[],dynamic:!!entries};
      const sections=[];let section={title:'发现入口',entries:[]},dynamic=false;
      entries.slice(0,60).forEach((entry,index)=>{if(!entry||typeof entry!=='object')return;const title=cleanLabel(entry.title||entry.name,50),url=String(entry.url||'').trim();if(!title)return;if(!url){if(section.entries.length)sections.push(section);section={title,entries:[]};return;}if(/^\s*(?:@js:|<js>|javascript:)/i.test(url)){dynamic=true;return;}section.entries.push({id:`entry-${index}`,title});});
      if(section.entries.length)sections.push(section);return {sections,dynamic};
    }
    function parseSources(text) {
      const content=text.trim().replace(/^\uFEFF/,'');if(!content)throw new Error('请先选择文件，或粘贴书源内容。');
      let list;
      if(content.startsWith('[')||content.startsWith('{')) {
        let parsed;try{parsed=JSON.parse(content);}catch(_){throw new Error('JSON 格式似乎不完整，请检查逗号与括号后重试。');}
        list=Array.isArray(parsed)?parsed:Array.isArray(parsed.bookSources)?parsed.bookSources:[parsed];
      } else list=content.split(/\r?\n/).map(line=>line.trim()).filter(line=>line&&!line.startsWith('#')).map((url,index)=>({bookSourceName:`我的书源 ${index+1}`,bookSourceUrl:url}));
      if(!list.length)throw new Error('没有找到可导入的书源。');
      if(list.length>100)throw new Error('一次最多导入 100 个书源，请分批添加。');
      return list.map((source,index)=>{
        if(!source||typeof source!=='object')throw new Error(`第 ${index+1} 个书源格式不正确。`);
        let url;try{url=canonicalURL(source.bookSourceUrl||source.url||'');}catch(error){throw new Error(`第 ${index+1} 个书源：${error.message||'缺少有效的网址。'}`);}
        const explored=parseExplore(source.exploreUrl??source.discoverUrl),searchCapable=!!(source.searchUrl&&source.ruleSearch&&typeof source.ruleSearch==='object'&&source.ruleSearch.bookList),discoverCapable=!!(explored.sections.length&&source.ruleExplore&&typeof source.ruleExplore==='object'&&source.ruleExplore.bookList);
        return {id:`external-${Date.now().toString(36)}-${index}`,name:cleanLabel(source.bookSourceName||source.name||new URL(url).hostname),group:cleanLabel(source.bookSourceGroup||source.group||'未分组',40),url,local:false,searchCapable,discoverCapable,searchEnabled:searchCapable&&source.enabled!==false,discoverEnabled:discoverCapable&&source.enabledExplore!==false,updatedAt:Number(source.lastUpdateTime||source.updatedAt)||0,dynamicDiscover:explored.dynamic,inventory:[],sections:discoverCapable?explored.sections:[]};
      });
    }
    function importSources() {
      try{
        const seen=new Set(),imported=parseSources($('#source-content').value).filter(source=>{if(seen.has(source.url))return false;seen.add(source.url);return true;});
        pendingImport=imported.map(source=>{const existing=state.sources.find(item=>item.url===source.url);return {source,existingId:existing?.id,status:!existing?'new':source.updatedAt>Number(existing.updatedAt||0)?'update':'existing'};});
        showImportReview();
      }catch(error){$('#import-error').textContent=error.message;showSourceImportError(error&&(error.kind==='network'||error.kind==='file')?error.kind:'format');}
    }
    function showImportReview() {
      if(!pendingImport)return;
      showDialog('确认导入书源',`<p class="dialog-intro">按书源地址判断重复，再比较配置中的更新时间。选择需要保存的项目。</p><div class="import-review">${pendingImport.map((item,index)=>`<label class="import-review-row"><input type="checkbox" data-import-index="${index}" ${item.status==='existing'?'':'checked'}><span><strong>${escapeHTML(item.source.name)}</strong><small>${escapeHTML(item.source.url)}</small><small>${item.source.searchCapable?'有搜索结构':'未识别搜索结构'} · ${item.source.discoverCapable?`${item.source.sections.flatMap(section=>section.entries).length} 个发现入口`:'未识别静态发现入口'}${item.source.dynamicDiscover?' · 含动态发现部分':''}</small>${item.existingId&&sourceById(item.existingId)?.local?'<small class="import-caution">此地址现为本地示例。替换后会成为外部静态源，不再关联示例书。</small>':''}</span><span class="tag">${{new:'新增',update:'可更新',existing:'已存在'}[item.status]}</span></label>`).join('')}</div>${pendingImport.some(item=>item.existingId)?'<label class="preserve-import"><input type="checkbox" id="preserve-import" checked>保留本地名称、分组及搜索 / 发现开关</label>':''}<p class="import-privacy quiet">只识别配置结构，尚未连接或验证。缺失的能力不会补成可用规则；同地址替换也不会继承示例书籍。</p><div class="dialog-actions"><button class="button outline" data-action="import-back">重新选择</button><button class="button primary" data-action="apply-import">保存所选书源</button></div><p class="field-error" id="import-review-error" role="alert"></p>`);
    }
    function applyImport() {
      if(!pendingImport)return;const selected=$$('[data-import-index]:checked').map(input=>pendingImport[Number(input.dataset.importIndex)]),preserve=$('#preserve-import')?.checked!==false;
      if(!selected.length){$('#import-review-error').textContent='请勾选至少一个需要保存的书源。';return;}
      let added=0,updated=0;
      selected.forEach(({source,existingId})=>{const index=state.sources.findIndex(item=>item.id===existingId);if(index<0){state.sources.push(source);added++;return;}const existing=state.sources[index],next={...source,id:existing.id};if(preserve){next.name=existing.name;next.group=existing.group;next.searchEnabled=!!existing.searchEnabled&&source.searchCapable;next.discoverEnabled=!!existing.discoverEnabled&&source.discoverCapable;}state.sources[index]=next;updated++;});
      pendingImport=null;save();go('sources',{top:0});clearSourceImportError();showDialog('书源已保存',`<div class="import-success">${icon('check')}<div><strong>${added?`新增 ${added} 个` :''}${added&&updated?'，':''}${updated?`替换 ${updated} 个`:''}书源</strong><p>已保存静态识别结果。外部源尚未连接，不会在这份离线预览中产生书籍。</p></div></div><div class="dialog-actions"><button class="button outline" data-close>查看管理列表</button><button class="button primary" data-action="sample-import">试用本地书源</button></div>`);
    }
    function importSample() {
      const existing=state.sources.find(source=>source.url===sampleSource.url);
      if(existing?.local){showDialog('南窗小集已在书源中',`<p class="dialog-intro">这个本地示例源包含《潮汐档案》《槐里茶铺》和《给明天的树》，可以直接浏览、搜书与阅读。</p><div class="dialog-actions"><button class="button outline" data-search-source="${existing.id}">去搜书</button><button class="button primary" data-browse-source="${existing.id}">去逛逛${icon('arrow','small')}</button></div>`);return;}
      showDialog('导入本地示例书源',`<div class="source-preview-mark">南</div><p class="detail-intro">南窗小集</p><p class="dialog-intro" style="margin-top:9px">三本原创书，三个小入口。导入后就能沿着书单看详情、选章节，或将喜欢的书放回书架。</p><p class="import-privacy quiet">这是虚构的本地书源，直接使用页面内的原创内容，不会访问网络。${existing?'已有同地址的外部记录；确认后替换为此本地示例。':''}</p><div class="dialog-actions"><button class="button outline" data-close>再想想</button><button class="button primary" data-action="confirm-sample">确认导入</button></div>`);
    }
    function confirmSample() {
      const index=state.sources.findIndex(source=>source.url===sampleSource.url),next=structuredClone(sampleSource);if(index>=0)state.sources[index]={...next,id:state.sources[index].id};else state.sources.push(next);save();go('sources',{top:0});const id=index>=0?state.sources[index].id:next.id;
      showDialog('南窗小集已导入',`<div class="import-success">${icon('check')}<div><strong>三本原创书，已备好。</strong><p>从发现里逛一逛，或直接搜索书名、作者。</p></div></div><div class="dialog-actions"><button class="button outline" data-search-source="${id}">在此搜书</button><button class="button primary" data-browse-source="${id}">去逛逛${icon('arrow','small')}</button></div>`);
    }
    function sourceCapabilityNote(source) {
      if(!source.local)return `${source.searchCapable?'已识别搜索结构':'未识别搜索结构'} · ${source.discoverCapable?'已识别发现入口':source.dynamicDiscover?'动态发现未执行':'未识别静态发现入口'} · 尚未连接`;
      return `${source.inventory?.length||0} 本本地原创${source.dynamicDiscover?' · 动态发现入口暂不可用':source.searchCapable&&!source.discoverCapable?' · 仅搜索':!source.searchCapable&&source.discoverCapable?' · 仅发现':' · 可离线阅读'}`;
    }
    function renderSources() {
      syncSourceSamples();
      $('#manage-group').innerHTML=groupOptions(state.sources,manager.group);$('#manage-source-name').value=manager.name;
      const visible=state.sources.filter(source=>(manager.group==='all'||source.group===manager.group)&&source.name.toLocaleLowerCase().includes(manager.name.toLocaleLowerCase()));
      visible.sort((left,right)=>Number(!!right.pinned)-Number(!!left.pinned));
      $('#source-count').textContent=`${visible.length} / ${state.sources.length} 个书源`;
      $('#source-list').innerHTML=state.sources.length?visible.map(source=>`<article class="managed-source" data-source-id="${escapeHTML(source.id)}" tabindex="0"><div class="source-row"><div class="source-monogram">${escapeHTML(source.name.slice(0,1)||'书')}</div><div class="source-info"><h3>${escapeHTML(source.name)}<span class="tag">${escapeHTML(source.group||'未分组')}</span>${source.local?'<span class="tag">示例</span>':''}</h3><p>${escapeHTML(sourceCapabilityNote(source))}</p><p class="source-address">${escapeHTML(source.url)}</p></div><button class="icon-button" data-source-menu="${escapeHTML(source.id)}" aria-haspopup="menu" aria-controls="source-menu" aria-expanded="false" aria-label="${escapeHTML(source.name)}的书源菜单" title="书源菜单">${icon('more')}</button></div><div class="managed-source-bottom"><div class="source-flags"><label><button class="switch" data-source-search="${escapeHTML(source.id)}" role="switch" aria-checked="${!!source.searchEnabled}" aria-label="${escapeHTML(source.name)}参与搜书" ${source.searchCapable?'':'disabled'}></button><span>参与搜书</span></label><label><button class="switch" data-source-discover="${escapeHTML(source.id)}" role="switch" aria-checked="${!!source.discoverEnabled}" aria-label="${escapeHTML(source.name)}开启发现" ${source.discoverCapable?'':'disabled'}></button><span>开启发现</span></label></div><div class="source-management-actions">${source.searchCapable?`<button class="text-button" data-search-source="${escapeHTML(source.id)}">去搜书${icon('search','small')}</button>`:''}${source.discoverCapable?`<button class="text-button" data-browse-source="${escapeHTML(source.id)}">去逛逛${icon('arrow','small')}</button>`:''}</div></div></article>`).join('')||`<div class="empty"><h3>没有匹配的书源</h3><p>换个分组，或清除名称筛选。</p><button class="button outline" data-action="clear-manager-filter">清除筛选</button></div>`:'';
      if(!state.sources.length){setRegionEmpty(sourceRegionContainer,'还没有书源，先导入一个吧。',0);}
      else{clearRegionStatus(sourceRegionContainer,0);clearRegionState(sourceRegionContainer,0);}
    }
    function openSourceMenu(id) {
      const source=sourceById(id);if(!source)return;
      const key=escapeHTML(id);
      showDialog(source.name,`<div class="source-menu">
        <button data-edit-source="${key}">编辑</button>
        <button data-source-pin="${key}" aria-pressed="${!!source.pinned}">置顶</button>
        <button data-search-source="${key}" ${source.searchCapable?'':'disabled'}>搜索</button>
        <button data-source-refresh="${key}">刷新</button>
        <button data-source-delete="${key}">删除</button>
      </div>`);
    }
    function editSource(id) {
      const source=sourceById(id);if(!source)return;
      closeSourceMenu();
      const mainDialog=$('#main-dialog');if(mainDialog&&mainDialog.open)closeDialog(mainDialog);
      const editor=$('#source-editor');if(!editor)return;
      ensureSourceEditorActions();
      sourceEditorState.open=true;sourceEditorState.sourceId=id;sourceEditorState.activeTab='basic';sourceEditorState.dirty=false;sourceEditorState.errors=[];sourceEditorState.structureOk=false;
      $('#edit-source-url').value=source.url;
      $('#edit-source-name').value=source.name;
      $('#edit-source-group').value=source.group||'';
      for(let index=0;index<7;index+=1){const field=$(`#edit-source-field-${index}`);if(field)field.value='';}
      const typeSelect=$('#edit-source-type');if(typeSelect)typeSelect.value=Number(source.type)===2||source.id==='slow'?'图片':'文本';
      const checks=editor.querySelectorAll('.source-editor-checks input[type="checkbox"]');
      if(checks[0])checks[0].checked=source.enabled!==undefined?!!source.enabled:!!(source.local||source.searchEnabled);
      const discoverCheck=$('#edit-source-discover');if(discoverCheck){discoverCheck.checked=!!source.discoverEnabled;discoverCheck.disabled=!source.discoverCapable;}
      const dirtyNode=$('#source-editor-dirty');if(dirtyNode){dirtyNode.textContent=editorDirtyText;dirtyNode.hidden=true;}
      const structureOk=$('#editor-structure-ok');if(structureOk){structureOk.textContent=editorStructureOkText;structureOk.hidden=true;}
      const summary=$('#source-editor-errors');if(summary){summary.hidden=true;summary.textContent='';}
      switchSourceEditorTab('basic');
      editor.hidden=false;
      if (typeof syncLocks === 'function') syncLocks();
      validateSourceEditor();
      const activeTab=$('#source-editor [role="tab"][aria-selected="true"]');if(activeTab)activeTab.focus({preventScroll:true});
    }
    function confirmSourceDeletion(id) {
      const source=sourceById(id);if(!source)return;
      showDialog('删除书源',`<p class="dialog-intro">从这个浏览器的书源列表删除「${escapeHTML(source.name)}」？</p><div class="dialog-actions"><button class="button outline" data-close>取消</button><button class="button primary" data-confirm-source-delete="${escapeHTML(id)}">删除</button></div>`);
    }
    function navigateSource(id,purpose) {
      const source=sourceById(id);if(!source)return;
      if(purpose==='search'){if(!source.searchCapable)return;source.searchEnabled=true;save();openSearch(`source:${id}`);return;}
      if(!source.discoverCapable)return;source.discoverEnabled=true;save();discovery.name='';discovery.group='all';chooseEntry(id,source.sections[0].entries[0].id);
    }
    // ==== 区域状态（书源列表区 index 0 / 导入区 index 1，两个 .region-status 都在 #view-sources 内）====
    const sourceRegionContainer = $('#view-sources');
    const SOURCE_LIST_REGION_INDEX = 0;
    const SOURCE_IMPORT_REGION_INDEX = 1;
    let sourceMenuTrigger = null;

    function syncSourceSamples() {
      sourceListSamples.forEach(sample => {
        const target = state.sources.find(source => source.id === sample.id);
        if (!target) return;
        if (target.pinned === undefined) target.pinned = !!sample.pinned;
        if (target.type === undefined) target.type = Number(sample.type) || 0;
        if (target.enabled === undefined) target.enabled = sample.enabled !== false;
      });
    }

    function showSourceImportError(kind) {
      const key = kind === 'network' ? 'importNetwork' : kind === 'file' ? 'importFile' : 'importFormat';
      setRegionError(sourceRegionContainer, {
        message: stateCopy.error[key],
        cacheNote: '',
        onRetry: () => { clearSourceImportError(); openImport(); },
      }, SOURCE_IMPORT_REGION_INDEX);
    }

    function clearSourceImportError() {
      clearRegionState(sourceRegionContainer, SOURCE_IMPORT_REGION_INDEX);
      clearRegionStatus(sourceRegionContainer, SOURCE_IMPORT_REGION_INDEX);
    }

    // ==== 上下文菜单（#source-menu，定位按 #view-sources 包含块换算）====
    function updateSourceMenuPinLabel(source) {
      const menu = $('#source-menu');
      if (!menu) return;
      const pinItem = menu.querySelector('[role="menuitem"][data-action="pin"]');
      if (pinItem) pinItem.textContent = source && source.pinned ? '取消置顶' : '置顶';
    }

    function positionSourceMenu(anchor) {
      const view = $('#view-sources'), menu = $('#source-menu');
      if (!view || !menu) return;
      const viewRect = view.getBoundingClientRect();
      const anchorRect = anchor && anchor.getBoundingClientRect ? anchor.getBoundingClientRect() : viewRect;
      const menuRect = menu.getBoundingClientRect();
      const gap = 6, padding = 8;
      let left = anchorRect.left - viewRect.left;
      let top = anchorRect.bottom - viewRect.top + gap;
      const minLeft = padding - viewRect.left, maxLeft = window.innerWidth - padding - menuRect.width - viewRect.left;
      const minTop = padding - viewRect.top, maxTop = window.innerHeight - padding - menuRect.height - viewRect.top;
      left = maxLeft >= minLeft ? Math.min(Math.max(left, minLeft), maxLeft) : minLeft;
      if (top > maxTop) top = anchorRect.top - viewRect.top - menuRect.height - gap;
      top = maxTop >= minTop ? Math.min(Math.max(top, minTop), maxTop) : minTop;
      menu.style.left = `${Math.round(left)}px`;
      menu.style.top = `${Math.round(top)}px`;
    }

    function openSourceMenuLayer(id, anchor) {
      const source = sourceById(id), menu = $('#source-menu');
      if (!source || !menu) return;
      sourceMenuState.open = true;
      sourceMenuState.sourceId = id;
      sourceMenuState.pinned = !!source.pinned;
      sourceMenuTrigger = anchor || null;
      const triggerButton = anchor ? (anchor.matches('[data-source-menu]') ? anchor : anchor.querySelector('[data-source-menu]')) : null;
      if (triggerButton) triggerButton.setAttribute('aria-expanded', 'true');
      updateSourceMenuPinLabel(source);
      menu.hidden = false;
      positionSourceMenu(anchor);
      const first = menu.querySelector('[role="menuitem"]');
      if (first) first.focus({ preventScroll: true });
    }

    function closeSourceMenu(restoreFocus) {
      const menu = $('#source-menu');
      if (menu) { menu.hidden = true; menu.style.left = ''; menu.style.top = ''; }
      const wasOpen = sourceMenuState.open;
      sourceMenuState.open = false;
      const trigger = sourceMenuTrigger;
      const triggerButton = trigger ? (trigger.matches('[data-source-menu]') ? trigger : trigger.querySelector('[data-source-menu]')) : null;
      if (triggerButton) triggerButton.setAttribute('aria-expanded', 'false');
      sourceMenuTrigger = null;
      if (wasOpen && restoreFocus && trigger && document.contains(trigger)) trigger.focus({ preventScroll: true });
    }

    function refreshSourceList() {
      renderSources();
      toast('本地书源列表已刷新');
    }

    function handleSourceMenuAction(action) {
      const id = sourceMenuState.sourceId;
      if (!id) { closeSourceMenu(); return; }
      const source = sourceById(id);
      closeSourceMenu(false);
      if (action === 'edit') { editSource(id); return; }
      if (action === 'pin') {
        if (!source) return;
        source.pinned = !source.pinned;
        sourceMenuState.pinned = !!source.pinned;
        save(); renderSources();
        toast(source.pinned ? `${source.name}已置顶` : `${source.name}已取消置顶`);
        return;
      }
      if (action === 'search') { if (source) navigateSource(id, 'search'); return; }
      if (action === 'refresh') { refreshSourceList(); return; }
      if (action === 'delete') { if (source) confirmSourceDeletion(id); return; }
    }

    // ==== 六 Tab 编辑器（填充静态 #source-editor；旧动态模板的 data-source-editor-tab="N" 与 data-source-editor-panel 已移除）====
    function ensureSourceEditorActions() {
      const editor = $('#source-editor');
      if (!editor || editor.querySelector('[data-editor-actions]')) return;
      const actions = document.createElement('div');
      actions.className = 'dialog-actions';
      actions.setAttribute('data-editor-actions', '');
      const cancel = document.createElement('button');
      cancel.type = 'button'; cancel.className = 'button outline';
      cancel.setAttribute('data-editor-cancel', ''); cancel.textContent = '取消';
      const saveButton = document.createElement('button');
      saveButton.type = 'button'; saveButton.className = 'button primary';
      saveButton.setAttribute('data-editor-save', ''); saveButton.textContent = '保存';
      actions.append(cancel, saveButton);
      editor.appendChild(actions);
    }

    function switchSourceEditorTab(tabId) {
      const editor = $('#source-editor');
      if (!editor) return;
      const tabs = $$('#source-editor [role="tab"]');
      const target = tabs.find(tab => tab.getAttribute('data-tab') === tabId) || tabs[0];
      if (!target) return;
      tabs.forEach(tab => {
        const selected = tab === target;
        tab.setAttribute('aria-selected', String(selected));
        tab.tabIndex = selected ? 0 : -1;
      });
      $$('#source-editor [role="tabpanel"]').forEach(panel => {
        panel.hidden = panel.id !== target.getAttribute('aria-controls');
      });
      sourceEditorState.activeTab = target.getAttribute('data-tab') || 'basic';
    }

    function focusSourceEditorField(field) {
      const input = document.getElementById(field);
      if (!input) return;
      const panel = input.closest('[role="tabpanel"]');
      if (panel) switchSourceEditorTab(panel.id.replace(/^panel-/, ''));
      input.focus({ preventScroll: true });
      input.scrollIntoView({ block: 'nearest' });
    }

    function validateSourceEditor() {
      const setError = (field, message) => {
        const node = document.getElementById(`err-${field}`);
        if (node) { node.textContent = message; node.hidden = !message; }
      };
      ['edit-source-name', 'edit-source-url', 'edit-source-group'].forEach(field => setError(field, ''));
      const errors = [];
      const pushError = (field, label, message) => { setError(field, message); errors.push({ field, label, message }); };
      const nameInput = $('#edit-source-name'), urlInput = $('#edit-source-url'), groupInput = $('#edit-source-group');
      const name = nameInput ? nameInput.value.trim() : '';
      if (!name) pushError('edit-source-name', '源名称', '请填写书源名称。');
      const url = urlInput ? urlInput.value.trim() : '';
      if (!url) pushError('edit-source-url', '源 URL', '请填写书源地址。');
      else if (!/^https?:\/\/[^\s]+$/i.test(url)) pushError('edit-source-url', '源 URL', '书源地址需要以 http:// 或 https:// 开头。');
      const group = groupInput ? groupInput.value.trim() : '';
      if (group.length > 40) pushError('edit-source-group', '源分组', '分组名称最多 40 个字符。');
      sourceEditorState.errors = errors;
      const summary = $('#source-editor-errors');
      if (summary) {
        summary.textContent = '';
        if (errors.length) {
          summary.hidden = false;
          const title = document.createElement('p');
          title.textContent = `${errors.length} 项错误`;
          const list = document.createElement('ul');
          errors.forEach(error => {
            const item = document.createElement('li');
            const button = document.createElement('button');
            button.type = 'button';
            button.setAttribute('data-editor-error-field', error.field);
            button.textContent = `${error.label}：${error.message}`;
            item.appendChild(button);
            list.appendChild(item);
          });
          summary.append(title, list);
        } else {
          summary.hidden = true;
        }
      }
      const structureOk = $('#editor-structure-ok');
      if (structureOk) {
        structureOk.hidden = errors.length > 0;
        if (!errors.length) structureOk.textContent = editorStructureOkText;
      }
      sourceEditorState.structureOk = errors.length === 0;
      return errors.length === 0;
    }

    function markSourceEditorDirty() {
      if (sourceEditorState.dirty) return;
      sourceEditorState.dirty = true;
      const node = $('#source-editor-dirty');
      if (node) { node.textContent = editorDirtyText; node.hidden = false; }
    }

    function closeSourceEditor(restoreFocus) {
      const editor = $('#source-editor');
      if (!editor) return;
      const wasOpen = sourceEditorState.open;
      const sourceId = sourceEditorState.sourceId;
      editor.hidden = true;
      if (typeof syncLocks === 'function') syncLocks();
      sourceEditorState.open = false;
      sourceEditorState.sourceId = null;
      sourceEditorState.dirty = false;
      sourceEditorState.errors = [];
      sourceEditorState.structureOk = false;
      if (wasOpen && restoreFocus && sourceId) {
        const trigger = $$('[data-source-menu]').find(node => node.getAttribute('data-source-menu') === sourceId && node.offsetParent !== null);
        if (trigger) trigger.focus({ preventScroll: true });
      }
    }

    function saveSourceEditor() {
      if (!validateSourceEditor()) {
        const summary = $('#source-editor-errors');
        if (summary) { summary.focus(); summary.scrollIntoView({ block: 'nearest' }); }
        return;
      }
      const source = sourceById(sourceEditorState.sourceId);
      if (!source) { closeSourceEditor(true); return; }
      source.name = cleanLabel($('#edit-source-name').value);
      source.group = cleanLabel($('#edit-source-group').value, 40) || '未分组';
      source.discoverEnabled = !!source.discoverCapable && $('#edit-source-discover').checked;
      const checks = $('#source-editor').querySelectorAll('.source-editor-checks input[type="checkbox"]');
      if (checks[0]) source.enabled = !!checks[0].checked;
      manager.group = 'all';
      save();
      closeSourceEditor(false);
      renderSources();
      toast('书源设置已保存');
    }

    // ==== 事件绑定（本文件内绑定；菜单项与编辑器按钮 stopPropagation，避免与 11-app.js 全局委托撞名）====
    (function bindSourceInteractions() {
      const list = $('#source-list');
      const menu = $('#source-menu');
      const editor = $('#source-editor');
      const editSourceError = $('#edit-source-error');
      if (editSourceError) editSourceError.hidden = true;

      if (list) {
        list.addEventListener('click', event => {
          const trigger = event.target.closest('[data-source-menu]');
          if (!trigger) return;
          event.stopPropagation();
          const id = trigger.getAttribute('data-source-menu');
          if (sourceMenuState.open && sourceMenuState.sourceId === id) { closeSourceMenu(); return; }
          openSourceMenuLayer(id, trigger);
        });
        list.addEventListener('contextmenu', event => {
          const row = event.target.closest('[data-source-id]');
          if (!row) return;
          event.preventDefault();
          openSourceMenuLayer(row.getAttribute('data-source-id'), event.target.closest('[data-source-menu]') || row);
        });
        list.addEventListener('keydown', event => {
          if (event.key !== 'ContextMenu' && event.key !== 'Enter') return;
          const row = event.target.closest('[data-source-id]');
          if (!row) return;
          const trigger = event.target.closest('[data-source-menu]');
          if (event.key === 'Enter' && (trigger || event.target.closest('button,input,select,textarea,a'))) return;
          event.preventDefault();
          event.stopPropagation();
          openSourceMenuLayer(row.getAttribute('data-source-id'), trigger || row);
        });
        let pressTimer = null, pressRow = null, pressX = 0, pressY = 0;
        const cancelPress = () => { if (pressTimer) { clearTimeout(pressTimer); pressTimer = null; } pressRow = null; };
        list.addEventListener('pointerdown', event => {
          if (event.button !== undefined && event.button !== 0) return;
          if (event.target.closest('button,input,select,textarea,a')) return;
          const row = event.target.closest('[data-source-id]');
          if (!row) return;
          cancelPress();
          pressRow = row; pressX = event.clientX; pressY = event.clientY;
          pressTimer = setTimeout(() => {
            pressTimer = null;
            const target = pressRow; pressRow = null;
            if (target) openSourceMenuLayer(target.getAttribute('data-source-id'), target);
          }, 500);
        });
        list.addEventListener('pointermove', event => {
          if (!pressTimer) return;
          if (Math.abs(event.clientX - pressX) > 10 || Math.abs(event.clientY - pressY) > 10) cancelPress();
        });
        list.addEventListener('pointerup', cancelPress);
        list.addEventListener('pointercancel', cancelPress);
        list.addEventListener('pointerleave', cancelPress);
      }

      if (menu) {
        menu.addEventListener('click', event => {
          const item = event.target.closest('[role="menuitem"][data-action]');
          if (!item) return;
          event.stopPropagation();
          event.preventDefault();
          handleSourceMenuAction(item.getAttribute('data-action'));
        });
        menu.addEventListener('keydown', event => {
          if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return;
          const items = $$('#source-menu [role="menuitem"]');
          if (!items.length) return;
          event.preventDefault();
          const index = items.indexOf(document.activeElement);
          const step = event.key === 'ArrowDown' ? 1 : -1;
          items[(index + step + items.length) % items.length].focus({ preventScroll: true });
        });
      }

      document.addEventListener('pointerdown', event => {
        if (!sourceMenuState.open) return;
        if (event.target.closest('#source-menu') || event.target.closest('[data-source-menu]')) return;
        closeSourceMenu();
      }, true);

      document.addEventListener('keydown', event => {
        if (event.key !== 'Escape') return;
        if (sourceEditorState.open) { event.preventDefault(); event.stopPropagation(); closeSourceEditor(true); return; }
        if (sourceMenuState.open) { event.preventDefault(); event.stopPropagation(); closeSourceMenu(true); }
      }, true);

      if (editor) {
        editor.addEventListener('click', event => {
          const tab = event.target.closest('[role="tab"]');
          if (tab) { event.stopPropagation(); event.preventDefault(); switchSourceEditorTab(tab.getAttribute('data-tab')); return; }
          const saveButton = event.target.closest('[data-editor-save]');
          if (saveButton) { event.stopPropagation(); event.preventDefault(); saveSourceEditor(); return; }
          const cancelButton = event.target.closest('[data-editor-cancel]');
          if (cancelButton) { event.stopPropagation(); event.preventDefault(); closeSourceEditor(true); return; }
          const errorButton = event.target.closest('[data-editor-error-field]');
          if (errorButton) { event.stopPropagation(); event.preventDefault(); focusSourceEditorField(errorButton.getAttribute('data-editor-error-field')); return; }
          if (event.target.closest('button')) event.stopPropagation();
        });
        editor.addEventListener('keydown', event => {
          const tab = event.target.closest('[role="tab"]');
          if (!tab) return;
          const tabs = $$('#source-editor [role="tab"]');
          const index = tabs.indexOf(tab);
          let nextIndex = -1;
          if (event.key === 'ArrowRight') nextIndex = (index + 1) % tabs.length;
          else if (event.key === 'ArrowLeft') nextIndex = (index - 1 + tabs.length) % tabs.length;
          else if (event.key === 'Home') nextIndex = 0;
          else if (event.key === 'End') nextIndex = tabs.length - 1;
          if (nextIndex >= 0) {
            event.preventDefault();
            event.stopPropagation();
            tabs[nextIndex].focus();
            switchSourceEditorTab(tabs[nextIndex].getAttribute('data-tab'));
          }
        });
        editor.addEventListener('input', () => { if (sourceEditorState.open) markSourceEditorDirty(); });
        editor.addEventListener('change', () => { if (sourceEditorState.open) markSourceEditorDirty(); });
      }
    })();
