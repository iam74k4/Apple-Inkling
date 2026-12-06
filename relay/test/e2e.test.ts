// 動いている中継（wrangler dev か、デプロイした開発用の中継）に、窓口を通して頼んでみる。
// ふだんのテストでは動かさない。RELAY_URL を渡したときだけ動く：
//
//   RELAY_URL=http://localhost:8787 npm run test:e2e
//   RELAY_URL=https://inkling-relay-dev.<アカウント>.workers.dev npm run test:e2e
//
// シミュレータ向けのソフトの鍵を使うので、開発用の中継（ALLOW_DEV_KEYS=true）でだけ通る。本番の中継では 403 になるのが正しい。
// APNs には偽のトークンで送るので、届かない（APNs は BadDeviceToken を返し、中継はそのトークンを捨てる）。
// 手元の wrangler dev で APNs の鍵を入れていなければ、JWT が作れず、送り直し（retrying）になる。
import { describe, expect, it } from "vitest";
import { toBase64, utf8 } from "../src/bytes";
import { assertion, fakeDevice, FakeDevice } from "./helpers/app-attest";

const RELAY = process.env.RELAY_URL;
const APP_ID = process.env.RELAY_APP_ID ?? "NL9ZXK2SGR.com.iam74k4.Inkling";
const GROUP = "6F1C2A3B-0000-4000-8000-000000000001";

async function call(method: string, path: string, body: unknown, device?: FakeDevice) {
  const text = body === undefined ? "" : JSON.stringify(body);
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (device) {
    headers["x-inkling-key"] = device.keyId;
    headers["x-inkling-assertion"] = toBase64(await assertion(device, utf8(`${method} ${path}\n${text}`), { appId: APP_ID }));
  }
  const response = await fetch(`${RELAY}${path}`, { method, headers, body: method === "GET" ? undefined : text });
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
}

describe.skipIf(!RELAY)("動いている中継", () => {
  it("鍵の登録・受け取る側の登録・知らせ・解除が窓口を通る", async () => {
    const a = await fakeDevice();
    const b = await fakeDevice();
    for (const device of [a, b]) {
      const enrolled = await call("POST", "/attest", { keyId: device.keyId, devPublicKey: toBase64(device.publicKey) });
      expect(enrolled.status, JSON.stringify(enrolled.body)).toBe(201);
    }
    expect((await call("PUT", "/inbox", { deviceToken: "ab".repeat(32), alerts: true, allowed: [a.keyId] }, b)).status).toBe(200);
    const sent = await call("POST", "/notify", { to: [b.keyId], kind: "post", group: GROUP, record: "E2E-TEST" }, a);
    expect(sent.status).toBe(202);
    expect(["sent", "undeliverable", "retrying"]).toContain((sent.body.results as Record<string, string>)[b.keyId]);
    const scheduled = await call("POST", "/schedule", { to: [b.keyId], group: GROUP, record: "E2E-LATER", at: Date.now() + 60 * 60 * 1000 }, a);
    // 偽のトークンを捨てたあとも、受け取ってよい相手と予約は残る。
    expect(scheduled.body.results).toEqual({ [b.keyId]: "scheduled" });
    // challenge は箱に書かずに出す（APNs の鍵が無い手元の中継では 503）。
    expect([200, 503]).toContain((await call("POST", "/attest/challenge", { keyId: a.keyId })).status);
    expect((await call("DELETE", "/inbox", undefined, b)).status).toBe(200);
    expect((await call("GET", "/live", undefined)).status).toBe(501);
  });
});
