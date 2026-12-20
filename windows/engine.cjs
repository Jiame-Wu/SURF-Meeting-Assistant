'use strict';
const WebSocket = require('ws');
const {SpeechGate, TranscriptLedger, envelope, SSEDecoder, sessionConfig} = require('./core.js');
const crypto = require('node:crypto');
const {networkError}=require('./transport.cjs');
const {Materials}=require('./materials.cjs');
const DEMO = {
  question:'Does the smoothing filter improve accuracy?',
  answer:'We only tested how much the readings fluctuate. In a short bench test, a five-sample moving average reduced the standard deviation from 0.6 to 0.3 degrees Celsius. That tells us the readings were steadier. We did not compare them with a calibrated thermometer, so we cannot say whether they were closer to the true temperature.',
  support:'Illustrative bench notes, section 1. Scripted offline example.'
};
class Engine {
  constructor({paper, literature, instructions, library=null, onState=()=>{}, onStop=()=>{}, makeSocket=(url, options)=>new WebSocket(url,options), fetchImpl=fetch, timeout=20000}) {
    Object.assign(this,{paper,literature,instructions,onState,onStop,makeSocket,fetchImpl,timeout});
    this.key=''; this.settings={model:'gpt-5.5',auto:true,web:false,threshold:.004}; this.lines=[]; this.cards=[]; this.current={question:'',answer:'',support:''};
    this.status='已停止 · 音频接入已关闭'; this.error=''; this.epoch=0; this.listening=false; this.starting=false; this.answering=false; this.jobs=[]; this.partial=''; this.level=0; this.demoMode=false;
    this.gate=new SpeechGate(); this.ledger=new TranscriptLedger();
    this.library=library || new Materials({paper,literature});this.revision=0;
  }
  snapshot() { return {status:this.status,error:this.error,listening:this.listening,starting:this.starting,answering:this.answering,lines:this.lines,partial:this.partial,level:this.level,current:this.current,cards:this.cards,demo:this.demoMode,hasKey:!!this.key,settings:this.settings,library:this.library.summary()}; }
  idle(){if(this.listening || this.starting || this.answering)throw Error('请先停止监听和回答，再修改背景资料。');}
  materialsChanged(){this.revision++;this.endDemo();this.current={question:'',answer:'',support:''};this.error=this.library.warning;this.emit();}
  emit() { this.onState(this.snapshot()); }
  configure(options) {
    if (this.listening || this.starting || this.answering) throw Error('请先停止监听和回答，再修改设置。');
    if (typeof options.key==='string') this.key=options.key.trim();
    if (typeof options.model==='string') {if(!/^[a-zA-Z0-9._-]{1,100}$/.test(options.model.trim()))throw Error('请填写有效的模型名称。');this.settings.model=options.model.trim();}
    if (typeof options.auto==='boolean') this.settings.auto=options.auto;
    if (typeof options.web==='boolean') this.settings.web=options.web;
    if (Number.isFinite(options.threshold)) this.settings.threshold=Math.max(.001,Math.min(.025,options.threshold));
    this.error=''; this.emit();
  }
  async start() {
    if (!this.key) throw Error('请先在设置中填写自己的 OpenAI API 密钥。');
    if (this.starting || this.listening || this.answering) throw Error('当前操作尚未完成，请先停止。');
    this.library.context();
    this.endDemo(); const token=++this.epoch; this.starting=true; this.error=''; this.partial=''; this.gate=new SpeechGate(this.settings.threshold); this.ledger=new TranscriptLedger();
    this.status='正在连接英语转写接口…'; this.emit();
    let ws;
    try {
      ws=this.makeSocket('wss://api.openai.com/v1/realtime?intent=transcription',{headers:{Authorization:`Bearer ${this.key}`},handshakeTimeout:this.timeout, maxPayload:2*1024*1024});
      this.socket=ws;
      await new Promise((resolve,reject)=>{
        let settled=false;
        const done=(error)=>{ if(settled)return; settled=true; clearTimeout(timer); this.rejectStart=null; error?reject(error):resolve(); };
        const timer=setTimeout(()=>done(Error('转写接口连接超时，请检查网络后重试。')),this.timeout);
        this.rejectStart=()=>done(Error('已停止连接。'));
        ws.on('open',()=>{ if(token!==this.epoch) return done(Error('已停止连接。')); ws.send(JSON.stringify(sessionConfig({surf:this.library.docs.some(x=>x.enabled && x.id==='surf-paper')}))); });
        ws.on('message',(data)=>{
          if(token!==this.epoch)return;
          let event; try {event=JSON.parse(data.toString());} catch {done(Error('转写接口返回了无法识别的数据。')); return;}
          if(event.type==='error') {
            const error=Error(this.safeError(event.error?.message || '转写接口出错。'));
            if(!settled)done(error); else this.fail(error.message); return;
          }
          if(['session.updated','transcription_session.updated'].includes(event.type))done();
          this.transcription(event);
        });
        ws.on('error',error=>{ if(token!==this.epoch)return; const message=networkError(error,'转写');if(!settled)done(Error(message));else this.fail(message); });
        ws.on('close',()=>{ if(token!==this.epoch)return; if(!settled)done(Error('转写连接在启动时关闭，请检查密钥、网络和 API 额度。')); else this.fail('转写连接已断开，请重新开始监听。'); });
        ws.on('unexpected-response',(_, response)=>{ if(token!==this.epoch)return; done(Error(`转写接口拒绝连接（HTTP ${response.statusCode}），请检查 API 密钥、余额、模型访问权限和网络。`)); });
      });
      if(token!==this.epoch)throw Error('已停止连接。');
      this.starting=false; this.listening=true; this.status='正在监听 · Windows 系统播放音频'; this.emit();
    } catch(error) {
      if(token===this.epoch) this.fail(error.message);
      if(ws && ws.readyState!==WebSocket.CLOSED) ws.terminate();
      throw Error(this.safeError(error.message));
    }
  }
  safeError(message) { let value=String(message || '操作失败。'); if(this.key)value=value.split(this.key).join('[密钥已隐藏]'); return value.slice(0,1200); }
  fail(message) { this.stop(); this.error=this.safeError(message); this.emit(); }
  stop() {
    ++this.epoch; clearTimeout(this.autoTimer); this.autoPassage=''; this.jobs=[]; this.starting=false; this.listening=false; this.level=0; this.partial='';
    this.rejectStart?.(); this.rejectStart=null;
    if(this.socket) { const ws=this.socket; this.socket=null; ws.terminate(); }
    this.abort?.abort(); this.abort=null; this.answering=false;
    if(this.beforeAnswer) this.current=this.beforeAnswer; this.beforeAnswer=null;
    this.status='已停止 · 音频接入已关闭'; this.onStop(); this.emit();
  }
  audio(packet) {
    if(!this.listening || !this.socket || this.socket.readyState!==WebSocket.OPEN)return;
    if(!(packet.pcm instanceof Uint8Array) || packet.pcm.byteLength!==4800 || !Number.isFinite(packet.rms))return;
    this.level=Math.max(0,Math.min(1,packet.rms*10));
    if(this.socket.bufferedAmount>2*1024*1024) {this.fail('网络发送过慢，已停止监听以避免积压音频。恢复网络后重试。');return;}
    const {audio,commit}=this.gate.consume(packet.pcm,packet.rms);
    if(audio.length)this.socket.send(JSON.stringify({type:'input_audio_buffer.append',audio:Buffer.from(audio).toString('base64')}));
    if(commit)this.socket.send(JSON.stringify({type:'input_audio_buffer.commit'}));
    this.emit();
  }
  flush() { if(this.listening && this.gate.flush())this.socket.send(JSON.stringify({type:'input_audio_buffer.commit'})); }
  transcription(event) {
    const ready=this.ledger.ingest(event); this.partial=this.ledger.partialText;
    if(event.type==='conversation.item.input_audio_transcription.failed')this.error='有一段音频转写失败；可手动输入问题。';
    for(const text of ready) if(text.trim()) {
      this.lines.push({text:text.trim(),at:new Date().toISOString(),revision:this.revision}); if(this.lines.length>500)this.lines.shift();
      if(this.settings.auto) {
        this.autoPassage=(this.autoPassage || '')+' '+text; clearTimeout(this.autoTimer);
        this.autoTimer=setTimeout(()=>{const passage=this.autoPassage;this.autoPassage='';this.queue(passage,false);},1100);
      }
    }
    this.emit();
  }
  question(text) { this.queue(String(text).trim(),true); }
  latest() { const text=this.lines.filter(x=>(x.revision||0)===this.revision).at(-1)?.text; if(text)this.queue(text,true); else throw Error('当前资料场景下还没有会议字幕。'); }
  queue(text,forced) {
    if(!text?.trim())return;
    if(!this.key)throw Error('请先在设置中填写 OpenAI API 密钥。');
    if(text.length>12000)throw Error('问题太长，请缩短后重试。');
    this.library.context();
    this.endDemo(); this.error='';
    if(forced) this.jobs.unshift({text,forced});
    else { const pending=this.jobs.find(job=>!job.forced); if(pending)pending.text=(pending.text+'\n'+text).slice(-12000); else this.jobs.push({text,forced}); }
    if(this.jobs.length>20)this.jobs.length=20;
    this.runNext();
  }
  buildRequest(job) {
    const policy=this.library.mode.startsWith('retell')?'Retell the LATEST passage. Do not require a question.':job.forced ? 'The LATEST passage is a request that must be answered.' : 'Determine whether the LATEST passage contains a completed question or an implicit request addressed to the presenter. If it is only a presentation statement, noise, an unfinished question, or repeats an already answered question without new detail, return exactly NONE. Use earlier context to resolve short follow-up questions; never answer an earlier question merely because it appears in context.';
    const body={model:this.settings.model,instructions:policy+'\n'+this.instructions+'\n'+this.library.style()+this.library.context(),input:'EARLIER MEETING CONTEXT:\n'+this.lines.filter(x=>(x.revision||0)===this.revision).slice(-10).map(x=>x.text).join('\n')+'\nALREADY ANSWERED:\n'+this.cards.filter(x=>(x.revision||0)===this.revision).slice(-6).map(x=>x.question).join('\n')+'\nLATEST PASSAGE:\n'+job.text,stream:true,store:false,max_output_tokens:3500,reasoning:{effort:'low'}};
    if(this.settings.web)body.tools=[{type:'web_search'}]; return body;
  }
  async runNext() {
    if(this.answering || !this.jobs.length)return;
    const job=this.jobs.shift(), token=this.epoch, previous={...this.current}; this.beforeAnswer=previous; this.answering=true; this.emit();
    const controller=new AbortController(); this.abort=controller; const timer=setTimeout(()=>controller.abort(),150000);
    try {
      const response=await this.fetchImpl('https://api.openai.com/v1/responses',{method:'POST',headers:{Authorization:`Bearer ${this.key}`,'Content-Type':'application/json'},body:JSON.stringify(this.buildRequest(job)),signal:controller.signal});
      if(!response.ok) {let message=`回答接口请求失败（HTTP ${response.status}）。`;try{const data=await response.json();message=data.error?.message || message;}catch{}throw Error(this.safeError(message));}
      if(!response.body)throw Error('回答接口没有返回内容。');
      const decoder=new TextDecoder(), parser=new SSEDecoder(); let raw='',completed=false;
      const ingest=events=>{for(const event of events) {
        if(event.type==='response.output_text.delta') {raw+=event.delta || '';const result=envelope(raw);if(result.answer)this.current={question:result.question,answer:result.answer,support:result.support};}
        if(['response.failed','response.incomplete','error'].includes(event.type))throw Error(event.response?.error?.message || event.error?.message || '回答未完整生成，请重试。');
        if(event.type==='response.completed')completed=true;
      }};
      for await(const chunk of response.body) {if(token!==this.epoch)return;ingest(parser.push(decoder.decode(chunk,{stream:true})));this.emit();}
      ingest(parser.push(decoder.decode(),true));
      if(token!==this.epoch)return;
      if(!completed)throw Error('连接提前结束，回答未完成。');
      const result=envelope(raw);
      if(!result.none) {
        if(!result.question || !result.answer)throw Error('回答格式异常，请重试。');
        this.current={question:result.question,answer:result.answer,support:result.support};this.cards.push({...this.current,id:crypto.randomUUID(),at:new Date().toISOString(),revision:this.revision});if(this.cards.length>100)this.cards.shift();
      }
    } catch(error) {if(token===this.epoch){this.current=previous;this.error=controller.signal.aborted?'回答超时，请检查网络后重试。':this.safeError(networkError(error,'回答'));}}
    finally {clearTimeout(timer);if(token===this.epoch){this.answering=false;this.abort=null;this.beforeAnswer=null;this.emit();this.runNext();}}
  }
  endDemo() {if(this.demoMode){this.lines=[];this.cards=[];this.current={question:'',answer:'',support:''};this.demoMode=false;}}
  demo() { this.stop();this.error='';this.demoMode=true;this.current={...DEMO};this.lines=[{text:DEMO.question,at:new Date().toISOString()}];this.cards=[{...DEMO,id:'demo',at:new Date().toISOString()}];this.status='离线演示 · 未监听、未调用接口';this.emit(); }
  clear() { if(this.listening || this.starting || this.answering)throw Error('请先停止，再清空记录。');this.lines=[];this.cards=[];this.current={question:'',answer:'',support:''};this.partial='';this.error='';this.demoMode=false;this.emit(); }
  showCard(id) {if(this.answering)throw Error('请等待当前回答完成。');const card=this.cards.find(x=>x.id===id);if(card)this.current={question:card.question,answer:card.answer,support:card.support};this.emit();}
  exportText() { return `SURF Meeting Assistant Windows v1.3.0\nScene: ${this.library.mode}\nEnabled background: ${this.library.docs.filter(x=>x.enabled).map(x=>x.name).join(", ")}\n${this.demoMode?'OFFLINE DEMO — scripted example\n':''}\nTRANSCRIPT\n`+this.lines.map(x=>`${x.at} ${x.text}`).join('\n')+'\n\nANSWERS\n'+this.cards.map(x=>`QUESTION: ${x.question}\nANSWER:\n${x.answer}\nSUPPORT:\n${x.support}`).join('\n\n'); }
}
module.exports={Engine,DEMO};
