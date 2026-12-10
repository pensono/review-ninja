"use client";

import { X } from "lucide-react";
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";

import {
  layoutFloatingWindows,
  type FloatingPoint,
  type FloatingWindowInput,
  type FloatingWindowPlacement,
} from "@/lib/diff/floating-layout";
import type { ComposerAnchor, FloatingThread, ViewMode } from "@/lib/diff/layout";
import type { DiffSide, PullDetail, ReviewThread } from "@/lib/github/types";
import type { PullActions } from "@/lib/pull-hooks";
import type { CursorSession } from "@/lib/sessions";
import { cn } from "@/lib/util";

import { Composer, ThreadCard } from "./thread";

export const FLOATING_COMPOSER_ID = "__composer__";
const DEFAULT_THREAD_HEIGHT = 160;
const DEFAULT_COMPOSER_HEIGHT = 190;
const ROW_HEIGHT = 20;

function composerTitle(
  composer: ComposerAnchor | "file",
  cursorSession: CursorSession | null | undefined,
): string {
  if (cursorSession) return composer === "file" ? "Reply on file" : "Reply";
  return composer === "file" ? "Comment on file" : "New comment";
}

interface FloatingCommentsLayerProps {
  path: string;
  floatingThreads: readonly FloatingThread[];
  floatingComposer: ComposerAnchor | "file" | null;
  rowToItem: Int32Array;
  measurements: readonly { start: number; end: number }[];
  viewportWidth: number;
  contentHeight: number;
  viewportHeight: number;
  mode: ViewMode;
  splitRatio: number;
  gutterWidth: number;
  pull?: PullDetail;
  actions?: PullActions;
  cursorSession?: CursorSession | null;
  hasPendingReview: boolean;
  canPostToGitHub: boolean;
  focusedId: string | null;
  hoveredId: string | null;
  onFocusWindow: (id: string) => void;
  onHoverWindow: (id: string | null) => void;
  onExpandedChange: (threadId: string, expanded: boolean) => void;
  onSubmitComment: (body: string, publish: boolean) => Promise<void>;
  onSubmitToCursor: (body: string) => Promise<void>;
  onCloseComposer: () => void;
  onMaxBottomChange: (bottom: number) => void;
}

interface MeasuredBoxProps {
  id: string;
  placement: FloatingWindowPlacement;
  zIndex: number;
  onMeasure: (id: string, height: number) => void;
  onFocus: (id: string) => void;
  onHover: (id: string | null) => void;
  children: React.ReactNode;
}

function FloatingBox({ id, placement, zIndex, onMeasure, onFocus, onHover, children }: MeasuredBoxProps) {
  const ref = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const report = () => {
      const next = Math.ceil(el.getBoundingClientRect().height);
      if (next > 0) onMeasure(id, next);
    };
    report();
    const observer = new ResizeObserver(report);
    observer.observe(el);
    return () => observer.disconnect();
  }, [id, onMeasure]);

  return (
    <div
      ref={ref}
      className="pointer-events-auto absolute"
      style={{
        left: Math.round(placement.x),
        top: Math.round(placement.y),
        width: Math.round(placement.width),
        zIndex,
      }}
      onPointerDown={() => onFocus(id)}
      onMouseEnter={() => onHover(id)}
      onMouseLeave={() => onHover(null)}
    >
      {children}
    </div>
  );
}

