export const PATTERNS = [
  "bands", "dots", "arcs", "grid", "waves", "burst", "blocks", "rings", "stripes", "orbits",
] as const;
export type Pattern = (typeof PATTERNS)[number];
export type Kind = "game" | "toy" | "tool";

export interface Cover {
  palette: [string, string, string];
  pattern: Pattern;
  seed: number;
}

export interface Meta {
  title: string;
  tagline: string;
  kind: Kind;
  cover: Cover;
}

const DEFAULT_PALETTE: [string, string, string] = ["#F3EFE6", "#17150F", "#FF4D1C"];
const HEX = /^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{3})$/;

function clean(s: unknown, max: number): string {
  if (typeof s !== "string") return "";
  const t = s.replace(/[\u0000-\u001f<>]/g, " ").replace(/\s+/g, " ").trim();
  return t.length > max ? t.slice(0, max).trimEnd() : t;
}

function expandHex(h: string): string {
  if (h.length === 4) h = "#" + h[1] + h[1] + h[2] + h[2] + h[3] + h[3];
  return h.toUpperCase();
}

/** FNV-1a, used to derive a stable seed when the model gives none. */
export function hashSeed(s: string): number {
  let h = 0x811c9dc5;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 0x01000193);
  }
  return h >>> 0;
}

/** Coerce whatever the model produced into a valid Meta. Never throws. */
export function sanitizeMeta(raw: unknown, fallbackTitle = "Untitled"): Meta {
  const o = (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>;
  const title = clean(o.title, 40) || clean(fallbackTitle, 40) || "Untitled";
  const tagline = clean(o.tagline, 80);
  const kind: Kind = o.kind === "toy" || o.kind === "tool" ? o.kind : "game";
  const c = (o.cover && typeof o.cover === "object" ? o.cover : {}) as Record<string, unknown>;
  const pal = Array.isArray(c.palette) ? c.palette : [];
  const palette = DEFAULT_PALETTE.map((d, i) =>
    typeof pal[i] === "string" && HEX.test(pal[i] as string) ? expandHex(pal[i] as string) : d,
  ) as [string, string, string];
  const pattern: Pattern = PATTERNS.includes(c.pattern as Pattern) ? (c.pattern as Pattern) : "bands";
  let seed = typeof c.seed === "number" && Number.isFinite(c.seed) ? Math.abs(Math.floor(c.seed)) : NaN;
  if (!Number.isFinite(seed) || seed > Number.MAX_SAFE_INTEGER) seed = hashSeed(title);
  return { title, tagline, kind, cover: { palette, pattern, seed } };
}

/** First few words of a prompt, used as a title if the model gives no meta. */
export function titleFromPrompt(prompt: string): string {
  const words = prompt.replace(/[^\p{L}\p{N}\s'-]/gu, " ").split(/\s+/).filter(Boolean).slice(0, 3);
  if (!words.length) return "Untitled";
  return words.map((w) => w[0]!.toUpperCase() + w.slice(1)).join(" ");
}
