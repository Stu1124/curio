// Incremental parser for the model output protocol:
//   <curio-meta>{json}</curio-meta>
//   [<curio-summary>…</curio-summary>]               (changes)
//   <!DOCTYPE html> … <!-- step: … --> … </html>      (makes, full-doc changes)
//   <curio-patch> <find>…</find><replace>…</replace> … </curio-patch>   (changes)
//   <curio-refusal>…</curio-refusal>
// Chunks can split anywhere, including inside tags and markers.

export type ParserEvent =
  | { type: "meta"; raw: unknown }
  | { type: "step"; text: string }
  | { type: "refusal"; text: string };

const META_OPEN = "<curio-meta>";
const META_CLOSE = "</curio-meta>";
const REFUSAL_OPEN = "<curio-refusal>";
const REFUSAL_CLOSE = "</curio-refusal>";
const STEP_RE = /<!--\s*step:\s*([\s\S]*?)\s*-->/g;
const MAX_STEP_SCAN = 400; // a step marker longer than this is ignored

export function cleanStep(s: string): string {
  const t = s.replace(/<[^>]*>/g, "").replace(/\s+/g, " ").trim();
  return t.length > 80 ? t.slice(0, 79).trimEnd() + "…" : t;
}

/** Finds one <open>…</close> pair incrementally, searching only new text each push. */
class TagWatcher {
  private openAt = -1;
  done = false;
  constructor(private open: string, private close: string) {}
  /** Returns the inner text once the pair is complete (only once). */
  check(text: string, prevLen: number): string | null {
    if (this.done) return null;
    if (this.openAt < 0) {
      this.openAt = text.indexOf(this.open, Math.max(0, prevLen - this.open.length + 1));
      if (this.openAt < 0) return null;
    }
    const from = Math.max(this.openAt + this.open.length, prevLen - this.close.length + 1);
    const e = text.indexOf(this.close, from);
    if (e < 0) return null;
    this.done = true;
    return text.slice(this.openAt + this.open.length, e);
  }
}

export class StreamParser {
  text = "";
  private meta = new TagWatcher(META_OPEN, META_CLOSE);
  private refusal = new TagWatcher(REFUSAL_OPEN, REFUSAL_CLOSE);
  private stepScan = 0;
  steps: string[] = [];

  push(chunk: string): ParserEvent[] {
    if (!chunk) return [];
    const prevLen = this.text.length;
    this.text += chunk;
    const out: ParserEvent[] = [];

    const metaJson = this.meta.check(this.text, prevLen);
    if (metaJson != null) {
      try {
        out.push({ type: "meta", raw: JSON.parse(metaJson) });
      } catch {
        // Malformed meta: the final pass will synthesize one.
      }
    }

    const refusal = this.refusal.check(this.text, prevLen);
    if (refusal != null) out.push({ type: "refusal", text: refusal.trim() });

    // Steps: any marker completed by this chunk starts within MAX_STEP_SCAN of
    // the old end, so only that window is scanned (linear overall). A partial
    // marker at the end is picked up by a later push.
    STEP_RE.lastIndex = Math.max(this.stepScan, prevLen - MAX_STEP_SCAN);
    let m: RegExpExecArray | null;
    while ((m = STEP_RE.exec(this.text))) {
      this.stepScan = STEP_RE.lastIndex;
      if (m[0].length > MAX_STEP_SCAN) continue;
      const t = cleanStep(m[1] ?? "");
      // Models sometimes repeat a marker (e.g. once in CSS, once in the script).
      if (t && !this.steps.includes(t)) {
        this.steps.push(t);
        out.push({ type: "step", text: t });
      }
    }
    return out;
  }
}

// ---- final extraction -------------------------------------------------------

function between(text: string, open: string, close: string): string | null {
  const s = text.indexOf(open);
  if (s < 0) return null;
  const e = text.indexOf(close, s + open.length);
  if (e < 0) return null;
  return text.slice(s + open.length, e);
}

export function extractMeta(text: string): unknown | null {
  const raw = between(text, META_OPEN, META_CLOSE);
  if (raw == null) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

export function extractSummary(text: string): string | null {
  const raw = between(text, "<curio-summary>", "</curio-summary>");
  if (raw == null) return null;
  const t = raw.replace(/\s+/g, " ").trim();
  return t ? t.slice(0, 120) : null;
}

export function extractRefusal(text: string): string | null {
  const raw = between(text, REFUSAL_OPEN, REFUSAL_CLOSE);
  return raw == null ? null : raw.trim() || "This one can't be made.";
}

/**
 * Pull the HTML document out of the output. Tolerates leading prose, code fences,
 * and trailing junk. Returns null when there is no document.
 */
export function extractHtml(text: string): string | null {
  // Work after the meta/summary tags so a stray "<html" in them can't confuse us.
  let start = 0;
  for (const close of [META_CLOSE, "</curio-summary>"]) {
    const i = text.indexOf(close);
    if (i >= 0) start = Math.max(start, i + close.length);
  }
  const rest = text.slice(start);
  let s = rest.search(/<!doctype\s+html/i);
  if (s < 0) s = rest.search(/<html[\s>]/i);
  if (s < 0) return null;
  let doc = rest.slice(s);
  const end = doc.toLowerCase().lastIndexOf("</html>");
  if (end >= 0) {
    doc = doc.slice(0, end + "</html>".length);
  } else {
    doc = doc.replace(/\s*```\s*$/, "");
  }
  return doc.trim();
}

/** The raw patch body, or null if the output has no patch. */
export function extractPatchBody(text: string): string | null {
  const s = text.indexOf("<curio-patch>");
  if (s < 0) return null;
  const e = text.indexOf("</curio-patch>", s);
  return text.slice(s + "<curio-patch>".length, e < 0 ? undefined : e);
}
