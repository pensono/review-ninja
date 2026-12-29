"use client";

import { keepPreviousData, useQueries, useQuery, useQueryClient } from "@tanstack/react-query";
import { Bot, Copy, FileText, MessageSquarePlus, Pin } from "lucide-react";
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode, type Ref } from "react";

import { CommitPicker, lastAgentTurnPreset, type ChangePreset } from "@/components/pull/commit-picker";
import type { DefinitionClickRequest } from "@/components/pull/definition-link";
import { DefinitionPopover } from "@/components/pull/definition-popover";
import { DiffView, type DiffViewHandle, type InitialPosition, type RevealTarget } from "@/components/pull/diff-view";
import { FileFrame, Placeholder, type ShownCommits } from "@/components/pull/file-pane";
import { FileTree, type TreeWords } from "@/components/pull/file-tree";
import { PreviewSlot } from "@/components/pull/preview-pool";
import { DiffControls, PageHeader } from "@/components/pull/pull-header";
import { SearchPanel, type SearchHit } from "@/components/pull/search-panel";
import { useGoToDefinition } from "@/components/pull/use-go-to-definition";
import { EMPTY_QUERY } from "@/components/query-input";
import { Resizer } from "@/components/resizer";
import { Button, IconButton, Spinner } from "@/components/ui";
import { api } from "@/lib/api";
import type { ViewMode } from "@/lib/diff/layout";
import { withRunComments } from "@/lib/diff/line-map";
import { key, mod, useCommands, type Command } from "@/lib/commands";
import { narrowed, rangeLabel, type CommitRange } from "@/lib/commits";
import type { ChangedFile, PullDetail, PullRef, ReviewThread } from "@/lib/github/types";
import type { PullActions } from "@/lib/pull-hooks";
import { useProvidePaletteFiles } from "@/lib/palette";
import { setPrefs, usePrefs, type Prefs } from "@/lib/prefs";
import { togglePinSession, useSessionPinned, visitSession } from "@/lib/saved-pulls";
import type { SearchQuery } from "@/lib/search";
import {
  prefetchSessionFile,
  prefetchSessionUnchangedFile,
  sessionDirectoryQuery,
  useSessionChanges,
  useSessionFileDiff,
  useSessionUnchangedFile,
  useSessions,
  useSlowStaging,
  useStage,
  warmSessionFiles,
} from "@/lib/session-hooks";
import {
  STAGED,
  UNSTAGED,
  selectedTurnRange,
  sessionShownFromParams,
  shownParams,
  turnRangeLabel,
  type CursorSession,
  type FileSide,
  type LocalChangeKind,
  type SessionChanges,
  type SessionFile,
  type SessionPreset,
  type SessionShown,
  type TurnRange,
} from "@/lib/sessions";
import { showToast } from "@/lib/toast";
import { buildTree, filesInTreeOrder, withUnchanged, type DirectoryEntry } from "@/lib/tree";
import { useDelayed } from "@/lib/use-delayed";
import { basename, cn, dirname, selectedText } from "@/lib/util";

const STAGED_WORDS: TreeWords = {
  done: "Staged",
  mark: "Stage",
  unmark: "Unstage",
  changedSince: "Changed since you staged it",
};

const NO_THREADS: readonly ReviewThread[] = [];
const NO_COUNTS: ReadonlyMap<string, number> = new Map();

export function SessionView({ id }: { id: string }) {
  const sessions = useSessions();
  const prefs = usePrefs();
  const session = sessions.data?.find((other) => other.id === id);

  useEffect(() => {
    if (session) document.title = `${session.name} · Grok Build`;
    return () => {
      document.title = "Review Ninja";
    };
  }, [session]);

  if (session?.folder) return <SessionWorkspace key={session.id} session={session} folder={session.folder} />;

  let message: ReactNode;
  if (sessions.error) {
    message = (
      <>
        <div className="text-[15px] font-semibold">Could not read Grok Build&apos;s sessions</div>
        <div className="max-w-md text-fg-2">{sessions.error.message}</div>
        <Button onClick={() => void sessions.refetch()}>Try again</Button>
      </>
    );
  } else if (!sessions.data) {
    message = <Spinner size={20} />;
  } else if (!session) {
    message = (
      <>
        <div className="text-[15px] font-semibold">This session is not pinned</div>
        <div className="max-w-md text-fg-2">Pin it in Grok Build&apos;s agents window to review its changes here.</div>
      </>
    );
  } else {
    message = (
      <div className="max-w-md text-fg-2">
        {session.id.startsWith("bc-")
          ? "This agent runs in the cloud, so its changes are not on this computer."
          : "This session has no folder, so it has no changes to review."}
      </div>
    );
  }
  return (
    <div className="flex h-full min-w-0 flex-col">
      <SessionHeader session={session ?? null} prefs={prefs} refreshing={false} folder={null} />
      <div className="flex flex-1 flex-col items-center justify-center gap-3 p-8 text-center">{message}</div>
    </div>
  );
}

