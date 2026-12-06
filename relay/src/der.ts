// App Attest の証明書の鎖を確かめるための、小さな DER（X.509）の読み手（要件 T-15）。
// 読むのは、署名の対象（tbsCertificate）・署名のやり方・署名・発行者と主体・有効期間・公開鍵・拡張だけ。

export class DERError extends Error {}

export interface TLV {
  tag: number;
  /** タグと長さを含む全体。 */
  raw: Uint8Array;
  /** 中身。 */
  value: Uint8Array;
}

export function readTLV(bytes: Uint8Array, offset = 0): { tlv: TLV; next: number } {
  if (offset + 2 > bytes.length) throw new DERError("途中で切れています");
  const tag = bytes[offset]!;
  if ((tag & 0x1f) === 0x1f) throw new DERError("長いタグは受け付けません");
  let length = bytes[offset + 1]!;
  let header = 2;
  if (length & 0x80) {
    const count = length & 0x7f;
    if (count === 0 || count > 4) throw new DERError("長さの形が違います");
    if (offset + 2 + count > bytes.length) throw new DERError("途中で切れています");
    length = 0;
    for (let i = 0; i < count; i++) length = length * 256 + bytes[offset + 2 + i]!;
    header += count;
  }
  const end = offset + header + length;
  if (end > bytes.length) throw new DERError("途中で切れています");
  return {
    tlv: { tag, raw: bytes.subarray(offset, end), value: bytes.subarray(offset + header, end) },
    next: end,
  };
}

/** 構造（SEQUENCE など）の子を並べる。 */
export function children(tlv: TLV): TLV[] {
  const items: TLV[] = [];
  let offset = 0;
  while (offset < tlv.value.length) {
    const { tlv: child, next } = readTLV(tlv.value, offset);
    items.push(child);
    offset = next;
  }
  return items;
}

export function oid(tlv: TLV): string {
  if (tlv.tag !== 0x06 || tlv.value.length === 0) throw new DERError("OID ではありません");
  const bytes = tlv.value;
  const parts: number[] = [Math.floor(bytes[0]! / 40), bytes[0]! % 40];
  let value = 0;
  for (let i = 1; i < bytes.length; i++) {
    value = value * 128 + (bytes[i]! & 0x7f);
    if (!(bytes[i]! & 0x80)) {
      parts.push(value);
      value = 0;
    }
  }
  return parts.join(".");
}

export const OID = {
  ecdsaSHA256: "1.2.840.10045.4.3.2",
  ecdsaSHA384: "1.2.840.10045.4.3.3",
  p256: "1.2.840.10045.3.1.7",
  p384: "1.3.132.0.34",
  basicConstraints: "2.5.29.19",
  appAttestNonce: "1.2.840.113635.100.8.2",
} as const;

export interface Certificate {
  tbs: Uint8Array;
  signatureAlgorithm: string;
  /** DER の ECDSA 署名（SEQUENCE { r, s }）。 */
  signature: Uint8Array;
  issuer: Uint8Array;
  subject: Uint8Array;
  notBefore: Date;
  notAfter: Date;
  /** SubjectPublicKeyInfo の全体（WebCrypto の spki で読める）。 */
  spki: Uint8Array;
  curve: string;
  /** 公開鍵の生のバイト（04 || x || y）。 */
  publicKey: Uint8Array;
  extensions: Map<string, Uint8Array>;
}

