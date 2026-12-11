// Checks cover.js against fixtures.json (the same fixtures the iOS tests check in JavaScriptCore).
//   node shared/cover/test.mjs            → verify
//   node shared/cover/test.mjs --write    → regenerate fixtures.json (only when the algorithm changes on purpose)
import { createRequire } from "node:module";
import { readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

const require = createRequire(import.meta.url);
const here = path.dirname(fileURLToPath(import.meta.url));
const { generateCover, SplitMix64 } = require("./cover.js");
const fixturesPath = path.join(here, "fixtures.json");

const inputs = [
  { palette: ["#10232b", "#f4ead5", "#f2a541"], pattern: "waves", seed: 4127, title: "Lantern Drift" },
  { palette: ["#f4efe3", "#2f7f8f", "#f2a541"], pattern: "waves", seed: 42, title: "Paper Drift" },
  { palette: ["#f1e6d0", "#1d3557", "#e63946"], pattern: "arcs", seed: 0, title: "Zero" },
  { palette: ["#ffd23f", "#1f1f1f", "#ee4266"], pattern: "burst", seed: -7, title: "Negative" },
  { palette: ["#fff", "#fff", "nope"], pattern: "unknown", seed: 9007199254740991, title: "Bad input" },
  { palette: ["#2d1e2f", "#f7b32b", "#e4572e"], pattern: "orbits", seed: "18446744073709551615", title: "Max" },
];

function summarize(input) {
  const rng = new SplitMix64(input.seed);
  const rng5 = Array.from({ length: 5 }, () => rng.nextU64().toString());
  const c = generateCover(input);
  return {
    input,
    rng: rng5,
    pattern: c.pattern,
    seed: c.seed,
    bg: c.bg,
    titleColor: c.titleColor,
    layerCount: c.layers.length,
    primitiveCounts: c.layers.map((l) => l.items.length),
    firstPrimitive: c.layers[0].items[0],
  };
}

const actual = inputs.map(summarize);
if (process.argv.includes("--write")) {
  writeFileSync(fixturesPath, JSON.stringify({ version: 1, cases: actual }, null, 2) + "\n");
  console.log(`wrote ${actual.length} cases → ${fixturesPath}`);
  process.exit(0);
}

const expected = JSON.parse(readFileSync(fixturesPath, "utf8")).cases;
let fails = 0;
const near = (a, b) => typeof a === "number" && typeof b === "number" ? Math.abs(a - b) <= 0.02 : a === b;
function deepNear(a, b) {
  if (Array.isArray(a)) return Array.isArray(b) && a.length === b.length && a.every((x, i) => deepNear(x, b[i]));
  if (a && typeof a === "object") return b && typeof b === "object" && Object.keys(a).length === Object.keys(b).length && Object.keys(a).every((k) => deepNear(a[k], b[k]));
  return near(a, b);
}
expected.forEach((exp, i) => {
  const got = actual[i];
  for (const key of ["rng", "pattern", "seed", "bg", "titleColor", "layerCount", "primitiveCounts", "firstPrimitive"]) {
    const ok = key === "rng" ? JSON.stringify(exp.rng) === JSON.stringify(got.rng) : deepNear(exp[key], got[key]);
    if (!ok) { fails++; console.error(`case ${i} ${key}: expected ${JSON.stringify(exp[key])} got ${JSON.stringify(got[key])}`); }
  }
});
// Determinism: same input twice → identical JSON.
for (const input of inputs) if (JSON.stringify(generateCover(input)) !== JSON.stringify(generateCover(input))) { fails++; console.error("non-deterministic", input); }
console.log(fails ? `FAIL (${fails})` : `ok — ${expected.length} fixture cases`);
process.exit(fails ? 1 : 0);
