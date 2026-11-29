"use client";

import {
  ArrowLeft,
  ArrowRight,
  Beaker,
  Check,
  ChevronDown,
  Columns2,
  ExternalLink,
  FileCode2,
  FoldVertical,
  GitPullRequest,
  Globe,
  MessageSquare,
  Monitor,
  Plus,
  RotateCw,
  Rows2,
  Search,
  Send,
  X,
} from "lucide-react";
import { useEffect, useMemo, useState } from "react";

import { NinjaMark } from "@/components/ninja-mark";

export type WorkbenchMode = "repo" | "local" | "preview";
type RepoFileId = "queue" | "inflight" | "tests" | "caller";
type DiffLayout = "unified" | "split";
type LocalFilter = "all" | "unstaged" | "staged";

interface DiffLine {
  oldNo?: number;
  newNo?: number;
  kind: "ctx" | "add" | "del";
  code: string;
  hunk?: 0 | 1;
}

interface RepoFileEntry {
  id: RepoFileId;
  dir: string;
  name: string;
  status: "M" | "A" | "·";
  kind: "source" | "test";
  added?: number;
  deleted?: number;
  defaultViewed?: boolean;
  unchanged?: boolean;
}

const REPO_FILES: RepoFileEntry[] = [
  {
    id: "queue",
    dir: "Sources/Cache",
    name: "RefreshQueue.swift",
    status: "M",
    kind: "source",
    added: 18,
    deleted: 4,
    defaultViewed: false,
  },
  {
    id: "inflight",
    dir: "Sources/Cache",
    name: "InFlightMap.swift",
    status: "A",
    kind: "source",
    added: 42,
    deleted: 0,
    defaultViewed: true,
  },
  {
    id: "tests",
    dir: "Tests/CacheTests",
    name: "RefreshQueueTests.swift",
    status: "M",
    kind: "test",
    added: 31,
    deleted: 5,
    defaultViewed: true,
  },
  {
    id: "caller",
    dir: "Sources/Search",
    name: "SearchService.swift",
    status: "·",
    kind: "source",
    unchanged: true,
  },
];

const QUEUE_DIFF: DiffLine[] = [
  { oldNo: 40, newNo: 40, kind: "ctx", code: "    private var inFlight: [Key: Task<Value, Error>] = [:]" },
  { oldNo: 41, newNo: 41, kind: "ctx", code: "    public func fetch(_ key: Key, load: @escaping () async throws -> Value) async throws {" },
  { oldNo: 42, newNo: 42, kind: "ctx", code: "        if let existing = inFlight[key] {" },
  { oldNo: 43, kind: "del", code: "            return try await existing.value", hunk: 0 },
  { newNo: 43, kind: "add", code: "            return try await withTaskCancellationHandler(existing)", hunk: 0 },
  { oldNo: 44, newNo: 44, kind: "ctx", code: "        }" },
  { oldNo: 45, kind: "del", code: "        let task = Task { try await load() }", hunk: 1 },
  { newNo: 45, kind: "add", code: "        let task = Task {", hunk: 1 },
  { newNo: 46, kind: "add", code: "            defer { clear(key) }", hunk: 1 },
  { newNo: 47, kind: "add", code: "            return try await load()", hunk: 1 },
  { newNo: 48, kind: "add", code: "        }", hunk: 1 },
  { newNo: 49, kind: "add", code: "        inFlight[key] = task", hunk: 1 },
  { oldNo: 46, newNo: 50, kind: "ctx", code: "        return try await task.value" },
  { oldNo: 47, newNo: 51, kind: "ctx", code: "    }" },
];

const INFLIGHT_DIFF: DiffLine[] = [
  { newNo: 1, kind: "add", code: "import Foundation" },
  { newNo: 2, kind: "add", code: "" },
  { newNo: 3, kind: "add", code: "/// Tracks shared refresh tasks keyed by cache scope." },
  { newNo: 4, kind: "add", code: "struct InFlightMap<Key: Hashable, Value: Sendable> {" },
  { newNo: 5, kind: "add", code: "    private var tasks: [Key: Task<Value, Error>] = [:]" },
  { newNo: 6, kind: "add", code: "" },
  { newNo: 7, kind: "add", code: "    mutating func task(for key: Key, create: () -> Task<Value, Error>) -> Task<Value, Error> {" },
  { newNo: 8, kind: "add", code: "        if let current = tasks[key] { return current }" },
  { newNo: 9, kind: "add", code: "        let created = create()" },
  { newNo: 10, kind: "add", code: "        tasks[key] = created" },
  { newNo: 11, kind: "add", code: "        return created" },
  { newNo: 12, kind: "add", code: "    }" },
  { newNo: 13, kind: "add", code: "}" },
];

const TESTS_DIFF: DiffLine[] = [
  { oldNo: 18, newNo: 18, kind: "ctx", code: "@Test func coalescesConcurrentMisses() async throws {" },
  { oldNo: 19, newNo: 19, kind: "ctx", code: "    let queue = RefreshQueue<String, Int>()" },
  { oldNo: 20, newNo: 20, kind: "ctx", code: "    let counter = LoadCounter()" },
  { oldNo: 21, kind: "del", code: "    let a = try await queue.fetch(\"index\") { await counter.next() }" },
  { oldNo: 22, kind: "del", code: "    let b = try await queue.fetch(\"index\") { await counter.next() }" },
  { newNo: 21, kind: "add", code: "    async let a = queue.fetch(\"index\") { await counter.next() }" },
  { newNo: 22, kind: "add", code: "    async let b = queue.fetch(\"index\") { await counter.next() }" },
  { newNo: 23, kind: "add", code: "    #expect(try await (a, b) == (1, 1))" },
  { newNo: 24, kind: "add", code: "    #expect(await counter.calls == 1)" },
  { oldNo: 23, newNo: 25, kind: "ctx", code: "}" },
];

const CALLER_LINES = [
  { no: 79, code: "struct SearchService: Sendable {" },
  { no: 80, code: "    private let queue: RefreshQueue<Scope, SearchIndex>" },
  { no: 81, code: "" },
  { no: 82, code: "    func search(_ term: String, in id: WorkspaceID) async throws -> [Hit] {" },
  { no: 83, code: "        guard !term.isEmpty else { return [] }" },
  {
    no: 84,
    code: "        let index = try await queue.fetch(.workspace(id)) { try await buildIndex(id) }",
    highlight: true,
  },
  { no: 85, code: "        return index.query(term, limit: 50)" },
  { no: 86, code: "    }" },
  { no: 87, code: "" },
  { no: 88, code: "    func invalidate(_ id: WorkspaceID) async {" },
  { no: 89, code: "        await queue.evict(.workspace(id))" },
  { no: 90, code: "    }" },
  { no: 91, code: "}" },
];

const SEARCH_RESULTS = [
  {
    file: "Sources/Cache/RefreshQueue.swift",
    line: 41,
    target: "queue" as const,
    text: "public func fetch(_ key: Key, load: @escaping () async throws -> Value) async throws -> Value {",
  },
  {
    file: "Sources/Search/SearchService.swift",
    line: 84,
    target: "caller" as const,
    text: "let index = try await queue.fetch(.workspace(id)) { try await buildIndex(id) }",
  },
  {
    file: "Tests/CacheTests/RefreshQueueTests.swift",
    line: 21,
    target: "tests" as const,
    text: "async let a = queue.fetch(\"index\") { await counter.next() }",
  },
  {
    file: "Sources/Search/SearchService.swift",
    line: 89,
    target: "caller" as const,
    text: "await queue.evict(.workspace(id))",
  },
];

