import { describe, expect, it } from "vitest";
import { runMake } from "../src/generate";
import { SAMPLE_OUTPUT, ScriptedModel, testConfig } from "./helpers/fakes";

const IDENTITY = { title: "Vigil Beam", tagline: "Guide the boats home", kind: "game", palette: ["#0B1A2E", "#F2C14E", "#E8745A"], pattern: "arcs" };

class IdentityModel extends ScriptedModel {
  identityCalls = 0;
  constructor(turns: ConstructorParameters<typeof ScriptedModel>[0], private result: unknown) {
    super(turns);
  }
  async identity(): Promise<unknown | null> {
    this.identityCalls++;
    return this.result;
  }
}

describe("fast identity pass", () => {
  it("emits the identity meta before any model text, locks it, and tells the main model to keep it", async () => {
    const client = new IdentityModel([{ text: SAMPLE_OUTPUT }], IDENTITY);
    const events: { e: string; d: any }[] = [];
    const out = await runMake("a lighthouse game", (e, d) => events.push({ e, d }), { client, config: testConfig });
    expect(out.ok).toBe(true);
    const metas = events.filter((x) => x.e === "meta");
    expect(metas).toHaveLength(1); // the model's own <curio-meta> never replaces it
    expect(events.findIndex((x) => x.e === "meta")).toBeLessThan(events.findIndex((x) => x.e === "status" && x.d.phase === "writing"));
    expect(metas[0]!.d.title).toBe("Vigil Beam");
    expect(metas[0]!.d.cover.palette).toEqual(["#0B1A2E", "#F2C14E", "#E8745A"]);
    expect(metas[0]!.d.cover.pattern).toBe("arcs");
    if (!out.ok) return;
    expect(out.done.meta).toEqual(metas[0]!.d);
    const userMsg = client.calls[0]!.messages[0]!.content;
    expect(userMsg).toContain("a lighthouse game");
    expect(userMsg).toContain('"title":"Vigil Beam"');
  });

  it("falls back to the main model's own meta when the identity pass fails", async () => {
    const client = new IdentityModel([{ text: SAMPLE_OUTPUT }], null);
    const events: { e: string; d: any }[] = [];
    const out = await runMake("a paper boat", (e, d) => events.push({ e, d }), { client, config: testConfig });
    expect(client.identityCalls).toBe(1);
    expect(out.ok && out.done.meta.title).toBe("Paper Current");
    expect(client.calls[0]!.messages[0]!.content).toBe("a paper boat");
  });

  it("is skipped when IDENTITY_MODEL is off", async () => {
    const client = new IdentityModel([{ text: SAMPLE_OUTPUT }], IDENTITY);
    await runMake("x", () => {}, { client, config: { ...testConfig, identityModel: null } });
    expect(client.identityCalls).toBe(0);
  });
});
