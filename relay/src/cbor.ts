// App Attest の証明（attestation）とアサーションを読むための、小さな CBOR の読み手（要件 T-15）。
// 使うのは、整数・バイト列・文字列・配列・マップ・真偽と null だけ。長さを決めない形（indefinite）は受け付けない。

export type CBORValue = number | Uint8Array | string | CBORValue[] | Map<CBORValue, CBORValue> | boolean | null;

export class CBORError extends Error {}

export function decodeCBOR(bytes: Uint8Array): CBORValue {
  const reader = { offset: 0 };
  const value = readItem(bytes, reader, 0);
  if (reader.offset !== bytes.length) throw new CBORError("後ろに余りがあります");
  return value;
}

function readItem(bytes: Uint8Array, reader: { offset: number }, depth: number): CBORValue {
  if (depth > 16) throw new CBORError("入れ子が深すぎます");
  const first = take(bytes, reader, 1)[0]!;
  const major = first >> 5;
  const info = first & 0x1f;
  if (major === 7) {
    if (info === 20) return false;
    if (info === 21) return true;
    if (info === 22) return null;
    throw new CBORError("知らない単純値です");
  }
  const length = readLength(bytes, reader, info);
  switch (major) {
    case 0:
      return length;
    case 1:
      return -1 - length;
    case 2:
      return take(bytes, reader, length).slice();
    case 3:
      return new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(take(bytes, reader, length));
    case 4: {
      const items: CBORValue[] = [];
      for (let i = 0; i < length; i++) items.push(readItem(bytes, reader, depth + 1));
      return items;
    }
    case 5: {
      const map = new Map<CBORValue, CBORValue>();
      for (let i = 0; i < length; i++) {
        const key = readItem(bytes, reader, depth + 1);
        map.set(key, readItem(bytes, reader, depth + 1));
      }
      return map;
    }
    case 6:
      // タグは中身だけを返す。
      return readItem(bytes, reader, depth + 1);
    default:
      throw new CBORError("知らない種類です");
  }
}

function readLength(bytes: Uint8Array, reader: { offset: number }, info: number): number {
  if (info < 24) return info;
  const size = info === 24 ? 1 : info === 25 ? 2 : info === 26 ? 4 : info === 27 ? 8 : 0;
  if (size === 0) throw new CBORError("長さを決めない形は受け付けません");
  let value = 0;
  for (const byte of take(bytes, reader, size)) value = value * 256 + byte;
  if (!Number.isSafeInteger(value)) throw new CBORError("長さが大きすぎます");
  return value;
}

function take(bytes: Uint8Array, reader: { offset: number }, count: number): Uint8Array {
  if (count > bytes.length - reader.offset) throw new CBORError("途中で切れています");
  const slice = bytes.subarray(reader.offset, reader.offset + count);
  reader.offset += count;
  return slice;
}

/** 文字列のキーのマップから値を取る。 */
export function field(value: CBORValue, key: string): CBORValue | undefined {
  return value instanceof Map ? value.get(key) : undefined;
}
