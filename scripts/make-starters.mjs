#!/usr/bin/env node
// Generate the starter curios through the real pipeline (local worker → Anthropic),
// write them to toybox/starters/<slug>/{curio.json,index.html}, and QA each one
// with check-curio. Costs real money (~$0.14 per starter at the default model).
//
//   scripts/dev.sh --api-only            # in another terminal
//   node scripts/make-starters.mjs                    # all starters
//   node scripts/make-starters.mjs --only paper-boat,pipes
//   node scripts/make-starters.mjs --base http://127.0.0.1:8787 --force
//
// Existing starters are skipped unless --force. Screenshots go next to each
// starter as qa-1.png / qa-2.png.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { checkCurio } from "./check-curio.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));

export const STARTERS = [
  {
    slug: "paper-boat",
    prompt:
      "A paper boat drifting down a winding river. Drag left and right to steer around rocks and floating logs, and collect glowing lanterns for points. The river slowly speeds up.",
  },
  {
    slug: "pipes",
    prompt:
      "A water pipe puzzle: tap tiles to rotate pipe pieces and connect the spring to the fountain. Hand-made levels that get harder, a level picker, and a star rating for using few moves. Water visibly flows when a level is solved.",
  },
  {
    slug: "stack",
    prompt:
      "Stack the swinging blocks: a block swings from a rope at the top, tap to drop it onto the tower. Any overhang gets sliced off and falls away, perfect drops grow a combo and widen the block slightly. See how tall you can build.",
  },
  {
    slug: "rhythm",
    prompt:
      "A 3-lane rhythm tapper with its own generated music: notes fall down three lanes in time with a synthesized beat and melody. Tap a lane when its note hits the line. Perfect / good / miss timing, a combo meter, and a song that gets busier as you go.",
  },
  {
    slug: "drum-machine",
    prompt:
      "A pocket drum machine: a 16-step sequencer with kick, snare, closed hat, clap and a bass note, all synthesized. Tap cells to toggle them, a play/stop button, tempo and swing controls, and a few preset patterns. The pattern is saved.",
  },
  {
    slug: "dice-night",
    prompt:
      "A board-game-night helper: roll any mix of dice from d4 to d20 with a satisfying tumble, and keep score for up to 6 players with big plus and minus buttons, a round history, and undo. Everything is saved between sessions.",
  },
];

const args = process.argv.slice(2);
const opt = (n, d) => {
  const i = args.indexOf(`--${n}`);
  return i >= 0 ? args[i + 1] : d;
};
const BASE = opt("base", "http://127.0.0.1:8787").replace(/\/$/, "");
const ONLY = opt("only", null)?.split(",");
const FORCE = args.includes("--force");
const OUT = path.resolve(opt("out", path.join(HERE, "../starters")));

function cost(u) {
  return u ? (u.inputTokens * 4 + u.outputTokens * 20 + (u.cacheWriteTokens || 0) * 5 + (u.cacheReadTokens || 0) * 0.2) / 1e6 : 0;
}

async function make(prompt) {
  const t0 = Date.now();
  const res = await fetch(`${BASE}/v1/make`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-curio-device": "starter-generator-0001", "x-curio-debug-tier": "pro" },
    body: JSON.stringify({ prompt }),
  });
  const reader = res.body.getReader();
  const dec = new TextDecoder();
  let buf = "";
  let done = null;
  let error = res.status === 200 ? null : { code: `http_${res.status}`, message: "" };
  const steps = [];
  for (;;) {
    const { value, done: end } = await reader.read();
    if (end) break;
    buf += dec.decode(value, { stream: true });
    let i;
    while ((i = buf.indexOf("\n\n")) >= 0) {
      const block = buf.slice(0, i);
      buf = buf.slice(i + 2);
      const name = (block.match(/^event: (.*)$/m) || [])[1];
      if (!name) continue;
      const data = JSON.parse((block.match(/^data: (.*)$/m) || [])[1]);
      if (name === "meta") process.stdout.write(`  "${data.title}" · `);
      if (name === "step") steps.push(data.text);
      if (name === "done") done = data;
      if (name === "error") error = data;
    }
  }
  return { done, error, steps, ms: Date.now() - t0 };
}

const list = STARTERS.filter((s) => !ONLY || ONLY.includes(s.slug));
const rows = [];
for (const s of list) {
  const dir = path.join(OUT, s.slug);
  if (!FORCE && fs.existsSync(path.join(dir, "index.html"))) {
    console.log(`${s.slug}: exists, skipping (use --force)`);
    continue;
  }
  console.log(`${s.slug}: making…`);
  const r = await make(s.prompt);
  if (!r.done) {
    console.log(`\n  FAILED ${r.error?.code}: ${r.error?.message}`);
    rows.push({ slug: s.slug, ok: false, note: r.error?.code });
    continue;
  }
  console.log(`${r.steps.length} steps · ${(r.ms / 1000).toFixed(0)}s · $${cost(r.done.usage).toFixed(3)}`);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, "index.html"), r.done.html);
  fs.writeFileSync(
    path.join(dir, "curio.json"),
    JSON.stringify({ meta: r.done.meta, prompt: s.prompt, createdAt: new Date().toISOString() }, null, 2) + "\n",
  );
  const qa = await checkCurio({ file: path.join(dir, "index.html"), outPrefix: path.join(dir, "qa"), quiet: true });
  console.log(`  QA: ${qa.ok ? "pass" : "FAIL " + qa.problems.join("; ")} · reacted ${(qa.changedAfterPlay * 100).toFixed(1)}% · ${qa.bytes} bytes${qa.errors.length ? "\n  " + qa.errors.join("\n  ") : ""}`);
  rows.push({ slug: s.slug, ok: qa.ok, title: r.done.meta.title, kb: (qa.bytes / 1024).toFixed(1), secs: (r.ms / 1000).toFixed(0), usd: cost(r.done.usage).toFixed(3), note: qa.problems.join("; ") });
}

console.log("\nsummary");
for (const r of rows) {
  console.log(`  ${r.ok ? "PASS" : "FAIL"}  ${r.slug.padEnd(13)} ${(r.title || "").padEnd(18)} ${r.kb ?? "-"} KB  ${r.secs ?? "-"}s  $${r.usd ?? "-"}  ${r.note || ""}`);
}
const total = rows.reduce((a, r) => a + Number(r.usd || 0), 0);
console.log(`  total $${total.toFixed(3)} · ${rows.filter((r) => r.ok).length}/${rows.length} passed`);
process.exit(rows.every((r) => r.ok) ? 0 : 1);
