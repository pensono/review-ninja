import type { SearchableFile } from "@/lib/search";

/** An identifier or import path under the pointer that can jump to a definition. */
export interface SymbolToken {
  name: string;
  /** UTF-16 range `[start, end)` within its source line. */
  range: [number, number];
  qualifier?: string;
  isMemberAccess: boolean;
  isImportPath: boolean;
}

export type DefinitionKind =
  | "type"
  | "function"
  | "method"
  | "property"
  | "constant"
  | "variable"
  | "enumCase"
  | "module";

/** One candidate definition location in the repository. */
export interface DefinitionTarget {
  path: string;
  /** One-based line number. */
  line: number;
  /** Zero-based UTF-16 column of the defined symbol on `line`. */
  column: number;
  /** UTF-16 length of the defined symbol. */
  length: number;
  kind: DefinitionKind;
  preview: string;
  score: number;
}

export interface DefinitionResult {
  targets: DefinitionTarget[];
  /** True when the clicked line itself defines the symbol and no other definition was found. */
  alreadyAtDefinition: boolean;
}

export interface ImportedBinding {
  localName: string;
  exportedName: string | null;
  specifier: string;
  isDefault: boolean;
  isNamespace: boolean;
}

/** Returns the single unambiguous target to jump to immediately, or null when empty or ambiguous. */
export function immediateDefinitionTarget(result: DefinitionResult): DefinitionTarget | null {
  if (result.targets.length === 0) return null;
  if (result.targets.length === 1) return result.targets[0];
  if (result.targets[0].score - result.targets[1].score >= 150) return result.targets[0];
  return null;
}

const NON_NAVIGABLE_KEYWORDS = new Set([
  "if", "else", "elif", "for", "foreach", "while", "do", "switch", "case", "default", "match",
  "break", "continue", "return", "throw", "throws", "rethrows", "try", "catch", "finally",
  "guard", "defer", "repeat", "where", "when", "yield", "await", "async", "goto", "fallthrough",
  "pass", "raise", "except", "with", "lambda", "select", "go", "chan", "range",
  "var", "let", "const", "func", "function", "fn", "fun", "def", "defp", "class", "struct",
  "enum", "interface", "protocol", "actor", "extension", "trait", "impl", "type", "typealias",
  "associatedtype", "namespace", "module", "mod", "package", "record", "union", "typedef",
  "import", "export", "from", "as", "is", "in", "of", "use", "using", "include", "require",
  "public", "private", "fileprivate", "internal", "protected", "open", "pub", "static", "final",
  "abstract", "override", "virtual", "inline", "extern", "mutating", "nonmutating", "nonisolated",
  "readonly", "sealed", "partial", "unsafe", "mut", "ref", "move", "dyn", "crate", "weak",
  "unowned", "lazy", "inout", "some", "any", "convenience", "required", "indirect", "optional",
  "declare", "implements", "extends", "volatile", "synchronized", "constexpr",
  "auto", "register", "signed", "unsigned", "friend", "explicit", "template", "typename",
  "init", "deinit", "subscript", "constructor", "get", "set", "willSet", "didSet",
  "true", "false", "True", "False", "null", "nil", "None", "undefined", "NaN", "Infinity",
  "self", "Self", "this", "super", "new", "delete", "typeof", "instanceof", "keyof", "infer",
  "sizeof", "alignof", "decltype", "void", "never", "unknown", "and", "or", "not", "del",
  "end", "then", "begin", "rescue", "ensure", "unless", "until",
  "string", "number", "boolean", "bigint", "symbol", "object",
  "int", "int8", "int16", "int32", "int64", "uint", "uint8", "uint16", "uint32", "uint64",
  "float", "float32", "float64", "double", "char", "byte", "short", "long", "bool", "rune",
  "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128", "usize", "f32", "f64", "str",
]);

function isIdentStart(code: number): boolean {
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122) || code === 95 || code === 36;
}

function isIdentContinue(code: number): boolean {
  return isIdentStart(code) || (code >= 48 && code <= 57);
}

function isImportStatementLine(line: string): boolean {
  const trimmed = line.trimStart();
  return (
    trimmed.startsWith("import ") ||
    trimmed.startsWith("import{") ||
    trimmed.startsWith("export ") ||
    trimmed.startsWith("export{") ||
    trimmed.includes("require(")
  );
}

function importPathAt(line: string, offset: number): SymbolToken | null {
  if (!isImportStatementLine(line) || offset < 0 || offset >= line.length) return null;

  let quote = 0;
  let openIndex = -1;
  for (let i = offset; i >= 0; i--) {
    const ch = line.charCodeAt(i);
    if (ch === 34 || ch === 39) {
      if (i === offset) return null;
      quote = ch;
      openIndex = i;
      break;
    }
  }
  if (openIndex < 0) return null;

  let closeIndex = -1;
  for (let j = offset; j < line.length; j++) {
    if (line.charCodeAt(j) === quote) {
      closeIndex = j;
      break;
    }
  }
  if (closeIndex <= openIndex + 1) return null;

  const specifier = line.slice(openIndex + 1, closeIndex);
  if (!specifier || specifier.includes(" ")) return null;

  const before = line.slice(0, openIndex).trimEnd();
  if (!before.endsWith("from") && !before.endsWith("import") && !before.endsWith("require(")) {
    return null;
  }
  return {
    name: specifier,
    range: [openIndex + 1, closeIndex],
    isMemberAccess: false,
    isImportPath: true,
  };
}

