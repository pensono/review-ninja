import { orgScopeName, parseLabels, parsePeople, parseRepos, repoSearchQualifier } from "@/lib/priority";

/** Whether draft pull requests appear in a triage list. */
export type TriageDraftFilter = "include" | "readyOnly" | "draftsOnly";

/** Whose pull requests appear in a triage list. */
export type TriageAuthorFilter = "anyone" | "excludeMe" | "onlyMe" | "reviewRequested";

/** How pull requests in a triage list are ordered. */
export type TriageSort = "updated" | "created";

/** Whether a token filter includes or excludes matching pull requests. */
export type TriageFilterMode = "include" | "exclude";

/** Row density for pull request lists in Triage. */
export type TriageRowStyle = "comfortable" | "compact";

/** One configurable list in the Triage dashboard. */
export interface TriageList {
  id: string;
  name: string;
  repos: string[];
  reposMode: TriageFilterMode;
  people: string[];
  peopleMode: TriageFilterMode;
  labels: string[];
  labelsMode: TriageFilterMode;
  titleFilters: string[];
  titleFiltersMode: TriageFilterMode;
  drafts: TriageDraftFilter;
  authors: TriageAuthorFilter;
  sort: TriageSort;
  query: string;
  useRawQuery: boolean;
  rawQuery: string;
  collapsed: boolean;
}

export function createTriageList(partial: Partial<TriageList> = {}): TriageList {
  return {
    id: partial.id ?? (typeof crypto !== "undefined" && "randomUUID" in crypto ? crypto.randomUUID() : `triage-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`),
    name: partial.name ?? "",
    repos: partial.repos ?? [],
    reposMode: isTriageFilterMode(partial.reposMode) ? partial.reposMode : "include",
    people: partial.people ?? [],
    peopleMode: isTriageFilterMode(partial.peopleMode) ? partial.peopleMode : "include",
    labels: partial.labels ?? [],
    labelsMode: isTriageFilterMode(partial.labelsMode) ? partial.labelsMode : "include",
    titleFilters: Array.isArray(partial.titleFilters)
      ? partial.titleFilters.filter((term): term is string => typeof term === "string")
      : [],
    titleFiltersMode: isTriageFilterMode(partial.titleFiltersMode) ? partial.titleFiltersMode : "include",
    drafts: partial.drafts ?? "include",
    authors: partial.authors ?? "anyone",
    sort: partial.sort ?? "updated",
    query: partial.query ?? "",
    useRawQuery: Boolean(partial.useRawQuery),
    rawQuery: partial.rawQuery ?? "",
    collapsed: partial.collapsed ?? false,
  };
}

export function isTriageDraftFilter(value: unknown): value is TriageDraftFilter {
  return value === "include" || value === "readyOnly" || value === "draftsOnly";
}

export function isTriageAuthorFilter(value: unknown): value is TriageAuthorFilter {
  return value === "anyone" || value === "excludeMe" || value === "onlyMe" || value === "reviewRequested";
}

export function isTriageSort(value: unknown): value is TriageSort {
  return value === "updated" || value === "created";
}

export function isTriageFilterMode(value: unknown): value is TriageFilterMode {
  return value === "include" || value === "exclude";
}

/** Whether the list has enough scope to run a meaningful GitHub search (never scans all of public GitHub). */
export function isTriageListConfigured(list: TriageList): boolean {
  if (list.useRawQuery) {
    return list.rawQuery.trim() !== "";
  }
  return (
    (list.repos.length > 0 && list.reposMode !== "exclude") ||
    (list.people.length > 0 && list.peopleMode !== "exclude") ||
    list.authors !== "anyone" ||
    list.query.trim() !== ""
  );
}

/** A readable fallback heading when the user hasn't typed a custom title. */
export function triageDisplayName(list: TriageList): string {
  const trimmed = list.name.trim();
  if (trimmed) return trimmed;
  if (list.useRawQuery) {
    const raw = list.rawQuery.trim();
    return raw || "Custom query";
  }
  if (list.repos.length > 0 && list.reposMode !== "exclude") {
    const short = list.repos.map((r) => orgScopeName(r) ?? r.split("/").pop() ?? r);
    if (short.length <= 5) return short.join(", ");
    return `${short.slice(0, 5).join(", ")} + ${short.length - 5} more`;
  }
  if (list.authors === "reviewRequested") return "Review requested";
  if (list.authors === "onlyMe") return "My pull requests";
  if (list.people.length > 0 && list.peopleMode !== "exclude") {
    return list.people.slice(0, 2).join(", ");
  }
  return "Untitled list";
}

