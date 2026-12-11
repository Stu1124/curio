// A zero-cost stand-in for the Anthropic Messages API (streaming only), for
// exercising wrangler dev + the Job Durable Object end to end without spending.
//   node scripts/mock-anthropic.mjs [port=8790]
//   npx wrangler dev --port 8788 --var ANTHROPIC_BASE_URL:http://127.0.0.1:8790
// A make returns a tiny playable game streamed over ~6s; a change returns a patch.
import http from "node:http";

const port = Number(process.argv[2] || 8790);
// Optional: how long a make streams, in seconds (default 6). Use ~150 to test
// a job surviving a long backgrounded client.
const makeSeconds = Number(process.argv[3] || 6);

const GAME = `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Mock Pond</title>
<!-- step: Mixing the pond colors -->
<style>html,body{margin:0;height:100dvh;background:#E9F1EC;font-family:-apple-system,system-ui,sans-serif;color:#17312A;overflow:hidden}
canvas{display:block;width:100vw;height:100dvh}#t{position:fixed;left:0;right:0;top:40%;text-align:center;font-size:28px;font-weight:800}</style>
</head><body><canvas id="c"></canvas><div id="t">Mock Pond<br><small>tap to start</small></div>
<!-- step: Drawing the ripples -->
<script>
const c=document.getElementById('c'),x=c.getContext('2d');let W=0,H=0,rip=[],on=false,best=0;
try{best=Number(localStorage.getItem('mp.best')||0)}catch(e){}
function fit(){const d=devicePixelRatio||1;W=innerWidth;H=innerHeight;c.width=W*d;c.height=H*d;x.setTransform(d,0,0,d,0,0)}fit();addEventListener('resize',fit);
<!-- step: Making taps splash -->
addEventListener('pointerdown',e=>{if(!on){on=true;document.getElementById('t').style.display='none'}rip.push({x:e.clientX,y:e.clientY,r:4});best++;try{localStorage.setItem('mp.best',best)}catch(e){};window.hostkit?.haptic?.('light')});
let last=performance.now();function loop(t){const dt=Math.min(.05,(t-last)/1000);last=t;x.fillStyle='#E9F1EC';x.fillRect(0,0,W,H);
for(const r of rip){r.r+=120*dt;x.strokeStyle='#2E7D6B';x.lineWidth=3;x.beginPath();x.arc(r.x,r.y,r.r,0,7);x.stroke()}rip=rip.filter(r=>r.r<300);
x.fillStyle='#F26B3A';x.beginPath();x.arc(W/2+Math.sin(t/500)*60,H*.7,18,0,7);x.fill();requestAnimationFrame(loop)}requestAnimationFrame(loop);
</script>
</body></html>`;

const MAKE_OUT = `<curio-meta>{"title":"Mock Pond","tagline":"Tap to make ripples","kind":"toy","cover":{"palette":["#E9F1EC","#2E7D6B","#F26B3A"],"pattern":"rings","seed":777}}</curio-meta>\n${GAME}\n`;

function changeOut(doc) {
  return `<curio-meta>{"title":"Mock Pond","tagline":"Tap to make ripples","kind":"toy","cover":{"palette":["#E9F1EC","#2E7D6B","#F26B3A"],"pattern":"rings","seed":777}}</curio-meta>
<curio-summary>Added a combo counter</curio-summary>
<curio-patch>
<!-- step: Adding the combo counter -->
<find>
</body>
</find>
<replace>
<div id="combo" style="position:fixed;top:60px;right:20px">combo 0</div>
</body>
</replace>
</curio-patch>`;
}

function sse(res, ev) {
  res.write(`event: ${ev.type}\ndata: ${JSON.stringify(ev)}\n\n`);
}

http
  .createServer(async (req, res) => {
    if (req.method !== "POST" || !req.url.startsWith("/v1/messages")) {
      res.writeHead(404).end();
      return;
    }
    let body = "";
    for await (const c of req) body += c;
    const p = JSON.parse(body);
    const sys = p.system?.[0]?.text ?? "";
    const isChange = sys.includes("You maintain small");
    const user = p.messages[0].content;
    const doc = (user.match(/<current-document>\n([\s\S]*)\n<\/current-document>/) || [])[1] || "";
    const text = isChange ? changeOut(doc) : MAKE_OUT;
    console.log(`[mock] ${isChange ? "change" : "make"} model=${p.model} effort=${p.output_config?.effort} fallbacks=${JSON.stringify(p.fallbacks)} beta=${req.headers["anthropic-beta"]}`);
    res.writeHead(200, { "content-type": "text/event-stream", "request-id": "req_mock" });
    sse(res, {
      type: "message_start",
      message: { id: "msg_mock", type: "message", role: "assistant", model: p.model, content: [], stop_reason: null, stop_sequence: null, usage: { input_tokens: 3000, output_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 } },
    });
    sse(res, { type: "content_block_start", index: 0, content_block: { type: "text", text: "" } });
    const n = 40;
    const step = Math.ceil(text.length / n);
    for (let i = 0; i < text.length; i += step) {
      sse(res, { type: "content_block_delta", index: 0, delta: { type: "text_delta", text: text.slice(i, i + step) } });
      await new Promise((r) => setTimeout(r, isChange ? 50 : (makeSeconds * 1000) / n));
    }
    sse(res, { type: "content_block_stop", index: 0 });
    sse(res, { type: "message_delta", delta: { stop_reason: "end_turn", stop_sequence: null }, usage: { input_tokens: 3000, output_tokens: Math.ceil(text.length / 4) } });
    sse(res, { type: "message_stop" });
    res.end();
  })
  .listen(port, "127.0.0.1", () => console.log(`[mock] anthropic mock on http://127.0.0.1:${port}`));