/** Extracts the navigable identifier (or import path) at UTF-16 `offset` in `line`. */
export function symbolAt(line: string, offset: number): SymbolToken | null {
  if (!line || offset < 0 || offset > line.length) return null;

  if (offset < line.length) {
    const importToken = importPathAt(line, offset);
    if (importToken) return importToken;
  }

  let pivot = offset;
  if (pivot === line.length || !isIdentContinue(line.charCodeAt(pivot))) {
    if (pivot > 0 && isIdentContinue(line.charCodeAt(pivot - 1))) {
      pivot -= 1;
    } else {
      return null;
    }
  }

  let start = pivot;
  while (start > 0 && isIdentContinue(line.charCodeAt(start - 1))) start--;
  let end = pivot + 1;
  while (end < line.length && isIdentContinue(line.charCodeAt(end))) end++;

  if (!isIdentStart(line.charCodeAt(start))) return null;
  const name = line.slice(start, end);
  if (!name || NON_NAVIGABLE_KEYWORDS.has(name)) return null;

  let sepEnd = start;
  while (sepEnd > 0 && (line.charCodeAt(sepEnd - 1) === 32 || line.charCodeAt(sepEnd - 1) === 9)) sepEnd--;

  let isMember = false;
  let qualEnd = -1;
  if (sepEnd >= 1 && line.charCodeAt(sepEnd - 1) === 46) {
    isMember = true;
    qualEnd = sepEnd - 1;
    if (qualEnd >= 1 && (line.charCodeAt(qualEnd - 1) === 63 || line.charCodeAt(qualEnd - 1) === 33)) {
      qualEnd -= 1;
    }
  } else if (sepEnd >= 2 && line.charCodeAt(sepEnd - 1) === 58 && line.charCodeAt(sepEnd - 2) === 58) {
    isMember = true;
    qualEnd = sepEnd - 2;
  } else if (sepEnd >= 2 && line.charCodeAt(sepEnd - 1) === 62 && line.charCodeAt(sepEnd - 2) === 45) {
    isMember = true;
    qualEnd = sepEnd - 2;
  }

  let qualifier: string | undefined;
  if (isMember && qualEnd > 0) {
    while (qualEnd > 0 && (line.charCodeAt(qualEnd - 1) === 32 || line.charCodeAt(qualEnd - 1) === 9)) qualEnd--;
    if (qualEnd > 0 && isIdentContinue(line.charCodeAt(qualEnd - 1))) {
      let qualStart = qualEnd - 1;
      while (qualStart > 0 && isIdentContinue(line.charCodeAt(qualStart - 1))) qualStart--;
      if (isIdentStart(line.charCodeAt(qualStart))) {
        const q = line.slice(qualStart, qualEnd);
        if (q !== "self" && q !== "this" && q !== "super" && q !== "Self") {
          qualifier = q;
        }
      }
    }
  }

  return {
    name,
    range: [start, end],
    qualifier,
    isMemberAccess: isMember,
    isImportPath: false,
  };
}

type DefLang = "js" | "swift" | "python" | "go" | "rust" | "cfamily" | "ruby" | "css" | "other";

function pathExt(filePath: string): string {
  const base = filePath.slice(filePath.lastIndexOf("/") + 1);
  const dot = base.lastIndexOf(".");
  return dot > 0 ? base.slice(dot + 1).toLowerCase() : "";
}

function defLang(filePath: string): DefLang {
  switch (pathExt(filePath)) {
    case "ts": case "tsx": case "js": case "jsx": case "mjs": case "cjs": case "mts": case "cts": case "vue": case "svelte":
      return "js";
    case "swift":
      return "swift";
    case "py": case "pyi": case "pyw":
      return "python";
    case "go":
      return "go";
    case "rs":
      return "rust";
    case "c": case "h": case "cc": case "cpp": case "cxx": case "hpp": case "hh": case "m": case "mm":
    case "java": case "kt": case "kts": case "cs": case "dart": case "php": case "scala":
      return "cfamily";
    case "rb": case "rake": case "gemspec": case "ex": case "exs":
      return "ruby";
    case "css": case "scss": case "less":
      return "css";
    default:
      return "other";
  }
}

function dirnamePosix(filePath: string): string {
  const idx = filePath.lastIndexOf("/");
  return idx === -1 ? "" : filePath.slice(0, idx);
}

function fileStem(filePath: string): string {
  const base = filePath.slice(filePath.lastIndexOf("/") + 1);
  const dot = base.lastIndexOf(".");
  return dot > 0 ? base.slice(0, dot) : base;
}

