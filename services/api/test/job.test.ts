import { describe, expect, it } from "vitest";
import { JobCore, HEARTBEAT_MS, RETAIN_MS, type JobInput } from "../src/job/core";
import { jobRunner } from "../src/job/handler";
import { MemoryKV, MemoryStorage, ScriptedModel, SAMPLE_DOC, SAMPLE_META, SAMPLE_OUTPUT, readSse, testConfig, type ScriptedTurn } from "./helpers/fakes";
import { chargeQuota, checkQuota } from "../src/quota";

function setup(turns: ScriptedTurn[], opts: { now?: () => number } = {}) {
  const storage = new MemoryStorage();
  const kv = new MemoryKV();
  const model = new ScriptedModel(turns);
  const charges: string[] = [];
  const deps = {
    run: jobRunner(() => model, testConfig),
    charge: async (rec: { deviceId: string; tier: "free" | "pro"; action: "make" | "change" }) => {
      charges.push(rec.deviceId);
      await chargeQuota(kv, rec.deviceId, rec.tier, rec.action, Date.now());
    },
    now: opts.now,
    keepAliveMs: 20,
  };
  const core = new JobCore(storage, deps);
  return { storage, kv, model, charges, core, deps };
}

const REC = { id: "a".repeat(64), deviceId: "device-0001", tier: "free" as const, action: "make" as const };
const MAKE: JobInput = { kind: "make", prompt: "a paper boat river game" };

function gate() {
  let open!: () => void;
  const p = new Promise<void>((r) => (open = r));
  return { p, open };
}

