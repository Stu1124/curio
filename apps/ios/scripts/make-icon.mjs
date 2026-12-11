// Renders the app icon (light, dark, tinted) to the asset catalog with headless Chrome.
// usage: node apps/ios/scripts/make-icon.mjs
//
// The icon is a miniature cover: a vermilion sun half-sunk into an ink sea with paper
// reflections, print grain and a slightly misregistered sun — the same flat-poster
// language as the covers on the shelf. Three shapes, so it holds up at 60pt.
import { writeFileSync, mkdirSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

const here = path.dirname(fileURLToPath(import.meta.url));
const outDir = path.resolve(here, "../Curio/Resources/Assets.xcassets/AppIcon.appiconset");
const tmp = "/tmp/curio-icon";
mkdirSync(tmp, { recursive: true });

function svg({ bg, sea, sun, glint, bar, grainOpacity, grainBlend, sunBlend }) {
  const horizon = 600;
  const cx = 540, r = 236;
  // Reflections: paper strokes on the sea, shorter as they go down.
  const glints = [
    [300, 668, 440, 30],
    [352, 736, 336, 24],
    [404, 796, 232, 18],
  ];
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <filter id="n" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency="0.8" numOctaves="2" stitchTiles="stitch"/>
      <feColorMatrix values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 -1.6 1.1"/></filter>
    <clipPath id="sky"><rect width="1024" height="${horizon}"/></clipPath>
  </defs>
  <rect width="1024" height="1024" fill="${bg}"/>
  <g clip-path="url(#sky)"><circle cx="${cx + 7}" cy="${horizon - 4}" r="${r}" fill="${sun}" style="mix-blend-mode:${sunBlend}"/></g>
  <rect y="${horizon}" width="1024" height="${1024 - horizon}" fill="${sea}"/>
  ${glints.map(([x, y, w, h]) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${h / 2}" fill="${glint}"/>`).join("\n  ")}
  <rect width="1024" height="1024" filter="url(#n)" opacity="${grainOpacity}" style="mix-blend-mode:${grainBlend}"/>
</svg>`;
}

const variants = [
  { file: "AppIcon.png", bg: "#f3efe6", sea: "#17150f", sun: "#ff4d1c", glint: "#f3efe6", bar: "#ff4d1c",
    grainOpacity: 0.16, grainBlend: "multiply", sunBlend: "multiply" },
  { file: "AppIcon-dark.png", bg: "#121110", sea: "#f3efe6", sun: "#ff4d1c", glint: "#121110", bar: "#ff4d1c",
    grainOpacity: 0.2, grainBlend: "normal", sunBlend: "normal" },
  // Tinted: grayscale on black; the system applies the tint.
  { file: "AppIcon-tinted.png", bg: "#000000", sea: "#8c8c8c", sun: "#ffffff", glint: "#000000", bar: "#ffffff",
    grainOpacity: 0, grainBlend: "normal", sunBlend: "normal" },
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
