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
      $$('.nav-item').forEach(node=>{ const active=node.dataset.nav===view; node.classList.toggle('active',active); if(active)node.setAttribute('aria-current','page');else node.removeAttribute('aria-current'); });
      $('#page-title').textContent=names[view][0]; $('#page-caption').textContent=names[view][1]; $('#mobile-title').textContent=view==='shelf'?'墨读':names[view][0];
      document.documentElement.dataset.view=view;
      if(view==='shelf')renderBooks();if(view==='discover')renderDiscovery();if(view==='search')renderBookSearch();if(view==='sources')renderSources();
      if(!options.noHash&&location.hash!==`#${view}`)history.pushState(null,'',`#${view}`);
      requestAnimationFrame(()=>window.scrollTo({top:options.top??viewScroll[view]??0,behavior:'instant'}));
    }

    // ===== 侧边栏与左右手（C1）：只改布局状态，不调用 go()，当前视图、分组与滚动位置保持不变 =====
    // DOM 契约（供 HTML/CSS 任务对接）：html 上 data-hand="left|right"、data-side="同值"、data-sidebar="expanded|collapsed"；
    // 收展键 #sidebar-toggle（兼容 [data-action="sidebar-toggle"] 与设计稿 #fold），遮罩 #sidebar-veil，
    // 手别按钮 button[data-hand="left|right"]，整行切换 [data-action="toggle-hand"]，可见标签钩子 [data-sidebar-label]。
    const sidebarPhone = window.matchMedia('(max-width:599px)');
    const sidebarDesktop = window.matchMedia('(min-width:1200px)');
    const sidebarToggleSelector = '#sidebar-toggle,[data-action="sidebar-toggle"],#fold';
    const sidebarToggleButton = () => $(sidebarToggleSelector);
    let sidebarHand = getHand();
    let sidebarExpanded = sidebarDesktop.matches;
    let sidebarDrag = null, sidebarBlockClick = false, sidebarClickTimer = 0;
    // 手别只改数据与 DOM 属性：不动 .nav-item 的 active / aria-current，也不重走路由。
    function applySidebarHand() {
      const root = document.documentElement;
      root.dataset.hand = sidebarHand;
      root.dataset.side = sidebarHand;
      $$('button[data-hand]').forEach(button => {
        const active = button.dataset.hand === sidebarHand;
        button.setAttribute('aria-pressed', String(active));
        button.classList.toggle('active', active);
      });
      const handState = $('#hand-state');
      if (handState) handState.textContent = sidebarHand === 'right' ? '右手模式' : '左手模式';
    }
    function applySidebarLayout() {
      const root = document.documentElement;
      root.dataset.sidebar = sidebarExpanded ? 'expanded' : 'collapsed';
      const phoneOpen = sidebarExpanded && sidebarPhone.matches;
      const main = $('#main-content');
      if (main) { const focused = main.contains(document.activeElement); main.inert = phoneOpen; if (phoneOpen && focused) sidebarToggleButton()?.focus({ preventScroll: true }); }
      const label = sidebarExpanded ? '收起侧边栏' : '展开侧边栏';
      $$(sidebarToggleSelector).forEach(button => {
        button.setAttribute('aria-expanded', String(sidebarExpanded));
        button.setAttribute('aria-label', label);
        button.title = label;
        const caption = button.querySelector('[data-sidebar-label],.label');
        if (caption) caption.textContent = label;
      });
    }
    function setSidebarExpanded(value) { const next = !!value; if (next === sidebarExpanded) return; closeSidebarFlyout(); sidebarExpanded = next; applySidebarLayout(); }
    function toggleSidebar() { setSidebarExpanded(!sidebarExpanded); }
    function setSidebarHand(hand) { const next = hand === 'right' ? 'right' : 'left'; if (next === sidebarHand) return; sidebarHand = next; setHand(next); closeSidebarFlyout(); applySidebarHand(); }
    // 跨断点使用新宽度的初始形态（手机与平板收起、桌面展开），保留当前视图与分组。
    function syncSidebarForViewport() { sidebarExpanded = sidebarDesktop.matches; closeSidebarFlyout(); applySidebarLayout(); }
    // ===== 悬浮子菜单（C3）：停留 140ms 打开，跨区 220ms 容错，离开两区 260ms 后关闭 =====
    // 透明热区由 CSS 的 --bridge 覆盖侧栏内边距、分隔线与 10px 间隙，鼠标从一级移向子菜单不消失。
    const sidebarFlyout = $('#sidebar-flyout');
    const sidebarGroups = {
      shelf: [['all', '全部'], ['reading', '在读'], ['finished', '已读完']],
      discover: [['catalog', '编辑精选'], ['new', '新书'], ['short', '短篇']],
      sources: [['all', '全部书源'], ['enabled', '已启用'], ['disabled', '已停用']],
      assistant: [['all', '近期对话'], ['starred', '已收藏']],
      profile: [['nav', '导航设置'], ['theme', '外观']],
    };
    const sidebarGroupPicks = {};
    let flyoutView = '', sidebarFlyoutOpenTimer = 0, sidebarFlyoutCloseTimer = 0;
    const sidebarCurrentView = () => document.documentElement.dataset.view || 'shelf';
    function keepSidebarFlyout() {
      clearTimeout(sidebarFlyoutOpenTimer); clearTimeout(sidebarFlyoutCloseTimer);
    }
    function leaveSidebarFlyout() {
      keepSidebarFlyout();
      if (flyoutView && !sidebarFlyout.contains(document.activeElement)) sidebarFlyoutCloseTimer = setTimeout(closeSidebarFlyout, 260);
    }
    function closeSidebarFlyout() {
      keepSidebarFlyout();
      if (!flyoutView) return;
      const previous = $(`.nav-item[data-nav="${flyoutView}"]`);
      if (previous) previous.setAttribute('aria-expanded', 'false');
      flyoutView = '';
      if (sidebarFlyout) sidebarFlyout.hidden = true;
    }
    function openSidebarFlyout(view, focus = false) {
      const groups = sidebarGroups[view];
      if (!sidebarFlyout || !groups || $('dialog[open]') || !$('#reader').hidden) return;
      if (sidebarPhone.matches && sidebarExpanded) setSidebarExpanded(false);
      closeSidebarFlyout();
      if (typeof searchSuggest !== 'undefined') searchSuggest?.close();
      if (typeof closeSourceMenu === 'function' && $('#source-menu:not([hidden])')) closeSourceMenu(false);
      const button = $(`.nav-item[data-nav="${view}"]`);
      if (!button) return;
      flyoutView = view;
      button.setAttribute('aria-expanded', 'true');
      sidebarFlyout.setAttribute('aria-label', `${button.getAttribute('aria-label') || view}分组`);
      const current = view === 'shelf' ? state.filter : (sidebarGroupPicks[view] || groups[0][0]);
      sidebarFlyout.innerHTML = `<div><strong>${button.getAttribute('aria-label') || view}</strong>${groups.map(([value, label]) => `<button type="button" data-sidebar-group="${value}" ${value === current ? 'aria-current="true"' : ''}>${label}${value === current ? icon('check', 'small') : ''}</button>`).join('')}</div>`;
      sidebarFlyout.hidden = false;
      const top = button.getBoundingClientRect().top;
      sidebarFlyout.style.top = `${Math.max(8, Math.min(top - 12, window.innerHeight - sidebarFlyout.offsetHeight - 8))}px`;
      if (focus) sidebarFlyout.querySelector('button')?.focus({ preventScroll: true });
    }
    function chooseSidebarGroup(group) {
      const view = flyoutView;
      if (!view) return;
      closeSidebarFlyout();
      const button = $(`.nav-item[data-nav="${view}"]`);
      if (view === 'shelf') { state.filter = ['all', 'reading', 'finished'].includes(group) ? group : 'all'; save(); }
      else sidebarGroupPicks[view] = group;
      if (sidebarCurrentView() !== view) go(view);
      else if (view === 'shelf') renderBooks();
      button?.focus({ preventScroll: true });
    }
    $$('.nav-item').forEach(button => {
      const view = button.dataset.nav;
      if (!sidebarGroups[view]) return;
      button.addEventListener('pointerenter', event => {
        if (event.pointerType !== 'mouse' || (sidebarPhone.matches && sidebarExpanded)) return;
        keepSidebarFlyout();
        if (flyoutView === view) return;
        sidebarFlyoutOpenTimer = setTimeout(() => openSidebarFlyout(view), flyoutView ? 220 : 140);
      });
      button.addEventListener('pointerleave', leaveSidebarFlyout);
      button.addEventListener('click', event => {
        if (sidebarExpanded || sidebarCurrentView() !== view) return;
        // 再点当前窄栏入口只切换分组菜单，跳过全局路由以保留滚动位置。
        event.stopPropagation();
        if (flyoutView === view) closeSidebarFlyout();
        else openSidebarFlyout(view, event.detail === 0);
      });
      button.addEventListener('keydown', event => {
        const openKey = sidebarHand === 'right' ? 'ArrowLeft' : 'ArrowRight';
        if (event.key !== openKey && event.key !== 'ArrowDown') return;
        event.preventDefault();
        openSidebarFlyout(view, true);
      });
    });
    if (sidebarFlyout) {
      sidebarFlyout.addEventListener('pointerenter', keepSidebarFlyout);
      sidebarFlyout.addEventListener('pointerleave', leaveSidebarFlyout);
      sidebarFlyout.addEventListener('focusin', keepSidebarFlyout);
      sidebarFlyout.addEventListener('focusout', event => { if (!sidebarFlyout.contains(event.relatedTarget)) closeSidebarFlyout(); });
      sidebarFlyout.addEventListener('click', event => {
        const option = event.target.closest('[data-sidebar-group]');
        if (option) chooseSidebarGroup(option.dataset.sidebarGroup);
      });
      window.addEventListener('resize', closeSidebarFlyout);
      $('.sidebar')?.addEventListener('scroll', closeSidebarFlyout);
      $('#book-search-input')?.addEventListener('input', closeSidebarFlyout);
      $('#book-search-input')?.addEventListener('focus', closeSidebarFlyout);
      // 悬停预览不抢输入框焦点。若联想已被替换，Esc 先关闭最上层菜单。
      document.addEventListener('keydown', event => {
        if (!flyoutView || event.isComposing || event.keyCode === 229) return;
        if (event.key === 'Escape' && !$('dialog[open]') && $('#reader').hidden) {
          event.preventDefault();
          event.stopPropagation();
          const trigger = $(`.nav-item[data-nav="${flyoutView}"]`);
          closeSidebarFlyout();
          trigger?.focus({ preventScroll: true });
        } else if (event.target.id === 'book-search-input') closeSidebarFlyout();
      }, true);
    }
    for (const query of [sidebarPhone, sidebarDesktop]) {
      if (query.addEventListener) query.addEventListener('change', syncSidebarForViewport);
      else if (query.addListener) query.addListener(syncSidebarForViewport);
    }
    // 手势：从栏内朝屏幕中间滑动展开、向外滑动收起；横移 >36px 且大于纵移的 1.5 倍才响应，方向随手别镜像。
    const sidebarAside = $('.sidebar');
    if (sidebarAside) {
      sidebarAside.addEventListener('pointerdown', event => {
        if (event.pointerType === 'mouse' || event.isPrimary === false) return;
        sidebarDrag = { x: event.clientX, y: event.clientY, id: event.pointerId };
        try { sidebarAside.setPointerCapture(event.pointerId); } catch (_) {}
      });
      sidebarAside.addEventListener('pointercancel', () => { sidebarDrag = null; });
      sidebarAside.addEventListener('pointerup', event => {
        if (!sidebarDrag || sidebarDrag.id !== event.pointerId) return;
        const drag = sidebarDrag; sidebarDrag = null;
        const dx = (event.clientX - drag.x) * (sidebarHand === 'right' ? -1 : 1);
        const dy = event.clientY - drag.y;
        if (Math.abs(dx) <= Math.max(36, 1.5 * Math.abs(dy))) return;
        setSidebarExpanded(dx > 0);
        sidebarBlockClick = true;
        clearTimeout(sidebarClickTimer);
        sidebarClickTimer = setTimeout(() => { sidebarBlockClick = false; }, 350);
      });
    }
    // 手势抬手后拦住紧随其后的一次 click，避免收展滑动被当成导航选择。
    document.addEventListener('click', event => {
      if (!sidebarBlockClick) return;
      sidebarBlockClick = false;
      event.stopPropagation();
      event.preventDefault();
    }, true);
    // 点遮罩收起时把焦点交还收展键（与 Esc 路径、flows.json 的 runtime 断言一致）：捕获阶段先落焦点，遮罩分支本身只负责收展。
    document.addEventListener('click', event => {
      const target = event.target instanceof Element ? event.target : null;
      if (!target || !target.closest('#sidebar-veil')) return;
      if (!sidebarExpanded || !sidebarPhone.matches) return;
      sidebarToggleButton()?.focus({ preventScroll: true });
    }, true);
    // 点击委托：手别设置、收展、遮罩与手机展开时的入口收起，HTML 节点稍后出现同样生效。
    document.addEventListener('click', event => {
      const target = event.target instanceof Element ? event.target : null;
      if (!target) return;
      if (!sidebarFlyout?.contains(target)) closeSidebarFlyout();
      const handButton = target.closest('button[data-hand]');
      if (handButton) { setSidebarHand(handButton.dataset.hand); return; }
      if (target.closest('[data-action="toggle-hand"]')) { setSidebarHand(sidebarHand === 'right' ? 'left' : 'right'); return; }
      if (target.closest(sidebarToggleSelector)) { toggleSidebar(); return; }
      if (target.closest('#sidebar-veil')) { setSidebarExpanded(false); return; }
      if (target.closest('[data-nav]') && sidebarPhone.matches && sidebarExpanded) setSidebarExpanded(false);
    });
    document.addEventListener('keydown', event => {
      if (event.key !== 'Escape' || !sidebarExpanded || !sidebarPhone.matches) return;
      if ($$('dialog[open]').length) return;
      const reader = $('#reader');
      if (reader && !reader.hidden) return;
      event.preventDefault();
      setSidebarExpanded(false);
      sidebarToggleButton()?.focus({ preventScroll: true });
    });
    applySidebarHand();
    applySidebarLayout();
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
