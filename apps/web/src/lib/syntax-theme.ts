/** The kinds of code a syntax theme colours. Anything else is drawn in the text colour. */
export const SYNTAX_KINDS = [
  "comment",
  "keyword",
  "string",
  "number",
  "function",
  "type",
  "variable",
  "tag",
  "attribute",
] as const;

export type SyntaxKind = (typeof SYNTAX_KINDS)[number];

/** Colours for code, as `#rrggbb` by kind. */
export interface SyntaxTheme {
  id: string;
  name: string;
  /** Whether it is made for a dark background. */
  dark: boolean;
  colors: Partial<Record<SyntaxKind, string>>;
}

export const DEFAULT_LIGHT_THEME = "github-light";
export const DEFAULT_DARK_THEME = "github-dark";

/** Colours in the order of `SYNTAX_KINDS`; an empty one leaves that kind in the text colour. */
function preset(id: string, name: string, dark: boolean, colors: string[]): SyntaxTheme {
  return {
    id,
    name,
    dark,
    colors: Object.fromEntries(SYNTAX_KINDS.map((kind, i) => [kind, colors[i]]).filter(([, color]) => color)),
  };
}

export const PRESET_THEMES: readonly SyntaxTheme[] = [
  preset("github-light", "GitHub Light", false, [
    "#59636e", "#cf222e", "#0a3069", "#0550ae", "#8250df", "#953800", "#953800", "#116329", "#0550ae",
  ]),
  preset("github-dark", "GitHub Dark", true, [
    "#8b949e", "#ff7b72", "#a5d6ff", "#79c0ff", "#d2a8ff", "#ffa657", "#ffa657", "#7ee787", "#79c0ff",
  ]),
  preset("xcode-light", "Xcode Light", false, [
    "#5d6c79", "#9b2393", "#c41a16", "#1c00cf", "#326d74", "#3900a0", "#6c36a9", "#9b2393", "#815f03",
  ]),
  preset("xcode-dark", "Xcode Dark", true, [
    "#6c7986", "#fc5fa3", "#fc6a5d", "#d0bf69", "#67b7a4", "#d0a8ff", "#a167e6", "#fc5fa3", "#bf8555",
  ]),
  // VS Code's Light Modern and Dark Modern colour code as Light+ and Dark+ do.
  preset("vscode-light", "VS Code Light", false, [
    "#008000", "#0000ff", "#a31515", "#098658", "#795e26", "#267f99", "#001080", "#800000", "#e50000",
  ]),
  preset("vscode-dark", "VS Code Dark", true, [
    "#6a9955", "#569cd6", "#ce9178", "#b5cea8", "#dcdcaa", "#4ec9b0", "#9cdcfe", "#569cd6", "#9cdcfe",
  ]),
  preset("cursor-light", "Cursor Light", false, [
    "#777777", "#8e1921", "#7547d0", "#881551", "#c14c00", "#054991", "#054991", "#00723e", "#3d2270",
  ]),
  preset("cursor-dark", "Cursor Dark", true, [
    "#9d9d9d", "#ff9690", "#ad90ff", "#ffaccb", "#ff8750", "#accfff", "#accfff", "#73d697", "#ded6ff",
  ]),
  // Cursor's original dark colours, which Cursor Dark High Contrast keeps.
  preset("cursor-classic", "Cursor Classic", true, [
    "#b4b4b4", "#83d6c5", "#e394dc", "#ebc88d", "#efb080", "#87c3ff", "#aa9bf5", "#87c3ff", "#aaa0fa",
  ]),
  preset("solarized-light", "Solarized Light", false, [
    "#93a1a1", "#859900", "#2aa198", "#d33682", "#268bd2", "#b58900", "#cb4b16", "#268bd2", "#b58900",
  ]),
  preset("solarized-dark", "Solarized Dark", true, [
    "#586e75", "#859900", "#2aa198", "#d33682", "#268bd2", "#b58900", "#cb4b16", "#268bd2", "#b58900",
  ]),
  preset("one-light", "One Light", false, [
    "#a0a1a7", "#a626a4", "#50a14f", "#986801", "#4078f2", "#c18401", "#e45649", "#e45649", "#986801",
  ]),
  preset("one-dark", "One Dark", true, [
    "#7f848e", "#c678dd", "#98c379", "#d19a66", "#61afef", "#e5c07b", "#e06c75", "#e06c75", "#d19a66",
  ]),
  preset("dracula", "Dracula", true, [
    "#6272a4", "#ff79c6", "#f1fa8c", "#bd93f9", "#50fa7b", "#8be9fd", "#ffb86c", "#ff79c6", "#50fa7b",
  ]),
  preset("monokai", "Monokai", true, [
    "#88846f", "#f92672", "#e6db74", "#ae81ff", "#a6e22e", "#66d9ef", "#fd971f", "#f92672", "#a6e22e",
  ]),
  preset("nord", "Nord", true, [
    "#616e88", "#81a1c1", "#a3be8c", "#b48ead", "#88c0d0", "#8fbcbb", "", "#81a1c1", "#8fbcbb",
  ]),
];

