// 受け取る人ごとの箱（Durable Object の中身。要件 T-16・T-17・T-31・T-38）。
// 持つのは、受け取る人のトークンと「受け取ってよい相手（App Attest の鍵の ID）」の対応、
// 30 秒のまとめの窓、時刻指定の予約（届け先・時刻・記録の ID。届けたら消す）だけ。一枚の中身・名前は持たない。

import { isDeadToken, PushSender, pushesFor, Tokens } from "./apns";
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
  tokens: Tokens;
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

interface Window {
  until: number;
  pending?: Envelope;
}

interface Scheduled extends Envelope {
  at: number;
}

export type NotifyResult = "sent" | "queued" | "unknown" | "forbidden";
export type ScheduleResult = NotifyResult | "scheduled" | "full" | "too-far";

const REGISTRATION = "registration";
const WINDOW = "window";
const SCHEDULE_PREFIX = "schedule:";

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
    const now = this.clock();
    const window = await this.store.get<Window>(WINDOW);
    if (window && now < window.until) {
      // 窓の中：最後の1回だけを残し、窓の終わりに送る。
      await this.store.put<Window>(WINDOW, { until: window.until, pending: { sender, message } });
      await this.updateAlarm();
      this.log("notify.queued", { kind: message.kind });
      return "queued";
    }
    // 窓の外：すぐ送り、ここから 30 秒の窓を開く。送る前に窓を書いておく（送っている間に来た頼みが、窓を見られるように）。
    await this.store.put<Window>(WINDOW, { until: now + COALESCE_MS });
    await this.updateAlarm();
    await this.deliver(registration, message);
    return "sent";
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
    const key = scheduleKey(message.group, message.record);
    const existing = await this.store.list<Scheduled>({ prefix: SCHEDULE_PREFIX });
    if (!existing.has(key) && existing.size >= MAX_SCHEDULED) return "full";
    await this.store.put<Scheduled>(key, { sender, message, at });
    await this.updateAlarm();
    this.log("schedule.add", { count: existing.size + (existing.has(key) ? 0 : 1) });
    return "scheduled";
  }

  /** 取り消した一枚の予約を消す。予約した本人だけが消せる。 */
  async unschedule(sender: string, group: string, record: string): Promise<boolean> {
    const key = scheduleKey(group, record);
    const scheduled = await this.store.get<Scheduled>(key);
    if (!scheduled || scheduled.sender !== sender) return false;
    await this.store.delete(key);
    await this.updateAlarm();
    this.log("schedule.remove");
    return true;
  }

  // MARK: alarm（窓の終わりと、予約の時刻）

  async alarm(): Promise<void> {
    const now = this.clock();
    const window = await this.store.get<Window>(WINDOW);
    if (window?.pending && now >= window.until) {
      const registration = await this.registration();
      // 送ったので、ここから次の窓を開く（続けて頼まれても、30 秒に1回より多くは送らない）。
      await this.store.put<Window>(WINDOW, { until: now + COALESCE_MS });
      if (registration?.allowed.includes(window.pending.sender)) {
        await this.deliver(registration, window.pending.message);
      }
    }
    const due = [...(await this.store.list<Scheduled>({ prefix: SCHEDULE_PREFIX })).entries()]
      .filter(([, item]) => item.at <= now)
      .sort(([, a], [, b]) => a.at - b.at);
    for (const [key, item] of due) {
      await this.store.delete(key);
      // 予約したあとで解除されていれば、届けない（notify が受け取ってよい相手かを見る）。
      await this.notify(item.sender, item.message);
    }
    await this.updateAlarm();
  }

  private async updateAlarm(): Promise<void> {
    const window = await this.store.get<Window>(WINDOW);
    const times = [...(await this.store.list<Scheduled>({ prefix: SCHEDULE_PREFIX })).values()].map((item) => item.at);
    if (window?.pending) times.push(window.until);
    if (times.length === 0) {
      await this.store.deleteAlarm();
    } else {
      await this.store.setAlarm(Math.min(...times));
    }
  }

  // MARK: APNs に送る

  private async deliver(registration: Registration, message: Message): Promise<void> {
    for (const push of pushesFor(message, registration.tokens, registration.alerts)) {
      let result;
      try {
        result = await this.sender.send(push);
      } catch (error) {
        this.log("apns.error", { type: push.type, error: error instanceof Error ? error.name : "unknown" });
        continue;
      }
      this.log("apns.sent", { type: push.type, kind: message.kind, status: result.status, reason: result.reason });
      if (!isDeadToken(result)) continue;
      if (push.type === "widgets") {
        // ウィジェットを外した：ウィジェットのトークンだけを捨てる。
        const current = await this.registration();
        if (current?.tokens.widget === push.token) {
          await this.store.put<Registration>(REGISTRATION, { ...current, tokens: { device: current.tokens.device } });
        }
      } else {
        // アプリを消した・入れ直した：箱ごと捨てる。入れ直したアプリは、新しい鍵で登録し直す。
        await this.unregister();
        return;
      }
    }
  }
}

function scheduleKey(group: string, record: string): string {
  return `${SCHEDULE_PREFIX}${group}:${record}`;
}
