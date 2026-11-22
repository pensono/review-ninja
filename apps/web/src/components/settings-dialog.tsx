"use client";

import { Columns2, Flame, MessageSquare, Search } from "lucide-react";
import { useRef, useState, type ReactNode } from "react";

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

const TABS = [
  { id: "diff", label: "Diff", icon: Columns2 },
  { id: "comments", label: "Comments", icon: MessageSquare },
  { id: "search", label: "Search", icon: Search },
  { id: "priority", label: "Priority", icon: Flame },
] as const;

type TabID = (typeof TABS)[number]["id"];

/** The tab last shown, for reopening the dialog where it was left. */
let lastTab: TabID = "diff";

function rememberTab(id: TabID) {
  lastTab = id;
}

export function SettingsDialog({ onClose }: { onClose: () => void }) {
  const [tab, setTab] = useState<TabID>(lastTab);
  const show = (next: TabID) => {
    rememberTab(next);
    setTab(next);
  };
  const tabs = useRef<HTMLDivElement>(null);

  return (
    <Dialog onClose={onClose} label="Settings" align="top" className="max-w-[480px]">
      <div
        ref={tabs}
        role="tablist"
        aria-label="Settings"
        className="flex justify-center gap-1 border-b border-line-soft px-4 py-2"
        onKeyDown={(event) => {
          if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
          event.preventDefault();
          const index = TABS.findIndex((t) => t.id === tab);
          const next = TABS[(index + (event.key === "ArrowRight" ? 1 : -1) + TABS.length) % TABS.length];
          show(next.id);
          tabs.current?.querySelector<HTMLElement>(`#settings-tab-${next.id}`)?.focus();
        }}
      >
        {TABS.map(({ id, label, icon: Icon }) => (
          <button
            key={id}
            id={`settings-tab-${id}`}
            type="button"
            role="tab"
            aria-selected={tab === id}
            aria-controls="settings-panel"
            tabIndex={tab === id ? 0 : -1}
            onClick={() => show(id)}
            className={cn(
              "flex w-[76px] flex-col items-center gap-1 rounded-md px-2 py-1.5 text-[11px] font-medium transition-colors",
              tab === id ? "bg-active text-accent" : "text-fg-2 hover:bg-hover hover:text-fg",
            )}
          >
            <Icon className="size-[18px]" strokeWidth={1.75} />
            {label}
          </button>
        ))}
      </div>
      <div
        id="settings-panel"
        role="tabpanel"
        aria-labelledby={`settings-tab-${tab}`}
        className="overflow-y-auto px-4 py-2"
      >
        {tab === "diff" && <DiffSettings />}
        {tab === "comments" && <CommentSettings />}
        {tab === "search" && <SearchSettings />}
        {tab === "priority" && <PrioritySettings />}
      </div>
    </Dialog>
  );
}

function DiffSettings() {
  const prefs = usePrefs();
  return (
    <>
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
    </>
  );
}

function CommentSettings() {
  const prefs = usePrefs();
  return (
    <Setting
      label="New comments"
      detail={
        "What ⌘↵ and the main button do while you have no review under way; ⇧⌘↵ does the other. " +
        "Once a review is under way, comments are added to it."
      }
    >
      <select
        aria-label="New comments"
        value={prefs.commentsStartReview ? "review" : "comment"}
        onChange={(event) => setPrefs({ commentsStartReview: event.target.value === "review" })}
        className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
      >
        <option value="comment">Post right away</option>
        <option value="review">Start a review</option>
      </select>
    </Setting>
  );
}

function SearchSettings() {
  const prefs = usePrefs();
  return (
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
  );
}

function PrioritySettings() {
  const prefs = usePrefs();
  return (
    <>
      <p className="pt-2 text-xs text-fg-2">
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
    </>
  );
}
