import type { FileDiff } from "./model";

/** The rows of a block of changes, by its index in `changes`, as `[start, end)`. */
export function changeRows(diff: FileDiff, change: number): [number, number] {
  const start = diff.changes[change];
  let end = start;
  while (end < diff.rows.length && diff.rows[end].kind !== "context") end++;
  return [start, end];
}

const firstNonImportCache = new WeakMap<FileDiff, number | null>();

/**
 * The block of changes a file opens at, by its index in `diff.changes`: the first, or when skipping imports the
 * first that changes more than imports. Null when nothing changed.
 */
export function firstChangeToShow(diff: FileDiff, skipImports: boolean): number | null {
  if (diff.changes.length === 0) return null;
  if (!skipImports) return 0;
  if (firstNonImportCache.has(diff)) return firstNonImportCache.get(diff)!;
  const gaps = new Set(diff.gaps.map((gap) => gap.beforeRow));
  let old = createScanner();
  let next = createScanner();
  let change = 0;
  let imports = 0;
  let other = false;
  const { rows } = diff;
  let result = 0;
  for (let index = 0; index < rows.length; index++) {
    const row = rows[index];
    if (gaps.size > 0 && gaps.has(index)) {
      old = createScanner();
      next = createScanner();
    }
    let inOld = false;
    let inNew = false;
    if (row.kind === "context" && old.depth === next.depth) {
      inOld = old.scan(row.text);
      next.depth = old.depth;
      inNew = inOld;
    } else {
      inOld = row.kind !== "add" && old.scan(row.text);
      inNew = row.kind !== "del" && next.scan(row.text);
    }
    if (row.kind === "context") continue;
    if (row.kind === "del" ? inOld : inNew) imports++;
    else if (row.text.trim() !== "") other = true;
    if (index + 1 < rows.length && rows[index + 1].kind !== "context") continue;
    if (other || imports === 0) {
      result = change;
      break;
    }
    change++;
    imports = 0;
    other = false;
  }
  firstNonImportCache.set(diff, result);
  return result;
}

function startsImport(text: string): boolean {
  if (text.length === 0) return false;
  switch (text.charCodeAt(0)) {
    case 105: // 'i'
      return /^import[\s{]/.test(text) || /^include_once\b/.test(text);
    case 64: // '@'
      return /^(?:@\w+\s+)*import[\s{]/.test(text) || /^@(?:import|use|forward)\s/.test(text);
    case 102: // 'f'
      return /^from\s+[\w.]+\s+import\s/.test(text);
    case 101: // 'e'
      return (
        /^export\s+(?:type\s+)?(?:\*.*\bfrom\b|\{[^}]*\}\s*from\b|\{\s*$)/.test(text) ||
        /^extern\s+crate\s/.test(text)
      );
    case 99: // 'c'
    case 108: // 'l'
    case 118: // 'v'
      return /^(?:const|let|var|local)\s+[^=]+=\s*require\b/.test(text);
    case 114: // 'r'
      return /^(?:require|require_relative|require_once)\b/.test(text);
    case 35: // '#'
      return /^#\s*(?:include|import)\b/.test(text);
    case 112: // 'p'
      return /^pub(?:\([^)]*\))?\s+use\s+[\w:\\{]/.test(text);
    case 117: // 'u'
      return (
        /^use\s+[\w:\\{]/.test(text) ||
        /^using\s+(?:static\s+)?[\w.]+(?:\s*=\s*[\w.<>,\s]+)?;/.test(text)
      );
    case 103: // 'g'
      return /^global\s+using\s+(?:static\s+)?[\w.]+(?:\s*=\s*[\w.<>,\s]+)?;/.test(text);
    default:
      return false;
  }
}

function trimLeadingSpace(line: string): string {
  let i = 0;
  while (i < line.length) {
    const c = line.charCodeAt(i);
    if (c === 32 || c === 9) i++;
    else break;
  }
  return i === 0 ? line : line.slice(i);
}

function createScanner() {
  const state = {
    depth: 0,
    scan(line: string): boolean {
      const text = trimLeadingSpace(line);
      if (state.depth > 0) {
        state.depth = Math.max(0, state.depth + brackets(text));
        return true;
      }
      if (!startsImport(text)) return false;
      state.depth = Math.max(0, brackets(text));
      return true;
    },
  };
  return state;
}

/**
 * Follows one side of a file line by line: called with each line in turn, it says whether the line belongs to a
 * statement that brings in other code.
 */
export function importScanner(): (line: string) => boolean {
  const scanner = createScanner();
  return scanner.scan;
}

function brackets(text: string): number {
  let count = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c === 123 || c === 40) count++;
    else if (c === 125 || c === 41) count--;
  }
  return count;
}
