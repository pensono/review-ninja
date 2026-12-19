"use client";

import { useQueryClient } from "@tanstack/react-query";
import {
  ChevronDown,
  ChevronRight,
  CircleDot,
  Cloud,
  Inbox,
  LogOut,
  MessageSquare,
  Monitor,
  PanelLeftClose,
  Pin,
  PinOff,
  RefreshCw,
  Search,
  Settings,
  X,
} from "lucide-react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";

import { showSettings } from "@/components/settings-dialog";
import { Ago, Avatar, ContextMenu, IconButton, PullStateIcon, Spinner, type MenuItem } from "@/components/ui";
import { api, keys, type Session } from "@/lib/api";
import { stateActions } from "@/lib/github/merge";
import type { CheckState, PullSummary, ReviewDecision } from "@/lib/github/types";
import { useInbox } from "@/lib/inbox";
import { setPrefs, usePrefs } from "@/lib/prefs";
import { pullQueryOptions, usePullStateChange, useRenamePull } from "@/lib/pull-hooks";
import { forgetPlaces } from "@/lib/pull-places";
import {
  coalesceSavedSessions,
  forgetSavedPulls,
  isSavedSession,
  movePin,
  refreshSavedSessions,
  savedPullsOnly,
  shownRecents,
  togglePin,
  togglePinSession,
  useSavedPulls,
  withoutPinned,
  withoutPinnedSessions,
  type SavedItem,
} from "@/lib/saved-pulls";
import { CURSOR_SECTION, moveSection, orderSections } from "@/lib/sections";
import { useSessions } from "@/lib/session-hooks";
import {
  sessionHref,
  sessionSavedId,
  sessionsWithoutPull,
  type CursorSession,
} from "@/lib/sessions";
import { forgetEverything } from "@/lib/sync";
import { useDelayed } from "@/lib/use-delayed";
import { cn, pullHref } from "@/lib/util";

function matches(haystack: string, query: string): boolean {
  return query
    .toLowerCase()
    .split(/\s+/)
    .every((word) => haystack.toLowerCase().includes(word));
}

function pullHaystack(pull: PullSummary): string {
  return `${pull.title} ${pull.owner}/${pull.repo}#${pull.number} ${pull.author?.login ?? ""}`;
}

/** Approved or changes requested; nothing while a review is still needed. */
export function ReviewBadge({ decision, active }: { decision: ReviewDecision; active: boolean }) {
  if (decision !== "APPROVED" && decision !== "CHANGES_REQUESTED") return null;
  const approved = decision === "APPROVED";
  return (
    <span
      className={cn(
        "rounded px-1 text-[10px] leading-4 font-medium",
        active ? "bg-accent-fg/20 text-accent-fg" : approved ? "bg-add/15 text-add" : "bg-del/15 text-del",
      )}
    >
      {approved ? "Approved" : "Changes requested"}
    </span>
  );
}

/** Checks that need attention, failing or still running; passing checks stay quiet. */
export function ChecksBadge({ state, active }: { state: CheckState; active: boolean }) {
  if (!state || state === "SUCCESS") return null;
  const failing = state === "FAILURE" || state === "ERROR";
  const Icon = failing ? X : CircleDot;
  return (
    <span
      title={failing ? "Checks failed" : "Checks running"}
      className={cn("flex items-center gap-0.5", active ? "text-accent-fg" : failing ? "text-del" : "text-warn")}
    >
      <Icon size={11} aria-hidden />
      Checks
    </span>
  );
}

/** Unresolved review threads that need attention; resolved pull requests stay quiet. */
export function CommentsBadge({ count, active }: { count: number | undefined; active: boolean }) {
  if (!count) return null;
  const label = `${count} unresolved ${count === 1 ? "comment" : "comments"}`;
  return (
    <span
      title={label}
      aria-label={label}
      className={cn("flex items-center gap-0.5 tabular-nums", active ? "text-accent-fg" : "text-fg-2")}
    >
      <MessageSquare size={10} aria-hidden />
      {count}
    </span>
  );
}