function SessionHeader({
  session,
  prefs,
  refreshing,
  folder,
  children,
}: {
  session: CursorSession | null;
  prefs: Prefs;
  refreshing: boolean;
  /** The checkout's root, once known. */
  folder: string | null;
  children?: ReactNode;
}) {
  const syncing = useDelayed(refreshing);
  const pinned = useSessionPinned(session?.id ?? "");
  const where = [session?.project, session?.branch].filter(Boolean).join(" · ");
  return (
    <PageHeader
      prefs={prefs}
      title={
        <>
          <Bot size={14} className="shrink-0 text-fg-2" />
          <h1 className="selectable truncate text-sm font-semibold">{session?.name ?? "Grok Build session"}</h1>
          {session && (
            <button
              type="button"
              aria-label={pinned ? "Unpin (⇧P)" : "Pin (⇧P)"}
              title={pinned ? "Unpin (⇧P)" : "Pin (⇧P)"}
              aria-pressed={pinned}
              onClick={() => togglePinSession(session)}
              className={cn(
                "inline-flex size-5 shrink-0 items-center justify-center rounded hover:bg-hover",
                pinned ? "text-accent" : "text-fg-3 hover:text-fg",
              )}
            >
              <Pin size={12} fill={pinned ? "currentColor" : "none"} />
            </button>
          )}
          {syncing && <Spinner size={12} className="shrink-0" />}
        </>
      }
      subtitle={
        <>
          {where && <span className="shrink-0">{where}</span>}
          {where && folder && <span className="text-fg-3">·</span>}
          {folder && (
            <span className="selectable truncate font-mono" title={folder}>
              {folder}
            </span>
          )}
        </>
      }
    >
      {children}
    </PageHeader>
  );
}

interface Target {
  path: string | null;
  position: InitialPosition;
  /** Opened from repository search even though it is not in the current file list. */
  unchanged?: boolean;
}

function shownFromUrl(): SessionShown {
  return sessionShownFromParams(new URLSearchParams(window.location.search));
}

