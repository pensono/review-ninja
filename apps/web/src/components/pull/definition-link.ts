import { useEffect, type RefObject } from "react";

import { symbolAt, type SymbolToken } from "@/lib/definition";
import type { DiffRow } from "@/lib/diff/model";

const HIGHLIGHT = "def-link";

export interface DefinitionClickRequest {
  token: SymbolToken;
  /** One-based line number in the head file (null for deleted lines). */
  line: number | null;
  rect: DOMRect;
}

interface ResolvedHover {
  row: number;
  line: number | null;
  token: SymbolToken;
  range: Range;
  rect: DOMRect;
}

function isDefinitionMod(event: { metaKey: boolean; ctrlKey: boolean }): boolean {
  if (typeof navigator !== "undefined" && /Mac|iPhone|iPad/.test(navigator.platform)) {
    return event.metaKey && !event.ctrlKey;
  }
  return event.ctrlKey || event.metaKey;
}

function isModKey(key: string): boolean {
  if (typeof navigator !== "undefined" && /Mac|iPhone|iPad/.test(navigator.platform)) {
    return key === "Meta";
  }
  return key === "Control" || key === "Meta";
}

function caretAtPoint(x: number, y: number): { node: Node; offset: number } | null {
  const doc = document as Document & {
    caretPositionFromPoint?: (x: number, y: number) => { offsetNode: Node; offset: number } | null;
    caretRangeFromPoint?: (x: number, y: number) => Range | null;
  };
  if (typeof doc.caretPositionFromPoint === "function") {
    const pos = doc.caretPositionFromPoint(x, y);
    if (pos) return { node: pos.offsetNode, offset: pos.offset };
  }
  if (typeof doc.caretRangeFromPoint === "function") {
    const range = doc.caretRangeFromPoint(x, y);
    if (range) return { node: range.startContainer, offset: range.startOffset };
  }
  return null;
}

function textNodesIn(code: Element): { node: Text; start: number }[] {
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
  return nodes;
}

function rangeForSpan(nodes: readonly { node: Text; start: number }[], start: number, end: number): Range | null {
  let from: [Text, number] | null = null;
  let to: [Text, number] | null = null;
  for (const { node, start: nodeStart } of nodes) {
    const nodeEnd = nodeStart + node.length;
    if (!from && nodeStart <= start && start < nodeEnd) from = [node, start - nodeStart];
    if (!to && nodeStart < end && end <= nodeEnd) to = [node, end - nodeStart];
    if (from && to) break;
  }
  if (!from || !to) return null;
  const range = new Range();
  range.setStart(...from);
  range.setEnd(...to);
  return range;
}

function resolveHover(
  container: HTMLElement,
  rows: readonly DiffRow[],
  clientX: number,
  clientY: number,
): ResolvedHover | null {
  const target = document.elementFromPoint(clientX, clientY);
  const code = target?.closest(".diff-code");
  if (!code || !container.contains(code)) return null;
  const cell = code.closest<HTMLElement>(".diff-cell[data-row]");
  if (!cell) return null;
  const rowIndex = Number(cell.dataset.row);
  const row = rows[rowIndex];
  if (!row) return null;

  const caret = caretAtPoint(clientX, clientY);
  if (!caret || !code.contains(caret.node)) return null;

  const nodes = textNodesIn(code);
  let totalOffset = -1;
  if (caret.node.nodeType === Node.TEXT_NODE) {
    const entry = nodes.find((n) => n.node === caret.node);
    if (!entry) return null;
    totalOffset = entry.start + caret.offset;
  } else {
    return null;
  }

  // Caret API snaps to the nearest character boundary; test the character to the left if boundary is right of cursor.
  let token = symbolAt(row.text, totalOffset);
  if (token) {
    const testRange = rangeForSpan(nodes, token.range[0], token.range[1]);
    if (testRange) {
      const rect = testRange.getBoundingClientRect();
      if (clientX >= rect.left - 2 && clientX <= rect.right + 2 && clientY >= rect.top - 2 && clientY <= rect.bottom + 2) {
        return { row: rowIndex, line: row.newLine, token, range: testRange, rect };
      }
    }
  }
  if (totalOffset > 0) {
    token = symbolAt(row.text, totalOffset - 1);
    if (token) {
      const testRange = rangeForSpan(nodes, token.range[0], token.range[1]);
      if (testRange) {
        const rect = testRange.getBoundingClientRect();
        if (clientX >= rect.left - 2 && clientX <= rect.right + 2 && clientY >= rect.top - 2 && clientY <= rect.bottom + 2) {
          return { row: rowIndex, line: row.newLine, token, range: testRange, rect };
        }
      }
    }
  }
  return null;
}

