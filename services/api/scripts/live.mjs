// Live end-to-end against a running local worker (scripts/dev.sh --api-only).
// Uses REAL Anthropic generations (~$0.14 per make at the default model).
//
//   npm run live                              make → change → disconnect/resume (3 generations)
//   npm run live -- --steps make              just the make
//   npm run live -- --steps change --html out/make.html   change a saved result
//   npm run live -- --steps resume
//   options: --base http://127.0.0.1:8787  --out <dir>  --prompt "…"  --instruction "…"  --wait <s>
//   free plumbing run: node scripts/mock-anthropic.mjs 8790 &
//     npx wrangler dev --port 8788 --var ANTHROPIC_BASE_URL:http://127.0.0.1:8790 --persist-to /tmp/curio-mock
//     node scripts/live.mjs --base http://127.0.0.1:8788
//
// Prints events compactly (never the HTML) and saves results + event logs to --out.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const args = process.argv.slice(2);
const opt = (name, d) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : d;
};
const BASE = opt("base", "http://127.0.0.1:8787").replace(/\/$/, "");
const OUT = path.resolve(opt("out", path.join(os.tmpdir(), "curio-live")));
const STEPS = opt("steps", "make,change,resume").split(",");
const PROMPT = opt(
  "prompt",
  "A paper boat drifting down a river. Drag left and right to dodge rocks and logs, collect floating lanterns for points. The river speeds up over time.",
);
const INSTRUCTION = opt("instruction", "make the boat 20% faster and add a combo counter");
const DEVICE = opt("device", "live-test-device-0001");
const WAIT_S = Number(opt("wait", "5")); // resume step: seconds with no client connected
fs.mkdirSync(OUT, { recursive: true });

// Opus 5.5: $4 / $20 per MTok; cache write 1.25x, cache read $0.20.
function cost(u) {
  if (!u) return 0;
  return (u.inputTokens * 4 + u.outputTokens * 20 + (u.cacheWriteTokens || 0) * 5 + (u.cacheReadTokens || 0) * 0.2) / 1e6;
}

const headers = { "content-type": "application/json", "x-curio-device": DEVICE, "x-curio-debug-tier": "pro" };
let generations = 0;

/** Consume an SSE response, printing compact lines. stopWhen(event) → true aborts. */
async function consume(res, label, { stopWhen, controller } = {}) {
  const t0 = Date.now();
  const log = [];
  const events = [];
  const el = () => `+${((Date.now() - t0) / 1000).toFixed(1).padStart(5)}s`;
  let lastProgressPrint = 0;
  let firstText = null;
  const reader = res.body.getReader();
  const dec = new TextDecoder();
  let buf = "";
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += dec.decode(value, { stream: true });
      let i;
      while ((i = buf.indexOf("\n\n")) >= 0) {
        const block = buf.slice(0, i);
        buf = buf.slice(i + 2);
        if (block.startsWith(":")) {
          log.push(`${el()} keep-alive`);
          continue;
        }
        const name = (block.match(/^event: (.*)$/m) || [])[1];
        const data = JSON.parse((block.match(/^data: (.*)$/m) || [])[1] || "null");
        events.push({ event: name, data, at: Date.now() - t0 });
        let line = null;
        if (name === "job") line = `job ${data.id.slice(0, 12)}…`;
        else if (name === "status") line = `status ${data.phase}`;
        else if (name === "meta") line = `meta "${data.title}" · ${data.tagline} · ${data.kind} · ${data.cover.pattern} ${data.cover.palette.join(" ")}`;
        else if (name === "step") line = `step  ${data.text}`;
        else if (name === "progress") {
          if (firstText == null && data.chars > 0) firstText = Date.now() - t0;
          if (data.chars - lastProgressPrint >= 4000) {
            lastProgressPrint = data.chars;
            line = `progress ${data.chars} chars`;
          }
        } else if (name === "done") {
          line = `done  ${data.html.length} chars${data.mode ? " · " + data.mode : ""}${data.summary ? ` · "${data.summary}"` : ""} · in ${data.usage.inputTokens} out ${data.usage.outputTokens} cache_r ${data.usage.cacheReadTokens} cache_w ${data.usage.cacheWriteTokens} · $${cost(data.usage).toFixed(3)}`;
        } else if (name === "error") line = `ERROR ${data.code}: ${data.message}`;
        if (line) {
          console.log(`  [${label}] ${el()} ${line}`);
          log.push(`${el()} ${line}`);
        }
        if (stopWhen?.({ event: name, data })) {
          controller?.abort();
          await reader.cancel().catch(() => {});
          return { events, log, aborted: true, firstText };
        }
      }
    }
  } catch (e) {
    if (e.name !== "AbortError") throw e;
  }
  return { events, log, aborted: false, firstText, total: Date.now() - t0 };
}

async function make(label, prompt) {
  generations++;
  console.log(`\n== ${label}: POST /v1/make (${prompt.length} chars prompt)`);
  const res = await fetch(`${BASE}/v1/make`, { method: "POST", headers, body: JSON.stringify({ prompt }) });
  if (res.status !== 200) throw new Error(`make → HTTP ${res.status}: ${await res.text()}`);
  return consume(res, label);
}

