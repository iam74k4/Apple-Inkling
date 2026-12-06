// 受け取る人の箱：30 秒のまとめ（R-4・T-16）、受け取ってよい相手（T-31）、用件ごとの送り分け（T-7）、時刻指定（T-38）。
import { beforeEach, describe, expect, it } from "vitest";
import type { Push, PushResult, PushSender } from "../src/apns";
import { COALESCE_MS, Inbox, MAX_SCHEDULE_AHEAD_MS, MAX_SCHEDULED, RETRY_DELAYS_MS, STALE_SCHEDULE_MS, TOKEN_GRACE_MS } from "../src/inbox";
import type { Message } from "../src/message";
import { Clock, MemoryStore } from "./helpers/memory-store";

const OWNER = "B".repeat(43) + "=";
const PARTNER = "A".repeat(43) + "=";
const STRANGER = "C".repeat(43) + "=";
const GROUP = "6F1C2A3B-0000-4000-8000-000000000001";
const DEVICE = "d".repeat(64);
const WIDGET = "e".repeat(64);

class FakeAPNs implements PushSender {
  sent: Push[] = [];
  reply: (push: Push) => PushResult = () => ({ status: 200 });
  async send(push: Push): Promise<PushResult> {
    this.sent.push(push);
    return this.reply(push);
  }
  types() {
    return this.sent.map((push) => push.type);
  }
  records() {
    return this.sent.filter((push) => push.type !== "widgets").map((push) => (push.payload as { inkling: Message }).inkling.record);
  }
}

const post = (record: string): Message => ({ kind: "post", group: GROUP, record });
const stamp = (record: string): Message => ({ kind: "stamp", group: GROUP, record });
const remove = (record: string): Message => ({ kind: "delete", group: GROUP, record });
const silent = () => {};

let store: MemoryStore;
let apns: FakeAPNs;
let clock: Clock;
let inbox: Inbox;

beforeEach(async () => {
  store = new MemoryStore();
  apns = new FakeAPNs();
  clock = new Clock();
  inbox = new Inbox(store, apns, clock.read, silent);
  await inbox.register(OWNER, { device: DEVICE, widget: WIDGET }, true, [PARTNER]);
});

/** alarm の時刻になったら alarm を動かす（Durable Object の代わり）。 */
async function runUntil(time: number) {
  while (store.alarm !== null && store.alarm <= time) {
    clock.now = Math.max(clock.now, store.alarm);
    await inbox.alarm();
  }
  clock.now = time;
}

describe("30 秒のまとめ（R-4）", () => {
  it("最初の1回は待たずにすぐ送る", async () => {
    expect(await inbox.notify(PARTNER, post("one"))).toBe("sent");
    expect(apns.types()).toEqual(["alert", "widgets"]);
    // 送るものが残っていなければ、alarm は置かない。
    expect(store.alarm).toBeNull();
  });

  it("30 秒の間に続いたものは、最後の1回だけを窓の終わりに送る", async () => {
    const start = clock.now;
    await inbox.notify(PARTNER, post("one"));
    clock.advance(5_000);
    expect(await inbox.notify(PARTNER, post("two"))).toBe("queued");
    clock.advance(5_000);
    expect(await inbox.notify(PARTNER, post("three"))).toBe("queued");
    expect(apns.records()).toEqual(["one"]);
    expect(store.alarm).toBe(start + COALESCE_MS);

    await runUntil(start + COALESCE_MS);
    expect(apns.records()).toEqual(["one", "three"]);
  });

  it("窓が過ぎてからの頼みは、またすぐ送る", async () => {
    await inbox.notify(PARTNER, post("one"));
    clock.advance(COALESCE_MS + 1);
    expect(await inbox.notify(PARTNER, post("two"))).toBe("sent");
    expect(apns.records()).toEqual(["one", "two"]);
  });

  it("まとめて送ったあとも、続けて頼まれれば 30 秒に1回より多くは送らない", async () => {
    const start = clock.now;
    await inbox.notify(PARTNER, post("one"));
    clock.advance(1_000);
    await inbox.notify(PARTNER, post("two"));
    await runUntil(start + COALESCE_MS);
    clock.advance(1_000);
    expect(await inbox.notify(PARTNER, post("three"))).toBe("queued");
    await runUntil(start + 2 * COALESCE_MS);
    expect(apns.records()).toEqual(["one", "two", "three"]);
  });
});

