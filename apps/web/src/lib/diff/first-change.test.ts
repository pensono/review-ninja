import { describe, expect, it } from "vitest";

import { changeRows, firstChangeToShow, importScanner } from "./first-change";
import { buildFileDiff, type FileDiff } from "./model";

function diff(base: string[], head: string[]): FileDiff {
  return buildFileDiff({ status: "modified", patch: null, headText: head.join("\n"), baseText: base.join("\n") })!;
}

/** The first line of the block a file opens at, skipping imports. */
function opensAt(base: string[], head: string[]): string | null {
  const result = diff(base, head);
  const change = firstChangeToShow(result, true);
  return change === null ? null : result.rows[result.changes[change]].text;
}

/** Which of a file's lines are part of imports. */
function scan(lines: string[]): boolean[] {
  const scanner = importScanner();
  return lines.map(scanner);
}

describe("firstChangeToShow", () => {
  it("passes over changes to imports when asked", () => {
    const base = ['import a from "a";', "", "run();", "", "function f() {", "  return 1;", "}"];
    const head = ['import a from "a";', 'import b from "b";', "", "run();", "", "function f() {", "  return 2;", "}"];
    const result = diff(base, head);
    expect(result.changes).toHaveLength(2);
    expect(firstChangeToShow(result, false)).toBe(0);
    expect(firstChangeToShow(result, true)).toBe(1);
    const [start, end] = changeRows(result, 1);
    expect(result.rows.slice(start, end).map((row) => row.text)).toEqual(["  return 1;", "  return 2;"]);
  });

  it("counts every line of an import spanning several as part of it", () => {
    const base = ["import {", "  a,", '} from "x";', "", "go();", "", "stop();"];
    const head = ["import {", "  a,", "  b,", '} from "x";', "", "go();", "", "halt();"];
    expect(opensAt(base, head)).toBe("stop();");
  });

  it("shows a block mixing imports with other code", () => {
    expect(opensAt(["x = 1"], ["import os", "x = 2"])).toBe("x = 1");
  });

  it("falls back to the first change when only imports changed", () => {
    const onlyImports = diff(["import Foundation", "", "let x = 1"], ["import AppKit", "", "let x = 1"]);
    expect(firstChangeToShow(onlyImports, true)).toBe(0);
    expect(firstChangeToShow({ rows: [], source: "patch", gaps: [], changes: [] }, true)).toBeNull();
  });

  it("does not take blank lines alone for imports", () => {
    expect(opensAt(["a", "b", "c", "d", "e", "f"], ["a", "", "b", "c", "d", "e", "g"])).toBe("");
  });
});

describe("importScanner", () => {
  it("recognizes imports across languages", () => {
    const imports = [
      "from os import path",
      "@testable import ReviewCore",
      "#include <stdio.h>",
      "use std::collections::HashMap;",
      "using System.Linq;",
      'const fs = require("fs");',
      'require_relative "helper"',
      '@use "theme";',
      'export * from "./model";',
      'export { a } from "./a";',
    ];
    for (const line of imports) expect(scan([line]), line).toEqual([true]);
    for (const line of ["important()", "import.meta.env", "export { a };", "using (var s = open())", "useEffect(f)"]) {
      expect(scan([line]), line).toEqual([false]);
    }
  });

  it("follows Go import blocks to their end", () => {
    const lines = ["import (", '\t"fmt"', "", '\t"os"', ")", "func main() {"];
    expect(scan(lines)).toEqual([true, true, true, true, true, false]);
  });
});
