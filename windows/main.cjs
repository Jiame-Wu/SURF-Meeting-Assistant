'use strict';
const {app,BrowserWindow,ipcMain,session,desktopCapturer,clipboard,dialog,Menu,net} = require('electron');
const fs=require('node:fs'), path=require('node:path'), {pathToFileURL}=require('node:url');
const {Engine}=require('./engine.cjs');
const {createTransport}=require('./transport.cjs');
const {Materials}=require('./materials.cjs');
const crypto=require('node:crypto');
const imports=new Map();
let win,engine,captureArmed=false,captureGranted=false;
const root=__dirname, homeURL=pathToFileURL(path.join(root,'index.html')).href;
const trusted=event=>{if(!win || event.sender!==win.webContents || event.senderFrame?.url!==homeURL)throw Error('请求来源无效。');};
const send=(name,value)=>{if(win && !win.isDestroyed())win.webContents.send(name,value);};
app.setAppUserModelId('local.surf.meeting-assistant.windows');
if(!app.requestSingleInstanceLock())app.quit();
else {
  app.on('second-instance',()=>{if(win){if(win.isMinimized())win.restore();win.show();win.focus();}});
  app.whenReady().then(()=>{
    const resources=name=>fs.readFileSync(path.join(root,'resources',name),'utf8');
    const ses=session.fromPartition('surf-session',{cache:false});
    const library=new Materials({filename:path.join(app.getPath('userData'),'background-library.json'),paper:resources('paper.txt'),literature:resources('literature.md')});
    engine=new Engine({paper:resources('paper.txt'),literature:resources('literature.md'),instructions:resources('general-instructions.txt'),library,...createTransport(ses,net.WebSocket),onState:state=>send('state',state),onStop:()=>{captureArmed=false;captureGranted=false;send('stop-capture');}});
    engine.error=library.warning;
    ses.setPermissionCheckHandler((contents,permission)=>captureArmed && contents===win?.webContents && ['display-capture','media'].includes(permission));
    ses.setPermissionRequestHandler((contents,permission,callback)=>callback(captureArmed && contents===win?.webContents && ['display-capture','media'].includes(permission)));
    ses.setDisplayMediaRequestHandler(async(request,callback)=>{
      if(!captureArmed || captureGranted || request.frame?.url!==homeURL || process.platform!=='win32')return callback({});
      captureGranted=true;
      try {const sources=await desktopCapturer.getSources({types:['screen'],thumbnailSize:{width:0,height:0},fetchWindowIcons:false});if(!sources.length)return callback({});callback({video:sources[0],audio:'loopback'});}
      catch {callback({});}
    });
    win=new BrowserWindow({width:1230,height:860,minWidth:900,minHeight:650,title:'SURF Meeting Assistant',icon:path.join(root,'resources','icon.png'),backgroundColor:'#f8fbfa',webPreferences:{preload:path.join(root,'preload.cjs'),contextIsolation:true,nodeIntegration:false,sandbox:true,partition:'surf-session',spellcheck:false}});
    Menu.setApplicationMenu(null);
    win.webContents.setWindowOpenHandler(()=>({action:'deny'}));
    win.webContents.on('will-navigate',(event,url)=>{if(url!==homeURL)event.preventDefault();});
    win.webContents.on('will-attach-webview',event=>event.preventDefault());
    win.webContents.on('render-process-gone',()=>engine.stop());
    win.on('closed',()=>{engine.stop();engine.key='';win=null;app.quit();});
    const handle=(name,fn)=>ipcMain.handle(name,async(event,...args)=>{try{trusted(event);return {ok:true,value:await fn(...args)};}catch(error){const message=engine.safeError(error.message);engine.error=message;engine.emit();return {ok:false,error:message};}});
    handle('bootstrap',()=>({state:engine.snapshot(),platform:process.platform,version:app.getVersion(),paperName:'paper.txt'}));
    handle('settings',options=>engine.configure(options));
    handle('pick-documents',async()=>{
      engine.idle();imports.clear();const result=await dialog.showOpenDialog(win,{title:'添加背景资料',properties:['openFile','multiSelections'],filters:[{name:'背景资料',extensions:['pdf','txt','md']}]});
      if(result.canceled)return [];if(result.filePaths.length>10)throw Error('一次最多添加 10 份资料。');const files=[];
      for(const filename of result.filePaths){const stat=await fs.promises.stat(filename);if(stat.size>8*1024*1024)throw Error('单个文件不能超过 8 MB，请使用较小的文字版资料。');const bytes=await fs.promises.readFile(filename),id=crypto.randomUUID();imports.set(id,{name:path.basename(filename),at:Date.now()});files.push({token:id,name:path.basename(filename),pdf:path.extname(filename).toLowerCase()==='.pdf',bytes:new Uint8Array(bytes)});}return files;
    });
    handle('add-document',({token,text,role,pages})=>{engine.idle();const selected=imports.get(token);if(!selected || Date.now()-selected.at>600000)throw Error('导入已过期，请重新选择文件。');const id=library.add({name:selected.name,text,role,pages});imports.delete(token);engine.materialsChanged();return id;});
    handle('edit-document',(id,changes)=>{engine.idle();library.update(id,changes);engine.materialsChanged();});
    handle('remove-document',id=>{engine.idle();library.remove(id);engine.materialsChanged();});
    handle('preview-document',id=>library.preview(id));
    handle('library-mode',mode=>{engine.idle();library.setMode(mode);engine.materialsChanged();});
    handle('restore-documents',()=>{engine.idle();library.restore();engine.materialsChanged();});
    handle('arm-capture',()=>{if(process.platform!=='win32')throw Error('系统音频捕获仅适用于 Windows；当前电脑可以测试离线演示和手动问答。');if(!engine.key)throw Error('请先在设置中填写 API 密钥。');captureArmed=true;captureGranted=false;return true;});
    handle('start',()=>engine.start());handle('stop',()=>engine.stop());
    handle('question',text=>engine.question(text));handle('latest',()=>engine.latest());handle('flush',()=>engine.flush());handle('demo',()=>engine.demo());handle('clear',()=>engine.clear());handle('show-card',id=>engine.showCard(id));
    handle('pin',value=>win.setAlwaysOnTop(!!value));handle('copy',()=>clipboard.writeText(engine.current.answer));
    handle('export',async()=>{const result=await dialog.showSaveDialog(win,{title:'导出问答记录',defaultPath:'SURF-meeting-notes.txt',filters:[{name:'文本文件',extensions:['txt']}]});if(!result.canceled && result.filePath)await fs.promises.writeFile(result.filePath,engine.exportText(),'utf8');});
    ipcMain.on('audio',(event,packet)=>{try{trusted(event);engine.audio(packet);}catch{engine.fail('音频传输异常，已停止监听。');}});
    win.loadFile(path.join(root,'index.html'));
  });
  app.on('before-quit',()=>{engine?.stop();if(engine)engine.key='';});
  app.on('window-all-closed',()=>app.quit());
}
