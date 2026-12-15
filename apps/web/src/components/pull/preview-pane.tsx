"use client";

import { AlertTriangle, ArrowLeft, ArrowRight, Check, ChevronDown, ExternalLink, Lock, Monitor, Plus, RotateCw, Smartphone, SquarePlus, X } from "lucide-react";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";

import { Ago, Button, ContextMenu, IconButton, type MenuItem } from "@/components/ui";
import { useDismiss } from "./pull-header";
import { mod, shortcutLabel, useCommands } from "@/lib/commands";
import type { PreviewPage } from "@/lib/github/types";
import {
  isMcpUrl,
  MCP_SERVERS_URL,
  type McpServer,
  mcpTabTitle,
  normalizeMcpAddress,
  previewServer,
  previewServers,
  toMcpUrl,
} from "@/lib/mcp-preview";
import type { PreviewTabs } from "@/lib/pull-places";
import type { FrameRefusal } from "@/lib/server/framing";
import { cn } from "@/lib/util";
import {
  resolveVercelDeploymentStatus,
  type VercelDeploymentStatus,
  type VercelResponseInfo,
} from "@/lib/vercel-deployment";

/**
 * The URL typed in the address bar, with `https://` assumed and a path taken
 * as one on the page showing; null if it isn't one.
 */
