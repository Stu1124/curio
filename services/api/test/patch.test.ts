import { describe, expect, it } from "vitest";
import { applyPatch, parsePatch } from "../src/patch";
import { SAMPLE_DOC } from "./helpers/fakes";

describe("parsePatch", () => {
  it("parses pairs, strips one newline inside tags, ignores step comments between pairs", () => {
    const body = `
<!-- step: Faster -->
<find>
const SPEED = 120;
</find>
<replace>
const SPEED = 144;
</replace>
<!-- step: Scoring -->
<find>return n * 10;</find><replace>return n * 10 * combo;</replace>
`;
    const { edits, problems } = parsePatch(body);
    expect(problems).toEqual([]);
    expect(edits).toEqual([
      { find: "const SPEED = 120;", replace: "const SPEED = 144;" },
      { find: "return n * 10;", replace: "return n * 10 * combo;" },
    ]);
  });

  it("keeps inner indentation and only one newline", () => {
    const { edits } = parsePatch("<find>\n\n  a\n\n</find><replace>\n  b\n</replace>");
    expect(edits[0]).toEqual({ find: "\n  a\n", replace: "  b" });
  });

  it("reports structural problems", () => {
    expect(parsePatch("").problems[0]).toMatch(/no <find>/);
    expect(parsePatch("<find>a").problems[0]).toMatch(/not closed/);
    expect(parsePatch("<find>a</find><find>b</find><replace>c</replace>").problems[0]).toMatch(/no <replace>/);
    expect(parsePatch("<find>a</find><replace>b").problems[0]).toMatch(/not closed/);
  });

  it("allows an empty replace (deletion)", () => {
    expect(parsePatch("<find>x</find><replace></replace>").edits).toEqual([{ find: "x", replace: "" }]);
  });
});

describe("applyPatch", () => {
  it("applies edits in order, literally", () => {
    const r = applyPatch(SAMPLE_DOC, [
      { find: "const SPEED = 120;", replace: "const SPEED = 144; // $& $1 $$ kept" },
      { find: "function score(n){ return n * 10; }", replace: "let combo = 1;\nfunction score(n){ return n * 10 * combo; }" },
    ]);
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.html).toContain("const SPEED = 144; // $& $1 $$ kept");
    expect(r.html).toContain("let combo = 1;");
    expect(r.html).toContain("const re = 'a$&b$1c$$';");
  });

  it("applies sequentially: a later edit can target text inserted by an earlier one", () => {
    const r = applyPatch("A B C", [
      { find: "B", replace: "B X" },
      { find: "X", replace: "Y" },
    ]);
    expect(r).toEqual({ ok: true, html: "A B Y C" });
  });

  it("fails all-or-nothing when a find is missing or ambiguous", () => {
    const missing = applyPatch(SAMPLE_DOC, [
      { find: "const SPEED = 120;", replace: "const SPEED = 1;" },
      { find: "const SPEED = 999;", replace: "x" },
    ]);
    expect(missing.ok).toBe(false);
    if (!missing.ok) expect(missing.problems[0]).toMatch(/edit 2: .*not found/);

    const dup = applyPatch("x x", [{ find: "x", replace: "y" }]);
    expect(dup.ok).toBe(false);
    if (!dup.ok) expect(dup.problems[0]).toMatch(/more than once/);
  });

  it("does not normalize whitespace", () => {
    const r = applyPatch("  a = 1;", [{ find: "a  = 1;", replace: "a = 2;" }]);
    expect(r.ok).toBe(false);
  });

  it("rejects an empty find", () => {
    expect(applyPatch("abc", [{ find: "", replace: "x" }]).ok).toBe(false);
  });
});
