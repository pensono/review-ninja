import type { DiffSide } from "@/lib/github/types";

import type { ViewMode } from "./layout";

export interface FloatingPoint {
  x: number;
  y: number;
}

export interface FloatingWindowInput {
  id: string;
  /** Vertical center of the anchored code line in document coordinates, or null for whole-file / outdated threads. */
  anchorY: number | null;
  side: DiffSide;
  height: number;
  /** User drag offset relative to the window's natural anchor position, when moved manually. */
  dragOffset?: FloatingPoint | null;
}

/** Cubic Bezier curve from the anchored code line to the floating window's title bar. */
export interface FloatingConnector {
  anchor: FloatingPoint;
  target: FloatingPoint;
  control1: FloatingPoint;
  control2: FloatingPoint;
}

export interface FloatingWindowPlacement {
  id: string;
  x: number;
  y: number;
  width: number;
  height: number;
  defaultX: number;
  defaultY: number;
  isDragged: boolean;
  connector: FloatingConnector | null;
}

function clamp(value: number, lower: number, upper: number): number {
  return Math.min(Math.max(value, lower), Math.max(lower, upper));
}

export function floatingCardWidth(
  viewportWidth: number,
  mode: ViewMode,
  side: DiffSide,
  splitX: number,
  gutterWidth: number,
): number {
  const maxInViewport = Math.max(200, viewportWidth - 24);
  if (mode === "split") {
    // In split view, comments sit across the divider on the opposite half so the commented code stays unobstructed.
    const oppositeHalf = side === "RIGHT" ? splitX : Math.max(0, viewportWidth - splitX);
    const preferred = clamp(oppositeHalf - 28, 240, 380);
    return Math.min(preferred, maxInViewport);
  }
  const preferred = clamp(viewportWidth - gutterWidth - 44, 260, 400);
  return Math.min(preferred, maxInViewport);
}

/**
 * Computes non-overlapping default positions, dragged overrides, and anchor connector curves for floating comment
 * windows over a diff viewport.
 */
