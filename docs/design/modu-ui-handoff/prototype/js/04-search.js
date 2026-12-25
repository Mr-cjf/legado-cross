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
        $('#search-suggestions').innerHTML=['潮汐档案','许青川','松下问剑','失重花园'].map(query=>`<button data-query="${query}">${query}</button>`).join('');
        $('#search-scope-note').innerHTML=`${icon('source','small')}<span>${participating.length} 个源参与搜书${external.length?` · ${external.length} 个外部源仅静态记录`:''}${searchScopeFallbackFrom?' · 所选书源已停用，已切换到全部参与搜书的源。':''}</span><button class="text-button" data-nav="sources">调整范围</button>`;
        if(!search.submitted||!search.query.trim()) {$('#book-search-summary').textContent='';$('#book-search-results').innerHTML=`<div class="search-ready"><span class="eyebrow">一本书的来处</span><h2>把惦记的书，找回来。</h2><p>输入书名或作者，在所选书源中查找。<br>也可以先从《潮汐档案》开始。</p><button class="button outline" data-query="潮汐档案">找找《潮汐档案》${icon('arrow','small')}</button></div>`;$('#book-search-pagination').innerHTML='';clearRegionState(container);clearRegionStatus(container);return;}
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
    function submitSearch(query) {search.query=String(query??$('#book-search-input').value).trim().slice(0,100);search.submitted=true;search.page=1;setRegionLoading($('.book-search-main'));renderBookSearch();}
    $('#search-scope')?.addEventListener('change',()=>{searchScopeFallbackFrom='';});
