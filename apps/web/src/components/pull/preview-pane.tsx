"use client";

import { ArrowLeft, ArrowRight, ExternalLink, Lock, RotateCw } from "lucide-react";
import { useEffect, useState } from "react";

import { Button, IconButton } from "@/components/ui";
import type { PreviewPage } from "@/lib/github/types";
import type { FrameRefusal } from "@/lib/server/framing";
import { cn } from "@/lib/util";

/** The URL typed in the address bar, with `https://` assumed; null if it isn't one. */
function addressURL(text: string): string | null {
  const trimmed = text.trim();
  if (!trimmed) return null;
  try {
    return new URL(/^[a-z][a-z\d+.-]*:\/\//i.test(trimmed) ? trimmed : `https://${trimmed}`).href;
  } catch {
    return null;
  }
}

const sameURL = (a: string, b: string) => addressURL(a) === addressURL(b);

function AddressBar({ url, onGo }: { url: string; onGo: (url: string) => void }) {
  const [text, setText] = useState(url);
  return (
    <input
      aria-label="Address"
      value={text}
      spellCheck={false}
      onChange={(event) => setText(event.target.value)}
      onFocus={(event) => event.target.select()}
      onKeyDown={(event) => {
        if (event.key === "Enter") {
          const next = addressURL(text);
          if (next) onGo(next);
        } else if (event.key === "Escape") {
          setText(url);
          event.currentTarget.blur();
        }
      }}
      className="h-7 min-w-0 flex-1 rounded-md border border-line bg-bg px-2.5 font-mono text-xs text-fg outline-none focus:border-accent"
    />
  );
}

/** Whether `url` can show in a frame, once known. */
function useFrameRefusal(url: string): FrameRefusal | null {
  const [checked, setChecked] = useState<{ url: string; refusal: FrameRefusal | null } | null>(null);
  useEffect(() => {
    let current = true;
    fetch(`/api/preview/framing?url=${encodeURIComponent(url)}`)
      .then((response) => (response.ok ? response.json() : { refusal: null }))
      .then(({ refusal }: { refusal: FrameRefusal | null }) => current && setChecked({ url, refusal }))
      .catch(() => {});
    return () => {
      current = false;
    };
  }, [url]);
  return checked?.url === url ? checked.refusal : null;
}

function Refused({ refusal, onOpen }: { refusal: FrameRefusal; onOpen: () => void }) {
  return (
    <div className="flex min-h-0 flex-1 flex-col items-center justify-center gap-2 p-8 text-center">
      <Lock size={20} className="mb-1 text-fg-3" />
      <p className="text-sm font-medium text-fg">
        {refusal === "protected" ? "This deployment is behind Vercel Authentication" : "This page refuses to show here"}
      </p>
      <p className="max-w-sm text-[13px] text-fg-2">
        {refusal === "protected"
          ? "Vercel keeps protected previews out of other sites, even once you're signed in. Open it in a tab, or preview it in the Mac app."
          : "The site forbids other sites from framing it. Open it in a tab instead."}
      </p>
      <Button className="mt-2" onClick={onOpen}>
        <ExternalLink size={13} />
        Open in a new tab
      </Button>
    </div>
  );
}

/**
 * The pull request's deployments in a frame, with an address bar. The frame's
 * pages are on other origins, so the bar shows where it was sent, not where a
 * click inside it went.
 */
export function PreviewPane({ pages }: { pages: PreviewPage[] }) {
  const [history, setHistory] = useState({ stack: [pages[0].url], index: 0 });
  const [reloads, setReloads] = useState(0);
  const url = history.stack[history.index];
  const refusal = useFrameRefusal(url);
  const openTab = () => window.open(url, "_blank", "noopener");

  const go = (next: string) => {
    if (sameURL(next, url)) setReloads((count) => count + 1);
    else setHistory(({ stack, index }) => ({ stack: [...stack.slice(0, index + 1), next], index: index + 1 }));
  };
  const step = (by: number) => setHistory((current) => ({ ...current, index: current.index + by }));

  return (
    <div className="flex h-full flex-col bg-bg">
      <div className="flex h-10 shrink-0 items-center gap-1 border-b border-line bg-panel px-2">
        <IconButton label="Back" disabled={history.index === 0} onClick={() => step(-1)}>
          <ArrowLeft size={15} />
        </IconButton>
        <IconButton
          label="Forward"
          disabled={history.index === history.stack.length - 1}
          onClick={() => step(1)}
        >
          <ArrowRight size={15} />
        </IconButton>
        <IconButton label="Reload" onClick={() => setReloads((count) => count + 1)}>
          <RotateCw size={14} />
        </IconButton>
        <AddressBar key={`${url}#${reloads}`} url={url} onGo={go} />
        <IconButton label="Open in a new tab" onClick={openTab}>
          <ExternalLink size={14} />
        </IconButton>
      </div>
      {pages.length > 1 && (
        <div className="flex shrink-0 gap-1.5 overflow-x-auto border-b border-line px-2 py-1.5" role="group" aria-label="Pages">
          {pages.map((page) => (
            <button
              key={page.url}
              type="button"
              title={page.url}
              aria-pressed={sameURL(page.url, url)}
              onClick={() => go(page.url)}
              className={cn(
                "h-6 shrink-0 rounded-full border px-2.5 text-xs whitespace-nowrap",
                sameURL(page.url, url)
                  ? "border-accent bg-accent/10 text-fg"
                  : "border-line text-fg-2 hover:bg-hover hover:text-fg",
              )}
            >
              {page.label}
            </button>
          ))}
        </div>
      )}
      {refusal ? (
        <Refused refusal={refusal} onOpen={openTab} />
      ) : (
        <iframe key={`${url}#${reloads}`} src={url} title="Preview" className="min-h-0 w-full flex-1 border-0 bg-white" />
      )}
    </div>
  );
}
