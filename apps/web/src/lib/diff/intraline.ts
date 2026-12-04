/** A half-open `[start, end)` range of UTF-16 code units within a line. */
export type Range = [start: number, end: number];

/** Lines longer than this are not compared: the cost outweighs the benefit. */
const MAX_LINE_LENGTH = 2000;
/** Hunks with more lines than this on either side are treated as broad rewrites. */
const MAX_HUNK_LINES = 80;
/** Total token cap per side for hunk-level intraline diffing. */
const MAX_HUNK_TOKENS = 6000;
/**
 * When more than this share of a line's non-whitespace characters changed,
 * highlighting almost the entire line adds noise rather than clarity.
 */
const MAX_CHANGED_RATIO = 0.7;
/** Maximum occurrence count for a token to serve as a Histogram diff anchor. */
const MAX_HISTOGRAM_FREQUENCY = 16;
/** Recursion depth guard before falling back to Myers on a sub-slice. */
const MAX_ANCHOR_DEPTH = 64;
/** Maximum Myers edit distance before giving up on a fallback slice. */
const MAX_MYERS_DISTANCE = 3000;

type Edit = { kind: "equal"; count: number } | { kind: "change"; deleted: number; inserted: number };

interface HunkToken {
  row: number;
  start: number;
  end: number;
  isWord: boolean;
  text: string;
}

function isSpace(code: number): boolean {
  return code === 0x20 || code === 0x09 || code === 0x0b || code === 0x0c || code === 0xa0;
}

function isWord(code: number): boolean {
  if (
    (code >= 0x30 && code <= 0x39) ||
    (code >= 0x41 && code <= 0x5a) ||
    (code >= 0x61 && code <= 0x7a) ||
    code === 0x5f
  ) {
    return true;
  }
  // Everything outside ASCII counts as part of a word, keeping surrogate pairs together.
  return code > 0x7f && code !== 0xa0;
}

function leadingSpaceCount(text: string): number {
  let i = 0;
  while (i < text.length && isSpace(text.charCodeAt(i))) i++;
  return i;
}

/**
 * Tokenizes a block of lines into non-whitespace tokens (words and single punctuation
 * characters), tracking each token's originating row and UTF-16 range.
 */
function tokenizeHunk(lines: readonly string[]): HunkToken[] | null {
  const out: HunkToken[] = [];
  for (let row = 0; row < lines.length; row++) {
    const line = lines[row];
    if (line.length > MAX_LINE_LENGTH) continue;
    let i = 0;
    while (i < line.length) {
      const code = line.charCodeAt(i);
      if (isSpace(code)) {
        i++;
        continue;
      }
      let end = i + 1;
      const word = isWord(code);
      if (word) {
        while (end < line.length && isWord(line.charCodeAt(end))) end++;
      }
      out.push({ row, start: i, end, isWord: word, text: line.slice(i, end) });
      if (out.length > MAX_HUNK_TOKENS) return null;
      i = end;
    }
  }
  return out;
}

/** Tokenizes a single line slice including whitespace runs. */
function tokenizeWithSpace(text: string, from: number): string[] {
  const out: string[] = [];
  let i = from;
  while (i < text.length) {
    const code = text.charCodeAt(i);
    let end = i + 1;
    if (isWord(code)) {
      while (end < text.length && isWord(text.charCodeAt(end))) end++;
    } else if (isSpace(code)) {
      while (end < text.length && isSpace(text.charCodeAt(end))) end++;
    }
    out.push(text.slice(i, end));
    i = end;
  }
  return out;
}

/** Appends a range, merging it into the previous one when touching or separated only by whitespace. */
function pushMergingWhitespace(ranges: Range[], start: number, end: number, line: string) {
  const last = ranges[ranges.length - 1];
  if (last && last[1] <= start) {
    let onlySpace = true;
    for (let pos = last[1]; pos < start; pos++) {
      if (!isSpace(line.charCodeAt(pos))) {
        onlySpace = false;
        break;
      }
    }
    if (onlySpace) {
      last[1] = end;
      return;
    }
  }
  ranges.push([start, end]);
}