function PullRow({ pull, active, pinned }: { pull: PullSummary; active: boolean; pinned: boolean }) {
  const client = useQueryClient();
  const changeState = usePullStateChange();
  const renamePull = useRenamePull();
  const [menuAt, setMenuAt] = useState<{ x: number; y: number } | null>(null);
  const [renaming, setRenaming] = useState(false);
  const [titleDraft, setTitleDraft] = useState("");
  const inputRef = useRef<HTMLInputElement>(null);
  const cancelledRef = useRef(false);
  const closeMenu = useCallback(() => setMenuAt(null), []);

  useEffect(() => {
    if (!renaming) return;
    const input = inputRef.current;
    if (!input) return;
    input.focus();
    input.select();
  }, [renaming]);

  const startRename = () => {
    cancelledRef.current = false;
    setTitleDraft(pull.title);
    setRenaming(true);
  };

  const commitRename = () => {
    if (cancelledRef.current) return;
    cancelledRef.current = true;
    const trimmed = titleDraft.trim();
    setRenaming(false);
    if (trimmed && trimmed !== pull.title) {
      void renamePull(pull, trimmed).catch(() => {});
    }
  };

  const cancelRename = () => {
    cancelledRef.current = true;
    setRenaming(false);
  };

  const stateMenuItems: MenuItem[] = stateActions(pull).map(({ label, action }) => ({
    label,
    onSelect: () => void changeState(pull, action).catch(() => {}),
  }));
  const menu: MenuItem[] = [
    ...(pull.viewerCanUpdate
      ? [
          { label: "Rename pull request", onSelect: startRename },
          ...(stateMenuItems.length > 0 ? (["separator"] as const) : []),
        ]
      : []),
    ...stateMenuItems,
  ];
  const rowClassName = cn(
    "flex flex-col gap-px rounded-md px-2 py-1.5",
    active ? "bg-accent text-accent-fg" : "hover:bg-hover",
  );
  const rowContent = (
    <>
      <span className="flex items-center gap-1.5">
        {!active && <PullStateIcon state={pull.state} isDraft={pull.isDraft} size={12} />}
        {renaming ? (
          <input
            ref={inputRef}
            type="text"
            value={titleDraft}
            onChange={(event) => setTitleDraft(event.target.value)}
            onBlur={commitRename}
            onKeyDown={(event) => {
              if (event.key === "Enter") {
                event.preventDefault();
                event.stopPropagation();
                commitRename();
              } else if (event.key === "Escape") {
                event.preventDefault();
                event.stopPropagation();
                cancelRename();
              }
            }}
            aria-label="Pull request title"
            className="-mx-1 -my-0.5 min-w-0 flex-1 rounded border-0 bg-bg px-1 py-0.5 text-[inherit] leading-[inherit] font-medium text-fg ring-1 ring-accent outline-none"
          />
        ) : (
          <>
            <span className="truncate font-medium">{pull.title}</span>
            <span className="ml-auto flex shrink-0 items-center gap-1.5 text-[11px]">
              <ReviewBadge decision={pull.reviewDecision} active={active} />
              <ChecksBadge state={pull.checkState} active={active} />
              <CommentsBadge count={pull.openThreadCount} active={active} />
            </span>
          </>
        )}
      </span>
      <span className={cn("flex items-center gap-1.5 text-[11px]", active ? "text-accent-fg/80" : "text-fg-2")}>
        <span className="truncate">{pull.repo}</span>
        <span className="-ml-0.5 shrink-0">#{pull.number}</span>
        <span className="ml-auto min-w-0 truncate pl-2">{pull.author?.login ?? "ghost"}</span>
        {/* A fixed width keeps the authors of every row in line. */}
        <span className="w-7 shrink-0 text-right tabular-nums"><Ago at={pull.updatedAt} /></span>
      </span>
    </>
  );
  return (
    <div
      className="group relative"
      onContextMenu={(event) => {
        if (menu.length === 0 || renaming) return;
        event.preventDefault();
        event.stopPropagation();
        setMenuAt({ x: event.clientX, y: event.clientY });
      }}
    >
      {menuAt && <ContextMenu at={menuAt} items={menu} label={`${pull.title} options`} onClose={closeMenu} />}
      {renaming ? (
        <div className={rowClassName}>{rowContent}</div>
      ) : (
        <Link
          href={pullHref(pull)}
          // Route data is fetched by the client; warm that cache rather than the router's.
          prefetch={false}
          onMouseEnter={() => void client.prefetchQuery(pullQueryOptions(pull))}
          aria-current={active ? "page" : undefined}
          className={rowClassName}
        >
          {rowContent}
        </Link>
      )}
      {!renaming && (
        <button
          type="button"
          aria-label={pinned ? "Unpin" : "Pin"}
          title={pinned ? "Unpin" : "Pin"}
          onClick={() => togglePin(pull)}
          className={cn(
            "absolute top-1 right-1 hidden size-5 items-center justify-center rounded group-hover:flex focus-visible:flex",
            // Opaque, as it covers the end of the title.
            active
              ? "bg-accent text-accent-fg/80 hover:text-accent-fg"
              : "bg-sidebar bg-[image:linear-gradient(var(--hover),var(--hover))] text-fg-3 hover:text-fg",
          )}
        >
          {pinned ? <PinOff size={12} /> : <Pin size={12} />}
        </button>
      )}
    </div>
  );
}

