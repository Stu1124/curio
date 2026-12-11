import { describe, expect, it } from "vitest";
import { createApp } from "../src/app";
import type { Env } from "../src/env";
import { makeChain, signJws, transaction } from "./helpers/x509-builder";
import { FakeJobNamespace, MemoryKV, SAMPLE_DOC, SAMPLE_META, SAMPLE_OUTPUT, ScriptedModel, parseSse, readSse, type ScriptedTurn } from "./helpers/fakes";

function env(turns: ScriptedTurn[], vars: Partial<Env> = {}) {
  const QUOTA = new MemoryKV();
  const SHARES = new MemoryKV();
  const model = new ScriptedModel(turns);
  const JOB = new FakeJobNamespace(() => ({ model, kv: QUOTA, keepAliveMs: 20 }));
  const e = { QUOTA, SHARES, JOB, ANTHROPIC_API_KEY: "test", ...vars } as unknown as Env;
  return { e, QUOTA, SHARES, JOB, model };
}

const app = createApp();
const DEV = { "x-curio-device": "4E1C3A90-1111-4A5B-9C2D-ABCDEF012345", "content-type": "application/json" };

function post(path: string, body: unknown, headers: Record<string, string> = {}) {
  return new Request(`https://api.test${path}`, { method: "POST", headers: { ...DEV, ...headers }, body: JSON.stringify(body) });
}

