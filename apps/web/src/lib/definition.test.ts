import { describe, expect, it } from "vitest";

import { findDefinitions, immediateDefinitionTarget, symbolAt } from "./definition";

describe("symbolAt", () => {
  it("extracts identifiers and member qualifiers", () => {
    const line = "  const results = await Checkout.search(folder);";
    const sym = symbolAt(line, 35); // inside "search"
    expect(sym).toEqual({
      name: "search",
      range: [33, 39],
      qualifier: "Checkout",
      isMemberAccess: true,
      isImportPath: false,
    });

    const receiver = symbolAt(line, 26); // inside "Checkout"
    expect(receiver?.name).toBe("Checkout");
    expect(receiver?.isMemberAccess).toBe(false);
    expect(receiver?.qualifier).toBeUndefined();
  });

  it("ignores keywords and numbers", () => {
    const line = "  if (count === 42) return true;";
    expect(symbolAt(line, 2)).toBeNull(); // if
    expect(symbolAt(line, 16)).toBeNull(); // 42
    expect(symbolAt(line, 21)).toBeNull(); // return
    expect(symbolAt(line, 28)).toBeNull(); // true
    expect(symbolAt(line, 7)?.name).toBe("count");
  });

  it("extracts quoted import paths", () => {
    const line = 'import { formatBytes } from "@/lib/util";';
    const pathToken = symbolAt(line, 33);
    expect(pathToken).toEqual({
      name: "@/lib/util",
      range: [29, 39],
      isMemberAccess: false,
      isImportPath: true,
    });
    expect(symbolAt(line, 12)?.name).toBe("formatBytes");
  });
});

describe("findDefinitions", () => {
  it("resolves TypeScript imports, aliases, default exports, and import paths", () => {
    const files = [
      {
        path: "apps/web/src/components/View.tsx",
        text: [
          'import { formatBytes as fmt } from "@/lib/util";',
          'import Helper from "./helper";',
          "",
          "export function View() {",
          "  return fmt(10) + Helper();",
          "}",
        ].join("\n"),
      },
      {
        path: "apps/web/src/lib/util.ts",
        text: "export function formatBytes(n: number): string {\n  return String(n);\n}\n",
      },
      {
        path: "apps/web/src/components/helper.ts",
        text: 'export default function Helper() {\n  return "ok";\n}\n',
      },
      {
        path: "apps/web/src/other/util.ts",
        text: 'export function formatBytes(n: number) { return ""; }\n',
      },
    ];

    const aliasRes = findDefinitions(files, {
      token: { name: "fmt", range: [9, 12], isMemberAccess: false, isImportPath: false },
      currentPath: "apps/web/src/components/View.tsx",
      currentLine: 5,
    });
    expect(immediateDefinitionTarget(aliasRes)?.path).toBe("apps/web/src/lib/util.ts");
    expect(immediateDefinitionTarget(aliasRes)?.line).toBe(1);

    const defaultRes = findDefinitions(files, {
      token: { name: "Helper", range: [19, 25], isMemberAccess: false, isImportPath: false },
      currentPath: "apps/web/src/components/View.tsx",
      currentLine: 5,
    });
    expect(immediateDefinitionTarget(defaultRes)?.path).toBe("apps/web/src/components/helper.ts");
    expect(immediateDefinitionTarget(defaultRes)?.line).toBe(1);

    const importRes = findDefinitions(files, {
      token: { name: "@/lib/util", range: [36, 46], isMemberAccess: false, isImportPath: true },
      currentPath: "apps/web/src/components/View.tsx",
      currentLine: 1,
    });
    expect(immediateDefinitionTarget(importRes)?.path).toBe("apps/web/src/lib/util.ts");
    expect(immediateDefinitionTarget(importRes)?.line).toBe(1);
  });

  it("reports alreadyAtDefinition when clicking on the declaration itself", () => {
    const files = [{ path: "src/foo.ts", text: "export function uniqueHelper() {}\n" }];
    const res = findDefinitions(files, {
      token: { name: "uniqueHelper", range: [16, 28], isMemberAccess: false, isImportPath: false },
      currentPath: "src/foo.ts",
      currentLine: 1,
    });
    expect(res.targets).toHaveLength(0);
    expect(res.alreadyAtDefinition).toBe(true);
  });

  it("resolves Python, Go, Rust, and Swift definitions", () => {
    const files = [
      { path: "pkg/main.py", text: "from .helpers import compute_score\nx = compute_score(1)\n" },
      { path: "pkg/helpers.py", text: "def compute_score(n):\n    return n * 2\n" },
      { path: "cmd/main.go", text: "package main\nfunc run() { BuildPlan() }\n" },
      { path: "cmd/plan.go", text: "package main\nfunc BuildPlan() {}\n" },
      { path: "src/lib.rs", text: "use crate::engine::Engine;\nfn start(e: Engine) {}\n" },
      { path: "src/engine.rs", text: "pub struct Engine {}\n" },
      { path: "Sources/A.swift", text: "func run() { let x = MyModel() }\n" },
      { path: "Sources/MyModel.swift", text: "public struct MyModel {}\n" },
    ];

    expect(
      immediateDefinitionTarget(
        findDefinitions(files, {
          token: { name: "compute_score", range: [4, 17], isMemberAccess: false, isImportPath: false },
          currentPath: "pkg/main.py",
          currentLine: 2,
        }),
      )?.path,
    ).toBe("pkg/helpers.py");

    expect(
      immediateDefinitionTarget(
        findDefinitions(files, {
          token: { name: "BuildPlan", range: [13, 22], isMemberAccess: false, isImportPath: false },
          currentPath: "cmd/main.go",
          currentLine: 2,
        }),
      )?.path,
    ).toBe("cmd/plan.go");

    expect(
      immediateDefinitionTarget(
        findDefinitions(files, {
          token: { name: "Engine", range: [12, 18], isMemberAccess: false, isImportPath: false },
          currentPath: "src/lib.rs",
          currentLine: 2,
        }),
      )?.path,
    ).toBe("src/engine.rs");

    expect(
      immediateDefinitionTarget(
        findDefinitions(files, {
          token: { name: "MyModel", range: [21, 28], isMemberAccess: false, isImportPath: false },
          currentPath: "Sources/A.swift",
          currentLine: 1,
        }),
      )?.path,
    ).toBe("Sources/MyModel.swift");
  });
});
