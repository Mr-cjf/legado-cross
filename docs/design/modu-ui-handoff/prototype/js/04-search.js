'use strict';

    // 图库漫画单源搜索回放：展开 searchUrl 的 {{key}}（已编码），按 ruleSearch.checkKeyWord 核对；不匹配返回 0 条。
    function searchReplayFor(source,rawQuery) {
      if(!source||source.offlineSample!==true||String(source.sampleMarker||'')!==TUKU_OFFLINE_MARKER||!String(source.replayPathPrefix||'').trim())return null;
      const keyword=String(source?.checkKeyWord||source?.ruleSearch?.checkKeyWord||'').trim(),template=String(source?.searchUrl||'').trim();
      if(!keyword||!template)return null;
      const expanded=template.replace(/\{\{key\}\}/g,encodeURIComponent(rawQuery));
      let key=rawQuery;
      try { const first=new URL(expanded,'https://offline.invalid/').searchParams.values().next(); if(!first.done)key=first.value; } catch (_) {}
      const matched=String(key).toLocaleLowerCase().includes(keyword.toLocaleLowerCase());
      const cases=typeof tukuComicSearchCases!=='undefined'?tukuComicSearchCases:[];
      const hit=cases.find(item=>item.match==='checkKeyWord-hit');
      return {expanded,results:matched&&hit?hit.results||[]:[]};
    }
    function openSearch(scope) {if(scope)search.scope=scope;go('search',{top:0});requestAnimationFrame(()=>$('#book-search-input').focus({preventScroll:true}));}
    function openShelfSearch() {$('#search-input').value='';renderSearch('');openDialog('#search-dialog');requestAnimationFrame(()=>$('#search-input').focus());}
    function renderSearch(query) {
      const value=query.trim().toLocaleLowerCase(),results=shelfBooks().filter(book=>(book.title+book.author+book.genre).toLocaleLowerCase().includes(value));
      $('#search-count').textContent=`${results.length} 本书`;$('#search-empty').hidden=results.length>0;
      $('#search-results').innerHTML=results.map(book=>`<button class="search-result" data-detail="${book.id}"><span class="mini-cover">${coverHTML(book)}</span><div><h3>${book.title}</h3><p>${book.author} · ${book.genre}</p></div><span class="quiet">${icon('right','small')}</span></button>`).join('');
    }
    let searchScopeFallbackFrom='';
    function searchScopeOptions() {
      const enabled=searchSources(),groups=[...new Set(enabled.map(source=>source.group).filter(Boolean))];
      const options=[{id:'all',label:'全部参与搜书的源'},...groups.map(group=>({id:`group:${group}`,label:`分组 · ${group}`})),...enabled.map(source=>({id:`source:${source.id}`,label:source.name}))];
      if(!options.some(option=>option.id===search.scope)){searchScopeFallbackFrom=search.scope;search.scope='all';search.page=1;}else if(search.scope!=='all')searchScopeFallbackFrom='';
      $('#search-scope').innerHTML=options.map(option=>{
        const selected=search.scope===option.id;
        const label=selected&&option.id.startsWith('source:')?'单个书源':option.label;
        return `<option value="${escapeHTML(option.id)}" ${selected?'selected':''}>${escapeHTML(label)}</option>`;
      }).join('');
      return enabled.filter(source=>search.scope==='all'||search.scope===`source:${source.id}`||search.scope===`group:${source.group}`);
    }
    function renderBookSearch() {
      const container=$('.book-search-main');
      try {
        const participating=searchScopeOptions(),local=participating.filter(source=>source.local),external=participating.filter(source=>!source.local);
        $('#book-search-input').value=search.query;
        // 「搜索发现」示例词胶囊只在起始页保留（search-suggest/README.md:30、视觉规范 §17.7「范围与胶囊」）；提交后收起。
        const searchStart=!search.submitted||!search.query.trim();
        $('#search-suggestions').innerHTML=searchStart?['潮汐档案','许青川','松下问剑','失重花园'].map(query=>`<button data-query="${query}">${query}</button>`).join(''):'';
        $('#search-scope-note').innerHTML=`${icon('source','small')}<span>${participating.length} 个源参与搜书${external.length?` · ${external.length} 个外部源仅静态记录`:''}${searchScopeFallbackFrom?' · 所选书源已停用，已切换到全部参与搜书的源。':''}</span><button class="text-button" data-nav="sources">调整范围</button>`;
        if(searchStart) {$('#book-search-summary').textContent='';$('#book-search-results').innerHTML=`<div class="search-ready"><span class="eyebrow">一本书的来处</span><h2>把惦记的书，找回来。</h2><p>输入书名或作者，在所选书源中查找。<br>也可以先从《潮汐档案》开始。</p><button class="button outline" data-query="潮汐档案">找找《潮汐档案》${icon('arrow','small')}</button></div>`;$('#book-search-pagination').innerHTML='';clearRegionState(container);clearRegionStatus(container);return;}
        const rawQuery=search.query.trim(),query=rawQuery.toLocaleLowerCase(),rawResults=[];
        local.forEach(source=>(source.inventory||[]).forEach(id=>{const book=books.find(item=>item.id===id);if(!book||!(book.title+book.author).toLocaleLowerCase().includes(query))return;rawResults.push({book,sourceId:source.id});}));
        // 图库漫画单源回放：searchUrl 展开已编码的 {{key}}，按 ruleSearch.checkKeyWord 核对后取本地结果。
        let replayUrl='';
        participating.forEach(source=>{const replay=searchReplayFor(source,rawQuery);if(!replay)return;if(!replayUrl)replayUrl=replay.expanded;replay.results.forEach(book=>rawResults.push({book,sourceId:source.id}));});
        const results=mergeSearchResults(rawResults);search.page=Math.max(1,Math.min(search.page,Math.ceil(results.length/3)||1));
        $('#book-search-summary').innerHTML=`<span>“${escapeHTML(search.query)}” · 找到 ${results.length} 本作品</span><span>同名、同作者已合并</span>`;
        $('#book-search-summary').dataset.searchQueryUrl=replayUrl;
        if(!results.length) {
          $('#book-search-results').innerHTML='';$('#book-search-pagination').innerHTML='';
          const appendEmptyAction=html=>{const block=findRegionStatus(container)?.nextElementSibling;if(block)block.insertAdjacentHTML('beforeend',html);};
          if(!participating.length) {
            setRegionEmpty(container,'还没有参与搜书的源');
            appendEmptyAction(`<p>去管理页开启“参与搜书”，或导入本地示例源。</p><button type="button" class="button outline" data-action="sample-import">导入示例书源</button>`);
          } else {
            setRegionEmpty(container,'没有找到匹配的书');
            appendEmptyAction(`<p>暂时没找到这本书，试试作者名、缩短书名，或换一个范围。${external.length?'<br>外部真实源尚未连接，不会生成模拟搜索结果。':''}</p><button type="button" class="button outline" data-action="reset-search-scope">搜索全部参与源</button>`);
          }
          return;
        }
        clearRegionState(container);clearRegionStatus(container);
        const pageResults=results.slice((search.page-1)*3,search.page*3);
        $('#book-search-results').innerHTML=pageResults.map(result=>resultRow(result.book,{sourceId:result.sources[0],candidates:result.sources})).join('');
        $$('#book-search-results .result-book-bottom').forEach((bottom,index)=>{const result=pageResults[index];if(!result)return;const label=bottom.firstElementChild;if(label)label.remove();const count=document.createElement('span');count.className='search-source-count';count.textContent=`${result.sources.length} 个来源`;bottom.appendChild(count);});
        $('#book-search-pagination').innerHTML=pagination(search.page,results.length,'search');
      } catch(error) {
        $('#book-search-results').innerHTML='';$('#book-search-pagination').innerHTML='';
        setRegionError(container,{onRetry:()=>renderBookSearch()});
      }
    }
    function submitSearch(query) {search.query=String(query??$('#book-search-input').value).trim().slice(0,100);search.submitted=true;search.page=1;setRegionLoading($('.book-search-main'));renderBookSearch();if(typeof searchSuggest!=='undefined'&&searchSuggest)searchSuggest.afterSubmit(search.query);}
    $('#search-scope')?.addEventListener('change',()=>{searchScopeFallbackFrom='';});
    // 搜书框下联想（search-suggest）：输入停顿 200 ms 后从本地书库书名 / 作者与最近提交词取最多 8 条。
    // 浮层与样式在脚本内自建，不改 discovery.html 与 CSS；历史用独立 localStorage 键，不写 state。
    const searchSuggest=(function(){
      const HISTORY_KEY='modu-search-history-v1',MAX_ITEMS=8,DEBOUNCE_MS=200;
      const KIND_LABEL={book:'书名',author:'作者',history:'最近搜索'};
      const HISTORY_ICON='<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="M3 4v6h6M3 10a9 9 0 1 1 1 7m8-10v5l3 2"/></svg>';
      const SEARCH_ICON='<svg class="icon search-suggest-status-icon" aria-hidden="true" viewBox="0 0 24 24"><circle cx="10" cy="10" r="6.8"/><path d="m15 15 6 6"/></svg>';
      const ENTER_ICON='<svg class="icon search-suggest-enter" aria-hidden="true" viewBox="0 0 24 24"><path d="M20 5v9H4m5-5-5 5 5 5"/></svg>';
      const STYLE=[
        '.search-suggest{position:fixed;z-index:10;background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:5px;box-shadow:0 12px 32px #233a291a,0 2px 6px #233a2908;max-height:min(var(--ss-cap,272px),var(--ss-room,100dvh));overflow-y:auto;overscroll-behavior:contain;scrollbar-width:thin;scrollbar-color:var(--muted) transparent;--ss-match:#804b23;animation:ss-show .15s ease-out}',
        '[data-theme="dark"] .search-suggest{box-shadow:0 12px 32px #0005,0 2px 6px #0002;--ss-match:#ffca92}',
        '@keyframes ss-show{from{opacity:0;transform:translateY(-3px)}}',
        '.search-suggest-list{display:flex;flex-direction:column}',
        '.search-suggest-option{display:flex;align-items:center;gap:12px;width:100%;min-height:52px;padding:0 12px;border-radius:7px;color:var(--ink);font-size:15px;text-align:left;cursor:pointer}',
        '.search-suggest-option .icon{width:18px;height:18px;color:var(--green);flex:none}',
        '.search-suggest-label{min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}',
        '.search-suggest-kind{margin-left:auto;font-size:12px;color:var(--muted);flex:none}',
        '.search-suggest-option .search-suggest-enter{width:16px;height:16px;visibility:hidden}',
        '.search-suggest-option[aria-selected="true"]{background:var(--green-soft);box-shadow:inset 3px 0 var(--green)}',
        '.search-suggest-option[aria-selected="true"] .search-suggest-enter{visibility:visible}',
        '.search-suggest mark{color:var(--ss-match);background:var(--accent-soft);border-radius:3px;font-weight:600;padding:0 1px}',
        '.search-suggest-status{display:flex;align-items:center;gap:10px;min-height:58px;padding:8px 12px;font-size:13px;color:var(--muted)}',
        '.search-suggest-status-icon{width:17px;height:17px}',
        '.search-suggest-spinner{width:17px;height:17px;border-radius:50%;border:2px solid var(--line);border-top-color:var(--green);animation:ss-spin .85s linear infinite;flex:none}',
        '@keyframes ss-spin{to{transform:rotate(360deg)}}',
        '@media (prefers-reduced-motion:reduce){.search-suggest{animation:none!important}.search-suggest-spinner{animation:none!important}}'
      ].join('');
      const input=$('#book-search-input'),form=$('#book-search-form'),shell=$('.source-book-search');
      if(!input||!form)return {close(){},afterSubmit(){}};
      let panel=null,list=null,status=null,live=null,items=[],optionButtons=[],active=-1,timer=0,composing=false;
      // 设计稿口径（search-suggest/README.md:27–31、visual-spec §16.3/§17.3）：外壳底边 6px 起、键盘上方另留 12px、浮层离视口 8px；
      // 一行 64px = 行高 52px + 内边距 5px×2 + 描边 1px×2，不足一行时才算放不下。
      const GAP=6,EDGE=8,KEYBOARD_GAP=12,ROW_ROOM=64,SNAP_MARGIN=12;
      let roomScrolled=false,fitFrame=0;

      function currentQuery(){return input.value.trim();}

      function readHistory(){
        try{
          const raw=JSON.parse(localStorage.getItem(HISTORY_KEY)||'[]');
          if(!Array.isArray(raw))return [];
          const list=[];
          raw.forEach(value=>{const text=String(value==null?'':value).trim();if(text&&!list.includes(text))list.push(text);});
          return list.slice(0,MAX_ITEMS);
        }catch(_){return [];}
      }
      function rememberHistory(term){
        const value=String(term||'').trim();if(!value)return;
        const list=readHistory().filter(item=>item!==value);list.unshift(value);
        try{localStorage.setItem(HISTORY_KEY,JSON.stringify(list.slice(0,MAX_ITEMS)));}catch(_){}
      }

      function ensureUI(){
        if(panel)return;
        const style=document.createElement('style');style.id='search-suggest-style';style.textContent=STYLE;document.head.appendChild(style);
        panel=document.createElement('div');panel.id='book-search-suggest-panel';panel.className='search-suggest';panel.hidden=true;
        list=document.createElement('div');list.id='book-search-suggest-list';list.className='search-suggest-list';list.setAttribute('role','listbox');list.setAttribute('aria-label','搜索建议');
        status=document.createElement('div');status.id='book-search-suggest-status';status.className='search-suggest-status';status.hidden=true;
        panel.append(list,status);document.body.appendChild(panel);
        live=document.createElement('div');live.id='book-search-suggest-live';live.className='sr-only';live.setAttribute('role','status');live.setAttribute('aria-live','polite');live.setAttribute('aria-atomic','true');document.body.appendChild(live);
        input.setAttribute('role','combobox');input.setAttribute('aria-autocomplete','list');input.setAttribute('aria-haspopup','listbox');input.setAttribute('aria-expanded','false');input.setAttribute('aria-controls',list.id);input.setAttribute('aria-label','搜索书名或作者');
      }

      function collect(query,q){
        const result=[],seen=new Set();
        const add=(label,kind)=>{
          if(result.length>=MAX_ITEMS)return;
          const value=String(label==null?'':label).trim();
          if(!value||seen.has(value))return;
          if(q&&!value.toLocaleLowerCase().includes(q))return;
          seen.add(value);result.push({label:value,kind});
        };
        const library=typeof books!=='undefined'?books:[];
        if(q){
          library.filter(book=>String(book.title||'').toLocaleLowerCase().startsWith(q)).slice(0,2).forEach(book=>add(book.title,'book'));
          library.forEach(book=>{if(book.author)add(book.author,'author');});
        }
        readHistory().forEach(term=>add(term,'history'));
        if(q)library.forEach(book=>add(book.title,'book'));
        return result;
      }

      function optionRow(item,index,query,q){
        const row=document.createElement('button');
        row.type='button';row.id='book-search-suggest-option-'+index;row.className='search-suggest-option';
        row.setAttribute('role','option');row.setAttribute('aria-selected','false');row.setAttribute('data-query',item.label);
        row.innerHTML=(item.kind==='history'?HISTORY_ICON:icon(item.kind==='author'?'user':'source'))+'<span class="search-suggest-label"></span><small class="search-suggest-kind"></small>'+ENTER_ICON;
        const label=row.querySelector('.search-suggest-label'),start=q?item.label.toLocaleLowerCase().indexOf(q):-1;
        if(start>=0){
          if(start>0)label.append(document.createTextNode(item.label.slice(0,start)));
          const mark=document.createElement('mark');mark.textContent=item.label.slice(start,start+query.length);label.append(mark);
          const rest=item.label.slice(start+query.length);if(rest)label.append(document.createTextNode(rest));
        }else label.textContent=item.label;
        row.querySelector('.search-suggest-kind').textContent=KIND_LABEL[item.kind]||'';
        return row;
      }

      function activate(index){
        active=index;
        for(const [i,button] of optionButtons.entries())button.setAttribute('aria-selected',i===index?'true':'false');
        const row=optionButtons[index];
        if(!row||!panel){input.removeAttribute('aria-activedescendant');return;}
        input.setAttribute('aria-activedescendant',row.id);
        const panelRect=panel.getBoundingClientRect(),rowRect=row.getBoundingClientRect();
        if(rowRect.top<panelRect.top)panel.scrollTop-=(panelRect.top-rowRect.top);
        else if(rowRect.bottom>panelRect.bottom)panel.scrollTop+=(rowRect.bottom-panelRect.bottom);
      }

      // 可视区：键盘弹出后按 visualViewport 的可见底边计算，避免被遮挡或溢出视口（README:31）。
      function visibleBox(){
        const view=window.visualViewport,layoutWidth=document.documentElement.clientWidth||window.innerWidth||0,layoutHeight=document.documentElement.clientHeight||window.innerHeight||0;
        const top=view?Math.max(0,view.offsetTop):0,left=view?Math.max(0,view.offsetLeft):0;
        const bottom=view?Math.min(view.height+view.offsetTop,layoutHeight||window.innerHeight):window.innerHeight;
        const width=view&&view.width?Math.min(view.width,layoutWidth||view.width):layoutWidth;
        return {left,top,right:left+width,bottom,width};
      }
      // 不足一行时先滚动输入框到可视区顶部；原型 html 设了 scroll-behavior:smooth，兜底滚动必须即时生效。
      function scrollInputToTop(anchor,box){
        const rect=anchor.getBoundingClientRect(),delta=rect.top-box.top-SNAP_MARGIN;
        if(Math.abs(delta)<1)return false;
        const root=document.documentElement,previous=root.style.scrollBehavior,before=window.scrollY;
        root.style.scrollBehavior='auto';
        try{window.scrollTo({top:Math.max(0,before+delta),left:window.scrollX});}finally{root.style.scrollBehavior=previous;}
        return window.scrollY!==before;
      }
      function isNarrow(){return window.matchMedia?window.matchMedia('(max-width: 599px)').matches:window.innerWidth<600;}
      // 叠层互斥（visual-spec §17.7）：窄屏侧栏遮罩展开时收起联想并保留输入框原词，面板不在遮罩下可点。
      function sidebarOverlayOpen(){return document.documentElement.dataset.sidebar==='expanded'&&isNarrow();}
      function fit(){
        if(!panel||panel.hidden)return;
        if(sidebarOverlayOpen()){close();return;}
        const anchor=shell||input,box=visibleBox();
        let rect=anchor.getBoundingClientRect(),below=box.bottom-rect.bottom-GAP-KEYBOARD_GAP;
        // 下方不足一行：先滚输入框到可视区顶部再算一次；本次打开只尝试一次，避免滚动事件反复触发。
        if(below<ROW_ROOM&&!roomScrolled){
          roomScrolled=true;
          if(scrollInputToTop(anchor,box)){rect=anchor.getBoundingClientRect();below=box.bottom-rect.bottom-GAP-KEYBOARD_GAP;}
        }
        const above=rect.top-box.top-GAP-KEYBOARD_GAP,placeAbove=below<ROW_ROOM&&above>=ROW_ROOM;
        if(below<ROW_ROOM&&!placeAbove){close();return;} // 上下都不足一行：收起面板，保留键盘搜索动作（README:31）。
        const room=placeAbove?above:below;
        // 与输入外壳左右齐边，并夹在可视区内，任何宽度都不溢出视口（README:27、§17.2 手机 ≤599）。
        const width=Math.min(rect.width,Math.max(1,box.right-box.left-EDGE*2)),left=Math.max(box.left+EDGE,Math.min(rect.left,box.right-EDGE-width));
        panel.style.left=left+'px';panel.style.width=width+'px';
        panel.style.setProperty('--ss-room',Math.max(0,Math.floor(room))+'px');
        panel.style.setProperty('--ss-cap',isNarrow()?'220px':'272px');
        panel.style.top=(rect.bottom+GAP)+'px';
        if(placeAbove){const height=panel.getBoundingClientRect().height;panel.style.top=Math.max(box.top+EDGE,rect.top-GAP-height)+'px';}
      }
      function scheduleFit(){if(fitFrame)return;fitFrame=requestAnimationFrame(()=>{fitFrame=0;fit();});}

      function render(loading){
        clearTimeout(timer);timer=0;
        ensureUI();
        if(sidebarOverlayOpen()){close();return;}
        const query=currentQuery(),q=query.toLocaleLowerCase();
        items=loading?[]:collect(query,q);
        if(!loading&&!query&&!items.length){close();return;}
        list.replaceChildren();optionButtons=[];
        items.forEach((item,index)=>{const row=optionRow(item,index,query,q);optionButtons.push(row);list.appendChild(row);});
        activate(-1);
        const hasItems=items.length>0,message=loading?'正在查找建议…':'没有匹配的建议，仍可直接搜书';
        status.hidden=hasItems;
        if(hasItems)status.replaceChildren();
        else{status.innerHTML=(loading?'<span class="search-suggest-spinner" aria-hidden="true"></span>':SEARCH_ICON)+'<span></span>';status.lastElementChild.textContent=message;}
        list.setAttribute('aria-busy',loading?'true':'false');
        panel.hidden=false;panel.scrollTop=0;roomScrolled=false;
        input.setAttribute('aria-expanded','true');
        fit();
        live.textContent=hasItems?`${query?'搜索建议':'最近搜索'}共 ${items.length} 条，可用上下键选择`:message;
      }

      function close(){
        clearTimeout(timer);timer=0;
        if(fitFrame){cancelAnimationFrame(fitFrame);fitFrame=0;}
        roomScrolled=false;
        active=-1;
        for(const button of optionButtons)button.setAttribute('aria-selected','false');
        optionButtons=[];
        if(list){list.replaceChildren();list.setAttribute('aria-busy','false');}
        if(status){status.hidden=true;status.replaceChildren();}
        if(panel)panel.hidden=true;
        if(live)live.textContent='';
        input.setAttribute('aria-expanded','false');input.removeAttribute('aria-activedescendant');
      }

      function handleChange(){
        if(composing)return;
        clearTimeout(timer);timer=0;
        if(!currentQuery()){render(false);return;}
        render(true);
        timer=setTimeout(()=>{timer=0;render(false);},DEBOUNCE_MS);
      }

      function handleKeydown(event){
        if(composing||event.isComposing||event.keyCode===229)return;
        if(event.ctrlKey||event.metaKey||event.altKey)return;
        if(event.key==='Tab'){close();return;}
        // 面板未展开时把 Esc 让给外层：侧栏遮罩收起并归还焦点（02-nav.js:217）与对话框、阅读器的 Esc 处理。
        if(event.key==='Escape'){if(panel&&!panel.hidden){event.preventDefault();event.stopPropagation();close();}return;}
        if(event.key==='Enter'){
          const chosen=active>=0?items[active]:null;
          if(chosen){
            event.preventDefault();input.value=chosen.label;close();
            if(typeof form.requestSubmit==='function')form.requestSubmit();else submitSearch(chosen.label);
          }else close();
          return;
        }
        if(event.key==='ArrowDown'||event.key==='ArrowUp'){
          event.preventDefault();
          if(!panel||panel.hidden||!items.length)render(false);
          if(!items.length)return;
          const step=event.key==='ArrowDown'?1:-1;
          if(active<0)activate(step===1?0:items.length-1);
          else activate(Math.max(0,Math.min(items.length-1,active+step)));
        }
      }

      function afterSubmit(term){
        const value=String(term||'').trim();
        if(value)rememberHistory(value);
        const focused=document.activeElement;
        const fromForm=!!(focused&&focused.closest&&focused.closest('#book-search-form'));
        close();
        if(!fromForm)return;
        const summary=$('#book-search-summary');
        if(summary&&summary.textContent.trim()){if(!summary.hasAttribute('tabindex'))summary.setAttribute('tabindex','-1');summary.focus({preventScroll:true});}
      }

      ensureUI();
      input.addEventListener('compositionstart',()=>{composing=true;close();});
      input.addEventListener('compositionend',()=>{composing=false;handleChange();});
      input.addEventListener('input',event=>{if(event.isComposing||composing)return;handleChange();});
      input.addEventListener('focus',()=>{if(composing)return;if(panel&&!panel.hidden)return;render(false);});
      input.addEventListener('click',()=>{if(composing)return;if(panel&&!panel.hidden)return;render(false);});
      input.addEventListener('blur',event=>{const next=event.relatedTarget;if(next&&panel&&panel.contains(next))return;close();});
      input.addEventListener('keydown',handleKeydown);
      list.addEventListener('pointermove',event=>{
        if(event.pointerType!=='mouse')return;
        const option=event.target instanceof Element?event.target.closest('[role="option"]'):null;
        if(!option)return;
        const index=optionButtons.indexOf(option);
        if(index>=0&&index!==active)activate(index);
      });
      list.addEventListener('mousedown',event=>{event.preventDefault();});
      document.addEventListener('pointerdown',event=>{
        if(!panel||panel.hidden)return;
        const target=event.target instanceof Element?event.target:null;
        if(!target)return;
        if(panel.contains(target))return;
        if(shell&&shell.contains(target))return;
        close();
      });
      window.addEventListener('resize',scheduleFit);
      window.addEventListener('scroll',scheduleFit,{passive:true});
      // 侧栏遮罩（键盘或手势打开，不产生 pointerdown/blur）时同步收起面板，保证遮罩期间联想不可点。
      if(typeof MutationObserver==='function')new MutationObserver(()=>{if(panel&&!panel.hidden&&sidebarOverlayOpen())close();}).observe(document.documentElement,{attributes:true,attributeFilter:['data-sidebar']});
      if(window.visualViewport){window.visualViewport.addEventListener('resize',scheduleFit);window.visualViewport.addEventListener('scroll',scheduleFit);}
      return {close,afterSubmit};
    })();
