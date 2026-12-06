// 送る人の鍵の箱：鍵の登録、シミュレータ向けの抜け道（T-15）、アサーション、回数の上限。
import { beforeEach, describe, expect, it } from "vitest";
import { fromBase64, utf8 } from "../src/bytes";
import { BUCKET_SIZE, CHALLENGE_MS, DeviceConfig, DeviceKeys, REFILL_MS } from "../src/device";
import { APP_ID, assertion, attestation, FakeCA, fakeCA, fakeDevice, FakeDevice } from "./helpers/app-attest";
import { Clock, MemoryStore } from "./helpers/memory-store";

let ca: FakeCA;
let device: FakeDevice;
let clock: Clock;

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
});

describe("App Attest の鍵の登録", () => {
  it("中継が渡した challenge で作った証明なら登録でき、2回目は同じ鍵として受け付ける", async () => {
    const box = keys();
    const challenge = await box.challenge();
    const object = await attestation(ca, device, fromBase64(challenge!));
    expect(await box.register(device.keyId, object, null)).toBe("registered");

    const again = await attestation(ca, device, fromBase64((await box.challenge())!));
    expect(await box.register(device.keyId, again, null)).toBe("exists");
  });

  it("challenge をもらう前・期限が切れた後・使い終えた後は断る", async () => {
    const box = keys();
    const object = await attestation(ca, device, utf8("x"));
    expect(await box.register(device.keyId, object, null)).toBe("no-challenge");

    const challenge = await box.challenge();
    clock.advance(CHALLENGE_MS + 1);
    expect(await box.register(device.keyId, await attestation(ca, device, fromBase64(challenge!)), null)).toBe("no-challenge");

    const fresh = await box.challenge();
    const bad = await attestation(ca, device, utf8("違う値"));
    expect(await box.register(device.keyId, bad, null)).toBe("invalid");
    // 一度失敗した challenge は、もう使えない。
    expect(await box.register(device.keyId, await attestation(ca, device, fromBase64(fresh!)), null)).toBe("no-challenge");
  });
});

describe("シミュレータ向けの抜け道（T-15）", () => {
  it("開発用の中継では、ソフトの鍵を登録できる", async () => {
    const box = keys({ allowDevKeys: true });
    expect(await box.register(device.keyId, null, device.publicKey)).toBe("registered");
  });

  it("抜け道を開けていない中継（本番）では断る", async () => {
    const box = keys({ allowDevKeys: false });
    expect(await box.register(device.keyId, null, device.publicKey)).toBe("dev-not-allowed");
  });

  it("鍵の ID が公開鍵の SHA-256 でなければ断る", async () => {
    const box = keys({ allowDevKeys: true });
    const other = await fakeDevice();
    expect(await box.register(other.keyId, null, device.publicKey)).toBe("invalid");
  });
});

describe("頼みの確かめ", () => {
  async function registered() {
    const box = keys({ allowDevKeys: true });
    await box.register(device.keyId, null, device.publicKey);
    return box;
  }

  it("登録した鍵の署名なら通し、同じ頼みの使い回しは断る", async () => {
    const box = await registered();
    const clientData = utf8("POST /notify\n{}");
    const signed = await assertion(device, clientData);
    expect(await box.authenticate(clientData, signed)).toBe("ok");
    expect(await box.authenticate(clientData, signed)).toBe("invalid");
  });

  it("登録していない鍵は unknown", async () => {
    const box = keys();
    expect(await box.authenticate(utf8("x"), await assertion(device, utf8("x")))).toBe("unknown");
  });

  it("続けて頼みすぎると止め、時間が経つと戻る", async () => {
    const box = await registered();
    const clientData = utf8("POST /notify\n{}");
    // 登録で1回使っている。
    for (let i = 0; i < BUCKET_SIZE - 1; i++) {
      expect(await box.authenticate(clientData, await assertion(device, clientData))).toBe("ok");
    }
    expect(await box.authenticate(clientData, await assertion(device, clientData))).toBe("limited");
    clock.advance(REFILL_MS);
    expect(await box.authenticate(clientData, await assertion(device, clientData))).toBe("ok");
  });
});
