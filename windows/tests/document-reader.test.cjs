const test=require('node:test'),assert=require('node:assert/strict');
test('Local TXT and Markdown imports preserve Chinese, equations and UTF-16 BOM text',async()=>{
  const {readDocument}=await import('../document-reader.mjs');const text='# 算法研究\nLoss = α·L₁ + β·L₂\nMy role: implementation.';const value=await readDocument({bytes:new TextEncoder().encode(text),pdf:false});assert.equal(value.text,text);assert.equal(value.pages,0);
  const encoded=Buffer.from('背景资料','utf16le');assert.equal((await readDocument({bytes:Buffer.concat([Buffer.from([255,254]),encoded]),pdf:false})).text,'背景资料');
});
test('Unsupported text encoding, binary files, empty files and oversized text fail explicitly',async()=>{
  const {readDocument}=await import('../document-reader.mjs');await assert.rejects(readDocument({bytes:new Uint8Array([255,128]),pdf:false}),/编码/);await assert.rejects(readDocument({bytes:new Uint8Array([0,0,0]),pdf:false}),/有效文字/);await assert.rejects(readDocument({bytes:new TextEncoder().encode('  '),pdf:false}),/有效文字/);await assert.rejects(readDocument({bytes:new TextEncoder().encode('x'.repeat(200001)),pdf:false}),/20 万/);await assert.rejects(readDocument({bytes:new Uint8Array(8*1024*1024+1),pdf:false}),/8 MB/);
});
