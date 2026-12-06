// 窓口を通した流れ：鍵の登録 → 受け取る側の登録 → 知らせ → 解除（T-7・T-14・T-15・T-31）。
import { beforeEach, describe, expect, it } from "vitest";
import type { Push, PushResult, PushSender } from "../src/apns";
import { toBase64, utf8 } from "../src/bytes";
import { Challenges } from "../src/challenge";
import { DeviceKeys } from "../src/device";
import { Inbox } from "../src/inbox";
import { Deps, handle, LimitKind } from "../src/router";
import { APP_ID, assertion, fakeDevice, FakeDevice } from "./helpers/app-attest";
import { Clock, MemoryStore } from "./helpers/memory-store";

const GROUP = "6F1C2A3B-0000-4000-8000-000000000001";
const DOODLE = "0E6A1C2B-0000-4000-8000-0000000000AA";

class FakeAPNs implements PushSender {
  sent: Push[] = [];
  async send(push: Push): Promise<PushResult> {
    this.sent.push(push);
    return { status: 200 };
  }
}

let apns: FakeAPNs;
let deps: Deps;
let allowDevKeys: boolean;
/** IP ごとの上限の代わり。種類ごとに、IP ごとの回数を数える。 */
let limits: Map<string, number>;
let limitPerIP: number;
let devices: Map<string, DeviceKeys>;

beforeEach(() => {
  apns = new FakeAPNs();
  allowDevKeys = true;
  const clock = new Clock();
  devices = new Map<string, DeviceKeys>();
  limits = new Map();
  limitPerIP = 1000;
  const inboxes = new Map<string, Inbox>();
  const challenges = new Challenges(utf8("テストの秘密"), clock.read);
  deps = {
    challenges: async () => challenges,
    limit: async (kind: LimitKind, ip: string) => {
      const key = `${kind}:${ip}`;
      const used = limits.get(key) ?? 0;
      if (used >= limitPerIP) return false;
      limits.set(key, used + 1);
      return true;
    },
    device: (keyId) => {
      if (!devices.has(keyId)) {
        devices.set(keyId, new DeviceKeys(new MemoryStore(), { appId: APP_ID, environment: "development", allowDevKeys, roots: [] }, clock.read, () => {}));
      }
      return devices.get(keyId)!;
    },
    inbox: (keyId) => {
      if (!inboxes.has(keyId)) inboxes.set(keyId, new Inbox(new MemoryStore(), apns, clock.read, () => {}));
      return inboxes.get(keyId)!;
    },
  };
});

async function call(method: string, path: string, body: unknown, device?: FakeDevice, tamper?: (text: string) => string) {
  const text = body === undefined ? "" : JSON.stringify(body);
  const headers: Record<string, string> = { "content-type": "application/json", "cf-connecting-ip": "203.0.113.7" };
  if (device) {
    headers["x-inkling-key"] = device.keyId;
    headers["x-inkling-assertion"] = toBase64(await assertion(device, utf8(`${method} ${path}\n${text}`)));
  }
  const response = await handle(new Request(`https://relay.example${path}`, { method, headers, body: method === "GET" ? undefined : (tamper ?? ((t) => t))(text) }), deps);
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
}

async function enroll(device: FakeDevice) {
  return call("POST", "/attest", { keyId: device.keyId, devPublicKey: toBase64(device.publicKey) });
}