function SessionRow({ session, active, pinned }: { session: CursorSession; active: boolean; pinned: boolean }) {
  const cloud = session.id.startsWith("bc-");
  const where = session.project
    ? [session.project, session.branch].filter(Boolean).join(" · ")
    : cloud
      ? "Runs in the cloud"
      : "No folder";
  const Icon = cloud ? Cloud : Monitor;
  return (
    <div className="group relative">
      <Link
        href={sessionHref(session.id)}
        prefetch={false}
        aria-current={active ? "page" : undefined}
        className={cn(
          "flex flex-col gap-px rounded-md px-2 py-1.5",
          active ? "bg-accent text-accent-fg" : "hover:bg-hover",
        )}
      >
        <span className="flex items-center gap-1.5">
          {!active && <Icon size={12} className="shrink-0 text-fg-3" aria-hidden />}
          <span className="truncate font-medium">{session.name}</span>
        </span>
        <span className={cn("flex items-center gap-1.5 text-[11px]", active ? "text-accent-fg/80" : "text-fg-2")}>
          <span className="min-w-0 truncate">{where}</span>
          {session.updatedAt && (
            <span className="ml-auto w-7 shrink-0 text-right tabular-nums"><Ago at={session.updatedAt} /></span>
          )}
        </span>
      </Link>
      <button
        type="button"
        aria-label={pinned ? "Unpin" : "Pin"}
        title={pinned ? "Unpin" : "Pin"}
        onClick={() => togglePinSession(session)}
        className={cn(
          "absolute top-1 right-1 hidden size-5 items-center justify-center rounded group-hover:flex focus-visible:flex",
          active
            ? "bg-accent text-accent-fg/80 hover:text-accent-fg"
            : "bg-sidebar bg-[image:linear-gradient(var(--hover),var(--hover))] text-fg-3 hover:text-fg",
        )}
      >
        {pinned ? <PinOff size={12} /> : <Pin size={12} />}
      </button>
    </div>
  );
}

/** Something a section lists. */
interface SectionRow {
  key: string;
  /** What the filter is matched against. */
  haystack: string;
  render: () => ReactNode;
}

const NO_ROWS: SectionRow[] = [];

/** A row on screen, perhaps still growing in or shrinking away. */
interface ShownRow {
  row: SectionRow;
  phase: "enter" | "exit" | null;
}

/**
 * Lays out the rows now listed among those shown before: new rows are marked to grow in, and rows that are gone
 * stay where they were to shrink away, unless `animate` is false.
 */
function nextShown(shown: ShownRow[], rows: SectionRow[], animate: boolean): ShownRow[] {
  const keys = new Set(rows.map((row) => row.key));
  const before = new Map(shown.map((item) => [item.row.key, item]));
  const leaving = new Map<string | null, ShownRow[]>();
  let anchor: string | null = null;
  for (const item of shown) {
    if (keys.has(item.row.key)) anchor = item.row.key;
    else if (animate) leaving.set(anchor, [...(leaving.get(anchor) ?? []), { row: item.row, phase: "exit" }]);
  }
  const next = [...(leaving.get(null) ?? [])];
  for (const row of rows) {
    const old = before.get(row.key);
    const phase = !animate ? null : !old || old.phase === "exit" ? "enter" : old.phase;
    next.push({ row, phase }, ...(leaving.get(row.key) ?? []));
  }
  return next;
}

/**
 * A section's rows, which grow in as they arrive and shrink away as they leave, such as when one is pinned. With
 * `onMove`, they can be dragged into a new order, given as the place among `rows` to move one before.
 */
