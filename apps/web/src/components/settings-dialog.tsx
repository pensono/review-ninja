"use client";

import type { ReactNode } from "react";

import { Dialog } from "@/components/ui";
import { MAX_CONTEXT_LINES } from "@/lib/search";
import { setPrefs, usePrefs } from "@/lib/prefs";
import { cn } from "@/lib/util";

let openSettings: (() => void) | null = null;

/** Lets the shell, which owns the dialog, expose how to open it. */
export function registerSettingsOpener(open: (() => void) | null) {
  openSettings = open;
}

export function showSettings() {
  openSettings?.();
}

function Setting({ label, detail, children }: { label: string; detail?: string; children: ReactNode }) {
  return (
    <div className="flex items-center gap-4 py-2.5">
      <div className="min-w-0 flex-1">
        <div>{label}</div>
        {detail && <div className="text-xs text-fg-3">{detail}</div>}
      </div>
      {children}
    </div>
  );
}

function Toggle({ label, checked, onChange }: { label: string; checked: boolean; onChange: (value: boolean) => void }) {
  return (
    <button
      type="button"
      role="switch"
      aria-label={label}
      aria-checked={checked}
      onClick={() => onChange(!checked)}
      className={cn(
        "relative h-[18px] w-8 shrink-0 rounded-full transition-colors",
        checked ? "bg-accent" : "bg-active",
      )}
    >
      <span
        className={cn(
          "absolute top-[2px] size-[14px] rounded-full bg-white shadow transition-[left]",
          checked ? "left-[16px]" : "left-[2px]",
        )}
      />
    </button>
  );
}

const CONTEXT_CHOICES = Array.from({ length: MAX_CONTEXT_LINES + 1 }, (_, n) => n);

export function SettingsDialog({ onClose }: { onClose: () => void }) {
  const prefs = usePrefs();
  return (
    <Dialog onClose={onClose} label="Settings" className="max-w-[460px]">
      <div className="border-b border-line-soft px-4 py-3 text-[15px] font-semibold">Settings</div>
      <div className="overflow-y-auto px-4 py-2">
        <div className="pt-2 text-[11px] font-semibold tracking-wide text-fg-3 uppercase">Search</div>
        <Setting label="Context lines" detail="Lines shown above and below each search result.">
          <select
            aria-label="Context lines"
            value={prefs.searchContext}
            onChange={(event) => setPrefs({ searchContext: Number(event.target.value) })}
            className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
          >
            {CONTEXT_CHOICES.map((n) => (
              <option key={n} value={n}>
                {n}
              </option>
            ))}
          </select>
        </Setting>

        <div className="pt-4 text-[11px] font-semibold tracking-wide text-fg-3 uppercase">Diff</div>
        <Setting label="Split view" detail="The old file on the left, the new file on the right.">
          <Toggle
            label="Split view"
            checked={prefs.viewMode === "split"}
            onChange={(split) => setPrefs({ viewMode: split ? "split" : "unified" })}
          />
        </Setting>
        <Setting label="Show changes only" detail="Fold away unchanged parts of each file.">
          <Toggle
            label="Show changes only"
            checked={prefs.collapseUnchanged}
            onChange={(collapseUnchanged) => setPrefs({ collapseUnchanged })}
          />
        </Setting>
        <Setting label="Wrap long lines">
          <Toggle label="Wrap long lines" checked={prefs.wrapLines} onChange={(wrapLines) => setPrefs({ wrapLines })} />
        </Setting>
      </div>
    </Dialog>
  );
}