const LOCAL_HUNK_1: DiffLine[] = [
  { oldNo: 14, newNo: 14, kind: "ctx", code: "export function nextPollDelay(res: Response): number {" },
  { oldNo: 15, kind: "del", code: "  const pollInterval = 60;" },
  { newNo: 15, kind: "add", code: "  const raw = res.headers.get(\"x-poll-interval\");" },
  { newNo: 16, kind: "add", code: "  const header = Number(raw ?? 60);" },
];

const LOCAL_HUNK_2: DiffLine[] = [
  { oldNo: 16, newNo: 17, kind: "ctx", code: "  const retryAfter = parseRetryAfter(res.headers);" },
  { oldNo: 17, kind: "del", code: "  return Math.max(pollInterval, retryAfter);" },
  { newNo: 18, kind: "add", code: "  const bounded = clampDelay(header, { min: 60, max: 300 });" },
  { newNo: 19, kind: "add", code: "  return Math.max(bounded, retryAfter);" },
  { oldNo: 18, newNo: 20, kind: "ctx", code: "}" },
];

interface PreviewPage {
  id: "root" | "settings";
  tabTitle: string;
  url: string;
  source: string;
}

const PREVIEW_PAGES: PreviewPage[] = [
  {
    id: "root",
    tabTitle: "query-cache-pr-412.vercel.app",
    url: "https://query-cache-pr-412.vercel.app/",
    source: "Vercel · Ready",
  },
  {
    id: "settings",
    tabTitle: "/settings/cache",
    url: "https://query-cache-pr-412.vercel.app/settings/cache",
    source: "From PR description",
  },
];

function StatusLetter({ status }: { status: "M" | "A" | "·" }) {
  const tone =
    status === "A"
      ? "text-add"
      : status === "M"
        ? "text-warn"
        : "text-fg-3";
  return (
    <span className={`w-3 shrink-0 text-center font-mono text-[11px] font-semibold ${tone}`}>
      {status}
    </span>
  );
}

function buildSplitPairs(lines: DiffLine[]) {
  const rows: Array<{ left?: DiffLine; right?: DiffLine }> = [];
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (line.kind === "ctx") {
      rows.push({ left: line, right: line });
      i += 1;
      continue;
    }
    const dels: DiffLine[] = [];
    const adds: DiffLine[] = [];
    while (i < lines.length && lines[i].kind === "del") {
      dels.push(lines[i]);
      i += 1;
    }
    while (i < lines.length && lines[i].kind === "add") {
      adds.push(lines[i]);
      i += 1;
    }
    const count = Math.max(dels.length, adds.length);
    for (let k = 0; k < count; k += 1) {
      rows.push({ left: dels[k], right: adds[k] });
    }
  }
  return rows;
}

function DiffLinesBlock({
  lines,
  layout,
  activeHunk,
  onSelectHunk,
  dimmed,
}: {
  lines: DiffLine[];
  layout: DiffLayout;
  activeHunk?: number;
  onSelectHunk?: (hunk: 0 | 1) => void;
  dimmed?: boolean;
}) {
  if (layout === "split") {
    const pairs = buildSplitPairs(lines);
    return (
      <div className={`font-mono text-[12px] leading-[22px] ${dimmed ? "opacity-55 transition-opacity" : ""}`}>
        {pairs.map((pair, idx) => (
          <div key={idx} className="grid grid-cols-2 divide-x divide-rule">
            <div
              onClick={() => pair.left?.hunk !== undefined && onSelectHunk?.(pair.left.hunk)}
              className={`flex min-w-0 px-2.5 ${
                pair.left
                  ? pair.left.kind === "del"
                    ? "bg-del-bg text-fg-2"
                    : "text-fg-2"
                  : "diff-empty-hatch"
              } ${
                pair.left?.hunk !== undefined && pair.left.hunk === activeHunk
                  ? "shadow-[inset_2px_0_0_var(--signal)]"
                  : ""
              }`}
            >
              <span className="w-7 shrink-0 pr-2 text-right text-[11px] text-fg-3 select-none">
                {pair.left?.oldNo ?? ""}
              </span>
              <span className="w-3.5 shrink-0 select-none text-del">
                {pair.left?.kind === "del" ? "-" : ""}
              </span>
              <span className="truncate whitespace-pre">{pair.left?.code ?? ""}</span>
            </div>

            <div
              onClick={() => pair.right?.hunk !== undefined && onSelectHunk?.(pair.right.hunk)}
              className={`flex min-w-0 px-2.5 ${
                pair.right
                  ? pair.right.kind === "add"
                    ? "bg-add-bg text-fg"
                    : "text-fg-2"
                  : "diff-empty-hatch"
              } ${
                pair.right?.hunk !== undefined && pair.right.hunk === activeHunk
                  ? "shadow-[inset_2px_0_0_var(--signal)]"
                  : ""
              }`}
            >
              <span className="w-7 shrink-0 pr-2 text-right text-[11px] text-fg-3 select-none">
                {pair.right?.newNo ?? ""}
              </span>
              <span className="w-3.5 shrink-0 select-none text-add">
                {pair.right?.kind === "add" ? "+" : ""}
              </span>
              <span className="truncate whitespace-pre">{pair.right?.code ?? ""}</span>
            </div>
          </div>
        ))}
      </div>
    );
  }

  return (
    <div className={`font-mono text-[12px] leading-[21px] ${dimmed ? "opacity-55 transition-opacity" : ""}`}>
      {lines.map((line, idx) => {
        const highlighted = line.hunk !== undefined && line.hunk === activeHunk;
        return (
          <div
            key={idx}
            onClick={() => line.hunk !== undefined && onSelectHunk?.(line.hunk)}
            className={`flex min-w-0 px-3 ${
              line.kind === "add"
                ? "bg-add-bg text-fg"
                : line.kind === "del"
                  ? "bg-del-bg text-fg-2"
                  : "text-fg-2"
            } ${line.hunk !== undefined ? "cursor-pointer" : ""} ${
              highlighted ? "shadow-[inset_2px_0_0_var(--signal)]" : ""
            }`}
          >
            <span className="w-8 shrink-0 pr-2 text-right text-[11px] text-fg-3 select-none">
              {line.oldNo ?? ""}
            </span>
            <span className="w-8 shrink-0 pr-2.5 text-right text-[11px] text-fg-3 select-none">
              {line.newNo ?? ""}
            </span>
            <span
              className={`w-4 shrink-0 select-none ${
                line.kind === "add"
                  ? "text-add"
                  : line.kind === "del"
                    ? "text-del"
                    : "text-fg-3"
              }`}
            >
              {line.kind === "add" ? "+" : line.kind === "del" ? "-" : " "}
            </span>
            <span className="truncate whitespace-pre">{line.code}</span>
          </div>
        );
      })}
    </div>
  );
}

