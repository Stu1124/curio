import type { Config } from "./env";
import { verifyEntitlement } from "./entitlements/jws";
import type { Tier } from "./quota";

export interface TierHeaders {
  entitlement?: string | null;
  debugTier?: string | null;
}

/**
 * Pro = a valid StoreKit 2 JWS for a Pro product. `x-curio-debug-tier` is
 * honoured only when ALLOW_DEBUG_TIER=true (local dev).
 */
export async function resolveTier(h: TierHeaders, cfg: Config, now: number): Promise<Tier> {
  if (cfg.allowDebugTier && (h.debugTier === "pro" || h.debugTier === "free")) return h.debugTier;
  const jws = h.entitlement?.trim();
  if (!jws) return "free";
  if (jws.length > 16384) return "free";
  const r = await verifyEntitlement(jws, {
    bundleId: cfg.bundleId,
    productIds: cfg.proProductIds,
    now,
    allowUnverified: cfg.allowUnverifiedEntitlements,
  });
  if (!r.ok) console.log(`[entitlement] rejected: ${r.reason}`);
  return r.ok ? "pro" : "free";
}
