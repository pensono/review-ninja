import { describe, expect, it } from "vitest";

import { threadExcerpt } from "./excerpt";

const HUNK = [
  "@@ -10,7 +10,8 @@ function f() {",
  " one",
  " two",
  " three",
  " four",
  "-five",
  "+FIVE",
  "+six",
  " seven",
].join("\n");

const shown = (lines: ReturnType<typeof threadExcerpt>) =>
  lines.map((line) => `${line.commented ? ">" : " "}${line.number} ${line.text}`);

describe("threadExcerpt", () => {
  it("ends at the commented line, with a few lines before it", () => {
    expect(shown(threadExcerpt(HUNK, "RIGHT", null, 15, null))).toEqual([
      " 13 four",
      " 14 five",
      " 14 FIVE",
      ">15 six",
    ]);
  });

  it("marks every line of a range, from its start on its start's side", () => {
    expect(shown(threadExcerpt(HUNK, "RIGHT", "RIGHT", 16, 14))).toEqual([
      " 12 three",
      " 13 four",
      " 14 five",
      ">14 FIVE",
      ">15 six",
      ">16 seven",
    ]);
  });

  it("counts removed lines on the base", () => {
    const lines = threadExcerpt(HUNK, "LEFT", null, 14, null);
    expect(shown(lines)).toEqual([" 11 two", " 12 three", " 13 four", ">14 five"]);
  });

  it("keeps the hunk's end when the line isn't found, and only the last lines of a long range", () => {
    expect(shown(threadExcerpt(HUNK, "RIGHT", null, null, null)).at(-1)).toBe(">16 seven");
    const long = ["@@ -1,20 +1,20 @@", ...Array.from({ length: 20 }, (_, i) => ` line ${i + 1}`)].join("\n");
    const lines = threadExcerpt(long, "RIGHT", "RIGHT", 20, 1);
    expect(lines).toHaveLength(12);
    expect(lines.every((line) => line.commented)).toBe(true);
    expect(lines[0].number).toBe(9);
  });

  it("skips GitHub's note about a missing newline and reads nothing from a malformed hunk", () => {
    const hunk = "@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+b\n\\ No newline at end of file";
    expect(shown(threadExcerpt(hunk, "RIGHT", null, 1, null))).toEqual([" 1 a", ">1 b"]);
    expect(threadExcerpt("not a hunk", "RIGHT", null, 1, null)).toEqual([]);
  });
});
