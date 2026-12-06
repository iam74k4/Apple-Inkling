// 送る人の鍵の箱：鍵の登録、シミュレータ向けの抜け道（T-15）、アサーション、回数の上限。
import { beforeEach, describe, expect, it } from "vitest";
import { fromBase64, utf8 } from "../src/bytes";
import { Challenges } from "../src/challenge";
import { BUCKET_SIZE, DeviceConfig, DeviceKeys, REFILL_MS } from "../src/device";
import { APP_ID, assertion, attestation, FakeCA, fakeCA, fakeDevice, FakeDevice } from "./helpers/app-attest";
import { Clock, MemoryStore } from "./helpers/memory-store";

let ca: FakeCA;
let device: FakeDevice;
let clock: Clock;
let challenges: Challenges;

function keys(overrides: Partial<DeviceConfig> = {}) {
  return new DeviceKeys(
    new MemoryStore(),
    { appId: APP_ID, environment: "development", allowDevKeys: false, roots: [ca.root], ...overrides },
    clock.read,
    () => {},
  );
}

beforeEach(async () => {
  ca = await fakeCA();
  device = await fakeDevice();
  clock = new Clock();
  challenges = new Challenges(utf8("テストの秘密"), clock.read);
});

describe("App Attest の鍵の登録", () => {
  it("窓口が確かめた challenge で作った証明なら登録でき、2回目は同じ鍵として受け付ける", async () => {
    const box = keys();
    const challenge = await challenges.issue(device.keyId);
    const nonce = (await challenges.verify(device.keyId, challenge))!;
    expect(await box.register(device.keyId, await attestation(ca, device, nonce), nonce, null)).toBe("registered");

    const again = (await challenges.verify(device.keyId, await challenges.issue(device.keyId)))!;
    expect(await box.register(device.keyId, await attestation(ca, device, again), again, null)).toBe("exists");
  });

  it("challenge が無い・証明と合わないときは断り、箱に何も書かない", async () => {
    const store = new MemoryStore();
    const box = new DeviceKeys(store, { appId: APP_ID, environment: "development", allowDevKeys: false, roots: [ca.root] }, clock.read, () => {});
    const object = await attestation(ca, device, utf8("x"));
    expect(await box.register(device.keyId, object, null, null)).toBe("no-challenge");
    expect(await box.register(device.keyId, object, utf8("違う値"), null)).toBe("invalid");
    expect(store.data.size).toBe(0);
  });
});

describe("シミュレータ向けの抜け道（T-15）", () => {
  it("開発用の中継では、ソフトの鍵を登録できる", async () => {
    const box = keys({ allowDevKeys: true });
    expect(await box.register(device.keyId, null, null, device.publicKey)).toBe("registered");
  });

  it("抜け道を開けていない中継（本番）では断る", async () => {
    const box = keys({ allowDevKeys: false });
    expect(await box.register(device.keyId, null, null, device.publicKey)).toBe("dev-not-allowed");
  });

  it("鍵の ID が公開鍵の SHA-256 でなければ断る", async () => {
    const box = keys({ allowDevKeys: true });
    const other = await fakeDevice();
    expect(await box.register(other.keyId, null, null, device.publicKey)).toBe("invalid");
  });
});

describe("頼みの確かめ", () => {
  async function registered() {
    const box = keys({ allowDevKeys: true });
    await box.register(device.keyId, null, null, device.publicKey);
    return box;
  }

  it("登録した鍵の署名なら通し、同じ頼みの使い回しは断る", async () => {
    const box = await registered();
    const clientData = utf8("POST /notify\n{}");
    const signed = await assertion(device, clientData);
    expect(await box.authenticate(clientData, signed)).toBe("ok");
    // 使い回しは、カウンタが進んでいない頼み（stale）として断る。
    expect(await box.authenticate(clientData, signed)).toBe("stale");
  });

  it("登録していない鍵は unknown", async () => {
    const box = keys();
    expect(await box.authenticate(utf8("x"), await assertion(device, utf8("x")))).toBe("unknown");
  });

  it("署名は合うがカウンタが進んでいない頼みは stale（作り直せば通る）", async () => {
    const box = await registered();
    const clientData = utf8("POST /notify\n{}");
    const first = await assertion(device, clientData);
    const second = await assertion(device, clientData);
    // 後に作ったほうが先に届いた。
    expect(await box.authenticate(clientData, second)).toBe("ok");
    expect(await box.authenticate(clientData, first)).toBe("stale");
    expect(await box.authenticate(clientData, await assertion(device, clientData))).toBe("ok");
  });

  it("署名の合わない頼みでは、上限も箱の中身も減らない（ほかの人が鍵の ID を名乗っても、持ち主は止まらない）", async () => {
    const box = await registered();
    const intruder = await fakeDevice();
    const clientData = utf8("POST /notify\n{}");
    for (let i = 0; i < BUCKET_SIZE * 2; i++) {
      expect(await box.authenticate(clientData, await assertion(intruder, clientData))).toBe("invalid");
    }
    expect(await box.authenticate(clientData, await assertion(device, clientData))).toBe("ok");
  });

  it("続けて頼みすぎると止め、時間が経つと戻る", async () => {
    const box = await registered();
    const clientData = utf8("POST /notify\n{}");
    for (let i = 0; i < BUCKET_SIZE; i++) {
      expect(await box.authenticate(clientData, await assertion(device, clientData))).toBe("ok");
    }
    expect(await box.authenticate(clientData, await assertion(device, clientData))).toBe("limited");
    clock.advance(REFILL_MS);
    expect(await box.authenticate(clientData, await assertion(device, clientData))).toBe("ok");
  });
});
