"use client";

import { keepPreviousData, useQueries, useQuery, useQueryClient } from "@tanstack/react-query";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";

import { EMPTY_QUERY } from "@/components/query-input";
import { Resizer } from "@/components/resizer";
import { Button, Spinner, type MenuItem } from "@/components/ui";
import { api, ApiFailure } from "@/lib/api";
import { key, mod, useCommands, type Command } from "@/lib/commands";
import {
  narrowed,
  parseRange,
  pendingCommits,
  pendingRun,
  rangeLabel,
  rangeOf,
  rangeParam,
  rangeRevision,
  rangeSince,
  type CommitRange,
} from "@/lib/commits";
import { runLines, type RunLines } from "@/lib/diff/line-map";
import { headerAction, mergeButton, showsMergeInPopover, stateActions } from "@/lib/github/merge";
import { combinePreviewPages } from "@/lib/github/previews";
import type { ChangedFile, PullCommit, PullDetail, PullRef, ReviewThread } from "@/lib/github/types";
import { useProvidePaletteFiles } from "@/lib/palette";
import { setPrefs, usePrefs } from "@/lib/prefs";
import {
  directoryQueryOptions,
  prefetchFile,
  prefetchUnchangedFile,
  pullRevision,
  useCompare,
  useMergeOptions,
  usePull,
  usePullActions,
  usePullStateChange,
  useWatchPull,
  warmPullFiles,
} from "@/lib/pull-hooks";
import { previewPool } from "@/lib/preview-cache";
import { previewTabs, pullPlace, rememberPlace } from "@/lib/pull-places";
import { prewarmReviewerCandidates } from "@/lib/reviewer-candidates-cache";
import { togglePin, usePinned, visitPull } from "@/lib/saved-pulls";
import type { SearchQuery } from "@/lib/search";
import {
  prefetchSessionFile,
  prefetchSessionUnchangedFile,
  sessionDirectoryQuery,
  useSessionChanges,
  useSessionForPull,
  useSessions,
  useSlowStaging,
  useStage,
  warmSessionFiles,
} from "@/lib/session-hooks";
import {
  STAGED,
  UNSTAGED,
  isLocalChange,
  isTurnSelection,
  selectedTurnRange,
  sessionForPull,
  sessionShownFromParams,
  shownParams,
  turnRangeLabel,
  type LocalChangeKind,
  type SessionFile,
  type SessionShown,
  type TurnRange,
  type TurnSelection,
} from "@/lib/sessions";
import { showToast } from "@/lib/toast";
import { buildTree, filesInTreeOrder, withUnchanged, type DirectoryEntry } from "@/lib/tree";
import { selectedText } from "@/lib/util";

import { LocalFilePane, LocalUnchangedFilePane } from "../session/session-view";

import { CommentsView, type CommentsHandle, type CommentsPlace } from "./comments";
import { CommitPicker, pullPresets, type PullPreset } from "./commit-picker";
import { DefinitionPopover } from "./definition-popover";
import type { DiffViewHandle, InitialPosition, RevealTarget } from "./diff-view";
import { useGoToDefinition } from "./use-go-to-definition";
import { FilePane, UnchangedFilePane, type ShownCommits } from "./file-pane";
import { FileTree, type TreeWords } from "./file-tree";
import { MentionProvider } from "./mention-textarea";
import { MergePopover, type MergeActivity } from "./merge-popover";
import { Overview } from "./overview";
import { PreviewCommentControl } from "./preview-comment";
import { PreviewSlot, previewKey } from "./preview-pool";
import { PullHeader, type PullTab } from "./pull-header";
import { ReviewPopover } from "./review-popover";
import { SearchPanel, type SearchHit } from "./search-panel";

const STAGED_WORDS: TreeWords = {
  done: "Staged",
  mark: "Stage",
  unmark: "Unstage",
  changedSince: "Changed since you staged it",
};

function reviewCommandTitle(pull: PullDetail): string {
  const action = headerAction(pull);
  if (action.type === "merge") return "Merge…";
  if (action.type === "approved") return "Review again…";
  return pull.viewerHasReviewed ? "Update review…" : "Submit review…";
}

export function PullView({ pullRef }: { pullRef: PullRef }) {
  const query = usePull(pullRef);

  useEffect(() => {
    if (query.data) {
      document.title = `${query.data.title} · ${pullRef.owner}/${pullRef.repo}#${pullRef.number}`;
    }
    return () => {
      document.title = "Review Ninja";
    };
  }, [query.data, pullRef]);

  useEffect(() => {
    if (query.data && !query.data.isPartial) visitPull(query.data);
  }, [query.data]);

  if (query.error && (!query.data || query.data.isPartial)) {
    const status = query.error instanceof ApiFailure ? query.error.status : 0;
    return (
      <div className="flex h-full flex-col items-center justify-center gap-3 p-8 text-center">
        <div className="text-[15px] font-semibold">
          {status === 404 ? "Pull request not found" : "Could not load this pull request"}
        </div>
        <div className="max-w-md text-fg-2">
          {status === 404
            ? `${pullRef.owner}/${pullRef.repo}#${pullRef.number} does not exist, or your token cannot see it.`
            : query.error.message}
        </div>
        <Button onClick={() => void query.refetch()}>Try again</Button>
      </div>
    );
  }

  if (query.data) {
    return (
      <PullWorkspace
        // A different pull request starts from a clean slate.
        key={query.data.id}
        pullRef={pullRef}
        pull={query.data}
        refreshing={query.isFetching}
      />
    );
  }

  return (
    <div className="flex h-full items-center justify-center">
      <Spinner size={20} />
    </div>
  );
}

/** What the viewer pane should scroll to when it opens a file. */
type Position = InitialPosition;

/** Stand in for a path while the overview, the comments or the preview is showing. */
const OVERVIEW = "::overview";
const COMMENTS = "::comments";
const PREVIEW = "::preview";

function tabOf(path: string): PullTab {
  if (path === OVERVIEW) return "overview";
  if (path === COMMENTS) return "comments";
  return path === PREVIEW ? "preview" : "changes";
}

interface Target {
  /** A changed file, any other file of the repository, the overview, or the preview. */
  path: string;
  position: Position;
}

