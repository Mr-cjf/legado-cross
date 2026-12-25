'use strict';

    // 图库漫画结果契约只有 name / coverUrl / bookUrl，从 bookUrl 反推详情 id（如 tk-g02-1）。
    function comicBookIdFromUrl(bookUrl) {
      const match=/\/comic\/([^/?#]+)\/?$/.exec(String(bookUrl||''));
      return match?match[1]:'';
    }
    function resultRow(book,{sourceId='',candidates=[],rank=0,discoveryResult=false}={}) {
      const sources=candidates.length?candidates:[sourceId],label=sources.length>1?`${sources.length} 个可选书源`:sourceLabel(sourceId);
      const title=book.title||book.name||'',detailId=book.id||comicBookIdFromUrl(book.bookUrl);
      const view=book.art||!book.coverUrl?Object.assign({},book,{title}):Object.assign({},book,{title,art:book.coverUrl});
      const author=escapeHTML(book.author||''),intro=escapeHTML(book.intro||stateCopy.empty.noIntro),genre=book.genre||'';
      const status=book.complete===undefined?'':`<span class="tag">${book.complete===false?'连载中':'已完结'}</span>`;
      const metadata=discoveryResult
        ? `<span class="result-book-byline">作者: ${author}</span><p>简介: ${intro}</p>`
        : `<span class="result-book-byline">${author}${genre?`<span>·</span>${escapeHTML(genre)}`:''}${status}</span><p>${intro}</p>`;
      const detailLink=book.bookUrl?`<a class="result-detail-link" href="${escapeHTML(book.bookUrl)}" data-detail="${escapeHTML(String(detailId))}" data-source="${escapeHTML(sourceId)}" data-candidates="${escapeHTML(sources.join(','))}" data-book-url="${escapeHTML(book.bookUrl)}" title="${escapeHTML(book.bookUrl)}">详情链接 · ${escapeHTML(book.bookUrl)}</a>`:'';
      return `<article class="discovery-book"><button class="discovery-book-main" data-detail="${escapeHTML(String(detailId))}" data-source="${escapeHTML(sourceId)}" data-candidates="${escapeHTML(sources.join(','))}"${book.bookUrl?` data-book-url="${escapeHTML(book.bookUrl)}"`:''}>${rank?`<span class="rank-number">${String(rank).padStart(2,'0')}</span>`:''}<span class="result-cover">${coverHTML(view)}</span><span class="result-book-copy"><h4>${escapeHTML(title)}</h4>${metadata}<span class="result-book-bottom"><span>${escapeHTML(label)}</span>${inShelf(book)?`<span class="in-shelf">${icon('check')}已在书架</span>`:`<span>翻开看看 ${icon('arrow')}</span>`}</span></span></button>${detailLink}</article>`;
    }
    function exploreEntryOf(source,id) {
      return (source?.exploreEntries||[]).find(item=>item.id===id)||null;
    }
    // 布局权重映射：layout_flexBasisPercent → flex-basis（按同行 gap 折算进条目盒宽），layout_flexGrow → flex-grow；无 style 时不加内联样式（自由换行）。
    function entryInlineStyle(entry) {
      const style=entry?.style;if(!style)return '';
      const parts=[],percent=Number(style.layout_flexBasisPercent),grow=Number(style.layout_flexGrow);
      if(style.layout_wrapBefore)parts.push('flex-basis:100%');
      else if(Number.isFinite(percent)&&percent>0){
        if(percent>=1)parts.push('flex-basis:100%');
        else parts.push(`flex-basis:calc(${+(percent*100).toFixed(2)}% - var(--entry-gap) * 0.75)`);
      }
      if(Number.isFinite(grow)&&grow>=0)parts.push(`flex-grow:${grow}`);
      return parts.length?` style="${parts.join(';')}"`:'';
    }
    // 图库漫画分类模型：状态分组来自 exploreUrl 中 url 为空的标题项（parseExplore 的 section.title），
    // 地区与题材从条目 url 的 region{N}/tag{N} 与 title「题材-地区」导出，不写死字符串表。
    function comicEntryParts(entry) {
      const title=String(entry?.title||'').trim(),url=String(entry?.url||'');
      const regionMatch=/region(\d+)/i.exec(url),tagMatch=/tag(\d+)/i.exec(url);
      if(!regionMatch||!tagMatch)return null;
      const dash=Math.max(title.lastIndexOf('-'),title.lastIndexOf('－'));
      return {regionKey:`region${regionMatch[1]}`,regionLabel:dash>0?title.slice(dash+1):'全部',genreKey:`tag${tagMatch[1]}`,genreLabel:dash>0?title.slice(0,dash):title};
    }
    function comicCategoryModel(source) {
      const lookup=new Map((source?.exploreEntries||[]).map(entry=>[entry.id,entry]));
      return (source?.sections||[]).map((section,sectionIndex)=>{
        const regions=[],regionIndex=new Map();
        (section.entries||[]).forEach(brief=>{
          const entry=lookup.get(brief.id),parts=comicEntryParts(entry);if(!entry||!parts)return;
          let region=regionIndex.get(parts.regionKey);
          if(!region){region={key:parts.regionKey,label:parts.regionLabel,genres:[]};regionIndex.set(parts.regionKey,region);regions.push(region);}
          region.genres.push({key:parts.genreKey,label:parts.genreLabel,entry:{id:entry.id,title:entry.title,url:entry.url,style:entry.style}});
        });
        return {key:`group-${sectionIndex}`,label:section.title||'发现入口',regions};
      }).filter(group=>group.regions.length);
    }
    function comicModelFor(source,entry) {
      const model=comicCategoryModel(source);
      for(const group of model)for(const region of group.regions){
        const genre=region.genres.find(item=>item.entry.id===entry?.id);
        if(genre)return {model,group,region,genre};
      }
      return null;
    }
    function expandComicPageUrl(template,page) {
      const value=String(template||''),current=Math.max(1,Number(page)||1);
      return value.includes('{{page}}')?value.replace(/\{\{page\}\}/g,String(current)):value;
    }
    function comicCategoryKey(url) {
      const region=/region(\d+)/i.exec(String(url||'')),tag=/tag(\d+)/i.exec(String(url||'')),status=/status(\d+)/i.exec(String(url||''));
      return region&&tag&&status?`region${region[1]}-tag${tag[1]}-status${status[1]}`:'';
    }
    function pagination(page,count,kind) {
      const pages=Math.ceil(count/3);if(pages<2)return '';
      return `<nav class="pagination" aria-label="${kind==='discover'?'发现书单':'搜书结果'}翻页"><button data-${kind}-page="${page-1}" ${page===1?'disabled':''}>${icon('back','small')}上一页</button><span>第 ${page} / ${pages} 页</span><button data-${kind}-page="${page+1}" ${page>=pages?'disabled':''}>下一页${icon('arrow','small')}</button></nav>`;
    }
    let discoverSentinelObserver=null,discoverFeedContext=null;
    function discoverCategoryIcon(entryId) {
      const category=discoverCategories.find(item=>item.id===entryId);
      return category?category.icon:'source';
    }
    function discoverCategoryEntries(visible) {
      const items=discoverCategories.map(category=>({category,source:visible.find(source=>getEntry(source,category.id))})).filter(item=>item.source);
      if(!items.length)return '';
      return `<div class="source-entry-list" role="group" aria-label="发现分类入口">${items.map(({category,source})=>{const active=discovery.source===source.id&&discovery.entry===category.id;return `<button class="source-entry ${active?'active':''}" data-entry="${escapeHTML(category.id)}" data-entry-source="${escapeHTML(source.id)}" aria-pressed="${active}">${icon(category.icon)}<span>${escapeHTML(category.label)}</span></button>`;}).join('')}</div>`;
    }
    function setDiscoverResultsContent(html) {
      const results=$('#discover-results'),sentinel=$('#discover-more-sentinel');
      if(!results)return;
      if(!sentinel){results.innerHTML=html;return;}
      const status=results.querySelector('.region-status');
      let node=status?status.nextSibling:results.firstChild;
      while(node&&node!==sentinel){const next=node.nextSibling;node.remove();node=next;}
      sentinel.insertAdjacentHTML('beforebegin',html);
    }
    function resetDiscoverFeed() {
      discoverFeedState.shown=0;discoverFeedState.total=0;discoverFeedState.loading=false;discoverFeedState.exhausted=true;
      discoverFeedContext=null;
      stopDiscoverObserver();
    }
    function clearDiscoverFeedFooter() {
      const count=$('#discover-count'),more=$('#discover-load-more');
      if(count)count.textContent='';
      if(more){more.hidden=true;more.textContent='';}
    }
    function updateDiscoverFeedFooter() {
      const count=$('#discover-count'),more=$('#discover-load-more');
      if(count)count.textContent=formatDiscoverCount(discoverFeedState.shown,discoverFeedState.total,discoverFeedState.exhausted);
      if(more){more.hidden=discoverFeedState.exhausted;more.textContent=discoverFeedState.exhausted?'':'加载更多';}
      if(discoverFeedState.exhausted)stopDiscoverObserver();
    }
    function stopDiscoverObserver() {
      if(discoverSentinelObserver){discoverSentinelObserver.disconnect();discoverSentinelObserver=null;}
    }
    function observeDiscoverSentinel() {
      stopDiscoverObserver();
      const sentinel=$('#discover-more-sentinel');
      if(!sentinel||discoverFeedState.exhausted||typeof IntersectionObserver!=='function')return;
      discoverSentinelObserver=new IntersectionObserver(entries=>{entries.forEach(entry=>{if(entry.isIntersecting)loadMoreDiscoverResults();});},{root:null,rootMargin:'0px 0px 160px 0px',threshold:0});
      discoverSentinelObserver.observe(sentinel);
    }
    function loadMoreDiscoverResults() {
      const context=discoverFeedContext;
      if(!context||discoverFeedState.loading||discoverFeedState.exhausted)return;
      discoverFeedState.loading=true;
      const start=discoverFeedState.shown,end=Math.min(start+discoverFeedState.pageSize,discoverFeedState.total);
      const rows=context.found.slice(start,end).map((book,index)=>resultRow(book,{sourceId:context.sourceId,rank:context.entry.rank?start+index+1:0,discoveryResult:true})).join('');
      const sentinel=$('#discover-more-sentinel');
      if(sentinel&&rows)sentinel.insertAdjacentHTML('beforebegin',rows);
      discoverFeedState.shown=end;
      discoverFeedState.exhausted=end>=discoverFeedState.total;
      discoverFeedState.loading=false;
      updateDiscoverFeedFooter();
    }
    function clearDiscoverRegion(container) {
      if(!container)return;
      if(typeof clearRegionState==='function')clearRegionState(container);
      if(typeof clearRegionStatus==='function'){clearRegionStatus(container);return;}
      const status=container.querySelector('.region-status')||(container.nextElementSibling?.matches?.('.region-status')?container.nextElementSibling:null);
      if(status)status.hidden=true;
    }
    function emptyDiscoverRegion(container,message) {
      if(!container)return;
      if(typeof setRegionEmpty==='function'){setRegionEmpty(container,message);return;}
      const status=container.querySelector('.region-status')||(container.nextElementSibling?.matches?.('.region-status')?container.nextElementSibling:null);
      if(status){status.hidden=false;const text=status.querySelector('.region-status-text');if(text)text.textContent=message;}
    }
    function renderDiscovery() {
      const results=$('#discover-results');
      if(typeof setRegionLoading==='function'){clearDiscoverRegion(results);setRegionLoading(results);}
      try { renderDiscoveryContent(); }
      catch(error) {
        resetDiscoverFeed();clearDiscoverFeedFooter();
        if(typeof setRegionError==='function'){setRegionError(results,{onRetry:()=>renderDiscovery()});return;}
        throw error;
      }
    }
    function renderDiscoveryContent() {
      const enabled=discoverSources();
      $('#discover-group').innerHTML=groupOptions(enabled,discovery.group);
      $('#discover-source-name').value=discovery.name;
      const visible=enabled.filter(source=>(discovery.group==='all'||source.group===discovery.group)&&source.name.toLocaleLowerCase().includes(discovery.name.toLocaleLowerCase()));
      $('#discover-source-count').textContent=`${visible.length} / ${enabled.length} 个发现书源`;
      $('[data-action="clear-discover-filter"]').hidden=!discovery.name&&discovery.group==='all';
      $('#discovery-layout').dataset.mode=discovery.mode;
      const categoriesHTML=visible.length?discoverCategoryEntries(visible):'';
      $('#discover-source-list').innerHTML=visible.length?categoriesHTML+visible.map(source=>{
        const expanded=discovery.expanded.has(source.id),entries=source.sections.flatMap(section=>section.entries);
        return `<section class="source-accordion ${source.id===discovery.source?'selected':''}"><button class="source-accordion-heading" data-expand="${escapeHTML(source.id)}" aria-expanded="${expanded}" aria-controls="entries-${escapeHTML(source.id)}"><span class="source-symbol">${escapeHTML(source.name[0])}</span><span class="source-heading-copy"><strong>${escapeHTML(source.name)}</strong><small>${escapeHTML(source.group||'未分组')} · ${entries.length} 个入口${source.local?' · 本地示例':''}</small></span>${icon('right')}</button><div class="source-body" id="entries-${escapeHTML(source.id)}" ${expanded?'':'hidden'}>${source.sections.map(section=>`<section class="source-section">${section.title?`<h3 class="source-section-label">${escapeHTML(section.title)}</h3>`:''}<div class="source-entry-list">${section.entries.map(entry=>{const brief=exploreEntryOf(source,entry.id);return `<button class="source-entry ${discovery.source===source.id&&discovery.entry===entry.id?'active':''}" data-entry="${escapeHTML(entry.id)}" data-entry-source="${escapeHTML(source.id)}" aria-pressed="${discovery.source===source.id&&discovery.entry===entry.id}"${brief?.style?.layout_wrapBefore?' data-wrap-before="1"':''}${entryInlineStyle(brief)}>${icon(discoverCategoryIcon(entry.id))}${escapeHTML(entry.title)}</button>`;}).join('')}</div></section>`).join('')}${source.searchCapable&&source.searchEnabled?`<button class="source-local-search" data-search-source="${escapeHTML(source.id)}">在这个书源里搜书 ${icon('search')}</button>`:''}${source.local?'':`<p class="imported-note">已静态识别 ${entries.length} 个发现入口。离线预览不会执行规则或访问站点。</p>`}</div></section>`;
      }).join(''):`<div class="empty-source-filter">${enabled.length?'没有匹配的书源。试试更短的名称或其他分组。':'还没有可展示的发现书源。去管理页开启发现，或导入含本地书籍的示例源。'}<button class="text-button" data-action="${enabled.length?'clear-discover-filter':'sample-import'}">${enabled.length?'清除筛选':'导入示例书源'}</button></div>`;
      let source=sourceById(discovery.source);
      if(!visible.some(item=>item.id===source?.id)) {source=visible[0];if(source){discovery.source=source.id;discovery.entry=source.sections[0].entries[0].id;discovery.page=1;discovery.option='all';discovery.facet='all';}}
      if(!source||!visible.length){
        resetDiscoverFeed();clearDiscoverFeedFooter();clearDiscoverRegion($('#discover-results'));
        setDiscoverResultsContent(`<div class="external-state"><div>${icon('compass')}</div><h4>循着书源，遇见下一本</h4><p>选择一个发现书源，再打开感兴趣的入口。</p><button class="button outline" data-nav="sources">管理书源</button></div>`);
        return;
      }
      let entry=getEntry(source,discovery.entry)||source.sections[0].entries[0];discovery.entry=entry.id;
      const back=`<button class="results-back" data-action="discover-catalog">${icon('back','small')}书源目录</button>`;
      const heading=`${back}<div class="result-breadcrumb"><button data-action="discover-catalog">发现</button>${icon('right')}<span>${escapeHTML(source.name)}</span>${icon('right')}<span>${escapeHTML(source.group||'未分组')}</span></div><div class="result-title-row"><h3>${escapeHTML(entry.title)}</h3>${source.picker?`<label class="source-select-label"><span>筛选题材</span><select id="discover-option" aria-label="琅灯书房书单题材"><option value="all" ${discovery.option==='all'?'selected':''}>全部题材</option><option value="story" ${discovery.option==='story'?'selected':''}>叙事作品</option><option value="essay" ${discovery.option==='essay'?'selected':''}>散文行记</option></select></label>`:''}</div>`;
      const offlineReplay=source.offlineSample===true&&String(source.sampleMarker||'')===TUKU_OFFLINE_MARKER&&!!String(source.replayPathPrefix||'').trim();
      if(offlineReplay&&comicCategoryModel(source).length){
        renderComicDiscovery(source,entry,heading);
        return;
      }
      if(!source.local){
        resetDiscoverFeed();clearDiscoverFeedFooter();clearDiscoverRegion($('#discover-results'));
        setDiscoverResultsContent(heading+`<div class="external-state"><div>${icon('source')}</div><h4>入口已记录，尚未连接书源</h4><p>“${escapeHTML(entry.title)}”来自你导入的静态配置。这份离线预览不会执行书源规则，因而没有可展示的联网书籍。</p><button class="button outline" data-action="sample-import">试用含本地书籍的示例源</button></div>`);
        return;
      }
      let found=(entry.ids||[]).map(id=>books.find(book=>book.id===id)).filter(Boolean);
      if(source.picker&&discovery.option!=='all')found=found.filter(book=>discovery.option==='essay'?[3,6,12].includes(book.id):![3,6,12].includes(book.id));
      if(discovery.facet!=='all')found=found.filter(book=>discovery.facet==='shelf'?inShelf(book):!inShelf(book));
      discovery.page=Math.max(1,Math.min(discovery.page,Math.ceil(found.length/3)||1));
      const facets=`<div class="result-facets" role="group" aria-label="当前书单筛选">${[['all','全部书籍'],['new','未加入书架'],['shelf','已在书架']].map(([key,label])=>`<button data-discover-facet="${key}" class="${discovery.facet===key?'active':''}" aria-pressed="${discovery.facet===key}">${label}</button>`).join('')}</div>`;
      const summary=`<div class="results-summary"><span>${found.length} 本 · ${escapeHTML(source.name)}${entry.rank?' · 按本地榜单排序':''}</span><span>原创书籍 · 离线可读</span></div>`;
      resetDiscoverFeed();clearDiscoverRegion($('#discover-results'));
      if(!found.length){
        clearDiscoverFeedFooter();
        setDiscoverResultsContent(heading+facets+summary+`<div class="empty"><h3>这一格，暂时留白</h3><p>当前入口中没有符合筛选的书籍。</p><button class="button outline" data-action="clear-result-filter">清除书单筛选</button></div>`);
        emptyDiscoverRegion($('#discover-results'),stateCopy.empty.discover);
        return;
      }
      discoverFeedState.total=found.length;discoverFeedState.shown=0;discoverFeedState.exhausted=false;
      discoverFeedContext={found,sourceId:source.id,entry};
      setDiscoverResultsContent(heading+facets+summary);
      updateDiscoverFeedFooter();
      loadMoreDiscoverResults();
      observeDiscoverSentinel();
    }
    function comicCategoryPicker(source,entry,replayUrl,categoryKey) {
      const active=comicModelFor(source,entry);if(!active)return '';
      const {model,group,region}=active;
      const total=model.reduce((sum,item)=>sum+item.regions.reduce((count,area)=>count+area.genres.length,0),0);
      const statusRow=`<div class="comic-picker-row"><span class="comic-picker-label">状态</span><div class="comic-chip-list" role="group" aria-label="连载状态">${model.map((item,index)=>`<button class="comic-chip ${item===group?'active':''}" data-discover-status="${index}" aria-pressed="${item===group}">${escapeHTML(item.label)}</button>`).join('')}</div></div>`;
      const regionRow=`<div class="comic-picker-row"><span class="comic-picker-label">地区</span><div class="comic-chip-list" role="group" aria-label="地区">${group.regions.map(area=>`<button class="comic-chip ${area===region?'active':''}" data-discover-region="${escapeHTML(area.key)}" aria-pressed="${area===region}">${escapeHTML(area.label)}</button>`).join('')}</div></div>`;
      const genreRow=`<div class="comic-picker-row"><span class="comic-picker-label">题材</span><div class="comic-chip-list comic-genre-list source-entry-list" role="group" aria-label="题材">${region.genres.map(item=>{const selected=item.entry.id===entry.id;return `<button class="comic-chip source-entry ${selected?'active':''}" data-entry="${escapeHTML(item.entry.id)}" data-entry-source="${escapeHTML(source.id)}" aria-pressed="${selected}"${item.entry.style?.layout_wrapBefore?' data-wrap-before="1"':''}${entryInlineStyle(item.entry)}>${escapeHTML(item.label)}</button>`;}).join('')}</div></div>`;
      const note=`<p class="comic-picker-note">${model.length} 个状态 · ${group.regions.length} 个地区 · ${region.genres.length} 个题材，共 ${total} 个分类组合${replayUrl?` · 当前 URL：${escapeHTML(replayUrl)}`:''}</p>`;
      return `<section class="comic-picker" aria-label="图库漫画分类选择"${categoryKey?` data-category-key="${escapeHTML(categoryKey)}"`:''}>${statusRow}${regionRow}${genreRow}${note}</section>`;
    }
    function renderComicDiscovery(source,entry,heading) {
      const detail=exploreEntryOf(source,entry.id)||entry;
      const page=Math.max(1,Number(discovery.page)||1),replayUrl=expandComicPageUrl(detail.url,page),categoryKey=comicCategoryKey(replayUrl);
      const pageKeys=categoryKey&&typeof tukuComicCategoryResults!=='undefined'&&tukuComicCategoryResults[categoryKey]?Object.keys(tukuComicCategoryResults[categoryKey]):[];
      const pages=Math.max(1,pageKeys.length),current=Math.min(page,pages);
      if(discovery.page!==current)discovery.page=current;
      let found=categoryKey&&typeof tukuComicResultsFor==='function'?tukuComicResultsFor(categoryKey,current):[];
      if(discovery.facet!=='all')found=found.filter(book=>discovery.facet==='shelf'?inShelf(book):!inShelf(book));
      resetDiscoverFeed();clearDiscoverFeedFooter();clearDiscoverRegion($('#discover-results'));
      const picker=comicCategoryPicker(source,entry,replayUrl,categoryKey);
      const facets=`<div class="result-facets" role="group" aria-label="当前书单筛选">${[['all','全部书籍'],['new','未加入书架'],['shelf','已在书架']].map(([key,label])=>`<button data-discover-facet="${key}" class="${discovery.facet===key?'active':''}" aria-pressed="${discovery.facet===key}">${label}</button>`).join('')}</div>`;
      const summary=`<div class="results-summary"><span>${found.length} 本 · ${escapeHTML(source.name)} · 第 ${current} / ${pages} 页</span><span>图库漫画 · 本地回放</span></div>`;
      const results=$('#discover-results');
      if(!found.length){
        setDiscoverResultsContent(heading+picker+facets+summary+`<div class="empty"><h3>这一格，暂时留白</h3><p>当前入口中没有符合筛选的书籍。</p><button class="button outline" data-action="clear-result-filter">清除书单筛选</button></div>`);
        if(results){results.dataset.discoverUrl=replayUrl;if(categoryKey)results.dataset.discoverCategoryKey=categoryKey;}
        emptyDiscoverRegion(results,stateCopy.empty.discover);
        return;
      }
      const rows=found.map(book=>resultRow(book,{sourceId:source.id,discoveryResult:true})).join('');
      const pager=pagination(current,pages*3,'discover');
      setDiscoverResultsContent(heading+picker+facets+summary+rows+pager);
      if(results){results.dataset.discoverUrl=replayUrl;if(categoryKey)results.dataset.discoverCategoryKey=categoryKey;}
      clearDiscoverRegion(results);
    }
    function chooseEntry(sourceId,entryId) {
      const source=sourceById(sourceId);if(!source||!getEntry(source,entryId))return;
      discovery.catalogScroll=window.scrollY;discovery.source=sourceId;discovery.entry=entryId;discovery.expanded.add(sourceId);discovery.mode='results';discovery.page=1;discovery.facet='all';discovery.option='all';
      if(currentView!=='discover')go('discover',{top:0});
      else {
        renderDiscovery();
        const layout=getComputedStyle($('#discovery-layout'));
        if(layout.getPropertyValue('--discover-single-column').trim()==='1')window.scrollTo({top:0,behavior:'instant'});
      }
    }
    $('#discover-load-more')?.addEventListener('click',()=>loadMoreDiscoverResults());
    document.addEventListener('click',event=>{
      const link=event.target?.closest?.('a.result-detail-link');
      if(link){event.preventDefault();return;}
      const statusButton=event.target?.closest?.('[data-discover-status]');
      if(statusButton){
        const source=sourceById(discovery.source),active=comicModelFor(source,getEntry(source,discovery.entry));
        const target=comicCategoryModel(source)[Number(statusButton.dataset.discoverStatus)];
        const area=target?.regions.find(item=>item.key===active?.region.key)||target?.regions[0];
        const genre=area?.genres[0];
        if(source&&genre)chooseEntry(source.id,genre.entry.id);
        return;
      }
      const regionButton=event.target?.closest?.('[data-discover-region]');
      if(regionButton){
        const source=sourceById(discovery.source),active=comicModelFor(source,getEntry(source,discovery.entry));
        const area=active?.group.regions.find(item=>item.key===regionButton.dataset.discoverRegion);
        const genre=area?.genres[0];
        if(source&&genre)chooseEntry(source.id,genre.entry.id);
      }
    });
