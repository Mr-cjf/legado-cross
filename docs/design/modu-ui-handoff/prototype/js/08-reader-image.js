'use strict';

    let activeImageChapter = null;
    let imageAutoNextTimer = 0;

    const IMAGE_DOWNLOAD_PREFIX = 'modu.downloaded.';
    const IMAGE_AUTO_NEXT_THRESHOLD = 80;

    // 详情接线可把同一份章节数组挂到 book.chapters，图库默认使用 Wave 1 的样例。
    function imageReaderChapters(book) {
      if (Array.isArray(book?.chapters)) return book.chapters;
      if (book?.id === TUKU_TARGET_BOOK_ID) return tukuComicChapters;
      // 旧样例在读取时转换，其他入口仍可使用原来的样例数据。
      const sections = Array.isArray(book?.volumes) && book.volumes.length ? book.volumes : [
        { name: '第1章', pages: [] },
      ];
      return sections.map(({ name, pages }) => ({
        title: name,
        chapterUrl: book?.chapterUrl,
        blocks: Array.isArray(pages) ? pages.map(src => ({ type: 'image', src })) : [],
      }));
    }

    // CSP connect-src 'none'：不联网，下载/缓存用 localStorage 模拟离线保存。
    function imageDownloadKey(book, index) {
      const bookId = book?.id ?? book?.bookUrl ?? 'unknown';
      return `${IMAGE_DOWNLOAD_PREFIX}${bookId}.${index}`;
    }

    function readImageDownload(book, index) {
      try {
        const raw = localStorage.getItem(imageDownloadKey(book, index));
        if (!raw) return null;
        const data = JSON.parse(raw);
        return data && typeof data === 'object' ? data : { savedAt: 0, blocks: [] };
      } catch (_) { return null; }
    }

    function isImageChapterDownloaded(book, index) {
      return !!readImageDownload(book, index);
    }

    function downloadImageChapter(book, index, entry) {
      const key = imageDownloadKey(book, index);
      const record = {
        title: entry?.title || '',
        savedAt: Date.now(),
        blocks: Array.isArray(entry?.blocks) ? entry.blocks : [],
      };
      try {
        localStorage.setItem(key, JSON.stringify(record));
        return true;
      } catch (_) {
        // 超出配额时退化为只记录已下载标记，阅读时仍按章节数据渲染。
        try {
          localStorage.setItem(key, JSON.stringify({ title: record.title, savedAt: record.savedAt, blocks: [] }));
          return true;
        } catch (_) { return false; }
      }
    }

    function clearImageDownloads(book, chapters) {
      let removed = 0;
      for (let index = 0; index < chapters.length; index += 1) {
        const key = imageDownloadKey(book, index);
        try {
          if (localStorage.getItem(key) !== null) {
            localStorage.removeItem(key);
            removed += 1;
          }
        } catch (_) {}
      }
      return removed;
    }

    const imageReader = $('#image-reader');
    // HTML 接线可直接提供这些同级节点。过渡期间由脚本补齐，并隐藏旧壳。
    function mountImageReaderFlow() {
      for (const child of imageReader.children) child.hidden = true;
      if (!$('#image-flow-scroll', imageReader)) {
        imageReader.insertAdjacentHTML('beforeend', `
          <header id="image-flow-toolbar" class="image-flow-toolbar" aria-label="图文阅读工具">
            <button type="button" class="text-button" id="image-flow-back">返回</button>
            <button type="button" class="image-flow-title-button" id="image-flow-toc" title="目录与章节选择" aria-haspopup="dialog"><span class="image-flow-title" id="image-flow-title" aria-live="polite"></span></button>
            <button type="button" class="icon-button image-flow-more" id="image-flow-more" aria-label="更多操作" aria-haspopup="menu" aria-expanded="false" aria-controls="image-flow-menu"><svg class="icon"><use href="#i-more"/></svg></button>
          </header>
          <div id="image-flow-scroll" class="reading-scroll image-flow-scroll" role="region" aria-labelledby="image-flow-title" tabindex="0">
            <p id="image-flow-loading" class="image-flow-status" role="status" hidden></p>
            <article id="image-flow-blocks" class="image-flow-blocks"></article>
          </div>
          <footer id="image-flow-progress" class="image-flow-progress" aria-label="章节进度">
            <button type="button" class="text-button" id="image-flow-prev">上一章</button>
            <div class="image-flow-progress-track" id="image-flow-progress-track" role="progressbar" aria-valuemin="1" aria-valuemax="1" aria-valuenow="1" aria-label="章节进度">
              <span class="image-flow-progress-label" id="image-flow-progress-label"></span>
              <span class="image-flow-progress-bar"><span class="image-flow-progress-fill" id="image-flow-progress-fill"></span></span>
            </div>
            <button type="button" class="text-button" id="image-flow-next">下一章</button>
          </footer>
          <p id="image-flow-hint" class="image-flow-status image-flow-hint" role="status" hidden></p>
          <div id="image-flow-menu" class="image-flow-menu" role="menu" aria-label="图文阅读更多操作" hidden>
            <button type="button" class="image-flow-menu-item" id="image-flow-download" role="menuitem">下载本章</button>
            <button type="button" class="image-flow-menu-item" id="image-flow-clear-download" role="menuitem">清除下载</button>
          </div>`);
      }
      for (const id of ['#image-flow-toolbar', '#image-flow-scroll', '#image-flow-progress']) {
        const node = $(id, imageReader);
        if (node) node.hidden = false;
      }
    }

    function disposeImageReader() {
      const chapter = activeImageChapter;
      activeImageChapter = null;
      clearTimeout(imageAutoNextTimer);
      imageAutoNextTimer = 0;
      hideImageFlowHint();
      closeImageFlowMenu();
      if (!chapter) return;
      chapter.observer?.disconnect();
      chapter.resizeObserver?.disconnect();
      chapter.lifecycle.disconnect();
      chapter.events.abort();
      if (chapter.contentsDialog) {
        $('.contents-tabs', chapter.contentsDialog).hidden = false;
        closeDialog(chapter.contentsDialog);
      }
      for (const item of chapter.images) {
        if (item.figure.dataset.imageState === 'loading') item.image.removeAttribute('src');
      }
    }

    function isActiveImageChapter(chapter) {
      const reader = $('#reader');
      return activeImageChapter === chapter && currentBook === chapter.book && reader.dataset.mode === 'image' && !reader.hidden && !imageReader.hidden;
    }

    function setImageFlowLoading(visible) {
      const status = $('#image-flow-loading');
      status.hidden = !visible;
      status.textContent = visible ? stateCopy.loading.imageReader : '';
    }

    function showImageFlowHint(text) {
      const hint = $('#image-flow-hint');
      if (!hint) return;
      hint.textContent = text;
      hint.hidden = false;
    }

    function hideImageFlowHint() {
      const hint = $('#image-flow-hint');
      if (!hint) return;
      hint.hidden = true;
      hint.textContent = '';
    }

    function updateImageFlowProgress(chapter) {
      const total = chapter.chapters.length;
      const prev = $('#image-flow-prev');
      const next = $('#image-flow-next');
      const track = $('#image-flow-progress-track');
      const fill = $('#image-flow-progress-fill');
      const label = $('#image-flow-progress-label');
      if (prev) prev.disabled = chapter.index <= 0;
      if (next) next.disabled = chapter.index >= total - 1;
      if (track) {
        track.setAttribute('aria-valuemin', '1');
        track.setAttribute('aria-valuemax', String(total));
        track.setAttribute('aria-valuenow', String(chapter.index + 1));
      }
      if (fill) fill.style.width = `${total > 1 ? (chapter.index + 1) / total * 100 : 100}%`;
      if (label) label.textContent = `${chapter.index + 1} / ${total}${chapter.fromCache ? ' · 已下载' : ''}`;
    }

    function syncImageFlowMenu() {
      const chapter = activeImageChapter;
      if (!chapter) return;
      const downloaded = isImageChapterDownloaded(chapter.book, chapter.index);
      const download = $('#image-flow-download');
      if (download) {
        download.textContent = downloaded ? '已下载本章' : '下载本章';
        download.disabled = downloaded;
      }
      const clear = $('#image-flow-clear-download');
      if (clear) clear.disabled = !chapter.chapters.some((_, index) => isImageChapterDownloaded(chapter.book, index));
    }

    function setImageFlowMenu(open) {
      const menu = $('#image-flow-menu');
      const more = $('#image-flow-more');
      if (!menu || !more) return;
      menu.hidden = !open;
      more.setAttribute('aria-expanded', String(open));
      if (open) syncImageFlowMenu();
    }

    function closeImageFlowMenu() {
      setImageFlowMenu(false);
    }

    function downloadCurrentImageChapter() {
      const chapter = activeImageChapter;
      if (!chapter || !isActiveImageChapter(chapter)) return;
      const entry = chapter.chapters[chapter.index] || { title: '', blocks: [] };
      const saved = downloadImageChapter(chapter.book, chapter.index, entry);
      closeImageFlowMenu();
      if (!saved) {
        toast('下载失败，请检查浏览器存储空间');
        return;
      }
      chapter.fromCache = true;
      updateImageFlowProgress(chapter);
      toast('已下载本章');
    }

    function clearCurrentImageDownloads() {
      const chapter = activeImageChapter;
      if (!chapter || !isActiveImageChapter(chapter)) return;
      const removed = clearImageDownloads(chapter.book, chapter.chapters);
      closeImageFlowMenu();
      chapter.fromCache = false;
      imageReader.dataset.cacheState = 'live';
      updateImageFlowProgress(chapter);
      toast(removed ? '已清除下载' : '当前没有已下载的章节');
    }

    function showImageFlowEmpty(chapter) {
      const panel = document.createElement('div');
      panel.className = 'image-flow-empty';
      panel.innerHTML = '<p role="status">本章暂无图文内容</p><button class="button outline" type="button">返回目录</button>';
      panel.querySelector('button').addEventListener('click', openImageReaderContents, { signal: chapter.events.signal });
      $('#image-flow-blocks').replaceChildren(panel);
    }

    function createImageFlowBlock(chapter, block, blockIndex) {
      if (block.type === 'text') {
        const paragraph = document.createElement('p');
        paragraph.className = 'image-flow-text';
        paragraph.textContent = block.text;
        return paragraph;
      }

      const figure = document.createElement('figure');
      figure.className = 'image-flow-image';
      figure.dataset.blockIndex = String(blockIndex);
      figure.dataset.imageState = 'waiting';
      // 来源字段供离线样例检查。浏览器的图片请求使用 src，不能设置自定义 Referer。
      if (block.source) figure.dataset.source = block.source;
      if (block.referer) figure.dataset.referer = block.referer;
      if (block.encoding) figure.dataset.encoding = block.encoding;

      const image = document.createElement('img');
      image.width = 300;
      image.height = 430;
      image.alt = block.alt || `第 ${chapter.images.length + 1} 张图片`;
      image.draggable = false;
      image.hidden = true;
      const error = document.createElement('figcaption');
      error.className = 'image-flow-error';
      error.hidden = true;
      const message = document.createElement('p');
      message.setAttribute('role', 'status');
      const retry = document.createElement('button');
      retry.className = 'button outline';
      retry.type = 'button';
      retry.textContent = '重试';
      retry.setAttribute('aria-label', `重试${image.alt}`);
      error.append(message, retry);
      figure.append(image, error);

      const item = { block, blockIndex, figure, image, error, message, retry };
      retry.addEventListener('click', () => {
        if (figure.dataset.imageState !== 'error' || !isActiveImageChapter(chapter)) return;
        loadImageFlowItem(chapter, item, false);
      }, { signal: chapter.events.signal });
      chapter.images.push(item);
      return figure;
    }

    function loadImageFlowItem(chapter, item, ordered) {
      const { block, figure, image, error, message, retry } = item;
      const { signal } = chapter.events;
      figure.dataset.imageState = 'loading';
      message.textContent = '';
      retry.disabled = true;
      error.hidden = true;

      const finish = event => {
        image.removeEventListener('load', finish);
        image.removeEventListener('error', finish);
        if (!isActiveImageChapter(chapter)) return;

        const loaded = event.type === 'load';
        figure.dataset.imageState = loaded ? 'loaded' : 'error';
        image.hidden = !loaded;
        error.hidden = loaded;
        if (!loaded) {
          image.removeAttribute('src');
          message.textContent = stateCopy.error.imageReader;
          retry.disabled = false;
        }
        if (item === chapter.images[0]) setImageFlowLoading(false);
        if (ordered) {
          chapter.nextImage += 1;
          drainImageFlow(chapter);
        }
      };

      const src = block.src;
      // 缺失 / 非字符串 / 空白 src 不发起请求，直接复用同一失败收尾（首图收起加载态、后续图继续推进队列）。
      if (typeof src !== 'string' || !src.trim()) {
        finish({ type: 'error' });
        return;
      }

      image.addEventListener('load', finish, { signal });
      image.addEventListener('error', finish, { signal });
      image.src = src;
    }

    function drainImageFlow(chapter) {
      if (!isActiveImageChapter(chapter)) return;
      const item = chapter.images[chapter.nextImage];
      if (!item || item.blockIndex > chapter.wantedThrough || item.figure.dataset.imageState !== 'waiting') return;
      chapter.observer?.unobserve(item.figure);
      loadImageFlowItem(chapter, item, true);
    }

    function watchImageFlow(chapter, scroll) {
      if (typeof IntersectionObserver !== 'function') {
        chapter.wantedThrough = chapter.images.at(-1).blockIndex;
        return;
      }
      let margin;
      const observe = () => {
        if (!isActiveImageChapter(chapter)) return;
        const height = Math.max(1, scroll.clientHeight);
        if (height === margin) return;
        margin = height;
        chapter.observer?.disconnect();
        const observer = new IntersectionObserver(entries => {
          if (chapter.observer !== observer || !isActiveImageChapter(chapter)) return;
          // 首次触及靠后的占位时，连同它之前略过的图片一起排队。
          for (const entry of entries) {
            if (entry.isIntersecting) {
              chapter.wantedThrough = Math.max(chapter.wantedThrough, Number(entry.target.dataset.blockIndex));
            }
          }
          drainImageFlow(chapter);
        }, { root: scroll, rootMargin: `${height}px 0px` });
        chapter.observer = observer;
        for (const item of chapter.images) {
          if (item.figure.dataset.imageState === 'waiting') observer.observe(item.figure);
        }
      };
      observe();
      if (typeof ResizeObserver === 'function') {
        chapter.resizeObserver = new ResizeObserver(observe);
        chapter.resizeObserver.observe(scroll);
      }
    }

    // 自动下一章：滚到距底 ≤80px（或视口 1/3）时切换下一章；滚离后重新布防，避免一次到底触发多次。
    function imageFlowAutoNext() {
      const chapter = activeImageChapter;
      if (!chapter || !isActiveImageChapter(chapter) || imageAutoNextTimer) return;
      const scroll = $('#image-flow-scroll');
      if (!scroll || scroll.scrollTop <= 0) return;
      const distance = scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight;
      const threshold = Math.min(IMAGE_AUTO_NEXT_THRESHOLD, scroll.clientHeight / 3);
      if (distance > threshold) {
        chapter.autoNextArmed = true;
        return;
      }
      if (!chapter.autoNextArmed) return;
      const nextIndex = chapter.index + 1;
      if (!chapter.chapters[nextIndex]) {
        chapter.autoNextArmed = false;
        if (!chapter.lastChapterNotice) {
          chapter.lastChapterNotice = true;
          toast('已是最后一章');
        }
        return;
      }
      chapter.autoNextArmed = false;
      showImageFlowHint('正在加载下一章…');
      imageAutoNextTimer = setTimeout(() => {
        imageAutoNextTimer = 0;
        if (activeImageChapter !== chapter || !isActiveImageChapter(chapter)) {
          hideImageFlowHint();
          return;
        }
        setImageReaderChapter(nextIndex);
      }, 320);
    }

    // 沉浸：点击滚动区中间切换顶栏 / 进度栏显隐（复用 .controls-hidden）。
    function imageFlowTap(event) {
      const chapter = activeImageChapter;
      if (!chapter || !isActiveImageChapter(chapter)) return;
      if (event.target.closest('button,a,input,select,label')) return;
      if (window.getSelection()?.toString()) return;
      if ($('#image-flow-menu') && !$('#image-flow-menu').hidden) {
        closeImageFlowMenu();
        return;
      }
      const bounds = $('#reader').getBoundingClientRect();
      if (event.clientX < bounds.width * 0.23 || event.clientX > bounds.width * 0.77) return;
      $('#reader').classList.toggle('controls-hidden');
    }

    function renderImageChapter() {
      disposeImageReader();
      const book = currentBook;
      const chapters = imageReaderChapters(book);
      const requestedIndex = Number.isInteger(currentChapter) ? currentChapter : 0;
      const index = Math.max(0, Math.min(chapters.length - 1, requestedIndex));
      const entry = chapters[index] || { title: '目录', blocks: [] };
      const cached = readImageDownload(book, index);
      const blocksData = cached && Array.isArray(cached.blocks) && cached.blocks.length
        ? cached.blocks
        : (Array.isArray(entry.blocks) ? entry.blocks : []);
      const reader = $('#reader');
      const chapter = { book, chapters, index, images: [], nextImage: 0, wantedThrough: -1, events: new AbortController(), autoNextArmed: true, fromCache: !!cached };
      currentChapter = index;
      activeImageChapter = chapter;
      imageReader.dataset.cacheState = cached ? 'downloaded' : 'live';

      // 返回确认保留当前阅读。实际退出或切换阅读模式后解除本章监听。
      chapter.lifecycle = new MutationObserver(() => {
        if (activeImageChapter === chapter && !isActiveImageChapter(chapter)) disposeImageReader();
      });
      chapter.lifecycle.observe(reader, { attributes: true, attributeFilter: ['hidden', 'data-mode'] });
      chapter.lifecycle.observe(imageReader, { attributes: true, attributeFilter: ['hidden'] });

      const title = $('#image-flow-title');
      title.textContent = entry.title;
      const titleButton = $('#image-flow-toc');
      if (titleButton) titleButton.title = entry.title || '目录与章节选择';

      const scroll = $('#image-flow-scroll');
      const blocks = $('#image-flow-blocks');
      blocks.replaceChildren(...blocksData.map((block, blockIndex) => createImageFlowBlock(chapter, block, blockIndex)));
      scroll.scrollTop = 0;
      updateImageFlowProgress(chapter);
      // 已下载章节直接渲染缓存内容，不显示加载态。
      setImageFlowLoading(!cached && chapter.images.length > 0);
      if (!blocksData.length) showImageFlowEmpty(chapter);
      if (chapter.images.length) {
        // 首图无需等待可见性通知，后续图片由滚动位置或顺序回退放行。
        chapter.wantedThrough = chapter.images[0].blockIndex;
        watchImageFlow(chapter, scroll);
        drainImageFlow(chapter);
      }
      if (!document.querySelector('dialog[open]')) scroll.focus({ preventScroll: true });
    }

    function setImageReaderChapter(index) {
      const chapter = activeImageChapter;
      const next = Number(index);
      if (!chapter || !isActiveImageChapter(chapter) || !Number.isInteger(next) || !chapter.chapters[next] || next === chapter.index) return;
      currentChapter = next;
      rememberBook(chapter.book, { chapter: next, scrollRatio: 0 });
      renderImageChapter();
    }

    function openImageReaderContents() {
      const chapter = activeImageChapter;
      if (!chapter || !isActiveImageChapter(chapter)) return;
      // 共用目录弹窗。章节项输出 data-chapter-key / data-chapter-url，由 11-app.js 统一点击委托按 key 解析索引。
      const dialog = $('#contents-dialog');
      const tabs = $('.contents-tabs', dialog);
      chapter.contentsDialog = dialog;
      tabs.hidden = true;
      dialog.addEventListener('close', () => {
        if (dialog.open) return;
        tabs.hidden = false;
        chapter.contentsDialog = null;
      }, { once: true, signal: chapter.events.signal });
      const downloadedCount = chapter.chapters.filter((_, index) => isImageChapterDownloaded(chapter.book, index)).length;
      $('#contents-meta').textContent = `${chapter.book.title || chapter.book.name} · 共 ${chapter.chapters.length} 章${downloadedCount ? ` · 已下载 ${downloadedCount} 章` : ''}`;
      $('#chapter-list').replaceChildren(...chapter.chapters.map((item, index) => {
        const button = document.createElement('button');
        button.type = 'button';
        button.className = 'chapter-row';
        button.dataset.chapterKey = String(chapterKey(chapter.book, index));
        button.dataset.chapterUrl = String(chapterUrl(chapter.book, index));
        const number = document.createElement('span');
        number.textContent = String(index + 1).padStart(2, '0');
        const title = document.createElement('span');
        title.textContent = item.title;
        button.append(number, title);
        if (isImageChapterDownloaded(chapter.book, index)) {
          button.classList.add('downloaded');
          const badge = document.createElement('span');
          badge.className = 'chapter-downloaded';
          badge.textContent = '已下载';
          button.append(badge);
        }
        if (index === chapter.index) {
          button.classList.add('active');
          button.setAttribute('aria-current', 'true');
        }
        return button;
      }));
      openDialog('#contents-dialog');
      $('.chapter-row.active', dialog)?.scrollIntoView({ block: 'center' });
    }

    mountImageReaderFlow();
    $('#image-flow-back').addEventListener('click', exitReader);
    $('#image-flow-toc').addEventListener('click', openImageReaderContents);
    $('#image-flow-prev').addEventListener('click', () => {
      const chapter = activeImageChapter;
      if (chapter) setImageReaderChapter(chapter.index - 1);
    });
    $('#image-flow-next').addEventListener('click', () => {
      const chapter = activeImageChapter;
      if (chapter) setImageReaderChapter(chapter.index + 1);
    });
    $('#image-flow-more').addEventListener('click', event => {
      event.stopPropagation();
      const menu = $('#image-flow-menu');
      if (menu) setImageFlowMenu(menu.hidden);
    });
    $('#image-flow-download').addEventListener('click', downloadCurrentImageChapter);
    $('#image-flow-clear-download').addEventListener('click', clearCurrentImageDownloads);
    $('#image-flow-scroll').addEventListener('scroll', imageFlowAutoNext, { passive: true });
    $('#image-flow-scroll').addEventListener('click', imageFlowTap);
    document.addEventListener('click', event => {
      const target = event.target instanceof Element ? event.target : null;
      if (target && target.closest('#image-flow-menu, #image-flow-more')) return;
      if ($('#image-flow-menu') && !$('#image-flow-menu').hidden) closeImageFlowMenu();
    });