function isTestPath(filePath: string): boolean {
  const lower = filePath.toLowerCase();
  const base = lower.slice(lower.lastIndexOf("/") + 1);
  return (
    lower.includes("/tests/") ||
    lower.includes("/test/") ||
    lower.includes("/__tests__/") ||
    lower.startsWith("tests/") ||
    lower.startsWith("test/") ||
    base.includes(".test.") ||
    base.includes(".spec.") ||
    base.endsWith("tests.swift") ||
    base.endsWith("test.swift") ||
    base.endsWith("_test.go") ||
    base.endsWith("_test.py") ||
    base.startsWith("test_")
  );
}

function isVendoredPath(filePath: string): boolean {
  const lower = filePath.toLowerCase();
  return (
    lower.includes("/vendor/") ||
    lower.startsWith("vendor/") ||
    lower.includes("/node_modules/") ||
    lower.startsWith("node_modules/") ||
    lower.includes("/dist/") ||
    lower.startsWith("dist/") ||
    lower.includes("/.next/") ||
    lower.includes("/build/") ||
    lower.endsWith(".min.js") ||
    lower.endsWith(".min.css")
  );
}

function normalizePosix(raw: string): string {
  const out: string[] = [];
  for (const seg of raw.split("/")) {
    if (!seg || seg === ".") continue;
    if (seg === "..") out.pop();
    else out.push(seg);
  }
  return out.join("/");
}

function splitSourceLines(text: string): string[] {
  return text.split(/\r?\n/);
}

function escapeRegExp(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function extractJSImports(text: string): ImportedBinding[] {
  const bindings: ImportedBinding[] = [];
  const re = /(?:^|\n)[ \t]*(?:import|export)[ \t]+(?:type[ \t]+)?([\s\S]*?)[ \t]+from[ \t]+["']([^"'\n]+)["']/g;
  for (const m of text.matchAll(re)) {
    const clause = m[1].trim();
    const spec = m[2];
    if (!clause || clause.includes(";")) continue;

    const open = clause.indexOf("{");
    const close = clause.lastIndexOf("}");
    if (open !== -1 && close > open) {
      const inside = clause.slice(open + 1, close);
      for (const raw of inside.split(",")) {
        let item = raw.trim();
        if (item.startsWith("type ")) item = item.slice(5).trim();
        if (!item) continue;
        const parts = item.split(/\s+as\s+/);
        if (parts.length === 2) {
          const orig = parts[0].trim();
          const local = parts[1].trim();
          if (orig && local) {
            bindings.push({ localName: local, exportedName: orig, specifier: spec, isDefault: false, isNamespace: false });
          }
        } else {
          bindings.push({ localName: item, exportedName: item, specifier: spec, isDefault: false, isNamespace: false });
        }
      }
      const before = clause.slice(0, open).replace(/,/g, "").trim();
      if (before && !before.includes(" ")) {
        bindings.push({ localName: before, exportedName: "default", specifier: spec, isDefault: true, isNamespace: false });
      }
      continue;
    }

    const star = clause.indexOf("* as ");
    if (star !== -1) {
      const nsName = clause.slice(star + 5).trim();
      if (nsName && !nsName.includes(" ")) {
        bindings.push({ localName: nsName, exportedName: null, specifier: spec, isDefault: false, isNamespace: true });
      }
      continue;
    }

    if (!clause.includes(" ") && clause !== "*") {
      bindings.push({ localName: clause, exportedName: "default", specifier: spec, isDefault: true, isNamespace: false });
    }
  }
  return bindings;
}

function extractPythonImports(text: string): ImportedBinding[] {
  const bindings: ImportedBinding[] = [];
  for (const line of splitSourceLines(text)) {
    const trimmed = line.trim();
    const fromMatch = trimmed.match(/^from\s+([.\w]+)\s+import\s+(.+)$/);
    if (fromMatch) {
      const mod = fromMatch[1];
      const list = fromMatch[2].replace(/[()]/g, "");
      for (const raw of list.split(",")) {
        const item = raw.trim();
        if (!item || item === "*") continue;
        const parts = item.split(/\s+as\s+/);
        if (parts.length === 2) {
          bindings.push({
            localName: parts[1].trim(),
            exportedName: parts[0].trim(),
            specifier: mod,
            isDefault: false,
            isNamespace: false,
          });
        } else {
          bindings.push({
            localName: item,
            exportedName: item,
            specifier: mod,
            isDefault: false,
            isNamespace: false,
          });
        }
      }
      continue;
    }
    const importMatch = trimmed.match(/^import\s+([\w.]+)(?:\s+as\s+(\w+))?/);
    if (importMatch) {
      const mod = importMatch[1];
      const alias = importMatch[2] ?? mod.split(".").at(-1) ?? mod;
      bindings.push({ localName: alias, exportedName: null, specifier: mod, isDefault: false, isNamespace: true });
    }
  }
  return bindings;
}

function extractRustImports(text: string): ImportedBinding[] {
  const bindings: ImportedBinding[] = [];
  for (const line of splitSourceLines(text)) {
    const trimmed = line.trim();
    if (!trimmed.startsWith("use ") && !trimmed.startsWith("pub use ")) continue;
    const body = trimmed.replace(/^(?:pub\s+)?use\s+/, "").replace(/[;\s]+$/, "");
    const open = body.indexOf("{");
    const close = body.lastIndexOf("}");
    if (open !== -1 && close > open) {
      const prefix = body.slice(0, open).replace(/[:\s]+$/, "");
      for (const raw of body.slice(open + 1, close).split(",")) {
        const item = raw.trim();
        if (!item || item === "self" || item === "*") continue;
        const parts = item.split(/\s+as\s+/);
        const orig = parts[0].trim();
        const local = (parts[1] ?? parts[0]).trim();
        bindings.push({ localName: local, exportedName: orig, specifier: prefix, isDefault: false, isNamespace: false });
      }
    } else {
      const sep = body.lastIndexOf("::");
      if (sep !== -1) {
        const prefix = body.slice(0, sep);
        const parts = body.slice(sep + 2).split(/\s+as\s+/);
        const orig = parts[0].trim();
        const local = (parts[1] ?? parts[0]).trim();
        if (orig && orig !== "*") {
          bindings.push({ localName: local, exportedName: orig, specifier: prefix, isDefault: false, isNamespace: false });
        }
      }
    }
  }
  return bindings;
}

function extractGoImports(text: string): ImportedBinding[] {
  const bindings: ImportedBinding[] = [];
  for (const line of splitSourceLines(text)) {
    const trimmed = line.trim();
    const m = trimmed.match(/^(?:import\s+)?(?:(\w+)\s+)?"([^"]+)"/);
    if (m) {
      const spec = m[2];
      const alias = m[1] ?? spec.split("/").at(-1) ?? spec;
      bindings.push({ localName: alias, exportedName: null, specifier: spec, isDefault: false, isNamespace: true });
    }
  }
  return bindings;
}