/** Myers shortest edit script on integer token slices. */
function myersDiff(a: readonly number[], a0: number, a1: number, b: readonly number[], b0: number, b1: number): Edit[] | null {
  const n = a1 - a0;
  const m = b1 - b0;
  const limit = Math.min(n + m, MAX_MYERS_DISTANCE);
  const offset = limit + 1;
  const v = new Int32Array(2 * limit + 3);
  const trace: Int32Array[] = [];
  let distance = -1;

  search: for (let d = 0; d <= limit; d++) {
    trace.push(v.slice(offset - d - 1, offset + d + 2));
    for (let k = -d; k <= d; k += 2) {
      let x: number;
      if (k === -d || (k !== d && v[offset + k - 1] < v[offset + k + 1])) {
        x = v[offset + k + 1];
      } else {
        x = v[offset + k - 1] + 1;
      }
      let y = x - k;
      while (x < n && y < m && a[a0 + x] === b[b0 + y]) {
        x++;
        y++;
      }
      v[offset + k] = x;
      if (x >= n && y >= m) {
        distance = d;
        break search;
      }
    }
  }
  if (distance < 0) return null;

  // 0 = equal, 1 = delete, 2 = insert
  const steps: number[] = [];
  let x = n;
  let y = m;
  for (let d = distance; d > 0; d--) {
    const snapshot = trace[d];
    const at = (k: number) => snapshot[k + d + 1];
    const k = x - y;
    const prevK = k === -d || (k !== d && at(k - 1) < at(k + 1)) ? k + 1 : k - 1;
    const prevX = at(prevK);
    const prevY = prevX - prevK;
    while (x > prevX && y > prevY) {
      steps.push(0);
      x--;
      y--;
    }
    if (x === prevX) {
      steps.push(2);
      y--;
    } else {
      steps.push(1);
      x--;
    }
  }
  for (let i = 0; i < x; i++) steps.push(0);

  const edits: Edit[] = [];
  let equal = 0;
  let deleted = 0;
  let inserted = 0;
  const flushChange = () => {
    if (deleted + inserted > 0) edits.push({ kind: "change", deleted, inserted });
    deleted = 0;
    inserted = 0;
  };
  for (let i = steps.length - 1; i >= 0; i--) {
    const step = steps[i];
    if (step === 0) {
      flushChange();
      equal++;
    } else {
      if (equal > 0) {
        edits.push({ kind: "equal", count: equal });
        equal = 0;
      }
      if (step === 1) deleted++;
      else inserted++;
    }
  }
  flushChange();
  if (equal > 0) edits.push({ kind: "equal", count: equal });
  return edits;
}

/** Longest increasing subsequence of `(a, b)` pairs ordered by `a` with strictly increasing `b`. */
function longestIncreasingByB(pairs: readonly [number, number][]): [number, number][] {
  const n = pairs.length;
  const tails: number[] = [];
  const prev = new Int32Array(n).fill(-1);

  for (let i = 0; i < n; i++) {
    const target = pairs[i][1];
    let lo = 0;
    let hi = tails.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (pairs[tails[mid]][1] < target) lo = mid + 1;
      else hi = mid;
    }
    if (lo > 0) prev[i] = tails[lo - 1];
    if (lo === tails.length) tails.push(i);
    else tails[lo] = i;
  }

  const out: [number, number][] = [];
  let idx = tails.length > 0 ? tails[tails.length - 1] : -1;
  while (idx >= 0) {
    out.push(pairs[idx]);
    idx = prev[idx];
  }
  out.reverse();
  return out;
}

