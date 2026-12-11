/*
 * hostkit runtime — injected at document start into every curio (main frame only).
 * Native prepends `window.__HOSTKIT_INIT__ = { safeArea: {...} }` before this file.
 *
 *   window.hostkit = {
 *     haptic(kind),          // light|medium|heavy|soft|rigid|success|warning|error|selection
 *     onPause(fn), onResume(fn),
 *     safeArea,              // {top,right,bottom,left} in CSS px (env(safe-area-inset-*) also works)
 *     version: 1
 *   }
 *
 * Also: CSS hygiene (no selection callouts, no overscroll), viewport enforcement,
 * error capture → native, and AudioContext suspension while paused.
 * The web player ships the same shim with no-op haptics.
 */
(function () {
  "use strict";
  if (window.hostkit) return;

  var init = window.__HOSTKIT_INIT__ || {};
  function post(msg) {
    try { window.webkit.messageHandlers.hostkit.postMessage(msg); } catch (e) { /* not in the app */ }
  }

  // ---- pause / resume -------------------------------------------------------
  var pauseFns = [], resumeFns = [], paused = false;
  var audioContexts = [], suspendedByUs = [];

  function call(list) {
    list.slice().forEach(function (fn) { try { fn(); } catch (e) { report(String(e && e.message || e), 0, 0); } });
  }

  // Track AudioContexts so a pause silences the game even if it ignores onPause.
  ["AudioContext", "webkitAudioContext"].forEach(function (name) {
    var Base = window[name];
    if (typeof Base !== "function") return;
    try {
      var Tracked = function () {
        var ctx = new (Function.prototype.bind.apply(Base, [null].concat([].slice.call(arguments))))();
        audioContexts.push(ctx);
        return ctx;
      };
      Tracked.prototype = Base.prototype;
      window[name] = Tracked;
    } catch (e) { /* leave the original */ }
  });

  window.__hostkit_pause = function () {
    if (paused) return;
    paused = true;
    call(pauseFns);
    suspendedByUs = [];
    audioContexts.forEach(function (ctx) {
      if (ctx.state === "running") { suspendedByUs.push(ctx); try { ctx.suspend(); } catch (e) {} }
    });
  };
  window.__hostkit_resume = function () {
    if (!paused) return;
    paused = false;
    suspendedByUs.forEach(function (ctx) { try { ctx.resume(); } catch (e) {} });
    suspendedByUs = [];
    call(resumeFns);
  };

  // ---- safe area ------------------------------------------------------------
  var safeArea = Object.assign({ top: 0, right: 0, bottom: 0, left: 0 }, init.safeArea || {});
  window.__hostkit_setSafeArea = function (s) { Object.assign(safeArea, s || {}); };

  // ---- errors ---------------------------------------------------------------
  var seen = {}, reports = 0;
  function report(message, line, col) {
    message = String(message || "Unknown error").slice(0, 500);
    var key = message + ":" + (line || 0);
    if (seen[key] || reports >= 12) return;
    seen[key] = true; reports++;
    post({ type: "error", message: message, line: line || 0, col: col || 0 });
  }
  window.addEventListener("error", function (e) {
    if (e && e.target && e.target !== window) return; // resource errors (blocked loads) are not code errors
    report(e.message || (e.error && e.error.message), e.lineno, e.colno);
  }, true);
  window.addEventListener("unhandledrejection", function (e) {
    var r = e && e.reason;
    report("Unhandled promise rejection: " + (r && r.message ? r.message : String(r)), 0, 0);
  });
  var origError = console.error;
  console.error = function () {
    try {
      report([].slice.call(arguments).map(function (a) {
        return a && a.message ? a.message : (typeof a === "object" ? JSON.stringify(a) : String(a));
      }).join(" "), 0, 0);
    } catch (e) {}
    return origError.apply(console, arguments);
  };

  // ---- hygiene ----------------------------------------------------------------
  function ensureViewport() {
    if (document.querySelector('meta[name="viewport"]')) return;
    var m = document.createElement("meta");
    m.name = "viewport";
    m.content = "width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover";
    (document.head || document.documentElement).appendChild(m);
  }
  function injectCSS() {
    var s = document.createElement("style");
    s.setAttribute("data-hostkit", "");
    s.textContent =
      "html{-webkit-text-size-adjust:100%;text-size-adjust:100%;overscroll-behavior:none}" +
      "body{overscroll-behavior:none;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;" +
      "-webkit-tap-highlight-color:transparent;touch-action:manipulation}" +
      "input,textarea,select,[contenteditable],[contenteditable] *{-webkit-user-select:text;user-select:text;-webkit-touch-callout:default}";
    (document.head || document.documentElement).appendChild(s);
  }
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", function () { ensureViewport(); injectCSS(); post({ type: "ready" }); });
  } else { ensureViewport(); injectCSS(); post({ type: "ready" }); }

  // ---- public API -------------------------------------------------------------
  var HAPTICS = ["light", "medium", "heavy", "soft", "rigid", "success", "warning", "error", "selection"];
  window.hostkit = Object.freeze({
    haptic: function (kind) {
      kind = String(kind || "light");
      if (HAPTICS.indexOf(kind) >= 0) post({ type: "haptic", kind: kind });
    },
    onPause: function (fn) { if (typeof fn === "function") pauseFns.push(fn); },
    onResume: function (fn) { if (typeof fn === "function") resumeFns.push(fn); },
    get safeArea() { return Object.assign({}, safeArea); },
    get paused() { return paused; },
    version: 1
  });
})();