describe("ふたりの流れ", () => {
  it("A が送ると、B の登録したトークンに通知とウィジェットのプッシュが届く。B が解除すると届かない", async () => {
    const a = await fakeDevice();
    const b = await fakeDevice();
    expect((await enroll(a)).status).toBe(201);
    expect((await enroll(b)).status).toBe(201);

    // B は「A からだけ受け取る」を登録する（T-31）。
    const token = "ab".repeat(32);
    const widget = "cd".repeat(32);
    expect((await call("PUT", "/inbox", { deviceToken: token, widgetToken: widget, alerts: true, allowed: [a.keyId] }, b)).status).toBe(200);

    // A が投函を知らせる。宛先は B の鍵の ID（トークンは A に渡らない）。
    const sent = await call("POST", "/notify", { to: [b.keyId], kind: "post", group: GROUP, record: DOODLE }, a);
    expect(sent.status).toBe(202);
    expect(sent.body.results).toEqual({ [b.keyId]: "sent" });
    expect(apns.sent.map((push) => [push.type, push.token])).toEqual([
      ["alert", token],
      ["widgets", widget],
    ]);

    // B が解除する。
    expect((await call("DELETE", "/inbox", undefined, b)).status).toBe(200);
    const after = await call("POST", "/notify", { to: [b.keyId], kind: "post", group: GROUP, record: DOODLE }, a);
    expect(after.body.results).toEqual({ [b.keyId]: "unknown" });
    expect(apns.sent).toHaveLength(2);
  });

  it("受け取る側が登録していない相手（C）からの知らせは届かない", async () => {
    const a = await fakeDevice();
    const b = await fakeDevice();
    const c = await fakeDevice();
    for (const device of [a, b, c]) await enroll(device);
    await call("PUT", "/inbox", { deviceToken: "ab".repeat(32), allowed: [a.keyId] }, b);
    const result = await call("POST", "/notify", { to: [b.keyId], kind: "post", group: GROUP, record: DOODLE }, c);
    expect(result.body.results).toEqual({ [b.keyId]: "forbidden" });
    expect(apns.sent).toEqual([]);
  });

  it("時刻指定の予約と取り消し", async () => {
    const a = await fakeDevice();
    const b = await fakeDevice();
    await enroll(a);
    await enroll(b);
    await call("PUT", "/inbox", { deviceToken: "ab".repeat(32), allowed: [a.keyId] }, b);
    const at = Date.UTC(2026, 11, 7, 7, 0, 0);
    const scheduled = await call("POST", "/schedule", { to: [b.keyId], group: GROUP, record: DOODLE, at }, a);
    expect(scheduled.body.results).toEqual({ [b.keyId]: "scheduled" });
    const removed = await call("DELETE", "/schedule", { to: [b.keyId], group: GROUP, record: DOODLE }, a);
    expect(removed.body.results).toEqual({ [b.keyId]: true });
    expect(apns.sent).toEqual([]);
  });
});