export function parseCertificate(der: Uint8Array): Certificate {
  const { tlv: root, next } = readTLV(der);
  if (next !== der.length || root.tag !== 0x30) throw new DERError("証明書の形が違います");
  const [tbs, algorithm, signature] = children(root);
  if (!tbs || !algorithm || !signature || tbs.tag !== 0x30 || signature.tag !== 0x03) {
    throw new DERError("証明書の形が違います");
  }
  const fields = children(tbs);
  let index = fields[0]?.tag === 0xa0 ? 1 : 0; // version
  index += 1; // serialNumber
  index += 1; // signature
  const issuer = fields[index++];
  const validity = fields[index++];
  const subject = fields[index++];
  const spki = fields[index++];
  if (!issuer || !validity || !subject || !spki) throw new DERError("証明書の形が違います");
  const [notBefore, notAfter] = children(validity);
  if (!notBefore || !notAfter) throw new DERError("有効期間がありません");
  const [spkiAlgorithm, spkiKey] = children(spki);
  if (!spkiAlgorithm || !spkiKey || spkiKey.tag !== 0x03) throw new DERError("公開鍵の形が違います");
  const curveTLV = children(spkiAlgorithm)[1];
  if (!curveTLV) throw new DERError("楕円曲線がありません");

  const extensions = new Map<string, Uint8Array>();
  for (const item of fields.slice(index)) {
    if (item.tag !== 0xa3) continue;
    const [list] = children(item);
    if (!list) continue;
    for (const extension of children(list)) {
      const parts = children(extension);
      const id = parts[0];
      const value = parts[parts.length - 1];
      if (id && value && value.tag === 0x04) extensions.set(oid(id), value.value);
    }
  }

  return {
    tbs: tbs.raw,
    signatureAlgorithm: oid(children(algorithm)[0] ?? algorithm),
    signature: bitString(signature),
    issuer: issuer.raw,
    subject: subject.raw,
    notBefore: time(notBefore),
    notAfter: time(notAfter),
    spki: spki.raw,
    curve: oid(curveTLV),
    publicKey: bitString(spkiKey),
    extensions,
  };
}

function bitString(tlv: TLV): Uint8Array {
  if (tlv.value[0] !== 0) throw new DERError("使っていないビットがあります");
  return tlv.value.subarray(1);
}

function time(tlv: TLV): Date {
  const text = new TextDecoder().decode(tlv.value);
  const match =
    tlv.tag === 0x17
      ? /^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$/.exec(text)
      : tlv.tag === 0x18
        ? /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$/.exec(text)
        : null;
  if (!match) throw new DERError("時刻の形が違います");
  let year = Number(match[1]);
  if (tlv.tag === 0x17) year += year < 50 ? 2000 : 1900;
  return new Date(Date.UTC(year, Number(match[2]) - 1, Number(match[3]), Number(match[4]), Number(match[5]), Number(match[6])));
}

/** DER の ECDSA 署名を、WebCrypto が読む r || s の形に直す。size は曲線の大きさ（P-256 は 32、P-384 は 48）。 */
export function ecdsaRaw(der: Uint8Array, size: number): Uint8Array {
  const { tlv, next } = readTLV(der);
  if (next !== der.length || tlv.tag !== 0x30) throw new DERError("署名の形が違います");
  const [r, s] = children(tlv);
  if (!r || !s || r.tag !== 0x02 || s.tag !== 0x02) throw new DERError("署名の形が違います");
  const out = new Uint8Array(size * 2);
  out.set(fixed(r.value, size), 0);
  out.set(fixed(s.value, size), size);
  return out;
}

function fixed(integer: Uint8Array, size: number): Uint8Array {
  let start = 0;
  while (start < integer.length - 1 && integer[start] === 0) start++;
  const trimmed = integer.subarray(start);
  if (trimmed.length > size) throw new DERError("署名の数が大きすぎます");
  const out = new Uint8Array(size);
  out.set(trimmed, size - trimmed.length);
  return out;
}

/** basicConstraints が CA か。 */
export function isCA(certificate: Certificate): boolean {
  const value = certificate.extensions.get(OID.basicConstraints);
  if (!value) return false;
  const { tlv } = readTLV(value);
  const first = children(tlv)[0];
  return first?.tag === 0x01 && first.value[0] !== 0;
}

/** App Attest の証明書にある nonce（SEQUENCE { [1] EXPLICIT OCTET STRING }）。 */
export function appAttestNonce(certificate: Certificate): Uint8Array | undefined {
  const value = certificate.extensions.get(OID.appAttestNonce);
  if (!value) return undefined;
  const { tlv } = readTLV(value);
  const tagged = children(tlv).find((item) => item.tag === 0xa1);
  if (!tagged) return undefined;
  const inner = children(tagged)[0];
  return inner?.tag === 0x04 ? inner.value : undefined;
}
