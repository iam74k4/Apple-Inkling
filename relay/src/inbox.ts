// 受け取る人ごとの箱（Durable Object の中身。要件 T-16・T-17・T-31・T-38）。
// 持つのは、受け取る人のトークンと「受け取ってよい相手（App Attest の鍵の ID）」の対応、
// 30 秒のまとめの窓、時刻指定の予約（届け先・時刻・記録の ID。届けたら消す）、送り直しの控えだけ。一枚の中身・名前は持たない。

import { isDeadToken, Push, PushSender, pushesFor, Tokens } from "./apns";
import { logEvent } from "./log";
import { Message } from "./message";

/** R-4：最初の1回はすぐ送り、そのあと 30 秒の間に続いたものは、最後の1回だけを窓の終わりに送る。 */
export const COALESCE_MS = 30_000;
/** 1つの箱に置ける予約の数。 */
export const MAX_SCHEDULED = 50;
/** どこまで先の時刻を予約できるか（「明日の朝」と「時刻を指定」に足りる長さ）。 */
export const MAX_SCHEDULE_AHEAD_MS = 8 * 24 * 60 * 60 * 1000;
/** グループの人数の上限（G-2 の 8 人）に、複数の端末の分を足した数。 */
export const MAX_ALLOWED = 32;
/** APNs が混んでいた・届かなかったときに送り直すまでの間（回数もこれで決まる。レビューの 6）。 */
export const RETRY_DELAYS_MS = [10_000, 60_000, 5 * 60_000];
/** トークンが使えなくなってから、登録し直しを待つ長さ。過ぎたら箱を消す（レビューの 7）。 */
export const TOKEN_GRACE_MS = 30 * 24 * 60 * 60 * 1000;
/** トークンが無い間に時刻が来た予約を、登録し直したあとで届ける長さ。これより古い予約は、届けずに捨てる。 */
export const STALE_SCHEDULE_MS = 24 * 60 * 60 * 1000;

/** Durable Object の storage のうち、ここで使うところ。テストでは手元の Map で代わりにする。 */
export interface Store {
  get<T>(key: string): Promise<T | undefined>;
  put<T>(key: string, value: T): Promise<void>;
  delete(key: string): Promise<boolean>;
  list<T>(options: { prefix: string }): Promise<Map<string, T>>;
  deleteAll(): Promise<void>;
  setAlarm(scheduledTime: number): Promise<void>;
  deleteAlarm(): Promise<void>;
}

export interface Registration {
  /** 箱の持ち主（受け取る人の App Attest の鍵の ID）。 */
  owner: string;
  /** APNs が「もう使えない」と返したトークンは捨てる。登録し直すまで無い（レビューの 7）。 */
  tokens?: Tokens;
  /** トークンを捨てた時刻。TOKEN_GRACE_MS のうちに登録し直されなければ、箱を消す。 */
  tokenLostAt?: number;
  /** 通知を出すか（要件 F-4）。切っていれば、アプリを起こすプッシュとウィジェットだけを送る。 */
  alerts: boolean;
  /** 受け取ってよい相手の鍵の ID（要件 T-31）。 */
  allowed: string[];
  updatedAt: number;
}

interface Envelope {
  sender: string;
  message: Message;
}

/**
 * まとめの窓。窓の中では、同じ送り主の同じ用件（投函どうし・スタンプどうし）だけを、最後の1つにまとめる（レビューの 2）。
 * 取り消しと解除は窓に関係なくすぐ送る（後の投函に上書きされて、取り消しが届かないことのないように）。
 */
interface Window {
  until: number;
  pending: Record<string, Envelope>;
}

interface Scheduled extends Envelope {
  at: number;
}

/** 送り直しの控え。届かなかった先（端末かウィジェットか）だけを、そのときの登録で送り直す。 */
type Target = "device" | "widget";
interface Retry extends Envelope {
  at: number;
  attempt: number;
  targets: Target[];
}

/**
 * sent：APNs が受け取った。queued：窓の終わりに送る。retrying：APNs が混んでいた・届かなかったので、少し後に送り直す。
 * undeliverable：受け取る人のトークンが無い（アプリを消した・入れ直したなど）。unknown：箱が無い。forbidden：受け取ってよい相手ではない。
 */
