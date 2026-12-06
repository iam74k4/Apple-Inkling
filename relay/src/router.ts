// 中継の窓口（要件 T-14）。Durable Object の呼び先は deps で受け取り、テストでは手元の箱で代わりにする。
//
//   POST   /attest/challenge  鍵の登録の前に、challenge（中継が署名した、期限つきの値）をもらう
//   POST   /attest            App Attest の証明で鍵を登録する（開発用の中継だけ、ソフトの鍵も受け付ける。T-15）
//   PUT    /inbox             受け取る側の登録：トークンと「受け取ってよい相手」（T-31）
//   DELETE /inbox             受け取る側の取り消し（解除）
//   POST   /notify            知らせを頼む（T-7・T-16）
//   POST   /schedule          時刻指定の投函の予約（T-38）
//   DELETE /schedule          予約の取り消し（T-38）
//   GET    /live              常時接続（T-36）。今回は作らない（入口だけ）
//
// /attest のほかは、App Attest のアサーションで、どの鍵の頼みかを確かめる。
// アサーションの clientData は「メソッド パス\n本文」。窓口や本文を差し替えた頼みを通さないように。
//
// 回数の上限は2つ（レビューの 1・5）。
// - 鍵ごと（device.ts）：署名が通った頼みだけを数える。ほかの人が鍵の ID を名乗っても減らない
// - IP ごと（ここ）：確かめの要らない窓口（/attest/challenge・/attest）と、確かめに落ちた頼みを数える

import type { AuthResult, RegisterResult } from "./device";
import type { NotifyResult, ScheduleResult } from "./inbox";
import type { Tokens } from "./apns";
import { fromBase64, utf8 } from "./bytes";
import { logEvent } from "./log";
import { Message, parseMessage } from "./message";

export interface DeviceAPI {
  register(keyId: string, attestation: Uint8Array | null, challenge: Uint8Array | null, devPublicKey: Uint8Array | null): Promise<RegisterResult>;
  authenticate(clientData: Uint8Array, assertion: Uint8Array): Promise<AuthResult>;
}

export interface InboxAPI {
  register(owner: string, tokens: Tokens, alerts: boolean, allowed: string[]): Promise<void>;
  unregister(): Promise<void>;
  notify(sender: string, message: Message): Promise<NotifyResult>;
  schedule(sender: string, message: Message, at: number): Promise<ScheduleResult>;
  unschedule(sender: string, group: string, record: string): Promise<boolean>;
}

/** IP ごとの上限の種類。open は確かめの要らない窓口、failed は確かめに落ちた頼み。 */
export type LimitKind = "open" | "failed";

export interface Deps {
  device(keyId: string): DeviceAPI;
  inbox(keyId: string): InboxAPI;
  /** challenge を作る・確かめる（challenge.ts）。中継の秘密が無ければ null（challenge を出せない）。 */
  challenges(): Promise<ChallengeAPI | null>;
  /** IP ごとの上限から1回分を使う。使い切っていれば false。 */
  limit(kind: LimitKind, ip: string): Promise<boolean>;
}

export interface ChallengeAPI {
  issue(keyId: string): Promise<string>;
  verify(keyId: string, value: string): Promise<Uint8Array | null>;
}

/** 本文の上限。知らせはどれも小さい。 */
const MAX_BODY = 8 * 1024;
/**
 * 鍵の登録（POST /attest）の本文の上限。本物の App Attest の証明は、レシートと証明書2枚を含み、
 * 本番で 5KB を超えた例がある（base64 で 7KB ほど）。8KB では余裕が無いので、この窓口だけ広げる（レビューの 3）。
 */
const MAX_ATTEST_BODY = 48 * 1024;
/** 証明（base64）の長さの上限。 */
const MAX_ATTESTATION = 32 * 1024;
/** 一度に送れる相手の端末の数（グループの 8 人と、その複数の端末）。 */
const MAX_RECIPIENTS = 32;
/** App Attest の鍵の ID は、公開鍵の SHA-256（32 バイト）の base64。 */
const KEY_ID = /^[A-Za-z0-9+/]{43}=$/;
const TOKEN = /^[0-9a-fA-F]{32,256}$/;

