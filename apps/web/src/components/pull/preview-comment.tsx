"use client";

import { AlertTriangle, Crop, ImagePlus, MessageSquareText, Trash2 } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";

import { Button, IconButton, Kbd, Spinner } from "@/components/ui";
import { api } from "@/lib/api";
import {
  MAX_IMAGE_BYTES,
  formatPreviewComment,
  isSupportedImageFile,
  shortPreviewPageLabel,
} from "@/lib/attachments";
import type { PullRef } from "@/lib/github/types";

import { MentionTextarea } from "./mention-textarea";
import { useDismiss } from "./pull-header";

interface CapturedScreenshot {
  file: File;
  previewUrl: string;
  pageUrl: string | null;
  viewportLabel: string | null;
}

interface CropRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

interface CropTargetStatic {
  fromElement(element: Element): Promise<unknown>;
}

interface BrowserCaptureVideoTrack extends MediaStreamTrack {
  cropTo?: (target: unknown) => Promise<void>;
}

function getActivePreviewMeta(): {
  element: HTMLElement | null;
  pageUrl: string | null;
  viewportLabel: string | null;
} {
  const element = document.querySelector<HTMLElement>('[data-preview-frame="active"]');
  if (!element) return { element: null, pageUrl: null, viewportLabel: null };
  return {
    element,
    pageUrl: element.dataset.previewUrl || null,
    viewportLabel: element.dataset.previewViewport || null,
  };
}

function screenshotFilename(pageUrl: string | null): string {
  if (!pageUrl) return "preview-screenshot.png";
  try {
    const slug = new URL(pageUrl).pathname
      .replace(/^\/+|\/+$/g, "")
      .replace(/\//g, "-")
      .replace(/[^a-zA-Z0-9_-]/g, "")
      .slice(0, 32);
    return slug ? `preview-${slug}.png` : "preview-screenshot.png";
  } catch {
    return "preview-screenshot.png";
  }
}

/**
 * Captures the active preview iframe (optionally cropped to a user-selected rect in frame-local CSS pixels)
 * using `getDisplayMedia` with W3C Region Capture (`CropTarget`) when available.
 */
async function capturePreviewFrame(
  target: HTMLElement | null,
  pageUrl: string | null,
  cropRect: CropRect | null,
): Promise<File> {
  if (!navigator.mediaDevices?.getDisplayMedia) {
    throw new Error("This browser does not support tab capture. Paste or drop a screenshot below.");
  }

  const stream = await navigator.mediaDevices.getDisplayMedia({
    video: { displaySurface: "browser" } as MediaTrackConstraints,
    audio: false,
    preferCurrentTab: true,
    selfBrowserSurface: "include",
  } as DisplayMediaStreamOptions);

  try {
    const track = stream.getVideoTracks()[0] as BrowserCaptureVideoTrack | undefined;
    if (!track) throw new Error("No video track available for screenshot.");

    let croppedToElement = false;
    const cropTargetApi = (globalThis as unknown as { CropTarget?: CropTargetStatic }).CropTarget;
    if (target && cropTargetApi?.fromElement && typeof track.cropTo === "function") {
      try {
        const cropTarget = await cropTargetApi.fromElement(target);
        await track.cropTo(cropTarget);
        croppedToElement = true;
      } catch {
        // Browser declined CropTarget; fall back to canvas cropping when possible.
      }
    }

    const video = document.createElement("video");
    video.srcObject = stream;
    video.muted = true;
    video.playsInline = true;
    await video.play();
    await new Promise<void>((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve())));

    const vw = video.videoWidth;
    const vh = video.videoHeight;
    if (!vw || !vh) throw new Error("Could not read video frame from tab capture.");

    let sx = 0;
    let sy = 0;
    let sw = vw;
    let sh = vh;
    const displaySurface = track.getSettings().displaySurface;

    if (croppedToElement && target && cropRect && cropRect.width >= 12 && cropRect.height >= 12) {
      const rect = target.getBoundingClientRect();
      const scaleX = vw / Math.max(rect.width, 1);
      const scaleY = vh / Math.max(rect.height, 1);
      sx = Math.max(0, Math.round(cropRect.x * scaleX));
      sy = Math.max(0, Math.round(cropRect.y * scaleY));
      sw = Math.max(1, Math.min(vw - sx, Math.round(cropRect.width * scaleX)));
      sh = Math.max(1, Math.min(vh - sy, Math.round(cropRect.height * scaleY)));
    } else if (!croppedToElement && target && displaySurface === "browser") {
      const rect = target.getBoundingClientRect();
      const scaleX = vw / Math.max(window.innerWidth, 1);
      const scaleY = vh / Math.max(window.innerHeight, 1);
      const localX = cropRect && cropRect.width >= 12 && cropRect.height >= 12 ? cropRect.x : 0;
      const localY = cropRect && cropRect.width >= 12 && cropRect.height >= 12 ? cropRect.y : 0;
      const localW = cropRect && cropRect.width >= 12 && cropRect.height >= 12 ? cropRect.width : rect.width;
      const localH = cropRect && cropRect.width >= 12 && cropRect.height >= 12 ? cropRect.height : rect.height;
      const rx = Math.max(0, Math.round((rect.left + localX) * scaleX));
      const ry = Math.max(0, Math.round((rect.top + localY) * scaleY));
      const rw = Math.min(vw - rx, Math.round(localW * scaleX));
      const rh = Math.min(vh - ry, Math.round(localH * scaleY));
      if (rw >= 16 && rh >= 16) {
        sx = rx;
        sy = ry;
        sw = rw;
        sh = rh;
      }
    }

    const canvas = document.createElement("canvas");
    canvas.width = sw;
    canvas.height = sh;
    const ctx = canvas.getContext("2d");
    if (!ctx) throw new Error("Canvas context unavailable.");
    ctx.drawImage(video, sx, sy, sw, sh, 0, 0, sw, sh);

    const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, "image/png"));
    if (!blob) throw new Error("Could not encode screenshot as PNG.");
    return new File([blob], screenshotFilename(pageUrl), { type: "image/png" });
  } finally {
    for (const track of stream.getTracks()) track.stop();
  }
}