/** The chosen theme for a mode among the presets and imported themes, or the mode's default if it is gone. */
export function chosenTheme(id: string, dark: boolean, imported: readonly SyntaxTheme[]): SyntaxTheme {
  const all = [...PRESET_THEMES, ...imported];
  const fallback = dark ? DEFAULT_DARK_THEME : DEFAULT_LIGHT_THEME;
  return all.find((theme) => theme.id === id) ?? all.find((theme) => theme.id === fallback)!;
}

/** CSS custom properties giving each kind's colour in one mode; kinds the theme leaves out take the text colour. */
export function themeVariables(theme: SyntaxTheme, mode: "light" | "dark"): Record<string, string> {
  return Object.fromEntries(
    SYNTAX_KINDS.map((kind) => [`--syn-${mode}-${kind}`, theme.colors[kind] ?? "currentColor"]),
  );
}

export const THEME_FILE_HELP =
  "The file is not a theme this app can read. Use a VS Code theme (.json), a TextMate theme (.tmTheme), " +
  "or an Xcode theme (.xccolortheme).";
export const NO_COLORS_HELP =
  "The theme has no colours for code. If it builds on another theme, import that theme instead.";

// Importing

type Plist = string | number | boolean | Plist[] | { [key: string]: Plist };
type Rule = { scope?: unknown; settings?: { foreground?: unknown; background?: unknown } };

/**
 * Reads a VS Code theme (JSON, comments allowed), a TextMate theme (.tmTheme), or an Xcode theme
 * (.xccolortheme). `fileName` names the theme when the file doesn't. Throws an `Error` saying what is wrong.
 */
export function importTheme(text: string, fileName: string, id = `imported-${crypto.randomUUID()}`): SyntaxTheme {
  const fallbackName = fileName.replace(/\.[^.]*$/, "");
  if (text.trimStart().startsWith("<")) {
    const plist = parsePlist(text);
    if (plist && typeof plist === "object" && !Array.isArray(plist)) {
      const xcode = plist.DVTSourceTextSyntaxColors;
      if (xcode && typeof xcode === "object" && !Array.isArray(xcode)) {
        const background = typeof plist.DVTSourceTextBackground === "string" ? plist.DVTSourceTextBackground : null;
        return fromXcode(xcode as Record<string, Plist>, background, fallbackName, id);
      }
      if (Array.isArray(plist.settings)) {
        const name = typeof plist.name === "string" ? plist.name : fallbackName;
        return fromTextMate(plist.settings as Rule[], name, null, {}, id);
      }
    }
    throw new Error(THEME_FILE_HELP);
  }
  let json: Record<string, unknown>;
  try {
    json = JSON.parse(withoutJSONComments(text));
  } catch {
    throw new Error(THEME_FILE_HELP);
  }
  if (!json || typeof json !== "object") throw new Error(THEME_FILE_HELP);
  const rules = json.tokenColors ?? json.settings;
  return fromTextMate(
    Array.isArray(rules) ? rules : [],
    typeof json.name === "string" ? json.name : fallbackName,
    typeof json.type === "string" ? json.type : null,
    json.colors && typeof json.colors === "object" ? (json.colors as Record<string, unknown>) : {},
    id,
  );
}

/** The scopes that stand for each kind, most telling first. */
const IMPORT_SCOPES: Record<SyntaxKind, string[]> = {
  comment: ["comment"],
  keyword: ["keyword.control", "keyword", "storage.type", "storage"],
  string: ["string"],
  number: ["constant.numeric", "constant.language", "constant"],
  function: ["entity.name.function", "support.function"],
  type: ["entity.name.type", "entity.name.class", "support.type", "support.class"],
  variable: ["variable.other.property", "variable.parameter", "variable"],
  tag: ["entity.name.tag"],
  attribute: ["entity.other.attribute-name"],
};

