"use client";

import { Building2, Check, ChevronDown, Plus, Search, Users, X } from "lucide-react";
import { Fragment, useEffect, useId, useLayoutEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";

import { Avatar } from "@/components/ui";
import type { ReviewerCandidate } from "@/lib/github/types";
import { isOrgScope, orgScopeName, parseLabels, parsePeople, parseRepos } from "@/lib/priority";
import type { SuggestionKind } from "@/lib/suggestions";
import { type SuggestionItem, useLabelColors, useSuggestionItems } from "@/lib/use-suggestions";
import { cn } from "@/lib/util";

/**
 * Shared row for a GitHub person or org team with circular avatar, login, optional display name, and badge.
 * Used by both `TokenSelector`'s people dropdown and `AddReviewerPicker`.
 */
export function PersonCandidateRow({
  login,
  name,
  avatarUrl,
  isTeam = false,
  showAtPrefix = false,
  badge,
  avatarSize = 18,
}: {
  login: string;
  name?: string | null;
  avatarUrl?: string | null;
  isTeam?: boolean;
  showAtPrefix?: boolean;
  badge?: string | null;
  avatarSize?: number;
}) {
  const primaryLabel = isTeam ? (name ?? login) : showAtPrefix ? `@${login}` : login;
  const secondaryLabel = isTeam
    ? name && name !== login
      ? login
      : null
    : name && name !== login
      ? name
      : null;

  return (
    <span className="flex min-w-0 flex-1 items-center gap-2">
      {isTeam && !avatarUrl ? (
        <span
          style={{ width: avatarSize, height: avatarSize }}
          className="flex shrink-0 items-center justify-center rounded-full bg-hover text-fg-2"
        >
          <Users size={Math.max(10, Math.round(avatarSize * 0.55))} />
        </span>
      ) : (
        <Avatar src={avatarUrl} name={name ?? login} size={avatarSize} />
      )}
      <span className="min-w-0 flex-1 truncate">
        <span className="font-medium text-fg">{primaryLabel}</span>
        {secondaryLabel && <span className="ml-1.5 text-[11.5px] text-fg-2">{secondaryLabel}</span>}
      </span>
      {badge && <span className="shrink-0 text-[11px] text-fg-3">{badge}</span>}
    </span>
  );
}

/** Returns a `#rrggbb` hex string if `color` is a valid 6-digit GitHub label hex, else `null`. */
export function normalizeLabelHex(color: string | null | undefined): string | null {
  if (!color) return null;
  const clean = color.trim().replace(/^#/, "");
  return /^[0-9a-f]{6}$/i.test(clean) ? `#${clean}` : null;
}

/** Compact pill for displaying a GitHub label with its swatch color dot and subtle tinted capsule. */
export function LabelPill({ name, color }: { name: string; color?: string | null }) {
  const hex = normalizeLabelHex(color);
  return (
    <span
      className="inline-flex max-w-[160px] shrink-0 items-center gap-1 rounded-full border px-1.5 py-px text-[10.5px] font-medium text-fg/85"
      style={
        hex
          ? {
              backgroundColor: `${hex}22`,
              borderColor: `${hex}4d`,
            }
          : {
              backgroundColor: "var(--hover)",
              borderColor: "var(--line-soft)",
            }
      }
    >
      {hex && <span className="size-1.5 shrink-0 rounded-full" style={{ backgroundColor: hex }} />}
      <span className="truncate">{name}</span>
    </span>
  );
}

/** Formats `owner/repo` with a muted owner prefix and crisp repo name. */
export function RepoLabel({ repo, accented = false }: { repo: string; accented?: boolean }) {
  const slash = repo.indexOf("/");
  if (slash <= 0) {
    return <span className={cn("font-medium", accented ? "text-accent" : "text-fg")}>{repo}</span>;
  }
  return (
    <span>
      <span className={accented ? "text-accent/70" : "text-fg-3"}>{repo.slice(0, slash + 1)}</span>
      <span className={cn("font-medium", accented ? "text-accent" : "text-fg")}>{repo.slice(slash + 1)}</span>
    </span>
  );
}

function parseTokens(kind: SuggestionKind, text: string): string[] {
  switch (kind) {
    case "repos":
      return parseRepos(text);
    case "people":
      return parsePeople(text);
    case "labels":
      return parseLabels(text);
  }
}

/**
 * Token-chip selector with a recency-sorted dropdown popover.
 * Used across Triage list editing and Sidebar section settings.
 */
export function TokenSelector({
  kind,
  label,
  placeholder,
  values,
  listedRepos = [],
  excluded = false,
  onChange,
}: {
  kind: SuggestionKind;
  label: string;
  placeholder: string;
  values: string[];
  listedRepos?: readonly string[];
  excluded?: boolean;
  onChange: (next: string[]) => void;
}) {
  const [draft, setDraft] = useState("");
  const [focused, setFocused] = useState(false);
  const [dismissed, setDismissed] = useState(false);
  const [highlight, setHighlight] = useState(0);
  const rootRef = useRef<HTMLDivElement>(null);
  const inputRef = useRef<HTMLInputElement>(null);
  const listId = useId();

  const suggestions = useSuggestionItems(kind, draft, listedRepos, focused, values);
  const labelColors = useLabelColors(listedRepos, kind === "labels" && (focused || values.length > 0));
  const open = focused && !dismissed && suggestions.length > 0;
  const active = suggestions.length > 0 ? Math.min(highlight, suggestions.length - 1) : 0;

  useEffect(() => {
    if (!open) return;
    const onPointerDown = (event: PointerEvent) => {
      if (rootRef.current && !rootRef.current.contains(event.target as Node)) {
        setDismissed(true);
        if (document.activeElement === inputRef.current) {
          inputRef.current?.blur();
        }
      }
    };
    document.addEventListener("pointerdown", onPointerDown, true);
    return () => document.removeEventListener("pointerdown", onPointerDown, true);
  }, [open]);

  const add = (raw: string) => {
    const parsed = parseTokens(kind, raw);
    if (parsed.length === 0) return;
    const next = [...values];
    const seen = new Set(values.map((v) => v.toLowerCase()));
    for (const item of parsed) {
      if (!seen.has(item.toLowerCase())) {
        seen.add(item.toLowerCase());
        next.push(item);
      }
    }
    onChange(next);
    setDraft("");
    setDismissed(false);
    setHighlight(0);
  };

  const remove = (item: string) => {
    onChange(values.filter((v) => v !== item));
  };

  const renderChipText = (value: string, labelHex: string | null) => {
    if (kind === "repos") return <RepoLabel repo={value} accented />;
    if (kind === "people") {
      return (
        <span className={cn("font-medium", excluded ? "text-del" : "text-accent")}>
          {excluded ? `−@${value}` : `@${value}`}
        </span>
      );
    }
    return (
      <>
        {excluded && <span className="font-semibold text-del">−</span>}
        {labelHex && <span className="size-[7px] shrink-0 rounded-full" style={{ backgroundColor: labelHex }} />}
        <span className={cn("font-medium", labelHex ? "text-fg" : excluded ? "text-del" : "text-accent")}>
          {value}
        </span>
      </>
    );
  };

  const renderOption = (suggestion: SuggestionItem) => {
    if (kind === "repos") return <RepoLabel repo={suggestion.value} />;
    if (kind === "people") {
      return (
        <PersonCandidateRow
          login={suggestion.value}
          name={suggestion.name}
          avatarUrl={suggestion.avatarUrl}
          showAtPrefix
          avatarSize={18}
        />
      );
    }
    const hex = normalizeLabelHex(suggestion.color);
    return (
      <span className="flex min-w-0 items-center gap-2">
        <span
          className="size-2 shrink-0 rounded-full border border-fg/15"
          style={{ backgroundColor: hex ?? "var(--fg-3)" }}
        />
        <span className="truncate font-medium text-fg">{suggestion.value}</span>
      </span>
    );
  };

  const groupHeading = (group: ReviewerCandidate["group"] | undefined) => {
    if (group === "org") return "Your team";
    if (group === "participant") return "Repo participants";
    if (group === "github") return "Other GitHub users";
    return null;
  };
  const showGroups = kind === "people" && suggestions.some((item) => item.group !== undefined);

  return (
    <div ref={rootRef} className="relative min-w-0">
      <div
        onMouseDown={(event) => {
          if (event.target === event.currentTarget) {
            event.preventDefault();
            inputRef.current?.focus();
            setDismissed(false);
          }
        }}
        className="flex min-h-7 items-center gap-1.5 rounded-md border border-line bg-bg py-1 pr-1.5 pl-2 transition-colors focus-within:border-accent"
      >
        <div className="flex min-w-0 flex-1 flex-wrap items-center gap-1">
          {values.map((value) => {
            const labelHex = kind === "labels" ? normalizeLabelHex(labelColors.get(value.toLowerCase())) : null;
            const useLabelTint = Boolean(labelHex && !excluded);
            return (
              <span
                key={value}
                className={cn(
                  "inline-flex items-center gap-1 rounded border px-1.5 py-0.5 text-[11.5px]",
                  !useLabelTint && (excluded ? "border-del/30 bg-del/10" : "border-accent/25 bg-accent-soft"),
                )}
                style={
                  useLabelTint && labelHex
                    ? {
                        backgroundColor: `${labelHex}24`,
                        borderColor: `${labelHex}55`,
                      }
                    : undefined
                }
              >
                {renderChipText(value, labelHex)}
                <button
                  type="button"
                  aria-label={`Remove ${value}`}
                  onMouseDown={(event) => event.preventDefault()}
                  onClick={() => remove(value)}
                  className={cn(
                    "rounded",
                    useLabelTint
                      ? "text-fg-2 hover:bg-fg/10 hover:text-fg"
                      : excluded
                        ? "text-del/75 hover:bg-del/15 hover:text-del"
                        : "text-accent/70 hover:bg-accent/15 hover:text-accent",
                  )}
                >
                  <X size={10} />
                </button>
              </span>
            );
          })}
          <input
            ref={inputRef}
            value={draft}
            placeholder={values.length === 0 ? placeholder : "Add…"}
            aria-label={label}
            spellCheck={false}
            autoComplete="off"
            role="combobox"
            aria-expanded={open}
            aria-controls={listId}
            aria-activedescendant={open ? `${listId}-${active}` : undefined}
            onChange={(event) => {
              setDraft(event.target.value);
              setDismissed(false);
              setHighlight(0);
            }}
            onFocus={() => {
              setFocused(true);
              setDismissed(false);
              setHighlight(0);
            }}
            onBlur={() => {
              setFocused(false);
              if (draft.trim()) add(draft);
            }}
            onKeyDown={(event) => {
              if ((event.key === "ArrowDown" || event.key === "ArrowUp") && suggestions.length > 0) {
                event.preventDefault();
                if (dismissed) {
                  setDismissed(false);
                  setHighlight(0);
                } else {
                  const step = event.key === "ArrowDown" ? 1 : -1;
                  setHighlight((active + step + suggestions.length) % suggestions.length);
                }
              } else if (open && (event.key === "Enter" || (event.key === "Tab" && draft.trim()))) {
                event.preventDefault();
                const trimmed = draft.trim();
                if (
                  trimmed &&
                  kind !== "labels" &&
                  !suggestions.some((s) => s.value.toLowerCase() === trimmed.toLowerCase()) &&
                  parseTokens(kind, trimmed).length > 0
                ) {
                  add(trimmed);
                } else {
                  add(suggestions[active].value);
                }
              } else if (open && event.key === "Escape") {
                event.stopPropagation();
                setDismissed(true);
              } else if (event.key === "Enter" || (kind !== "labels" && event.key === ",")) {
                event.preventDefault();
                add(draft);
              } else if (event.key === "Backspace" && !draft && values.length > 0) {
                onChange(values.slice(0, -1));
              }
            }}
            className="selectable h-5 min-w-[90px] flex-1 bg-transparent text-xs outline-none placeholder:text-fg-3"
          />
        </div>

        <button
          type="button"
          tabIndex={-1}
          aria-label={`Toggle ${label} suggestions`}
          onMouseDown={(event) => {
            event.preventDefault();
            if (open) {
              setDismissed(true);
            } else {
              inputRef.current?.focus();
              setDismissed(false);
              setHighlight(0);
            }
          }}
          className="flex size-5 shrink-0 items-center justify-center rounded text-fg-3 hover:bg-hover hover:text-fg"
        >
          <ChevronDown size={12} className={cn("transition-transform", open && "rotate-180")} />
        </button>
      </div>

      {open && (
        <ul
          id={listId}
          role="listbox"
          aria-label={`${label} suggestions`}
          onMouseDown={(event) => event.preventDefault()}
          className="absolute top-full right-0 left-0 z-30 mt-1 max-h-64 overflow-auto rounded-lg border border-line bg-raised py-1 text-xs shadow-popover"
        >
          {suggestions.map((suggestion, index) => {
            const prevGroup = index > 0 ? suggestions[index - 1].group : undefined;
            const heading =
              showGroups && (index === 0 || suggestion.group !== prevGroup) ? groupHeading(suggestion.group) : null;
            return (
              <Fragment key={suggestion.value}>
                {heading && (
                  <li role="presentation" className="list-none">
                    {index > 0 && <div className="mx-2 my-1 h-px bg-line-soft" />}
                    <div className="px-2.5 pt-1 pb-0.5 text-[10px] font-semibold tracking-wider text-fg-3 uppercase">
                      {heading}
                    </div>
                  </li>
                )}
                <li
                  id={`${listId}-${index}`}
                  role="option"
                  aria-selected={index === active}
                  onMouseDown={(event) => {
                    event.preventDefault();
                    add(suggestion.value);
                  }}
                  onMouseEnter={() => setHighlight(index)}
                  className={cn("cursor-pointer truncate px-2.5 py-1.5", index === active && "bg-active")}
                >
                  {renderOption(suggestion)}
                </li>
              </Fragment>
            );
          })}
        </ul>
      )}
    </div>
  );
}

function fallbackAvatarUrl(login: string): string {
  if (login.toLowerCase().endsWith("[bot]")) {
    return `https://github.com/apps/${encodeURIComponent(login.slice(0, -5))}.png?size=64`;
  }
  return `https://github.com/${encodeURIComponent(login)}.png?size=64`;
}

/**
 * Direct one-click toggle pills for recent workspace repos, people, and labels,
 * with a searchable `+ More` popover rendered in a portal so it never clips inside dialogs.
 */
export function TogglePillPicker({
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
  const [coords, setCoords] = useState<{ top: number; left: number; maxHeight: number } | null>(null);
  const triggerRef = useRef<HTMLButtonElement>(null);
  const popoverRef = useRef<HTMLDivElement>(null);
  const searchRef = useRef<HTMLInputElement>(null);

  const quickSuggestions = useSuggestionItems(kind, "", listedRepos, true);
  const popoverSuggestions = useSuggestionItems(kind, searchText, listedRepos, popoverOpen);
  const labelColors = useLabelColors(listedRepos, kind === "labels");

  useLayoutEffect(() => {
    if (!popoverOpen) return;
    const position = () => {
      const button = triggerRef.current;
      if (!button) return;
      const rect = button.getBoundingClientRect();
      const width = 320;
      const margin = 12;
      const left = Math.max(margin, Math.min(rect.left, window.innerWidth - width - margin));
      const spaceBelow = window.innerHeight - rect.bottom - margin - 6;
      const spaceAbove = rect.top - margin - 6;
      if (spaceBelow >= 220 || spaceBelow >= spaceAbove) {
        setCoords({ top: rect.bottom + 6, left, maxHeight: Math.min(340, Math.max(160, spaceBelow - 48)) });
      } else {
        const listMax = Math.min(340, Math.max(160, spaceAbove - 48));
        const estimatedHeight = listMax + 48;
        setCoords({ top: Math.max(margin, rect.top - 6 - estimatedHeight), left, maxHeight: listMax });
      }
    };
    position();
    window.addEventListener("resize", position);
    window.addEventListener("scroll", position, true);
    return () => {
      window.removeEventListener("resize", position);
      window.removeEventListener("scroll", position, true);
    };
  }, [popoverOpen]);

  useEffect(() => {
    if (!popoverOpen) return;
    requestAnimationFrame(() => searchRef.current?.focus());
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target as Node;
      if (
        triggerRef.current?.contains(target) ||
        popoverRef.current?.contains(target)
      ) {
        return;
      }
      setPopoverOpen(false);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.stopPropagation();
        setPopoverOpen(false);
        triggerRef.current?.focus();
      }
    };
    document.addEventListener("pointerdown", onPointerDown, true);
    document.addEventListener("keydown", onKeyDown, true);
    return () => {
      document.removeEventListener("pointerdown", onPointerDown, true);
      document.removeEventListener("keydown", onKeyDown, true);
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
    if (kind === "repos") {
      const topOrg = quickSuggestions.find(
        (item) => isOrgScope(item.value) && !selectedKeys.has(item.value.toLowerCase()),
      );
      if (topOrg) {
        result.push({ value: topOrg.value, selected: false, item: topOrg });
        added += 1;
      }
    }
    for (const item of quickSuggestions) {
      if (added >= unselectedCap) break;
      if (kind === "repos" && isOrgScope(item.value)) continue;
      if (!selectedKeys.has(item.value.toLowerCase())) {
        result.push({ value: item.value, selected: false, item });
        added += 1;
      }
    }
    return result;
  }, [kind, quickSuggestions, selectedKeys, values]);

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
  const showPeopleGroups = kind === "people" && popoverSuggestions.some((s) => s.group !== undefined);
  const showRepoGroups = kind === "repos" && popoverSuggestions.some((s) => isOrgScope(s.value));

  const popover =
    popoverOpen && coords && typeof document !== "undefined"
      ? createPortal(
          <div
            ref={popoverRef}
            style={{ top: coords.top, left: coords.left }}
            className="fixed z-[60] w-[320px] overflow-hidden rounded-lg border border-line bg-surface shadow-lg"
          >
            <div className="border-b border-line-soft p-2">
              <div className="flex h-7 items-center gap-1.5 rounded-md bg-fg/[0.05] px-2 focus-within:ring-1 focus-within:ring-accent">
                <Search size={12} className="shrink-0 text-fg-3" />
                <input
                  ref={searchRef}
                  value={searchText}
                  placeholder={placeholder}
                  aria-label={placeholder}
                  aria-expanded={popoverOpen}
                  spellCheck={false}
                  autoComplete="off"
                  onChange={(event) => setSearchText(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === "Enter") {
                      event.preventDefault();
                      commitSearch();
                    }
                  }}
                  className="selectable min-w-0 flex-1 bg-transparent text-xs text-fg outline-none placeholder:text-fg-3"
                />
                {searchText && (
                  <button
                    type="button"
                    aria-label="Clear search"
                    onClick={() => {
                      setSearchText("");
                      searchRef.current?.focus();
                    }}
                    className="flex size-4 shrink-0 items-center justify-center rounded-full text-fg-3 hover:text-fg"
                  >
                    <X size={11} />
                  </button>
                )}
              </div>
            </div>

            <div style={{ maxHeight: coords.maxHeight }} className="overflow-y-auto p-1">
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
                  let heading: string | null = null;
                  if (showPeopleGroups) {
                    const prevGroup = index > 0 ? popoverSuggestions[index - 1].group : undefined;
                    if (index === 0 || suggestion.group !== prevGroup) {
                      heading = groupHeading(suggestion.group);
                    }
                  } else if (showRepoGroups) {
                    const isOrg = isOrgScope(suggestion.value);
                    const prevIsOrg = index > 0 ? isOrgScope(popoverSuggestions[index - 1].value) : undefined;
                    if (index === 0 || isOrg !== prevIsOrg) {
                      heading = isOrg ? "Organizations" : "Repositories";
                    }
                  }
                  const isSelected = selectedKeys.has(suggestion.value.toLowerCase());
                  const hex = kind === "labels" ? normalizeLabelHex(suggestion.color) : null;
                  const orgName = kind === "repos" ? orgScopeName(suggestion.value) : null;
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
                        {kind === "repos" &&
                          (orgName ? (
                            <span className="flex min-w-0 flex-1 items-center gap-2">
                              <Building2 size={13} className="shrink-0 text-fg-2" />
                              <span className="truncate font-medium text-fg">{orgName}</span>
                              <span className="shrink-0 text-[11px] text-fg-3">All repos</span>
                            </span>
                          ) : (
                            <span className="min-w-0 flex-1 truncate">
                              <RepoLabel repo={suggestion.value} />
                            </span>
                          ))}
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
          </div>,
          document.body,
        )
      : null;

  return (
    <div className="flex min-w-0 flex-1 flex-wrap items-center gap-1.5">
      {inlineItems.map(({ value, selected, item }) => {
        const labelHex =
          kind === "labels" ? normalizeLabelHex(item?.color ?? labelColors.get(value.toLowerCase())) : null;
        const coloredLabel = selected && kind === "labels" && labelHex !== null;
        const orgName = kind === "repos" ? orgScopeName(value) : null;
        return (
          <button
            key={value}
            type="button"
            aria-pressed={selected}
            title={kind === "repos" ? (orgName ? `All repositories in ${orgName}` : value) : undefined}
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
              (orgName ? (
                <>
                  <Building2 size={11} className="shrink-0" />
                  <span className="truncate">{orgName}</span>
                </>
              ) : shareSingleOwner && value.includes("/") ? (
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

      <button
        ref={triggerRef}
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

      {popover}
    </div>
  );
}
