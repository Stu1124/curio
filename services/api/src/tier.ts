import type { Config } from "./env";
import { verifyEntitlement } from "./entitlements/jws";
import type { Tier } from "./quota";

export interface TierHeaders {
  entitlement?: string | null;
  debugTier?: string | null;
}

export interface Plan {
  tier: Tier;
  /**
   * Pro only: the subscription (`sub-<originalTransactionId>`) its fair-use allowance is counted
   * against. Keying Pro quota on the device id would let one subscription reset its daily cap by
   * sending a new `x-curio-device`, or share one JWS across any number of devices.
   * Absent for free and for the dev-only debug tier (those count against the device).
   */
  subscription?: string;
}

/**
 * Pro = a valid StoreKit 2 JWS for a Pro product. `x-curio-debug-tier` is
 * honoured only when ALLOW_DEBUG_TIER=true (local dev).
 */
export async function resolvePlan(h: TierHeaders, cfg: Config, now: number): Promise<Plan> {
  if (cfg.allowDebugTier && (h.debugTier === "pro" || h.debugTier === "free")) return { tier: h.debugTier };
  const jws = h.entitlement?.trim();
  if (!jws) return { tier: "free" };
  if (jws.length > 16384) return { tier: "free" };
  const r = await verifyEntitlement(jws, {
    bundleId: cfg.bundleId,
    productIds: cfg.proProductIds,
    now,
    allowUnverified: cfg.allowUnverifiedEntitlements,
  });
  if (!r.ok) {
    console.log(`[entitlement] rejected: ${r.reason}`);
    return { tier: "free" };
  }
  const original = String(r.payload.originalTransactionId ?? r.payload.transactionId ?? "").replace(/[^A-Za-z0-9-]/g, "").slice(0, 64);
  return original ? { tier: "pro", subscription: `sub-${original}` } : { tier: "pro" };
}

export async function resolveTier(h: TierHeaders, cfg: Config, now: number): Promise<Tier> {
  return (await resolvePlan(h, cfg, now)).tier;
}

/** The KV quota key owner for a request: the subscription for Pro, else the device. */
export function quotaOwner(plan: Plan, device: string): string {
  return plan.tier === "pro" && plan.subscription ? plan.subscription : device;
}
