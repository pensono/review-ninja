"use client";

import { useQuery, useQueryClient } from "@tanstack/react-query";
import {
  ChevronDown,
  ChevronRight,
  Columns2,
  Eye,
  EyeOff,
  GripVertical,
  Inbox,
  KeyRound,
  MessageSquare,
  PanelLeft,
  Plus,
  Search,
  Upload,
} from "lucide-react";
import { useEffect, useRef, useState, type ReactNode } from "react";

import { TogglePillPicker } from "@/components/token-selector";
import { TriageListEditor } from "@/components/triage/triage-view";
import { Button, Dialog } from "@/components/ui";
import { ApiFailure, api, keys, type GitHubLoginMethod } from "@/lib/api";
import {
  FX_API_KEY_PROVIDERS,
  FX_PROVIDERS,
  getFxProviderMeta,
  type FxLoginChoice,
  type FxLoginChoicePrompt,
  type FxProvider,
  type FxProviderLoginPollPayload,
  type FxProviderLoginStartPayload,
  type FxRuntimeMethod,
  type FxRuntimeStatusPayload,
} from "@/lib/fx-runtime";
import { forgetSection } from "@/lib/inbox";
import { getPrefs, setPrefs, usePrefs } from "@/lib/prefs";
import { hasPriorityRules, type PriorityRules } from "@/lib/priority";
import { REVIEW_READY_RULES, type ReviewReadyRule } from "@/lib/review";
import { MAX_CONTEXT_LINES } from "@/lib/search";
import type { CommentDisplayStyle } from "@/lib/diff/layout";
import { MAX_STICKY_MAX_LINES, MIN_STICKY_MAX_LINES, type StickyModel } from "@/lib/diff/sticky-scopes";
import { moveSection, newSection, sidebarSections, type CustomSection } from "@/lib/sections";
import {
  chosenTheme,
  DEFAULT_DARK_THEME,
  DEFAULT_LIGHT_THEME,
  importTheme,
  PRESET_THEMES,
  type SyntaxKind,
  type SyntaxTheme,
} from "@/lib/syntax-theme";
import {
  createTriageList,
  isTriageListConfigured,
  triageDisplayName,
  type TriageList,
  type TriageRowStyle,
} from "@/lib/triage";
import { cn } from "@/lib/util";

/** Where the dialog opens: a tab, and in the Sidebar tab a custom section to edit. */
export interface SettingsTarget {
  tab?: TabID;
  section?: string;
}

let openSettings: ((target: SettingsTarget) => void) | null = null;

/** Lets the shell, which owns the dialog, expose how to open it. */
export function registerSettingsOpener(open: ((target: SettingsTarget) => void) | null) {
  openSettings = open;
}

export function showSettings(target: SettingsTarget = {}) {
  openSettings?.(target);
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

function updateSection(id: string, change: (section: CustomSection) => CustomSection) {
  setPrefs({ customSections: getPrefs().customSections.map((section) => (section.id === id ? change(section) : section)) });
}

function setRules(id: string, patch: Partial<PriorityRules>) {
  updateSection(id, (section) => ({ ...section, rules: { ...section.rules, ...patch } }));
}

const CONTEXT_CHOICES = Array.from({ length: MAX_CONTEXT_LINES + 1 }, (_, n) => n);

const TABS = [
  { id: "diff", label: "Diff", icon: Columns2 },
  { id: "review", label: "Review", icon: MessageSquare },
  { id: "search", label: "Search", icon: Search },
  { id: "sidebar", label: "Sidebar", icon: PanelLeft },
  { id: "triage", label: "Triage", icon: Inbox },
  { id: "logins", label: "Logins", icon: KeyRound },
] as const;

type TabID = (typeof TABS)[number]["id"];

/** The tab last shown, for reopening the dialog where it was left. */
let lastTab: TabID = "diff";

function rememberTab(id: TabID) {
  lastTab = id;
}

export function SettingsDialog({ target, onClose }: { target: SettingsTarget; onClose: () => void }) {
  const [tab, setTab] = useState<TabID>(() => {
    const initial = target.tab ?? (target.section ? "sidebar" : lastTab);
    rememberTab(initial);
    return initial;
  });
  const show = (next: TabID) => {
    rememberTab(next);
    setTab(next);
  };
  const tabs = useRef<HTMLDivElement>(null);

  return (
    <Dialog onClose={onClose} label="Settings" align="top" className="max-w-[560px]">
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
        {tab === "review" && <ReviewSettings />}
        {tab === "search" && <SearchSettings />}
        {tab === "sidebar" && <SidebarSettings initialSection={target.section} />}
        {tab === "triage" && <TriageSettings />}
        {tab === "logins" && <LoginSettings />}
      </div>
    </Dialog>
  );
}

const STICKY_MAX_LINE_CHOICES = Array.from(
  { length: MAX_STICKY_MAX_LINES - MIN_STICKY_MAX_LINES + 1 },
  (_, i) => MIN_STICKY_MAX_LINES + i,
);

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
      <Setting
        label="Comments"
        detail="Show review comments in draggable floating windows beside the code, or inline between lines."
      >
        <select
          aria-label="Comment display in diffs"
          value={prefs.commentDisplayStyle}
          onChange={(event) => setPrefs({ commentDisplayStyle: event.target.value as CommentDisplayStyle })}
          className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
        >
          <option value="floating">Floating windows</option>
          <option value="inline">Inline</option>
        </select>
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
      <Setting
        label="Skip changes to imports"
        detail="Files open centered on their first change, passing over changes that only add or remove imports."
      >
        <Toggle
          label="Skip changes to imports"
          checked={prefs.skipImports}
          onChange={(skipImports) => setPrefs({ skipImports })}
        />
      </Setting>
      <Setting
        label="Sticky signatures"
        detail="Keep enclosing scopes pinned at the top while scrolling, using VS Code's Sticky Scroll rules."
      >
        <Toggle
          label="Sticky signatures"
          checked={prefs.stickySignatures}
          onChange={(stickySignatures) => setPrefs({ stickySignatures })}
        />
      </Setting>
      {prefs.stickySignatures && (
        <div className="mb-1 ml-3 border-l border-line-soft pl-3">
          <Setting
            label="Default model"
            detail="Scope source: Outline falls back to Folding, then Indentation."
          >
            <select
              aria-label="Sticky scroll default model"
              value={prefs.stickyModel}
              onChange={(event) => setPrefs({ stickyModel: event.target.value as StickyModel })}
              className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
            >
              <option value="outline">Outline</option>
              <option value="folding">Folding</option>
              <option value="indentation">Indentation</option>
            </select>
          </Setting>
          <Setting label="Max sticky lines" detail="Maximum number of nested lines pinned at once.">
            <select
              aria-label="Max sticky lines"
              value={prefs.stickyMaxLines}
              onChange={(event) => setPrefs({ stickyMaxLines: Number(event.target.value) })}
              className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
            >
              {STICKY_MAX_LINE_CHOICES.map((n) => (
                <option key={n} value={n}>
                  {n}
                </option>
              ))}
            </select>
          </Setting>
          <Setting
            label="Scroll with editor"
            detail="Scroll sticky lines horizontally alongside unwrapped code."
          >
            <Toggle
              label="Scroll sticky lines with editor"
              checked={prefs.stickyScrollWithEditor}
              onChange={(stickyScrollWithEditor) => setPrefs({ stickyScrollWithEditor })}
            />
          </Setting>
        </div>
      )}
      <SyntaxSettings />
    </>
  );
}

/** A few lines of code, as words and the kind each is coloured as. */
const PREVIEW: [string, SyntaxKind?][][] = [
  [["// Says hello", "comment"]],
  [
    ["function", "keyword"],
    [" "],
    ["greet", "function"],
    ["("],
    ["name", "variable"],
    [": "],
    ["string", "type"],
    [") {"],
  ],
  [["  const", "keyword"], [" count = "], ["42", "number"], [";"]],
  [["  console"], ["."], ["log", "function"], ["("], ['"Hello"', "string"], [");"]],
  [["}"]],
];