const TRAILING_TAB_PUNCT = /[,;:]+$/;

function capitalizeTabWord(word: string): string {
  const chars = Array.from(word);
  if (chars.length === 0) return word;
  return chars[0].toUpperCase() + chars.slice(1).join("");
}

/**
 * Short, force-capitalized label for toolbar tabs: fits whole words up to `maxLength` characters,
 * truncating with an ellipsis only when the first word itself exceeds the limit.
 */
export function formatTriageTabLabel(text: string, maxLength = 15): string {
  const words = text.trim().split(/\s+/).filter(Boolean);
  if (words.length === 0) return "Untitled";

  const limit = Math.max(2, maxLength);
  const firstWord = words.length > 1 ? words[0].replace(TRAILING_TAB_PUNCT, "") : words[0];
  const firstChars = Array.from(firstWord);
  if (firstChars.length > limit) {
    return capitalizeTabWord(`${firstChars.slice(0, limit - 1).join("")}…`);
  }

  const selected = [words[0]];
  let length = Array.from(words[0]).length;
  let stoppedEarly = false;

  for (const word of words.slice(1)) {
    const wordLen = Array.from(word).length;
    if (length + 1 + wordLen <= limit) {
      selected.push(word);
      length += 1 + wordLen;
    } else {
      stoppedEarly = true;
      break;
    }
  }

  if (stoppedEarly) {
    const cleaned = selected[selected.length - 1].replace(TRAILING_TAB_PUNCT, "");
    if (cleaned) {
      selected[selected.length - 1] = cleaned;
    } else {
      selected.pop();
    }
  }

  return selected.map(capitalizeTabWord).join(" ");
}

export function triageTabLabel(list: TriageList, maxLength = 15): string {
  return formatTriageTabLabel(triageDisplayName(list), maxLength);
}

const BASE = "is:pr is:open archived:false";

function labelQualifiers(labels: string[], mode: TriageFilterMode): string[] {
  if (labels.length === 0) return [];
  const quoted = labels.map((label) => `"${label.replaceAll('"', "")}"`);
  if (mode === "exclude") return quoted.map((label) => `-label:${label}`);
  return [`label:${quoted.join(",")}`];
}

/** Seeds a full editable GitHub query string when switching from visual filters to raw query mode. */
export function triageSeedRawQuery(list: TriageList): string {
  const trimmedQuery = list.query.trim();
  const hasExplicitSort = /\bsort:/.test(trimmedQuery);
  const sortSuffix = hasExplicitSort
    ? null
    : list.sort === "created"
      ? "sort:created-desc"
      : "sort:updated-desc";

  const parts: string[] = [BASE];
  const excludingRepos = list.reposMode === "exclude";
  parts.push(...list.repos.map((r) => repoSearchQualifier(r, excludingRepos)));

  if (list.drafts === "readyOnly") parts.push("draft:false");
  else if (list.drafts === "draftsOnly") parts.push("draft:true");

  const excludingPeople = list.peopleMode === "exclude";
  if (list.people.length === 0 || excludingPeople) {
    if (list.authors === "excludeMe") parts.push("-author:@me");
    else if (list.authors === "onlyMe") parts.push("author:@me");
    else if (list.authors === "reviewRequested") parts.push("review-requested:@me");
    if (excludingPeople) {
      for (const person of list.people) parts.push(`-author:${person}`);
    }
  } else {
    for (const person of list.people) parts.push(`author:${person}`);
    if (list.authors === "reviewRequested") parts.push("review-requested:@me");
  }

  parts.push(...labelQualifiers(list.labels, list.labelsMode ?? "include"));

  const cleanedTitles = list.titleFilters
    .map((term) => term.trim().replaceAll('"', ""))
    .filter(Boolean);
  for (const term of cleanedTitles) {
    parts.push(list.titleFiltersMode === "exclude" ? `-"${term}"` : `"${term}"`, "in:title");
  }

  if (trimmedQuery) parts.push(trimmedQuery);
  if (sortSuffix) parts.push(sortSuffix);
  return parts.join(" ");
}

