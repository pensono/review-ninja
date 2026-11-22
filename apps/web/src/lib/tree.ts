import type { ChangedFile } from "@/lib/github/types";

export type TreeNode =
  | { type: "dir"; name: string; path: string; children: TreeNode[] }
  | { type: "file"; name: string; path: string; file: ChangedFile };

interface Dir {
  dirs: Map<string, Dir>;
  files: ChangedFile[];
}

/**
 * Arranges changed files into a directory tree. Directories sort before files,
 * and a chain of directories with nothing else in them collapses into one row
 * (`src/lib/diff`), which keeps deep paths from wasting vertical space.
 */
export function buildTree(files: readonly ChangedFile[]): TreeNode[] {
  const root: Dir = { dirs: new Map(), files: [] };
  for (const file of files) {
    const parts = file.path.split("/");
    let dir = root;
    for (const part of parts.slice(0, -1)) {
      let next = dir.dirs.get(part);
      if (!next) {
        next = { dirs: new Map(), files: [] };
        dir.dirs.set(part, next);
      }
      dir = next;
    }
    dir.files.push(file);
  }
  return toNodes(root, "");
}

function toNodes(dir: Dir, prefix: string): TreeNode[] {
  const nodes: TreeNode[] = [];
  for (const name of [...dir.dirs.keys()].sort(compareNames)) {
    let child = dir.dirs.get(name)!;
    let label = name;
    let path = prefix + name;
    while (child.files.length === 0 && child.dirs.size === 1) {
      const [onlyName, only] = [...child.dirs.entries()][0];
      label += `/${onlyName}`;
      path += `/${onlyName}`;
      child = only;
    }
    nodes.push({ type: "dir", name: label, path, children: toNodes(child, `${path}/`) });
  }
  for (const file of [...dir.files].sort((a, b) => compareNames(a.path, b.path))) {
    nodes.push({
      type: "file",
      name: file.path.slice(prefix.length),
      path: file.path,
      file,
    });
  }
  return nodes;
}

function compareNames(a: string, b: string): number {
  return a.localeCompare(b, undefined, { numeric: true, sensitivity: "base" });
}

/** Every file in the order the tree displays them, which is the order navigation follows. */
export function filesInTreeOrder(nodes: readonly TreeNode[]): ChangedFile[] {
  const out: ChangedFile[] = [];
  const walk = (list: readonly TreeNode[]) => {
    for (const node of list) {
      if (node.type === "file") out.push(node.file);
      else walk(node.children);
    }
  };
  walk(nodes);
  return out;
}

export interface FlatNode {
  node: TreeNode;
  depth: number;
}

/** Flattens the tree into visible rows, skipping the contents of collapsed directories. */
export function flattenTree(
  nodes: readonly TreeNode[],
  collapsed: ReadonlySet<string>,
  depth = 0,
  out: FlatNode[] = [],
): FlatNode[] {
  for (const node of nodes) {
    out.push({ node, depth });
    if (node.type === "dir" && !collapsed.has(node.path)) {
      flattenTree(node.children, collapsed, depth + 1, out);
    }
  }
  return out;
}
