// 中継の入り口（Cloudflare Workers。要件 T-14）。
// 送る人の鍵ごとの箱（DeviceObject）と、受け取る人ごとの箱（InboxObject）を Durable Objects で持つ。

import { DurableObject } from "cloudflare:workers";
import { APNs } from "./apns";
import { APPLE_APP_ATTEST_ROOT, AttestEnvironment } from "./attest";
import { DeviceConfig, DeviceKeys } from "./device";
import { Inbox } from "./inbox";
import { Message } from "./message";
import { Tokens } from "./apns";
import { handle } from "./router";

export interface Env {
  DEVICES: DurableObjectNamespace<DeviceObject>;
  INBOXES: DurableObjectNamespace<InboxObject>;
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
  /** APNs の鍵（.p8）。wrangler secret put APNS_PRIVATE_KEY で入れる。リポジトリには置かない。 */
  APNS_PRIVATE_KEY: string;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return handle(request, {
      device: (keyId) => env.DEVICES.get(env.DEVICES.idFromName(keyId)),
      inbox: (keyId) => env.INBOXES.get(env.INBOXES.idFromName(keyId)),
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

  challenge() {
    return this.keys.challenge();
  }

  register(keyId: string, attestation: Uint8Array | null, devPublicKey: Uint8Array | null) {
    return this.keys.register(keyId, attestation, devPublicKey);
  }

  authenticate(clientData: Uint8Array, assertion: Uint8Array) {
    return this.keys.authenticate(clientData, assertion);
  }
}

export class InboxObject extends DurableObject<Env> {
  private readonly inbox: Inbox;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    const apns = new APNs({
      host: env.APNS_HOST,
      topic: env.APNS_TOPIC,
      keyId: env.APNS_KEY_ID,
      teamId: env.APNS_TEAM_ID,
      privateKey: env.APNS_PRIVATE_KEY,
    });
    this.inbox = new Inbox(ctx.storage, apns);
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