/** Each mode's background and text colour, which the preview of the other mode can't take from the page. */
const PREVIEW_COLORS = { light: ["#ffffff", "#1d1d1f"], dark: ["#1c1c1f", "#f2f2f4"] } as const;

function SyntaxPreview({ theme, mode }: { theme: SyntaxTheme; mode: "light" | "dark" }) {
  const [background, foreground] = PREVIEW_COLORS[mode];
  return (
    <pre
      aria-label={`Preview of ${theme.name}`}
      style={{ background, color: foreground }}
      className={cn(
        "min-w-0 flex-1 overflow-hidden rounded-md border border-line px-2.5 py-2",
        "font-mono text-[11px] leading-[1.5]",
      )}
    >
      {PREVIEW.map((line, index) => (
        <div key={index}>
          {line.map(([text, kind], part) => (
            <span key={part} style={kind && { color: theme.colors[kind] }}>
              {text}
            </span>
          ))}
        </div>
      ))}
    </pre>
  );
}

function SyntaxSettings() {
  const prefs = usePrefs();
  const [error, setError] = useState<string | null>(null);
  const file = useRef<HTMLInputElement>(null);
  const themes = [...PRESET_THEMES, ...prefs.importedThemes];
  const light = chosenTheme(prefs.syntaxLight, false, prefs.importedThemes);
  const dark = chosenTheme(prefs.syntaxDark, true, prefs.importedThemes);

  const picker = (label: string, mode: "light" | "dark", selected: SyntaxTheme) => (
    <Setting label={label}>
      <select
        aria-label={`Syntax colors in ${mode} mode`}
        value={selected.id}
        onChange={(event) =>
          setPrefs(mode === "dark" ? { syntaxDark: event.target.value } : { syntaxLight: event.target.value })
        }
        className="h-7 max-w-[200px] rounded-md border border-line bg-bg px-2 text-[13px]"
      >
        {/* Themes made for the mode come first. */}
        {(mode === "dark" ? [true, false] : [false, true]).map((group) => (
          <optgroup key={String(group)} label={group ? "Dark" : "Light"}>
            {themes
              .filter((theme) => theme.dark === group)
              .map((theme) => (
                <option key={theme.id} value={theme.id}>
                  {theme.name}
                </option>
              ))}
          </optgroup>
        ))}
      </select>
    </Setting>
  );

  const importFile = async (chosen: File) => {
    setError(null);
    try {
      const theme = importTheme(await chosen.text(), chosen.name);
      const { importedThemes } = getPrefs();
      setPrefs({
        importedThemes: [...importedThemes, theme],
        ...(theme.dark ? { syntaxDark: theme.id } : { syntaxLight: theme.id }),
      });
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    }
  };

  const remove = (id: string) => {
    const current = getPrefs();
    setPrefs({
      importedThemes: current.importedThemes.filter((theme) => theme.id !== id),
      ...(current.syntaxLight === id ? { syntaxLight: DEFAULT_LIGHT_THEME } : {}),
      ...(current.syntaxDark === id ? { syntaxDark: DEFAULT_DARK_THEME } : {}),
    });
  };

  return (
    <section aria-label="Syntax colors" className="mt-2 border-t border-line-soft pt-2">
      <div className="pt-1.5 font-medium">Syntax colors</div>
      {picker("Light mode", "light", light)}
      {picker("Dark mode", "dark", dark)}
      <div className="flex gap-2 pb-2">
        <SyntaxPreview theme={light} mode="light" />
        <SyntaxPreview theme={dark} mode="dark" />
      </div>
      {prefs.importedThemes.length > 0 && (
        <ul aria-label="Imported themes" className="mb-2 rounded-md border border-line-soft">
          {prefs.importedThemes.map((theme, index) => (
            <li
              key={theme.id}
              className={cn("flex h-8 items-center gap-2 pr-1 pl-2.5", index > 0 && "border-t border-line-soft")}
            >
              <span className="min-w-0 flex-1 truncate">{theme.name}</span>
              <span className="text-[11px] text-fg-3">{theme.dark ? "Dark" : "Light"}</span>
              <Button size="sm" variant="ghost" onClick={() => remove(theme.id)} aria-label={`Remove ${theme.name}`}>
                Remove
              </Button>
            </li>
          ))}
        </ul>
      )}
      <div className="flex items-center gap-3 pb-2">
        <Button size="sm" onClick={() => file.current?.click()}>
          <Upload size={13} />
          Import theme…
        </Button>
        <span className="text-xs text-fg-3">VS Code, TextMate, or Xcode themes</span>
        <input
          ref={file}
          type="file"
          accept=".json,.jsonc,.tmTheme,.xccolortheme,.plist"
          hidden
          onChange={(event) => {
            const chosen = event.target.files?.[0];
            event.target.value = "";
            if (chosen) void importFile(chosen);
          }}
        />
      </div>
      {error && (
        <p role="alert" className="pb-2 text-xs text-del">
          {error}
        </p>
      )}
    </section>
  );
}

function ReviewSettings() {
  const prefs = usePrefs();
  return (
    <>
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
      <section aria-label="Show as Ready if" className="mt-2 border-t border-line-soft pt-2">
        <div className="pt-1.5 font-medium">Show as Ready if</div>
        <div className="text-xs text-fg-3">
          Controls when human or bot approvals turn the Reviews status dot green.
        </div>
        <Setting label="Human reviewers">
          <select
            aria-label="Human reviewers"
            value={prefs.humanReviewReadyRule}
            onChange={(event) => setPrefs({ humanReviewReadyRule: event.target.value as ReviewReadyRule })}
            className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
          >
            {REVIEW_READY_RULES.map((rule) => (
              <option key={rule.value} value={rule.value}>
                {rule.label}
              </option>
            ))}
          </select>
        </Setting>
        <Setting label="Bot reviewers">
          <select
            aria-label="Bot reviewers"
            value={prefs.botReviewReadyRule}
            onChange={(event) => setPrefs({ botReviewReadyRule: event.target.value as ReviewReadyRule })}
            className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
          >
            {REVIEW_READY_RULES.map((rule) => (
              <option key={rule.value} value={rule.value}>
                {rule.label}
              </option>
            ))}
          </select>
        </Setting>
      </section>
    </>
  );
}

const GITHUB_TOKEN_CREATE_URL =
  "https://github.com/settings/tokens/new?scopes=repo,read:org&description=Review%20Ninja";

type CursorLoginMethod = "auto" | "key" | "env";

interface CursorKeyStatus {
  configured: boolean;
  source: "cookie" | "env" | null;
  method: CursorLoginMethod;
  detected: {
    hasCookieKey: boolean;
    hasEnvKey: boolean;
    hasLocalDatabase: boolean;
    hasDesktopBridge: boolean;
    localLabel: string;
    autoMethod: "key" | "env" | null;
    autoLabel: string;
  };
}

function sourceLabel(source: "cookie" | "env" | "cli"): string {
  switch (source) {
    case "cookie":
      return "Personal Access Token";
    case "cli":
      return "GitHub CLI";
    case "env":
      return "GITHUB_TOKEN";
  }
}

function LoginSettings() {
  return (
    <>
      <GitHubLoginSetting />
      <CursorKeySetting />
      <FxLoginSetting />
    </>
  );
}

