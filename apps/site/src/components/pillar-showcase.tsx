"use client";

import {
  ArrowLeft,
  ArrowRight,
  Beaker,
  Check,
  ChevronDown,
  CircleDot,
  ExternalLink,
  FileCode2,
  FileCog,
  Folder,
  Globe,
  Lock,
  Plus,
  RotateCw,
  ShieldCheck,
} from "lucide-react";
import { useState } from "react";

/* ─────────────────────────────────────────────────────────────────────────────
 * 1. Whole-repo context — ⌘-click Go to Definition + Back/Forward history
 * ──────────────────────────────────────────────────────────────────────────── */

interface DefCandidate {
  id: "queue" | "caller" | "policy";
  kind: "F" | "M" | "T";
  kindClass: string;
  symbol: string;
  dir: string;
  file: string;
  line: number;
  snippet: { no: number; code: string; highlight?: boolean }[];
}

const DEF_CANDIDATES: DefCandidate[] = [
  {
    id: "queue",
    kind: "F",
    kindClass: "bg-[#4c9aff]/16 text-[#6aa6ff]",
    symbol: "withTaskCancellationHandler",
    dir: "Sources/Cache",
    file: "TaskGuard.swift",
    line: 24,
    snippet: [
      { no: 22, code: "/// Joins a shared task without cancelling peers on waiter exit." },
      { no: 23, code: "func withTaskCancellationHandler<T>(" },
      { no: 24, code: "    _ task: Task<T, Error>", highlight: true },
      { no: 25, code: ") async throws -> T {" },
      { no: 26, code: "    try await withCheckedThrowingContinuation { cont in" },
      { no: 27, code: "        let id = task.observe(cont.resume(with:))" },
      { no: 28, code: "        cont.onTermination = { _ in task.cancelObserver(id) }" },
      { no: 29, code: "    }" },
    ],
  },
  {
    id: "caller",
    kind: "M",
    kindClass: "bg-[#a371f7]/16 text-[#c297ff]",
    symbol: "RefreshQueue.fetch",
    dir: "Sources/Search",
    file: "SearchService.swift",
    line: 84,
    snippet: [
      { no: 81, code: "func search(_ term: String, in id: WorkspaceID) async throws -> [Hit] {" },
      { no: 82, code: "    guard !term.isEmpty else { return [] }" },
      { no: 83, code: "    let key = Scope.workspace(id)" },
      { no: 84, code: "    let index = try await queue.fetch(key) { try await build(id) }", highlight: true },
      { no: 85, code: "    return index.query(term, limit: 50)" },
      { no: 86, code: "}" },
    ],
  },
  {
    id: "policy",
    kind: "T",
    kindClass: "bg-[#f0883e]/16 text-[#f0883e]",
    symbol: "CoalescePolicy",
    dir: "Sources/Cache",
    file: "Policy.swift",
    line: 12,
    snippet: [
      { no: 11, code: "public struct CoalescePolicy: Sendable, Hashable {" },
      { no: 12, code: "    public var maxWaiters: Int = 64", highlight: true },
      { no: 13, code: "    public var cancelWhenEmpty: Bool = false" },
      { no: 14, code: "    public var ttl: Duration = .seconds(30)" },
      { no: 15, code: "}" },
    ],
  },
];