describe("HTTP routes", () => {
  it("GET /health", async () => {
    const res = await app.fetch(new Request("https://api.test/health"), env([]).e);
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ ok: true });
  });

  it("POST /v1/make streams SSE with job first and done last; quota charged at completion", async () => {
    const { e } = env([{ text: SAMPLE_OUTPUT }]);
    const before = await (await app.fetch(new Request("https://api.test/v1/account", { headers: DEV }), e)).json();
    expect(before).toEqual({ tier: "free", makesLeft: 1, changesLeft: 5 });

    const res = await app.fetch(post("/v1/make", { prompt: "a paper boat river game" }), e);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("text/event-stream");
    const events = parseSse(await res.text());
    expect(events[0]!.event).toBe("job");
    expect(events[0]!.data.id).toMatch(/^[0-9a-f]{64}$/);
    expect(events.at(-1)!.event).toBe("done");
    expect(events.at(-1)!.data.html).toBe(SAMPLE_DOC);

    const after = await (await app.fetch(new Request("https://api.test/v1/account", { headers: DEV }), e)).json();
    expect(after).toEqual({ tier: "free", makesLeft: 0, changesLeft: 5 });

    // second make → paywall, as an SSE error event with a 402
    const res2 = await app.fetch(post("/v1/make", { prompt: "another" }), e);
    expect(res2.status).toBe(402);
    expect(parseSse(await res2.text())).toEqual([{ event: "error", data: expect.objectContaining({ code: "paywall" }) }]);
  });

  it("GET /v1/jobs/:id replays a running job after the first client disconnects, then continues live", async () => {
    let open!: () => void;
    const g = new Promise<void>((r) => (open = r));
    const { e } = env([{ text: SAMPLE_OUTPUT, gate: g }]);
    const res = await app.fetch(post("/v1/make", { prompt: "boat" }, { "x-curio-debug-tier": "pro" }), e);
    const first = await readSse(res.body!, (ev) => ev.some((x) => x.event === "step"));
    const id = first[0]!.data.id;

    const resumed = await app.fetch(new Request(`https://api.test/v1/jobs/${id}`, { headers: DEV }), e);
    expect(resumed.status).toBe(200);
    const pending = readSse(resumed.body!);
    open();
    const events = await pending;
    expect(events[0]).toEqual({ event: "job", data: { id } });
    expect(events.at(-1)!.event).toBe("done");

    // after completion: replay to done again
    const again = parseSse(await (await app.fetch(new Request(`https://api.test/v1/jobs/${id}`, { headers: DEV }), e)).text());
    expect(again.at(-1)!.event).toBe("done");

    // another device can't read it
    const other = await app.fetch(new Request(`https://api.test/v1/jobs/${id}`, { headers: { "x-curio-device": "someone-else-0001" } }), e);
    expect(other.status).toBe(404);
    // unknown id
    const unknown = await app.fetch(new Request(`https://api.test/v1/jobs/${"f".repeat(64)}`, { headers: DEV }), e);
    expect(unknown.status).toBe(404);
  });

  it("POST /v1/jobs/:id/cancel aborts the run, ends it with error cancelled, and charges nothing", async () => {
    let open!: () => void;
    const g = new Promise<void>((r) => (open = r));
    const { e, JOB, model } = env([{ text: SAMPLE_OUTPUT, gate: g }, { text: SAMPLE_OUTPUT }]);
    const res = await app.fetch(post("/v1/make", { prompt: "boat" }), e);
    const live = res.body!.getReader();
    // read until the first step so the run is mid-stream
    const dec = new TextDecoder();
    let seen = "";
    while (!seen.includes("event: step")) seen += dec.decode((await live.read()).value, { stream: true });
    const id = parseSse(seen.slice(0, seen.indexOf("\n\n") + 2))[0]!.data.id as string;
    const cancelUrl = `https://api.test/v1/jobs/${id}/cancel`;

    // only the owner can cancel
    const other = await app.fetch(new Request(cancelUrl, { method: "POST", headers: { "x-curio-device": "someone-else-0001" } }), e);
    expect(other.status).toBe(404);
    expect((await app.fetch(new Request(`https://api.test/v1/jobs/${"f".repeat(64)}/cancel`, { method: "POST", headers: DEV }), e)).status).toBe(404);

    const cancelled = await app.fetch(new Request(cancelUrl, { method: "POST", headers: DEV }), e);
    expect(cancelled.status).toBe(200);
    expect(await cancelled.json()).toEqual({ ok: true, status: "error" });

    // the live stream ends with error{cancelled}
    let rest = seen;
    for (;;) {
      const { value, done } = await live.read();
      if (done) break;
      rest += dec.decode(value, { stream: true });
    }
    expect(parseSse(rest).at(-1)).toEqual({ event: "error", data: { code: "cancelled", message: "Stopped." } });

    // the model call saw the abort; let the scripted turn finish anyway, it must not land or charge
    expect(model.calls).toHaveLength(1);
    open();
    const obj = JOB.objects.get(id)!;
    await obj.core.running;
    expect(obj.core.record).toMatchObject({ status: "error", charged: false });
    const account = await (await app.fetch(new Request("https://api.test/v1/account", { headers: DEV }), e)).json();
    expect(account).toMatchObject({ makesLeft: 1 });

    // replay ends in cancelled, never done; a second cancel is a no-op
    const replay = parseSse(await (await app.fetch(new Request(`https://api.test/v1/jobs/${id}`, { headers: DEV }), e)).text());
    expect(replay.at(-1)!.data.code).toBe("cancelled");
    expect(replay.some((x) => x.event === "done")).toBe(false);
    expect(await (await app.fetch(new Request(cancelUrl, { method: "POST", headers: DEV }), e)).json()).toEqual({ ok: true, status: "error" });

    // a finished job can't be cancelled after the fact
    const res2 = await app.fetch(post("/v1/make", { prompt: "boat again" }), e);
    const done = parseSse(await res2.text());
    expect(done.at(-1)!.event).toBe("done");
    const after = await app.fetch(new Request(`https://api.test/v1/jobs/${done[0]!.data.id}/cancel`, { method: "POST", headers: DEV }), e);
    expect(await after.json()).toEqual({ ok: true, status: "done" });
  });

  it("debug tier header is ignored unless ALLOW_DEBUG_TIER=true", async () => {
    const off = env([]);
    const a = (await (await app.fetch(new Request("https://api.test/v1/account", { headers: { ...DEV, "x-curio-debug-tier": "pro" } }), off.e)).json()) as { tier: string };
    expect(a.tier).toBe("free");
    const on = env([], { ALLOW_DEBUG_TIER: "true" });
    const b = await (await app.fetch(new Request("https://api.test/v1/account", { headers: { ...DEV, "x-curio-debug-tier": "pro" } }), on.e)).json();
    expect(b).toMatchObject({ tier: "pro", makesLeft: null, changesLeft: null, dailyLeft: 40 });
  });

  it("validates input", async () => {
    const { e } = env([]);
    const noDevice = await app.fetch(new Request("https://api.test/v1/make", { method: "POST", body: "{}" }), e);
    expect(noDevice.status).toBe(400);
    expect((await app.fetch(post("/v1/make", { prompt: "" }), e)).status).toBe(400);
    expect((await app.fetch(post("/v1/make", { prompt: "x".repeat(2001) }), e)).status).toBe(400);
    expect((await app.fetch(new Request("https://api.test/v1/make", { method: "POST", headers: DEV, body: "not json" }), e)).status).toBe(400);
    expect((await app.fetch(post("/v1/change", { html: SAMPLE_DOC, meta: SAMPLE_META, instruction: "x".repeat(1001), history: [] }), e)).status).toBe(400);
    expect((await app.fetch(post("/v1/change", { html: "nope", meta: SAMPLE_META, instruction: "x", history: [] }), e)).status).toBe(400);
    const huge = SAMPLE_DOC.replace("</body>", "x".repeat(400 * 1024) + "</body>");
    const tooBig = await app.fetch(post("/v1/change", { html: huge, meta: SAMPLE_META, instruction: "x", history: [] }), e);
    expect(tooBig.status).toBe(413);
    expect(parseSse(await tooBig.text())[0]!.data.code).toBe("too_large");
  });

  it("per-IP rate limit", async () => {
    const { e } = env(Array.from({ length: 5 }, () => ({ text: SAMPLE_OUTPUT })), { RATE_LIMIT_PER_MIN: "2", ALLOW_DEBUG_TIER: "true" });
    const h = { "cf-connecting-ip": "9.9.9.9", "x-curio-debug-tier": "pro" };
    expect((await app.fetch(post("/v1/make", { prompt: "a" }, h), e)).status).toBe(200);
    expect((await app.fetch(post("/v1/make", { prompt: "b" }, h), e)).status).toBe(200);
    const limited = await app.fetch(post("/v1/make", { prompt: "c" }, h), e);
    expect(limited.status).toBe(429);
  });

  it("POST /v1/change streams a patched result", async () => {
    const patch = `<curio-meta>${JSON.stringify(SAMPLE_META)}</curio-meta><curio-summary>Faster boat</curio-summary>
<curio-patch><find>const SPEED = 120;</find><replace>const SPEED = 144;</replace></curio-patch>`;
    const { e } = env([{ text: patch }]);
    const res = await app.fetch(post("/v1/change", { html: SAMPLE_DOC, meta: SAMPLE_META, instruction: "faster", history: [] }), e);
    const events = parseSse(await res.text());
    expect(events[0]!.event).toBe("job");
    expect(events.at(-1)).toMatchObject({ event: "done", data: { summary: "Faster boat", mode: "patch" } });
    const acct = (await (await app.fetch(new Request("https://api.test/v1/account", { headers: DEV }), e)).json()) as { changesLeft: number };
    expect(acct.changesLeft).toBe(4);
  });

  it("Pro fair use is counted per subscription, not per device (a new x-curio-device doesn't reset it)", async () => {
    const chain = makeChain();
    const jws = signJws(transaction({ expiresDate: Date.now() + 86400_000 }), chain.leaf.priv, [chain.leaf.der, chain.inter.der, chain.root.der]);
    const { e } = env([{ text: SAMPLE_OUTPUT }, { text: SAMPLE_OUTPUT }], { ALLOW_UNVERIFIED_ENTITLEMENTS: "true", PRO_DAILY_ACTIONS: "1" });
    const pro = { "x-curio-entitlement": jws };

    const first = parseSse(await (await app.fetch(post("/v1/make", { prompt: "boat" }, pro), e)).text());
    expect(first.at(-1)!.event).toBe("done");

    const otherDevice = { ...pro, "x-curio-device": "0F0F0F0F-2222-4A5B-9C2D-ABCDEF012345" };
    const second = await app.fetch(post("/v1/make", { prompt: "boat" }, otherDevice), e);
    expect(second.status).toBe(429);
    expect(parseSse(await second.text())[0]!.data.code).toBe("quota");

    const acct = await (await app.fetch(new Request("https://api.test/v1/account", { headers: otherDevice }), e)).json();
    expect(acct).toMatchObject({ tier: "pro", dailyLeft: 0 });
    // The device's own free allowance is untouched by Pro use.
    const free = await (await app.fetch(new Request("https://api.test/v1/account", { headers: DEV }), e)).json();
    expect(free).toEqual({ tier: "free", makesLeft: 1, changesLeft: 5 });
  });

  it("share: Pro only, stores in KV, serves a sandboxed player page with escaped meta", async () => {
    const { e, SHARES } = env([], { ALLOW_DEBUG_TIER: "true", PUBLIC_BASE_URL: "https://curio.example" });
    const free = await app.fetch(post("/v1/share", { html: SAMPLE_DOC, meta: SAMPLE_META }), e);
    expect(free.status).toBe(402);

    const meta = { ...SAMPLE_META, title: `Boat </script><img src=x onerror=alert(1)>` };
    const doc = SAMPLE_DOC.replace("<title>", "<title></script><script>alert(2)</script>");
    const res = await app.fetch(post("/v1/share", { html: doc, meta }, { "x-curio-debug-tier": "pro" }), e);
    expect(res.status).toBe(200);
    const { id, url } = (await res.json()) as { id: string; url: string };
    expect(url).toBe(`https://curio.example/p/${id}`);
    expect(SHARES.data.has(`s:${id}`)).toBe(true);

    const page = await app.fetch(new Request(`https://api.test/p/${id}`), e);
    expect(page.status).toBe(200);
    expect(page.headers.get("content-security-policy")).toContain("connect-src 'none'");
    const html = await page.text();
    expect(html).toContain('setAttribute("sandbox","allow-scripts")');
    expect(html).not.toContain("<img src=x");
    expect(html).not.toContain("</script><script>alert(2)");
    expect(html).toContain("Made with Curio");
    expect(html).toContain("#FF4D1C");

    const missing = await app.fetch(new Request(`https://api.test/p/doesnotexist`), e);
    expect(missing.status).toBe(404);
  });
});