describe("用件ごとのまとめ（レビューの 2）", () => {
  it("窓の中の投函とスタンプは、別々に残して窓の終わりに両方送る", async () => {
    const start = clock.now;
    await inbox.notify(PARTNER, post("X"));
    clock.advance(5_000);
    expect(await inbox.notify(PARTNER, post("Y"))).toBe("queued");
    clock.advance(5_000);
    expect(await inbox.notify(PARTNER, stamp("reaction.Z"))).toBe("queued");
    await runUntil(start + COALESCE_MS);
    expect(apns.records()).toEqual(["X", "Y", "reaction.Z"]);
  });

  it("送り主が違えば、同じ用件でも別々に残す", async () => {
    await inbox.register(OWNER, { device: DEVICE }, true, [PARTNER, STRANGER]);
    const start = clock.now;
    await inbox.notify(PARTNER, post("one"));
    clock.advance(1_000);
    await inbox.notify(PARTNER, post("two"));
    await inbox.notify(STRANGER, post("three"));
    await runUntil(start + COALESCE_MS);
    expect(apns.records().sort()).toEqual(["one", "three", "two"]);
  });

  it("取り消しは窓に関係なくすぐ送り、待っていた取り消した一枚の投函は捨てる", async () => {
    const start = clock.now;
    await inbox.notify(PARTNER, post("X"));
    clock.advance(1_000);
    await inbox.notify(PARTNER, post("Y"));
    expect(await inbox.notify(PARTNER, remove("Y"))).toBe("sent");
    expect(apns.records()).toEqual(["X", "Y"]);
    expect(apns.types().slice(-2)).toEqual(["background", "widgets"]);
    await runUntil(start + COALESCE_MS);
    // 取り消した Y の通知は出さない。
    expect(apns.records()).toEqual(["X", "Y"]);
    expect(apns.types().filter((type) => type === "alert")).toHaveLength(1);
  });

  it("後の投函が、窓の中の取り消しを上書きしない", async () => {
    const start = clock.now;
    await inbox.notify(PARTNER, post("X"));
    clock.advance(1_000);
    await inbox.notify(PARTNER, remove("X"));
    await inbox.notify(PARTNER, post("Y"));
    await runUntil(start + COALESCE_MS);
    expect(apns.sent.filter((push) => push.type !== "widgets").map((push) => [push.type, (push.payload as { inkling: Message }).inkling.record])).toEqual([
      ["alert", "X"],
      ["background", "X"],
      ["alert", "Y"],
    ]);
  });

  it("解除は、その送り主の待っている知らせと予約を捨てる", async () => {
    const start = clock.now;
    await inbox.notify(PARTNER, post("X"));
    clock.advance(1_000);
    await inbox.notify(PARTNER, post("Y"));
    await inbox.schedule(PARTNER, post("morning"), start + 60 * 60_000);
    await inbox.notify(PARTNER, { kind: "unpair", group: GROUP, record: "" });
    await runUntil(start + 2 * 60 * 60_000);
    expect(apns.types().filter((type) => type === "alert")).toHaveLength(1);
  });
});

describe("受け取ってよい相手（T-31）", () => {
  it("登録した相手のほかからの頼みは断る", async () => {
    expect(await inbox.notify(STRANGER, post("one"))).toBe("forbidden");
    expect(apns.sent).toEqual([]);
  });

  it("取り消した（解除した）あとは、元の相手の頼みも届かない", async () => {
    await inbox.unregister();
    expect(await inbox.notify(PARTNER, post("one"))).toBe("unknown");
    expect(apns.sent).toEqual([]);
  });

  it("登録し直して相手から外すと、窓の中に残っていた頼みも送らない", async () => {
    const start = clock.now;
    await inbox.notify(PARTNER, post("one"));
    clock.advance(1_000);
    await inbox.notify(PARTNER, post("two"));
    await inbox.register(OWNER, { device: DEVICE }, true, []);
    await runUntil(start + COALESCE_MS);
    expect(apns.records()).toEqual(["one"]);
  });

  it("自分の鍵は、受け取ってよい相手に入れない", async () => {
    await inbox.register(OWNER, { device: DEVICE }, true, [OWNER, PARTNER, PARTNER]);
    expect((await inbox.registration())?.allowed).toEqual([PARTNER]);
  });
});

describe("用件ごとの送り分け（T-7 の表）", () => {
  const cases: [Message["kind"], string[]][] = [
    ["post", ["alert", "widgets"]],
    ["stamp", ["alert", "widgets"]],
    ["delete", ["background", "widgets"]],
    ["unpair", ["background", "widgets"]],
  ];
  for (const [kind, types] of cases) {
    it(`${kind} は ${types.join(" と ")}`, async () => {
      await inbox.notify(PARTNER, { kind, group: GROUP, record: kind === "unpair" ? "" : "r" });
      expect(apns.types()).toEqual(types);
    });
  }

  it("通知を切っている人（F-4）には、投函でも通知を出さず、アプリを起こしてウィジェットを送る", async () => {
    await inbox.register(OWNER, { device: DEVICE, widget: WIDGET }, false, [PARTNER]);
    await inbox.notify(PARTNER, post("one"));
    expect(apns.types()).toEqual(["background", "widgets"]);
  });

  it("ウィジェットを置いていなければ、ウィジェットのプッシュは送らない", async () => {
    await inbox.register(OWNER, { device: DEVICE }, true, [PARTNER]);
    await inbox.notify(PARTNER, post("one"));
    expect(apns.types()).toEqual(["alert"]);
  });

  it("通知の中身は、用件・グループ・記録の名前だけ（T-8）", async () => {
    await inbox.notify(PARTNER, post("one"));
    const payload = apns.sent[0]!.payload as Record<string, unknown>;
    expect(payload.inkling).toEqual({ kind: "post", group: GROUP, record: "one" });
    expect(Object.keys(payload)).toEqual(["aps", "inkling"]);
  });
});

