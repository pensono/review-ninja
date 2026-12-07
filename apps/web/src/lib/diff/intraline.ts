/** A half-open `[start, end)` range of UTF-16 code units within a line. */
export type Range = [start: number, end: number];

/** Lines longer than this are not compared: the cost outweighs the benefit. */
const MAX_LINE_LENGTH = 2000;
/** Hunks with more lines than this on either side are treated as broad rewrites. */
const MAX_HUNK_LINES = 80;
/** Maximum non-whitespace characters per side for character-level Myers in a sub-block. */
const MAX_SUBBLOCK_CHARS = 4000;
/** Maximum Myers edit distance for character-level sub-block refinement before falling back to words. */
const MAX_CHAR_MYERS_DISTANCE = 600;
/** Maximum Myers edit distance for word-level fallback slices. */
const MAX_WORD_MYERS_DISTANCE = 3000;
/**
 * When more than this share of a line's non-whitespace characters changed (outside a
 * mostly-preserved multi-line hunk), highlighting almost the entire line adds noise.
 */
const MAX_CHANGED_RATIO = 0.7;
/**
 * Minimum hunk-level matched character share (across both sides) for a multi-line
 * hunk to be treated as mostly preserved/reflowed rather than a broad rewrite.
 */
const MIN_REFLOW_MATCHED_RATIO = 0.35;
/** Minimum matched word characters required before treating a multi-line hunk as reflowed. */
const MIN_REFLOW_MATCHED_WORD_CHARS = 4;
/** Minimum similarity and length ratio for Stage 1 line-level pairing inside a multi-line hunk. */
const MIN_LINE_ANCHOR_SIMILARITY = 0.65;
const MIN_LINE_ANCHOR_LENGTH_RATIO = 0.65;

type Edit = { kind: "equal"; count: number } | { kind: "change"; deleted: number; inserted: number };

interface CharElem {
  row: number;
  start: number;
  end: number;
  codePoint: number;
  isWord: boolean;
  isDelimiter: boolean;
}

function isSpace(code: number): boolean {
  return code === 0x20 || code === 0x09 || code === 0x0b || code === 0x0c || code === 0xa0;
}

function isWordCodePoint(cp: number): boolean {
  if (
    (cp >= 0x30 && cp <= 0x39) ||
    (cp >= 0x41 && cp <= 0x5a) ||
    (cp >= 0x61 && cp <= 0x7a) ||
    cp === 0x5f
  ) {
    return true;
  }
  return cp > 0x7f && cp !== 0xa0;
}

function isUpperASCII(cp: number): boolean {
  return cp >= 0x41 && cp <= 0x5a;
}

function isLowerASCII(cp: number): boolean {
  return cp >= 0x61 && cp <= 0x7a;
}

function isStructuralDelimiter(cp: number): boolean {
  // ()[]{},;'"`
  return (
    cp === 0x28 ||
    cp === 0x29 ||
    cp === 0x5b ||
    cp === 0x5d ||
    cp === 0x7b ||
    cp === 0x7d ||
    cp === 0x2c ||
    cp === 0x3b ||
    cp === 0x27 ||
    cp === 0x22 ||
    cp === 0x60
  );
}

function leadingSpaceCount(text: string): number {
  let i = 0;
  while (i < text.length && isSpace(text.charCodeAt(i))) i++;
  return i;
}

