/** What a file is for, judged from its path alone. */
export type FileKind = "test" | "source" | "style" | "docs" | "config" | "asset" | "other";

const TEST_DIRS = new Set([
  "__tests__",
  "__mocks__",
  "__snapshots__",
  "test",
  "tests",
  "spec",
  "specs",
  "e2e",
  "testdata",
  "fixtures",
]);

const CONFIG_NAMES = new Set(["dockerfile", "makefile", "procfile", "gemfile", "podfile", "brewfile", "justfile"]);
const DOCS_NAMES = new Set(["readme", "license", "licence", "changelog", "contributing", "authors", "notice"]);

const EXTENSIONS: Record<Exclude<FileKind, "test" | "other">, string[]> = {
  config: ["json", "jsonc", "json5", "yaml", "yml", "toml", "ini", "cfg", "conf", "lock", "env", "plist", "xcconfig"],
  docs: ["md", "mdx", "markdown", "txt", "rst", "adoc"],
  style: ["css", "scss", "sass", "less", "styl", "pcss"],
  asset: [
    ...["png", "jpg", "jpeg", "gif", "svg", "webp", "ico", "avif", "bmp"],
    ...["woff", "woff2", "ttf", "otf", "eot"],
    ...["mp3", "mp4", "mov", "wav", "webm", "pdf", "zip", "csv", "tsv"],
  ],
  source: [
    ...["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "vue", "svelte", "astro", "html", "htm"],
    ...["swift", "m", "mm", "c", "h", "cc", "cpp", "hpp", "cs", "java", "kt", "kts", "scala", "go", "rs", "zig"],
    ...["py", "rb", "php", "lua", "dart", "ex", "exs", "erl", "hs", "ml", "clj", "elm", "r", "jl"],
    ...["sh", "bash", "zsh", "fish", "sql", "graphql", "gql", "proto"],
  ],
};

const KIND_BY_EXTENSION = new Map(
  Object.entries(EXTENSIONS).flatMap(([kind, extensions]) => extensions.map((ext) => [ext, kind as FileKind])),
);

export function fileKind(path: string): FileKind {
  const parts = path.toLowerCase().split("/");
  const name = parts.pop() ?? "";
  const original = path.slice(path.lastIndexOf("/") + 1);
  const dot = name.lastIndexOf(".");
  const ext = dot > 0 ? name.slice(dot + 1) : "";
  const stem = dot > 0 ? name.slice(0, dot) : name;

  if (
    parts.some((part) => TEST_DIRS.has(part)) ||
    /\.(test|spec|e2e)\./.test(name) ||
    /_test\.\w+$/.test(name) ||
    /^test_.+\.py$/.test(name) ||
    // XCTest's convention, where case keeps "latest.swift" out.
    /Tests?\.swift$/.test(original) ||
    ext === "snap"
  ) {
    return "test";
  }
  if (name.startsWith(".") || CONFIG_NAMES.has(name) || /\.config\.\w+$/.test(name)) return "config";
  if (DOCS_NAMES.has(stem)) return "docs";
  return KIND_BY_EXTENSION.get(ext) ?? "other";
}
