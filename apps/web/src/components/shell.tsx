"use client";

import { CheckCircle2, X } from "lucide-react";
import { useRouter } from "next/navigation";
import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";

import { CommandPalette } from "@/components/command-palette";
import { PreviewPoolHost, PreviewPoolProvider } from "@/components/pull/preview-pool";
import { Resizer } from "@/components/resizer";
import { registerSettingsOpener, SettingsDialog, type SettingsTarget } from "@/components/settings-dialog";
import { ShortcutsHelp } from "@/components/shortcuts-help";
import { Sidebar } from "@/components/sidebar";
import type { Session } from "@/lib/api";
import { dispatchShortcut, key, mod, symbol, useCommands, type Command } from "@/lib/commands";
import { registerPaletteOpener, type PaletteMode } from "@/lib/palette";
import { setPrefs, usePrefs } from "@/lib/prefs";
import { dismissToast, useToasts } from "@/lib/toast";
import { cn } from "@/lib/util";

function Toaster() {
  const toasts = useToasts();
  return (
    <div className="pointer-events-none fixed right-4 bottom-4 z-[60] flex flex-col items-end gap-2">
      {toasts.map((toast) => (
        <div
          key={toast.id}
          role={toast.kind === "error" ? "alert" : "status"}
          className={cn(
            "pointer-events-auto flex max-w-sm items-start gap-2 rounded-lg bg-raised py-2 pr-2 pl-3 shadow-popover",
            toast.kind === "error" && "text-del",
          )}
        >
          {toast.kind === "success" && <CheckCircle2 size={14} className="mt-0.5 shrink-0 text-add" aria-hidden />}
          <span className="selectable min-w-0 flex-1 text-fg">{toast.message}</span>
          <button
            type="button"
            aria-label="Dismiss"
            className="mt-px rounded p-0.5 text-fg-3 hover:bg-hover hover:text-fg"
            onClick={() => dismissToast(toast.id)}
          >
            <X size={13} />
          </button>
        </div>
      ))}
    </div>
  );
}

/** The application frame: pull request list on the left, the current route on the right. */
export function Shell({ session, children }: { session: Session; children: ReactNode }) {
  const router = useRouter();
  const prefs = usePrefs();
  const mainRef = useRef<HTMLElement>(null);
  const [palette, setPalette] = useState<PaletteMode | null>(null);
  const [help, setHelp] = useState(false);
  const [settings, setSettings] = useState<SettingsTarget | null>(null);

  useEffect(() => {
    registerPaletteOpener(setPalette);
    registerSettingsOpener(setSettings);
    return () => {
      registerPaletteOpener(null);
      registerSettingsOpener(null);
    };
  }, []);

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => dispatchShortcut(event);
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, []);

  const commands = useMemo<Command[]>(
    () => [
      {
        id: "palette",
        title: "Command palette",
        group: "General",
        shortcut: mod("k"),
        hidden: true,
        run: () => setPalette("all"),
      },
      {
        id: "palette.files",
        title: "Go to file…",
        group: "Navigate",
        shortcut: key("t"),
        run: () => setPalette("files"),
      },
      {
        id: "palette.files.mod",
        title: "Go to file…",
        group: "Navigate",
        shortcut: mod("p"),
        hidden: true,
        run: () => setPalette("files"),
      },
      {
        id: "triage",
        title: "Open Triage dashboard",
        group: "Navigate",
        run: () => router.push("/triage"),
      },
      {
        id: "sidebar",
        title: prefs.sidebarOpen ? "Hide pull request list" : "Show pull request list",
        group: "View",
        shortcut: symbol("["),
        run: () => setPrefs({ sidebarOpen: !prefs.sidebarOpen }),
      },
      {
        id: "help",
        title: "Keyboard shortcuts",
        group: "General",
        shortcut: symbol("?"),
        run: () => setHelp(true),
      },
      {
        id: "settings",
        title: "Settings…",
        group: "General",
        shortcut: mod(","),
        run: () => setSettings({}),
      },
    ],
    [prefs.sidebarOpen, router],
  );
  useCommands(commands);

  return (
    <div className="flex h-full">
      {prefs.sidebarOpen && (
        <>
          <div style={{ width: prefs.sidebarWidth }} className="shrink-0">
            <Sidebar session={session} />
          </div>
          <Resizer
            width={prefs.sidebarWidth}
            min={200}
            max={480}
            onResize={(sidebarWidth) => setPrefs({ sidebarWidth })}
          />
        </>
      )}
      <PreviewPoolProvider containerRef={mainRef}>
        <main ref={mainRef} className="relative min-w-0 flex-1">
          {children}
          <PreviewPoolHost />
        </main>
      </PreviewPoolProvider>
      {palette && <CommandPalette mode={palette} onClose={() => setPalette(null)} />}
      {help && <ShortcutsHelp onClose={() => setHelp(false)} />}
      {settings && <SettingsDialog target={settings} onClose={() => setSettings(null)} />}
      <Toaster />
    </div>
  );
}
