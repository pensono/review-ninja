"use client";

import { useState, type ReactNode } from "react";

import { Dialog } from "@/components/ui";
import { getPrefs, setPrefs, usePrefs } from "@/lib/prefs";
import { parseLabels, parsePeople, parseRepos, type PriorityRules } from "@/lib/priority";
import { MAX_CONTEXT_LINES } from "@/lib/search";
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

function setPriority(patch: Partial<PriorityRules>) {
  setPrefs({ priority: { ...getPrefs().priority, ...patch } });
}

/** A text field that applies its value on Enter or when left, rather than on every keystroke. */
function RuleField({
  label,
  detail,
  placeholder,
  value,
  onCommit,
  mono = false,
}: {
  label: string;
  detail: string;
  placeholder: string;
  value: string;
  onCommit: (text: string) => void;
  mono?: boolean;
}) {
  const [text, setText] = useState(value);
  const [seen, setSeen] = useState(value);
  // Follows the saved value when it changes from elsewhere, such as parsing away invalid entries.
  if (value !== seen) {
    setSeen(value);
    setText(value);
  }
  const commit = () => {
    if (text !== value) onCommit(text);
  };
  return (
    <label className="flex flex-col gap-1 py-2">
      <span>{label}</span>
      <input
        value={text}
        placeholder={placeholder}
        onChange={(event) => setText(event.target.value)}
        onBlur={commit}
        onKeyDown={(event) => {
          if (event.key === "Enter") commit();
        }}
        className={cn(
          "selectable h-7 rounded-md border border-line bg-bg px-2 text-[13px] outline-none placeholder:text-fg-3 focus:border-accent",
          mono && "font-mono text-[12px]",
        )}
      />
      <span className="text-xs text-fg-3">{detail}</span>
    </label>
  );
}

const CONTEXT_CHOICES = Array.from({ length: MAX_CONTEXT_LINES + 1 }, (_, n) => n);

export function SettingsDialog({ onClose }: { onClose: () => void }) {
  const prefs = usePrefs();
  return (
    <Dialog onClose={onClose} label="Settings" className="max-w-[460px]">
      <div className="border-b border-line-soft px-4 py-3 text-[15px] font-semibold">Settings</div>
      <div className="overflow-y-auto px-4 py-2">
        <div className="pt-2 text-[11px] font-semibold tracking-wide text-fg-3 uppercase">High priority</div>
        <p className="pt-1 text-xs text-fg-2">
          Pull requests matching any of these are listed under High Priority, at the top of the sidebar.
        </p>
        <Setting label="Asked for by name" detail="Your review was requested directly, not through a team.">
          <Toggle
            label="Asked for by name"
            checked={prefs.priority.requestedByName}
            onChange={(requestedByName) => setPriority({ requestedByName })}
          />
        </Setting>
        <RuleField
          label="From these people"
          detail="Every open pull request one of them wrote, drafts included."
          placeholder="alice, bob"
          value={prefs.priority.people.join(", ")}
          onCommit={(text) => setPriority({ people: parsePeople(text) })}
        />
        <RuleField
          label="In these repositories"
          detail="Every open pull request in one of them, drafts included."
          placeholder="owner/repo, owner/other"
          value={prefs.priority.repos.join(", ")}
          onCommit={(text) => setPriority({ repos: parseRepos(text) })}
        />
        <RuleField
          label="With these labels"
          detail="Waiting for your review and carrying one of them."
          placeholder="urgent, p0"
          value={prefs.priority.labels.join(", ")}
          onCommit={(text) => setPriority({ labels: parseLabels(text) })}
        />
        <RuleField
          label="Matching this search"
          detail="Any GitHub search, limited to open pull requests."
          placeholder="org:acme label:hotfix"
          value={prefs.priority.query}
          onCommit={(query) => setPriority({ query: query.trim() })}
          mono
        />

        <div className="pt-4 text-[11px] font-semibold tracking-wide text-fg-3 uppercase">Search</div>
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
