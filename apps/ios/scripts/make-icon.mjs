// Renders the app icon (light + dark) to the asset catalog with headless Chrome.
// usage: node apps/ios/scripts/make-icon.mjs
import { writeFileSync, mkdirSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

const here = path.dirname(fileURLToPath(import.meta.url));
const outDir = path.resolve(here, "../Curio/Resources/Assets.xcassets/AppIcon.appiconset");
const tmp = "/tmp/curio-icon";
mkdirSync(tmp, { recursive: true });

// Thick arc band from a0 to a1 (radians, y-down) between radii r0 < r1.
function band(cx, cy, r0, r1, a0, a1) {
  const p = (r, a) => `${(cx + r * Math.cos(a)).toFixed(2)} ${(cy + r * Math.sin(a)).toFixed(2)}`;
  const large = a1 - a0 > Math.PI ? 1 : 0;
  return `M${p(r1, a0)} A${r1} ${r1} 0 ${large} 1 ${p(r1, a1)} L${p(r0, a1)} A${r0} ${r0} 0 ${large} 0 ${p(r0, a0)} Z`;
}

function svg({ bg, ink, signal, grainOpacity, blend }) {
  const cx = 476, cy = 540, gap = 0.62;
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs><filter id="n" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency="0.72" numOctaves="2" stitchTiles="stitch"/>
  <feColorMatrix values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 -1.6 1.1"/></filter></defs>
  <rect width="1024" height="1024" fill="${bg}"/>
  <path d="${band(cx, cy, 196, 352, gap, 2 * Math.PI - gap)}" fill="${ink}"/>
  <circle cx="${cx + 286}" cy="${cy + 6}" r="104" fill="${signal}" style="mix-blend-mode:${blend}" transform="translate(-7 5)"/>
  <rect width="1024" height="1024" filter="url(#n)" opacity="${grainOpacity}" style="mix-blend-mode:multiply"/>
</svg>`;
}

const variants = [
  { file: "AppIcon.png", bg: "#f3efe6", ink: "#17150f", signal: "#ff4d1c", grainOpacity: 0.16, blend: "multiply" },
  { file: "AppIcon-dark.png", bg: "#121110", ink: "#f3efe6", signal: "#ff4d1c", grainOpacity: 0.22, blend: "normal" },
];
for (const v of variants) {
  const html = `<!doctype html><style>html,body{margin:0;background:${v.bg}}svg{display:block}</style>${svg(v)}`;
  const h = path.join(tmp, v.file.replace(".png", ".html"));
  writeFileSync(h, html);
  execFileSync("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [
    "--headless=new", "--disable-gpu", "--hide-scrollbars", "--window-size=1024,1024",
    "--force-device-scale-factor=1", `--screenshot=${path.join(outDir, v.file)}`, `file://${h}`,
  ], { stdio: "ignore" });
  console.log(path.join(outDir, v.file));
}
