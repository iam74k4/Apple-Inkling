// 鍵の登録の前に渡す challenge（T-15。レビューの 1・5）。箱に書かず、中継の秘密で署名した値にする。
import { describe, expect, it } from "vitest";
import { fromBase64, toBase64, utf8 } from "../src/bytes";
import { CHALLENGE_MS, challengeSecret, Challenges } from "../src/challenge";
import { Clock } from "./helpers/memory-store";

const KEY = "A".repeat(43) + "=";
const OTHER = "B".repeat(43) + "=";

describe("challenge", () => {
  it("作った鍵の ID に対して、期限のうちは何度でも確かめられる", async () => {
    const clock = new Clock();
    const challenges = new Challenges(utf8("秘密"), clock.read);
    const value = await challenges.issue(KEY);
    const bytes = await challenges.verify(KEY, value);
    expect(bytes).toEqual(fromBase64(value));
    clock.advance(CHALLENGE_MS - 1);
    expect(await challenges.verify(KEY, value)).not.toBeNull();
  });

  it("期限を過ぎた・別の鍵の ID・書き換えた・別の秘密で作ったものは通さない", async () => {
    const clock = new Clock();
    const challenges = new Challenges(utf8("秘密"), clock.read);
    const value = await challenges.issue(KEY);
    expect(await challenges.verify(OTHER, value)).toBeNull();

    const bytes = fromBase64(value);
    bytes[0] = (bytes[0] ?? 0) ^ 1;
    expect(await challenges.verify(KEY, toBase64(bytes))).toBeNull();
    expect(await challenges.verify(KEY, "not base64 !!")).toBeNull();

    expect(await new Challenges(utf8("別の秘密"), clock.read).verify(KEY, value)).toBeNull();

    clock.advance(CHALLENGE_MS + 1);
    expect(await challenges.verify(KEY, value)).toBeNull();
  });

  it("秘密は APNs の鍵から導き、同じ鍵なら同じ秘密になる", async () => {
    const a = await challengeSecret("-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----");
    const b = await challengeSecret("-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----");
    const c = await challengeSecret("-----BEGIN PRIVATE KEY-----\nxyz\n-----END PRIVATE KEY-----");
    expect(a).toHaveLength(32);
    expect(a).toEqual(b);
    expect(a).not.toEqual(c);
  });
});