function GitHubLoginSetting() {
  const client = useQueryClient();
  const session = useQuery({
    queryKey: keys.session,
    queryFn: () => api.session(true),
  });
  const serverMethod: GitHubLoginMethod = session.data?.method ?? "auto";
  const detected = session.data?.detected;

  const [selected, setSelected] = useState<GitHubLoginMethod | null>(null);
  const [editingToken, setEditingToken] = useState(false);
  const [tokenInput, setTokenInput] = useState("");
  const [cliPromptOpen, setCliPromptOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const method = selected ?? serverMethod;
  const effective = method === "auto" ? (detected?.autoMethod ?? null) : method;

  const applyMethod = async (next: GitHubLoginMethod) => {
    setSelected(next);
    setError(null);
    setCliPromptOpen(false);

    if (next === "token" && !detected?.hasCookieToken) {
      setEditingToken(true);
      return;
    }
    setEditingToken(false);

    if (next === "cli" && detected && (!detected.cliInstalled || !detected.cliAuthenticated)) {
      return;
    }

    setBusy(true);
    try {
      const updated = await api.setGitHubLoginMethod(next);
      client.setQueryData(keys.session, updated);
      setSelected(null);
      await client.invalidateQueries({ queryKey: ["inbox"] });
    } catch (failure) {
      setError(failure instanceof ApiFailure ? failure.message : "Could not switch GitHub login");
    } finally {
      setBusy(false);
    }
  };

  const saveToken = async () => {
    const trimmed = tokenInput.trim();
    if (!trimmed || busy) return;
    setBusy(true);
    setError(null);
    try {
      const targetMethod: GitHubLoginMethod = method === "token" ? "token" : serverMethod;
      const updated = await api.signIn(trimmed, targetMethod);
      client.setQueryData(keys.session, updated);
      setTokenInput("");
      setEditingToken(false);
      setSelected(null);
      await client.invalidateQueries({ queryKey: ["inbox"] });
    } catch (failure) {
      setError(failure instanceof ApiFailure ? failure.message : "Could not sign in with token");
    } finally {
      setBusy(false);
    }
  };

  const removeToken = async () => {
    if (busy) return;
    setBusy(true);
    setError(null);
    try {
      await api.signOut();
      setEditingToken(false);
      setTokenInput("");
      setSelected(null);
      await client.invalidateQueries({ queryKey: keys.session });
    } finally {
      setBusy(false);
    }
  };

  const checkCliAgain = async () => {
    setBusy(true);
    setError(null);
    try {
      const updated = await api.setGitHubLoginMethod(method === "auto" ? "auto" : "cli");
      client.setQueryData(keys.session, updated);
      setCliPromptOpen(false);
      setSelected(null);
      await client.invalidateQueries({ queryKey: ["inbox"] });
    } catch (failure) {
      setError(failure instanceof ApiFailure ? failure.message : "GitHub CLI is not signed in yet");
    } finally {
      setBusy(false);
    }
  };

  const renderActionButton = () => {
    if (effective === "token") {
      return (
        <Button size="sm" onClick={() => setEditingToken((open) => !open)} disabled={busy}>
          {detected?.hasCookieToken ? "Change Token…" : "Set Token…"}
        </Button>
      );
    }
    if (effective === "cli") {
      if (detected && !detected.cliInstalled) {
        return (
          <a
            href="https://cli.github.com"
            target="_blank"
            rel="noopener noreferrer"
            className="inline-flex h-7 items-center rounded-md border border-line bg-bg px-2.5 text-xs font-medium text-fg hover:bg-hover"
          >
            Install gh…
          </a>
        );
      }
      if (detected && !detected.cliAuthenticated) {
        return (
          <Button size="sm" onClick={() => setCliPromptOpen((open) => !open)} disabled={busy}>
            Sign In…
          </Button>
        );
      }
      if (session.data && session.data.source !== "cli") {
        return (
          <Button size="sm" onClick={() => void checkCliAgain()} disabled={busy}>
            Sign In
          </Button>
        );
      }
      return null;
    }
    if (method === "auto" && effective === null) {
      return (
        <Button size="sm" onClick={() => setEditingToken((open) => !open)} disabled={busy}>
          Sign In…
        </Button>
      );
    }
    return null;
  };

  const detail = session.data
    ? `Signed in as @${session.data.viewer.login} via ${sourceLabel(session.data.source)}.`
    : "Choose how Review Ninja authenticates with GitHub.";

  return (
    <section aria-label="GitHub">
      <div className="pt-1.5 font-medium">GitHub</div>
      <Setting label="Account" detail={detail}>
        <div className="flex shrink-0 items-center gap-2">
          {renderActionButton()}
          <select
            aria-label="GitHub login method"
            value={method}
            disabled={busy}
            onChange={(event) => void applyMethod(event.target.value as GitHubLoginMethod)}
            className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
          >
            <option value="auto">{detected?.autoLabel ?? "Auto"}</option>
            <option value="cli">GitHub CLI</option>
            <option value="token">Personal Access Token</option>
            <option value="env">GITHUB_TOKEN</option>
          </select>
        </div>
      </Setting>

      {editingToken && (
        <div className="mb-2 rounded-md border border-line-soft bg-bg/50 p-2.5">
          <div className="flex items-center gap-2">
            <input
              type="password"
              aria-label="GitHub personal access token"
              placeholder="ghp_…"
              value={tokenInput}
              disabled={busy}
              onChange={(event) => setTokenInput(event.target.value)}
              onKeyDown={(event) => {
                if (event.key === "Enter") void saveToken();
              }}
              className="selectable h-7 min-w-0 flex-1 rounded-md border border-line bg-bg px-2 font-mono text-[12px] outline-none placeholder:text-fg-3 focus:border-accent"
            />
            <Button size="sm" variant="primary" onClick={() => void saveToken()} disabled={busy || !tokenInput.trim()}>
              Save
            </Button>
          </div>
          <div className="mt-2 flex items-center gap-2 text-xs text-fg-3">
            <a
              href={GITHUB_TOKEN_CREATE_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="text-accent hover:underline"
            >
              Create a token…
            </a>
            <span className="flex-1" />
            {detected?.hasCookieToken && (
              <Button size="sm" variant="ghost" onClick={() => void removeToken()} disabled={busy}>
                Remove
              </Button>
            )}
            <Button
              size="sm"
              variant="ghost"
              onClick={() => {
                setEditingToken(false);
                setTokenInput("");
                setSelected(null);
              }}
              disabled={busy}
            >
              Cancel
            </Button>
          </div>
        </div>
      )}

      {cliPromptOpen && (
        <div className="mb-2 flex items-center gap-2 rounded-md border border-line-soft bg-bg/50 px-2.5 py-2 text-xs text-fg-2">
          <span className="min-w-0 flex-1">
            Run <code className="font-mono">gh auth login</code> in a terminal, then check again.
          </span>
          <Button size="sm" onClick={() => void checkCliAgain()} disabled={busy}>
            Check Again
          </Button>
        </div>
      )}

      {error && (
        <p role="alert" className="pb-2 text-xs text-del">
          {error}
        </p>
      )}
    </section>
  );
}

function CursorKeySetting() {
  const [status, setStatus] = useState<CursorKeyStatus | null>(null);
  const [editing, setEditing] = useState(false);
  const [input, setInput] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    fetch("/api/cursor-key")
      .then((res) => (res.ok ? (res.json() as Promise<CursorKeyStatus>) : null))
      .then((data) => {
        if (!cancelled && data) setStatus(data);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, []);

  const method: CursorLoginMethod = status?.method ?? "auto";
  const detected = status?.detected;
  const effective = method === "auto" ? (detected?.autoMethod ?? null) : method;

  const changeMethod = async (next: CursorLoginMethod) => {
    setBusy(true);
    setError(null);
    try {
      const res = await fetch("/api/cursor-key", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ method: next }),
      });
      const data = (await res.json().catch(() => null)) as (CursorKeyStatus & { error?: string }) | null;
      if (!res.ok || !data) throw new Error(data?.error ?? "Could not update Grok Build login method");
      setStatus(data);
      setEditing(next === "key" && !data.detected.hasCookieKey);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      setBusy(false);
    }
  };

  const save = async () => {
    const key = input.trim();
    if (!key || busy) return;
    setBusy(true);
    setError(null);
    try {
      const res = await fetch("/api/cursor-key", {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ key }),
      });
      const data = (await res.json().catch(() => null)) as (CursorKeyStatus & { error?: string }) | null;
      if (!res.ok || !data) throw new Error(data?.error ?? "Could not save Grok Build API key");
      setStatus(data);
      setInput("");
      setEditing(false);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      setBusy(false);
    }
  };

  const remove = async () => {
    if (busy) return;
    setBusy(true);
    setError(null);
    try {
      const res = await fetch("/api/cursor-key", { method: "DELETE" });
      const data = (await res.json().catch(() => null)) as CursorKeyStatus | null;
      if (res.ok && data) setStatus(data);
      setEditing(false);
      setInput("");
    } finally {
      setBusy(false);
    }
  };

  const needsKeyButton = effective === "key" || (method === "auto" && effective === null);

  return (
    <section aria-label="Grok Build" className="mt-2 border-t border-line-soft pt-2">
      <div className="pt-1.5 font-medium">Grok Build</div>
      <Setting
        label="Local"
        detail="Reads Grok Build's local sessions (~/.grok/agent-host-daemon) directly and sends replies via Desktop Bridge when enabled in Beta settings."
      >
        <span className="shrink-0 text-xs text-fg-2">{detected?.localLabel ?? "Checking…"}</span>
      </Setting>
      <Setting label="Cloud Agents" detail="Sends diff replies directly to Cloud Agent (bc-*) chats via the Grok Build API.">
        <div className="flex shrink-0 items-center gap-2">
          {needsKeyButton && (
            <Button size="sm" onClick={() => setEditing((open) => !open)} disabled={busy}>
              {detected?.hasCookieKey ? "Change Key…" : "Set Key…"}
            </Button>
          )}
          <select
            aria-label="Grok Build Cloud Agents login method"
            value={method}
            disabled={busy}
            onChange={(event) => void changeMethod(event.target.value as CursorLoginMethod)}
            className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
          >
            <option value="auto">{detected?.autoLabel ?? "Auto"}</option>
            <option value="key">API Key</option>
            <option value="env">CURSOR_API_KEY</option>
          </select>
        </div>
      </Setting>

      {editing && (
        <div className="mb-2 rounded-md border border-line-soft bg-bg/50 p-2.5">
          <div className="flex items-center gap-2">
            <input
              type="password"
              aria-label="Grok Build Cloud Agents API key"
              placeholder="key_…"
              value={input}
              disabled={busy}
              onChange={(event) => setInput(event.target.value)}
              onKeyDown={(event) => {
                if (event.key === "Enter") void save();
              }}
              className="selectable h-7 min-w-0 flex-1 rounded-md border border-line bg-bg px-2 font-mono text-[12px] outline-none placeholder:text-fg-3 focus:border-accent"
            />
            <Button size="sm" variant="primary" onClick={() => void save()} disabled={busy || !input.trim()}>
              Save
            </Button>
          </div>
          <div className="mt-2 flex items-center justify-end gap-2">
            {detected?.hasCookieKey && (
              <Button size="sm" variant="ghost" onClick={() => void remove()} disabled={busy}>
                Remove
              </Button>
            )}
            <Button
              size="sm"
              variant="ghost"
              onClick={() => {
                setEditing(false);
                setInput("");
              }}
              disabled={busy}
            >
              Cancel
            </Button>
          </div>
        </div>
      )}

      {method === "env" && !detected?.hasEnvKey && (
        <p className="pb-2 text-xs text-fg-3">CURSOR_API_KEY is not set in the server environment.</p>
      )}
      {error && (
        <p role="alert" className="pb-2 text-xs text-del">
          {error}
        </p>
      )}
    </section>
  );
}