export type NotifyResult = "sent" | "queued" | "retrying" | "undeliverable" | "unknown" | "forbidden";
export type ScheduleResult = NotifyResult | "scheduled" | "full" | "too-far";

const REGISTRATION = "registration";
const WINDOW = "window";
const SCHEDULE_PREFIX = "schedule:";
const RETRY_PREFIX = "retry:";

export class Inbox {
  constructor(
    private readonly store: Store,
    private readonly sender: PushSender,
    private readonly clock: () => number = Date.now,
    private readonly log: typeof logEvent = logEvent,
  ) {}

  // MARK: 受け取る側の登録（PUT /inbox・DELETE /inbox）

  async register(owner: string, tokens: Tokens, alerts: boolean, allowed: string[]): Promise<void> {
    const registration: Registration = {
      owner,
      tokens,
      alerts,
      allowed: [...new Set(allowed)].filter((id) => id !== owner),
      updatedAt: this.clock(),
    };
    await this.store.put(REGISTRATION, registration);
    // トークンが無い間に時刻が来た予約があれば、ここから届ける。
    await this.updateAlarm();
    this.log("inbox.register", { allowed: registration.allowed.length, widget: tokens.widget !== undefined, alerts });
  }

  /** 解除のときに取り消す。予約もまとめて消す（もう届けない）。 */
  async unregister(): Promise<void> {
    await this.store.deleteAll();
    await this.store.deleteAlarm();
    this.log("inbox.unregister");
  }

  async registration(): Promise<Registration | undefined> {
    return this.store.get<Registration>(REGISTRATION);
  }

  // MARK: 知らせ（POST /notify）

  async notify(sender: string, message: Message): Promise<NotifyResult> {
    const registration = await this.registration();
    if (!registration) return "unknown";
    if (!registration.allowed.includes(sender)) {
      this.log("notify.forbidden", { kind: message.kind });
      return "forbidden";
    }
    // トークンが無い（APNs が使えないと返した）間は、積まずに返す。登録し直すまで送れない。
    if (!registration.tokens) return "undeliverable";
    if (message.kind === "delete" || message.kind === "unpair") {
      // 取り消し・解除は、窓に関係なくすぐ送る。待っている知らせのうち、もう要らないものは捨てる。
      await this.dropObsolete(sender, message);
      return this.deliver(registration, { sender, message });
    }
    const now = this.clock();
    const window = await this.store.get<Window>(WINDOW);
    if (window && now < window.until) {
      // 窓の中：同じ送り主の同じ用件は、最後の1つだけを残し、窓の終わりに送る。
      window.pending[pendingKey(sender, message)] = { sender, message };
      await this.store.put<Window>(WINDOW, window);
      await this.updateAlarm();
      this.log("notify.queued", { kind: message.kind });
      return "queued";
    }
    // 窓の外：すぐ送り、ここから 30 秒の窓を開く。送る前に窓を書いておく（送っている間に来た頼みが、窓を見られるように）。
    await this.store.put<Window>(WINDOW, { until: now + COALESCE_MS, pending: {} });
    await this.updateAlarm();
    return this.deliver(registration, { sender, message });
  }

  /** 取り消した一枚の投函、解除したグループの知らせと予約を、窓と送り直しの控えから捨てる。 */
  private async dropObsolete(sender: string, message: Message): Promise<void> {
    const obsolete = (item: Envelope) =>
      item.sender === sender &&
      item.message.group === message.group &&
      (message.kind === "unpair" || (item.message.kind === "post" && item.message.record === message.record));
    const window = await this.store.get<Window>(WINDOW);
    if (window) {
      const kept = Object.fromEntries(Object.entries(window.pending).filter(([, item]) => !obsolete(item)));
      if (Object.keys(kept).length !== Object.keys(window.pending).length) {
        await this.store.put<Window>(WINDOW, { ...window, pending: kept });
      }
    }
    for (const prefix of [RETRY_PREFIX, ...(message.kind === "unpair" ? [SCHEDULE_PREFIX] : [])]) {
      for (const [key, item] of await this.store.list<Envelope>({ prefix })) {
        if (obsolete(item)) await this.store.delete(key);
      }
    }
    await this.updateAlarm();
  }

