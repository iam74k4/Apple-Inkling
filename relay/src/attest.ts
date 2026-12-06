// App Attest で、本物のアプリからの頼みかを確かめる（要件 T-15）。
// 手順は Apple の「Validating apps that connect to your server」に沿う。
// 証明（attestation）は端末ごとに一度だけ確かめ、公開鍵を残す。そのあとの頼みは、毎回アサーションの署名とカウンタで確かめる。

import { decodeCBOR, field } from "./cbor";
import { appAttestNonce, Certificate, ecdsaRaw, isCA, OID, parseCertificate } from "./der";
import { buffer, concat, equal, fromBase64, sha256, utf8 } from "./bytes";

export type AttestEnvironment = "development" | "production";

export class AttestError extends Error {}

/** 署名は合っているが、カウンタが前より進んでいない（使い回しか、同じ端末の頼みの届く順が入れ替わった）。 */
export class StaleCounterError extends AttestError {}

const AAGUID: Record<AttestEnvironment, Uint8Array> = {
  development: utf8("appattestdevelop"),
  production: concat(utf8("appattest"), new Uint8Array(7)),
};

export interface AttestationInput {
  attestation: Uint8Array;
  /** 中継が渡した一度だけの値。 */
  challenge: Uint8Array;
  /** アプリの DCAppAttestService が返した鍵の ID（base64）。 */
  keyId: string;
  /** チーム ID とバンドル ID（例: NL9ZXK2SGR.com.iam74k4.Inkling）。 */
  appId: string;
  environment: AttestEnvironment;
  /** 信じる根の証明書（DER）。ふだんは Apple App Attestation Root CA だけ。 */
  roots: Uint8Array[];
  now: Date;
}

/** 証明を確かめ、その鍵の公開鍵（04 || x || y の 65 バイト）を返す。 */
export async function verifyAttestation(input: AttestationInput): Promise<Uint8Array> {
  const object = decodeCBOR(input.attestation);
  if (field(object, "fmt") !== "apple-appattest") throw new AttestError("形式が違います");
  const statement = field(object, "attStmt");
  const authData = field(object, "authData");
  const x5c = field(statement ?? null, "x5c");
  if (!(authData instanceof Uint8Array) || !Array.isArray(x5c) || x5c.length < 2) {
    throw new AttestError("証明の中身が足りません");
  }
  const [credentialDER, intermediateDER] = x5c;
  if (!(credentialDER instanceof Uint8Array) || !(intermediateDER instanceof Uint8Array)) {
    throw new AttestError("証明書の形が違います");
  }

  // 1. 証明書の鎖を、Apple の根までたどる。
  const credential = parseCertificate(credentialDER);
  const intermediate = parseCertificate(intermediateDER);
  if (!isCA(intermediate)) throw new AttestError("中間の証明書が CA ではありません");
  if (!(await signedBy(credential, intermediate, input.now))) throw new AttestError("証明書の鎖がつながりません");
  let anchored = false;
  for (const rootDER of input.roots) {
    const root = parseCertificate(rootDER);
    if (await signedBy(intermediate, root, input.now)) {
      anchored = true;
      break;
    }
  }
  if (!anchored) throw new AttestError("Apple の根につながりません");

  // 2〜4. nonce = SHA256(authData || SHA256(challenge)) が、証明書の拡張と同じか。
  const nonce = await sha256(concat(authData, await sha256(input.challenge)));
  const certNonce = appAttestNonce(credential);
  if (!certNonce || !equal(nonce, certNonce)) throw new AttestError("nonce が合いません");

  // 5. 鍵の ID は、公開鍵の SHA-256。
  if (credential.curve !== OID.p256 || credential.publicKey.length !== 65) throw new AttestError("鍵の形が違います");
  const keyId = fromBase64(input.keyId);
  if (!equal(await sha256(credential.publicKey), keyId)) throw new AttestError("鍵の ID が合いません");

  // 6〜9. authData の中身（アプリ・カウンタ・環境・鍵の ID）。
  const data = parseAuthData(authData, true);
  if (!equal(data.rpIdHash, await sha256(utf8(input.appId)))) throw new AttestError("アプリが違います");
  if (data.counter !== 0) throw new AttestError("カウンタが 0 ではありません");
  if (!data.aaguid || !equal(data.aaguid, AAGUID[input.environment])) throw new AttestError("環境が違います");
  if (!data.credentialId || !equal(data.credentialId, keyId)) throw new AttestError("鍵の ID が合いません");

  return credential.publicKey;
}

export interface AssertionInput {
  assertion: Uint8Array;
  /** 頼みの中身（どの窓口に何を送ったか）。SHA-256 したものが clientDataHash になる。 */
  clientData: Uint8Array;
  publicKey: Uint8Array;
  appId: string;
  lastCounter: number;
}