function SessionWorkspace({ session, folder }: { session: CursorSession; folder: string }) {
  const prefs = usePrefs();
  const pinned = useSessionPinned(session.id);
  const [shown, setShown] = useState<SessionShown>(shownFromUrl);
  const preset = "preset" in shown ? shown.preset : null;
  const changes = useSessionChanges(session.id, shown);
  const stage = useStage(session.id);
  const slowStaging = useSlowStaging(session.id);

  useEffect(() => {
    visitSession(session);
  }, [session]);
  const data = changes.data;
  const commits = useMemo(() => data?.commits ?? [], [data]);
  const turns = useMemo(() => data?.turns ?? [], [data]);
  const range = useMemo<CommitRange | null>(() => {
    if (!("from" in shown)) return null;
    const at = (oid: string) => commits.findIndex((commit) => commit.oid === oid);
    const from = at(shown.from);
    const to = at(shown.to);
    return from === -1 || to === -1 ? null : { from, to };
  }, [shown, commits]);
  const turnRange = useMemo(() => selectedTurnRange(shown, turns), [shown, turns]);
  const diffView = useRef<DiffViewHandle>(null);
  const filter = useRef<HTMLInputElement>(null);
  const [scrollMemory] = useState(() => new Map<string, number>());

  const files = useMemo(() => data?.files ?? [], [data]);
  const isUncommittedOnly =
    "preset" in shown
      ? shown.preset === "uncommitted"
      : "from" in shown
        ? shown.from === STAGED || shown.from === UNSTAGED
        : false;
  const localChangeMap = useMemo(() => {
    const map = new Map<string, LocalChangeKind>();
    if (isUncommittedOnly) return map;
    for (const file of files) {
      if (file.local) map.set(file.path, file.local);
    }
    return map;
  }, [files, isUncommittedOnly]);
  const byPath = useMemo(() => new Map(files.map((file) => [file.path, file])), [files]);
  const tree = useMemo(() => buildTree(files), [files]);
  const ordered = useMemo(() => filesInTreeOrder(tree), [tree]);
  const [unchangedDirs, setUnchangedDirs] = useState<ReadonlySet<string>>(() => new Set());
  const activeUnchangedDirs = useMemo(() => [...unchangedDirs], [unchangedDirs]);
  const headSide: FileSide = data?.head ?? "worktree";
  const dirQueries = useQueries({
    queries: activeUnchangedDirs.map((dir) => sessionDirectoryQuery(session.id, dir, headSide)),
  });
  const { displayTree, loadingDirs } = useMemo(() => {
    const entriesByDir = new Map<string, readonly DirectoryEntry[]>();
    const loading = new Set<string>();
    for (let i = 0; i < activeUnchangedDirs.length; i++) {
      const dir = activeUnchangedDirs[i];
      const q = dirQueries[i];
      if (q?.data) entriesByDir.set(dir, q.data);
      else if (q?.isPending) loading.add(dir);
    }
    return { displayTree: withUnchanged(tree, entriesByDir), loadingDirs: loading };
  }, [tree, activeUnchangedDirs, dirQueries]);

  const toggleUnchangedDir = useCallback((dirPath: string) => {
    setUnchangedDirs((current) => {
      const next = new Set(current);
      if (next.has(dirPath)) {
        next.delete(dirPath);
        const prefix = `${dirPath}/`;
        for (const candidate of next) {
          if (candidate.startsWith(prefix)) next.delete(candidate);
        }
      } else {
        next.add(dirPath);
      }
      return next;
    });
  }, []);

  const expandUnchangedDir = useCallback((dirPath: string) => {
    setUnchangedDirs((current) => {
      if (current.has(dirPath)) return current;
      const next = new Set(current);
      next.add(dirPath);
      return next;
    });
  }, []);

  const [target, setTarget] = useState<Target>(() => ({
    path: new URLSearchParams(window.location.search).get("file"),
    position: null,
  }));
  const client = useQueryClient();
  const [searchOpen, setSearchOpen] = useState(false);
  const [searchQuery, setSearchQuery] = useState<SearchQuery>(EMPTY_QUERY);
  const [searchFocus, setSearchFocus] = useState(0);
  const selectedIndex = ordered.findIndex((file) => file.path === target.path);
  const selectedFile = selectedIndex === -1 ? undefined : byPath.get(ordered[selectedIndex].path);

  // Load all session files' contents, diffs, sticky scopes, and syntax highlights once changes load.
  const stickyModel = prefs.stickySignatures ? prefs.stickyModel : null;
  useEffect(() => {
    if (!data) return;
    const all = ordered
      .map((file) => byPath.get(file.path))
      .filter((file): file is SessionFile => file !== undefined);
    return warmSessionFiles(client, session.id, data, all, stickyModel);
  }, [client, session.id, data, ordered, byPath, stickyModel]);

  // Load neighboring files ahead of time so stepping through files with J/K or clicks is instant.
  useEffect(() => {
    if (!data) return;
    for (const index of [selectedIndex + 1, selectedIndex + 2, selectedIndex - 1]) {
      if (index < 0 || index >= ordered.length) continue;
      const neighbor = byPath.get(ordered[index].path);
      if (neighbor) prefetchSessionFile(client, session.id, data, neighbor);
    }
  }, [client, session.id, data, ordered, selectedIndex, byPath]);

  // When the open file drops off the list, the one that takes its place opens (unless it was
  // explicitly opened from repository search as an unchanged file).
  const [lastIndex, setLastIndex] = useState(0);
  if (selectedIndex !== -1 && selectedIndex !== lastIndex) setLastIndex(selectedIndex);
  if (data && selectedIndex === -1 && ordered.length > 0 && !target.unchanged) {
    setTarget({ path: ordered[Math.min(lastIndex, ordered.length - 1)].path, position: null });
  }

  const open = useCallback(
    (path: string, position: InitialPosition = null, unchanged = false) => setTarget({ path, position, unchanged }),
    [],
  );

  const openSearch = useCallback(() => {
    const seed = selectedText();
    if (seed !== null) setSearchQuery((query) => ({ ...query, text: seed }));
    setSearchOpen(true);
    setSearchFocus((count) => count + 1);
  }, []);

  const openHit = useCallback(
    (hit: SearchHit) => {
      const position: RevealTarget = { line: hit.line, find: hit.find };
      // Search results come from the working tree; leave a historical commit range so line numbers match.
      const historical = data && data.head !== "worktree";
      if (historical) setShown({ preset: "all" });
      if (!historical && hit.path === target.path && diffView.current) {
        diffView.current.reveal(position);
      } else {
        open(hit.path, position, !byPath.has(hit.path));
      }
    },
    [data, target.path, byPath, open],
  );

  const definition = useGoToDefinition({
    sessionId: session.id,
    currentPath: target.path,
    onOpenHit: openHit,
  });

  useEffect(() => {
    const url = new URL(window.location.href);
    for (const name of ["file", "preset", "from", "to", "turnFrom", "turnTo"]) url.searchParams.delete(name);
    for (const [key, value] of Object.entries(shownParams(shown))) {
      if (key !== "preset" || value !== "uncommitted") url.searchParams.set(key, value);
    }
    if (target.path) url.searchParams.set("file", target.path);
    window.history.replaceState(null, "", url);
  }, [shown, target.path]);

  const choosePreset = useCallback((next: SessionPreset) => {
    setShown({ preset: next });
    setTarget((current) => (current.unchanged ? { path: null, position: null } : current));
  }, []);
  const showRange = useCallback(
    (next: CommitRange) => {
      setShown(
        narrowed(next, commits, data?.commitCount ?? 0)
          ? { from: commits[next.from].oid, to: commits[next.to].oid }
          : { preset: "all" },
      );
      setTarget((current) => (current.unchanged ? { path: null, position: null } : current));
    },
    [commits, data?.commitCount],
  );
  const showTurnRange = useCallback(
    (next: TurnRange) => {
      const first = turns[next.from];
      const last = turns[next.to];
      if (!first || !last) return;
      setShown({ turnFrom: first.id, turnTo: last.id });
      setTarget((current) => (current.unchanged ? { path: null, position: null } : current));
    },
    [turns],
  );
  const switchMode = useCallback(() => {
    setShown({ preset: preset === "all" ? "uncommitted" : "all" });
    setTarget((current) => (current.unchanged ? { path: null, position: null } : current));
  }, [preset]);

  const stepFile = useCallback(
    (direction: 1 | -1, position: InitialPosition = null): boolean => {
      const next = selectedIndex === -1 ? (direction === 1 ? 0 : -1) : selectedIndex + direction;
      if (next < 0 || next >= ordered.length) return false;
      open(ordered[next].path, position);
      return true;
    },
    [selectedIndex, ordered, open],
  );

  const stepChange = useCallback((direction: 1 | -1) => {
    diffView.current?.goToChange(direction);
  }, []);

  const toggleStaged = useCallback(
    (file: SessionFile, advance = true) => {
      const staging = file.viewed !== "VIEWED";
      stage([file], staging).catch(() => {});
      // Staging the open file means "done here": move to the next one still to review.
      if (advance && staging && file.path === target.path) {
        const next = ordered.slice(selectedIndex + 1).find((other) => other.viewed !== "VIEWED");
        if (next) open(next.path);
      }
    },
    [stage, target.path, ordered, selectedIndex, open],
  );

  const [sessionTabState, setSessionTabState] = useState<{ id: string; tab: "changes" | "preview" }>({
    id: session.id,
    tab: "changes",
  });
  const sessionTab = sessionTabState.id === session.id ? sessionTabState.tab : "changes";
  const setSessionTab = useCallback(
    (tab: "changes" | "preview") => setSessionTabState({ id: session.id, tab }),
    [session.id],
  );
  const effectiveFolder = data?.folder ?? folder;
  const effectiveBranch = data?.branch ?? session.branch ?? null;
  const effectiveRepos = useMemo(() => session.repos ?? [], [session.repos]);
  const portlessQuery = useQuery({
    queryKey: ["portless", "session", session.id, effectiveFolder, ...effectiveRepos, effectiveBranch],
    queryFn: () =>
      api.portlessPages({
        folder: effectiveFolder,
        repos: effectiveRepos,
        branch: effectiveBranch,
      }),
    enabled: Boolean(effectiveFolder || (effectiveRepos.length > 0 && effectiveBranch)),
    placeholderData: keepPreviousData,
    refetchInterval: 5000,
    refetchIntervalInBackground: false,
    staleTime: 2000,
    retry: false,
  });
  const portlessPages = portlessQuery.data?.pages ?? [];
  const hasPreview = portlessPages.length > 0;
  const showingPreview = hasPreview && sessionTab === "preview";

  const commands = useMemo<Command[]>(
    () => [
      {
        id: "search.repo",
        title: "Search in repository",
        group: "Navigate",
        shortcut: mod("f", true),
        run: openSearch,
      },
      {
        id: "search.panel",
        title: searchOpen ? "Hide search" : "Show search",
        group: "View",
        shortcut: mod("j"),
        run: () => (searchOpen ? setSearchOpen(false) : openSearch()),
      },
      {
        id: "find",
        title: "Find in file",
        group: "Navigate",
        shortcut: mod("f"),
        run: () => diffView.current?.openFind(selectedText()),
      },
      {
        id: "find.next",
        title: "Next match",
        group: "Navigate",
        shortcut: mod("g"),
        hidden: true,
        run: () => diffView.current?.findNext(1),
      },
      {
        id: "find.previous",
        title: "Previous match",
        group: "Navigate",
        shortcut: mod("g", true),
        hidden: true,
        run: () => diffView.current?.findNext(-1),
      },
      { id: "file.next", title: "Next file", group: "Navigate", shortcut: key("j"), run: () => stepFile(1) },
      { id: "file.previous", title: "Previous file", group: "Navigate", shortcut: key("k"), run: () => stepFile(-1) },
      {
        id: "change.next",
        title: "Next change",
        group: "Navigate",
        shortcut: key("z"),
        extraShortcuts: [key(",")],
        run: () => stepChange(1),
      },
      {
        id: "change.previous",
        title: "Previous change",
        group: "Navigate",
        shortcut: { key: "z", shift: true },
        run: () => stepChange(-1),
      },
      {
        id: "session.mode",
        title: preset === "all" ? "Show uncommitted changes" : "Show the whole branch",
        group: "Navigate",
        shortcut: key("g"),
        run: switchMode,
      },
      {
        id: "file.filter",
        title: "Filter files",
        group: "Navigate",
        shortcut: key("f"),
        run: () => filter.current?.focus(),
      },
      {
        id: "file.stage",
        title: "Toggle staged, then go to the next unstaged file",
        group: "Review",
        shortcut: key("v"),
        extraShortcuts: [key(".")],
        run: () => selectedFile && toggleStaged(selectedFile),
      },
      {
        id: "file.stage.stay",
        title: "Toggle staged",
        group: "Review",
        shortcut: key(" "),
        run: () => selectedFile && toggleStaged(selectedFile, false),
      },
      ...(session.canSend
        ? [
            {
              id: "comment",
              title: "Send selected lines to Grok Build",
              group: "Review",
              shortcut: key("c"),
              run: () => {
                if (!diffView.current?.commentOnSelection()) diffView.current?.commentOnFile();
              },
            },
          ]
        : []),
      {
        id: "view.split",
        title: prefs.viewMode === "split" ? "Switch to unified view" : "Switch to split view",
        group: "View",
        shortcut: key("s"),
        run: () => setPrefs({ viewMode: prefs.viewMode === "split" ? "unified" : "split" }),
      },
      {
        id: "view.collapse",
        title: prefs.collapseUnchanged ? "Show whole files" : "Show changes only",
        group: "View",
        shortcut: key("e"),
        run: () => setPrefs({ collapseUnchanged: !prefs.collapseUnchanged }),
      },
      {
        id: "view.wrap",
        title: prefs.wrapLines ? "Stop wrapping lines" : "Wrap long lines",
        group: "View",
        shortcut: key("w"),
        run: () => setPrefs({ wrapLines: !prefs.wrapLines }),
      },
      ...(hasPreview
        ? [
            {
              id: "session.preview",
              title: showingPreview ? "Show changes" : "Show preview",
              group: "Navigate" as const,
              shortcut: key("b"),
              run: () => setSessionTab(showingPreview ? "changes" : "preview"),
            },
          ]
        : []),
      {
        id: "session.pin",
        title: pinned ? "Unpin session" : "Pin session",
        group: "Navigate",
        shortcut: { key: "p", shift: true },
        run: () => togglePinSession(session),
      },
      {
        id: "escape",
        title: "Clear selection",
        group: "Review",
        shortcut: { key: "escape" },
        hidden: true,
        run: () => diffView.current?.clearSelection(),
      },
    ],
    [
      stepFile,
      stepChange,
      preset,
      switchMode,
      selectedFile,
      toggleStaged,
      prefs,
      pinned,
      session,
      openSearch,
      searchOpen,
      hasPreview,
      showingPreview,
      setSessionTab,
    ],
  );
  useCommands(commands);

  const paletteFiles = useMemo(() => ({ files: ordered, open: (path: string) => open(path) }), [ordered, open]);
  useProvidePaletteFiles(paletteFiles);

  const note = data?.truncated ? `Showing the first ${data.files.length} files.` : null;

  let pane: ReactNode;
  if (!data && changes.error) {
    pane = (
      <div className="flex h-full flex-col items-center justify-center gap-3 p-8 text-center text-fg-2">
        <div>{changes.error.message}</div>
        <Button onClick={() => void changes.refetch()}>Try again</Button>
      </div>
    );
  } else if (!data) {
    pane = (
      <div className="flex h-full items-center justify-center">
        <Spinner size={18} />
      </div>
    );
  } else if (selectedFile) {
    const shownBanner: ShownCommits | null = turnRange
      ? { label: turnRangeLabel(turns, turnRange), onShowAll: () => choosePreset("all") }
      : range
        ? { label: rangeLabel(commits, range), onShowAll: () => choosePreset("all") }
        : null;
    const paneKey = turnRange
      ? `turn:${turns[turnRange.from].id}..${turns[turnRange.to].id}`
      : (preset ?? `${range?.from}..${range?.to}`);
    pane = (
      <LocalFilePane
        // Each file gets a fresh pane: selection and scroll must not leak between files.
        key={`${paneKey}:${selectedFile.path}`}
        id={session.id}
        changes={data}
        commits={shownBanner}
        file={selectedFile}
        cursorSession={session.canSend ? session : null}
        viewMode={prefs.viewMode}
        wrap={prefs.wrapLines}
        collapseUnchanged={prefs.collapseUnchanged}
        diffRef={diffView}
        initialPosition={target.position}
        scrollMemory={scrollMemory}
        doneLabel="Staged"
        doneTitle="Stage (V / .)"
        onToggleDone={() => toggleStaged(selectedFile)}
        slow={slowStaging(selectedFile)}
        onNavigateChange={stepChange}
        onCommentOnFile={() => diffView.current?.commentOnFile()}
        onGoToDefinition={definition.handleGoToDefinition}
      />
    );
  } else if (target.path && target.unchanged) {
    pane = (
      <LocalUnchangedFilePane
        key={`unchanged:${target.path}`}
        id={session.id}
        path={target.path}
        side={headSide}
        cursorSession={session.canSend ? session : null}
        wrap={prefs.wrapLines}
        diffRef={diffView}
        initialPosition={target.position}
        scrollMemory={scrollMemory}
        onCommentOnFile={() => diffView.current?.commentOnFile()}
        onGoToDefinition={definition.handleGoToDefinition}
      />
    );
  } else if (files.length === 0) {
    pane = (
      <Placeholder>{nothingShown(shown, data)}</Placeholder>
    );
  }

  return (
    <div className="flex h-full min-w-0 flex-col">
      <SessionHeader session={session} prefs={prefs} refreshing={changes.isFetching} folder={data?.folder ?? folder}>
        {hasPreview && (
          <>
            <div className="flex rounded-md bg-active p-0.5" role="group" aria-label="Show">
              {(
                [
                  { id: "changes", label: "Changes" },
                  { id: "preview", label: "Preview" },
                ] as const
              ).map(({ id, label }) => (
                <button
                  key={id}
                  type="button"
                  aria-pressed={(showingPreview ? "preview" : "changes") === id}
                  onClick={() => setSessionTab(id)}
                  className={cn(
                    "flex h-6 items-center gap-1.5 rounded px-2.5 text-xs font-medium",
                    (showingPreview ? "preview" : "changes") === id
                      ? "bg-raised text-fg shadow-[0_1px_2px_rgb(0_0_0/0.12)]"
                      : "text-fg-2 hover:text-fg",
                  )}
                >
                  {label}
                </button>
              ))}
            </div>
            <div className="mx-1.5 h-4 w-px bg-line" />
          </>
        )}
        {!showingPreview && <DiffControls prefs={prefs} />}
      </SessionHeader>
      <div className="flex min-h-0 flex-1">
        {!showingPreview && (
          <>
            <div style={{ width: prefs.treeWidth }} className="shrink-0">
              <FileTree
                files={files}
                words={STAGED_WORDS}
                note={note}
                header={
                  <CommitPicker
                    presets={sessionPresets(data ?? null, turns.length > 0 || preset === "last-agent-turn")}
                    preset={preset === "uncommitted" ? null : preset}
                    onPreset={choosePreset}
                    commits={commits}
                    total={data?.commitCount ?? 0}
                    range={range}
                    onChange={showRange}
                    unpushedFrom={data?.unpushedFrom ?? null}
                    pushedLabel="Pushed"
                    uncommittedCounts={
                      data
                        ? {
                            total: data.uncommittedCount,
                            staged: data.stagedCount,
                            unstaged: data.unstagedCount,
                          }
                        : null
                    }
                    uncommittedSelected={preset === "uncommitted"}
                    onSelectUncommitted={() => choosePreset("uncommitted")}
                    turns={turns}
                    unpushedTurnsFrom={data?.unpushedTurnsFrom}
                    turnRange={turnRange}
                    onTurnRange={showTurnRange}
                  />
                }
                tree={displayTree}
                selected={target.path ?? ""}
                openThreads={NO_COUNTS}
                localChanges={localChangeMap}
                filterRef={filter}
                unchangedDirs={unchangedDirs}
                loadingDirs={loadingDirs}
                onToggleUnchangedDir={toggleUnchangedDir}
                onExpandUnchangedDir={expandUnchangedDir}
                onSelect={(path) => open(path, null, !byPath.has(path))}
                onToggleViewed={(file: ChangedFile) => {
                  const found = byPath.get(file.path);
                  if (found) toggleStaged(found, false);
                }}
                isSlow={(file: ChangedFile) => {
                  const found = byPath.get(file.path);
                  return found ? slowStaging(found) : false;
                }}
                onHover={(file: ChangedFile) => {
                  if (!data) return;
                  if (file.status === "unchanged") {
                    prefetchSessionUnchangedFile(client, session.id, file.path, data.head);
                    return;
                  }
                  const found = byPath.get(file.path);
                  if (found) prefetchSessionFile(client, session.id, data, found);
                }}
              />
            </div>
            <Resizer width={prefs.treeWidth} min={180} max={520} onResize={(treeWidth) => setPrefs({ treeWidth })} />
          </>
        )}
        <div className="relative min-w-0 flex-1">
          {hasPreview && (
            <PreviewSlot
              slotKey={`session:${session.id}`}
              pages={portlessPages}
              initial={null}
              visible={showingPreview}
              sessionId={effectiveFolder ? session.id : null}
            />
          )}
          {showingPreview ? null : pane}
        </div>
      </div>
      {searchOpen && (
        <>
          <Resizer
            pane="below"
            width={prefs.searchPanelHeight}
            min={120}
            max={Math.max(200, window.innerHeight - 220)}
            onResize={(searchPanelHeight) => setPrefs({ searchPanelHeight })}
          />
          <div style={{ height: prefs.searchPanelHeight }} className="shrink-0">
            <SearchPanel
              sessionId={session.id}
              sessionLabel={session.project ?? session.name}
              query={searchQuery}
              onQueryChange={setSearchQuery}
              focusRequest={searchFocus}
              context={prefs.searchContext}
              changed={byPath}
              onOpen={openHit}
              onClose={() => setSearchOpen(false)}
            />
          </div>
        </>
      )}
      {definition.picker && (
        <DefinitionPopover
          picker={definition.picker}
          onSelect={definition.jumpTo}
          onClose={definition.closePicker}
        />
      )}
    </div>
  );
}

