"use client";

import { useQueries, useQuery, useQueryClient } from "@tanstack/react-query";
import {
  Check,
  Inbox,
  MoreHorizontal,
  PanelLeftOpen,
  Pin,
  PinOff,
  Plus,
  SlidersHorizontal,
  Sparkles,
  X,
} from "lucide-react";
import Link from "next/link";
import { useEffect, useMemo, useRef, useState } from "react";

import { ChecksBadge, CommentsBadge, ReviewBadge } from "@/components/sidebar";
import {
  LabelPill,
  normalizeLabelHex,
  RepoLabel,
  TogglePillPicker,
} from "@/components/token-selector";
import {
  Ago,
  Avatar,
  Button,
  ContextMenu,
  IconButton,
  PullStateIcon,
  Spinner,
  useAnchoredMenu,
  type MenuItem,
} from "@/components/ui";
import { api, keys } from "@/lib/api";
import type { InboxSection, PullSummary } from "@/lib/github/types";
import { setPrefs, usePrefs } from "@/lib/prefs";
import { isOrgScope } from "@/lib/priority";
import { pullQueryOptions } from "@/lib/pull-hooks";
import { savedPullsOnly, togglePin, useSavedPulls } from "@/lib/saved-pulls";
import {
  applyRawTriageQuery,
  createTriageList,
  filterTriagePulls,
  horizontalTabOrigins,
  isTriageListConfigured,
  reorderHorizontalTabs,
  triageDisplayName,
  triageParams,
  triageSeedRawQuery,
  triageTabLabel,
  type TriageAuthorFilter,
  type TriageDraftFilter,
  type TriageFilterMode,
  type TriageList,
  type TriageRowStyle,
  type TriageSort,
} from "@/lib/triage";
import { cn, pullHref } from "@/lib/util";

const STALE_MS = 2 * 60_000;
const SUGGESTIONS_STALE_MS = 10 * 60_000;

type RepoPrefixStyle = "none" | "repo" | "owner-repo";

function SegmentedPicker<T extends string>({
  label,
  value,
  options,
  onChange,
}: {
  label: string;
  value: T;
  options: readonly { value: T; label: string }[];
  onChange: (next: T) => void;
}) {
  return (
    <div
      role="radiogroup"
      aria-label={label}
      className="inline-flex flex-wrap items-center gap-0.5 rounded-[7px] bg-fg/[0.06] p-0.5"
    >
      {options.map((option) => {
        const active = value === option.value;
        return (
          <button
            key={option.value}
            type="button"
            role="radio"
            aria-checked={active}
            onClick={() => {
              if (!active) onChange(option.value);
            }}
            className={cn(
              "rounded-[5px] px-2.5 py-[3px] text-xs font-medium whitespace-nowrap transition-colors",
              active ? "bg-surface text-fg shadow-xs" : "text-fg-2 hover:text-fg",
            )}
          >
            {option.label}
          </button>
        );
      })}
    </div>
  );
}

const AUTHOR_OPTIONS: readonly { value: TriageAuthorFilter; label: string }[] = [
  { value: "anyone", label: "Anyone" },
  { value: "excludeMe", label: "Others" },
  { value: "onlyMe", label: "Mine" },
  { value: "reviewRequested", label: "Review requested" },
];

const DRAFT_OPTIONS: readonly { value: TriageDraftFilter; label: string }[] = [
  { value: "include", label: "All open" },
  { value: "readyOnly", label: "Ready only" },
  { value: "draftsOnly", label: "Drafts only" },
];

const SORT_OPTIONS: readonly { value: TriageSort; label: string }[] = [
  { value: "updated", label: "Recently updated" },
  { value: "created", label: "Newest" },
];

