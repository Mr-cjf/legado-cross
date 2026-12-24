'use strict';
    let imageLoadRequest=0;

    // ===== 图片阅读器：新工具栏 / 三态 / 页脚双写 =====

    function imageReaderVolumes(book) {
      const list=book&&Array.isArray(book.volumes)&&book.volumes.length?book.volumes:null;
      if(list)return list;
      return [{ name:getChapterTitle(book,currentChapter), pages:book&&book.imagePage?[book.imagePage]:[] }];
    }

    function syncImageReaderVolume(book) {
      const volumes=imageReaderVolumes(book);
      imageReaderState.volumeCount=volumes.length;
      imageReaderState.volumeIndex=Math.max(0,Math.min(volumes.length-1,Number(imageReaderState.volumeIndex)||0));
      const volume=volumes[imageReaderState.volumeIndex]||{ name:'', pages:[] };
      const pages=Array.isArray(volume.pages)?volume.pages:[];
      imageReaderState.pageCount=pages.length;
      imageReaderState.pageIndex=Math.max(0,Math.min(Math.max(0,pages.length-1),Number(imageReaderState.pageIndex)||0));
      return { volumes, volume, pages };
    }

    // 页脚双写：既有 #image-reader-volume / #image-reader-progress + 新增 #image-page-indicator
    function updateImagePageIndicator(volumeLabel) {
      const indicator=formatImagePageIndicator(volumeLabel,imageReaderState.pageIndex,imageReaderState.pageCount);
      $('#image-reader-volume').textContent=indicator.volume;
      $('#image-reader-progress').textContent=indicator.progress;
      $('#image-page-indicator').textContent=`${indicator.volume} ${indicator.progress}`;
      return indicator;
    }

    function setImageMoreMenuOpen(open) {
      const menu=$('#image-more-menu'),trigger=$('#image-more');
      if(menu)menu.hidden=!open;
      if(trigger)trigger.setAttribute('aria-expanded',String(!!open));
    }

    function setImageToolbarVisible(visible) {
      const show=!!visible;
      imageReaderState.toolbarVisible=show;
      const toolbar=$('#image-toolbar'),page=$('#image-reader-page');
      if(toolbar)toolbar.hidden=!show;
      if(page)page.setAttribute('aria-expanded',String(show));
      if(!show)setImageMoreMenuOpen(false);
    }

    // 亮度与缩放写到 #image-reader-page 的 style（--image-brightness / --image-zoom）
    function applyImageReaderTransform() {
      const page=$('#image-reader-page');
      if(page) {
        page.style.setProperty('--image-brightness',String(imageReaderState.brightness/100));
        page.style.setProperty('--image-zoom',String(imageReaderState.zoom));
      }
      const brightness=$('#image-brightness'),value=$('#image-brightness-value');
      if(brightness)brightness.value=String(imageReaderState.brightness);
      if(value)value.textContent=`${imageReaderState.brightness}%`;
      const zoomOut=$('#image-zoom-out'),zoomIn=$('#image-zoom-in');
      if(zoomOut)zoomOut.disabled=imageReaderState.zoom<=1;
      if(zoomIn)zoomIn.disabled=imageReaderState.zoom>=3;
      const fit=$('#image-fit'),bookmark=$('#image-bookmark');
      if(fit)fit.setAttribute('aria-pressed',String(!!imageReaderState.fit));
      if(bookmark)bookmark.setAttribute('aria-pressed',String(!!imageReaderState.bookmarked));
    }

    function renderImageToolbar(book,volume,volumes) {
      const label=volume.name||getChapterTitle(book,currentChapter);
      const bookTitle=$('#image-book-title'),volumeName=$('#image-volume-name'),chapterUrl=$('#image-chapter-url'),sourceName=$('#image-source-name');
      if(bookTitle)bookTitle.textContent=book.title;
      if(volumeName)volumeName.textContent=label;
      if(chapterUrl)chapterUrl.textContent=book.chapterUrl||'';
      if(sourceName)sourceName.textContent=sourceLabel(bookState(book).sourceId);
      const progress=$('#image-volume-progress'),progressText=$('#image-volume-progress-text');
      const total=Math.max(1,volumes.length);
      if(progress) { progress.min='1'; progress.max=String(total); progress.value=String(imageReaderState.volumeIndex+1); }
      if(progressText)progressText.textContent=`第 ${imageReaderState.volumeIndex+1} / ${total} 卷`;
      const prev=$('#image-prev-chapter'),next=$('#image-next-chapter');
      if(prev)prev.disabled=imageReaderState.volumeIndex<=0;
      if(next)next.disabled=imageReaderState.volumeIndex>=volumes.length-1;
      applyImageReaderTransform();
    }

    function showImageReaderError() {
      const error=$('#image-reader-error');
      if(error) {
        const text=error.querySelector('p');
        if(text)text.textContent=stateCopy.error.imageReader;
        error.hidden=false;
      }
      $('#image-reader-loading').hidden=true;
      $('#image-reader-page').hidden=true;
      const empty=$('#image-reader-empty');
      if(empty)empty.hidden=true;
      setImageToolbarVisible(false);
      $('#image-page-indicator').textContent='';
    }

    function showImageReaderEmpty() {
      const empty=$('#image-reader-empty');
      if(empty) {
        const text=empty.querySelector('p');
        if(text)text.textContent=stateCopy.empty.imageReader;
        empty.hidden=false;
      }
      $('#image-reader-loading').hidden=true;
      $('#image-reader-page').hidden=true;
      const error=$('#image-reader-error');
      if(error)error.hidden=true;
      setImageToolbarVisible(false);
      $('#image-page-indicator').textContent='';
    }

    async function renderImageChapter() {
      const request=++imageLoadRequest,book=currentBook;
      const { volumes, volume, pages } = syncImageReaderVolume(book);
      const label=volume.name||getChapterTitle(book,currentChapter);
      $('#image-reader-loading').hidden=false;
      $('#image-reader-page').hidden=true;
      $('#image-reader-page').setAttribute('aria-expanded','false');
      $('#image-reader-controls').hidden=true;
      $('#image-reader-error').hidden=true;
      $('#image-reader-empty').hidden=true;
      setImageToolbarVisible(false);
      $('#image-reader-volume').textContent='';
      $('#image-reader-progress').textContent='1/0 0.0%';
      $('#image-page-indicator').textContent='';
      $('#image-reader-title').textContent=book.title;
      $('#image-reader-chapter').textContent=label;
      $('#image-reader-url').textContent=book.chapterUrl||'';
      $('#image-reader-source').textContent=sourceLabel(bookState(book).sourceId);
      $('#contents-meta').textContent=`${book.title} · 共 ${readingChapters(book)} 卷`;
      renderImageToolbar(book,volume,volumes);
      const image=$('#image-reader-art');
      if(!pages.length) {
        image.removeAttribute('src');
        showImageReaderEmpty();
        return;
      }
      image.src=pages[imageReaderState.pageIndex];
      try {
        await image.decode();
        await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
      } catch (_) {
        if(request!==imageLoadRequest||$('#reader').hidden||currentBook!==book)return;
        showImageReaderError();
        return;
      }
      if(request!==imageLoadRequest||$('#reader').hidden||currentBook!==book)return;
      updateImagePageIndicator(label);
      $('#image-reader-loading').hidden=true;
      $('#image-reader-page').hidden=false;
      setImageToolbarVisible(imageReaderState.toolbarVisible);
      if(!$$('dialog[open]').length)$('#image-reader-page').focus({preventScroll:true});
    }

    // 旧控件 #image-reader-controls 永久隐藏；切换新工具栏 #image-toolbar
    function toggleImageControls() {
      const controls=$('#image-reader-controls');
      if(controls)controls.hidden=true;
      setImageToolbarVisible(!imageReaderState.toolbarVisible);
    }

    function changeImageVolume(index) {
      if(!currentBook)return;
      const volumes=imageReaderVolumes(currentBook);
      const next=Math.max(0,Math.min(volumes.length-1,Number(index)||0));
      if(next===imageReaderState.volumeIndex) {
        const { volume }=syncImageReaderVolume(currentBook);
        renderImageToolbar(currentBook,volume,volumes);
        return;
      }
      imageReaderState.volumeIndex=next;
      imageReaderState.pageIndex=0;
      renderImageChapter();
    }

    function changeImageZoom(delta) {
      const next=Math.max(1,Math.min(3,imageReaderState.zoom+delta));
      imageReaderState.zoom=Math.round(next*4)/4;
      imageReaderState.fit=imageReaderState.zoom===1;
      applyImageReaderTransform();
    }

    function resetImageZoom() {
      imageReaderState.zoom=1;
      imageReaderState.fit=true;
      applyImageReaderTransform();
    }

    function toggleImageBookmark() {
      imageReaderState.bookmarked=!imageReaderState.bookmarked;
      applyImageReaderTransform();
      toast(imageReaderState.bookmarked?'已为本卷添加书签':'已移除本卷书签');
    }

    function setImageBrightness(value) {
      imageReaderState.brightness=Math.max(40,Math.min(100,Math.round(Number(value)||100)));
      applyImageReaderTransform();
    }

    function toggleImageNightMode() {
      state.settings.paper=state.settings.paper==='night'?'white':'night';
      applyReadingStyle();
      save();
    }

    function openImageSettings() {
      showDialog('设置','<p class="dialog-intro">调整阅读与连接的偏好。</p><div class="dialog-actions"><button class="button outline" data-action="theme">夜间模式</button><button class="button outline" data-action="connect">Agent 接入</button><button class="button outline" data-action="about">关于墨读</button></div>');
    }

    function bindImageReaderEvents() {
      const controls=$('#image-reader-controls');
      if(controls)controls.hidden=true;
      const bind=(selector,handler)=>{ const node=$(selector); if(node)node.addEventListener('click',handler); };
      bind('#image-back',()=>exitReader());
      bind('#image-switch-source',()=>{ if(currentBook)changeBookSource(currentBook.id); });
      bind('#image-source-name',()=>{ if(currentBook)changeBookSource(currentBook.id); });
      bind('#image-refresh',()=>renderImageChapter());
      bind('#image-download',()=>toast('离线预览暂不支持下载'));
      bind('#image-more',()=>setImageMoreMenuOpen($('#image-more-menu')?.hidden??true));
      $$('#image-more-menu [role="menuitem"]').forEach(item=>{
        item.addEventListener('click',event=>{
          event.stopPropagation();
          const action=item.dataset.action;
          setImageMoreMenuOpen(false);
          if(action==='detail'&&currentBook)openDetails(currentBook.id,{ sourceId:bookState(currentBook).sourceId });
          else if(action==='night')toggleImageNightMode();
          else if(action==='shelf'&&currentBook)addBook(currentBook.id,bookState(currentBook).sourceId);
        });
      });
      bind('#image-zoom-out',()=>changeImageZoom(-0.25));
      bind('#image-zoom-in',()=>changeImageZoom(0.25));
      bind('#image-fit',()=>resetImageZoom());
      bind('#image-bookmark',()=>toggleImageBookmark());
      bind('#image-prev-chapter',()=>changeImageVolume(imageReaderState.volumeIndex-1));
      bind('#image-next-chapter',()=>changeImageVolume(imageReaderState.volumeIndex+1));
      bind('#image-toc',()=>openContents());
      bind('#image-style',()=>openStyle());
      bind('#image-settings',()=>openImageSettings());
      bind('#image-retry',()=>renderImageChapter());
      bind('#image-error-back',()=>exitReader());
      bind('#image-empty-toc',()=>openContents());
      const brightness=$('#image-brightness');
      if(brightness)brightness.addEventListener('input',()=>setImageBrightness(brightness.value));
      const volumeProgress=$('#image-volume-progress');
      if(volumeProgress) {
        volumeProgress.addEventListener('input',()=>{
          const total=Math.max(1,imageReaderState.volumeCount);
          const text=$('#image-volume-progress-text');
          if(text)text.textContent=`第 ${volumeProgress.value} / ${total} 卷`;
        });
        volumeProgress.addEventListener('change',()=>changeImageVolume(Number(volumeProgress.value)-1));
      }
      setImageToolbarVisible(false);
    }
    bindImageReaderEvents();
