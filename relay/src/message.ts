// 中継を通る知らせ（要件 T-7・T-8）。通るのは、用件・グループ・記録の名前だけ。名前や絵は通さない。

export type Kind = "post" | "stamp" | "delete" | "unpair";

export const KINDS: readonly Kind[] = ["post", "stamp", "delete", "unpair"];

export interface Message {
  kind: Kind;
  /** グループの ID（UUID）。受け取った端末が、どの共有ゾーンの記録かを知るのに使う。 */
  group: string;
  /** 記録の名前（一枚・返事）。解除では空。 */
  record: string;
}

const UUID = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;
const RECORD = /^[A-Za-z0-9._-]{0,200}$/;

/** 送る側が渡したものを、知らせの形に絞る。合わなければ null。 */
export function parseMessage(value: unknown): Message | null {
  if (typeof value !== "object" || value === null) return null;
  const { kind, group, record } = value as Record<string, unknown>;
  if (typeof kind !== "string" || !KINDS.includes(kind as Kind)) return null;
  if (typeof group !== "string" || !UUID.test(group)) return null;
  const name = record ?? "";
  if (typeof name !== "string" || !RECORD.test(name)) return null;
  if (kind !== "unpair" && name.length === 0) return null;
  return { kind: kind as Kind, group: group.toUpperCase(), record: name };
}

/** 用件ごとに、通知を出すか（要件の表。投函とスタンプだけ出す）。 */
export function showsAlert(kind: Kind): boolean {
  return kind === "post" || kind === "stamp";
}
