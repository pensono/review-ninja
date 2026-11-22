export interface HunkLine {
  kind: "context" | "add" | "del";
  text: string;
  /** The line is the last in its file and has no trailing newline. */
  noEol?: true;
}

export interface Hunk {
  oldStart: number;
  oldCount: number;
  newStart: number;
  newCount: number;
  lines: HunkLine[];
}

const HEADER = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/;

/**
 * Parses the hunks of a unified diff for a single file, as returned in the
 * `patch` field of GitHub's pull request files API. Returns null if the text
 * is not a well-formed patch, which callers treat as "no usable patch".
 */
export function parsePatch(patch: string): Hunk[] | null {
  const lines = patch.split("\n");
  const hunks: Hunk[] = [];
  let i = 0;

  while (i < lines.length) {
    const header = HEADER.exec(lines[i]);
    if (!header) {
      // Tolerate a trailing blank line; anything else outside a hunk is malformed.
      if (lines[i] === "" && i === lines.length - 1) break;
      return null;
    }
    i++;

    const hunk: Hunk = {
      oldStart: Number(header[1]),
      oldCount: header[2] === undefined ? 1 : Number(header[2]),
      newStart: Number(header[3]),
      newCount: header[4] === undefined ? 1 : Number(header[4]),
      lines: [],
    };
    let oldSeen = 0;
    let newSeen = 0;

    // The header's line counts, not the next "@@", decide where a hunk ends: a
    // changed line may itself begin with "@@".
    while (i < lines.length && (oldSeen < hunk.oldCount || newSeen < hunk.newCount)) {
      const line = lines[i];
      const marker = line[0];
      const text = stripCarriageReturn(line.slice(1));
      if (marker === "+") {
        hunk.lines.push({ kind: "add", text });
        newSeen++;
      } else if (marker === "-") {
        hunk.lines.push({ kind: "del", text });
        oldSeen++;
      } else if (marker === " " || line === "") {
        // Some tools strip the single space that marks an empty context line.
        hunk.lines.push({ kind: "context", text });
        oldSeen++;
        newSeen++;
      } else if (marker === "\\") {
        markNoEol(hunk);
      } else {
        return null;
      }
      i++;
    }
    // A "no newline" marker can follow the final counted line.
    if (i < lines.length && lines[i][0] === "\\") {
      markNoEol(hunk);
      i++;
    }
    if (oldSeen !== hunk.oldCount || newSeen !== hunk.newCount) return null;
    hunks.push(hunk);
  }

  return hunks.length > 0 ? hunks : null;
}

function markNoEol(hunk: Hunk) {
  const last = hunk.lines[hunk.lines.length - 1];
  if (last) last.noEol = true;
}

export function stripCarriageReturn(line: string): string {
  return line.endsWith("\r") ? line.slice(0, -1) : line;
}

/**
 * Splits file content into lines the way a diff counts them: a final newline
 * terminates the last line rather than starting an empty one.
 */
export function splitLines(text: string): string[] {
  if (text === "") return [];
  const lines = text.split("\n");
  if (lines[lines.length - 1] === "") lines.pop();
  return lines.map(stripCarriageReturn);
}
