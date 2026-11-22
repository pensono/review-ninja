"use client";

import { useQueryClient } from "@tanstack/react-query";
import { ChevronDown, ChevronRight, LogOut, PanelLeftClose, RefreshCw, Search, Settings } from "lucide-react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { useMemo, useState } from "react";

import { showSettings } from "@/components/settings-dialog";
import { Avatar, CheckIcon, IconButton, PullStateIcon, ReviewStateIcon, Spinner } from "@/components/ui";
import { api, keys, type Session } from "@/lib/api";
import type { PullSummary } from "@/lib/github/types";
import { forgetInbox, useInbox, type InboxState } from "@/lib/inbox";
import { setPrefs } from "@/lib/prefs";
import { pullQueryOptions } from "@/lib/pull-hooks";
import { cn, pullHref, timeAgo } from "@/lib/util";

function matches(pull: PullSummary, query: string): boolean {
  const haystack = `${pull.title} ${pull.owner}/${pull.repo}#${pull.number} ${pull.author?.login ?? ""}`;
  return query
    .toLowerCase()
    .split(/\s+/)
    .every((word) => haystack.toLowerCase().includes(word));
}

function PullRow({ pull, active }: { pull: PullSummary; active: boolean }) {
  const client = useQueryClient();
  return (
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
      </span>
      <span className={cn("flex items-center gap-1.5 text-[11px]", active ? "text-accent-fg/80" : "text-fg-2")}>
        <span className="truncate">
          {pull.repo} #{pull.number}
        </span>
        <span className={active ? "text-accent-fg/60" : "text-fg-3"}>·</span>
        <span className="truncate">{pull.author?.login ?? "ghost"}</span>
        <span className="ml-auto flex shrink-0 items-center gap-1.5">
          {!active && pull.reviewDecision && pull.reviewDecision !== "REVIEW_REQUIRED" && (
            <ReviewStateIcon state={pull.reviewDecision} size={11} />
          )}
          {!active && <CheckIcon state={pull.checkState} size={11} />}
          <span className="tabular-nums">{timeAgo(pull.updatedAt)}</span>
        </span>
      </span>
    </Link>
  );
}

const NO_PULLS: PullSummary[] = [];

function Section({
  section,
  filter,
  activeHref,
}: {
  section: InboxState["sections"][number];
  filter: string;
  activeHref: string;
}) {
  const [open, setOpen] = useState(true);
  const all = section.data?.pulls ?? NO_PULLS;
  const total = section.data?.total;
  const pulls = useMemo(
    () => (filter ? all.filter((pull) => matches(pull, filter)) : all),
    [all, filter],
  );
  // While filtering, sections with no matches only add noise.
  if (filter && pulls.length === 0) return null;

  return (
    <div className="mb-3">
      <button
        type="button"
        onClick={() => setOpen((value) => !value)}
        aria-expanded={open}
        className="flex h-6 w-full items-center gap-1 rounded px-1 text-[11px] font-semibold text-fg-2 hover:text-fg"
      >
        {open ? <ChevronDown size={12} /> : <ChevronRight size={12} />}
        <span>{section.title}</span>
        <span className="font-normal text-fg-3 tabular-nums">{filter ? pulls.length : total}</span>
      </button>
      {open && (
        <div className="mt-0.5 flex flex-col gap-px">
          {pulls.map((pull) => (
            <PullRow key={pull.id} pull={pull} active={pullHref(pull) === activeHref} />
          ))}
          {!section.data && !section.error && (
            <div className="px-2 py-1.5">
              <Spinner size={12} />
            </div>
          )}
          {!section.data && section.error && (
            <div className="px-2 py-1 text-fg-2">Could not load: {section.error.message}</div>
          )}
          {section.data && pulls.length === 0 && <div className="px-2 py-1 text-fg-3">Nothing here</div>}
          {!filter && total !== undefined && total > all.length && (
            <div className="px-2 py-1 text-[11px] text-fg-3">Showing the {all.length} most recently updated</div>
          )}
        </div>
      )}
    </div>
  );
}

export function Sidebar({ session }: { session: Session }) {
  const inbox = useInbox();
  const client = useQueryClient();
  const pathname = usePathname();
  const [filter, setFilter] = useState("");

  // Pull request routes may carry a trailing GitHub tab such as /files.
  const activeHref = pathname.split("/").slice(0, 5).join("/");

  const signOut = async () => {
    await api.signOut();
    forgetInbox();
    client.clear();
    await client.invalidateQueries({ queryKey: keys.session });
  };

  return (
    <aside className="flex h-full min-h-0 flex-col bg-sidebar">
      <div className="flex h-[52px] shrink-0 items-center gap-1 pr-2 pl-3">
        <span className="mr-auto text-sm font-semibold">Pull requests</span>
        <IconButton label="Refresh" onClick={inbox.refresh} disabled={inbox.isFetching}>
          <RefreshCw size={13} className={inbox.isFetching ? "spin" : undefined} />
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
        {inbox.sections.map((section) => (
          <Section key={section.id} section={section} filter={filter.trim()} activeHref={activeHref} />
        ))}
      </nav>

      <div className="flex h-10 shrink-0 items-center gap-2 border-t border-line-soft px-3">
        <Avatar src={session.viewer.avatarUrl} name={session.viewer.login} size={18} />
        <span className="truncate text-fg-2">{session.viewer.login}</span>
        <IconButton label="Settings" className="ml-auto size-6" onClick={showSettings}>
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
