// テストで App Attest をまねる。テストの中で作った CA（根・中間）で証明書を発行し、
// 本物と同じ形の証明（attestation）とアサーションを組み立てる。

import { buffer, concat, sha256, toBase64, utf8 } from "../../src/bytes";
import { Encodable, encodeCBOR } from "./cbor-encode";

// MARK: DER の書き手

function length(n: number): Uint8Array {
  if (n < 0x80) return new Uint8Array([n]);
  const bytes: number[] = [];
  while (n > 0) {
    bytes.unshift(n & 0xff);
    n = Math.floor(n / 256);
  }
  return new Uint8Array([0x80 | bytes.length, ...bytes]);
}

export function tlv(tag: number, ...contents: Uint8Array[]): Uint8Array {
  const body = concat(...contents);
  return concat(new Uint8Array([tag]), length(body.length), body);
}

const seq = (...items: Uint8Array[]) => tlv(0x30, ...items);
const set = (...items: Uint8Array[]) => tlv(0x31, ...items);
const octets = (bytes: Uint8Array) => tlv(0x04, bytes);
const explicit = (n: number, ...items: Uint8Array[]) => tlv(0xa0 + n, ...items);

function oid(text: string): Uint8Array {
  const parts = text.split(".").map(Number);
  const bytes: number[] = [parts[0]! * 40 + parts[1]!];
  for (const part of parts.slice(2)) {
    const chunk: number[] = [part & 0x7f];
    let rest = Math.floor(part / 128);
    while (rest > 0) {
      chunk.unshift((rest & 0x7f) | 0x80);
      rest = Math.floor(rest / 128);
    }
    bytes.push(...chunk);
  }
  return tlv(0x06, new Uint8Array(bytes));
}

function integer(bytes: Uint8Array): Uint8Array {
  let start = 0;
  while (start < bytes.length - 1 && bytes[start] === 0) start++;
  const trimmed = bytes.subarray(start);
  return tlv(0x02, trimmed[0]! & 0x80 ? concat(new Uint8Array([0]), trimmed) : trimmed);
}

function name(commonName: string): Uint8Array {
  return seq(set(seq(oid("2.5.4.3"), tlv(0x0c, utf8(commonName)))));
}

function utcTime(date: Date): Uint8Array {
  const pad = (n: number) => String(n).padStart(2, "0");
  const text =
    pad(date.getUTCFullYear() % 100) +
    pad(date.getUTCMonth() + 1) +
    pad(date.getUTCDate()) +
    pad(date.getUTCHours()) +
    pad(date.getUTCMinutes()) +
    pad(date.getUTCSeconds()) +
    "Z";
  return tlv(0x17, utf8(text));
}

export function derSignature(raw: Uint8Array): Uint8Array {
  const half = raw.length / 2;
  return seq(integer(raw.subarray(0, half)), integer(raw.subarray(half)));
}

// MARK: 鍵と証明書

export type Curve = "P-256" | "P-384";

export async function keyPair(curve: Curve): Promise<CryptoKeyPair> {
  return (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: curve }, true, ["sign", "verify"])) as CryptoKeyPair;
}

export async function rawPublicKey(key: CryptoKey): Promise<Uint8Array> {
  return new Uint8Array((await crypto.subtle.exportKey("raw", key)) as ArrayBuffer);
}

export interface CertOptions {
  subject: string;
  issuer: string;
  publicKey: CryptoKey;
  signingKey: CryptoKey;
  hash: "SHA-256" | "SHA-384";
  ca?: boolean;
  notBefore?: Date;
  notAfter?: Date;
  /** OID → 拡張の値（DER）。 */
  extensions?: [string, Uint8Array][];
}

export async function certificate(options: CertOptions): Promise<Uint8Array> {
  const algorithm = seq(oid(options.hash === "SHA-256" ? "1.2.840.10045.4.3.2" : "1.2.840.10045.4.3.3"));
  const extensions: Uint8Array[] = [];
  if (options.ca) extensions.push(seq(oid("2.5.29.19"), tlv(0x01, new Uint8Array([0xff])), octets(seq(tlv(0x01, new Uint8Array([0xff]))))));
  for (const [id, value] of options.extensions ?? []) extensions.push(seq(oid(id), octets(value)));
  const spki = new Uint8Array((await crypto.subtle.exportKey("spki", options.publicKey)) as ArrayBuffer);
  const tbs = seq(
    explicit(0, integer(new Uint8Array([2]))),
    integer(crypto.getRandomValues(new Uint8Array(8))),
    algorithm,
    name(options.issuer),
    seq(utcTime(options.notBefore ?? new Date(Date.UTC(2024, 0, 1))), utcTime(options.notAfter ?? new Date(Date.UTC(2040, 0, 1)))),
    name(options.subject),
    spki,
    ...(extensions.length ? [explicit(3, seq(...extensions))] : []),
  );
  const raw = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: options.hash }, options.signingKey, buffer(tbs)));
  return seq(tbs, algorithm, tlv(0x03, new Uint8Array([0]), derSignature(raw)));
}

