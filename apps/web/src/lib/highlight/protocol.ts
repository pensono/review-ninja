import { SYNTAX_KINDS } from "@/lib/syntax-theme";

/** What a token is, by index: plain text first, then each syntax kind, then text a diff inserts or deletes. */
export const TOKEN_KINDS = ["plain", ...SYNTAX_KINDS, "inserted", "deleted"] as const;

export type TokenKind = (typeof TOKEN_KINDS)[number];

/**
 * Tokens for one line as a flat list of `[length, kind, length, kind, …]`.
 * `kind` indexes `TOKEN_KINDS`. Lengths are in UTF-16 code units and sum to
 * the line's length.
 */
export type LineTokens = number[];

export interface HighlightRequest {
  id: number;
  path: string;
  /** Each entry is a whole document to tokenize; lines are separated by `\n`. */
  texts: string[];
}

export interface HighlightResponse {
  id: number;
  /** One entry per requested text, or null if no grammar matched the path. */
  results: LineTokens[][] | null;
}
