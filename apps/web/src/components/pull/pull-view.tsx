"use client";

import { useQueryClient } from "@tanstack/react-query";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";

import { Resizer } from "@/components/resizer";
import { Button, Spinner } from "@/components/ui";
import { ApiFailure } from "@/lib/api";
import { key, useCommands, type Command } from "@/lib/commands";
import type { ChangedFile, PullDetail, PullRef, ReviewThread } from "@/lib/github/types";
import { useProvidePaletteFiles } from "@/lib/palette";
import { setPrefs, usePrefs } from "@/lib/prefs";
import { prefetchFile, usePull, usePullActions } from "@/lib/pull-hooks";
import { showToast } from "@/lib/toast";
import { buildTree, filesInTreeOrder } from "@/lib/tree";

import type { DiffViewHandle } from "./diff-view";
import { FilePane } from "./file-pane";
import { FileTree, OVERVIEW } from "./file-tree";
import { Overview } from "./overview";
import { PullHeader } from "./pull-header";
import { ReviewDialog } from "./review-dialog";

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

  if (query.error) {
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

  return (
    <div className="flex h-full items-center justify-center">
      <Spinner size={20} />
    </div>
  );
}

/** What the viewer pane should scroll to when it opens a file. */
type Position = "first-change" | "last-change" | { threadId: string } | null;

interface Target {
  path: string;
  position: Position;
}

