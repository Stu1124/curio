// What the web player injects at the top of a curio's <head>, mirroring the
// iOS host: a CSP meta (no network), the hostkit shim, and the touch CSS.
// The iframe is sandboxed with `allow-scripts` only, so it has an opaque origin
// and localStorage/sessionStorage throw; the shim swaps in in-memory storage so
// games that persist best scores still run (scores just don't survive a reload).

export const CURIO_CSP =
  "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob:; style-src 'unsafe-inline'; " +
  "img-src data: blob:; media-src data: blob:; font-src data:; connect-src 'none'; worker-src blob:";

export const HOSTKIT_WEB_SHIM = `(function(){
  function memStorage(){
    var d=Object.create(null);
    return {
      getItem:function(k){k=String(k);return k in d?d[k]:null},
      setItem:function(k,v){d[String(k)]=String(v)},
      removeItem:function(k){delete d[String(k)]},
      clear:function(){d=Object.create(null)},
      key:function(i){var ks=Object.keys(d);return i<ks.length?ks[i]:null},
      get length(){return Object.keys(d).length}
    };
  }
  ["localStorage","sessionStorage"].forEach(function(name){
    var ok=false;
    try{var s=window[name];s.setItem("__hk","1");s.removeItem("__hk");ok=true}catch(e){}
    if(!ok){try{Object.defineProperty(window,name,{value:memStorage(),configurable:true})}catch(e){}}
  });
  var pause=[],resume=[],paused=false;
  function run(list){for(var i=0;i<list.length;i++){try{list[i]()}catch(e){}}}
  function setPaused(p){if(p===paused)return;paused=p;run(p?pause:resume)}
  var buzz={light:8,soft:6,selection:5,medium:14,rigid:12,heavy:22,success:[10,40,14],warning:[16,50,16],error:[24,40,24,40,24]};
  window.hostkit={
    haptic:function(kind){try{var ua=navigator.userActivation;if(navigator.vibrate&&(!ua||ua.hasBeenActive))navigator.vibrate(buzz[kind]||8)}catch(e){}},
    onPause:function(fn){if(typeof fn==="function")pause.push(fn)},
    onResume:function(fn){if(typeof fn==="function")resume.push(fn)},
    safeArea:{top:0,right:0,bottom:0,left:0},
    version:1
  };
  document.addEventListener("visibilitychange",function(){setPaused(document.hidden)});
  window.addEventListener("message",function(e){
    if(e.source!==window.parent||!e.data)return;
    if(e.data.hostkit==="pause")setPaused(true);
    if(e.data.hostkit==="resume")setPaused(false);
  });
  function report(message,line,col){
    try{window.parent.postMessage({hostkit:"error",message:String(message).slice(0,300),line:line||0,col:col||0},"*")}catch(e){}
  }
  window.addEventListener("error",function(e){report(e.message,e.lineno,e.colno)});
  window.addEventListener("unhandledrejection",function(e){report(e.reason&&e.reason.message||e.reason)});
})();`;

export const TOUCH_CSS =
  "html,body{-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;touch-action:manipulation;overscroll-behavior:none}";

const VIEWPORT =
  '<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">';

/** Insert CSP + shim (+ viewport if missing) at the very start of <head>. */
export function injectWebHost(html: string): string {
  const hasViewport = /<meta[^>]+name=["']?viewport/i.test(html);
  const inject =
    `<meta http-equiv="Content-Security-Policy" content="${CURIO_CSP}">` +
    (hasViewport ? "" : VIEWPORT) +
    `<script>${HOSTKIT_WEB_SHIM}</script><style>${TOUCH_CSS}</style>`;
  const head = html.match(/<head(\s[^>]*)?>/i);
  if (head && head.index !== undefined) {
    const at = head.index + head[0].length;
    return html.slice(0, at) + inject + html.slice(at);
  }
  const htmlTag = html.match(/<html(\s[^>]*)?>/i);
  if (htmlTag && htmlTag.index !== undefined) {
    const at = htmlTag.index + htmlTag[0].length;
    return html.slice(0, at) + `<head>${inject}</head>` + html.slice(at);
  }
  return `<head>${inject}</head>` + html;
}