async function stepMake() {
  const r = await make("make", PROMPT);
  const done = r.events.find((e) => e.event === "done");
  fs.writeFileSync(path.join(OUT, "make.events.log"), r.log.join("\n") + "\n");
  if (!done) throw new Error("make did not finish");
  fs.writeFileSync(path.join(OUT, "make.html"), done.data.html);
  fs.writeFileSync(path.join(OUT, "make.json"), JSON.stringify({ meta: done.data.meta, prompt: PROMPT, usage: done.data.usage }, null, 2));
  console.log(`  first text ${(r.firstText / 1000).toFixed(1)}s · total ${(r.total / 1000).toFixed(1)}s · steps ${r.events.filter((e) => e.event === "step").length} · saved ${path.join(OUT, "make.html")}`);
  return { html: done.data.html, meta: done.data.meta, usage: done.data.usage, total: r.total };
}

async function stepChange(input) {
  generations++;
  console.log(`\n== change: POST /v1/change "${INSTRUCTION}"`);
  const res = await fetch(`${BASE}/v1/change`, {
    method: "POST",
    headers,
    body: JSON.stringify({ html: input.html, meta: input.meta, instruction: INSTRUCTION, history: [] }),
  });
  if (res.status !== 200) throw new Error(`change → HTTP ${res.status}: ${await res.text()}`);
  const r = await consume(res, "change");
  fs.writeFileSync(path.join(OUT, "change.events.log"), r.log.join("\n") + "\n");
  const done = r.events.find((e) => e.event === "done");
  if (!done) throw new Error("change did not finish");
  if (done.data.mode === "patch-then-full") generations++; // the retry was a second real generation
  fs.writeFileSync(path.join(OUT, "change.html"), done.data.html);
  const changed = done.data.html !== input.html;
  const count = (s) => (s.match(/combo/gi) || []).length;
  console.log(`  mode=${done.data.mode} · document changed: ${changed} · "combo" mentions ${count(input.html)} → ${count(done.data.html)} · size ${input.html.length} → ${done.data.html.length} · total ${(r.total / 1000).toFixed(1)}s`);
  if (!changed) throw new Error("change returned an identical document");
  console.log(
    done.data.mode === "patch"
      ? "  PASS: patch applied on the first try"
      : `  FALLBACK: patch did not apply; result came from a ${done.data.mode === "patch-then-full" ? "full-document retry" : "full document"}`,
  );
  return { usage: done.data.usage, mode: done.data.mode, total: r.total };
}

async function stepResume() {
  generations++;
  console.log(`\n== resume: start a make, drop the connection after the first step, resume via GET /v1/jobs/:id`);
  const controller = new AbortController();
  const res = await fetch(`${BASE}/v1/make`, {
    method: "POST",
    headers,
    body: JSON.stringify({ prompt: "A tiny pond toy: tap the water to make ripples that push floating leaves around." }),
    signal: controller.signal,
  });
  const first = await consume(res, "resume/1", { stopWhen: (e) => e.event === "step", controller });
  const id = first.events.find((e) => e.event === "job")?.data.id;
  if (!id) throw new Error("no job id");
  console.log(`  client disconnected after ${first.events.length} events; waiting ${WAIT_S}s with no client…`);
  await new Promise((r) => setTimeout(r, WAIT_S * 1000));
  const res2 = await fetch(`${BASE}/v1/jobs/${id}`, { headers });
  if (res2.status !== 200) throw new Error(`resume → HTTP ${res2.status}`);
  const second = await consume(res2, "resume/2");
  const names = second.events.map((e) => e.event);
  const replayedSteps = second.events.filter((e) => e.event === "step" && e.at < 300).length;
  const done = second.events.find((e) => e.event === "done");
  console.log(
    `  resumed stream: first event=${names[0]} · replayed instantly: ${replayedSteps} step(s) · ends with ${names.at(-1)} · ${done ? done.data.html.length + " chars" : "no done"}`,
  );
  if (names[0] !== "job" || !done) throw new Error("resume failed");
  // and once more after completion: full replay to done
  const third = await consume(await fetch(`${BASE}/v1/jobs/${id}`, { headers }), "replay");
  console.log(`  replay after completion: ${third.events.length} events, last=${third.events.at(-1)?.event}`);
  return { usage: done.data.usage, total: first.total };
}

const summary = [];
try {
  let made = null;
  if (STEPS.includes("make")) {
    made = await stepMake();
    summary.push(["make", made.usage, made.total]);
  }
  if (STEPS.includes("change")) {
    let input = made;
    if (!input) {
      const file = opt("html", path.join(OUT, "make.html"));
      const metaFile = path.join(path.dirname(file), "make.json");
      input = { html: fs.readFileSync(file, "utf8"), meta: JSON.parse(fs.readFileSync(metaFile, "utf8")).meta };
    }
    const ch = await stepChange(input);
    summary.push([`change (${ch.mode})`, ch.usage, ch.total]);
  }
  if (STEPS.includes("resume")) {
    const r = await stepResume();
    summary.push(["resume make", r.usage]);
  }
} finally {
  console.log(`\n== summary (${generations} real generation${generations === 1 ? "" : "s"} requested)`);
  let total = 0;
  for (const [name, u, t] of summary) {
    total += cost(u);
    console.log(`  ${name.padEnd(22)} in ${String(u.inputTokens).padStart(6)} out ${String(u.outputTokens).padStart(6)} cache_r ${String(u.cacheReadTokens).padStart(5)}  $${cost(u).toFixed(3)}${t ? `  ${(t / 1000).toFixed(1)}s` : ""}`);
  }
  console.log(`  total ≈ $${total.toFixed(3)} · outputs in ${OUT}`);
}
