// Quota in KV `QUOTA`.
//   free: q:<device>:life        -> { makes, changes }   lifetime
//   pro:  q:<owner>:d:<YYYY-MM-DD>  -> { actions }       per UTC day, 2-day TTL
//         owner = sub-<originalTransactionId> (the subscription, see tier.ts), so a new
//         device id doesn't reset it; the dev-only debug tier falls back to the device.
// Checked when a job starts, charged once when it completes (see job/core.ts).
// KV is eventually consistent and read-modify-write is not atomic, so two jobs
// finishing in the same instant can under-count by one. Acceptable for fair use.

import type { Config, ErrorCode } from "./env";

export type Tier = "free" | "pro";
export type Action = "make" | "change";

export interface QuotaKV {
  get(key: string, type: "json"): Promise<unknown>;
  put(key: string, value: string, opts?: { expirationTtl?: number }): Promise<void>;
}

interface Life {
  makes: number;
  changes: number;
}
interface Day {
  actions: number;
}

export function dayKey(now: number): string {
  return new Date(now).toISOString().slice(0, 10);
}

export function nextResetIso(now: number): string {
  const d = new Date(now);
  return new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate() + 1)).toISOString();
}

async function readLife(kv: QuotaKV, device: string): Promise<Life> {
  const v = (await kv.get(`q:${device}:life`, "json")) as Partial<Life> | null;
  return { makes: Number(v?.makes) || 0, changes: Number(v?.changes) || 0 };
}

async function readDay(kv: QuotaKV, device: string, now: number): Promise<Day> {
  const v = (await kv.get(`q:${device}:d:${dayKey(now)}`, "json")) as Partial<Day> | null;
  return { actions: Number(v?.actions) || 0 };
}

export interface Account {
  tier: Tier;
  makesLeft: number | null;
  changesLeft: number | null;
  resetsAt?: string;
  /** Pro fair-use allowance left today (makes + changes share it). */
  dailyLeft?: number;
}

export async function account(kv: QuotaKV, cfg: Config, device: string, tier: Tier, now: number): Promise<Account> {
  if (tier === "pro") {
    const d = await readDay(kv, device, now);
    return {
      tier,
      makesLeft: null,
      changesLeft: null,
      resetsAt: nextResetIso(now),
      dailyLeft: Math.max(0, cfg.proDailyActions - d.actions),
    };
  }
  const l = await readLife(kv, device);
  return {
    tier,
    makesLeft: Math.max(0, cfg.freeMakes - l.makes),
    changesLeft: Math.max(0, cfg.freeChanges - l.changes),
  };
}

export type QuotaCheck = { ok: true } | { ok: false; code: ErrorCode; message: string; resetsAt?: string };

export async function checkQuota(kv: QuotaKV, cfg: Config, device: string, tier: Tier, action: Action, now: number): Promise<QuotaCheck> {
  if (tier === "pro") {
    const d = await readDay(kv, device, now);
    if (d.actions >= cfg.proDailyActions) {
      return {
        ok: false,
        code: "quota",
        message: "You've hit today's limit. It resets tomorrow.",
        resetsAt: nextResetIso(now),
      };
    }
    return { ok: true };
  }
  const l = await readLife(kv, device);
  if (action === "make" && l.makes >= cfg.freeMakes) {
    return { ok: false, code: "paywall", message: "You've used your free make. Go Pro to make as many as you want." };
  }
  if (action === "change" && l.changes >= cfg.freeChanges) {
    return { ok: false, code: "paywall", message: "You've used your free changes. Go Pro to keep changing things." };
  }
  return { ok: true };
}

export async function chargeQuota(kv: QuotaKV, device: string, tier: Tier, action: Action, now: number): Promise<void> {
  if (tier === "pro") {
    const d = await readDay(kv, device, now);
    await kv.put(`q:${device}:d:${dayKey(now)}`, JSON.stringify({ actions: d.actions + 1 }), {
      expirationTtl: 2 * 24 * 3600,
    });
    return;
  }
  const l = await readLife(kv, device);
  if (action === "make") l.makes++;
  else l.changes++;
  await kv.put(`q:${device}:life`, JSON.stringify(l));
}

// ---- per-IP rate limit (fixed one-minute window, KV) -----------------------

export async function rateLimit(kv: QuotaKV, ip: string, limitPerMin: number, now: number): Promise<boolean> {
  if (limitPerMin <= 0) return true;
  const win = Math.floor(now / 60000);
  const key = `rl:${ip}:${win}`;
  const v = (await kv.get(key, "json")) as { n?: number } | null;
  const n = Number(v?.n) || 0;
  if (n >= limitPerMin) return false;
  await kv.put(key, JSON.stringify({ n: n + 1 }), { expirationTtl: 120 });
  return true;
}
