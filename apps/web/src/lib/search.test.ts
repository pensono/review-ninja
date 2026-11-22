import { describe, expect, it } from "vitest";

import {
  compileQuery,
  findInLines,
  InvalidPattern,
  matchesInLine,
  searchFiles,
  type SearchQuery,
} from "./search";

const plain = (text: string, options: Partial<SearchQuery> = {}): SearchQuery => ({
  text,
  matchCase: false,
  wholeWord: false,
  regex: false,
  ...options,
});

const ranges = (line: string, query: SearchQuery) => matchesInLine(line, compileQuery(query)!);

describe("compileQuery", () => {
  it("returns null for an empty query", () => {
    expect(compileQuery(plain(""))).toBeNull();
  });

  it("treats plain text literally", () => {
    expect(ranges("a.b axb (a.b)", plain("a.b"))).toEqual([
      [0, 3],
      [9, 12],
    ]);
  });

  it("ignores case unless asked", () => {
    expect(ranges("Foo foo FOO", plain("foo"))).toHaveLength(3);
    expect(ranges("Foo foo FOO", plain("foo", { matchCase: true }))).toEqual([[4, 7]]);
  });

  it("matches whole words only at word boundaries", () => {
    expect(ranges("store stores restore store_", plain("store", { wholeWord: true }))).toEqual([[0, 5]]);
  });

  it("applies word boundaries only beside word characters", () => {
    expect(ranges("a.foo(x)", plain(".foo(", { wholeWord: true }))).toEqual([[1, 6]]);
  });

  it("supports regular expressions", () => {
    expect(ranges("getStores(props, context)", plain("get\\w+\\(", { regex: true }))).toEqual([[0, 10]]);
  });

  it("reports an invalid regular expression", () => {
    expect(() => compileQuery(plain("(", { regex: true }))).toThrow(InvalidPattern);
  });

  it("skips empty matches instead of looping", () => {
    expect(ranges("abc", plain("x*", { regex: true }))).toEqual([]);
  });
});

describe("findInLines", () => {
  it("lists matches by line and position", () => {
    expect(findInLines(["one two", "two"], compileQuery(plain("two"))!)).toEqual([
      { line: 0, start: 4, end: 7 },
      { line: 1, start: 0, end: 3 },
    ]);
  });
});

describe("searchFiles", () => {
  const file = (path: string, lines: string[]) => ({ path, text: lines.join("\n") + "\n" });

  it("groups matches by file with surrounding context", () => {
    const results = searchFiles(
      [file("a.js", ["one", "two", "needle", "three", "four", "five", "six", "needle", "seven"])],
      plain("needle"),
      { context: 1 },
    );
    expect(results.matchCount).toBe(2);
    expect(results.files).toHaveLength(1);
    expect(results.files[0].lines.map((line) => [line.number, line.text, line.matches])).toEqual([
      [2, "two", []],
      [3, "needle", [[0, 6]]],
      [4, "three", []],
      [7, "six", []],
      [8, "needle", [[0, 6]]],
      [9, "seven", []],
    ]);
  });

  it("merges overlapping context into one run", () => {
    const results = searchFiles([file("a.js", ["x", "x", "x"])], plain("x"), { context: 2 });
    expect(results.files[0].lines.map((line) => line.number)).toEqual([1, 2, 3]);
  });

  it("removes indentation shared by a run of lines", () => {
    const results = searchFiles(
      [file("a.js", ["    if (a) {", "      needle();", "    }"])],
      plain("needle"),
      { context: 1 },
    );
    const lines = results.files[0].lines;
    expect(lines.map((line) => line.text)).toEqual(["if (a) {", "  needle();", "}"]);
    expect(lines[1]).toMatchObject({ offset: 4, matches: [[2, 8]] });
  });

  it("cuts long lines down around the first match", () => {
    const long = "x".repeat(1000) + "needle" + "y".repeat(1000);
    const [line] = searchFiles([file("a.js", [long])], plain("needle"), { context: 0 }).files[0].lines;
    expect(line.offset).toBeGreaterThan(0);
    expect(line.text.length).toBeLessThanOrEqual(300);
    const [start, end] = line.matches[0];
    expect(long.slice(line.offset + start, line.offset + end)).toBe("needle");
  });

  it("counts files it could not search", () => {
    const results = searchFiles(
      [{ path: "image.png", text: null }, file("a.js", ["needle"])],
      plain("needle"),
      { context: 0 },
    );
    expect(results.skippedFiles).toBe(1);
    expect(results.files.map((f) => f.path)).toEqual(["a.js"]);
  });

  it("stops at the match limit and says so", () => {
    const results = searchFiles(
      [file("a.js", ["x x", "x"]), file("b.js", ["x"])],
      plain("x"),
      { context: 0, maxMatches: 2 },
    );
    expect(results.matchCount).toBe(2);
    expect(results.truncated).toBe(true);
    expect(results.files.map((f) => f.path)).toEqual(["a.js"]);
  });

  it("is not truncated when the limit is reached exactly", () => {
    const results = searchFiles([file("a.js", ["x x"]), file("b.js", ["y"])], plain("x"), {
      context: 0,
      maxMatches: 2,
    });
    expect(results.truncated).toBe(false);
  });
});