function FxLoginSetting() {
  const [status, setStatus] = useState<FxRuntimeStatusPayload | null>(null);
  const [editingKey, setEditingKey] = useState(false);
  const [keyInput, setKeyInput] = useState("");
  const [manualInput, setManualInput] = useState("");
  const [copiedCode, setCopiedCode] = useState(false);
  const [busy, setBusy] = useState(false);
  const [installing, setInstalling] = useState(false);
  const [loginSession, setLoginSession] = useState<FxProviderLoginStartPayload | null>(null);
  const [loginPrompt, setLoginPrompt] = useState<FxLoginChoicePrompt | null>(null);
  const [error, setError] = useState<string | null>(null);

  const loadStatus = async () => {
    try {
      const res = await fetch("/api/fx");
      if (res.ok) {
        const data = (await res.json()) as FxRuntimeStatusPayload;
        setStatus(data);
      }
    } catch {
      // ignore transient load failures
    }
  };

  useEffect(() => {
    let cancelled = false;
    fetch("/api/fx")
      .then((res) => (res.ok ? (res.json() as Promise<FxRuntimeStatusPayload>) : null))
      .then((data) => {
        if (!cancelled && data) setStatus(data);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    if (!loginSession) return;
    let cancelled = false;
    const poll = async () => {
      try {
        const res = await fetch(`/api/fx/login?id=${encodeURIComponent(loginSession.loginId)}`);
        const data = (await res.json().catch(() => null)) as FxProviderLoginPollPayload | null;
        if (cancelled || !data) return;
        if (data.status === "completed") {
          setLoginSession(null);
          setLoginPrompt(null);
          setManualInput("");
          setCopiedCode(false);
          await loadStatus();
        } else if (data.status === "failed") {
          setLoginSession(null);
          setLoginPrompt(null);
          setManualInput("");
          setError(data.error ?? "Sign-in did not complete.");
        } else {
          setLoginPrompt(data.prompt ?? null);
        }
      } catch {
        // retry on next tick
      }
    };
    const timer = window.setInterval(() => void poll(), 1200);
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, [loginSession]);

  const method: FxRuntimeMethod = status?.method ?? "auto";
  const provider: FxProvider = status?.provider ?? "vercel";
  const effectiveMode: Exclude<FxRuntimeMethod, "auto"> =
    method === "auto"
      ? !status || status.localInstalled
        ? "local"
        : status.hasSavedApiKey
          ? "embedded-api-key"
          : "embedded-oauth"
      : method;
  const isEmbeddedMode = effectiveMode === "embedded-oauth" || effectiveMode === "embedded-api-key";
  const activeApiKeyProvider: FxProvider = getFxProviderMeta(provider).apiKeyEnvName
    ? provider
    : (status?.savedApiKeyProvider ?? "vercel");
  const apiKeyProviderMeta = getFxProviderMeta(activeApiKeyProvider);
  const hasKeyForSelectedProvider =
    Boolean(status?.hasSavedApiKey) && status?.savedApiKeyProvider === activeApiKeyProvider;
  const isOAuthAuthenticated = effectiveMode === "embedded-oauth" && Boolean(status?.status?.authenticated);
  const needsDownload = isEmbeddedMode && Boolean(status) && !status?.embeddedInstalled;

  const patchSettings = async (body: { method?: FxRuntimeMethod; provider?: FxProvider }) => {
    setBusy(true);
    setError(null);
    try {
      const res = await fetch("/api/fx", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
      });
      const data = (await res.json().catch(() => null)) as (FxRuntimeStatusPayload & { error?: string }) | null;
      if (!res.ok || !data) throw new Error(data?.error ?? "Could not update fx settings");
      setStatus(data);
      const nextEffective: Exclude<FxRuntimeMethod, "auto"> =
        data.method === "auto"
          ? data.localInstalled
            ? "local"
            : data.hasSavedApiKey
              ? "embedded-api-key"
              : "embedded-oauth"
          : data.method;
      if (nextEffective !== "embedded-oauth" && loginSession) {
        await cancelLogin();
      }
      if (body.method === "embedded-api-key") {
        setEditingKey(!data.hasSavedApiKey);
        setKeyInput("");
      } else if (nextEffective !== "embedded-api-key") {
        setEditingKey(false);
        setKeyInput("");
      } else if (body.provider) {
        setEditingKey(!data.hasSavedApiKey || data.savedApiKeyProvider !== body.provider);
        setKeyInput("");
      }
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      setBusy(false);
    }
  };

  const installEmbedded = async () => {
    if (installing || busy) return;
    setInstalling(true);
    setError(null);
    try {
      const res = await fetch("/api/fx", { method: "POST" });
      const data = (await res.json().catch(() => null)) as (FxRuntimeStatusPayload & { error?: string }) | null;
      if (!res.ok || !data) throw new Error(data?.error ?? "Could not download embedded fx");
      setStatus(data);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      setInstalling(false);
    }
  };

  const startLogin = async () => {
    if (busy || installing) return;
    setBusy(true);
    setError(null);
    setEditingKey(false);
    setKeyInput("");
    setCopiedCode(false);
    try {
      const res = await fetch("/api/fx/login", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ provider }),
      });
      const data = (await res.json().catch(() => null)) as (FxProviderLoginStartPayload & { error?: string }) | null;
      if (!res.ok || !data) throw new Error(data?.error ?? "Could not start sign-in");
      setLoginSession(data);
      window.open(data.authorizeUrl, "_blank", "noopener,noreferrer");
      await loadStatus();
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      setBusy(false);
    }
  };

  const cancelLogin = async () => {
    if (!loginSession) return;
    const id = loginSession.loginId;
    setLoginSession(null);
    setLoginPrompt(null);
    setManualInput("");
    setCopiedCode(false);
    await fetch(`/api/fx/login?id=${encodeURIComponent(id)}`, { method: "DELETE" }).catch(() => {});
  };

  const selectChoice = async (choice: FxLoginChoice) => {
    if (!loginSession) return;
    setLoginPrompt(null);
    try {
      const res = await fetch("/api/fx/login", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id: loginSession.loginId, input: choice.value }),
      });
      if (!res.ok) {
        const data = (await res.json().catch(() => null)) as { error?: string } | null;
        setError(data?.error ?? "Could not submit selection");
      }
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    }
  };

  const submitManual = async () => {
    if (!loginSession || !manualInput.trim()) return;
    const value = manualInput.trim();
    setManualInput("");
    try {
      const res = await fetch("/api/fx/login", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id: loginSession.loginId, input: value }),
      });
      if (!res.ok) {
        const data = (await res.json().catch(() => null)) as { error?: string } | null;
        setError(data?.error ?? "Could not submit callback value");
      }
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    }
  };

  const saveApiKey = async () => {
    const trimmed = keyInput.trim();
    if (!trimmed || busy) return;
    setBusy(true);
    setError(null);
    try {
      const res = await fetch("/api/fx", {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ provider: activeApiKeyProvider, apiKey: trimmed }),
      });
      const data = (await res.json().catch(() => null)) as (FxRuntimeStatusPayload & { error?: string }) | null;
      if (!res.ok || !data) throw new Error(data?.error ?? "Could not save API key");
      setStatus(data);
      setKeyInput("");
      setEditingKey(false);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      setBusy(false);
    }
  };

  const removeApiKey = async () => {
    if (busy) return;
    setBusy(true);
    setError(null);
    try {
      const res = await fetch("/api/fx?scope=api-key", { method: "DELETE" });
      const data = (await res.json().catch(() => null)) as FxRuntimeStatusPayload | null;
      if (res.ok && data) setStatus(data);
      setEditingKey(false);
      setKeyInput("");
    } finally {
      setBusy(false);
    }
  };

  const signOut = async () => {
    if (busy) return;
    if (loginSession) await cancelLogin();
    setBusy(true);
    setError(null);
    try {
      const res = await fetch("/api/fx", { method: "DELETE" });
      const data = (await res.json().catch(() => null)) as FxRuntimeStatusPayload | null;
      if (res.ok && data) setStatus(data);
      setEditingKey(false);
      setKeyInput("");
    } finally {
      setBusy(false);
    }
  };

  const statusText = (() => {
    if (!status) return "Checking fx runtime…";
    let runtimeLabel: string;
    if (status.activeSource === "local") {
      runtimeLabel = `Local CLI${status.localVersion ? ` ${status.localVersion}` : ""}`;
    } else if (status.activeSource === "embedded") {
      const tag = status.embeddedBundled ? "Embedded - bundled" : "Embedded";
      runtimeLabel = `${tag}${status.embeddedVersion ? ` ${status.embeddedVersion}` : ""}`;
    } else if (method === "local") {
      return "Local fx CLI not found. Install from fx.sh or switch to Auto or Embedded.";
    } else if (method === "embedded-oauth") {
      return "Embedded fx is not downloaded yet. Click Download… or Sign In… to install it.";
    } else if (method === "embedded-api-key") {
      return "Embedded fx is not downloaded yet. Click Download… to install it.";
    } else {
      return "No fx runtime detected. Click Download… or Sign In… to use Embedded fx.";
    }

    if (effectiveMode === "embedded-api-key") {
      if (status.hasSavedApiKey && status.savedApiKeyProvider) {
        return `${runtimeLabel} · ${getFxProviderMeta(status.savedApiKeyProvider).label} API key saved`;
      }
      return `${runtimeLabel} · No API key saved`;
    }
    if (status.status?.authenticated) {
      const detail = status.status.team ? status.status.team : status.status.auth;
      return `${runtimeLabel} · Signed in (${detail})`;
    }
    return effectiveMode === "local"
      ? `${runtimeLabel} · Not signed in (run fx login in Terminal)`
      : `${runtimeLabel} · Not signed in`;
  })();

  const runtimeDetail =
    effectiveMode === "embedded-oauth"
      ? "Uses Review Ninja’s isolated embedded fx runtime with browser sign-in through the app."
      : effectiveMode === "embedded-api-key"
        ? "Uses Review Ninja’s isolated embedded fx runtime with a saved provider API key."
        : "Uses your local fx CLI and its ~/.fx sign-in. Auto prefers Local CLI and falls back to Embedded.";

  return (
    <section aria-label="fx" className="mt-2 border-t border-line-soft pt-2">
      <div className="pt-1.5 font-medium">fx</div>
      <Setting label="Runtime" detail={runtimeDetail}>
        <div className="flex shrink-0 items-center gap-2">
          {needsDownload && (
            <Button size="sm" onClick={() => void installEmbedded()} disabled={installing || busy}>
              {installing ? "Downloading…" : "Download…"}
            </Button>
          )}
          <select
            aria-label="fx runtime"
            value={method}
            disabled={busy || installing}
            onChange={(event) => void patchSettings({ method: event.target.value as FxRuntimeMethod })}
            className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
          >
            <option value="auto">{status?.autoLabel ?? "Auto"}</option>
            <option value="local">Local CLI</option>
            <option value="embedded-oauth">Embedded - Sign In</option>
            <option value="embedded-api-key">Embedded - API Key</option>
          </select>
        </div>
      </Setting>

      {effectiveMode === "embedded-oauth" && (
        <>
          <Setting
            label="Token Provider"
            detail="Sign in through Review Ninja to power MCP previews and agent sessions."
          >
            <div className="flex shrink-0 items-center gap-2">
              {loginSession ? (
                <Button size="sm" onClick={() => void cancelLogin()}>
                  Cancel
                </Button>
              ) : (
                <Button
                  size="sm"
                  onClick={() => void startLogin()}
                  disabled={busy || installing}
                >
                  {busy ? "Starting…" : "Sign In…"}
                </Button>
              )}
              <select
                aria-label="fx token provider"
                value={provider}
                disabled={busy || installing || Boolean(loginSession)}
                onChange={(event) => void patchSettings({ provider: event.target.value as FxProvider })}
                className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
              >
                {FX_PROVIDERS.map((item) => (
                  <option key={item.id} value={item.id}>
                    {item.label}
                  </option>
                ))}
              </select>
            </div>
          </Setting>

          {loginSession && (
            <div className="mb-2 rounded-md border border-line-soft bg-bg/50 p-2.5 text-xs">
              {loginPrompt ? (
                <div className="space-y-2">
                  <div className="font-medium text-fg">{loginPrompt.title}</div>
                  <div className="space-y-1.5">
                    {loginPrompt.choices.map((choice) => (
                      <div key={choice.value} className="flex items-center justify-between gap-2">
                        <span className="text-fg-2">
                          {choice.label}
                          {choice.isDefault && <span className="ml-1.5 text-[11px] text-fg-3">default</span>}
                        </span>
                        <Button size="sm" onClick={() => void selectChoice(choice)}>
                          Select
                        </Button>
                      </div>
                    ))}
                  </div>
                </div>
              ) : (
                <>
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-fg-2">
                      Waiting for {getFxProviderMeta(loginSession.provider).label} authorization…
                    </span>
                    <a
                      href={loginSession.authorizeUrl}
                      target="_blank"
                      rel="noreferrer"
                      className="text-accent hover:underline"
                    >
                      Open Browser
                    </a>
                  </div>
                  {loginSession.userCode && (
                    <div className="mt-2 flex items-center gap-2">
                      <span className="text-fg-3">Verification code:</span>
                      <code className="rounded bg-bg-2 px-1.5 py-0.5 font-mono font-semibold text-fg">
                        {loginSession.userCode}
                      </code>
                      <Button
                        size="sm"
                        variant="ghost"
                        onClick={() => {
                          void navigator.clipboard?.writeText(loginSession.userCode ?? "");
                          setCopiedCode(true);
                        }}
                      >
                        {copiedCode ? "Copied" : "Copy"}
                      </Button>
                    </div>
                  )}
                  {loginSession.acceptsManualInput && (
                    <div className="mt-2 flex items-center gap-2">
                      <input
                        type="text"
                        aria-label="Callback URL or verification code"
                        placeholder="Paste callback URL or code if browser didn’t return"
                        value={manualInput}
                        onChange={(event) => setManualInput(event.target.value)}
                        onKeyDown={(event) => {
                          if (event.key === "Enter") void submitManual();
                        }}
                        className="selectable h-7 min-w-0 flex-1 rounded-md border border-line bg-bg px-2 font-mono text-[12px] outline-none placeholder:text-fg-3 focus:border-accent"
                      />
                      <Button size="sm" onClick={() => void submitManual()} disabled={!manualInput.trim()}>
                        Submit
                      </Button>
                    </div>
                  )}
                </>
              )}
            </div>
          )}
        </>
      )}

      {effectiveMode === "embedded-api-key" && (
        <>
          <Setting
            label="Token Provider"
            detail="Authenticate embedded fx with an API key stored in an HTTP-only cookie."
          >
            <div className="flex shrink-0 items-center gap-2">
              <Button size="sm" onClick={() => setEditingKey((open) => !open)} disabled={busy}>
                {hasKeyForSelectedProvider ? "Change Key…" : "Set Key…"}
              </Button>
              <select
                aria-label="fx API key provider"
                value={activeApiKeyProvider}
                disabled={busy}
                onChange={(event) => void patchSettings({ provider: event.target.value as FxProvider })}
                className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
              >
                {FX_API_KEY_PROVIDERS.map((item) => (
                  <option key={item.id} value={item.id}>
                    {item.label}
                  </option>
                ))}
              </select>
            </div>
          </Setting>

          {editingKey && (
            <div className="mb-2 rounded-md border border-line-soft bg-bg/50 p-2.5">
              <div className="flex items-center gap-2">
                <input
                  type="password"
                  aria-label={`${apiKeyProviderMeta.label} API key`}
                  placeholder={apiKeyProviderMeta.apiKeyPlaceholder ?? "API key"}
                  value={keyInput}
                  disabled={busy}
                  onChange={(event) => setKeyInput(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === "Enter") void saveApiKey();
                  }}
                  className="selectable h-7 min-w-0 flex-1 rounded-md border border-line bg-bg px-2 font-mono text-[12px] outline-none placeholder:text-fg-3 focus:border-accent"
                />
                <Button size="sm" variant="primary" onClick={() => void saveApiKey()} disabled={busy || !keyInput.trim()}>
                  Save
                </Button>
              </div>
              <div className="mt-2 flex items-center justify-end gap-2">
                {status?.hasSavedApiKey && (
                  <Button size="sm" variant="ghost" onClick={() => void removeApiKey()} disabled={busy}>
                    Remove
                  </Button>
                )}
                <Button
                  size="sm"
                  variant="ghost"
                  onClick={() => {
                    setEditingKey(false);
                    setKeyInput("");
                  }}
                  disabled={busy}
                >
                  Cancel
                </Button>
              </div>
            </div>
          )}
        </>
      )}

      <div className="flex items-center justify-between gap-2 pb-2">
        <p className="text-xs text-fg-3">{statusText}</p>
        {isOAuthAuthenticated && !loginSession && (
          <Button size="sm" variant="ghost" onClick={() => void signOut()} disabled={busy}>
            Sign Out
          </Button>
        )}
      </div>

      {error && (
        <p role="alert" className="pb-2 text-xs text-del">
          {error}
        </p>
      )}
    </section>
  );
}