function addressURL(text: string, base?: string): string | null {
  const trimmed = text.trim();
  if (!trimmed) return null;
  const mcp = normalizeMcpAddress(trimmed);
  if (mcp) return mcp;
  try {
    if (trimmed.startsWith("/") && base && !isMcpUrl(base)) return new URL(trimmed, base).href;
    return new URL(/^[a-z][a-z\d+.-]*:\/\//i.test(trimmed) ? trimmed : `https://${trimmed}`).href;
  } catch {
    return null;
  }
}

const sameURL = (a: string, b: string) => addressURL(a) === addressURL(b);

/** A tab's title: the page's path, or its host at the root. */
function tabTitle(url: string): string {
  if (isMcpUrl(url)) return mcpTabTitle(url);
  try {
    const parsed = new URL(url);
    const path = `${parsed.pathname}${parsed.search}${parsed.hash}`;
    return path === "/" ? parsed.host : path;
  } catch {
    return url;
  }
}

function mcpFrameSrc(url: string, sessionId: string | null | undefined, pages: PreviewPage[]): string {
  const params = new URLSearchParams({ url });
  if (sessionId) params.set("sessionId", sessionId);
  if (pages.length > 0) params.set("pages", JSON.stringify(pages.map((p) => p.url)));
  return `/preview/mcp?${params.toString()}`;
}

interface TabVercelState {
  loaded: VercelResponseInfo | null;
  probe: VercelResponseInfo | null;
}

function VercelDeploymentBadge({
  status,
  currentUrl,
  onOpenInNewTab,
  onHardReload,
}: {
  status: VercelDeploymentStatus;
  currentUrl: string;
  onOpenInNewTab: (targetUrl: string) => void;
  onHardReload: () => void;
}) {
  const buttonRef = useRef<HTMLButtonElement>(null);
  const openTimerRef = useRef<number | null>(null);
  const closeTimerRef = useRef<number | null>(null);
  const [popoverPos, setPopoverPos] = useState<{ left: number; top: number } | null>(null);

  const openTargetUrl = status.deploymentUrl ?? currentUrl;

  const clearTimers = useCallback(() => {
    if (openTimerRef.current !== null) {
      window.clearTimeout(openTimerRef.current);
      openTimerRef.current = null;
    }
    if (closeTimerRef.current !== null) {
      window.clearTimeout(closeTimerRef.current);
      closeTimerRef.current = null;
    }
  }, []);

  const showNow = useCallback(() => {
    const el = buttonRef.current;
    if (!el) return;
    const rect = el.getBoundingClientRect();
    const width = 260;
    const left = Math.min(Math.max(rect.right - width, 8), window.innerWidth - width - 8);
    setPopoverPos({ left, top: rect.bottom + 6 });
  }, []);

  const scheduleOpen = useCallback(() => {
    clearTimers();
    if (popoverPos) return;
    openTimerRef.current = window.setTimeout(() => {
      openTimerRef.current = null;
      showNow();
    }, 120);
  }, [clearTimers, popoverPos, showNow]);

  const scheduleClose = useCallback(() => {
    clearTimers();
    closeTimerRef.current = window.setTimeout(() => {
      closeTimerRef.current = null;
      setPopoverPos(null);
    }, 220);
  }, [clearTimers]);

  const dismiss = useCallback(() => {
    clearTimers();
    setPopoverPos(null);
  }, [clearTimers]);

  useEffect(() => clearTimers, [clearTimers]);

  return (
    <>
      <button
        ref={buttonRef}
        type="button"
        aria-label={status.isOutOfDate ? "Outdated Vercel deployment" : "Vercel deployment"}
        aria-expanded={popoverPos !== null}
        onMouseEnter={scheduleOpen}
        onMouseLeave={scheduleClose}
        onFocus={showNow}
        onClick={() => {
          if (status.isOutOfDate) {
            dismiss();
            onHardReload();
          } else if (popoverPos) {
            dismiss();
          } else {
            clearTimers();
            showNow();
          }
        }}
        className={cn(
          "inline-flex h-5 shrink-0 items-center gap-1 rounded px-1.5 text-[11px] font-medium tabular-nums transition-colors",
          status.isOutOfDate
            ? "border border-warn/40 bg-warn-bg text-warn hover:brightness-95"
            : "bg-panel text-fg-2 hover:bg-hover hover:text-fg",
        )}
      >
        {status.isOutOfDate && <AlertTriangle size={11} className="shrink-0" aria-hidden="true" />}
        <svg viewBox="0 0 16 14" className="h-[7.5px] w-[8.5px] shrink-0 fill-current" aria-hidden="true">
          <path d="M8 0L16 14H0L8 0Z" />
        </svg>
        {status.timestamp ? <Ago at={status.timestamp} phrase /> : <span>{status.isOutOfDate ? "Outdated" : "Vercel"}</span>}
      </button>
      {popoverPos &&
        createPortal(
          <div
            role="dialog"
            aria-label="Vercel deployment details"
            onMouseEnter={clearTimers}
            onMouseLeave={scheduleClose}
            style={{ left: popoverPos.left, top: popoverPos.top }}
            className="fixed z-50 rounded-xl border border-line bg-raised p-2.5 text-xs text-fg shadow-popover"
          >
            <div className="flex items-center gap-2">
              {status.isOutOfDate ? (
                <>
                  <AlertTriangle size={13} className="shrink-0 text-warn" aria-hidden="true" />
                  <span className="font-semibold">Outdated deployment</span>
                </>
              ) : (
                <>
                  <svg viewBox="0 0 16 14" className="h-2.5 w-3 shrink-0 fill-current text-fg" aria-hidden="true">
                    <path d="M8 0L16 14H0L8 0Z" />
                  </svg>
                  <span className="font-semibold">Vercel deployment</span>
                </>
              )}
              <span
                className={cn(
                  "ml-auto rounded-full px-1.5 py-0.5 text-[10px] font-medium",
                  status.isOutOfDate ? "bg-warn-bg text-warn" : "bg-add-bg text-add",
                )}
              >
                {status.isOutOfDate ? "Out of date" : "Up to date"}
              </span>
            </div>

            {status.isOutOfDate && (
              <p className="mt-1.5 text-[11.5px] text-fg-2">
                {status.latestTimestamp ? (
                  <>
                    Newer deployment ready <Ago at={status.latestTimestamp} phrase />.
                  </>
                ) : (
                  "A newer deployment is available."
                )}
              </p>
            )}

            <div className="mt-2 flex items-center gap-2">
              <button
                type="button"
                onClick={() => {
                  dismiss();
                  onOpenInNewTab(openTargetUrl);
                }}
                className="inline-flex h-6 items-center gap-1.5 rounded-md border border-line bg-bg px-2 text-[11px] font-medium whitespace-nowrap text-fg transition-colors hover:bg-hover"
              >
                <SquarePlus size={12} aria-hidden="true" />
                Open deployment in new tab
              </button>
              {status.isOutOfDate && (
                <button
                  type="button"
                  onClick={() => {
                    dismiss();
                    onHardReload();
                  }}
                  className="inline-flex h-6 items-center gap-1 rounded-md border border-warn/40 bg-warn-bg px-2 text-[11px] font-medium whitespace-nowrap text-warn transition-colors hover:brightness-95"
                >
                  <RotateCw size={11} aria-hidden="true" />
                  Hard refresh
                </button>
              )}
            </div>
          </div>,
          document.body,
        )}
    </>
  );
}

function previewOptionLabel(rawUrl: string): string {
  try {
    const parsed = new URL(rawUrl);
    return parsed.pathname && parsed.pathname !== "/" ? `${parsed.host}${parsed.pathname}` : parsed.host;
  } catch {
    return rawUrl;
  }
}

function McpMenuButton({
  currentUrl,
  pages,
  onSelect,
}: {
  currentUrl: string;
  pages: PreviewPage[];
  onSelect: (mcpUrl: string) => void;
}) {
  const menuRef = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState(false);

  const close = useCallback(() => setOpen(false), []);
  useDismiss(open, menuRef, close);

  const previewOptions = useMemo(() => {
    const seen = new Set<string>();
    const list: McpServer[] = [];
    if (!isMcpUrl(currentUrl)) {
      const active = previewServer(currentUrl);
      if (active) {
        seen.add(active.name);
        list.push(active);
      }
    }
    for (const s of previewServers(pages)) {
      if (seen.has(s.name)) continue;
      seen.add(s.name);
      list.push(s);
    }
    return list;
  }, [currentUrl, pages]);

  const pick = (mcpUrl: string) => {
    close();
    onSelect(mcpUrl);
  };

  return (
    <div ref={menuRef} className="relative shrink-0">
      <button
        type="button"
        aria-haspopup="menu"
        aria-expanded={open}
        title="Open a new MCP tab"
        onClick={() => setOpen((value) => !value)}
        className={cn(
          "inline-flex h-6 shrink-0 items-center gap-1 rounded-md px-2 text-xs font-medium transition-colors",
          open ? "bg-active text-fg" : "bg-bg/60 text-fg-2 hover:bg-hover hover:text-fg",
        )}
      >
        <span>MCP</span>
        <ChevronDown size={11} className="shrink-0 text-fg-3" aria-hidden="true" />
      </button>
      {open && (
        <>
          <div className="fixed inset-0 z-20" onClick={close} aria-hidden />
          <div
            role="menu"
            aria-label="Open MCP tab"
            className="absolute top-full right-0 z-30 mt-1 min-w-52 rounded-xl bg-raised p-1 text-[13px] shadow-popover"
          >
            {previewOptions.map((server) => (
              <button
                key={server.name}
                type="button"
                role="menuitem"
                onClick={() => pick(toMcpUrl(server.name))}
                className="flex h-8 w-full items-center rounded-md px-2 text-left text-fg hover:bg-hover"
              >
                <span className="truncate whitespace-nowrap">{previewOptionLabel(server.name)}</span>
              </button>
            ))}
            {previewOptions.length > 0 && <div role="separator" className="mx-2 my-1 h-px bg-line-soft" />}
            <button
              type="button"
              role="menuitem"
              onClick={() => pick(MCP_SERVERS_URL)}
              className="flex h-8 w-full items-center rounded-md px-2 text-left text-fg hover:bg-hover"
            >
              <span className="whitespace-nowrap">Browse all MCP servers…</span>
            </button>
          </div>
        </>
      )}
    </div>
  );
}

function AddressBar({
  url,
  autoFocus,
  deployment,
  onGo,
  onOpenInNewTab,
  onHardReload,
}: {
  url: string;
  autoFocus: boolean;
  deployment: VercelDeploymentStatus | null;
  onGo: (url: string) => void;
  onOpenInNewTab: (targetUrl: string) => void;
  onHardReload: () => void;
}) {
  const [text, setText] = useState(url);
  return (
    <div
      className={cn(
        "flex h-7 min-w-0 flex-1 items-center gap-1.5 rounded-md border border-line bg-bg pl-2.5 focus-within:border-accent",
        deployment ? "pr-1" : "pr-2.5",
      )}
    >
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
        className="h-full min-w-0 flex-1 bg-transparent font-mono text-xs text-fg outline-none"
      />
      {deployment && (
        <VercelDeploymentBadge
          status={deployment}
          currentUrl={url}
          onOpenInNewTab={onOpenInNewTab}
          onHardReload={onHardReload}
        />
      )}
    </div>
  );
}

/** Fetches framing status and live Vercel response headers for `url` (re-probing periodically while visible). */
function usePreviewMeta(
  url: string,
  reloads: number,
  active: boolean,
  onVercelChange: (state: TabVercelState) => void,
): FrameRefusal | null {
  const [checked, setChecked] = useState<{
    key: string;
    refusal: FrameRefusal | null;
    loaded: VercelResponseInfo | null;
  } | null>(null);
  const key = `${url}#${reloads}`;

  useEffect(() => {
    if (isMcpUrl(url)) return;
    let current = true;
    const refresh = reloads > 0 ? "&refresh=1" : "";
    fetch(`/api/preview/framing?url=${encodeURIComponent(url)}${refresh}`, {
      cache: reloads > 0 ? "no-store" : "default",
    })
      .then((response) => (response.ok ? response.json() : { refusal: null, vercel: null }))
      .then(({ refusal, vercel }: { refusal: FrameRefusal | null; vercel: VercelResponseInfo | null }) => {
        if (!current) return;
        setChecked({ key, refusal, loaded: vercel ?? null });
        onVercelChange({ loaded: vercel ?? null, probe: null });
      })
      .catch(() => {});
    return () => {
      current = false;
    };
  }, [url, reloads, key, onVercelChange]);

  const loadedVercel = checked?.key === key ? checked.loaded : null;

  useEffect(() => {
    if (!active || !loadedVercel) return;
    let current = true;
    const interval = window.setInterval(() => {
      fetch(`/api/preview/framing?url=${encodeURIComponent(url)}&refresh=1`, { cache: "no-store" })
        .then((response) => (response.ok ? response.json() : null))
        .then((data: { vercel?: VercelResponseInfo | null } | null) => {
          if (!current || !data?.vercel) return;
          onVercelChange({ loaded: loadedVercel, probe: data.vercel });
        })
        .catch(() => {});
    }, 60_000);
    return () => {
      current = false;
      window.clearInterval(interval);
    };
  }, [active, loadedVercel, url, onVercelChange]);

  return checked?.key === key ? checked.refusal : null;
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

type PreviewViewport = "desktop" | "mobile";

interface PreviewDevice {
  id: string;
  name: string;
  width: number;
  height: number;
}

const PREVIEW_DEVICES: readonly PreviewDevice[] = [
  { id: "iphone-se", name: "iPhone SE", width: 375, height: 667 },
  { id: "iphone-16", name: "iPhone 16", width: 393, height: 852 },
  { id: "iphone-16-pro-max", name: "iPhone 16 Pro Max", width: 440, height: 956 },
  { id: "pixel-9", name: "Pixel 9", width: 412, height: 915 },
  { id: "ipad-mini", name: "iPad Mini", width: 768, height: 1024 },
];

const DEFAULT_PREVIEW_DEVICE = PREVIEW_DEVICES[1];

/** A tab's page. Tabs in the background keep theirs loaded, as a browser's do. */
function TabFrame({
  tab,
  hidden,
  paneVisible,
  viewport,
  device,
  landscape,
  sessionId,
  pages,
  onVercelChange,
}: {
  tab: Tab;
  hidden: boolean;
  paneVisible: boolean;
  viewport: PreviewViewport;
  device: PreviewDevice;
  landscape: boolean;
  sessionId: string | null | undefined;
  pages: PreviewPage[];
  onVercelChange: (tabId: number, state: TabVercelState) => void;
}) {
  const url = tabURL(tab);
  const mcpTab = isMcpUrl(url);
  const frameUrl = mcpTab ? mcpFrameSrc(url, sessionId, pages) : url;
  const handleVercel = useCallback(
    (state: TabVercelState) => onVercelChange(tab.id, state),
    [onVercelChange, tab.id],
  );
  const refusal = usePreviewMeta(url, tab.reloads, paneVisible && !hidden && !mcpTab, handleVercel);
  const mobile = viewport === "mobile";
  const maxWidth = landscape ? device.height : device.width;
  const maxHeight = landscape ? device.width : device.height;
  return (
    <div
      className={cn(
        "flex min-h-0 flex-1 flex-col",
        mobile && !refusal && "items-center justify-center overflow-auto bg-panel p-4",
        hidden && "hidden",
      )}
    >
      {refusal ? (
        <Refused refusal={refusal} onOpen={() => window.open(url, "_blank", "noopener")} />
      ) : (
        <iframe
          key={`${frameUrl}#${tab.reloads}`}
          src={frameUrl}
          title={mcpTab ? "MCP Preview" : "Preview"}
          data-preview-frame={paneVisible && !hidden ? "active" : "hidden"}
          data-preview-url={url}
          data-preview-viewport={mobile ? (landscape ? `${device.name} Landscape` : device.name) : ""}
          style={mobile ? { maxWidth, maxHeight } : undefined}
          className={cn(
            "min-h-0",
            mcpTab ? "bg-bg" : "bg-white",
            mobile
              ? "h-full w-full rounded-xl border border-line shadow-md transition-[max-width,max-height] duration-200 ease-in-out"
              : "w-full flex-1 border-0",
          )}
        />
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
  openUrl,
  visible,
  sessionId,
}: {
  sessionId: string | null | undefined;
  pages: PreviewPage[];
  /** The tabs open when the pull request was last looked at. */
  initial: PreviewTabs | null;
  onChange: (tabs: PreviewTabs) => void;
  /** Counts the requests for a new tab made elsewhere, such as by ⌘T. */
  newTab: number;
  /** Opens a specific URL in a matching existing tab or a new tab. */
  openUrl?: { id: number; url: string } | null;
  /** Whether the Preview tab is in front, rather than kept loaded behind the code. */
  visible: boolean;
}) {
  const homeUrl = pages[0]?.url ?? MCP_SERVERS_URL;
  const [state, setState] = useState(() => {
    const urls = initial?.urls.length ? initial.urls : [homeUrl];
    const tabs = urls.map((url, id): Tab => ({ id, stack: [url], index: 0, reloads: 0 }));
    return { tabs, active: tabs[Math.min(Math.max(initial?.active ?? 0, 0), tabs.length - 1)].id, next: tabs.length };
  });
  // The new tab's address is selected, ready to type over, until it is first used.
  const [typingIn, setTypingIn] = useState<number | null>(null);
  const [viewport, setViewport] = useState<PreviewViewport>("desktop");
  const [device, setDevice] = useState<PreviewDevice>(DEFAULT_PREVIEW_DEVICE);
  const [landscape, setLandscape] = useState(false);
  const [deviceMenuOpen, setDeviceMenuOpen] = useState(false);
  const [vercelByTab, setVercelByTab] = useState<Record<number, TabVercelState>>({});
  const [knownDeploymentDates, setKnownDeploymentDates] = useState<Map<string, string>>(() => {
    const initialDates = new Map<string, string>();
    for (const page of pages) {
      if (page.deploymentId && page.deployedAt) initialDates.set(page.deploymentId, page.deployedAt);
    }
    return initialDates;
  });
  const [trackedPages, setTrackedPages] = useState(pages);
  if (pages !== trackedPages) {
    setTrackedPages(pages);
    let next: Map<string, string> | null = null;
    for (const page of pages) {
      if (page.deploymentId && page.deployedAt && knownDeploymentDates.get(page.deploymentId) !== page.deployedAt) {
        if (!next) next = new Map(knownDeploymentDates);
        next.set(page.deploymentId, page.deployedAt);
      }
    }
    if (next) setKnownDeploymentDates(next);
  }
  const deviceMenuRef = useRef<HTMLDivElement>(null);
  const closeDeviceMenu = useCallback(() => setDeviceMenuOpen(false), []);
  useDismiss(deviceMenuOpen, deviceMenuRef, closeDeviceMenu);

  const handleVercelChange = useCallback((tabId: number, next: TabVercelState) => {
    setVercelByTab((prev) => ({ ...prev, [tabId]: next }));
  }, []);

  const addTab = () => {
    setState((s) => ({
      tabs: [...s.tabs, { id: s.next, stack: [homeUrl], index: 0, reloads: 0 }],
      active: s.next,
      next: s.next + 1,
    }));
    setTypingIn(state.next);
  };
  const openInNewTab = (targetUrl: string) => {
    setState((s) => {
      const existing = s.tabs.find((t) => sameURL(tabURL(t), targetUrl));
      if (existing) return { ...s, active: existing.id };
      return {
        tabs: [...s.tabs, { id: s.next, stack: [targetUrl], index: 0, reloads: 0 }],
        active: s.next,
        next: s.next + 1,
      };
    });
    setTypingIn(null);
  };
  const openFreshTab = (targetUrl: string) => {
    setState((s) => ({
      tabs: [...s.tabs, { id: s.next, stack: [targetUrl], index: 0, reloads: 0 }],
      active: s.next,
      next: s.next + 1,
    }));
    setTypingIn(null);
  };
  const [handledNewTab, setHandledNewTab] = useState(0);
  if (newTab !== handledNewTab) {
    setHandledNewTab(newTab);
    addTab();
  }
  const [handledOpenUrl, setHandledOpenUrl] = useState(0);
  if (openUrl && openUrl.id !== handledOpenUrl) {
    setHandledOpenUrl(openUrl.id);
    setState((s) => {
      const existing = s.tabs.find((t) => sameURL(tabURL(t), openUrl.url));
      if (existing) return { ...s, active: existing.id };
      return {
        tabs: [...s.tabs, { id: s.next, stack: [openUrl.url], index: 0, reloads: 0 }],
        active: s.next,
        next: s.next + 1,
      };
    });
    setTypingIn(null);
  }

  const closeTab = useCallback(
    (id: number) =>
      setState((s) => {
        if (s.tabs.length === 1) return s;
        const index = s.tabs.findIndex((t) => t.id === id);
        if (index < 0) return s;
        const tabs = s.tabs.filter((t) => t.id !== id);
        return { ...s, tabs, active: s.active === id ? tabs[Math.min(index, tabs.length - 1)].id : s.active };
      }),
    [],
  );
  const closeOtherTabs = useCallback(
    (id: number) =>
      setState((s) => {
        if (s.tabs.length <= 1) return s;
        const kept = s.tabs.find((t) => t.id === id);
        if (!kept) return s;
        return { ...s, tabs: [kept], active: kept.id };
      }),
    [],
  );
  const closeTabsToLeft = useCallback(
    (id: number) =>
      setState((s) => {
        const index = s.tabs.findIndex((t) => t.id === id);
        if (index <= 0) return s;
        const tabs = s.tabs.slice(index);
        const activeSurvived = tabs.some((t) => t.id === s.active);
        return { ...s, tabs, active: activeSurvived ? s.active : tabs[0].id };
      }),
    [],
  );
  const closeTabsToRight = useCallback(
    (id: number) =>
      setState((s) => {
        const index = s.tabs.findIndex((t) => t.id === id);
        if (index < 0 || index >= s.tabs.length - 1) return s;
        const tabs = s.tabs.slice(0, index + 1);
        const activeSurvived = tabs.some((t) => t.id === s.active);
        return { ...s, tabs, active: activeSurvived ? s.active : tabs[tabs.length - 1].id };
      }),
    [],
  );
  const [tabMenu, setTabMenu] = useState<{ tabId: number; at: { x: number; y: number } } | null>(null);
  const closeTabMenu = useCallback(() => setTabMenu(null), []);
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
  const update = useCallback((change: (tab: Tab) => Tab) => {
    setTypingIn(null);
    setState((s) => ({ ...s, tabs: s.tabs.map((t) => (t.id === s.active ? change(t) : t)) }));
  }, []);
  const reload = () => update((t) => ({ ...t, reloads: t.reloads + 1 }));
  const go = useCallback((next: string) => {
    setTypingIn(null);
    setState((s) => ({
      ...s,
      tabs: s.tabs.map((t) => {
        if (t.id !== s.active) return t;
        const current = tabURL(t);
        if (sameURL(next, current)) return { ...t, reloads: t.reloads + 1 };
        return { ...t, stack: [...t.stack.slice(0, t.index + 1), next], index: t.index + 1 };
      }),
    }));
  }, []);
  const step = (by: number) => update((t) => ({ ...t, index: t.index + by }));

  // Sync address bar when the embedded `mcp://` iframe switches servers.
  useEffect(() => {
    if (!visible) return;
    const onMessage = (event: MessageEvent) => {
      if (event.origin !== window.location.origin) return;
      const data = event.data as { type?: unknown; url?: unknown } | null;
      if (data?.type !== "review-ninja:mcp-navigate" || typeof data.url !== "string") return;
      const normalized = normalizeMcpAddress(data.url);
      if (normalized) go(normalized);
    };
    window.addEventListener("message", onMessage);
    return () => window.removeEventListener("message", onMessage);
  }, [visible, go]);

  const activeDeployment = useMemo(() => {
    const tabMeta = vercelByTab[tab.id];
    if (!tabMeta?.loaded) return null;
    let currentHost: string | null = null;
    try {
      currentHost = new URL(url).host.toLowerCase();
    } catch {
      currentHost = null;
    }
    const matchedPage =
      currentHost === null
        ? null
        : (pages.find((page) => {
            try {
              return new URL(page.url).host.toLowerCase() === currentHost;
            } catch {
              return false;
            }
          }) ?? null);
    return resolveVercelDeploymentStatus({
      loaded: tabMeta.loaded,
      latestPage: matchedPage,
      probe: tabMeta.probe,
      knownDeploymentDates,
    });
  }, [vercelByTab, tab.id, url, pages, knownDeploymentDates]);

  const saved = JSON.stringify({ urls: state.tabs.map(tabURL), active: state.tabs.indexOf(tab) });
  useEffect(() => onChange(JSON.parse(saved) as PreviewTabs), [saved, onChange]);

  const tabMenuItems = useMemo<MenuItem[]>(() => {
    if (!tabMenu) return [];
    const index = state.tabs.findIndex((t) => t.id === tabMenu.tabId);
    if (index < 0) return [];
    const multiple = state.tabs.length > 1;
    return [
      { label: "Close Tab", onSelect: () => closeTab(tabMenu.tabId), disabled: !multiple },
      "separator",
      { label: "Close Other Tabs", onSelect: () => closeOtherTabs(tabMenu.tabId), disabled: !multiple },
      { label: "Close Tabs to the Left", onSelect: () => closeTabsToLeft(tabMenu.tabId), disabled: index === 0 },
      {
        label: "Close Tabs to the Right",
        onSelect: () => closeTabsToRight(tabMenu.tabId),
        disabled: index === state.tabs.length - 1,
      },
    ];
  }, [tabMenu, state.tabs, closeTab, closeOtherTabs, closeTabsToLeft, closeTabsToRight]);

  return (
    <div className="flex h-full flex-col bg-bg">
      <div className="flex shrink-0 items-center gap-1.5 bg-panel px-2 pt-1.5 pb-1">
        <div className="flex min-w-0 flex-1 items-center gap-1 overflow-x-auto" role="tablist">
          {state.tabs.map((t) => (
            <div
              key={t.id}
              onContextMenu={(event) => {
                event.preventDefault();
                setTabMenu({ tabId: t.id, at: { x: event.clientX, y: event.clientY } });
              }}
              className={cn(
                "group flex h-6 w-36 shrink-0 items-center rounded-md text-xs",
                t.id === tab.id ? "bg-active text-fg" : "text-fg-2 hover:bg-hover hover:text-fg",
              )}
            >
              <button
                type="button"
                role="tab"
                aria-selected={t.id === tab.id}
                title={tabURL(t)}
                onClick={() => select(t.id)}
                className="h-full min-w-0 flex-1 truncate pl-2.5 pr-1 text-left"
              >
                {tabTitle(tabURL(t))}
              </button>
              {state.tabs.length > 1 && <button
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
              </button>}
            </div>
          ))}
          {tabMenu && tabMenuItems.length > 0 && (
            <ContextMenu at={tabMenu.at} items={tabMenuItems} label="Tab actions" onClose={closeTabMenu} />
          )}
          <button
            type="button"
            aria-label="New tab"
            title={`New tab (${shortcutLabel(NEW_TAB)})`}
            onClick={addTab}
            className="inline-flex h-6 w-6 shrink-0 items-center justify-center rounded-md text-fg-2 transition-colors hover:bg-hover hover:text-fg"
          >
            <Plus size={14} />
          </button>
        </div>
        <McpMenuButton
          currentUrl={url}
          pages={pages}
          onSelect={openFreshTab}
        />
      </div>
      <div className={cn("flex h-10 shrink-0 items-center gap-2 bg-panel px-2", pages.length === 0 && "border-b border-line")}>
        <div className="flex shrink-0 items-center gap-0.5">
          <IconButton label="Back" disabled={tab.index === 0} onClick={() => step(-1)}>
            <ArrowLeft size={15} />
          </IconButton>
          <IconButton label="Forward" disabled={tab.index === tab.stack.length - 1} onClick={() => step(1)}>
            <ArrowRight size={15} />
          </IconButton>
          <IconButton label="Reload" onClick={reload}>
            <RotateCw size={14} />
          </IconButton>
        </div>
        <AddressBar
          key={`${tab.id}:${url}#${tab.reloads}`}
          url={url}
          autoFocus={typingIn === tab.id}
          deployment={activeDeployment}
          onGo={go}
          onOpenInNewTab={openInNewTab}
          onHardReload={reload}
        />
        <div className="flex shrink-0 items-center gap-0.5" role="group" aria-label="Preview viewport">
          <IconButton
            label="Desktop view"
            active={viewport === "desktop"}
            aria-pressed={viewport === "desktop"}
            onClick={() => {
              setViewport("desktop");
              setDeviceMenuOpen(false);
            }}
          >
            <Monitor size={14} />
          </IconButton>
          {viewport === "mobile" ? (
            <div ref={deviceMenuRef} className="relative">
              <button
                type="button"
                aria-label={`Mobile device: ${device.name}${landscape ? ", Landscape" : ""}`}
                aria-expanded={deviceMenuOpen}
                aria-haspopup="menu"
                title="Select mobile device"
                onClick={() => setDeviceMenuOpen((open) => !open)}
                className="inline-flex h-7 shrink-0 items-center gap-1.5 rounded-md bg-active px-2 text-xs font-medium text-fg transition-colors hover:bg-hover"
              >
                <Smartphone
                  size={14}
                  className={cn("shrink-0 transition-transform duration-200", landscape && "-rotate-90")}
                />
                <span className="whitespace-nowrap">{device.name}</span>
                <ChevronDown size={12} className="shrink-0 text-fg-3" />
              </button>
              {deviceMenuOpen && (
                <>
                  <div className="fixed inset-0 z-20" onClick={closeDeviceMenu} aria-hidden />
                  <div
                    role="menu"
                    aria-label="Mobile device"
                    className="absolute top-full right-0 z-30 mt-1 w-56 rounded-xl bg-raised p-1 text-[13px] shadow-popover"
                  >
                    <button
                      type="button"
                      role="menuitemcheckbox"
                      aria-checked={landscape}
                      onClick={() => {
                        setLandscape((value) => !value);
                        setDeviceMenuOpen(false);
                      }}
                      className={cn(
                        "flex h-8 w-full items-center gap-2 rounded-md px-2 text-left",
                        landscape ? "bg-accent-soft text-fg" : "text-fg hover:bg-hover",
                      )}
                    >
                      <Check size={13} className={cn("shrink-0 text-accent", !landscape && "opacity-0")} />
                      <span className="min-w-0 flex-1 font-medium">Landscape</span>
                    </button>
                    <div role="separator" className="mx-2 my-1 h-px bg-line-soft" />
                    {PREVIEW_DEVICES.map((preset) => {
                      const selected = preset.id === device.id;
                      const width = landscape ? preset.height : preset.width;
                      const height = landscape ? preset.width : preset.height;
                      return (
                        <button
                          key={preset.id}
                          type="button"
                          role="menuitemradio"
                          aria-checked={selected}
                          onClick={() => {
                            setDevice(preset);
                            setDeviceMenuOpen(false);
                          }}
                          className={cn(
                            "flex h-8 w-full items-center gap-2 rounded-md px-2 text-left",
                            selected ? "bg-accent-soft text-fg" : "text-fg hover:bg-hover",
                          )}
                        >
                          <Check size={13} className={cn("shrink-0 text-accent", !selected && "opacity-0")} />
                          <span className="min-w-0 flex-1 truncate font-medium">{preset.name}</span>
                          <span className="shrink-0 text-[11px] text-fg-3 tabular-nums">
                            {width}×{height}
                          </span>
                        </button>
                      );
                    })}
                  </div>
                </>
              )}
            </div>
          ) : (
            <IconButton
              label="Mobile view"
              active={false}
              aria-pressed={false}
              onClick={() => setViewport("mobile")}
            >
              <Smartphone size={14} />
            </IconButton>
          )}
        </div>
        <div className="h-4 w-px shrink-0 bg-line" aria-hidden />
        <div className="flex shrink-0 items-center gap-0.5">
          <IconButton
            label="Open in a new tab"
            disabled={isMcpUrl(url)}
            onClick={() => { if (!isMcpUrl(url)) window.open(url, "_blank", "noopener"); }}
          >
            <ExternalLink size={14} />
          </IconButton>
        </div>
      </div>
      {pages.length > 0 && (
        <div
          className="flex shrink-0 items-center gap-1.5 overflow-x-auto border-b border-line bg-panel px-2.5 pt-0 pb-1.5"
          role="navigation"
          aria-label="Preview bookmarks"
        >
          {pages.map((page) => (
            <button
              key={page.url}
              type="button"
              title={`${page.url} · ⌘/Ctrl-click to open in new tab`}
              aria-current={sameURL(page.url, url) ? "page" : undefined}
              onClick={(e) => {
                if (e.metaKey || e.ctrlKey) {
                  openFreshTab(page.url);
                } else {
                  go(page.url);
                }
              }}
              onAuxClick={(e) => {
                if (e.button === 1) {
                  e.preventDefault();
                  openFreshTab(page.url);
                }
              }}
              className={cn(
                "h-6 shrink-0 rounded-full border px-2.5 text-xs whitespace-nowrap transition-colors",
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
      <div className="flex min-h-0 flex-1">
        <div className="flex min-w-0 flex-1 flex-col">
          {state.tabs.map((t) => (
            <TabFrame
              key={t.id}
              tab={t}
              hidden={t.id !== tab.id}
              paneVisible={visible}
              viewport={viewport}
              device={device}
              landscape={landscape}
              sessionId={sessionId}
              pages={pages}
              onVercelChange={handleVercelChange}
            />
          ))}
        </div>
      </div>
    </div>
  );
}
