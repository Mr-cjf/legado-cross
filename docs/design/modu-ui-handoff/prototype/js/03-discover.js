'use strict';

    // 图库漫画结果契约只有 name / coverUrl / bookUrl，从 bookUrl 反推详情 id（如 tk-g02-1）。
    function comicBookIdFromUrl(bookUrl) {
      const match=/\/comic\/([^/?#]+)\/?$/.exec(String(bookUrl||''));
      return match?match[1]:'';
    }
    function resultRow(book,{sourceId='',candidates=[],rank=0,discoveryResult=false,showDetails=true}={}) {
      const sources=candidates.length?candidates:[sourceId],label=sources.length>1?`${sources.length} 个可选书源`:sourceLabel(sourceId);
      const title=book.title||book.name||'',detailId=book.id||comicBookIdFromUrl(book.bookUrl);
      const view=book.art||!book.coverUrl?Object.assign({},book,{title}):Object.assign({},book,{title,art:book.coverUrl});
      const author=escapeHTML(book.author||''),intro=escapeHTML(book.intro||stateCopy.empty.noIntro),genre=book.genre||'';
      const status=book.complete===undefined?'':`<span class="tag">${book.complete===false?'连载中':'已完结'}</span>`;
      const metadata=discoveryResult
        ? `<span class="result-book-byline">作者: ${author}</span><p>简介: ${intro}</p>`
        : `<span class="result-book-byline">${author}${genre?`<span>·</span>${escapeHTML(genre)}`:''}${status}</span><p>${intro}</p>`;
      const detailAttrs=`data-detail="${escapeHTML(String(detailId))}" data-source="${escapeHTML(sourceId)}" data-candidates="${escapeHTML(sources.join(','))}"`;
      const detailUrl=book.bookUrl?escapeHTML(book.bookUrl):'';
      const detailLink=showDetails&&detailUrl?`<a class="result-detail-link" href="${detailUrl}" ${detailAttrs} data-book-url="${detailUrl}" title="${detailUrl}">详情链接 · ${detailUrl}</a>`:'';
      const mainTag=showDetails?'button':'div',mainAttrs=showDetails?` ${detailAttrs}${detailUrl?` data-book-url="${detailUrl}"`:''}`:'';
      const footer=showDetails?`<span class="result-book-bottom"><span>${escapeHTML(label)}</span>${inShelf(book)?`<span class="in-shelf">${icon('check')}已在书架</span>`:`<span>翻开看看 ${icon('arrow')}</span>`}</span>`:'';
      return `<article class="discovery-book"><${mainTag} class="discovery-book-main"${mainAttrs}>${rank?`<span class="rank-number">${String(rank).padStart(2,'0')}</span>`:''}<span class="result-cover">${coverHTML(view)}</span><span class="result-book-copy"><h4>${escapeHTML(title)}</h4>${metadata}${footer}</span></${mainTag}>${detailLink}</article>`;
    }
    function exploreEntryOf(source,id) {
      return (source?.exploreEntries||[]).find(item=>item.id===id)||null;
    }
    // 布局权重映射：layout_flexBasisPercent → flex-basis（按同行 gap 折算进条目盒宽），layout_flexGrow → flex-grow；无 style 时不加内联样式（自由换行）。
    function entryInlineStyle(entry,{allowGrow=true}={}) {
      const style=entry?.style;if(!style)return '';
      const parts=[],percent=Number(style.layout_flexBasisPercent),grow=Number(style.layout_flexGrow);
      if(style.layout_wrapBefore)parts.push('flex-basis:100%');
      else if(Number.isFinite(percent)&&percent>0){
        if(percent>=1)parts.push('flex-basis:100%');
        else parts.push(`flex-basis:var(--discover-entry-width,calc(${+(percent*100).toFixed(2)}% - var(--entry-gap) * 0.75))`);
      }
      if(allowGrow&&Number.isFinite(grow)&&grow>=0)parts.push(`flex-grow:${grow}`);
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
    let discoverSentinelObserver=null,discoverFeedContext=null,discoverRenderToken=0,discoverRenderedKey='';
    function discoverCategoryEntries(visible) {
      const items=discoverCategories.map(category=>({category,source:visible.find(source=>getEntry(source,category.id))})).filter(item=>item.source);
      if(!items.length)return '';
      return `<div class="source-entry-list" role="group" aria-label="发现分类入口">${items.map(({category,source})=>{const active=discovery.source===source.id&&discovery.entry===category.id;return `<button class="source-entry ${active?'active':''}" data-entry="${escapeHTML(category.id)}" data-entry-source="${escapeHTML(source.id)}" aria-pressed="${active}">${icon(category.icon)}<span>${escapeHTML(category.label)}</span></button>`;}).join('')}</div>`;
    }
    function discoverySections(source) {
      if(typeof sourceDiscoverCategories==='function')return sourceDiscoverCategories(source);
      return source?.sections||[];
    }
    function discoveryEntryWithDetails(source,entry) {
      return {...exploreEntryOf(source,entry.id),...entry};
    }
    function discoveryEntryFor(source,id) {
      const entry=typeof discoverEntry==='function'?discoverEntry(source,id)?.entry:getEntry(source,id);
      return entry?discoveryEntryWithDetails(source,entry):null;
    }
    function isDiscoverLink(entry) {
      return !!entry&&entry.type!=='button'&&!entry.dynamic;
    }
    function discoverySectionCount(sections) {
      return `已声明 ${sections.length} 组分类（离线演示）`;
    }
    function renderDiscoverySource(source,sections) {
      const expanded=discovery.expanded.has(source.id),selected=source.id===discovery.source;
      const entryCount=sections.reduce((count,section)=>count+(section.entries?.length||0),0);
      const sourceId=escapeHTML(source.id);
      const groups=sections.map(section=>{
        const title=section.title?`<h3 class="discover-group-title">${escapeHTML(section.title)}</h3>`:'';
        const entries=(section.entries||[]).map(item=>{
          const entry=discoveryEntryWithDetails(source,item);
          const action=entry.type==='button',active=selected&&isDiscoverLink(entry)&&discovery.entry===entry.id;
          const iconName=action?'update':discoverCategories.find(category=>category.id===entry.id)?.icon;
          const entryAttr=action?'data-discovery-entry':'data-entry';
          const pressed=action?'':` aria-pressed="${active}"`;
          const unavailable=entry.dynamic?' disabled title="动态地址，离线演示不可用"':'';
          const fullWidth=entry.style?.layout_wrapBefore||Number(entry.style?.layout_flexBasisPercent)>=1;
          return `<button type="button" class="source-entry${action?' discover-entry-action':''}${active?' active':''}" ${entryAttr}="${escapeHTML(entry.id)}" data-entry-source="${sourceId}"${pressed}${unavailable}${fullWidth?' data-wrap-before="1"':''}${entryInlineStyle(entry,{allowGrow:false})}>${iconName?icon(iconName,'small'):''}<span>${escapeHTML(entry.title)}</span></button>`;
        }).join('');
        return `<section class="source-section">${title}<div class="source-entry-list discover-entry-grid">${entries}</div></section>`;
      }).join('');
      const search=source.searchCapable&&source.searchEnabled?`<button class="source-local-search" data-search-source="${sourceId}">在这个书源里搜书 ${icon('search')}</button>`:'';
      const note=source.local?'':`<p class="imported-note">${discoverySectionCount(sections)}</p>`;
      return `<section class="source-accordion ${selected?'selected':''}"><button class="source-accordion-heading" data-expand="${sourceId}" aria-expanded="${expanded}" aria-controls="entries-${sourceId}"><span class="source-symbol">${escapeHTML(source.name[0])}</span><span class="source-heading-copy"><strong>${escapeHTML(source.name)}</strong><small>${escapeHTML(source.group||'未分组')} · ${entryCount} 个入口${source.local?' · 本地示例':''}</small></span>${icon('right')}</button><div class="source-body" id="entries-${sourceId}" ${expanded?'':'hidden'}>${groups}${search}${note}</div></section>`;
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
      discoverFeedState.shown=0;discoverFeedState.total=0;discoverFeedState.loading=false;discoverFeedState.exhausted=true;discoverFeedState.error=false;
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
      if(more){
        const loading=discoverFeedState.loading,failed=discoverFeedState.error;
        more.hidden=!loading&&!failed&&discoverFeedState.exhausted;
        more.disabled=loading;
        more.textContent=loading?stateCopy.loading.region:failed?'重试加载此批':discoverFeedState.exhausted?'':'加载更多';
      }
      if(discoverFeedState.exhausted||discoverFeedState.error)stopDiscoverObserver();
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
      discoverFeedState.loading=true;discoverFeedState.error=false;
      updateDiscoverFeedFooter();
      const start=discoverFeedState.shown,end=Math.min(start+discoverFeedState.pageSize,discoverFeedState.total);
      try {
        const rows=context.found.slice(start,end).map((book,index)=>resultRow(book,{sourceId:context.sourceId,rank:context.entry.rank?start+index+1:0,discoveryResult:true})).join('');
        const sentinel=$('#discover-more-sentinel');
        if(sentinel&&rows)sentinel.insertAdjacentHTML('beforebegin',rows);
        discoverFeedState.shown=end;
        discoverFeedState.exhausted=end>=discoverFeedState.total;
      } catch(error) {
        discoverFeedState.error=true;
        stopDiscoverObserver();
      } finally {
        discoverFeedState.loading=false;
        updateDiscoverFeedFooter();
      }
      if(!discoverFeedState.error&&!discoverFeedState.exhausted)observeDiscoverSentinel();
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
    function discoverCacheKey() {return `${discovery.source}|${discovery.entry}|${discovery.page}`;}
    function discoverEntryHasBooks(source,entry) {
      if(!entry)return false;
      if(Array.isArray(entry.ids)&&entry.ids.some(id=>books.some(book=>book.id===id)))return true;
      if(source?.offlineSample===true&&String(source.sampleMarker||'')===TUKU_OFFLINE_MARKER&&!!String(source.replayPathPrefix||'').trim()){
        const detail=exploreEntryOf(source,entry.id)||entry,key=comicCategoryKey(expandComicPageUrl(detail.url,1));
        return !!(key&&typeof tukuComicCategoryResults!=='undefined'&&tukuComicCategoryResults[key]);
      }
      return false;
    }
    function firstDiscoverEntry(source,sections) {
      const entries=sections.flatMap(section=>section.entries||[]).map(entry=>discoveryEntryWithDetails(source,entry)).filter(isDiscoverLink);
      return entries.find(entry=>discoverEntryHasBooks(source,entry))||entries[0]||null;
    }
    function renderDiscovery() {
      const results=$('#discover-results'),layout=$('#discovery-layout'),previousMode=layout.dataset.mode;
      if(typeof setRegionLoading==='function'){clearDiscoverRegion(results);setRegionLoading(results);}
      const token=++discoverRenderToken;
      const commit=()=>{
        if(token!==discoverRenderToken)return;
        try {
          renderDiscoveryContent();clearRegionStatus(results);
          if(currentView==='discover'&&previousMode!==discovery.mode){
            if(discovery.mode==='catalog')window.scrollTo({top:discovery.catalogScroll,behavior:'instant'});
            else if(getComputedStyle(layout).getPropertyValue('--discover-single-column').trim()==='1')window.scrollTo({top:0,behavior:'instant'});
          }
        }
        catch(error) {
          if(token!==discoverRenderToken)return;
          resetDiscoverFeed();clearDiscoverFeedFooter();
          if(typeof setRegionError==='function'){
            const hasCache=discoverRenderedKey!==''&&discoverRenderedKey===discoverCacheKey();
            setRegionError(results,{cacheNote:hasCache?stateCopy.error.regionCacheNote:'',onRetry:()=>renderDiscovery()});
            return;
          }
          throw error;
        }
      };
      if(typeof requestAnimationFrame==='function')requestAnimationFrame(commit);else Promise.resolve().then(commit);
    }
    function renderDiscoveryContent() {
      const enabled=discoverSources();
      $('#discover-group').innerHTML=groupOptions(enabled,discovery.group);
      $('#discover-source-name').value=discovery.name;
      const visible=enabled.filter(source=>(discovery.group==='all'||source.group===discovery.group)&&source.name.toLocaleLowerCase().includes(discovery.name.toLocaleLowerCase()));
      $('#discover-source-count').textContent=`${visible.length} / ${enabled.length} 个发现书源`;
      $('[data-action="clear-discover-filter"]').hidden=!discovery.name&&discovery.group==='all';
      $('#discovery-layout').dataset.mode=discovery.mode;
      const source=visible.find(item=>item.id===discovery.source)||visible[0];
      const sections=source?discoverySections(source):[];
      let entry=source?.id===discovery.source?discoveryEntryFor(source,discovery.entry):null;
      if(source&&!isDiscoverLink(entry)){
        entry=firstDiscoverEntry(source,sections);
        discovery.source=source.id;discovery.entry=entry?.id??'';discovery.page=1;discovery.option='all';discovery.facet='all';
      }
      $('#discover-source-list').innerHTML=visible.length
        ?discoverCategoryEntries(visible)+visible.map(item=>renderDiscoverySource(item,item===source?sections:discoverySections(item))).join('')
        :`<div class="empty-source-filter">${enabled.length?'没有匹配的书源。试试更短的名称或其他分组。':'还没有可展示的发现书源。去管理页开启发现，或导入含本地书籍的示例源。'}<button class="text-button" data-action="${enabled.length?'clear-discover-filter':'sample-import'}">${enabled.length?'清除筛选':'导入示例书源'}</button></div>`;
      if(!source){
        resetDiscoverFeed();clearDiscoverFeedFooter();clearDiscoverRegion($('#discover-results'));discoverRenderedKey='';
        setDiscoverResultsContent(`<div class="external-state"><div>${icon('compass')}</div><h4>循着书源，遇见下一本</h4><p>选择一个发现书源，再打开感兴趣的入口。</p><button class="button outline" data-nav="sources">管理书源</button></div>`);
        return;
      }
      const back=`<button class="results-back" data-action="discover-catalog">${icon('back','small')}书源目录</button>`;
      const heading=`${back}<div class="result-breadcrumb"><button data-action="discover-catalog">发现</button>${icon('right')}<span>${escapeHTML(source.name)}</span>${icon('right')}<span>${escapeHTML(source.group||'未分组')}</span></div><div class="result-title-row"><h3>${escapeHTML(entry?.title||source.name)}</h3>${entry&&source.picker?`<label class="source-select-label"><span>筛选题材</span><select id="discover-option" aria-label="琅灯书房书单题材"><option value="all" ${discovery.option==='all'?'selected':''}>全部题材</option><option value="story" ${discovery.option==='story'?'selected':''}>叙事作品</option><option value="essay" ${discovery.option==='essay'?'selected':''}>散文行记</option></select></label>`:''}</div>`;
      if(entry&&typeof discoverCategoryBooks==='function'){
        const result=discoverCategoryBooks(source,entry.id,discovery.page);
        if(result){
          const next=discoverCategoryBooks(source,entry.id,discovery.page+1);
          renderRecordedDiscovery(source,heading,result,next?.state==='ok'||next?.state==='empty');
          return;
        }
      }
      const offlineReplay=source.offlineSample===true&&String(source.sampleMarker||'')===TUKU_OFFLINE_MARKER&&!!String(source.replayPathPrefix||'').trim();
      if(entry&&offlineReplay&&comicCategoryModel(source).length){
        renderComicDiscovery(source,entry,heading);
        return;
      }
      if(!entry||!source.local){
        resetDiscoverFeed();clearDiscoverFeedFooter();clearDiscoverRegion($('#discover-results'));discoverRenderedKey='';
        setDiscoverResultsContent(heading+`<div class="external-state"><div>${icon('source')}</div><h4>${discoverySectionCount(sections)}</h4><button class="button outline" data-action="sample-import">试用含本地书籍的示例源</button></div>`);
        return;
      }
      const rawList=(entry.ids||[]).map(id=>books.find(book=>book.id===id)).filter(Boolean);
      let found=rawList;
      if(source.picker&&discovery.option!=='all')found=found.filter(book=>discovery.option==='essay'?[3,6,12].includes(book.id):![3,6,12].includes(book.id));
      if(discovery.facet!=='all')found=found.filter(book=>discovery.facet==='shelf'?inShelf(book):!inShelf(book));
      discovery.page=Math.max(1,Math.min(discovery.page,Math.ceil(found.length/3)||1));
      const facets=`<div class="result-facets" role="group" aria-label="当前书单筛选">${[['all','全部书籍'],['new','未加入书架'],['shelf','已在书架']].map(([key,label])=>`<button data-discover-facet="${key}" class="${discovery.facet===key?'active':''}" aria-pressed="${discovery.facet===key}">${label}</button>`).join('')}</div>`;
      const summary=`<div class="results-summary"><span>${found.length} 本 · ${escapeHTML(source.name)}${entry.rank?' · 按本地榜单排序':''}</span><span>原创书籍 · 离线可读</span></div>`;
      resetDiscoverFeed();clearDiscoverRegion($('#discover-results'));
      if(!found.length){
        clearDiscoverFeedFooter();discoverRenderedKey='';
        const empty=rawList.length
          ?`<div class="empty"><h3>这一格，暂时留白</h3><p>当前入口中没有符合筛选的书籍。</p><button class="button outline" data-action="clear-result-filter">清除书单筛选</button></div>`
          :`<div class="empty"><h3>该分类暂无内容</h3><button class="button outline" data-action="discover-catalog">切换分类</button></div>`;
        setDiscoverResultsContent(heading+facets+summary+empty);
        return;
      }
      discoverFeedState.total=found.length;discoverFeedState.shown=0;discoverFeedState.exhausted=false;
      discoverFeedContext={found,sourceId:source.id,entry};
      discoverRenderedKey=discoverCacheKey();
      setDiscoverResultsContent(heading+facets+summary);
      updateDiscoverFeedFooter();
      loadMoreDiscoverResults();
    }
    function renderRecordedDiscovery(source,heading,result,hasNext) {
      resetDiscoverFeed();clearDiscoverFeedFooter();clearDiscoverRegion($('#discover-results'));
      const page=discovery.page;
      const pager=`<nav class="pagination" aria-label="发现书单翻页"><button type="button" data-discover-page="${page-1}"${page<=1?' disabled':''}>${icon('back','small')}上一页</button><span aria-current="page">第 ${page} 页</span><button type="button" data-discover-page="${page+1}"${hasNext?'':' disabled'}>下一页${icon('arrow','small')}</button></nav>`;
      const content=result.state==='ok'
        ?`<div class="results-summary"><span>${result.books.length} 本</span><span>离线演示 · 合成数据</span></div>${result.books.map(book=>resultRow({...book,art:book.cover},{sourceId:source.id,discoveryResult:true,showDetails:false})).join('')}`
        :`<div class="empty"><h3>${result.state==='empty'?'该分类暂无内容':'离线演示未收录该分类'}</h3></div>`;
      setDiscoverResultsContent(heading+content+pager);
      discoverRenderedKey=result.state==='ok'?discoverCacheKey():'';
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
      const category=categoryKey&&typeof tukuComicCategoryResults!=='undefined'&&tukuComicCategoryResults[categoryKey]?tukuComicCategoryResults[categoryKey]:null;
      const pageKeys=category?Object.keys(category):[];
      const pages=Math.max(1,pageKeys.length),current=Math.min(page,pages);
      if(category&&discovery.page!==current)discovery.page=current;
      const rawFound=category&&typeof tukuComicResultsFor==='function'?tukuComicResultsFor(categoryKey,current):[];
      let found=rawFound;
      if(discovery.facet!=='all')found=found.filter(book=>discovery.facet==='shelf'?inShelf(book):!inShelf(book));
      resetDiscoverFeed();clearDiscoverFeedFooter();clearDiscoverRegion($('#discover-results'));discoverRenderedKey='';
      const picker=comicCategoryPicker(source,entry,replayUrl,categoryKey);
      const results=$('#discover-results');
      const applyDataset=()=>{if(results){results.dataset.discoverUrl=replayUrl;if(categoryKey)results.dataset.discoverCategoryKey=categoryKey;}};
      if(!categoryKey||!category||typeof tukuComicResultsFor!=='function'){
        setDiscoverResultsContent(heading+picker+`<div class="empty"><h3>回放数据缺失</h3><p>当前分类没有可用的本地回放数据。</p><button class="button outline" data-discover-retry="1">原页重试</button></div>`);
        applyDataset();
        return;
      }
      const facets=`<div class="result-facets" role="group" aria-label="当前书单筛选">${[['all','全部书籍'],['new','未加入书架'],['shelf','已在书架']].map(([key,label])=>`<button data-discover-facet="${key}" class="${discovery.facet===key?'active':''}" aria-pressed="${discovery.facet===key}">${label}</button>`).join('')}</div>`;
      const summary=`<div class="results-summary"><span>${found.length} 本 · ${escapeHTML(source.name)} · 第 ${current} / ${pages} 页</span><span>图库漫画 · 本地回放</span></div>`;
      if(!found.length){
        const empty=rawFound.length
          ?`<div class="empty"><h3>这一格，暂时留白</h3><p>当前入口中没有符合筛选的书籍。</p><button class="button outline" data-action="clear-result-filter">清除书单筛选</button></div>`
          :`<div class="empty"><h3>这一格，暂时留白</h3><p>该分类暂无内容，可切换分类或稍后重试。</p><button class="button outline" data-action="discover-catalog">切换分类</button></div>`;
        setDiscoverResultsContent(heading+picker+facets+summary+empty);
        applyDataset();
        return;
      }
      const rows=found.map(book=>resultRow(book,{sourceId:source.id,discoveryResult:true})).join('');
      const pager=pagination(current,pages*3,'discover');
      setDiscoverResultsContent(heading+picker+facets+summary+rows+pager);
      applyDataset();
      discoverRenderedKey=discoverCacheKey();
      clearDiscoverRegion(results);
    }
    function chooseEntry(sourceId,entryId) {
      const source=sourceById(sourceId);if(!source||!isDiscoverLink(discoveryEntryFor(source,entryId)))return;
      if(currentView==='discover'&&discovery.mode==='catalog')discovery.catalogScroll=window.scrollY;
      discovery.source=sourceId;discovery.entry=entryId;discovery.expanded.add(sourceId);discovery.mode='results';discovery.page=1;discovery.facet='all';discovery.option='all';
      if(currentView!=='discover')go('discover',{top:0});
      else renderDiscovery();
    }
    $('#discover-load-more')?.addEventListener('click',()=>loadMoreDiscoverResults());
    document.addEventListener('click',event=>{
      const maintenanceButton=event.target?.closest?.('[data-discovery-entry]');
      if(maintenanceButton){
        const source=sourceById(maintenanceButton.dataset.entrySource);
        const entry=discoveryEntryFor(source,maintenanceButton.dataset.discoveryEntry);
        if(entry?.type==='button'&&!entry.dynamic){
          const result=typeof discoverEntryAction==='function'?discoverEntryAction(source,entry):null;
          toast(result?.ok?'已清除演示缓存（离线演示）':result?.reason||'未知动作，离线演示不可用');
        }
        return;
      }
      const retryButton=event.target?.closest?.('[data-discover-retry]');
      if(retryButton){renderDiscovery();return;}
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