function tokenizeSearchQuery(query: string): string[] {
  const tokens: string[] = [];
  let current = "";
  let inQuotes = false;
  for (const ch of query) {
    if (ch === '"') {
      inQuotes = !inQuotes;
      current += ch;
    } else if (/\s/.test(ch) && !inQuotes) {
      if (current) {
        tokens.push(current);
        current = "";
      }
    } else {
      current += ch;
    }
  }
  if (current) tokens.push(current);
  return tokens;
}

function unquoteToken(value: string): string {
  const trimmed = value.trim();
  if (trimmed.startsWith('"') && trimmed.endsWith('"') && trimmed.length >= 2) {
    return trimmed.slice(1, -1).trim();
  }
  return trimmed;
}

function isTitleTermToken(token: string): boolean {
  const body = token.startsWith("-") ? token.slice(1) : token;
  if (!body) return false;
  if (body.startsWith('"') && body.endsWith('"') && body.length >= 2) return true;
  return !body.includes(":");
}

function splitLabelValues(rawValue: string): string[] {
  const out: string[] = [];
  let current = "";
  let inQuotes = false;
  for (const ch of rawValue) {
    if (ch === '"') {
      inQuotes = !inQuotes;
    } else if (ch === "," && !inQuotes) {
      const cleaned = current.trim();
      if (cleaned) out.push(cleaned);
      current = "";
    } else {
      current += ch;
    }
  }
  const tail = current.trim();
  if (tail) out.push(tail);
  return out;
}

function appendUniqueCaseInsensitive(target: string[], value: string) {
  if (!value) return;
  const lower = value.toLowerCase();
  if (!target.some((existing) => existing.toLowerCase() === lower)) {
    target.push(value);
  }
}

/**
 * Best-effort conversion from a raw GitHub search query back into visual filter fields.
 * Unrecognized qualifiers (or mixed include+exclude pairs) are preserved in `query`.
 */
