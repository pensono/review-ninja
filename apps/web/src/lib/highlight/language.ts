/** Extensions whose grammar id differs from the extension itself. */
const BY_EXTENSION: Record<string, string> = {
  cjs: "javascript",
  mjs: "javascript",
  cts: "typescript",
  mts: "typescript",
  h: "c",
  hpp: "cpp",
  cc: "cpp",
  cxx: "cpp",
  hh: "cpp",
  m: "objective-c",
  mm: "objective-cpp",
  htm: "html",
  yml: "yaml",
  markdown: "markdown",
  mdx: "mdx",
  tf: "terraform",
  tfvars: "terraform",
  hcl: "hcl",
  gradle: "groovy",
  kts: "kotlin",
  psm1: "powershell",
  ex: "elixir",
  exs: "elixir",
  erl: "erlang",
  hs: "haskell",
  ml: "ocaml",
  fs: "fsharp",
  pl: "perl",
  pm: "perl",
  rake: "ruby",
  gemspec: "ruby",
  plist: "xml",
  svg: "xml",
  xsd: "xml",
  csproj: "xml",
  jsonc: "jsonc",
  json5: "json5",
  webmanifest: "json",
  lock: "json",
  zsh: "shellscript",
  bash: "shellscript",
  sh: "shellscript",
  fish: "fish",
  proto: "proto",
  gql: "graphql",
  sol: "solidity",
  cmake: "cmake",
  mk: "makefile",
  ini: "ini",
  cfg: "ini",
  conf: "ini",
  env: "dotenv",
};

const BY_FILENAME: Record<string, string> = {
  dockerfile: "docker",
  makefile: "makefile",
  gemfile: "ruby",
  rakefile: "ruby",
  podfile: "ruby",
  brewfile: "ruby",
  "cmakelists.txt": "cmake",
  ".gitignore": "ini",
  ".gitattributes": "ini",
  ".editorconfig": "ini",
  ".npmrc": "ini",
  ".bashrc": "shellscript",
  ".zshrc": "shellscript",
  ".env": "dotenv",
  "package-lock.json": "json",
  "cargo.lock": "toml",
  "go.mod": "go",
};

/**
 * Suggests a grammar for a file path. The result is a candidate id: the caller
 * must still confirm the highlighter has a grammar under that name.
 */
export function languageCandidates(path: string): string[] {
  const name = path.slice(path.lastIndexOf("/") + 1).toLowerCase();
  const candidates: string[] = [];
  if (BY_FILENAME[name]) candidates.push(BY_FILENAME[name]);
  if (name.startsWith("dockerfile")) candidates.push("docker");
  if (name.startsWith(".env")) candidates.push("dotenv");

  const dot = name.lastIndexOf(".");
  if (dot > 0) {
    const extension = name.slice(dot + 1);
    if (BY_EXTENSION[extension]) candidates.push(BY_EXTENSION[extension]);
    candidates.push(extension);
  }
  return candidates;
}