/** Where the pull request opens: at the place in the URL, or else where the viewer last was. */
function initialPlace(
  pullRef: PullRef,
  pull: PullDetail,
): {
  path: string;
  lastFile: string | null;
  commits: string | null;
  turns: TurnSelection | null;
  wantsPreview: boolean;
} {
  if (pull.isPartial) {
    return { path: OVERVIEW, lastFile: null, commits: null, turns: null, wantsPreview: false };
  }
  const params = new URLSearchParams(window.location.search);
  const hasPreview = pull.previewPages.length > 0;
  const shown = sessionShownFromParams(params);
  const turns = isTurnSelection(shown) ? shown : null;
  if (params.has("file") || params.has("view") || params.has("commits") || turns) {
    const file = params.get("file") || null;
    const view = params.get("view");
    const path = view === "preview" && hasPreview ? PREVIEW : view === "comments" ? COMMENTS : (file ?? OVERVIEW);
    return {
      path,
      lastFile: file,
      commits: turns ? null : params.get("commits"),
      turns,
      wantsPreview: view === "preview" && !hasPreview,
    };
  }
  const place = pullPlace(pullRef);
  if (!place) return { path: OVERVIEW, lastFile: null, commits: null, turns: null, wantsPreview: false };
  const file = place.file && (place.commits || pull.files.some((f) => f.path === place.file)) ? place.file : null;
  let path = OVERVIEW;
  if (place.tab === "preview" && hasPreview) path = PREVIEW;
  else if (place.tab === "comments") path = COMMENTS;
  else if (place.tab === "changes" && file) path = file;
  return {
    path,
    lastFile: file,
    commits: place.commits,
    turns: null,
    wantsPreview: place.tab === "preview" && !hasPreview,
  };
}

