import { useEffect, useLayoutEffect, useState, type RefObject } from "react";

import type { DiffRow } from "@/lib/diff/model";

const HIGHLIGHT = "same-text";
/** Longer selections are rarely meant to be looked for. */
const MAX_LENGTH = 200;

/** Text selected within one line of code in `container`; null for none, or for only whitespace. */
function useSelectedCode(container: RefObject<HTMLElement | null>): string | null {
  const [text, setText] = useState<string | null>(null);
  useEffect(() => {
    const update = () => {
      const selection = document.getSelection();
      let next: string | null = null;
      if (selection && !selection.isCollapsed && selection.rangeCount === 1) {
        const common = selection.getRangeAt(0).commonAncestorContainer;
        const code = (common instanceof Element ? common : common.parentElement)?.closest(".diff-code");
        const value = selection.toString();
        if (code && container.current?.contains(code) && value.trim() !== "" && value.length <= MAX_LENGTH) {
          next = value;
        }
      }
      setText(next);
    };
    document.addEventListener("selectionchange", update);
    return () => document.removeEventListener("selectionchange", update);
  }, [container]);
  return text;
}

/** Ranges over the code of a line, by offsets into its text. The end-of-file note is not part of it. */
function rangesIn(code: Element, spans: readonly [number, number][]): Range[] {
  const nodes: { node: Text; start: number }[] = [];
  const walker = document.createTreeWalker(code, NodeFilter.SHOW_TEXT, {
    acceptNode: (node) =>
      node.parentElement?.closest(".no-eol") ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT,
  });
  let offset = 0;
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    nodes.push({ node: node as Text, start: offset });
    offset += node.textContent?.length ?? 0;
  }
  const at = (position: number, isEnd: boolean): [Text, number] | null => {
    for (const { node, start } of nodes) {
      const end = start + node.length;
      const inside = isEnd ? start < position && position <= end : start <= position && position < end;
      if (inside) return [node, position - start];
    }
    return null;
  };
  return spans.flatMap(([start, end]) => {
    const from = at(start, false);
    const to = at(end, true);
    if (!from || !to) return [];
    const range = new Range();
    range.setStart(...from);
    range.setEnd(...to);
    return [range];
  });
}

/**
 * Marks every other place the selected code appears in the lines on screen, as an editor does. The marks are
 * painted by the browser rather than added as elements: changing a line's elements would end a selection in it.
 */
export function useSameTextHighlight(container: RefObject<HTMLElement | null>, rows: readonly DiffRow[]): void {
  const text = useSelectedCode(container);

  // Runs after every render, since scrolling puts other lines on screen.
  useLayoutEffect(() => {
    if (typeof CSS === "undefined" || !CSS.highlights) return;
    if (!text || !container.current) {
      CSS.highlights.delete(HIGHLIGHT);
      return;
    }
    const ranges: Range[] = [];
    for (const cell of container.current.querySelectorAll<HTMLElement>(".diff-cell[data-row]")) {
      const line = rows[Number(cell.dataset.row)]?.text;
      const code = cell.querySelector(".diff-code");
      if (!line || !code) continue;
      const spans: [number, number][] = [];
      for (let at = line.indexOf(text); at !== -1; at = line.indexOf(text, at + text.length)) {
        spans.push([at, at + text.length]);
      }
      if (spans.length > 0) ranges.push(...rangesIn(code, spans));
    }
    CSS.highlights.set(HIGHLIGHT, new Highlight(...ranges));
  });

  useEffect(() => () => void (typeof CSS !== "undefined" && CSS.highlights?.delete(HIGHLIGHT)), []);
}