describe("使えなくなったトークン（レビューの 7）", () => {
  it("端末のトークンが使えなくなったら、トークンだけを捨て、受け取ってよい相手と予約は残す", async () => {
    await inbox.schedule(PARTNER, post("morning"), clock.now + 60 * 60_000);
    apns.reply = (push) => (push.type === "alert" ? { status: 410, reason: "Unregistered" } : { status: 200 });
    expect(await inbox.notify(PARTNER, post("one"))).toBe("undeliverable");
    const registration = await inbox.registration();
    expect(registration?.tokens).toBeUndefined();
    expect(registration?.allowed).toEqual([PARTNER]);
    expect([...store.data.keys()].some((key) => key.startsWith("schedule:"))).toBe(true);
    // トークンが無い間は送らない。
    expect(await inbox.notify(PARTNER, post("two"))).toBe("undeliverable");
  });

  it("トークンが無い間に時刻が来た予約は、同じ鍵で登録し直したら届ける", async () => {
    const at = clock.now + 60 * 60_000;
    await inbox.schedule(PARTNER, post("morning"), at);
    apns.reply = (push) => (push.type === "alert" ? { status: 400, reason: "BadDeviceToken" } : { status: 200 });
    await inbox.notify(PARTNER, post("one"));
    apns.reply = () => ({ status: 200 });
    await runUntil(at + 10 * 60_000);
    expect(apns.records()).toEqual(["one"]);
    await inbox.register(OWNER, { device: "f".repeat(64) }, true, [PARTNER]);
    await runUntil(clock.now);
    expect(apns.records()).toEqual(["one", "morning"]);
  });

  it("古すぎる予約は、登録し直しても届けない。長く登録し直されなければ、箱を消す", async () => {
    const at = clock.now + 60_000;
    await inbox.schedule(PARTNER, post("morning"), at);
    apns.reply = (push) => (push.type === "alert" ? { status: 410 } : { status: 200 });
    await inbox.notify(PARTNER, post("one"));
    await runUntil(at + STALE_SCHEDULE_MS + 1);
    expect([...store.data.keys()].some((key) => key.startsWith("schedule:"))).toBe(false);
    await runUntil(clock.now + TOKEN_GRACE_MS);
    expect(await inbox.registration()).toBeUndefined();
    expect(store.alarm).toBeNull();
  });

  it("ウィジェットのトークンだけが使えなくなったら、そのトークンだけを捨てる", async () => {
    apns.reply = (push) => (push.type === "widgets" ? { status: 400, reason: "BadDeviceToken" } : { status: 200 });
    await inbox.notify(PARTNER, post("one"));
    expect((await inbox.registration())?.tokens).toEqual({ device: DEVICE });
  });

  it("APNs に届かなかったときは、箱を残す", async () => {
    apns.send = async () => {
      throw new Error("network");
    };
    await inbox.notify(PARTNER, post("one"));
    expect(await inbox.registration()).toBeDefined();
  });
});

describe("送り直し（レビューの 6）", () => {
  it("APNs が混んでいた（429）・具合が悪かった（5xx）ときは retrying を返し、少し後に届かなかった先だけを送り直す", async () => {
    let failures = 1;
    apns.reply = (push) => (push.type === "alert" && failures-- > 0 ? { status: 503 } : { status: 200 });
    expect(await inbox.notify(PARTNER, post("one"))).toBe("retrying");
    expect(apns.types()).toEqual(["alert", "widgets"]);
    await runUntil(clock.now + RETRY_DELAYS_MS[0]!);
    expect(apns.types()).toEqual(["alert", "widgets", "alert"]);
  });

  it("例外でも送り直し、決めた回数で諦める", async () => {
    let calls = 0;
    apns.send = async () => {
      calls++;
      throw new Error("network");
    };
    await inbox.register(OWNER, { device: DEVICE }, true, [PARTNER]);
    expect(await inbox.notify(PARTNER, post("one"))).toBe("retrying");
    await runUntil(clock.now + RETRY_DELAYS_MS.reduce((a, b) => a + b, 0) + 1);
    expect(calls).toBe(1 + RETRY_DELAYS_MS.length);
    expect(store.alarm).toBeNull();
  });

  it("送り直す前に取り消されたら、送り直さない", async () => {
    let failures = 1;
    apns.reply = (push) => (push.type === "alert" && failures-- > 0 ? { status: 429, reason: "TooManyRequests" } : { status: 200 });
    await inbox.notify(PARTNER, post("one"));
    await inbox.notify(PARTNER, remove("one"));
    await runUntil(clock.now + RETRY_DELAYS_MS[0]!);
    expect(apns.types().filter((type) => type === "alert")).toHaveLength(1);
  });
});