/** アサーションを確かめ、新しいカウンタを返す。カウンタは前より大きくなければならない（同じ頼みの使い回しを防ぐ）。 */
export async function verifyAssertion(input: AssertionInput): Promise<number> {
  const object = decodeCBOR(input.assertion);
  const signature = field(object, "signature");
  const authData = field(object, "authenticatorData");
  if (!(signature instanceof Uint8Array) || !(authData instanceof Uint8Array)) throw new AttestError("アサーションの形が違います");

  const nonce = await sha256(concat(authData, await sha256(input.clientData)));
  const key = await crypto.subtle.importKey("raw", buffer(input.publicKey), { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
  let raw: Uint8Array;
  try {
    raw = ecdsaRaw(signature, 32);
  } catch {
    throw new AttestError("署名の形が違います");
  }
  const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, buffer(raw), buffer(nonce));
  if (!ok) throw new AttestError("署名が合いません");

  const data = parseAuthData(authData, false);
  if (!equal(data.rpIdHash, await sha256(utf8(input.appId)))) throw new AttestError("アプリが違います");
  if (data.counter <= input.lastCounter) throw new StaleCounterError("カウンタが進んでいません");
  return data.counter;
}

interface AuthData {
  rpIdHash: Uint8Array;
  counter: number;
  aaguid?: Uint8Array;
  credentialId?: Uint8Array;
}

function parseAuthData(bytes: Uint8Array, attested: boolean): AuthData {
  if (bytes.length < 37) throw new AttestError("authData が短すぎます");
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const result: AuthData = { rpIdHash: bytes.subarray(0, 32), counter: view.getUint32(33) };
  if (attested) {
    if (bytes.length < 55) throw new AttestError("authData が短すぎます");
    const length = view.getUint16(53);
    if (bytes.length < 55 + length) throw new AttestError("authData が短すぎます");
    result.aaguid = bytes.subarray(37, 53);
    result.credentialId = bytes.subarray(55, 55 + length);
  }
  return result;
}

/** child が parent の鍵で署名されていて、どちらも now に有効か。 */
async function signedBy(child: Certificate, parent: Certificate, now: Date): Promise<boolean> {
  for (const certificate of [child, parent]) {
    if (now < certificate.notBefore || now > certificate.notAfter) return false;
  }
  if (!equal(child.issuer, parent.subject)) return false;
  const hash =
    child.signatureAlgorithm === OID.ecdsaSHA256 ? "SHA-256" : child.signatureAlgorithm === OID.ecdsaSHA384 ? "SHA-384" : null;
  const curve = parent.curve === OID.p256 ? { name: "P-256", size: 32 } : parent.curve === OID.p384 ? { name: "P-384", size: 48 } : null;
  if (!hash || !curve) return false;
  try {
    const key = await crypto.subtle.importKey("spki", buffer(parent.spki), { name: "ECDSA", namedCurve: curve.name }, false, ["verify"]);
    return await crypto.subtle.verify({ name: "ECDSA", hash }, key, buffer(ecdsaRaw(child.signature, curve.size)), buffer(child.tbs));
  } catch {
    return false;
  }
}

/** Apple App Attestation Root CA（https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem）。
 *  SHA-256 の指紋は 1C:B9:82:3B:A2:8B:A6:AD:2D:33:A0:06:94:1D:E2:AE:4F:51:3E:F1:D4:E8:31:B9:F7:E0:FA:7B:62:42:C9:32。 */
export const APPLE_APP_ATTEST_ROOT = fromBase64(
  "MIICITCCAaegAwIBAgIQC/O+DvHN0uD7jG5yH2IXmDAKBggqhkjOPQQDAzBSMSYw" +
    "JAYDVQQDDB1BcHBsZSBBcHAgQXR0ZXN0YXRpb24gUm9vdCBDQTETMBEGA1UECgwK" +
    "QXBwbGUgSW5jLjETMBEGA1UECAwKQ2FsaWZvcm5pYTAeFw0yMDAzMTgxODMyNTNa" +
    "Fw00NTAzMTUwMDAwMDBaMFIxJjAkBgNVBAMMHUFwcGxlIEFwcCBBdHRlc3RhdGlv" +
    "biBSb290IENBMRMwEQYDVQQKDApBcHBsZSBJbmMuMRMwEQYDVQQIDApDYWxpZm9y" +
    "bmlhMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAERTHhmLW07ATaFQIEVwTtT4dyctdh" +
    "NbJhFs/Ii2FdCgAHGbpphY3+d8qjuDngIN3WVhQUBHAoMeQ/cLiP1sOUtgjqK9au" +
    "Yen1mMEvRq9Sk3Jm5X8U62H+xTD3FE9TgS41o0IwQDAPBgNVHRMBAf8EBTADAQH/" +
    "MB0GA1UdDgQWBBSskRBTM72+aEH/pwyp5frq5eWKoTAOBgNVHQ8BAf8EBAMCAQYw" +
    "CgYIKoZIzj0EAwMDaAAwZQIwQgFGnByvsiVbpTKwSga0kP0e8EeDS4+sQmTvb7vn" +
    "53O5+FRXgeLhpJ06ysC5PrOyAjEAp5U4xDgEgllF7En3VcE3iexZZtKeYnpqtijV" +
    "oyFraWVIyd/dganmrduC1bmTBGwD",
);
