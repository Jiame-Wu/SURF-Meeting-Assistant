const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {Materials}=require('../materials.cjs'),{Engine}=require('../engine.cjs'),{sessionConfig}=require('../core.js');
const temp=()=>fs.mkdtempSync(path.join(os.tmpdir(),'surf-library-test-'));
test('Local library persists added PDFs, ownership, selections and mode across restart',()=>{
  const folder=temp(),filename=path.join(folder,'library.json');
  try{const lib=new Materials({filename,paper:'Device paper',literature:'References'});const id=lib.add({name:'Algorithm.pdf',text:'PAGE 1\nAlgorithm results',pages:1});lib.update(id,{role:'self',name:'My algorithm'});lib.update('surf-paper',{enabled:false});lib.setMode('interview');const loaded=new Materials({filename,paper:'New seed must not overwrite edits'});assert.equal(loaded.mode,'interview');assert.equal(loaded.docs.find(x=>x.id===id).role,'self');assert.equal(loaded.docs.find(x=>x.id==='surf-paper').enabled,false);assert.equal(loaded.preview(id).text,'PAGE 1\nAlgorithm results');assert(!JSON.stringify(loaded.summary()).includes('Algorithm results'));assert.match(loaded.style(),/Do not invent experience/);}finally{fs.rmSync(folder,{recursive:true,force:true});}
});
test('Only selected documents enter requests and SURF constraints apply only when its paper is selected',()=>{
  const lib=new Materials({paper:'SURF_DEVICE_CONTENT',literature:'EXTERNAL_CONTENT'}),id=lib.add({name:'Algorithms',text:'ALGORITHM_CONTENT'});
  lib.update('surf-paper',{enabled:false});lib.update('surf-literature',{enabled:false});let prompt=lib.context();assert(prompt.includes('ALGORITHM_CONTENT'));assert(!prompt.includes('SURF_DEVICE_CONTENT'));assert(!prompt.includes('EXTERNAL_CONTENT'));assert(!prompt.includes('fictional temperature sensor'));assert(prompt.includes('reference work by others'));
  lib.update(id,{role:'self'});assert(lib.context().includes('user-provided own work'));lib.update('surf-paper',{enabled:true});assert(lib.context().includes('SOURCE-SPECIFIC SURF CONSTRAINTS'));
  lib.update(id,{id:'surf-paper',text:'replacement',kind:'builtin'});assert.equal(lib.preview(id).text,'ALGORITHM_CONTENT');
});
test('Empty library remains empty on restart and can retell without background',()=>{
  const folder=temp(),filename=path.join(folder,'library.json');try{const lib=new Materials({filename,paper:'Old paper'});lib.remove('surf-paper');const next=new Materials({filename,paper:'Old paper'});assert.equal(next.docs.length,0);assert.throws(()=>next.context(),/至少/);next.setMode('retell-zh');assert(next.context().includes('[]'));assert(next.style().includes('Chinese'));next.restore();assert.equal(next.docs.length,1);}finally{fs.rmSync(folder,{recursive:true,force:true});}
});
test('Oversized, empty and duplicate imports fail without truncation or data loss',()=>{
  const lib=new Materials();assert.throws(()=>lib.add({name:'Empty',text:' '}),/无效/);assert.throws(()=>lib.add({name:'Too big',text:'x'.repeat(200001)}),/20 万/);lib.add({name:'One',text:'x'.repeat(100000)});assert.throws(()=>lib.add({name:'One',text:'x'.repeat(100000)}),/已经/);const second=lib.add({name:'Two',text:'y'.repeat(100000)});assert.throws(()=>lib.context(),/16 万/);lib.update(second,{enabled:false});assert.equal(lib.summary().selectedChars,100000);assert(lib.context().includes('x'.repeat(100000)));assert(!lib.context().includes('y'.repeat(100000)));
});
test('Corrupt storage and disk failures preserve original files and in-memory edits',()=>{
  const folder=temp(),filename=path.join(folder,'library.json');try{fs.writeFileSync(filename,'BROKEN ORIGINAL');const broken=new Materials({filename,paper:'fallback'});assert.match(broken.warning,/读取失败/);assert.throws(()=>broken.add({name:'New',text:'New content'}),/读取失败/);assert.equal(fs.readFileSync(filename,'utf8'),'BROKEN ORIGINAL');const blocker=path.join(folder,'blocker');fs.writeFileSync(blocker,'original');const fail=new Materials({filename:path.join(blocker,'library.json'),paper:'old'});assert.throws(()=>fail.add({name:'new',text:'new'}),/保存/);assert.equal(fail.docs.length,1);assert.equal(fs.readFileSync(blocker,'utf8'),'original');}finally{fs.rmSync(folder,{recursive:true,force:true});}
});
test('Changing materials preserves history but removes previous scene from answer context',()=>{
  const lib=new Materials({paper:'Device'}),e=new Engine({paper:'',literature:'',instructions:'Ground in sources.',library:lib});e.lines=[{text:'OLD MEETING',revision:0}];e.cards=[{question:'OLD QUESTION',answer:'Completed',revision:0}];lib.setMode('retell-en');e.materialsChanged();const request=e.buildRequest({text:'NEW PASSAGE',forced:false});assert.equal(e.cards.length,1);assert(!request.input.includes('OLD MEETING'));assert(!request.input.includes('OLD QUESTION'));assert(request.input.includes('NEW PASSAGE'));assert(request.instructions.includes('Do not require a question'));assert(request.instructions.includes('Retell the latest passage'));e.listening=true;assert.throws(()=>e.idle(),/停止/);e.listening=false;e.stop();
});
test('Generic transcription does not bias algorithm/interview speech toward temperature sensing',()=>{
  const config=sessionConfig({surf:false}).session.audio.input.transcription;assert.deepEqual(config.keywords,[]);assert(!config.prompt.includes('temperature'));assert.equal(config.languages[0],'en');
});
