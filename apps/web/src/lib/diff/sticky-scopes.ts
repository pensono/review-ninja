import type { DiffRow, FileDiff } from "./model";

/**
 * Which strategy decides the sticky lines, matching VS Code's `editor.stickyScroll.defaultModel`:
 * - `"outline"`: declarations, types, functions, methods, named objects, callbacks, sections (falls back to folding -> indentation).
 * - `"folding"`: all foldable structural blocks (including control flow & `#region` markers; falls back to indentation).
 * - `"indentation"`: purely indentation-based nested ranges (works for any file).
 */
export type StickyModel = "outline" | "folding" | "indentation";

/** One enclosing scope that can stick to the top of the code viewer while scrolling inside it. */
export interface StickyScope {
  /** Index in `FileDiff.rows` of the line shown in the sticky bar. */
  headerRow: number;
  /** Last row index (inclusive) belonging to this scope. */
  endRow: number;
  /** Nesting depth (0 = outermost). */
  depth: number;
}

/** Sticky scopes computed independently for each side of a diff. */
export interface StickyScopes {
  /** Scopes of the old (base) file (rows where `kind !== "add"`). */
  old: StickyScope[];
  /** Scopes of the new (head) file (rows where `kind !== "del"`). */
  new: StickyScope[];
}

/** Visual bounds of a diff row in the current layout. */
export interface StickyRowRect {
  top: number;
  bottom: number;
  /** Index of the `DisplayItem` showing (or folding) this row. */
  itemIndex: number;
  /** True when the row itself is currently hidden inside a collapsed fold. */
  folded: boolean;
}

/** Active sticky header lines at a given scroll offset. */
export interface StickyHeaderState {
  /** Ordered outer-to-inner sticky scopes to render (at most `maxLines`). */
  scopes: StickyScope[];
  /**
   * Vertical pixel offset in `(-rowHeight, 0]` for the innermost sticky line as its scope's bottom
   * scrolls up to push it out of view.
   */
  lastLineOffset: number;
}

export const DEFAULT_STICKY_MAX_LINES = 5;
export const MIN_STICKY_MAX_LINES = 1;
export const MAX_STICKY_MAX_LINES = 20;

export function clampStickyMaxLines(value: number): number {
  if (!Number.isFinite(value)) return DEFAULT_STICKY_MAX_LINES;
  return Math.min(MAX_STICKY_MAX_LINES, Math.max(MIN_STICKY_MAX_LINES, Math.round(value)));
}

type LanguageMode =
  | { kind: "brace"; lang: BraceLang }
  | { kind: "python" }
  | { kind: "ruby" }
  | { kind: "yaml" }
  | { kind: "json" }
  | { kind: "markdown" }
  | { kind: "css" }
  | { kind: "none" };

type BraceLang = "js" | "swift" | "rust" | "go" | "cstyle" | "shell" | "generic";

function extensionOf(path: string): string {
  const base = path.split("/").pop() ?? path;
  const dot = base.lastIndexOf(".");
  return dot > 0 ? base.slice(dot + 1).toLowerCase() : base.toLowerCase();
}

function languageMode(path: string): LanguageMode {
  const ext = extensionOf(path);
  switch (ext) {
    case "ts":
    case "tsx":
    case "js":
    case "jsx":
    case "mjs":
    case "cjs":
    case "mts":
    case "cts":
    case "vue":
    case "svelte":
      return { kind: "brace", lang: "js" };
    case "swift":
      return { kind: "brace", lang: "swift" };
    case "rs":
      return { kind: "brace", lang: "rust" };
    case "go":
      return { kind: "brace", lang: "go" };
    case "java":
    case "cs":
    case "c":
    case "h":
    case "cc":
    case "cpp":
    case "cxx":
    case "hpp":
    case "hh":
    case "m":
    case "mm":
    case "dart":
    case "groovy":
    case "gradle":
    case "php":
      return { kind: "brace", lang: "cstyle" };
    case "kt":
    case "kts":
    case "scala":
    case "zig":
    case "proto":
    case "graphql":
    case "gql":
    case "hcl":
    case "tf":
    case "sol":
      return { kind: "brace", lang: "generic" };
    case "sh":
    case "bash":
    case "zsh":
      return { kind: "brace", lang: "shell" };
    case "css":
    case "scss":
    case "less":
      return { kind: "css" };
    case "py":
    case "pyi":
    case "pyw":
      return { kind: "python" };
    case "rb":
    case "rake":
    case "gemspec":
    case "ex":
    case "exs":
    case "lua":
      return { kind: "ruby" };
    case "yml":
    case "yaml":
      return { kind: "yaml" };
    case "json":
    case "jsonc":
      return { kind: "json" };
    case "md":
    case "mdx":
    case "markdown":
      return { kind: "markdown" };
    default:
      return { kind: "none" };
  }
}

interface SideRow {
  index: number;
  text: string;
}

const stickyCache = new WeakMap<FileDiff, Map<string, StickyScopes>>();

/**
 * Computes enclosing sticky scopes for both sides of `diff`, following VS Code's fallback cascade
 * (`outline -> folding -> indentation`) and resetting cleanly across partial-diff gaps.
 * Memoized per `FileDiff` reference so revisiting a cached file is instant.
 */