describe("時刻指定（T-38）", () => {
  it("届く時刻まで待ってから、ふだんの投函と同じ知らせを送り、予約を消す", async () => {
    const at = clock.now + 60 * 60 * 1000;
    expect(await inbox.schedule(PARTNER, post("morning"), at)).toBe("scheduled");
    expect(apns.sent).toEqual([]);
    expect(store.alarm).toBe(at);

    await runUntil(at - 1);
    expect(apns.sent).toEqual([]);
    await runUntil(at);
    expect(apns.types()).toEqual(["alert", "widgets"]);
    expect([...store.data.keys()].some((key) => key.startsWith("schedule:"))).toBe(false);
  });

  it("取り消すと予約も消え、時刻が来ても送らない", async () => {
    const at = clock.now + 60_000;
    await inbox.schedule(PARTNER, post("morning"), at);
    expect(await inbox.unschedule(PARTNER, GROUP, "morning")).toBe(true);
    expect(store.alarm).toBeNull();
    await runUntil(at + 1);
    expect(apns.sent).toEqual([]);
  });

  it("予約した本人のほかは、予約を消せない", async () => {
    await inbox.register(OWNER, { device: DEVICE }, true, [PARTNER, STRANGER]);
    await inbox.schedule(PARTNER, post("morning"), clock.now + 60_000);
    expect(await inbox.unschedule(STRANGER, GROUP, "morning")).toBe(false);
  });

  it("同じグループの別の人が同じ記録の名前で予約しても、ほかの人の予約は置き換わらない（レビューの 10）", async () => {
    await inbox.register(OWNER, { device: DEVICE }, true, [PARTNER, STRANGER]);
    const at = clock.now + 60_000;
    await inbox.schedule(PARTNER, post("morning"), at);
    await inbox.schedule(STRANGER, post("morning"), at + 1);
    // 元の送り主は、自分の予約を取り消せる。
    expect(await inbox.unschedule(PARTNER, GROUP, "morning")).toBe(true);
    await runUntil(at + 1);
    expect(apns.records()).toEqual(["morning"]);
  });

  it("予約したあとで解除されたら、時刻が来ても送らない", async () => {
    const at = clock.now + 60_000;
    await inbox.schedule(PARTNER, post("morning"), at);
    await inbox.register(OWNER, { device: DEVICE }, true, []);
    await runUntil(at);
    expect(apns.sent).toEqual([]);
  });

  it("もう時刻が来ていれば、すぐ送る", async () => {
    expect(await inbox.schedule(PARTNER, post("now"), clock.now - 5_000)).toBe("sent");
    expect(apns.records()).toEqual(["now"]);
  });

  it("遠すぎる時刻と、多すぎる予約を断る", async () => {
    expect(await inbox.schedule(PARTNER, post("far"), clock.now + MAX_SCHEDULE_AHEAD_MS + 60_000)).toBe("too-far");
    for (let i = 0; i < MAX_SCHEDULED; i++) {
      expect(await inbox.schedule(PARTNER, post(`r${i}`), clock.now + 60_000 + i)).toBe("scheduled");
    }
    expect(await inbox.schedule(PARTNER, post("one-more"), clock.now + 60_000)).toBe("full");
    // 同じ一枚の予約の置き換えは、数に入れない。
    expect(await inbox.schedule(PARTNER, post("r0"), clock.now + 90_000)).toBe("scheduled");
  });

  it("まとめの窓と予約が重なっても、両方を送る", async () => {
    const start = clock.now;
    await inbox.notify(PARTNER, post("one"));
    clock.advance(1_000);
    await inbox.notify(PARTNER, post("two"));
    await inbox.schedule(PARTNER, post("morning"), start + 10 * 60_000);
    expect(store.alarm).toBe(start + COALESCE_MS);
    await runUntil(start + 10 * 60_000);
    expect(apns.records()).toEqual(["one", "two", "morning"]);
  });

  it("受け取る側が取り消すと、予約もまとめて消える", async () => {
    await inbox.schedule(PARTNER, post("morning"), clock.now + 60_000);
    await inbox.unregister();
    expect(store.data.size).toBe(0);
    expect(store.alarm).toBeNull();
  });
});
