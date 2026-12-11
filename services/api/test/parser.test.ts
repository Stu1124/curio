import { describe, expect, it } from "vitest";
import {
  StreamParser,
  extractHtml,
  extractMeta,
  extractPatchBody,
  extractRefusal,
  extractSummary,
  type ParserEvent,
} from "../src/parser";
import { SAMPLE_DOC, SAMPLE_META, SAMPLE_OUTPUT } from "./helpers/fakes";

function feed(chunks: string[]): ParserEvent[] {
  const p = new StreamParser();
  return chunks.flatMap((c) => p.push(c));
}

const EXPECTED_STEPS = ["Setting the paper colors", "Drawing the river", "Writing the scoring"];

describe("StreamParser", () => {
  it("emits meta then steps in order for a single chunk", () => {
    const ev = feed([SAMPLE_OUTPUT]);
    expect(ev[0]).toEqual({ type: "meta", raw: SAMPLE_META });
    expect(ev.filter((e) => e.type === "step").map((e) => (e as any).text)).toEqual(EXPECTED_STEPS);
  });

  it("gives identical events for every two-way split point (markers split across chunk boundaries)", () => {
    for (let i = 0; i <= SAMPLE_OUTPUT.length; i++) {
      const ev = feed([SAMPLE_OUTPUT.slice(0, i), SAMPLE_OUTPUT.slice(i)]);
      const metas = ev.filter((e) => e.type === "meta");
      const steps = ev.filter((e) => e.type === "step").map((e) => (e as any).text);
      expect(metas, `split at ${i}`).toHaveLength(1);
      expect(steps, `split at ${i}`).toEqual(EXPECTED_STEPS);
    }
  });

  it("handles one-character chunks", () => {
    const ev = feed([...SAMPLE_OUTPUT]);
    expect(ev.filter((e) => e.type === "meta")).toHaveLength(1);
    expect(ev.filter((e) => e.type === "step").map((e) => (e as any).text)).toEqual(EXPECTED_STEPS);
  });

  it("emits meta as soon as the closing tag lands, before the document", () => {
    const p = new StreamParser();
    const head = `<curio-meta>${JSON.stringify(SAMPLE_META)}</curio-me`;
    expect(p.push(head)).toEqual([]);
    expect(p.push("ta>\n<!DOC")).toEqual([{ type: "meta", raw: SAMPLE_META }]);
  });

  it("skips malformed meta JSON without throwing", () => {
    const ev = feed(["<curio-meta>{not json</curio-meta>\n<!DOCTYPE html><html><body><!-- step: Hi --></body></html>"]);
    expect(ev).toEqual([{ type: "step", text: "Hi" }]);
  });

  it("detects a refusal split across chunks", () => {
    const text = "<curio-refusal>I can't make that one.</curio-refusal>";
    for (let i = 0; i <= text.length; i++) {
      const ev = feed([text.slice(0, i), text.slice(i)]);
      expect(ev).toEqual([{ type: "refusal", text: "I can't make that one." }]);
    }
  });

  it("cleans and truncates step text", () => {
    const long = "x".repeat(120);
    const ev = feed([`<!-- step:   Drawing   <b>the</b>\n river  --><!-- step: ${long} -->`]);
    expect((ev[0] as any).text).toBe("Drawing the river");
    expect((ev[1] as any).text.length).toBeLessThanOrEqual(80);
  });

  it("ignores ordinary comments and does not rescan forever on an unclosed one", () => {
    const p = new StreamParser();
    const ev = [...p.push("<!-- just a comment --><!-- unclosed "), ...p.push("y".repeat(1000)), ...p.push("<!-- step: Later -->")];
    expect(ev).toEqual([{ type: "step", text: "Later" }]);
  });
});

describe("final extraction", () => {
  it("extracts meta and html", () => {
    expect(extractMeta(SAMPLE_OUTPUT)).toEqual(SAMPLE_META);
    expect(extractHtml(SAMPLE_OUTPUT)).toBe(SAMPLE_DOC);
  });

  it("tolerates leading prose, code fences and trailing junk", () => {
    const wrapped = `Sure! Here it is.\n<curio-meta>${JSON.stringify(SAMPLE_META)}</curio-meta>\n\`\`\`html\n${SAMPLE_DOC}\n\`\`\`\nEnjoy!`;
    expect(extractHtml(wrapped)).toBe(SAMPLE_DOC);
    expect(extractMeta(wrapped)).toEqual(SAMPLE_META);
  });

  it("handles a document cut off before </html> with a trailing fence", () => {
    const cut = "<curio-meta>{}</curio-meta>\n```html\n<!DOCTYPE html><html><body>hi\n```";
    expect(extractHtml(cut)).toBe("<!DOCTYPE html><html><body>hi");
  });

  it("returns null when there is no document", () => {
    expect(extractHtml("<curio-meta>{}</curio-meta> nothing here")).toBeNull();
  });

  it("does not mistake an <html mention inside meta for the document", () => {
    const t = `<curio-meta>{"title":"<html> toy"}</curio-meta>\n<!DOCTYPE html><html><body></body></html>`;
    expect(extractHtml(t)).toBe("<!DOCTYPE html><html><body></body></html>");
  });

  it("extracts summary, refusal and patch body", () => {
    const t = `<curio-meta>{}</curio-meta>\n<curio-summary> Made the boat
 faster </curio-summary>\n<curio-patch>\n<find>a</find><replace>b</replace>\n</curio-patch>`;
    expect(extractSummary(t)).toBe("Made the boat faster");
    expect(extractPatchBody(t)).toBe("\n<find>a</find><replace>b</replace>\n");
    expect(extractRefusal("<curio-refusal>No.</curio-refusal>")).toBe("No.");
    expect(extractRefusal("nothing")).toBeNull();
  });
});