export async function handle(request: Request, deps: Deps): Promise<Response> {
  const url = new URL(request.url);
  const route = `${request.method} ${url.pathname}`;
  const body = await readBody(request, route === "POST /attest" ? MAX_ATTEST_BODY : MAX_BODY);
  if (body === null) return json(413, { error: "too-large" });
  const ip = request.headers.get("cf-connecting-ip") ?? "unknown";

  if (route === "GET /live") return json(501, { error: "not-implemented" });

  if (route === "POST /attest/challenge" || route === "POST /attest") {
    if (!(await deps.limit("open", ip))) return json(429, { error: "limited" });
    const input = parseJSON(body);
    const keyId = input?.keyId;
    if (typeof keyId !== "string" || !KEY_ID.test(keyId)) return json(400, { error: "bad-key" });
    const challenges = await deps.challenges();
    if (route === "POST /attest/challenge") {
      // 箱には書かない（challenge.ts）。
      if (!challenges) return json(503, { error: "no-secret" });
      return json(200, { challenge: await challenges.issue(keyId) });
    }
    const attestation = decode(input?.attestation, MAX_ATTESTATION);
    const devPublicKey = decode(input?.devPublicKey);
    if (!attestation && !devPublicKey) return json(400, { error: "bad-request" });
    let challenge: Uint8Array | null = null;
    if (attestation) {
      challenge = typeof input?.challenge === "string" && challenges ? await challenges.verify(keyId, input.challenge) : null;
      if (!challenge) return json(400, { result: "no-challenge" });
    }
    const result = await deps.device(keyId).register(keyId, attestation, challenge, devPublicKey);
    logEvent("attest", { result });
    return json(REGISTER_STATUS[result], { result });
  }

  // ここからは、鍵の持ち主の頼みかを確かめる。
  const keyId = request.headers.get("x-inkling-key") ?? "";
  const assertion = decode(request.headers.get("x-inkling-assertion"));
  if (!KEY_ID.test(keyId) || !assertion) return json(401, { error: "unauthenticated" });
  const known = ["PUT /inbox", "DELETE /inbox", "POST /notify", "POST /schedule", "DELETE /schedule"];
  if (!known.includes(route)) return json(404, { error: "not-found" });
  const auth = await deps.device(keyId).authenticate(utf8(`${route}\n${body}`), assertion);
  if (auth === "limited") return json(429, { error: auth });
  if (auth !== "ok") {
    // 確かめに落ちた頼みは、IP ごとに数える（鍵ごとの上限は、鍵の持ち主の分なので減らさない）。
    if (!(await deps.limit("failed", ip))) return json(429, { error: "limited" });
    // stale（カウンタが進んでいない）は、アプリが作り直して送り直せる（レビューの 8）。
    return json(401, { error: auth });
  }

  const input = body.length > 0 ? parseJSON(body) : {};
  if (!input) return json(400, { error: "bad-json" });

  switch (route) {
    case "PUT /inbox": {
      const { deviceToken, widgetToken, alerts, allowed } = input;
      if (typeof deviceToken !== "string" || !TOKEN.test(deviceToken)) return json(400, { error: "bad-token" });
      if (widgetToken !== undefined && widgetToken !== null && (typeof widgetToken !== "string" || !TOKEN.test(widgetToken))) {
        return json(400, { error: "bad-token" });
      }
      const senders = keyList(allowed);
      if (!senders) return json(400, { error: "bad-allowed" });
      const tokens: Tokens = { device: deviceToken.toLowerCase() };
      if (typeof widgetToken === "string") tokens.widget = widgetToken.toLowerCase();
      await deps.inbox(keyId).register(keyId, tokens, alerts !== false, senders);
      return json(200, { result: "registered" });
    }
    case "DELETE /inbox": {
      await deps.inbox(keyId).unregister();
      return json(200, { result: "removed" });
    }
    case "POST /notify": {
      const recipients = keyList(input.to);
      const message = parseMessage(input);
      if (!recipients || recipients.length === 0 || !message) return json(400, { error: "bad-request" });
      const results: Record<string, NotifyResult> = {};
      await Promise.all(
        recipients.map(async (to) => {
          results[to] = await deps.inbox(to).notify(keyId, message);
        }),
      );
      return json(202, { results });
    }
    case "POST /schedule": {
      const recipients = keyList(input.to);
      const message = parseMessage({ ...input, kind: "post" });
      const at = input.at;
      if (!recipients || recipients.length === 0 || !message || typeof at !== "number" || !Number.isFinite(at)) {
        return json(400, { error: "bad-request" });
      }
      const results: Record<string, ScheduleResult> = {};
      await Promise.all(
        recipients.map(async (to) => {
          results[to] = await deps.inbox(to).schedule(keyId, message, at);
        }),
      );
      return json(202, { results });
    }
    case "DELETE /schedule": {
      const recipients = keyList(input.to);
      const message = parseMessage({ ...input, kind: "post" });
      if (!recipients || recipients.length === 0 || !message) return json(400, { error: "bad-request" });
      const results: Record<string, boolean> = {};
      await Promise.all(
        recipients.map(async (to) => {
          results[to] = await deps.inbox(to).unschedule(keyId, message.group, message.record);
        }),
      );
      return json(200, { results });
    }
  }
  return json(404, { error: "not-found" });
}

const REGISTER_STATUS: Record<RegisterResult, number> = {
  registered: 201,
  exists: 200,
  conflict: 409,
  invalid: 400,
  "no-challenge": 400,
  "dev-not-allowed": 403,
};

async function readBody(request: Request, limit: number): Promise<string | null> {
  if (request.method === "GET") return "";
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.length > limit) return null;
  return new TextDecoder().decode(bytes);
}

function parseJSON(text: string): Record<string, unknown> | null {
  try {
    const value: unknown = JSON.parse(text);
    return typeof value === "object" && value !== null && !Array.isArray(value) ? (value as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

function decode(value: unknown, limit = 16 * 1024): Uint8Array | null {
  if (typeof value !== "string" || value.length === 0 || value.length > limit) return null;
  try {
    return fromBase64(value);
  } catch {
    return null;
  }
}

function keyList(value: unknown): string[] | null {
  if (!Array.isArray(value) || value.length > MAX_RECIPIENTS) return null;
  if (!value.every((item) => typeof item === "string" && KEY_ID.test(item))) return null;
  return [...new Set(value as string[])];
}

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}
