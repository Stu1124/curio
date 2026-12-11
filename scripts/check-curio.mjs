#!/usr/bin/env node
// Headless QA of a curio: does it render, run without errors, and react to touch?
//
//   node scripts/check-curio.mjs <file.html> <outprefix>
//   node scripts/check-curio.mjs --share-url http://127.0.0.1:8787/p/<id> <outprefix>
//
// iPhone-sized (393×852 @2x, touch). The document is served from a fake https
// origin via request interception (about:blank breaks localStorage) with the
// app's CSP header; every other request is blocked and counted as an error, as
// the sandbox would. A hostkit stub is injected at document start.
// Screenshots: <outprefix>-1.png (title screen), <outprefix>-2.png (after play).
// Exit code 0 = pass; 1 = console/page errors, blocked network, blank, or frozen.
//
// Also importable: `import { checkCurio } from "./check-curio.mjs"`.

import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
// puppeteer-core is a dev dependency of services/api (the scripts folder has no package.json).
const require = createRequire(path.join(HERE, "../services/api/package.json"));
const puppeteer = require("puppeteer-core");

const CHROME = process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const ORIGIN = "https://curio.test/";
const CSP =
  "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob:; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; connect-src 'none'; worker-src blob:";
const UA =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148";

const HOSTKIT_STUB = `(() => {
  const calls = [];
  window.__hostkitCalls = calls;
  window.hostkit = {
    haptic(kind) { calls.push(kind); },
    onPause(fn) {}, onResume(fn) {},
    safeArea: { top: 59, right: 0, bottom: 34, left: 0 },
    version: 1,
  };
})();`;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** Strip model-protocol wrappers if given raw model output. */
function extractDoc(raw) {
  const i = raw.search(/<!DOCTYPE html>/i);
  return i >= 0 ? raw.slice(i) : raw;
}

/** Pixel stats computed in the browser from two PNG data URLs. */
async function compare(browser, a, b) {
  const page = await browser.newPage();
  try {
    await page.setContent("<body></body>");
    return await page.evaluate(
      async (a, b) => {
        const load = (src) => new Promise((res, rej) => { const im = new Image(); im.onload = () => res(im); im.onerror = rej; im.src = src; });
        const [ia, ib] = await Promise.all([load(a), load(b)]);
        const w = 197, h = 426; // downsample 4x for speed
        const px = (im) => { const c = document.createElement("canvas"); c.width = w; c.height = h; const x = c.getContext("2d"); x.drawImage(im, 0, 0, w, h); return x.getImageData(0, 0, w, h).data; };
        const da = px(ia), db = px(ib);
        let changed = 0;
        const colors = new Map();
        for (let i = 0; i < da.length; i += 4) {
          const d = Math.abs(da[i] - db[i]) + Math.abs(da[i + 1] - db[i + 1]) + Math.abs(da[i + 2] - db[i + 2]);
          if (d > 24) changed++;
          const key = ((db[i] >> 4) << 8) | ((db[i + 1] >> 4) << 4) | (db[i + 2] >> 4);
          colors.set(key, (colors.get(key) || 0) + 1);
        }
        const n = da.length / 4;
        const dominant = Math.max(...colors.values()) / n;
        // same for frame A
        const ca = new Map();
        for (let i = 0; i < da.length; i += 4) { const key = ((da[i] >> 4) << 8) | ((da[i + 1] >> 4) << 4) | (da[i + 2] >> 4); ca.set(key, (ca.get(key) || 0) + 1); }
        return { changedFrac: changed / n, dominantAfter: dominant, dominantBefore: Math.max(...ca.values()) / n };
      },
      a,
      b,
    );
  } finally {
    await page.close();
  }
}

