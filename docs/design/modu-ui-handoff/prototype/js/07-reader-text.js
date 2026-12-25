'use strict';

    function chineseNumber(number) {const digits='零一二三四五六七八九';return number<10?digits[number]:number===10?'十':number<20?'十'+digits[number%10]:digits[Math.floor(number/10)]+'十'+(number%10?digits[number%10]:'');}
    function getChapterTitle(book,index) {
      if(bookChapters(book))return chapterTitle(book,index)||'';
      if(book.imagePage)return '第1卷';
      if(extraStories[book.id])return extraStories[book.id][index]?.title||extraStories[book.id][0].title;
      if(book.id===1)return chapterTitles[index]||chapterTitles[0];
      const special={2:['暮鼓与夜雨','灯铺来客','无人的坊门','纸上的长街','雨中寻灯','月照朱檐'],3:['山路初晴','溪水向北','茶铺无名','一杯春山','风过竹林','听雨的人'],4:['来自远星的潮汐','声音档案室','微光的坐标','第八遍回声','最后的观测者','航线之外'],5:['迟来的春天','花店开门','一袋点心','檐下听雨','新叶与旧事','晴天以前'],6:['第一场雪','山站来信','黎明的风向','炉火与旧钢笔','无线电里的笑声','雪峰初见'],7:['旧巷的灯','纸上的句子','蓝色印章','书架尽头','周四的客人','最后一页']};
      return special[book.id][index%special[book.id].length];
    }
    function applyReadingStyle() {
      document.documentElement.style.setProperty('--reader-size',state.settings.size+'px');
      document.documentElement.style.setProperty('--reader-line',state.settings.line);
      $('#reader').dataset.paper=state.settings.paper;
      $('#prose').style.fontFamily=state.settings.font==='sans'?'var(--sans)':'var(--serif)';
      $('#font-size-output').value=state.settings.size;$('#font-smaller').disabled=state.settings.size<=16;$('#font-larger').disabled=state.settings.size>=30;
      $('#line-height').value=state.settings.line;$('#line-height-output').value=Number(state.settings.line.toFixed(2));
      $$('[data-paper-choice]').forEach(button=>{const active=button.dataset.paperChoice===state.settings.paper;button.classList.toggle('active',active);button.setAttribute('aria-pressed',String(active));});
      $$('[data-font]').forEach(button=>{const active=button.dataset.font===state.settings.font;button.classList.toggle('active',active);button.setAttribute('aria-pressed',String(active));});
    }
    function openStyle() {applyReadingStyle();openDialog('#style-dialog');}
    // 返程快照：图库漫画（bookSourceType 2）退出后回到来处的分类/搜索/页码；文字阅读沿用原 view/scroll/detail 语义。
    function captureReaderOrigin(book) {
      return {view:currentView,scroll:window.scrollY,sourceId:effectiveSourceId(book),discover:structuredClone(discovery),search:structuredClone(search)};
    }
    function restoreReaderOrigin(origin) {
      if(origin.discover)Object.assign(discovery,origin.discover);
      if(origin.search)Object.assign(search,origin.search);
      history.replaceState(null,'',`#${origin.view}`);
      go(origin.view,{noHash:true,top:origin.scroll});
    }
    function openReader(id,chapter) {
      const book=findBook(id)||books[0];
      if($('#reader').hidden){readerOrigin=document.activeElement;readerReturn={view:currentView,scroll:window.scrollY,detail:$('#main-dialog').open&&$('#dialog-title').textContent==='书籍详情'&&detailContext?.id===book.id?structuredClone(detailContext):null,origin:captureReaderOrigin(book)};}
      // 类型分流：只看有效来源的 bookSourceType（2 图文流 / 其余文字排版）
      const imageMode=isImageSourceBook(book),total=bookChapterCount(book);
      const explicit=chapter!==undefined&&chapter!==null&&chapter!=='';
      if(!inShelf(book)&&trialSession?.id!==book.id)trialSession={id:book.id,info:{progress:0,chapter:0,scrollRatio:0,sourceId:detailContext?.id===book.id?detailContext.sourceId:imageMode?effectiveSourceId(book):candidateSources(book)[0]?.id},bookmarks:[]};
      closeAllDialogs();currentBook=book;currentChapter=explicit?chapterIndex(book,chapter,0):bookState(book).chapter;
      currentChapter=Math.max(0,Math.min(total-1,currentChapter));if(inShelf(book))state.lastBook=book.id;
      if(explicit)rememberBook(book,{chapter:currentChapter,scrollRatio:0,progress:imageMode?0.1:Math.max(1,Math.round(currentChapter/total*100))});
      const info=bookState(book);rememberBook(book,{lastRead:Date.now(),progress:info.progress||(imageMode?0.1:1)});
      $('#reader').hidden=false;$('#reader').dataset.mode=imageMode?'image':'text';$('#image-reader').hidden=!imageMode;$('#reader').dataset.bookUrl=book.bookUrl||'';
      $('#reader').classList.remove('controls-hidden');$('#app-shell').inert=true;applyReadingStyle();
      if(imageMode)renderImageChapter();else renderChapter();
      syncReaderAdd();syncLocks();
      if(location.hash!=='#reader')history.pushState({reader:true},'','#reader');
      if(!imageMode)$('#exit-reader').focus({preventScroll:true});
    }
    function exitReader() {
      if($('#reader').hidden||exitPending)return;storeReaderPosition();
      if(!inShelf(currentBook)){exitPending=true;if(location.hash!=='#reader')history.replaceState(null,'','#reader');showDialog('把这本书留在书架？',`<div class="exit-book-preview"><span>${coverHTML(currentBook)}</span><div><strong>${currentBook.title}</strong><p>${$('#reader').dataset.mode==='image'?getChapterTitle(currentBook,currentChapter):`第${chineseNumber(currentChapter+1)}章 · ${getChapterTitle(currentBook,currentChapter)}`}</p><small>已读 ${bookState(currentBook).progress}%</small></div></div><p class="dialog-intro">加入书架后，会保留这次阅读的章节、进度和来源。也可以直接返回，给下一次相遇留一点空白。</p><div class="dialog-actions"><button class="button outline" data-action="discard-trial">暂不加入，返回</button><button class="button primary" data-action="add-trial-exit">加入并返回</button></div><button class="detail-return" data-action="resume-trial">${icon('back','small')}再读一会儿</button>`);return;}
      finishExitReader();
    }
    // Restore the exact originating list/detail; declining clears only the temporary session.
    function finishExitReader() {
      const destination=readerReturn||{view:'shelf',scroll:0,detail:null};clearTimeout(progressTimer);exitPending=false;
      $('#reader').hidden=true;$('#app-shell').inert=false;closeAllDialogs();trialSession=null;syncLocks();renderBooks();
      const imageOrigin=destination.origin&&Number(sourceById(destination.origin.sourceId)?.bookSourceType)===2?destination.origin:null;
      if(imageOrigin)restoreReaderOrigin(imageOrigin);
      else {history.replaceState(null,'',`#${destination.view}`);go(destination.view,{noHash:true,top:destination.scroll});}
      if(destination.detail){detailContext=destination.detail;const restoredBook=findBook(destination.detail.id);if(restoredBook&&inShelf(restoredBook))detailContext.sourceId=bookState(restoredBook).sourceId||detailContext.sourceId;renderDetails();}
      else if(readerOrigin?.isConnected)readerOrigin.focus({preventScroll:true});
    }
    // 状态宿主：#text-reader-status（与 #prose 同级、同在 #reading-article 内）；缺失时退回 #reading-article。正文仍写 #prose。
    function textReaderRegion() { return $('#text-reader-status')||$('#reading-article'); }
    function textReaderStatus() { return typeof findRegionStatus==='function'?findRegionStatus(textReaderRegion()):null; }
    // kind: 'loading' | 'empty' | 'error' | 'clear'。接口来自 02-nav.js，缺失或容器无 .region-status 时静默跳过。
    function showTextReaderState(kind) {
      const container=textReaderRegion();
      if(kind==='loading'){ if(textReaderStatus()&&typeof setRegionLoading==='function')setRegionLoading(container,0); return; }
      if(kind==='empty'){ if(typeof setRegionEmpty==='function')setRegionEmpty(container,'本节暂无正文',0); return; }
      if(kind==='error'){ if(typeof setRegionError==='function')setRegionError(container,{message:stateCopy.error.region,cacheNote:'',onRetry:renderChapter},0); return; }
      if(typeof clearRegionStatus==='function')clearRegionStatus(container,0);
      if(typeof clearRegionState==='function')clearRegionState(container,0);
    }
    let textReaderRenderToken=0;
    function renderChapter() {
      const token=++textReaderRenderToken;
      const book=currentBook, chapter=currentChapter;
      $('#chapter-kicker').textContent=`第${chineseNumber(chapter+1)}章`;
      $('#chapter-heading').textContent=getChapterTitle(book,chapter);
      $('#reader-book-title').textContent=`${book.title} · ${book.author}`;
      $('#reader-status-title').textContent=book.title;
      const host=textReaderRegion();
      if(typeof clearRegionState==='function')clearRegionState(host,0);
      showTextReaderState('loading');
      const commit=()=>{
        if(token!==textReaderRenderToken)return;
        if($('#reader').hidden||$('#reader').dataset.mode!=='text'||book!==currentBook||chapter!==currentChapter)return;
        let paragraphs, chapterFailed=false;
        try{paragraphs=extraStories[book.id]?.[chapter]?.paragraphs||(book.id===1?(chapter===11?proseByBook[1]:harborChapters[chapter]):(shortStoryPassages[book.id][chapter]||proseByBook[book.id]));}catch(error){chapterFailed=true;}
        if(chapterFailed){$('#prose').innerHTML='';showTextReaderState('error');}
        else if(!paragraphs||!paragraphs.length){$('#prose').innerHTML='';showTextReaderState('empty');}
        else{showTextReaderState('clear');$('#prose').innerHTML=paragraphs.map(text=>`<p>${escapeHTML(text)}</p>`).join('');}
        const total=bookChapterCount(book);
        $('#contents-meta').textContent=`${book.title} · 共 ${total} 章`;
        $('#chapter-progress').max=total;$('#chapter-progress').value=chapter+1;$('#chapter-progress-label').textContent=`第 ${chapter+1} / ${total} 章`;
        $('#previous-chapter').disabled=chapter===0;$('#next-chapter').disabled=chapter===total-1;
        $('#reader-status-progress').textContent=bookState(book).progress+'%';
        suppressProgress=true;readerMoved=false;
        $('#reading-scroll').scrollTop=0;renderBookmark();
        rememberBook(book,{chapter});
        const savedRatio=bookState(book).scrollRatio||0;
        requestAnimationFrame(()=>{const scroller=$('#reading-scroll');scroller.scrollTop=Math.max(0,scroller.scrollHeight-scroller.clientHeight)*savedRatio;requestAnimationFrame(()=>suppressProgress=false);});
      };
      if(typeof requestAnimationFrame==='function')requestAnimationFrame(commit);else setTimeout(commit,0);
    }
    function storeReaderPosition() {
      if($('#reader').hidden||$('#reader').dataset.mode==='image'||suppressProgress||!readerMoved)return;
      const scroller=$('#reading-scroll'),distance=scroller.scrollHeight-scroller.clientHeight,ratio=distance>0?Math.max(0,Math.min(1,scroller.scrollTop/distance)):0;
      const progress=Math.max(1,Math.min(100,Math.round((currentChapter+ratio)/bookChapterCount(currentBook)*100)));
      rememberBook(currentBook,{chapter:currentChapter,scrollRatio:ratio,progress});
      $('#reader-status-progress').textContent=progress+'%';
    }
    function setChapter(index) {
      if($('#reader').dataset.mode==='image')return;
      const total=bookChapterCount(currentBook);
      currentChapter=Math.max(0,Math.min(total-1,Number(index)));
      rememberBook(currentBook,{chapter:currentChapter,scrollRatio:0,progress:Math.round((currentChapter+.5)/total*100)||1});
      renderChapter();
    }
    const currentBookmarks = () => trialSession?.id===currentBook.id?trialSession.bookmarks:state.bookmarks[currentBook.id]||[];
    function renderBookmark() {const active=currentBookmarks().includes(currentChapter),button=$('#bookmark-button');button.classList.toggle('bookmark-on',active);button.setAttribute('aria-pressed',String(active));button.setAttribute('aria-label',active?'移除本章书签':'添加本章书签');button.title=button.getAttribute('aria-label');}
    function toggleBookmark() {const existing=currentBookmarks(),active=existing.includes(currentChapter),next=active?existing.filter(chapter=>chapter!==currentChapter):[...existing,currentChapter].sort((a,b)=>a-b);if(trialSession?.id===currentBook.id)trialSession.bookmarks=next;else{state.bookmarks[currentBook.id]=next;save();}renderBookmark();toast(active?'已移除本章书签':'已将这一章收进书签');}