export function applyRawTriageQuery(list: TriageList, raw: string): TriageList {
  const trimmed = raw.trim();
  const next: TriageList = {
    ...list,
    rawQuery: trimmed,
    useRawQuery: false,
    repos: [],
    reposMode: "include",
    people: [],
    peopleMode: "include",
    labels: [],
    labelsMode: "include",
    titleFilters: [],
    titleFiltersMode: "include",
    drafts: "include",
    authors: "anyone",
    sort: "updated",
    query: "",
  };

  if (!trimmed) return next;

  const tokens = tokenizeSearchQuery(trimmed);
  const includedRepos: string[] = [];
  const excludedRepos: string[] = [];
  const includedPeople: string[] = [];
  const excludedPeople: string[] = [];
  const includedLabels: string[] = [];
  const excludedLabels: string[] = [];
  const includedTitles: string[] = [];
  const excludedTitles: string[] = [];
  const extras: string[] = [];

  for (let i = 0; i < tokens.length; ) {
    const token = tokens[i];
    const lower = token.toLowerCase();

    if (i + 1 < tokens.length && tokens[i + 1].toLowerCase() === "in:title" && isTitleTermToken(token)) {
      const negated = token.startsWith("-");
      const value = unquoteToken(negated ? token.slice(1) : token);
      appendUniqueCaseInsensitive(negated ? excludedTitles : includedTitles, value);
      i += 2;
      continue;
    }

    if (lower === "in:title" && i + 1 < tokens.length && isTitleTermToken(tokens[i + 1])) {
      const termToken = tokens[i + 1];
      const negated = termToken.startsWith("-");
      const value = unquoteToken(negated ? termToken.slice(1) : termToken);
      appendUniqueCaseInsensitive(negated ? excludedTitles : includedTitles, value);
      i += 2;
      continue;
    }

    if (
      lower === "is:pr" ||
      lower === "type:pr" ||
      lower === "is:open" ||
      lower === "state:open" ||
      lower === "archived:false"
    ) {
      i += 1;
      continue;
    }

    if (lower === "draft:false") {
      next.drafts = "readyOnly";
      i += 1;
      continue;
    }
    if (lower === "draft:true") {
      next.drafts = "draftsOnly";
      i += 1;
      continue;
    }
    if (lower === "sort:updated-desc") {
      next.sort = "updated";
      i += 1;
      continue;
    }
    if (lower === "sort:created-desc") {
      next.sort = "created";
      i += 1;
      continue;
    }
    if (lower === "-author:@me") {
      next.authors = "excludeMe";
      i += 1;
      continue;
    }
    if (lower === "author:@me") {
      next.authors = "onlyMe";
      i += 1;
      continue;
    }
    if (lower === "review-requested:@me") {
      next.authors = "reviewRequested";
      i += 1;
      continue;
    }

    const negated = token.startsWith("-");
    const body = negated ? token.slice(1) : token;
    const colon = body.indexOf(":");
    if (colon > 0) {
      const key = body.slice(0, colon).toLowerCase();
      const value = body.slice(colon + 1);
      if (key === "repo") {
        const cleaned = unquoteToken(value);
        if (cleaned.includes("/")) {
          appendUniqueCaseInsensitive(negated ? excludedRepos : includedRepos, cleaned);
          i += 1;
          continue;
        }
      } else if (key === "org") {
        const cleaned = unquoteToken(value);
        if (cleaned) {
          appendUniqueCaseInsensitive(negated ? excludedRepos : includedRepos, `${cleaned}/*`);
          i += 1;
          continue;
        }
      } else if (key === "author") {
        let cleaned = unquoteToken(value);
        if (cleaned.startsWith("@")) cleaned = cleaned.slice(1);
        if (cleaned) {
          appendUniqueCaseInsensitive(negated ? excludedPeople : includedPeople, cleaned);
          i += 1;
          continue;
        }
      } else if (key === "label") {
        const values = splitLabelValues(value);
        if (values.length > 0) {
          for (const label of values) {
            appendUniqueCaseInsensitive(negated ? excludedLabels : includedLabels, label);
          }
          i += 1;
          continue;
        }
      }
    }

    extras.push(token);
    i += 1;
  }

  if (includedRepos.length > 0) {
    next.repos = includedRepos;
    next.reposMode = "include";
    extras.push(...excludedRepos.map((r) => repoSearchQualifier(r, true)));
  } else if (excludedRepos.length > 0) {
    next.repos = excludedRepos;
    next.reposMode = "exclude";
  }

  if (includedPeople.length > 0) {
    next.people = includedPeople;
    next.peopleMode = "include";
    extras.push(...excludedPeople.map((p) => `-author:${p}`));
  } else if (excludedPeople.length > 0) {
    next.people = excludedPeople;
    next.peopleMode = "exclude";
  }

  if (includedLabels.length > 0) {
    next.labels = includedLabels;
    next.labelsMode = "include";
    extras.push(...excludedLabels.map((l) => `-label:"${l.replaceAll('"', "")}"`));
  } else if (excludedLabels.length > 0) {
    next.labels = excludedLabels;
    next.labelsMode = "exclude";
  }

  if (includedTitles.length > 0) {
    next.titleFilters = includedTitles;
    next.titleFiltersMode = "include";
    for (const term of excludedTitles) {
      extras.push(`-"${term.replaceAll('"', "")}"`, "in:title");
    }
  } else if (excludedTitles.length > 0) {
    next.titleFilters = excludedTitles;
    next.titleFiltersMode = "exclude";
  }

  next.query = extras.join(" ");
  return next;
}

/**
 * GitHub search queries for this triage list. When `useRawQuery` is set, `rawQuery` runs
 * verbatim (including `is:pr`, `is:open`, and `sort:` as typed). Otherwise visual filters
 * compose into one search (or one per included person).
 */
