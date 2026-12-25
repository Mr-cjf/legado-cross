'use strict';

    const tukuBookCache=new Map();
    let detailCatalogueToken=0,contentsRenderToken=0;
    // 图库漫画书目适配：把 tukuComicBooks + tukuComicDetail 合成阅读器可用的书目记录；章节数组直接引用 tukuComicChapters，不另行生成。
    function tukuBookRecord(id) {
      const raw=tukuComicBookById(id);if(!raw)return null;
      if(!tukuBookCache.has(id))tukuBookCache.set(id,{id:raw.id,title:raw.name,name:raw.name,author:tukuComicDetail.author,intro:tukuComicDetail.intro,status:tukuComicDetail.status,complete:tukuComicDetail.status==='已完结',genre:'图库漫画',art:raw.coverUrl,coverUrl:raw.coverUrl,bookUrl:raw.bookUrl,sourceId:tukuComicSource.id,chapters:tukuComicChapters,progress:0,chapter:0});
      return tukuBookCache.get(id);
    }
    function findBook(id) {return books.find(item=>item.id===Number(id))||(typeof id==='string'?tukuBookRecord(id):null);}
    // 章节身份：图库漫画统一用共享数组的 chapterUrl 作稳定 key（与索引无关），文字书用索引字符串。
    function bookChapters(book) {return Array.isArray(book?.chapters)?book.chapters:null;}
    function bookChapterCount(book) {return bookChapters(book)?.length??readingChapters(book);}
    function chapterKey(book,index) {const list=bookChapters(book),item=list?.[index];return item?(item.chapterUrl||item.title||String(index)):String(index);}
    function chapterUrl(book,index) {const item=bookChapters(book)?.[index];return item?.chapterUrl||'';}
    function chapterTitle(book,index) {return bookChapters(book)?.[index]?.title??getChapterTitle(book,index);}
    function chapterIndex(book,value,fallback=0) {
      if(value===undefined||value===null||value==='')return fallback;
      const list=bookChapters(book);
      if(list&&typeof value==='string'){const found=list.findIndex(item=>item.chapterUrl===value||item.title===value);return found>=0?found:Number(value);}
      return Number(value);
    }
    // 有效来源与类型分派：只看来源的 bookSourceType（0 文字排版 / 2 图文流），不看书籍的 imagePage 临时标记。
    function effectiveSourceId(book) {
      if(detailContext?.id===book.id&&detailContext.sourceId)return detailContext.sourceId;
      const info=bookState(book);
      return info.sourceId||book.sourceId||candidateSources(book)[0]?.id||'original';
    }
    function sourceTypeOf(book) {return Number(sourceById(effectiveSourceId(book))?.bookSourceType)||0;}
    function isImageSourceBook(book) {return sourceTypeOf(book)===2;}
    function detailStatusShell() {
      return `<div class="region-status" role="status" aria-live="polite" hidden><span class="region-spinner" aria-hidden="true"></span><span class="region-status-text"></span></div>`;
    }
    function detailOriginText(origin) {return {shelf:'书架',discover:'原书单',search:'搜书结果',sources:'书源',profile:'我的'}[origin]||'来处';}
    function showDetailNotFound(origin) {
      showDialog('书籍详情',detailStatusShell());
      const container=$('#dialog-content');
      setRegionEmpty(container,'找不到这本书');
      const block=findRegionStateBlock(container);
      if(!block)return;
      const note=document.createElement('p');
      note.textContent='它可能已下架，或来自已移除的书源。';
      block.appendChild(note);
      const back=document.createElement('button');
      back.type='button';back.className='button outline';back.setAttribute('data-close','');
      back.textContent=$('#reader').hidden?`返回${detailOriginText(origin)}`:'返回正文';
      block.appendChild(back);
    }
    function showDetailError(message,onRetry) {
      showDialog('书籍详情',detailStatusShell());
      setRegionError($('#dialog-content'),{message,cacheNote:'',onRetry});
    }
    function openDetails(id,options={}) {
      const request={id,options:{...options,origin:options.origin||currentView}};
      options=request.options;
      closeDialog($('#search-dialog'));
      // 查找前先建立详情区状态容器，保留本次请求的编号、来源与来处用于重试和返回
      showDialog('书籍详情',detailStatusShell());
      const container=$('#dialog-content');
      setRegionLoading(container);
      let book;
      try { book=findBook(request.id); }
      catch(error) {
        detailContext=null;
        setRegionError(container,{message:'书籍详情加载失败',cacheNote:'',onRetry:()=>openDetails(request.id,request.options)});
        return;
      }
      if(!book) {
        detailContext=null;
        showDetailNotFound(options.origin);
        return;
      }
      const info=bookState(book),matched=options.candidates?.filter(Boolean)||[],current=info.sourceId||book.sourceId;
      const comic=bookChapters(book)!==null;
      const candidates=comic?(matched.length?matched:[book.sourceId||tukuComicSource.id]):candidateSources(book).map(source=>source.id);
      const sourceId=options.keep?detailContext?.sourceId:inShelf(book)||trialSession?.id===book.id?current:(options.sourceId||matched[0]||candidates[0]);
      detailContext={id:book.id,sourceId:sourceId||'original',candidates,origin:options.origin,scroll:window.scrollY};
      renderDetails();
    }
    function renderDetails() {
      if(!detailContext)return;
      const container=$('#dialog-content');
      try {
        const book=findBook(detailContext.id);
        if(!book){showDetailError('找不到这本书，可能已下架',()=>renderDetails());return;}
        const info=bookState(book),added=inShelf(book),candidateList=candidateSources(book);
        // 类型分流以有效来源的 bookSourceType 为准（2 = 图文流，其余走文字排版）
        const imageMode=Number(sourceById(detailContext.sourceId)?.bookSourceType)===2;
        const sourceIds=[...new Set([detailContext.sourceId,...detailContext.candidates,...candidateList.map(source=>source.id)])].filter(id=>imageMode?Number(sourceById(id)?.bookSourceType)===2:id==='original'||sourceById(id)?.local&&sourceById(id).inventory?.includes(book.id));
        const canSwitch=sourceIds.length>1;
        const sourceOptions=(sourceIds.length?sourceIds:[detailContext.sourceId]).map(id=>`<option value="${escapeHTML(id)}" ${id===detailContext.sourceId?'selected':''}>${escapeHTML(sourceLabel(id))}</option>`).join('');
        const groupValue=detailContext.group||info.group||'未分组';
        const fieldValues={status:book.status||'',author:book.author||'',source:sourceLabel(detailContext.sourceId),latest:book.latest||'',group:groupValue};
        // detailFields 由数据层维护；状态字段独立成行，放在作者之后（已有 status 行时不重复）
        const fields=detailFields.some(field=>field.key==='status')?detailFields:[detailFields[0],{key:'status',label:'状态'},...detailFields.slice(1)].filter(Boolean);
        const fieldHTML=fields.map(field=>{
          const value=fieldValues[field.key]??'';
          const empty=isDetailFieldEmpty({...field,value});
          const label=`<dt>${escapeHTML(field.label)}:</dt>`;
          if(field.key==='source')return `<div>${label}<dd class="detail-source-selector"><select id="detail-source" ${canSwitch?'':'disabled'} aria-label="当前来源">${sourceOptions}</select><button class="text-button" data-action="detail-source-picker" ${canSwitch?'':'disabled'}>换源</button></dd></div>`;
          if(field.key==='group'){
            const groupText=empty?'':`<span>${escapeHTML(value)}</span> `;
            const groupInputValue=empty?'':escapeHTML(value);
            return `<div>${label}<dd>${groupText}<button class="text-button" data-action="detail-group" aria-controls="detail-group-form" aria-expanded="false">设置分组</button><form id="detail-group-form" hidden><label class="sr-only" for="detail-group-name">书籍分组</label><input class="field" id="detail-group-name" maxlength="40" value="${groupInputValue}"><button class="text-button" type="submit">保存分组</button></form></dd></div>`;
          }
          if(field.key==='catalogue'){
            return `<div>${label}<dd><details class="detail-catalogue"><summary>查看目录 <span id="detail-catalogue-count" class="detail-inline-loading">${escapeHTML(stateCopy.loading.region)}</span>${icon('right','small')}</summary><div id="detail-chapters"></div></details></dd></div>`;
          }
          return `<div>${label}<dd>${empty?'':escapeHTML(value)}</dd></div>`;
        }).join('');
        const startHint=imageMode?'从第一话开始，或在目录中挑选章节。':'从第一章开始，或在目录中挑选章节。';
        const progress=info.progress===100?'已读完，故事仍在心里。':info.progress?`读到：${imageMode?chapterTitle(book,info.chapter):`第${chineseNumber(info.chapter+1)}章 · ${chapterTitle(book,info.chapter)}`}　${info.progress}%`:startHint;
        const origin={shelf:'书架',discover:'原书单',search:'搜书结果',sources:'书源',profile:'我的'}[detailContext.origin]||'来处';
        showDialog('书籍详情',`
        <div class="detail-book" data-book-id="${escapeHTML(String(book.id))}" data-book-url="${escapeHTML(String(book.bookUrl||''))}" data-source-type="${imageMode?'2':'0'}"><span class="detail-cover">${coverHTML(book)}</span><div><h3>${escapeHTML(book.title)}</h3>
          <div class="detail-tags"><span class="tag">${escapeHTML(book.genre||'')}</span><span class="tag">${book.complete===false?'连载中':'已完结'}</span></div>
          ${added?`<div class="detail-statline"><span class="added-status">${icon('check')}已在书架</span></div>`:''}
        </div></div>
        <section class="detail-info" aria-labelledby="detail-info-title"><h3 id="detail-info-title">书籍信息</h3><dl>
          ${fieldHTML}
        </dl></section>
        ${canSwitch?`<p class="source-change-note">${detailContext.candidates.length>1?`本次找到 ${detailContext.candidates.length} 个来处。`:''}示例来源共用同一份正文；切换保留当前章节与进度。</p>`:''}
        <p class="detail-intro">${escapeHTML(book.intro||'暂无简介')}</p>
        <p class="detail-progress">${imageMode&&!info.progress?'从第一话开始，或在目录中选择。':progress}</p>
        ${added?`<button class="text-button" data-mark="${book.id}">${info.progress===100?'标为在读':'标为已读完'}</button>`:''}
        <button class="detail-return" data-close>${icon('back','small')}${$('#reader').hidden?`返回${origin}`:'返回正文'}</button>
        <div class="dialog-actions detail-actions"><button class="button outline" data-add-book="${book.id}">${added?'已在书架':'放入书架'}</button><button class="button primary" data-read="${book.id}" data-book-url="${escapeHTML(String(book.bookUrl||''))}" data-from-detail="true">${info.progress>0&&info.progress<100?'继续阅读':'阅读'}${icon('arrow','small')}</button></div>`);
        const removeButton=$('#detail-remove-from-shelf');
        if(removeButton)removeButton.hidden=!added;
        clearRegionStatus(container);
        clearRegionState(container);
        loadDetailCatalogue(book,imageMode);
      } catch(error) {
        showDetailError('详情加载失败',()=>renderDetails());
      }
    }
    function detailChapterRows(book,info) {
      const count=bookChapterCount(book);
      return Array.from({length:count},(_,index)=>`<button data-detail-chapter="${index}" data-detail-chapter-key="${escapeHTML(String(chapterKey(book,index)))}" data-chapter-key="${escapeHTML(String(chapterKey(book,index)))}" data-chapter-url="${escapeHTML(String(chapterUrl(book,index)))}" data-chapter-book="${escapeHTML(String(book.id))}" ${index===info.chapter?'aria-current="true"':''}><span>${String(index+1).padStart(2,'0')}</span>${escapeHTML(chapterTitle(book,index))}</button>`).join('');
    }
    // 详情目录内联加载：先显示加载提示，再填充章节；零章给出空态与目录专属重试并禁用底部「阅读」。
    function loadDetailCatalogue(book,imageMode) {
      const token=++detailCatalogueToken;
      const countNode=$('#detail-catalogue-count'),chaptersNode=$('#detail-chapters');
      if(!countNode||!chaptersNode)return;
      countNode.classList.add('detail-inline-loading');
      countNode.textContent=stateCopy.loading.region;
      chaptersNode.innerHTML=`<div class="detail-inline-loading">${escapeHTML(stateCopy.loading.region)}</div>`;
      requestAnimationFrame(()=>{
        if(token!==detailCatalogueToken)return;
        const countLabel=$('#detail-catalogue-count'),list=$('#detail-chapters');
        if(!countLabel||!list)return;
        try {
          const info=bookState(book),total=bookChapterCount(book);
          countLabel.classList.remove('detail-inline-loading');
          countLabel.textContent=`共 ${total} ${imageMode?'话':'章'}`;
          if(total>0){
            list.innerHTML=detailChapterRows(book,info);
            const readButton=$('#dialog-content [data-read]');
            if(readButton)readButton.disabled=false;
            return;
          }
          list.innerHTML='';
          setRegionEmpty(list,'该源未返回目录');
          const block=findRegionStateBlock(list);
          if(block){
            const note=document.createElement('p');note.textContent='换一个来源，或稍后重试。';block.appendChild(note);
            const retry=document.createElement('button');retry.type='button';retry.className='button outline';retry.textContent=stateCopy.error.regionRetry;
            retry.addEventListener('click',()=>loadDetailCatalogue(book,imageMode));
            block.appendChild(retry);
          }
          const readButton=$('#dialog-content [data-read]');
          if(readButton)readButton.disabled=true;
        } catch(error) {
          countLabel.classList.remove('detail-inline-loading');
          countLabel.textContent=stateCopy.error.region;
          list.innerHTML='';
          setRegionError(list,{message:'目录加载失败',cacheNote:'',onRetry:()=>loadDetailCatalogue(book,imageMode)});
        }
      });
    }
    // Local editions share chapter identifiers; source changes never reset chapter or progress.
    function changeBookSource(id) {
      if(!detailContext)return;const book=findBook(detailContext.id),source=sourceById(id);if(!book)return;
      if(bookChapters(book)!==null){if(Number(source?.bookSourceType)!==2)return;}
      else if(id!=='original'&&(!source?.local||!source.inventory?.includes(book.id)))return;
      detailContext.sourceId=id;
      if(inShelf(book)||trialSession?.id===book.id)rememberBook(book,{sourceId:id});
      renderDetails();toast(`已换到${sourceLabel(id)}，章节与进度已保留`);
    }
    function addBook(id,sourceId) {
      const book=findBook(id);if(!book)return;
      // 书架渲染只认 books 数组；图库漫画演示记录暂不入架（退出阅读时保留阅读记录即可）
      if(!books.includes(book)){toast('图库漫画演示暂不支持加入书架');return;}
      if(inShelf(book)){toast('这本书已经在书架上了');return;}
      const info=bookState(book);
      const group=detailContext?.id===book.id?(detailContext.group??info.group):info.group;
      state.shelf.push(book.id);state.bookState[book.id]={...info,group,sourceId:sourceId||detailContext?.sourceId||info.sourceId||candidateSources(book)[0]?.id,lastRead:Date.now()};
      if(trialSession?.id===book.id){state.bookmarks[book.id]=[...trialSession.bookmarks];state.lastBook=book.id;trialSession=null;}
      save();renderBooks();syncReaderAdd();if($('#main-dialog').open&&$('#dialog-title').textContent==='书籍详情')renderDetails();toast('已放入书架，阅读进度一并保留');
    }
    function syncReaderAdd() {const hidden=inShelf(currentBook);$('#reader-add').hidden=hidden;$('#reader-add-footer').hidden=hidden;}
    function contentsChapterRows(chapters) {
      return chapters.map(index=>`<button class="chapter-row ${index===currentChapter?'active':''}" data-chapter="${index}" data-chapter-key="${escapeHTML(String(chapterKey(currentBook,index)))}" data-chapter-url="${escapeHTML(String(chapterUrl(currentBook,index)))}" ${index===currentChapter?'aria-current="true"':''}><span>${String(index+1).padStart(2,'0')}</span><span>${escapeHTML(chapterTitle(currentBook,index))}</span>${index===currentChapter?icon('source'):''}</button>`).join('');
    }
    function renderContents() {
      $$('.contents-tabs button').forEach(button=>{const active=button.dataset.catalogue===catalogueTab;button.classList.toggle('active',active);button.setAttribute('aria-pressed',String(active));});
      const token=++contentsRenderToken,list=$('#chapter-list');
      if(!list)return;
      if(catalogueTab==='chapters'){
        // 目录按当前标签原位展示加载 → 章节 / 空目录 / 失败重试，失败只影响目录列表，不阻塞抽屉其他操作
        list.innerHTML=`<div class="region-status" role="status" aria-live="polite"><span class="region-spinner" aria-hidden="true"></span><span class="region-status-text">${escapeHTML(stateCopy.loading.region)}</span></div>`;
        requestAnimationFrame(()=>{
          if(token!==contentsRenderToken)return;
          try {
            const total=bookChapterCount(currentBook);
            if(total<=0){
              list.innerHTML='';
              setRegionEmpty(list,'该源未返回目录');
              const block=findRegionStateBlock(list);
              if(block){
                const note=document.createElement('p');note.textContent='换一个来源，或稍后重试。';block.appendChild(note);
                const retry=document.createElement('button');retry.type='button';retry.className='button outline';retry.textContent=stateCopy.error.regionRetry;
                retry.addEventListener('click',()=>renderContents());
                block.appendChild(retry);
              }
              return;
            }
            list.innerHTML=contentsChapterRows(Array.from({length:total},(_,index)=>index));
            requestAnimationFrame(()=>$('.chapter-row.active')?.scrollIntoView({block:'center'}));
          } catch(error) {
            list.innerHTML='';
            setRegionError(list,{message:'目录加载失败',cacheNote:'',onRetry:()=>renderContents()});
          }
        });
        return;
      }
      try {
        const total=bookChapterCount(currentBook),bookmarks=currentBookmarks().filter(index=>index<total);
        list.innerHTML=bookmarks.length?contentsChapterRows(bookmarks):`<div class="empty"><h3>记下喜欢的这一页</h3><p>阅读时轻点右上角的书签，就能在这里找到。</p></div>`;
      } catch(error) {
        list.innerHTML='';
        setRegionError(list,{message:'目录加载失败',cacheNote:'',onRetry:()=>renderContents()});
      }
    }
    function openContents() {catalogueTab='chapters';openDialog('#contents-dialog');renderContents();}
    function removeBookFromShelf(id) {
      const book=findBook(id);if(!book)return;
      if(!inShelf(book)){toast('这本书不在书架上');return;}
      state.shelf=state.shelf.filter(bookId=>bookId!==book.id);
      save();renderBooks();syncReaderAdd();
      if($('#main-dialog').open&&$('#dialog-title').textContent==='书籍详情')renderDetails();
      toast('已移出书架');
    }
    const detailRemoveButton=$('#detail-remove-from-shelf');
    if(detailRemoveButton){
      detailRemoveButton.addEventListener('click',()=>{if(detailContext)removeBookFromShelf(detailContext.id);});
      $('#main-dialog').addEventListener('close',()=>{detailRemoveButton.hidden=true;});
    }