export function FloatingCommentsLayer({
  path,
  floatingThreads,
  floatingComposer,
  rowToItem,
  measurements,
  viewportWidth,
  contentHeight,
  viewportHeight,
  mode,
  splitRatio,
  gutterWidth,
  pull,
  actions,
  cursorSession,
  hasPendingReview,
  canPostToGitHub,
  focusedId,
  hoveredId,
  onFocusWindow,
  onHoverWindow,
  onExpandedChange,
  onSubmitComment,
  onSubmitToCursor,
  onCloseComposer,
  onMaxBottomChange,
}: FloatingCommentsLayerProps) {
  const [heights, setHeights] = useState<Record<string, number>>({});
  const [dragOffsets, setDragOffsets] = useState<Record<string, FloatingPoint>>({});
  const [zOrder, setZOrder] = useState<string[]>([]);
  const [draggingId, setDraggingId] = useState<string | null>(null);
  const [composerGeneration, setComposerGeneration] = useState(0);
  const [hadComposer, setHadComposer] = useState(floatingComposer !== null);

  if (hadComposer !== (floatingComposer !== null)) {
    setHadComposer(floatingComposer !== null);
    if (floatingComposer !== null) {
      setComposerGeneration((g) => g + 1);
    }
  }
  const composerDragKey = `${FLOATING_COMPOSER_ID}:${composerGeneration}`;

  const bringToFront = useCallback(
    (id: string) => {
      onFocusWindow(id);
      setZOrder((prev) => (prev[prev.length - 1] === id ? prev : [...prev.filter((item) => item !== id), id]));
    },
    [onFocusWindow],
  );

  const onMeasure = useCallback((id: string, height: number) => {
    setHeights((prev) => (Math.abs((prev[id] ?? 0) - height) < 1 ? prev : { ...prev, [id]: height }));
  }, []);

  const anchorYForRow = useCallback(
    (rowIndex: number | null): number | null => {
      if (rowIndex === null) return null;
      const itemIndex = rowToItem[rowIndex] ?? -1;
      if (itemIndex === -1) return null;
      const measured = measurements[itemIndex];
      if (measured) return measured.start + Math.min(ROW_HEIGHT, measured.end - measured.start) / 2;
      return itemIndex * ROW_HEIGHT + ROW_HEIGHT / 2;
    },
    [rowToItem, measurements],
  );

  const inputs = useMemo<FloatingWindowInput[]>(() => {
    const list: FloatingWindowInput[] = [];
    for (const entry of floatingThreads) {
      list.push({
        id: entry.thread.id,
        anchorY: anchorYForRow(entry.rowIndex),
        side: entry.side,
        height: heights[entry.thread.id] ?? DEFAULT_THREAD_HEIGHT,
        dragOffset: dragOffsets[entry.thread.id] ?? null,
      });
    }
    if (floatingComposer !== null) {
      const anchorRow = floatingComposer === "file" ? null : floatingComposer.rowIndex;
      const side: DiffSide = floatingComposer === "file" ? "RIGHT" : floatingComposer.side;
      list.push({
        id: FLOATING_COMPOSER_ID,
        anchorY: anchorYForRow(anchorRow),
        side,
        height: heights[FLOATING_COMPOSER_ID] ?? DEFAULT_COMPOSER_HEIGHT,
        dragOffset: dragOffsets[composerDragKey] ?? null,
      });
    }
    return list;
  }, [floatingThreads, floatingComposer, anchorYForRow, heights, dragOffsets, composerDragKey]);

  const splitX = Math.floor(viewportWidth * splitRatio);
  const placements = useMemo(
    () =>
      layoutFloatingWindows({
        inputs,
        viewportWidth,
        mode,
        splitX,
        gutterWidth,
      }),
    [inputs, viewportWidth, mode, splitX, gutterWidth],
  );

  const placementById = useMemo(() => {
    const map = new Map<string, FloatingWindowPlacement>();
    for (const placement of placements) map.set(placement.id, placement);
    return map;
  }, [placements]);

  // Report the lowest floating window edge so the scroll container stays tall enough for bottom cards.
  useEffect(() => {
    let maxBottom = 0;
    for (const placement of placements) {
      const bottom = Math.ceil(placement.y + placement.height + 24);
      if (bottom > maxBottom) maxBottom = bottom;
    }
    onMaxBottomChange(maxBottom);
  }, [placements, onMaxBottomChange]);

  useEffect(
    () => () => {
      document.documentElement.classList.remove("dragging-floating-comment");
    },
    [],
  );

  const startDrag = useCallback(
    (id: string, offsetKey: string, placement: FloatingWindowPlacement, event: React.PointerEvent) => {
      if (event.button !== 0) return;
      event.preventDefault();
      event.stopPropagation();
      bringToFront(id);
      setDraggingId(id);
      document.documentElement.classList.add("dragging-floating-comment");
      const startX = event.clientX;
      const startY = event.clientY;
      const originOffsetX = placement.x - placement.defaultX;
      const originOffsetY = placement.y - placement.defaultY;

      const onMove = (move: PointerEvent) => {
        const dx = originOffsetX + (move.clientX - startX);
        const dy = originOffsetY + (move.clientY - startY);
        setDragOffsets((prev) => ({ ...prev, [offsetKey]: { x: dx, y: dy } }));
      };
      const onEnd = () => {
        document.documentElement.classList.remove("dragging-floating-comment");
        window.removeEventListener("pointermove", onMove);
        window.removeEventListener("pointerup", onEnd);
        window.removeEventListener("pointercancel", onEnd);
        setDraggingId((current) => (current === id ? null : current));
      };
      window.addEventListener("pointermove", onMove);
      window.addEventListener("pointerup", onEnd);
      window.addEventListener("pointercancel", onEnd);
    },
    [bringToFront],
  );

  const resetPosition = useCallback((offsetKey: string) => {
    setDragOffsets((prev) => {
      if (!(offsetKey in prev)) return prev;
      const next = { ...prev };
      delete next[offsetKey];
      return next;
    });
  }, []);

  if (placements.length === 0 || viewportWidth <= 0) return null;

  const activeId = draggingId ?? hoveredId ?? focusedId;
  const threadById = new Map<string, ReviewThread>();
  for (const entry of floatingThreads) threadById.set(entry.thread.id, entry.thread);

  const svgHeight = Math.max(contentHeight, viewportHeight, ...placements.map((p) => p.y + p.height + 24));

  const zIndexFor = (id: string, fallbackIndex: number) => {
    if (id === draggingId) return 1000;
    if (id === focusedId) return 50 + zOrder.length;
    const pos = zOrder.indexOf(id);
    if (pos !== -1) return 20 + pos;
    return id === FLOATING_COMPOSER_ID ? 18 : 2 + fallbackIndex;
  };

  return (
    <div
      className="pointer-events-none sticky left-0 z-[15] h-0 overflow-visible"
      style={{ width: viewportWidth }}
      aria-label="Floating review comments"
    >
      <svg
        aria-hidden="true"
        className="pointer-events-none absolute top-0 left-0 overflow-visible"
        width={viewportWidth}
        height={svgHeight}
      >
        {placements.map((placement) => {
          const connector = placement.connector;
          if (!connector) return null;
          const isActive = activeId === placement.id;
          const thread = threadById.get(placement.id);
          const isResolved = thread?.isResolved ?? false;
          const d = `M ${connector.anchor.x} ${connector.anchor.y} C ${connector.control1.x} ${connector.control1.y}, ${connector.control2.x} ${connector.control2.y}, ${connector.target.x} ${connector.target.y}`;
          const color = isResolved ? "var(--fg-3)" : "var(--accent)";
          return (
            <g key={placement.id} opacity={isActive ? 0.9 : isResolved ? 0.35 : 0.45}>
              <path
                d={d}
                fill="none"
                stroke={color}
                strokeWidth={isActive ? 1.75 : 1.25}
                strokeLinecap="round"
              />
              <circle cx={connector.anchor.x} cy={connector.anchor.y} r={isActive ? 3.5 : 3} fill={color} />
            </g>
          );
        })}
      </svg>

      {floatingThreads.map((entry, idx) => {
        if (!actions) return null;
        const placement = placementById.get(entry.thread.id);
        if (!placement) return null;
        const isActive = activeId === entry.thread.id;
        return (
          <FloatingBox
            key={entry.thread.id}
            id={entry.thread.id}
            placement={placement}
            zIndex={zIndexFor(entry.thread.id, idx)}
            onMeasure={onMeasure}
            onFocus={bringToFront}
            onHover={onHoverWindow}
          >
            <ThreadCard
              thread={entry.thread}
              hasPendingReview={hasPendingReview}
              actions={actions}
              expanded={true}
              onExpandedChange={onExpandedChange}
              floating={{
                active: isActive,
                onDragStart: (event) => startDrag(entry.thread.id, entry.thread.id, placement, event),
                onResetPosition: () => resetPosition(entry.thread.id),
              }}
            />
          </FloatingBox>
        );
      })}

      {floatingComposer !== null && (() => {
        const placement = placementById.get(FLOATING_COMPOSER_ID);
        if (!placement) return null;
        const isActive = activeId === FLOATING_COMPOSER_ID;
        const title = composerTitle(floatingComposer, cursorSession);
        return (
          <FloatingBox
            id={FLOATING_COMPOSER_ID}
            placement={placement}
            zIndex={zIndexFor(FLOATING_COMPOSER_ID, floatingThreads.length)}
            onMeasure={onMeasure}
            onFocus={bringToFront}
            onHover={onHoverWindow}
          >
            <div
              className={cn(
                "floating-comment-window overflow-hidden rounded-lg border bg-raised font-sans",
                isActive ? "border-accent/60" : "border-line",
              )}
            >
              <div
                className="relative flex h-[26px] cursor-grab items-center gap-1.5 border-b border-line-soft bg-panel px-2.5 text-[11px] text-fg-2 select-none active:cursor-grabbing"
                onPointerDown={(event) => startDrag(FLOATING_COMPOSER_ID, composerDragKey, placement, event)}
                onDoubleClick={() => resetPosition(composerDragKey)}
              >
                <span
                  aria-hidden="true"
                  className={cn(
                    "pointer-events-none absolute top-1/2 left-1/2 h-[3px] w-7 -translate-x-1/2 -translate-y-1/2 rounded-full transition-colors",
                    isActive ? "bg-fg-3/50" : "bg-fg-3/30",
                  )}
                />
                <span className="truncate font-medium">{title}</span>
                {cursorSession && (
                  <>
                    <span className="opacity-50">·</span>
                    <span className="truncate text-fg-3">{cursorSession.name}</span>
                  </>
                )}
                <div className="ml-auto flex items-center" onPointerDown={(e) => e.stopPropagation()}>
                  <button
                    type="button"
                    aria-label="Close comment composer"
                    title="Cancel (Esc)"
                    className="flex size-5 items-center justify-center rounded text-fg-3 hover:bg-hover hover:text-fg"
                    onClick={onCloseComposer}
                  >
                    <X size={12} />
                  </button>
                </div>
              </div>
              <div className="p-3">
                <Composer
                  draftKey={`new:${pull?.id ?? cursorSession?.id ?? "local"}:${path}`}
                  placeholder={cursorSession ? "Send a reply to Grok Build" : "Leave a comment"}
                  hasPendingReview={hasPendingReview}
                  onSubmit={onSubmitComment}
                  onCancel={onCloseComposer}
                  onSendToCursor={cursorSession ? onSubmitToCursor : undefined}
                  canPostToGitHub={canPostToGitHub}
                />
              </div>
            </div>
          </FloatingBox>
        );
      })()}
    </div>
  );
}