export function triageQueries(list: TriageList): string[] {
  if (list.useRawQuery) {
    const raw = list.rawQuery.trim();
    return raw ? [raw] : [];
  }
  if (!isTriageListConfigured(list)) return [];

  const excludingRepos = list.reposMode === "exclude";
  const repoTerms = list.repos.map((r) => repoSearchQualifier(r, excludingRepos));
  const excludingPeople = list.peopleMode === "exclude";
  const labelTerms = labelQualifiers(list.labels, list.labelsMode ?? "include");
  const trimmedQuery = list.query.trim();
  const hasExplicitSort = /\bsort:/.test(trimmedQuery);
  const sortSuffix = hasExplicitSort
    ? null
    : list.sort === "created"
      ? "sort:created-desc"
      : "sort:updated-desc";

  if (list.people.length > 0 && !excludingPeople) {
    const baseParts = [BASE, ...repoTerms];
    const tailParts: string[] = [];
    if (list.drafts === "readyOnly") tailParts.push("draft:false");
    else if (list.drafts === "draftsOnly") tailParts.push("draft:true");
    if (list.authors === "reviewRequested") tailParts.push("review-requested:@me");
    tailParts.push(...labelTerms);
    if (trimmedQuery) tailParts.push(trimmedQuery);
    if (sortSuffix) tailParts.push(sortSuffix);
    return list.people.map((person) => [...baseParts, `author:${person}`, ...tailParts].join(" "));
  }

  const shared: string[] = [BASE, ...repoTerms];

  if (list.drafts === "readyOnly") shared.push("draft:false");
  else if (list.drafts === "draftsOnly") shared.push("draft:true");

  if (list.authors === "excludeMe") shared.push("-author:@me");
  else if (list.authors === "onlyMe") shared.push("author:@me");
  else if (list.authors === "reviewRequested") shared.push("review-requested:@me");

  if (excludingPeople) {
    for (const person of list.people) shared.push(`-author:${person}`);
  }

  shared.push(...labelTerms);
  if (trimmedQuery) shared.push(trimmedQuery);
  if (sortSuffix) shared.push(sortSuffix);
  return [shared.join(" ")];
}

export function mergeTriageSearches<T extends { id: string; createdAt: string; updatedAt: string }>(
  results: readonly { total: number; pulls: readonly T[] }[],
  sort: TriageSort,
  limit = 50,
): { total: number; pulls: T[] } {
  const byId = new Map<string, T>();
  for (const result of results) for (const pull of result.pulls) byId.set(pull.id, pull);
  const pulls = [...byId.values()].sort((a, b) =>
    sort === "created"
      ? b.createdAt.localeCompare(a.createdAt)
      : b.updatedAt.localeCompare(a.updatedAt),
  );
  const total = Math.max(pulls.length, ...results.map((result) => result.total));
  return { total, pulls: pulls.slice(0, limit) };
}

/** Whether a pull request title passes a triage list's case-insensitive substring filters. */
export function triageMatchesTitle(
  title: string,
  list: Pick<TriageList, "useRawQuery" | "titleFilters" | "titleFiltersMode">,
): boolean {
  if (list.useRawQuery) return true;
  const terms = list.titleFilters.map((term) => term.trim()).filter(Boolean);
  if (terms.length === 0) return true;
  const lower = title.toLowerCase();
  const matched = terms.some((term) => lower.includes(term.toLowerCase()));
  return list.titleFiltersMode === "exclude" ? !matched : matched;
}

/** Filters pull requests by a triage list's title substring rules. */
export function filterTriagePulls<T extends { title: string }>(
  pulls: readonly T[],
  list: Pick<TriageList, "useRawQuery" | "titleFilters" | "titleFiltersMode">,
): T[] {
  if (list.useRawQuery || list.titleFilters.length === 0) return [...pulls];
  return pulls.filter((pull) => triageMatchesTitle(pull.title, list));
}

/** Encodes a triage list's query-relevant settings into URL parameters for `/api/triage`. */
export function triageParams(list: TriageList): URLSearchParams {
  const params = new URLSearchParams();
  if (list.useRawQuery) {
    params.set("raw", "1");
    if (list.rawQuery.trim()) params.set("q", list.rawQuery.trim());
    return params;
  }
  for (const repo of list.repos) params.append("repo", repo);
  if (list.reposMode === "exclude") params.set("reposMode", "exclude");
  for (const person of list.people) params.append("person", person);
  if (list.peopleMode === "exclude") params.set("peopleMode", "exclude");
  for (const label of list.labels) params.append("label", label);
  if (list.labelsMode === "exclude") params.set("labelsMode", "exclude");
  if (list.drafts !== "include") params.set("drafts", list.drafts);
  if (list.authors !== "anyone") params.set("authors", list.authors);
  if (list.sort !== "updated") params.set("sort", list.sort);
  if (list.query.trim()) params.set("q", list.query.trim());
  return params;
}