function fromTextMate(
  rules: Rule[],
  name: string,
  type: string | null,
  colors: Record<string, unknown>,
  id: string,
): SyntaxTheme {
  let foreground = hex(colors["editor.foreground"]);
  let background = hex(colors["editor.background"]);
  const byScope: { scope: string; color: string }[] = [];
  for (const rule of rules) {
    const settings = rule?.settings ?? {};
    const color = hex(settings.foreground, true);
    const scopes = Array.isArray(rule?.scope)
      ? rule.scope.filter((s): s is string => typeof s === "string")
      : typeof rule?.scope === "string"
        ? rule.scope.split(",")
        : [];
    if (scopes.length === 0) {
      // A rule without scopes holds the theme's own colours.
      foreground ??= hex(settings.foreground);
      background ??= hex(settings.background);
      continue;
    }
    if (!color) continue;
    for (const raw of scopes) {
      const scope = raw.trim();
      // Rules for scopes inside other scopes are too particular to stand for a whole kind.
      if (scope && !scope.includes(" ")) byScope.push({ scope, color });
    }
  }

  const lowered = type?.toLowerCase();
  const dark = lowered
    ? lowered.includes("dark") || lowered === "hc-black"
    : background
      ? isDark(background)
      : foreground
        ? !isDark(foreground)
        : false;
  const backdrop = background ?? (dark ? "#1e1e1e" : "#ffffff");

  const result: SyntaxTheme["colors"] = {};
  for (const kind of SYNTAX_KINDS) {
    for (const target of IMPORT_SCOPES[kind]) {
      // The rule naming the most of the scope wins, a later rule over an earlier one.
      let match: { scope: string; color: string } | null = null;
      for (const rule of byScope) {
        if (target !== rule.scope && !target.startsWith(`${rule.scope}.`)) continue;
        if (!match || rule.scope.length >= match.scope.length) match = rule;
      }
      if (match) {
        const color = over(match.color, backdrop);
        if (color !== foreground) result[kind] = color;
        break;
      }
    }
  }
  if (Object.keys(result).length === 0) throw new Error(NO_COLORS_HELP);
  return { id, name, dark, colors: result };
}

const XCODE_KEYS: Record<SyntaxKind, string[]> = {
  comment: ["xcode.syntax.comment"],
  keyword: ["xcode.syntax.keyword"],
  string: ["xcode.syntax.string"],
  number: ["xcode.syntax.number"],
  function: ["xcode.syntax.identifier.function", "xcode.syntax.identifier.function.system"],
  type: ["xcode.syntax.identifier.type", "xcode.syntax.identifier.class", "xcode.syntax.identifier.type.system"],
  variable: ["xcode.syntax.identifier.variable", "xcode.syntax.identifier.variable.system"],
  tag: ["xcode.syntax.keyword"],
  attribute: ["xcode.syntax.attribute"],
};

function fromXcode(colors: Record<string, Plist>, background: string | null, name: string, id: string): SyntaxTheme {
  const read = (key: string) => (typeof colors[key] === "string" ? xcodeHex(colors[key]) : null);
  const plain = read("xcode.syntax.plain");
  const result: SyntaxTheme["colors"] = {};
  for (const kind of SYNTAX_KINDS) {
    const color = XCODE_KEYS[kind].map(read).find((c) => c !== null);
    if (color && color !== plain) result[kind] = color;
  }
  if (Object.keys(result).length === 0) throw new Error(NO_COLORS_HELP);
  const backgroundHex = background ? xcodeHex(background) : null;
  const dark = backgroundHex ? isDark(backgroundHex) : plain ? !isDark(plain) : false;
  return { id, name, dark, colors: result };
}

// Colours

/** `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa` as `#rrggbb`, or as `#rrggbbaa` if see-through and `keepAlpha`. */
export function hex(value: unknown, keepAlpha = false): string | null {
  if (typeof value !== "string") return null;
  const match = /^#([0-9a-f]{3,8})$/i.exec(value.trim());
  if (!match) return null;
  let digits = match[1].toLowerCase();
  if (digits.length === 3 || digits.length === 4) digits = [...digits].map((d) => d + d).join("");
  if (digits.length !== 6 && digits.length !== 8) return null;
  return `#${keepAlpha && !digits.endsWith("ff") ? digits : digits.slice(0, 6)}`;
}

/** A colour from `hex` as it looks over an opaque `backdrop`. */
function over(color: string, backdrop: string): string {
  if (color.length !== 9) return color;
  const alpha = parseInt(color.slice(7), 16) / 255;
  const channel = (i: number) => {
    const [top, bottom] = [color, backdrop].map((c) => parseInt(c.slice(i, i + 2), 16));
    return Math.round(top * alpha + bottom * (1 - alpha))
      .toString(16)
      .padStart(2, "0");
  };
  return `#${channel(1)}${channel(3)}${channel(5)}`;
}