describe("JobCore", () => {
  it("streams job → status → meta → steps → progress → done, and charges quota once", async () => {
    const { core, charges, kv } = setup([{ text: SAMPLE_OUTPUT }]);
    await core.start(REC, MAKE);
    const events = await readSse(core.subscribe());
    const names = events.map((e) => e.event);
    expect(names[0]).toBe("job");
    expect(events[0]!.data).toEqual({ id: REC.id });
    expect(names).toContain("meta");
    expect(names.indexOf("meta")).toBeLessThan(names.indexOf("step"));
    expect(events.filter((e) => e.event === "step").map((e) => e.data.text)).toEqual([
      "Setting the paper colors",
      "Drawing the river",
      "Writing the scoring",
    ]);
    expect(events.filter((e) => e.event === "status").map((e) => e.data.phase)).toEqual(["thinking", "writing", "finishing"]);
    const done = events.at(-1)!;
    expect(done.event).toBe("done");
    expect(done.data.html).toBe(SAMPLE_DOC);
    // The server owns the cover seed (models reuse the same few), so only the seed differs.
    expect({ ...done.data.meta, cover: { ...done.data.meta.cover, seed: 0 } }).toEqual({ ...SAMPLE_META, cover: { ...SAMPLE_META.cover, seed: 0 } });
    expect(Number.isInteger(done.data.meta.cover.seed)).toBe(true);
    expect(done.data.usage).toMatchObject({ inputTokens: 1000 });
    await core.running;
    expect(charges).toEqual([REC.deviceId]);
    expect(core.record?.charged).toBe(true);
    expect((await checkQuota(kv, testConfig, REC.deviceId, "free", "make", Date.now())).ok).toBe(false);
  });

  it("start is idempotent (no second generation)", async () => {
    const { core, model } = setup([{ text: SAMPLE_OUTPUT }]);
    await core.start(REC, MAKE);
    await core.start(REC, MAKE);
    await core.running;
    expect(model.calls).toHaveLength(1);
  });

  it("keeps generating after the client disconnects; a new subscriber gets a full replay then live events", async () => {
    const g = gate();
    const { core, charges } = setup([{ text: SAMPLE_OUTPUT, gate: g.p }]);
    await core.start(REC, MAKE);

    // First client reads until the first step, then disconnects.
    const first = await readSse(core.subscribe(), (ev) => ev.some((e) => e.event === "step"));
    expect(first.some((e) => e.event === "done")).toBe(false);
    await new Promise((r) => setTimeout(r, 5));
    expect(core.subscriberCount).toBe(0);

    // Resume mid-run: replay everything so far, then continue live.
    const resumed = readSse(core.subscribe());
    await new Promise((r) => setTimeout(r, 30)); // a keep-alive or two go by
    g.open();
    const events = await resumed;
    const names = events.map((e) => e.event);
    expect(names[0]).toBe("job");
    expect(names.filter((n) => n === "meta")).toHaveLength(1);
    expect(names.filter((n) => n === "step")).toHaveLength(3);
    expect(names.at(-1)).toBe("done");
    await core.running;
    expect(charges).toHaveLength(1);
  });

  it("after completion, replays through done (also from a cold restart with only storage)", async () => {
    const { core, storage, deps } = setup([{ text: SAMPLE_OUTPUT }]);
    await core.start(REC, MAKE);
    await readSse(core.subscribe());
    await core.running;

    const cold = new JobCore(storage, deps); // a new instance after eviction
    await cold.load();
    const events = await readSse(cold.subscribe());
    expect(events[0]!.event).toBe("job");
    expect(events.at(-1)!.event).toBe("done");
    expect(events.at(-1)!.data.html).toBe(SAMPLE_DOC);
    expect(events.some((e) => e.event === "progress")).toBe(false); // progress is live-only
  });

  it("chunks large results in storage and reassembles them", async () => {
    const big = SAMPLE_OUTPUT.replace("</body>", `<!-- ${"x".repeat(300_000)} --></body>`);
    const { core, storage, deps } = setup([{ text: big }]);
    await core.start(REC, MAKE);
    await readSse(core.subscribe());
    await core.running;
    const largest = Math.max(...[...storage.data.values()].map((v) => JSON.stringify(v).length));
    expect(largest).toBeLessThan(70_000);
    const cold = new JobCore(storage, deps);
    await cold.load();
    const done = (await readSse(cold.subscribe())).at(-1)!;
    expect(done.data.html.length).toBeGreaterThan(300_000);
    const input = await cold.input();
    expect(input).toEqual(MAKE);
  });

  it("a restart while the result is being charged delivers the kept result instead of failing it", async () => {
    const { core, storage, deps, charges } = setup([{ text: SAMPLE_OUTPUT }]);
    const charge = deps.charge;
    // The charge reaches KV, then the object dies before `done` is stored (it never returns).
    deps.charge = async (rec) => {
      await charge(rec);
      await new Promise(() => {});
    };
    await core.start(REC, MAKE);
    for (let i = 0; i < 50 && charges.length === 0; i++) await new Promise((r) => setTimeout(r, 2));
    expect(charges).toHaveLength(1);

    // A fresh object on the same storage (eviction/deploy), woken by the heartbeat alarm.
    const restarted = new JobCore(storage, { ...deps, charge });
    await restarted.alarm();
    const events = await readSse(restarted.subscribe());
    expect(events.at(-1)!.event).toBe("done");
    expect(events.at(-1)!.data.html).toBe(SAMPLE_DOC);
    expect(restarted.record?.status).toBe("done");
    expect(charges).toHaveLength(1);

    // Same restart, but a cancel arrives before the alarm: it must not discard the kept result.
    const other = setup([{ text: SAMPLE_OUTPUT }]);
    const charge2 = other.deps.charge;
    other.deps.charge = async (rec) => {
      await charge2(rec);
      await new Promise(() => {});
    };
    await other.core.start(REC, MAKE);
    for (let i = 0; i < 50 && other.charges.length === 0; i++) await new Promise((r) => setTimeout(r, 2));
    const fresh = new JobCore(other.storage, { ...other.deps, charge: charge2 });
    expect(await fresh.cancel(REC.deviceId)).toBe("done");
    expect((await readSse(fresh.subscribe())).at(-1)!.event).toBe("done");
  });

  it("errors are terminal, persisted, and not charged", async () => {
    const { core, charges } = setup([{ text: "<curio-refusal>Let's make something kinder.</curio-refusal>" }]);
    await core.start(REC, MAKE);
    const events = await readSse(core.subscribe());
    expect(events.at(-1)).toEqual({ event: "error", data: { code: "refused", message: "Let's make something kinder." } });
    await core.running;
    expect(charges).toEqual([]);
  });

  it("maps stop_reason refusal → refused and max_tokens → too_large", async () => {
    const a = setup([{ text: "<curio-meta>{}</curio-meta><!DOCTYPE html><html><bo", stopReason: "refusal" }]);
    await a.core.start(REC, MAKE);
    expect((await readSse(a.core.subscribe())).at(-1)!.data.code).toBe("refused");
    const b = setup([{ text: "<curio-meta>{}</curio-meta><!DOCTYPE html><html><body>", stopReason: "max_tokens" }]);
    await b.core.start(REC, MAKE);
    expect((await readSse(b.core.subscribe())).at(-1)!.data.code).toBe("too_large");
  });

  it("an upstream exception becomes an upstream error", async () => {
    const { core } = setup([{ text: "", throws: new Error("socket hang up") }]);
    await core.start(REC, MAKE);
    expect((await readSse(core.subscribe())).at(-1)!.data.code).toBe("upstream");
  });

  it("alarm: heartbeat while running, fails a run lost to a restart, cleans up after 24h", async () => {
    let t = 1_000_000;
    const g = gate();
    const { core, storage, deps } = setup([{ text: SAMPLE_OUTPUT, gate: g.p }], { now: () => t });
    await core.start(REC, MAKE);
    expect(storage.alarm).toBe(t + HEARTBEAT_MS);
    t += HEARTBEAT_MS;
    await core.alarm();
    expect(storage.alarm).toBe(t + HEARTBEAT_MS); // still running → heartbeat

    // Simulate eviction: a fresh instance over the same storage has no in-memory run.
    const cold = new JobCore(storage, { ...deps, now: () => t });
    await cold.alarm();
    const events = await readSse(cold.subscribe());
    expect(events.at(-1)).toMatchObject({ event: "error", data: { code: "upstream" } });
    expect(storage.alarm).toBe(t + RETAIN_MS);

    t += RETAIN_MS;
    await cold.alarm();
    expect(storage.data.size).toBe(0);
    g.open();
  });

  it("change: applies a patch, reports summary + mode, and skips step markers already in the document", async () => {
    const patch = `<curio-meta>${JSON.stringify(SAMPLE_META)}</curio-meta>
<curio-summary>Made the boat faster</curio-summary>
<curio-patch>
<!-- step: Speeding up the boat -->
<find>
const SPEED = 120;
</find>
<replace>
const SPEED = 144;
</replace>
<!-- step: Adding a combo counter -->
<find><!-- step: Writing the scoring -->
function score(n){ return n * 10; }</find>
<replace><!-- step: Writing the scoring -->
let combo = 1;
function score(n){ return n * 10 * combo; }</replace>
</curio-patch>`;
    const { core, model } = setup([{ text: patch }]);
    await core.start({ ...REC, action: "change" }, { kind: "change", html: SAMPLE_DOC, meta: SAMPLE_META, instruction: "make the boat 20% faster", history: ["add sound"] });
    const events = await readSse(core.subscribe());
    expect(events.filter((e) => e.event === "step").map((e) => e.data.text)).toEqual(["Speeding up the boat", "Adding a combo counter"]);
    expect(events.some((e) => e.event === "meta")).toBe(false); // unchanged meta is not re-sent
    const done = events.at(-1)!.data;
    expect(done.mode).toBe("patch");
    expect(done.summary).toBe("Made the boat faster");
    expect(done.html).toContain("const SPEED = 144;");
    expect(done.html).toContain("let combo = 1;");
    expect(model.calls[0]!.messages[0]!.content).toContain("<current-document>");
    expect(model.calls[0]!.messages[0]!.content).toContain("1. add sound");
  });

  it("change: retries once with a full-document request when a find does not match", async () => {
    const badPatch = `<curio-meta>${JSON.stringify(SAMPLE_META)}</curio-meta>
<curio-summary>Made the boat faster</curio-summary>
<curio-patch><find>const SPEED = 999;</find><replace>const SPEED = 1;</replace></curio-patch>`;
    const full = `<curio-meta>${JSON.stringify({ ...SAMPLE_META, title: "Paper Rapids" })}</curio-meta>
<curio-summary>Made the boat faster</curio-summary>
${SAMPLE_DOC.replace("120", "144")}`;
    const { core, model } = setup([{ text: badPatch }, { text: full }]);
    await core.start({ ...REC, action: "change" }, { kind: "change", html: SAMPLE_DOC, meta: SAMPLE_META, instruction: "faster", history: [] });
    const events = await readSse(core.subscribe());
    expect(model.calls).toHaveLength(2);
    expect(model.calls[1]!.messages.map((m) => m.role)).toEqual(["user", "assistant", "user"]);
    expect(model.calls[1]!.messages[2]!.content).toMatch(/not found/);
    const done = events.at(-1)!.data;
    expect(done.mode).toBe("patch-then-full");
    expect(done.html).toContain("const SPEED = 144;");
    expect(done.meta.title).toBe("Paper Rapids");
    expect(done.usage.inputTokens).toBe(2000); // summed across both turns
    expect(events.filter((e) => e.event === "meta").map((e) => e.data.title)).toEqual(["Paper Rapids"]);
  });

  it("change: a second patch failure is not retried again", async () => {
    const badPatch = `<curio-meta>{}</curio-meta><curio-patch><find>nope</find><replace>x</replace></curio-patch>`;
    const { core, model } = setup([{ text: badPatch }, { text: badPatch }]);
    await core.start({ ...REC, action: "change" }, { kind: "change", html: SAMPLE_DOC, meta: SAMPLE_META, instruction: "x", history: [] });
    const events = await readSse(core.subscribe());
    expect(model.calls).toHaveLength(2);
    expect(events.at(-1)!.event).toBe("error");
    expect(events.at(-1)!.data.code).toBe("upstream");
  });
});
