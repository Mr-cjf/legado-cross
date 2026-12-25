'use strict';

    function toast(message) { const node=$('#toast'); clearTimeout(toastTimer); node.textContent=message; node.classList.add('visible'); toastTimer=setTimeout(()=>node.classList.remove('visible'),2800); }
    function syncLocks() { document.body.style.overflow=(!$('#reader').hidden || $$('dialog[open]').length)?'hidden':''; }
    function openDialog(id) { const dialog=$(id); if(!dialog.open)dialog.showModal(); syncLocks(); return dialog; }
    function closeDialog(dialog) { if(dialog?.open)dialog.close(); syncLocks(); }
    function closeAllDialogs() { $$('dialog[open]').forEach(dialog=>dialog.close()); syncLocks(); }
    function showDialog(title,html) { const node=$('#main-dialog'); node.dataset.mode='dialog'; node.removeAttribute('data-source-id'); node.removeAttribute('data-stage'); $('#dialog-title').textContent=title; $('#dialog-content').innerHTML=html; const removeButton=$('#detail-remove-from-shelf'); if(removeButton)removeButton.hidden=true; if(!node.open)openDialog('#main-dialog'); return node; }
    function go(view,options={}) {
      if(!['shelf','discover','search','sources','assistant','profile'].includes(view))return;
      viewScroll[currentView]=window.scrollY;closeAllDialogs();currentView=view;
      const names={shelf:['书架','故事在这里，等你翻开。'],discover:['发现','循着书香，遇见下一本。'],search:['搜书','一本书，也许有不止一个来处。'],sources:['书源','每个故事，都有它的来处。'],assistant:['AI 助手','与文字相伴，也与灵感同行。'],profile:['我的','读书的日子，慢慢记下来。']};
      $$('.view').forEach(node=>node.hidden=node.id!==`view-${view}`);
      $$('.nav-item,.bottom-nav button').forEach(node=>{ const active=node.dataset.nav===view; node.classList.toggle('active',active); if(active)node.setAttribute('aria-current','page');else node.removeAttribute('aria-current'); });
      $('#page-title').textContent=names[view][0]; $('#page-caption').textContent=names[view][1]; $('#mobile-title').textContent=view==='shelf'?'墨读':names[view][0];
      document.documentElement.dataset.view=view;
      if(view==='shelf')renderBooks();if(view==='discover')renderDiscovery();if(view==='search')renderBookSearch();if(view==='sources')renderSources();
      if(!options.noHash&&location.hash!==`#${view}`)history.pushState(null,'',`#${view}`);
      requestAnimationFrame(()=>window.scrollTo({top:options.top??viewScroll[view]??0,behavior:'instant'}));
    }
    function renderBooks() {
      const library=shelfBooks(),counts={all:library.length,reading:library.filter(book=>{const p=bookState(book).progress;return p>0&&p<100;}).length,finished:library.filter(book=>bookState(book).progress===100).length};
      $('#nav-book-count').textContent=library.length;
      Object.entries(counts).forEach(([key,value])=>{$(`#count-${key}`).textContent=value;});
      $$('.filter[data-filter]').forEach(node=>{const active=node.dataset.filter===state.filter;node.classList.toggle('active',active);node.setAttribute('aria-pressed',String(active));});
      let visible=library.filter(book=>state.filter==='all'||(state.filter==='finished'?bookState(book).progress===100:bookState(book).progress>0&&bookState(book).progress<100));
      if(state.sort==='title')visible.sort((a,b)=>a.title.localeCompare(b.title,'zh-CN'));
      else if(state.sort==='progress')visible.sort((a,b)=>bookState(b).progress-bookState(a).progress);
      else visible.sort((a,b)=>(bookState(b).lastRead||0)-(bookState(a).lastRead||0));
      $('#book-grid').classList.toggle('list',state.layout==='list');
      $('#book-grid').innerHTML=visible.map(book=>{const progress=bookState(book).progress;return `<div class="book"><button class="book-read" data-read="${book.id}" aria-label="阅读《${book.title}》，${book.author}">${coverHTML(book)}<span class="book-title">${book.title}</span><span class="book-author">${book.author}</span><span class="book-meta"><span>${progress===100?'已读完':progress===0?'未开始':`已读 ${progress}%`}</span><span class="progress-track"><span style="width:${progress}%"></span></span></span></button><button class="book-more" data-detail="${book.id}" aria-label="查看《${book.title}》详情" title="书籍详情">${icon('more')}</button></div>`;}).join('');
      const shelfEmpty=library.length===0;
      $('#shelf-empty').hidden=!shelfEmpty;
      $('#shelf-filter-empty').hidden=shelfEmpty||visible.length>0;
      const toggle=$('#layout-toggle'); toggle.innerHTML=icon(state.layout==='grid'?'list':'grid'); toggle.setAttribute('aria-label',state.layout==='grid'?'切换列表视图':'切换网格视图'); toggle.title=toggle.getAttribute('aria-label');
      const last=library.find(book=>book.id===Number(state.lastBook))||library[0];
      $('#continue-card').hidden=!last;
      if(last){const lastState=bookState(last);
      $('#continue-title').textContent=last.title;
      $('#continue-chapter').textContent=`${last.author} · 第${chineseNumber(lastState.chapter+1)}章 ${getChapterTitle(last,lastState.chapter)}`;
      $('#continue-percent').textContent=`已读 ${lastState.progress}%`; $('#continue-track').style.width=`${lastState.progress}%`;}
    }

    // ===== 区域状态控制（加载环 / 空态 / 失败态）。03–10 共用接口，只在此处声明一次 =====

    // 初始空闲：加载环默认隐藏，显隐只由本组函数控制
    $$('.region-status').forEach(node=>{ node.hidden=true; });

    // 在 container 内找 .region-status；container 自身是加载环时直接返回它。
    // index 用于同一容器内有多个加载环（#view-sources 的列表与导入区两处），默认取第一个。
    function findRegionStatus(container, index = 0) {
      if (!container) return null;
      if (container.classList?.contains('region-status')) return index === 0 ? container : null;
      if (index === 0) return container.querySelector('.region-status');
      return container.querySelectorAll('.region-status')[index] || null;
    }

    function setRegionLoading(container, index = 0) {
      if (!container) return;
      const status = findRegionStatus(container, index);
      if (status) {
        status.hidden = false;
        const text = status.querySelector('.region-status-text');
        if (text) text.textContent = stateCopy.loading.region;
      }
      container.setAttribute('aria-busy', 'true');
    }

    function clearRegionStatus(container, index = 0) {
      if (!container) return;
      const status = findRegionStatus(container, index);
      if (status) {
        status.hidden = true;
        const text = status.querySelector('.region-status-text');
        if (text) text.textContent = '';
      }
      container.removeAttribute('aria-busy');
    }

    // 内部：本组函数渲染出的状态块（空态 .region-empty / 失败态 .region-error）紧跟对应 .region-status 之后；
    // 容器内没有加载环时退回容器内已有状态块，否则追加到容器末尾。
    function findRegionStateBlock(container, index = 0) {
      if (!container) return null;
      const status = findRegionStatus(container, index);
      if (status) {
        const sibling = status.nextElementSibling;
        return sibling && sibling.classList.contains('empty-state') && (sibling.classList.contains('region-error') || sibling.classList.contains('region-empty')) ? sibling : null;
      }
      return container.querySelector('.empty-state.region-error, .empty-state.region-empty');
    }

    function ensureRegionStateBlock(container, kind, index = 0) {
      let block = findRegionStateBlock(container, index);
      if (!block) {
        block = document.createElement('div');
        const status = findRegionStatus(container, index);
        if (status) status.after(block); else container.appendChild(block);
      }
      block.className = `empty-state ${kind}`;
      block.textContent = '';
      return block;
    }

    function setRegionEmpty(container, message = stateCopy.empty.discover, index = 0) {
      if (!container) return;
      clearRegionStatus(container, index);
      const block = ensureRegionStateBlock(container, 'region-empty', index);
      block.removeAttribute('role');
      const title = document.createElement('h3');
      title.textContent = message;
      block.appendChild(title);
    }

    function setRegionError(container, options = {}, index = 0) {
      if (!container) return;
      const { message = stateCopy.error.region, cacheNote = stateCopy.error.regionCacheNote, onRetry } = options || {};
      clearRegionStatus(container, index);
      const block = ensureRegionStateBlock(container, 'region-error', index);
      block.setAttribute('role', 'alert');
      const title = document.createElement('h3');
      title.textContent = message || stateCopy.error.region;
      block.appendChild(title);
      if (cacheNote) {
        const note = document.createElement('p');
        note.textContent = cacheNote;
        block.appendChild(note);
      }
      const retry = document.createElement('button');
      retry.type = 'button';
      retry.className = 'button outline region-retry';
      retry.textContent = stateCopy.error.regionRetry;
      if (typeof onRetry === 'function') retry.addEventListener('click', onRetry);
      block.appendChild(retry);
    }

    function clearRegionState(container, index = 0) {
      if (!container) return;
      const block = findRegionStateBlock(container, index);
      if (block) block.remove();
    }

    function isRegionBusy(container) {
      return container?.getAttribute?.('aria-busy') === 'true';
    }
