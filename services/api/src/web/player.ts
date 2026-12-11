import type { Meta } from "../meta";
import { renderCover } from "./cover";
import { injectWebHost } from "./shim";

export function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
}

/** JSON safe to place inside a <script type="application/json"> element. */
export function scriptJson(v: unknown): string {
  return JSON.stringify(v)
    .replace(/</g, "\\u003c")
    .replace(/>/g, "\\u003e")
    .replace(/&/g, "\\u0026")
    .replace(LINE_SEP, "\\u2028")
    .replace(PARA_SEP, "\\u2029");
}
const LINE_SEP = new RegExp(String.fromCharCode(0x2028), "g");
const PARA_SEP = new RegExp(String.fromCharCode(0x2029), "g");

/** CSP for the player page itself. The srcdoc iframe inherits it and adds its own stricter meta CSP. */
export const PAGE_CSP = [
  "default-src 'none'",
  "script-src 'unsafe-inline' 'unsafe-eval' blob:",
  "style-src 'unsafe-inline' https://fonts.googleapis.com",
  "font-src https://fonts.gstatic.com data:",
  "img-src data: blob:",
  "media-src data: blob:",
  "connect-src 'none'",
  "worker-src blob:",
  "frame-src 'self' about: blob: data:",
  "base-uri 'none'",
  "form-action 'none'",
].join("; ");

const FONT_LINK =
  '<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>' +
  '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Bricolage+Grotesque:opsz,wght@12..96,400..800&display=swap">';

const BASE_CSS = `
:root{--paper:#F3EFE6;--card:#FBF8F2;--ink:#17150F;--ink2:rgba(23,21,15,.55);--hair:rgba(23,21,15,.10);--signal:#FF4D1C;color-scheme:light dark}
@media (prefers-color-scheme:dark){:root{--paper:#121110;--card:#1C1A18;--ink:#F3EFE6;--ink2:rgba(243,239,230,.55);--hair:rgba(243,239,230,.12)}}
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:var(--paper);color:var(--ink);font:16px/1.4 -apple-system,system-ui,"Segoe UI",sans-serif;-webkit-font-smoothing:antialiased}
body{min-height:100dvh;display:flex;flex-direction:column;align-items:center;padding:calc(env(safe-area-inset-top) + 20px) 16px calc(env(safe-area-inset-bottom) + 24px)}
.col{width:100%;max-width:420px;display:flex;flex-direction:column;flex:1}
.mono{font:600 11px/1.2 ui-monospace,"SF Mono",Menlo,monospace;letter-spacing:.12em;text-transform:uppercase;color:var(--ink2)}
.display{font-family:"Bricolage Grotesque",-apple-system,system-ui,sans-serif;font-optical-sizing:auto}
header{display:flex;justify-content:space-between;align-items:baseline;margin-bottom:18px}
.wordmark{font-weight:800;font-size:22px;letter-spacing:-.02em;color:var(--ink);text-decoration:none}
a{color:inherit}
`;

