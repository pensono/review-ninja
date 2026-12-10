import type { PreviewPage } from "@/lib/github/types";
import type { PreviewTabs } from "@/lib/pull-places";

export const PREVIEW_MAX_AGE_MS = 3 * 24 * 60 * 60 * 1000;
export const ESTIMATED_BYTES_PER_TAB = 80 * 1024 * 1024;

const MIN_CAP_BYTES = 512 * 1024 * 1024;
const MAX_CAP_BYTES = 1024 * 1024 * 1024;
const GIB = 1024 * 1024 * 1024;

/** Caps preview retention at 1/16 of reported device RAM, clamped between 512 MiB and 1 GiB. */
export function defaultPreviewMemoryCapBytes(deviceMemoryGiB?: number): number {
  if (typeof deviceMemoryGiB !== "number" || !Number.isFinite(deviceMemoryGiB) || deviceMemoryGiB <= 0) {
    return MAX_CAP_BYTES;
  }
  const bytes = Math.floor((deviceMemoryGiB * GIB) / 16);
  return Math.min(Math.max(bytes, MIN_CAP_BYTES), MAX_CAP_BYTES);
}

/** Reads JS heap usage when exposed by Chromium; otherwise returns 0 and relies on per-tab estimates. */
export function browserBaselineBytes(): number {
  if (typeof performance === "undefined") return 0;
  const mem = (performance as Performance & { memory?: { usedJSHeapSize?: number } }).memory;
  return typeof mem?.usedJSHeapSize === "number" && Number.isFinite(mem.usedJSHeapSize) ? mem.usedJSHeapSize : 0;
}

export interface PreviewPoolEntry {
  key: string;
  pages: PreviewPage[];
  initial: PreviewTabs | null;
  newTab: number;
  openUrl: { id: number; url: string } | null;
  tabCount: number;
  lastAccessedAt: number;
  accessTick: number;
}

export interface PreviewPoolOptions {
  maxAgeMs?: number;
  memoryCapBytes?: number;
  bytesPerTab?: number;
  now?: () => number;
  baselineBytes?: () => number;
}

/**
 * Retains mounted preview panes in memory across pull request navigations until they go unused for a few days
 * or memory usage exceeds a cap, evicting least-recently-used background entries first.
 */
export class PreviewPool {
  readonly maxAgeMs: number;
  readonly memoryCapBytes: number;
  readonly bytesPerTab: number;

  private readonly now: () => number;
  private readonly baselineBytes: () => number;
  private readonly entries = new Map<string, PreviewPoolEntry>();
  private readonly listeners = new Set<() => void>();
  private snapshot: readonly PreviewPoolEntry[] = [];
  private tick = 0;
  private openUrlSeq = 0;

  constructor(options: PreviewPoolOptions = {}) {
    const deviceMem =
      typeof navigator !== "undefined" ? (navigator as Navigator & { deviceMemory?: number }).deviceMemory : undefined;
    this.maxAgeMs = options.maxAgeMs ?? PREVIEW_MAX_AGE_MS;
    this.memoryCapBytes = options.memoryCapBytes ?? defaultPreviewMemoryCapBytes(deviceMem);
    this.bytesPerTab = options.bytesPerTab ?? ESTIMATED_BYTES_PER_TAB;
    this.now = options.now ?? (() => Date.now());
    this.baselineBytes = options.baselineBytes ?? browserBaselineBytes;
  }

  subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  };

  getSnapshot = (): readonly PreviewPoolEntry[] => this.snapshot;

  get size(): number {
    return this.entries.size;
  }

  has(key: string): boolean {
    return this.entries.has(key);
  }

  estimatedStoredBytes(): number {
    let total = 0;
    for (const entry of this.entries.values()) {
      total += Math.max(1, entry.tabCount) * this.bytesPerTab;
    }
    return total;
  }

  /** Ensures `key` is mounted and fresh in memory, returning whether a change occurred. */
  open(key: string, pages: PreviewPage[], initial: PreviewTabs | null, activeKey: string | null = key): void {
    const currentTime = this.now();
    const existing = this.entries.get(key);
    let changed = false;

    if (existing && this.isExpired(existing, currentTime)) {
      this.entries.delete(key);
      changed = true;
    }

    const active = this.entries.get(key);
    if (active) {
      this.tick += 1;
      const pagesChanged = pages.length > 0 && !samePages(active.pages, pages);
      active.lastAccessedAt = currentTime;
      active.accessTick = this.tick;
      if (pagesChanged) {
        active.pages = pages;
        changed = true;
      }
    } else {
      this.tick += 1;
      const initialTabs = initial?.urls.length ? initial.urls.length : 1;
      this.entries.set(key, {
        key,
        pages,
        initial,
        newTab: 0,
        openUrl: null,
        tabCount: initialTabs,
        lastAccessedAt: currentTime,
        accessTick: this.tick,
      });
      changed = true;
    }

    if (this.pruneInternal(activeKey ?? key)) changed = true;
    if (changed) this.emit();
  }

  /** Requests a new tab in `key`'s preview pane, mounting it first if needed. */
  requestNewTab(key: string, pages: PreviewPage[], initial: PreviewTabs | null): void {
    this.open(key, pages, initial, key);
    const entry = this.entries.get(key);
    if (!entry) return;
    entry.newTab += 1;
    entry.lastAccessedAt = this.now();
    this.tick += 1;
    entry.accessTick = this.tick;
    this.emit();
  }

  /** Opens `url` in `key`'s preview pane (reusing an existing tab on that URL or adding one), mounting it first if needed. */
  requestOpenUrl(key: string, pages: PreviewPage[], initial: PreviewTabs | null, url: string): void {
    const resolvedPages = pages.length > 0 ? pages : [{ label: url, url }];
    this.open(key, resolvedPages, initial, key);
    const entry = this.entries.get(key);
    if (!entry) return;
    this.openUrlSeq += 1;
    entry.openUrl = { id: this.openUrlSeq, url };
    entry.lastAccessedAt = this.now();
    this.tick += 1;
    entry.accessTick = this.tick;
    this.emit();
  }

  /** Records the number of live tabs inside `key` and enforces the memory cap. */
  setTabCount(key: string, tabCount: number, activeKey: string | null = key): void {
    const entry = this.entries.get(key);
    if (!entry) return;
    const normalized = Math.max(1, tabCount);
    const countChanged = entry.tabCount !== normalized;
    entry.tabCount = normalized;
    entry.lastAccessedAt = this.now();
    this.tick += 1;
    entry.accessTick = this.tick;
    const evicted = this.pruneInternal(activeKey ?? key);
    if (countChanged || evicted) this.emit();
  }

  /** Refreshes `key`'s recency if retained and prunes expired or over-cap background entries. */
  touch(key: string, activeKey: string | null = null): void {
    const entry = this.entries.get(key);
    if (entry) {
      entry.lastAccessedAt = this.now();
      this.tick += 1;
      entry.accessTick = this.tick;
    }
    if (this.pruneInternal(activeKey)) this.emit();
  }

  /** Evicts expired entries and LRU background entries above the memory cap. */
  prune(protectedKey: string | null = null, memoryCapOverride?: number): void {
    if (this.pruneInternal(protectedKey, memoryCapOverride)) this.emit();
  }

  clear(): void {
    if (this.entries.size === 0) return;
    this.entries.clear();
    this.emit();
  }

  private isExpired(entry: PreviewPoolEntry, currentTime: number): boolean {
    return currentTime - entry.lastAccessedAt >= this.maxAgeMs;
  }

  private pruneInternal(protectedKey: string | null, memoryCapOverride?: number): boolean {
    const currentTime = this.now();
    let changed = false;

    for (const [key, entry] of this.entries) {
      if (key !== protectedKey && this.isExpired(entry, currentTime)) {
        this.entries.delete(key);
        changed = true;
      }
    }

    const cap = memoryCapOverride ?? this.memoryCapBytes;
    let total = this.baselineBytes() + this.estimatedStoredBytes();
    while (total > cap) {
      let victim: PreviewPoolEntry | null = null;
      for (const entry of this.entries.values()) {
        if (entry.key === protectedKey) continue;
        if (
          !victim ||
          entry.lastAccessedAt < victim.lastAccessedAt ||
          (entry.lastAccessedAt === victim.lastAccessedAt && entry.accessTick < victim.accessTick)
        ) {
          victim = entry;
        }
      }
      if (!victim) break;
      const cost = Math.max(1, victim.tabCount) * this.bytesPerTab;
      this.entries.delete(victim.key);
      total = Math.max(0, total - cost);
      changed = true;
    }

    return changed;
  }

  private emit(): void {
    // Shallow-clone entries so React sees updates to `pages`, `newTab`, etc.
    this.snapshot = [...this.entries.values()].map((entry) => ({ ...entry }));
    for (const listener of this.listeners) listener();
  }
}

function samePages(a: PreviewPage[], b: PreviewPage[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i += 1) {
    if (
      a[i].url !== b[i].url ||
      a[i].label !== b[i].label ||
      a[i].deploymentId !== b[i].deploymentId ||
      a[i].deployedAt !== b[i].deployedAt ||
      a[i].deploymentReady !== b[i].deploymentReady ||
      a[i].inspectorUrl !== b[i].inspectorUrl
    ) {
      return false;
    }
  }
  return true;
}

export const previewPool = new PreviewPool();

export function clearPreviewPool(): void {
  previewPool.clear();
}
