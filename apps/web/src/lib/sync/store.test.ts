import { describe, expect, it } from "vitest";

import { overLimit, type Entry } from "./store";

const DAY = 24 * 60 * 60_000;

function entry(key: string, size: number, usedAt: number, extra: Partial<Entry> = {}): Entry {
  return { key, format: 1, size, updatedAt: usedAt, usedAt, ...extra };
}

describe("overLimit", () => {
  const now = 100 * DAY;

  it("keeps everything that fits", () => {
    expect(overLimit([entry("a", 10, now), entry("b", 10, now - 1)], now, 20)).toEqual([]);
  });

  it("drops the least recently used entries first", () => {
    const entries = [entry("old", 10, now - 3), entry("new", 10, now - 1), entry("mid", 10, now - 2)];
    expect(overLimit(entries, now, 20)).toEqual(["old"]);
  });

  it("drops expired entries and ones in an older format whatever their size", () => {
    const entries = [entry("expired", 1, now - 31 * DAY), entry("format", 1, now, { format: 0 }), entry("ok", 1, now)];
    expect(overLimit(entries, now, 100)).toEqual(["expired", "format"]);
  });
});
