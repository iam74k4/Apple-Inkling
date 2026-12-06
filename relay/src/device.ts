// 送る人の鍵ごとの箱（Durable Object の中身。要件 T-15）。
// App Attest の公開鍵とカウンタを持ち、頼みのたびにアサーションを確かめる。端末ごとの回数の上限もここで数える。
// 箱に書くのは、確かめが通ったあとだけ（証明が通った登録、署名が通った頼み）。
// 名乗っただけの鍵の ID で箱に書けると、だれでも相手の鍵の ID を名乗って上限を使い切らせ（相手の頼みが 429 になる）、
// 箱と保存領域をいくらでも作れてしまうため（レビューの 1・5）。確かめの要らない窓口と、確かめに落ちた頼みは、
// 窓口（router.ts）が IP ごとの上限で数える。

import { AttestEnvironment, AttestError, StaleCounterError, verifyAssertion, verifyAttestation } from "./attest";
import { equal, fromBase64, sha256, toBase64 } from "./bytes";
import { logEvent } from "./log";
import { Store } from "./inbox";

/** 回数の上限：続けて 30 回まで、そのあとは 20 秒に1回ずつ戻る（1時間に 180 回ほど）。署名が通った頼みだけを数える。 */
export const BUCKET_SIZE = 30;
export const REFILL_MS = 20_000;

export interface DeviceConfig {
  appId: string;
  environment: AttestEnvironment;
  /** シミュレータ向けの抜け道（開発用の中継だけ。要件 T-15）。本番の中継では false。 */
  allowDevKeys: boolean;
  roots: Uint8Array[];
}

interface KeyRecord {
  publicKey: string;
  counter: number;
  /** App Attest で確かめた鍵か、開発用の抜け道の鍵か。 */
  source: "attest" | "dev";
  createdAt: number;
}

interface Bucket {
  tokens: number;
  updatedAt: number;
}

export type RegisterResult = "registered" | "exists" | "conflict" | "invalid" | "no-challenge" | "dev-not-allowed";
/** stale は、署名は合っているがカウンタが進んでいない頼み（作り直して送り直せばよい。レビューの 8）。 */
export type AuthResult = "ok" | "unknown" | "invalid" | "stale" | "limited";

const KEY = "key";
const BUCKET = "bucket";

export class DeviceKeys {
  constructor(
    private readonly store: Store,
    private readonly config: DeviceConfig,
    private readonly clock: () => number = Date.now,
    private readonly log: typeof logEvent = logEvent,
  ) {}

  /**
   * 鍵を登録する（POST /attest）。
   * App Attest の証明（attestation と、窓口が確かめた challenge）か、開発用の中継だけで受け付けるソフトの鍵（devPublicKey）のどちらか。
   */
  async register(keyId: string, attestation: Uint8Array | null, challenge: Uint8Array | null, devPublicKey: Uint8Array | null): Promise<RegisterResult> {
    let publicKey: Uint8Array;
    let source: KeyRecord["source"];
    if (attestation) {
      if (!challenge) return "no-challenge";
      try {
        publicKey = await verifyAttestation({
          attestation,
          challenge,
          keyId,
          appId: this.config.appId,
          environment: this.config.environment,
          roots: this.config.roots,
          now: new Date(this.clock()),
        });
      } catch (error) {
        this.log("attest.invalid", { reason: error instanceof AttestError ? error.message : "unknown" });
        return "invalid";
      }
      source = "attest";
    } else if (devPublicKey) {
      if (!this.config.allowDevKeys) return "dev-not-allowed";
      // App Attest と同じく、鍵の ID は公開鍵の SHA-256 にする。
      if (devPublicKey.length !== 65 || devPublicKey[0] !== 4 || !equal(await sha256(devPublicKey), fromBase64(keyId))) return "invalid";
      publicKey = devPublicKey;
      source = "dev";
    } else {
      return "invalid";
    }

    const existing = await this.store.get<KeyRecord>(KEY);
    if (existing) {
      return existing.publicKey === toBase64(publicKey) ? "exists" : "conflict";
    }
    await this.store.put<KeyRecord>(KEY, { publicKey: toBase64(publicKey), counter: 0, source, createdAt: this.clock() });
    this.log("attest.registered", { source });
    return "registered";
  }

  /** 頼みのアサーションを確かめる。通ればカウンタを進め、そのあとで回数の上限を数える。 */
  async authenticate(clientData: Uint8Array, assertion: Uint8Array): Promise<AuthResult> {
    const record = await this.store.get<KeyRecord>(KEY);
    if (!record) return "unknown";
    let counter: number;
    try {
      counter = await verifyAssertion({
        assertion,
        clientData,
        publicKey: fromBase64(record.publicKey),
        appId: this.config.appId,
        lastCounter: record.counter,
      });
    } catch (error) {
      this.log("assertion.invalid", { reason: error instanceof Error ? error.message : "unknown" });
      return error instanceof StaleCounterError ? "stale" : "invalid";
    }
    await this.store.put<KeyRecord>(KEY, { ...record, counter });
    // 上限を数えるのは、鍵の持ち主の頼みと分かってから（ほかの人が名乗っても減らない）。
    return (await this.take()) ? "ok" : "limited";
  }

  /** 回数の上限から1回分を使う。使い切っていれば false。 */
  private async take(): Promise<boolean> {
    const now = this.clock();
    const bucket = (await this.store.get<Bucket>(BUCKET)) ?? { tokens: BUCKET_SIZE, updatedAt: now };
    // 経った時間の分だけ戻す（端数も持ち越す）。
    const refilled = Math.min(BUCKET_SIZE, bucket.tokens + Math.max(0, now - bucket.updatedAt) / REFILL_MS);
    const allowed = refilled >= 1;
    await this.store.put<Bucket>(BUCKET, { tokens: allowed ? refilled - 1 : refilled, updatedAt: now });
    if (!allowed) this.log("device.limited");
    return allowed;
  }
}