function AnimatedRows({
  rows,
  filter,
  onMove,
}: {
  rows: SectionRow[];
  filter: string;
  onMove?: (key: string, to: number) => void;
}) {
  const [shown, setShown] = useState<ShownRow[]>(() => rows.map((row) => ({ row, phase: null })));
  const [drag, setDrag] = useState<{ key: string; to: number | null } | null>(null);
  const keys = rows.map((row) => row.key).join("\n");
  const [last, setLast] = useState({ keys, filter });
  if (keys !== last.keys || filter !== last.filter) {
    setLast({ keys, filter });
    // Rows come and go at once as the filter narrows the list, which would otherwise ripple with every keystroke.
    setShown(nextShown(shown, rows, filter === last.filter));
  }
  const current = new Map(rows.map((row) => [row.key, row]));
  const settle = (key: string, phase: "enter" | "exit") =>
    setShown((items) =>
      phase === "exit"
        ? items.filter((item) => item.row.key !== key || item.phase !== "exit")
        : items.map((item) => (item.row.key === key && item.phase === "enter" ? { ...item, phase: null } : item)),
    );
  const from = drag ? rows.findIndex((row) => row.key === drag.key) : -1;
  // Dropping a row just before or after itself leaves it where it is.
  const dropAt = drag?.to != null && drag.to !== from && drag.to !== from + 1 ? drag.to : null;
  return shown.map(({ row, phase }) => {
    const index = phase === "exit" ? -1 : rows.findIndex((other) => other.key === row.key);
    const movable = onMove && index >= 0;
    return (
      <div
        key={row.key}
        className={cn(
          phase === "enter" ? "row-enter" : phase === "exit" ? "row-exit" : undefined,
          movable && "relative",
          drag?.key === row.key && "opacity-40",
        )}
        onAnimationEnd={(event) => {
          if (phase && event.target === event.currentTarget) settle(row.key, phase);
        }}
        draggable={movable || undefined}
        onDragStart={(event) => {
          if (!movable) return;
          const box = event.currentTarget.getBoundingClientRect();
          // The whole row, rather than the link's address, follows the pointer.
          event.dataTransfer.setDragImage(event.currentTarget, event.clientX - box.left, event.clientY - box.top);
          event.dataTransfer.effectAllowed = "move";
          setDrag({ key: row.key, to: null });
        }}
        onDragOver={(event) => {
          if (!drag || !movable) return;
          event.preventDefault();
          event.dataTransfer.dropEffect = "move";
          const box = event.currentTarget.getBoundingClientRect();
          const to = event.clientY < box.top + box.height / 2 ? index : index + 1;
          if (to !== drag.to) setDrag({ ...drag, to });
        }}
        onDrop={(event) => {
          if (!drag || !movable) return;
          event.preventDefault();
          if (dropAt !== null) onMove(drag.key, dropAt);
          setDrag(null);
        }}
        onDragEnd={() => setDrag(null)}
      >
        {(current.get(row.key) ?? row).render()}
        {movable && (dropAt === index || (dropAt === rows.length && index === rows.length - 1)) && (
          <div
            className={cn(
              "pointer-events-none absolute inset-x-1 h-0.5 rounded-full bg-accent",
              dropAt === index ? "-top-px" : "-bottom-px",
            )}
          />
        )}
      </div>
    );
  });
}

/** Rows a section lists until asked for more. */
const SECTION_ROWS = 7;
const SECTION_PAGE_SIZE = 20;

interface SectionData {
  id: string;
  title: string;
  /** Undefined until first loaded. */
  rows: SectionRow[] | undefined;
  /** Shown beside the title; how many match, when more than `rows` holds. */
  total?: number;
  error?: Error | null;
  /** A custom section before it has rules. */
  needsSetup?: boolean;
  /** Left out while it has nothing to list, unless it is the only section showing. */
  hideEmpty?: boolean;
  /** Offered on a right click of the heading, after the items every section has. */
  actions?: MenuItem[];
  /** Lets the rows be dragged into a new order. */
  onMove?: (key: string, to: number) => void;
}

