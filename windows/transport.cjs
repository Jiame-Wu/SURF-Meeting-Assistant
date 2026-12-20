'use strict';
const {EventEmitter}=require('node:events');

// Both HTTPS and WSS must use the same Chromium session so Windows proxy/PAC
// settings and certificate trust are applied consistently. Keep keys in main.
class ChromiumSocket extends EventEmitter {
  constructor(WebSocketClass, session, url, options) {
    super(); this.terminated=false;
    this.raw=new WebSocketClass(url,{headers:options.headers,session,useSessionCookies:false});
    this.raw.binaryType='nodebuffer';
    this.raw.addEventListener('open',()=>{if(!this.terminated)this.emit('open');});
    this.raw.addEventListener('message',event=>{
      if(this.terminated)return;
      const data=typeof event.data==='string' || Buffer.isBuffer(event.data) ? event.data : Buffer.from(event.data);
      this.emit('message',data);
    });
    // Chromium reports the actionable network error in the following close event.
    this.raw.addEventListener('error',event=>{this.lastError=event.error || Error(event.message || 'ERR_FAILED');});
    this.raw.addEventListener('close',event=>{
      if(this.terminated)return;
      if(this.lastError || event.code===1006)this.emit('error',event.reason ? Error(event.reason) : this.lastError || Error('ERR_CONNECTION_CLOSED'));
      if(!this.terminated)this.emit('close',event.code,event.reason);
    });
  }
  get readyState(){return this.raw.readyState;}
  get bufferedAmount(){return this.raw.bufferedAmount;}
  send(data){if(!this.terminated)this.raw.send(data);}
  terminate(){if(this.terminated)return;this.terminated=true;this.raw.close();}
}
function createTransport(session,WebSocketClass) {
  if(typeof session.fetch!=='function' || typeof WebSocketClass!=='function')throw Error('网络组件不可用，请重新安装当前版本。');
  return {
    fetchImpl:(url,options)=>session.fetch(url,{...options,credentials:'omit',cache:'no-store'}),
    makeSocket:(url,options)=>new ChromiumSocket(WebSocketClass,session,url,options)
  };
}
function networkError(error,stage='回答') {
  const message=String(error?.message || error || '操作失败。');
  const cause=error?.cause;
  const code=String(cause?.code || error?.code || message.match(/(?:net::)?(ERR_[A-Z_]+|ENOTFOUND|EAI_AGAIN|ECONNREFUSED|ECONNRESET|ETIMEDOUT|[A-Z_]*CERT[A-Z_]*)/)?.[1] || '');
  const network=/fetch failed|failed to fetch|network|net::|socket|connect/i.test(message) || /^(ERR_|EAI_|ECONN|ETIMEDOUT|ENOTFOUND)/.test(code) || /CERT/.test(code);
  if(!network)return message;
  let hint='请确认这台电脑能访问 OpenAI API；如果使用代理，请开启系统代理后完全退出并重新打开软件。';
  if(/PROXY|TUNNEL|ECONNREFUSED/.test(code))hint='代理连接失败，请确认代理程序正在运行、系统代理已开启；再完全退出并重新打开软件。';
  else if(/NAME_NOT_RESOLVED|ENOTFOUND|EAI_AGAIN/.test(code))hint='域名解析失败，请检查网络连接和当前 DNS / 代理配置。';
  else if(/CERT|SSL/.test(code))hint='安全连接的证书校验失败，请检查电脑日期、网络证书或联系网络管理员。';
  else if(/TIMED_OUT|ETIMEDOUT/.test(code))hint='网络连接超时，请检查网络和代理后重试。';
  const detail=code || message.slice(0,220);
  return `${stage}接口未连通。${hint}（${detail}）`;
}
module.exports={ChromiumSocket,createTransport,networkError};
