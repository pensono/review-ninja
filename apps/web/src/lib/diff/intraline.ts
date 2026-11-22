import { diffWordsWithSpace } from "diff";

/** A half-open `[start, end)` range of UTF-16 code units within a line. */
export type Range = [start: number, end: number];

/** Lines longer than this are not compared: the cost outweighs the benefit. */
const MAX_LENGTH = 2000;
/**
 * When more than this share of both lines changed, the lines are unrelated and
 * highlighting nearly all of each would only add noise.
 */
const MAX_CHANGED_RATIO = 0.7;

/**
 * Finds the parts of a replaced line that actually changed, by word.
 * Returns null when the lines are too long or too different to compare usefully.
 */
export function intralineRanges(
  oldText: string,
  newText: string,
): { old: Range[]; new: Range[] } | null {
  if (oldText === newText) return null;
  if (oldText.length > MAX_LENGTH || newText.length > MAX_LENGTH) return null;

  // Leading whitespace is compared separately so that re-indenting a line
  // highlights only the indentation, not every word after it.
  const oldIndent = oldText.length - oldText.trimStart().length;
  const newIndent = newText.length - newText.trimStart().length;
  const oldRanges: Range[] = [];
  const newRanges: Range[] = [];
  if (oldText.slice(0, oldIndent) !== newText.slice(0, newIndent)) {
    if (oldIndent > 0) oldRanges.push([0, oldIndent]);
    if (newIndent > 0) newRanges.push([0, newIndent]);
  }

  let oldPos = oldIndent;
  let newPos = newIndent;
  let oldChanged = 0;
  let newChanged = 0;
  for (const part of diffWordsWithSpace(oldText.slice(oldIndent), newText.slice(newIndent))) {
    const length = part.value.length;
    if (part.added) {
      push(newRanges, newPos, newPos + length);
      newPos += length;
      newChanged += length;
    } else if (part.removed) {
      push(oldRanges, oldPos, oldPos + length);
      oldPos += length;
      oldChanged += length;
    } else {
      oldPos += length;
      newPos += length;
    }
  }

  const oldBody = oldText.length - oldIndent;
  const newBody = newText.length - newIndent;
  const mostlyRewritten =
    oldBody > 0 &&
    newBody > 0 &&
    oldChanged / oldBody > MAX_CHANGED_RATIO &&
    newChanged / newBody > MAX_CHANGED_RATIO;
  if (mostlyRewritten) return null;

  return { old: oldRanges, new: newRanges };
}

/** Appends a range, merging it into the previous one when they touch. */
function push(ranges: Range[], start: number, end: number) {
  const last = ranges[ranges.length - 1];
  if (last && last[1] === start) last[1] = end;
  else ranges.push([start, end]);
}
