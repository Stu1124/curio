import puppeteer from "puppeteer-core"; import fs from "fs";
const files=process.argv.slice(3); const out=process.argv[2];
const imgs=files.map(f=>`<img src="data:image/png;base64,${fs.readFileSync(f).toString("base64")}" style="width:393px;height:852px;margin:4px">`).join("");
const b=await puppeteer.launch({executablePath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",headless:"new"});
const p=await b.newPage(); await p.setViewport({width:files.length*401,height:860});
await p.setContent(`<body style="margin:0;background:#888;display:flex">${imgs}</body>`); await p.screenshot({path:out}); await b.close();
