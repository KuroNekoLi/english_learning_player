const {chromium}=require(process.env.PLAYWRIGHT_MODULE||'playwright');
const {spawn}=require('node:child_process');
const fs=require('node:fs'),path=require('node:path');
const root=process.env.ELP_QA_BUILD||'/tmp/elp-wp3263-browser';
const out=process.env.ELP_QA_OUTPUT||path.resolve(__dirname,'../docs/agent/wp-32.6.3-visual-qa');
fs.mkdirSync(out,{recursive:true});
const port=8766;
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
  async function waitFor(predicate,label){const deadline=Date.now()+16000;while(Date.now()<deadline){if(latest&&predicate(latest))return JSON.parse(JSON.stringify(latest));await page.waitForTimeout(200);}throw Error(sample.name+' '+label+' failed '+JSON.stringify({latest,errors}));}
  async function tap(key){await waitFor(m=>m[key]&&m[key].height>0,key);const b=latest[key];const n=serial;await page.touchscreen.tap(b.x+b.width/2,b.y+b.height/2);await waitFor(()=>serial>n,'measurement after '+key);}
  await page.goto('http://127.0.0.1:'+port+'/?theme='+sample.theme,{waitUntil:'networkidle',timeout:30000});
  const initial=await waitFor(m=>m.badge&&m.primaryPlay,'initial');
  await tap('primaryPlay');
  const playing=await waitFor(m=>m.playing===true,'playing');
  await tap('badge');
  const list=await waitFor(m=>m.sheet&&m.grammarChoice&&m.playing===false,'list sheet');
  assert(list.positionMs===playing.positionMs,'unexpected seek');
  assert(list.transcript.y===playing.transcript.y&&list.transcript.height===playing.transcript.height&&list.activeCue.y===playing.activeCue.y,'transcript moved');
  await page.screenshot({path:path.join(out,sample.name+'-list.png')});
  await tap('grammarChoice');
  const detail=await waitFor(m=>m.sheet&&m.openFull&&m.playing===false,'detail sheet');
  assert(detail.positionMs===playing.positionMs,'detail unexpected seek');
  await page.screenshot({path:path.join(out,sample.name+'-detail.png')});
  await tap('resizeSheet');
  const expanded=await waitFor(m=>m.sheet&&m.sheet.height>detail.sheet.height+40,'expand');
  await page.screenshot({path:path.join(out,sample.name+'-expanded.png')});
  await tap('closeSheet');
  const closed=await waitFor(m=>!m.sheet&&m.playing===true&&m.badge,'close and resume');
  assert(closed.positionMs===playing.positionMs,'close changed position');
  assert(closed.activeCue.y===playing.activeCue.y&&closed.transcript.height===playing.transcript.height,'close shifted transcript');
  await tap('badge');await waitFor(m=>m.sheet&&m.grammarChoice,'reopen');
  await tap('grammarChoice');await waitFor(m=>m.openFull,'reopen detail');
  await tap('openFull');
  const full=await waitFor(m=>!m.sheet&&m.playing===true,'full classification');
  await page.screenshot({path:path.join(out,sample.name+'-full.png')});
  assert(errors.length===0,'browser errors '+JSON.stringify(errors));
  results.push({...sample,initial,playing,list,detail,expanded,closed,full,errors});await context.close();
 }
 fs.writeFileSync(path.join(out,'browser-measurements.json'),JSON.stringify({browser:browser.version(),results},null,2));
 console.log(JSON.stringify({browser:browser.version(),results:results.map(r=>({name:r.name,player:r.initial.player.height,sheet:r.list.sheet.height,expanded:r.expanded.sheet.height,position:r.closed.positionMs,playing:r.closed.playing,errors:r.errors}))}));
 }finally{if(browser)await browser.close();server.kill();}
})().catch(e=>{console.error(e);process.exitCode=1;});