function Section({
  section: { id, title, rows: all, total, error = null, needsSetup = false, hideEmpty = false, actions = [], onMove },
  alone,
  onAloneChange,
  filter,
}: {
  section: SectionData;
  /** Whether this is the only section showing, which lists everything it has. */
  alone: boolean;
  onAloneChange: (alone: boolean) => void;
  filter: string;
}) {
  const [open, setOpen] = useState(true);
  const [visibleCount, setVisibleCount] = useState(SECTION_ROWS);
  const [menuAt, setMenuAt] = useState<{ x: number; y: number } | null>(null);
  const closeMenu = useCallback(() => setMenuAt(null), []);
  const rows = useMemo(
    () => (all && filter ? all.filter((row) => matches(row.haystack, filter)) : (all ?? NO_ROWS)),
    [all, filter],
  );
  // While filtering, sections with no matches only add noise.
  if (filter && !alone && (rows.length === 0 || needsSetup)) return null;
  // Hidden rather than left out, so that the first row to arrive grows in.
  const hidden = hideEmpty && !alone && all?.length === 0;

  // Filtering already narrows the list, so every match shows.
  const limited = !alone && !filter && rows.length > SECTION_ROWS;
  const shown = limited && visibleCount < rows.length ? rows.slice(0, visibleCount) : rows;
  const remaining = Math.max(0, rows.length - shown.length);
  const isExpanded = shown.length > SECTION_ROWS;

  const menu: MenuItem[] = [
    { label: open ? "Collapse" : "Expand", onSelect: () => setOpen(!open) },
    { label: alone ? "Show all sections" : "Show only this section", onSelect: () => onAloneChange(!alone) },
    ...(actions.length > 0 ? (["separator", ...actions] as MenuItem[]) : []),
  ];

  return (
    <div className="mb-3" hidden={hidden}>
      <div
        className="group flex h-6 items-center"
        onContextMenu={(event) => {
          event.preventDefault();
          event.stopPropagation();
          setMenuAt({ x: event.clientX, y: event.clientY });
        }}
      >
        {menuAt && <ContextMenu at={menuAt} items={menu} label={`${title} options`} onClose={closeMenu} />}
        <button
          type="button"
          onClick={() => setOpen((value) => !value)}
          aria-expanded={open}
          className="flex h-full min-w-0 flex-1 items-center gap-1 rounded px-1 text-[11px] font-semibold text-fg-2 hover:text-fg"
        >
          {open ? <ChevronDown size={12} /> : <ChevronRight size={12} />}
          <span className="truncate">{title}</span>
        </button>
        <button
          type="button"
          onClick={() => onAloneChange(!alone)}
          className={cn(
            "shrink-0 rounded px-1.5 text-[11px] text-fg-3 hover:text-fg",
            !alone && "opacity-0 group-hover:opacity-100 focus-visible:opacity-100",
          )}
        >
          {alone ? "Show all" : "Show only"}
        </button>
      </div>
      {open && needsSetup && (
        <button
          type="button"
          onClick={() => showSettings({ section: id })}
          className="px-2 py-1 text-left text-fg-3 hover:text-fg-2"
        >
          Choose what counts in <span className="text-accent">Settings</span>
        </button>
      )}
      {open && !needsSetup && (
        <div className="mt-0.5 flex flex-col gap-px">
          {/* While filtering, the rows' places are not the section's own. */}
          {all && <AnimatedRows rows={shown} filter={filter} onMove={filter ? undefined : onMove} />}
          {limited && (
            <div className="flex items-center gap-2">
              {remaining > 0 && (
                <button
                  type="button"
                  onClick={() => setVisibleCount(shown.length + Math.min(SECTION_PAGE_SIZE, remaining))}
                  className="self-start rounded px-2 py-1 text-[11px] text-fg-3 hover:text-fg-2"
                >
                  Show {remaining} more
                </button>
              )}
              {isExpanded && (
                <button
                  type="button"
                  onClick={() => setVisibleCount(SECTION_ROWS)}
                  className="self-start rounded px-2 py-1 text-[11px] text-fg-3 hover:text-fg-2"
                >
                  Show fewer
                </button>
              )}
            </div>
          )}
          {!all && !error && (
            <div className="px-2 py-1.5">
              <Spinner size={12} />
            </div>
          )}
          {!all && error && <div className="px-2 py-1 text-fg-2">Could not load: {error.message}</div>}
          {all && rows.length === 0 && <div className="px-2 py-1 text-fg-3">Nothing here</div>}
          {!filter && (alone || remaining === 0) && all && total !== undefined && total > all.length && (
            <div className="px-2 py-1 text-[11px] text-fg-3">Showing the {all.length} most recently updated</div>
          )}
        </div>
      )}
    </div>
  );
}

