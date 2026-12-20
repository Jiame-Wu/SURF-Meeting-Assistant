'use strict';
const $=id=>document.getElementById(id), api=window.surf;
let state, stream, context, source, processor, muted, fontSize=27, busy=false, run=0, importing=false, librarySignature='';
const sceneNames={qa:'研究问答 · 英文',interview:'面试回答 · 英文','retell-zh':'忠实转述 · 中文','retell-en':'忠实转述 · 英文'};
async function call(name,...args) {const result=await api[name](...args);if(!result.ok)throw Error(result.error);return result.value;}
function showError(message){$('error').textContent=message;$('errorBanner').hidden=!message;}
function safe(fn){return async(...args)=>{try{await fn(...args);}catch(error){showError(error.message);}};}
function render(value) {
  state=value;
  $('status').textContent=value.status;$('statusDot').classList.toggle('live',value.listening);$('volume').value=value.level;
  showError(value.error);$('listenButton').textContent=value.listening || value.starting ? '停止监听' : '开始监听';
  $('settingsButton').disabled=value.listening || value.starting || value.answering;
  $('materialsButton').disabled=value.listening || value.starting || value.answering || importing;
  $('listenButton').disabled=importing;
  $('answerButton').disabled=importing || !value.hasKey || value.starting;
  const retell=value.library?.mode.startsWith('retell');$('autoLabel').textContent=retell?'自动转述新的语音段':'自动识别提问并生成回答';$('answerHeading').textContent=retell?'✦ YOUR RETELLING':'✦ YOUR SPOKEN ANSWER';$('welcomeTitle').textContent=retell?'Ready when the next passage comes.':'Ready when the question comes.';$('latestButton').textContent=retell?'转述最近一段':'回答最近一段';$('answerButton').textContent=retell?'转述':'回答';$('manual').placeholder=retell?'输入需要转述的内容…':'手动输入英文问题…';
  if(value.library){$('sceneLabel').textContent=sceneNames[value.library.mode];$('libraryStatus').textContent=`Windows v1.3.0 · 已启用 ${value.library.docs.filter(x=>x.enabled).length} / ${value.library.docs.length} 份资料`;renderLibrary();}
  $('demoButton').disabled=value.listening || value.starting || value.answering;
  $('auto').checked=value.settings.auto;$('auto').disabled=value.listening || value.starting || value.answering;
  $('latestButton').disabled=!value.lines.length || !value.hasKey || value.starting || importing;
  $('flushButton').disabled=!value.listening;
  $('answerButton').disabled=importing || !value.hasKey || value.starting;
  $('copyButton').disabled=!value.current.answer;
  $('exportButton').disabled=!value.cards.length && !value.lines.length;
  $('clearButton').disabled=value.listening || value.starting || value.answering;
  $('generating').hidden=!value.answering;$('cancelButton').hidden=!value.answering;
  $('historyButton').textContent=`问答记录 ${value.cards.length}`;
  const transcript=$('transcript'), nearEnd=transcript.scrollHeight-transcript.scrollTop-transcript.clientHeight<90;
  const content=value.lines.map(x=>x.text).join('\n')+'\n'+value.partial;
  if(transcript.dataset.content!==content){transcript.replaceChildren();for(const line of value.lines){const p=document.createElement('p');p.textContent=line.text;transcript.append(p);}if(value.partial){const p=document.createElement('p');p.className='partial';p.textContent=value.partial;transcript.append(p);}if(!value.lines.length && !value.partial){const p=document.createElement('p');p.className='placeholder';p.textContent='英文会议字幕将在这里显示。\n先在设置中填写 API 密钥，再打开 Zoom 并开始监听。';transcript.append(p);}transcript.dataset.content=content;if(nearEnd)transcript.scrollTop=transcript.scrollHeight;}
  const answerScroll=$('answerScroll'), answerNearEnd=answerScroll.scrollHeight-answerScroll.scrollTop-answerScroll.clientHeight<90;
  $('welcome').hidden=!!value.current.answer;$('answerContent').hidden=!value.current.answer;$('demoLabel').hidden=!value.demo;
  $('question').textContent=value.current.question;$('answer').textContent=value.current.answer;$('support').textContent=value.current.support;
  if(answerNearEnd && value.answering)answerScroll.scrollTop=answerScroll.scrollHeight;
}
async function stopAudio(){++run;if(processor){processor.port.onmessage=null;processor.disconnect();processor=null;}source?.disconnect();source=null;muted?.disconnect();muted=null;if(stream){for(const track of stream.getTracks())track.stop();stream=null;}if(context){const previous=context;context=null;try{await previous.close();}catch{}}}
async function startAudio(){
  const token=++run;await call('armCapture');
  const capture=await navigator.mediaDevices.getDisplayMedia({video:{frameRate:1,width:16,height:16},audio:true});
  if(token!==run){capture.getTracks().forEach(track=>track.stop());return;}
  stream=capture;
  if(!stream.getAudioTracks().length)throw Error('Windows 没有提供系统播放音频。请确认 Zoom 已加入电脑音频，且电脑有可用的扬声器或耳机输出设备。');
  const audioContext=new AudioContext({sampleRate:24000});context=audioContext;
  if(context.sampleRate!==24000)throw Error('当前音频设备无法建立 24 kHz 音频通道。');
  await context.audioWorklet.addModule('audio-worklet.js');
  if(token!==run)return;
  source=context.createMediaStreamSource(new MediaStream(stream.getAudioTracks()));
  processor=new AudioWorkletNode(context,'surf-pcm');muted=context.createGain();muted.gain.value=0;
  source.connect(processor);processor.connect(muted);muted.connect(context.destination);
  processor.port.onmessage=event=>{if(state?.listening && token===run)api.audio(event.data);};
  for(const track of stream.getTracks())track.addEventListener('ended',()=>{if(token===run)safe(()=>call('stop'))();});
  await context.resume();await call('start');
}
$('listenButton').addEventListener('click',safe(async()=>{if(state?.listening || state?.starting || busy){await call('stop');await stopAudio();return;}busy=true;try{await startAudio();}catch(error){await call('stop');await stopAudio();throw error;}finally{busy=false;}}));
api.onStopCapture(()=>{void stopAudio();});api.onState(render);
$('pin').addEventListener('change',safe(()=>call('pin',$('pin').checked)));
$('settingsButton').addEventListener('click',()=>{$('key').value='';$('key').placeholder=state.hasKey?'已有密钥；留空保留，填写可替换':'填写自己的 API 密钥';$('model').value=state.settings.model;$('web').checked=state.settings.web;$('threshold').value=state.settings.threshold;$('thresholdLabel').textContent=state.settings.threshold.toFixed(3);$('settingsDialog').showModal();});
$('settingsClose').addEventListener('click',()=>{$('key').value='';$('settingsDialog').close();});
$('settingsDialog').addEventListener('cancel',()=>{$('key').value='';});
$('threshold').addEventListener('input',()=>{$('thresholdLabel').textContent=Number($('threshold').value).toFixed(3);});
$('settingsForm').addEventListener('submit',safe(async event=>{event.preventDefault();const options={model:$('model').value,web:$('web').checked,auto:$('auto').checked,threshold:Number($('threshold').value)};if($('key').value.trim())options.key=$('key').value;await call('settings',options);$('key').value='';$('settingsDialog').close();}));
$('auto').addEventListener('change',safe(()=>call('settings',{auto:$('auto').checked})));
$('questionForm').addEventListener('submit',safe(async event=>{event.preventDefault();const question=$('manual').value.trim();if(question){await call('question',question);$('manual').value='';}}));
$('latestButton').addEventListener('click',safe(()=>call('latest')));$('flushButton').addEventListener('click',safe(()=>call('flush')));
$('copyButton').addEventListener('click',safe(()=>call('copy')));$('exportButton').addEventListener('click',safe(()=>call('export')));$('clearButton').addEventListener('click',safe(()=>call('clear')));
$('cancelButton').addEventListener('click',safe(()=>call('stop')));$('demoButton').addEventListener('click',safe(()=>call('demo')));
$('smaller').addEventListener('click',()=>{fontSize=Math.max(18,fontSize-2);$('answer').style.fontSize=fontSize+'px';});$('larger').addEventListener('click',()=>{fontSize=Math.min(44,fontSize+2);$('answer').style.fontSize=fontSize+'px';});
$('historyButton').addEventListener('click',()=>{const list=$('history');list.replaceChildren();for(const card of [...state.cards].reverse()){const section=document.createElement('section');section.className='historyCard';const title=document.createElement('strong');title.textContent=card.question;const answer=document.createElement('p');answer.textContent=card.answer;const button=document.createElement('button');button.textContent='显示此回答';button.addEventListener('click',safe(async()=>{await call('showCard',card.id);$('historyDialog').close();}));section.append(title,answer,button);list.append(section);}if(!state.cards.length)list.textContent='还没有问答记录。';$('historyDialog').showModal();});
$('historyClose').addEventListener('click',()=>{$('historyDialog').close();});
function libraryError(message){$('libraryError').textContent=message;$('libraryError').hidden=!message;}
function librarySafe(fn){return async(...args)=>{try{libraryError('');await fn(...args);}catch(error){libraryError(error.message);}};}
function renderLibrary(force=false){
  const lib=state.library,signature=JSON.stringify(lib);if(!force && signature===librarySignature)return;librarySignature=signature;
  $('libraryMode').value=lib.mode;$('selectionSummary').textContent=`已勾选 ${lib.docs.filter(x=>x.enabled).length} 份 · ${lib.selectedChars.toLocaleString()} / ${lib.limit.toLocaleString()} 字符`;
  if(lib.warning)libraryError(lib.warning);else if(lib.selectedChars>lib.limit)libraryError('勾选文字超过 16 万字符；请取消部分勾选后再回答。');
  const list=$('documentList');list.replaceChildren();
  if(!lib.docs.length){list.textContent='还没有资料。点击“添加资料…”或“恢复内置资料”。';return;}
  for(const doc of lib.docs){
    const row=document.createElement('section');row.className='documentRow';
    const checkbox=document.createElement('input');checkbox.type='checkbox';checkbox.checked=doc.enabled;checkbox.setAttribute('aria-label','启用 '+doc.name);checkbox.addEventListener('change',librarySafe(()=>call('editDocument',doc.id,{enabled:checkbox.checked})));
    const info=document.createElement('div');info.className='documentInfo';
    const name=document.createElement('input');name.value=doc.name;name.maxLength=180;name.setAttribute('aria-label','资料名称');name.addEventListener('change',librarySafe(()=>call('editDocument',doc.id,{name:name.value.trim()})));
    const detail=document.createElement('small');detail.textContent=`${doc.pages?doc.pages+' 页 · ':''}${doc.chars.toLocaleString()} 字符${doc.kind==='builtin'?' · 内置':''}`;info.append(name,detail);
    const role=document.createElement('select');role.setAttribute('aria-label','资料身份');for(const [value,title] of [['self','自己的研究 / 经历'],['reference','参考文献 / 他人的工作']]){const option=document.createElement('option');option.value=value;option.textContent=title;role.append(option);}role.value=doc.role;role.addEventListener('change',librarySafe(()=>call('editDocument',doc.id,{role:role.value})));
    const preview=document.createElement('button');preview.textContent='预览';preview.addEventListener('click',librarySafe(async()=>{const result=await call('previewDocument',doc.id);$('previewName').textContent=result.name;$('previewText').value=result.text;$('previewDialog').showModal();}));
    const remove=document.createElement('button');remove.textContent='移除';remove.addEventListener('click',librarySafe(()=>call('removeDocument',doc.id)));
    row.append(checkbox,info,role,preview,remove);list.append(row);
  }
}
$('materialsButton').addEventListener('click',()=>{libraryError('');renderLibrary(true);$('materialsDialog').showModal();});
$('materialsClose').addEventListener('click',()=>{$('materialsDialog').close();});
$('previewClose').addEventListener('click',()=>{$('previewDialog').close();});
$('libraryMode').addEventListener('change',librarySafe(()=>call('libraryMode',$('libraryMode').value)));
$('restoreDocuments').addEventListener('click',librarySafe(()=>call('restoreDocuments')));
$('materialsDialog').addEventListener('cancel',event=>{if(importing)event.preventDefault();});
$('addDocuments').addEventListener('click',librarySafe(async()=>{
  importing=true;render(state);for(const id of ['addDocuments','restoreDocuments','libraryMode','importRole','materialsClose'])$(id).disabled=true;$('documentList').inert=true;
  const failures=[];let imported=0;
  try{
    const files=await call('pickDocuments'),role=$('importRole').value;
    if(!files.length){$('importProgress').textContent='';return;}
    const {readDocument}=await import('./document-reader.mjs');
    for(const [index,file] of files.entries()){
      $('importProgress').textContent=`正在本机读取 ${index+1} / ${files.length}：${file.name}`;
      try{const content=await readDocument(file);await call('addDocument',{token:file.token,role,...content});imported++;}catch(error){failures.push(`${file.name}：${error.message}`);}
    }
    $('importProgress').textContent=files.length?`已添加 ${imported} / ${files.length} 份资料。请点击“预览”核对内容。`:'';
    libraryError(failures.join('\n'));
  }finally{importing=false;for(const id of ['addDocuments','restoreDocuments','libraryMode','importRole','materialsClose'])$(id).disabled=false;$('documentList').inert=false;render(state);}
}));
window.addEventListener('beforeunload',()=>{void stopAudio();});
safe(async()=>{const initial=await call('bootstrap');render(initial.state);})();
