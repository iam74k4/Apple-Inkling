// App Attest の確かめ（要件 T-15）。テストの中で作った CA で、本物と同じ形の証明とアサーションを確かめる。
import { describe, expect, it } from "vitest";
import { APPLE_APP_ATTEST_ROOT, AttestError, verifyAssertion, verifyAttestation } from "../src/attest";
import { fromBase64, utf8 } from "../src/bytes";
import { decodeCBOR } from "../src/cbor";
import { parseCertificate } from "../src/der";
import { APP_ID, assertion, attestation, fakeCA, fakeDevice, PRODUCTION_AAGUID } from "./helpers/app-attest";

const NOW = new Date(Date.UTC(2026, 11, 6));
const challenge = utf8("一度だけの値");

async function setup() {
  const ca = await fakeCA();
  const device = await fakeDevice();
  return { ca, device };
}

describe("CBOR", () => {
  it("マップ・配列・バイト列・文字列を読む", () => {
    const value = decodeCBOR(new Uint8Array([0xa2, 0x61, 0x61, 0x01, 0x61, 0x62, 0x82, 0x42, 0x01, 0x02, 0x20]));
    expect(value).toBeInstanceOf(Map);
    const map = value as Map<unknown, unknown>;
    expect(map.get("a")).toBe(1);
    expect(map.get("b")).toEqual([new Uint8Array([1, 2]), -1]);
  });

  it("後ろの余り・途中で切れたもの・長さを決めない形を断る", () => {
    expect(() => decodeCBOR(new Uint8Array([0x01, 0x02]))).toThrow();
    expect(() => decodeCBOR(new Uint8Array([0x42, 0x01]))).toThrow();
    expect(() => decodeCBOR(new Uint8Array([0x5f, 0x41, 0x01, 0xff]))).toThrow();
  });
});

describe("Apple の根の証明書", () => {
  it("読めて、主体が Apple App Attestation Root CA で、2045 年まで有効", () => {
    const root = parseCertificate(APPLE_APP_ATTEST_ROOT);
    expect(new TextDecoder().decode(root.subject)).toContain("Apple App Attestation Root CA");
    expect(root.notAfter.getUTCFullYear()).toBe(2045);
    expect(root.curve).toBe("1.3.132.0.34");
  });
});