function TriageSettings() {
  const prefs = usePrefs();
  const lists = prefs.triageLists;
  const [expanded, setExpanded] = useState<ReadonlySet<string>>(() => new Set());
  const [drag, setDrag] = useState<{ id: string; order: string[] } | null>(null);
  const listRef = useRef<HTMLUListElement>(null);

  const byId = new Map(lists.map((item) => [item.id, item]));
  const order = drag?.order ?? lists.map((item) => item.id);

  const toggle = (id: string) =>
    setExpanded((current) => {
      const next = new Set(current);
      if (!next.delete(id)) next.add(id);
      return next;
    });

  const applyOrder = (ids: string[]) => {
    const map = new Map(lists.map((item) => [item.id, item]));
    const ordered = ids.map((id) => map.get(id)).filter((item): item is TriageList => item !== undefined);
    setPrefs({ triageLists: ordered });
  };

  const add = () => {
    const next = createTriageList();
    setPrefs({ triageLists: [...lists, next] });
    setExpanded((current) => new Set([...current, next.id]));
  };

  const update = (next: TriageList) => {
    setPrefs({ triageLists: lists.map((item) => (item.id === next.id ? next : item)) });
  };

  const remove = (id: string) => {
    setExpanded((current) => {
      const next = new Set(current);
      next.delete(id);
      return next;
    });
    setPrefs({ triageLists: lists.filter((item) => item.id !== id) });
  };

  const startDrag = (id: string, event: React.PointerEvent) => {
    if (event.button !== 0) return;
    event.preventDefault();
    const initial = lists.map((item) => item.id);
    let current = initial;
    setDrag({ id, order: current });
    const onMove = (move: PointerEvent) => {
      let index = 0;
      for (const row of listRef.current?.children ?? []) {
        if (!(row instanceof HTMLElement) || row.dataset.triageList === id) continue;
        const rect = row.getBoundingClientRect();
        if (move.clientY > rect.top + rect.height / 2) index++;
      }
      const rest = current.filter((other) => other !== id);
      const next = [...rest.slice(0, index), id, ...rest.slice(index)];
      if (next.join("\n") !== current.join("\n")) {
        current = next;
        setDrag({ id, order: next });
      }
    };
    const onEnd = () => {
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("pointerup", onEnd);
      window.removeEventListener("pointercancel", onEnd);
      setDrag(null);
      if (current.join("\n") !== initial.join("\n")) applyOrder(current);
    };
    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onEnd);
    window.addEventListener("pointercancel", onEnd);
  };

  return (
    <div className="flex flex-col">
      <p className="pt-2 text-xs text-fg-2">
        Triage lists, top to bottom. Drag to reorder them, or click a list to configure its filters.
      </p>
      {order.length > 0 ? (
        <ul
          ref={listRef}
          className={cn("mt-2 flex flex-col rounded-md border border-line-soft", drag && "cursor-grabbing")}
          aria-label="Triage lists"
        >
          {order.map((id, index) => {
            const item = byId.get(id);
            if (!item) return null;
            const open = expanded.has(id);
            const title = triageDisplayName(item);
            const configured = isTriageListConfigured(item);
            return (
              <li
                key={id}
                data-triage-list={id}
                className={cn(
                  "border-line-soft",
                  index > 0 && "border-t",
                  drag?.id === id && "relative z-10 rounded-md bg-raised shadow-popover",
                )}
              >
                <div className="flex h-8 items-center gap-1 pr-1 pl-1">
                  <button
                    type="button"
                    onClick={() => toggle(id)}
                    aria-expanded={open}
                    className="flex h-full min-w-0 flex-1 items-center gap-1 rounded text-left"
                  >
                    {open ? (
                      <ChevronDown size={14} className="w-6 shrink-0 text-fg-3" />
                    ) : (
                      <ChevronRight size={14} className="w-6 shrink-0 text-fg-3" />
                    )}
                    <span className={cn("min-w-0 truncate", open && "font-medium")}>{title}</span>
                    {!configured ? (
                      <span className="ml-1 shrink-0 text-[11px] text-fg-3">No filters yet</span>
                    ) : (
                      item.useRawQuery && <span className="ml-1 shrink-0 text-[11px] text-fg-3">GitHub query</span>
                    )}
                    <span className="flex-1" />
                  </button>
                  <button
                    type="button"
                    aria-label={`Reorder ${title}`}
                    title="Drag to reorder, or use the arrow keys"
                    onPointerDown={(event) => startDrag(id, event)}
                    onKeyDown={(event) => {
                      if (event.key !== "ArrowUp" && event.key !== "ArrowDown") return;
                      event.preventDefault();
                      const moved = moveSection(order, id, event.key === "ArrowUp" ? -1 : 1);
                      if (moved) applyOrder(moved);
                    }}
                    className={cn(
                      "flex size-6 shrink-0 touch-none items-center justify-center rounded text-fg-3 hover:bg-hover hover:text-fg-2",
                      drag ? "cursor-grabbing" : "cursor-grab",
                    )}
                  >
                    <GripVertical size={14} />
                  </button>
                </div>
                {open && (
                  <TriageListEditor
                    list={item}
                    showNameField
                    onChange={update}
                    onDelete={() => remove(id)}
                    onDone={() => toggle(id)}
                    className="border-t border-line-soft"
                  />
                )}
              </li>
            );
          })}
        </ul>
      ) : (
        <p className="mt-2 rounded-md border border-dashed border-line-soft px-3 py-2.5 text-xs text-fg-3">
          No triage lists yet.
        </p>
      )}
      <div>
        <Button size="sm" className="mt-2 mb-3" onClick={add}>
          <Plus size={13} />
          New list
        </Button>
      </div>

      <div className="divide-y divide-line-soft border-t border-line-soft">
        <Setting
          label="Row layout"
          detail="Comfortable shows two-line rows with full metadata and labels. Compact fits more pull requests on screen in a single line."
        >
          <select
            aria-label="Row layout"
            value={prefs.triageRowStyle}
            onChange={(event) => setPrefs({ triageRowStyle: event.target.value as TriageRowStyle })}
            className="h-7 rounded-md border border-line bg-bg px-2 text-[13px]"
          >
            <option value="comfortable">Comfortable (two-line)</option>
            <option value="compact">Compact (single-line)</option>
          </select>
        </Setting>
        <Setting
          label="Hide pinned pull requests"
          detail="Hide pull requests that are already pinned in the sidebar."
        >
          <Toggle
            label="Hide pinned pull requests"
            checked={prefs.triageHidePinned}
            onChange={(triageHidePinned) => setPrefs({ triageHidePinned })}
          />
        </Setting>
      </div>
    </div>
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
function SidebarSettings({ initialSection }: { initialSection?: string }) {
  const prefs = usePrefs();
  const sections = sidebarSections(prefs.customSections, prefs.sectionOrder);
  const [expanded, setExpanded] = useState<ReadonlySet<string>>(() => new Set(initialSection ? [initialSection] : []));
  // While dragging, the order as it would be dropped; saved when the pointer is let go.
  const [drag, setDrag] = useState<{ id: string; order: string[] } | null>(null);
  const list = useRef<HTMLUListElement>(null);

  const byId = new Map(sections.map((section) => [section.id, section]));
  const order = drag?.order ?? sections.map((section) => section.id);

  const toggle = (id: string) =>
    setExpanded((current) => {
      const next = new Set(current);
      if (!next.delete(id)) next.add(id);
      return next;
    });
  const add = () => {
    const section = newSection();
    setPrefs({ customSections: [...prefs.customSections, section] });
    setExpanded((current) => new Set([...current, section.id]));
  };
  const remove = (id: string) => {
    setPrefs({
      customSections: prefs.customSections.filter((section) => section.id !== id),
      sectionOrder: prefs.sectionOrder.filter((other) => other !== id),
      hiddenSections: prefs.hiddenSections.filter((other) => other !== id),
      ...(prefs.sidebarSection === id ? { sidebarSection: null } : {}),
    });
    forgetSection(id);
  };
  const setHidden = (id: string, hidden: boolean) =>
    setPrefs({
      hiddenSections: hidden
        ? [...prefs.hiddenSections, id]
        : prefs.hiddenSections.filter((other) => other !== id),
      ...(hidden && prefs.sidebarSection === id ? { sidebarSection: null } : {}),
    });

  const startDrag = (id: string, event: React.PointerEvent) => {
    if (event.button !== 0) return;
    event.preventDefault();
    const initial = sections.map((section) => section.id);
    let current = initial;
    setDrag({ id, order: current });
    const onMove = (move: PointerEvent) => {
      // Rows other than the dragged one whose middle is above the pointer go before it.
      let index = 0;
      for (const row of list.current?.children ?? []) {
        if (!(row instanceof HTMLElement) || row.dataset.section === id) continue;
        const rect = row.getBoundingClientRect();
        if (move.clientY > rect.top + rect.height / 2) index++;
      }
      const rest = current.filter((other) => other !== id);
      const next = [...rest.slice(0, index), id, ...rest.slice(index)];
      if (next.join("\n") !== current.join("\n")) {
        current = next;
        setDrag({ id, order: next });
      }
    };
    const onEnd = () => {
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("pointerup", onEnd);
      window.removeEventListener("pointercancel", onEnd);
      setDrag(null);
      if (current.join("\n") !== initial.join("\n")) setPrefs({ sectionOrder: current });
    };
    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onEnd);
    window.addEventListener("pointercancel", onEnd);
  };

  return (
    <>
      <p className="pt-2 text-xs text-fg-2">
        The sidebar&apos;s sections, top to bottom. Drag to reorder them. Your own sections list the open pull requests
        matching any of their rules.
      </p>
      <ul
        ref={list}
        className={cn("mt-2 flex flex-col rounded-md border border-line-soft", drag && "cursor-grabbing")}
        aria-label="Sections"
      >
        {order.map((id, index) => {
          const section = byId.get(id)!;
          const custom = prefs.customSections.find((other) => other.id === id);
          const open = custom !== undefined && expanded.has(id);
          const hidden = prefs.hiddenSections.includes(id);
          return (
            <li
              key={id}
              data-section={id}
              className={cn(
                "border-line-soft",
                index > 0 && "border-t",
                drag?.id === id && "relative z-10 rounded-md bg-raised shadow-popover",
              )}
            >
              <div className="flex h-8 items-center gap-1 pr-1 pl-1">
                {custom ? (
                  <button
                    type="button"
                    onClick={() => toggle(id)}
                    aria-expanded={open}
                    className="flex h-full min-w-0 flex-1 items-center gap-1 rounded text-left"
                  >
                    {open ? (
                      <ChevronDown size={14} className="w-6 shrink-0 text-fg-3" />
                    ) : (
                      <ChevronRight size={14} className="w-6 shrink-0 text-fg-3" />
                    )}
                    <span className={cn("min-w-0 truncate", hidden && "opacity-50")}>{section.title}</span>
                    {hidden ? (
                      <span className="ml-1 shrink-0 text-[11px] text-fg-3">Hidden</span>
                    ) : (
                      !hasPriorityRules(custom.rules) && (
                        <span className="ml-1 shrink-0 text-[11px] text-fg-3">No rules yet</span>
                      )
                    )}
                    <span className="flex-1" />
                  </button>
                ) : (
                  <>
                    <span className="w-6 shrink-0" />
                    <span className={cn("min-w-0 truncate text-fg-2", hidden && "opacity-50")}>{section.title}</span>
                    <span className="ml-1 shrink-0 text-[11px] text-fg-3">{hidden ? "Hidden" : "Built in"}</span>
                    <span className="flex-1" />
                  </>
                )}
                <button
                  type="button"
                  aria-label={`${hidden ? "Show" : "Hide"} ${section.title}`}
                  title={hidden ? "Show in the sidebar" : "Hide from the sidebar"}
                  aria-pressed={hidden}
                  onClick={() => setHidden(id, !hidden)}
                  className="flex size-6 shrink-0 items-center justify-center rounded text-fg-3 hover:bg-hover hover:text-fg-2"
                >
                  {hidden ? <EyeOff size={14} /> : <Eye size={14} />}
                </button>
                <button
                  type="button"
                  aria-label={`Reorder ${section.title}`}
                  title="Drag to reorder, or use the arrow keys"
                  onPointerDown={(event) => startDrag(id, event)}
                  onKeyDown={(event) => {
                    if (event.key !== "ArrowUp" && event.key !== "ArrowDown") return;
                    event.preventDefault();
                    const moved = moveSection(order, id, event.key === "ArrowUp" ? -1 : 1);
                    if (moved) setPrefs({ sectionOrder: moved });
                  }}
                  className={cn(
                    "flex size-6 shrink-0 touch-none items-center justify-center rounded text-fg-3 hover:bg-hover hover:text-fg-2",
                    drag ? "cursor-grabbing" : "cursor-grab",
                  )}
                >
                  <GripVertical size={14} />
                </button>
              </div>
              {open && <SectionEditor section={custom} onDelete={() => remove(id)} onDone={() => toggle(id)} />}
            </li>
          );
        })}
      </ul>
      <Button size="sm" className="mt-2 mb-1" onClick={add}>
        <Plus size={13} />
        New section
      </Button>
    </>
  );
}

