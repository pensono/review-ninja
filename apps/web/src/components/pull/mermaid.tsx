"use client";

import { Check, Code2, Copy, Eye } from "lucide-react";
import { memo, useEffect, useState, useSyncExternalStore, type MouseEvent } from "react";

import type { LightboxImage } from "@/components/pull/image-lightbox";
import { getCachedMermaidDataUrl, renderMermaidDataUrl } from "@/lib/mermaid";
import { cn } from "@/lib/util";

const DARK_QUERY = "(prefers-color-scheme: dark)";

function subscribeDarkMode(onStoreChange: () => void): () => void {
  const mql = window.matchMedia(DARK_QUERY);
  mql.addEventListener("change", onStoreChange);
  return () => mql.removeEventListener("change", onStoreChange);
}

function getDarkModeSnapshot(): boolean {
  return window.matchMedia(DARK_QUERY).matches;
}

function useDarkMode(): boolean {
  return useSyncExternalStore(subscribeDarkMode, getDarkModeSnapshot, () => false);
}

interface RenderState {
  key: string;
  dataUrl: string | null;
  error: string | null;
}

export const MermaidDiagram = memo(function MermaidDiagram({
  source,
  originalHtml,
  onOpenImage,
}: {
  source: string;
  originalHtml: string;
  onOpenImage?: (image: LightboxImage) => void;
}) {
  const dark = useDarkMode();
  const renderKey = `${dark ? "d" : "l"}\0${source}`;
  const cached = getCachedMermaidDataUrl(source, dark);

  const [state, setState] = useState<RenderState>(() => ({
    key: renderKey,
    dataUrl: cached ?? null,
    error: null,
  }));
  const [showSource, setShowSource] = useState(false);
  const [copied, setCopied] = useState(false);

  useEffect(() => {
    if (cached !== undefined) return;
    let cancelled = false;
    renderMermaidDataUrl(source, dark)
      .then((dataUrl) => {
        if (!cancelled) setState({ key: renderKey, dataUrl, error: null });
      })
      .catch((err: unknown) => {
        if (!cancelled) {
          const message = err instanceof Error ? err.message : "Could not render diagram";
          setState({ key: renderKey, dataUrl: null, error: message });
        }
      });
    return () => {
      cancelled = true;
    };
  }, [source, dark, renderKey, cached]);

  const dataUrl = cached ?? (state.key === renderKey ? state.dataUrl : null);
  const error = cached !== undefined ? null : state.key === renderKey ? state.error : null;

  const copySource = () => {
    void navigator.clipboard.writeText(source).then(() => {
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1500);
    });
  };

  if (error) {
    return (
      <div className="mermaid-fallback my-2.5">
        <div dangerouslySetInnerHTML={{ __html: originalHtml }} />
        <p className="mt-1 text-[11px] text-fg-3">Could not render Mermaid diagram</p>
      </div>
    );
  }

  return (
    <div className="mermaid-card group relative my-2.5 rounded-lg border border-line bg-panel/60">
      <div
        className={cn(
          "select-none absolute top-2 right-2 z-10 flex items-center gap-1 rounded-md border border-line bg-raised/90 p-0.5 shadow-xs backdrop-blur-xs transition-opacity",
          showSource ? "opacity-100" : "opacity-0 group-hover:opacity-100 focus-within:opacity-100",
        )}
      >
        <button
          type="button"
          onClick={() => setShowSource((prev) => !prev)}
          className="inline-flex h-6 items-center gap-1 rounded px-1.5 text-[11px] font-medium text-fg-2 hover:bg-hover hover:text-fg"
          title={showSource ? "Show diagram" : "Show source"}
        >
          {showSource ? <Eye className="size-3" /> : <Code2 className="size-3" />}
          <span>{showSource ? "Diagram" : "Source"}</span>
        </button>
        <button
          type="button"
          onClick={copySource}
          className="inline-flex size-6 items-center justify-center rounded text-fg-2 hover:bg-hover hover:text-fg"
          title="Copy Mermaid source"
          aria-label="Copy Mermaid source"
        >
          {copied ? <Check className="size-3 text-add" /> : <Copy className="size-3" />}
        </button>
      </div>

      {showSource ? (
        <div className="mermaid-source p-2" dangerouslySetInnerHTML={{ __html: originalHtml }} />
      ) : dataUrl ? (
        <div className="mermaid-diagram overflow-x-auto p-4">
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img
            src={dataUrl}
            alt="Mermaid diagram"
            className="mermaid-image mx-auto block h-auto max-w-full cursor-zoom-in"
            onClick={(event: MouseEvent<HTMLImageElement>) => {
              if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
              const selection = window.getSelection();
              if (selection && !selection.isCollapsed) return;
              event.preventDefault();
              event.stopPropagation();
              onOpenImage?.({ src: dataUrl, fullSrc: null, alt: "Mermaid diagram", href: null });
            }}
          />
        </div>
      ) : (
        <div className="select-none flex h-24 items-center justify-center text-[12px] text-fg-3">
          Rendering diagram…
        </div>
      )}
    </div>
  );
});
