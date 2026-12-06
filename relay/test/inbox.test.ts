// 受け取る人の箱：30 秒のまとめ（R-4・T-16）、受け取ってよい相手（T-31）、用件ごとの送り分け（T-7）、時刻指定（T-38）。
import { beforeEach, describe, expect, it } from "vitest";
import type { Push, PushResult, PushSender } from "../src/apns";
import { COALESCE_MS, Inbox, MAX_SCHEDULE_AHEAD_MS, MAX_SCHEDULED } from "../src/inbox";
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

describe("使えなくなったトークン", () => {
  it("端末のトークンが使えなくなったら、箱ごと捨てる", async () => {
    apns.reply = (push) => (push.type === "alert" ? { status: 410, reason: "Unregistered" } : { status: 200 });
    await inbox.notify(PARTNER, post("one"));
    expect(await inbox.registration()).toBeUndefined();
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
