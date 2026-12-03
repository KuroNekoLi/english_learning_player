const {chromium}=require(process.env.PLAYWRIGHT_MODULE||'playwright');
const {spawn}=require('node:child_process');
const fs=require('node:fs'),path=require('node:path');
const root=process.env.ELP_QA_BUILD||'/tmp/elp-wp3264-browser';
const out=process.env.ELP_QA_OUTPUT||path.resolve(__dirname,'../docs/agent/wp-32.6.4-workspace-qa');
fs.mkdirSync(out,{recursive:true});
const port=8768,server=spawn('python3',['-m','http.server',String(port),'--bind','127.0.0.1','--directory',root],{stdio:'ignore'});
(async()=>{
let browser;try{
await new Promise(r=>setTimeout(r,600));
browser=await chromium.launch({executablePath:process.env.CHROME_PATH||'/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',headless:true,args:['--no-sandbox','--enable-unsafe-swiftshader']});
const results=[];
for(const sample of [{name:'mobile-light',w:393,h:660,theme:'light'},{name:'mobile-dark',w:390,h:650,theme:'dark'},{name:'narrow-light',w:320,h:600,theme:'light'},{name:'desktop-light',w:900,h:640,theme:'light'}]){
const context=await browser.newContext({viewport:{width:sample.w,height:sample.h},deviceScaleFactor:2,isMobile:sample.w<600,hasTouch:true});
const page=await context.newPage();let latest=null,serial=0,errors=[];
page.on('console',m=>{const t=m.text();if(t.startsWith('ELP_QA ')){latest=JSON.parse(t.slice(7));serial++;}else if(m.type()==='error')errors.push(t.slice(0,500));});
page.on('pageerror',e=>errors.push(String(e).slice(0,500)));
async function waitFor(f,label){const end=Date.now()+12000;while(Date.now()<end){if(latest&&f(latest))return JSON.parse(JSON.stringify(latest));await page.waitForTimeout(150);}throw Error(label+' '+JSON.stringify({latest,errors}));}
async function tap(key){await waitFor(m=>m[key],key);const b=latest[key],n=serial;await page.touchscreen.tap(b.x+b.width/2,b.y+b.height/2);await waitFor(()=>serial>n,'tap '+key);}
const shot=name=>page.screenshot({path:path.join(out,sample.name+'-'+name+'.png')});
await page.goto('http://127.0.0.1:'+port+'/?theme='+sample.theme,{waitUntil:'networkidle',timeout:30000});
const initial=await waitFor(m=>m.badge&&m.language&&m.options,'initial');
await shot('reading');
if(initial.transcript.y>96||initial.player.height>92||initial.transcript.height<sample.h-190)throw Error('geometry '+JSON.stringify(initial));
await tap('language');await waitFor(m=>m.englishOption,'language dropdown');await shot('language');
await tap('englishOption');await waitFor(m=>!m.englishOption,'English');
await tap('language');await tap('bilingualOption');
await tap('options');const opts=await waitFor(m=>m.optionsSheet,'options');await shot('options');
await tap('closeOptions');await waitFor(m=>!m.optionsSheet,'close options');
await tap('badge');await waitFor(m=>m.sheet,'learning');await shot('learning');
await tap('closeSheet');const closed=await waitFor(m=>!m.sheet,'closed');
if(closed.positionMs!==initial.positionMs||closed.transcript.height!==initial.transcript.height)throw Error('state changed');
await tap('wordsTab');await shot('words');
await tap('grammarTab');await shot('grammar');
await tap('transcriptTab');await waitFor(m=>m.language,'return');
if(errors.length)throw Error(JSON.stringify(errors));
results.push({...sample,initial,opts,closed,errors});await context.close();
}
fs.writeFileSync(path.join(out,'browser-measurements.json'),JSON.stringify({browser:browser.version(),results},null,2));
console.log(JSON.stringify({browser:browser.version(),results:results.map(r=>({name:r.name,header:r.initial.transcript.y,reading:r.initial.transcript.height,player:r.initial.player.height,errors:r.errors}))}));
}finally{if(browser)await browser.close();server.kill();}
})().catch(e=>{console.error(e);process.exitCode=1;});
