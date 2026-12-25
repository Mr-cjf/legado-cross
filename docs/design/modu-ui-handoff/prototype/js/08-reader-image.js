'use strict';

    let activeImageChapter = null;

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

    const imageReader = $('#image-reader');
    // HTML 接线可直接提供这两个同级节点。过渡期间由脚本补齐，并隐藏旧壳。
    function mountImageReaderFlow() {
      for (const child of imageReader.children) child.hidden = true;
      if (!$('#image-flow-scroll', imageReader)) {
        imageReader.insertAdjacentHTML('beforeend', `
          <header id="image-flow-toolbar" class="image-flow-toolbar" aria-label="图文阅读工具">
            <button type="button" class="text-button" id="image-flow-back">返回</button>
            <button type="button" class="text-button" id="image-flow-toc">目录</button>
            <h1 class="image-flow-title" id="image-flow-title" aria-live="polite"></h1>
            <select class="image-flow-chapters" id="image-flow-chapters" aria-label="章节切换"></select>
          </header>
          <div id="image-flow-scroll" class="reading-scroll image-flow-scroll" role="region" aria-labelledby="image-flow-title" tabindex="0">
            <p id="image-flow-loading" class="image-flow-status" role="status" hidden></p>
            <article id="image-flow-blocks" class="image-flow-blocks"></article>
          </div>`);
      }
      $('#image-flow-toolbar').hidden = false;
      $('#image-flow-scroll').hidden = false;
    }

    function disposeImageReader() {
      const chapter = activeImageChapter;
      activeImageChapter = null;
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

    function renderImageChapter() {
      disposeImageReader();
      const book = currentBook;
      const chapters = imageReaderChapters(book);
      const requestedIndex = Number.isInteger(currentChapter) ? currentChapter : 0;
      const index = Math.max(0, Math.min(chapters.length - 1, requestedIndex));
      const entry = chapters[index] || { title: '目录', blocks: [] };
      const reader = $('#reader');
      const chapter = { book, chapters, index, images: [], nextImage: 0, wantedThrough: -1, events: new AbortController() };
      currentChapter = index;
      activeImageChapter = chapter;

      // 返回确认保留当前阅读。实际退出或切换阅读模式后解除本章监听。
      chapter.lifecycle = new MutationObserver(() => {
        if (activeImageChapter === chapter && !isActiveImageChapter(chapter)) disposeImageReader();
      });
      chapter.lifecycle.observe(reader, { attributes: true, attributeFilter: ['hidden', 'data-mode'] });
      chapter.lifecycle.observe(imageReader, { attributes: true, attributeFilter: ['hidden'] });

      const title = $('#image-flow-title');
      title.textContent = entry.title;
      title.title = entry.title;
      const picker = $('#image-flow-chapters');
      picker.replaceChildren(...chapters.map((item, position) => new Option(item.title, String(position))));
      picker.value = String(index);
      picker.disabled = chapters.length < 2;

      const scroll = $('#image-flow-scroll');
      const blocks = $('#image-flow-blocks');
      blocks.replaceChildren(...entry.blocks.map((block, blockIndex) => createImageFlowBlock(chapter, block, blockIndex)));
      scroll.scrollTop = 0;
      setImageFlowLoading(chapter.images.length > 0);
      if (!entry.blocks.length) showImageFlowEmpty(chapter);
      if (chapter.images.length) {
        // 首图无需等待可见性通知，后续图片由滚动位置或顺序回退放行。
        chapter.wantedThrough = chapter.images[0].blockIndex;
        watchImageFlow(chapter, scroll);
        drainImageFlow(chapter);
      }
      if (document.activeElement !== picker && !document.querySelector('dialog[open]')) scroll.focus({ preventScroll: true });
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
      $('#contents-meta').textContent = `${chapter.book.title || chapter.book.name} · 共 ${chapter.chapters.length} 章`;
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
    $('#image-flow-chapters').addEventListener('change', event => setImageReaderChapter(event.currentTarget.value));
