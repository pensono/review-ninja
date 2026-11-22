/**
 * Tokens for one line as a flat list of `[length, style, length, style, …]`.
 * `style` indexes the response's `palette`. Lengths are in UTF-16 code units
 * and sum to the line's length.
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
  /** `[light, dark]` colour pairs referenced by the tokens. */
  palette: [light: string, dark: string][];
}