function SectionEditor({
  section,
  onDelete,
  onDone,
}: {
  section: CustomSection;
  onDelete: () => void;
  onDone: () => void;
}) {
  const { id, rules } = section;
  const [nameDraft, setNameDraft] = useState(section.name);
  const [seenName, setSeenName] = useState(section.name);
  if (section.name !== seenName) {
    setSeenName(section.name);
    setNameDraft(section.name);
  }

  const [queryDraft, setQueryDraft] = useState(rules.query);
  const [seenQuery, setSeenQuery] = useState(rules.query);
  if (rules.query !== seenQuery) {
    setSeenQuery(rules.query);
    setQueryDraft(rules.query);
  }

  const commitName = () => {
    const trimmed = nameDraft.trim();
    if (!trimmed) {
      setNameDraft(section.name);
    } else if (trimmed !== section.name) {
      updateSection(id, (current) => ({ ...current, name: trimmed }));
    }
  };

  const commitQuery = () => {
    const trimmed = queryDraft.trim();
    if (trimmed !== rules.query) {
      setRules(id, { query: trimmed });
    }
  };

  const commitAll = () => {
    commitName();
    commitQuery();
  };

  return (
    <div className="border-t border-line-soft bg-sidebar/30 text-xs">
      <div className="grid grid-cols-1 gap-x-3 gap-y-2.5 px-4 py-3.5 sm:grid-cols-[88px_1fr] sm:items-center">
        <label htmlFor={`section-name-${id}`} className="text-fg-2 sm:text-right" title="The section's title in the sidebar.">
          Name
        </label>
        <input
          id={`section-name-${id}`}
          value={nameDraft}
          placeholder="High Priority"
          spellCheck={false}
          autoComplete="off"
          onChange={(event) => setNameDraft(event.target.value)}
          onBlur={commitName}
          onKeyDown={(event) => {
            if (event.key === "Enter") {
              event.preventDefault();
              commitName();
            }
          }}
          className="selectable h-7 w-full rounded-md border border-line bg-bg px-2 text-xs text-fg outline-none placeholder:text-fg-3 focus:border-accent"
        />

        <span className="hidden sm:block" />
        <span className="text-[11.5px] text-fg-3">Matches open pull requests matching any of these:</span>

        <span
          className="text-fg-2 sm:self-start sm:pt-1 sm:text-right"
          title="Every open pull request in one of them, drafts included."
        >
          Repositories
        </span>
        <TogglePillPicker
          kind="repos"
          placeholder="Filter or type owner/repo…"
          values={rules.repos}
          onChange={(repos) => setRules(id, { repos })}
        />

        <span
          className="text-fg-2 sm:self-start sm:pt-1 sm:text-right"
          title="Every open pull request one of them wrote, drafts included."
        >
          People
        </span>
        <TogglePillPicker
          kind="people"
          placeholder="Filter or type username…"
          values={rules.people}
          listedRepos={rules.repos}
          onChange={(people) => setRules(id, { people })}
        />

        <span
          className="text-fg-2 sm:self-start sm:pt-1 sm:text-right"
          title="Waiting for your review and carrying one of them."
        >
          Labels
        </span>
        <TogglePillPicker
          kind="labels"
          placeholder="Filter or type label…"
          values={rules.labels}
          listedRepos={rules.repos}
          onChange={(labels) => setRules(id, { labels })}
        />

        <span className="text-fg-2 sm:text-right" title="Your review was requested directly, not through a team.">
          Review
        </span>
        <label
          className="flex items-center gap-2 text-fg-2"
          title="Your review was requested directly, not through a team."
        >
          <input
            type="checkbox"
            checked={rules.requestedByName}
            onChange={(event) => setRules(id, { requestedByName: event.target.checked })}
            className="accent-accent"
          />
          Asked for your review by name
        </label>

        <label
          htmlFor={`section-query-${id}`}
          className="text-fg-2 sm:text-right"
          title="Any GitHub search, limited to open pull requests."
        >
          Search
        </label>
        <input
          id={`section-query-${id}`}
          value={queryDraft}
          placeholder="org:acme label:hotfix"
          spellCheck={false}
          autoComplete="off"
          onChange={(event) => setQueryDraft(event.target.value)}
          onBlur={commitQuery}
          onKeyDown={(event) => {
            if (event.key === "Enter") {
              event.preventDefault();
              commitQuery();
            }
          }}
          className="selectable h-7 w-full rounded-md border border-line bg-bg px-2 font-mono text-xs text-fg outline-none placeholder:text-fg-3 focus:border-accent"
        />
      </div>

      <div className="flex items-center justify-between border-t border-line-soft px-4 py-2">
        <button
          type="button"
          onClick={onDelete}
          className="text-xs text-del transition-opacity hover:opacity-80"
        >
          Delete section
        </button>

        <Button
          variant="primary"
          size="sm"
          onClick={() => {
            commitAll();
            onDone();
          }}
          className="px-3"
        >
          Done
        </Button>
      </div>
    </div>
  );
}
