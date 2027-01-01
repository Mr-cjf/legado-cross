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

    // ===== 悬浮导航抽屉与左右手（C1/C2）：只改布局状态，不调用 go()，当前视图、分组与滚动位置保持不变 =====
    // DOM 契约：html 上 data-hand="left|right"、data-side="同值"、data-sidebar="expanded|collapsed"；
    // 拖动中 html[data-sidebar-dragging] 与 --sidebar-progress（0–1）；≥1200 为常驻/收展侧栏，<1200 为悬浮抽屉。
    // 入口：#menu、#handle、桌面收展键 #sidebar-toggle（兼容 [data-action="sidebar-toggle"] 与 #fold）、抽屉内 #close；
    // 遮罩 #sidebar-veil 只隔离背景、不关闭抽屉；手别按钮 button[data-hand="left|right"] 与可见标签 [data-sidebar-label] 沿用。
    const sidebarDesktop = window.matchMedia('(min-width:1200px)');
    const sidebarToggleSelector = '#sidebar-toggle,[data-action="sidebar-toggle"],#fold';
    const sidebarEntrySelector = '#menu,#handle,#close,#sidebar-toggle,#fold,[data-action="sidebar-toggle"]';
    const sidebarLabelSelector = '#sidebar-toggle,#fold';
    const sidebarDrawer = () => $('#drawer') || $('.sidebar');
    const sidebarIsOverlay = () => !sidebarDesktop.matches;
    const sidebarInward = () => (sidebarHand === 'right' ? -1 : 1); // 左手向右(+)、右手向左(-)为向内
    const sidebarVisible = node => !!node && node.isConnected && node.getClientRects().length > 0;
    const sidebarDrawerWidth = () => { const drawer = sidebarDrawer(); return drawer?.getBoundingClientRect().width || Math.min(window.innerWidth * .84, 320); };
    const sidebarSideEntry = () => [$('#handle'), $('.sidebar-handle'), $('#menu')].find(sidebarVisible) || null;
    const sidebarToggleButton = () => (sidebarIsOverlay() ? sidebarSideEntry() : $('#sidebar-toggle')) || sidebarSideEntry() || $('#sidebar-toggle');
    let sidebarHand = getHand();
    let sidebarExpanded = sidebarDesktop.matches;
    let sidebarReturnFocus = null, sidebarWasOpen = false;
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
      const overlay = sidebarIsOverlay();
      const open = sidebarExpanded && overlay;
      root.dataset.sidebar = sidebarExpanded ? 'expanded' : 'collapsed';
      const drawer = sidebarDrawer();
      if (drawer) {
        if (open) { drawer.setAttribute('role', 'dialog'); drawer.setAttribute('aria-modal', 'true'); }
        else { drawer.removeAttribute('role'); drawer.removeAttribute('aria-modal'); }
      }
      const main = $('#main-content');
      if (main) main.inert = open;
      // 桌面收展键同步可见标签；菜单/把手/收起按钮保留各自固定 aria-label，只同步 aria-expanded。
      const label = sidebarExpanded ? '收起侧边栏' : '展开侧边栏';
      $$(sidebarLabelSelector).forEach(button => {
        button.setAttribute('aria-expanded', String(sidebarExpanded));
        button.setAttribute('aria-label', label);
        button.title = label;
        const caption = button.querySelector('[data-sidebar-label],.label');
        if (caption) caption.textContent = label;
      });
      $$(sidebarEntrySelector).forEach(button => button.setAttribute('aria-expanded', String(sidebarExpanded)));
      // 展开时焦点落在当前项；关闭时归还打开触发按钮（横滑或拖动打开则归还把手）。
      if (open && !sidebarWasOpen) {
        const current = drawer?.querySelector('.nav-item[aria-current="page"]') || drawer?.querySelector('.nav-item');
        current?.focus({ preventScroll: true });
      } else if (!open && sidebarWasOpen && overlay) {
        [sidebarReturnFocus, sidebarSideEntry(), $('#sidebar-toggle')].find(sidebarVisible)?.focus({ preventScroll: true });
      }
      sidebarWasOpen = open;
    }
    function setSidebarExpanded(value, trigger) {
      const next = !!value;
      if (next === sidebarExpanded) return;
      if (next && trigger) sidebarReturnFocus = trigger;
      closeSidebarFlyout();
      sidebarExpanded = next;
      applySidebarLayout();
    }
    function openSidebar(trigger) { setSidebarExpanded(true, trigger); }
    function closeSidebar() { setSidebarExpanded(false); }
    function toggleSidebar(trigger) { if (sidebarExpanded) closeSidebar(); else openSidebar(trigger); }
    function setSidebarHand(hand) {
      const next = hand === 'right' ? 'right' : 'left';
      if (next === sidebarHand) return;
      if (sidebarIsOverlay() && sidebarExpanded) closeSidebar(); // 换边先关闭旧浮层
      sidebarHand = next; setHand(next); closeSidebarFlyout(); applySidebarHand();
    }
    // 跨断点使用新宽度的初始形态（手机与平板收起、桌面展开），保留当前视图与分组。
    function syncSidebarForViewport() {
      cancelSidebarDrag();
      sidebarReturnFocus = null;
      sidebarExpanded = sidebarDesktop.matches;
      closeSidebarFlyout();
      applySidebarLayout();
    }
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
      // 悬浮子菜单只属于桌面常驻侧栏；手机与平板的抽屉内由正文筛选承担分组。
      if (!sidebarFlyout || !groups || $('dialog[open]') || !$('#reader').hidden || !sidebarDesktop.matches) return;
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
        if (event.pointerType !== 'mouse' || !sidebarDesktop.matches) return;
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
        if (!sidebarDesktop.matches) return;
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
    for (const query of [sidebarDesktop]) {
      if (query.addEventListener) query.addEventListener('change', syncSidebarForViewport);
      else if (query.addListener) query.addListener(syncSidebarForViewport);
    }
    // ===== 抽屉手势：中间横滑呼出（非阅读页）、抽屉上反向滑收起、边缘把手拖动；<1200 悬浮抽屉专用 =====
    // 拖动跟手写 --sidebar-progress 与 data-sidebar-dragging；横移 > 纵移 1.5 倍才接管，5px 抖动过滤；
    // 松手时沿动作方向位移 ≥36px 或速度 ≥0.35px/ms 完成动作，否则回弹；指针取消或失去捕获恢复原态。
    const SIDEBAR_DRAG_DISTANCE = 36, SIDEBAR_DRAG_SPEED = .35, SIDEBAR_DRAG_SLOP = 5;
    function sidebarSetProgress(progress) {
      const clamped = Math.min(1, Math.max(0, progress));
      document.documentElement.style.setProperty('--sidebar-progress', String(Math.round(clamped * 1000) / 1000));
    }
    function sidebarClearDragState() {
      const root = document.documentElement;
      root.removeAttribute('data-sidebar-dragging');
      root.style.removeProperty('--sidebar-progress');
    }
    function cancelSidebarDrag() {
      if (!sidebarDrag) return;
      const active = sidebarDrag.active;
      sidebarDrag = null;
      if (active) sidebarClearDragState();
    }
    function sidebarDragVelocity(drag, endX, endTime) {
      const last = drag.samples[drag.samples.length - 1];
      if (!last || endTime - last.t > 80) return 0; // 松手前已停住，不按速度判定
      const from = drag.samples.find(sample => sample.t >= endTime - 80) || last;
      const dt = endTime - from.t;
      return dt > 0 ? ((endX - from.x) * sidebarInward()) / dt : 0;
    }
    function finishSidebarDrag(event, cancelled) {
      const drag = sidebarDrag;
      if (!drag || (event && event.pointerId !== drag.id)) return;
      sidebarDrag = null;
      if (!drag.active) return; // 未接管：仍是普通点击或页面滚动
      sidebarClearDragState();
      let next = sidebarExpanded;
      if (!cancelled && event) {
        const inward = (event.clientX - drag.startX) * sidebarInward();
        const velocity = sidebarDragVelocity(drag, event.clientX, event.timeStamp);
        const completes = drag.mode === 'open'
          ? (inward >= SIDEBAR_DRAG_DISTANCE || velocity >= SIDEBAR_DRAG_SPEED)
          : (inward <= -SIDEBAR_DRAG_DISTANCE || velocity <= -SIDEBAR_DRAG_SPEED);
        next = completes ? drag.mode === 'open' : sidebarExpanded; // 未达阈值回弹到原状态
      }
      if (next && !sidebarExpanded) sidebarReturnFocus = sidebarSideEntry();
      sidebarExpanded = next;
      applySidebarLayout();
      // 拖动后的合成点击不触发导航或收展；保留 350ms 兜底清除。
      if (!cancelled) {
        sidebarBlockClick = true;
        clearTimeout(sidebarClickTimer);
        sidebarClickTimer = setTimeout(() => { sidebarBlockClick = false; }, 350);
      }
    }
    document.addEventListener('pointerdown', event => {
      if (sidebarDrag || event.isPrimary === false || event.pointerType === 'mouse') return;
      if (!sidebarIsOverlay() || $$('dialog[open]').length) return;
      const reader = $('#reader');
      if (reader && !reader.hidden) return; // 阅读页保留横滑翻页，不启用抽屉横滑
      const target = event.target instanceof Element ? event.target : null;
      if (!target || target.closest('#sidebar-veil,#source-menu')) return; // 遮罩只隔离背景，点按/滑动都不关闭
      const handle = target.closest('#handle,.sidebar-handle');
      const drawer = target.closest('#drawer,.sidebar');
      let mode = '', source = '';
      if (handle) {
        if (sidebarExpanded) return;
        mode = 'open'; source = 'handle';
      } else if (drawer) {
        if (!sidebarExpanded) return;
        if (target.closest('input,textarea,select,[contenteditable="true"],[type="range"]')) return;
        mode = 'close'; source = 'drawer';
      } else {
        if (sidebarExpanded || !target.closest('#main-content')) return;
        if (target.closest('input,textarea,select,[contenteditable="true"],[type="range"],dialog')) return;
        mode = 'open'; source = 'content';
      }
      sidebarDrag = { id: event.pointerId, mode, source, startX: event.clientX, startY: event.clientY, startProgress: sidebarExpanded ? 1 : 0, active: false, samples: [{ t: event.timeStamp, x: event.clientX }] };
    }, { passive: true });
    document.addEventListener('pointermove', event => {
      const drag = sidebarDrag;
      if (!drag || drag.id !== event.pointerId) return;
      drag.samples.push({ t: event.timeStamp, x: event.clientX });
      if (drag.samples.length > 8) drag.samples.shift();
      const dx = event.clientX - drag.startX, dy = event.clientY - drag.startY;
      const inward = dx * sidebarInward();
      if (!drag.active) {
        if (Math.abs(dx) < SIDEBAR_DRAG_SLOP && Math.abs(dy) < SIDEBAR_DRAG_SLOP) return;
        if (Math.abs(dx) <= 1.5 * Math.abs(dy)) {
          if (Math.abs(dy) > Math.abs(dx)) sidebarDrag = null; // 纵向优先，交还页面滚动
          return;
        }
        if ((drag.mode === 'open' ? inward : -inward) <= 0) { sidebarDrag = null; return; } // 方向不符合本次起手
        drag.active = true;
        document.documentElement.setAttribute('data-sidebar-dragging', '');
      }
      const width = sidebarDrawerWidth() || 1;
      sidebarSetProgress(drag.startProgress + inward / width);
    }, { passive: true });
    document.addEventListener('pointerup', event => finishSidebarDrag(event, false));
    document.addEventListener('pointercancel', event => finishSidebarDrag(event, true));
    // 手势抬手后拦住紧随其后的一次 click，避免收展滑动被当成导航选择。
    document.addEventListener('click', event => {
      if (!sidebarBlockClick) return;
      sidebarBlockClick = false;
      event.stopPropagation();
      event.preventDefault();
    }, true);
    // 点击委托：手别设置、菜单/把手/收起按钮/桌面收展键与选中导航项收起；遮罩只隔离背景不关闭；HTML 节点稍后出现同样生效。
    document.addEventListener('click', event => {
      const target = event.target instanceof Element ? event.target : null;
      if (!target) return;
      if (!sidebarFlyout?.contains(target)) closeSidebarFlyout();
      const handButton = target.closest('button[data-hand]');
      if (handButton) { setSidebarHand(handButton.dataset.hand); return; }
      if (target.closest('[data-action="toggle-hand"]')) { setSidebarHand(sidebarHand === 'right' ? 'left' : 'right'); return; }
      const entry = target.closest(sidebarToggleSelector);
      if (entry) { toggleSidebar(entry); return; }
      if (target.closest('#sidebar-veil')) return; // 展开时点按遮罩不关闭，仅隔离下方控件
      if (target.closest('[data-nav]') && sidebarIsOverlay() && sidebarExpanded) closeSidebar();
    });
    // 键盘：Esc 收起抽屉（对话框或阅读器优先，桌面常驻侧栏不响应）；Tab / Shift+Tab 在抽屉内循环。
    document.addEventListener('keydown', event => {
      if (event.isComposing || event.keyCode === 229) return;
      if (!sidebarIsOverlay() || !sidebarExpanded || $$('dialog[open]').length) return;
      if (event.key === 'Escape') {
        const reader = $('#reader');
        if (reader && !reader.hidden) return;
        event.preventDefault();
        closeSidebar();
        return;
      }
      if (event.key !== 'Tab') return;
      const drawer = sidebarDrawer();
      if (!drawer) return;
      const focusables = [...drawer.querySelectorAll('button,[href],input,select,textarea,[tabindex]:not([tabindex="-1"])')].filter(node => !node.disabled && sidebarVisible(node));
      if (!focusables.length) return;
      const first = focusables[0], last = focusables[focusables.length - 1], active = document.activeElement;
      if (!drawer.contains(active)) { event.preventDefault(); (event.shiftKey ? last : first).focus({ preventScroll: true }); }
      else if (event.shiftKey && active === first) { event.preventDefault(); last.focus({ preventScroll: true }); }
      else if (!event.shiftKey && active === last) { event.preventDefault(); first.focus({ preventScroll: true }); }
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
