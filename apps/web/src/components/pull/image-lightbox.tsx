"use client";

import { ExternalLink, X, ZoomIn, ZoomOut } from "lucide-react";
import { type MouseEvent, type PointerEvent, useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { canPan, clampDragPan, MAX_ZOOM, MIN_ZOOM, type Point, type Size, steppedZoom, zoomAtPoint } from "@/lib/lightbox-zoom";

export interface LightboxImage {
  /** Overview image URL shown immediately while any higher-resolution `fullSrc` loads. */
  src: string;
  /** Optional linked full-resolution image URL (`<a href="full.png"><img src="thumb.png"></a>`). */
  fullSrc?: string | null;
  alt: string;
  href: string | null;
}

/**
 * Full-viewport overlay showing an enlarged Markdown image or Mermaid diagram
 * with zoom, pan, keyboard shortcuts (Esc, +, -, 0), and backdrop dismissal.
 */
export function ImageLightbox({ image, onClose }: { image: LightboxImage; onClose: () => void }) {
  const [view, setView] = useState<{ zoom: number; pan: Point }>({ zoom: 1, pan: { x: 0, y: 0 } });
  const [dragging, setDragging] = useState(false);
  const [loadedFull, setLoadedFull] = useState<{ src: string; width: number; height: number } | null>(null);
  const [loadedNatural, setLoadedNatural] = useState<{ src: string; width: number; height: number } | null>(null);
  const [viewport, setViewport] = useState<Size>(() => ({
    width: typeof window === "undefined" ? 1200 : window.innerWidth,
    height: typeof window === "undefined" ? 800 : window.innerHeight,
  }));
  const containerRef = useRef<HTMLDivElement | null>(null);
  const pointerRef = useRef<Point | null>(null);
  const dragStart = useRef<{ x: number; y: number; panX: number; panY: number } | null>(null);

  useEffect(() => {
    const onResize = () => setViewport({ width: window.innerWidth, height: window.innerHeight });
    window.addEventListener("resize", onResize);
    return () => window.removeEventListener("resize", onResize);
  }, []);

  // Show the overview image immediately, then swap in a linked full-resolution URL once loaded.
  useEffect(() => {
    const fullSrc = image.fullSrc;
    if (!fullSrc || fullSrc === image.src) return;
    let cancelled = false;
    const preloader = new window.Image();
    preloader.onload = () => {
      if (cancelled) return;
      setLoadedFull({ src: fullSrc, width: preloader.naturalWidth, height: preloader.naturalHeight });
    };
    preloader.src = fullSrc;
    return () => {
      cancelled = true;
    };
  }, [image.src, image.fullSrc]);

  const upgraded = image.fullSrc && loadedFull?.src === image.fullSrc ? loadedFull : null;
  const activeSrc = upgraded ? upgraded.src : image.src;
  const natural =
    upgraded && upgraded.width > 0 && upgraded.height > 0
      ? { width: upgraded.width, height: upgraded.height }
      : loadedNatural?.src === activeSrc
        ? { width: loadedNatural.width, height: loadedNatural.height }
        : null;

  const caption = image.alt.trim();
  const isSvg = activeSrc.startsWith("data:image/svg+xml") || /\.svg(?:[?#]|$)/i.test(activeSrc);
  const fitSize: Size | null = (() => {
    if (!natural || natural.width <= 0 || natural.height <= 0) return null;
    const maxW = Math.max(viewport.width - 80, 120);
    const maxH = Math.max(viewport.height - 112, 120);
    const fitScale = Math.min(maxW / natural.width, maxH / natural.height);
    // Vector SVGs scale crisply to the viewport; cap raster Fit at 1:1 native pixels to avoid blurry upscaling.
    const scale = isSvg ? fitScale : Math.min(fitScale, 1);
    return { width: Math.floor(natural.width * scale), height: Math.floor(natural.height * scale) };
  })();

  const fitWidth = fitSize ? fitSize.width : Math.max(viewport.width - 80, 120);
  const fitHeight = fitSize ? fitSize.height : Math.max(viewport.height - 112, 120);
  const effectiveFit: Size = { width: fitWidth, height: fitHeight };

  const zoom = view.zoom;
  const pan = view.pan;
  const pannable = canPan(zoom, pan);

  const reset = useCallback(() => {
    setView({ zoom: 1, pan: { x: 0, y: 0 } });
  }, []);

  const zoomToward = useCallback(
    (targetZoomOrFactor: number, mode: "factor" | "target", anchor: Point) => {
      const vp = { width: viewport.width, height: viewport.height };
      setView((prev) =>
        zoomAtPoint({
          currentZoom: prev.zoom,
          targetZoom: mode === "factor" ? prev.zoom * targetZoomOrFactor : targetZoomOrFactor,
          pan: prev.pan,
          anchor,
          viewportSize: vp,
        }),
      );
    },
    [viewport.width, viewport.height],
  );

  const stepZoom = useCallback(
    (direction: 1 | -1, anchor: Point) => {
      const vp = { width: viewport.width, height: viewport.height };
      setView((prev) =>
        zoomAtPoint({
          currentZoom: prev.zoom,
          targetZoom: steppedZoom(prev.zoom, direction),
          pan: prev.pan,
          anchor,
          viewportSize: vp,
        }),
      );
    },
    [viewport.width, viewport.height],
  );

  const stepZoomAtCenter = useCallback(
    (direction: 1 | -1) => {
      stepZoom(direction, { x: viewport.width / 2, y: viewport.height / 2 });
    },
    [stepZoom, viewport.width, viewport.height],
  );

  const stepZoomAtCursorOrCenter = useCallback(
    (direction: 1 | -1) => {
      const pt = pointerRef.current;
      const inControlsArea = pt !== null && pt.x >= viewport.width - 280 && pt.y <= 64;
      const anchor = pt && !inControlsArea ? pt : { x: viewport.width / 2, y: viewport.height / 2 };
      stepZoom(direction, anchor);
    },
    [stepZoom, viewport.width, viewport.height],
  );

  useEffect(() => {
    const el = containerRef.current;
    if (!el) return;
    const fit = { width: fitWidth, height: fitHeight };
    const onWheel = (event: WheelEvent) => {
      event.preventDefault();
      const rect = el.getBoundingClientRect();
      const vp = { width: rect.width, height: rect.height };
      if (event.ctrlKey || event.metaKey) {
        if (event.deltaY === 0) return;
        const sensitivity = event.deltaMode === 1 ? 0.12 : 0.01;
        const factor = Math.exp(-event.deltaY * sensitivity);
        const anchor = { x: event.clientX - rect.left, y: event.clientY - rect.top };
        setView((prev) =>
          zoomAtPoint({
            currentZoom: prev.zoom,
            targetZoom: prev.zoom * factor,
            pan: prev.pan,
            anchor,
            viewportSize: vp,
          }),
        );
        return;
      }
      setView((prev) => {
        if (!canPan(prev.zoom, prev.pan)) return prev;
        const scale = event.deltaMode === 1 ? 16 : 1;
        return {
          zoom: prev.zoom,
          pan: clampDragPan(
            { x: prev.pan.x - event.deltaX * scale, y: prev.pan.y - event.deltaY * scale },
            prev.zoom,
            fit,
            vp,
          ),
        };
      });
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, [fitWidth, fitHeight]);

  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        onClose();
      } else if (event.key === "+" || event.key === "=") {
        event.preventDefault();
        stepZoomAtCursorOrCenter(1);
      } else if (event.key === "-" || event.key === "_") {
        event.preventDefault();
        stepZoomAtCursorOrCenter(-1);
      } else if (event.key === "0") {
        event.preventDefault();
        reset();
      }
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => {
      window.removeEventListener("keydown", onKeyDown, true);
      previous?.focus?.();
    };
  }, [onClose, stepZoomAtCursorOrCenter, reset]);

  const handleImageDoubleClick = (event: MouseEvent<HTMLImageElement>) => {
    event.stopPropagation();
    if (zoom > 1.05) {
      reset();
    } else {
      const rect = containerRef.current?.getBoundingClientRect();
      const anchor = rect
        ? { x: event.clientX - rect.left, y: event.clientY - rect.top }
        : { x: event.clientX, y: event.clientY };
      zoomToward(2, "target", anchor);
    }
  };

  const handlePointerDown = (event: PointerEvent<HTMLImageElement>) => {
    if (!pannable || event.button !== 0) return;
    event.preventDefault();
    event.currentTarget.setPointerCapture(event.pointerId);
    dragStart.current = { x: event.clientX, y: event.clientY, panX: pan.x, panY: pan.y };
    setDragging(true);
  };

  const handlePointerMove = (event: PointerEvent<HTMLImageElement>) => {
    const start = dragStart.current;
    if (!start) return;
    setView((prev) => ({
      zoom: prev.zoom,
      pan: clampDragPan(
        {
          x: start.panX + (event.clientX - start.x),
          y: start.panY + (event.clientY - start.y),
        },
        prev.zoom,
        effectiveFit,
        viewport,
      ),
    }));
  };

  const handlePointerUp = () => {
    dragStart.current = null;
    setDragging(false);
  };

  const displayWidth = fitSize ? Math.round(fitSize.width * zoom) : undefined;
  const displayHeight = fitSize ? Math.round(fitSize.height * zoom) : undefined;

  return createPortal(
    <div
      ref={containerRef}
      role="dialog"
      aria-modal="true"
      aria-label={caption || "Enlarged image"}
      className="fixed inset-0 z-50 flex items-center justify-center overflow-hidden bg-black/75 p-10 backdrop-blur-[2px]"
      onPointerMove={(event) => {
        const rect = event.currentTarget.getBoundingClientRect();
        pointerRef.current = { x: event.clientX - rect.left, y: event.clientY - rect.top };
      }}
      onPointerLeave={() => {
        pointerRef.current = null;
      }}
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <div className="fixed top-4 right-4 z-10 flex items-center gap-0.5 rounded-lg border border-line bg-raised/95 p-1 text-fg shadow-popover backdrop-blur-md">
        <button
          type="button"
          onClick={() => stepZoomAtCenter(-1)}
          disabled={zoom <= MIN_ZOOM + 0.01}
          title="Zoom out (-)"
          aria-label="Zoom out"
          className="inline-flex size-7 items-center justify-center rounded-md text-fg-2 hover:bg-hover hover:text-fg disabled:opacity-40"
        >
          <ZoomOut size={14} />
        </button>
        <button
          type="button"
          onClick={reset}
          title="Reset zoom (0)"
          className="inline-flex h-7 min-w-11 items-center justify-center rounded-md px-1.5 font-mono text-[11px] font-medium text-fg-2 hover:bg-hover hover:text-fg"
        >
          {Math.abs(zoom - 1) < 0.01 ? "Fit" : `${Math.round(zoom * 100)}%`}
        </button>
        <button
          type="button"
          onClick={() => stepZoomAtCenter(1)}
          disabled={zoom >= MAX_ZOOM - 0.01}
          title="Zoom in (+)"
          aria-label="Zoom in"
          className="inline-flex size-7 items-center justify-center rounded-md text-fg-2 hover:bg-hover hover:text-fg disabled:opacity-40"
        >
          <ZoomIn size={14} />
        </button>
        {image.href && (
          <>
            <div className="mx-1 h-4 w-px bg-line" />
            <a
              href={image.href}
              target="_blank"
              rel="noopener noreferrer"
              title="Open image in new tab"
              aria-label="Open image in new tab"
              className="inline-flex size-7 items-center justify-center rounded-md text-fg-2 hover:bg-hover hover:text-fg"
            >
              <ExternalLink size={14} />
            </a>
          </>
        )}
        <div className="mx-1 h-4 w-px bg-line" />
        <button
          type="button"
          onClick={onClose}
          title="Close (Esc)"
          aria-label="Close"
          className="inline-flex size-7 items-center justify-center rounded-md text-fg-2 hover:bg-hover hover:text-fg"
        >
          <X size={14} />
        </button>
      </div>

      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img
        src={activeSrc}
        alt={caption}
        draggable={false}
        onLoad={(event) => {
          const el = event.currentTarget;
          if (el.naturalWidth > 0 && el.naturalHeight > 0) {
            setLoadedNatural({ src: activeSrc, width: el.naturalWidth, height: el.naturalHeight });
          }
        }}
        onDoubleClick={handleImageDoubleClick}
        onPointerDown={handlePointerDown}
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerUp}
        onPointerCancel={handlePointerUp}
        style={{
          width: displayWidth ? `${displayWidth}px` : undefined,
          height: displayHeight ? `${displayHeight}px` : undefined,
          maxWidth: displayWidth ? "none" : "calc(100vw - 5rem)",
          maxHeight: displayHeight ? "none" : "calc(100vh - 7rem)",
          transform: `translate3d(${pan.x}px, ${pan.y}px, 0)`,
        }}
        className={
          "shrink-0 select-none rounded-lg bg-bg object-contain shadow-2xl " +
          (dragging ? "cursor-grabbing" : pannable ? "cursor-grab" : "cursor-zoom-in")
        }
      />

      {caption && (
        <div className="fixed bottom-4 left-1/2 z-10 max-w-[min(calc(100vw-4rem),620px)] -translate-x-1/2 truncate rounded-lg border border-line bg-raised/95 px-3 py-1.5 text-xs text-fg shadow-popover backdrop-blur-md">
          {caption}
        </div>
      )}
    </div>,
    document.body,
  );
}
