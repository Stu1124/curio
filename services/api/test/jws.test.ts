import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import { APPLE_ROOT_CA_G3_SHA256 } from "../src/entitlements/appleRoot";
import { appleRootDer, verifyEntitlement, decodeJws } from "../src/entitlements/jws";
import { OID, parseCertificate, verifySignedBy } from "../src/entitlements/x509";
import { resolveTier } from "../src/tier";
import { config } from "../src/env";
import { keys, makeChain, makeCert, signJws, transaction, APPLE_INTERMEDIATE_OID } from "./helpers/x509-builder";

const NOW = Date.UTC(2026, 11, 11, 12);
const chain = makeChain();
const base = { bundleId: "com.aristu.curio", productIds: ["curio.pro.yearly", "curio.pro.monthly"], now: NOW, rootDer: chain.root.der };
const goodJws = (over: Record<string, unknown> = {}) => signJws(transaction(over), chain.leaf.priv, [chain.leaf.der, chain.inter.der, chain.root.der]);

describe("embedded Apple Root CA - G3", () => {
  it("matches the published fingerprint, parses, and is self-signed with P-384/SHA-384", async () => {
    const der = appleRootDer();
    expect(createHash("sha256").update(der).digest("hex").toUpperCase()).toBe(APPLE_ROOT_CA_G3_SHA256);
    const root = parseCertificate(der);
    expect(root.curve).toBe(OID.p384);
    expect(root.sigAlg).toBe(OID.ecdsaSha384);
    expect(new Date(root.notAfter).toISOString()).toBe("2039-04-30T18:19:06.000Z");
    expect(await verifySignedBy(root, root)).toBe(true);
  });
});

describe("StoreKit JWS verification", () => {
  it("accepts a good chain and signature", async () => {
    const r = await verifyEntitlement(goodJws(), base);
    expect(r).toMatchObject({ ok: true, verified: true });
  });

  it("accepts a chain without the root entry (anchored on the embedded root)", async () => {
    const jws = signJws(transaction(), chain.leaf.priv, [chain.leaf.der, chain.inter.der]);
    expect(await verifyEntitlement(jws, base)).toMatchObject({ ok: true });
  });

  it("rejects an expired subscription", async () => {
    const r = await verifyEntitlement(goodJws({ expiresDate: NOW - 1000 }), base);
    expect(r).toMatchObject({ ok: false, reason: "expired" });
  });

  it("rejects a revoked transaction", async () => {
    const r = await verifyEntitlement(goodJws({ revocationDate: NOW - 1000, revocationReason: 0 }), base);
    expect(r).toMatchObject({ ok: false, reason: "revoked" });
  });

  it("rejects the wrong bundle id", async () => {
    const r = await verifyEntitlement(goodJws({ bundleId: "com.someone.else" }), base);
    expect(r).toMatchObject({ ok: false, reason: "wrong bundle id" });
  });

  it("rejects a non-Pro product", async () => {
    const r = await verifyEntitlement(goodJws({ productId: "curio.tip.small" }), base);
    expect(r).toMatchObject({ ok: false, reason: "not a Pro product" });
  });

  it("rejects a tampered payload (bad signature)", async () => {
    const [h, , s] = goodJws().split(".");
    const forged = Buffer.from(JSON.stringify(transaction({ expiresDate: NOW + 1e12 }))).toString("base64url");
    const r = await verifyEntitlement(`${h}.${forged}.${s}`, base);
    expect(r).toMatchObject({ ok: false, reason: "bad signature" });
  });

  it("rejects a JWS signed by a key that is not the leaf", async () => {
    const other = keys("P-256");
    const jws = signJws(transaction(), other.privateKey, [chain.leaf.der, chain.inter.der, chain.root.der]);
    expect(await verifyEntitlement(jws, base)).toMatchObject({ ok: false, reason: "bad signature" });
  });

  it("rejects a chain from a rogue root, whether or not the rogue root is included", async () => {
    const rogue = makeChain();
    const withRoot = signJws(transaction(), rogue.leaf.priv, [rogue.leaf.der, rogue.inter.der, rogue.root.der]);
    expect(await verifyEntitlement(withRoot, base)).toMatchObject({ ok: false, reason: "chain root is not the trusted root" });
    const withoutRoot = signJws(transaction(), rogue.leaf.priv, [rogue.leaf.der, rogue.inter.der]);
    const r = await verifyEntitlement(withoutRoot, base);
    expect(r.ok).toBe(false);
  });

  it("rejects a forged intermediate that copies the real names but is self-issued", async () => {
    const ik = keys("P-384");
    const fakeInter = makeCert({
      subject: chain.inter.cn, issuer: chain.root.cn, subjectPub: ik.publicKey, issuerPriv: ik.privateKey, issuerCurve: "P-384",
      notBefore: Date.UTC(2020, 0, 1), notAfter: Date.UTC(2035, 0, 1), extOids: [APPLE_INTERMEDIATE_OID],
    });
    const jws = signJws(transaction(), chain.leaf.priv, [chain.leaf.der, fakeInter, chain.root.der]);
    expect(await verifyEntitlement(jws, base)).toMatchObject({ ok: false });
  });

  it("rejects a leaf without the Apple StoreKit OID", async () => {
    const c = makeChain({ leafOids: [] });
    const jws = signJws(transaction(), c.leaf.priv, [c.leaf.der, c.inter.der, c.root.der]);
    expect(await verifyEntitlement(jws, { ...base, rootDer: c.root.der })).toMatchObject({ ok: false, reason: "leaf is not a StoreKit signing cert" });
  });

  it("rejects certificates that were not valid at signing time", async () => {
    const c = makeChain({ notBefore: Date.UTC(2020, 0, 1), notAfter: Date.UTC(2021, 0, 1) });
    const jws = signJws(transaction(), c.leaf.priv, [c.leaf.der, c.inter.der, c.root.der]);
    expect(await verifyEntitlement(jws, { ...base, rootDer: c.root.der })).toMatchObject({ ok: false, reason: "certificate not valid at signing time" });
  });

  it("rejects garbage", async () => {
    expect(await verifyEntitlement("not.a.jws", base)).toMatchObject({ ok: false, reason: "malformed JWS" });
    expect(await verifyEntitlement("abc", base)).toMatchObject({ ok: false, reason: "malformed JWS" });
  });

  it("against the real Apple root, a test-CA JWS is rejected", async () => {
    const r = await verifyEntitlement(goodJws(), { ...base, rootDer: undefined });
    expect(r.ok).toBe(false);
  });
});