/** Interactive drag-to-select overlay positioned directly over the active preview iframe. */
function PreviewRegionOverlay({
  bounds,
  onSelect,
  onCancel,
}: {
  bounds: DOMRect;
  onSelect: (rect: CropRect | null) => void;
  onCancel: () => void;
}) {
  const [start, setStart] = useState<{ x: number; y: number } | null>(null);
  const [current, setCurrent] = useState<{ x: number; y: number } | null>(null);

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        onCancel();
      }
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => window.removeEventListener("keydown", onKeyDown, true);
  }, [onCancel]);

  const selection: CropRect | null =
    start && current
      ? {
          x: Math.min(start.x, current.x),
          y: Math.min(start.y, current.y),
          width: Math.abs(current.x - start.x),
          height: Math.abs(current.y - start.y),
        }
      : null;

  const toLocal = (clientX: number, clientY: number) => ({
    x: Math.max(0, Math.min(clientX - bounds.left, bounds.width)),
    y: Math.max(0, Math.min(clientY - bounds.top, bounds.height)),
  });

  return createPortal(
    <div
      role="region"
      aria-label="Select screenshot area"
      style={{
        position: "fixed",
        left: bounds.left,
        top: bounds.top,
        width: bounds.width,
        height: bounds.height,
      }}
      className="z-50 cursor-crosshair select-none overflow-hidden"
      onPointerDown={(event) => {
        event.preventDefault();
        event.currentTarget.setPointerCapture(event.pointerId);
        const point = toLocal(event.clientX, event.clientY);
        setStart(point);
        setCurrent(point);
      }}
      onPointerMove={(event) => {
        if (!start) return;
        setCurrent(toLocal(event.clientX, event.clientY));
      }}
      onPointerUp={(event) => {
        if (!start) return;
        const end = toLocal(event.clientX, event.clientY);
        const rect: CropRect = {
          x: Math.min(start.x, end.x),
          y: Math.min(start.y, end.y),
          width: Math.abs(end.x - start.x),
          height: Math.abs(end.y - start.y),
        };
        setStart(null);
        setCurrent(null);
        onSelect(rect.width >= 12 && rect.height >= 12 ? rect : null);
      }}
    >
      {selection && selection.width >= 4 && selection.height >= 4 ? (
        <div
          style={{
            left: selection.x,
            top: selection.y,
            width: selection.width,
            height: selection.height,
            boxShadow: "0 0 0 9999px rgba(0, 0, 0, 0.34)",
          }}
          className="pointer-events-none absolute border-[1.5px] border-white"
        >
          {selection.width >= 12 && selection.height >= 12 && (
            <span className="absolute -top-6 left-1/2 -translate-x-1/2 whitespace-nowrap rounded-full bg-black/75 px-2 py-0.5 font-mono text-[11px] font-medium text-white">
              {Math.round(selection.width)} × {Math.round(selection.height)}
            </span>
          )}
        </div>
      ) : (
        <div className="pointer-events-none absolute inset-0 bg-black/32" />
      )}

      <div className="pointer-events-none absolute top-3 left-1/2 -translate-x-1/2">
        <span className="inline-flex items-center gap-1.5 whitespace-nowrap rounded-full bg-black/75 px-3 py-1 text-[11.5px] font-medium text-white shadow">
          <Crop size={12} />
          Drag to capture an area · Click for full page · Esc to cancel
        </span>
      </div>
    </div>,
    document.body,
  );
}

