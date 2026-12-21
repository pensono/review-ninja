"use client";

import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Cloud, CornerDownLeft, Monitor, Search, Terminal } from "lucide-react";
import { usePathname, useRouter } from "next/navigation";
import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";

import { GitPullOpenIcon } from "@/components/git-icons";
import { StatusBadge } from "@/components/pull/file-tree";
import { Dialog, Kbd, PullStateIcon, Spinner } from "@/components/ui";
import { api, keys } from "@/lib/api";
import { shortcutKeys, useCommandList } from "@/lib/commands";
import { gotoRepos, matchKnownPulls, repoAtPath, sortGotoResults } from "@/lib/github/goto";
import type { PullSummary } from "@/lib/github/types";
import { useInbox } from "@/lib/inbox";
import { usePaletteFiles, type PaletteMode } from "@/lib/palette";
import { isSavedSession, savedPullsOnly, useSavedPulls } from "@/lib/saved-pulls";
import { useSessions } from "@/lib/session-hooks";
import { sessionHref, sessionsWithoutPull, type CursorSession } from "@/lib/sessions";
import { basename, cn, dirname, fuzzyScore, parsePullRef, pullHref, timeAgo } from "@/lib/util";

interface Entry {
  id: string;
  kind: "pull" | "file" | "command";
  group: string;
  icon: ReactNode;
  title: string;
  detail?: string;
  keys?: string[];
  /** Text the query is matched against. */
  search: string;
  run: () => void;
}

const MAX_RESULTS = 60;
/** How many inbox pull requests show before anything is typed, leaving room for the files. */
const IDLE_PULLS = 8;
/** How long typing pauses before the palette searches GitHub for pull requests. */
const GOTO_DELAY = 250;
/** The order of kinds of result: pull requests first, then files, then commands. */
const KIND_ORDER: Record<Entry["kind"], number> = { pull: 0, file: 1, command: 2 };

/**
 * Pull requests matching `text`. Those already at hand, in the inbox, pinned, recent or found by an earlier search,
 * match straight away. GitHub is searched too, once typing pauses, in every repository of those pull requests, and
 * what it finds joins them.
 */
function usePullSearch(text: string, enabled: boolean) {
  const inbox = useInbox();
  const saved = useSavedPulls();
  const queryClient = useQueryClient();
  const current = repoAtPath(usePathname());
  const inboxPulls = useMemo(() => inbox.sections.flatMap((section) => section.data?.pulls ?? []), [inbox.sections]);
  const savedPulls = useMemo(() => savedPullsOnly([...saved.pinned, ...saved.recent]), [saved]);
  const repos = useMemo(() => gotoRepos(current, [...savedPulls, ...inboxPulls]), [current, savedPulls, inboxPulls]);
  const [settled, setSettled] = useState(text);
  useEffect(() => {
    const timer = setTimeout(() => setSettled(text), GOTO_DELAY);
    return () => clearTimeout(timer);
  }, [text]);
  const search = useQuery({
    queryKey: keys.goto(settled, repos, current),
    queryFn: () => api.goto(settled, repos, current),
    enabled: enabled && settled !== "" && repos.length > 0,
    staleTime: 30_000,
    meta: { persist: false },
  });
  /** Whether GitHub's results for `text` are still on their way. */
  const behind = enabled && (settled !== text || (search.isFetching && !search.data));
  const found = enabled && !behind ? search.data : undefined;
  const pulls = useMemo(() => {
    if (!enabled) return [];
    const searched = queryClient
      .getQueriesData<PullSummary[]>({ queryKey: ["goto"] })
      .flatMap(([, data]) => data ?? []);
    const known = [...savedPulls, ...inboxPulls, ...searched];
    // GitHub's copies come first, being the freshest.
    return sortGotoResults([...(found ?? []), ...matchKnownPulls(text, known, current)], current, text);
  }, [enabled, text, found, savedPulls, inboxPulls, current, queryClient]);
  return { pulls, search, behind };
}

function sessionEntry(session: CursorSession, run: () => void): Entry {
  const cloud = session.id.startsWith("bc-");
  const Icon = cloud ? Cloud : Monitor;
  const where = [session.project, session.branch].filter(Boolean).join(" · ");
  return {
    id: `session:${session.id}`,
    kind: "pull",
    group: "In Development",
    icon: <Icon size={13} className="text-fg-3" />,
    title: session.name,
    detail: [where, session.updatedAt ? timeAgo(session.updatedAt) : null].filter(Boolean).join(" · "),
    search: `${session.name} ${session.project ?? ""} ${session.branch ?? ""}`,
    run,
  };
}

