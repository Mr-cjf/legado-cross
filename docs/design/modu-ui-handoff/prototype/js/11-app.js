'use strict';

    document.addEventListener('click',event=>{
      const detailTarget=event.target.closest('[data-detail]');
      if(detailTarget){openDetails(detailTarget.dataset.detail,{sourceId:detailTarget.dataset.source,candidates:detailTarget.dataset.candidates?.split(',')});return;}
      const button=event.target.closest('button');if(!button)return;
      if(button.hasAttribute('data-close')){closeDialog(button.closest('dialog'));return;}
      if(button.dataset.nav){go(button.dataset.nav);return;}
      if(button.dataset.read){openReader(button.dataset.read);return;}
      if(button.dataset.addBook){addBook(button.dataset.addBook);return;}
      if(button.dataset.detailChapter!==undefined){openReader(button.dataset.chapterBook,button.dataset.detailChapterKey!==undefined?button.dataset.detailChapterKey:Number(button.dataset.detailChapter));return;}
      if(button.dataset.expand){const id=button.dataset.expand;if(discovery.expanded.has(id))discovery.expanded.delete(id);else discovery.expanded.add(id);renderDiscovery();return;}
      if(button.dataset.entry){chooseEntry(button.dataset.entrySource,button.dataset.entry);return;}
      if(button.dataset.discoverFacet){discovery.facet=button.dataset.discoverFacet;discovery.page=1;renderDiscovery();return;}
      if(button.dataset.discoverPage){discovery.page=Number(button.dataset.discoverPage);renderDiscovery();$('#discover-results').scrollIntoView({block:'start'});return;}
      if(button.dataset.searchPage){search.page=Number(button.dataset.searchPage);renderBookSearch();$('#book-search-results').scrollIntoView({block:'start'});return;}
      if(button.dataset.searchSource){navigateSource(button.dataset.searchSource,'search');return;}
      if(button.dataset.browseSource){navigateSource(button.dataset.browseSource,'discover');return;}
      if(button.dataset.query){if(currentView!=='search')go('search',{top:0});submitSearch(button.dataset.query);return;}
      if(button.dataset.sourceMenu){openSourceMenu(button.dataset.sourceMenu);return;}
      if(button.dataset.confirmSourceDelete){
        state.sources=state.sources.filter(source=>source.id!==button.dataset.confirmSourceDelete);
        if(!state.sources.some(source=>source.group===manager.group))manager.group='all';
        save();closeDialog($('#main-dialog'));renderSources();toast('书源已删除');return;
      }
      if(button.dataset.sourceSearch||button.dataset.sourceDiscover){
        const searchFlag=!!button.dataset.sourceSearch,source=sourceById(button.dataset.sourceSearch||button.dataset.sourceDiscover),key=searchFlag?'searchEnabled':'discoverEnabled';
        if(source){
          if(searchFlag?!sourceHasSearchCapability(source):!sourceHasDiscoverCapability(source)){toast(searchFlag?'未配置搜索':'未配置发现');return;}
          source[key]=!source[key];save();renderSources();toast(`${source.name}已${source[key]?'开启':'关闭'}${searchFlag?'参与搜书':'发现'}`);
        }
        return;
      }
      if(button.dataset.filter){state.filter=button.dataset.filter;save();renderBooks();return;}
      if(button.id==='shelf-filter-clear'){state.filter='all';save();renderBooks();return;}
      if(button.dataset.mark){const book=books.find(item=>item.id===Number(button.dataset.mark));if(book){const complete=bookState(book).progress===100;rememberBook(book,{progress:complete?36:100,chapter:complete?Math.floor(readingChapters(book)*.36):readingChapters(book)-1,scrollRatio:complete?0:1});renderBooks();renderDetails();toast(complete?'已标为在读':'已标为读完');}return;}
      if(button.dataset.sort){state.sort=button.dataset.sort;save();renderBooks();closeDialog($('#main-dialog'));return;}
      if(button.dataset.chapterKey!==undefined||button.dataset.chapterUrl!==undefined||button.dataset.chapter!==undefined){const key=button.dataset.chapterKey??button.dataset.chapterUrl??button.dataset.chapter,index=chapterIndex(currentBook,key,0);if($('#reader').dataset.mode==='image'){if(typeof setImageReaderChapter==='function')setImageReaderChapter(index);}else setChapter(index);closeDialog($('#contents-dialog'));return;}
      if(button.dataset.catalogue){catalogueTab=button.dataset.catalogue;renderContents();return;}
      if(button.dataset.paperChoice){state.settings.paper=button.dataset.paperChoice;applyReadingStyle();save();return;}
      if(button.dataset.font){state.settings.font=button.dataset.font;applyReadingStyle();save();return;}
      if(button.dataset.agentMode){state.agentMode=button.dataset.agentMode;save();showConnection();return;}
      if(button.dataset.prompt){const assistantLayout=$('#view-assistant .assistant-layout');if(assistantLayout&&assistantLayout.dataset.connectionReadonly==='true'){toast('Agent 接入已关闭或未连接，暂不能发送消息');return;}sendMessage(button.dataset.prompt);return;}
      const action=button.dataset.action;
      if(action==='search')openSearch();
      else if(action==='shelf-search')openShelfSearch();
      else if(action==='clear-discover-filter'){discovery.name='';discovery.group='all';renderDiscovery();}
      else if(action==='clear-manager-filter'){manager.name='';manager.group='all';renderSources();}
      else if(action==='clear-result-filter'){discovery.facet='all';discovery.option='all';discovery.page=1;renderDiscovery();}
      else if(action==='detail-source-picker'){const select=$('#detail-source');select.focus();try{select.showPicker?.();}catch(_){}}
      else if(action==='detail-group'){const form=$('#detail-group-form');form.hidden=!form.hidden;button.setAttribute('aria-expanded',String(!form.hidden));if(!form.hidden)$('#detail-group-name').focus();}
      else if(action==='discover-catalog'){discovery.mode='catalog';renderDiscovery();window.scrollTo({top:discovery.catalogScroll,behavior:'instant'});}
      else if(action==='reset-search-scope'){search.scope='all';search.page=1;renderBookSearch();}
      else if(action==='sample-import')importSample();
      else if(action==='confirm-sample')confirmSample();
      else if(action==='import-back')openImport();
      else if(action==='apply-import')applyImport();
      else if(action==='add-current-book')addBook(currentBook.id,bookState(currentBook).sourceId);
      else if(action==='discard-trial')finishExitReader();
      else if(action==='add-trial-exit'){addBook(currentBook.id,bookState(currentBook).sourceId);finishExitReader();}
      else if(action==='resume-trial'){exitPending=false;closeDialog($('#main-dialog'));}
      else if(action==='import')openImport();
      else if(action==='theme')toggleTheme(button);
      else if(action==='sort')showSort();
      else if(action==='style')openStyle();
      else if(action==='connect')showConnection();
      else if(action==='update')showUpdate();
      else if(action==='runtime-update')showUpdate(true);
      else if(action==='demo'){go('shelf');state.filter='all';renderBooks();toast('七本原创演示书，已在你的书架上');}
      else if(action==='about')showDialog('关于墨读',`<div class="brand-mark" aria-hidden="true" style="margin:12px 0 22px"><span>墨</span></div><p class="detail-intro">把时间，留给好书。</p><p class="dialog-intro" style="margin-top:15px">墨读，一个独立、非官方的跨平台阅读客户端。以书为中心，让阅读在手机、平板与桌面之间自然延续。</p><p class="quiet" style="font-size:11px;line-height:1.9">此页面为可离线使用的产品界面预览。书籍、故事与插画均为本次演示创作；阅读偏好仅保存在当前浏览器中。</p><div class="dialog-actions"><button class="button primary" data-close>愿你读得自在</button></div>`);
      if(button.id==='choose-source-file'){$('#source-file').value='';$('#source-file').click();}
      if(button.id==='confirm-import'&&!button.dataset.action)importSources();
    });
    $$('#search-dialog,#main-dialog,#contents-dialog,#style-dialog').forEach(dialog=>{
      dialog.addEventListener('close',()=>{if(dialog.id==='main-dialog')exitPending=false;syncLocks();});
      dialog.addEventListener('click',event=>{if(event.target!==dialog)return;const rect=dialog.getBoundingClientRect();if(event.clientX<rect.left||event.clientX>rect.right||event.clientY<rect.top||event.clientY>rect.bottom)closeDialog(dialog);});
    });
    $('#search-input').addEventListener('input',event=>renderSearch(event.target.value));
    $('#discover-source-name').addEventListener('input',event=>{const input=event.target,position=input.selectionStart;discovery.name=input.value;renderDiscovery();input.focus({preventScroll:true});try{input.setSelectionRange(position,position);}catch(_){}});
    $('#discover-group').addEventListener('change',event=>{discovery.group=event.target.value;renderDiscovery();});
    $('#manage-source-name').addEventListener('input',event=>{manager.name=event.target.value;renderSources();event.target.focus({preventScroll:true});});
    $('#manage-group').addEventListener('change',event=>{manager.group=event.target.value;renderSources();});
    $('#book-search-form').addEventListener('submit',event=>{event.preventDefault();submitSearch();});
    $('#main-dialog').addEventListener('submit',event=>{
      if(event.target.id!=='detail-group-form'||!detailContext)return;
      event.preventDefault();
      const book=books.find(item=>item.id===detailContext.id);
      const group=cleanLabel($('#detail-group-name').value,40)||'未分组';
      detailContext.group=group;
      if(inShelf(book))rememberBook(book,{group});
      renderDetails();
    });
    $('#search-scope').addEventListener('change',event=>{search.scope=event.target.value;search.page=1;if($('#book-search-input').value!==search.query)search.query=$('#book-search-input').value;renderBookSearch();});
    document.addEventListener('change',event=>{if(event.target.id==='discover-option'){discovery.option=event.target.value;discovery.page=1;renderDiscovery();}if(event.target.id==='detail-source')changeBookSource(event.target.value);});
    $('#source-file').addEventListener('change',async event=>{
      const file=event.target.files[0];if(!file)return;
      if(file.size>2*1024*1024){$('#import-error').textContent='请选择小于 2 MB 的书源文件。';return;}
      const pickButton=$('#choose-source-file'),idleHTML=pickButton?pickButton.innerHTML:'';
      if(pickButton){pickButton.setAttribute('aria-busy','true');pickButton.disabled=true;pickButton.textContent='正在读取文件…';}
      $('#import-error').textContent='正在读取文件…';
      try{$('#source-content').value=await file.text();$('#import-error').textContent='文件已读取，确认后导入。';}
      catch(_){$('#import-error').textContent='没有读到文件内容，请重新选择。';}
      finally{if(pickButton){pickButton.removeAttribute('aria-busy');pickButton.disabled=false;pickButton.innerHTML=idleHTML;}}
    });
    $('#continue-reading').addEventListener('click',()=>openReader(state.lastBook));
    $('#layout-toggle').addEventListener('click',()=>{state.layout=state.layout==='grid'?'list':'grid';save();renderBooks();});
    $('#exit-reader').addEventListener('click',()=>exitReader());
    $('#open-contents').addEventListener('click',openContents);
    $('#bookmark-button').addEventListener('click',toggleBookmark);
    $('#reader-details').addEventListener('click',()=>openDetails(currentBook.id));
    $('#reader-night').addEventListener('click',()=>{state.settings.paper=state.settings.paper==='night'?'white':'night';applyReadingStyle();save();});
    $('#previous-chapter').addEventListener('click',()=>setChapter(currentChapter-1));
    $('#next-chapter').addEventListener('click',()=>setChapter(currentChapter+1));
    $('#chapter-progress').addEventListener('input',event=>{$('#chapter-progress-label').textContent=`第 ${event.target.value} / ${readingChapters(currentBook)} 章`;});
    $('#chapter-progress').addEventListener('change',event=>setChapter(Number(event.target.value)-1));
    $('#reading-article').addEventListener('click',event=>{if(event.target.closest('button,a,input')||window.getSelection()?.toString())return;const bounds=$('#reader').getBoundingClientRect();if(event.clientX>bounds.width*.23&&event.clientX<bounds.width*.77)$('#reader').classList.toggle('controls-hidden');});
    $('#reading-scroll').addEventListener('scroll',()=>{if(suppressProgress)return;readerMoved=true;clearTimeout(progressTimer);progressTimer=setTimeout(storeReaderPosition,350);},{passive:true});
    window.addEventListener('pagehide',storeReaderPosition);
    $('#font-smaller').addEventListener('click',()=>{state.settings.size=Math.max(16,state.settings.size-1);applyReadingStyle();save();});
    $('#font-larger').addEventListener('click',()=>{state.settings.size=Math.min(30,state.settings.size+1);applyReadingStyle();save();});
    $('#line-height').addEventListener('input',event=>{state.settings.line=Number(event.target.value);applyReadingStyle();save();});
    $('#chat-form').addEventListener('submit',event=>{event.preventDefault();sendMessage();});
    function focusAssistantPane(pane){
      const body=$('#assistant-body');
      if(!body||body.dataset.assistantPane!==pane)return;
      if(typeof assistantIsMobileLayout!=='function'||!assistantIsMobileLayout())return;
      if(pane==='chat'){const input=$('#chat-input');if(input)input.focus({preventScroll:true});return;}
      const active=body.querySelector('[data-assistant-session].active [data-assistant-open]');
      const target=active||$('#assistant-new')||body.querySelector('#assistant-sessions button:not([disabled])');
      if(target)target.focus({preventScroll:true});
    }
    document.addEventListener('click',event=>{
      const target=event.target instanceof Element?event.target:null;
      if(!target)return;
      const body=$('#assistant-body');
      if(!body)return;
      if(target.closest('[data-assistant-back]')){body.dataset.assistantPane='list';focusAssistantPane('list');return;}
      if(target.closest('[data-assistant-open],[data-assistant-new],[data-assistant-quick]')){body.dataset.assistantPane='chat';focusAssistantPane('chat');return;}
      if(target.closest('[data-nav="assistant"]')){body.dataset.assistantPane='list';focusAssistantPane('list');return;}
      if(target.closest('[data-assistant-workspace]'))body.dataset.assistantPane='list';
    });
    document.addEventListener('keydown',event=>{
      const typing=event.target.matches('input,textarea,select,[contenteditable="true"]');
      if(event.key==='Escape'&&$$('dialog[open]').length){event.preventDefault();closeDialog($$('dialog[open]').at(-1));return;}
      if((event.ctrlKey||event.metaKey)&&event.key.toLowerCase()==='k'&&$('#reader').hidden){event.preventDefault();if(!$$('dialog[open]').length)openSearch();return;}
      if(event.key==='Escape'&&!$$('dialog[open]').length&&!$('#reader').hidden){event.preventDefault();if($('#reader').dataset.mode==='image')exitReader();else $('#reader').classList.toggle('controls-hidden');return;}
      if(typing||$$('dialog[open]').length)return;
      if(event.key==='/'&&$('#reader').hidden){event.preventDefault();openSearch();}
      if(!$('#reader').hidden&&$('#reader').dataset.mode!=='image'){if((event.ctrlKey||event.metaKey)&&event.key.toLowerCase()==='b'){event.preventDefault();toggleBookmark();}if(event.key==='ArrowRight'){event.preventDefault();setChapter(currentChapter+1);}if(event.key==='ArrowLeft'){event.preventDefault();setChapter(currentChapter-1);}}
    });
    function routeHash(){const hash=location.hash.slice(1);if(hash==='reader'){if($('#reader').hidden)openReader(state.lastBook);return;}if(!$('#reader').hidden){exitReader();return;}if(['shelf','discover','search','sources','assistant','profile'].includes(hash))go(hash,{noHash:true});}
    window.addEventListener('popstate',routeHash);window.addEventListener('hashchange',routeHash);
    // 启动迁移：旧记录中能力标记为 false 但规则实际具备能力时，仅把能力标记补为 true；
    // 不据此擅自打开 searchEnabled / discoverEnabled；内置模板源（local 且非离线样例）不参与。
    function migrateSourceCapabilities() {
      if (!Array.isArray(state.sources)) return;
      let changed = false;
      state.sources.forEach(source => {
        if (!source || (source.local === true && source.offlineSample !== true)) return;
        if (source.discoverCapable === false && sourceHasDiscoverCapability(source)) { source.discoverCapable = true; changed = true; }
        if (source.searchCapable === false && sourceHasSearchCapability(source)) { source.searchCapable = true; changed = true; }
      });
      if (changed) save();
    }
    if(state.sources.length)migrateSourceCapabilities();
    applyTheme();applyReadingStyle();renderBooks();renderSources();
    const initialView=location.hash.slice(1);go(['shelf','discover','search','sources','assistant','profile'].includes(initialView)?initialView:'shelf',{noHash:true,top:0});
    if(initialView==='reader')openReader(state.lastBook);else if(!initialView)history.replaceState(null,'','#shelf');
