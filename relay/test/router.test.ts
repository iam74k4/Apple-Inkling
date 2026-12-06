// 窓口を通した流れ：鍵の登録 → 受け取る側の登録 → 知らせ → 解除（T-7・T-14・T-15・T-31）。
import { beforeEach, describe, expect, it } from "vitest";
import type { Push, PushResult, PushSender } from "../src/apns";
import { toBase64, utf8 } from "../src/bytes";
import { DeviceKeys } from "../src/device";
import { Inbox } from "../src/inbox";
import { Deps, handle } from "../src/router";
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

beforeEach(() => {
  apns = new FakeAPNs();
  allowDevKeys = true;
  const clock = new Clock();
  const devices = new Map<string, DeviceKeys>();
  const inboxes = new Map<string, Inbox>();
  deps = {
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
  const headers: Record<string, string> = { "content-type": "application/json" };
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

  it("常時接続はまだ作っていない（入口だけ）", async () => {
    expect((await call("GET", "/live", undefined)).status).toBe(501);
  });
});
