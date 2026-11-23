/** What a custom section's rule field can suggest. */
export type SuggestionKind = "people" | "repos" | "labels";

export function isSuggestionKind(value: string): value is SuggestionKind {
  return value === "people" || value === "repos" || value === "labels";
}

/** The entry being typed in comma-separated text: everything after the last comma. */
export function typedEntry(text: string): string {
  return text.slice(text.lastIndexOf(",") + 1).trimStart();
}

/** `text` with the entry being typed replaced by `value`, ready for the next entry. */
export function completeEntry(text: string, value: string): string {
  const head = text.slice(0, text.lastIndexOf(",") + 1);
  return `${head}${head ? " " : ""}${value}, `;
}

/**
 * The candidates worth offering for the entry being typed, in order: those starting with it (or whose
 * name after a slash does), then those containing it. Entries already listed are left out.
 */
export function matchSuggestions(candidates: readonly string[], text: string, limit = 8): string[] {
  const entry = typedEntry(text).replace(/^@/, "").toLowerCase();
  const taken = new Set(
    text
      .split(",")
      .slice(0, -1)
      .map((listed) => listed.trim().replace(/^@/, "").toLowerCase()),
  );
  const seen = new Set<string>();
  const starting: string[] = [];
  const containing: string[] = [];
  for (const candidate of candidates) {
    const key = candidate.toLowerCase();
    if (seen.has(key) || taken.has(key) || key === entry) continue;
    seen.add(key);
    if (key.startsWith(entry) || key.includes(`/${entry}`)) starting.push(candidate);
    else if (key.includes(entry)) containing.push(candidate);
  }
  return [...starting, ...containing].slice(0, limit);
}

/** The repositories to look up labels and people in: those listed, or else the ones seen most often. */
export function suggestionRepos(listed: readonly string[], seen: readonly string[], limit = 5): string[] {
  if (listed.length > 0) return listed.slice(0, limit);
  const counts = new Map<string, number>();
  for (const repo of seen) counts.set(repo, (counts.get(repo) ?? 0) + 1);
  return [...counts]
    .sort((a, b) => b[1] - a[1])
    .slice(0, limit)
    .map(([repo]) => repo);
}
