'use strict';

    const tukuBookCache=new Map();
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
    function openDetails(id,options={}) {
      const book=findBook(id);if(!book)return;
      closeDialog($('#search-dialog'));
      const info=bookState(book),matched=options.candidates?.filter(Boolean)||[],current=info.sourceId||book.sourceId;
      const comic=bookChapters(book)!==null;
      const candidates=comic?(matched.length?matched:[book.sourceId||tukuComicSource.id]):candidateSources(book).map(source=>source.id);
      const sourceId=options.keep?detailContext?.sourceId:inShelf(book)||trialSession?.id===book.id?current:(options.sourceId||matched[0]||candidates[0]);
      detailContext={id:book.id,sourceId:sourceId||'original',candidates,origin:options.origin||currentView,scroll:window.scrollY};
      renderDetails();
    }
    function renderDetails() {
      if(!detailContext)return;const book=findBook(detailContext.id);if(!book)return;
      const info=bookState(book),added=inShelf(book),candidateList=candidateSources(book);
      // 类型分流以有效来源的 bookSourceType 为准（2 = 图文流，其余走文字排版）
      const imageMode=Number(sourceById(detailContext.sourceId)?.bookSourceType)===2;
      const sourceIds=[...new Set([detailContext.sourceId,...detailContext.candidates,...candidateList.map(source=>source.id)])].filter(id=>imageMode?Number(sourceById(id)?.bookSourceType)===2:id==='original'||sourceById(id)?.local&&sourceById(id).inventory?.includes(book.id));
      const canSwitch=sourceIds.length>1,chapterCount=bookChapterCount(book);
      const catalogueCount=`共 ${chapterCount} ${imageMode?'话':'章'}`;
      const catalogue=Array.from({length:chapterCount},(_,index)=>`<button data-detail-chapter="${index}" data-detail-chapter-key="${escapeHTML(String(chapterKey(book,index)))}" data-chapter-key="${escapeHTML(String(chapterKey(book,index)))}" data-chapter-url="${escapeHTML(String(chapterUrl(book,index)))}" data-chapter-book="${escapeHTML(String(book.id))}" ${index===info.chapter?'aria-current="true"':''}><span>${String(index+1).padStart(2,'0')}</span>${escapeHTML(chapterTitle(book,index))}</button>`).join('');
      const sourceOptions=(sourceIds.length?sourceIds:[detailContext.sourceId]).map(id=>`<option value="${escapeHTML(id)}" ${id===detailContext.sourceId?'selected':''}>${escapeHTML(sourceLabel(id))}</option>`).join('');
      const groupValue=detailContext.group||info.group||'未分组';
      const fieldValues={status:book.status||'',author:book.author||'',source:sourceLabel(detailContext.sourceId),latest:book.latest||'',group:groupValue,catalogue:catalogueCount};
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
          return `<div>${label}<dd><details class="detail-catalogue"><summary>查看目录 <span id="detail-catalogue-count">${catalogueCount}</span>${icon('right','small')}</summary><div id="detail-chapters">${catalogue}</div></details></dd></div>`;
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
    function renderContents() {
      $$('.contents-tabs button').forEach(button=>{const active=button.dataset.catalogue===catalogueTab;button.classList.toggle('active',active);button.setAttribute('aria-pressed',String(active));});
      const total=bookChapterCount(currentBook);
      const chapters=catalogueTab==='chapters'?Array.from({length:total},(_,index)=>index):currentBookmarks().filter(index=>index<total);
      $('#chapter-list').innerHTML=chapters.length?chapters.map(index=>`<button class="chapter-row ${index===currentChapter?'active':''}" data-chapter="${index}" data-chapter-key="${escapeHTML(String(chapterKey(currentBook,index)))}" data-chapter-url="${escapeHTML(String(chapterUrl(currentBook,index)))}" ${index===currentChapter?'aria-current="true"':''}><span>${String(index+1).padStart(2,'0')}</span><span>${escapeHTML(chapterTitle(currentBook,index))}</span>${index===currentChapter?icon('source'):''}</button>`).join(''):`<div class="empty"><h3>记下喜欢的这一页</h3><p>阅读时轻点右上角的书签，就能在这里找到。</p></div>`;
    }
    function openContents() {catalogueTab='chapters';renderContents();openDialog('#contents-dialog');requestAnimationFrame(()=>$('.chapter-row.active')?.scrollIntoView({block:'center'}));}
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
