import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { ADDED_SINCE_SPIKE, MAKE_SYSTEM } from "../src/prompts/make";
import { CHANGE_SYSTEM, changeUserMessage } from "../src/prompts/change";
import { HARD_CONSTRAINTS, QUALITY_BAR } from "../src/prompts/make";

const SPIKE = readFileSync(new URL("../../../research/spike-make-prompt.txt", import.meta.url), "utf8");

describe("prompts", () => {
  it("make prompt = the validated spike prompt + only the documented additions", () => {
    let current = MAKE_SYSTEM;
    for (const add of ADDED_SINCE_SPIKE) current = current.replace(add + "\n", "");
    expect(current.trim()).toBe(SPIKE.trim());
  });

  it("uses the brand-neutral host global", () => {
    expect(MAKE_SYSTEM).toContain("window.hostkit");
    expect(MAKE_SYSTEM).not.toMatch(/window\.curio|trinket/);
    expect(CHANGE_SYSTEM).not.toMatch(/window\.curio|trinket/);
  });

  it("change prompt reuses the make constraints verbatim and describes the patch protocol", () => {
    expect(CHANGE_SYSTEM).toContain(HARD_CONSTRAINTS);
    expect(CHANGE_SYSTEM).toContain(QUALITY_BAR);
    for (const s of ["<curio-patch>", "<find>", "<replace>", "<curio-summary>", "exactly once", "verbatim"]) {
      expect(CHANGE_SYSTEM).toContain(s);
    }
  });

  it("change user message carries meta, history, document, request", () => {
    const m = changeUserMessage({ html: "<html>DOC</html>", meta: { title: "T" }, instruction: " faster ", history: ["a", "b"] });
    expect(m).toContain('<current-meta>{"title":"T"}</current-meta>');
    expect(m).toContain("1. a\n2. b");
    expect(m).toContain("<current-document>\n<html>DOC</html>\n</current-document>");
    expect(m.endsWith("<request>faster</request>")).toBe(true);
  });
});
