// StoreKit 2 signedTransaction (JWS) verification.
// Trust is anchored on the embedded Apple Root CA - G3, never on the last x5c
// entry: x5c[0] (leaf) must be signed by x5c[1] (WWDR intermediate), and x5c[1]
// must be signed by the embedded root.

import { APPLE_ROOT_CA_G3_B64 } from "./appleRoot";
import { OID, bytesEqual, copy, importEcKey, parseCertificate, verifySignedBy, type Certificate } from "./x509";

export interface TransactionPayload {
  bundleId?: string;
  productId?: string;
  expiresDate?: number;
  revocationDate?: number;
  signedDate?: number;
  environment?: string;
  type?: string;
  originalTransactionId?: string;
  transactionId?: string;
  [k: string]: unknown;
}

export type EntitlementResult =
  | { ok: true; payload: TransactionPayload; verified: boolean }
  | { ok: false; reason: string; payload?: TransactionPayload };

export interface VerifyOptions {
  bundleId: string;
  productIds: string[];
  now: number;
  /** dev only: accept a JWS whose signature/chain is not checked */
  allowUnverified?: boolean;
  /** tests: override the trust anchor */
  rootDer?: Uint8Array;
}

export function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function b64urlToBytes(s: string): Uint8Array {
  const b64 = s.replace(/-/g, "+").replace(/_/g, "/");
  return b64ToBytes(b64 + "===".slice((b64.length + 3) % 4));
}

let appleRoot: Uint8Array | null = null;
export function appleRootDer(): Uint8Array {
  return (appleRoot ??= b64ToBytes(APPLE_ROOT_CA_G3_B64));
}

export function decodeJws(jws: string): { header: Record<string, unknown>; payload: TransactionPayload; signingInput: Uint8Array; signature: Uint8Array } {
  const parts = jws.trim().split(".");
  if (parts.length !== 3) throw new Error("not a compact JWS");
  const dec = new TextDecoder();
  const header = JSON.parse(dec.decode(b64urlToBytes(parts[0]!)));
  const payload = JSON.parse(dec.decode(b64urlToBytes(parts[1]!)));
  if (!header || typeof header !== "object" || !payload || typeof payload !== "object") throw new Error("bad JWS json");
  return {
    header,
    payload,
    signingInput: new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
    signature: b64urlToBytes(parts[2]!),
  };
}

function inValidity(c: Certificate, t: number): boolean {
  return t >= c.notBefore && t <= c.notAfter;
}

function checkPayload(p: TransactionPayload, opts: VerifyOptions, verified: boolean): EntitlementResult {
  if (p.bundleId !== opts.bundleId) return { ok: false, reason: "wrong bundle id", payload: p };
  if (!p.productId || !opts.productIds.includes(p.productId)) return { ok: false, reason: "not a Pro product", payload: p };
  if (p.revocationDate) return { ok: false, reason: "revoked", payload: p };
  if (typeof p.expiresDate !== "number" || p.expiresDate <= opts.now) return { ok: false, reason: "expired", payload: p };
  return { ok: true, payload: p, verified };
}

export async function verifyEntitlement(jws: string, opts: VerifyOptions): Promise<EntitlementResult> {
  let d: ReturnType<typeof decodeJws>;
  try {
    d = decodeJws(jws);
  } catch {
    return { ok: false, reason: "malformed JWS" };
  }

  // Dev path: Xcode StoreKit-config purchases are signed by a local cert, so the
  // chain can't verify. Still enforce bundle/product/expiry/revocation.
  if (opts.allowUnverified) {
    const real = await verifySignature(d, opts).catch(() => ({ ok: false as const, reason: "verify threw" }));
    return checkPayload(d.payload, opts, real.ok);
  }

  const sig = await verifySignature(d, opts).catch((e) => ({ ok: false as const, reason: `verify failed: ${(e as Error).message}` }));
  if (!sig.ok) return { ok: false, reason: sig.reason, payload: d.payload };
  return checkPayload(d.payload, opts, true);
}

async function verifySignature(
  d: ReturnType<typeof decodeJws>,
  opts: VerifyOptions,
): Promise<{ ok: true } | { ok: false; reason: string }> {
  if (d.header.alg !== "ES256") return { ok: false, reason: "alg must be ES256" };
  const x5c = d.header.x5c;
  if (!Array.isArray(x5c) || x5c.length < 2 || !x5c.every((s) => typeof s === "string")) {
    return { ok: false, reason: "missing x5c chain" };
  }
  const root = parseCertificate(opts.rootDer ?? appleRootDer());
  const leaf = parseCertificate(b64ToBytes(x5c[0] as string));
  const inter = parseCertificate(b64ToBytes(x5c[1] as string));
  if (x5c[2] !== undefined && !bytesEqual(b64ToBytes(x5c[2] as string), root.der)) {
    return { ok: false, reason: "chain root is not the trusted root" };
  }
  // Validity is checked at the transaction's signedDate (as Apple's library does
  // for offline verification), falling back to now.
  const at = typeof d.payload.signedDate === "number" ? d.payload.signedDate : opts.now;
  if (!inValidity(leaf, at) || !inValidity(inter, at) || !inValidity(root, at)) {
    return { ok: false, reason: "certificate not valid at signing time" };
  }
  if (!leaf.extensionOids.includes(OID.appleLeaf)) return { ok: false, reason: "leaf is not a StoreKit signing cert" };
  if (!inter.extensionOids.includes(OID.appleIntermediate)) return { ok: false, reason: "intermediate is not Apple WWDR" };
  if (!bytesEqual(leaf.issuer, inter.subject) || !bytesEqual(inter.issuer, root.subject)) {
    return { ok: false, reason: "chain names do not link" };
  }
  if (!(await verifySignedBy(inter, root))) return { ok: false, reason: "intermediate not signed by root" };
  if (!(await verifySignedBy(leaf, inter))) return { ok: false, reason: "leaf not signed by intermediate" };

  const { key, curve } = await importEcKey(leaf);
  if (curve !== "P-256" || d.signature.length !== 64) return { ok: false, reason: "bad ES256 signature" };
  const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, copy(d.signature), copy(d.signingInput));
  return ok ? { ok: true } : { ok: false, reason: "bad signature" };
}
