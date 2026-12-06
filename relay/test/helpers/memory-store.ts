// Durable Object の storage の代わり（テスト用）。
import type { Store } from "../../src/inbox";

export class MemoryStore implements Store {
  readonly data = new Map<string, unknown>();
  alarm: number | null = null;

  async get<T>(key: string): Promise<T | undefined> {
    const value = this.data.get(key);
    return value === undefined ? undefined : (structuredClone(value) as T);
  }

  async put<T>(key: string, value: T): Promise<void> {
    this.data.set(key, structuredClone(value));
  }

  async delete(key: string): Promise<boolean> {
    return this.data.delete(key);
  }

  async list<T>(options: { prefix: string }): Promise<Map<string, T>> {
    const out = new Map<string, T>();
    for (const [key, value] of [...this.data.entries()].sort(([a], [b]) => a.localeCompare(b))) {
      if (key.startsWith(options.prefix)) out.set(key, structuredClone(value) as T);
    }
    return out;
  }

  async deleteAll(): Promise<void> {
    this.data.clear();
  }

  async setAlarm(scheduledTime: number): Promise<void> {
    this.alarm = scheduledTime;
  }

  async deleteAlarm(): Promise<void> {
    this.alarm = null;
  }
}

/** 進められる時計。 */
export class Clock {
  constructor(public now = Date.UTC(2026, 11, 6, 12, 0, 0)) {}
  read = () => this.now;
  advance(ms: number) {
    this.now += ms;
  }
}
