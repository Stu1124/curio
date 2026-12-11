export interface Env {
  ANTHROPIC_API_KEY: string;
  /** dev/test only: point the SDK at a local mock (scripts/mock-anthropic.mjs) */
  ANTHROPIC_BASE_URL?: string;
  JOB: DurableObjectNamespace;
  QUOTA: KVNamespace;
  SHARES: KVNamespace;

  MAKE_MODEL?: string;
  CHANGE_MODEL?: string;
  /** fast model that names + art-directs a make in ~2s so the cover appears immediately; "off" disables */
  IDENTITY_MODEL?: string;
  MAKE_EFFORT?: string;
  CHANGE_EFFORT?: string;
  FREE_MAKES?: string;
  FREE_CHANGES?: string;
  PRO_DAILY_ACTIONS?: string;
  PRO_PRODUCT_IDS?: string;
  BUNDLE_ID?: string;
  RATE_LIMIT_PER_MIN?: string;
  PUBLIC_BASE_URL?: string;
  ALLOW_UNVERIFIED_ENTITLEMENTS?: string;
  ALLOW_DEBUG_TIER?: string;
}

export type Effort = "low" | "medium" | "high" | "xhigh" | "max";

export interface Config {
  makeModel: string;
  changeModel: string;
  /** null = disabled */
  identityModel: string | null;
  makeEffort: Effort;
  changeEffort: Effort;
  freeMakes: number;
  freeChanges: number;
  proDailyActions: number;
  proProductIds: string[];
  bundleId: string;
  rateLimitPerMin: number;
  allowUnverifiedEntitlements: boolean;
  allowDebugTier: boolean;
}

const EFFORTS: Effort[] = ["low", "medium", "high", "xhigh", "max"];

function int(v: string | undefined, d: number): number {
  const n = v === undefined || v === "" ? NaN : Number(v);
  return Number.isFinite(n) && n >= 0 ? Math.floor(n) : d;
}

function effort(v: string | undefined, d: Effort): Effort {
  return EFFORTS.includes(v as Effort) ? (v as Effort) : d;
}

export function config(env: Partial<Env>): Config {
  return {
    makeModel: env.MAKE_MODEL || "claude-opus-5-5",
    changeModel: env.CHANGE_MODEL || "claude-opus-5-5",
    identityModel: env.IDENTITY_MODEL === "off" ? null : env.IDENTITY_MODEL || "claude-haiku-5-5",
    makeEffort: effort(env.MAKE_EFFORT, "low"),
    changeEffort: effort(env.CHANGE_EFFORT, "low"),
    freeMakes: int(env.FREE_MAKES, 1),
    freeChanges: int(env.FREE_CHANGES, 5),
    proDailyActions: int(env.PRO_DAILY_ACTIONS, 40),
    proProductIds: (env.PRO_PRODUCT_IDS || "curio.pro.yearly,curio.pro.monthly")
      .split(",")
      .map((s) => s.trim())
      .filter(Boolean),
    bundleId: env.BUNDLE_ID || "com.aristu.curio",
    rateLimitPerMin: int(env.RATE_LIMIT_PER_MIN, 12),
    allowUnverifiedEntitlements: env.ALLOW_UNVERIFIED_ENTITLEMENTS === "true",
    allowDebugTier: env.ALLOW_DEBUG_TIER === "true",
  };
}

export const LIMITS = {
  promptChars: 2000,
  instructionChars: 1000,
  htmlBytes: 400 * 1024,
  historyItems: 30,
  historyItemChars: 1000,
};

export type ErrorCode = "paywall" | "quota" | "refused" | "bad_request" | "upstream" | "too_large" | "cancelled";
