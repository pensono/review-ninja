"use client";

import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useRef,
  useState,
  useSyncExternalStore,
  type ReactNode,
  type RefObject,
} from "react";

import type { PreviewPage, PullRef } from "@/lib/github/types";
import { previewPool } from "@/lib/preview-cache";
import { rememberPreviewTabs, type PreviewTabs } from "@/lib/pull-places";
import { cn } from "@/lib/util";

import { PreviewPane } from "./preview-pane";

interface SlotRect {
  top: number;
  left: number;
  width: number;
  height: number;
}

interface ActiveSlot {
  key: string;
  rect: SlotRect;
}

interface PreviewHostContextValue {
  containerRef: RefObject<HTMLElement | null>;
  activeSlot: ActiveSlot | null;
  setActiveSlot: (slot: ActiveSlot | null) => void;
}

const PreviewHostContext = createContext<PreviewHostContextValue | null>(null);

export function previewKey(ref: PullRef): string {
  return `${ref.owner}/${ref.repo}#${ref.number}`;
}

function parsePreviewKey(key: string): PullRef | null {
  const match = /^([^/]+)\/([^#]+)#(\d+)$/.exec(key);
  if (!match) return null;
  return { owner: match[1], repo: match[2], number: Number(match[3]) };
}

/** Provides the shared preview container context for the `<main>` shell area. */
export function PreviewPoolProvider({
  containerRef,
  children,
}: {
  containerRef: RefObject<HTMLElement | null>;
  children: ReactNode;
}) {
  const [activeSlot, setActiveSlot] = useState<ActiveSlot | null>(null);

  // Periodically evict stale background previews and enforce memory limits.
  useEffect(() => {
    const sweep = () => previewPool.prune(activeSlot?.key ?? null);
    const interval = window.setInterval(sweep, 15 * 60 * 1000);
    const onVisibility = () => {
      if (document.visibilityState === "visible") sweep();
    };
    document.addEventListener("visibilitychange", onVisibility);
    return () => {
      window.clearInterval(interval);
      document.removeEventListener("visibilitychange", onVisibility);
    };
  }, [activeSlot?.key]);

  return (
    <PreviewHostContext.Provider value={{ containerRef, activeSlot, setActiveSlot }}>
      {children}
    </PreviewHostContext.Provider>
  );
}

/**
 * Keeps opened pull request previews mounted inside `<main>` across route navigations,
 * positioning the active pull request's pane over its slot and hiding background ones.
 */
export function PreviewPoolHost() {
  const ctx = useContext(PreviewHostContext);
  const entries = useSyncExternalStore(previewPool.subscribe, previewPool.getSnapshot, previewPool.getSnapshot);

  if (!ctx || entries.length === 0) return null;

  return (
    <>
      {entries.map((entry) => {
        const visible = ctx.activeSlot?.key === entry.key;
        const rect = visible ? ctx.activeSlot?.rect : null;
        return (
          <div
            key={entry.key}
            className={cn(visible && rect ? "absolute z-10" : "hidden")}
            style={
              visible && rect
                ? { top: rect.top, left: rect.left, width: rect.width, height: rect.height }
                : undefined
            }
          >
            <PooledPreviewPane
              entryKey={entry.key}
              pages={entry.pages}
              initial={entry.initial}
              newTab={entry.newTab}
              openUrl={entry.openUrl}
              visible={visible}
            />
          </div>
        );
      })}
    </>
  );
}

function PooledPreviewPane({
  entryKey,
  pages,
  initial,
  newTab,
  openUrl,
  visible,
}: {
  entryKey: string;
  pages: PreviewPage[];
  initial: PreviewTabs | null;
  newTab: number;
  openUrl: { id: number; url: string } | null;
  visible: boolean;
}) {
  const handleChange = useCallback(
    (tabs: PreviewTabs) => {
      const ref = parsePreviewKey(entryKey);
      if (ref) rememberPreviewTabs(ref, tabs);
      previewPool.setTabCount(entryKey, tabs.urls.length, visible ? entryKey : null);
    },
    [entryKey, visible],
  );

  return (
    <PreviewPane
      pages={pages}
      initial={initial}
      onChange={handleChange}
      newTab={newTab}
      openUrl={openUrl}
      visible={visible}
    />
  );
}

/**
 * Marks where the active pull request's preview should appear. The actual `PreviewPane` stays
 * mounted in `PreviewPoolHost` so switching pull requests keeps iframes alive in memory.
 */
export function PreviewSlot({
  pullRef,
  slotKey,
  pages,
  initial,
  visible,
}: {
  pullRef?: PullRef;
  slotKey?: string;
  pages: PreviewPage[];
  initial: PreviewTabs | null;
  visible: boolean;
}) {
  const ctx = useContext(PreviewHostContext);
  const slotRef = useRef<HTMLDivElement>(null);
  const key = slotKey ?? (pullRef ? previewKey(pullRef) : "preview");

  // Open or refresh the cached preview entry whenever this pull request's Preview tab is active.
  useEffect(() => {
    if (!visible || pages.length === 0) return;
    previewPool.open(key, pages, initial, key);
  }, [visible, key, pages, initial]);

  // Refresh recency when leaving this pull request so its TTL starts from when the user switched away.
  useEffect(() => {
    return () => {
      if (previewPool.has(key)) previewPool.touch(key, null);
    };
  }, [key]);

  // Keep the mounted pane aligned to this slot's exact bounds inside `<main>`.
  useEffect(() => {
    if (!ctx) return;
    const { containerRef, setActiveSlot } = ctx;
    if (!visible) {
      setActiveSlot(null);
      return;
    }

    const measure = () => {
      const slot = slotRef.current;
      const container = containerRef.current;
      if (!slot || !container) return;
      const slotRect = slot.getBoundingClientRect();
      const containerRect = container.getBoundingClientRect();
      setActiveSlot({
        key,
        rect: {
          top: slotRect.top - containerRect.top,
          left: slotRect.left - containerRect.left,
          width: slotRect.width,
          height: slotRect.height,
        },
      });
    };

    measure();
    const observer = new ResizeObserver(measure);
    if (slotRef.current) observer.observe(slotRef.current);
    if (containerRef.current) observer.observe(containerRef.current);
    window.addEventListener("resize", measure);
    return () => {
      observer.disconnect();
      window.removeEventListener("resize", measure);
      setActiveSlot(null);
    };
  }, [ctx, key, visible]);

  return <div ref={slotRef} className={cn("absolute inset-0", !visible && "hidden")} />;
}
