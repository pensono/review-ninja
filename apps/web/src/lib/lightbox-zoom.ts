export const MIN_ZOOM = 0.5;
export const MAX_ZOOM = 5;
export const ZOOM_STEP = 0.25;

export interface Point {
  x: number;
  y: number;
}

export interface Size {
  width: number;
  height: number;
}

export function clampZoom(value: number): number {
  return Math.min(Math.max(value, MIN_ZOOM), MAX_ZOOM);
}

/** Snaps to the next or previous clean `ZOOM_STEP` increment (25% per step: 50%, 75%, 100%, 125%, 150%, ...). */
export function steppedZoom(currentZoom: number, direction: 1 | -1, step = ZOOM_STEP): number {
  if (step <= 0) return clampZoom(currentZoom);
  const epsilon = 0.005;
  if (direction > 0) {
    const nextIndex = Math.floor((currentZoom + epsilon) / step) + 1;
    return clampZoom(nextIndex * step);
  }
  const prevIndex = Math.ceil((currentZoom - epsilon) / step) - 1;
  return clampZoom(prevIndex * step);
}

/** Generous pan bounds for dragging/scrolling so the image moves freely while keeping a visible strip. */
export function clampDragPan(pan: Point, zoom: number, fitSize: Size, viewportSize: Size): Point {
  const displayW = fitSize.width * zoom;
  const displayH = fitSize.height * zoom;
  const keepVisibleW = Math.min(80, displayW / 2);
  const keepVisibleH = Math.min(80, displayH / 2);
  const limitX = Math.max((displayW + viewportSize.width) / 2 - keepVisibleW, 0);
  const limitY = Math.max((displayH + viewportSize.height) / 2 - keepVisibleH, 0);
  return {
    x: limitX === 0 ? 0 : Math.min(Math.max(pan.x, -limitX), limitX),
    y: limitY === 0 ? 0 : Math.min(Math.max(pan.y, -limitY), limitY),
  };
}

export function canPan(zoom: number, pan: Point): boolean {
  return zoom > 1.01 || Math.abs(pan.x) > 0.5 || Math.abs(pan.y) > 0.5;
}

/** Maps a viewport point into normalized image-center coordinates (`zoom == 1` units). */
export function imagePointAt(viewportPoint: Point, zoom: number, pan: Point, viewportSize: Size): Point {
  if (zoom <= 0) return { x: 0, y: 0 };
  return {
    x: (viewportPoint.x - viewportSize.width / 2 - pan.x) / zoom,
    y: (viewportPoint.y - viewportSize.height / 2 - pan.y) / zoom,
  };
}

/**
 * Updates `(zoom, pan)` so the part of the image under `anchor` stays strictly frozen at `anchor`
 * while everything else scales around it.
 *
 * Never clamps `pan` when zooming in, so the anchor point stays locked even for small images
 * or anchors near an edge. When zooming all the way back out to Fit (`<= 1`), recenters to `{ x: 0, y: 0 }`.
 */
export function zoomAtPoint(args: {
  currentZoom: number;
  targetZoom: number;
  pan: Point;
  anchor: Point;
  viewportSize: Size;
}): { zoom: number; pan: Point } {
  const nextZoom = clampZoom(args.targetZoom);
  if (args.currentZoom <= 0) {
    return { zoom: nextZoom, pan: args.pan };
  }
  if (nextZoom <= 1 && nextZoom < args.currentZoom) {
    return { zoom: nextZoom, pan: { x: 0, y: 0 } };
  }
  const ratio = nextZoom / args.currentZoom;
  const anchorX = args.anchor.x - args.viewportSize.width / 2;
  const anchorY = args.anchor.y - args.viewportSize.height / 2;
  const nextPan = {
    x: anchorX * (1 - ratio) + args.pan.x * ratio,
    y: anchorY * (1 - ratio) + args.pan.y * ratio,
  };
  return {
    zoom: nextZoom,
    pan: { x: nextPan.x || 0, y: nextPan.y || 0 },
  };
}
