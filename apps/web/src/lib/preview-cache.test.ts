import { describe, expect, it } from "vitest";

import { PreviewPool, defaultPreviewMemoryCapBytes } from "./preview-cache";

const page = (url: string) => [{ label: "web", url }];

describe("PreviewPool", () => {
  it("retains entries across switches until maxAgeMs elapses", () => {
    let clock = 1_000_000;
    const pool = new PreviewPool({
      maxAgeMs: 3 * 24 * 60 * 60 * 1000,
      memoryCapBytes: 1_000,
      bytesPerTab: 100,
      now: () => clock,
      baselineBytes: () => 0,
    });

    pool.open("acme/app#1", page("https://pr-1.vercel.app"), null);
    clock += 2 * 24 * 60 * 60 * 1000;
    pool.open("acme/app#2", page("https://pr-2.vercel.app"), null);
    expect(pool.has("acme/app#1")).toBe(true);
    expect(pool.has("acme/app#2")).toBe(true);

    // Refresh #1 so only #2 ages out after another 2 days.
    pool.open("acme/app#1", page("https://pr-1.vercel.app"), null);
    clock += 3 * 24 * 60 * 60 * 1000;
    pool.prune(null);

    expect(pool.size).toBe(0);
  });

  it("recreates an expired entry when reopened", () => {
    let clock = 1_000_000;
    const pool = new PreviewPool({
      maxAgeMs: 3 * 24 * 60 * 60 * 1000,
      memoryCapBytes: 1_000,
      bytesPerTab: 100,
      now: () => clock,
      baselineBytes: () => 0,
    });

    pool.requestNewTab("acme/app#1", page("https://pr-1.vercel.app"), null);
    expect(pool.getSnapshot()[0]?.newTab).toBe(1);

    clock += 3 * 24 * 60 * 60 * 1000;
    pool.open("acme/app#1", page("https://pr-1.vercel.app"), null);
    expect(pool.getSnapshot()[0]?.newTab).toBe(0);
  });

  it("evicts least-recently-used background entries when memory cap is exceeded", () => {
    let clock = 1_000_000;
    const pool = new PreviewPool({
      maxAgeMs: 3 * 24 * 60 * 60 * 1000,
      memoryCapBytes: 250,
      bytesPerTab: 100,
      now: () => clock,
      baselineBytes: () => 0,
    });

    pool.open("acme/app#1", page("https://pr-1.vercel.app"), null);
    clock += 10;
    pool.open("acme/app#2", page("https://pr-2.vercel.app"), null);
    clock += 10;
    // Touch #1 so #2 is least-recently-used.
    pool.open("acme/app#1", page("https://pr-1.vercel.app"), null);
    clock += 10;
    pool.open("acme/app#3", page("https://pr-3.vercel.app"), null);

    expect(pool.has("acme/app#1")).toBe(true);
    expect(pool.has("acme/app#2")).toBe(false);
    expect(pool.has("acme/app#3")).toBe(true);
  });

  it("enforces memory cap when tab count grows and never evicts active entry", () => {
    let baseline = 50;
    const pool = new PreviewPool({
      maxAgeMs: 3 * 24 * 60 * 60 * 1000,
      memoryCapBytes: 260,
      bytesPerTab: 80,
      baselineBytes: () => baseline,
    });

    pool.open("acme/app#1", page("https://pr-1.vercel.app"), null);
    pool.open("acme/app#2", page("https://pr-2.vercel.app"), null);
    expect(pool.size).toBe(2);

    // Opening a 2nd tab in #2 pushes total to 50 + 80 + 160 = 290 > 260 -> evicts #1.
    pool.setTabCount("acme/app#2", 2, "acme/app#2");
    expect(pool.has("acme/app#1")).toBe(false);
    expect(pool.has("acme/app#2")).toBe(true);

    // Even when baseline exceeds cap alone, the active PR stays mounted.
    baseline = 500;
    pool.prune("acme/app#2");
    expect(pool.has("acme/app#2")).toBe(true);
  });

  it("clamps default memory cap to expected bounds", () => {
    const mib = 1024 * 1024;
    expect(defaultPreviewMemoryCapBytes(undefined)).toBe(1024 * mib);
    expect(defaultPreviewMemoryCapBytes(4)).toBe(512 * mib);
    expect(defaultPreviewMemoryCapBytes(8)).toBe(512 * mib);
    expect(defaultPreviewMemoryCapBytes(16)).toBe(1024 * mib);
    expect(defaultPreviewMemoryCapBytes(32)).toBe(1024 * mib);
  });
});
