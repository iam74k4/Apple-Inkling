// 中継のログ（要件 T-17）。トークン・鍵の ID・記録の名前は残さない。
// 残すのは、出来事の名前と、数や状態のような短い値だけ。念のため、長い 16 進や base64 の並びは伏せる。

export type LogValue = string | number | boolean | undefined;

const SECRET = /[0-9A-Fa-f]{32,}|[A-Za-z0-9+/_-]{24,}={0,2}/g;

export function redact(text: string): string {
  return text.replace(SECRET, "[伏せ字]");
}

export function logEvent(event: string, details: Record<string, LogValue> = {}, sink: (line: string) => void = console.log): void {
  const parts = [event];
  for (const [key, value] of Object.entries(details)) {
    if (value === undefined) continue;
    parts.push(`${key}=${redact(String(value))}`);
  }
  sink(redact(parts.join(" ")));
}
