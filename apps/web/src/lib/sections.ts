import { INBOX_SECTIONS } from "@/lib/github/types";
import { DEFAULT_PRIORITY, type PriorityRules } from "@/lib/priority";

/** A sidebar section the viewer defines: pull requests matching any of its rules. */
export interface CustomSection {
  id: string;
  name: string;
  rules: PriorityRules;
}

/** The custom section every viewer starts with, keeping the id High Priority always had. */
export const DEFAULT_SECTIONS: readonly CustomSection[] = [
  { id: "high-priority", name: "High Priority", rules: DEFAULT_PRIORITY },
];

export function newSection(): CustomSection {
  return { id: `section-${crypto.randomUUID()}`, name: "New section", rules: DEFAULT_PRIORITY };
}

/** The sections listing pull requests remembered in this browser. */
export const SAVED_SECTIONS = [
  { id: "pinned", title: "Pinned" },
  { id: "recents", title: "Recents" },
] as const;

/** The sessions pinned in Cursor on the computer the server runs on. */
export const CURSOR_SECTION = { id: "cursor", title: "Cursor sessions" } as const;

/** Every sidebar section in the order the viewer arranged them. */
export function sidebarSections(
  custom: readonly CustomSection[],
  order: readonly string[],
): { id: string; title: string; custom: boolean }[] {
  const all = [
    ...SAVED_SECTIONS.map((section) => ({ ...section, custom: false })),
    { ...CURSOR_SECTION, custom: false },
    ...custom.map((section) => ({ id: section.id, title: section.name, custom: true })),
    ...INBOX_SECTIONS.map((section) => ({ ...section, custom: false })),
  ];
  const byId = new Map(all.map((section) => [section.id, section]));
  return orderSections(
    order,
    all.map((section) => section.id),
  ).map((id) => byId.get(id)!);
}

/**
 * Every section in the order shown: as the viewer arranged them, with any they have not
 * placed, such as a section just added, after the one before it in `ids`.
 */
export function orderSections(order: readonly string[], ids: readonly string[]): string[] {
  const known = new Set(ids);
  const result = [...new Set(order)].filter((id) => known.has(id));
  ids.forEach((id, index) => {
    if (result.includes(id)) return;
    const before = ids
      .slice(0, index)
      .reverse()
      .find((other) => result.includes(other));
    result.splice(before === undefined ? 0 : result.indexOf(before) + 1, 0, id);
  });
  return result;
}

/**
 * The order with a section moved past the next one in a direction that `shown` holds,
 * so hidden sections are not counted as a step. Null when it is already at that end.
 */
export function moveSection(
  order: readonly string[],
  id: string,
  delta: -1 | 1,
  shown: ReadonlySet<string> = new Set(order),
): string[] | null {
  let target = order.indexOf(id);
  if (target === -1) return null;
  do target += delta;
  while (target >= 0 && target < order.length && !shown.has(order[target]));
  if (target < 0 || target >= order.length) return null;
  const neighbor = order[target];
  const rest = order.filter((other) => other !== id);
  const at = rest.indexOf(neighbor) + (delta > 0 ? 1 : 0);
  return [...rest.slice(0, at), id, ...rest.slice(at)];
}