/** Xcode writes colours as red, green, blue and alpha from 0 to 1. */
function xcodeHex(text: string): string | null {
  const parts = text.split(" ").map(Number).filter((n) => !Number.isNaN(n));
  if (parts.length < 3) return null;
  const byte = (n: number) => Math.min(255, Math.max(0, Math.round(n * 255))).toString(16).padStart(2, "0");
  return `#${parts.slice(0, 3).map(byte).join("")}`;
}

function isDark(color: string): boolean {
  const value = parseInt(color.slice(1), 16);
  const [red, green, blue] = [(value >> 16) & 0xff, (value >> 8) & 0xff, value & 0xff].map((c) => c / 255);
  return 0.2126 * red + 0.7152 * green + 0.0722 * blue < 0.5;
}

// File formats

/** JSON with the comments and trailing commas VS Code allows in theme files removed. */
export function withoutJSONComments(text: string): string {
  const uncommented = outsideStrings(text, (at) => {
    if (text.startsWith("//", at)) {
      const end = text.indexOf("\n", at);
      return ["", end === -1 ? text.length : end];
    }
    if (text.startsWith("/*", at)) {
      const end = text.indexOf("*/", at + 2);
      return ["", end === -1 ? text.length : end + 2];
    }
    return null;
  });
  return outsideStrings(uncommented, (at) => {
    if (uncommented[at] !== ",") return null;
    const next = /\S/.exec(uncommented.slice(at + 1))?.[0];
    return next === "}" || next === "]" ? ["", at + 1] : null;
  });
}

/**
 * Copies JSON text, letting `replace` swap out text outside strings: given a position, it returns what to write
 * and where to carry on, or null to copy that character.
 */
function outsideStrings(text: string, replace: (at: number) => [string, number] | null): string {
  let output = "";
  let inString = false;
  let i = 0;
  while (i < text.length) {
    const character = text[i];
    if (inString) {
      if (character === "\\") {
        output += text.slice(i, i + 2);
        i += 2;
        continue;
      }
      if (character === '"') inString = false;
      output += character;
      i++;
    } else if (character === '"') {
      inString = true;
      output += character;
      i++;
    } else {
      const replaced = replace(i);
      if (replaced) {
        output += replaced[0];
        i = replaced[1];
      } else {
        output += character;
        i++;
      }
    }
  }
  return output;
}

function decodeXML(text: string): string {
  return text
    .replace(/&#x([0-9a-f]+);/gi, (_, code) => String.fromCodePoint(parseInt(code, 16)))
    .replace(/&#(\d+);/g, (_, code) => String.fromCodePoint(Number(code)))
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, "&");
}

/** The value in an XML property list, or null if it isn't one. */
export function parsePlist(text: string): Plist | null {
  const element = /<(\/?)(dict|array|key|string|integer|real|true|false|date|data)(\/?)>/.source;
  const tokens = [...text.matchAll(new RegExp(`${element}|<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>|([^<]+)`, "g"))];
  let i = 0;
  const textUntilClose = (tag: string): string => {
    let value = "";
    for (; i < tokens.length; i++) {
      const [, close, name, , cdata, chars] = tokens[i];
      if (close && name === tag) {
        i++;
        return value;
      }
      value += cdata ?? (chars !== undefined ? decodeXML(chars) : "");
    }
    throw new Error("unclosed");
  };
  const value = (): Plist => {
    while (i < tokens.length && tokens[i][2] === undefined) i++;
    const [, close, name, selfClosing] = tokens[i++] ?? [];
    if (!name || close) throw new Error("unexpected");
    if (name === "true" || name === "false") {
      if (!selfClosing) textUntilClose(name);
      return name === "true";
    }
    if (selfClosing) return name === "dict" ? {} : name === "array" ? [] : "";
    if (name === "dict") {
      const dict: Record<string, Plist> = {};
      for (;;) {
        while (i < tokens.length && tokens[i][2] === undefined) i++;
        const token = tokens[i];
        if (!token) throw new Error("unclosed");
        if (token[1] && token[2] === "dict") {
          i++;
          return dict;
        }
        if (token[2] !== "key") throw new Error("expected key");
        i++;
        const key = textUntilClose("key");
        dict[key] = value();
      }
    }
    if (name === "array") {
      const array: Plist[] = [];
      for (;;) {
        while (i < tokens.length && tokens[i][2] === undefined) i++;
        const token = tokens[i];
        if (!token) throw new Error("unclosed");
        if (token[1] && token[2] === "array") {
          i++;
          return array;
        }
        array.push(value());
      }
    }
    const content = textUntilClose(name);
    return name === "integer" || name === "real" ? Number(content) : content;
  };
  try {
    return value();
  } catch {
    return null;
  }
}
