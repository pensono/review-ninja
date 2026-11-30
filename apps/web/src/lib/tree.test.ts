import { describe, expect, it } from "vitest";

import type { ChangedFile } from "@/lib/github/types";

import { buildTree, flattenTree, withUnchanged, type DirectoryEntry } from "./tree";

function changed(path: string): ChangedFile {
  return {
    path,
    previousPath: null,
    status: "modified",
    additions: 1,
    deletions: 0,
    patch: null,
    viewed: "UNVIEWED",
  };
}

describe("withUnchanged", () => {
  it("merges direct unchanged entries without duplicating changed files or collapsed directory chains", () => {
    const base = buildTree([changed("src/lib/diff/model.ts"), changed("src/app/page.tsx")]);
    const entries = new Map<string, DirectoryEntry[]>([
      [
        "src",
        [
          { name: "app", path: "src/app", kind: "dir" },
          { name: "lib", path: "src/lib", kind: "dir" },
          { name: "utils", path: "src/utils", kind: "dir" },
          { name: "index.ts", path: "src/index.ts", kind: "file" },
        ],
      ],
      ["src/utils", [{ name: "format.ts", path: "src/utils/format.ts", kind: "file" }]],
    ]);

    const merged = withUnchanged(base, entries);
    expect(merged).toHaveLength(1);
    const src = merged[0];
    expect(src.type).toBe("dir");
    if (src.type !== "dir") return;

    // `lib` is already represented by the collapsed `lib/diff` branch and is not duplicated.
    expect(src.children.map((child) => child.name)).toEqual(["app", "lib/diff", "utils", "index.ts"]);
    expect(src.children[0].type === "dir" && src.children[0].unchanged).toBeFalsy();
    expect(src.children[2].type === "dir" && src.children[2].unchanged).toBe(true);
    expect(src.children[3].type === "file" && src.children[3].file.status).toBe("unchanged");

    // Unchanged directories stay collapsed in flattenTree until explicitly expanded.
    const collapsedView = flattenTree(merged, new Set());
    expect(collapsedView.some((row) => row.node.path === "src/utils/format.ts")).toBe(false);

    const expandedView = flattenTree(merged, new Set(), 0, [], new Set(["src/utils"]));
    expect(expandedView.some((row) => row.node.path === "src/utils/format.ts")).toBe(true);
  });
});