/**
 * Enables Command-hover (Ctrl-hover on non-Mac) underlining and Command-click Go to Definition
 * inside a diff scroller without mutating the code DOM or interfering with normal text selection.
 */
export function useDefinitionLink(
  container: RefObject<HTMLElement | null>,
  rows: readonly DiffRow[],
  onGoToDefinition: ((request: DefinitionClickRequest) => void) | undefined,
): void {
  useEffect(() => {
    const el = container.current;
    if (!el || !onGoToDefinition) return;

    let pointer: { x: number; y: number } | null = null;
    let modHeld = false;

    const clear = () => {
      if (typeof CSS !== "undefined" && CSS.highlights) CSS.highlights.delete(HIGHLIGHT);
      delete el.dataset.defHover;
    };

    const refresh = () => {
      if (!modHeld || !pointer) {
        clear();
        return;
      }
      const hit = resolveHover(el, rows, pointer.x, pointer.y);
      if (!hit) {
        clear();
        return;
      }
      if (typeof CSS !== "undefined" && CSS.highlights) {
        CSS.highlights.set(HIGHLIGHT, new Highlight(hit.range));
      }
      el.dataset.defHover = "true";
    };

    const onMouseMove = (event: MouseEvent) => {
      pointer = { x: event.clientX, y: event.clientY };
      modHeld = isDefinitionMod(event);
      refresh();
    };

    const onMouseLeave = () => {
      pointer = null;
      clear();
    };

    const onKeyDown = (event: KeyboardEvent) => {
      if (isModKey(event.key)) {
        modHeld = true;
        refresh();
      }
    };

    const onKeyUp = (event: KeyboardEvent) => {
      if (isModKey(event.key)) {
        modHeld = false;
        clear();
      }
    };

    const onBlur = () => {
      modHeld = false;
      clear();
    };

    const onMouseDown = (event: MouseEvent) => {
      if (event.button !== 0 || !isDefinitionMod(event)) return;
      const hit = resolveHover(el, rows, event.clientX, event.clientY);
      if (hit) {
        // Keep Cmd/Ctrl-click from starting a text selection.
        event.preventDefault();
      }
    };

    const onClick = (event: MouseEvent) => {
      if (event.button !== 0 || !isDefinitionMod(event)) return;
      const hit = resolveHover(el, rows, event.clientX, event.clientY);
      if (!hit) return;
      event.preventDefault();
      clear();
      onGoToDefinition({ token: hit.token, line: hit.line, rect: hit.rect });
    };

    el.addEventListener("mousemove", onMouseMove);
    el.addEventListener("mouseleave", onMouseLeave);
    el.addEventListener("mousedown", onMouseDown);
    el.addEventListener("click", onClick);
    window.addEventListener("keydown", onKeyDown);
    window.addEventListener("keyup", onKeyUp);
    window.addEventListener("blur", onBlur);

    return () => {
      clear();
      el.removeEventListener("mousemove", onMouseMove);
      el.removeEventListener("mouseleave", onMouseLeave);
      el.removeEventListener("mousedown", onMouseDown);
      el.removeEventListener("click", onClick);
      window.removeEventListener("keydown", onKeyDown);
      window.removeEventListener("keyup", onKeyUp);
      window.removeEventListener("blur", onBlur);
    };
  }, [container, rows, onGoToDefinition]);
}