/** Patience + Histogram diff over token strings, falling back to Myers on dense gaps. */
function patienceHistogramDiff(oldTokens: readonly string[], newTokens: readonly string[]): Edit[] {
  const ids = new Map<string, number>();
  const intern = (values: readonly string[]) =>
    values.map((value) => {
      let id = ids.get(value);
      if (id === undefined) {
        id = ids.size;
        ids.set(value, id);
      }
      return id;
    });

  const a = intern(oldTokens);
  const b = intern(newTokens);
  const edits: Edit[] = [];

  const appendEdit = (edit: Edit) => {
    const last = edits[edits.length - 1];
    if (last && last.kind === "equal" && edit.kind === "equal") {
      last.count += edit.count;
    } else if (last && last.kind === "change" && edit.kind === "change") {
      last.deleted += edit.deleted;
      last.inserted += edit.inserted;
    } else {
      edits.push(edit);
    }
  };

  const diffSlice = (aStart: number, aEnd: number, bStart: number, bEnd: number, depth: number) => {
    let a0 = aStart;
    let b0 = bStart;
    let a1 = aEnd;
    let b1 = bEnd;

    let prefix = 0;
    while (a0 < a1 && b0 < b1 && a[a0] === b[b0]) {
      a0++;
      b0++;
      prefix++;
    }
    let suffix = 0;
    while (a1 > a0 && b1 > b0 && a[a1 - 1] === b[b1 - 1]) {
      a1--;
      b1--;
      suffix++;
    }

    if (prefix > 0) appendEdit({ kind: "equal", count: prefix });

    const lenA = a1 - a0;
    const lenB = b1 - b0;
    if (lenA === 0 || lenB === 0) {
      if (lenA + lenB > 0) appendEdit({ kind: "change", deleted: lenA, inserted: lenB });
      if (suffix > 0) appendEdit({ kind: "equal", count: suffix });
      return;
    }

    if (depth < MAX_ANCHOR_DEPTH) {
      // 1. Patience: anchor on tokens appearing exactly once in both slices.
      const countA = new Map<number, number>();
      for (let i = a0; i < a1; i++) countA.set(a[i], (countA.get(a[i]) ?? 0) + 1);

      const countB = new Map<number, number>();
      const posB = new Map<number, number>();
      for (let j = b0; j < b1; j++) {
        const id = b[j];
        const next = (countB.get(id) ?? 0) + 1;
        countB.set(id, next);
        if (next === 1) posB.set(id, j);
      }

      const uniquePairs: [number, number][] = [];
      for (let i = a0; i < a1; i++) {
        const id = a[i];
        if (countA.get(id) === 1 && countB.get(id) === 1) {
          uniquePairs.push([i, posB.get(id)!]);
        }
      }

      if (uniquePairs.length > 0) {
        const anchors = longestIncreasingByB(uniquePairs);
        let curA = a0;
        let curB = b0;
        for (const [anchorA, anchorB] of anchors) {
          diffSlice(curA, anchorA, curB, anchorB, depth + 1);
          appendEdit({ kind: "equal", count: 1 });
          curA = anchorA + 1;
          curB = anchorB + 1;
        }
        diffSlice(curA, a1, curB, b1, depth + 1);
        if (suffix > 0) appendEdit({ kind: "equal", count: suffix });
        return;
      }

      // 2. Histogram: anchor on the longest contiguous run containing a low-frequency common token.
      const positionsInB = new Map<number, number[]>();
      for (let j = b0; j < b1; j++) {
        const id = b[j];
        const cA = countA.get(id);
        const cB = countB.get(id);
        if (cA !== undefined && cA <= MAX_HISTOGRAM_FREQUENCY && cB !== undefined && cB <= MAX_HISTOGRAM_FREQUENCY) {
          let list = positionsInB.get(id);
          if (!list) {
            list = [];
            positionsInB.set(id, list);
          }
          list.push(j);
        }
      }

      if (positionsInB.size > 0) {
        let bestRunA = 0;
        let bestRunB = 0;
        let bestRunLen = 0;
        let bestFreq = Infinity;

        let i = a0;
        while (i < a1) {
          const id = a[i];
          const bList = positionsInB.get(id);
          if (!bList) {
            i++;
            continue;
          }
          const freq = (countA.get(id) ?? 0) + (countB.get(id) ?? 0);
          let nextI = i + 1;
          for (const j of bList) {
            let leftA = i;
            let leftB = j;
            while (leftA > a0 && leftB > b0 && a[leftA - 1] === b[leftB - 1]) {
              leftA--;
              leftB--;
            }
            let rightA = i + 1;
            let rightB = j + 1;
            while (rightA < a1 && rightB < b1 && a[rightA] === b[rightB]) {
              rightA++;
              rightB++;
            }
            if (rightA > nextI) nextI = rightA;
            const runLen = rightA - leftA;
            if (runLen > bestRunLen || (runLen === bestRunLen && freq < bestFreq)) {
              bestRunLen = runLen;
              bestRunA = leftA;
              bestRunB = leftB;
              bestFreq = freq;
            }
          }
          i = nextI;
        }

        if (bestRunLen > 0) {
          diffSlice(a0, bestRunA, b0, bestRunB, depth + 1);
          appendEdit({ kind: "equal", count: bestRunLen });
          diffSlice(bestRunA + bestRunLen, a1, bestRunB + bestRunLen, b1, depth + 1);
          if (suffix > 0) appendEdit({ kind: "equal", count: suffix });
          return;
        }
      }
    }

    // 3. Fallback: Myers shortest edit script.
    const myers = myersDiff(a, a0, a1, b, b0, b1);
    if (myers) {
      for (const edit of myers) appendEdit(edit);
    } else {
      appendEdit({ kind: "change", deleted: lenA, inserted: lenB });
    }
    if (suffix > 0) appendEdit({ kind: "equal", count: suffix });
  };

  diffSlice(0, a.length, 0, b.length, 0);
  return edits;
}

