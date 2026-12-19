"use client";

import { useQueries, useQuery, useQueryClient } from "@tanstack/react-query";
import {
  Check,
  ChevronDown,
  ChevronRight,
  Inbox,
  MoreHorizontal,
  PanelLeftOpen,
  Pin,
  Plus,
  Sparkles,
} from "lucide-react";
import Link from "next/link";
import { useEffect, useMemo, useRef, useState } from "react";

import { ChecksBadge, CommentsBadge, ReviewBadge } from "@/components/sidebar";
import {
  LabelPill,
  normalizeLabelHex,
  PersonCandidateRow,
  RepoLabel,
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
import type { InboxSection, PullSummary, ReviewerCandidate } from "@/lib/github/types";
import { setPrefs, usePrefs } from "@/lib/prefs";
import { parseLabels, parsePeople, parseRepos } from "@/lib/priority";
import { pullQueryOptions } from "@/lib/pull-hooks";
import { savedPullsOnly, togglePin, useSavedPulls } from "@/lib/saved-pulls";
import type { SuggestionKind } from "@/lib/suggestions";
import { useLabelColors, useSuggestionItems } from "@/lib/use-suggestions";
import {
  createTriageList,
  isTriageListConfigured,
  triageDisplayName,
  triageParams,
  triageSeedRawQuery,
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

function fallbackAvatarUrl(login: string): string {
  if (login.toLowerCase().endsWith("[bot]")) {
    const appName = login.slice(0, -5);
    if (appName) return `https://github.com/apps/${appName}.png?size=40`;
  }
  return `https://github.com/${login}.png?size=40`;
}

function parseTokens(kind: SuggestionKind, raw: string): string[] {
  if (kind === "repos") return parseRepos(raw);
  if (kind === "people") return parsePeople(raw);
  return parseLabels(raw);
}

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

function TogglePillPicker({
  kind,
  placeholder,
  values,
  listedRepos = [],
  onChange,
}: {
  kind: SuggestionKind;
  placeholder: string;
  values: string[];
  listedRepos?: readonly string[];
  onChange: (next: string[]) => void;
}) {
  const [popoverOpen, setPopoverOpen] = useState(false);
  const [searchText, setSearchText] = useState("");
  const containerRef = useRef<HTMLDivElement>(null);
  const searchRef = useRef<HTMLInputElement>(null);

  const quickSuggestions = useSuggestionItems(kind, "", listedRepos, true);
  const popoverSuggestions = useSuggestionItems(kind, searchText, listedRepos, popoverOpen);
  const labelColors = useLabelColors(listedRepos, kind === "labels");

  useEffect(() => {
    if (!popoverOpen) return;
    requestAnimationFrame(() => searchRef.current?.focus());
    const onPointerDown = (event: PointerEvent) => {
      if (containerRef.current && !containerRef.current.contains(event.target as Node)) {
        setPopoverOpen(false);
      }
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setPopoverOpen(false);
    };
    document.addEventListener("pointerdown", onPointerDown, true);
    document.addEventListener("keydown", onKeyDown);
    return () => {
      document.removeEventListener("pointerdown", onPointerDown, true);
      document.removeEventListener("keydown", onKeyDown);
    };
  }, [popoverOpen]);

  const selectedKeys = useMemo(() => new Set(values.map((v) => v.toLowerCase())), [values]);

  const inlineItems = useMemo(() => {
    const byKey = new Map(quickSuggestions.map((item) => [item.value.toLowerCase(), item]));
    const result = values.map((value) => ({
      value,
      selected: true,
      item: byKey.get(value.toLowerCase()),
    }));
    const unselectedCap = Math.max(2, Math.min(4, 5 - values.length));
    let added = 0;
    for (const item of quickSuggestions) {
      if (added >= unselectedCap) break;
      if (!selectedKeys.has(item.value.toLowerCase())) {
        result.push({ value: item.value, selected: false, item });
        added += 1;
      }
    }
    return result;
  }, [quickSuggestions, selectedKeys, values]);

  const shareSingleOwner = useMemo(() => {
    if (kind !== "repos") return false;
    const owners = new Set<string>();
    for (const entry of inlineItems) {
      const idx = entry.value.indexOf("/");
      if (idx > 0) owners.add(entry.value.slice(0, idx).toLowerCase());
    }
    return owners.size === 1;
  }, [inlineItems, kind]);

  const toggle = (value: string) => {
    const idx = values.findIndex((item) => item.toLowerCase() === value.toLowerCase());
    if (idx >= 0) {
      onChange(values.filter((_, i) => i !== idx));
    } else {
      onChange([...values, value]);
    }
  };

  const trimmed = searchText.trim();
  const customCandidates = useMemo(() => {
    if (!trimmed) return [];
    const parsed = parseTokens(kind, trimmed);
    return parsed.filter(
      (candidate) => !popoverSuggestions.some((s) => s.value.toLowerCase() === candidate.toLowerCase()),
    );
  }, [kind, popoverSuggestions, trimmed]);

  const commitSearch = () => {
    if (!trimmed) return;
    const exact = popoverSuggestions.find((s) => s.value.toLowerCase() === trimmed.toLowerCase());
    if (exact) {
      toggle(exact.value);
      setSearchText("");
      return;
    }
    const parsed = parseTokens(kind, trimmed);
    if (parsed.length > 0 && (kind !== "labels" || popoverSuggestions.length === 0)) {
      const next = [...values];
      for (const item of parsed) {
        if (!next.some((existing) => existing.toLowerCase() === item.toLowerCase())) {
          next.push(item);
        }
      }
      onChange(next);
      setSearchText("");
      return;
    }
    if (popoverSuggestions[0]) {
      toggle(popoverSuggestions[0].value);
      setSearchText("");
    }
  };

  const groupHeading = (group: ReviewerCandidate["group"] | undefined) => {
    if (group === "org") return "Your team";
    if (group === "participant") return "Repo participants";
    if (group === "github") return "Other GitHub users";
    return null;
  };
  const showGroups = kind === "people" && popoverSuggestions.some((s) => s.group !== undefined);

  return (
    <div ref={containerRef} className="relative flex min-w-0 flex-1 flex-wrap items-center gap-1.5">
      {inlineItems.map(({ value, selected, item }) => {
        const labelHex =
          kind === "labels" ? normalizeLabelHex(item?.color ?? labelColors.get(value.toLowerCase())) : null;
        const coloredLabel = selected && kind === "labels" && labelHex !== null;
        return (
          <button
            key={value}
            type="button"
            aria-pressed={selected}
            title={kind === "repos" ? value : undefined}
            onClick={() => toggle(value)}
            style={
              coloredLabel
                ? { backgroundColor: `${labelHex}2b`, borderColor: `${labelHex}78` }
                : undefined
            }
            className={cn(
              "inline-flex h-6 items-center gap-1.5 rounded-full border text-xs font-medium transition-colors",
              kind === "people" ? "pr-2.5 pl-1" : "px-2.5",
              coloredLabel
                ? "text-fg hover:brightness-110"
                : selected
                  ? "border-accent/45 bg-accent-soft text-accent hover:bg-accent/20"
                  : "border-line bg-transparent text-fg-2 hover:border-fg/20 hover:bg-fg/[0.04] hover:text-fg",
            )}
          >
            {kind === "repos" &&
              (shareSingleOwner && value.includes("/") ? (
                <span className="truncate">{value.split("/")[1]}</span>
              ) : (
                <RepoLabel repo={value} accented={selected} />
              ))}
            {kind === "people" && (
              <>
                <Avatar src={item?.avatarUrl ?? fallbackAvatarUrl(value)} name={value} size={16} />
                <span className="truncate">{value}</span>
              </>
            )}
            {kind === "labels" && (
              <>
                <span
                  className="size-[7px] shrink-0 rounded-full"
                  style={{
                    backgroundColor: labelHex ?? (selected ? "var(--accent)" : "var(--fg-3)"),
                  }}
                />
                <span className="truncate">{value}</span>
              </>
            )}
          </button>
        );
      })}

      <div className="relative">
        <button
          type="button"
          aria-expanded={popoverOpen}
          onClick={() => {
            setPopoverOpen((open) => !open);
            setSearchText("");
          }}
          className={cn(
            "inline-flex h-6 items-center rounded-full border px-2.5 text-xs text-fg-2 transition-colors hover:border-solid hover:bg-fg/[0.05] hover:text-fg",
            popoverOpen ? "border-fg/25 bg-fg/[0.06] text-fg" : "border-dashed border-line",
          )}
        >
          {inlineItems.length === 0 ? "+ Add" : "+ More"}
        </button>

        {popoverOpen && (
          <div className="absolute top-[calc(100%+6px)] left-0 z-30 w-[320px] overflow-hidden rounded-lg border border-line bg-surface shadow-lg">
            <div className="border-b border-line-soft p-2">
              <input
                ref={searchRef}
                value={searchText}
                placeholder={placeholder}
                aria-label={placeholder}
                spellCheck={false}
                autoComplete="off"
                onChange={(event) => setSearchText(event.target.value)}
                onKeyDown={(event) => {
                  if (event.key === "Enter") {
                    event.preventDefault();
                    commitSearch();
                  }
                }}
                className="selectable h-7 w-full rounded-md border border-line bg-bg px-2 text-xs text-fg outline-none placeholder:text-fg-3 focus:border-accent"
              />
            </div>

            <div className="max-h-[340px] overflow-y-auto p-1">
              {customCandidates.map((candidate) => (
                <button
                  key={`add-${candidate}`}
                  type="button"
                  onClick={() => {
                    toggle(candidate);
                    setSearchText("");
                  }}
                  className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-xs text-fg hover:bg-hover"
                >
                  <Plus size={12} className="shrink-0 text-fg-3" />
                  <span className="truncate font-medium">Add &ldquo;{candidate}&rdquo;</span>
                </button>
              ))}

              {popoverSuggestions.length === 0 && customCandidates.length === 0 ? (
                <div className="px-2.5 py-3 text-xs text-fg-3">No matches</div>
              ) : (
                popoverSuggestions.map((suggestion, index) => {
                  const prevGroup = index > 0 ? popoverSuggestions[index - 1].group : undefined;
                  const heading =
                    showGroups && (index === 0 || suggestion.group !== prevGroup)
                      ? groupHeading(suggestion.group)
                      : null;
                  const isSelected = selectedKeys.has(suggestion.value.toLowerCase());
                  const hex = kind === "labels" ? normalizeLabelHex(suggestion.color) : null;
                  return (
                    <div key={suggestion.value}>
                      {heading && (
                        <>
                          {index > 0 && <div className="mx-1.5 my-1 h-px bg-line-soft" />}
                          <div className="px-2 pt-1 pb-0.5 text-[10px] font-semibold tracking-wider text-fg-3 uppercase">
                            {heading}
                          </div>
                        </>
                      )}
                      <button
                        type="button"
                        onClick={() => toggle(suggestion.value)}
                        className={cn(
                          "flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-xs hover:bg-hover",
                          isSelected && "bg-fg/[0.04]",
                        )}
                      >
                        {kind === "repos" && (
                          <span className="min-w-0 flex-1 truncate">
                            <RepoLabel repo={suggestion.value} />
                          </span>
                        )}
                        {kind === "people" && (
                          <span className="min-w-0 flex-1">
                            <PersonCandidateRow
                              login={suggestion.value}
                              name={suggestion.name}
                              avatarUrl={suggestion.avatarUrl ?? fallbackAvatarUrl(suggestion.value)}
                              showAtPrefix={false}
                              avatarSize={20}
                            />
                          </span>
                        )}
                        {kind === "labels" && (
                          <span className="flex min-w-0 flex-1 items-center gap-2">
                            <span
                              className="size-2 shrink-0 rounded-full"
                              style={{ backgroundColor: hex ?? "var(--fg-3)" }}
                            />
                            <span className="truncate font-medium text-fg">{suggestion.value}</span>
                          </span>
                        )}
                        {isSelected && <Check size={12} className="shrink-0 text-accent" />}
                      </button>
                    </div>
                  );
                })
              )}
            </div>
          </div>
        )}
      </div>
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

function TriageListEditor({
  list,
  onChange,
  onDone,
}: {
  list: TriageList;
  onChange: (next: TriageList) => void;
  onDone: () => void;
}) {
  const [rawDraft, setRawDraft] = useState(() => list.rawQuery || triageSeedRawQuery(list));
  const [seenRaw, setSeenRaw] = useState(list.rawQuery);
  if (list.rawQuery !== seenRaw) {
    setSeenRaw(list.rawQuery);
    if (list.rawQuery) setRawDraft(list.rawQuery);
  }
  const textareaRef = useRef<HTMLTextAreaElement>(null);

  const commitRaw = () => {
    if (!list.useRawQuery) return;
    const trimmed = rawDraft.trim();
    if (trimmed !== list.rawQuery) {
      onChange({ ...list, rawQuery: trimmed });
    }
  };

  const toggleQueryMode = () => {
    if (list.useRawQuery) {
      const trimmed = rawDraft.trim();
      onChange({ ...list, rawQuery: trimmed, useRawQuery: false });
    } else {
      const seeded = list.rawQuery.trim() ? list.rawQuery : triageSeedRawQuery(list);
      setRawDraft(seeded);
      onChange({ ...list, rawQuery: seeded, useRawQuery: true });
      requestAnimationFrame(() => textareaRef.current?.focus());
    }
  };

  return (
    <div className="border-b border-line-soft bg-sidebar/30 text-xs">
      {list.useRawQuery ? (
        <div className="flex flex-col gap-1.5 px-4 py-3.5">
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
                commitRaw();
                onDone();
              }
            }}
            className="selectable w-full resize-y rounded-md border border-line bg-bg px-2.5 py-2 font-mono text-xs leading-relaxed text-fg outline-none placeholder:text-fg-3 focus:border-accent"
          />
          <span className="text-[11.5px] text-fg-3">
            Edit is:pr, is:open, sort:, or any GitHub qualifier directly.
          </span>
        </div>
      ) : (
        <div className="grid grid-cols-1 gap-x-3 gap-y-2.5 px-4 py-3.5 sm:grid-cols-[88px_1fr] sm:items-center">
          <span className="text-fg-2 sm:self-start sm:pt-1 sm:text-right">Repositories</span>
          <TogglePillPicker
            kind="repos"
            placeholder="Filter or type owner/repo…"
            values={list.repos}
            onChange={(repos) => onChange({ ...list, repos })}
          />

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
          <div className="flex items-start gap-2">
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
              listedRepos={list.repos}
              onChange={(people) => onChange({ ...list, people })}
            />
          </div>

          <span className="text-fg-2 sm:self-start sm:pt-1 sm:text-right">Labels</span>
          <div className="flex items-start gap-2">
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
              listedRepos={list.repos}
              onChange={(labels) => onChange({ ...list, labels })}
            />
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
        <button
          type="button"
          onClick={toggleQueryMode}
          className="text-xs text-fg-2 transition-colors hover:text-fg"
        >
          {list.useRawQuery ? "← Use visual filters" : "Use GitHub query…"}
        </button>

        <Button
          variant="primary"
          size="sm"
          onClick={() => {
            commitRaw();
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

function TriageListCard({
  list,
  data,
  isFetching,
  error,
  editing,
  pinnedIds,
  hidePinned,
  rowStyle,
  canMoveUp,
  canMoveDown,
  onToggleEdit,
  onChange,
  onMove,
  onDuplicate,
  onDelete,
  onRefresh,
}: {
  list: TriageList;
  data: InboxSection | undefined;
  isFetching: boolean;
  error: Error | null;
  editing: boolean;
  pinnedIds: Set<string>;
  hidePinned: boolean;
  rowStyle: TriageRowStyle;
  canMoveUp: boolean;
  canMoveDown: boolean;
  onToggleEdit: () => void;
  onChange: (next: TriageList) => void;
  onMove: (delta: -1 | 1) => void;
  onDuplicate: () => void;
  onDelete: () => void;
  onRefresh: () => void;
}) {
  const configured = isTriageListConfigured(list);
  const allPulls = useMemo(() => {
    const pulls = data?.pulls ?? [];
    return hidePinned ? pulls.filter((p) => !pinnedIds.has(p.id)) : pulls;
  }, [data?.pulls, hidePinned, pinnedIds]);
  const prefixStyle: RepoPrefixStyle = useMemo(() => {
    if (list.repos.length === 1) return "none";
    const owners = new Set(allPulls.map((p) => p.owner));
    if (owners.size > 1) return "owner-repo";
    const repos = new Set(allPulls.map((p) => p.repo));
    if (repos.size <= 1 && list.repos.length <= 1) return "none";
    return "repo";
  }, [list.repos.length, allPulls]);
  const [renaming, setRenaming] = useState(false);
  const [renameDraft, setRenameDraft] = useState("");
  const renameInputRef = useRef<HTMLInputElement>(null);

  const startRename = () => {
    setRenameDraft(list.name);
    setRenaming(true);
    requestAnimationFrame(() => {
      renameInputRef.current?.focus();
      renameInputRef.current?.select();
    });
  };

  const commitRename = () => {
    if (!renaming) return;
    const trimmed = renameDraft.trim();
    setRenaming(false);
    if (trimmed !== list.name) onChange({ ...list, name: trimmed });
  };

  const cancelRename = () => {
    setRenaming(false);
  };

  const menu = useAnchoredMenu("right");
  const menuItems: MenuItem[] = [
    { label: editing ? "Done configuring" : "Configure…", onSelect: onToggleEdit },
    { label: "Rename…", onSelect: startRename },
    ...(configured ? [{ label: "Refresh", onSelect: onRefresh }] : []),
    "separator",
    ...(canMoveUp ? [{ label: "Move up", onSelect: () => onMove(-1) }] : []),
    ...(canMoveDown ? [{ label: "Move down", onSelect: () => onMove(1) }] : []),
    { label: "Duplicate", onSelect: onDuplicate },
    "separator",
    { label: "Delete list", onSelect: onDelete, danger: true },
  ];

  return (
    <section className="rounded-xl border border-line/85 bg-sidebar/25">
      <header
        className={cn(
          "flex items-center gap-2 bg-sidebar/45 px-4 py-2.5",
          list.collapsed && !editing
            ? "rounded-[11px]"
            : "rounded-t-[11px] border-b border-line-soft",
        )}
      >
        {renaming ? (
          <div className="flex min-w-0 flex-1 items-center gap-2">
            {list.collapsed ? (
              <ChevronRight size={13} className="shrink-0 text-fg-3" />
            ) : (
              <ChevronDown size={13} className="shrink-0 text-fg-3" />
            )}
            <input
              ref={renameInputRef}
              value={renameDraft}
              placeholder={triageDisplayName({ ...list, name: "" })}
              aria-label="Rename list"
              onChange={(event) => setRenameDraft(event.target.value)}
              onBlur={commitRename}
              onKeyDown={(event) => {
                if (event.key === "Enter") {
                  event.preventDefault();
                  commitRename();
                } else if (event.key === "Escape") {
                  event.preventDefault();
                  cancelRename();
                }
              }}
              className="selectable h-6 w-full max-w-[320px] rounded-md border border-accent bg-bg px-2 text-[13px] font-semibold text-fg outline-none placeholder:text-fg-3"
            />
          </div>
        ) : (
          <button
            type="button"
            onClick={() => onChange({ ...list, collapsed: !list.collapsed })}
            aria-expanded={!list.collapsed}
            className="flex min-w-0 flex-1 items-center gap-2 text-left"
          >
            {list.collapsed ? (
              <ChevronRight size={13} className="shrink-0 text-fg-3" />
            ) : (
              <ChevronDown size={13} className="shrink-0 text-fg-3" />
            )}
            <span className="truncate text-[13px] font-semibold text-fg">{triageDisplayName(list)}</span>
            {data && <span className="text-xs tabular-nums text-fg-3">{allPulls.length}</span>}
          </button>
        )}

        <div className="flex shrink-0 items-center gap-1">
          {isFetching && <Spinner size={12} className="mr-1" />}
          <IconButton
            label="List options"
            onClick={(event) => menu.open(event.currentTarget)}
            className="size-6"
          >
            <MoreHorizontal size={14} />
          </IconButton>
          {menu.at && (
            <ContextMenu
              at={menu.at}
              items={menuItems}
              label={`${triageDisplayName(list)} options`}
              onClose={menu.close}
            />
          )}
        </div>
      </header>

      {editing && (
        <TriageListEditor
          list={list}
          onChange={onChange}
          onDone={onToggleEdit}
        />
      )}

      {!list.collapsed && (
        <div className="overflow-hidden rounded-b-[11px] bg-bg/45">
          {!configured ? (
            <div className="flex items-center justify-between gap-3 px-4 py-4 text-xs text-fg-2">
              <span>Add one or more repositories, an author filter, or a search query to populate this list.</span>
              {!editing && (
                <Button variant="default" size="sm" onClick={onToggleEdit} className="shrink-0">
                  Configure
                </Button>
              )}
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
            <div className="px-4 py-5 text-xs text-fg-3">No open pull requests match this list.</div>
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
      )}
    </section>
  );
}

export function TriageView() {
  const prefs = usePrefs();
  const saved = useSavedPulls();
  const client = useQueryClient();
  const [editingId, setEditingId] = useState<string | null>(null);
  const [pickedRepos, setPickedRepos] = useState<string[]>([]);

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
    for (const repo of remoteRepos.data ?? []) add(repo);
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

  const uniqueOpenCount = useMemo(() => {
    const ids = new Set<string>();
    for (const q of queries) {
      for (const pull of q.data?.pulls ?? []) {
        ids.add(pull.id);
      }
    }
    return ids.size;
  }, [queries]);

  const updateLists = (next: TriageList[]) => setPrefs({ triageLists: next });

  const addList = (list: TriageList, startEditing: boolean) => {
    updateLists([...lists, list]);
    setEditingId(startEditing ? list.id : null);
  };

  const updateList = (next: TriageList) => {
    updateLists(lists.map((item) => (item.id === next.id ? next : item)));
  };

  const removeList = (id: string) => {
    updateLists(lists.filter((item) => item.id !== id));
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
    updateLists(next);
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

  return (
    <div className="flex h-full min-h-0 flex-col bg-bg">
      <header className="flex h-[52px] shrink-0 items-center gap-2 border-b border-line-soft px-4">
        {!prefs.sidebarOpen && (
          <IconButton label="Show pull requests ([)" onClick={() => setPrefs({ sidebarOpen: true })}>
            <PanelLeftOpen size={15} />
          </IconButton>
        )}
        <Inbox size={15} className="shrink-0 text-fg-2" aria-hidden />
        <div className="flex min-w-0 items-baseline gap-2.5">
          <h1 className="text-sm font-semibold text-fg">Triage</h1>
          {lists.length > 0 && (
            <span className="hidden text-xs text-fg-3 sm:inline">
              {uniqueOpenCount} open across {lists.length} {lists.length === 1 ? "list" : "lists"}
            </span>
          )}
        </div>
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
            <>
              {lists.map((list, index) => {
                const query = queries[index];
                return (
                  <TriageListCard
                    key={list.id}
                    list={list}
                    data={query?.data}
                    isFetching={Boolean(query?.isFetching)}
                    error={(query?.error as Error | null) ?? null}
                    editing={editingId === list.id}
                    pinnedIds={pinnedIds}
                    hidePinned={prefs.triageHidePinned}
                    rowStyle={prefs.triageRowStyle}
                    canMoveUp={index > 0}
                    canMoveDown={index < lists.length - 1}
                    onToggleEdit={() => setEditingId((cur) => (cur === list.id ? null : list.id))}
                    onChange={updateList}
                    onMove={(delta) => moveList(index, delta)}
                    onDuplicate={() => duplicateList(index)}
                    onDelete={() => removeList(list.id)}
                    onRefresh={() => void query?.refetch()}
                  />
                );
              })}

              <div>
                <button
                  type="button"
                  onClick={() => addList(createTriageList(), true)}
                  className="inline-flex items-center gap-1.5 rounded-md px-2.5 py-1.5 text-xs font-medium text-fg-3 transition-colors hover:bg-hover hover:text-fg"
                >
                  <Plus size={13} aria-hidden />
                  <span>New list</span>
                </button>
              </div>
            </>
          )}
        </div>
      </div>
    </div>
  );
}
