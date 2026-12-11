// Patch protocol (keep in sync with the rules in prompts/change.ts):
// - <find>…</find><replace>…</replace> pairs inside <curio-patch>.
// - One line break right after the opening tag and right before the closing tag
//   is stripped from both find and replace. Nothing else is normalized.
// - Edits apply in order, each to the result of the previous one.
// - Each find must occur exactly once at the moment it is applied.
// - Replacement is literal (indexOf/slice), never String.replace, so `$&`, `$1`
//   and `$$` in generated JS are kept as written.

export interface PatchEdit {
  find: string;
  replace: string;
}

export interface PatchParse {
  edits: PatchEdit[];
  problems: string[];
}

function trimOneNewline(s: string): string {
  if (s.startsWith("\r\n")) s = s.slice(2);
  else if (s.startsWith("\n")) s = s.slice(1);
  if (s.endsWith("\r\n")) s = s.slice(0, -2);
  else if (s.endsWith("\n")) s = s.slice(0, -1);
  return s;
}

export function parsePatch(body: string): PatchParse {
  const edits: PatchEdit[] = [];
  const problems: string[] = [];
  let i = 0;
  for (;;) {
    const fs = body.indexOf("<find>", i);
    if (fs < 0) break;
    const fe = body.indexOf("</find>", fs + 6);
    if (fe < 0) {
      problems.push(`edit ${edits.length + 1}: <find> is not closed`);
      break;
    }
    const rs = body.indexOf("<replace>", fe + 7);
    const nextFind = body.indexOf("<find>", fe + 7);
    if (rs < 0 || (nextFind >= 0 && nextFind < rs)) {
      problems.push(`edit ${edits.length + 1}: <find> has no <replace>`);
      i = fe + 7;
      continue;
    }
    const re = body.indexOf("</replace>", rs + 9);
    if (re < 0) {
      problems.push(`edit ${edits.length + 1}: <replace> is not closed`);
      break;
    }
    edits.push({
      find: trimOneNewline(body.slice(fs + 6, fe)),
      replace: trimOneNewline(body.slice(rs + 9, re)),
    });
    i = re + 10;
  }
  if (!edits.length && !problems.length) problems.push("the patch contains no <find>/<replace> pairs");
  return { edits, problems };
}

function countOccurrences(hay: string, needle: string, cap = 2): number {
  let n = 0;
  let i = 0;
  while (n < cap) {
    const j = hay.indexOf(needle, i);
    if (j < 0) break;
    n++;
    i = j + 1;
  }
  return n;
}

function preview(s: string): string {
  const one = s.replace(/\s+/g, " ").trim();
  return one.length > 70 ? one.slice(0, 70) + "…" : one;
}

export type ApplyResult = { ok: true; html: string } | { ok: false; problems: string[] };

/** Apply all edits or none. */
export function applyPatch(html: string, edits: PatchEdit[]): ApplyResult {
  let doc = html;
  const problems: string[] = [];
  edits.forEach((e, idx) => {
    const n = idx + 1;
    if (!e.find) {
      problems.push(`edit ${n}: <find> is empty`);
      return;
    }
    const count = countOccurrences(doc, e.find);
    if (count === 0) {
      problems.push(`edit ${n}: <find> text was not found: "${preview(e.find)}"`);
      return;
    }
    if (count > 1) {
      problems.push(`edit ${n}: <find> text appears more than once: "${preview(e.find)}"`);
      return;
    }
    const at = doc.indexOf(e.find);
    doc = doc.slice(0, at) + e.replace + doc.slice(at + e.find.length);
  });
  return problems.length ? { ok: false, problems } : { ok: true, html: doc };
}
