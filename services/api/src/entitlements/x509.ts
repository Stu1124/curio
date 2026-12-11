// Minimal DER / X.509 reader — just enough to verify an Apple StoreKit x5c chain
// with WebCrypto (no Node APIs, runs in Workers).

export interface Tlv {
  tag: number;
  /** offset of the tag byte */
  start: number;
  /** offset of the first content byte */
  contentStart: number;
  /** offset after the last content byte */
  end: number;
}

export function readTlv(buf: Uint8Array, pos: number): Tlv {
  if (pos + 2 > buf.length) throw new Error("DER: truncated");
  const tag = buf[pos]!;
  if ((tag & 0x1f) === 0x1f) throw new Error("DER: multi-byte tags unsupported");
  let len = buf[pos + 1]!;
  let p = pos + 2;
  if (len & 0x80) {
    const n = len & 0x7f;
    if (n === 0 || n > 4) throw new Error("DER: bad length");
    len = 0;
    for (let i = 0; i < n; i++) len = len * 256 + buf[p++]!;
  }
  const end = p + len;
  if (end > buf.length) throw new Error("DER: length past end");
  return { tag, start: pos, contentStart: p, end };
}

export function children(buf: Uint8Array, t: Tlv): Tlv[] {
  const out: Tlv[] = [];
  let p = t.contentStart;
  while (p < t.end) {
    const c = readTlv(buf, p);
    out.push(c);
    p = c.end;
  }
  return out;
}

export function oidToString(bytes: Uint8Array): string {
  const parts: number[] = [];
  let v = 0;
  for (let i = 0; i < bytes.length; i++) {
    v = v * 128 + (bytes[i]! & 0x7f);
    if (!(bytes[i]! & 0x80)) {
      if (!parts.length) {
        const first = v < 80 ? Math.floor(v / 40) : 2;
        parts.push(first, v - first * 40);
      } else parts.push(v);
      v = 0;
    }
  }
  return parts.join(".");
}

function readOid(buf: Uint8Array, t: Tlv): string {
  if (t.tag !== 0x06) throw new Error("DER: expected OID");
  return oidToString(buf.subarray(t.contentStart, t.end));
}

function readTime(buf: Uint8Array, t: Tlv): number {
  const s = new TextDecoder().decode(buf.subarray(t.contentStart, t.end));
  let y: number, rest: string;
  if (t.tag === 0x17) {
    // UTCTime YYMMDDHHMMSSZ
    const yy = Number(s.slice(0, 2));
    y = yy >= 50 ? 1900 + yy : 2000 + yy;
    rest = s.slice(2);
  } else if (t.tag === 0x18) {
    y = Number(s.slice(0, 4));
    rest = s.slice(4);
  } else throw new Error("DER: expected time");
  const mo = Number(rest.slice(0, 2));
  const d = Number(rest.slice(2, 4));
  const h = Number(rest.slice(4, 6));
  const mi = Number(rest.slice(6, 8));
  const se = Number(rest.slice(8, 10));
  return Date.UTC(y, mo - 1, d, h, mi, se);
}

export const OID = {
  ecPublicKey: "1.2.840.10045.2.1",
  p256: "1.2.840.10045.3.1.7",
  p384: "1.3.132.0.34",
  ecdsaSha256: "1.2.840.10045.4.3.2",
  ecdsaSha384: "1.2.840.10045.4.3.3",
  /** Apple: Mac App Store receipt signing (on StoreKit leaf certs) */
  appleLeaf: "1.2.840.113635.100.6.11.1",
  /** Apple: WWDR intermediate */
  appleIntermediate: "1.2.840.113635.100.6.2.1",
};

export interface Certificate {
  der: Uint8Array;
  tbs: Uint8Array;
  sigAlg: string;
  /** DER-encoded ECDSA-Sig-Value */
  signature: Uint8Array;
  spki: Uint8Array;
  keyAlg: string;
  curve: string | null;
  notBefore: number;
  notAfter: number;
  issuer: Uint8Array;
  subject: Uint8Array;
  extensionOids: string[];
}