function initialTarget(pull: PullDetail): Target {
  const requested = new URLSearchParams(window.location.search).get("file");
  const exists = requested !== null && pull.files.some((file) => file.path === requested);
  return { path: exists ? requested : OVERVIEW, position: null };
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

  const [target, setTarget] = useState<Target>(() => initialTarget(pull));
  const [reviewing, setReviewing] = useState(false);
  const diffView = useRef<DiffViewHandle>(null);
  const filter = useRef<HTMLInputElement>(null);
  const [scrollMemory] = useState(() => new Map<string, number>());

  const tree = useMemo(() => buildTree(pull.files), [pull.files]);
  const ordered = useMemo(() => filesInTreeOrder(tree), [tree]);
  const selectedIndex = ordered.findIndex((file) => file.path === target.path);
  const selectedFile: ChangedFile | undefined = ordered[selectedIndex];

  const threadsByPath = useMemo(() => {
    const map = new Map<string, ReviewThread[]>();
    for (const thread of pull.threads) {
      const list = map.get(thread.path);
      if (list) list.push(thread);
      else map.set(thread.path, [thread]);
    }
    return map;
  }, [pull.threads]);

  const openThreads = useMemo(() => {
    const counts = new Map<string, number>();
    for (const [path, threads] of threadsByPath) {
      const open = threads.filter((thread) => !thread.isResolved).length;
      if (open > 0) counts.set(path, open);
    }
    return counts;
  }, [threadsByPath]);

  const open = useCallback((path: string, position: Position = null) => {
    setTarget({ path, position });
    const url = new URL(window.location.href);
    if (path === OVERVIEW) url.searchParams.delete("file");
    else url.searchParams.set("file", path);
    window.history.replaceState(null, "", url);
  }, []);

  // Load the files the reviewer is most likely to open next.
  useEffect(() => {
    for (const file of ordered.slice(selectedIndex + 1, selectedIndex + 3)) {
      prefetchFile(client, pullRef, pull, file);
    }
  }, [client, pullRef, pull, ordered, selectedIndex]);

  const stepFile = useCallback(
    (direction: 1 | -1, position: Position = null): boolean => {
      // From the overview, forward goes to the first file and backward goes nowhere.
      const next = selectedIndex === -1 ? (direction === 1 ? 0 : -1) : selectedIndex + direction;
      if (next < 0 || next >= ordered.length) return false;
      open(ordered[next].path, position);
      return true;
    },
    [selectedIndex, ordered, open],
  );

  const stepChange = useCallback(
    (direction: 1 | -1) => {
      if (diffView.current?.goToChange(direction)) return;
      // No more changes in this file: continue into the neighbouring one.
      stepFile(direction, direction === 1 ? "first-change" : "last-change");
    },
    [stepFile],
  );

  const toggleViewed = useCallback(
    (file: ChangedFile) => {
      const viewed = file.viewed !== "VIEWED";
      actions.setViewed(file.path, viewed).catch(() => {});
      // Marking the open file as viewed means "done here": move to the next one still to read.
      if (viewed && file.path === target.path) {
        const next = ordered.slice(selectedIndex + 1).find((other) => other.viewed !== "VIEWED");
        if (next) open(next.path);
      }
    },
    [actions, target.path, ordered, selectedIndex, open],
  );

  const commands = useMemo<Command[]>(
    () => [
      { id: "file.next", title: "Next file", group: "Navigate", shortcut: key("j"), run: () => stepFile(1) },
      { id: "file.previous", title: "Previous file", group: "Navigate", shortcut: key("k"), run: () => stepFile(-1) },
      { id: "change.next", title: "Next change", group: "Navigate", shortcut: key("n"), run: () => stepChange(1) },
      { id: "change.previous", title: "Previous change", group: "Navigate", shortcut: key("p"), run: () => stepChange(-1) },
      { id: "overview", title: "Go to overview", group: "Navigate", shortcut: key("g"), run: () => open(OVERVIEW) },
      {
        id: "file.filter",
        title: "Filter files",
        group: "Navigate",
        shortcut: key("f"),
        run: () => filter.current?.focus(),
      },
      {
        id: "file.viewed",
        title: "Toggle viewed, then go to the next unviewed file",
        group: "Review",
        shortcut: key("v"),
        run: () => selectedFile && toggleViewed(selectedFile),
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
        title: "Finish review…",
        group: "Review",
        shortcut: key("r"),
        run: () => setReviewing(true),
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
    [stepFile, stepChange, open, toggleViewed, selectedFile, prefs, pull.url],
  );
  useCommands(commands);

  const paletteFiles = useMemo(() => ({ files: ordered, open: (path: string) => open(path) }), [ordered, open]);
  useProvidePaletteFiles(paletteFiles);

  return (
    <div className="flex h-full min-w-0 flex-col">
      <PullHeader
        pull={pull}
        prefs={prefs}
        refreshing={refreshing}
        onShowOverview={() => open(OVERVIEW)}
        onReview={() => setReviewing(true)}
      />
      <div className="flex min-h-0 flex-1">
        <div style={{ width: prefs.treeWidth }} className="shrink-0">
          <FileTree
            pull={pull}
            tree={tree}
            selected={target.path}
            openThreads={openThreads}
            filterRef={filter}
            onSelect={(path) => open(path)}
            onToggleViewed={toggleViewed}
            onHover={(file) => prefetchFile(client, pullRef, pull, file)}
          />
        </div>
        <Resizer
          width={prefs.treeWidth}
          min={180}
          max={520}
          onResize={(treeWidth) => setPrefs({ treeWidth })}
        />
        <div className="min-w-0 flex-1">
          {selectedFile ? (
            <FilePane
              // Each file gets a fresh pane: selection and scroll must not leak between files.
              key={selectedFile.path}
              pullRef={pullRef}
              pull={pull}
              file={selectedFile}
              threads={threadsByPath.get(selectedFile.path) ?? NO_THREADS}
              actions={actions}
              mode={prefs.viewMode}
              wrap={prefs.wrapLines}
              collapseUnchanged={prefs.collapseUnchanged}
              diffRef={diffView}
              initialPosition={target.position}
              scrollMemory={scrollMemory}
              onToggleViewed={() => toggleViewed(selectedFile)}
              onNavigateChange={stepChange}
              onCommentOnFile={() => diffView.current?.commentOnFile()}
            />
          ) : (
            <Overview
              pull={pull}
              onOpenThread={(thread) => {
                if (ordered.some((file) => file.path === thread.path)) {
                  open(thread.path, { threadId: thread.id });
                } else {
                  showToast("That file is no longer part of this pull request.");
                }
              }}
            />
          )}
        </div>
      </div>
      {reviewing && <ReviewDialog pull={pull} actions={actions} onClose={() => setReviewing(false)} />}
    </div>
  );
}

const NO_THREADS: readonly ReviewThread[] = [];