function pullEntry(pull: PullSummary, run: () => void): Entry {
  return {
    id: `pull:${pull.id}`,
    kind: "pull",
    group: "Pull requests",
    icon: <PullStateIcon state={pull.state} isDraft={pull.isDraft} size={13} />,
    title: pull.title,
    detail: `${pull.owner}/${pull.repo} #${pull.number} · ${timeAgo(pull.updatedAt)}`,
    search: `${pull.title} ${pull.owner}/${pull.repo}#${pull.number}`,
    run,
  };
}

export function CommandPalette({ mode, onClose }: { mode: PaletteMode; onClose: () => void }) {
  const router = useRouter();
  const commands = useCommandList();
  const files = usePaletteFiles();
  const inbox = useInbox();
  const saved = useSavedPulls();
  const sessionsQuery = useSessions();
  const [query, setQuery] = useState("");
  const [cursor, setCursor] = useState(0);
  const list = useRef<HTMLDivElement>(null);
  const text = query.trim();
  const searchable = mode === "all" && text !== "" && !parsePullRef(text);
  const { pulls, search: goto, behind } = usePullSearch(text, searchable);
  /** Return pressed before any pull request matched and GitHub had answered; the first result then is opened. */
  const [pendingChoice, setPendingChoice] = useState(false);

  const sessionEntries = useMemo<Entry[]>(() => {
    if (mode !== "all" || !text) return [];
    const allPulls = [
      ...savedPullsOnly([...saved.pinned, ...saved.recent]),
      ...inbox.sections.flatMap((section) => section.data?.pulls ?? []),
    ];
    const inDev = sessionsQuery.data ? sessionsWithoutPull(sessionsQuery.data, allPulls) : [];
    const remembered = [...saved.pinned, ...saved.recent].filter(isSavedSession).map((item) => item.session);
    const seen = new Set<string>();
    const out: Entry[] = [];
    for (const session of [...remembered, ...inDev]) {
      if (seen.has(session.id)) continue;
      seen.add(session.id);
      out.push(sessionEntry(session, () => router.push(sessionHref(session.id))));
    }
    return out;
  }, [mode, text, saved, inbox.sections, sessionsQuery.data, router]);

  /** A few pull requests from the inbox, shown before anything is typed. */
  const idlePulls = useMemo<Entry[]>(() => {
    if (mode !== "all") return [];
    const seen = new Set<string>();
    const out: Entry[] = [];
    for (const pull of inbox.sections.flatMap((section) => section.data?.pulls ?? [])) {
      if (seen.has(pull.id)) continue;
      seen.add(pull.id);
      out.push(pullEntry(pull, () => router.push(pullHref(pull))));
    }
    return out.slice(0, IDLE_PULLS);
  }, [inbox.sections, mode, router]);

  // Files, then commands.
  const entries = useMemo<Entry[]>(() => {
    const out: Entry[] = [];
    for (const file of files?.files ?? []) {
      out.push({
        id: `file:${file.path}`,
        kind: "file",
        group: "Files",
        icon: <StatusBadge status={file.status} />,
        title: basename(file.path),
        detail: dirname(file.path),
        search: file.path,
        run: () => files!.open(file.path),
      });
    }
    if (mode === "files") return out;

    for (const command of commands) {
      if (command.hidden) continue;
      out.push({
        id: `command:${command.id}`,
        kind: "command",
        group: command.group,
        icon: <Terminal size={13} className="text-fg-3" />,
        title: command.title,
        keys: command.shortcut ? shortcutKeys(command.shortcut) : undefined,
        search: command.title,
        run: command.run,
      });
    }
    return out;
  }, [files, commands, mode]);

  const results = useMemo(() => {
    const direct = parsePullRef(text);
    const out: Entry[] = [];
    if (direct) {
      out.push({
        id: "direct",
        kind: "pull",
        group: "Open",
        icon: <GitPullOpenIcon size={13} className="text-add" />,
        title: `Open ${direct.owner}/${direct.repo} #${direct.number}`,
        search: "",
        run: () => router.push(pullHref(direct)),
      });
    }
    if (!text) return [...out, ...idlePulls, ...entries].slice(0, MAX_RESULTS);
    const found = pulls.slice(0, MAX_RESULTS).map((pull) => pullEntry(pull, () => router.push(pullHref(pull))));
    const scored = [...sessionEntries, ...entries]
      .map((entry, index) => ({ entry, index, score: fuzzyScore(text, entry.search) }))
      .filter((item): item is { entry: Entry; index: number; score: number } => item.score !== null)
      .sort((a, b) => KIND_ORDER[a.entry.kind] - KIND_ORDER[b.entry.kind] || b.score - a.score || a.index - b.index)
      .slice(0, MAX_RESULTS)
      .map((item) => item.entry);
    return [...out, ...found, ...scored];
  }, [text, idlePulls, entries, sessionEntries, router, pulls]);

  const active = Math.min(cursor, results.length - 1);

  useEffect(() => {
    list.current?.querySelector('[data-active="true"]')?.scrollIntoView({ block: "nearest" });
  }, [active, results]);

  const choose = (entry: Entry | undefined) => {
    if (!entry) return;
    onClose();
    entry.run();
  };

  // Choosing closes the palette, so this runs once; with no results, it does nothing.
  useEffect(() => {
    if (pendingChoice && !behind && !goto.isError) choose(results[active]);
  });

  // With no query the list is in its natural order, where group headings help.
  // Once ranked by relevance, headings would break the list into fragments.
  const showGroups = text === "";
  const searching = searchable && (behind || goto.isFetching);

  let empty = "No results";
  if (searching) empty = "Searching…";
  else if (searchable && goto.isError) empty = goto.error instanceof Error ? goto.error.message : "Could not search";

  return (
    <Dialog onClose={onClose} label="Command palette" align="top" className="max-w-[620px]">
      <label className="flex h-12 shrink-0 items-center gap-2.5 border-b border-line-soft px-4">
        {searching ? (
          <Spinner size={15} className="shrink-0" />
        ) : (
          <Search size={15} className="shrink-0 text-fg-3" />
        )}
        <input
          autoFocus
          value={query}
          onChange={(event) => {
            setQuery(event.target.value);
            setCursor(0);
            setPendingChoice(false);
          }}
          onKeyDown={(event) => {
            if (event.key === "ArrowDown") {
              event.preventDefault();
              setCursor(Math.min(active + 1, results.length - 1));
            } else if (event.key === "ArrowUp") {
              event.preventDefault();
              setCursor(Math.max(active - 1, 0));
            } else if (event.key === "Enter") {
              event.preventDefault();
              if (searchable && behind && active === 0 && pulls.length === 0) setPendingChoice(true);
              else choose(results[active]);
            }
          }}
          placeholder={
            mode === "files"
              ? "Go to file…"
              : "Search pull requests by number or title, then files and commands"
          }
          className="selectable min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-fg-3"
        />
      </label>

      <div ref={list} className="max-h-[420px] min-h-0 overflow-y-auto p-1.5">
        {results.map((entry, index) => (
          <div key={entry.id}>
            {showGroups && entry.group !== results[index - 1]?.group && (
              <div className="px-2.5 pt-2 pb-1 text-[11px] font-semibold text-fg-3">{entry.group}</div>
            )}
            <div
              role="option"
              aria-selected={index === active}
              data-active={index === active}
              onMouseMove={() => setCursor(index)}
              onClick={() => choose(entry)}
              className={cn(
                "flex h-8 items-center gap-2.5 rounded-md px-2.5",
                index === active && "bg-accent text-accent-fg",
              )}
            >
              <span className={cn("flex w-4 shrink-0 justify-center", index === active && "[&_*]:text-accent-fg")}>
                {entry.icon}
              </span>
              <span className="truncate">{entry.title}</span>
              {entry.detail && (
                <span className={cn("truncate text-xs", index === active ? "text-accent-fg/75" : "text-fg-3")}>
                  {entry.detail}
                </span>
              )}
              <span className="ml-auto flex shrink-0 items-center gap-1">
                {index === active ? (
                  <CornerDownLeft size={12} className="text-accent-fg/75" />
                ) : (
                  entry.keys?.map((keyLabel) => <Kbd key={keyLabel}>{keyLabel}</Kbd>)
                )}
              </span>
            </div>
          </div>
        ))}
        {results.length === 0 && <div className="px-3 py-6 text-center text-fg-3">{empty}</div>}
      </div>
    </Dialog>
  );
}