  // MARK: 時刻指定（POST /schedule・DELETE /schedule。要件 T-38）

  async schedule(sender: string, message: Message, at: number): Promise<ScheduleResult> {
    const registration = await this.registration();
    if (!registration) return "unknown";
    if (!registration.allowed.includes(sender)) return "forbidden";
    const now = this.clock();
    // もう時刻が来ているなら、ふだんの投函と同じに送る。
    if (at <= now + 1000) return this.notify(sender, message);
    if (at > now + MAX_SCHEDULE_AHEAD_MS) return "too-far";
    // 鍵に送り主を入れる。同じグループの別の人が同じ記録の名前で予約しても、ほかの人の予約は置き換わらない（レビューの 10）。
    const key = scheduleKey(sender, message.group, message.record);
    const existing = await this.store.list<Scheduled>({ prefix: SCHEDULE_PREFIX });
    if (!existing.has(key) && existing.size >= MAX_SCHEDULED) return "full";
    await this.store.put<Scheduled>(key, { sender, message, at });
    await this.updateAlarm();
    this.log("schedule.add", { count: existing.size + (existing.has(key) ? 0 : 1) });
    return "scheduled";
  }

  /** 取り消した一枚の予約を消す。予約した本人だけが消せる（鍵に送り主が入っている）。 */
  async unschedule(sender: string, group: string, record: string): Promise<boolean> {
    const removed = await this.store.delete(scheduleKey(sender, group, record));
    if (!removed) return false;
    await this.updateAlarm();
    this.log("schedule.remove");
    return true;
  }

  // MARK: alarm（窓の終わり・予約の時刻・送り直し・使われなくなった箱の片づけ）

  async alarm(): Promise<void> {
    const now = this.clock();
    const registration = await this.registration();
    if (!registration) return;

    // トークンを捨ててから長く登録し直されなかった箱は、まるごと消す。
    if (!registration.tokens && registration.tokenLostAt !== undefined && now >= registration.tokenLostAt + TOKEN_GRACE_MS) {
      await this.unregister();
      return;
    }

    const window = await this.store.get<Window>(WINDOW);
    const pending = window ? Object.values(window.pending) : [];
    if (window && pending.length > 0 && now >= window.until) {
      // 送ったので、ここから次の窓を開く（続けて頼まれても、30 秒に1回より多くは送らない）。
      await this.store.put<Window>(WINDOW, { until: now + COALESCE_MS, pending: {} });
      for (const item of pending) {
        if (registration.allowed.includes(item.sender)) await this.deliver(registration, item);
      }
    }

    for (const [key, item] of await this.due<Retry>(RETRY_PREFIX, now)) {
      await this.store.delete(key);
      const current = await this.registration();
      if (current?.allowed.includes(item.sender)) await this.deliver(current, item, item.attempt + 1, item.targets);
    }

    // トークンが無い間は、時刻が来た予約を残しておく（登録し直したら届ける。古すぎるものは捨てる。レビューの 7）。
    for (const [key, item] of await this.due<Scheduled>(SCHEDULE_PREFIX, now)) {
      const current = await this.registration();
      if (!current) break;
      if (!current.tokens && now - item.at < STALE_SCHEDULE_MS) continue;
      await this.store.delete(key);
      // 予約したあとで解除されていれば、届けない（notify が受け取ってよい相手かを見る）。
      if (now - item.at < STALE_SCHEDULE_MS) await this.notify(item.sender, item.message);
    }
    await this.updateAlarm();
  }

  private async due<T extends { at: number }>(prefix: string, now: number): Promise<[string, T][]> {
    return [...(await this.store.list<T>({ prefix })).entries()].filter(([, item]) => item.at <= now).sort(([, a], [, b]) => a.at - b.at);
  }

