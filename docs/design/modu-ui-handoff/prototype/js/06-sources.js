'use strict';

    function openImport() {
      pendingImport=null;
      clearSourceImportError();
      showDialog('添加书源',`<p class="dialog-intro">选择 JSON / TXT 文件，或粘贴书源配置。先识别结构，再由你确认保存。</p><button class="file-pick" id="choose-source-file">${icon('import','small')}从文件导入 JSON / TXT</button><div class="divider-label">或粘贴书源内容</div><label class="sr-only" for="source-content">书源 JSON 或地址</label><textarea class="field" id="source-content" spellcheck="false" placeholder='[{"bookSourceName":"我的书源",\n  "bookSourceUrl":"https://example.com"}]'></textarea><p class="field-error" id="import-error" role="alert"></p><div class="dialog-actions"><button class="button outline" data-close>暂不添加</button><button class="button primary" id="confirm-import">识别并预览</button></div><button class="detail-return" data-action="sample-import">${icon('source','small')}先试用含本地书籍的示例书源</button><p class="quiet import-privacy">此页只保存名称、地址、分组与识别结果。原始配置不会写入存储；规则不会执行，也不会请求站点。</p>`);
    }
    const cleanLabel = (value,max=80) => String(value??'').replace(/[\u0000-\u001f]/g,' ').trim().slice(0,max);
    const sourceTypeLabel = source => Number(source.bookSourceType)===2?'图片':'文本';
    const canonicalURL = value => {const url=new URL(String(value).trim());if(!['http:','https:'].includes(url.protocol))throw new Error('书源地址需要以 http:// 或 https:// 开头。');if(url.username||url.password)throw new Error('书源地址不能包含用户名或密码。');url.hash='';return url.href;};
    // Read only declarative metadata; imported JavaScript and network rules are never evaluated.
    // 保留全部发现条目（不再截断）：title / url / style 供发现页读取布局权重与翻页；
    // style 预留 layout_wrapBefore 键；动态 url（@js:/<js>/javascript:）保留并标 dynamic；button 归入当前分组。
    function parseExplore(value) {
      let entries=value;
      if(typeof entries==='string'){const text=entries.trim();if(!text)return {sections:[],entries:[],dynamic:false};try{entries=JSON.parse(text);}catch(_){return {sections:[],entries:[],dynamic:true};}}
      if(!Array.isArray(entries))return {sections:[],entries:[],dynamic:!!entries};
      const sections=[],kept=[];let section={title:'',entries:[]},dynamic=false;
      const styleOf=entry=>{const raw=entry.style&&typeof entry.style==='object'?entry.style:{};return {layout_flexBasisPercent:raw.layout_flexBasisPercent,layout_flexGrow:raw.layout_flexGrow,layout_wrapBefore:raw.layout_wrapBefore};};
      entries.forEach((entry,index)=>{
        if(!entry||typeof entry!=='object')return;
        const title=cleanLabel(entry.title||entry.name,50),url=String(entry.url||'').trim(),isButton=entry.type==='button';
        if(!title)return;
        const id=`entry-${index}`;
        if(isButton){
          kept.push({id,title,type:'button',action:String(entry.action||''),style:styleOf(entry)});
          section.entries.push({id,title});
          return;
        }
        if(!url){
          if(section.entries.length)sections.push(section);
          section={title,entries:[]};
          if(entry.style&&typeof entry.style==='object')section.style=styleOf(entry);
          return;
        }
        const isDynamic=/^\s*(?:@js:|<js>|javascript:)/i.test(url);
        if(isDynamic)dynamic=true;
        kept.push({id,title,type:'link',url,style:styleOf(entry),dynamic:isDynamic||undefined});
        section.entries.push({id,title});
      });
      if(section.entries.length)sections.push(section);
      return {sections,entries:kept,dynamic};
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
        const rawExplore=source.exploreUrl??source.discoverUrl,explored=parseExplore(rawExplore),searchCapable=sourceHasSearchCapability(source),discoverCapable=sourceHasDiscoverCapability({...source,exploreUrl:rawExplore,sections:explored.sections});
        const exploreUrl=typeof rawExplore==='string'?rawExplore.trim():(rawExplore==null?'':JSON.stringify(rawExplore));
        const ruleSearch=source.ruleSearch&&typeof source.ruleSearch==='object'?source.ruleSearch:null;
        // 真实夹具（04-tuku-comic.json）把离线标记放在 offlineSample 对象里：提取到来源顶层，兼容顶层写法。
        const sampleMeta=source.offlineSample&&typeof source.offlineSample==='object'?source.offlineSample:null;
        const sampleMarker=String(source.sampleMarker||sampleMeta?.marker||''),replayPathPrefix=String(source.replayPathPrefix||sampleMeta?.replayPathPrefix||'').trim();
        // 离线回放仅在三项标记齐全时启用；普通同址导入不会获得样例书目。
        const offlineSample=(source.offlineSample===true||!!sampleMeta)&&sampleMarker===TUKU_OFFLINE_MARKER&&!!replayPathPrefix;
        const built={id:`external-${Date.now().toString(36)}-${index}`,name:cleanLabel(source.bookSourceName||source.name||new URL(url).hostname),group:cleanLabel(source.bookSourceGroup||source.group||'未分组',40),url,local:offlineSample,bookSourceType:Number(source.bookSourceType)||0,enabled:source.enabled!==false,searchCapable,discoverCapable,searchEnabled:typeof source.enabledSearch==='boolean'?source.enabledSearch:searchCapable&&source.enabled!==false,discoverEnabled:typeof source.enabledExplore==='boolean'?source.enabledExplore:discoverCapable&&source.enabledExplore!==false,updatedAt:Number(source.lastUpdateTime||source.updatedAt)||0,dynamicDiscover:explored.dynamic,inventory:[],sections:discoverCapable?explored.sections:[],exploreUrl,exploreEntries:explored.entries,searchUrl:String(source.searchUrl||'').trim(),ruleSearch,checkKeyWord:String(ruleSearch?.checkKeyWord||source.checkKeyWord||'').trim(),offlineSample,sampleMarker:offlineSample?sampleMarker:'',replayPathPrefix:offlineSample?replayPathPrefix:''};
        // 动态发现夹具（<js> exploreUrl，静态解析为空）：用夹具静态提取的 exploreItems 生成分类，供发现页目录与回放使用。
        if(dynamicExploreFixture(built)){const categories=sourceDiscoverCategories(built);built.sections=categories;built.exploreEntries=categories.flatMap(section=>section.entries);}
        if(typeof recordSourceRuleSnapshot === 'function'){const read=recordSourceRuleSnapshot(source,built);if(read)sourceImportRead[built.url]=read;}
        return built;
      });
    }
    function importSources() {
      const trigger=$('#confirm-import');
      const setBusy=busy=>{if(!trigger)return;if(busy){trigger.setAttribute('aria-busy','true');trigger.disabled=true;trigger.textContent='正在解析书源…';}else{trigger.removeAttribute('aria-busy');trigger.disabled=false;trigger.textContent='识别并预览';}};
      setBusy(true);
      try{
        const seen=new Set(),imported=parseSources($('#source-content').value).filter(source=>{if(seen.has(source.url))return false;seen.add(source.url);return true;});
        pendingImport=imported.map(source=>{const existing=state.sources.find(item=>item.url===source.url);return {source,existingId:existing?.id,status:!existing?'new':source.updatedAt>Number(existing.updatedAt||0)?'update':'existing',read:sourceImportRead[source.url]||{present:[],retained:[],dropped:[],open:false}};});
        showImportReview();
      }catch(error){$('#import-error').textContent=error.message;showSourceImportError(error&&(error.kind==='network'||error.kind==='file')?error.kind:'format');}
      finally{setBusy(false);}
    }
    function showImportReview() {
      if(!pendingImport)return false;
      const bodyHtml=`<div id="import-review" class="import-review-shell" data-mode="import-review" data-count="${pendingImport.length}"><p class="dialog-intro">逐条预览解析结果；格式错误仍整批拒绝，不做部分导入。</p><div class="import-review">${pendingImport.map((item,index)=>`<div class="import-review-item" data-import-row="${index}" data-import-open="false"><div class="import-review-row"><input type="checkbox" data-import-index="${index}" ${item.status==='existing'?'':'checked'}><div class="import-review-summary"><strong>${escapeHTML(item.source.name)}</strong><span class="tag">${{new:'新增',update:'可更新',existing:'已存在'}[item.status]}</span><span class="import-review-url">${escapeHTML(item.source.url)}</span><span class="import-review-meta">${sourceTypeLabel(item.source)} · ${item.source.enabled!==false?'已启用':'已停用'}</span>${item.existingId&&sourceById(item.existingId)?.local?'<small class="import-caution">此地址现为本地示例。替换后会成为外部静态源，不再关联示例书。</small>':''}<button type="button" class="text-button" data-import-preview="${index}" aria-expanded="false" aria-controls="import-preview-${index}">预览</button></div></div><div class="import-preview" id="import-preview-${index}" data-import-panel="${index}" hidden></div></div>`).join('')}</div>${pendingImport.some(item=>item.existingId)?'<label class="preserve-import"><input type="checkbox" id="preserve-import" checked>保留本地名称、分组及搜索 / 发现开关</label>':''}<p class="import-privacy quiet">只识别配置结构，尚未连接或验证。缺失的能力不会补成可用规则；同地址替换也不会继承示例书籍。</p></div>`;
      const footerHtml=`<div class="dialog-actions"><button type="button" class="button outline" data-dialog-nav="sources">返回书源列表</button><button type="button" class="button outline" data-action="import-back">重新选择</button><button type="button" class="button primary" data-action="apply-import" id="confirm-import">保存所选书源</button></div><p class="field-error" id="import-review-error" role="alert"></p>`;
      if(typeof openMainDialogFrame === 'function')return !!openMainDialogFrame('import-review','确认导入书源',bodyHtml,footerHtml,{sourceId:null});
      showDialog('确认导入书源',bodyHtml+footerHtml);
      return true;
    }
    function applyImport() {
      if(!pendingImport)return;const selected=$$('[data-import-index]:checked').map(input=>pendingImport[Number(input.dataset.importIndex)]),preserve=$('#preserve-import')?.checked!==false;
      if(!selected.length){$('#import-review-error').textContent='请勾选至少一个需要保存的书源。';return;}
      let added=0,updated=0;
      selected.forEach(({source,existingId})=>{const index=state.sources.findIndex(item=>item.id===existingId);if(index<0){state.sources.push(source);added++;return;}const existing=state.sources[index],next={...source,id:existing.id};if(preserve){next.name=existing.name;next.group=existing.group;next.searchEnabled=!!existing.searchEnabled&&source.searchCapable;next.discoverEnabled=!!existing.discoverEnabled&&source.discoverCapable;}state.sources[index]=next;updated++;});
      pendingImport=null;save();go('sources',{top:0});clearSourceImportError();
      // 离线样例（图库漫画）保存后直接给出「看分类」与「在此搜书」两个入口，不先绕回书源列表。
      const savedSample=selected.map(({source,existingId})=>state.sources.find(item=>item.id===existingId)||state.sources.find(item=>item.url===source.url)).find(item=>item&&item.offlineSample===true);
      if(savedSample){showDialog('书源已保存',`<div class="import-success">${icon('check')}<div><strong>${added?`新增 ${added} 个` :''}${added&&updated?'，':''}${updated?`替换 ${updated} 个`:''}书源</strong><p>「${escapeHTML(savedSample.name)}」已保存为离线样例，可直接看分类或在此搜书。</p></div></div><div class="dialog-actions"><button class="button outline" data-search-source="${escapeHTML(savedSample.id)}">在此搜书</button><button class="button primary" data-category-source="${escapeHTML(savedSample.id)}">看分类${icon('arrow','small')}</button></div>`);return;}
      showDialog('书源已保存',`<div class="import-success">${icon('check')}<div><strong>${added?`新增 ${added} 个` :''}${added&&updated?'，':''}${updated?`替换 ${updated} 个`:''}书源</strong><p>已保存静态识别结果。外部源尚未连接，不会在这份离线预览中产生书籍。</p></div></div><div class="dialog-actions"><button class="button outline" data-close>查看管理列表</button><button class="button primary" data-action="sample-import">试用本地书源</button></div>`);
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
    function renderSources() {
      syncSourceSamples();
      $('#manage-group').innerHTML=groupOptions(state.sources,manager.group);$('#manage-source-name').value=manager.name;
      const visible=state.sources.filter(source=>(manager.group==='all'||source.group===manager.group)&&source.name.toLocaleLowerCase().includes(manager.name.toLocaleLowerCase()));
      visible.sort((left,right)=>Number(!!right.pinned)-Number(!!left.pinned));
      $('#source-count').textContent=`${visible.length} / ${state.sources.length} 个书源`;
      $('#source-list').innerHTML=state.sources.length?visible.map(source=>`<article class="managed-source${source.enabled===false?' is-disabled':''}" data-source-id="${escapeHTML(source.id)}" data-source-enabled="${source.enabled!==false}" tabindex="0"><div class="source-row"><div class="source-monogram">${escapeHTML(source.name.slice(0,1)||'书')}</div><div class="source-info"><h3>${escapeHTML(source.name)}<span class="tag">${escapeHTML(source.group||'未分组')}</span>${source.local?'<span class="tag">示例</span>':''}</h3><p>${sourceTypeLabel(source)} · ${source.enabled!==false?'已启用':'已停用'}${source.local?'':' · 尚未连接'}</p><p class="source-address">${escapeHTML(source.url)}</p></div><button class="icon-button" data-source-menu="${escapeHTML(source.id)}" aria-haspopup="menu" aria-controls="source-menu" aria-expanded="false" aria-label="${escapeHTML(source.name)}的书源菜单" title="书源菜单">${icon('more')}</button></div><div class="managed-source-bottom"><div class="source-flags"><label><button class="switch" data-source-search="${escapeHTML(source.id)}" role="switch" aria-checked="${!!source.searchEnabled}" aria-label="${sourceCapabilityNote(source,'search')||escapeHTML(source.name)+'参与搜书'}" title="${sourceCapabilityNote(source,'search')||escapeHTML(source.name)+'参与搜书'}" ${sourceHasSearchCapability(source)?'':'disabled'}></button><span>参与搜书</span>${sourceCapabilityNote(source,'search')?`<small class="source-switch-note">${sourceCapabilityNote(source,'search')}</small>`:''}</label><label><button class="switch" data-source-discover="${escapeHTML(source.id)}" role="switch" aria-checked="${!!source.discoverEnabled}" aria-label="${sourceCapabilityNote(source,'discover')||escapeHTML(source.name)+'开启发现'}" title="${sourceCapabilityNote(source,'discover')||escapeHTML(source.name)+'开启发现'}" ${sourceHasDiscoverCapability(source)?'':'disabled'}></button><span>开启发现</span>${sourceCapabilityNote(source,'discover')?`<small class="source-switch-note">${sourceCapabilityNote(source,'discover')}</small>`:''}</label></div><div class="source-management-actions">${source.searchCapable?`<button class="text-button" data-search-source="${escapeHTML(source.id)}">去搜书${icon('search','small')}</button>`:''}${source.discoverCapable?`<button class="text-button" ${source.offlineSample||Number(source.bookSourceType)===2?`data-category-source="${escapeHTML(source.id)}">看分类`:`data-browse-source="${escapeHTML(source.id)}">去逛逛`}${icon('arrow','small')}</button>`:''}</div></div></article>`).join('')||`<div class="empty"><h3>没有匹配的书源</h3><p>换个分组，或清除名称筛选。</p><button class="button outline" data-action="clear-manager-filter">清除筛选</button></div>`:'';
      if(!state.sources.length){setRegionEmpty(sourceRegionContainer,'还没有书源，先导入一个吧。',0);}
      else{clearRegionStatus(sourceRegionContainer,0);clearRegionState(sourceRegionContainer,0);}
    }
    function openSourceMenu(id) {
      const source=sourceById(id);if(!source)return;
      const anchor=$$('[data-source-menu]').find(button=>button.getAttribute('data-source-menu')===id)||null;
      openSourceMenuLayer(id,anchor);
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
    // 看分类：打开发现页的书源目录，定位并展开该源的全部分类入口（图库漫画等图片源用）。
    function openSourceCategories(id) {
      const source=sourceById(id);if(!source||!source.discoverCapable)return;
      source.discoverEnabled=true;
      // 静态分类为空（动态发现源）：用夹具分类补齐 sections，避免目录为空；无可用分类时保持现有跳转行为。
      if(!source.sections?.length){const categories=sourceDiscoverCategories(source);if(categories.length){source.sections=categories;if(!source.exploreEntries?.length)source.exploreEntries=categories.flatMap(section=>section.entries);}}
      save();
      discovery.name='';discovery.group='all';discovery.source=id;discovery.entry=source.sections[0]?.entries[0]?.id??'';discovery.expanded.add(id);discovery.mode='catalog';discovery.page=1;
      if(currentView!=='discover')go('discover',{top:0});else{renderDiscovery();window.scrollTo({top:0,behavior:'instant'});}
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
        if (target.bookSourceType === undefined) target.bookSourceType = Number(sample.bookSourceType) || 0;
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
      if (action === 'rule-check') { closeSourceMenu(true); openRuleCheck(id); return; }
      if (action === 'rule-debug') { closeSourceMenu(true); openRuleDebug(id); return; }
      const source = sourceById(id);
      closeSourceMenu(false);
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

    // ==== 事件绑定（本文件内绑定；菜单项 stopPropagation，避免与 11-app.js 全局委托撞名）====
    (function bindSourceInteractions() {
      const list = $('#source-list');
      const menu = $('#source-menu');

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
        if (sourceMenuState.open) { event.preventDefault(); event.stopPropagation(); closeSourceMenu(true); }
      }, true);

      // 「看分类」入口（导入成功对话框与书源行）：打开发现页书源目录并定位该源。
      document.addEventListener('click', event => {
        const trigger = event.target.closest('[data-category-source]');
        if (!trigger) return;
        openSourceCategories(trigger.getAttribute('data-category-source'));
      });

    })();
