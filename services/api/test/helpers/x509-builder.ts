// Test-only: build a real X.509 chain (DER) with node crypto, shaped like Apple's
// StoreKit chain: P-384 root (self-signed, ecdsa-with-SHA384) -> P-384 WWDR-like
// intermediate -> P-256 leaf, then sign a JWS with the leaf (ES256).

import { generateKeyPairSync, sign, type KeyObject } from "node:crypto";

function lenBytes(n: number): number[] {
  if (n < 0x80) return [n];
  const out: number[] = [];
  while (n > 0) {
    out.unshift(n & 0xff);
    n = Math.floor(n / 256);
  }
  return [0x80 | out.length, ...out];
}
export function tlv(tag: number, content: Uint8Array): Uint8Array {
  return new Uint8Array([tag, ...lenBytes(content.length), ...content]);
}
const cat = (...parts: Uint8Array[]) => {
  const out = new Uint8Array(parts.reduce((a, p) => a + p.length, 0));
  let o = 0;
  for (const p of parts) {
    out.set(p, o);
    o += p.length;
  }
  return out;
};
export const seq = (...p: Uint8Array[]) => tlv(0x30, cat(...p));
const set = (...p: Uint8Array[]) => tlv(0x31, cat(...p));
export function oid(s: string): Uint8Array {
  const n = s.split(".").map(Number);
  const bytes: number[] = [40 * n[0]! + n[1]!];
  for (const v of n.slice(2)) {
    const b: number[] = [v & 0x7f];
    let x = Math.floor(v / 128);
    while (x > 0) {
      b.unshift((x & 0x7f) | 0x80);
      x = Math.floor(x / 128);
    }
    bytes.push(...b);
  }
  return tlv(0x06, new Uint8Array(bytes));
}
const int = (n: number) => tlv(0x02, new Uint8Array([n]));
const utf8 = (s: string) => tlv(0x0c, new TextEncoder().encode(s));
function utcTime(ms: number): Uint8Array {
  const d = new Date(ms);
  const p = (x: number) => String(x).padStart(2, "0");
  const s = `${p(d.getUTCFullYear() % 100)}${p(d.getUTCMonth() + 1)}${p(d.getUTCDate())}${p(d.getUTCHours())}${p(d.getUTCMinutes())}${p(d.getUTCSeconds())}Z`;
  return tlv(0x17, new TextEncoder().encode(s));
}
const explicit = (n: number, c: Uint8Array) => tlv(0xa0 + n, c);
const bitString = (b: Uint8Array) => tlv(0x03, cat(new Uint8Array([0]), b));
const octet = (b: Uint8Array) => tlv(0x04, b);
const name = (cn: string) => seq(set(seq(oid("2.5.4.3"), utf8(cn))));

const SHA256 = "1.2.840.10045.4.3.2";
const SHA384 = "1.2.840.10045.4.3.3";

export interface Party {
  cn: string;
  pub: KeyObject;
  priv: KeyObject;
  der: Uint8Array;
}

export function keys(curve: "P-256" | "P-384") {
  return generateKeyPairSync("ec", { namedCurve: curve === "P-256" ? "prime256v1" : "secp384r1" });
}

export function makeCert(opts: {
  subject: string;
  issuer: string;
  subjectPub: KeyObject;
  issuerPriv: KeyObject;
  issuerCurve: "P-256" | "P-384";
  notBefore: number;
  notAfter: number;
  extOids?: string[];
  serial?: number;
}): Uint8Array {
  const alg = opts.issuerCurve === "P-384" ? SHA384 : SHA256;
  const spki = new Uint8Array(opts.subjectPub.export({ type: "spki", format: "der" }));
  const exts = (opts.extOids ?? []).map((o) => seq(oid(o), octet(tlv(0x05, new Uint8Array()))));
  const tbs = seq(
    explicit(0, int(2)),
    int(opts.serial ?? 1),
    seq(oid(alg)),
    name(opts.issuer),
    seq(utcTime(opts.notBefore), utcTime(opts.notAfter)),
    name(opts.subject),
    spki,
    ...(exts.length ? [explicit(3, seq(...exts))] : []),
  );
  const sig = new Uint8Array(sign(opts.issuerCurve === "P-384" ? "sha384" : "sha256", tbs, opts.issuerPriv));
  return seq(tbs, seq(oid(alg)), bitString(sig));
}

