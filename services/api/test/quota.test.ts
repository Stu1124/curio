import { describe, expect, it } from "vitest";
import { config } from "../src/env";
import { account, chargeQuota, checkQuota, rateLimit, nextResetIso } from "../src/quota";
import { MemoryKV } from "./helpers/fakes";

const cfg = config({ FREE_MAKES: "1", FREE_CHANGES: "5", PRO_DAILY_ACTIONS: "3" });
const T0 = Date.UTC(2026, 11, 11, 15, 0, 0);

describe("quota", () => {
  it("free: one lifetime make, then paywall", async () => {
    const kv = new MemoryKV();
    expect(await checkQuota(kv, cfg, "dev-aaaa1111", "free", "make", T0)).toEqual({ ok: true });
    await chargeQuota(kv, "dev-aaaa1111", "free", "make", T0);
    const r = await checkQuota(kv, cfg, "dev-aaaa1111", "free", "make", T0 + 86400_000 * 30);
    expect(r).toMatchObject({ ok: false, code: "paywall" });
    // changes are counted separately
    expect(await checkQuota(kv, cfg, "dev-aaaa1111", "free", "change", T0)).toEqual({ ok: true });
  });

  it("free: five lifetime changes", async () => {
    const kv = new MemoryKV();
    for (let i = 0; i < 5; i++) {
      expect((await checkQuota(kv, cfg, "dev-bbbb2222", "free", "change", T0)).ok).toBe(true);
      await chargeQuota(kv, "dev-bbbb2222", "free", "change", T0);
    }
    expect(await checkQuota(kv, cfg, "dev-bbbb2222", "free", "change", T0)).toMatchObject({ ok: false, code: "paywall" });
    expect(await account(kv, cfg, "dev-bbbb2222", "free", T0)).toEqual({ tier: "free", makesLeft: 1, changesLeft: 0 });
  });

  it("pro: daily fair-use shared by makes and changes, resets at UTC midnight", async () => {
    const kv = new MemoryKV();
    await chargeQuota(kv, "dev-cccc3333", "pro", "make", T0);
    await chargeQuota(kv, "dev-cccc3333", "pro", "change", T0);
    expect(await account(kv, cfg, "dev-cccc3333", "pro", T0)).toMatchObject({ tier: "pro", makesLeft: null, changesLeft: null, dailyLeft: 1 });
    await chargeQuota(kv, "dev-cccc3333", "pro", "make", T0);
    const r = await checkQuota(kv, cfg, "dev-cccc3333", "pro", "make", T0);
    expect(r).toMatchObject({ ok: false, code: "quota", resetsAt: "2026-12-12T00:00:00.000Z" });
    expect(await checkQuota(kv, cfg, "dev-cccc3333", "pro", "make", T0 + 10 * 3600_000)).toEqual({ ok: true });
    expect(nextResetIso(T0)).toBe("2026-12-12T00:00:00.000Z");
  });

  it("devices are independent", async () => {
    const kv = new MemoryKV();
    await chargeQuota(kv, "dev-dddd4444", "free", "make", T0);
    expect((await checkQuota(kv, cfg, "dev-eeee5555", "free", "make", T0)).ok).toBe(true);
  });

  it("rate limit: fixed one-minute window per IP", async () => {
    const kv = new MemoryKV();
    for (let i = 0; i < 3; i++) expect(await rateLimit(kv, "1.2.3.4", 3, T0)).toBe(true);
    expect(await rateLimit(kv, "1.2.3.4", 3, T0 + 1000)).toBe(false);
    expect(await rateLimit(kv, "5.6.7.8", 3, T0)).toBe(true);
    expect(await rateLimit(kv, "1.2.3.4", 3, T0 + 60_000)).toBe(true);
  });
});
