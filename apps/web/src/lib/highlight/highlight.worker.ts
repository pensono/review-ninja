/// <reference lib="webworker" />

import { createHighlighterCore, type HighlighterCore } from "shiki/core";
import { createJavaScriptRegexEngine } from "shiki/engine/javascript";
import { bundledLanguages, bundledLanguagesAlias } from "shiki/langs";

import { languageCandidates } from "./language";
import type { HighlightRequest, HighlightResponse, LineTokens } from "./protocol";

/** Lines longer than this (minified code, data blobs) are left untokenized. */
const MAX_LINE_LENGTH = 2000;

let highlighterPromise: Promise<HighlighterCore> | null = null;

function getHighlighter(): Promise<HighlighterCore> {
  highlighterPromise ??= createHighlighterCore({
    themes: [import("shiki/themes/github-light.mjs"), import("shiki/themes/github-dark.mjs")],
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
  const empty: HighlightResponse = { id: request.id, results: null, palette: [] };
  const highlighter = await getHighlighter();
  const lang = await resolveLanguage(highlighter, request.path);
  if (!lang) return empty;

  const palette: [string, string][] = [];
  const styleIds = new Map<string, number>();
  const styleId = (light: string, dark: string) => {
    const key = `${light}|${dark}`;
    let id = styleIds.get(key);
    if (id === undefined) {
      id = palette.length;
      palette.push([light, dark]);
      styleIds.set(key, id);
    }
    return id;
  };

  const results = request.texts.map((text) => {
    const lines = highlighter.codeToTokensWithThemes(text, {
      lang,
      themes: { light: "github-light", dark: "github-dark" },
      tokenizeMaxLineLength: MAX_LINE_LENGTH,
    });
    return lines.map((line) => {
      const flat: LineTokens = [];
      for (const token of line) {
        flat.push(
          token.content.length,
          styleId(token.variants.light?.color ?? "", token.variants.dark?.color ?? ""),
        );
      }
      return flat;
    });
  });

  return { id: request.id, results, palette };
}

self.onmessage = async (event: MessageEvent<HighlightRequest>) => {
  let response: HighlightResponse;
  try {
    response = await handle(event.data);
  } catch (error) {
    // A grammar that fails to load or tokenize costs colour, not the diff.
    console.warn("Highlighting failed", error);
    response = { id: event.data.id, results: null, palette: [] };
  }
  self.postMessage(response);
};
