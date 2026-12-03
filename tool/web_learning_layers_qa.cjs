// Isolated Chromium mobile-viewport QA for learning layers (no Firebase).
const {chromium}=require(process.env.PLAYWRIGHT_MODULE||'playwright');
const {spawn}=require('node:child_process');
const fs=require('node:fs'),path=require('node:path');
const root=process.env.ELP_QA_BUILD||'/tmp/elp-learning-v2-browser';
const out=process.env.ELP_QA_OUTPUT||path.resolve(__dirname,'../docs/agent/wp-32.6.4-visual-qa');
fs.mkdirSync(out,{recursive:true});
const port=8767;
const server=spawn('python3',['-m','http.server',String(port),'--bind','127.0.0.1','--directory',root],{stdio:'ignore'});
const assert=(c,m)=>{if(!c)throw Error(m)};
(async()=>{
 let browser;
 try{
 await new Promise(r=>setTimeout(r,600));
 browser=await chromium.launch({executablePath:process.env.CHROME_PATH||'/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',headless:true,args:['--no-sandbox','--enable-unsafe-swiftshader']});
 const results=[];
 for(const sample of [{name:'mobile-light',w:393,h:661,theme:'light'},{name:'mobile-dark',w:390,h:650,theme:'dark'},{name:'narrow-light',w:320,h:600,theme:'light'}]){
  const context=await browser.newContext({viewport:{width:sample.w,height:sample.h},deviceScaleFactor:2,isMobile:true,hasTouch:true});
  const page=await context.newPage();
  let latest=null,errors=[],serial=0;
  page.on('console',m=>{const t=m.text();if(t.startsWith('ELP_QA ')){latest=JSON.parse(t.slice(7));serial++;}else if(m.type()==='error')errors.push(t.slice(0,500));});
  page.on('pageerror',e=>errors.push(String(e).slice(0,500)));
  async function waitFor(predicate,label){const deadline=Date.now()+18000;while(Date.now()<deadline){if(latest&&predicate(latest))return JSON.parse(JSON.stringify(latest));await page.waitForTimeout(150);}throw Error(sample.name+' '+label+' failed '+JSON.stringify({latest,errors}));}
  async function tap(key){await waitFor(m=>m[key]&&m[key].height>0,key);let b=latest[key];
   for(let i=0;i<8 && (b.y<95||b.y+b.height>latest.player.y);i++){
     await page.mouse.move(sample.w/2,Math.min(latest.player.y-30,sample.h/2));const n=serial;
     await page.mouse.wheel(0,b.y<95?-Math.min(300,95-b.y+80):Math.min(300,b.y+b.height-latest.player.y+70));
     await waitFor(()=>serial>n,'scroll '+key);b=latest[key]||b;
   }
   const n=serial;await page.touchscreen.tap(b.x+b.width/2,b.y+b.height/2);await waitFor(()=>serial>n,'measurement after '+key);
  }
  const shot=async(name)=>page.screenshot({path:path.join(out,sample.name+'-'+name+'.png')});
  await page.goto('http://127.0.0.1:'+port+'/?layers=1&theme='+sample.theme,{waitUntil:'networkidle',timeout:30000});
  const initial=await waitFor(m=>m.primaryPlay&&m.wordsTab,'initial');
  await tap('primaryPlay');await waitFor(m=>m.playing===true,'playing');
  await tap('wordsTab');const browse=await waitFor(m=>m.word&&m.secondWord&&!m.original&&!m.backToList,'Lv1');
  await shot('lv1');
  await tap('word');const preview=await waitFor(m=>m.original&&m.example&&m.deepButton,'Lv2');
  await shot('lv2');
  await tap('deepButton');const deep=await waitFor(m=>m.backToList&&!m.deepButton,'Lv3');await shot('lv3');
  await tap('backToList');const returned=await waitFor(m=>m.original&&m.example&&m.deepButton&&!m.backToList,'return Lv2');
  assert(returned.positionMs===initial.positionMs&&returned.playing,'reading changed playback');
  await tap('grammarTab');await waitFor(m=>m.grammarNote&&!m.original,'grammar list');
  await tap('grammarNote');await waitFor(m=>m.original&&m.example&&m.deepButton,'grammar Lv2');
  await shot('grammar');
  // Navigate category using scroll to top if necessary.
  await tap('sentenceCategory');await waitFor(m=>m.sentenceNote&&!m.original,'sentence list');
  await tap('sentenceNote');await waitFor(m=>m.original&&m.deepButton&&!m.example,'sentence Lv2');await shot('sentence');
  assert(errors.length===0,'browser errors '+JSON.stringify(errors));
  results.push({...sample,initial,browse,preview,deep,returned,errors});
  await context.close();
 }
 fs.writeFileSync(path.join(out,'browser-measurements.json'),JSON.stringify({browser:browser.version(),results},null,2));
 console.log(JSON.stringify({browser:browser.version(),results:results.map(r=>({name:r.name,player:r.initial.player.height,word:r.browse.word.height,position:r.returned.positionMs,playing:r.returned.playing,errors:r.errors}))}));
 }finally{if(browser)await browser.close();server.kill();}
})().catch(e=>{console.error(e);process.exitCode=1;});