/**
 * Converts per-token matched flags into cleaned per-line highlight ranges,
 * suppressing noisy lines that are completely rewritten or share only stray punctuation.
 */
function buildLineRanges(
  lines: readonly string[],
  tokens: readonly HunkToken[],
  matched: readonly boolean[],
): Range[][] {
  const result: Range[][] = lines.map(() => []);
  let tokenIndex = 0;

  for (let row = 0; row < lines.length; row++) {
    const rowStart = tokenIndex;
    while (tokenIndex < tokens.length && tokens[tokenIndex].row === row) tokenIndex++;
    const rowEnd = tokenIndex;
    if (rowStart === rowEnd) continue;

    let matchedCount = 0;
    let unmatchedCount = 0;
    let bodyChars = 0;
    let changedChars = 0;
    let matchedWordChars = 0;

    for (let idx = rowStart; idx < rowEnd; idx++) {
      const tok = tokens[idx];
      const len = tok.end - tok.start;
      bodyChars += len;
      if (matched[idx]) {
        matchedCount++;
        if (tok.isWord) matchedWordChars += len;
      } else {
        unmatchedCount++;
        changedChars += len;
      }
    }

    if (unmatchedCount === 0 || matchedCount === 0) continue;
    if (matchedWordChars === 0 && changedChars > 2) continue;
    if (bodyChars > 0 && changedChars / bodyChars > MAX_CHANGED_RATIO) continue;

    const ranges: Range[] = [];
    const line = lines[row];
    for (let idx = rowStart; idx < rowEnd; idx++) {
      if (!matched[idx]) {
        const tok = tokens[idx];
        pushMergingWhitespace(ranges, tok.start, tok.end, line);
      }
    }
    result[row] = ranges;
  }
  return result;
}

/** Single-line whitespace-inclusive diff used only when all non-whitespace tokens matched. */
function singleLineWhitespaceRanges(oldText: string, newText: string): { old: Range[]; new: Range[] } | null {
  const oldIndent = leadingSpaceCount(oldText);
  const newIndent = leadingSpaceCount(newText);
  const oldRanges: Range[] = [];
  const newRanges: Range[] = [];

  if (oldText.slice(0, oldIndent) !== newText.slice(0, newIndent)) {
    if (oldIndent > 0) oldRanges.push([0, oldIndent]);
    if (newIndent > 0) newRanges.push([0, newIndent]);
  }
  if (oldText.slice(oldIndent) === newText.slice(newIndent)) {
    return oldRanges.length === 0 && newRanges.length === 0 ? null : { old: oldRanges, new: newRanges };
  }

  const oldTokens = tokenizeWithSpace(oldText, oldIndent);
  const newTokens = tokenizeWithSpace(newText, newIndent);
  const edits = patienceHistogramDiff(oldTokens, newTokens);

  let oldToken = 0;
  let newToken = 0;
  let oldPos = oldIndent;
  let newPos = newIndent;
  for (const edit of edits) {
    if (edit.kind === "equal") {
      for (let i = 0; i < edit.count; i++) {
        oldPos += oldTokens[oldToken++].length;
        newPos += newTokens[newToken++].length;
      }
    } else {
      let delLen = 0;
      for (let i = 0; i < edit.deleted; i++) delLen += oldTokens[oldToken++].length;
      if (delLen > 0) pushMergingWhitespace(oldRanges, oldPos, oldPos + delLen, oldText);
      oldPos += delLen;

      let insLen = 0;
      for (let i = 0; i < edit.inserted; i++) insLen += newTokens[newToken++].length;
      if (insLen > 0) pushMergingWhitespace(newRanges, newPos, newPos + insLen, newText);
      newPos += insLen;
    }
  }
  return oldRanges.length === 0 && newRanges.length === 0 ? null : { old: oldRanges, new: newRanges };
}