function PullWorkspace({
  pullRef,
  pull,
  refreshing,
}: {
  pullRef: PullRef;
  pull: PullDetail;
  refreshing: boolean;
}) {
  const prefs = usePrefs();
  const client = useQueryClient();
  const actions = usePullActions(pullRef);
  const pinned = usePinned(pull.id);
  const partial = Boolean(pull.isPartial);
  const mergeOptions = useMergeOptions(pullRef, !partial && showsMergeInPopover(pull));
  useWatchPull(pullRef, partial ? "" : pull.headRefOid);

  const [initial] = useState(() => initialPlace(pullRef, pull));
  const [target, setTarget] = useState<Target>({ path: initial.path, position: null });
  const [wasPartial, setWasPartial] = useState(partial);
  const [reviewing, setReviewing] = useState(false);
  const [reviewSummary, setReviewSummary] = useState("");
  const [searchOpen, setSearchOpen] = useState(false);
  const [searchQuery, setSearchQuery] = useState<SearchQuery>(EMPTY_QUERY);
  const [searchFocus, setSearchFocus] = useState(0);
  const [statusOpen, setStatusOpen] = useState<string | null>(null);
  const diffView = useRef<DiffViewHandle>(null);
  const commentsView = useRef<CommentsHandle>(null);
  const [commentsPlace, setCommentsPlace] = useState<CommentsPlace>({ filter: null, selected: null });
  const [mergeActivity, setMergeActivity] = useState<MergeActivity | null>(null);
  const startMergeActivity = useCallback((activity: MergeActivity, run: () => Promise<void>) => {
    setMergeActivity(activity);
    void run()
      .catch(() => {})
      .finally(() => setMergeActivity(null));
  }, []);
  const filter = useRef<HTMLInputElement>(null);
  const [scrollMemory] = useState(() => new Map<string, number>());

  // The run of commits whose changes are shown, as its URL parameter; null for the whole pull request.
  const [commitsParam, setCommitsParam] = useState(initial.commits);
  const [turnShown, setTurnShown] = useState(initial.turns);
  // While only unreviewed files are listed: those that were when that was chosen, so a file marked viewed on
  // the way stays, checked, and reads as done.
  const [unreviewed, setUnreviewed] = useState<ReadonlySet<string> | null>(null);
  // True when the reviewer explicitly chose `Pushed Commits` (only commits pushed to GitHub).
  const [prCommitsOnly, setPrCommitsOnly] = useState(false);

  // A Cursor session at work on the branch may have changes on this computer that GitHub doesn't have yet. They
  // are listed after the pull request's commits, and a run reaching into them is read from the session's checkout.
  const sessions = useSessions();
  const sessionId = useSessionForPull(pull);
  const cursorSession = useMemo(() => {
    if (!pull.viewerDidAuthor || pull.state !== "OPEN" || !sessions.data) return null;
    const match =
      (sessionId ? sessions.data.find((other) => other.id === sessionId) : undefined) ??
      sessionForPull(pull, sessions.data) ??
      null;
    return match?.canSend ? match : null;
  }, [pull, sessionId, sessions.data]);
  const [wantsAllLocal, setWantsAllLocal] = useState(false);
  const activeTurns = sessionId ? turnShown : null;
  const followsLastTurn = activeTurns !== null && "preset" in activeTurns;
  const pendingRangeShown = sessionId === null ? null : pendingRun(commitsParam, pull.commits);
  const pendingShown: SessionShown | null =
    activeTurns ??
    pendingRangeShown ??
    (sessionId && wantsAllLocal && !commitsParam && !unreviewed && !prCommitsOnly ? ALL_LOCAL : null);
  const showsUncommitted = Boolean(
    sessionId &&
      pendingShown &&
      ("preset" in pendingShown
        ? pendingShown.preset === "uncommitted"
        : "from" in pendingShown
          ? pendingShown.to === STAGED || pendingShown.to === UNSTAGED
          : false),
  );
  const local = useSessionChanges(sessionId ?? "", pendingShown ?? UNCOMMITTED, Boolean(sessionId), pull.headRefOid);
  const stage = useStage(sessionId ?? "");
  const slowStaging = useSlowStaging(sessionId ?? "");
  const pending = useMemo(
    () => (sessionId && local.data ? pendingCommits(pull.headRefOid, local.data.commits) : null),
    [sessionId, local.data, pull.headRefOid],
  );
  const turns = useMemo(() => (sessionId && local.data?.turns ? local.data.turns : []), [sessionId, local.data]);
  const turnRange = useMemo(() => selectedTurnRange(activeTurns, turns), [activeTurns, turns]);
  const hasLocalPendingChanges = Boolean(
    pending &&
      local.data &&
      (pending.some((commit) => !isLocalChange(commit.oid)) || local.data.uncommittedCount > 0),
  );
  if (wantsAllLocal !== hasLocalPendingChanges) {
    setWantsAllLocal(hasLocalPendingChanges);
  }
  const commits = useMemo(() => (pending ? [...pull.commits, ...pending] : pull.commits), [pull.commits, pending]);
  const pendingLoading =
    pendingShown !== null && !local.error && (sessionId === undefined || !local.data || local.isPlaceholderData);

  const range = useMemo(() => {
    if (activeTurns) return null;
    const parsed = parseRange(commitsParam, commits);
    if (parsed && parsed.to >= pull.commits.length) return parsed;
    const shown = narrowed(parsed, pull.commits, pull.commitCount);
    return shown && rangeRevision(pull.commits, shown) ? shown : null;
  }, [activeTurns, commitsParam, commits, pull.commits, pull.commitCount]);
  const isPending =
    (range !== null && range.to >= pull.commits.length) || pendingShown === ALL_LOCAL || activeTurns !== null;
  const pullRange = isPending ? null : range;
  const rangeRev = useMemo(
    () => (pullRange ? rangeRevision(pull.commits, pullRange) : null),
    [pullRange, pull.commits],
  );
  const revision = useMemo(() => rangeRev ?? pullRevision(pull), [rangeRev, pull]);
  const compare = useCompare(pullRef, rangeRev);
  const rangeLoading = pullRange !== null ? !compare.data : pendingLoading;
  // After the run changes, a file it doesn't touch gives way to its first file once its files are known.
  const [choosingFile, setChoosingFile] = useState(range !== null || pendingShown !== null);

  const pendingFiles = useMemo(() => {
    if (!isPending || !local.data || local.isPlaceholderData) return null;
    if (showsUncommitted) return local.data.files;
    const viewed = new Map(pull.files.map((file) => [file.path, file.viewed]));
    return local.data.files.map((file): SessionFile => ({ ...file, viewed: viewed.get(file.path) ?? "UNVIEWED" }));
  }, [isPending, showsUncommitted, local.data, local.isPlaceholderData, pull.files]);

  const isUncommittedOnly = Boolean(
    pendingShown &&
      ("preset" in pendingShown
        ? pendingShown.preset === "uncommitted"
        : "from" in pendingShown
          ? pendingShown.from === STAGED || pendingShown.from === UNSTAGED
          : false),
  );
  const localChangeMap = useMemo(() => {
    const map = new Map<string, LocalChangeKind>();
    if (!isPending || isUncommittedOnly || !pendingFiles) return map;
    for (const file of pendingFiles) {
      if (file.local) map.set(file.path, file.local);
    }
    return map;
  }, [isPending, isUncommittedOnly, pendingFiles]);

  const files = useMemo((): ChangedFile[] => {
    if (isPending) return pendingFiles ?? [];
    if (!range) {
      if (!unreviewed) return pull.files;
      return pull.files.filter((file) => file.viewed !== "VIEWED" || unreviewed.has(file.path));
    }
    const viewed = new Map(pull.files.map((file) => [file.path, file.viewed]));
    return (compare.data?.files ?? []).map((file) => ({ ...file, viewed: viewed.get(file.path) ?? "UNVIEWED" }));
  }, [isPending, pendingFiles, range, unreviewed, pull.files, compare.data]);

  const tree = useMemo(() => buildTree(files), [files]);
  const ordered = useMemo(() => filesInTreeOrder(tree), [tree]);
  const [unchangedDirs, setUnchangedDirs] = useState<ReadonlySet<string>>(() => new Set());
  const activeUnchangedDirs = useMemo(() => [...unchangedDirs], [unchangedDirs]);
  const dirQueries = useQueries({
    queries: activeUnchangedDirs.map((dir) =>
      isPending && sessionId && local.data
        ? sessionDirectoryQuery(sessionId, dir, local.data.head)
        : directoryQueryOptions(pullRef, dir, revision.head),
    ),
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
  const orderedPaths = useMemo(() => ordered.map((file) => file.path), [ordered]);
  const changedByPath = useMemo(() => new Map(files.map((file) => [file.path, file])), [files]);
  const selectedIndex = ordered.findIndex((file) => file.path === target.path);
  const selectedFile: ChangedFile | undefined = ordered[selectedIndex];
  const pendingSelected =
    isPending && selectedFile ? (pendingFiles?.find((file) => file.path === selectedFile.path) ?? null) : null;

  // A run of commits has lines of its own. Conversations and comments are on the pull
  // request's head, so they are carried over by the changes after the run.
  const laterRev = useMemo(
    () => (rangeRev && rangeRev.head !== pull.headRefOid ? { base: rangeRev.head, head: pull.headRefOid } : null),
    [rangeRev, pull.headRefOid],
  );
  const later = useCompare(pullRef, laterRev);
  const runs = useMemo(() => {
    const map = new Map<string, RunLines>();
    if (!pullRange || (laterRev && !later.data)) return map;
    for (const file of files) {
      const lines = runLines(file.path, pull.files, later.data?.files ?? null, later.data?.truncated !== true);
      if (lines) map.set(file.path, lines);
    }
    return map;
  }, [pullRange, laterRev, later.data, files, pull.files]);

  const threadsByPath = useMemo(() => {
    const map = new Map<string, ReviewThread[]>();
    if (pullRange) {
      for (const file of files) {
        const lines = runs.get(file.path);
        const headPath = lines?.headPath ?? file.path;
        const matching = pull.threads.filter((thread) => thread.path === headPath);
        if (matching.length > 0) {
          map.set(file.path, lines ? matching.map((thread) => lines.placeApproximate(thread)) : matching);
        }
      }
      return map;
    }
    for (const thread of pull.threads) {
      const list = map.get(thread.path);
      if (list) list.push(thread);
      else map.set(thread.path, [thread]);
    }
    return map;
  }, [pull.threads, pullRange, files, runs]);

  const openThreads = useMemo(() => {
    const counts = new Map<string, number>();
    for (const [path, threads] of threadsByPath) {
      const open = threads.filter((thread) => !thread.isResolved).length;
      if (open > 0) counts.set(path, open);
    }
    return counts;
  }, [threadsByPath]);

  /** The file Changes returns to after a visit to another tab. */
  const lastFile = useRef(initial.lastFile);

  const open = useCallback((path: string, position: Position = null) => setTarget({ path, position }), []);

  const { owner, repo, number } = pullRef;
  const rememberedCommits = range ? commitsParam : null;
  if (wasPartial && !partial) {
    setWasPartial(false);
    const restored = initialPlace(pullRef, pull);
    if (restored.commits) setCommitsParam(restored.commits);
    if (restored.turns) setTurnShown(restored.turns);
    if (restored.path !== OVERVIEW) setTarget({ path: restored.path, position: null });
  }

  useEffect(() => {
    if (partial) return;
    const url = new URL(window.location.href);
    url.searchParams.delete("file");
    url.searchParams.delete("view");
    url.searchParams.delete("commits");
    url.searchParams.delete("turnFrom");
    url.searchParams.delete("turnTo");
    url.searchParams.delete("preset");
    const tab = tabOf(target.path);
    if (tab === "preview" || tab === "comments") url.searchParams.set("view", tab);
    else if (tab === "changes") {
      lastFile.current = target.path;
      url.searchParams.set("file", target.path);
    }
    if (activeTurns) {
      for (const [key, value] of Object.entries(shownParams(activeTurns))) url.searchParams.set(key, value);
    } else if (commitsParam) url.searchParams.set("commits", commitsParam);
    window.history.replaceState(null, "", url);
    rememberPlace({ owner, repo, number }, { tab, file: lastFile.current, commits: rememberedCommits });
  }, [partial, target.path, commitsParam, activeTurns, rememberedCommits, owner, repo, number]);

  const showCommits = useCallback(
    (next: CommitRange | null) => {
      setTurnShown(null);
      if (next !== null) setPrCommitsOnly(false);
      if (next && next.to >= pull.commits.length) setCommitsParam(rangeParam(commits, next));
      else {
        const shown = narrowed(next, pull.commits, pull.commitCount);
        setCommitsParam(shown ? rangeParam(pull.commits, shown) : null);
      }
      setUnreviewed(null);
      setChoosingFile(true);
    },
    [commits, pull.commits, pull.commitCount],
  );

  const showTurns = useCallback((selection: TurnSelection) => {
    setPrCommitsOnly(false);
    setCommitsParam(null);
    setUnreviewed(null);
    setTurnShown(selection);
    setChoosingFile(true);
  }, []);

  const showTurnRange = useCallback(
    (next: TurnRange) => {
      const first = turns[next.from];
      const last = turns[next.to];
      if (!first || !last) return;
      showTurns({ turnFrom: first.id, turnTo: last.id });
    },
    [turns, showTurns],
  );

  const sinceReview = useMemo(
    () => (pull.viewerReviewedOid ? rangeSince(pull.commits, pull.viewerReviewedOid) : null),
    [pull.commits, pull.viewerReviewedOid],
  );
  let preset: PullPreset | null = unreviewed ? "unreviewed" : prCommitsOnly ? "pr-commits" : "all";
  if (activeTurns) preset = followsLastTurn ? "last-agent-turn" : null;
  if (range) {
    const since = typeof sinceReview === "object" ? sinceReview : null;
    preset = since && since.from === range.from && since.to === range.to ? "since-review" : null;
  }
  const presets = useMemo(
    () => pullPresets(pull, sinceReview, pending !== null, turns.length > 0 || followsLastTurn),
    [pull, sinceReview, pending, turns.length, followsLastTurn],
  );
  const choosePreset = useCallback(
    (next: PullPreset) => {
      if (next === "last-agent-turn") return showTurns({ preset: next });
      setPrCommitsOnly(next === "pr-commits");
      showCommits(next === "since-review" && typeof sinceReview === "object" ? sinceReview : null);
      if (next === "unreviewed") {
        setUnreviewed(new Set(pull.files.filter((file) => file.viewed !== "VIEWED").map((file) => file.path)));
      }
    },
    [showCommits, showTurns, sinceReview, pull.files],
  );

  // A new turn may no longer touch the open file, just like a manual range change.
  const latestTurnId = followsLastTurn ? turns.at(-1)?.id : undefined;
  const [previousTurnId, setPreviousTurnId] = useState(latestTurnId);
  if ((choosingFile || latestTurnId !== previousTurnId) && !rangeLoading) {
    if (choosingFile) setChoosingFile(false);
    setPreviousTurnId(latestTurnId);
    const showing = tabOf(target.path) === "changes";
    if (showing && ordered.length > 0 && !ordered.some((file) => file.path === target.path)) {
      setTarget({ path: ordered[0].path, position: null });
    }
  }

  // If staging or unstaging removes the open file from a Staged/Unstaged list, move to the neighbouring file.
  const [wasInUncommitted, setWasInUncommitted] = useState(false);
  const [lastUncommittedIndex, setLastUncommittedIndex] = useState(0);
  if (showsUncommitted && selectedIndex !== -1) {
    if (!wasInUncommitted) setWasInUncommitted(true);
    if (selectedIndex !== lastUncommittedIndex) setLastUncommittedIndex(selectedIndex);
  } else if (!showsUncommitted && wasInUncommitted) {
    setWasInUncommitted(false);
  }
  if (
    showsUncommitted &&
    !rangeLoading &&
    wasInUncommitted &&
    tabOf(target.path) === "changes" &&
    selectedIndex === -1 &&
    ordered.length > 0
  ) {
    setTarget({ path: ordered[Math.min(lastUncommittedIndex, ordered.length - 1)].path, position: null });
  }

  const headRepos = useMemo(() => {
    const base = `${owner}/${repo}`;
    const fork = pull.headLabel.includes(":") ? pull.headLabel.split(":")[0] : null;
    return fork ? [base, `${fork}/${repo}`] : [base];
  }, [owner, repo, pull.headLabel]);
  const matchedSessionFolder = useMemo(() => {
    if (!sessions.data) return null;
    const match =
      (sessionId ? sessions.data.find((other) => other.id === sessionId) : undefined) ??
      sessionForPull(pull, sessions.data);
    return match?.folder ?? null;
  }, [pull, sessionId, sessions.data]);

  const portlessQuery = useQuery({
    queryKey: ["portless", matchedSessionFolder, ...headRepos, pull.headRefName],
    queryFn: () =>
      api.portlessPages({
        folder: matchedSessionFolder,
        repos: headRepos,
        branch: pull.headRefName,
      }),
    placeholderData: keepPreviousData,
    refetchInterval: 5000,
    refetchIntervalInBackground: false,
    staleTime: 2000,
    retry: false,
  });

  const allPreviewPages = useMemo(
    () => combinePreviewPages(pull.previewPages, portlessQuery.data?.pages ?? [], pull.bodyHTML),
    [portlessQuery.data?.pages, pull.previewPages, pull.bodyHTML],
  );

  const tab = tabOf(target.path);
  const [previewOpened, setPreviewOpened] = useState(false);
  const hasPreview = allPreviewPages.length > 0 || previewOpened;
  const [deferredPreviewHandled, setDeferredPreviewHandled] = useState(!initial.wantsPreview);
  if (!deferredPreviewHandled && !portlessQuery.isLoading) {
    setDeferredPreviewHandled(true);
    if (hasPreview && target.path === OVERVIEW) {
      setTarget({ path: PREVIEW, position: null });
    }
  }
  const showTab = useCallback(
    (next: PullTab) => {
      if (next === "overview") open(OVERVIEW);
      else if (next === "comments") open(COMMENTS);
      else if (next === "preview") {
        if (hasPreview) open(PREVIEW);
      } else if (tab !== "changes") {
        const path = lastFile.current ?? ordered[0]?.path;
        if (path) open(path);
      }
    },
    [open, tab, ordered, hasPreview],
  );

  const [rememberedPreview] = useState(() => previewTabs({ owner, repo, number }));
  const openInPreview = useCallback(
    (url: string) => {
      setStatusOpen(null);
      setPreviewOpened(true);
      previewPool.requestOpenUrl(previewKey({ owner, repo, number }), allPreviewPages, rememberedPreview, url);
      open(PREVIEW);
    },
    [owner, repo, number, allPreviewPages, rememberedPreview, open],
  );

  // Pre-warm repo reviewer candidates in the background once the PR loads so Add Reviewer and @mentions open instantly.
  useEffect(() => {
    if (isPending || pull.isPartial) return;
    prewarmReviewerCandidates(pullRef);
  }, [isPending, pull.isPartial, pullRef]);

  // Load all files' contents, diffs, sticky scopes, and syntax highlights once the Changes tab is open.
  const stickyModel = prefs.stickySignatures ? prefs.stickyModel : null;
  useEffect(() => {
    if (tab !== "changes") return;
    if (isPending) {
      if (!sessionId || !local.data || !pendingFiles) return;
      return warmSessionFiles(client, sessionId, local.data, pendingFiles, stickyModel);
    }
    return warmPullFiles(client, pullRef, revision, ordered, stickyModel);
  }, [tab, client, pullRef, revision, ordered, isPending, sessionId, local.data, pendingFiles, stickyModel]);

  // Load the files the reviewer is most likely to open next.
  useEffect(() => {
    const neighbors = [selectedIndex + 1, selectedIndex + 2, selectedIndex - 1]
      .filter((index) => index >= 0 && index < ordered.length)
      .map((index) => ordered[index]);
    if (isPending) {
      if (!sessionId || !local.data || !pendingFiles) return;
      const byPath = new Map(pendingFiles.map((file) => [file.path, file]));
      for (const file of neighbors) {
        const localFile = byPath.get(file.path);
        if (localFile) prefetchSessionFile(client, sessionId, local.data, localFile);
      }
      return;
    }
    for (const file of neighbors) {
      prefetchFile(client, pullRef, revision, file);
    }
  }, [client, pullRef, revision, ordered, selectedIndex, isPending, sessionId, local.data, pendingFiles]);

  const stepFile = useCallback(
    (direction: 1 | -1, position: Position = null): boolean => {
      // From another tab, forward goes back to the changes and backward goes nowhere.
      if (tab !== "changes") {
        if (direction === -1 || ordered.length === 0) return false;
        if (position === null) {
          showTab("changes");
          return true;
        }
      }
      // A file outside the pull request has no place in the order; forward starts at the first.
      const next = selectedIndex === -1 ? (direction === 1 ? 0 : -1) : selectedIndex + direction;
      if (next < 0 || next >= ordered.length) return false;
      open(ordered[next].path, position);
      return true;
    },
    [selectedIndex, ordered, open, tab, showTab],
  );

  const stepChange = useCallback((direction: 1 | -1) => {
    diffView.current?.goToChange(direction);
  }, []);

  const toggleViewed = useCallback(
    (file: ChangedFile, advance = true) => {
      if (!pull.files.some((other) => other.path === file.path)) {
        showToast("This file isn't in the pull request on GitHub yet, so it can't be marked as viewed.");
        return;
      }
      const viewed = file.viewed !== "VIEWED";
      actions.setViewed(file.path, viewed).catch(() => {});
      // Marking the open file as viewed means "done here": move to the next one still to read.
      if (advance && viewed && file.path === target.path) {
        const next = ordered.slice(selectedIndex + 1).find((other) => other.viewed !== "VIEWED");
        if (next) open(next.path);
      }
    },
    [actions, pull.files, target.path, ordered, selectedIndex, open],
  );

  const toggleStaged = useCallback(
    (file: SessionFile, advance = true) => {
      if (!sessionId) return;
      const staging = file.viewed !== "VIEWED";
      stage([file], staging).catch(() => {});
      // Staging the open file means "done here": move to the next one still to review.
      if (advance && staging && file.path === target.path) {
        const next = ordered.slice(selectedIndex + 1).find((other) => other.viewed !== "VIEWED");
        if (next) open(next.path);
      }
    },
    [sessionId, stage, target.path, ordered, selectedIndex, open],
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
      if (hit.path === target.path && diffView.current) diffView.current.reveal(position);
      else {
        // A file already viewed is listed again, rather than shown as one the pull request doesn't change.
        if (unreviewed && !changedByPath.has(hit.path)) setUnreviewed(null);
        if (!changedByPath.has(hit.path)) setWasInUncommitted(false);
        open(hit.path, position);
      }
    },
    [target.path, open, unreviewed, changedByPath],
  );

  const definition = useGoToDefinition({
    pullRef,
    sha: pull.headRefOid,
    sessionId: isPending ? (sessionId ?? undefined) : undefined,
    currentPath: target.path,
    onOpenHit: openHit,
  });

  const openThread = useCallback(
    (thread: ReviewThread) => {
      // The file the conversation is shown in, if it is on what is shown.
      const matched = [...threadsByPath].find(([, threads]) => threads.some((t) => t.id === thread.id))?.[0];
      const shownIn = matched && (range || isPending ? changedByPath.has(matched) : true) ? matched : undefined;
      if (!pull.files.some((file) => file.path === thread.path)) {
        showToast("That file is no longer part of this pull request.");
      } else if (shownIn && shownIn === target.path && diffView.current) {
        diffView.current.revealThread(thread.id);
      } else {
        if (!shownIn) showCommits(null);
        else if (unreviewed && !changedByPath.has(shownIn)) setUnreviewed(null);
        open(shownIn ?? thread.path, { threadId: thread.id });
      }
    },
    [pull.files, threadsByPath, range, isPending, showCommits, target.path, open, unreviewed, changedByPath],
  );

  const openCommits = useCallback(
    (oids: string[]) => {
      const next = rangeOf(pull.commits, oids);
      if (!next || !rangeRevision(pull.commits, next)) {
        showToast("Those commits are no longer part of this pull request.");
        return;
      }
      showCommits(next);
      const path = lastFile.current ?? pull.files[0]?.path;
      if (path) open(path);
    },
    [pull.commits, pull.files, showCommits, open],
  );

  const openReviewComments = useCallback(
    (threadIds: string[]) => {
      const matched = threadIds
        .map((id) => pull.threads.find((thread) => thread.id === id))
        .filter((thread): thread is ReviewThread => thread !== undefined);
      const first = matched.find((thread) => !thread.isResolved) ?? matched[0];
      if (first) {
        const allResolved = matched.every((thread) => thread.isResolved);
        setCommentsPlace((place) => ({
          filter: allResolved && (place.filter === null || place.filter === "open") ? "all" : place.filter,
          selected: first.id,
        }));
      }
      open(COMMENTS);
    },
    [pull.threads, open],
  );

  const showingFile = tab === "changes";

  const changeState = usePullStateChange();
  const [renamingTitleFor, setRenamingTitleFor] = useState<string | null>(null);
  const startTitleRename = useCallback(() => {
    if (!pull?.viewerCanUpdate) return;
    if (tab !== "overview") showTab("overview");
    setRenamingTitleFor(pull.id);
  }, [pull, tab, showTab]);
  const stateSlow = actions.isSlow({ type: "closed", closed: true }) || actions.isSlow({ type: "draft", draft: true });
  const stateCommands = useMemo<Command[]>(
    () =>
      stateActions(pull).map(({ label, action }) => ({
        id: `pull.${action.type}`,
        title: label,
        group: "Pull request",
        run: () => changeState(pullRef, action).catch(() => {}),
      })),
    [pull, pullRef, changeState],
  );
  const pullCommands = useMemo<Command[]>(
    () => [
      ...(pull.viewerCanUpdate
        ? [
            {
              id: "pull.rename",
              title: "Rename pull request",
              group: "Pull request",
              run: startTitleRename,
            },
          ]
        : []),
      ...stateCommands,
    ],
    [pull.viewerCanUpdate, stateCommands, startTitleRename],
  );
  useCommands(pullCommands);
  const stateMenu = useMemo(
    () => stateCommands.map(({ title, run }) => ({ label: title, onSelect: run })),
    [stateCommands],
  );
  const moreMenu = useMemo<MenuItem[]>(
    () => [
      ...(pull.url
        ? [
            {
              label: "Copy GitHub link",
              onSelect: () => {
                void navigator.clipboard?.writeText(pull.url).then(() => showToast("Copied GitHub link", "success"));
              },
            },
          ]
        : []),
      ...(pull.viewerCanUpdate ? [{ label: "Rename pull request", onSelect: startTitleRename }] : []),
      ...((pull.url || pull.viewerCanUpdate) && stateMenu.length > 0 ? (["separator"] as const) : []),
      ...stateMenu,
    ],
    [pull.url, pull.viewerCanUpdate, stateMenu, startTitleRename],
  );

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
      // On the overview the browser's own find works, so it is left alone there.
      ...(showingFile
        ? [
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
          ]
        : []),
      {
        id: "file.next",
        title: tab === "comments" ? "Next conversation" : "Next file",
        group: "Navigate",
        shortcut: key("j"),
        run: () => (tab === "comments" ? commentsView.current?.step(1) : stepFile(1)),
      },
      {
        id: "file.previous",
        title: tab === "comments" ? "Previous conversation" : "Previous file",
        group: "Navigate",
        shortcut: key("k"),
        run: () => (tab === "comments" ? commentsView.current?.step(-1) : stepFile(-1)),
      },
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
        id: "tab",
        title: tab === "overview" ? "Show changes" : "Show overview",
        group: "Navigate",
        shortcut: key("g"),
        run: () => showTab(tab === "overview" ? "changes" : "overview"),
      },
      {
        id: "comments",
        title: tab === "comments" ? "Show changes" : "Show reviews",
        group: "Navigate",
        shortcut: key("m"),
        run: () => showTab(tab === "comments" ? "changes" : "comments"),
      },
      ...(hasPreview
        ? [
            {
              id: "preview",
              title: tab === "preview" ? "Show changes" : "Show preview",
              group: "Navigate",
              shortcut: key("b"),
              run: () => showTab(tab === "preview" ? "changes" : "preview"),
            },
            {
              id: "preview.new-tab",
              title: "New preview tab",
              group: "Navigate",
              shortcut: mod("t"),
              run: () => {
                showTab("preview");
                previewPool.requestNewTab(previewKey({ owner, repo, number }), allPreviewPages, rememberedPreview);
              },
            },
          ]
        : []),
      {
        id: "status",
        title: statusOpen ? "Hide checks" : "Show checks",
        group: "View",
        shortcut: key("i"),
        run: () => setStatusOpen((open) => (open ? null : pull.checks.length > 0 ? "checks" : "reviews")),
      },
      {
        id: "file.filter",
        title: "Filter files",
        group: "Navigate",
        shortcut: key("f"),
        run: () => {
          showTab("changes");
          // The tree, and its filter, only exist once the changes are showing.
          requestAnimationFrame(() => filter.current?.focus());
        },
      },
      {
        id: "file.viewed",
        title: showsUncommitted
          ? "Toggle staged, then go to the next unstaged file"
          : "Toggle viewed, then go to the next unviewed file",
        group: "Review",
        shortcut: key("v"),
        extraShortcuts: [key(".")],
        run: () =>
          showsUncommitted
            ? pendingSelected && toggleStaged(pendingSelected)
            : selectedFile && toggleViewed(selectedFile),
      },
      {
        id: "file.viewed.stay",
        title: showsUncommitted ? "Toggle staged" : "Toggle viewed",
        group: "Review",
        shortcut: key(" "),
        run: () =>
          showsUncommitted
            ? pendingSelected && toggleStaged(pendingSelected, false)
            : selectedFile && toggleViewed(selectedFile, false),
      },
      {
        id: "comment",
        title: "Comment on the selected lines",
        group: "Review",
        shortcut: key("c"),
        run: () => diffView.current?.commentOnSelection(),
      },
      {
        id: "review",
        title: reviewCommandTitle(pull),
        group: "Review",
        shortcut: key("r"),
        run: () => setReviewing((open) => !open),
      },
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
      {
        id: "view.comments-style",
        title:
          prefs.commentDisplayStyle === "floating"
            ? "Show comments inline"
            : "Show comments in floating windows",
        group: "View",
        run: () =>
          setPrefs({
            commentDisplayStyle: prefs.commentDisplayStyle === "floating" ? "inline" : "floating",
          }),
      },
      {
        id: "pin",
        title: pinned ? "Unpin pull request" : "Pin pull request",
        group: "Navigate",
        shortcut: { key: "p", shift: true },
        run: () => togglePin(pull),
      },
      {
        id: "github",
        title: "Open pull request on GitHub",
        group: "Navigate",
        shortcut: key("o"),
        run: () => window.open(pull.url, "_blank", "noopener"),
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
      tab,
      showTab,
      showsUncommitted,
      toggleViewed,
      toggleStaged,
      selectedFile,
      pendingSelected,
      prefs,
      pull,
      pinned,
      openSearch,
      searchOpen,
      showingFile,
      statusOpen,
      hasPreview,
      allPreviewPages,
      owner,
      repo,
      number,
      rememberedPreview,
    ],
  );
  useCommands(commands);

  const shownCommits = useMemo<ShownCommits | null>(
    () =>
      turnRange
        ? { label: turnRangeLabel(turns, turnRange), onShowAll: () => showCommits(null) }
        : range
          ? { label: rangeLabel(commits, range), onShowAll: () => showCommits(null) }
          : null,
    [turnRange, turns, range, commits, showCommits],
  );
  let treeNote: string | null = null;
  if (isPending && local.data?.truncated) {
    treeNote = `Showing the first ${files.length} files.`;
  } else if (pullRange && compare.data?.truncated) {
    treeNote = `Showing the first ${files.length} files. GitHub lists no more for a run of commits.`;
  } else if (!range && pull.filesTruncated) {
    treeNote = `Showing the first ${files.length} of ${pull.changedFiles} files. GitHub does not list more.`;
  }

  const paletteFiles = useMemo(() => ({ files: ordered, open: (path: string) => open(path) }), [ordered, open]);
  useProvidePaletteFiles(paletteFiles);

  return (
    <MentionProvider pull={pull}>
    <div className="flex h-full min-w-0 flex-col">
      <PullHeader
        pull={pull}
        stateSlow={stateSlow}
        prefs={prefs}
        refreshing={refreshing}
        pinned={pinned}
        tab={tab}
        hasPreview={hasPreview}
        previewActions={
          <PreviewCommentControl pullRef={pullRef} onComment={(body) => actions.comment(body)} />
        }
        onShowTab={showTab}
        onOpenInPreview={openInPreview}
        statusOpen={statusOpen}
        onStatusOpenChange={setStatusOpen}
        reviewOpen={reviewing}
        onReviewOpenChange={setReviewing}
        review={
          showsMergeInPopover(pull) ? (
            <div className="flex w-[480px] flex-col">
              <MergePopover
                pullRef={pullRef}
                pull={pull}
                actions={actions}
                embedded
                onStartActivity={startMergeActivity}
                onOpenThread={openThread}
                onOpenCommentsTab={() => showTab("comments")}
                onClose={() => setReviewing(false)}
              />
              <div className="border-t border-line" />
              <ReviewPopover
                pull={pull}
                actions={actions}
                order={orderedPaths}
                summary={reviewSummary}
                embedded
                onSummaryChange={setReviewSummary}
                onOpenThread={(thread) => {
                  setReviewing(false);
                  openThread(thread);
                }}
                onSubmitted={() => {
                  setReviewing(false);
                  setReviewSummary("");
                }}
              />
            </div>
          ) : (
            <ReviewPopover
              pull={pull}
              actions={actions}
              order={orderedPaths}
              summary={reviewSummary}
              onSummaryChange={setReviewSummary}
              onOpenThread={(thread) => {
                setReviewing(false);
                openThread(thread);
              }}
              onSubmitted={() => {
                setReviewing(false);
                setReviewSummary("");
              }}
            />
          )
        }
        mergeState={mergeButton(mergeOptions.data, pull.isDraft)}
        mergeActivity={mergeActivity}
        more={moreMenu}
        merge={
          <MergePopover
            pullRef={pullRef}
            pull={pull}
            actions={actions}
            onStartActivity={startMergeActivity}
            onOpenThread={openThread}
            onOpenCommentsTab={() => showTab("comments")}
            onClose={() => setReviewing(false)}
          />
        }
        onRequestReviewer={actions.requestReviewer}
        onRemoveReviewer={actions.removeReviewer}
      />
      <div className="flex min-h-0 flex-1">
        {tab === "changes" && (
          <>
            <div style={{ width: prefs.treeWidth }} className="shrink-0">
              <FileTree
                files={files}
                words={showsUncommitted ? STAGED_WORDS : undefined}
                note={treeNote}
                header={
                  <CommitPicker
                    presets={presets}
                    preset={preset}
                    onPreset={choosePreset}
                    commits={commits}
                    total={pull.commitCount + (pending?.length ?? 0)}
                    range={range}
                    onChange={showCommits}
                    unpushedFrom={
                      pending?.some((commit) => !isLocalChange(commit.oid)) ? pull.commits.length : null
                    }
                    pushedLabel="In pull request"
                    reviewedOid={pull.viewerReviewedOid}
                    reviewedAt={pull.viewerReviewedAt}
                    onSelectSinceReview={() => choosePreset("since-review")}
                    uncommittedCounts={
                      pending && local.data
                        ? {
                            total: local.data.uncommittedCount,
                            staged: local.data.stagedCount,
                            unstaged: local.data.unstagedCount,
                          }
                        : null
                    }
                    turns={turns}
                    unpushedTurnsFrom={local.data?.unpushedTurnsFrom}
                    turnRange={turnRange}
                    onTurnRange={turns.length > 0 ? showTurnRange : undefined}
                    note={
                      sessionId && local.data && !pending
                        ? "A Grok Build session works on this branch, but its checkout doesn't have the latest " +
                          "commits, so its changes aren't listed."
                        : null
                    }
                  />
                }
                tree={displayTree}
                selected={target.path}
                openThreads={openThreads}
                localChanges={localChangeMap}
                filterRef={filter}
                unchangedDirs={unchangedDirs}
                loadingDirs={loadingDirs}
                onToggleUnchangedDir={toggleUnchangedDir}
                onExpandUnchangedDir={expandUnchangedDir}
                onSelect={(path) => open(path)}
                onToggleViewed={(file) => {
                  if (showsUncommitted) {
                    const sessionFile = pendingFiles?.find((other) => other.path === file.path);
                    if (sessionFile) toggleStaged(sessionFile);
                  } else {
                    toggleViewed(file);
                  }
                }}
                isSlow={(file) => {
                  if (showsUncommitted) {
                    const sessionFile = pendingFiles?.find((other) => other.path === file.path);
                    return sessionFile ? slowStaging(sessionFile) : false;
                  }
                  return actions.isSlow({ type: "viewed", path: file.path, viewed: true });
                }}
                onHover={(file) => {
                  if (isPending) {
                    if (!sessionId || !local.data) return;
                    if (file.status === "unchanged") {
                      prefetchSessionUnchangedFile(client, sessionId, file.path, local.data.head);
                      return;
                    }
                    const sessionFile = pendingFiles?.find((other) => other.path === file.path);
                    if (sessionFile) prefetchSessionFile(client, sessionId, local.data, sessionFile);
                  } else if (file.status === "unchanged") {
                    prefetchUnchangedFile(client, pullRef, revision.head, file.path);
                  } else {
                    prefetchFile(client, pullRef, revision, file);
                  }
                }}
              />
            </div>
            <Resizer
              width={prefs.treeWidth}
              min={180}
              max={520}
              onResize={(treeWidth) => setPrefs({ treeWidth })}
            />
          </>
        )}
        <div className="relative min-w-0 flex-1">
          {hasPreview && (
            <PreviewSlot
              pullRef={pullRef}
              pages={allPreviewPages}
              initial={rememberedPreview}
              visible={tab === "preview"}
              sessionId={sessionId}
            />
          )}
          {tab === "preview" ? null : tab === "changes" && compare.error ? (
            <div className="flex h-full items-center justify-center p-8 text-center text-fg-2">
              Could not load these commits: {compare.error.message}
            </div>
          ) : tab === "changes" && pendingShown && local.error ? (
            <div className="flex h-full items-center justify-center p-8 text-center text-fg-2">
              Could not read the changes on this computer: {local.error.message}
            </div>
          ) : tab === "changes" && (rangeLoading || choosingFile) ? (
            <div className="flex h-full items-center justify-center">
              <Spinner size={18} />
            </div>
          ) : tab === "changes" && activeTurns && files.length === 0 ? (
            <div className="flex h-full items-center justify-center p-8 text-center text-fg-2">
              {followsLastTurn
                ? "No agent turn with file changes."
                : activeTurns.turnFrom === activeTurns.turnTo
                  ? "This turn changes no files."
                  : "These turns change no files."}
            </div>
          ) : tab === "changes" && range && files.length === 0 ? (
            <div className="flex h-full items-center justify-center p-8 text-center text-fg-2">
              {nothingIn(commits, range)}
            </div>
          ) : tab === "changes" && unreviewed && files.length === 0 ? (
            <div className="flex h-full items-center justify-center p-8 text-center text-fg-2">
              Nothing left to review. Every file is marked as viewed.
            </div>
          ) : pendingSelected && local.data ? (
            <LocalFilePane
              key={`${turnRange ? `turn:${turns[turnRange.from].id}..${turns[turnRange.to].id}` : commitsParam}:${pendingSelected.path}`}
              id={sessionId ?? ""}
              changes={local.data}
              file={pendingSelected}
              threads={threadsByPath.get(pendingSelected.path) ?? NO_THREADS}
              pull={pull}
              actions={actions}
              commits={
                shownCommits && {
                  ...shownCommits,
                  note: cursorSession
                    ? "It isn't on GitHub yet; replies go to Grok Build."
                    : "It isn't on GitHub yet, so it takes no comments.",
                }
              }
              cursorSession={cursorSession}
              pullRef={pullRef}
              viewMode={prefs.viewMode}
              wrap={prefs.wrapLines}
              collapseUnchanged={prefs.collapseUnchanged}
              diffRef={diffView}
              initialPosition={target.position}
              scrollMemory={scrollMemory}
              doneLabel={showsUncommitted ? "Staged" : "Viewed"}
              doneTitle={showsUncommitted ? "Stage (V / .)" : "Mark as viewed (V / .)"}
              onToggleDone={
                showsUncommitted
                  ? () => toggleStaged(pendingSelected)
                  : pull.files.some((file) => file.path === pendingSelected.path)
                    ? () => toggleViewed(pendingSelected)
                    : undefined
              }
              slow={
                showsUncommitted
                  ? slowStaging(pendingSelected)
                  : actions.isSlow({ type: "viewed", path: pendingSelected.path, viewed: true })
              }
              onNavigateChange={stepChange}
              onCommentOnFile={() => diffView.current?.commentOnFile()}
              onGoToDefinition={definition.handleGoToDefinition}
            />
          ) : selectedFile ? (
            <FilePane
              // Each file gets a fresh pane: selection and scroll must not leak between files.
              key={`${revision.base}:${revision.head}:${selectedFile.path}`}
              pullRef={pullRef}
              pull={pull}
              file={selectedFile}
              revision={revision}
              commits={shownCommits}
              run={range ? (runs.get(selectedFile.path) ?? null) : undefined}
              threads={threadsByPath.get(selectedFile.path) ?? NO_THREADS}
              actions={actions}
              cursorSession={cursorSession}
              mode={prefs.viewMode}
              wrap={prefs.wrapLines}
              collapseUnchanged={prefs.collapseUnchanged}
              diffRef={diffView}
              initialPosition={target.position}
              scrollMemory={scrollMemory}
              onToggleViewed={() => toggleViewed(selectedFile)}
              onNavigateChange={stepChange}
              onCommentOnFile={() => diffView.current?.commentOnFile()}
              onGoToDefinition={definition.handleGoToDefinition}
            />
          ) : showingFile ? (
            isPending && sessionId && local.data ? (
              <LocalUnchangedFilePane
                key={`local-unchanged:${target.path}`}
                id={sessionId}
                path={target.path}
                side={local.data.head}
                cursorSession={cursorSession}
                wrap={prefs.wrapLines}
                diffRef={diffView}
                initialPosition={target.position}
                scrollMemory={scrollMemory}
                onGoToDefinition={definition.handleGoToDefinition}
              />
            ) : (
              <UnchangedFilePane
                key={`${revision.head}:${target.path}`}
                pullRef={pullRef}
                pull={pull}
                path={target.path}
                sha={revision.head}
                actions={actions}
                cursorSession={cursorSession}
                wrap={prefs.wrapLines}
                diffRef={diffView}
                initialPosition={target.position}
                scrollMemory={scrollMemory}
                onGoToDefinition={definition.handleGoToDefinition}
              />
            )
          ) : tab === "comments" ? (
            <CommentsView
              pull={pull}
              actions={actions}
              place={commentsPlace}
              onPlaceChange={setCommentsPlace}
              handleRef={commentsView}
              onOpenThread={openThread}
              onOpenFile={(path) => {
                if (range && !changedByPath.has(path)) showCommits(null);
                else if (unreviewed && !changedByPath.has(path)) setUnreviewed(null);
                open(path);
              }}
            />
          ) : (
            <Overview
              pull={pull}
              reviewReadyRules={{ humans: prefs.humanReviewReadyRule, bots: prefs.botReviewReadyRule }}
              onOpenThread={openThread}
              onOpenComments={openReviewComments}
              onOpenCommits={openCommits}
              onComment={actions.comment}
              onReply={actions.reply}
              stateMenu={stateMenu}
              stateSlow={stateSlow}
              editingTitle={renamingTitleFor === pull.id}
              onEditingTitleChange={(open) => setRenamingTitleFor(open ? pull.id : null)}
              onRename={actions.rename}
              onRequestReviewer={actions.requestReviewer}
              onRemoveReviewer={actions.removeReviewer}
              onReact={actions.setReaction}
              onEditComment={actions.updateComment}
              onDeleteComment={actions.deleteComment}
              isDeletingComment={actions.isDeletingComment}
            />
          )}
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
              pullRef={pullRef}
              pull={pull}
              query={searchQuery}
              onQueryChange={setSearchQuery}
              focusRequest={searchFocus}
              context={prefs.searchContext}
              changed={changedByPath}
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
    </MentionProvider>
  );
}

const NO_THREADS: readonly ReviewThread[] = [];

const UNCOMMITTED: SessionShown = { preset: "uncommitted" };
const ALL_LOCAL: SessionShown = { preset: "all" };

function nothingIn(commits: readonly PullCommit[], range: CommitRange): string {
  if (range.from === range.to && isLocalChange(commits[range.from].oid)) {
    return commits[range.from].oid === STAGED ? "Nothing is staged." : "Nothing is left unstaged.";
  }
  return `${range.from === range.to ? "This commit changes" : "These commits change"} no files.`;
}
