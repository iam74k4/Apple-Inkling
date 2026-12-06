// APNs に送る（要件 T-7・T-24）。開発用と本番用は、wrangler の env ごとに APNS_HOST を分ける。
// 用件に合わせて、通知・アプリを裏で起こすプッシュ・ウィジェットのプッシュを送り分ける（要件の表）。

import { buffer, fromBase64, toBase64URL, utf8 } from "./bytes";
import { Message, showsAlert } from "./message";

export type PushType = "alert" | "background" | "widgets";

export interface Push {
  token: string;
  type: PushType;
  payload: unknown;
}

export interface PushResult {
  status: number;
  reason?: string;
}

export interface PushSender {
  send(push: Push): Promise<PushResult>;
}

export interface Tokens {
  /** 通知とアプリを起こすプッシュのトークン（registerForRemoteNotifications）。 */
  device: string;
  /** ウィジェットのプッシュのトークン（WidgetPushHandler）。ウィジェットを置いていなければ無い。 */
  widget?: string;
}

/** 通知を出さないときに、仮の文を出すための既定の文。受け取った端末の通知サービス拡張が、名前つきの文に書き直す（要件 T-8・T-9）。 */
const ALERT_TEXT: Record<"post" | "stamp", string> = {
  post: "絵が届きました",
  stamp: "返事が届きました",
};

/**
 * 1つの知らせを、送るプッシュに分ける。
 * - 投函・スタンプ：通知（通知サービス拡張を起こす）＋ウィジェット
 * - 取り消し・解除：アプリを裏で起こすプッシュ＋ウィジェット（通知は出さない）
 * 受け取る側が通知を切っていれば（要件 F-4）、投函・スタンプも、アプリを起こすプッシュにする。
 */
export function pushesFor(message: Message, tokens: Tokens, alerts: boolean): Push[] {
  const data = { kind: message.kind, group: message.group, record: message.record };
  const pushes: Push[] = [];
  if (alerts && showsAlert(message.kind)) {
    pushes.push({
      token: tokens.device,
      type: "alert",
      payload: {
        aps: {
          alert: { title: "Inkling", body: ALERT_TEXT[message.kind as "post" | "stamp"] },
          sound: "default",
          "mutable-content": 1,
          "thread-id": message.group,
        },
        inkling: data,
      },
    });
  } else {
    pushes.push({ token: tokens.device, type: "background", payload: { aps: { "content-available": 1 }, inkling: data } });
  }
  if (tokens.widget) {
    pushes.push({ token: tokens.widget, type: "widgets", payload: { aps: { "content-changed": true } } });
  }
  return pushes;
}

export interface APNsConfig {
  /** api.sandbox.push.apple.com（開発用）か api.push.apple.com（本番）。 */
  host: string;
  /** アプリのバンドル ID。 */
  topic: string;
  keyId: string;
  teamId: string;
  /** APNs の鍵（.p8 の中身。wrangler secret で入れる）。 */
  privateKey: string;
}

/** プッシュの種類ごとの APNs の見出し。 */
export function headersFor(push: Push, topic: string, now: number): Record<string, string> {
  switch (push.type) {
    case "alert":
      return {
        "apns-push-type": "alert",
        "apns-topic": topic,
        "apns-priority": "10",
        // 端末が圏外でも、1日は預かってもらう。
        "apns-expiration": String(Math.floor(now / 1000) + 24 * 60 * 60),
      };
    case "background":
      // アプリを起こすプッシュは、優先度 5 でなければならない。
      return { "apns-push-type": "background", "apns-topic": topic, "apns-priority": "5" };
    case "widgets":
      return { "apns-push-type": "widgets", "apns-topic": `${topic}.push-type.widgets`, "apns-priority": "10" };
  }
}

/** APNs の認証の JWT を渡すもの。 */
export interface TokenSource {
  token(now: number): Promise<string>;
}

/** JWT を作り直すまでの長さ。APNs は 20〜60 分ごとに作り直すよう求める。 */
export const JWT_LIFETIME_MS = 50 * 60 * 1000;

/**
 * JWT を1つ作り、50 分使い回す。index.ts は、これを1つの Durable Object（TokenObject）に置き、全部の箱で同じ JWT を使う。
 * 箱ごとに作ると、箱が眠って起きるたびに新しい JWT になり、APNs が 429 TooManyProviderTokenUpdates を返すおそれがあるため
 * （同じ接続で 20 分より短い間隔で新しい JWT を使うと返る。Cloudflare が箱をまたいで接続を使い回すかは分からない。レビューの 4）。
 */
export class TokenCache implements TokenSource {
  private jwt?: { token: string; issuedAt: number };

  constructor(private readonly config: Pick<APNsConfig, "keyId" | "teamId" | "privateKey">) {}

  async token(now: number): Promise<string> {
    return (await this.issued(now)).token;
  }

  /** いまの JWT と、作った時刻。 */
  async issued(now: number): Promise<{ token: string; issuedAt: number }> {
    if (this.jwt && now - this.jwt.issuedAt < JWT_LIFETIME_MS) return this.jwt;
    this.jwt = { token: await signJWT(this.config, now), issuedAt: now };
    return this.jwt;
  }
}

export class APNs implements PushSender {
  constructor(
    private readonly config: APNsConfig,
    private readonly fetcher: typeof fetch = fetch,
    private readonly clock: () => number = Date.now,
    private readonly tokens: TokenSource = new TokenCache(config),
  ) {}

  async send(push: Push): Promise<PushResult> {
    const now = this.clock();
    const response = await this.fetcher(`https://${this.config.host}/3/device/${push.token}`, {
      method: "POST",
      headers: {
        authorization: `bearer ${await this.tokens.token(now)}`,
        "content-type": "application/json",
        ...headersFor(push, this.config.topic, now),
      },
      body: JSON.stringify(push.payload),
    });
    if (response.ok) return { status: response.status };
    let reason: string | undefined;
    try {
      reason = ((await response.json()) as { reason?: string }).reason;
    } catch {
      reason = undefined;
    }
    return { status: response.status, reason };
  }

}

export async function signJWT(config: Pick<APNsConfig, "keyId" | "teamId" | "privateKey">, now: number): Promise<string> {
  const header = toBase64URL(utf8(JSON.stringify({ alg: "ES256", kid: config.keyId })));
  const claims = toBase64URL(utf8(JSON.stringify({ iss: config.teamId, iat: Math.floor(now / 1000) })));
  const key = await crypto.subtle.importKey("pkcs8", buffer(pemBody(config.privateKey)), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, buffer(utf8(`${header}.${claims}`))));
  return `${header}.${claims}.${toBase64URL(signature)}`;
}

function pemBody(pem: string): Uint8Array {
  return fromBase64(pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, ""));
}

/** そのトークンがもう使えないという返事か（アプリを消した・入れ直した、など）。 */
export function isDeadToken(result: PushResult): boolean {
  return result.status === 410 || (result.status === 400 && (result.reason === "BadDeviceToken" || result.reason === "DeviceTokenNotForTopic"));
}
