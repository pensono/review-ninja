/**
 * The local copy of GitHub data, kept in IndexedDB so the app can show what it
 * saw last time before GitHub answers. Values live in one object store and their
 * sizes and ages in another, so pruning never has to load the values.
 */

const DB_NAME = "review-ninja-sync";
const VALUES = "values";
const ENTRIES = "entries";
/** Bump when the shape of API responses changes, so copies in the old shape are not read. */
const FORMAT = 1;
const LIMIT_BYTES = 200 * 1024 * 1024;
const MAX_AGE_MS = 30 * 24 * 60 * 60_000;
/** How stale an entry's last use may get before reading it records the use again. */
const TOUCH_MS = 60 * 60_000;
const PRUNE_DELAY_MS = 5_000;

export interface Entry {
  key: string;
  format: number;
  size: number;
  updatedAt: number;
  usedAt: number;
}

export interface Stored {
  data: unknown;
  updatedAt: number;
}

/** Bounded synchronous mirror of recently read/written entries so repeat visits render on frame 1. */
const MEMORY_LIMIT = 100;
const memory = new Map<string, Stored>();

function remember(key: string, stored: Stored) {
  memory.delete(key);
  memory.set(key, stored);
  while (memory.size > MEMORY_LIMIT) {
    const oldest = memory.keys().next().value;
    if (oldest === undefined) break;
    memory.delete(oldest);
  }
}

export function readSync(key: string): Stored | undefined {
  const hit = memory.get(key);
  if (!hit) return undefined;
  if (Date.now() - hit.updatedAt >= MAX_AGE_MS) {
    memory.delete(key);
    return undefined;
  }
  remember(key, hit);
  return hit;
}

let opening: Promise<IDBDatabase | null> | undefined;

function database(): Promise<IDBDatabase | null> {
  opening ??= new Promise((resolve) => {
    if (typeof indexedDB === "undefined") return resolve(null);
    const request = indexedDB.open(DB_NAME, 1);
    request.onupgradeneeded = () => {
      request.result.createObjectStore(VALUES);
      request.result.createObjectStore(ENTRIES, { keyPath: "key" });
    };
    request.onsuccess = () => resolve(request.result);
    // Private windows and full disks can refuse storage; the app then just works online.
    request.onerror = () => resolve(null);
    request.onblocked = () => resolve(null);
  });
  return opening;
}

function result<T>(request: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
}

function done(transaction: IDBTransaction): Promise<void> {
  return new Promise((resolve, reject) => {
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error);
    transaction.onabort = () => reject(transaction.error);
  });
}

function usable(entry: Entry, now: number): boolean {
  return entry.format === FORMAT && now - entry.updatedAt < MAX_AGE_MS;
}

export async function read(key: string): Promise<Stored | undefined> {
  const db = await database();
  if (!db) return undefined;
  try {
    const transaction = db.transaction([ENTRIES, VALUES], "readonly");
    const [entry, data] = await Promise.all([
      result(transaction.objectStore(ENTRIES).get(key) as IDBRequest<Entry | undefined>),
      result(transaction.objectStore(VALUES).get(key)),
    ]);
    const now = Date.now();
    if (!entry || !usable(entry, now) || data === undefined) return undefined;
    if (now - entry.usedAt > TOUCH_MS) void touch(db, { ...entry, usedAt: now });
    const stored = { data, updatedAt: entry.updatedAt };
    remember(key, stored);
    return stored;
  } catch {
    return undefined;
  }
}

async function touch(db: IDBDatabase, entry: Entry) {
  try {
    const transaction = db.transaction(ENTRIES, "readwrite");
    transaction.objectStore(ENTRIES).put(entry);
    await done(transaction);
  } catch {
    // Only affects which entries pruning removes first.
  }
}

export async function write(key: string, data: unknown, updatedAt = Date.now()) {
  if (data === undefined) return;
  remember(key, { data, updatedAt });
  const db = await database();
  if (!db) return;
  try {
    const size = JSON.stringify(data).length;
    if (size > LIMIT_BYTES / 4) return;
    const transaction = db.transaction([ENTRIES, VALUES], "readwrite");
    transaction.objectStore(VALUES).put(data, key);
    transaction.objectStore(ENTRIES).put({ key, format: FORMAT, size, updatedAt, usedAt: Date.now() } satisfies Entry);
    await done(transaction);
    schedulePrune();
  } catch {
    // Storage full or unavailable: this copy is simply fetched again next time.
  }
}

/** Removes every entry whose key starts with `prefix`. */
export async function removeMatching(prefix: string) {
  for (const key of memory.keys()) {
    if (key.startsWith(prefix)) memory.delete(key);
  }
  const db = await database();
  if (!db) return;
  try {
    const keys = await result(db.transaction(ENTRIES, "readonly").objectStore(ENTRIES).getAllKeys());
    await remove(db, keys.filter((key) => String(key).startsWith(prefix)));
  } catch {
    // Left behind entries age out on their own.
  }
}

async function remove(db: IDBDatabase, keys: IDBValidKey[]) {
  if (keys.length === 0) return;
  const transaction = db.transaction([ENTRIES, VALUES], "readwrite");
  for (const key of keys) {
    memory.delete(String(key));
    transaction.objectStore(ENTRIES).delete(key);
    transaction.objectStore(VALUES).delete(key);
  }
  await done(transaction);
}

export async function clear() {
  memory.clear();
  const db = await database();
  if (!db) return;
  try {
    const transaction = db.transaction([ENTRIES, VALUES], "readwrite");
    transaction.objectStore(ENTRIES).clear();
    transaction.objectStore(VALUES).clear();
    await done(transaction);
  } catch {
    // Nothing more can be done if storage refuses.
  }
}

let pruneTimer: ReturnType<typeof setTimeout> | undefined;

function schedulePrune() {
  if (pruneTimer !== undefined) return;
  pruneTimer = setTimeout(() => {
    pruneTimer = undefined;
    void prune();
  }, PRUNE_DELAY_MS);
}

/** Drops expired entries, then the least recently used ones until the total fits the limit. */
export async function prune() {
  const db = await database();
  if (!db) return;
  try {
    const entries = await result(
      db.transaction(ENTRIES, "readonly").objectStore(ENTRIES).getAll() as IDBRequest<Entry[]>,
    );
    await remove(db, overLimit(entries, Date.now(), LIMIT_BYTES));
  } catch {
    // Retried after the next write.
  }
}

/** The keys to drop so that what remains is current and fits in `limit`, oldest use first. */
export function overLimit(entries: Entry[], now: number, limit: number): string[] {
  const dropped: string[] = [];
  const kept: Entry[] = [];
  for (const entry of entries) {
    if (usable(entry, now)) kept.push(entry);
    else dropped.push(entry.key);
  }
  kept.sort((a, b) => b.usedAt - a.usedAt);
  let total = 0;
  for (const entry of kept) {
    total += entry.size;
    if (total > limit) dropped.push(entry.key);
  }
  return dropped;
}