/**
 * Slides pure insertions and pure deletions within ambiguous equal runs so change
 * boundaries align with line starts and line ends (similar to Git's diff slider heuristic).
 */
function alignEditsToLineBoundaries(
  rawEdits: readonly Edit[],
  oldTokens: readonly HunkToken[],
  newTokens: readonly HunkToken[],
): Edit[] {
  const edits: Edit[] = rawEdits.map((e) => ({ ...e }));

  const scoreSpan = (start: number, len: number, tokens: readonly HunkToken[]): number => {
    const end = start + len;
    let score = 0;
    if (start === 0 || tokens[start].row !== tokens[start - 1].row) score += 4;
    if (end === tokens.length || tokens[end].row !== tokens[end - 1].row) score += 4;
    const rowSpan = tokens[end - 1].row - tokens[start].row;
    score -= rowSpan * 2;
    return score;
  };

  let oi = 0;
  let ni = 0;
  for (let idx = 0; idx < edits.length; idx++) {
    const edit = edits[idx];
    if (edit.kind === "equal") {
      oi += edit.count;
      ni += edit.count;
      continue;
    }

    const prev = idx > 0 ? edits[idx - 1] : undefined;
    const next = idx + 1 < edits.length ? edits[idx + 1] : undefined;
    const prevEqual = prev?.kind === "equal" ? prev.count : 0;
    const nextEqual = next?.kind === "equal" ? next.count : 0;

    if (edit.deleted === 0 && edit.inserted > 0 && prevEqual + nextEqual > 0) {
      let minS = ni;
      while (ni - minS < prevEqual && newTokens[minS - 1].text === newTokens[minS + edit.inserted - 1].text) {
        minS--;
      }
      let maxS = ni;
      while (maxS - ni < nextEqual && newTokens[maxS].text === newTokens[maxS + edit.inserted].text) {
        maxS++;
      }
      if (minS < maxS) {
        let bestS = ni;
        let bestScore = scoreSpan(ni, edit.inserted, newTokens);
        for (let s = minS; s <= maxS; s++) {
          const sc = scoreSpan(s, edit.inserted, newTokens);
          if (sc > bestScore) {
            bestScore = sc;
            bestS = s;
          }
        }
        const shift = bestS - ni;
        if (shift !== 0) {
          if (prev?.kind === "equal") prev.count += shift;
          else if (shift > 0) {
            edits.splice(idx, 0, { kind: "equal", count: shift });
            idx++;
          }
          const after = idx + 1 < edits.length ? edits[idx + 1] : undefined;
          if (after?.kind === "equal") after.count -= shift;
          else if (shift < 0) {
            edits.splice(idx + 1, 0, { kind: "equal", count: -shift });
          }
          oi += shift;
          ni = bestS;
        }
      }
    } else if (edit.inserted === 0 && edit.deleted > 0 && prevEqual + nextEqual > 0) {
      let minS = oi;
      while (oi - minS < prevEqual && oldTokens[minS - 1].text === oldTokens[minS + edit.deleted - 1].text) {
        minS--;
      }
      let maxS = oi;
      while (maxS - oi < nextEqual && oldTokens[maxS].text === oldTokens[maxS + edit.deleted].text) {
        maxS++;
      }
      if (minS < maxS) {
        let bestS = oi;
        let bestScore = scoreSpan(oi, edit.deleted, oldTokens);
        for (let s = minS; s <= maxS; s++) {
          const sc = scoreSpan(s, edit.deleted, oldTokens);
          if (sc > bestScore) {
            bestScore = sc;
            bestS = s;
          }
        }
        const shift = bestS - oi;
        if (shift !== 0) {
          if (prev?.kind === "equal") prev.count += shift;
          else if (shift > 0) {
            edits.splice(idx, 0, { kind: "equal", count: shift });
            idx++;
          }
          const after = idx + 1 < edits.length ? edits[idx + 1] : undefined;
          if (after?.kind === "equal") after.count -= shift;
          else if (shift < 0) {
            edits.splice(idx + 1, 0, { kind: "equal", count: -shift });
          }
          oi = bestS;
          ni += shift;
        }
      }
    }

    oi += edit.deleted;
    ni += edit.inserted;
  }

  return edits;
}

