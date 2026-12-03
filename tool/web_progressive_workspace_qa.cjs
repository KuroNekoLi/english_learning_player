// Isolated V2.4 real-browser loading states. No production Firebase.
const {chromium}=require(process.env.PLAYWRIGHT_MODULE||'playwright');
const {spawn}=require('node:child_process');
const fs=require('node:fs'),path=require('node:path');
const root=process.env.ELP_QA_BUILD||'/tmp/elp-v24-browser';
const out=process.env.ELP_QA_OUTPUT||path.resolve(__dirname,'../docs/agent/wp-32.6.5-progressive-qa');
fs.mkdirSync(out,{recursive:true});
const port=8774;
const server=spawn('python3',['-m','http.server',String(port),'--bind','127.0.0.1','--directory',root],{stdio:'ignore'});
const assert=(c,m)=>{if(!c)throw Error(m)};
(async()=>{
 let browser;
 try{
 await new Promise(r=>setTimeout(r,600));
 browser=await chromium.launch({executablePath:process.env.CHROME_PATH||'/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',headless:true,args:['--no-sandbox','--enable-unsafe-swiftshader']});
 const results=[];
 const samples=[
  {name:'cloud-light',mode:'cloud',w:393,h:661,theme:'light',phases:[['downloading',m=>m.subtitlePhase==='downloading'&&m.status==='loading'],['reading',m=>m.hasSubtitles&&m.status==='loading'],['audio-ready',m=>m.status==='ready'&&m.learningSyncing],['complete',m=>m.status==='ready'&&!m.learningSyncing]]},
  {name:'cached-dark',mode:'cached',w:390,h:650,theme:'dark',phases:[['reading',m=>m.hasSubtitles&&m.status==='loading'],['complete',m=>m.status==='ready'&&!m.learningSyncing]]},
  {name:'audio-first-narrow',mode:'audioFirst',w:320,h:600,theme:'light',phases:[['downloading',m=>m.subtitlePhase==='downloading'&&m.status==='loading'],['audio-ready',m=>m.status==='ready'&&!m.hasSubtitles],['complete',m=>m.status==='ready'&&m.hasSubtitles&&!m.learningSyncing]]},
  {name:'audio-error',mode:'audioError',w:393,h:661,theme:'light',phases:[['error',m=>m.status==='error'&&m.hasSubtitles]]},
  {name:'subtitle-error',mode:'subtitleError',w:320,h:600,theme:'light',phases:[['error',m=>m.status==='ready'&&m.subtitlePhase==='failed']]}
 ];
 for(const sample of samples){
  const context=await browser.newContext({viewport:{width:sample.w,height:sample.h},deviceScaleFactor:2,isMobile:true,hasTouch:true});
  const page=await context.newPage();
  let latest=null,errors=[];
  page.on('console',m=>{const t=m.text();if(t.startsWith('ELP_QA '))latest=JSON.parse(t.slice(7));else if(m.type()==='error')errors.push(t.slice(0,500));});
  page.on('pageerror',e=>errors.push(String(e).slice(0,500)));
  await page.goto('http://127.0.0.1:'+port+'/?progressive='+sample.mode+'&theme='+sample.theme,{waitUntil:'domcontentloaded',timeout:30000});
  const measurements=[];
  for(const [name,predicate] of sample.phases){
    const deadline=Date.now()+25000;
    while(Date.now()<deadline&&(!latest||!predicate(latest)))await page.waitForTimeout(80);
    assert(latest&&predicate(latest),sample.name+' '+name+' '+JSON.stringify({latest,errors}));
    const m=JSON.parse(JSON.stringify(latest));
    await page.screenshot({path:path.join(out,sample.name+'-'+name+'.png')});
    assert(m.primaryPlay&&m.player,'missing player');
    assert(m.player.y>=0&&m.player.y+m.player.height<=sample.h+1,'player overflow');
    assert(m.player.height<=100||name==='error','player too tall '+JSON.stringify(m.player));
    measurements.push({name,...m});
  }
  assert(errors.length===0,'browser errors '+JSON.stringify(errors));
  if(measurements.length>1){
    const first=measurements[0].primaryPlay;
    for(const m of measurements)assert(Math.abs(m.primaryPlay.y-first.y)<=1,'play button jumped');
  }
  results.push({name:sample.name,w:sample.w,h:sample.h,theme:sample.theme,measurements,errors});await context.close();
 }
 const payload={browser:browser.version(),results};
 fs.writeFileSync(path.join(out,'browser-measurements.json'),JSON.stringify(payload,null,2));
 console.log(JSON.stringify(results.map(r=>({name:r.name,phases:r.measurements.map(m=>({name:m.name,player:m.player.height,subtitle:m.subtitlePhase,status:m.status,timings:m.timings})),errors:r.errors}))));
 }finally{if(browser)await browser.close();server.kill();}
})().catch(e=>{console.error(e);process.exitCode=1;});