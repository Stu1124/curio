import puppeteer from "puppeteer-core"; import fs from "fs";
// usage: node shot.mjs file.txt outprefix
const raw = fs.readFileSync(process.argv[2],"utf8"); const pre=process.argv[3];
const meta = (raw.match(/<curio-meta>([\s\S]*?)<\/curio-meta>/)||[])[1];
const i = raw.search(/<!DOCTYPE html>/i); const html = i>=0? raw.slice(i):raw;
const shim = `<script>window.hostkit={haptic(){},onPause(){},onResume(){},safeArea:{top:59,right:0,bottom:34,left:0},version:1};</script>`;
const doc = html.replace(/<head>/i, "<head>"+shim);
const b = await puppeteer.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:"new"});
const p = await b.newPage(); const errs=[];
p.on("pageerror",e=>errs.push(String(e))); p.on("console",m=>{if(m.type()==="error")errs.push(m.text())});
await p.emulate({viewport:{width:393,height:852,deviceScaleFactor:2,isMobile:true,hasTouch:true},userAgent:"Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"});
await p.setRequestInterception(true); p.on("request",r=>{ if(r.url().startsWith("https://curio.test/")) r.respond({status:200,contentType:"text/html",body:doc}); else r.abort(); }); await p.goto("https://curio.test/",{waitUntil:"load"}); await new Promise(r=>setTimeout(r,800));
await p.screenshot({path:pre+"-1.png"});
await p.touchscreen.tap(196,500); await new Promise(r=>setTimeout(r,300));
for(let k=0;k<12;k++){ await p.touchscreen.tap(120+ (k%2)*150, 600); await new Promise(r=>setTimeout(r,150)); }
await new Promise(r=>setTimeout(r,1500));
await p.screenshot({path:pre+"-2.png"});
console.log(JSON.stringify({meta: meta?JSON.parse(meta):null, bytes: html.length, errs: errs.slice(0,5)}));
await b.close();
