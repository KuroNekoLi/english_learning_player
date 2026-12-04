const {chromium}=require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const {spawn}=require('node:child_process');
const fs=require('node:fs');
const root=process.env.ELP_QA_BUILD || '/tmp/elp-v21-browser-qa';
const out=process.env.ELP_QA_OUTPUT || require('node:path').resolve(__dirname,'../docs/agent/v2.1-visual-qa');
fs.mkdirSync(out,{recursive:true});
fs.mkdirSync(out+'/video',{recursive:true});
const server=spawn('python3',['-m','http.server','8765','--bind','127.0.0.1','--directory',root],{stdio:'ignore'});
(async()=>{
 let browser;
 try{
 await new Promise(r=>setTimeout(r,600));
 browser=await chromium.launch({executablePath:process.env.CHROME_PATH || '/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',headless:true,args:['--no-sandbox','--enable-unsafe-swiftshader']});
 const results=[];
 for(const sample of [
   {name:'mobile-light',w:393,h:661,theme:'light',scale:1},
   {name:'mobile-dark',w:390,h:650,theme:'dark',scale:1},
   {name:'narrow-light',w:320,h:600,theme:'light',scale:1},
   {name:'desktop-light',w:900,h:640,theme:'light',scale:1},
   {name:'mobile-text-200',w:393,h:661,theme:'light',scale:2}
 ]){
   const context=await browser.newContext({viewport:{width:sample.w,height:sample.h},deviceScaleFactor:2,isMobile:sample.w<600,hasTouch:true,...(sample.name==='mobile-light'?{recordVideo:{dir:out+'/video',size:{width:786,height:1322}}}:{})});
   const page=await context.newPage();
   let latest=null,errors=[];
   page.on('console',m=>{const t=m.text();if(t.startsWith('ELP_QA ')){latest=JSON.parse(t.slice(7));}else if(m.type()==='error')errors.push(t.slice(0,400));});
   page.on('pageerror',e=>errors.push(String(e).slice(0,400)));
   await page.goto('http://127.0.0.1:8765/?theme='+sample.theme+'&scale='+sample.scale,{waitUntil:'networkidle',timeout:30000});
   for(let i=0;i<20&&!latest;i++)await page.waitForTimeout(500);
   if(!latest)throw Error('No render measurement '+sample.name+' errors='+JSON.stringify(errors));
   await page.screenshot({path:out+'/'+sample.name+'.png'});
   const compact=JSON.parse(JSON.stringify(latest));
   if(!compact.followControl||compact.followControl.height<44||compact.followControl.width<44||compact.activeCue.y<compact.transcript.y-1||compact.activeCue.y+compact.activeCue.height>compact.transcript.y+compact.transcript.height+1)throw Error('Geometry violation '+JSON.stringify(compact));
   if(sample.scale===1&&(compact.player.height>110||compact.transcript.height<sample.h-260))throw Error('Compact geometry violation '+JSON.stringify(compact));
   const result={...sample,compact,errors};
   if(sample.name==='mobile-light'){
     const before=compact.positionMs;
     await page.mouse.move(compact.transcript.x+compact.transcript.width/2,compact.transcript.y+compact.transcript.height/2);
     await page.mouse.wheel(0,220);
     await page.waitForTimeout(1200);
     result.browsing=latest;
     await page.screenshot({path:out+'/mobile-light-browsing.png'});
     if(latest.followTooltip!=='回到播放位置並恢復跟隨')throw Error('Manual wheel did not enter Browsing '+JSON.stringify(latest));
     await page.mouse.click(latest.followControl.x+latest.followControl.width/2,latest.followControl.y+latest.followControl.height/2);
     await page.waitForTimeout(500);
     result.restored=latest;
     await page.screenshot({path:out+'/mobile-light-restored.png'});
     if(latest.followTooltip!=='字幕跟隨中，點擊自由瀏覽')throw Error('Follow control did not restore Following '+JSON.stringify(latest));
     if(latest.positionMs!==before)throw Error('Follow changed the audio position '+JSON.stringify({before,after:latest.positionMs}));
     result.followOperation={wheelY:220,beforePositionMs:before,afterPositionMs:latest.positionMs,manualTooltip:result.browsing.followTooltip,restoredTooltip:result.restored.followTooltip};
     await page.mouse.click(sample.w/2+97,compact.player.y+compact.player.height-28);
     await page.waitForTimeout(1600);
     result.full=latest;
     await page.screenshot({path:out+'/mobile-expanded.png'});
     if(latest.player.height<=compact.player.height+40)throw Error('Expand interaction failed '+JSON.stringify(latest));
     await page.reload({waitUntil:'networkidle'});
     await page.waitForTimeout(1600);
     if(latest.player.height<=compact.player.height+40)throw Error('Layout preference not retained');
     result.reload=latest;
   }
   if(sample.name==='mobile-light') result.video=await page.video().path();
   results.push(result);await context.close();
 }
 fs.writeFileSync(out+'/browser-measurements.json',JSON.stringify({browser:browser.version(),results},null,2));
 fs.writeFileSync(out+'/operation-record.json',JSON.stringify(results.filter(r=>r.followOperation).map(r=>({viewport:r.name,...r.followOperation,scrollMetrics:{initial:r.compact,manual:r.browsing,restored:r.restored}})),null,2));
 console.log(JSON.stringify({browser:browser.version(),results},null,2));
 }finally{if(browser)await browser.close();server.kill();}
})().catch(e=>{console.error(e);process.exitCode=1;});