export function computeStickyScopes(diff: FileDiff, path: string, model: StickyModel = "outline"): StickyScopes {
  if (diff.rows.length === 0) return { old: [], new: [] };

  const key = `${model}:${path}`;
  let byModel = stickyCache.get(diff);
  const hit = byModel?.get(key);
  if (hit) return hit;

  const mode = languageMode(path);
  const gaps = new Set(diff.gaps.map((g) => g.beforeRow));
  let result: StickyScopes;
  if (diff.changes.length === 0) {
    const rows: SideRow[] = diff.rows.map((row, index) => ({ index, text: row.text }));
    const scopes = scanSide(rows, gaps, mode, model);
    result = { old: scopes, new: scopes };
  } else {
    const oldRows: SideRow[] = [];
    const newRows: SideRow[] = [];
    diff.rows.forEach((row: DiffRow, index: number) => {
      if (row.kind !== "add") oldRows.push({ index, text: row.text });
      if (row.kind !== "del") newRows.push({ index, text: row.text });
    });
    result = {
      old: scanSide(oldRows, gaps, mode, model),
      new: scanSide(newRows, gaps, mode, model),
    };
  }
  if (!byModel) {
    byModel = new Map();
    stickyCache.set(diff, byModel);
  }
  byModel.set(key, result);
  return result;
}

function scanSide(rows: SideRow[], gaps: Set<number>, mode: LanguageMode, model: StickyModel): StickyScope[] {
  if (rows.length === 0) return [];
  const segments: SideRow[][] = [];
  let current: SideRow[] = [];
  let prevIndex = -1;
  for (const row of rows) {
    if (current.length > 0 && hasGapBetween(gaps, prevIndex, row.index)) {
      segments.push(current);
      current = [];
    }
    current.push(row);
    prevIndex = row.index;
  }
  if (current.length > 0) segments.push(current);

  const scopes: StickyScope[] = [];
  for (const segment of segments) {
    scopes.push(...scanSegment(segment, mode, model));
  }
  return normalizeScopes(scopes);
}

function scanSegment(segment: SideRow[], mode: LanguageMode, model: StickyModel): StickyScope[] {
  if (model === "indentation") {
    return scanIndentationSegment(segment);
  }
  if (model === "folding") {
    const folded = scanFoldingSegment(segment, mode);
    return folded.length > 0 ? folded : scanIndentationSegment(segment);
  }
  // Outline model with VS Code fallback cascade: outline -> folding -> indentation.
  if (mode.kind === "none") {
    const folded = scanFoldingSegment(segment, mode);
    return folded.length > 0 ? folded : scanIndentationSegment(segment);
  }
  switch (mode.kind) {
    case "brace":
      return scanBraceSegment(segment, mode.lang);
    case "css":
      return scanCssSegment(segment);
    case "python":
      return scanPythonSegment(segment);
    case "ruby":
      return scanRubySegment(segment);
    case "yaml":
      return scanYamlSegment(segment);
    case "json":
      return scanJsonSegment(segment);
    case "markdown":
      return scanMarkdownSegment(segment);
  }
}

function hasGapBetween(gaps: Set<number>, prevIndex: number, nextIndex: number): boolean {
  if (gaps.size === 0) return false;
  for (const gap of gaps) {
    if (gap > prevIndex && gap <= nextIndex) return true;
  }
  return false;
}

function normalizeScopes(raw: StickyScope[]): StickyScope[] {
  // Match VS Code: any multi-line scope (`endRow > headerRow`) is eligible to stick.
  const filtered = raw.filter((s) => s.endRow > s.headerRow);
  filtered.sort((a, b) => a.headerRow - b.headerRow || b.endRow - a.endRow);

  // Deduplicate identical headerRows (keep the widest scope) and recompute exact nesting depths.
  const unique: StickyScope[] = [];
  for (const s of filtered) {
    if (unique.length > 0 && unique[unique.length - 1].headerRow === s.headerRow) continue;
    unique.push(s);
  }
  const parents: StickyScope[] = [];
  return unique.map((s) => {
    while (parents.length > 0 && parents[parents.length - 1].endRow < s.headerRow) {
      parents.pop();
    }
    const depth = parents.length;
    const withDepth: StickyScope = { headerRow: s.headerRow, endRow: s.endRow, depth };
    parents.push(withDepth);
    return withDepth;
  });
}

// ---- Outline model: Brace-delimited languages ------------------------------

const CONTROL_KEYWORDS = new Set([
  "if",
  "else",
  "for",
  "foreach",
  "while",
  "do",
  "switch",
  "match",
  "when",
  "case",
  "default",
  "try",
  "catch",
  "finally",
  "guard",
  "repeat",
  "defer",
  "with",
  "return",
  "throw",
  "yield",
  "await",
  "break",
  "continue",
  "goto",
  "new",
  "delete",
  "typeof",
  "sizeof",
  "alignof",
  "decltype",
  "void",
  "using",
  "lock",
  "fixed",
  "synchronized",
  "super",
  "this",
  "assert",
  "require",
  "import",
  "export",
]);