export function extractImports(text: string, filePath: string): ImportedBinding[] {
  switch (defLang(filePath)) {
    case "js": return extractJSImports(text);
    case "python": return extractPythonImports(text);
    case "rust": return extractRustImports(text);
    case "go": return extractGoImports(text);
    default: return [];
  }
}

export function resolveImportPaths(specifier: string, currentPath: string, knownPaths: ReadonlySet<string>): string[] {
  const dir = dirnamePosix(currentPath);
  const lang = defLang(currentPath);

  if (lang === "js") {
    const bases: string[] = [];
    if (specifier.startsWith(".")) {
      bases.push(normalizePosix(dir ? `${dir}/${specifier}` : specifier));
    } else if (specifier.startsWith("@/") || specifier.startsWith("~/")) {
      const tail = specifier.slice(2);
      const srcIdx = currentPath.indexOf("/src/");
      if (srcIdx !== -1) bases.push(normalizePosix(currentPath.slice(0, srcIdx + 5) + tail));
      else if (currentPath.startsWith("src/")) bases.push(normalizePosix("src/" + tail));
      bases.push(normalizePosix("src/" + tail));
      bases.push(normalizePosix(tail));
    } else {
      bases.push(normalizePosix(specifier));
    }
    const exts = ["", ".ts", ".tsx", ".js", ".jsx", ".mts", ".cts", ".mjs", ".cjs"];
    const indexes = ["/index.ts", "/index.tsx", "/index.js", "/index.jsx"];
    const found: string[] = [];
    for (const base of bases) {
      const stems = [base];
      if (base.endsWith(".js")) stems.push(base.slice(0, -3));
      if (base.endsWith(".jsx")) stems.push(base.slice(0, -4));
      for (const stem of stems) {
        for (const ext of exts) {
          const candidate = stem + ext;
          if (knownPaths.has(candidate) && !found.includes(candidate)) found.push(candidate);
        }
        for (const idx of indexes) {
          const candidate = stem + idx;
          if (knownPaths.has(candidate) && !found.includes(candidate)) found.push(candidate);
        }
      }
    }
    return found;
  }

  if (lang === "python") {
    let dots = 0;
    while (dots < specifier.length && specifier[dots] === ".") dots++;
    const modTail = specifier.slice(dots).replace(/\./g, "/");
    let base = "";
    if (dots > 0) {
      let baseDir = dir;
      for (let i = 1; i < dots; i++) baseDir = dirnamePosix(baseDir);
      base = normalizePosix(baseDir ? (modTail ? `${baseDir}/${modTail}` : baseDir) : modTail);
    } else {
      base = normalizePosix(modTail);
    }
    if (!base) return [];
    const found: string[] = [];
    for (const suffix of [".py", "/__init__.py", ".pyi"]) {
      const candidate = base + suffix;
      if (knownPaths.has(candidate) && !found.includes(candidate)) found.push(candidate);
    }
    return found;
  }

  if (lang === "rust") {
    const parts = specifier.split("::").filter(Boolean);
    let rel = "";
    if (parts[0] === "super") {
      const parent = dirnamePosix(dir);
      const tail = parts.slice(1).join("/");
      rel = normalizePosix(parent ? `${parent}/${tail}` : tail);
    } else if (parts[0] === "self") {
      const tail = parts.slice(1).join("/");
      rel = normalizePosix(dir ? `${dir}/${tail}` : tail);
    } else if (parts[0] === "crate") {
      const tail = parts.slice(1).join("/");
      const srcIdx = currentPath.indexOf("/src/");
      rel = normalizePosix((srcIdx !== -1 ? currentPath.slice(0, srcIdx + 5) : "src/") + tail);
    }
    if (!rel) return [];
    return [`${rel}.rs`, `${rel}/mod.rs`].filter((p) => knownPaths.has(p));
  }

  if (lang === "go") {
    const suffix = `/${specifier}`;
    const found: string[] = [];
    for (const p of knownPaths) {
      if (p.endsWith(".go") && !p.endsWith("_test.go") && ("/" + dirnamePosix(p)).endsWith(suffix)) {
        found.push(p);
      }
    }
    return found.sort();
  }

  return [];
}

