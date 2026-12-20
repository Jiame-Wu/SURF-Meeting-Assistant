export async function readDocument(file) {
  const bytes=new Uint8Array(file.bytes);
  if(bytes.byteLength>8*1024*1024)throw Error('文件超过 8 MB。');
  if(!file.pdf){
    let encoding='utf-8';
    if(bytes[0]===255 && bytes[1]===254)encoding='utf-16le';
    if(bytes[0]===254 && bytes[1]===255)encoding='utf-16be';
    let text;try{text=new TextDecoder(encoding,{fatal:true}).decode(bytes).trim();}catch{throw Error('文本编码无法识别，请另存为 UTF-8 的 TXT 或 Markdown。');}
    if(!text || text.includes('\u0000'))throw Error('文件没有有效文字，请检查文件格式。');
    if(text.length>200000)throw Error('文字超过单份 20 万字符限制，请拆分资料。');
    return {text,pages:0};
  }
  const pdfjs=await import('./resources/pdfjs/pdf.mjs');
  pdfjs.GlobalWorkerOptions.workerSrc=new URL('./resources/pdfjs/pdf.worker.mjs',import.meta.url).href;
  const task=pdfjs.getDocument({data:bytes,cMapUrl:new URL('./resources/pdfjs/cmaps/',import.meta.url).href,cMapPacked:true,standardFontDataUrl:new URL('./resources/pdfjs/standard_fonts/',import.meta.url).href,isEvalSupported:false,disableFontFace:true,useWasm:false,stopAtErrors:true,verbosity:0});
  let timer;
  try {
    const result=await Promise.race([
      (async()=>{
        const doc=await task.promise;
        if(doc.numPages>100)throw Error('PDF 超过 100 页，请拆分资料。');
        const parts=[];let length=0,characters=0;
        for(let index=1;index<=doc.numPages;index++){
          const page=await doc.getPage(index),content=await page.getTextContent();
          const text=content.items.map(item=>item.str+(item.hasEOL?'\n':' ')).join('').trim();
          characters+=text.replace(/\s/g,'').length;
          const part=`PAGE ${index}\n${text || '[本页没有可提取文字，可能是图片或空白页]'}`;
          length+=part.length;if(length>200000)throw Error('PDF 文字超过单份 20 万字符限制，请拆分资料。');parts.push(part);page.cleanup();
        }
        if(characters<40)throw Error('PDF 没有足够的可提取文字。扫描版需先进行文字识别（OCR），再重新添加。');
        return {text:parts.join('\n\n'),pages:doc.numPages};
      })(),
      new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('PDF 读取超过 30 秒，请使用较小的文字版 PDF。')),30000);})
    ]);
    return result;
  }catch(error){
    if(error.name==='PasswordException')throw Error('PDF 有密码保护，请解锁后再添加。');
    if(error.name==='InvalidPDFException')throw Error('PDF 已损坏或格式无效，请重新导出。');
    throw error;
  }finally{clearTimeout(timer);await task.destroy();}
}