export function parseCertificate(der: Uint8Array): Certificate {
  const cert = readTlv(der, 0);
  if (cert.tag !== 0x30 || cert.end !== der.length) throw new Error("X.509: not a certificate");
  const [tbsT, algT, sigT] = children(der, cert);
  if (!tbsT || !algT || !sigT) throw new Error("X.509: malformed");
  const sigAlg = readOid(der, children(der, algT)[0]!);
  if (sigT.tag !== 0x03 || der[sigT.contentStart] !== 0) throw new Error("X.509: bad signature bitstring");
  const signature = der.subarray(sigT.contentStart + 1, sigT.end);

  const tbsKids = children(der, tbsT);
  let i = 0;
  if (tbsKids[0]?.tag === 0xa0) i++; // version
  i++; // serialNumber
  i++; // signature alg
  const issuerT = tbsKids[i++]!;
  const validityT = tbsKids[i++]!;
  const subjectT = tbsKids[i++]!;
  const spkiT = tbsKids[i++]!;
  const [nbT, naT] = children(der, validityT);
  const spkiKids = children(der, spkiT);
  const keyAlgKids = children(der, spkiKids[0]!);
  const keyAlg = readOid(der, keyAlgKids[0]!);
  const curve = keyAlgKids[1]?.tag === 0x06 ? readOid(der, keyAlgKids[1]) : null;

  const extensionOids: string[] = [];
  for (const k of tbsKids.slice(i)) {
    if (k.tag !== 0xa3) continue;
    const extsSeq = children(der, k)[0]!;
    for (const ext of children(der, extsSeq)) {
      const id = children(der, ext)[0];
      if (id) extensionOids.push(readOid(der, id));
    }
  }

  return {
    der,
    tbs: der.subarray(tbsT.start, tbsT.end),
    sigAlg,
    signature,
    spki: der.subarray(spkiT.start, spkiT.end),
    keyAlg,
    curve,
    notBefore: readTime(der, nbT!),
    notAfter: readTime(der, naT!),
    issuer: der.subarray(issuerT.start, issuerT.end),
    subject: der.subarray(subjectT.start, subjectT.end),
    extensionOids,
  };
}

/** DER ECDSA-Sig-Value (SEQUENCE { r INTEGER, s INTEGER }) -> raw r||s for WebCrypto. */
export function derSigToRaw(sig: Uint8Array, size: number): Uint8Array {
  const seq = readTlv(sig, 0);
  if (seq.tag !== 0x30) throw new Error("ECDSA: bad signature");
  const [r, s] = children(sig, seq);
  if (!r || !s || r.tag !== 0x02 || s.tag !== 0x02) throw new Error("ECDSA: bad signature");
  const out = new Uint8Array(size * 2);
  const put = (t: Tlv, off: number) => {
    let b = sig.subarray(t.contentStart, t.end);
    while (b.length > size && b[0] === 0) b = b.subarray(1);
    if (b.length > size) throw new Error("ECDSA: integer too large");
    out.set(b, off + size - b.length);
  };
  put(r, 0);
  put(s, size);
  return out;
}

const CURVES: Record<string, { name: "P-256" | "P-384"; size: number }> = {
  [OID.p256]: { name: "P-256", size: 32 },
  [OID.p384]: { name: "P-384", size: 48 },
};
const HASHES: Record<string, "SHA-256" | "SHA-384"> = {
  [OID.ecdsaSha256]: "SHA-256",
  [OID.ecdsaSha384]: "SHA-384",
};

export async function importEcKey(cert: Certificate): Promise<{ key: CryptoKey; size: number; curve: string }> {
  if (cert.keyAlg !== OID.ecPublicKey || !cert.curve || !CURVES[cert.curve]) throw new Error("X.509: unsupported key");
  const c = CURVES[cert.curve]!;
  const key = await crypto.subtle.importKey("spki", copy(cert.spki), { name: "ECDSA", namedCurve: c.name }, false, ["verify"]);
  return { key, size: c.size, curve: c.name };
}

/** Verify that `child` was signed by `issuer`'s key. */
export async function verifySignedBy(child: Certificate, issuer: Certificate): Promise<boolean> {
  const hash = HASHES[child.sigAlg];
  if (!hash) return false;
  const { key, size } = await importEcKey(issuer);
  let raw: Uint8Array;
  try {
    raw = derSigToRaw(child.signature, size);
  } catch {
    return false;
  }
  return crypto.subtle.verify({ name: "ECDSA", hash }, key, copy(raw), copy(child.tbs));
}

/** Fresh ArrayBuffer-backed copy (WebCrypto wants BufferSource, not a view of a shared buffer). */
export function copy(u: Uint8Array): Uint8Array<ArrayBuffer> {
  return new Uint8Array(u);
}

export function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}