/**
 * Finds the parts of deleted and added lines within one contiguous hunk that actually
 * changed, using hunk-level Patience/Histogram token diffing so unchanged words that
 * shifted lines or wrapped across lines are not falsely highlighted.
 */
export function intralineHunkRanges(
  oldLines: readonly string[],
  newLines: readonly string[],
): { old: Range[][]; new: Range[][] } {
  const emptyOld: Range[][] = oldLines.map(() => []);
  const emptyNew: Range[][] = newLines.map(() => []);
  if (
    oldLines.length === 0 ||
    newLines.length === 0 ||
    oldLines.length > MAX_HUNK_LINES ||
    newLines.length > MAX_HUNK_LINES
  ) {
    return { old: emptyOld, new: emptyNew };
  }

  if (oldLines.length === 1 && newLines.length === 1) {
    const oldText = oldLines[0];
    const newText = newLines[0];
    if (oldText === newText || oldText.length > MAX_LINE_LENGTH || newText.length > MAX_LINE_LENGTH) {
      return { old: emptyOld, new: emptyNew };
    }
    const oldIndent = leadingSpaceCount(oldText);
    const newIndent = leadingSpaceCount(newText);
    if (oldText.slice(oldIndent) === newText.slice(newIndent)) {
      const ws = singleLineWhitespaceRanges(oldText, newText);
      return { old: [ws?.old ?? []], new: [ws?.new ?? []] };
    }
  }

  const oldTokens = tokenizeHunk(oldLines);
  const newTokens = tokenizeHunk(newLines);
  if (!oldTokens || !newTokens) return { old: emptyOld, new: emptyNew };

  const rawEdits = patienceHistogramDiff(
    oldTokens.map((t) => t.text),
    newTokens.map((t) => t.text),
  );
  const edits = alignEditsToLineBoundaries(rawEdits, oldTokens, newTokens);

  const oldMatched = new Array<boolean>(oldTokens.length).fill(false);
  const newMatched = new Array<boolean>(newTokens.length).fill(false);
  let oi = 0;
  let ni = 0;
  for (const edit of edits) {
    if (edit.kind === "equal") {
      for (let i = 0; i < edit.count; i++) {
        oldMatched[oi++] = true;
        newMatched[ni++] = true;
      }
    } else {
      oi += edit.deleted;
      ni += edit.inserted;
    }
  }

  const oldRanges = buildLineRanges(oldLines, oldTokens, oldMatched);
  const newRanges = buildLineRanges(newLines, newTokens, newMatched);

  if (
    oldLines.length === 1 &&
    newLines.length === 1 &&
    oldRanges[0].length === 0 &&
    newRanges[0].length === 0 &&
    oldMatched.every(Boolean) &&
    newMatched.every(Boolean)
  ) {
    const ws = singleLineWhitespaceRanges(oldLines[0], newLines[0]);
    if (ws) return { old: [ws.old], new: [ws.new] };
  }

  return { old: oldRanges, new: newRanges };
}

/**
 * Finds the parts of a single replaced line that actually changed, by word.
 * Returns null when the lines are too long or too different to compare usefully.
 */
export function intralineRanges(oldText: string, newText: string): { old: Range[]; new: Range[] } | null {
  if (oldText === newText) return null;
  const hunk = intralineHunkRanges([oldText], [newText]);
  if (hunk.old[0].length === 0 && hunk.new[0].length === 0) return null;
  return { old: hunk.old[0], new: hunk.new[0] };
}
