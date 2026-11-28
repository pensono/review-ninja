import type { FileDiff } from "./model";

/** The rows of a block of changes, by its index in `changes`, as `[start, end)`. */
export function changeRows(diff: FileDiff, change: number): [number, number] {
  const start = diff.changes[change];
  let end = start;
  while (end < diff.rows.length && diff.rows[end].kind !== "context") end++;
  return [start, end];
}

/**
 * The block of changes a file opens at, by its index in `diff.changes`: the first, or when skipping imports the
 * first that changes more than imports. Null when nothing changed.
 */
export function firstChangeToShow(diff: FileDiff, skipImports: boolean): number | null {
  if (diff.changes.length === 0) return null;
  if (!skipImports) return 0;
  const gaps = new Set(diff.gaps.map((gap) => gap.beforeRow));
  let old = importScanner();
  let next = importScanner();
  let change = 0;
  let imports = 0;
  let other = false;
  const { rows } = diff;
  for (let index = 0; index < rows.length; index++) {
    const row = rows[index];
    if (gaps.has(index)) {
      old = importScanner();
      next = importScanner();
    }
    const inOld = row.kind !== "add" && old(row.text);
    const inNew = row.kind !== "del" && next(row.text);
    if (row.kind === "context") continue;
    if (row.kind === "del" ? inOld : inNew) imports++;
    else if (row.text.trim() !== "") other = true;
    if (index + 1 < rows.length && rows[index + 1].kind !== "context") continue;
    if (other || imports === 0) return change;
    change++;
    imports = 0;
    other = false;
  }
  return 0;
}

/**
 * How a statement that brings in other code begins, in the languages commonly reviewed: JavaScript and TypeScript,
 * Python, Swift, Go, Java, Kotlin, Rust, C and its relatives, C#, PHP, Ruby, and CSS.
 */
const IMPORT_STARTS = [
  /^(?:@\w+\s+)*import[\s{]/,
  /^from\s+[\w.]+\s+import\s/,
  /^export\s+(?:type\s+)?(?:\*.*\bfrom\b|\{[^}]*\}\s*from\b|\{\s*$)/,
  /^(?:const|let|var|local)\s+[^=]+=\s*require\b/,
  /^(?:require|require_relative|require_once|include_once)\b/,
  /^#\s*(?:include|import)\b/,
  /^@(?:import|use|forward)\s/,
  /^(?:pub(?:\([^)]*\))?\s+)?use\s+[\w:\\{]/,
  /^extern\s+crate\s/,
  /^(?:global\s+)?using\s+(?:static\s+)?[\w.]+(?:\s*=\s*[\w.<>,\s]+)?;/,
];

/**
 * Follows one side of a file line by line: called with each line in turn, it says whether the line belongs to a
 * statement that brings in other code.
 */
export function importScanner(): (line: string) => boolean {
  // Brackets left open by the statement under way, which continues until they close.
  let depth = 0;
  return (line) => {
    const text = line.replace(/^[ \t]+/, "");
    if (depth > 0) {
      depth = Math.max(0, depth + brackets(text));
      return true;
    }
    if (!IMPORT_STARTS.some((start) => start.test(text))) return false;
    depth = Math.max(0, brackets(text));
    return true;
  };
}

function brackets(text: string): number {
  let count = 0;
  for (const char of text) {
    if (char === "{" || char === "(") count++;
    else if (char === "}" || char === ")") count--;
  }
  return count;
}