export function Sidebar({ session }: { session: Session }) {
  const inbox = useInbox();
  const syncing = useDelayed(inbox.isFetching);
  const saved = useSavedPulls();
  const pinned = useMemo(() => new Set(saved.pinned.map((pull) => pull.id)), [saved.pinned]);
  const recents = useMemo(() => shownRecents(saved), [saved]);
  const { sidebarSection, sectionOrder, hiddenSections } = usePrefs();
  const client = useQueryClient();
  const pathname = usePathname();
  const [filter, setFilter] = useState("");
  const [emptyMenuAt, setEmptyMenuAt] = useState<{ x: number; y: number } | null>(null);
  const closeEmptyMenu = useCallback(() => setEmptyMenuAt(null), []);
  const sessions = useSessions();
  useEffect(() => {
    if (sessions.data) refreshSavedSessions(sessions.data);
  }, [sessions.data]);

  const allPulls = useMemo(
    () => [
      ...savedPullsOnly(saved.pinned),
      ...savedPullsOnly(saved.recent),
      ...inbox.sections.flatMap((section) => section.data?.pulls ?? []),
    ],
    [saved.pinned, saved.recent, inbox.sections],
  );
  useEffect(() => {
    if (allPulls.length > 0) coalesceSavedSessions(allPulls);
  }, [allPulls, sessions.data]);
  const inDevelopment = useMemo(
    () => (sessions.data ? withoutPinnedSessions(saved, sessionsWithoutPull(sessions.data, allPulls)) : undefined),
    [sessions.data, saved, allPulls],
  );

  // Pull request routes may carry a trailing GitHub tab such as /files.
  const activeHref = pathname.split("/").slice(0, 5).join("/");
  const triageActive = pathname === "/triage";
  const sessionRow = (session: CursorSession): SectionRow => ({
    key: sessionSavedId(session.id),
    haystack: `${session.name} ${session.project ?? ""} ${session.branch ?? ""}`,
    render: () => (
      <SessionRow
        session={session}
        active={sessionHref(session.id) === activeHref}
        pinned={pinned.has(sessionSavedId(session.id))}
      />
    ),
  });
  const pullRow = (pull: PullSummary): SectionRow => ({
    key: pull.id,
    haystack: pullHaystack(pull),
    render: () => <PullRow pull={pull} active={pullHref(pull) === activeHref} pinned={pinned.has(pull.id)} />,
  });
  const pullRows = (pulls: PullSummary[] | undefined) => pulls?.map(pullRow);
  const savedRows = (items: SavedItem[]) =>
    items.map((item) => (isSavedSession(item) ? sessionRow(item.session) : pullRow(item)));

  const unordered: SectionData[] = [
    { id: "pinned", title: "Pinned", rows: savedRows(saved.pinned), hideEmpty: true, onMove: movePin },
    { id: "recents", title: "Recents", rows: savedRows(recents), hideEmpty: true },
    {
      id: CURSOR_SECTION.id,
      title: CURSOR_SECTION.title,
      rows: inDevelopment?.map(sessionRow),
      error: sessions.error,
      // Only a server on the same computer as Cursor has any.
      hideEmpty: true,
      actions: [{ label: "Refresh", onSelect: () => void sessions.refetch() }],
    },
    ...inbox.sections.map((section) => {
      const data = section.data && withoutPinned(saved, section.data);
      return {
        id: section.id,
        title: section.title,
        rows: pullRows(data?.pulls),
        total: data?.total,
        error: section.error,
        needsSetup: section.needsSetup,
        actions: section.needsSetup
          ? []
          : [{ label: "Refresh", onSelect: () => inbox.refreshSection(section.id) }],
      };
    }),
  ];
  const arranged = orderSections(
    sectionOrder,
    unordered.map((section) => section.id),
  );
  const order = arranged.filter((id) => !hiddenSections.includes(id));
  // Sections left out while empty are not a step when moving another past them.
  const listed = new Set(
    unordered
      .filter((section) => order.includes(section.id) && !(section.hideEmpty && section.rows?.length === 0))
      .map((section) => section.id),
  );
  const sections = order.map((id): SectionData => {
    const section = unordered.find((other) => other.id === id)!;
    const up = moveSection(arranged, id, -1, listed);
    const down = moveSection(arranged, id, 1, listed);
    const moves: MenuItem[] = [
      ...(up ? [{ label: "Move up", onSelect: () => setPrefs({ sectionOrder: up }) }] : []),
      ...(down ? [{ label: "Move down", onSelect: () => setPrefs({ sectionOrder: down }) }] : []),
      {
        label: "Hide section",
        onSelect: () =>
          setPrefs({
            hiddenSections: [...hiddenSections, id],
            ...(sidebarSection === id ? { sidebarSection: null } : {}),
          }),
      },
      "separator",
      { label: "Settings", onSelect: () => showSettings({ tab: "sidebar" }) },
    ];
    const actions = section.actions ?? [];
    const separated: MenuItem[] = actions.length > 0 && moves.length > 0 ? ["separator"] : [];
    return { ...section, actions: [...actions, ...separated, ...moves] };
  });
  const alone = sections.find((section) => section.id === sidebarSection);
  const shownSections = alone ? [alone] : sections;

  const signOut = async () => {
    await api.signOut();
    await forgetEverything();
    forgetSavedPulls();
    forgetPlaces();
    client.clear();
    await client.invalidateQueries({ queryKey: keys.session });
  };

  return (
    <aside className="flex h-full min-h-0 flex-col bg-sidebar">
      <div className="flex h-[52px] shrink-0 items-center gap-1 pr-2 pl-3">
        <span className="mr-auto text-sm font-semibold">Pull requests</span>
        <IconButton label="Refresh" onClick={inbox.refresh} disabled={inbox.isFetching}>
          <RefreshCw size={13} className={syncing ? "spin" : undefined} />
        </IconButton>
        <IconButton label="Hide pull requests ([)" onClick={() => setPrefs({ sidebarOpen: false })}>
          <PanelLeftClose size={15} />
        </IconButton>
      </div>

      <div className="px-2 pb-2">
        <label className="flex h-7 items-center gap-1.5 rounded-md border border-line bg-bg/60 px-2 focus-within:border-accent">
          <Search size={13} className="shrink-0 text-fg-3" />
          <input
            value={filter}
            onChange={(event) => setFilter(event.target.value)}
            onKeyDown={(event) => {
              if (event.key === "Escape") {
                setFilter("");
                event.currentTarget.blur();
              }
            }}
            placeholder="Filter"
            className="selectable min-w-0 flex-1 bg-transparent outline-none placeholder:text-fg-3"
          />
        </label>
      </div>

      <nav
        className="min-h-0 flex-1 overflow-y-auto px-2 pb-2"
        aria-label="Pull requests"
        onContextMenu={(event) => {
          if (event.defaultPrevented) return;
          if ((event.target as Element | null)?.closest("a, button, [role='menu']")) return;
          event.preventDefault();
          setEmptyMenuAt({ x: event.clientX, y: event.clientY });
        }}
      >
        {emptyMenuAt && (
          <ContextMenu
            at={emptyMenuAt}
            items={[{ label: "Settings", onSelect: () => showSettings({ tab: "sidebar" }) }]}
            label="Sidebar options"
            onClose={closeEmptyMenu}
          />
        )}
        <div className="mb-2.5 border-b border-line-soft pb-2">
          <Link
            href="/triage"
            aria-current={triageActive ? "page" : undefined}
            className={cn(
              "flex items-center gap-2 rounded-lg px-2 py-1.5 text-[13px] transition-colors",
              triageActive ? "bg-accent font-medium text-accent-fg" : "text-fg hover:bg-hover",
            )}
          >
            <Inbox
              size={14}
              className={cn("shrink-0", triageActive ? "text-accent-fg" : "text-fg-2")}
              aria-hidden
            />
            <span className="min-w-0 flex-1 truncate">Triage</span>
          </Link>
        </div>
        {shownSections.map((section) => (
          <Section
            key={section.id}
            section={section}
            alone={section.id === sidebarSection}
            onAloneChange={(alone) => setPrefs({ sidebarSection: alone ? section.id : null })}
            filter={filter.trim()}
          />
        ))}
      </nav>

      <div className="flex h-10 shrink-0 items-center gap-2 border-t border-line-soft px-3">
        <Avatar src={session.viewer.avatarUrl} name={session.viewer.login} size={18} />
        <span className="truncate text-fg-2">{session.viewer.login}</span>
        <IconButton label="Settings" className="ml-auto size-6" onClick={() => showSettings()}>
          <Settings size={13} />
        </IconButton>
        {session.source === "cookie" && (
          <IconButton label="Sign out" className="size-6" onClick={() => void signOut()}>
            <LogOut size={13} />
          </IconButton>
        )}
      </div>
    </aside>
  );
}