function nothingShown(shown: SessionShown, changes: SessionChanges): string {
  if ("preset" in shown) {
    if (shown.preset === "uncommitted") return "Nothing is uncommitted.";
    if (shown.preset === "last-agent-turn") return "No agent turn with file changes.";
    return `Nothing has changed${changes.baseName ? ` since this branch left ${changes.baseName}` : ""}.`;
  }
  if ("turnFrom" in shown) {
    return shown.turnFrom === shown.turnTo ? "This turn changes no files." : "These turns change no files.";
  }
  if (shown.from === UNSTAGED) return "Nothing is left unstaged.";
  if (shown.from === STAGED && shown.to === STAGED) return "Nothing is staged.";
  return "Nothing changed in these commits.";
}

function sessionPresets(changes: SessionChanges | null, hasTurns: boolean): ChangePreset<SessionPreset>[] {
  const since = changes?.baseName ? `since it left ${changes.baseName}` : "since its first commit";
  return [
    { id: "all", label: "All Changes", title: `Everything on the branch ${since}` },
    ...(hasTurns ? [lastAgentTurnPreset] : []),
  ];
}

/** A file of a session's changes, read from its checkout. Replies go to Cursor when a session is provided. */
export function LocalFilePane({
  id,
  changes,
  file,
  commits,
  threads = NO_THREADS,
  pull,
  actions,
  cursorSession,
  pullRef,
  viewMode,
  wrap,
  collapseUnchanged,
  diffRef,
  initialPosition,
  scrollMemory,
  doneLabel,
  doneTitle,
  onToggleDone,
  slow,
  onNavigateChange,
  onCommentOnFile,
  onGoToDefinition,
}: {
  id: string;
  changes: SessionChanges;
  file: SessionFile;
  /** Null for a preset. */
  commits: (ShownCommits & { note?: string }) | null;
  threads?: readonly ReviewThread[];
  pull?: PullDetail;
  actions?: PullActions;
  cursorSession?: CursorSession | null;
  pullRef?: PullRef;
  viewMode: ViewMode;
  wrap: boolean;
  collapseUnchanged: boolean;
  diffRef: Ref<DiffViewHandle>;
  initialPosition: InitialPosition;
  scrollMemory: Map<string, number>;
  doneLabel: string;
  doneTitle: string;
  onToggleDone?: () => void;
  slow?: boolean;
  onNavigateChange: (direction: 1 | -1) => void;
  onCommentOnFile?: () => void;
  onGoToDefinition?: (request: DefinitionClickRequest) => void;
}) {
  const state = useSessionFileDiff(id, changes, file);
  const diff = useMemo(
    () => (state.status === "ready" ? (pull ? withRunComments(state.diff, null) : state.diff) : null),
    [state, pull],
  );
  return (
    <FileFrame
      file={file}
      state={state}
      doneLabel={doneLabel}
      doneTitle={doneTitle}
      onToggleDone={onToggleDone}
      slow={slow}
      commits={commits}
      onNavigateChange={onNavigateChange}
      tools={
        cursorSession && onCommentOnFile ? (
          <IconButton
            label="Send reply on this file to Grok Build"
            onClick={onCommentOnFile}
            disabled={state.status !== "ready"}
          >
            <MessageSquarePlus size={14} />
          </IconButton>
        ) : undefined
      }
    >
      {state.status === "ready" && diff && (
        <DiffView
          ref={diffRef}
          path={file.path}
          diff={diff}
          isPreview={Boolean(state.preview)}
          threads={threads}
          pull={pull}
          pullRef={pullRef}
          actions={actions}
          run={pull ? null : undefined}
          cursorSession={cursorSession}
          mode={viewMode}
          wrap={wrap}
          collapseUnchanged={collapseUnchanged}
          initialPosition={initialPosition}
          scrollMemory={scrollMemory}
          onGoToDefinition={onGoToDefinition}
        />
      )}
    </FileFrame>
  );
}