/** Extracts non-whitespace Unicode scalars from a line, keeping surrogate pairs intact. */
function extractLineChars(line: string, row: number): CharElem[] {
  if (line.length > MAX_LINE_LENGTH) return [];
  const out: CharElem[] = [];
  let i = 0;
  while (i < line.length) {
    const u = line.charCodeAt(i);
    if (isSpace(u)) {
      i++;
      continue;
    }
    let end = i + 1;
    let cp = u;
    if (u >= 0xd800 && u <= 0xdbff && i + 1 < line.length) {
      const low = line.charCodeAt(i + 1);
      if (low >= 0xdc00 && low <= 0xdfff) {
        cp = 0x10000 + (((u - 0xd800) << 10) | (low - 0xdc00));
        end = i + 2;
      }
    }
    out.push({
      row,
      start: i,
      end,
      codePoint: cp,
      isWord: isWordCodePoint(cp),
      isDelimiter: isStructuralDelimiter(cp),
    });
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

/** Merges adjacent equal/change edits and drops zero-length entries. */
function normalizeEdits(raw: readonly Edit[]): Edit[] {
  const out: Edit[] = [];
  for (const edit of raw) {
    if (edit.kind === "equal") {
      if (edit.count <= 0) continue;
      const last = out[out.length - 1];
      if (last && last.kind === "equal") last.count += edit.count;
      else out.push({ kind: "equal", count: edit.count });
    } else {
      if (edit.deleted === 0 && edit.inserted === 0) continue;
      const last = out[out.length - 1];
      if (last && last.kind === "change") {
        last.deleted += edit.deleted;
        last.inserted += edit.inserted;
      } else {
        out.push({ kind: "change", deleted: edit.deleted, inserted: edit.inserted });
      }
    }
  }
  return out;
}

/** Myers shortest edit script over numeric IDs with O(n) prefix/suffix trimming. */
function myersDiff(a: readonly number[], b: readonly number[], maxDistance: number): Edit[] | null {
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) start++;
  let endA = a.length;
  let endB = b.length;
  while (endA > start && endB > start && a[endA - 1] === b[endB - 1]) {
    endA--;
    endB--;
  }

  const edits: Edit[] = [];
  if (start > 0) edits.push({ kind: "equal", count: start });
  const n = endA - start;
  const m = endB - start;
  if (n === 0 || m === 0) {
    if (n + m > 0) edits.push({ kind: "change", deleted: n, inserted: m });
    if (a.length - endA > 0) edits.push({ kind: "equal", count: a.length - endA });
    return edits;
  }

  const limit = Math.min(n + m, maxDistance);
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
      while (x < n && y < m && a[start + x] === b[start + y]) {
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
  if (a.length - endA > 0) edits.push({ kind: "equal", count: a.length - endA });
  return normalizeEdits(edits);
}

// MARK: - Stage 1: Line-similarity alignment (IntelliJ / VS Code)

interface LineProfile {
  nonSpaceKey: string;
  nonSpaceLen: number;
  tokens: Map<string, { count: number; wordLen: number }>;
  tokenCount: number;
}

function profileLine(line: string): LineProfile {
  const chars = extractLineChars(line, 0);
  let nonSpaceKey = "";
  const tokens = new Map<string, { count: number; wordLen: number }>();
  let tokenCount = 0;

  let i = 0;
  while (i < chars.length) {
    if (chars[i].isWord) {
      let end = i + 1;
      while (end < chars.length && chars[end].isWord && chars[end].start === chars[end - 1].end) end++;
      const word = line.slice(chars[i].start, chars[end - 1].end);
      nonSpaceKey += word;
      const entry = tokens.get(word);
      if (entry) entry.count++;
      else tokens.set(word, { count: 1, wordLen: end - i });
      tokenCount++;
      i = end;
    } else {
      const ch = line.slice(chars[i].start, chars[i].end);
      nonSpaceKey += ch;
      const entry = tokens.get(ch);
      if (entry) entry.count++;
      else tokens.set(ch, { count: 1, wordLen: 0 });
      tokenCount++;
      i++;
    }
  }
  return { nonSpaceKey, nonSpaceLen: chars.length, tokens, tokenCount };
}

function lineAnchorWeight(a: LineProfile, b: LineProfile): number {
  if (a.nonSpaceLen === 0 || b.nonSpaceLen === 0) return 0;
  if (a.nonSpaceKey === b.nonSpaceKey) return 2.0;

  const minLen = Math.min(a.nonSpaceLen, b.nonSpaceLen);
  const maxLen = Math.max(a.nonSpaceLen, b.nonSpaceLen);
  if (minLen / maxLen < MIN_LINE_ANCHOR_LENGTH_RATIO) return 0;
  if (a.tokenCount === 0 || b.tokenCount === 0) return 0;

  let sharedTokens = 0;
  let sharedWordChars = 0;
  for (const [tok, entryA] of a.tokens) {
    const entryB = b.tokens.get(tok);
    if (!entryB) continue;
    const shared = Math.min(entryA.count, entryB.count);
    sharedTokens += shared;
    if (entryA.wordLen > 0) sharedWordChars += shared * entryA.wordLen;
  }
  if (sharedWordChars < 3) return 0;
  const dice = (sharedTokens * 2) / (a.tokenCount + b.tokenCount);
  return dice >= MIN_LINE_ANCHOR_SIMILARITY ? dice : 0;
}

/**
 * Finds monotonic 1-to-1 line anchors within a multi-line hunk using weighted LCS DP
 * so character diffing runs locally per matched line pair / gap instead of matching
 * across distant unrelated lines.
 */
function alignHunkLines(oldLines: readonly string[], newLines: readonly string[]): [number, number][] {
  const n = oldLines.length;
  const m = newLines.length;
  if (n < 2 || m < 2) return [];

  const oldProfiles = oldLines.map(profileLine);
  const newProfiles = newLines.map(profileLine);

  const weights: number[][] = Array.from({ length: n }, () => new Array<number>(m).fill(0));
  let hasAny = false;
  for (let i = 0; i < n; i++) {
    for (let j = 0; j < m; j++) {
      const w = lineAnchorWeight(oldProfiles[i], newProfiles[j]);
      if (w > 0) {
        weights[i][j] = w;
        hasAny = true;
      }
    }
  }
  if (!hasAny) return [];

  const dp: number[][] = Array.from({ length: n + 1 }, () => new Array<number>(m + 1).fill(0));
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      let best = Math.max(dp[i + 1][j], dp[i][j + 1]);
      const w = weights[i][j];
      if (w > 0) {
        const matchScore = w + dp[i + 1][j + 1];
        if (matchScore > best) best = matchScore;
      }
      dp[i][j] = best;
    }
  }

  const anchors: [number, number][] = [];
  let i = 0;
  let j = 0;
  while (i < n && j < m) {
    const w = weights[i][j];
    if (w > 0 && Math.abs(dp[i][j] - (w + dp[i + 1][j + 1])) < 1e-9) {
      anchors.push([i, j]);
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      i++;
    } else {
      j++;
    }
  }
  return anchors;
}

