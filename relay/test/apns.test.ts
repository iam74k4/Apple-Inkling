// APNs の送り方（T-24）とログの伏せ字（T-17）。
import { describe, expect, it } from "vitest";
import { APNs, headersFor, isDeadToken, pushesFor, signJWT, TokenCache } from "../src/apns";
import { buffer, fromBase64, utf8 } from "../src/bytes";
import { logEvent, redact } from "../src/log";
import { derSignature } from "./helpers/app-attest";

const GROUP = "6F1C2A3B-0000-4000-8000-000000000001";
const TOKEN = "0123456789abcdef".repeat(4);

async function p8() {
  const keys = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pkcs8 = new Uint8Array((await crypto.subtle.exportKey("pkcs8", keys.privateKey)) as ArrayBuffer);
  let binary = "";
  for (const byte of pkcs8) binary += String.fromCharCode(byte);
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(binary).replace(/(.{64})/g, "$1\n")}\n-----END PRIVATE KEY-----\n`;
  return { pem, publicKey: keys.publicKey };
}

describe("APNs の見出し", () => {
  it("通知・アプリを起こすプッシュ・ウィジェットで、種類と送り先の名前を分ける", () => {
    const now = Date.UTC(2026, 11, 6);
    expect(headersFor({ token: TOKEN, type: "alert", payload: {} }, "com.example.app", now)).toMatchObject({
      "apns-push-type": "alert",
      "apns-topic": "com.example.app",
      "apns-priority": "10",
    });
    expect(headersFor({ token: TOKEN, type: "background", payload: {} }, "com.example.app", now)).toEqual({
      "apns-push-type": "background",
      "apns-topic": "com.example.app",
      "apns-priority": "5",
    });
    expect(headersFor({ token: TOKEN, type: "widgets", payload: {} }, "com.example.app", now)).toMatchObject({
      "apns-push-type": "widgets",
      "apns-topic": "com.example.app.push-type.widgets",
    });
  });

  it("通知は通知サービス拡張を起こす（mutable-content）。文に名前は入れない（T-8）", () => {
    const [alert] = pushesFor({ kind: "post", group: GROUP, record: "r" }, { device: TOKEN }, true);
    const aps = (alert!.payload as { aps: Record<string, unknown> }).aps;
    expect(aps["mutable-content"]).toBe(1);
    expect(aps.alert).toEqual({ title: "Inkling", body: "絵が届きました" });
  });

  it("使えなくなったトークンの返事を見分ける", () => {
    expect(isDeadToken({ status: 410, reason: "Unregistered" })).toBe(true);
    expect(isDeadToken({ status: 400, reason: "BadDeviceToken" })).toBe(true);
    expect(isDeadToken({ status: 400, reason: "BadTopic" })).toBe(false);
    expect(isDeadToken({ status: 429, reason: "TooManyRequests" })).toBe(false);
  });
});

describe("APNs の認証", () => {
  it("JWT を .p8 の鍵で署名し、APNs の鍵で確かめられる", async () => {
    const { pem, publicKey } = await p8();
    const now = Date.UTC(2026, 11, 6);
    const jwt = await signJWT({ keyId: "KEY1234567", teamId: "TEAM123456", privateKey: pem }, now);
    const [header, claims, signature] = jwt.split(".");
    expect(JSON.parse(new TextDecoder().decode(fromBase64(header!)))).toEqual({ alg: "ES256", kid: "KEY1234567" });
    expect(JSON.parse(new TextDecoder().decode(fromBase64(claims!)))).toEqual({ iss: "TEAM123456", iat: now / 1000 });
    const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, publicKey, buffer(fromBase64(signature!)), buffer(utf8(`${header}.${claims}`)));
    expect(ok).toBe(true);
    expect(derSignature(fromBase64(signature!)).length).toBeGreaterThan(64);
  });

  it("JWT は 50 分使い回し、その後は作り直す。送り先は開発用と本番用で APNS_HOST が分かれる", async () => {
    const { pem } = await p8();
    let now = Date.UTC(2026, 11, 6);
    const calls: { url: string; auth: string }[] = [];
    const fetcher = (async (url: string, init: RequestInit) => {
      calls.push({ url, auth: (init.headers as Record<string, string>).authorization! });
      return new Response(null, { status: 200 });
    }) as unknown as typeof fetch;
    const apns = new APNs({ host: "api.sandbox.push.apple.com", topic: "com.example.app", keyId: "K", teamId: "T", privateKey: pem }, fetcher, () => now);
    await apns.send({ token: TOKEN, type: "widgets", payload: {} });
    now += 10 * 60 * 1000;
    await apns.send({ token: TOKEN, type: "widgets", payload: {} });
    now += 45 * 60 * 1000;
    await apns.send({ token: TOKEN, type: "widgets", payload: {} });
    expect(calls[0]!.url).toBe(`https://api.sandbox.push.apple.com/3/device/${TOKEN}`);
    expect(calls[0]!.auth).toBe(calls[1]!.auth);
    expect(calls[2]!.auth).not.toBe(calls[1]!.auth);
  });

  it("いくつもの箱が同じ JWT の出どころを使えば、どの箱も同じ JWT で送る（レビューの 4）", async () => {
    const { pem } = await p8();
    const now = Date.UTC(2026, 11, 6);
    const shared = new TokenCache({ keyId: "K", teamId: "T", privateKey: pem });
    const auths: string[] = [];
    const fetcher = (async (_url: string, init: RequestInit) => {
      auths.push((init.headers as Record<string, string>).authorization!);
      return new Response(null, { status: 200 });
    }) as unknown as typeof fetch;
    const config = { host: "api.push.apple.com", topic: "t", keyId: "K", teamId: "T", privateKey: pem };
    // 箱が眠って起きるたびに APNs を作り直しても、JWT は作り直さない。
    for (let i = 0; i < 3; i++) await new APNs(config, fetcher, () => now + i * 60_000, shared).send({ token: TOKEN, type: "alert", payload: {} });
    expect(new Set(auths).size).toBe(1);
  });

  it("断られたときは、理由を返す", async () => {
    const { pem } = await p8();
    const fetcher = (async () => new Response(JSON.stringify({ reason: "Unregistered" }), { status: 410 })) as unknown as typeof fetch;
    const apns = new APNs({ host: "api.push.apple.com", topic: "t", keyId: "K", teamId: "T", privateKey: pem }, fetcher);
    expect(await apns.send({ token: TOKEN, type: "alert", payload: {} })).toEqual({ status: 410, reason: "Unregistered" });
  });
});

describe("ログ（T-17）", () => {
  it("トークンや鍵の ID のような長い並びを伏せる", () => {
    const lines: string[] = [];
    logEvent("apns.sent", { token: TOKEN, key: "A".repeat(43) + "=", status: 200 }, (line) => lines.push(line));
    expect(lines[0]).not.toContain(TOKEN);
    expect(lines[0]).not.toContain("AAAAAAAAAAAAAAAAAAAAAAAA");
    expect(lines[0]).toContain("status=200");
    expect(redact(`/3/device/${TOKEN}`)).not.toContain(TOKEN);
    expect(redact("inbox.register allowed=1")).toBe("inbox.register allowed=1");
  });
});
