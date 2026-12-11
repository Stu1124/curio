// Renders every pattern family × a few palettes to a contact sheet PNG (headless Chrome).
// usage: node shared/cover/contact-sheet.mjs [out.png] [seedOffset]
import { createRequire } from "node:module";
import { writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

const require = createRequire(import.meta.url);
const here = path.dirname(fileURLToPath(import.meta.url));
const { generateCover, coverToSVG, PATTERNS } = require("./cover.js");
const out = process.argv[2] || "/tmp/curio-covers/sheet.png";
const seedOffset = Number(process.argv[3] || 0);
const fontPath = path.resolve(here, "../../apps/ios/Curio/Resources/Fonts/BricolageGrotesque.ttf");

const palettes = [
  ["#10232b", "#f4ead5", "#f2a541"],
  ["#f4efe3", "#2f7f8f", "#f2a541"],
  ["#f1e6d0", "#1d3557", "#e63946"],
  ["#ffd23f", "#1f1f1f", "#ee4266"],
  ["#e8eee9", "#0f5132", "#f4a259"],
  ["#2d1e2f", "#f7b32b", "#e4572e"],
];
const titles = ["Lantern Drift", "Tiny Orbit", "Paper Wolf", "Moss", "Night Market", "Fold", "Gravel Run", "Quiet Hours"];

let cells = "";
const only = (process.env.ONLY || "").split(",").filter(Boolean);
PATTERNS.forEach((pattern, pi) => {
  if (only.length && !only.includes(pattern)) return;
  palettes.forEach((palette, i) => {
    const seed = 1000 + pi * 97 + i * 13 + seedOffset;
    const title = titles[(pi + i) % titles.length];
    const c = generateCover({ palette, pattern, seed, title });
    cells += `<div class="card"><div class="cover">${coverToSVG(c, { idPrefix: `p${pi}x${i}` })}
      <div class="t" style="color:${c.titleColor}">${title}</div></div>
      <div class="m">${pattern.toUpperCase()} · ${seed}</div></div>`;
  });
});

const html = `<!doctype html><meta charset=utf-8><style>
@font-face{font-family:B;src:url("file://${fontPath}")}
body{margin:0;padding:24px;background:#f3efe6;font-family:-apple-system,system-ui}
.grid{display:grid;grid-template-columns:repeat(${palettes.length},180px);gap:22px 16px}
.cover{position:relative;width:180px;height:240px;border-radius:11px;overflow:hidden;box-shadow:0 0 0 1px rgba(23,21,15,.08) inset,0 1px 2px rgba(23,21,15,.12),0 6px 14px -6px rgba(23,21,15,.25)}
.cover svg{display:block;width:100%;height:100%}
.t{position:absolute;left:13px;right:30px;bottom:12px;font:800 24px/0.95 B;font-variation-settings:"wdth" 80,"opsz" 72;letter-spacing:-0.5px}
.m{font:600 9px ui-monospace,Menlo;letter-spacing:.08em;color:rgba(23,21,15,.55);margin-top:7px}
</style><div class=grid>${cells}</div>`;
const htmlPath = out.replace(/\.png$/, ".html");
execFileSync("mkdir", ["-p", path.dirname(out)]);
writeFileSync(htmlPath, html);
const width = 48 + palettes.length * 180 + (palettes.length - 1) * 16;
const height = 48 + (only.length || PATTERNS.length) * (240 + 22 + 18);
execFileSync("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [
  "--headless=new", "--disable-gpu", "--hide-scrollbars", "--allow-file-access-from-files",
  `--window-size=${width},${height}`, `--screenshot=${out}`, "--force-device-scale-factor=1", `file://${htmlPath}`,
], { stdio: "ignore" });
console.log(out);