describe("証明（attestation）", () => {
  it("正しい証明なら、公開鍵を返す", async () => {
    const { ca, device } = await setup();
    const object = await attestation(ca, device, challenge);
    const publicKey = await verifyAttestation({
      attestation: object,
      challenge,
      keyId: device.keyId,
      appId: APP_ID,
      environment: "development",
      roots: [ca.root],
      now: NOW,
    });
    expect(publicKey).toEqual(device.publicKey);
  });

  const cases: [string, (args: Awaited<ReturnType<typeof setup>>) => Promise<Parameters<typeof verifyAttestation>[0]>][] = [
    [
      "Apple（ここではテストの根）につながらない",
      async ({ ca, device }) => ({
        attestation: await attestation(ca, device, challenge),
        challenge,
        keyId: device.keyId,
        appId: APP_ID,
        environment: "development",
        roots: [(await fakeCA()).root],
        now: NOW,
      }),
    ],
    [
      "challenge が違う（証明の使い回し）",
      async ({ ca, device }) => ({
        attestation: await attestation(ca, device, challenge, { nonceChallenge: utf8("別の値") }),
        challenge,
        keyId: device.keyId,
        appId: APP_ID,
        environment: "development",
        roots: [ca.root],
        now: NOW,
      }),
    ],
    [
      "別のアプリの証明",
      async ({ ca, device }) => ({
        attestation: await attestation(ca, device, challenge, { appId: "OTHER.com.example.app" }),
        challenge,
        keyId: device.keyId,
        appId: APP_ID,
        environment: "development",
        roots: [ca.root],
        now: NOW,
      }),
    ],
    [
      "開発用の証明を本番の中継に出した",
      async ({ ca, device }) => ({
        attestation: await attestation(ca, device, challenge),
        challenge,
        keyId: device.keyId,
        appId: APP_ID,
        environment: "production",
        roots: [ca.root],
        now: NOW,
      }),
    ],
    [
      "鍵の ID が公開鍵と合わない",
      async ({ ca, device }) => ({
        attestation: await attestation(ca, device, challenge),
        challenge,
        keyId: (await fakeDevice()).keyId,
        appId: APP_ID,
        environment: "development",
        roots: [ca.root],
        now: NOW,
      }),
    ],
    [
      "カウンタが 0 でない",
      async ({ ca, device }) => ({
        attestation: await attestation(ca, device, challenge, { counter: 3 }),
        challenge,
        keyId: device.keyId,
        appId: APP_ID,
        environment: "development",
        roots: [ca.root],
        now: NOW,
      }),
    ],
    [
      "証明書の期限が切れている",
      async ({ ca, device }) => ({
        attestation: await attestation(ca, device, challenge, { notAfter: new Date(Date.UTC(2025, 0, 1)) }),
        challenge,
        keyId: device.keyId,
        appId: APP_ID,
        environment: "development",
        roots: [ca.root],
        now: NOW,
      }),
    ],
  ];

  for (const [title, make] of cases) {
    it(`断る：${title}`, async () => {
      const input = await make(await setup());
      await expect(verifyAttestation(input)).rejects.toBeInstanceOf(AttestError);
    });
  }

  it("本番の証明は、本番の中継で通る", async () => {
    const { ca, device } = await setup();
    const object = await attestation(ca, device, challenge, { aaguid: PRODUCTION_AAGUID });
    await expect(
      verifyAttestation({ attestation: object, challenge, keyId: device.keyId, appId: APP_ID, environment: "production", roots: [ca.root], now: NOW }),
    ).resolves.toEqual(device.publicKey);
  });

  it("壊れたバイト列は AttestError か読めないとして断る", async () => {
    await expect(
      verifyAttestation({ attestation: new Uint8Array([1, 2, 3]), challenge, keyId: "a", appId: APP_ID, environment: "development", roots: [], now: NOW }),
    ).rejects.toThrow();
    expect(fromBase64("AQID")).toEqual(new Uint8Array([1, 2, 3]));
  });
});

describe("アサーション", () => {
  it("正しい署名なら、新しいカウンタを返す", async () => {
    const device = await fakeDevice();
    const clientData = utf8("POST /notify\n{}");
    const counter = await verifyAssertion({ assertion: await assertion(device, clientData), clientData, publicKey: device.publicKey, appId: APP_ID, lastCounter: 0 });
    expect(counter).toBe(1);
  });

  it("同じカウンタの頼み（使い回し）を断る", async () => {
    const device = await fakeDevice();
    const clientData = utf8("POST /notify\n{}");
    const signed = await assertion(device, clientData, { counter: 5 });
    await expect(verifyAssertion({ assertion: signed, clientData, publicKey: device.publicKey, appId: APP_ID, lastCounter: 5 })).rejects.toThrow("カウンタ");
  });

  it("中身を差し替えた頼みを断る", async () => {
    const device = await fakeDevice();
    const signed = await assertion(device, utf8("POST /notify\n{\"to\":[\"a\"]}"));
    await expect(
      verifyAssertion({ assertion: signed, clientData: utf8("POST /notify\n{\"to\":[\"b\"]}"), publicKey: device.publicKey, appId: APP_ID, lastCounter: 0 }),
    ).rejects.toThrow("署名");
  });

  it("別の鍵の署名を断る", async () => {
    const device = await fakeDevice();
    const other = await fakeDevice();
    const clientData = utf8("DELETE /inbox\n");
    await expect(
      verifyAssertion({ assertion: await assertion(other, clientData), clientData, publicKey: device.publicKey, appId: APP_ID, lastCounter: 0 }),
    ).rejects.toThrow("署名");
  });

  it("別のアプリのアサーションを断る", async () => {
    const device = await fakeDevice();
    const clientData = utf8("DELETE /inbox\n");
    await expect(
      verifyAssertion({ assertion: await assertion(device, clientData, { appId: "X.y" }), clientData, publicKey: device.publicKey, appId: APP_ID, lastCounter: 0 }),
    ).rejects.toThrow("アプリ");
  });
});