// MARK: App Attest のまね

export const APP_ID = "TEAMID1234.com.example.Inkling";

export interface FakeCA {
  root: Uint8Array;
  intermediate: Uint8Array;
  intermediateKey: CryptoKey;
}

export async function fakeCA(): Promise<FakeCA> {
  const rootKeys = await keyPair("P-384");
  const intermediateKeys = await keyPair("P-384");
  const root = await certificate({
    subject: "Test Root",
    issuer: "Test Root",
    publicKey: rootKeys.publicKey,
    signingKey: rootKeys.privateKey,
    hash: "SHA-384",
    ca: true,
  });
  const intermediate = await certificate({
    subject: "Test Intermediate",
    issuer: "Test Root",
    publicKey: intermediateKeys.publicKey,
    signingKey: rootKeys.privateKey,
    hash: "SHA-384",
    ca: true,
  });
  return { root, intermediate, intermediateKey: intermediateKeys.privateKey };
}

export interface FakeDevice {
  keys: CryptoKeyPair;
  publicKey: Uint8Array;
  keyId: string;
  counter: number;
}

export async function fakeDevice(): Promise<FakeDevice> {
  const keys = await keyPair("P-256");
  const publicKey = await rawPublicKey(keys.publicKey);
  return { keys, publicKey, keyId: toBase64(await sha256(publicKey)), counter: 0 };
}

export interface AttestationOptions {
  appId?: string;
  aaguid?: Uint8Array;
  counter?: number;
  /** 証明書に入れる nonce を作るときの challenge（既定は本物の challenge）。 */
  nonceChallenge?: Uint8Array;
  credentialId?: Uint8Array;
  notAfter?: Date;
}

export const DEVELOP_AAGUID = utf8("appattestdevelop");
export const PRODUCTION_AAGUID = concat(utf8("appattest"), new Uint8Array(7));

export async function attestation(ca: FakeCA, device: FakeDevice, challenge: Uint8Array, options: AttestationOptions = {}): Promise<Uint8Array> {
  const credentialId = options.credentialId ?? (await sha256(device.publicKey));
  const counter = new Uint8Array(4);
  new DataView(counter.buffer).setUint32(0, options.counter ?? 0);
  const authData = concat(
    await sha256(utf8(options.appId ?? APP_ID)),
    new Uint8Array([0x40]),
    counter,
    options.aaguid ?? DEVELOP_AAGUID,
    new Uint8Array([credentialId.length >> 8, credentialId.length & 0xff]),
    credentialId,
  );
  const nonce = await sha256(concat(authData, await sha256(options.nonceChallenge ?? challenge)));
  const credential = await certificate({
    subject: "Test Credential",
    issuer: "Test Intermediate",
    publicKey: device.keys.publicKey,
    signingKey: ca.intermediateKey,
    hash: "SHA-256",
    notAfter: options.notAfter,
    extensions: [["1.2.840.113635.100.8.2", seq(explicit(1, octets(nonce)))]],
  });
  return encodeCBOR(
    new Map<string, Encodable>([
      ["fmt", "apple-appattest"],
      ["attStmt", new Map<string, Encodable>([["x5c", [credential, ca.intermediate]], ["receipt", new Uint8Array([1, 2, 3])]])],
      ["authData", authData],
    ]),
  );
}

/** 頼みのアサーション。カウンタは呼ぶたびに進める。 */
export async function assertion(device: FakeDevice, clientData: Uint8Array, options: { appId?: string; counter?: number } = {}): Promise<Uint8Array> {
  device.counter = options.counter ?? device.counter + 1;
  const counter = new Uint8Array(4);
  new DataView(counter.buffer).setUint32(0, device.counter);
  const authData = concat(await sha256(utf8(options.appId ?? APP_ID)), new Uint8Array([0x40]), counter);
  const nonce = await sha256(concat(authData, await sha256(clientData)));
  const raw = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, device.keys.privateKey, buffer(nonce)));
  return encodeCBOR(new Map<string, Encodable>([["signature", derSignature(raw)], ["authenticatorData", authData]]));
}