export function TriageListEditor({
  list,
  onChange,
  onDone,
  showNameField = false,
  onDelete,
  className = "border-b border-line-soft",
}: {
  list: TriageList;
  onChange: (next: TriageList) => void;
  onDone: () => void;
  showNameField?: boolean;
  onDelete?: () => void;
  className?: string;
}) {
  const [nameDraft, setNameDraft] = useState(list.name);
  const [seenName, setSeenName] = useState(list.name);
  if (list.name !== seenName) {
    setSeenName(list.name);
    setNameDraft(list.name);
  }

  const [rawDraft, setRawDraft] = useState(() => list.rawQuery || triageSeedRawQuery(list));
  const [seenRaw, setSeenRaw] = useState(list.rawQuery);
  if (list.rawQuery !== seenRaw) {
    setSeenRaw(list.rawQuery);
    if (list.rawQuery) setRawDraft(list.rawQuery);
  }
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const [titleDraft, setTitleDraft] = useState("");

  const commitName = () => {
    const trimmed = nameDraft.trim();
    if (trimmed !== list.name) {
      onChange({ ...list, name: trimmed });
    }
  };

  const commitRaw = () => {
    if (!list.useRawQuery) return;
    const trimmed = rawDraft.trim();
    if (trimmed !== list.rawQuery) {
      onChange({ ...list, rawQuery: trimmed });
    }
  };

  const appendTitleFilter = (base: TriageList, draft: string): TriageList => {
    const trimmed = draft.trim();
    if (!trimmed) return base;
    const lower = trimmed.toLowerCase();
    if (base.titleFilters.some((existing) => existing.toLowerCase() === lower)) return base;
    return { ...base, titleFilters: [...base.titleFilters, trimmed] };
  };

  const commitTitleDraft = () => {
    const next = appendTitleFilter(list, titleDraft);
    setTitleDraft("");
    if (next !== list) onChange(next);
  };

  const removeTitleFilter = (term: string) => {
    onChange({ ...list, titleFilters: list.titleFilters.filter((existing) => existing !== term) });
  };

  const commitAll = () => {
    let next = list;
    if (showNameField) {
      const trimmedName = nameDraft.trim();
      if (trimmedName !== next.name) next = { ...next, name: trimmedName };
    }
    if (next.useRawQuery) {
      const trimmedRaw = rawDraft.trim();
      if (trimmedRaw !== next.rawQuery) next = { ...next, rawQuery: trimmedRaw };
    } else if (titleDraft.trim()) {
      next = appendTitleFilter(next, titleDraft);
      setTitleDraft("");
    }
    if (next !== list) onChange(next);
  };

  const toggleQueryMode = () => {
    if (list.useRawQuery) {
      onChange(applyRawTriageQuery(list, rawDraft));
    } else {
      const withDraft = appendTitleFilter(list, titleDraft);
      if (titleDraft) setTitleDraft("");
      const seeded = triageSeedRawQuery(withDraft);
      setRawDraft(seeded);
      onChange({ ...withDraft, rawQuery: seeded, useRawQuery: true });
      requestAnimationFrame(() => textareaRef.current?.focus());
    }
  };

  return (
    <div className={cn("@container bg-sidebar/30 text-xs", className)}>
      {list.useRawQuery ? (
        <div className="flex flex-col gap-2.5 px-4 py-3.5">
          {showNameField && (
            <div className="flex items-center gap-3">
              <label htmlFor={`triage-name-${list.id}`} className="shrink-0 text-fg-2">
                Name
              </label>
              <input
                id={`triage-name-${list.id}`}
                value={nameDraft}
                placeholder={triageDisplayName(list)}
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
            </div>
          )}
          <div className="flex flex-col gap-1.5">
            <textarea
              ref={textareaRef}
              value={rawDraft}
              placeholder="is:pr is:open archived:false repo:owner/repo sort:updated-desc"
              aria-label="GitHub search query"
              spellCheck={false}
              autoComplete="off"
              rows={3}
              onChange={(event) => setRawDraft(event.target.value)}
              onBlur={commitRaw}
              onKeyDown={(event) => {
                if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
                  event.preventDefault();
                  commitAll();
                  onDone();
                }
              }}
              className="selectable w-full resize-y rounded-md border border-line bg-bg px-2.5 py-2 font-mono text-xs leading-relaxed text-fg outline-none placeholder:text-fg-3 focus:border-accent"
            />
            <span className="text-[11.5px] text-fg-3">
              Edit is:pr, is:open, sort:, or any GitHub qualifier directly.
            </span>
          </div>
        </div>
      ) : (
        <div className="grid grid-cols-1 gap-x-3 gap-y-2.5 px-4 py-3.5 sm:grid-cols-[88px_1fr] sm:items-center">
          {showNameField && (
            <>
              <label htmlFor={`triage-name-${list.id}`} className="text-fg-2 sm:text-right">
                Name
              </label>
              <input
                id={`triage-name-${list.id}`}
                value={nameDraft}
                placeholder={triageDisplayName(list)}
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
            </>
          )}

          <span className="text-fg-2 sm:self-start sm:pt-1 sm:text-right">Repositories</span>
          <div className="flex flex-col items-start gap-1.5 @[560px]:flex-row @[560px]:gap-2">
            <select
              aria-label="Repositories filter mode"
              value={list.reposMode}
              onChange={(event) =>
                onChange({ ...list, reposMode: event.target.value as TriageFilterMode })
              }
              className="h-6 w-[88px] shrink-0 rounded-md border border-line bg-bg px-2 text-xs text-fg outline-none focus:border-accent"
            >
              <option value="include">Include</option>
              <option value="exclude">Exclude</option>
            </select>
            <TogglePillPicker
              kind="repos"
              placeholder="Filter or type owner/repo…"
              values={list.repos}
              onChange={(repos) => onChange({ ...list, repos })}
            />
          </div>

          <span className="text-fg-2 sm:text-right">Authors</span>
          <div>
            <SegmentedPicker
              label="Authors"
              value={list.authors}
              options={AUTHOR_OPTIONS}
              onChange={(authors) => onChange({ ...list, authors })}
            />
          </div>

          <span className="text-fg-2 sm:self-start sm:pt-1 sm:text-right">People</span>
          <div className="flex flex-col items-start gap-1.5 @[560px]:flex-row @[560px]:gap-2">
            <select
              aria-label="People filter mode"
              value={list.peopleMode}
              onChange={(event) =>
                onChange({ ...list, peopleMode: event.target.value as TriageFilterMode })
              }
              className="h-6 w-[88px] shrink-0 rounded-md border border-line bg-bg px-2 text-xs text-fg outline-none focus:border-accent"
            >
              <option value="include">Include</option>
              <option value="exclude">Exclude</option>
            </select>
            <TogglePillPicker
              kind="people"
              placeholder="Filter or type username…"
              values={list.people}
              listedRepos={list.reposMode === "include" ? list.repos : []}
              onChange={(people) => onChange({ ...list, people })}
            />
          </div>

          <span className="text-fg-2 sm:self-start sm:pt-1 sm:text-right">Labels</span>
          <div className="flex flex-col items-start gap-1.5 @[560px]:flex-row @[560px]:gap-2">
            <select
              aria-label="Labels filter mode"
              value={list.labelsMode}
              onChange={(event) =>
                onChange({ ...list, labelsMode: event.target.value as TriageFilterMode })
              }
              className="h-6 w-[88px] shrink-0 rounded-md border border-line bg-bg px-2 text-xs text-fg outline-none focus:border-accent"
            >
              <option value="include">Include</option>
              <option value="exclude">Exclude</option>
            </select>
            <TogglePillPicker
              kind="labels"
              placeholder="Filter or type label…"
              values={list.labels}
              listedRepos={list.reposMode === "include" ? list.repos : []}
              onChange={(labels) => onChange({ ...list, labels })}
            />
          </div>

          <span className="text-fg-2 sm:self-start sm:pt-1 sm:text-right">Title</span>
          <div className="flex flex-col items-start gap-1.5 @[560px]:flex-row @[560px]:gap-2">
            <select
              aria-label="Title filter mode"
              value={list.titleFiltersMode}
              onChange={(event) =>
                onChange({ ...list, titleFiltersMode: event.target.value as TriageFilterMode })
              }
              className="h-6 w-[88px] shrink-0 rounded-md border border-line bg-bg px-2 text-xs text-fg outline-none focus:border-accent"
            >
              <option value="include">Include</option>
              <option value="exclude">Exclude</option>
            </select>
            <div className="flex min-w-0 flex-1 flex-col gap-1.5">
              <input
                aria-label="Title substrings"
                value={titleDraft}
                placeholder="Type substring, press Enter…"
                spellCheck={false}
                autoComplete="off"
                onChange={(event) => setTitleDraft(event.target.value)}
                onBlur={commitTitleDraft}
                onKeyDown={(event) => {
                  if (event.key === "Enter") {
                    event.preventDefault();
                    commitTitleDraft();
                  } else if (event.key === "Backspace" && !titleDraft && list.titleFilters.length > 0) {
                    event.preventDefault();
                    removeTitleFilter(list.titleFilters[list.titleFilters.length - 1]);
                  }
                }}
                className="selectable h-6 w-full rounded-md border border-line bg-bg px-2 text-xs text-fg outline-none placeholder:text-fg-3 focus:border-accent"
              />
              {list.titleFilters.length > 0 && (
                <div className="flex flex-wrap items-center gap-1.5">
                  {list.titleFilters.map((term) => (
                    <span
                      key={term}
                      className="inline-flex h-6 max-w-full items-center gap-1 rounded-full border border-accent/40 bg-accent-soft px-2.5 pr-1.5 text-xs font-medium text-accent"
                    >
                      <span className="truncate">{term}</span>
                      <button
                        type="button"
                        onClick={() => removeTitleFilter(term)}
                        aria-label={`Remove ${term}`}
                        title={`Remove ${term}`}
                        className="inline-flex size-3.5 shrink-0 items-center justify-center rounded-full text-accent/75 transition-colors hover:bg-accent/15 hover:text-accent"
                      >
                        <X size={10} aria-hidden />
                      </button>
                    </span>
                  ))}
                </div>
              )}
            </div>
          </div>

          <span className="text-fg-2 sm:text-right">Drafts</span>
          <div>
            <SegmentedPicker
              label="Drafts"
              value={list.drafts}
              options={DRAFT_OPTIONS}
              onChange={(drafts) => onChange({ ...list, drafts })}
            />
          </div>

          <span className="text-fg-2 sm:text-right">Sort</span>
          <div>
            <SegmentedPicker
              label="Sort"
              value={list.sort}
              options={SORT_OPTIONS}
              onChange={(sort) => onChange({ ...list, sort })}
            />
          </div>
        </div>
      )}

      <div className="flex items-center justify-between border-t border-line-soft px-4 py-2">
        <div className="flex items-center gap-3.5">
          <button
            type="button"
            onClick={toggleQueryMode}
            className="text-xs text-fg-2 transition-colors hover:text-fg"
          >
            {list.useRawQuery ? "← Use visual filters" : "Use GitHub query…"}
          </button>

          {onDelete && (
            <button
              type="button"
              onClick={onDelete}
              className="text-xs text-del transition-opacity hover:opacity-80"
            >
              Delete list
            </button>
          )}
        </div>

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

function TriagePullRow({
  pull,
  pinned,
  prefixStyle,
  sort,
  rowStyle,
}: {
  pull: PullSummary;
  pinned: boolean;
  prefixStyle: RepoPrefixStyle;
  sort: TriageSort;
  rowStyle: TriageRowStyle;
}) {
  const client = useQueryClient();
  const timestamp = sort === "created" ? pull.createdAt : pull.updatedAt;
  const hasBadges =
    Boolean(pull.reviewDecision) || Boolean(pull.checkState) || (pull.openThreadCount ?? 0) > 0;

  const pinButton = (
    <button
      type="button"
      onClick={() => togglePin(pull)}
      aria-pressed={pinned}
      aria-label={pinned ? `Unpin #${pull.number}` : `Pin #${pull.number}`}
      title={pinned ? "Unpin from sidebar" : "Pin to sidebar"}
      className={cn(
        "inline-flex size-6 shrink-0 items-center justify-center rounded-md transition-[opacity,background-color,color]",
        pinned
          ? "text-accent opacity-100 hover:bg-accent-soft"
          : "text-fg-3 opacity-0 hover:bg-hover hover:text-fg focus-visible:opacity-100 group-hover:opacity-100",
      )}
    >
      <Pin size={12.5} className={pinned ? "fill-current" : undefined} aria-hidden />
    </button>
  );

  if (rowStyle === "compact") {
    return (
      <div className="group flex items-center gap-2 py-1.5 pr-4 pl-2.5 transition-colors hover:bg-hover/65">
        {pinButton}
        <Link
          href={pullHref(pull)}
          prefetch={false}
          onMouseEnter={() => void client.prefetchQuery(pullQueryOptions(pull))}
          className="flex min-w-0 flex-1 items-center gap-2"
        >
          <span className="shrink-0">
            <PullStateIcon state={pull.state} isDraft={pull.isDraft} size={13} />
          </span>
          <span className="w-11 shrink-0 font-mono text-[11px] tabular-nums text-fg-3">
            #{pull.number}
          </span>
          <span className="min-w-0 flex-1 truncate text-[12.5px] font-medium text-fg transition-colors group-hover:text-accent">
            {pull.title}
          </span>
          {pull.isDraft && (
            <span className="shrink-0 rounded border border-line px-1.5 py-px text-[10px] font-medium text-fg-2">
              Draft
            </span>
          )}
          {pull.labels && pull.labels.length > 0 && (
            <span className="hidden shrink-0 items-center gap-1 sm:inline-flex">
              {pull.labels.slice(0, 4).map((label) => {
                const hex = normalizeLabelHex(label.color);
                return (
                  <span
                    key={label.name}
                    title={label.name}
                    className="size-[7px] shrink-0 rounded-full"
                    style={{ backgroundColor: hex ?? "var(--fg-3)" }}
                  />
                );
              })}
            </span>
          )}
          <span className="flex shrink-0 items-center gap-2 text-[11px]">
            {hasBadges && (
              <span className="inline-flex items-center gap-2">
                <ReviewBadge decision={pull.reviewDecision} active={false} />
                <ChecksBadge state={pull.checkState} active={false} />
                <CommentsBadge count={pull.openThreadCount} active={false} />
              </span>
            )}
            {prefixStyle !== "none" && (
              <span className="hidden max-w-[130px] truncate text-[11px] text-fg-3 md:inline">
                {prefixStyle === "owner-repo" ? `${pull.owner}/${pull.repo}` : pull.repo}
              </span>
            )}
            {pull.author && (
              <span title={pull.author.login} className="shrink-0">
                <Avatar src={pull.author.avatarUrl} name={pull.author.login} size={15} />
              </span>
            )}
            <span className="w-8 shrink-0 text-right text-[11.5px] tabular-nums text-fg-3">
              <Ago at={timestamp} />
            </span>
          </span>
        </Link>
      </div>
    );
  }

  return (
    <div className="group flex items-start gap-2.5 py-2.5 pr-4 pl-2.5 transition-colors hover:bg-hover/65">
      <div className="-mt-0.5 shrink-0">{pinButton}</div>
      <Link
        href={pullHref(pull)}
        prefetch={false}
        onMouseEnter={() => void client.prefetchQuery(pullQueryOptions(pull))}
        className="flex min-w-0 flex-1 items-start justify-between gap-4"
      >
        <span className="min-w-0 flex-1">
          <span className="flex items-center gap-1.5">
            <span className="shrink-0">
              <PullStateIcon state={pull.state} isDraft={pull.isDraft} size={14} />
            </span>
            <span className="truncate text-[13px] font-medium text-fg transition-colors group-hover:text-accent">
              {pull.title}
            </span>
            {pull.isDraft && (
              <span className="shrink-0 rounded border border-line px-1.5 py-px text-[10px] font-medium text-fg-2">
                Draft
              </span>
            )}
          </span>
          <span className="mt-1 flex flex-wrap items-center gap-x-1.5 gap-y-0.5 text-[11.5px] text-fg-2">
            {prefixStyle === "none" ? (
              <span className="font-mono text-[11px] text-fg-2">#{pull.number}</span>
            ) : (
              <span className="inline-flex items-center gap-1">
                <span className="text-fg-2">
                  {prefixStyle === "owner-repo" ? `${pull.owner}/${pull.repo}` : pull.repo}
                </span>
                <span className="font-mono text-[11px] text-fg-3">#{pull.number}</span>
              </span>
            )}
            <span aria-hidden className="text-fg-3/70">
              ·
            </span>
            <span className="inline-flex items-center gap-1">
              {pull.author && <Avatar src={pull.author.avatarUrl} name={pull.author.login} size={13} />}
              <span>{pull.author?.login ?? "ghost"}</span>
            </span>
            {pull.labels && pull.labels.length > 0 && (
              <span className="inline-flex flex-wrap items-center gap-1 pl-1">
                {pull.labels.slice(0, 4).map((label) => (
                  <LabelPill key={label.name} name={label.name} color={label.color} />
                ))}
                {pull.labels.length > 4 && (
                  <span className="text-[10px] font-medium text-fg-3">+{pull.labels.length - 4}</span>
                )}
              </span>
            )}
          </span>
        </span>

        <span className="flex shrink-0 flex-col items-end gap-1 pt-px">
          <span className="text-[11.5px] tabular-nums text-fg-3">
            <Ago at={timestamp} phrase />
          </span>
          {hasBadges && (
            <span className="inline-flex items-center gap-2 text-[11px]">
              <ReviewBadge decision={pull.reviewDecision} active={false} />
              <ChecksBadge state={pull.checkState} active={false} />
              <CommentsBadge count={pull.openThreadCount} active={false} />
            </span>
          )}
        </span>
      </Link>
    </div>
  );
}

function TriageEmptyState({
  configured,
  hiddenPinnedCount,
  editing,
  onConfigure,
}: {
  configured: boolean;
  hiddenPinnedCount: number;
  editing: boolean;
  onConfigure: () => void;
}) {
  const title = !configured
    ? "No Filters Configured"
    : hiddenPinnedCount > 0
      ? "All Matching Pull Requests Are Pinned"
      : "No Matching Pull Requests";
  const subtitle = !configured
    ? "Add repositories, an author filter, or a GitHub query to populate this list."
    : hiddenPinnedCount > 0
      ? `${hiddenPinnedCount} matching ${hiddenPinnedCount === 1 ? "pull request is" : "pull requests are"} hidden because pinned pull requests are hidden in Settings.`
      : editing
        ? "Adjust the filters above to broaden this list."
        : "No open pull requests match this list’s current filters.";

  return (
    <div className="flex flex-col items-center justify-center text-center">
      <div className="mb-2.5 text-fg-3/70" aria-hidden>
        {!configured ? (
          <SlidersHorizontal size={editing ? 24 : 32} strokeWidth={1.4} />
        ) : hiddenPinnedCount > 0 ? (
          <PinOff size={editing ? 24 : 32} strokeWidth={1.4} />
        ) : (
          <Inbox size={editing ? 24 : 32} strokeWidth={1.4} />
        )}
      </div>
      <h2 className={cn("font-semibold text-fg", editing ? "text-[13.5px]" : "text-[15px]")}>{title}</h2>
      <p className="mt-1 max-w-[340px] text-xs leading-relaxed text-fg-3">{subtitle}</p>
      {!editing && (
        <Button
          variant="default"
          onClick={onConfigure}
          className="mt-4 h-7 px-3 text-xs text-fg-2 hover:text-fg"
        >
          <SlidersHorizontal size={12} />
          Configure
        </Button>
      )}
    </div>
  );
}

function TriageListCard({
  list,
  data,
  error,
  editing,
  pinnedIds,
  hidePinned,
  rowStyle,
  onToggleEdit,
  onChange,
  onRefresh,
}: {
  list: TriageList;
  data: InboxSection | undefined;
  error: Error | null;
  editing: boolean;
  pinnedIds: Set<string>;
  hidePinned: boolean;
  rowStyle: TriageRowStyle;
  onToggleEdit: () => void;
  onChange: (next: TriageList) => void;
  onRefresh: () => void;
}) {
  const configured = isTriageListConfigured(list);
  const titleMatchedPulls = useMemo(
    () => filterTriagePulls(data?.pulls ?? [], list),
    [data?.pulls, list],
  );
  const allPulls = useMemo(
    () => (hidePinned ? titleMatchedPulls.filter((p) => !pinnedIds.has(p.id)) : titleMatchedPulls),
    [titleMatchedPulls, hidePinned, pinnedIds],
  );
  const hiddenPinnedCount = Math.max(0, titleMatchedPulls.length - allPulls.length);
  const prefixStyle: RepoPrefixStyle = useMemo(() => {
    const singleConcreteRepo =
      list.reposMode === "include" && list.repos.length === 1 && !isOrgScope(list.repos[0]);
    if (singleConcreteRepo) return "none";
    const owners = new Set(allPulls.map((p) => p.owner));
    if (owners.size > 1) return "owner-repo";
    const repos = new Set(allPulls.map((p) => p.repo));
    if (
      repos.size <= 1 &&
      list.reposMode === "include" &&
      list.repos.every((r) => !isOrgScope(r)) &&
      list.repos.length <= 1
    ) {
      return "none";
    }
    return "repo";
  }, [list.reposMode, list.repos, allPulls]);

  const isCanvasEmpty = !editing && (!configured || (!error && Boolean(data) && allPulls.length === 0));

  if (isCanvasEmpty) {
    return (
      <div className="flex min-h-[58vh] items-center justify-center px-4 py-12">
        <TriageEmptyState
          configured={configured}
          hiddenPinnedCount={configured ? hiddenPinnedCount : 0}
          editing={false}
          onConfigure={onToggleEdit}
        />
      </div>
    );
  }

  return (
    <section className="overflow-hidden rounded-xl border border-line/85 bg-sidebar/25">
      {editing && (
        <TriageListEditor
          list={list}
          showNameField
          onChange={onChange}
          onDone={onToggleEdit}
        />
      )}

      <div className="bg-bg/45">
        {!configured ? (
          <div className="px-5 py-8">
            <TriageEmptyState
              configured={false}
              hiddenPinnedCount={0}
              editing={editing}
              onConfigure={onToggleEdit}
            />
          </div>
        ) : error && !data ? (
          <div className="flex items-center justify-between gap-3 px-4 py-4 text-xs text-del">
            <span>Could not load pull requests: {error.message}</span>
            <Button variant="default" size="sm" onClick={onRefresh} className="shrink-0">
              Retry
            </Button>
          </div>
        ) : !data ? (
          <div className="flex items-center gap-2 px-4 py-5 text-xs text-fg-3">
            <Spinner size={13} />
            <span>Loading pull requests…</span>
          </div>
        ) : allPulls.length === 0 ? (
          <div className="px-5 py-8">
            <TriageEmptyState
              configured
              hiddenPinnedCount={hiddenPinnedCount}
              editing={editing}
              onConfigure={onToggleEdit}
            />
          </div>
        ) : (
          <div>
            {allPulls.map((pull, idx) => (
              <div key={pull.id} className="relative">
                {idx > 0 && <div className="ml-11 h-px bg-line-soft/75" />}
                <TriagePullRow
                  pull={pull}
                  pinned={pinnedIds.has(pull.id)}
                  prefixStyle={prefixStyle}
                  sort={list.sort}
                  rowStyle={rowStyle}
                />
              </div>
            ))}
            {data.total > allPulls.length && (
              <div className="border-t border-line-soft/75 px-4 py-2.5 text-[11px] text-fg-3">
                Showing the {allPulls.length} {list.sort === "created" ? "newest" : "most recently updated"} of{" "}
                {data.total} open pull requests
              </div>
            )}
          </div>
        )}
      </div>
    </section>
  );
}

function isCommandDragMod(event: { metaKey: boolean; ctrlKey: boolean }): boolean {
  if (typeof navigator !== "undefined" && /Mac|iPhone|iPad/.test(navigator.platform)) {
    return event.metaKey && !event.ctrlKey;
  }
  return event.ctrlKey || event.metaKey;
}

interface TabReorderDrag {
  id: string;
  startOrder: string[];
  order: string[];
  initialLefts: Record<string, number>;
  widths: Record<string, number>;
  baseX: number;
  totalEndX: number;
  startX: number;
  currentX: number;
  didDrag: boolean;
}

export function TriageView() {
  const prefs = usePrefs();
  const saved = useSavedPulls();
  const client = useQueryClient();
  const [editingId, setEditingId] = useState<string | null>(null);
  const [pickedRepos, setPickedRepos] = useState<string[]>([]);
  const [tabDrag, setTabDrag] = useState<TabReorderDrag | null>(null);
  const tabListRef = useRef<HTMLDivElement>(null);
  const suppressTabClickRef = useRef(false);
  const dragCleanupRef = useRef<(() => void) | null>(null);

  useEffect(() => {
    return () => {
      dragCleanupRef.current?.();
    };
  }, []);

  const lists = prefs.triageLists;
  const pinnedIds = useMemo(() => new Set(saved.pinned.map((item) => item.id)), [saved.pinned]);

  const remoteRepos = useQuery({
    queryKey: keys.suggestions("repos", "", []),
    queryFn: () => api.suggestions("repos", "", []),
    staleTime: SUGGESTIONS_STALE_MS,
  });

  const suggestedRepos = useMemo(() => {
    const seen = new Set<string>();
    const out: string[] = [];
    const add = (repo: string) => {
      const key = repo.toLowerCase();
      if (!seen.has(key)) {
        seen.add(key);
        out.push(repo);
      }
    };
    const cachedInbox = client
      .getQueriesData<InboxSection | PullSummary[]>({ queryKey: keys.inbox })
      .flatMap(([, data]) => (!data ? [] : Array.isArray(data) ? data : data.pulls));
    for (const pull of [...savedPullsOnly(saved.pinned), ...savedPullsOnly(saved.recent), ...cachedInbox]) {
      add(`${pull.owner}/${pull.repo}`);
    }
    for (const repo of remoteRepos.data ?? []) {
      if (!isOrgScope(repo)) add(repo);
    }
    return out;
  }, [client, saved.pinned, saved.recent, remoteRepos.data]);

  const queries = useQueries({
    queries: lists.map((list) => {
      const params = triageParams(list).toString();
      const configured = isTriageListConfigured(list);
      return {
        queryKey: keys.triageList(params),
        queryFn: () => api.triageList(params),
        enabled: configured,
        staleTime: STALE_MS,
      };
    }),
  });

  const activeIndex = useMemo(() => {
    const idx = lists.findIndex((item) => item.id === prefs.activeTriageListId);
    return idx >= 0 ? idx : 0;
  }, [lists, prefs.activeTriageListId]);
  const activeList = lists[activeIndex];
  const activeQuery = queries[activeIndex];

  const selectList = (id: string | null) => setPrefs({ activeTriageListId: id });
  const updateLists = (next: TriageList[]) => setPrefs({ triageLists: next });

  const addList = (list: TriageList, startEditing: boolean) => {
    setPrefs({ triageLists: [...lists, list], activeTriageListId: list.id });
    setEditingId(startEditing ? list.id : null);
  };

  const updateList = (next: TriageList) => {
    updateLists(lists.map((item) => (item.id === next.id ? next : item)));
  };

  const removeList = (id: string) => {
    const removedIdx = lists.findIndex((item) => item.id === id);
    const remaining = lists.filter((item) => item.id !== id);
    const nextActive =
      prefs.activeTriageListId === id || activeList?.id === id
        ? (remaining[Math.min(Math.max(removedIdx, 0), remaining.length - 1)]?.id ?? null)
        : prefs.activeTriageListId;
    setPrefs({ triageLists: remaining, activeTriageListId: nextActive });
    if (editingId === id) setEditingId(null);
  };

  const moveList = (index: number, delta: -1 | 1) => {
    const target = index + delta;
    if (target < 0 || target >= lists.length) return;
    const next = [...lists];
    const [moved] = next.splice(index, 1);
    next.splice(target, 0, moved);
    updateLists(next);
  };

  const applyListOrder = (orderedIds: string[]) => {
    const byId = new Map(lists.map((item) => [item.id, item]));
    const ordered = orderedIds.map((id) => byId.get(id)).filter((item): item is TriageList => Boolean(item));
    const seen = new Set(ordered.map((item) => item.id));
    const remaining = lists.filter((item) => !seen.has(item.id));
    updateLists([...ordered, ...remaining]);
  };

  const startTabCommandDrag = (id: string, event: React.PointerEvent<HTMLButtonElement>) => {
    if (lists.length <= 1 || event.button !== 0 || !isCommandDragMod(event)) return;
    const container = tabListRef.current;
    if (!container) return;

    const containerRect = container.getBoundingClientRect();
    const initialLefts: Record<string, number> = {};
    const widths: Record<string, number> = {};
    for (const child of container.querySelectorAll<HTMLElement>("[data-triage-tab]")) {
      const tabId = child.dataset.triageTab;
      if (!tabId) continue;
      const rect = child.getBoundingClientRect();
      initialLefts[tabId] = rect.left - containerRect.left + container.scrollLeft;
      widths[tabId] = rect.width;
    }
    const startOrder = lists.map((item) => item.id);
    if (startOrder.some((tabId) => initialLefts[tabId] === undefined)) return;

    event.preventDefault();
    dragCleanupRef.current?.();

    const firstId = startOrder[0];
    const lastId = startOrder[startOrder.length - 1];
    const baseX = initialLefts[firstId];
    const totalEndX = initialLefts[lastId] + widths[lastId];
    const draggedInitialLeft = initialLefts[id];
    const draggedWidth = widths[id];

    let state: TabReorderDrag = {
      id,
      startOrder,
      order: startOrder,
      initialLefts,
      widths,
      baseX,
      totalEndX,
      startX: event.clientX,
      currentX: event.clientX,
      didDrag: false,
    };
    setTabDrag(state);

    const finish = (cancelled: boolean) => {
      cleanup();
      setTabDrag(null);
      if (state.didDrag) {
        suppressTabClickRef.current = true;
        requestAnimationFrame(() => {
          suppressTabClickRef.current = false;
        });
      }
      if (!cancelled && state.didDrag && state.order.join("\n") !== state.startOrder.join("\n")) {
        applyListOrder(state.order);
      }
    };

    const onMove = (move: PointerEvent) => {
      const didDrag = state.didDrag || Math.abs(move.clientX - state.startX) > 3;
      let nextOrder = state.order;
      if (didDrag) {
        const rawMinX = draggedInitialLeft + (move.clientX - state.startX);
        const minBound = baseX - 2;
        const maxBound = Math.max(minBound, totalEndX - draggedWidth + 2);
        const clampedMinX = Math.min(Math.max(rawMinX, minBound), maxBound);
        nextOrder = reorderHorizontalTabs(state.order, id, clampedMinX, widths, baseX, 0);
      }
      state = { ...state, currentX: move.clientX, didDrag, order: nextOrder };
      setTabDrag(state);
    };

    const onUp = () => finish(false);
    const onCancel = () => finish(true);
    const onKeyDown = (keyEvent: KeyboardEvent) => {
      if (keyEvent.key === "Escape") {
        keyEvent.preventDefault();
        finish(true);
      }
    };

    const cleanup = () => {
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("pointerup", onUp);
      window.removeEventListener("pointercancel", onCancel);
      window.removeEventListener("keydown", onKeyDown);
      if (dragCleanupRef.current === cleanup) dragCleanupRef.current = null;
    };

    dragCleanupRef.current = cleanup;
    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onUp);
    window.addEventListener("pointercancel", onCancel);
    window.addEventListener("keydown", onKeyDown);
  };

  const duplicateList = (index: number) => {
    const source = lists[index];
    const copy = createTriageList({
      ...source,
      id: undefined,
      name: source.name ? `${source.name} copy` : "",
      collapsed: false,
    });
    const next = [...lists];
    next.splice(index + 1, 0, copy);
    setPrefs({ triageLists: next, activeTriageListId: copy.id });
    setEditingId(copy.id);
  };

  const togglePickedRepo = (repo: string) => {
    setPickedRepos((prev) => (prev.includes(repo) ? prev.filter((r) => r !== repo) : [...prev, repo]));
  };

  const startWatchingPicked = () => {
    if (pickedRepos.length === 0) return;
    addList(createTriageList({ repos: pickedRepos }), false);
    setPickedRepos([]);
  };

  const activeMenu = useAnchoredMenu("right");
  const activeMenuItems: MenuItem[] = activeList
    ? [
        {
          label: editingId === activeList.id ? "Done configuring" : "Configure…",
          onSelect: () => setEditingId((cur) => (cur === activeList.id ? null : activeList.id)),
        },
        ...(isTriageListConfigured(activeList)
          ? [{ label: "Refresh", onSelect: () => void activeQuery?.refetch() }]
          : []),
        "separator",
        ...(activeIndex > 0 ? [{ label: "Move left", onSelect: () => moveList(activeIndex, -1) }] : []),
        ...(activeIndex < lists.length - 1
          ? [{ label: "Move right", onSelect: () => moveList(activeIndex, 1) }]
          : []),
        { label: "Duplicate", onSelect: () => duplicateList(activeIndex) },
        "separator",
        { label: "Delete list", onSelect: () => removeList(activeList.id), danger: true },
      ]
    : [];

  return (
    <div className="flex h-full min-h-0 flex-col bg-bg">
      <header className="flex h-[52px] shrink-0 items-center justify-between gap-3 border-b border-line-soft px-4">
        <div className="flex shrink-0 items-center gap-2">
          {!prefs.sidebarOpen && (
            <IconButton label="Show pull requests ([)" onClick={() => setPrefs({ sidebarOpen: true })}>
              <PanelLeftOpen size={15} />
            </IconButton>
          )}
          <Inbox size={15} className="shrink-0 text-fg-2" aria-hidden />
          <h1 className="text-sm font-semibold text-fg">Triage</h1>
        </div>

        {lists.length > 0 && activeList && (
          <>
            <div
              ref={tabListRef}
              className={cn(
                "flex min-w-0 max-w-full items-center overflow-x-auto rounded-md bg-active p-0.5",
                tabDrag && "cursor-grabbing select-none",
              )}
              role="tablist"
              aria-label="Triage lists"
            >
              {(() => {
                const targetOrigins = tabDrag
                  ? horizontalTabOrigins(tabDrag.order, tabDrag.widths, tabDrag.baseX, 0)
                  : null;
                return lists.map((list) => {
                  const active = list.id === activeList.id;
                  const isDragged = tabDrag?.id === list.id;
                  let translateX = 0;
                  if (tabDrag && targetOrigins) {
                    const initialLeft = tabDrag.initialLefts[list.id] ?? 0;
                    if (isDragged) {
                      const rawMinX = initialLeft + (tabDrag.currentX - tabDrag.startX);
                      const minBound = tabDrag.baseX - 2;
                      const maxBound = Math.max(minBound, tabDrag.totalEndX - (tabDrag.widths[list.id] ?? 0) + 2);
                      translateX = Math.min(Math.max(rawMinX, minBound), maxBound) - initialLeft;
                    } else {
                      translateX = (targetOrigins[list.id] ?? initialLeft) - initialLeft;
                    }
                  }
                  const displayName = triageDisplayName(list);
                  return (
                    <button
                      key={list.id}
                      type="button"
                      role="tab"
                      data-triage-tab={list.id}
                      aria-selected={active}
                      title={lists.length > 1 ? `${displayName} — ⌘-drag to reorder` : displayName}
                      onPointerDown={(event) => startTabCommandDrag(list.id, event)}
                      onClick={() => {
                        if (suppressTabClickRef.current) return;
                        selectList(list.id);
                      }}
                      style={
                        tabDrag
                          ? {
                              transform: `translate3d(${translateX}px, 0, 0)${isDragged ? " scale(1.03)" : ""}`,
                              transition: isDragged ? "none" : "transform 180ms cubic-bezier(0.2, 0.8, 0.2, 1)",
                            }
                          : undefined
                      }
                      className={cn(
                        "flex h-6 shrink-0 items-center rounded px-2.5 text-xs font-medium whitespace-nowrap transition-colors",
                        isDragged
                          ? "relative z-10 cursor-grabbing bg-raised text-fg shadow-[0_2px_8px_rgb(0_0_0/0.18)]"
                          : active
                            ? "bg-raised text-fg shadow-[0_1px_2px_rgb(0_0_0/0.12)]"
                            : "text-fg-2 hover:text-fg",
                      )}
                    >
                      {triageTabLabel(list)}
                    </button>
                  );
                });
              })()}
            </div>

            <div className="flex shrink-0 items-center gap-1">
              {Boolean(activeQuery?.isFetching) && <Spinner size={12} className="mr-0.5" />}
              <IconButton
                label="New list"
                onClick={() => addList(createTriageList(), true)}
              >
                <Plus size={15} />
              </IconButton>
              <IconButton
                label="List options"
                active={activeMenu.at !== null}
                onClick={(event) => activeMenu.open(event.currentTarget)}
              >
                <MoreHorizontal size={15} />
              </IconButton>
              {activeMenu.at && (
                <ContextMenu
                  at={activeMenu.at}
                  items={activeMenuItems}
                  label={`${triageDisplayName(activeList)} options`}
                  onClose={activeMenu.close}
                />
              )}
            </div>
          </>
        )}
      </header>

      <div className="min-h-0 flex-1 overflow-y-auto px-4 py-6 sm:px-7">
        <div className="mx-auto flex w-full max-w-[960px] flex-col gap-5">
          {lists.length === 0 ? (
            <div className="mx-auto mt-10 w-full max-w-[660px] rounded-xl border border-line/85 bg-sidebar/35 p-6">
              <div className="flex items-start gap-3.5">
                <div className="flex size-10 shrink-0 items-center justify-center rounded-xl bg-accent-soft text-accent">
                  <Inbox size={19} />
                </div>
                <div>
                  <h2 className="text-[15.5px] font-semibold text-fg">Stay on top of your repositories</h2>
                  <p className="mt-1 text-xs leading-relaxed text-fg-2">
                    Combine open pull requests from the repos you follow into lightweight lists. Scan periodically and
                    pin anything you want to keep in your sidebar.
                  </p>
                </div>
              </div>

              {suggestedRepos.length > 0 && (
                <div className="mt-5">
                  <div className="mb-2.5 text-[10.5px] font-semibold tracking-wider text-fg-3 uppercase">
                    Pick repositories to watch together
                  </div>
                  <div className="flex flex-wrap gap-1.5">
                    {suggestedRepos.slice(0, 12).map((repo) => {
                      const selected = pickedRepos.includes(repo);
                      return (
                        <button
                          key={repo}
                          type="button"
                          onClick={() => togglePickedRepo(repo)}
                          className={cn(
                            "inline-flex items-center gap-1.5 rounded-lg border px-2.5 py-1 text-xs transition-colors",
                            selected
                              ? "border-accent/50 bg-accent-soft"
                              : "border-line bg-bg hover:bg-hover",
                          )}
                        >
                          {selected ? (
                            <Check size={11} className="text-accent" aria-hidden />
                          ) : (
                            <Plus size={11} className="text-fg-3" aria-hidden />
                          )}
                          <RepoLabel repo={repo} accented={selected} />
                        </button>
                      );
                    })}
                  </div>
                  {pickedRepos.length > 0 && (
                    <div className="mt-3.5 flex items-center gap-2.5">
                      <Button variant="primary" onClick={startWatchingPicked} className="h-7 px-3 text-xs">
                        Watch {pickedRepos.length} {pickedRepos.length === 1 ? "Repository" : "Repositories"}
                      </Button>
                      <button
                        type="button"
                        onClick={() => setPickedRepos([])}
                        className="text-xs text-fg-3 hover:text-fg"
                      >
                        Clear
                      </button>
                    </div>
                  )}
                </div>
              )}

              <div className="mt-5 border-t border-line-soft pt-4">
                <div className="mb-2.5 text-[10.5px] font-semibold tracking-wider text-fg-3 uppercase">
                  Or start with a preset
                </div>
                <div className="flex flex-wrap gap-2">
                  {suggestedRepos.length > 0 && (
                    <Button
                      variant="default"
                      className="h-7 px-2.5 text-xs"
                      onClick={() =>
                        addList(
                          createTriageList({
                            name: "Active repos",
                            repos: suggestedRepos.slice(0, 3),
                          }),
                          false,
                        )
                      }
                    >
                      <Sparkles size={12} /> Recent repos
                    </Button>
                  )}
                  <Button
                    variant="default"
                    className="h-7 px-2.5 text-xs"
                    onClick={() =>
                      addList(
                        createTriageList({
                          name: "Needs your review",
                          authors: "reviewRequested",
                          drafts: "readyOnly",
                        }),
                        false,
                      )
                    }
                  >
                    Needs your review
                  </Button>
                  <Button
                    variant="default"
                    className="h-7 px-2.5 text-xs"
                    onClick={() => addList(createTriageList(), true)}
                  >
                    Custom list…
                  </Button>
                </div>
              </div>
            </div>
          ) : (
            activeList && (
              <TriageListCard
                key={activeList.id}
                list={activeList}
                data={activeQuery?.data}
                error={(activeQuery?.error as Error | null) ?? null}
                editing={editingId === activeList.id}
                pinnedIds={pinnedIds}
                hidePinned={prefs.triageHidePinned}
                rowStyle={prefs.triageRowStyle}
                onToggleEdit={() => setEditingId((cur) => (cur === activeList.id ? null : activeList.id))}
                onChange={updateList}
                onRefresh={() => void activeQuery?.refetch()}
              />
            )
          )}
        </div>
      </div>
    </div>
  );
}