const LEADING_ATTRS_RE = /^(?:(?:@\w+(?:\([^)]*\))?|#\[[^\]]*\]|template\s*<[^>]*>)\s+)*/;

const DECLARATION_KEYWORD_RE =
  /^(?:class|struct|enum|interface|protocol|actor|extension|trait|impl|namespace|module|mod|record|object|union|service|message|function|func|fn|fun|def|sub|init|deinit|subscript|constructor|@interface|@implementation|@protocol)\b/;

const TS_TYPE_OBJECT_RE = /^type\s+[A-Za-z_$][\w$]*(?:<[^>]*>)?\s*=/;

const SWIFT_COMPUTED_PROP_RE = /^var\s+[A-Za-z_][\w]*\s*:[^=]*$/;

const JS_VAR_DECL_RE = /^(?:const|let|var)\s+[A-Za-z_$][\w$]*\b/;

/** Object property in JS/TS whose value opens a block (`foo: {`, `"foo": {`, `foo: (...) => {`). */
const JS_OBJECT_PROP_RE = /^(?:[A-Za-z_$][\w$]*|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\[[^\]]+\])\s*:\s*(?:\{|(?:async\s+)?(?:\(|[A-Za-z_$][\w$]*\s*=>|function\b))/;

/** Call-expression callback in JS/TS (`useEffect(() => {`, `router.get("/x", (req, res) => {`, `describe("...", () => {`). */
const JS_CALL_CALLBACK_RE = /^(?:await\s+)?[A-Za-z_$][\w$.?]*\s*(?:<[^>]*>)?\s*\(/;

const SHELL_FUNC_RE = /^(?:function\s+[A-Za-z_][\w-]*|[A-Za-z_][\w-]*\s*\(\s*\))/;

const KEYWORDLESS_METHOD_RE =
  /^(?:(?:get|set|\*)\s+|(?:[\w:~<>*&[\]]+\s+){1,3})?([A-Za-z_$~][\w$]*)\s*(?:<[^>]*>)?\s*\(/;

interface SignatureMatch {
  /** Extra paren depth above the enclosing block when the body `{` sits inside a call (e.g. `useEffect(() => {`). */
  parenDelta: number;
  /** When true, `{` only opens the scope once `=>` or `function` has been seen. */
  requireArrowOrFunc?: boolean;
}

const MODIFIER_KEYWORDS = new Set([
  "export",
  "default",
  "public",
  "private",
  "protected",
  "internal",
  "fileprivate",
  "open",
  "package",
  "static",
  "final",
  "abstract",
  "override",
  "virtual",
  "inline",
  "extern",
  "async",
  "mutating",
  "nonmutating",
  "convenience",
  "required",
  "indirect",
  "readonly",
  "sealed",
  "partial",
  "unsafe",
  "constexpr",
  "synchronized",
  "native",
  "strictfp",
  "volatile",
  "declare",
  "nonisolated",
  "distributed",
  "consuming",
  "borrowing",
  "local",
  "friend",
  "explicit",
  "pub",
]);

const DECLARATION_KEYWORDS = new Set([
  "class",
  "struct",
  "enum",
  "interface",
  "protocol",
  "actor",
  "extension",
  "trait",
  "impl",
  "namespace",
  "module",
  "mod",
  "record",
  "object",
  "union",
  "service",
  "message",
  "function",
  "func",
  "fn",
  "fun",
  "def",
  "sub",
  "init",
  "deinit",
  "subscript",
  "constructor",
]);

function isIdentStart(c: number): boolean {
  return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95 || c === 36;
}

function isIdentContinue(c: number): boolean {
  return isIdentStart(c) || (c >= 48 && c <= 57);
}

function leadingIdent(text: string): [string, number] | null {
  if (text.length === 0 || !isIdentStart(text.charCodeAt(0))) return null;
  let i = 1;
  while (i < text.length && isIdentContinue(text.charCodeAt(i))) i++;
  return [text.slice(0, i), i];
}

function matchBraceSignature(codeLine: string, lang: BraceLang): SignatureMatch | null {
  const trimmed = codeLine.trim();
  if (!trimmed) return null;
  const firstCode = trimmed.charCodeAt(0);
  if (firstCode === 125 /* '}' */ || firstCode === 46 /* '.' */) return null;

  if (lang === "shell") {
    return SHELL_FUNC_RE.test(trimmed) ? { parenDelta: 0 } : null;
  }

  let rest = trimmed;
  if (firstCode === 64 /* '@' */ || firstCode === 35 /* '#' */ || rest.startsWith("template")) {
    rest = rest.replace(LEADING_ATTRS_RE, "");
  }
  while (true) {
    const ident = leadingIdent(rest);
    if (!ident || !MODIFIER_KEYWORDS.has(ident[0])) break;
    let next = ident[1];
    if (ident[0] === "pub" && rest.charCodeAt(next) === 40 /* '(' */) {
      const close = rest.indexOf(")", next + 1);
      if (close === -1) break;
      next = close + 1;
    }
    const wsStart = next;
    while (next < rest.length && (rest.charCodeAt(next) === 32 || rest.charCodeAt(next) === 9)) next++;
    if (next === wsStart) break;
    rest = rest.slice(next);
  }
  if (!rest) return null;

  if (rest.charCodeAt(0) === 64 /* '@' */ && DECLARATION_KEYWORD_RE.test(rest)) {
    return { parenDelta: 0 };
  }

  const firstIdent = leadingIdent(rest);
  const firstWord = firstIdent?.[0];
  if (firstWord && DECLARATION_KEYWORDS.has(firstWord)) {
    return { parenDelta: 0 };
  }

  if (lang === "js") {
    if (firstWord === "type" && TS_TYPE_OBJECT_RE.test(rest)) {
      return { parenDelta: 0 };
    }
    if ((firstWord === "const" || firstWord === "let" || firstWord === "var") && JS_VAR_DECL_RE.test(rest)) {
      const eq = rest.indexOf("=");
      if (eq !== -1) {
        const rhs = rest.slice(eq);
        const wrapped = /=\s*(?:React\.)?(?:memo|forwardRef|useCallback|useMemo|lazy)\s*\(/.test(rhs);
        if (wrapped) {
          return { parenDelta: 1, requireArrowOrFunc: true };
        }
        if (rhs.includes("=>") || /\bfunction\b/.test(rhs)) {
          return { parenDelta: 0, requireArrowOrFunc: true };
        }
        // Named object literal (`const CONFIG = { ... }`) matches VS Code's TS outline model.
        if (/=\s*\{/.test(rhs)) {
          return { parenDelta: 0 };
        }
        // Multi-line arrow function (`const foo = (\n  a: number,\n) => {`).
        if (/=\s*(?:async\s*)?\(/.test(rhs)) {
          return { parenDelta: 0, requireArrowOrFunc: true };
        }
      }
      return null;
    }
    // Named object properties with block/function values (`foo: { ... }`, `onClick: () => {`).
    const colon = rest.indexOf(":");
    if (colon !== -1 && JS_OBJECT_PROP_RE.test(rest)) {
      const rhs = rest.slice(colon + 1).trimStart();
      if (rhs.startsWith("{")) return { parenDelta: 0 };
      return { parenDelta: 0, requireArrowOrFunc: true };
    }
  }

  if (lang === "swift") {
    if (firstWord !== "var") return null;
    const beforeBrace = rest.split("{", 1)[0];
    if (SWIFT_COMPUTED_PROP_RE.test(beforeBrace)) {
      return { parenDelta: 0 };
    }
    return null;
  }

  if (lang === "js" || lang === "cstyle") {
    // Keyword-less methods (`render() {`, `async fetchData(...) {`, `int main(...) {`).
    const paren = rest.indexOf("(");
    if (paren !== -1) {
      if (firstWord && CONTROL_KEYWORDS.has(firstWord)) return null;
      const beforeParen = rest.slice(0, paren);
      if (!beforeParen.includes("=") && !beforeParen.includes(".") && !beforeParen.includes("?")) {
        const match = KEYWORDLESS_METHOD_RE.exec(rest);
        if (match && !CONTROL_KEYWORDS.has(match[1])) {
          // In JS/TS, a call with an inline arrow/function callback (`describe("...", () => {`, `useEffect(() => {`)
          // opens its body `{` inside the outer `(...)` (`parenDelta = 1`).
          if (lang === "js" && (rest.includes("=>") || /\bfunction\b/.test(rest))) {
            return { parenDelta: 1, requireArrowOrFunc: true };
          }
          return { parenDelta: 0 };
        }
      }
      // JS/TS member call callbacks (`router.get("/x", (req, res) => {`, `items.map((item) => {`).
      if (
        lang === "js" &&
        firstWord &&
        !beforeParen.includes("=") &&
        (rest.includes("=>") || /\bfunction\b/.test(rest)) &&
        JS_CALL_CALLBACK_RE.test(rest)
      ) {
        return { parenDelta: 1, requireArrowOrFunc: true };
      }
    }
  }

  return null;
}

interface BraceEvent {
  char: "{" | "}" | ";";
  parenDepth: number;
  bracketDepth: number;
}

interface LineScanState {
  blockCommentDepth: number;
  multilineQuote: '"""' | "`" | null;
  parenDepth: number;
  bracketDepth: number;
}

function scanCodeLine(
  text: string,
  lang: BraceLang,
  state: LineScanState,
): { code: string; events: BraceEvent[] } {
  const events: BraceEvent[] = [];
  let code = "";
  let i = 0;
  const n = text.length;
  const nestedComments = lang === "swift" || lang === "rust";
  const singleQuoteIsChar = lang === "rust" || lang === "go";
  const allowSingleQuoteString = lang !== "swift" && !singleQuoteIsChar;
  const allowBacktick = lang === "js" || lang === "go";
  const allowTripleDouble = lang === "swift";
  const hashComments = lang === "shell";

  while (i < n) {
    const ch = text[i];
    const next = i + 1 < n ? text[i + 1] : "";

    if (state.blockCommentDepth > 0) {
      if (nestedComments && ch === "/" && next === "*") {
        state.blockCommentDepth++;
        i += 2;
      } else if (ch === "*" && next === "/") {
        state.blockCommentDepth--;
        i += 2;
      } else {
        i++;
      }
      continue;
    }

    if (state.multilineQuote === '"""') {
      if (ch === "\\" && i + 1 < n) {
        i += 2;
      } else if (ch === '"' && text[i + 1] === '"' && text[i + 2] === '"') {
        state.multilineQuote = null;
        i += 3;
      } else {
        i++;
      }
      continue;
    }

    if (state.multilineQuote === "`") {
      if (lang === "js" && ch === "\\" && i + 1 < n) {
        i += 2;
      } else if (ch === "`") {
        state.multilineQuote = null;
        i++;
      } else {
        i++;
      }
      continue;
    }

    if (hashComments && ch === "#") break;
    if (!hashComments && ch === "/" && next === "/") break;
    if (!hashComments && ch === "/" && next === "*") {
      state.blockCommentDepth = 1;
      i += 2;
      continue;
    }

    if (allowTripleDouble && ch === '"' && text[i + 1] === '"' && text[i + 2] === '"') {
      state.multilineQuote = '"""';
      code += '""';
      i += 3;
      continue;
    }
    if (ch === '"') {
      code += '""';
      i++;
      while (i < n) {
        if (text[i] === "\\" && i + 1 < n) {
          i += 2;
        } else if (text[i] === '"') {
          i++;
          break;
        } else {
          i++;
        }
      }
      continue;
    }
    if (ch === "'") {
      if (singleQuoteIsChar) {
        if (i + 2 < n && text[i + 1] === "\\" && i + 3 < n && text[i + 3] === "'") {
          code += "''";
          i += 4;
          continue;
        }
        if (i + 2 < n && text[i + 1] !== "\\" && text[i + 2] === "'") {
          code += "''";
          i += 3;
          continue;
        }
      } else if (allowSingleQuoteString) {
        code += "''";
        i++;
        while (i < n) {
          if (text[i] === "\\" && i + 1 < n) {
            i += 2;
          } else if (text[i] === "'") {
            i++;
            break;
          } else {
            i++;
          }
        }
        continue;
      }
    }
    if (allowBacktick && ch === "`") {
      state.multilineQuote = "`";
      code += "``";
      i++;
      continue;
    }

    code += ch;
    if (ch === "(") {
      state.parenDepth++;
    } else if (ch === ")") {
      state.parenDepth = Math.max(0, state.parenDepth - 1);
    } else if (ch === "[") {
      state.bracketDepth++;
    } else if (ch === "]") {
      state.bracketDepth = Math.max(0, state.bracketDepth - 1);
    } else if (ch === "{" || ch === "}" || ch === ";") {
      events.push({
        char: ch,
        parenDepth: state.parenDepth,
        bracketDepth: state.bracketDepth,
      });
    }
    i++;
  }

  return { code, events };
}

function scanBraceSegment(rows: SideRow[], lang: BraceLang): StickyScope[] {
  const scopes: StickyScope[] = [];
  const state: LineScanState = { blockCommentDepth: 0, multilineQuote: null, parenDepth: 0, bracketDepth: 0 };
  const stack: Array<{ headerRow: number; openDepth: number }> = [];
  const blockParens: number[] = [0];
  const blockBrackets: number[] = [0];
  let braceDepth = 0;
  let pending: {
    headerRow: number;
    startBraceDepth: number;
    baseParen: number;
    targetParenDepth: number;
    targetBracketDepth: number;
    requireArrowOrFunc: boolean;
    sawArrowOrFunc: boolean;
    allowCallbackFallback: boolean;
    linesSeen: number;
  } | null = null;

  for (const row of rows) {
    const depthBefore = braceDepth;
    const parenBefore = state.parenDepth;
    const bracketBefore = state.bracketDepth;
    const baseParen = blockParens[blockParens.length - 1];
    const baseBracket = blockBrackets[blockBrackets.length - 1];
    const wasInMultiline = state.blockCommentDepth > 0 || state.multilineQuote !== null;
    const { code, events } = scanCodeLine(row.text, lang, state);

    if (!wasInMultiline && parenBefore === baseParen && bracketBefore === baseBracket) {
      const match = matchBraceSignature(code, lang);
      if (match) {
        pending = {
          headerRow: row.index,
          startBraceDepth: depthBefore,
          baseParen,
          targetParenDepth: baseParen + match.parenDelta,
          targetBracketDepth: baseBracket,
          requireArrowOrFunc: Boolean(match.requireArrowOrFunc),
          sawArrowOrFunc: false,
          allowCallbackFallback: lang === "js" && match.parenDelta === 0 && !match.requireArrowOrFunc,
          linesSeen: 0,
        };
      }
    }

    if (pending && !pending.sawArrowOrFunc) {
      if (code.includes("=>") || /\bfunction\b/.test(code)) {
        pending.sawArrowOrFunc = true;
      }
    }

    for (const ev of events) {
      if (ev.char === "{") {
        const depthAtOpen = braceDepth;
        braceDepth++;
        blockParens.push(ev.parenDepth);
        blockBrackets.push(ev.bracketDepth);
        if (pending && depthAtOpen === pending.startBraceDepth && ev.bracketDepth === pending.targetBracketDepth) {
          const directMatch =
            ev.parenDepth === pending.targetParenDepth && (!pending.requireArrowOrFunc || pending.sawArrowOrFunc);
          // Multi-line JS call callbacks such as `useEffect(\n  () => {` open `{` at `baseParen + 1`.
          const callbackMatch =
            pending.allowCallbackFallback &&
            pending.sawArrowOrFunc &&
            ev.parenDepth === pending.baseParen + 1;
          if (directMatch || callbackMatch) {
            stack.push({ headerRow: pending.headerRow, openDepth: braceDepth });
            pending = null;
          }
        }
      } else if (ev.char === "}") {
        while (stack.length > 0 && stack[stack.length - 1].openDepth >= braceDepth) {
          const closed = stack.pop()!;
          scopes.push({ headerRow: closed.headerRow, endRow: row.index, depth: stack.length });
        }
        if (braceDepth > 0) {
          braceDepth--;
          blockParens.pop();
          blockBrackets.pop();
        }
        if (pending && braceDepth < pending.startBraceDepth) {
          pending = null;
        }
      } else if (
        ev.char === ";" &&
        ev.parenDepth === blockParens[blockParens.length - 1] &&
        ev.bracketDepth === blockBrackets[blockBrackets.length - 1]
      ) {
        pending = null;
      }
    }

    if (pending) {
      pending.linesSeen++;
      if (pending.linesSeen > 30) pending = null;
    }
  }

  const lastRow = rows[rows.length - 1].index;
  while (stack.length > 0) {
    const closed = stack.pop()!;
    scopes.push({ headerRow: closed.headerRow, endRow: lastRow, depth: stack.length });
  }

  return scopes;
}

// ---- Outline model: CSS / Python / Ruby / YAML / JSON / Markdown -----------

function scanCssSegment(rows: SideRow[]): StickyScope[] {
  const scopes: StickyScope[] = [];
  const state: LineScanState = { blockCommentDepth: 0, multilineQuote: null, parenDepth: 0, bracketDepth: 0 };
  const stack: Array<{ headerRow: number; openDepth: number }> = [];
  let braceDepth = 0;
  let pendingHeader: number | null = null;

  for (const row of rows) {
    const wasInComment = state.blockCommentDepth > 0;
    const { code, events } = scanCodeLine(row.text, "cstyle", state);
    const trimmed = code.trim();

    if (!wasInComment && trimmed && !trimmed.startsWith("}") && pendingHeader === null) {
      if (!/^@(?:import|use|forward|charset|namespace)\b/.test(trimmed)) {
        if (trimmed.includes("{") || trimmed.endsWith(",")) {
          pendingHeader = row.index;
        }
      }
    }

    for (const ev of events) {
      if (ev.char === "{") {
        braceDepth++;
        stack.push({ headerRow: pendingHeader ?? row.index, openDepth: braceDepth });
        pendingHeader = null;
      } else if (ev.char === "}") {
        while (stack.length > 0 && stack[stack.length - 1].openDepth >= braceDepth) {
          const closed = stack.pop()!;
          scopes.push({ headerRow: closed.headerRow, endRow: row.index, depth: stack.length });
        }
        braceDepth = Math.max(0, braceDepth - 1);
        pendingHeader = null;
      } else if (ev.char === ";") {
        pendingHeader = null;
      }
    }
  }

  const lastRow = rows[rows.length - 1].index;
  while (stack.length > 0) {
    const closed = stack.pop()!;
    scopes.push({ headerRow: closed.headerRow, endRow: lastRow, depth: stack.length });
  }
  return scopes;
}

function indentOf(text: string): number {
  let indent = 0;
  for (const ch of text) {
    if (ch === " ") indent += 1;
    else if (ch === "\t") indent += 4 - (indent % 4);
    else break;
  }
  return indent;
}

function scanPythonSegment(rows: SideRow[]): StickyScope[] {
  const scopes: StickyScope[] = [];
  const stack: Array<{ headerRow: number; indent: number }> = [];
  let tripleQuote: '"""' | "'''" | null = null;
  let parenDepth = 0;
  let lastSignificant = rows[0].index;

  for (const row of rows) {
    const text = row.text;
    if (tripleQuote) {
      if (text.includes(tripleQuote)) tripleQuote = null;
      lastSignificant = row.index;
      continue;
    }

    const trimmed = text.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;

    if (parenDepth === 0) {
      const indent = indentOf(text);
      while (stack.length > 0 && indent <= stack[stack.length - 1].indent) {
        const closed = stack.pop()!;
        scopes.push({ headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.length });
      }

      if (/^(?:async\s+)?def\s+[A-Za-z_]\w*\s*\(|^class\s+[A-Za-z_]\w*/.test(trimmed)) {
        stack.push({ headerRow: row.index, indent });
      }
    }

    let i = 0;
    while (i < text.length) {
      const ch = text[i];
      if (ch === "#") break;
      if (text.startsWith('"""', i)) {
        const close = text.indexOf('"""', i + 3);
        if (close === -1) {
          tripleQuote = '"""';
          break;
        }
        i = close + 3;
        continue;
      }
      if (text.startsWith("'''", i)) {
        const close = text.indexOf("'''", i + 3);
        if (close === -1) {
          tripleQuote = "'''";
          break;
        }
        i = close + 3;
        continue;
      }
      if (ch === '"' || ch === "'") {
        const q = ch;
        i++;
        while (i < text.length) {
          if (text[i] === "\\" && i + 1 < text.length) i += 2;
          else if (text[i] === q) {
            i++;
            break;
          } else i++;
        }
        continue;
      }
      if (ch === "(" || ch === "[" || ch === "{") parenDepth++;
      else if (ch === ")" || ch === "]" || ch === "}") parenDepth = Math.max(0, parenDepth - 1);
      i++;
    }

    lastSignificant = row.index;
  }

  while (stack.length > 0) {
    const closed = stack.pop()!;
    scopes.push({ headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.length });
  }
  return scopes;
}

const RUBY_SIG_RE =
  /^(?:class|module|def|defp|defmodule|defmacro|local\s+function|function)\s+\S|^(?:describe|context|it)\s+/;

function scanRubySegment(rows: SideRow[]): StickyScope[] {
  const scopes: StickyScope[] = [];
  const stack: Array<{ headerRow: number; indent: number }> = [];
  let lastSignificant = rows[0].index;

  for (const row of rows) {
    const trimmed = row.text.trim();
    if (!trimmed || trimmed.startsWith("#") || trimmed.startsWith("--")) continue;

    const indent = indentOf(row.text);
    const isEnd = /^end\b/.test(trimmed);

    while (stack.length > 0 && indent <= stack[stack.length - 1].indent) {
      const closed = stack.pop()!;
      const endRow = isEnd && indent === closed.indent ? row.index : lastSignificant;
      scopes.push({ headerRow: closed.headerRow, endRow, depth: stack.length });
      if (isEnd && indent === closed.indent) break;
    }

    if (!isEnd && RUBY_SIG_RE.test(trimmed)) {
      stack.push({ headerRow: row.index, indent });
    }
    lastSignificant = row.index;
  }

  while (stack.length > 0) {
    const closed = stack.pop()!;
    scopes.push({ headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.length });
  }
  return scopes;
}

function scanYamlSegment(rows: SideRow[]): StickyScope[] {
  const scopes: StickyScope[] = [];
  const stack: Array<{ headerRow: number; indent: number }> = [];
  let blockScalarIndent: number | null = null;
  let lastSignificant = rows[0].index;

  for (const row of rows) {
    const trimmed = row.text.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;

    const indent = indentOf(row.text);
    if (blockScalarIndent !== null) {
      if (indent > blockScalarIndent) {
        lastSignificant = row.index;
        continue;
      }
      blockScalarIndent = null;
    }

    while (stack.length > 0 && indent <= stack[stack.length - 1].indent) {
      const closed = stack.pop()!;
      scopes.push({ headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.length });
    }

    if (/^(?:-\s+)?[^:#\s][^:#]*:\s*(?:[|>][-+]?\d*\s*)?(?:#.*)?$/.test(trimmed)) {
      if (/:\s*[|>][-+]?\d*\s*(?:#.*)?$/.test(trimmed)) {
        blockScalarIndent = indent;
      } else {
        stack.push({ headerRow: row.index, indent });
      }
    }
    lastSignificant = row.index;
  }

  while (stack.length > 0) {
    const closed = stack.pop()!;
    scopes.push({ headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.length });
  }
  return scopes;
}

function scanJsonSegment(rows: SideRow[]): StickyScope[] {
  const scopes: StickyScope[] = [];
  const state: LineScanState = { blockCommentDepth: 0, multilineQuote: null, parenDepth: 0, bracketDepth: 0 };
  const stack: Array<{ headerRow: number; openDepth: number }> = [];
  let depth = 0;

  for (const row of rows) {
    const trimmed = row.text.trim();
    const isKeyOpen = /^"(?:[^"\\]|\\.)*"\s*:\s*[{[]/.test(trimmed);
    const { code } = scanCodeLine(row.text, "js", state);

    for (const ch of code) {
      if (ch === "{" || ch === "[") {
        depth++;
        if (isKeyOpen) {
          stack.push({ headerRow: row.index, openDepth: depth });
        }
      } else if (ch === "}" || ch === "]") {
        while (stack.length > 0 && stack[stack.length - 1].openDepth >= depth) {
          const closed = stack.pop()!;
          scopes.push({ headerRow: closed.headerRow, endRow: row.index, depth: stack.length });
        }
        depth = Math.max(0, depth - 1);
      }
    }
  }

  const lastRow = rows[rows.length - 1].index;
  while (stack.length > 0) {
    const closed = stack.pop()!;
    scopes.push({ headerRow: closed.headerRow, endRow: lastRow, depth: stack.length });
  }
  return scopes;
}

function scanMarkdownSegment(rows: SideRow[]): StickyScope[] {
  const scopes: StickyScope[] = [];
  const stack: Array<{ headerRow: number; level: number }> = [];
  let fence: { char: string; length: number } | null = null;
  let lastRow = rows[0].index;

  for (const row of rows) {
    const trimmed = row.text.trimStart();
    const fenceMatch = /^(`{3,}|~{3,})/.exec(trimmed);
    if (fenceMatch) {
      const mark = fenceMatch[1];
      if (!fence) {
        fence = { char: mark[0], length: mark.length };
      } else if (mark[0] === fence.char && mark.length >= fence.length) {
        fence = null;
      }
      lastRow = row.index;
      continue;
    }

    if (!fence) {
      const heading = /^(#{1,6})\s+\S/.exec(trimmed);
      if (heading) {
        const level = heading[1].length;
        while (stack.length > 0 && stack[stack.length - 1].level >= level) {
          const closed = stack.pop()!;
          scopes.push({ headerRow: closed.headerRow, endRow: lastRow, depth: stack.length });
        }
        stack.push({ headerRow: row.index, level });
      }
    }
    lastRow = row.index;
  }

  while (stack.length > 0) {
    const closed = stack.pop()!;
    scopes.push({ headerRow: closed.headerRow, endRow: lastRow, depth: stack.length });
  }
  return scopes;
}

// ---- Folding model (VS Code `foldingProviderModel`) ------------------------

const REGION_START_RE = /^(?:\/\/\s*#?region\b|\/\*\s*#?region\b|#\s*region\b|--\s*#?region\b|<!--\s*#?region\b)/i;
const REGION_END_RE = /^(?:\/\/\s*#?endregion\b|\/\*\s*#?endregion\b|#\s*endregion\b|--\s*#?endregion\b|<!--\s*#?endregion\b)/i;

function scanRegionMarkers(rows: SideRow[]): StickyScope[] {
  const scopes: StickyScope[] = [];
  const stack: number[] = [];
  for (const row of rows) {
    const trimmed = row.text.trim();
    if (REGION_START_RE.test(trimmed)) {
      stack.push(row.index);
    } else if (REGION_END_RE.test(trimmed) && stack.length > 0) {
      const start = stack.pop()!;
      scopes.push({ headerRow: start, endRow: row.index, depth: stack.length });
    }
  }
  return scopes;
}

/**
 * Folding model: sticks all foldable structural regions (`{ ... }`, `[ ... ]`, `#region` markers,
 * indentation blocks for Python/YAML/Ruby, and Markdown sections), including control flow.
 */
function scanFoldingSegment(rows: SideRow[], mode: LanguageMode): StickyScope[] {
  const regions = scanRegionMarkers(rows);

  if (mode.kind === "markdown") return [...regions, ...scanMarkdownSegment(rows)];
  if (mode.kind === "python") return [...regions, ...scanPythonSegment(rows), ...scanIndentationSegment(rows)];
  if (mode.kind === "ruby") return [...regions, ...scanRubySegment(rows), ...scanIndentationSegment(rows)];
  if (mode.kind === "yaml") return [...regions, ...scanIndentationSegment(rows)];
  if (mode.kind === "json") return [...regions, ...scanJsonSegment(rows)];

  const lang: BraceLang = mode.kind === "brace" ? mode.lang : "cstyle";
  const scopes: StickyScope[] = [...regions];
  if (mode.kind === "brace") {
    scopes.push(...scanBraceSegment(rows, mode.lang));
  } else if (mode.kind === "css") {
    scopes.push(...scanCssSegment(rows));
  }

  const state: LineScanState = { blockCommentDepth: 0, multilineQuote: null, parenDepth: 0, bracketDepth: 0 };
  const stack: Array<{ headerRow: number; extraHeaderRow: number | null; kind: "{" | "[" }> = [];
  const parenStack: number[] = [];

  for (const row of rows) {
    const { code } = scanCodeLine(row.text, lang, state);
    let lineClosedParenStart: number | null = null;
    for (const ch of code) {
      if (ch === "(") {
        parenStack.push(row.index);
      } else if (ch === ")") {
        const opened = parenStack.pop();
        if (opened !== undefined && opened < row.index) {
          lineClosedParenStart = opened;
        }
      } else if (ch === ";") {
        lineClosedParenStart = null;
      } else if (ch === "{" || ch === "[") {
        const extraHeaderRow = ch === "{" ? lineClosedParenStart : null;
        lineClosedParenStart = null;
        stack.push({ headerRow: row.index, extraHeaderRow, kind: ch });
      } else if (ch === "}" || ch === "]") {
        lineClosedParenStart = null;
        const expected = ch === "}" ? "{" : "[";
        for (let k = stack.length - 1; k >= 0; k--) {
          if (stack[k].kind === expected) {
            const [closed] = stack.splice(k, 1);
            if (row.index > closed.headerRow) {
              if (closed.extraHeaderRow !== null && closed.extraHeaderRow < closed.headerRow) {
                scopes.push({ headerRow: closed.extraHeaderRow, endRow: row.index, depth: k });
              }
              scopes.push({ headerRow: closed.headerRow, endRow: row.index, depth: k });
            }
            break;
          }
        }
      }
    }
  }

  return scopes;
}

// ---- Indentation model (VS Code `indentationModel`) ------------------------

const CLOSING_LINE_RE = /^(?:[}\])]+[,;]?|end\b|fi\b|done\b|esac\b|<\/)/;

/**
 * Pure indentation-based scope model matching VS Code's `indentationModel`:
 * any non-blank, non-comment line followed by a more-indented line opens a sticky range
 * until indentation returns to or below that line's indentation.
 */
function scanIndentationSegment(rows: SideRow[]): StickyScope[] {
  const nonEmpty: Array<{ index: number; indent: number; trimmed: string }> = [];
  for (const row of rows) {
    const trimmed = row.text.trim();
    if (!trimmed) continue;
    nonEmpty.push({ index: row.index, indent: indentOf(row.text), trimmed });
  }
  if (nonEmpty.length < 2) return [];

  const scopes: StickyScope[] = [];
  const stack: Array<{ headerRow: number; indent: number }> = [];

  for (let i = 0; i < nonEmpty.length; i++) {
    const cur = nonEmpty[i];
    const isClosing = CLOSING_LINE_RE.test(cur.trimmed);
    const prevIndex = i > 0 ? nonEmpty[i - 1].index : cur.index;

    while (stack.length > 0 && cur.indent <= stack[stack.length - 1].indent) {
      const closed = stack.pop()!;
      const endRow = isClosing && cur.indent === closed.indent ? cur.index : prevIndex;
      if (endRow > closed.headerRow) {
        scopes.push({ headerRow: closed.headerRow, endRow, depth: stack.length });
      }
      if (isClosing && cur.indent === closed.indent) break;
    }

    const next = i + 1 < nonEmpty.length ? nonEmpty[i + 1] : null;
    if (next && next.indent > cur.indent && !isCommentOnly(cur.trimmed)) {
      stack.push({ headerRow: cur.index, indent: cur.indent });
    }
  }

  const lastIndex = nonEmpty[nonEmpty.length - 1].index;
  while (stack.length > 0) {
    const closed = stack.pop()!;
    if (lastIndex > closed.headerRow) {
      scopes.push({ headerRow: closed.headerRow, endRow: lastIndex, depth: stack.length });
    }
  }
  return scopes;
}

function isCommentOnly(trimmed: string): boolean {
  if (REGION_START_RE.test(trimmed)) return false;
  return (
    trimmed.startsWith("//") ||
    trimmed.startsWith("/*") ||
    trimmed.startsWith("*") ||
    trimmed.startsWith("#") ||
    trimmed.startsWith("--")
  );
}

// ---- Active sticky stack at a scroll offset --------------------------------

/**
 * Computes which scopes should stick to the top of the viewport at `scrollTop`, together with
 * the smooth push-up offset (in `(-rowHeight, 0]`) for the bottom-most sticky line.
 */
export function activeStickyHeader(
  scopes: readonly StickyScope[],
  scrollTop: number,
  rowHeight: number,
  rectForRow: (rowIndex: number) => StickyRowRect | null,
  maxLines: number = DEFAULT_STICKY_MAX_LINES,
): StickyHeaderState {
  if (scopes.length === 0 || scrollTop <= 0 || maxLines <= 0) {
    return { scopes: [], lastLineOffset: 0 };
  }

  const active: StickyScope[] = [];
  let lastEndBottom = Infinity;
  let closedEndRow = -1;

  for (const scope of scopes) {
    if (active.length >= maxLines) break;
    if (scope.endRow <= closedEndRow) continue;

    if (active.length > 0) {
      const parent = active[active.length - 1];
      if (scope.headerRow > parent.endRow) break;
      if (scope.headerRow <= parent.headerRow || scope.endRow > parent.endRow) continue;
    }

    const startRect = rectForRow(scope.headerRow);
    if (!startRect) continue;

    const slotY = scrollTop + active.length * rowHeight;
    if (startRect.top >= slotY) break;

    const endRect = rectForRow(scope.endRow);
    if (!endRect) continue;
    if (startRect.folded && endRect.folded && startRect.itemIndex === endRect.itemIndex) continue;
    if (endRect.bottom <= slotY) {
      if (scope.endRow > closedEndRow) closedEndRow = scope.endRow;
      continue;
    }

    active.push(scope);
    lastEndBottom = endRect.bottom;
  }

  if (active.length === 0) return { scopes: [], lastLineOffset: 0 };

  const stackBottom = scrollTop + active.length * rowHeight;
  const lastLineOffset = lastEndBottom < stackBottom ? Math.max(-rowHeight, lastEndBottom - stackBottom) : 0;
  return { scopes: active, lastLineOffset };
}
