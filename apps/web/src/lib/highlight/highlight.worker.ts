/// <reference lib="webworker" />

import { createHighlighterCore, type HighlighterCore, type ThemeRegistrationRaw } from "shiki/core";
import { createJavaScriptRegexEngine } from "shiki/engine/javascript";
import { bundledLanguages, bundledLanguagesAlias } from "shiki/langs";

import { languageCandidates } from "./language";
import {
  TOKEN_KINDS,
  type HighlightRequest,
  type HighlightResponse,
  type LineTokens,
  type TokenKind,
} from "./protocol";

/** Lines longer than this (minified code, data blobs) are left untokenized. */
const MAX_LINE_LENGTH = 2000;

/** The TextMate scopes of each kind of token. The most particular scope matching a token decides its kind. */
const SCOPES: Partial<Record<TokenKind, string[]>> = {
  plain: ["keyword.operator", "meta.template.expression", "meta.embedded"],
  comment: ["comment", "punctuation.definition.comment"],
  keyword: [
    "keyword",
    "storage",
    "variable.language",
    "keyword.operator.new",
    "keyword.operator.expression",
    "keyword.operator.word",
  ],
  string: ["string", "punctuation.definition.string"],
  number: ["constant.numeric", "constant.language", "constant.character", "support.constant"],
  function: ["entity.name.function", "support.function"],
  type: [
    "entity.name.type",
    "entity.name.class",
    "entity.other.inherited-class",
    "support.type",
    "support.class",
    "storage.type.primitive",
  ],
  variable: [
    "variable.other.property",
    "variable.other.object.property",
    "support.variable.property",
    "variable.other.normal",
    "punctuation.definition.variable",
  ],
  tag: ["entity.name.tag"],
  attribute: ["entity.other.attribute-name", "support.type.property-name"],
  inserted: ["markup.inserted"],
  deleted: ["markup.deleted"],
};

/** Each kind's index written as a colour, so the colour Shiki gives a token says its kind. */
const kindColor = (index: number) => `#${index.toString(16).padStart(6, "0")}`;

/** A theme colouring tokens by kind rather than for show; the chosen themes' colours are applied in CSS. */
const KIND_THEME: ThemeRegistrationRaw = {
  name: "review-ninja-kinds",
  type: "light",
  settings: [
    { settings: { foreground: kindColor(0), background: "#ffffff" } },
    ...TOKEN_KINDS.flatMap((kind, index) =>
      (SCOPES[kind] ?? []).map((scope) => ({ scope, settings: { foreground: kindColor(index) } })),
    ),
  ],
};

let highlighterPromise: Promise<HighlighterCore> | null = null;

function getHighlighter(): Promise<HighlighterCore> {
  highlighterPromise ??= createHighlighterCore({
    themes: [KIND_THEME],
    langs: [],
    // The JavaScript engine avoids shipping a WebAssembly regex runtime.
    // `forgiving` skips the few patterns it cannot translate instead of throwing.
    engine: createJavaScriptRegexEngine({ forgiving: true }),
  });
  return highlighterPromise;
}

const loaders: Record<string, (() => Promise<unknown>) | undefined> = {
  ...bundledLanguages,
  ...bundledLanguagesAlias,
};

/** Loads the first grammar available for the path and returns its id. */
async function resolveLanguage(highlighter: HighlighterCore, path: string): Promise<string | null> {
  for (const candidate of languageCandidates(path)) {
    const loader = loaders[candidate];
    if (!loader) continue;
    if (!highlighter.getLoadedLanguages().includes(candidate)) {
      await highlighter.loadLanguage(loader as Parameters<HighlighterCore["loadLanguage"]>[0]);
    }
    return candidate;
  }
  return null;
}

async function handle(request: HighlightRequest): Promise<HighlightResponse> {
  const highlighter = await getHighlighter();
  const lang = await resolveLanguage(highlighter, request.path);
  if (!lang) return { id: request.id, results: null };

  const results = request.texts.map((text) => {
    const lines = highlighter.codeToTokensBase(text, {
      lang,
      theme: KIND_THEME.name,
      tokenizeMaxLineLength: MAX_LINE_LENGTH,
    });
    return lines.map((line) => {
      const flat: LineTokens = [];
      for (const token of line) {
        const kind = token.color ? parseInt(token.color.slice(1), 16) : 0;
        flat.push(token.content.length, kind < TOKEN_KINDS.length ? kind : 0);
      }
      return flat;
    });
  });

  return { id: request.id, results };
}

self.onmessage = async (event: MessageEvent<HighlightRequest>) => {
  let response: HighlightResponse;
  try {
    response = await handle(event.data);
  } catch (error) {
    // A grammar that fails to load or tokenize costs colour, not the diff.
    console.warn("Highlighting failed", error);
    response = { id: event.data.id, results: null };
  }
  self.postMessage(response);
};
