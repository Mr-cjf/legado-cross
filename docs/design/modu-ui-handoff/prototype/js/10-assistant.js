'use strict';

    function sendMessage(text) {
      const value=(text||$('#chat-input').value).trim().slice(0,1000);if(!value)return;
      $('#chat-input').value='';$('#assistant-welcome').hidden=true;
      const message=document.createElement('div');message.className='message user';message.textContent=value;$('#messages').append(message);
      assistantStreamPrompt=value;
      startAssistantStream(assistantReplyFor(value));
    }

    function assistantReplyFor(value) {
      let reply;
      if(/待读|整理|没读|未读/.test(value)) {const unread=shelfBooks().filter(book=>bookState(book).progress===0);reply=unread.length?`你的书架上，还有 ${unread.length} 本等待翻开的书：\n\n${unread.map(book=>`《${book.title}》 · ${book.author} — ${book.genre}`).join('\n')}\n\n如果今天只想慢下来，不妨先走进《旧巷书店》的那片灯光里。`:'书架上的每一本都留下了你的阅读痕迹。也许可以回到最喜欢的那一章，再读一遍。';}
      else if(/推荐|安静|下一本|书荒/.test(value))reply='今天，想把《山海之间》递给你。\n\n它写溪水、山路和一间没有招牌的茶铺，没有需要追赶的终点。读完《雾港来信》的一点悬念，再去山里坐一会儿，也许刚刚好。\n\n想看城市里的温暖日常，则可以翻开《旧巷书店》。';
      else if(/雾港|回顾|故事|灯塔/.test(value))reply='《雾港来信》的线索，正慢慢汇向灯塔。\n\n修复旧信的林见，在一个起雾的黄昏迎来陌生访客。来人带着蓝色铁盒，盒中那封没有邮戳的信，竟是外婆的笔迹。\n\n可以留意三个细节：外婆每周四去海边的习惯、访客手腕的旧伤，以及“灯塔熄灭以前”这个时间。它们还没有被解释，但都指向一场等待很久的重逢。';
      else reply='我收到了你的阅读想法。这里暂时使用预先写好的本地示例，还不能理解任意问题。\n\n你可以试试“回顾《雾港来信》”“推荐一本安静的书”，或“整理待读”。接入真实模型后，便能围绕你的阅读继续聊下去。';
      return reply;
    }

    let assistantStreamTimer=null;
    let assistantStreamFull='';
    let assistantStreamShown=0;
    let assistantStreamPrompt='';
    let assistantStreamBusy=false;
    const assistantStreamChunkMs=70;
    const assistantStreamChunkCount=12;

    function setAssistantStatus(text) {
      const node=$('#assistant-status');
      if(!node)return;
      node.textContent=text;
      node.hidden=!text;
    }

    function appendAssistantMessage(text) {
      if(!text)return;
      const response=document.createElement('div');
      response.className='message';
      const label=document.createElement('small');
      label.textContent='墨读助手 · 本地示例回答';
      response.append(label,document.createTextNode(text));
      $('#messages').append(response);
      response.scrollIntoView({behavior:matchMedia('(prefers-reduced-motion: reduce)').matches?'instant':'smooth',block:'nearest'});
    }

    function clearAssistantPreview() {
      const preview=$('#assistant-stream-preview');
      if(!preview)return;
      preview.textContent='';
      preview.hidden=true;
    }

    function abortAssistantStream() {
      clearTimeout(assistantStreamTimer);assistantStreamTimer=null;
      assistantStreamBusy=false;
      clearAssistantPreview();
      const stopButton=$('#assistant-stop');if(stopButton)stopButton.hidden=true;
      const retryButton=$('#assistant-retry');if(retryButton)retryButton.hidden=true;
      setAssistantStatus('');
    }

    function startAssistantStream(reply) {
      const preview=$('#assistant-stream-preview');
      if(!preview)return;
      abortAssistantStream();
      assistantStreamFull=reply||'';
      assistantStreamShown=0;
      assistantStreamBusy=true;
      setAssistantStatus('生成中…');
      const stopButton=$('#assistant-stop');if(stopButton)stopButton.hidden=false;
      const retryButton=$('#assistant-retry');if(retryButton)retryButton.hidden=true;
      const chunkSize=Math.max(4,Math.ceil(assistantStreamFull.length/assistantStreamChunkCount));
      const pushNext=()=>{
        try{
          if(!assistantStreamBusy)return;
          assistantStreamShown=Math.min(assistantStreamFull.length,assistantStreamShown+chunkSize);
          preview.textContent=assistantStreamFull.slice(0,assistantStreamShown);
          preview.hidden=false;
          if(assistantStreamShown>=assistantStreamFull.length){finishAssistantStream();return;}
          assistantStreamTimer=setTimeout(pushNext,assistantStreamChunkMs);
        }catch(error){
          failAssistantStream();
        }
      };
      pushNext();
    }

    function finishAssistantStream() {
      clearTimeout(assistantStreamTimer);assistantStreamTimer=null;
      assistantStreamBusy=false;
      clearAssistantPreview();
      appendAssistantMessage(assistantStreamFull);
      setAssistantStatus('已完成');
      const stopButton=$('#assistant-stop');if(stopButton)stopButton.hidden=true;
      const retryButton=$('#assistant-retry');if(retryButton)retryButton.hidden=true;
    }

    function stopAssistantStream() {
      clearTimeout(assistantStreamTimer);assistantStreamTimer=null;
      const partial=assistantStreamShown>0?assistantStreamFull.slice(0,assistantStreamShown):'';
      assistantStreamBusy=false;
      clearAssistantPreview();
      if(partial)appendAssistantMessage(partial);
      setAssistantStatus('已停止');
      const stopButton=$('#assistant-stop');if(stopButton)stopButton.hidden=true;
      const retryButton=$('#assistant-retry');if(retryButton)retryButton.hidden=false;
    }

    function failAssistantStream() {
      clearTimeout(assistantStreamTimer);assistantStreamTimer=null;
      assistantStreamBusy=false;
      clearAssistantPreview();
      setAssistantStatus('生成失败');
      const stopButton=$('#assistant-stop');if(stopButton)stopButton.hidden=true;
      const retryButton=$('#assistant-retry');if(retryButton)retryButton.hidden=false;
    }

    function retryAssistantStream() {
      const prompt=(assistantStreamPrompt||'').trim().slice(0,1000);
      if(!prompt)return;
      const retryButton=$('#assistant-retry');if(retryButton)retryButton.hidden=true;
      assistantStreamPrompt=prompt;
      startAssistantStream(assistantReplyFor(prompt));
    }

    $('#assistant-stop').addEventListener('click',stopAssistantStream);
    $('#assistant-retry').addEventListener('click',retryAssistantStream);