export async function checkCurio({ file, shareUrl, outPrefix, quiet = false }) {
  const log = (...m) => { if (!quiet) console.log(...m); };
  const errors = [];
  const blocked = [];
  const browser = await puppeteer.launch({ executablePath: CHROME, headless: true, args: ["--autoplay-policy=no-user-gesture-required"] });
  try {
    const page = await browser.newPage();
    await page.emulate({
      viewport: { width: 393, height: 852, deviceScaleFactor: 2, isMobile: true, hasTouch: true },
      userAgent: UA,
    });
    page.on("pageerror", (e) => errors.push(`pageerror: ${String(e.message || e).split("\n")[0]}`));
    page.on("console", (m) => { if (m.type() === "error") errors.push(`console.error: ${m.text().slice(0, 200)}`); });

    let doc = null;
    if (file) {
      doc = extractDoc(fs.readFileSync(file, "utf8"));
      await page.evaluateOnNewDocument(HOSTKIT_STUB);
      await page.setRequestInterception(true);
      page.on("request", (r) => {
        const url = r.url();
        if (url === ORIGIN) return r.respond({ status: 200, contentType: "text/html; charset=utf-8", headers: { "content-security-policy": CSP }, body: doc });
        if (url.startsWith("data:") || url.startsWith("blob:")) return r.continue();
        if (url === ORIGIN + "favicon.ico") return r.respond({ status: 404, body: "" });
        blocked.push(url.slice(0, 120));
        return r.abort();
      });
      await page.goto(ORIGIN, { waitUntil: "load" });
    } else {
      await page.goto(shareUrl, { waitUntil: "networkidle2", timeout: 20000 });
    }
    await sleep(1200);
    const shot1 = await page.screenshot({ encoding: "base64" });
    if (outPrefix) fs.writeFileSync(`${outPrefix}-1.png`, Buffer.from(shot1, "base64"));

    if (shareUrl) {
      // Web player: tap Play, then play inside the sandboxed iframe.
      await page.tap("#play");
      await sleep(1200);
    }

    // Start: tap a visible "start/play" control if there is one (searching the
    // sandboxed frame on the web player), otherwise the middle of the screen.
    let startAt = null;
    for (const f of page.frames()) {
      try {
        const r = await f.evaluate(() => {
          const re = /\b(tap to start|start|play|begin|let'?s go|go)\b/i;
          const els = [...document.querySelectorAll("button, [role=button], a, div, span")];
          for (const el of els) {
            const t = (el.innerText || "").trim();
            if (!t || t.length > 24 || !re.test(t)) continue;
            const b = el.getBoundingClientRect(); const cs = getComputedStyle(el);
            if (b.width < 20 || b.height < 20 || cs.visibility === "hidden" || cs.display === "none" || +cs.opacity === 0) continue;
            return { x: b.left + b.width / 2, y: b.top + b.height / 2 };
          }
          return null;
        });
        if (r) {
          const fe = await f.frameElement();
          const off = fe ? await fe.boundingBox() : null;
          startAt = { x: r.x + (off?.x ?? 0), y: r.y + (off?.y ?? 0) };
          break;
        }
      } catch {}
    }
    await page.touchscreen.tap(startAt?.x ?? 196, startAt?.y ?? 470);
    await sleep(500);
    const spots = [[110, 620], [290, 620], [196, 380], [120, 700], [280, 520], [196, 640]];
    for (let k = 0; k < 10; k++) {
      const [x, y] = spots[k % spots.length];
      await page.touchscreen.tap(x, y);
      await sleep(140);
    }
    // a few drags (steering games)
    for (const [x0, x1] of [[196, 90], [90, 300], [300, 196]]) {
      await page.touchscreen.touchStart(x0, 640);
      for (let s = 1; s <= 6; s++) { await page.touchscreen.touchMove(x0 + ((x1 - x0) * s) / 6, 640); await sleep(30); }
      await page.touchscreen.touchEnd();
      await sleep(120);
    }
    await sleep(900);
    const shot2 = await page.screenshot({ encoding: "base64" });
    if (outPrefix) fs.writeFileSync(`${outPrefix}-2.png`, Buffer.from(shot2, "base64"));
    await sleep(400);
    const shot3 = await page.screenshot({ encoding: "base64" });

    const haptics = file ? await page.evaluate(() => (window.__hostkitCalls || []).length) : null;
    // Sideways overflow: content wider than the phone, or the page got dragged sideways.
    const overflow = file
      ? await page.evaluate(() => {
          const w = window.innerWidth;
          const de = document.documentElement;
          // Inner scroll containers (e.g. overflow-y:auto makes overflow-x auto too) that can scroll sideways.
          const sideways = [];
          for (const el of document.body.querySelectorAll("*")) {
            const cs = getComputedStyle(el);
            if (cs.display === "none" || cs.visibility === "hidden") continue;
            const scrollable = cs.overflowX === "auto" || cs.overflowX === "scroll";
            if (el.clientWidth > 0 && ((scrollable && el.scrollWidth > el.clientWidth + 1) || el.scrollLeft > 0)) {
              sideways.push(`${el.tagName.toLowerCase()}${el.id ? "#" + el.id : ""}${el.className && typeof el.className === "string" ? "." + el.className.split(" ")[0] : ""} ${el.scrollWidth}>${el.clientWidth}`);
            }
          }
          return { scrollWidth: de.scrollWidth, innerWidth: w, scrollX: window.scrollX, sideways: sideways.slice(0, 3) };
        })
      : null;
    const reacted = await compare(browser, `data:image/png;base64,${shot1}`, `data:image/png;base64,${shot2}`);
    const live = await compare(browser, `data:image/png;base64,${shot2}`, `data:image/png;base64,${shot3}`);

    const problems = [];
    if (errors.length) problems.push(`${errors.length} error(s)`);
    if (blocked.length) problems.push(`${blocked.length} blocked network request(s)`);
    // "Blank" = under 0.3% of pixels differ from the dominant color (a sparse
    // title card with text still clears this easily).
    if (reacted.dominantBefore > 0.997) problems.push("title screen is blank (one color)");
    if (reacted.dominantAfter > 0.997) problems.push("screen is blank after play");
    if (reacted.changedFrac < 0.003) problems.push("frozen: no visible reaction to touch");
    if (overflow && (overflow.scrollX > 0 || overflow.scrollWidth > overflow.innerWidth + 1)) {
      problems.push(`wider than the screen: content ${overflow.scrollWidth}px in a ${overflow.innerWidth}px viewport (scrolled ${Math.round(overflow.scrollX)}px sideways)`);
    }
    if (overflow?.sideways.length) problems.push(`scrolls sideways: ${overflow.sideways.join(", ")}`);

    const result = {
      ok: problems.length === 0,
      problems,
      errors: errors.slice(0, 8),
      blocked: blocked.slice(0, 5),
      changedAfterPlay: Number(reacted.changedFrac.toFixed(4)),
      changedWhileIdle: Number(live.changedFrac.toFixed(4)),
      haptics,
      bytes: doc ? Buffer.byteLength(doc) : null,
      screenshots: outPrefix ? [`${outPrefix}-1.png`, `${outPrefix}-2.png`] : [],
    };
    log(JSON.stringify(result, null, 2));
    return result;
  } finally {
    await browser.close();
  }
}

// ---- CLI ----------------------------------------------------------------------
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const a = process.argv.slice(2);
  let shareUrl = null;
  if (a[0] === "--share-url") { shareUrl = a[1]; a.splice(0, 2); }
  const file = shareUrl ? null : a[0];
  const outPrefix = shareUrl ? a[0] : a[1];
  if ((!file && !shareUrl) || !outPrefix) {
    console.error("usage: check-curio.mjs <file.html> <outprefix> | --share-url <url> <outprefix>");
    process.exit(2);
  }
  const r = await checkCurio({ file, shareUrl, outPrefix });
  process.exit(r.ok ? 0 : 1);
}
