"use client";

import { ArrowLeft, ArrowRight, ExternalLink, Lock, Plus, RotateCw, X } from "lucide-react";
import { useCallback, useEffect, useMemo, useState } from "react";

import { Button, IconButton } from "@/components/ui";
import { mod, shortcutLabel, useCommands } from "@/lib/commands";
import type { PreviewPage } from "@/lib/github/types";
import type { PreviewTabs } from "@/lib/pull-places";
import type { FrameRefusal } from "@/lib/server/framing";
import { cn } from "@/lib/util";

/**
 * The URL typed in the address bar, with `https://` assumed and a path taken
 * as one on the page showing; null if it isn't one.
 */
function addressURL(text: string, base?: string): string | null {
  const trimmed = text.trim();
  if (!trimmed) return null;
  try {
    if (trimmed.startsWith("/") && base) return new URL(trimmed, base).href;
    return new URL(/^[a-z][a-z\d+.-]*:\/\//i.test(trimmed) ? trimmed : `https://${trimmed}`).href;
  } catch {
    return null;
  }
}

const sameURL = (a: string, b: string) => addressURL(a) === addressURL(b);

/** A tab's title: the page's path, or its host at the root. */
function tabTitle(url: string): string {
  try {
    const parsed = new URL(url);
    const path = `${parsed.pathname}${parsed.search}${parsed.hash}`;
    return path === "/" ? parsed.host : path;
  } catch {
    return url;
  }
}

function AddressBar({ url, autoFocus, onGo }: { url: string; autoFocus: boolean; onGo: (url: string) => void }) {
  const [text, setText] = useState(url);
  return (
    <input
      aria-label="Address"
      value={text}
      spellCheck={false}
      autoFocus={autoFocus}
      onChange={(event) => setText(event.target.value)}
      onFocus={(event) => event.target.select()}
      onKeyDown={(event) => {
        if (event.key === "Enter") {
          const next = addressURL(text, url);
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

interface Tab {
  id: number;
  /** The addresses the tab was sent to, for going back and forward. */
  stack: string[];
  index: number;
  reloads: number;
}

const tabURL = (tab: Tab) => tab.stack[tab.index];

/** A tab's page. Tabs in the background keep theirs loaded, as a browser's do. */
function TabFrame({ tab, hidden }: { tab: Tab; hidden: boolean }) {
  const url = tabURL(tab);
  const refusal = useFrameRefusal(url);
  return (
    <div className={cn("flex min-h-0 flex-1 flex-col", hidden && "hidden")}>
      {refusal ? (
        <Refused refusal={refusal} onOpen={() => window.open(url, "_blank", "noopener")} />
      ) : (
        <iframe key={`${url}#${tab.reloads}`} src={url} title="Preview" className="min-h-0 w-full flex-1 border-0 bg-white" />
      )}
    </div>
  );
}

const NEW_TAB = mod("t");
const CLOSE_TAB = mod("w");

/**
 * The pull request's deployments in frames, one per tab, with an address bar.
 * The frames' pages are on other origins, so the bar shows where a tab was
 * sent, not where a click inside it went.
 */
export function PreviewPane({
  pages,
  initial,
  onChange,
  newTab,
  visible,
}: {
  pages: PreviewPage[];
  /** The tabs open when the pull request was last looked at. */
  initial: PreviewTabs | null;
  onChange: (tabs: PreviewTabs) => void;
  /** Counts the requests for a new tab made elsewhere, such as by ⌘T. */
  newTab: number;
  /** Whether the Preview tab is in front, rather than kept loaded behind the code. */
  visible: boolean;
}) {
  const [state, setState] = useState(() => {
    const urls = initial?.urls.length ? initial.urls : [pages[0].url];
    const tabs = urls.map((url, id): Tab => ({ id, stack: [url], index: 0, reloads: 0 }));
    return { tabs, active: tabs[Math.min(Math.max(initial?.active ?? 0, 0), tabs.length - 1)].id, next: tabs.length };
  });
  // The new tab's address is selected, ready to type over, until it is first used.
  const [typingIn, setTypingIn] = useState<number | null>(null);

  const addTab = () => {
    setState((s) => ({
      tabs: [...s.tabs, { id: s.next, stack: [pages[0].url], index: 0, reloads: 0 }],
      active: s.next,
      next: s.next + 1,
    }));
    setTypingIn(state.next);
  };
  const [handledNewTab, setHandledNewTab] = useState(0);
  if (newTab !== handledNewTab) {
    setHandledNewTab(newTab);
    addTab();
  }

  const closeTab = useCallback(
    (id: number) =>
      setState((s) => {
        if (s.tabs.length === 1) return s;
        const index = s.tabs.findIndex((t) => t.id === id);
        const tabs = s.tabs.filter((t) => t.id !== id);
        return { ...s, tabs, active: s.active === id ? tabs[Math.min(index, tabs.length - 1)].id : s.active };
      }),
    [],
  );
  const select = (id: number) => setState((s) => ({ ...s, active: id }));

  const tab = state.tabs.find((t) => t.id === state.active) ?? state.tabs[0];
  // Bound only while there is a tab to close, so that otherwise the key is the browser's.
  const closable = visible && state.tabs.length > 1;
  useCommands(
    useMemo(
      () =>
        closable
          ? [
              {
                id: "preview.close-tab",
                title: "Close preview tab",
                group: "Navigate",
                shortcut: CLOSE_TAB,
                run: () => closeTab(tab.id),
              },
            ]
          : [],
      [closable, closeTab, tab.id],
    ),
  );
  const url = tabURL(tab);
  const update = (change: (tab: Tab) => Tab) => {
    setTypingIn(null);
    setState((s) => ({ ...s, tabs: s.tabs.map((t) => (t.id === s.active ? change(t) : t)) }));
  };
  const reload = () => update((t) => ({ ...t, reloads: t.reloads + 1 }));
  const go = (next: string) => {
    if (sameURL(next, url)) reload();
    else update((t) => ({ ...t, stack: [...t.stack.slice(0, t.index + 1), next], index: t.index + 1 }));
  };
  const step = (by: number) => update((t) => ({ ...t, index: t.index + by }));

  const saved = JSON.stringify({ urls: state.tabs.map(tabURL), active: state.tabs.indexOf(tab) });
  useEffect(() => onChange(JSON.parse(saved) as PreviewTabs), [saved, onChange]);

  return (
    <div className="flex h-full flex-col bg-bg">
      {state.tabs.length > 1 && (
        <div className="flex shrink-0 gap-1 overflow-x-auto bg-panel px-2 pt-1.5" role="tablist">
          {state.tabs.map((t) => (
            <div
              key={t.id}
              className={cn(
                "group flex h-6 max-w-52 min-w-24 flex-1 items-center rounded-md text-xs",
                t.id === tab.id ? "bg-active text-fg" : "text-fg-2 hover:bg-hover hover:text-fg",
              )}
            >
              <button
                type="button"
                role="tab"
                aria-selected={t.id === tab.id}
                title={tabURL(t)}
                onClick={() => select(t.id)}
                className="h-full min-w-0 flex-1 truncate pl-2.5 text-left"
              >
                {tabTitle(tabURL(t))}
              </button>
              <button
                type="button"
                aria-label="Close tab"
                title={`Close tab (${shortcutLabel(CLOSE_TAB)})`}
                onClick={() => closeTab(t.id)}
                className={cn(
                  "mr-1 rounded p-0.5 text-fg-3 hover:bg-hover hover:text-fg",
                  t.id !== tab.id && "opacity-0 group-hover:opacity-100 focus-visible:opacity-100",
                )}
              >
                <X size={11} />
              </button>
            </div>
          ))}
        </div>
      )}
      <div className="flex h-10 shrink-0 items-center gap-1 border-b border-line bg-panel px-2">
        <IconButton label="Back" disabled={tab.index === 0} onClick={() => step(-1)}>
          <ArrowLeft size={15} />
        </IconButton>
        <IconButton label="Forward" disabled={tab.index === tab.stack.length - 1} onClick={() => step(1)}>
          <ArrowRight size={15} />
        </IconButton>
        <IconButton label="Reload" onClick={reload}>
          <RotateCw size={14} />
        </IconButton>
        <AddressBar key={`${tab.id}:${url}#${tab.reloads}`} url={url} autoFocus={typingIn === tab.id} onGo={go} />
        <IconButton label="Open in a new tab" onClick={() => window.open(url, "_blank", "noopener")}>
          <ExternalLink size={14} />
        </IconButton>
        <IconButton label={`New tab (${shortcutLabel(NEW_TAB)})`} onClick={addTab}>
          <Plus size={15} />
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
      {state.tabs.map((t) => (
        <TabFrame key={t.id} tab={t} hidden={t.id !== tab.id} />
      ))}
    </div>
  );
}