// MARK: - Stage 2: VS Code character-level refinement & heuristic optimizations

function isSubWordBoundary(prev: CharElem, cur: CharElem, next: CharElem | undefined): boolean {
  if (prev.row !== cur.row || prev.end !== cur.start || !prev.isWord || !cur.isWord) return false;
  if (prev.codePoint === 0x5f || cur.codePoint === 0x5f) return true;
  if (isLowerASCII(prev.codePoint) && isUpperASCII(cur.codePoint)) return true;
  if (
    isUpperASCII(prev.codePoint) &&
    isUpperASCII(cur.codePoint) &&
    next !== undefined &&
    next.row === cur.row &&
    cur.end === next.start &&
    isLowerASCII(next.codePoint)
  ) {
    return true;
  }
  return false;
}

function touchesSameWord(a: CharElem, b: CharElem): boolean {
  return a.row === b.row && a.end === b.start && a.isWord && b.isWord;
}

/**
 * Pass A (VS Code `optimizeSequenceDiffs`): slides pure insertions and pure deletions
 * within ambiguous equal runs so change boundaries land on line, word, or camelCase boundaries.
 */
function shiftEditsToBetterBoundaries(
  rawEdits: readonly Edit[],
  oldChars: readonly CharElem[],
  newChars: readonly CharElem[],
): Edit[] {
  const edits: Edit[] = rawEdits.map((e) => ({ ...e }));

  const boundaryScore = (index: number, chars: readonly CharElem[]): number => {
    if (index === 0 || index === chars.length) return 6;
    const prev = chars[index - 1];
    const cur = chars[index];
    if (prev.row !== cur.row) return 6;
    if (prev.end < cur.start) return 5;
    if (prev.isWord !== cur.isWord) return 4;
    if (isSubWordBoundary(prev, cur, chars[index + 1])) return 3;
    return 0;
  };

  const scoreSpan = (start: number, len: number, chars: readonly CharElem[]): number => {
    const end = start + len;
    const rowSpan = chars[end - 1].row - chars[start].row;
    return boundaryScore(start, chars) + boundaryScore(end, chars) - rowSpan * 3;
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
      while (ni - minS < prevEqual && newChars[minS - 1].codePoint === newChars[minS + edit.inserted - 1].codePoint) {
        minS--;
      }
      let maxS = ni;
      while (maxS - ni < nextEqual && newChars[maxS].codePoint === newChars[maxS + edit.inserted].codePoint) {
        maxS++;
      }
      if (minS < maxS) {
        let bestS = ni;
        let bestScore = scoreSpan(ni, edit.inserted, newChars);
        for (let s = minS; s <= maxS; s++) {
          const sc = scoreSpan(s, edit.inserted, newChars);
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
      while (oi - minS < prevEqual && oldChars[minS - 1].codePoint === oldChars[minS + edit.deleted - 1].codePoint) {
        minS--;
      }
      let maxS = oi;
      while (maxS - oi < nextEqual && oldChars[maxS].codePoint === oldChars[maxS + edit.deleted].codePoint) {
        maxS++;
      }
      if (minS < maxS) {
        let bestS = oi;
        let bestScore = scoreSpan(oi, edit.deleted, oldChars);
        for (let s = minS; s <= maxS; s++) {
          const sc = scoreSpan(s, edit.deleted, oldChars);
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

  return normalizeEdits(edits);
}

/**
 * Pass B (VS Code `removeShortMatches`): absorbs short coincidental equal runs that
 * sit on the same row strictly between two changes (e.g. a stray shared letter like
 * `a` in `alpha` -> `gamma` or connector `.` in `a.b` -> `d.e`), while keeping
 * structural delimiters `()[]{},;'"` intact.
 */
function removeShortMatches(
  rawEdits: readonly Edit[],
  oldChars: readonly CharElem[],
  newChars: readonly CharElem[],
): Edit[] {
  const edits = normalizeEdits(rawEdits);
  let oi = 0;
  let ni = 0;
  let idx = 0;

  while (idx < edits.length) {
    const edit = edits[idx];
    if (edit.kind !== "equal") {
      oi += edit.deleted;
      ni += edit.inserted;
      idx++;
      continue;
    }

    const prev = idx > 0 ? edits[idx - 1] : undefined;
    const next = idx + 1 < edits.length ? edits[idx + 1] : undefined;
    if (
      prev?.kind === "change" &&
      next?.kind === "change" &&
      ((prev.deleted > 0 && next.deleted > 0) || (prev.inserted > 0 && next.inserted > 0))
    ) {
      const oldEqRow = oldChars[oi].row;
      const newEqRow = newChars[ni].row;
      let sameRow = true;
      let hasDelimiter = false;
      let allWord = true;
      for (let offset = 0; offset < edit.count; offset++) {
        const ot = oldChars[oi + offset];
        const nt = newChars[ni + offset];
        if (ot.row !== oldEqRow || nt.row !== newEqRow) {
          sameRow = false;
          break;
        }
        if (ot.isDelimiter) hasDelimiter = true;
        if (!ot.isWord) allWord = false;
      }
      if (sameRow && prev.deleted > 0 && next.deleted > 0) {
        if (oldChars[oi - 1].row !== oldEqRow || oldChars[oi + edit.count].row !== oldEqRow) {
          sameRow = false;
        }
      }
      if (sameRow && prev.inserted > 0 && next.inserted > 0) {
        if (newChars[ni - 1].row !== newEqRow || newChars[ni + edit.count].row !== newEqRow) {
          sameRow = false;
        }
      }

      const touchesWord =
        (prev.deleted > 0 && touchesSameWord(oldChars[oi - 1], oldChars[oi])) ||
        (next.deleted > 0 && touchesSameWord(oldChars[oi + edit.count - 1], oldChars[oi + edit.count])) ||
        (prev.inserted > 0 && touchesSameWord(newChars[ni - 1], newChars[ni])) ||
        (next.inserted > 0 && touchesSameWord(newChars[ni + edit.count - 1], newChars[ni + edit.count]));

      const shouldAbsorb =
        sameRow &&
        !hasDelimiter &&
        (edit.count <= 2 ||
          (edit.count <= 3 && allWord && touchesWord && prev.deleted + prev.inserted + next.deleted + next.inserted >= edit.count * 3));

      if (shouldAbsorb) {
        edits[idx - 1] = {
          kind: "change",
          deleted: prev.deleted + edit.count + next.deleted,
          inserted: prev.inserted + edit.count + next.inserted,
        };
        edits.splice(idx, 2);
        oi += edit.count + next.deleted;
        ni += edit.count + next.inserted;
        continue;
      }
    }

    oi += edit.count;
    ni += edit.count;
    idx++;
  }

  return edits;
}

/**
 * Pass C (VS Code `extendDiffsToEntireWordIfAppropriate`): expands any edit that starts
 * or ends mid-word outward to the enclosing word boundary, while preserving clean
 * camelCase and snake_case sub-word boundaries.
 */
function extendDiffsToWordBoundaries(
  rawEdits: readonly Edit[],
  oldChars: readonly CharElem[],
  newChars: readonly CharElem[],
): Edit[] {
  let edits = normalizeEdits(rawEdits);

  let changed = true;
  while (changed) {
    changed = false;
    let oi = 0;
    let ni = 0;
    for (let idx = 0; idx < edits.length; idx++) {
      const edit = edits[idx];
      if (edit.kind === "equal") {
        oi += edit.count;
        ni += edit.count;
        continue;
      }

      const d = edit.deleted;
      const ins = edit.inserted;

      // 1. Check left boundary against preceding equal run.
      let expandLeft = 0;
      const prev = idx > 0 ? edits[idx - 1] : undefined;
      if (prev?.kind === "equal" && prev.count > 0) {
        const prevO = oldChars[oi - 1];
        const prevN = newChars[ni - 1];
        const oldCutsMidWord =
          d > 0 && touchesSameWord(prevO, oldChars[oi]) && !isSubWordBoundary(prevO, oldChars[oi], oldChars[oi + 1]);
        const newCutsMidWord =
          ins > 0 && touchesSameWord(prevN, newChars[ni]) && !isSubWordBoundary(prevN, newChars[ni], newChars[ni + 1]);

        if (oldCutsMidWord || newCutsMidWord) {
          let k = 1;
          while (k < prev.count) {
            const oOutside = oldChars[oi - k - 1];
            const oInside = oldChars[oi - k];
            const nOutside = newChars[ni - k - 1];
            const nInside = newChars[ni - k];
            if (!touchesSameWord(oOutside, oInside) || !touchesSameWord(nOutside, nInside)) break;
            if (
              isSubWordBoundary(oOutside, oInside, oldChars[oi - k + 1]) &&
              isSubWordBoundary(nOutside, nInside, newChars[ni - k + 1])
            ) {
              break;
            }
            k++;
          }
          expandLeft = k;
        }
      }

      // 2. Check right boundary against following equal run.
      let expandRight = 0;
      const next = idx + 1 < edits.length ? edits[idx + 1] : undefined;
      if (next?.kind === "equal" && next.count > 0) {
        const nextO = oldChars[oi + d];
        const nextN = newChars[ni + ins];
        const oldCutsMidWord =
          d > 0 &&
          touchesSameWord(oldChars[oi + d - 1], nextO) &&
          !isSubWordBoundary(oldChars[oi + d - 1], nextO, oldChars[oi + d + 1]);
        const newCutsMidWord =
          ins > 0 &&
          touchesSameWord(newChars[ni + ins - 1], nextN) &&
          !isSubWordBoundary(newChars[ni + ins - 1], nextN, newChars[ni + ins + 1]);

        if (oldCutsMidWord || newCutsMidWord) {
          let k = 1;
          while (k < next.count) {
            const oInside = oldChars[oi + d + k - 1];
            const oOutside = oldChars[oi + d + k];
            const nInside = newChars[ni + ins + k - 1];
            const nOutside = newChars[ni + ins + k];
            if (!touchesSameWord(oInside, oOutside) || !touchesSameWord(nInside, nOutside)) break;
            if (
              isSubWordBoundary(oInside, oOutside, oldChars[oi + d + k + 1]) &&
              isSubWordBoundary(nInside, nOutside, newChars[ni + ins + k + 1])
            ) {
              break;
            }
            k++;
          }
          expandRight = k;
        }
      }

      if (expandLeft > 0 || expandRight > 0) {
        if (expandLeft > 0 && prev?.kind === "equal") prev.count -= expandLeft;
        if (expandRight > 0 && next?.kind === "equal") next.count -= expandRight;
        edits[idx] = {
          kind: "change",
          deleted: d + expandLeft + expandRight,
          inserted: ins + expandLeft + expandRight,
        };
        edits = normalizeEdits(edits);
        changed = true;
        break;
      }

      oi += d;
      ni += ins;
    }
  }
  return edits;
}

/** Word-token fallback used only when a sub-block exceeds the character Myers budget. */
function wordTokenFallbackEdits(oldChars: readonly CharElem[], newChars: readonly CharElem[]): Edit[] {
  const ids = new Map<string, number>();
  const groupWords = (chars: readonly CharElem[]) => {
    const spans: { len: number; id: number }[] = [];
    let i = 0;
    while (i < chars.length) {
      let end = i + 1;
      if (chars[i].isWord) {
        while (end < chars.length && touchesSameWord(chars[end - 1], chars[end])) end++;
      }
      let key = "";
      for (let k = i; k < end; k++) key += String.fromCodePoint(chars[k].codePoint);
      let id = ids.get(key);
      if (id === undefined) {
        id = ids.size;
        ids.set(key, id);
      }
      spans.push({ len: end - i, id });
      i = end;
    }
    return spans;
  };

  const oldSpans = groupWords(oldChars);
  const newSpans = groupWords(newChars);
  const wordEdits = myersDiff(
    oldSpans.map((s) => s.id),
    newSpans.map((s) => s.id),
    MAX_WORD_MYERS_DISTANCE,
  );
  if (!wordEdits) return [{ kind: "change", deleted: oldChars.length, inserted: newChars.length }];

  const charEdits: Edit[] = [];
  let oi = 0;
  let ni = 0;
  for (const edit of wordEdits) {
    if (edit.kind === "equal") {
      let chars = 0;
      for (let k = 0; k < edit.count; k++) {
        chars += oldSpans[oi++].len;
        ni++;
      }
      charEdits.push({ kind: "equal", count: chars });
    } else {
      let delChars = 0;
      for (let k = 0; k < edit.deleted; k++) delChars += oldSpans[oi++].len;
      let insChars = 0;
      for (let k = 0; k < edit.inserted; k++) insChars += newSpans[ni++].len;
      charEdits.push({ kind: "change", deleted: delChars, inserted: insChars });
    }
  }
  return normalizeEdits(charEdits);
}

/**
 * Refines a single sub-block with VS Code's character-level Myers + boundary shifting +
 * short-match cleanup + word-boundary extension.
 */
function refineSubBlock(
  oldChars: readonly CharElem[],
  newChars: readonly CharElem[],
  oldMatched: boolean[],
  oldBase: number,
  newMatched: boolean[],
  newBase: number,
) {
  if (oldChars.length === 0 || newChars.length === 0) return;

  let rawEdits: Edit[] | null = null;
  if (oldChars.length <= MAX_SUBBLOCK_CHARS && newChars.length <= MAX_SUBBLOCK_CHARS) {
    rawEdits = myersDiff(
      oldChars.map((c) => c.codePoint),
      newChars.map((c) => c.codePoint),
      MAX_CHAR_MYERS_DISTANCE,
    );
  }
  const initialEdits = rawEdits ?? wordTokenFallbackEdits(oldChars, newChars);
  const shifted = shiftEditsToBetterBoundaries(initialEdits, oldChars, newChars);
  const cleaned = removeShortMatches(shifted, oldChars, newChars);
  const extended = extendDiffsToWordBoundaries(cleaned, oldChars, newChars);

  let oi = 0;
  let ni = 0;
  for (const edit of extended) {
    if (edit.kind === "equal") {
      for (let k = 0; k < edit.count; k++) {
        oldMatched[oldBase + oi++] = true;
        newMatched[newBase + ni++] = true;
      }
    } else {
      oi += edit.deleted;
      ni += edit.inserted;
    }
  }
}

// MARK: - Stage 3: Per-line highlight range construction

function buildLineRanges(
  lines: readonly string[],
  chars: readonly CharElem[],
  matched: readonly boolean[],
  highlightFullUnmatchedLines: boolean,
): Range[][] {
  const result: Range[][] = lines.map(() => []);
  let charIndex = 0;

  for (let row = 0; row < lines.length; row++) {
    const rowStart = charIndex;
    while (charIndex < chars.length && chars[charIndex].row === row) charIndex++;
    const rowEnd = charIndex;
    if (rowStart === rowEnd) continue;

    let matchedCount = 0;
    let unmatchedCount = 0;
    let bodyUnits = 0;
    let changedUnits = 0;
    let matchedWordUnits = 0;

    for (let idx = rowStart; idx < rowEnd; idx++) {
      const elem = chars[idx];
      const len = elem.end - elem.start;
      bodyUnits += len;
      if (matched[idx]) {
        matchedCount++;
        if (elem.isWord) matchedWordUnits += len;
      } else {
        unmatchedCount++;
        changedUnits += len;
      }
    }

    if (unmatchedCount === 0) continue;

    if (highlightFullUnmatchedLines) {
      if (matchedCount === 0 || (matchedWordUnits === 0 && changedUnits > 2)) {
        result[row] = [[chars[rowStart].start, chars[rowEnd - 1].end]];
        continue;
      }
    } else {
      if (matchedCount === 0) continue;
      if (matchedWordUnits === 0 && changedUnits > 2) continue;
      if (bodyUnits > 0 && changedUnits / bodyUnits > MAX_CHANGED_RATIO) continue;
    }

    const ranges: Range[] = [];
    const line = lines[row];
    for (let idx = rowStart; idx < rowEnd; idx++) {
      if (!matched[idx]) {
        const elem = chars[idx];
        pushMergingWhitespace(ranges, elem.start, elem.end, line);
      }
    }
    result[row] = ranges;
  }
  return result;
}

/** Tokenizes a single line slice including whitespace runs. */
function tokenizeWithSpace(text: string, from: number): string[] {
  const out: string[] = [];
  let i = from;
  while (i < text.length) {
    const code = text.charCodeAt(i);
    let end = i + 1;
    if (isWordCodePoint(code)) {
      while (end < text.length && isWordCodePoint(text.charCodeAt(end))) end++;
    } else if (isSpace(code)) {
      while (end < text.length && isSpace(text.charCodeAt(end))) end++;
    }
    out.push(text.slice(i, end));
    i = end;
  }
  return out;
}

/** Single-line whitespace-inclusive diff used only when all non-whitespace characters matched. */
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
  const ids = new Map<string, number>();
  const intern = (list: readonly string[]) =>
    list.map((v) => {
      let id = ids.get(v);
      if (id === undefined) {
        id = ids.size;
        ids.set(v, id);
      }
      return id;
    });
  const edits = myersDiff(intern(oldTokens), intern(newTokens), MAX_WORD_MYERS_DISTANCE);
  if (!edits) return null;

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

// MARK: - Public entry points

/**
 * Finds the parts of deleted and added lines within one contiguous hunk that actually
 * changed, using a VS Code / IntelliJ-style two-stage diff:
 * 1. Line-similarity alignment inside multi-line hunks to pair matching/edited lines.
 * 2. Character-level Myers refinement with boundary shifting, short-match cleanup,
 *    and word / camelCase / snake_case boundary extension.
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

  const oldChars: CharElem[] = [];
  const oldRowOffsets = new Int32Array(oldLines.length + 1);
  for (let row = 0; row < oldLines.length; row++) {
    oldRowOffsets[row] = oldChars.length;
    for (const elem of extractLineChars(oldLines[row], row)) oldChars.push(elem);
  }
  oldRowOffsets[oldLines.length] = oldChars.length;

  const newChars: CharElem[] = [];
  const newRowOffsets = new Int32Array(newLines.length + 1);
  for (let row = 0; row < newLines.length; row++) {
    newRowOffsets[row] = newChars.length;
    for (const elem of extractLineChars(newLines[row], row)) newChars.push(elem);
  }
  newRowOffsets[newLines.length] = newChars.length;

  const oldMatched = new Array<boolean>(oldChars.length).fill(false);
  const newMatched = new Array<boolean>(newChars.length).fill(false);

  const refineRowRange = (oStart: number, oEnd: number, nStart: number, nEnd: number) => {
    if (oStart >= oEnd || nStart >= nEnd) return;
    const oBase = oldRowOffsets[oStart];
    const oLimit = oldRowOffsets[oEnd];
    const nBase = newRowOffsets[nStart];
    const nLimit = newRowOffsets[nEnd];
    refineSubBlock(
      oldChars.slice(oBase, oLimit),
      newChars.slice(nBase, nLimit),
      oldMatched,
      oBase,
      newMatched,
      nBase,
    );
  };

  const anchors = alignHunkLines(oldLines, newLines);
  if (anchors.length === 0) {
    refineRowRange(0, oldLines.length, 0, newLines.length);
  } else {
    let curOld = 0;
    let curNew = 0;
    for (const [anchorOld, anchorNew] of anchors) {
      refineRowRange(curOld, anchorOld, curNew, anchorNew);
      refineRowRange(anchorOld, anchorOld + 1, anchorNew, anchorNew + 1);
      curOld = anchorOld + 1;
      curNew = anchorNew + 1;
    }
    refineRowRange(curOld, oldLines.length, curNew, newLines.length);
  }

  let matchedUnits = 0;
  let matchedWordUnits = 0;
  let totalOldUnits = 0;
  for (let i = 0; i < oldChars.length; i++) {
    const len = oldChars[i].end - oldChars[i].start;
    totalOldUnits += len;
    if (oldMatched[i]) {
      matchedUnits += len;
      if (oldChars[i].isWord) matchedWordUnits += len;
    }
  }
  let totalNewUnits = 0;
  for (const elem of newChars) totalNewUnits += elem.end - elem.start;

  const totalUnits = totalOldUnits + totalNewUnits;
  const hunkMatchedRatio = totalUnits > 0 ? (matchedUnits * 2) / totalUnits : 0;
  const isReflowedHunk =
    (oldLines.length > 1 || newLines.length > 1) &&
    matchedWordUnits >= MIN_REFLOW_MATCHED_WORD_CHARS &&
    hunkMatchedRatio >= MIN_REFLOW_MATCHED_RATIO;

  const oldRanges = buildLineRanges(oldLines, oldChars, oldMatched, isReflowedHunk);
  const newRanges = buildLineRanges(newLines, newChars, newMatched, isReflowedHunk);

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
 * Finds the parts of a single replaced line that actually changed.
 * Returns null when the lines are too long or too different to compare usefully.
 */
export function intralineRanges(oldText: string, newText: string): { old: Range[]; new: Range[] } | null {
  if (oldText === newText) return null;
  const hunk = intralineHunkRanges([oldText], [newText]);
  if (hunk.old[0].length === 0 && hunk.new[0].length === 0) return null;
  return { old: hunk.old[0], new: hunk.new[0] };
}