interface LineDef {
  line: number;
  column: number;
  kind: DefinitionKind;
  exported: boolean;
  preview: string;
}

function isCommentLine(trimmed: string): boolean {
  return (
    trimmed.startsWith("//") ||
    trimmed.startsWith("/*") ||
    trimmed.startsWith("*") ||
    trimmed.startsWith("--") ||
    (trimmed.startsWith("#") && !trimmed.startsWith("#define "))
  );
}

function wholeWordColumn(symbol: string, line: string): number {
  let from = 0;
  while (from + symbol.length <= line.length) {
    const at = line.indexOf(symbol, from);
    if (at === -1) return -1;
    const beforeOK = at === 0 || !isIdentContinue(line.charCodeAt(at - 1));
    const afterPos = at + symbol.length;
    const afterOK = afterPos === line.length || !isIdentContinue(line.charCodeAt(afterPos));
    if (beforeOK && afterOK) return at;
    from = at + 1;
  }
  return -1;
}

function classifyLine(line: string, lineNumber: number, symbol: string, escaped: string, lang: DefLang): LineDef | null {
  const trimmed = line.trim();
  if (!trimmed || isCommentLine(trimmed)) return null;
  if (trimmed.startsWith("import ") || trimmed.startsWith("import{") || trimmed.startsWith("use ")) return null;
  if (lang === "python" && trimmed.startsWith("from ") && trimmed.includes(" import ")) return null;

  const col = wholeWordColumn(symbol, line);
  if (col === -1) return null;

  const isIndented = line.startsWith(" ") || line.startsWith("\t");

  if (lang === "js") {
    const exported = trimmed.startsWith("export ");
    if (exported && trimmed.includes(" from ") && trimmed.includes("{")) return null;

    const decl = trimmed.match(
      new RegExp(`^(?:export\\s+)?(?:default\\s+)?(?:declare\\s+)?(?:abstract\\s+)?(?:async\\s+)?(function\\*?|class|interface|type|enum|namespace|module)\\s+${escaped}\\b`),
    );
    if (decl) {
      return { line: lineNumber, column: col, kind: decl[1].startsWith("function") ? "function" : "type", exported, preview: trimmed };
    }

    const varDecl = trimmed.match(
      new RegExp(`^(?:export\\s+)?(?:declare\\s+)?(const|let|var)\\s+${escaped}\\b(?:\\s*:\\s*[^=]+)?(?:\\s*=|\\s*;|\\s*$)`),
    );
    if (varDecl) {
      const isFn =
        trimmed.includes("=>") ||
        trimmed.includes("function(") ||
        trimmed.includes("function ") ||
        trimmed.includes("React.memo(") ||
        trimmed.includes("memo(") ||
        trimmed.includes("forwardRef(");
      return {
        line: lineNumber,
        column: col,
        kind: isFn ? "function" : varDecl[1] === "const" ? "constant" : "variable",
        exported,
        preview: trimmed,
      };
    }

    if (
      new RegExp(`^(?:(?:public|private|protected|static|readonly|override|abstract|async|get|set)\\s+|\\*\\s*)*${escaped}\\s*(?:<[^>]*>)?\\s*\\([^)]*\\)\\s*(?::\\s*[^=;]+)?\\s*\\{`).test(
        trimmed,
      )
    ) {
      return { line: lineNumber, column: col, kind: "method", exported: false, preview: trimmed };
    }

    if (
      new RegExp(`^(?:(?:public|private|protected|static|readonly)\\s+)*${escaped}\\??\\s*(?:<[^>]*>)?\\s*\\([^)]*\\)\\s*:`).test(
        trimmed,
      )
    ) {
      return { line: lineNumber, column: col, kind: "method", exported: false, preview: trimmed };
    }

    if (
      !trimmed.startsWith("case ") &&
      new RegExp(`^(?:(?:public|private|protected|static|readonly)\\s+)*${escaped}\\??\\s*:\\s*\\S`).test(trimmed)
    ) {
      const isMethod = trimmed.includes("=>") || trimmed.includes("function(") || trimmed.includes("function ");
      return { line: lineNumber, column: col, kind: isMethod ? "method" : "property", exported: false, preview: trimmed };
    }

    if (isIndented && new RegExp(`^${escaped}\\s*(?:=[^=]|,\\s*$)`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "enumCase", exported: false, preview: trimmed };
    }

    return null;
  }

  if (lang === "swift") {
    const exported = trimmed.includes("public ") || trimmed.includes("open ");
    const mods = `(?:(?:@\\w+(?:\\([^)]*\\))?|public|private|fileprivate|internal|open|static|class|final|override|mutating|nonmutating|nonisolated|indirect|convenience|required|weak|unowned|lazy|consuming|borrowing|distributed|async|package)\\s+)*`;
    const decl = trimmed.match(new RegExp(`^${mods}(func|class|struct|enum|protocol|actor|typealias|associatedtype|macro)\\s+\`?${escaped}\`?\\b`));
    if (decl) {
      const kind: DefinitionKind = decl[1] === "func" || decl[1] === "macro" ? (isIndented ? "method" : "function") : "type";
      return { line: lineNumber, column: col, kind, exported, preview: trimmed };
    }
    const varDecl = trimmed.match(new RegExp(`^${mods}(let|var)\\s+\`?${escaped}\`?\\b`));
    if (varDecl) {
      const kind: DefinitionKind = isIndented ? "property" : varDecl[1] === "let" ? "constant" : "variable";
      return { line: lineNumber, column: col, kind, exported, preview: trimmed };
    }
    if (!trimmed.endsWith(":") && new RegExp(`^(?:indirect\\s+)?case\\s+(?:[^:=\\n]*,\\s*)?\`?${escaped}\`?\\b(?:\\s*[(=,]|$)`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "enumCase", exported, preview: trimmed };
    }
    return null;
  }

  if (lang === "python") {
    if (new RegExp(`^(?:async\\s+)?def\\s+${escaped}\\s*\\(`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: isIndented ? "method" : "function", exported: !symbol.startsWith("_"), preview: trimmed };
    }
    if (new RegExp(`^class\\s+${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "type", exported: !symbol.startsWith("_"), preview: trimmed };
    }
    if (new RegExp(`^${escaped}\\s*(?::\\s*[^=]+)?=\\s*(?!=)`).test(trimmed)) {
      const isConst = symbol === symbol.toUpperCase() && /[A-Z]/.test(symbol);
      return {
        line: lineNumber,
        column: col,
        kind: isConst ? "constant" : isIndented ? "variable" : "property",
        exported: !isIndented && !symbol.startsWith("_"),
        preview: trimmed,
      };
    }
    return null;
  }

  if (lang === "go") {
    const exported = /^[A-Z]/.test(symbol);
    if (new RegExp(`^func\\s+\\([^)]+\\)\\s+${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "method", exported, preview: trimmed };
    }
    if (new RegExp(`^func\\s+${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "function", exported, preview: trimmed };
    }
    if (new RegExp(`^type\\s+${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "type", exported, preview: trimmed };
    }
    const cv = trimmed.match(new RegExp(`^(const|var)\\s+${escaped}\\b`));
    if (cv) {
      return { line: lineNumber, column: col, kind: cv[1] === "const" ? "constant" : "variable", exported, preview: trimmed };
    }
    if (isIndented && !trimmed.includes(":=") && new RegExp(`^${escaped}\\s+(?:=|[\\w*\\[\\]])`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "property", exported, preview: trimmed };
    }
    if (new RegExp(`^${escaped}\\s*:=`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "variable", exported: false, preview: trimmed };
    }
    return null;
  }

  if (lang === "rust") {
    const exported = trimmed.startsWith("pub ") || trimmed.startsWith("pub(");
    const decl = trimmed.match(
      new RegExp(`^(?:pub(?:\\([^)]*\\))?\\s+)?(?:(?:async|unsafe|const|default|extern(?:\\s+"[^"]+")?)\\s+)*(fn|struct|enum|trait|type|const|static|mod)\\s+${escaped}\\b`),
    );
    if (decl) {
      const kw = decl[1];
      const kind: DefinitionKind =
        kw === "fn" ? (isIndented ? "method" : "function") : kw === "const" || kw === "static" ? "constant" : kw === "mod" ? "module" : "type";
      return { line: lineNumber, column: col, kind, exported, preview: trimmed };
    }
    if (new RegExp(`^macro_rules!\\s+${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "function", exported, preview: trimmed };
    }
    return null;
  }

  if (lang === "cfamily") {
    const exported = trimmed.startsWith("public ") || trimmed.startsWith("export ");
    if (new RegExp(`^#\\s*define\\s+${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "constant", exported: true, preview: trimmed };
    }
    if (
      new RegExp(
        `^(?:(?:public|private|protected|internal|static|final|abstract|sealed|data|open|override|virtual|inline|extern|async|suspend|constexpr)\\s+)*(?:class|struct|enum|interface|record|union|namespace|object|trait|@interface|@implementation|@protocol)\\s+${escaped}\\b`,
      ).test(trimmed)
    ) {
      return { line: lineNumber, column: col, kind: "type", exported, preview: trimmed };
    }
    if (
      new RegExp(
        `^(?:(?:public|private|protected|internal|static|final|abstract|override|virtual|inline|extern|async|suspend|fun|def)\\s+)+${escaped}\\s*(?:<[^>]*>)?\\s*\\(`,
      ).test(trimmed)
    ) {
      return { line: lineNumber, column: col, kind: "function", exported, preview: trimmed };
    }
    if (
      !trimmed.includes("=") &&
      !trimmed.startsWith("return ") &&
      new RegExp(
        `^(?:[\\w:~<>*&\\[\\]]+\\s+){1,4}${escaped}\\s*(?:<[^>]*>)?\\s*\\([^;]*\\)\\s*(?:const\\s*)?(?:noexcept\\s*)?(?:override\\s*)?(?:\\{|throws\\b)`,
      ).test(trimmed)
    ) {
      return { line: lineNumber, column: col, kind: "function", exported, preview: trimmed };
    }
    return null;
  }

  if (lang === "ruby") {
    if (new RegExp(`^(?:def|defp|defmacro)\\s+(?:self\\.)?${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "function", exported: true, preview: trimmed };
    }
    if (new RegExp(`^(?:class|module|defmodule)\\s+(?:[\\w:.]+::)?${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "type", exported: true, preview: trimmed };
    }
    return null;
  }

  if (lang === "css") {
    if (new RegExp(`^--${escaped}\\s*:`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "variable", exported: true, preview: trimmed };
    }
    if (new RegExp(`^[.#]${escaped}\\b`).test(trimmed)) {
      return { line: lineNumber, column: col, kind: "type", exported: true, preview: trimmed };
    }
    return null;
  }

  if (
    new RegExp(`^(?:export\\s+|pub\\s+|public\\s+)?(?:function|func|fn|def|class|struct|enum|interface|type|protocol|trait|module)\\s+${escaped}\\b`).test(
      trimmed,
    )
  ) {
    return { line: lineNumber, column: col, kind: "function", exported: false, preview: trimmed };
  }
  return null;
}

function directoryProximityScore(filePath: string, currentPath: string): number {
  const dirA = dirnamePosix(filePath);
  const dirB = dirnamePosix(currentPath);
  if (dirA === dirB) return 60;
  const a = dirA ? dirA.split("/") : [];
  const b = dirB ? dirB.split("/") : [];
  let common = 0;
  for (let i = 0; i < Math.min(a.length, b.length); i++) {
    if (a[i] === b[i]) common++;
    else break;
  }
  return common * 8;
}

function enclosingTypeMatches(qualifier: string, lines: readonly string[], aboveIndex: number): boolean {
  const re = new RegExp(
    `(?:class|struct|enum|protocol|actor|extension|interface|impl|object|module|namespace)\\s+(?:[^\\{\\n]*\\b)?${escapeRegExp(qualifier)}\\b`,
  );
  const start = Math.max(0, aboveIndex - 200);
  for (let i = aboveIndex; i >= start; i--) {
    if (re.test(lines[i])) return true;
  }
  return false;
}

function followBarrelReexport(
  symbol: string,
  barrelPath: string,
  filesByPath: ReadonlyMap<string, string>,
  knownPaths: ReadonlySet<string>,
): { path: string; symbol: string }[] {
  const text = filesByPath.get(barrelPath);
  if (!text) return [];
  const out: { path: string; symbol: string }[] = [];
  for (const binding of extractJSImports(text)) {
    if (binding.localName !== symbol) continue;
    for (const p of resolveImportPaths(binding.specifier, barrelPath, knownPaths)) {
      out.push({ path: p, symbol: binding.exportedName ?? symbol });
    }
  }
  for (const m of text.matchAll(/(?:^|\n)[ \t]*export[ \t]+\*[ \t]+from[ \t]+["']([^"'\n]+)["']/g)) {
    for (const p of resolveImportPaths(m[1], barrelPath, knownPaths)) {
      out.push({ path: p, symbol });
    }
  }
  return out;
}

export function extraDefinitionSymbols(token: SymbolToken, currentPath: string, currentText: string): string[] {
  if (token.isImportPath) return [];
  const symbols = [token.name];
  for (const binding of extractImports(currentText, currentPath)) {
    if (!token.isMemberAccess && binding.localName === token.name) {
      if (binding.exportedName && binding.exportedName !== "default" && !symbols.includes(binding.exportedName)) {
        symbols.push(binding.exportedName);
      }
    }
  }
  return symbols;
}

export function findDefinitions(
  files: readonly SearchableFile[],
  options: {
    token: SymbolToken;
    currentPath: string;
    currentLine?: number | null;
    currentText?: string | null;
    maxResults?: number;
  },
): DefinitionResult {
  const { token, currentPath, currentLine = null, currentText = null, maxResults = 25 } = options;
  const knownPaths = new Set(files.map((f) => f.path));
  const filesByPath = new Map<string, string>();
  for (const f of files) {
    if (f.text !== null) filesByPath.set(f.path, f.text);
  }
  if (currentText !== null) filesByPath.set(currentPath, currentText);

  if (token.isImportPath) {
    const resolved = resolveImportPaths(token.name, currentPath, knownPaths);
    const targets: DefinitionTarget[] = resolved.map((p) => {
      const text = filesByPath.get(p) ?? "";
      const firstLine = text.slice(0, text.indexOf("\n") === -1 ? text.length : text.indexOf("\n")).trim();
      return { path: p, line: 1, column: 0, length: 0, kind: "module", preview: firstLine || p, score: 2000 };
    });
    return { targets, alreadyAtDefinition: false };
  }

  const sourceText = filesByPath.get(currentPath) ?? "";
  const imports = extractImports(sourceText, currentPath);

  const importedTargets = new Map<string, { symbol: string; isDefault: boolean }>();
  for (const binding of imports) {
    if (!token.isMemberAccess && binding.localName === token.name) {
      const resolved = resolveImportPaths(binding.specifier, currentPath, knownPaths);
      const targetSym = binding.isDefault ? token.name : (binding.exportedName ?? token.name);
      for (const p of resolved) {
        importedTargets.set(p, { symbol: targetSym, isDefault: binding.isDefault });
        for (const reexported of followBarrelReexport(targetSym, p, filesByPath, knownPaths)) {
          if (!importedTargets.has(reexported.path)) {
            importedTargets.set(reexported.path, { symbol: reexported.symbol, isDefault: false });
          }
        }
      }
    } else if (token.isMemberAccess && token.qualifier && binding.isNamespace && binding.localName === token.qualifier) {
      for (const p of resolveImportPaths(binding.specifier, currentPath, knownPaths)) {
        importedTargets.set(p, { symbol: token.name, isDefault: false });
      }
    }
  }

  const currentLang = defLang(currentPath);
  const currentIsTest = isTestPath(currentPath);
  const defaultEscaped = escapeRegExp(token.name);

  const candidates: DefinitionTarget[] = [];
  const seen = new Set<string>();
  let clickedWasDefinition = false;

  const scanFile = (filePath: string, text: string) => {
    const importInfo = importedTargets.get(filePath);
    const searchSymbol = importInfo?.symbol ?? token.name;
    const isDefaultImport = importInfo?.isDefault ?? false;

    const hasSymbol = text.includes(searchSymbol);
    const hasDefaultExport = isDefaultImport && text.includes("export default");
    if (!hasSymbol && !hasDefaultExport) return;

    const lang = defLang(filePath);
    const escaped = searchSymbol === token.name ? defaultEscaped : escapeRegExp(searchSymbol);
    const lines = splitSourceLines(text);
    const isSameFile = filePath === currentPath;
    const isImportedTarget = importInfo !== undefined;
    const isTest = isTestPath(filePath);
    const isVendored = isVendoredPath(filePath);
    const qualifierMatchesStem = token.qualifier
      ? fileStem(filePath).toLowerCase() === token.qualifier.toLowerCase()
      : false;

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const lineNumber = i + 1;
      let def = classifyLine(line, lineNumber, searchSymbol, escaped, lang);

      if (!def && isDefaultImport) {
        const trimmed = line.trim();
        if (trimmed.startsWith("export default ")) {
          const col = wholeWordColumn("default", line);
          def = { line: lineNumber, column: col === -1 ? 0 : col, kind: "function", exported: true, preview: trimmed };
        }
      }

      if (!def) continue;

      if (isSameFile && currentLine !== null && lineNumber === currentLine) {
        clickedWasDefinition = true;
        continue;
      }

      const key = `${filePath}:${lineNumber}`;
      if (seen.has(key)) continue;
      seen.add(key);

      let score = 0;
      if (isImportedTarget) score += 1000;
      if (isSameFile) {
        score += 500;
        if (currentLine !== null && lineNumber < currentLine) score += 30;
      }
      if (def.exported) score += 120;

      switch (def.kind) {
        case "type": score += 85; break;
        case "function": score += 80; break;
        case "method": score += token.isMemberAccess ? 110 : 70; break;
        case "enumCase": score += token.isMemberAccess ? 105 : 65; break;
        case "property": score += token.isMemberAccess ? 90 : 50; break;
        case "constant": score += token.isMemberAccess ? 85 : 55; break;
        case "variable": score += 25; break;
        case "module": score += 60; break;
      }

      if (token.qualifier) {
        if (qualifierMatchesStem) score += 200;
        if (enclosingTypeMatches(token.qualifier, lines, i)) score += 260;
      }

      if (lang === currentLang && lang !== "other") score += 100;
      score += directoryProximityScore(filePath, currentPath);

      if (isTest && !currentIsTest) score -= 90;
      if (isVendored) score -= 250;

      const targetLen = isDefaultImport && !line.includes(searchSymbol) ? "default".length : searchSymbol.length;
      candidates.push({
        path: filePath,
        line: def.line,
        column: def.column,
        length: targetLen,
        kind: def.kind,
        preview: def.preview.slice(0, 160),
        score,
      });
    }
  };

  const currentSource = filesByPath.get(currentPath);
  if (currentSource !== undefined) scanFile(currentPath, currentSource);

  for (const file of files) {
    if (file.path === currentPath || file.text === null) continue;
    scanFile(file.path, file.text);
  }

  candidates.sort((a, b) => {
    if (a.score !== b.score) return b.score - a.score;
    if (a.path !== b.path) return a.path.localeCompare(b.path);
    return a.line - b.line;
  });

  const targets = candidates.slice(0, maxResults);
  return {
    targets,
    alreadyAtDefinition: targets.length === 0 && clickedWasDefinition,
  };
}
