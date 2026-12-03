const {chromium}=require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const {spawn}=require('node:child_process');
const fs=require('node:fs');
const root=process.env.ELP_QA_BUILD || '/tmp/elp-v21-browser-qa';
const out=process.env.ELP_QA_OUTPUT || require('node:path').resolve(__dirname,'../docs/agent/v2.1-visual-qa');
fs.mkdirSync(out,{recursive:true});
const server=spawn('python3',['-m','http.server','8765','--bind','127.0.0.1','--directory',root],{stdio:'ignore'});
(async()=>{
 let browser;
 try{
 await new Promise(r=>setTimeout(r,600));
 browser=await chromium.launch({executablePath:process.env.CHROME_PATH || '/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',headless:true,args:['--no-sandbox','--enable-unsafe-swiftshader']});
 const results=[];
 for(const sample of [{name:'mobile-light',w:393,h:661,theme:'light'},{name:'mobile-dark',w:390,h:650,theme:'dark'},{name:'narrow-light',w:320,h:600,theme:'light'}]){
   const context=await browser.newContext({viewport:{width:sample.w,height:sample.h},deviceScaleFactor:2,isMobile:true,hasTouch:true});
   const page=await context.newPage();
   let latest=null,errors=[];
   page.on('console',m=>{const t=m.text();if(t.startsWith('ELP_QA ')){latest=JSON.parse(t.slice(7));}else if(m.type()==='error')errors.push(t.slice(0,400));});
   page.on('pageerror',e=>errors.push(String(e).slice(0,400)));
   await page.goto('http://127.0.0.1:8765/?theme='+sample.theme,{waitUntil:'networkidle',timeout:30000});
   for(let i=0;i<20&&!latest;i++)await page.waitForTimeout(500);
   if(!latest)throw Error('No render measurement '+sample.name+' errors='+JSON.stringify(errors));
   await page.screenshot({path:out+'/'+sample.name+'.png'});
   const compact=JSON.parse(JSON.stringify(latest));
   if(compact.player.height>110||compact.transcript.height<sample.h-260||compact.activeCue.y<compact.transcript.y-1||compact.activeCue.y+compact.activeCue.height>compact.transcript.y+compact.transcript.height+1)throw Error('Geometry violation '+JSON.stringify(compact));
   const result={...sample,compact,errors};
   if(sample.name==='mobile-light'){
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
   results.push(result);await context.close();
 }
 fs.writeFileSync(out+'/browser-measurements.json',JSON.stringify({browser:browser.version(),results},null,2));
 console.log(JSON.stringify({browser:browser.version(),results},null,2));
 }finally{if(browser)await browser.close();server.kill();}
})().catch(e=>{console.error(e);process.exitCode=1;});