const UNAVAILABLE = {
  binary: "This is a binary file.",
  "too-large": "This file is too large to display.",
  missing: "This file could not be found.",
} as const;

/** A file in the local checkout not changed in the current view, opened from search results or the file tree. */
export function LocalUnchangedFilePane({
  id,
  path,
  side = "worktree",
  cursorSession,
  wrap,
  diffRef,
  initialPosition,
  scrollMemory,
  onCommentOnFile,
  onGoToDefinition,
}: {
  id: string;
  path: string;
  side?: FileSide;
  cursorSession?: CursorSession | null;
  wrap: boolean;
  diffRef: Ref<DiffViewHandle>;
  initialPosition: InitialPosition;
  scrollMemory: Map<string, number>;
  onCommentOnFile?: () => void;
  onGoToDefinition?: (request: DefinitionClickRequest) => void;
}) {
  const state = useSessionUnchangedFile(id, path, side);
  const directory = dirname(path);

  return (
    <div className="flex h-full min-w-0 flex-col">
      <div className="flex h-10 shrink-0 items-center gap-2 border-b border-line bg-bg pr-2 pl-3">
        <FileText size={13} className="shrink-0 text-fg-3" />
        <span className="selectable flex min-w-0 font-mono text-xs" title={path}>
          {directory && <span className="truncate text-fg-3">{directory}/</span>}
          <span className="shrink-0 font-semibold">{basename(path)}</span>
        </span>
        <span className="shrink-0 text-[11px] text-fg-3">Not changed in this view</span>
        <div className="ml-auto flex shrink-0 items-center gap-1">
          {cursorSession && onCommentOnFile && (
            <IconButton
              label="Send reply on this file to Grok Build"
              onClick={onCommentOnFile}
              disabled={state.status !== "ready"}
            >
              <MessageSquarePlus size={14} />
            </IconButton>
          )}
          <IconButton
            label="Copy path"
            onClick={() => {
              void navigator.clipboard.writeText(path);
              showToast("Path copied");
            }}
          >
            <Copy size={14} />
          </IconButton>
        </div>
      </div>
      {state.status === "loading" && (
        <div className="flex flex-1 items-center justify-center">
          <Spinner size={18} />
        </div>
      )}
      {state.status === "unavailable" && <Placeholder>{UNAVAILABLE[state.reason]}</Placeholder>}
      {state.status === "error" && <Placeholder>Could not load this file: {state.message}</Placeholder>}
      {state.status === "ready" && state.diff.rows.length === 0 && <Placeholder>This file is empty.</Placeholder>}
      {state.status === "ready" && state.diff.rows.length > 0 && (
        <DiffView
          ref={diffRef}
          path={path}
          diff={state.diff}
          threads={NO_THREADS}
          cursorSession={cursorSession}
          mode="unified"
          wrap={wrap}
          collapseUnchanged={false}
          initialPosition={initialPosition}
          scrollMemory={scrollMemory}
          onGoToDefinition={onGoToDefinition}
        />
      )}
    </div>
  );
}