  private async updateAlarm(): Promise<void> {
    const registration = await this.registration();
    if (!registration) {
      await this.store.deleteAlarm();
      return;
    }
    const times: number[] = [];
    const window = await this.store.get<Window>(WINDOW);
    if (window && Object.keys(window.pending).length > 0) times.push(window.until);
    for (const item of (await this.store.list<Retry>({ prefix: RETRY_PREFIX })).values()) times.push(item.at);
    for (const item of (await this.store.list<Scheduled>({ prefix: SCHEDULE_PREFIX })).values()) {
      // トークンが無い間は、時刻が来た予約で alarm を回し続けない（古すぎて捨てる時刻にだけ起きる）。
      times.push(registration.tokens || item.at > this.clock() ? item.at : item.at + STALE_SCHEDULE_MS);
    }
    if (!registration.tokens && registration.tokenLostAt !== undefined) times.push(registration.tokenLostAt + TOKEN_GRACE_MS);
    if (times.length === 0) {
      await this.store.deleteAlarm();
    } else {
      await this.store.setAlarm(Math.min(...times));
    }
  }

  // MARK: APNs に送る

  /**
   * 知らせを APNs に送る。APNs が混んでいた（429）・具合が悪かった（5xx）・届かなかった（例外）ときは、
   * 少しおいて送り直す（レビューの 6）。もう使えないトークンは捨てる（レビューの 7）。
   */
  private async deliver(registration: Registration, item: Envelope, attempt = 0, only?: Target[]): Promise<NotifyResult> {
    if (!registration.tokens) return "undeliverable";
    const failed: Target[] = [];
    for (const push of pushesFor(item.message, registration.tokens, registration.alerts)) {
      const target: Target = push.type === "widgets" ? "widget" : "device";
      if (only && !only.includes(target)) continue;
      let result;
      try {
        result = await this.sender.send(push);
      } catch (error) {
        this.log("apns.error", { type: push.type, error: error instanceof Error ? error.name : "unknown" });
        failed.push(target);
        continue;
      }
      this.log("apns.sent", { type: push.type, kind: item.message.kind, status: result.status, reason: result.reason });
      if (result.status === 429 || result.status >= 500) {
        failed.push(target);
        continue;
      }
      if (!isDeadToken(result)) continue;
      if (await this.dropToken(push)) return "undeliverable";
    }
    if (failed.length === 0) return "sent";
    if (attempt >= RETRY_DELAYS_MS.length) {
      this.log("apns.gave-up", { kind: item.message.kind });
      return "undeliverable";
    }
    const retry: Retry = { ...item, at: this.clock() + (RETRY_DELAYS_MS[attempt] ?? 0), attempt, targets: failed };
    await this.store.put<Retry>(`${RETRY_PREFIX}${crypto.randomUUID()}`, retry);
    await this.updateAlarm();
    this.log("apns.retry", { kind: item.message.kind, attempt: attempt + 1 });
    return "retrying";
  }

  /**
   * もう使えないトークンを捨てる。端末のトークンなら true（このあとは送れない）。
   * 受け取ってよい相手と予約は残す。同じ鍵で登録し直せば（トークンが変わった、開発用と本番用を取り違えた、など）、そこから届く。
   */
  private async dropToken(push: Push): Promise<boolean> {
    const current = await this.registration();
    if (!current?.tokens) return true;
    if (push.type === "widgets") {
      // ウィジェットを外した：ウィジェットのトークンだけを捨てる。
      if (current.tokens.widget === push.token) {
        await this.store.put<Registration>(REGISTRATION, { ...current, tokens: { device: current.tokens.device } });
      }
      return false;
    }
    if (current.tokens.device !== push.token) return false;
    await this.store.put<Registration>(REGISTRATION, { ...current, tokens: undefined, tokenLostAt: this.clock() });
    await this.updateAlarm();
    this.log("inbox.token-lost");
    return true;
  }
}

function pendingKey(sender: string, message: Message): string {
  return `${message.kind}:${sender}`;
}

function scheduleKey(sender: string, group: string, record: string): string {
  return `${SCHEDULE_PREFIX}${sender}:${group}:${record}`;
}