export function InteractiveWorkbench() {
  const [mode, setMode] = useState<WorkbenchMode>("repo");
  const [diffLayout, setDiffLayout] = useState<DiffLayout>("unified");
  const [activeFile, setActiveFile] = useState<RepoFileId>("queue");
  const [viewedFiles, setViewedFiles] = useState<Record<RepoFileId, boolean>>({
    queue: false,
    inflight: true,
    tests: true,
    caller: false,
  });
  const [searchOpen, setSearchOpen] = useState(false);
  const [query, setQuery] = useState("queue.fetch");
  const [activeHunk, setActiveHunk] = useState<0 | 1>(1);

  const [localFilter, setLocalFilter] = useState<LocalFilter>("all");
  const [staged, setStaged] = useState({ h1: true, h2: false });
  const [sentToCursor, setSentToCursor] = useState(false);
  const [prPromoted, setPrPromoted] = useState(false);

  const [openTabs, setOpenTabs] = useState<Array<"root" | "settings">>(["root", "settings"]);
  const [activePreview, setActivePreview] = useState<"root" | "settings">("settings");
  const [reloading, setReloading] = useState(false);
  const [previewCoalesceEnabled, setPreviewCoalesceEnabled] = useState(true);

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const target = event.target as HTMLElement | null;
      if (target && (target.tagName === "INPUT" || target.tagName === "TEXTAREA" || target.isContentEditable)) {
        return;
      }
      if (event.metaKey || event.ctrlKey || event.altKey) return;
      if (mode === "repo" && activeFile === "queue" && !searchOpen) {
        if (event.key === "j" || event.key === "k") {
          setActiveHunk((n) => (n === 0 ? 1 : 0));
        }
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [mode, activeFile, searchOpen]);

  const searchHits = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return SEARCH_RESULTS;
    return SEARCH_RESULTS.filter(
      (r) => r.text.toLowerCase().includes(q) || r.file.toLowerCase().includes(q),
    );
  }, [query]);

  const changedRepoFiles = REPO_FILES.filter((f) => !f.unchanged);
  const viewedCount = changedRepoFiles.filter((f) => viewedFiles[f.id]).length;
  const activeEntry = REPO_FILES.find((f) => f.id === activeFile) ?? REPO_FILES[0];

  const stagedHunkCount = (staged.h1 ? 1 : 0) + (staged.h2 ? 1 : 0);
  const pollerFullyStaged = staged.h1 && staged.h2;
  const stagedFileCount = 2 + (pollerFullyStaged ? 1 : 0);

  const visiblePreviews = PREVIEW_PAGES.filter((p) => openTabs.includes(p.id));
  const currentPreview =
    PREVIEW_PAGES.find((p) => p.id === activePreview) ?? visiblePreviews[0];

  const closePreviewTab = (id: "root" | "settings") => {
    const next = openTabs.filter((t) => t !== id);
    if (next.length === 0) return;
    setOpenTabs(next);
    if (activePreview === id) setActivePreview(next[0]);
  };

  const selectMode = (next: WorkbenchMode) => {
    setMode(next);
    if (next !== "repo") setSearchOpen(false);
  };

  return (
    <div>
      {/* External workflow tabs above the app window — keeps the window itself authentic */}
      <div className="mb-3.5 flex flex-wrap items-center justify-between gap-3">
        <div
          className="inline-flex items-center gap-1 rounded-full border border-rule bg-panel p-1"
          role="tablist"
          aria-label="Workspace workflows"
        >
          {(
            [
              { id: "repo", label: "Whole repo" },
              { id: "local", label: "Before the PR" },
              { id: "preview", label: "Live preview" },
            ] as const
          ).map((tab) => (
            <button
              key={tab.id}
              type="button"
              role="tab"
              aria-selected={mode === tab.id}
              onClick={() => selectMode(tab.id)}
              className={`rounded-full px-3.5 py-1 font-mono text-[12px] transition-colors ${
                mode === tab.id
                  ? "bg-visor font-medium text-[#14171f]"
                  : "text-fg-2 hover:bg-hover hover:text-fg"
              }`}
            >
              {tab.label}
            </button>
          ))}
        </div>

        <div className="hidden min-h-[24px] items-center gap-3 font-mono text-[11.5px] text-fg-3 sm:flex">
          {mode === "repo" && (
            <span>Click any file, open unchanged callers with ⌘K, or search the branch with ⌘⇧F</span>
          )}
          {mode === "local" && (
            <span>Stage individual hunks, send line notes back to Cursor, or simulate opening the PR</span>
          )}
          {mode === "preview" && (
            <span>Switch between branch deployments and PR links with ⌘T / ⌘W right beside the diff</span>
          )}
        </div>
      </div>

      {/* Authentic Review Ninja desktop window — fixed height across all tabs */}
      <div className="flex flex-col overflow-hidden rounded-xl border border-rule-strong bg-bg shadow-[0_32px_100px_rgba(0,0,0,0.72)] lg:h-[580px] lg:flex-row">
        {/* Left App Sidebar (persistent across all 3 tabs) */}
        <aside className="flex shrink-0 flex-col border-b border-rule bg-panel lg:w-[218px] lg:border-r lg:border-b-0">
          {/* Window traffic lights + brand */}
          <div className="flex h-[44px] shrink-0 items-center justify-between border-b border-rule px-3.5">
            <div className="flex items-center gap-2.5">
              <div className="flex items-center gap-1.5" aria-hidden="true">
                <span className="h-2.5 w-2.5 rounded-full bg-[#ff5f57]/75" />
                <span className="h-2.5 w-2.5 rounded-full bg-[#febc2e]/75" />
                <span className="h-2.5 w-2.5 rounded-full bg-[#28c840]/75" />
              </div>
              <NinjaMark size={18} frame="ink" trackPointer squint={searchOpen} />
            </div>
            <button
              type="button"
              onClick={() => {
                setMode("repo");
                setSearchOpen((v) => !v);
              }}
              aria-label="Search repository"
              className="inline-flex items-center gap-1 rounded px-1.5 py-0.5 font-mono text-[10.5px] text-fg-3 transition-colors hover:bg-hover hover:text-fg"
            >
              <Search className="h-3 w-3" />
              <span>⌘K</span>
            </button>
          </div>

          <div className="flex-1 overflow-y-auto p-2.5">
            <div className="mb-1.5 flex items-center justify-between px-2 font-mono text-[10.5px] uppercase tracking-[0.06em] text-fg-3">
              <span>Pinned</span>
              <span>2</span>
            </div>

            <div className="space-y-0.5">
              <button
                type="button"
                onClick={() => selectMode("repo")}
                className={`w-full rounded-md px-2 py-1.5 text-left transition-colors ${
                  mode === "repo" || mode === "preview"
                    ? "bg-signal text-white"
                    : "text-fg hover:bg-hover"
                }`}
              >
                <div className="flex items-center gap-1.5">
                  <GitPullRequest
                    className={`h-3.5 w-3.5 shrink-0 ${
                      mode === "repo" || mode === "preview" ? "text-white" : "text-add"
                    }`}
                  />
                  <span className="truncate text-[12.5px] font-medium">
                    Coalesce cache refreshes
                  </span>
                </div>
                <div
                  className={`mt-0.5 flex items-center justify-between pl-5 font-mono text-[10.5px] ${
                    mode === "repo" || mode === "preview" ? "text-white/80" : "text-fg-3"
                  }`}
                >
                  <span className="truncate">acme/query-cache#412</span>
                  <span>2m</span>
                </div>
              </button>

              <button
                type="button"
                onClick={() => selectMode("local")}
                className={`w-full rounded-md px-2 py-1.5 text-left transition-colors ${
                  mode === "local"
                    ? "bg-signal text-white"
                    : "text-fg hover:bg-hover"
                }`}
              >
                <div className="flex items-center gap-1.5">
                  {prPromoted ? (
                    <GitPullRequest
                      className={`h-3.5 w-3.5 shrink-0 ${
                        mode === "local" ? "text-white" : "text-add"
                      }`}
                    />
                  ) : (
                    <Monitor
                      className={`h-3.5 w-3.5 shrink-0 ${
                        mode === "local" ? "text-white" : "text-signal"
                      }`}
                    />
                  )}
                  <span className="truncate text-[12.5px] font-medium">
                    {prPromoted ? "ETag poll backoff" : "ETag poll backoff"}
                  </span>
                </div>
                <div
                  className={`mt-0.5 flex items-center justify-between pl-5 font-mono text-[10.5px] ${
                    mode === "local" ? "text-white/80" : "text-fg-3"
                  }`}
                >
                  <span className="truncate">
                    {prPromoted ? "acme/query-cache#413" : "cursor/etag-backoff"}
                  </span>
                  <span>{prPromoted ? "PR" : "local"}</span>
                </div>
              </button>
            </div>

            <div className="mt-5 mb-1.5 flex items-center justify-between px-2 font-mono text-[10.5px] uppercase tracking-[0.06em] text-fg-3">
              <span>Inbox</span>
              <span>3</span>
            </div>

            <div className="hidden space-y-0.5 lg:block">
              <div className="rounded-md px-2 py-1.5 text-fg-2">
                <div className="flex items-center gap-1.5">
                  <GitPullRequest className="h-3.5 w-3.5 shrink-0 text-add" />
                  <span className="truncate text-[12.5px]">Stream large file diffs</span>
                </div>
                <div className="mt-0.5 flex items-center justify-between pl-5 font-mono text-[10.5px] text-fg-3">
                  <span className="truncate">acme/query-cache#409</span>
                  <span className="rounded bg-add-bg px-1 text-[9.5px] text-add">Approved</span>
                </div>
              </div>

              <div className="rounded-md px-2 py-1.5 text-fg-2">
                <div className="flex items-center gap-1.5">
                  <GitPullRequest className="h-3.5 w-3.5 shrink-0 text-add" />
                  <span className="truncate text-[12.5px]">Add dark syntax themes</span>
                </div>
                <div className="mt-0.5 flex items-center justify-between pl-5 font-mono text-[10.5px] text-fg-3">
                  <span className="truncate">acme/query-cache#405</span>
                  <span>1h</span>
                </div>
              </div>

              <div className="rounded-md px-2 py-1.5 text-fg-2">
                <div className="flex items-center gap-1.5">
                  <GitPullRequest className="h-3.5 w-3.5 shrink-0 text-fg-3" />
                  <span className="truncate text-[12.5px]">Remember preview tabs</span>
                </div>
                <div className="mt-0.5 flex items-center justify-between pl-5 font-mono text-[10.5px] text-fg-3">
                  <span className="truncate">acme/query-cache#401</span>
                  <span>Draft</span>
                </div>
              </div>
            </div>
          </div>

          <div className="hidden shrink-0 items-center justify-between border-t border-rule px-3 py-2 font-mono text-[10.5px] text-fg-3 lg:flex">
            <span className="inline-flex items-center gap-1.5">
              <span className="h-1.5 w-1.5 rounded-full bg-add" />
              GitHub ETag synced
            </span>
            <span>@ethan</span>
          </div>
        </aside>

        {/* Right Workspace Column */}
        <div className="flex min-w-0 flex-1 flex-col">
          {/* Exact fixed-height app header across all 3 modes */}
          <div className="shrink-0 border-b border-rule bg-surface">
            {/* Header Row 1: Title + Diff Controls + Status */}
            <div className="flex h-[46px] items-center justify-between gap-3 px-4">
              {mode === "local" ? (
                <div className="flex min-w-0 items-center gap-2">
                  {prPromoted ? (
                    <GitPullRequest className="h-4 w-4 shrink-0 text-add" />
                  ) : (
                    <Monitor className="h-4 w-4 shrink-0 text-signal" />
                  )}
                  <span className="truncate text-[13.5px] font-semibold text-fg">
                    ETag poll backoff
                  </span>
                  <span className="hidden shrink-0 font-mono text-[11.5px] text-fg-3 md:inline">
                    {prPromoted ? "#413 · Promoted from Cursor" : "acme/query-cache · cursor/etag-backoff"}
                  </span>
                </div>
              ) : (
                <div className="flex min-w-0 items-center gap-2">
                  <GitPullRequest className="h-4 w-4 shrink-0 text-add" />
                  <span className="truncate text-[13.5px] font-semibold text-fg">
                    Coalesce cache refreshes
                  </span>
                  <span className="shrink-0 font-mono text-[12px] text-fg-3">#412</span>
                  <span className="hidden shrink-0 font-mono text-[11px] text-fg-3 xl:inline">
                    feat/coalesce-refresh → main
                  </span>
                </div>
              )}

              <div className="flex shrink-0 items-center gap-2">
                {/* Real Unified | Split control */}
                {mode !== "preview" && (
                  <div
                    className="hidden items-center rounded-md bg-panel p-0.5 sm:flex"
                    role="group"
                    aria-label="Diff layout"
                  >
                    <button
                      type="button"
                      aria-pressed={diffLayout === "unified"}
                      onClick={() => setDiffLayout("unified")}
                      className={`inline-flex h-6 items-center gap-1 rounded px-2 text-[11.5px] font-medium transition-colors ${
                        diffLayout === "unified"
                          ? "bg-raised text-fg"
                          : "text-fg-2 hover:text-fg"
                      }`}
                    >
                      <Rows2 className="h-3 w-3" />
                      Unified
                    </button>
                    <button
                      type="button"
                      aria-pressed={diffLayout === "split"}
                      onClick={() => setDiffLayout("split")}
                      className={`inline-flex h-6 items-center gap-1 rounded px-2 text-[11.5px] font-medium transition-colors ${
                        diffLayout === "split"
                          ? "bg-raised text-fg"
                          : "text-fg-2 hover:text-fg"
                      }`}
                    >
                      <Columns2 className="h-3 w-3" />
                      Split
                    </button>
                  </div>
                )}

                {mode === "local" ? (
                  <button
                    type="button"
                    onClick={() => setPrPromoted((v) => !v)}
                    className="inline-flex h-7 items-center gap-1.5 rounded-md border border-rule-strong bg-panel px-2.5 font-mono text-[11.5px] text-fg-2 transition-colors hover:bg-hover hover:text-fg"
                  >
                    {prPromoted ? "Back to local session" : "Simulate opening PR →"}
                  </button>
                ) : (
                  <>
                    <span className="hidden items-center gap-1.5 rounded-md px-2 py-1 font-mono text-[11.5px] text-fg-2 sm:inline-flex">
                      <span className="h-2 w-2 rounded-full bg-add" />
                      Checks
                    </span>
                    <button
                      type="button"
                      onClick={() => selectMode(mode === "preview" ? "repo" : "preview")}
                      className="inline-flex h-7 items-center rounded-md bg-visor px-2.5 text-[12px] font-medium text-[#14171f] transition-opacity hover:opacity-90"
                    >
                      Review
                    </button>
                  </>
                )}
              </div>
            </div>

            {/* Header Row 2: Real PR Tabs (Overview / Changes / Comments / Preview) or Local Presets */}
            <div className="flex h-[38px] items-center justify-between gap-2 border-t border-rule px-4">
              {mode === "local" ? (
                <>
                  <div className="flex h-full items-center gap-4 text-[12.5px]">
                    {(
                      [
                        { id: "all", label: "All changes", count: 3 },
                        { id: "unstaged", label: "Unstaged", count: pollerFullyStaged ? 0 : 1 },
                        { id: "staged", label: "Staged", count: stagedFileCount },
                      ] as const
                    ).map((item) => (
                      <button
                        key={item.id}
                        type="button"
                        onClick={() => setLocalFilter(item.id)}
                        className={`relative flex h-full items-center gap-1.5 font-medium transition-colors ${
                          localFilter === item.id ? "text-fg" : "text-fg-3 hover:text-fg-2"
                        }`}
                      >
                        <span>{item.label}</span>
                        <span className="rounded bg-raised px-1.5 py-0.5 font-mono text-[10.5px] text-fg-2">
                          {item.count}
                        </span>
                        {localFilter === item.id && (
                          <span className="absolute inset-x-0 bottom-0 h-[2px] bg-signal" />
                        )}
                      </button>
                    ))}
                  </div>
                  <div className="hidden font-mono text-[11px] text-fg-3 sm:block">
                    {prPromoted ? "PR #413 open · Checks passing" : `${stagedHunkCount}/2 hunks staged in poller.ts`}
                  </div>
                </>
              ) : (
                <>
                  <div className="flex h-full items-center gap-5 text-[12.5px]">
                    <span className="hidden h-full items-center text-fg-3 sm:flex">Overview</span>
                    <button
                      type="button"
                      onClick={() => selectMode("repo")}
                      className={`relative flex h-full items-center gap-1.5 font-medium transition-colors ${
                        mode === "repo" ? "text-fg" : "text-fg-3 hover:text-fg-2"
                      }`}
                    >
                      <span>Changes</span>
                      <span className="rounded bg-raised px-1.5 py-0.5 font-mono text-[10.5px] text-fg-2">
                        3
                      </span>
                      {mode === "repo" && (
                        <span className="absolute inset-x-0 bottom-0 h-[2px] bg-signal" />
                      )}
                    </button>
                    <span className="hidden h-full items-center gap-1.5 text-fg-3 sm:flex">
                      Comments
                      <span className="rounded bg-raised px-1.5 py-0.5 font-mono text-[10.5px] text-fg-3">
                        1
                      </span>
                    </span>
                    <button
                      type="button"
                      onClick={() => selectMode("preview")}
                      className={`relative flex h-full items-center gap-1.5 font-medium transition-colors ${
                        mode === "preview" ? "text-fg" : "text-fg-3 hover:text-fg-2"
                      }`}
                    >
                      <span>Preview</span>
                      <span className="rounded bg-raised px-1.5 py-0.5 font-mono text-[10.5px] text-fg-2">
                        {openTabs.length}
                      </span>
                      {mode === "preview" && (
                        <span className="absolute inset-x-0 bottom-0 h-[2px] bg-signal" />
                      )}
                    </button>
                  </div>

                  {mode === "repo" ? (
                    <button
                      type="button"
                      onClick={() => setSearchOpen((v) => !v)}
                      aria-pressed={searchOpen}
                      className={`inline-flex items-center gap-1.5 rounded-md px-2 py-1 font-mono text-[11px] transition-colors ${
                        searchOpen
                          ? "bg-signal-soft text-signal"
                          : "text-fg-2 hover:bg-hover hover:text-fg"
                      }`}
                    >
                      <Search className="h-3 w-3" />
                      <span>Search repo</span>
                      <span className="text-fg-3">⌘⇧F</span>
                    </button>
                  ) : (
                    <span className="hidden items-center gap-1.5 font-mono text-[11px] text-add sm:inline-flex">
                      <span className="h-1.5 w-1.5 rounded-full bg-add" />
                      Vercel · Ready
                    </span>
                  )}
                </>
              )}
            </div>
          </div>

          {/* Main Workspace Body — fills remaining height of the fixed 580px window */}
          <div className="flex min-h-0 flex-1 flex-col lg:flex-row">
            {/* MODE 1: WHOLE REPO */}
            {mode === "repo" && (
              <>
                {/* Real FileTree Pane */}
                <div className="flex shrink-0 flex-col border-b border-rule bg-surface/60 lg:w-[222px] lg:border-r lg:border-b-0">
                  <div className="border-b border-rule px-3 py-2.5">
                    <div className="flex items-center justify-between font-mono text-[11px] text-fg-3">
                      <span>{viewedCount}/3 viewed</span>
                      <span className="inline-flex items-center gap-1 text-fg-2">
                        All commits
                        <ChevronDown className="h-3 w-3 text-fg-3" />
                      </span>
                    </div>
                    <div className="mt-1.5 h-1 overflow-hidden rounded-full bg-raised">
                      <div
                        className="h-full rounded-full bg-add transition-all"
                        style={{ width: `${(viewedCount / 3) * 100}%` }}
                      />
                    </div>
                  </div>

                  <div className="flex-1 overflow-y-auto p-2 font-mono text-[11.5px]">
                    <div className="mb-1 px-1.5 text-[10.5px] text-fg-3">Sources/Cache</div>
                    <div className="space-y-0.5">
                      {REPO_FILES.filter((f) => f.dir === "Sources/Cache").map((file) => {
                        const selected = !searchOpen && activeFile === file.id;
                        const viewed = viewedFiles[file.id];
                        return (
                          <button
                            key={file.id}
                            type="button"
                            onClick={() => {
                              setActiveFile(file.id);
                              setSearchOpen(false);
                            }}
                            className={`flex w-full items-center gap-1.5 rounded-md px-1.5 py-1.5 text-left transition-colors ${
                              selected
                                ? "bg-raised text-fg"
                                : "text-fg-2 hover:bg-hover hover:text-fg"
                            }`}
                          >
                            <StatusLetter status={file.status} />
                            <FileCode2 className="h-3.5 w-3.5 shrink-0 text-fg-3" />
                            <span className="min-w-0 flex-1 truncate">{file.name}</span>
                            {viewed && <Check className="h-3 w-3 shrink-0 text-add" />}
                          </button>
                        );
                      })}
                    </div>

                    <div className="mt-3 mb-1 px-1.5 text-[10.5px] text-fg-3">Tests/CacheTests</div>
                    {REPO_FILES.filter((f) => f.dir === "Tests/CacheTests").map((file) => {
                      const selected = !searchOpen && activeFile === file.id;
                      const viewed = viewedFiles[file.id];
                      return (
                        <button
                          key={file.id}
                          type="button"
                          onClick={() => {
                            setActiveFile(file.id);
                            setSearchOpen(false);
                          }}
                          className={`flex w-full items-center gap-1.5 rounded-md px-1.5 py-1.5 text-left transition-colors ${
                            selected
                              ? "bg-raised text-fg"
                              : "text-fg-2 hover:bg-hover hover:text-fg"
                          }`}
                        >
                          <StatusLetter status={file.status} />
                          <Beaker className="h-3.5 w-3.5 shrink-0 text-fg-3" />
                          <span className="min-w-0 flex-1 truncate">{file.name}</span>
                          {viewed && <Check className="h-3 w-3 shrink-0 text-add" />}
                        </button>
                      );
                    })}

                    <div className="mt-4 border-t border-rule pt-3">
                      <div className="mb-1 flex items-center justify-between px-1.5 text-[10.5px] text-fg-3">
                        <span>Opened via ⌘K</span>
                        <span>branch</span>
                      </div>
                      {REPO_FILES.filter((f) => f.unchanged).map((file) => {
                        const selected = !searchOpen && activeFile === file.id;
                        return (
                          <button
                            key={file.id}
                            type="button"
                            onClick={() => {
                              setActiveFile(file.id);
                              setSearchOpen(false);
                            }}
                            className={`flex w-full items-center gap-1.5 rounded-md px-1.5 py-1.5 text-left transition-colors ${
                              selected
                                ? "bg-raised text-fg"
                                : "text-fg-2 hover:bg-hover hover:text-fg"
                            }`}
                          >
                            <StatusLetter status={file.status} />
                            <FileCode2 className="h-3.5 w-3.5 shrink-0 text-fg-3" />
                            <span className="min-w-0 flex-1 truncate">{file.name}</span>
                          </button>
                        );
                      })}
                    </div>
                  </div>
                </div>

                {/* Real FileFrame / Repo Search Pane */}
                <div className="flex min-h-0 min-w-0 flex-1 flex-col bg-bg">
                  {searchOpen ? (
                    <div className="flex min-h-0 flex-1 flex-col">
                      <label className="sr-only" htmlFor="wb-repo-search">
                        Search repository files
                      </label>
                      <div className="flex h-10 shrink-0 items-center gap-2.5 border-b border-rule bg-surface/50 px-4">
                        <Search className="h-3.5 w-3.5 shrink-0 text-signal" />
                        <input
                          id="wb-repo-search"
                          type="text"
                          value={query}
                          onChange={(e) => setQuery(e.target.value)}
                          placeholder="Search across all 142 files on feat/coalesce-refresh..."
                          className="w-full bg-transparent font-mono text-[12.5px] text-fg placeholder:text-fg-3 focus:outline-none"
                        />
                        <span className="shrink-0 font-mono text-[11px] text-fg-3">
                          {searchHits.length} hits
                        </span>
                        <button
                          type="button"
                          onClick={() => setSearchOpen(false)}
                          className="rounded px-1.5 py-0.5 font-mono text-[11px] text-fg-3 hover:bg-hover hover:text-fg"
                        >
                          Esc
                        </button>
                      </div>
                      <div className="flex-1 divide-y divide-rule overflow-y-auto font-mono text-[12px]">
                        {searchHits.map((hit) => (
                          <button
                            key={`${hit.file}:${hit.line}`}
                            type="button"
                            onClick={() => {
                              setActiveFile(hit.target);
                              setSearchOpen(false);
                            }}
                            className="block w-full px-4 py-3 text-left transition-colors hover:bg-hover"
                          >
                            <div className="flex items-center justify-between gap-2 text-[11px] text-fg-3">
                              <span className="text-fg-2">{hit.file}</span>
                              <span>line {hit.line}</span>
                            </div>
                            <div className="mt-1 truncate text-fg">{hit.text}</div>
                          </button>
                        ))}
                      </div>
                    </div>
                  ) : (
                    <>
                      {/* FileFrame top bar */}
                      <div className="flex h-10 shrink-0 items-center justify-between gap-3 border-b border-rule bg-surface/50 px-3.5">
                        <div className="flex min-w-0 items-center gap-2 font-mono text-[12px]">
                          <StatusLetter status={activeEntry.status} />
                          <span className="truncate">
                            <span className="text-fg-3">{activeEntry.dir}/</span>
                            <span className="font-semibold text-fg">{activeEntry.name}</span>
                          </span>
                          {!activeEntry.unchanged ? (
                            <span className="hidden shrink-0 items-center gap-1 text-[11px] sm:inline-flex">
                              <span className="text-add">+{activeEntry.added}</span>
                              {activeEntry.deleted ? (
                                <span className="text-del">-{activeEntry.deleted}</span>
                              ) : null}
                            </span>
                          ) : (
                            <span className="hidden shrink-0 rounded bg-raised px-1.5 py-0.5 text-[10.5px] text-fg-2 sm:inline">
                              unchanged · PR head
                            </span>
                          )}
                        </div>

                        <div className="flex shrink-0 items-center gap-2 font-mono text-[11px]">
                          {activeFile === "caller" ? (
                            <button
                              type="button"
                              onClick={() => setActiveFile("queue")}
                              className="text-signal hover:underline"
                            >
                              ← Back to diff
                            </button>
                          ) : (
                            <>
                              <button
                                type="button"
                                onClick={() => setActiveFile("caller")}
                                className="hidden text-signal hover:underline sm:inline"
                              >
                                Open caller (⌘K) →
                              </button>
                              <button
                                type="button"
                                onClick={() =>
                                  setViewedFiles((v) => ({ ...v, [activeFile]: !v[activeFile] }))
                                }
                                className={`inline-flex items-center gap-1 rounded-md border px-2 py-0.5 transition-colors ${
                                  viewedFiles[activeFile]
                                    ? "border-add/30 bg-add-bg text-add"
                                    : "border-rule bg-panel text-fg-2 hover:text-fg"
                                }`}
                              >
                                <Check className="h-3 w-3" />
                                Viewed
                              </button>
                            </>
                          )}
                        </div>
                      </div>

                      {/* FileFrame scrollable body */}
                      <div className="min-h-0 flex-1 overflow-y-auto">
                        {activeFile === "queue" && (
                          <>
                            <div className="flex items-center justify-between border-b border-rule bg-panel/70 px-3.5 py-1.5 font-mono text-[11px] text-fg-3">
                              <span className="inline-flex items-center gap-1.5 truncate">
                                <FoldVertical className="h-3 w-3 shrink-0" />
                                @@ -39,9 +39,13 @@ public actor RefreshQueue
                              </span>
                              <span className="hidden shrink-0 sm:inline">j / k next hunk</span>
                            </div>

                            <DiffLinesBlock
                              lines={QUEUE_DIFF}
                              layout={diffLayout}
                              activeHunk={activeHunk}
                              onSelectHunk={setActiveHunk}
                            />

                            {/* Realistic inline review comment card */}
                            <div className="mx-4 my-3 rounded-lg border border-rule bg-surface p-3">
                              <div className="flex items-center justify-between gap-2 text-[12px]">
                                <div className="flex items-center gap-2">
                                  <span className="flex h-5 w-5 items-center justify-center rounded-full bg-signal-soft font-mono text-[10px] font-semibold text-signal">
                                    M
                                  </span>
                                  <span className="font-medium text-fg">maya</span>
                                  <span className="font-mono text-[11px] text-fg-3">
                                    line 46 · 2m ago
                                  </span>
                                </div>
                                <span className="rounded bg-add-bg px-1.5 py-0.5 font-mono text-[10px] text-add">
                                  Approved
                                </span>
                              </div>
                              <p className="mt-1.5 pl-7 text-[12.5px] leading-relaxed text-fg-2">
                                Clean — putting <code className="font-mono text-fg">clear(key)</code> in{" "}
                                <code className="font-mono text-fg">defer</code> guarantees the slot frees even when{" "}
                                <code className="font-mono text-fg">load()</code> throws. Verified{" "}
                                <button
                                  type="button"
                                  onClick={() => setActiveFile("caller")}
                                  className="font-mono text-signal hover:underline"
                                >
                                  SearchService.swift:84
                                </button>{" "}
                                handles cancellation cleanly too.
                              </p>
                            </div>
                          </>
                        )}

                        {activeFile === "inflight" && (
                          <>
                            <div className="border-b border-rule bg-panel/70 px-3.5 py-1.5 font-mono text-[11px] text-fg-3">
                              @@ -0,0 +1,13 @@ New file
                            </div>
                            <DiffLinesBlock lines={INFLIGHT_DIFF} layout={diffLayout} />
                          </>
                        )}

                        {activeFile === "tests" && (
                          <>
                            <div className="border-b border-rule bg-panel/70 px-3.5 py-1.5 font-mono text-[11px] text-fg-3">
                              @@ -18,6 +18,8 @@ @Test func coalescesConcurrentMisses()
                            </div>
                            <DiffLinesBlock lines={TESTS_DIFF} layout={diffLayout} />
                          </>
                        )}

                        {activeFile === "caller" && (
                          <div className="py-2 font-mono text-[12px] leading-[22px]">
                            {CALLER_LINES.map((line) => (
                              <div
                                key={line.no}
                                className={`flex px-3.5 ${
                                  line.highlight
                                    ? "bg-signal-soft/75 text-fg shadow-[inset_2px_0_0_var(--signal)]"
                                    : "text-fg-2"
                                }`}
                              >
                                <span
                                  className={`w-9 shrink-0 pr-3 text-right text-[11px] select-none ${
                                    line.highlight ? "text-signal" : "text-fg-3"
                                  }`}
                                >
                                  {line.no}
                                </span>
                                <span className="truncate whitespace-pre">{line.code}</span>
                              </div>
                            ))}
                          </div>
                        )}
                      </div>
                    </>
                  )}
                </div>
              </>
            )}

            {/* MODE 2: BEFORE THE PR (CURSOR LOCAL SESSION) */}
            {mode === "local" && (
              <>
                <div className="flex shrink-0 flex-col border-b border-rule bg-surface/60 lg:w-[222px] lg:border-r lg:border-b-0">
                  <div className="border-b border-rule px-3 py-2.5">
                    <div className="flex items-center justify-between font-mono text-[11px] text-fg-3">
                      <span>{stagedFileCount}/3 staged</span>
                      <span className="text-fg-2">working tree</span>
                    </div>
                    <div className="mt-1.5 h-1 overflow-hidden rounded-full bg-raised">
                      <div
                        className="h-full rounded-full bg-add transition-all"
                        style={{ width: `${(stagedFileCount / 3) * 100}%` }}
                      />
                    </div>
                  </div>

                  <div className="flex-1 overflow-y-auto p-2 font-mono text-[11.5px]">
                    <div className="mb-1 px-1.5 text-[10.5px] text-fg-3">src/sync</div>
                    <div className="space-y-0.5">
                      {(localFilter === "all" ||
                        (localFilter === "unstaged" && !pollerFullyStaged) ||
                        (localFilter === "staged" && pollerFullyStaged)) && (
                        <div className="flex items-center gap-1.5 rounded-md bg-raised px-1.5 py-1.5 text-fg">
                          <StatusLetter status="M" />
                          <FileCode2 className="h-3.5 w-3.5 shrink-0 text-fg-3" />
                          <span className="min-w-0 flex-1 truncate">poller.ts</span>
                          {pollerFullyStaged ? (
                            <Check className="h-3 w-3 shrink-0 text-add" />
                          ) : (
                            <span className="text-[10px] text-fg-3">{stagedHunkCount}/2</span>
                          )}
                        </div>
                      )}

                      {localFilter !== "unstaged" && (
                        <>
                          <div className="flex items-center gap-1.5 rounded-md px-1.5 py-1.5 text-fg-2">
                            <StatusLetter status="M" />
                            <FileCode2 className="h-3.5 w-3.5 shrink-0 text-fg-3" />
                            <span className="min-w-0 flex-1 truncate">backoff.ts</span>
                            <Check className="h-3 w-3 shrink-0 text-add" />
                          </div>
                          <div className="flex items-center gap-1.5 rounded-md px-1.5 py-1.5 text-fg-2">
                            <StatusLetter status="A" />
                            <Beaker className="h-3.5 w-3.5 shrink-0 text-fg-3" />
                            <span className="min-w-0 flex-1 truncate">poller.test.ts</span>
                            <Check className="h-3 w-3 shrink-0 text-add" />
                          </div>
                        </>
                      )}
                    </div>
                  </div>
                </div>

                <div className="flex min-h-0 min-w-0 flex-1 flex-col bg-bg">
                  <div className="flex h-10 shrink-0 items-center justify-between gap-3 border-b border-rule bg-surface/50 px-3.5 font-mono text-[12px]">
                    <div className="flex min-w-0 items-center gap-2">
                      <StatusLetter status="M" />
                      <span className="truncate">
                        <span className="text-fg-3">src/sync/</span>
                        <span className="font-semibold text-fg">poller.ts</span>
                      </span>
                      <span className="hidden items-center gap-1 text-[11px] sm:inline-flex">
                        <span className="text-add">+4</span>
                        <span className="text-del">-2</span>
                      </span>
                    </div>

                    <button
                      type="button"
                      onClick={() => {
                        const next = !pollerFullyStaged;
                        setStaged({ h1: next, h2: next });
                      }}
                      className={`inline-flex items-center gap-1 rounded-md border px-2 py-0.5 text-[11px] transition-colors ${
                        pollerFullyStaged
                          ? "border-add/30 bg-add-bg text-add"
                          : "border-rule bg-panel text-fg-2 hover:text-fg"
                      }`}
                    >
                      {pollerFullyStaged && <Check className="h-3 w-3" />}
                      {pollerFullyStaged ? "File staged" : "Stage file"}
                    </button>
                  </div>

                  <div className="min-h-0 flex-1 overflow-y-auto">
                    <div className="flex items-center justify-between border-b border-rule bg-panel/70 px-3.5 py-1.5 font-mono text-[11px]">
                      <span className="text-fg-3">@@ -14,2 +14,3 @@ Hunk 1 · parse header</span>
                      <button
                        type="button"
                        onClick={() => setStaged((s) => ({ ...s, h1: !s.h1 }))}
                        className={`inline-flex items-center gap-1 rounded px-2 py-0.5 transition-colors ${
                          staged.h1
                            ? "bg-add-bg text-add"
                            : "bg-raised text-fg-2 hover:text-fg"
                        }`}
                      >
                        {staged.h1 && <Check className="h-3 w-3" />}
                        {staged.h1 ? "Staged" : "Stage hunk"}
                      </button>
                    </div>
                    <DiffLinesBlock lines={LOCAL_HUNK_1} layout={diffLayout} dimmed={staged.h1} />

                    <div className="flex items-center justify-between border-y border-rule bg-panel/70 px-3.5 py-1.5 font-mono text-[11px]">
                      <span className="text-fg-3">@@ -16,3 +17,4 @@ Hunk 2 · clamp backoff</span>
                      <button
                        type="button"
                        onClick={() => setStaged((s) => ({ ...s, h2: !s.h2 }))}
                        className={`inline-flex items-center gap-1 rounded px-2 py-0.5 transition-colors ${
                          staged.h2
                            ? "bg-add-bg text-add"
                            : "bg-raised text-fg-2 hover:text-fg"
                        }`}
                      >
                        {staged.h2 && <Check className="h-3 w-3" />}
                        {staged.h2 ? "Staged" : "Stage hunk"}
                      </button>
                    </div>
                    <DiffLinesBlock lines={LOCAL_HUNK_2} layout={diffLayout} dimmed={staged.h2} />

                    {/* Inline Send-to-Cursor comment composer */}
                    <div className="mx-4 my-3.5 rounded-lg border border-rule-strong bg-surface p-3.5">
                      <div className="flex items-center justify-between gap-2">
                        <div className="flex items-center gap-2 font-mono text-[11px] text-fg-3">
                          <MessageSquare className="h-3.5 w-3.5 text-signal" />
                          <span>Note on src/sync/poller.ts:16</span>
                        </div>
                        <span className="font-mono text-[10.5px] text-fg-3">
                          Cursor · ETag poll backoff
                        </span>
                      </div>
                      <p className="mt-2 text-[13px] leading-relaxed text-fg-2">
                        Guard against <code className="font-mono text-fg">NaN</code> if{" "}
                        <code className="font-mono text-fg">x-poll-interval</code> isn&rsquo;t numeric—fall back to{" "}
                        <code className="font-mono text-fg">60</code> before clamping.
                      </p>
                      <div className="mt-3 flex items-center justify-end gap-2">
                        <button
                          type="button"
                          onClick={() => setSentToCursor((v) => !v)}
                          className={`inline-flex items-center gap-1.5 rounded-md px-3 py-1.5 font-mono text-[11.5px] transition-colors ${
                            sentToCursor
                              ? "bg-add-bg text-add"
                              : "bg-visor font-medium text-[#14171f] hover:opacity-90"
                          }`}
                        >
                          {sentToCursor ? (
                            <>
                              <Check className="h-3.5 w-3.5" />
                              Sent to Cursor session
                            </>
                          ) : (
                            <>
                              <Send className="h-3 w-3" />
                              Send to Cursor
                            </>
                          )}
                        </button>
                      </div>
                    </div>
                  </div>
                </div>
              </>
            )}

            {/* MODE 3: LIVE PREVIEW (REAL PREVIEW PANE) */}
            {mode === "preview" && currentPreview && (
              <div className="flex min-h-0 flex-1 flex-col bg-bg">
                {/* Real PreviewPane browser tab strip */}
                <div
                  className="flex h-9 shrink-0 items-center gap-1 border-b border-rule bg-panel px-2.5"
                  role="tablist"
                  aria-label="Preview tabs"
                >
                  {visiblePreviews.map((p) => {
                    const selected = currentPreview.id === p.id;
                    return (
                      <div
                        key={p.id}
                        className={`flex h-6 max-w-[240px] min-w-[120px] items-center rounded-md text-[11.5px] transition-colors ${
                          selected
                            ? "bg-raised text-fg"
                            : "text-fg-2 hover:bg-hover hover:text-fg"
                        }`}
                      >
                        <button
                          type="button"
                          role="tab"
                          aria-selected={selected}
                          onClick={() => setActivePreview(p.id)}
                          className="flex h-full min-w-0 flex-1 items-center gap-1.5 truncate pl-2.5 text-left font-mono"
                        >
                          <Globe className="h-3 w-3 shrink-0 text-signal" />
                          <span className="truncate">{p.tabTitle}</span>
                        </button>
                        {visiblePreviews.length > 1 && (
                          <button
                            type="button"
                            onClick={() => closePreviewTab(p.id)}
                            aria-label={`Close ${p.tabTitle}`}
                            className="mr-1 rounded p-0.5 text-fg-3 hover:text-fg"
                          >
                            <X className="h-3 w-3" />
                          </button>
                        )}
                      </div>
                    );
                  })}

                  {visiblePreviews.length < PREVIEW_PAGES.length && (
                    <button
                      type="button"
                      onClick={() => {
                        setOpenTabs(["root", "settings"]);
                        setActivePreview("settings");
                      }}
                      aria-label="New preview tab"
                      className="inline-flex h-6 w-6 items-center justify-center rounded-md text-fg-3 transition-colors hover:bg-hover hover:text-fg"
                    >
                      <Plus className="h-3.5 w-3.5" />
                    </button>
                  )}

                  <span className="ml-auto hidden font-mono text-[10.5px] text-fg-3 sm:inline">
                    ⌘T new · ⌘W close
                  </span>
                </div>

                {/* Real browser toolbar + address bar */}
                <div className="flex h-10 shrink-0 items-center gap-2 border-b border-rule bg-surface/60 px-3">
                  <div className="flex items-center gap-1 text-fg-3">
                    <button
                      type="button"
                      onClick={() => setActivePreview("root")}
                      aria-label="Back"
                      className="rounded p-1 hover:bg-hover hover:text-fg"
                    >
                      <ArrowLeft className="h-3.5 w-3.5" />
                    </button>
                    <button
                      type="button"
                      onClick={() => setActivePreview("settings")}
                      aria-label="Forward"
                      className="rounded p-1 hover:bg-hover hover:text-fg"
                    >
                      <ArrowRight className="h-3.5 w-3.5" />
                    </button>
                    <button
                      type="button"
                      onClick={() => {
                        setReloading(true);
                        window.setTimeout(() => setReloading(false), 320);
                      }}
                      aria-label="Reload preview"
                      className="rounded p-1 hover:bg-hover hover:text-fg"
                    >
                      <RotateCw className={`h-3.5 w-3.5 ${reloading ? "animate-spin text-signal" : ""}`} />
                    </button>
                  </div>

                  <div className="flex h-7 min-w-0 flex-1 items-center justify-between gap-2 rounded-md border border-rule bg-bg px-2.5 font-mono text-[11.5px]">
                    <span className="truncate text-fg-2">{currentPreview.url}</span>
                    <span className="hidden shrink-0 text-[10.5px] text-fg-3 md:inline">
                      {currentPreview.source}
                    </span>
                  </div>

                  <button
                    type="button"
                    onClick={() => selectMode("repo")}
                    title="Back to diff"
                    className="inline-flex h-7 items-center gap-1 rounded-md border border-rule px-2 font-mono text-[11px] text-fg-2 hover:bg-hover hover:text-fg"
                  >
                    <ExternalLink className="h-3 w-3" />
                    <span className="hidden sm:inline">Diff</span>
                  </button>
                </div>

                {/* Embedded deployed branch app preview */}
                <div className="flex min-h-0 flex-1 flex-col overflow-y-auto bg-[#0c0e14] p-5 sm:p-6">
                  <div className="mx-auto flex w-full max-w-2xl flex-1 flex-col rounded-xl border border-rule bg-surface overflow-hidden">
                    <div className="flex items-center justify-between border-b border-rule px-4 py-2.5">
                      <div className="flex items-center gap-4 text-[12.5px]">
                        <span className="font-mono font-semibold text-fg">query-cache</span>
                        <button
                          type="button"
                          onClick={() => setActivePreview("root")}
                          className={
                            currentPreview.id === "root"
                              ? "font-medium text-fg"
                              : "text-fg-3 hover:text-fg-2"
                          }
                        >
                          Overview
                        </button>
                        <button
                          type="button"
                          onClick={() => setActivePreview("settings")}
                          className={
                            currentPreview.id === "settings"
                              ? "font-medium text-fg"
                              : "text-fg-3 hover:text-fg-2"
                          }
                        >
                          Cache settings
                        </button>
                      </div>
                      <span className="rounded-full bg-add-bg px-2 py-0.5 font-mono text-[10.5px] text-add">
                        pr-412
                      </span>
                    </div>

                    <div className="flex-1 p-5">
                      {currentPreview.id === "settings" ? (
                        <div className="space-y-4">
                          <div>
                            <div className="text-[15px] font-semibold text-fg">Cache Refresh</div>
                            <p className="mt-1 text-[13px] text-fg-2">
                              Control how concurrent requests share in-flight refreshes on cache miss.
                            </p>
                          </div>

                          <div className="flex items-center justify-between gap-4 rounded-lg border border-rule bg-panel px-4 py-3.5">
                            <div>
                              <div className="text-[13.5px] font-medium text-fg">
                                Coalesce concurrent fetches
                              </div>
                              <div className="mt-0.5 text-[12px] text-fg-3">
                                Deduplicate identical cache misses until the first task completes.
                              </div>
                            </div>
                            <button
                              type="button"
                              role="switch"
                              aria-checked={previewCoalesceEnabled}
                              onClick={() => setPreviewCoalesceEnabled((v) => !v)}
                              className={`relative h-5 w-9 shrink-0 rounded-full transition-colors ${
                                previewCoalesceEnabled ? "bg-signal" : "bg-raised"
                              }`}
                            >
                              <span
                                className={`block h-4 w-4 rounded-full bg-visor transition-transform ${
                                  previewCoalesceEnabled ? "translate-x-4.5" : "translate-x-0.5"
                                }`}
                              />
                            </button>
                          </div>

                          <div className="grid grid-cols-2 gap-3 pt-1 font-mono text-[11.5px]">
                            <div className="rounded-lg border border-rule bg-bg/60 px-3.5 py-2.5">
                              <div className="text-fg-3">Concurrent misses</div>
                              <div className="mt-1 text-[14px] font-semibold text-fg">
                                {previewCoalesceEnabled ? "1 upstream load" : "4 upstream loads"}
                              </div>
                            </div>
                            <div className="rounded-lg border border-rule bg-bg/60 px-3.5 py-2.5">
                              <div className="text-fg-3">Cancellation cleanup</div>
                              <div className="mt-1 text-[14px] font-semibold text-add">
                                defer clear(key)
                              </div>
                            </div>
                          </div>
                        </div>
                      ) : (
                        <div className="space-y-4">
                          <div>
                            <div className="text-[15px] font-semibold text-fg">
                              acme/query-cache · Preview
                            </div>
                            <p className="mt-1 text-[13px] leading-relaxed text-fg-2">
                              Authenticated branch deployment running inside Review Ninja with persistent cookies—sign in once and jump straight to routes linked in the pull request description.
                            </p>
                          </div>
                          <div className="rounded-lg border border-rule bg-panel p-4">
                            <div className="font-mono text-[11px] text-fg-3">
                              Linked from PR #412 description
                            </div>
                            <div className="mt-2 flex items-center justify-between gap-3">
                              <span className="font-mono text-[12.5px] text-fg">/settings/cache</span>
                              <button
                                type="button"
                                onClick={() => setActivePreview("settings")}
                                className="font-mono text-[12px] text-signal hover:underline"
                              >
                                Open route →
                              </button>
                            </div>
                          </div>
                        </div>
                      )}
                    </div>
                  </div>
                </div>
              </div>
            )}
          </div>
        </div>
      </div>
    </div>
  );
}
