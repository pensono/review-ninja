"use client";

import { useQueryClient } from "@tanstack/react-query";
import {
  ChevronDown,
  ChevronRight,
  CircleDot,
  LogOut,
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
import { useCallback, useMemo, useState } from "react";

import { showSettings } from "@/components/settings-dialog";
import { Avatar, ContextMenu, IconButton, PullStateIcon, Spinner, type MenuItem } from "@/components/ui";
import { api, keys, type Session } from "@/lib/api";
import { stateActions } from "@/lib/github/merge";
import type { CheckState, PullSummary, ReviewDecision } from "@/lib/github/types";
import { useInbox } from "@/lib/inbox";
import { setPrefs, usePrefs } from "@/lib/prefs";
import { pullQueryOptions, usePullStateChange } from "@/lib/pull-hooks";
import { forgetPlaces } from "@/lib/pull-places";
import { forgetSavedPulls, shownRecents, togglePin, useSavedPulls, withoutPinned } from "@/lib/saved-pulls";
import { moveSection, orderSections } from "@/lib/sections";
import { forgetEverything } from "@/lib/sync";
import { useDelayed } from "@/lib/use-delayed";
import { cn, pullHref, timeAgo } from "@/lib/util";

function matches(pull: PullSummary, query: string): boolean {
  const haystack = `${pull.title} ${pull.owner}/${pull.repo}#${pull.number} ${pull.author?.login ?? ""}`;
  return query
    .toLowerCase()
    .split(/\s+/)
    .every((word) => haystack.toLowerCase().includes(word));
}

/** Approved or changes requested; nothing while a review is still needed. */
function ReviewBadge({ decision, active }: { decision: ReviewDecision; active: boolean }) {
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
function ChecksBadge({ state, active }: { state: CheckState; active: boolean }) {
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

function PullRow({ pull, active, pinned }: { pull: PullSummary; active: boolean; pinned: boolean }) {
  const client = useQueryClient();
  const changeState = usePullStateChange();
  const [menuAt, setMenuAt] = useState<{ x: number; y: number } | null>(null);
  const closeMenu = useCallback(() => setMenuAt(null), []);
  const menu: MenuItem[] = stateActions(pull).map(({ label, action }) => ({
    label,
    onSelect: () => void changeState(pull, action).catch(() => {}),
  }));
  return (
    <div
      className="group relative"
      onContextMenu={(event) => {
        if (menu.length === 0) return;
        event.preventDefault();
        setMenuAt({ x: event.clientX, y: event.clientY });
      }}
    >
      {menuAt && <ContextMenu at={menuAt} items={menu} label={`${pull.title} options`} onClose={closeMenu} />}
      <Link
        href={pullHref(pull)}
        // Route data is fetched by the client; warm that cache rather than the router's.
        prefetch={false}
        onMouseEnter={() => void client.prefetchQuery(pullQueryOptions(pull))}
        aria-current={active ? "page" : undefined}
        className={cn(
          "flex flex-col gap-px rounded-md px-2 py-1.5",
          active ? "bg-accent text-accent-fg" : "hover:bg-hover",
        )}
      >
        <span className="flex items-center gap-1.5">
          {!active && <PullStateIcon state={pull.state} isDraft={pull.isDraft} size={12} />}
          <span className="truncate font-medium">{pull.title}</span>
          <span className="ml-auto flex shrink-0 items-center gap-1.5 text-[11px]">
            <ReviewBadge decision={pull.reviewDecision} active={active} />
            <ChecksBadge state={pull.checkState} active={active} />
          </span>
        </span>
        <span className={cn("flex items-center gap-1.5 text-[11px]", active ? "text-accent-fg/80" : "text-fg-2")}>
          <span className="truncate">{pull.repo}</span>
          <span className="-ml-0.5 shrink-0">#{pull.number}</span>
          <span className="ml-auto min-w-0 truncate pl-2">{pull.author?.login ?? "ghost"}</span>
          {/* A fixed width keeps the authors of every row in line. */}
          <span className="w-7 shrink-0 text-right tabular-nums">{timeAgo(pull.updatedAt)}</span>
        </span>
      </Link>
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
    </div>
  );
}

const NO_PULLS: PullSummary[] = [];

/** Rows a section lists until asked for more. */
const SECTION_ROWS = 7;

interface SectionData {
  id: string;
  title: string;
  /** Undefined until first loaded. */
  pulls: PullSummary[] | undefined;
  /** Shown beside the title; how many match, when more than `pulls` holds. */
  total?: number;
  error?: Error | null;
  /** A custom section before it has rules. */
  needsSetup?: boolean;
  /** Left out while it has nothing to list, unless it is the only section showing. */
  hideEmpty?: boolean;
  /** Offered on a right click of the heading, after the items every section has. */
  actions?: MenuItem[];
}

function Section({
  section: { id, title, pulls: all, total, error = null, needsSetup = false, hideEmpty = false, actions = [] },
  alone,
  onAloneChange,
  filter,
  activeHref,
  pinned,
}: {
  section: SectionData;
  /** Whether this is the only section showing, which lists everything it has. */
  alone: boolean;
  onAloneChange: (alone: boolean) => void;
  filter: string;
  activeHref: string;
  pinned: ReadonlySet<string>;
}) {
  const [open, setOpen] = useState(true);
  const [expanded, setExpanded] = useState(false);
  const [menuAt, setMenuAt] = useState<{ x: number; y: number } | null>(null);
  const closeMenu = useCallback(() => setMenuAt(null), []);
  const pulls = useMemo(
    () => (all && filter ? all.filter((pull) => matches(pull, filter)) : (all ?? NO_PULLS)),
    [all, filter],
  );
  // While filtering, sections with no matches only add noise.
  if (filter && !alone && (pulls.length === 0 || needsSetup)) return null;
  if (hideEmpty && !alone && all?.length === 0) return null;

  // Filtering already narrows the list, so every match shows.
  const limited = !alone && !filter && pulls.length > SECTION_ROWS;
  const shown = limited && !expanded ? pulls.slice(0, SECTION_ROWS) : pulls;

  const menu: MenuItem[] = [
    { label: open ? "Collapse" : "Expand", onSelect: () => setOpen(!open) },
    { label: alone ? "Show all sections" : "Show only this section", onSelect: () => onAloneChange(!alone) },
    ...(actions.length > 0 ? (["separator", ...actions] as MenuItem[]) : []),
  ];

  return (
    <div className="mb-3">
      <div
        className="group flex h-6 items-center"
        onContextMenu={(event) => {
          event.preventDefault();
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
          {shown.map((pull) => (
            <PullRow key={pull.id} pull={pull} active={pullHref(pull) === activeHref} pinned={pinned.has(pull.id)} />
          ))}
          {limited && (
            <button
              type="button"
              onClick={() => setExpanded((value) => !value)}
              className="self-start rounded px-2 py-1 text-[11px] text-fg-3 hover:text-fg-2"
            >
              {expanded ? "Show fewer" : `Show ${pulls.length - SECTION_ROWS} more`}
            </button>
          )}
          {!all && !error && (
            <div className="px-2 py-1.5">
              <Spinner size={12} />
            </div>
          )}
          {!all && error && <div className="px-2 py-1 text-fg-2">Could not load: {error.message}</div>}
          {all && pulls.length === 0 && <div className="px-2 py-1 text-fg-3">Nothing here</div>}
          {!filter && (alone || expanded) && all && total !== undefined && total > all.length && (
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

  const unordered: SectionData[] = [
    { id: "pinned", title: "Pinned", pulls: saved.pinned, hideEmpty: true },
    { id: "recents", title: "Recents", pulls: recents, hideEmpty: true },
    ...inbox.sections.map((section) => {
      const data = section.data && withoutPinned(saved, section.data);
      return {
        id: section.id,
        title: section.title,
        pulls: data?.pulls,
        total: data?.total,
        error: section.error,
        needsSetup: section.needsSetup,
        actions: [
          ...(section.needsSetup ? [] : [{ label: "Refresh", onSelect: () => inbox.refreshSection(section.id) }]),
          ...(section.custom
            ? [{ label: "Edit section…", onSelect: () => showSettings({ section: section.id }) }]
            : []),
        ],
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
      .filter((section) => order.includes(section.id) && !(section.hideEmpty && section.pulls?.length === 0))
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
    ];
    const actions = section.actions ?? [];
    const separated: MenuItem[] = actions.length > 0 && moves.length > 0 ? ["separator"] : [];
    return { ...section, actions: [...actions, ...separated, ...moves] };
  });
  const alone = sections.find((section) => section.id === sidebarSection);
  const shownSections = alone ? [alone] : sections;

  // Pull request routes may carry a trailing GitHub tab such as /files.
  const activeHref = pathname.split("/").slice(0, 5).join("/");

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

      <nav className="min-h-0 flex-1 overflow-y-auto px-2 pb-2" aria-label="Pull requests">
        {shownSections.map((section) => (
          <Section
            key={section.id}
            section={section}
            alone={section.id === sidebarSection}
            onAloneChange={(alone) => setPrefs({ sidebarSection: alone ? section.id : null })}
            filter={filter.trim()}
            activeHref={activeHref}
            pinned={pinned}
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