export function layoutFloatingWindows(params: {
  inputs: readonly FloatingWindowInput[];
  viewportWidth: number;
  mode: ViewMode;
  splitX: number;
  gutterWidth: number;
}): FloatingWindowPlacement[] {
  const { inputs, viewportWidth, mode, splitX, gutterWidth } = params;
  if (inputs.length === 0 || viewportWidth <= 0) return [];

  const rightMargin = 20;
  const dividerGap = 14;
  const topMargin = 8;
  const fileTop = 12;
  const headerCenterOffset = 13;
  const verticalGap = 12;

  const defaultRectX = (width: number, side: DiffSide, isFileLevel: boolean) => {
    const maxX = Math.max(8, viewportWidth - width - 8);
    if (mode === "split" && !isFileLevel) {
      if (side === "RIGHT") {
        // Add-side comments auto-place just left of the split divider on the remove side.
        return clamp(splitX - width - dividerGap, 8, maxX);
      }
      // Remove-side comments auto-place just right of the split divider on the add side.
      return clamp(splitX + dividerGap, 8, maxX);
    }
    return clamp(viewportWidth - width - rightMargin, 8, maxX);
  };

  let splitLanesSeparate = false;
  if (mode === "split") {
    const addSideW = floatingCardWidth(viewportWidth, "split", "RIGHT", splitX, gutterWidth);
    const delSideW = floatingCardWidth(viewportWidth, "split", "LEFT", splitX, gutterWidth);
    const addSideX = defaultRectX(addSideW, "RIGHT", false);
    const delSideX = defaultRectX(delSideW, "LEFT", false);
    splitLanesSeparate = addSideX + addSideW + 8 <= delSideX;
  }

  const indexed = inputs
    .map((input, originalIndex) => ({ input, originalIndex }))
    .sort((a, b) => {
      const la = a.input.anchorY ?? -1;
      const ra = b.input.anchorY ?? -1;
      if (la !== ra) return la - ra;
      return a.originalIndex - b.originalIndex;
    });

  const laneBottom: Record<DiffSide, number> = { LEFT: -Infinity, RIGHT: -Infinity };
  let sharedBottom = -Infinity;
  const results = new Array<FloatingWindowPlacement>(inputs.length);

  for (const { input, originalIndex } of indexed) {
    const isFileLevel = input.anchorY === null;
    const width = floatingCardWidth(
      viewportWidth,
      isFileLevel ? "unified" : mode,
      input.side,
      splitX,
      gutterWidth,
    );
    const defX = defaultRectX(width, input.side, isFileLevel);
    const naturalY = input.anchorY !== null ? Math.max(topMargin, input.anchorY - headerCenterOffset) : fileTop;

    let defY: number;
    if (input.dragOffset) {
      defY = naturalY;
    } else if (splitLanesSeparate && !isFileLevel) {
      defY = Math.max(naturalY, laneBottom[input.side] + verticalGap);
      laneBottom[input.side] = defY + input.height;
    } else {
      defY = Math.max(naturalY, sharedBottom + verticalGap);
      sharedBottom = defY + input.height;
      if (splitLanesSeparate) {
        laneBottom.LEFT = Math.max(laneBottom.LEFT, sharedBottom);
        laneBottom.RIGHT = Math.max(laneBottom.RIGHT, sharedBottom);
      }
    }

    let x: number;
    let y: number;
    let isDragged: boolean;
    if (input.dragOffset) {
      const maxX = Math.max(8, viewportWidth - width - 8);
      x = clamp(defX + input.dragOffset.x, 8, maxX);
      y = Math.max(topMargin, defY + input.dragOffset.y);
      isDragged = Math.abs(input.dragOffset.x) > 0.5 || Math.abs(input.dragOffset.y) > 0.5;
    } else {
      x = defX;
      y = defY;
      isDragged = false;
    }

    let connector: FloatingConnector | null = null;
    if (input.anchorY !== null) {
      const anchorY = input.anchorY;
      const headerY = y + headerCenterOffset;
      if (mode === "split" && input.side === "RIGHT" && x + width <= splitX + 4) {
        // Add-side window positioned on the remove side: connect right edge across divider to add side.
        const target = { x: x + width, y: headerY };
        const anchor = { x: splitX + 2, y: anchorY };
        const midX = (anchor.x + target.x) / 2;
        connector = {
          anchor,
          target,
          control1: { x: midX, y: anchor.y },
          control2: { x: midX, y: target.y },
        };
      } else if (mode === "split" && input.side === "LEFT" && x >= splitX - 4) {
        // Remove-side window positioned on the add side: connect left edge across divider to remove side.
        const target = { x, y: headerY };
        const anchor = { x: splitX - 2, y: anchorY };
        const midX = (anchor.x + target.x) / 2;
        connector = {
          anchor,
          target,
          control1: { x: midX, y: anchor.y },
          control2: { x: midX, y: target.y },
        };
      } else {
        const codeMinX = mode === "split" && input.side === "RIGHT" ? splitX + gutterWidth : gutterWidth;
        const codeMaxX = mode === "split" && input.side === "LEFT" ? splitX : viewportWidth;
        if (x >= codeMinX + 20) {
          const target = { x, y: headerY };
          const dy = Math.abs(headerY - anchorY);
          const lead = dy < 4 ? 22 : Math.min(44, Math.max(24, dy * 0.25));
          const anchor = { x: Math.max(codeMinX + 4, target.x - lead), y: anchorY };
          const midX = (anchor.x + target.x) / 2;
          connector = {
            anchor,
            target,
            control1: { x: midX, y: anchor.y },
            control2: { x: midX, y: target.y },
          };
        } else if (x + width <= codeMaxX - 20) {
          const target = { x: x + width, y: headerY };
          const anchor = { x: Math.min(codeMaxX - 8, target.x + 28), y: anchorY };
          const midX = (anchor.x + target.x) / 2;
          connector = {
            anchor,
            target,
            control1: { x: midX, y: anchor.y },
            control2: { x: midX, y: target.y },
          };
        } else {
          const anchorX = clamp(x + 24, codeMinX + 4, codeMaxX - 8);
          const targetY = anchorY < y ? y : anchorY > y + input.height ? y + input.height : anchorY;
          const anchor = { x: anchorX, y: anchorY };
          const target = { x: anchorX, y: targetY };
          const midY = (anchor.y + target.y) / 2;
          connector = {
            anchor,
            target,
            control1: { x: anchorX, y: midY },
            control2: { x: anchorX, y: midY },
          };
        }
      }
    }

    results[originalIndex] = {
      id: input.id,
      x,
      y,
      width,
      height: input.height,
      defaultX: defX,
      defaultY: defY,
      isDragged,
      connector,
    };
  }

  return results;
}
