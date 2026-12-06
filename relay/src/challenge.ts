// 鍵の登録の前に渡す一度きりの値（challenge。要件 T-15）。
// 箱（Durable Object）には書かない。中継の秘密で署名した値にして、POST /attest のときに持ってきてもらう。
// 鍵の ID ごとに箱へ書くと、だれでも好きな鍵の ID で叩くだけで、箱と保存領域をいくらでも作れ、
// 相手の登録の途中の値を上書きできてしまうため（レビューの 1・5）。

import { buffer, concat, equal, fromBase64, toBase64, utf8 } from "./bytes";

/** challenge の有効な時間。 */
export const CHALLENGE_MS = 5 * 60 * 1000;
const RANDOM = 16;
const TIME = 8;
const MAC = 32;

export class Challenges {
  private key?: Promise<CryptoKey>;

  /**
   * secret は中継だけが持つ値。index.ts は APNs の鍵（secret）から HKDF で別の鍵を導く（所有者が secret を増やさずに済むように）。
   */
  constructor(
    private readonly secret: Uint8Array,
    private readonly clock: () => number = Date.now,
  ) {}

  /** 鍵の ID に結びつけた challenge を作る（乱数・期限・署名）。 */
  async issue(keyId: string): Promise<string> {
    const random = crypto.getRandomValues(new Uint8Array(RANDOM));
    const expires = timeBytes(this.clock() + CHALLENGE_MS);
    return toBase64(concat(random, expires, await this.mac(keyId, random, expires)));
  }

  /** 自分が作った、その鍵の ID のための、期限内の challenge なら、その中身（証明の nonce の元）を返す。 */
  async verify(keyId: string, value: string): Promise<Uint8Array | null> {
    let bytes: Uint8Array;
    try {
      bytes = fromBase64(value);
    } catch {
      return null;
    }
    if (bytes.length !== RANDOM + TIME + MAC) return null;
    const random = bytes.subarray(0, RANDOM);
    const expires = bytes.subarray(RANDOM, RANDOM + TIME);
    if (!equal(bytes.subarray(RANDOM + TIME), await this.mac(keyId, random, expires))) return null;
    if (readTime(expires) < this.clock()) return null;
    return bytes;
  }

  private async mac(keyId: string, random: Uint8Array, expires: Uint8Array): Promise<Uint8Array> {
    this.key ??= crypto.subtle.importKey("raw", buffer(this.secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    const data = concat(utf8("inkling-challenge\n"), utf8(keyId), utf8("\n"), random, expires);
    return new Uint8Array(await crypto.subtle.sign("HMAC", await this.key, buffer(data)));
  }
}

/** 中継の秘密（APNs の鍵の .p8）から、challenge の署名に使う鍵を導く（HKDF。用途ごとに別の鍵にする）。 */
export async function challengeSecret(material: string): Promise<Uint8Array> {
  const base = await crypto.subtle.importKey("raw", buffer(utf8(material)), "HKDF", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(0), info: buffer(utf8("inkling-relay challenge v1")) },
    base,
    256,
  );
  return new Uint8Array(bits);
}

function timeBytes(ms: number): Uint8Array {
  const out = new Uint8Array(TIME);
  new DataView(out.buffer).setBigUint64(0, BigInt(Math.floor(ms)));
  return out;
}

function readTime(bytes: Uint8Array): number {
  return Number(new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getBigUint64(0));
}