const b64 = (u: Uint8Array) => Buffer.from(u).toString("base64");
const b64url = (u: Uint8Array | string) => Buffer.from(u).toString("base64url");

export const APPLE_LEAF_OID = "1.2.840.113635.100.6.11.1";
export const APPLE_INTERMEDIATE_OID = "1.2.840.113635.100.6.2.1";

export interface TestChain {
  root: Party;
  inter: Party;
  leaf: Party;
}

export function makeChain(opts: { notBefore?: number; notAfter?: number; leafOids?: string[]; interOids?: string[] } = {}): TestChain {
  const nb = opts.notBefore ?? Date.UTC(2020, 0, 1);
  const na = opts.notAfter ?? Date.UTC(2035, 0, 1);
  const rk = keys("P-384");
  const ik = keys("P-384");
  const lk = keys("P-256");
  const root = { cn: "Test Root CA - G3", pub: rk.publicKey, priv: rk.privateKey, der: new Uint8Array() as Uint8Array };
  root.der = makeCert({ subject: root.cn, issuer: root.cn, subjectPub: rk.publicKey, issuerPriv: rk.privateKey, issuerCurve: "P-384", notBefore: nb, notAfter: na });
  const inter = { cn: "Test WWDR G6", pub: ik.publicKey, priv: ik.privateKey, der: new Uint8Array() as Uint8Array };
  inter.der = makeCert({
    subject: inter.cn, issuer: root.cn, subjectPub: ik.publicKey, issuerPriv: rk.privateKey, issuerCurve: "P-384",
    notBefore: nb, notAfter: na, extOids: opts.interOids ?? [APPLE_INTERMEDIATE_OID], serial: 2,
  });
  const leaf = { cn: "Test StoreKit Signing", pub: lk.publicKey, priv: lk.privateKey, der: new Uint8Array() as Uint8Array };
  leaf.der = makeCert({
    subject: leaf.cn, issuer: inter.cn, subjectPub: lk.publicKey, issuerPriv: ik.privateKey, issuerCurve: "P-384",
    notBefore: nb, notAfter: na, extOids: opts.leafOids ?? [APPLE_LEAF_OID], serial: 3,
  });
  return { root, inter, leaf };
}

export function signJws(payload: object, signer: KeyObject, x5c: Uint8Array[]): string {
  const header = b64url(JSON.stringify({ alg: "ES256", x5c: x5c.map(b64) }));
  const body = b64url(JSON.stringify(payload));
  const sig = sign("sha256", Buffer.from(`${header}.${body}`), { key: signer, dsaEncoding: "ieee-p1363" });
  return `${header}.${body}.${b64url(new Uint8Array(sig))}`;
}

/** Payload shaped like a real StoreKit 2 JWSTransactionDecodedPayload. */
export function transaction(over: Record<string, unknown> = {}) {
  const now = Date.UTC(2026, 11, 11, 12);
  return {
    transactionId: "2000000812345678",
    originalTransactionId: "2000000812345678",
    webOrderLineItemId: "2000000067891234",
    bundleId: "com.aristu.curio",
    productId: "curio.pro.yearly",
    subscriptionGroupIdentifier: "21543210",
    purchaseDate: now - 3600_000,
    originalPurchaseDate: now - 3600_000,
    expiresDate: now + 7 * 86400_000,
    quantity: 1,
    type: "Auto-Renewable Subscription",
    inAppOwnershipType: "PURCHASED",
    signedDate: now - 3500_000,
    environment: "Sandbox",
    transactionReason: "PURCHASE",
    storefront: "USA",
    storefrontId: "143441",
    price: 39990,
    currency: "USD",
    offerDiscountType: "FREE_TRIAL",
    appTransactionId: "704289572311947300",
    ...over,
  };
}