export function playerPage(opts: { meta: Meta; html: string; homeUrl: string; id: string }): string {
  const { meta } = opts;
  const cover = renderCover(meta);
  const doc = injectWebHost(opts.html);
  const title = escapeHtml(meta.title);
  const tagline = escapeHtml(meta.tagline);
  const kind = escapeHtml(meta.kind);
  const home = escapeHtml(opts.homeUrl);
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>${title} · Curio</title>
<meta name="description" content="${tagline || title}">
<meta property="og:title" content="${title}">
<meta property="og:description" content="${tagline ? tagline + " · " : ""}Made with Curio">
<meta property="og:type" content="website">
<meta name="theme-color" content="#F3EFE6" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#121110" media="(prefers-color-scheme: dark)">
${FONT_LINK}
<style>${BASE_CSS}
.cover{position:relative;width:100%;aspect-ratio:3/4;border-radius:18px;overflow:hidden;background:${cover.bg};
  box-shadow:0 1px 1px rgba(23,21,15,.08),0 10px 24px -8px rgba(23,21,15,.28),0 26px 50px -24px rgba(23,21,15,.25)}
.cover::after{content:"";position:absolute;inset:0;border-radius:18px;box-shadow:inset 0 0 0 1px rgba(23,21,15,.08);pointer-events:none}
.cover svg{position:absolute;inset:0;width:100%;height:100%;display:block}
.cover .t{position:absolute;left:22px;right:22px;bottom:20px;color:${cover.titleColor};font-weight:800;font-size:clamp(40px,13vw,58px);line-height:.92;letter-spacing:-.035em;font-stretch:condensed;text-wrap:balance}
.cover .k{position:absolute;left:22px;top:20px;color:${cover.titleColor};opacity:.7}
.info{margin:22px 4px 0}
.tag{font-size:19px;line-height:1.35;color:var(--ink);text-wrap:pretty}
.meta{margin-top:10px}
.play{margin-top:26px;width:100%;height:58px;border:0;border-radius:999px;background:var(--signal);color:#fff;font:700 19px/1 "Bricolage Grotesque",-apple-system,system-ui,sans-serif;letter-spacing:-.01em;
  display:flex;align-items:center;justify-content:center;gap:10px;cursor:pointer;transition:transform .18s cubic-bezier(.3,1.4,.5,1),filter .2s;-webkit-tap-highlight-color:transparent}
.play:active{transform:scale(.97);filter:brightness(.95)}
.play svg{width:15px;height:15px}
.hint{margin-top:12px;text-align:center;font-size:13px;color:var(--ink2)}
footer{margin-top:auto;padding-top:36px;text-align:center}
footer a{text-decoration:none;border-bottom:1px solid var(--hair);padding-bottom:2px}
#stage{position:fixed;inset:0;background:#0d0c0b;display:none;align-items:center;justify-content:center;z-index:10}
#stage.on{display:flex}
#stage iframe{border:0;width:100vw;height:100dvh;background:${cover.bg};display:block}
@media (min-width:600px) and (min-height:700px){#stage iframe{width:min(430px,100vw);height:min(932px,calc(100dvh - 48px));border-radius:28px;box-shadow:0 30px 80px rgba(0,0,0,.5)}}
.close{position:fixed;z-index:11;top:calc(env(safe-area-inset-top) + 10px);left:12px;width:40px;height:40px;border-radius:999px;border:0;
  background:rgba(23,21,15,.55);-webkit-backdrop-filter:blur(10px);backdrop-filter:blur(10px);color:#F3EFE6;font:500 18px/1 -apple-system,system-ui,sans-serif;cursor:pointer;
  display:none;align-items:center;justify-content:center;transition:opacity .6s}
.close.on{display:flex}
.close.dim{opacity:.3}
</style>
</head>
<body>
<div class="col">
  <header><a class="wordmark display" href="${home}">Curio</a><span class="mono">Shared</span></header>
  <div class="cover" role="img" aria-label="${title} cover">${cover.svg}<span class="k mono">${kind}</span><div class="t display">${title}</div></div>
  ${tagline ? `<div class="info"><p class="tag">${tagline}</p></div>` : ""}
  <button class="play" id="play" type="button"><svg viewBox="0 0 12 14" aria-hidden="true"><path d="M1 1.2v11.6c0 .6.7 1 1.2.7l9.3-5.8c.5-.3.5-1.1 0-1.4L2.2.5C1.7.2 1 .6 1 1.2z" fill="currentColor"/></svg>Play</button>
  <p class="hint">Best on a phone. Turn the sound on.</p>
  <footer class="mono"><a href="${home}">Made with Curio</a></footer>
</div>
<div id="stage" aria-hidden="true"></div>
<button class="close" id="close" type="button" aria-label="Close">✕</button>
<script id="curio-doc" type="application/json">${scriptJson(doc)}</script>
<script>
(function(){
  var stage=document.getElementById("stage"),closeBtn=document.getElementById("close"),dimT=0;
  var doc=JSON.parse(document.getElementById("curio-doc").textContent);
  function dim(){closeBtn.classList.remove("dim");clearTimeout(dimT);dimT=setTimeout(function(){closeBtn.classList.add("dim")},2500)}
  function open(){
    var f=document.createElement("iframe");
    f.setAttribute("sandbox","allow-scripts");
    f.setAttribute("allow","autoplay");
    f.setAttribute("title",${scriptJson(meta.title)});
    f.srcdoc=doc;
    stage.innerHTML="";stage.appendChild(f);
    stage.classList.add("on");closeBtn.classList.add("on");stage.setAttribute("aria-hidden","false");
    document.documentElement.style.overflow="hidden";
    dim();f.focus();
  }
  function close(){
    stage.classList.remove("on");closeBtn.classList.remove("on");stage.setAttribute("aria-hidden","true");
    stage.innerHTML="";document.documentElement.style.overflow="";
  }
  document.getElementById("play").addEventListener("click",open);
  closeBtn.addEventListener("click",close);
  closeBtn.addEventListener("pointerdown",dim);
  document.addEventListener("keydown",function(e){if(e.key==="Escape")close()});
  window.addEventListener("message",function(e){if(e.data&&e.data.hostkit==="error")console.warn("curio error:",e.data.message,"line",e.data.line)});
})();
</script>
</body>
</html>`;
}

export function notFoundPage(homeUrl: string): string {
  const home = escapeHtml(homeUrl);
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Not here · Curio</title>${FONT_LINK}<style>${BASE_CSS}
.empty{margin-top:12vh;width:100%;aspect-ratio:3/4;border-radius:18px;border:1.5px dashed var(--hair);display:flex;flex-direction:column;justify-content:flex-end;padding:22px}
.empty h1{font-weight:800;font-size:44px;line-height:.95;letter-spacing:-.03em}
.empty p{margin-top:12px;color:var(--ink2)}
footer{margin-top:auto;padding-top:36px;text-align:center}
footer a{text-decoration:none}
</style></head><body><div class="col"><header><a class="wordmark display" href="${home}">Curio</a></header>
<div class="empty"><h1 class="display">This one's gone.</h1><p>Shared links last 90 days. Ask whoever sent it for a new one.</p></div>
<footer class="mono"><a href="${home}">Made with Curio</a></footer></div></body></html>`;
}