describe("確かめ", () => {
  it("アサーションの無い頼み・本文を差し替えた頼みは 401", async () => {
    const a = await fakeDevice();
    await enroll(a);
    expect((await call("DELETE", "/inbox", undefined)).status).toBe(401);
    const tampered = await call("POST", "/notify", { to: [a.keyId], kind: "post", group: GROUP, record: DOODLE }, a, (text) => text.replace("post", "stamp"));
    expect(tampered.status).toBe(401);
  });

  it("本番の中継（抜け道なし）では、ソフトの鍵を登録できない", async () => {
    allowDevKeys = false;
    const a = await fakeDevice();
    expect((await enroll(a)).status).toBe(403);
  });

  it("知らない用件・壊れたグループの ID・トークンの形が違う登録は 400", async () => {
    const a = await fakeDevice();
    await enroll(a);
    expect((await call("POST", "/notify", { to: [a.keyId], kind: "hack", group: GROUP, record: DOODLE }, a)).status).toBe(400);
    expect((await call("POST", "/notify", { to: [a.keyId], kind: "post", group: "x", record: DOODLE }, a)).status).toBe(400);
    expect((await call("PUT", "/inbox", { deviceToken: "not-hex", allowed: [] }, a)).status).toBe(400);
  });

  it("challenge は箱に書かない。登録の途中の人の値も上書きされない（レビューの 1・5）", async () => {
    const victim = await fakeDevice();
    const first = await call("POST", "/attest/challenge", { keyId: victim.keyId });
    expect(first.status).toBe(200);
    // ほかの人が同じ鍵の ID で何度 challenge をもらっても、箱は作られず、最初の値も使えるまま。
    for (let i = 0; i < 5; i++) await call("POST", "/attest/challenge", { keyId: victim.keyId });
    expect(devices.size).toBe(0);
    const challenges = (await deps.challenges())!;
    expect(await challenges.verify(victim.keyId, first.body.challenge as string)).not.toBeNull();
  });

  it("証明の登録は、challenge が無いか合わなければ、箱に触らずに断る", async () => {
    const a = await fakeDevice();
    const missing = await call("POST", "/attest", { keyId: a.keyId, attestation: toBase64(utf8("x")) });
    expect(missing.body).toEqual({ result: "no-challenge" });
    const forged = await call("POST", "/attest", { keyId: a.keyId, attestation: toBase64(utf8("x")), challenge: toBase64(new Uint8Array(56)) });
    expect(forged.body).toEqual({ result: "no-challenge" });
    expect(devices.size).toBe(0);
  });

  it("本物の証明の大きさ（base64 で 8KB を超える）でも、/attest は 413 にしない（レビューの 3）", async () => {
    const a = await fakeDevice();
    const { body } = await call("POST", "/attest/challenge", { keyId: a.keyId });
    const big = toBase64(new Uint8Array(12 * 1024));
    const result = await call("POST", "/attest", { keyId: a.keyId, attestation: big, challenge: body.challenge });
    expect(result.status).toBe(400);
    expect(result.body).toEqual({ result: "invalid" });
    // ほかの窓口は 8KB のまま。
    await enroll(a);
    const tooBig = await call("POST", "/notify", { to: [a.keyId], kind: "post", group: GROUP, record: "x".repeat(9000) }, a);
    expect(tooBig.status).toBe(413);
  });

  it("確かめの要らない窓口と、確かめに落ちた頼みは、IP ごとに数えて止める（鍵の持ち主は止まらない）", async () => {
    limitPerIP = 3;
    const a = await fakeDevice();
    const intruder = await fakeDevice();
    await enroll(a);
    await call("PUT", "/inbox", { deviceToken: "ab".repeat(32), allowed: [] }, a);
    // intruder が a の鍵の ID を名乗って、自分の鍵で署名した頼みを送り続ける。
    const forged = async () => {
      const text = JSON.stringify({ to: [a.keyId], kind: "post", group: GROUP, record: DOODLE });
      const signed = toBase64(await assertion(intruder, utf8(`POST /notify\n${text}`)));
      return handle(
        new Request("https://relay.example/notify", { method: "POST", headers: { "x-inkling-key": a.keyId, "x-inkling-assertion": signed, "cf-connecting-ip": "198.51.100.9" }, body: text }),
        deps,
      );
    };
    expect((await forged()).status).toBe(401);
    expect((await forged()).status).toBe(401);
    expect((await forged()).status).toBe(401);
    expect((await forged()).status).toBe(429);
    // 鍵の持ち主の頼みは、そのまま通る。
    expect((await call("PUT", "/inbox", { deviceToken: "ab".repeat(32), allowed: [] }, a)).status).toBe(200);
    // challenge も IP ごとに数える（enroll で 1 回使っている）。
    expect((await call("POST", "/attest/challenge", { keyId: a.keyId })).status).toBe(200);
    expect((await call("POST", "/attest/challenge", { keyId: a.keyId })).status).toBe(200);
    expect((await call("POST", "/attest/challenge", { keyId: a.keyId })).status).toBe(429);
  });

  it("カウンタが進んでいない頼みは 401 の stale（アプリが作り直して送り直す。レビューの 8）", async () => {
    const a = await fakeDevice();
    await enroll(a);
    const text = JSON.stringify({ deviceToken: "ab".repeat(32), allowed: [] });
    const clientData = utf8(`PUT /inbox\n${text}`);
    const early = toBase64(await assertion(a, clientData));
    const late = toBase64(await assertion(a, clientData));
    const send = (signed: string) =>
      handle(new Request("https://relay.example/inbox", { method: "PUT", headers: { "x-inkling-key": a.keyId, "x-inkling-assertion": signed }, body: text }), deps);
    expect((await send(late)).status).toBe(200);
    const stale = await send(early);
    expect(stale.status).toBe(401);
    expect(await stale.json()).toEqual({ error: "stale" });
  });

  it("常時接続はまだ作っていない（入口だけ）", async () => {
    expect((await call("GET", "/live", undefined)).status).toBe(501);
  });
});