export function triageFromParams(params: URLSearchParams): TriageList {
  const useRawQuery = params.get("raw") === "1";
  if (useRawQuery) {
    return createTriageList({
      id: "triage",
      useRawQuery: true,
      rawQuery: params.get("q") ?? "",
    });
  }
  const drafts = params.get("drafts");
  const authors = params.get("authors");
  const sort = params.get("sort");
  const reposMode = params.get("reposMode");
  const peopleMode = params.get("peopleMode");
  const labelsMode = params.get("labelsMode");
  return createTriageList({
    id: "triage",
    repos: parseRepos(params.getAll("repo").join(",")),
    reposMode: isTriageFilterMode(reposMode) ? reposMode : "include",
    people: parsePeople(params.getAll("person").join(",")),
    peopleMode: isTriageFilterMode(peopleMode) ? peopleMode : "include",
    labels: parseLabels(params.getAll("label").join(",")),
    labelsMode: isTriageFilterMode(labelsMode) ? labelsMode : "include",
    drafts: isTriageDraftFilter(drafts) ? drafts : "include",
    authors: isTriageAuthorFilter(authors) ? authors : "anyone",
    sort: isTriageSort(sort) ? sort : "updated",
    query: params.get("q") ?? "",
  });
}

/** Computes the resting leading X coordinate for each tab in `order` given variable tab widths. */
export function horizontalTabOrigins(
  order: readonly string[],
  widths: Readonly<Record<string, number>>,
  baseX: number,
  spacing: number,
): Record<string, number> {
  const origins: Record<string, number> = {};
  let x = baseX;
  for (const tab of order) {
    origins[tab] = x;
    x += (widths[tab] ?? 0) + spacing;
  }
  return origins;
}

/**
 * Advances a variable-width horizontal tab strip order as `dragged` moves to `draggedMinX`.
 * Uses trailing-edge-past-midpoint rightward and leading-edge-past-midpoint leftward, which is
 * hysteresis-stable for arbitrary tab width ratios.
 */
export function reorderHorizontalTabs(
  order: readonly string[],
  dragged: string,
  draggedMinX: number,
  widths: Readonly<Record<string, number>>,
  baseX: number,
  spacing: number,
): string[] {
  let idx = order.indexOf(dragged);
  if (idx < 0 || order.length <= 1) return [...order];
  const nextOrder = [...order];
  const draggedWidth = widths[dragged] ?? 0;
  const draggedMaxX = draggedMinX + draggedWidth;
  const origins = horizontalTabOrigins(nextOrder, widths, baseX, spacing);

  while (idx < nextOrder.length - 1) {
    const neighbor = nextOrder[idx + 1];
    const neighborWidth = widths[neighbor] ?? 0;
    const neighborMidX = (origins[neighbor] ?? 0) + neighborWidth / 2;
    if (draggedMaxX > neighborMidX) {
      nextOrder[idx] = neighbor;
      nextOrder[idx + 1] = dragged;
      const slotX = origins[dragged] ?? baseX;
      origins[neighbor] = slotX;
      origins[dragged] = slotX + neighborWidth + spacing;
      idx += 1;
    } else {
      break;
    }
  }

  while (idx > 0) {
    const neighbor = nextOrder[idx - 1];
    const neighborWidth = widths[neighbor] ?? 0;
    const neighborMidX = (origins[neighbor] ?? 0) + neighborWidth / 2;
    if (draggedMinX < neighborMidX) {
      nextOrder[idx] = neighbor;
      nextOrder[idx - 1] = dragged;
      const slotX = origins[neighbor] ?? baseX;
      origins[dragged] = slotX;
      origins[neighbor] = slotX + draggedWidth + spacing;
      idx -= 1;
    } else {
      break;
    }
  }

  return nextOrder;
}