function WholeRepoVisual() {
  const [view, setView] = useState<"diff" | DefCandidate["id"]>("diff");
  const [pickerOpen, setPickerOpen] = useState(true);
  const [selectedIdx, setSelectedIdx] = useState(0);
  const [forwardId, setForwardId] = useState<DefCandidate["id"] | null>(null);

  const activeDef = DEF_CANDIDATES.find((c) => c.id === view) ?? null;

  const jumpTo = (id: DefCandidate["id"]) => {
    setView(id);
    setPickerOpen(false);
    setForwardId(null);
  };

  const goBack = () => {
    if (view === "diff") return;
    setForwardId(view);
    setView("diff");
  };

  const goForward = () => {
    if (!forwardId) return;
    setView(forwardId);
    setForwardId(null);
  };

  return (
    <div className="flex h-[256px] flex-col overflow-hidden rounded-xl border border-rule bg-surface shadow-[0_12px_32px_rgb(0_0_0/0.35)]">
      {/* File header bar with real Back / Forward arrows */}
      <div className="flex h-9 shrink-0 items-center justify-between gap-2 border-b border-rule bg-panel px-3">
        <div className="flex min-w-0 items-center gap-2">
          <div className="inline-flex shrink-0 items-center overflow-hidden rounded-md border border-rule bg-raised/70">
            <button
              type="button"
              onClick={goBack}
              disabled={view === "diff"}
              aria-label="Back"
              className="flex h-5 w-6 items-center justify-center text-fg-2 transition-colors enabled:hover:bg-hover enabled:hover:text-fg disabled:opacity-30"
            >
              <ArrowLeft className="h-3 w-3" />
            </button>
            <span className="h-3 w-px bg-rule" />
            <button
              type="button"
              onClick={goForward}
              disabled={!forwardId}
              aria-label="Forward"
              className="flex h-5 w-6 items-center justify-center text-fg-2 transition-colors enabled:hover:bg-hover enabled:hover:text-fg disabled:opacity-30"
            >
              <ArrowRight className="h-3 w-3" />
            </button>
          </div>
          <span
            className={`w-3 shrink-0 text-center font-mono text-[11px] font-semibold ${
              activeDef ? "text-fg-3" : "text-warn"
            }`}
          >
            {activeDef ? "·" : "M"}
          </span>
          <span className="truncate font-mono text-[11px] text-fg-2">
            {activeDef ? `${activeDef.dir}/${activeDef.file}` : "Sources/Cache/RefreshQueue.swift"}
          </span>
        </div>
        <span className="shrink-0 font-mono text-[10px] text-fg-3">
          {activeDef ? `:${activeDef.line}` : "+18 -4"}
        </span>
      </div>

      {/* Diff or jumped unchanged file */}
      <div className="relative flex-1 overflow-hidden font-mono text-[11px] leading-[20px]">
        {activeDef ? (
          <div className="py-2">
            {activeDef.snippet.map((line) => (
              <div
                key={line.no}
                className={`flex items-baseline gap-3 px-3 ${
                  line.highlight ? "bg-signal/14" : ""
                }`}
              >
                <span className="w-6 shrink-0 text-right text-[10px] text-fg-3 select-none">
                  {line.no}
                </span>
                <span className={`truncate ${line.highlight ? "text-fg" : "text-fg-2"}`}>
                  {line.code}
                </span>
              </div>
            ))}
          </div>
        ) : (
          <div className="py-1.5">
            <div className="flex gap-3 px-3 text-fg-3">
              <span className="w-5 shrink-0 text-right text-[10px]">42</span>
              <span className="truncate">
                <span className="text-[#ff7b72]">if let</span> existing = inFlight[key] &#123;
              </span>
            </div>
            <div className="flex gap-3 bg-del-bg px-3 text-fg-2">
              <span className="w-5 shrink-0 text-right text-[10px] text-del/80">43</span>
              <span className="truncate">
                <span className="mr-1.5 text-del">-</span>return try await existing.value
              </span>
            </div>
            <div className="flex gap-3 bg-add-bg px-3 text-fg">
              <span className="w-5 shrink-0 text-right text-[10px] text-add/80">43</span>
              <span className="truncate">
                <span className="mr-1.5 text-add">+</span>
                <span className="text-[#ff7b72]">return try await</span>{" "}
                <button
                  type="button"
                  onClick={() => setPickerOpen((open) => !open)}
                  className="cursor-pointer text-signal underline decoration-signal underline-offset-2"
                >
                  withTaskCancellationHandler
                </button>
                (existing)
              </span>
            </div>
            <div className="flex gap-3 px-3 text-fg-3">
              <span className="w-5 shrink-0 text-right text-[10px]">44</span>
              <span className="truncate">&#125;</span>
            </div>

            {/* Faithful DefinitionPopover */}
            {pickerOpen && (
              <div className="absolute inset-x-3 top-[66px] overflow-hidden rounded-lg border border-rule-strong bg-panel/95 shadow-[0_14px_34px_rgb(0_0_0/0.6)] backdrop-blur-md">
                <div className="flex items-center justify-between border-b border-rule px-2.5 py-1.5 text-[10.5px]">
                  <span className="font-mono font-medium text-fg">withTaskCancellationHandler</span>
                  <span className="font-sans text-fg-3">3 definitions</span>
                </div>
                <div className="p-1">
                  {DEF_CANDIDATES.map((cand, idx) => (
                    <button
                      key={cand.id}
                      type="button"
                      onMouseEnter={() => setSelectedIdx(idx)}
                      onClick={() => jumpTo(cand.id)}
                      className={`flex w-full items-center gap-2 rounded-md px-2 py-1 text-left transition-colors ${
                        selectedIdx === idx ? "bg-signal/16" : "hover:bg-hover"
                      }`}
                    >
                      <span
                        className={`flex h-4 w-4 shrink-0 items-center justify-center rounded font-mono text-[9.5px] font-bold ${cand.kindClass}`}
                      >
                        {cand.kind}
                      </span>
                      <span className="truncate font-mono text-[11px] font-medium text-fg">
                        {cand.symbol}
                      </span>
                      <span className="ml-auto shrink-0 font-mono text-[10px] text-fg-3">
                        {cand.file}:{cand.line}
                      </span>
                    </button>
                  ))}
                </div>
              </div>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

/* ─────────────────────────────────────────────────────────────────────────────
 * 2. Before the pull request — Faithful CommitPicker + FileTreeView
 * ──────────────────────────────────────────────────────────────────────────── */

type TreePreset = "all" | "pushed" | "uncommitted";

interface TreeItem {
  path: string;
  dir: string;
  name: string;
  kind: "source" | "test" | "config";
  status: "M" | "A";
  local?: "uncommitted" | "unpushed";
  defaultDone: boolean;
}

const LOCAL_TREE_FILES: TreeItem[] = [
  {
    path: "Sources/Cache/RefreshQueue.swift",
    dir: "Sources/Cache",
    name: "RefreshQueue.swift",
    kind: "source",
    status: "M",
    defaultDone: true,
  },
  {
    path: "Sources/Cache/InFlightMap.swift",
    dir: "Sources/Cache",
    name: "InFlightMap.swift",
    kind: "source",
    status: "A",
    local: "unpushed",
    defaultDone: true,
  },
  {
    path: "Tests/CacheTests/RefreshQueueTests.swift",
    dir: "Tests/CacheTests",
    name: "RefreshQueueTests.swift",
    kind: "test",
    status: "M",
    local: "unpushed",
    defaultDone: false,
  },
  {
    path: "apps/site/package.json",
    dir: "apps/site",
    name: "package.json",
    kind: "config",
    status: "M",
    local: "uncommitted",
    defaultDone: false,
  },
];

const PRESET_LABEL: Record<TreePreset, string> = {
  all: "All Changes",
  pushed: "Pushed Commits",
  uncommitted: "Uncommitted",
};

function LocalTreeVisual() {
  const [preset, setPreset] = useState<TreePreset>("all");
  const [done, setDone] = useState<Record<string, boolean>>(() =>
    Object.fromEntries(LOCAL_TREE_FILES.map((f) => [f.path, f.defaultDone])),
  );

  const visible = LOCAL_TREE_FILES.filter((file) => {
    if (preset === "pushed") return !file.local;
    if (preset === "uncommitted") return file.local === "uncommitted";
    return true;
  });

  const doneCount = visible.filter((f) => done[f.path]).length;
  const groups = Array.from(new Set(visible.map((f) => f.dir)));

  const toggleDone = (path: string) => {
    setDone((prev) => ({ ...prev, [path]: !prev[path] }));
  };

  return (
    <div className="flex h-[256px] flex-col overflow-hidden rounded-xl border border-rule bg-surface shadow-[0_12px_32px_rgb(0_0_0/0.35)]">
      {/* CommitPicker bar + progress bar matching FileTreeView */}
      <div className="shrink-0 space-y-2 border-b border-rule bg-panel p-2.5">
        <div className="flex items-center justify-between gap-2">
          <div className="inline-flex items-center gap-1 rounded-md bg-bg/70 p-0.5 ring-1 ring-rule">
            {(["all", "pushed", "uncommitted"] as const).map((id) => (
              <button
                key={id}
                type="button"
                onClick={() => setPreset(id)}
                className={`inline-flex items-center gap-1 rounded px-2 py-0.5 text-[11px] font-medium transition-colors ${
                  preset === id
                    ? "bg-signal/16 text-fg"
                    : "text-fg-3 hover:text-fg-2"
                }`}
              >
                {preset === id && <CircleDot className="h-2.5 w-2.5 text-signal" />}
                {PRESET_LABEL[id]}
              </button>
            ))}
          </div>
          <span className="font-mono text-[10.5px] text-fg-3 tabular-nums">
            {doneCount}/{visible.length} {preset === "uncommitted" ? "staged" : "viewed"}
          </span>
        </div>

        <div className="h-1 w-full overflow-hidden rounded-full bg-raised">
          <div
            className="h-full rounded-full bg-signal transition-[width]"
            style={{ width: visible.length ? `${(doneCount / visible.length) * 100}%` : "0%" }}
          />
        </div>
      </div>

      {/* Collapsed-chain directory tree */}
      <div className="flex-1 overflow-hidden p-2">
        {groups.map((dir) => {
          const items = visible.filter((f) => f.dir === dir);
          return (
            <div key={dir} className="mb-1 last:mb-0">
              <div className="flex items-center gap-1.5 px-1.5 py-0.5 text-[11px] text-fg-3">
                <ChevronDown className="h-3 w-3 shrink-0" />
                <Folder className="h-3 w-3 shrink-0" />
                <span className="truncate font-mono">{dir}</span>
              </div>
              {items.map((file) => {
                const isDone = done[file.path];
                const Icon =
                  file.kind === "test"
                    ? Beaker
                    : file.kind === "config"
                      ? FileCog
                      : FileCode2;
                const iconTone =
                  file.kind === "test"
                    ? "text-[#f0883e]"
                    : file.kind === "config"
                      ? "text-fg-2"
                      : "text-[#6aa6ff]";

                return (
                  <button
                    key={file.path}
                    type="button"
                    onClick={() => toggleDone(file.path)}
                    className="flex w-full items-center gap-2 rounded-md py-1 pr-1.5 pl-6 text-left transition-colors hover:bg-hover"
                  >
                    <Icon className={`h-3.5 w-3.5 shrink-0 ${iconTone}`} />
                    <span
                      className={`truncate font-mono text-[11.5px] ${
                        isDone ? "text-fg-3" : "text-fg"
                      }`}
                    >
                      {file.name}
                    </span>

                    <span className="ml-auto flex shrink-0 items-center gap-1.5">
                      {preset === "all" && file.local === "uncommitted" && (
                        <span className="rounded bg-warn/16 px-1.5 py-px text-[10px] leading-[14px] font-medium text-warn">
                          Local
                        </span>
                      )}
                      {preset === "all" && file.local === "unpushed" && (
                        <span className="rounded bg-signal/16 px-1.5 py-px text-[10px] leading-[14px] font-medium text-signal">
                          Unpushed
                        </span>
                      )}
                      <span className="flex w-3.5 items-center justify-center">
                        {isDone && <Check className="h-3 w-3 stroke-[2.5] text-fg-3" />}
                      </span>
                      <span
                        className={`w-3 text-center font-mono text-[11px] font-semibold ${
                          file.status === "A" ? "text-add" : "text-warn"
                        }`}
                      >
                        {file.status}
                      </span>
                    </span>
                  </button>
                );
              })}
            </div>
          );
        })}
      </div>
    </div>
  );
}

/* ─────────────────────────────────────────────────────────────────────────────
 * 3. Previews beside the diff — Diff paired directly with the rendered UI
 * ──────────────────────────────────────────────────────────────────────────── */

type PreviewTabId = "pricing" | "settings";

function PreviewsVisual() {
  const [tab, setTab] = useState<PreviewTabId>("pricing");

  return (
    <div className="flex h-[256px] flex-col overflow-hidden rounded-xl border border-rule bg-surface shadow-[0_12px_32px_rgb(0_0_0/0.35)]">
      <div className="grid min-h-0 flex-1 grid-cols-12 divide-x divide-rule">
        {/* Left: diff that directly corresponds to the preview */}
        <div className="col-span-5 flex flex-col bg-bg/40">
          <div className="flex h-8 shrink-0 items-center gap-1.5 border-b border-rule bg-panel px-2.5 font-mono text-[10.5px]">
            <span className="font-semibold text-warn">M</span>
            <span className="truncate text-fg-2">
              {tab === "pricing" ? "DeployNotice.tsx" : "RetentionForm.tsx"}
            </span>
          </div>
          <div className="flex-1 overflow-hidden py-2 font-mono text-[10px] leading-[18px]">
            {tab === "pricing" ? (
              <>
                <div className="px-2.5 text-fg-3">&lt;Notice&gt;</div>
                <div className="bg-del-bg px-2.5 text-fg-3">
                  <span className="mr-1 text-del">-</span>label=&quot;Syncing&quot;
                </div>
                <div className="bg-add-bg px-2.5 text-fg">
                  <span className="mr-1 text-add">+</span>label=&quot;Ready&quot;
                </div>
                <div className="bg-add-bg px-2.5 text-fg">
                  <span className="mr-1 text-add">+</span>region=&quot;iad1&quot;
                </div>
                <div className="px-2.5 text-fg-3">  commit=&#123;sha&#125;</div>
                <div className="px-2.5 text-fg-3">/&gt;</div>
              </>
            ) : (
              <>
                <div className="px-2.5 text-fg-3">&lt;Select</div>
                <div className="px-2.5 text-fg-3">  label=&quot;Log TTL&quot;</div>
                <div className="bg-del-bg px-2.5 text-fg-3">
                  <span className="mr-1 text-del">-</span>defaultValue=&quot;7d&quot;
                </div>
                <div className="bg-add-bg px-2.5 text-fg">
                  <span className="mr-1 text-add">+</span>defaultValue=&quot;30d&quot;
                </div>
                <div className="bg-add-bg px-2.5 text-fg">
                  <span className="mr-1 text-add">+</span>auditLog=&#123;true&#125;
                </div>
                <div className="px-2.5 text-fg-3">/&gt;</div>
              </>
            )}
          </div>
        </div>

        {/* Right: faithful PreviewView tab bar + address bar + live page */}
        <div className="col-span-7 flex flex-col">
          {/* Tab strip */}
          <div className="flex h-8 shrink-0 items-center gap-1 border-b border-rule bg-panel px-1.5">
            {(
              [
                { id: "pricing", label: "pr-412.vercel.app" },
                { id: "settings", label: "/settings/logs" },
              ] as const
            ).map((t) => (
              <button
                key={t.id}
                type="button"
                onClick={() => setTab(t.id)}
                className={`flex max-w-[116px] items-center gap-1 rounded px-2 py-0.5 text-[10px] font-medium transition-colors ${
                  tab === t.id
                    ? "bg-raised text-fg ring-1 ring-rule"
                    : "text-fg-3 hover:text-fg-2"
                }`}
              >
                <Globe className="h-2.5 w-2.5 shrink-0 text-fg-3" />
                <span className="truncate">{t.label}</span>
              </button>
            ))}
            <span className="ml-auto flex h-5 w-5 items-center justify-center rounded text-fg-3">
              <Plus className="h-3 w-3" />
            </span>
          </div>

          {/* URL bar */}
          <div className="flex h-7 shrink-0 items-center gap-1.5 border-b border-rule/80 bg-bg/50 px-2 font-mono text-[10px] text-fg-3">
            <RotateCw className="h-2.5 w-2.5 shrink-0" />
            <div className="flex min-w-0 flex-1 items-center gap-1 rounded bg-panel px-1.5 py-0.5">
              <Lock className="h-2.5 w-2.5 shrink-0 text-add" />
              <span className="truncate text-fg-2">
                {tab === "pricing" ? "pr-412.vercel.app/" : "pr-412.vercel.app/settings/logs"}
              </span>
            </div>
            <ExternalLink className="h-2.5 w-2.5 shrink-0" />
          </div>

          {/* Rendered page reflecting the diff on the left */}
          <div className="flex flex-1 flex-col justify-center gap-2.5 bg-bg/85 p-3.5">
            {tab === "pricing" ? (
              <>
                <div className="flex items-center justify-between">
                  <span className="text-[11.5px] font-semibold text-fg">Production preview</span>
                  <span className="inline-flex items-center gap-1 rounded bg-add-bg px-1.5 py-0.5 font-mono text-[9.5px] font-medium text-add">
                    <span className="h-1.5 w-1.5 rounded-full bg-add" />
                    Ready
                  </span>
                </div>
                <div className="rounded-lg border border-rule bg-panel/80 p-2.5">
                  <div className="flex items-center justify-between text-[10.5px]">
                    <span className="text-fg-2">Region</span>
                    <span className="font-mono text-fg">iad1</span>
                  </div>
                  <div className="mt-1.5 flex items-center justify-between border-t border-rule pt-1.5 text-[10.5px]">
                    <span className="text-fg-2">Commit</span>
                    <span className="font-mono text-fg-3">c659f28</span>
                  </div>
                </div>
              </>
            ) : (
              <>
                <div className="flex items-center justify-between">
                  <span className="text-[11.5px] font-semibold text-fg">Audit retention</span>
                  <ShieldCheck className="h-3.5 w-3.5 text-fg-3" />
                </div>
                <div className="rounded-lg border border-rule bg-panel/80 p-2.5">
                  <div className="flex items-center justify-between text-[10.5px]">
                    <span className="text-fg-2">Log TTL</span>
                    <span className="rounded bg-raised px-1.5 py-0.5 font-mono text-[10px] text-fg">
                      30d
                    </span>
                  </div>
                  <div className="mt-1.5 flex items-center justify-between border-t border-rule pt-1.5 text-[10.5px]">
                    <span className="text-fg-2">Audit log</span>
                    <span className="font-mono text-[10px] text-add">Enabled</span>
                  </div>
                </div>
              </>
            )}
          </div>
        </div>
      </div>
    </div>
  );
}

/* ─────────────────────────────────────────────────────────────────────────────
 * 4. Macintosh native — Liquid Glass toolbar + real syntax theme switching
 * ──────────────────────────────────────────────────────────────────────────── */

interface ThemePreset {
  id: string;
  name: string;
  swatch: string;
  kw: string;
  fn: string;
  type: string;
  str: string;
  comment: string;
}

const SYNTAX_PRESETS: ThemePreset[] = [
  {
    id: "xcode",
    name: "Xcode Dark",
    swatch: "#fc5fa3",
    kw: "#fc5fa3",
    fn: "#67b7a4",
    type: "#5dd8ff",
    str: "#fc6a5d",
    comment: "#6c7986",
  },
  {
    id: "tokyo",
    name: "Tokyo Night",
    swatch: "#bb9af7",
    kw: "#bb9af7",
    fn: "#7aa2f7",
    type: "#2ac3de",
    str: "#9ece6a",
    comment: "#565f89",
  },
  {
    id: "github",
    name: "GitHub Dark",
    swatch: "#ff7b72",
    kw: "#ff7b72",
    fn: "#d2a8ff",
    type: "#79c0ff",
    str: "#a5d6ff",
    comment: "#8b949e",
  },
];

function MacNativeVisual() {
  const [presetId, setPresetId] = useState(SYNTAX_PRESETS[0].id);
  const [activeSegment, setActiveSegment] = useState<"Overview" | "Changes" | "Preview">("Changes");
  const theme = SYNTAX_PRESETS.find((t) => t.id === presetId) ?? SYNTAX_PRESETS[0];

  return (
    <div className="flex h-[256px] flex-col overflow-hidden rounded-xl border border-rule bg-surface shadow-[0_12px_32px_rgb(0_0_0/0.35)]">
      {/* Liquid Glass-inspired macOS titlebar matching RootView */}
      <div className="flex h-11 shrink-0 items-center justify-between gap-2 border-b border-rule bg-gradient-to-b from-raised/90 to-panel/90 px-3 backdrop-blur-xl">
        <div className="flex items-center gap-1.5">
          <span className="h-2.5 w-2.5 rounded-full bg-[#ff5f57]/85" />
          <span className="h-2.5 w-2.5 rounded-full bg-[#febc2e]/85" />
          <span className="h-2.5 w-2.5 rounded-full bg-[#28c840]/85" />
        </div>

        {/* Floating glass tab capsule */}
        <div className="inline-flex items-center gap-0.5 rounded-full border border-white/12 bg-white/[0.06] p-0.5 shadow-[inset_0_1px_0_rgb(255_255_255/0.14)] backdrop-blur-md">
          {(["Overview", "Changes", "Preview"] as const).map((seg) => (
            <button
              key={seg}
              type="button"
              onClick={() => setActiveSegment(seg)}
              className={`rounded-full px-2.5 py-0.5 text-[10.5px] font-medium transition-all ${
                activeSegment === seg
                  ? "bg-white/14 text-fg shadow-[inset_0_1px_0_rgb(255_255_255/0.18)]"
                  : "text-fg-3 hover:text-fg-2"
              }`}
            >
              {seg}
            </button>
          ))}
        </div>

        {/* Right toolbar cluster: checks + merge */}
        <div className="hidden items-center gap-1.5 sm:flex">
          <span className="inline-flex items-center gap-1 rounded-full border border-white/10 bg-white/[0.05] px-2 py-0.5 font-mono text-[10px] text-add">
            <Check className="h-2.5 w-2.5 stroke-[3]" />
            14
          </span>
          <span className="rounded-full bg-[#26a746] px-2.5 py-0.5 text-[10px] font-medium text-white shadow-[inset_0_1px_0_rgb(255_255_255/0.22)]">
            Merge
          </span>
        </div>
      </div>

      {/* Real diff rows with gutter + live syntax theme */}
      <div className="flex flex-1 flex-col justify-between overflow-hidden">
        <div className="py-2 font-mono text-[11px] leading-[20px]">
          <div className="flex gap-3 px-3">
            <span className="w-5 shrink-0 text-right text-[10px] text-fg-3">18</span>
            <span className="truncate" style={{ color: theme.comment }}>
              {"/// Evicts expired keys before coalescing new requests."}
            </span>
          </div>
          <div className="flex gap-3 px-3">
            <span className="w-5 shrink-0 text-right text-[10px] text-fg-3">19</span>
            <span className="truncate">
              <span style={{ color: theme.kw }}>func </span>
              <span style={{ color: theme.fn }}>prune</span>
              <span className="text-fg-2">(before cutoff: </span>
              <span style={{ color: theme.type }}>Date</span>
              <span className="text-fg-2">) &#123;</span>
            </span>
          </div>
          <div className="flex gap-3 bg-del-bg px-3">
            <span className="w-5 shrink-0 text-right text-[10px] text-del/80">20</span>
            <span className="truncate">
              <span className="mr-1.5 text-del">-</span>
              <span className="text-fg-2">entries.</span>
              <span style={{ color: theme.fn }}>removeAll</span>
              <span className="text-fg-2">()</span>
            </span>
          </div>
          <div className="flex gap-3 bg-add-bg px-3">
            <span className="w-5 shrink-0 text-right text-[10px] text-add/80">20</span>
            <span className="truncate">
              <span className="mr-1.5 text-add">+</span>
              <span className="text-fg-2">entries = entries.</span>
              <span style={{ color: theme.fn }}>filter</span>
              <span className="text-fg-2"> &#123; $0.value.expiresAt &gt; cutoff &#125;</span>
            </span>
          </div>
          <div className="flex gap-3 bg-add-bg px-3">
            <span className="w-5 shrink-0 text-right text-[10px] text-add/80">21</span>
            <span className="truncate">
              <span className="mr-1.5 text-add">+</span>
              <span style={{ color: theme.fn }}>log</span>
              <span className="text-fg-2">(</span>
              <span style={{ color: theme.str }}>&quot;pruned cache&quot;</span>
              <span className="text-fg-2">)</span>
            </span>
          </div>
          <div className="flex gap-3 px-3">
            <span className="w-5 shrink-0 text-right text-[10px] text-fg-3">22</span>
            <span className="text-fg-2">&#125;</span>
          </div>
        </div>

        {/* Clean native syntax theme bar */}
        <div className="flex h-9 shrink-0 items-center justify-between gap-2 border-t border-rule bg-panel/80 px-3">
          <span className="font-mono text-[10.5px] text-fg-3">Syntax</span>
          <div className="flex items-center gap-1">
            {SYNTAX_PRESETS.map((preset) => (
              <button
                key={preset.id}
                type="button"
                onClick={() => setPresetId(preset.id)}
                className={`inline-flex items-center gap-1.5 rounded-md border px-2 py-0.5 text-[10.5px] font-medium transition-colors ${
                  presetId === preset.id
                    ? "border-rule-strong bg-raised text-fg"
                    : "border-transparent text-fg-3 hover:bg-hover hover:text-fg-2"
                }`}
              >
                <span
                  className="h-2 w-2 rounded-full"
                  style={{ backgroundColor: preset.swatch }}
                />
                {preset.name}
              </button>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}

/* ─────────────────────────────────────────────────────────────────────────────
 * Exported 2×2 Pillar Showcase
 * ──────────────────────────────────────────────────────────────────────────── */

const PILLARS = [
  {
    title: "Whole-repo context",
    body: "Read full files, ⌘-click to jump to definitions, open unchanged callers with ⌘K, and search every file on the branch with ⌘⇧F.",
    visual: WholeRepoVisual,
  },
  {
    title: "Before the pull request",
    body: "Review uncommitted and unpushed hunks from local Cursor sessions, spot local-only edits at a glance, and stage as you verify.",
    visual: LocalTreeVisual,
  },
  {
    title: "Previews beside the diff",
    body: "Open Vercel deployments and deep links from the PR description in remembered ⌘T tabs with persistent sign-in.",
    visual: PreviewsVisual,
  },
  {
    title: "Macintosh native",
    body: "Crafted in SwiftUI and AppKit with a Liquid Glass-inspired design, fluid diff scrolling, and custom syntax themes.",
    visual: MacNativeVisual,
  },
] as const;

export function PillarShowcase() {
  return (
    <section className="border-b border-rule">
      <div className="mx-auto grid max-w-[1160px] grid-cols-1 divide-y divide-rule px-6 sm:px-10 md:grid-cols-2 md:divide-y-0">
        {PILLARS.map((pillar, idx) => {
          const Visual = pillar.visual;
          return (
            <div
              key={pillar.title}
              className={`flex flex-col justify-between gap-7 py-12 md:py-14 ${
                idx % 2 === 0 ? "md:border-r md:border-rule md:pr-10" : "md:pl-10"
              } ${idx >= 2 ? "md:border-t md:border-rule" : ""}`}
            >
              <div>
                <h2 className="text-[20px] font-semibold tracking-[-0.025em] text-fg">
                  {pillar.title}
                </h2>
                <p className="mt-2.5 max-w-[46ch] text-[14.5px] leading-relaxed text-fg-2">
                  {pillar.body}
                </p>
              </div>
              <Visual />
            </div>
          );
        })}
      </div>
    </section>
  );
}
