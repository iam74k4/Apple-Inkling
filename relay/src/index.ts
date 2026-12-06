// 中継の入り口（Cloudflare Workers。要件 T-14）。
// 送る人の鍵ごとの箱（DeviceObject）と、受け取る人ごとの箱（InboxObject）を Durable Objects で持つ。
// APNs の JWT は1つの箱（TokenObject）で作り、全部の箱で使い回す（レビューの 4）。

import { DurableObject } from "cloudflare:workers";
import { APNs, JWT_LIFETIME_MS, TokenCache, TokenSource, Tokens } from "./apns";
import { APPLE_APP_ATTEST_ROOT, AttestEnvironment } from "./attest";
import { challengeSecret, Challenges } from "./challenge";
import { DeviceConfig, DeviceKeys } from "./device";
import { Inbox } from "./inbox";
import { Message } from "./message";
import { handle, LimitKind } from "./router";

export interface Env {
  DEVICES: DurableObjectNamespace<DeviceObject>;
  INBOXES: DurableObjectNamespace<InboxObject>;
  TOKENS: DurableObjectNamespace<TokenObject>;
  /** IP ごとの上限（router.ts）。確かめの要らない窓口と、確かめに落ちた頼み。手元の wrangler dev に無ければ数えない。 */
  OPEN_LIMITER?: RateLimit;
  FAILED_LIMITER?: RateLimit;
  /** チーム ID とバンドル ID（App Attest の rpId）。 */
  APP_ID: string;
  /** development（開発用の中継）か production（本番の中継）。App Attest の環境と合わせる。 */
  ATTEST_ENVIRONMENT: string;
  /** "true" のときだけ、シミュレータ向けのソフトの鍵を受け付ける。開発用の中継だけで true にする（要件 T-15）。 */
  ALLOW_DEV_KEYS?: string;
  /** api.sandbox.push.apple.com か api.push.apple.com（要件 T-24）。 */
  APNS_HOST: string;
  APNS_TOPIC: string;
  APNS_KEY_ID: string;
  APNS_TEAM_ID: string;
  /** APNs の鍵（.p8）。wrangler secret put APNS_PRIVATE_KEY で入れる。リポジトリには置かない。challenge の署名の鍵もここから導く。 */
  APNS_PRIVATE_KEY: string;
}

let challenges: Promise<Challenges> | undefined;

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return handle(request, {
      device: (keyId) => env.DEVICES.get(env.DEVICES.idFromName(keyId)),
      inbox: (keyId) => env.INBOXES.get(env.INBOXES.idFromName(keyId)),
      challenges: async () => {
        if (!env.APNS_PRIVATE_KEY) return null;
        challenges ??= challengeSecret(env.APNS_PRIVATE_KEY).then((secret) => new Challenges(secret));
        return challenges;
      },
      limit: async (kind: LimitKind, ip: string) => {
        const limiter = kind === "open" ? env.OPEN_LIMITER : env.FAILED_LIMITER;
        if (!limiter) return true;
        return (await limiter.limit({ key: ip })).success;
      },
    });
  },
} satisfies ExportedHandler<Env>;

function deviceConfig(env: Env): DeviceConfig {
  const environment: AttestEnvironment = env.ATTEST_ENVIRONMENT === "production" ? "production" : "development";
  return {
    appId: env.APP_ID,
    environment,
    // 本番の中継では、設定を誤っても抜け道を開けない。
    allowDevKeys: environment === "development" && env.ALLOW_DEV_KEYS === "true",
    roots: [APPLE_APP_ATTEST_ROOT],
  };
}

export class DeviceObject extends DurableObject<Env> {
  private readonly keys: DeviceKeys;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.keys = new DeviceKeys(ctx.storage, deviceConfig(env));
  }

  register(keyId: string, attestation: Uint8Array | null, challenge: Uint8Array | null, devPublicKey: Uint8Array | null) {
    return this.keys.register(keyId, attestation, challenge, devPublicKey);
  }

  authenticate(clientData: Uint8Array, assertion: Uint8Array) {
    return this.keys.authenticate(clientData, assertion);
  }
}

/** APNs の JWT を作る、ただ1つの箱（名前 "apns"）。作った JWT と時刻を保存し、眠って起きても同じものを渡す。 */
export class TokenObject extends DurableObject<Env> {
  private readonly cache: TokenCache;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.cache = new TokenCache({ keyId: env.APNS_KEY_ID, teamId: env.APNS_TEAM_ID, privateKey: env.APNS_PRIVATE_KEY });
  }

  async issued(now: number): Promise<{ token: string; issuedAt: number }> {
    const saved = await this.ctx.storage.get<{ token: string; issuedAt: number }>("jwt");
    if (saved && now - saved.issuedAt < JWT_LIFETIME_MS) return saved;
    const fresh = await this.cache.issued(now);
    await this.ctx.storage.put("jwt", fresh);
    return fresh;
  }
}

/** 箱が使う JWT。同じ isolate の中では手元に持ち、期限が来たら TokenObject に聞く（全部の箱で同じ JWT になる）。 */
let sharedJWT: { token: string; issuedAt: number } | undefined;

class SharedTokens implements TokenSource {
  constructor(private readonly env: Env) {}

  async token(now: number): Promise<string> {
    if (!sharedJWT || now - sharedJWT.issuedAt >= JWT_LIFETIME_MS) {
      sharedJWT = await this.env.TOKENS.get(this.env.TOKENS.idFromName("apns")).issued(now);
    }
    return sharedJWT.token;
  }
}

export class InboxObject extends DurableObject<Env> {
  private readonly inbox: Inbox;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    const config = {
      host: env.APNS_HOST,
      topic: env.APNS_TOPIC,
      keyId: env.APNS_KEY_ID,
      teamId: env.APNS_TEAM_ID,
      privateKey: env.APNS_PRIVATE_KEY,
    };
    this.inbox = new Inbox(ctx.storage, new APNs(config, fetch, Date.now, new SharedTokens(env)));
  }

  register(owner: string, tokens: Tokens, alerts: boolean, allowed: string[]) {
    return this.inbox.register(owner, tokens, alerts, allowed);
  }

  unregister() {
    return this.inbox.unregister();
  }

  notify(sender: string, message: Message) {
    return this.inbox.notify(sender, message);
  }

  schedule(sender: string, message: Message, at: number) {
    return this.inbox.schedule(sender, message, at);
  }

  unschedule(sender: string, group: string, record: string) {
    return this.inbox.unschedule(sender, group, record);
  }

  async alarm() {
    await this.inbox.alarm();
  }
}