describe("dev mode: ALLOW_UNVERIFIED_ENTITLEMENTS", () => {
  // Shaped like an Xcode StoreKit-config transaction: signed by a local cert Apple's root doesn't know.
  const xcode = makeChain();
  const xcodeJws = (over: Record<string, unknown> = {}) =>
    signJws(transaction({ environment: "Xcode", ...over }), xcode.leaf.priv, [xcode.leaf.der, xcode.inter.der, xcode.root.der]);

  it("decodes a real-shaped JWS", () => {
    const d = decodeJws(xcodeJws());
    expect(d.header.alg).toBe("ES256");
    expect((d.header.x5c as string[]).length).toBe(3);
    expect(d.payload).toMatchObject({ bundleId: "com.aristu.curio", productId: "curio.pro.yearly", environment: "Xcode", type: "Auto-Renewable Subscription" });
  });

  it("accepts decoded-but-unverified JWS, still enforcing bundle/product/expiry", async () => {
    const opts = { ...base, rootDer: undefined, allowUnverified: true };
    expect(await verifyEntitlement(xcodeJws(), opts)).toMatchObject({ ok: true, verified: false });
    expect(await verifyEntitlement(xcodeJws({ expiresDate: NOW - 1 }), opts)).toMatchObject({ ok: false, reason: "expired" });
    expect(await verifyEntitlement(xcodeJws({ bundleId: "x.y" }), opts)).toMatchObject({ ok: false, reason: "wrong bundle id" });
  });

  it("is off by default: the same JWS is rejected", async () => {
    expect((await verifyEntitlement(xcodeJws(), { ...base, rootDer: undefined })).ok).toBe(false);
  });
});

describe("resolveTier", () => {
  it("honours x-curio-debug-tier only when ALLOW_DEBUG_TIER=true", async () => {
    expect(await resolveTier({ debugTier: "pro" }, config({}), NOW)).toBe("free");
    expect(await resolveTier({ debugTier: "pro" }, config({ ALLOW_DEBUG_TIER: "true" }), NOW)).toBe("pro");
    expect(await resolveTier({ debugTier: "bogus" }, config({ ALLOW_DEBUG_TIER: "true" }), NOW)).toBe("free");
  });

  it("uses the entitlement header (unverified dev mode)", async () => {
    const c = makeChain();
    const jws = signJws(transaction({ expiresDate: Date.now() + 86400_000 }), c.leaf.priv, [c.leaf.der, c.inter.der, c.root.der]);
    expect(await resolveTier({ entitlement: jws }, config({ ALLOW_UNVERIFIED_ENTITLEMENTS: "true" }), Date.now())).toBe("pro");
    expect(await resolveTier({ entitlement: jws }, config({}), Date.now())).toBe("free");
  });
});