/**
 * Top-bar comment bubble button and popover on the Preview tab for selecting a screenshot area and posting a PR comment.
 */
export function PreviewCommentControl({
  pullRef,
  onComment,
}: {
  pullRef: PullRef;
  onComment: (body: string) => Promise<void>;
}) {
  const rootRef = useRef<HTMLDivElement>(null);
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const [open, setOpen] = useState(false);
  const [selectingBounds, setSelectingBounds] = useState<DOMRect | null>(null);
  const [capturing, setCapturing] = useState(false);
  const [posting, setPosting] = useState(false);
  const [screenshot, setScreenshot] = useState<CapturedScreenshot | null>(null);
  const [text, setText] = useState("");
  const [includePageUrl, setIncludePageUrl] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useDismiss(open, rootRef, () => setOpen(false));

  const setNewScreenshot = useCallback((next: CapturedScreenshot | null) => {
    setScreenshot((prev) => {
      if (prev) URL.revokeObjectURL(prev.previewUrl);
      return next;
    });
  }, []);

  useEffect(() => {
    return () => {
      setScreenshot((prev) => {
        if (prev) URL.revokeObjectURL(prev.previewUrl);
        return null;
      });
    };
  }, []);

  const attachFile = useCallback(
    (file: File) => {
      if (!isSupportedImageFile(file)) {
        setError("Unsupported image format. Use PNG, JPEG, GIF, WebP, or SVG.");
        return;
      }
      if (file.size === 0) {
        setError("The image file is empty.");
        return;
      }
      if (file.size > MAX_IMAGE_BYTES) {
        setError("Image exceeds GitHub's 10 MB limit.");
        return;
      }
      const meta = getActivePreviewMeta();
      setError(null);
      setNewScreenshot({
        file,
        previewUrl: URL.createObjectURL(file),
        pageUrl: meta.pageUrl,
        viewportLabel: meta.viewportLabel,
      });
    },
    [setNewScreenshot],
  );

  const capture = useCallback(
    async (cropRect: CropRect | null) => {
      const meta = getActivePreviewMeta();
      setCapturing(true);
      setError(null);
      // Let the selection overlay finish unmounting before grabbing the tab pixels.
      await new Promise<void>((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve())));
      try {
        const file = await capturePreviewFrame(meta.element, meta.pageUrl, cropRect);
        setNewScreenshot({
          file,
          previewUrl: URL.createObjectURL(file),
          pageUrl: meta.pageUrl,
          viewportLabel: meta.viewportLabel,
        });
        setOpen(true);
        requestAnimationFrame(() => textareaRef.current?.focus());
      } catch (err: unknown) {
        setOpen(true);
        if (err instanceof DOMException && err.name === "NotAllowedError") {
          setError("Screen capture was cancelled. You can retry or paste/drop a screenshot below.");
        } else {
          setError(err instanceof Error ? err.message : "Could not capture preview screenshot.");
        }
      } finally {
        setCapturing(false);
      }
    },
    [setNewScreenshot],
  );

  const startRegionSelection = useCallback(() => {
    setOpen(false);
    setError(null);
    const meta = getActivePreviewMeta();
    const bounds = meta.element?.getBoundingClientRect();
    if (bounds && bounds.width >= 32 && bounds.height >= 32) {
      setSelectingBounds(bounds);
    } else {
      void capture(null);
    }
  }, [capture]);

  const handleToggle = () => {
    if (selectingBounds) {
      setSelectingBounds(null);
      return;
    }
    if (open) {
      setOpen(false);
      return;
    }
    setNewScreenshot(null);
    startRegionSelection();
  };

  const canPost = Boolean(screenshot || text.trim() !== "");

  const submit = async () => {
    if (!canPost || posting) return;
    setPosting(true);
    setError(null);
    try {
      let imageUrl: string | null = null;
      if (screenshot) {
        const uploaded = await api.uploadAttachment(pullRef, screenshot.file);
        imageUrl = uploaded.url;
      }
      const meta = getActivePreviewMeta();
      const body = formatPreviewComment({
        text,
        imageUrl,
        filename: screenshot?.file.name,
        pageUrl: screenshot?.pageUrl ?? meta.pageUrl,
        viewportLabel: screenshot?.viewportLabel ?? meta.viewportLabel,
        includePageUrl,
      });
      await onComment(body);
      setText("");
      setNewScreenshot(null);
      setOpen(false);
    } catch (err: unknown) {
      setError(err instanceof Error ? err.message : "Could not post comment.");
    } finally {
      setPosting(false);
    }
  };

  const activePageUrl = screenshot?.pageUrl ?? null;
  const active = Boolean(selectingBounds || open);

  return (
    <div ref={rootRef} className="relative">
      <IconButton
        label={selectingBounds ? "Cancel screenshot selection (Esc)" : "Screenshot an area and comment"}
        active={active}
        aria-pressed={active}
        aria-expanded={open}
        aria-haspopup="dialog"
        disabled={capturing}
        className={active ? "text-accent enabled:hover:text-accent" : "text-fg"}
        onClick={handleToggle}
      >
        {capturing ? <Spinner size={14} /> : <MessageSquareText size={15} />}
      </IconButton>

      {selectingBounds && (
        <PreviewRegionOverlay
          bounds={selectingBounds}
          onSelect={(rect) => {
            setSelectingBounds(null);
            void capture(rect);
          }}
          onCancel={() => {
            setSelectingBounds(null);
            if (screenshot) setOpen(true);
          }}
        />
      )}

      {open && (
        <div
          role="dialog"
          aria-label="Comment on preview"
          className="absolute top-full right-0 z-40 mt-2 w-[420px] rounded-xl border border-line bg-raised p-3.5 text-xs text-fg shadow-popover"
        >
          <div className="mb-2.5 flex items-center gap-2">
            <MessageSquareText size={13} className="shrink-0 text-accent" />
            <span className="font-semibold text-[12.5px]">Comment on Preview</span>
            {activePageUrl && (
              <span className="ml-auto max-w-[190px] truncate font-mono text-[11px] text-fg-2" title={activePageUrl}>
                {shortPreviewPageLabel(activePageUrl)}
              </span>
            )}
            {screenshot?.viewportLabel && (
              <span className="shrink-0 rounded-full bg-active px-1.5 py-0.5 text-[10.5px] font-medium text-fg-2">
                {screenshot.viewportLabel}
              </span>
            )}
          </div>

          <div
            onDragOver={(event) => {
              if (Array.from(event.dataTransfer.types).includes("Files")) {
                event.preventDefault();
                event.dataTransfer.dropEffect = "copy";
              }
            }}
            onDrop={(event) => {
              const file = Array.from(event.dataTransfer.files).find(isSupportedImageFile);
              if (file) {
                event.preventDefault();
                attachFile(file);
              }
            }}
            className="relative mb-2.5 overflow-hidden rounded-md border border-line bg-panel"
          >
            {screenshot ? (
              // eslint-disable-next-line @next/next/no-img-element
              <img
                src={screenshot.previewUrl}
                alt="Captured preview screenshot"
                className="max-h-48 w-full object-contain"
              />
            ) : (
              <div className="flex h-28 flex-col items-center justify-center gap-1.5 px-4 text-center text-fg-3">
                <ImagePlus size={18} />
                <span>Select an area or drop / paste a screenshot here</span>
              </div>
            )}

            <div className="absolute top-1.5 right-1.5 flex items-center gap-1">
              <button
                type="button"
                disabled={capturing || posting}
                onClick={startRegionSelection}
                className="inline-flex items-center gap-1 rounded-full border border-line bg-raised/90 px-2 py-0.5 text-[11px] font-medium text-fg shadow-sm backdrop-blur hover:bg-hover disabled:opacity-50"
              >
                <Crop size={10.5} />
                {screenshot ? "Retake" : "Select area"}
              </button>
              {screenshot && (
                <button
                  type="button"
                  aria-label="Remove screenshot"
                  disabled={posting}
                  onClick={() => setNewScreenshot(null)}
                  className="inline-flex items-center justify-center rounded-full border border-line bg-raised/90 p-1 text-fg-2 shadow-sm backdrop-blur hover:bg-hover hover:text-fg disabled:opacity-50"
                >
                  <Trash2 size={10.5} />
                </button>
              )}
            </div>
          </div>

          <MentionTextarea
            ref={textareaRef}
            value={text}
            placeholder="Write a comment about this page…"
            rows={3}
            disabled={posting}
            onValueChange={setText}
            onKeyDown={(event) => {
              if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
                event.preventDefault();
                void submit();
              } else if (event.key === "Escape") {
                event.preventDefault();
                setOpen(false);
              }
            }}
            className="selectable w-full resize-none rounded-md border border-line bg-bg px-2.5 py-2 text-[13px] leading-snug outline-none placeholder:text-fg-3 focus:border-accent"
          />

          {error && (
            <div role="alert" className="mt-2 flex items-center gap-1.5 text-[11px] text-danger">
              <AlertTriangle size={12} className="shrink-0" />
              <span>{error}</span>
            </div>
          )}

          <div className="mt-2.5 flex items-center gap-2">
            {activePageUrl ? (
              <label className="mr-auto flex cursor-pointer items-center gap-1.5 text-[11.5px] text-fg-2 select-none">
                <input
                  type="checkbox"
                  checked={includePageUrl}
                  onChange={(event) => setIncludePageUrl(event.target.checked)}
                  className="rounded border-line accent-accent"
                />
                <span>Link page</span>
              </label>
            ) : (
              <span className="mr-auto flex items-center gap-1 text-[11px] text-fg-3">
                <Kbd>⌘</Kbd>
                <Kbd>↵</Kbd>
                <span className="ml-0.5">to comment</span>
              </span>
            )}
            <Button variant="ghost" size="sm" disabled={posting} onClick={() => setOpen(false)}>
              Cancel
            </Button>
            <Button variant="primary" size="sm" busy={posting} disabled={!canPost} onClick={() => void submit()}>
              Comment
            </Button>
          </div>
        </div>
      )}
    </div>
  );
}
