import { describe, expect, it } from "vitest";
import { clampDragPan, clampZoom, imagePointAt, MAX_ZOOM, MIN_ZOOM, steppedZoom, zoomAtPoint } from "@/lib/lightbox-zoom";

describe("lightbox-zoom", () => {
  const viewportSize = { width: 1400, height: 900 };

  it("keeps the exact image point under the cursor frozen across zoom steps anywhere in the viewport", () => {
    const anchors = [
      { x: 200, y: 150 },
      { x: 1150, y: 760 },
      { x: 920, y: 310 },
      { x: viewportSize.width / 2, y: viewportSize.height / 2 },
    ];

    for (const anchor of anchors) {
      let zoom = 1;
      let pan = { x: 0, y: 0 };
      const before = imagePointAt(anchor, zoom, pan, viewportSize);

      for (const targetZoom of [1.15, 1.5, 2, 3.25, 5]) {
        const next = zoomAtPoint({ currentZoom: zoom, targetZoom, pan, anchor, viewportSize });
        zoom = next.zoom;
        pan = next.pan;
        const after = imagePointAt(anchor, zoom, pan, viewportSize);
        expect(after.x).toBeCloseTo(before.x, 4);
        expect(after.y).toBeCloseTo(before.y, 4);
      }
    }
  });

  it("preserves the anchor across incremental pinch ticks and moving cursor between pinches", () => {
    let zoom = 1;
    let pan = { x: 0, y: 0 };

    const firstAnchor = { x: 1080, y: 690 };
    const firstPixel = imagePointAt(firstAnchor, zoom, pan, viewportSize);
    const tick1 = 2.5 ** (1 / 20);
    for (let i = 0; i < 20; i++) {
      const next = zoomAtPoint({ currentZoom: zoom, targetZoom: zoom * tick1, pan, anchor: firstAnchor, viewportSize });
      zoom = next.zoom;
      pan = next.pan;
      const current = imagePointAt(firstAnchor, zoom, pan, viewportSize);
      expect(current.x).toBeCloseTo(firstPixel.x, 4);
      expect(current.y).toBeCloseTo(firstPixel.y, 4);
    }

    const secondAnchor = { x: 340, y: 210 };
    const secondPixel = imagePointAt(secondAnchor, zoom, pan, viewportSize);
    const tick2 = (4.5 / 2.5) ** (1 / 15);
    for (let i = 0; i < 15; i++) {
      const next = zoomAtPoint({ currentZoom: zoom, targetZoom: zoom * tick2, pan, anchor: secondAnchor, viewportSize });
      zoom = next.zoom;
      pan = next.pan;
      const current = imagePointAt(secondAnchor, zoom, pan, viewportSize);
      expect(current.x).toBeCloseTo(secondPixel.x, 4);
      expect(current.y).toBeCloseTo(secondPixel.y, 4);
    }
  });

  it("scales existing pan proportionally when zooming around viewport center", () => {
    const result = zoomAtPoint({
      currentZoom: 2,
      targetZoom: 4,
      pan: { x: -200, y: 100 },
      anchor: { x: viewportSize.width / 2, y: viewportSize.height / 2 },
      viewportSize,
    });

    expect(result.zoom).toBe(4);
    expect(result.pan.x).toBeCloseTo(-400, 3);
    expect(result.pan.y).toBeCloseTo(200, 3);
  });

  it("recenters when zooming back out to fit", () => {
    const zoomed = zoomAtPoint({
      currentZoom: 1,
      targetZoom: 3,
      pan: { x: 0, y: 0 },
      anchor: { x: 1100, y: 700 },
      viewportSize,
    });
    const back = zoomAtPoint({
      currentZoom: zoomed.zoom,
      targetZoom: 1,
      pan: zoomed.pan,
      anchor: { x: 150, y: 120 },
      viewportSize,
    });

    expect(back).toEqual({ zoom: 1, pan: { x: 0, y: 0 } });
  });

  it("clamps drag pan while keeping at least a visible strip of the image inside the viewport", () => {
    const clamped = clampDragPan({ x: 5000, y: -5000 }, 2, { width: 600, height: 400 }, viewportSize);
    expect(clamped).toEqual({ x: 1220, y: -770 });
  });

  it("clamps zoom to MIN_ZOOM and MAX_ZOOM", () => {
    expect(clampZoom(0.1)).toBe(MIN_ZOOM);
    expect(clampZoom(10)).toBe(MAX_ZOOM);
  });

  it("steps zoom in clean 25% increments and snaps cleanly from pinch levels", () => {
    expect(steppedZoom(1.0, 1)).toBe(1.25);
    expect(steppedZoom(1.25, 1)).toBe(1.5);
    expect(steppedZoom(1.5, 1)).toBe(1.75);
    expect(steppedZoom(1.75, 1)).toBe(2.0);
    expect(steppedZoom(1.25, -1)).toBe(1.0);
    expect(steppedZoom(1.0, -1)).toBe(0.75);
    expect(steppedZoom(0.75, -1)).toBe(0.5);
    expect(steppedZoom(0.5, -1)).toBe(0.5);
    expect(steppedZoom(5.0, 1)).toBe(5.0);
    expect(steppedZoom(1.37, 1)).toBe(1.5);
    expect(steppedZoom(1.37, -1)).toBe(1.25);
    expect(steppedZoom(1.251, -1)).toBe(1.0);
    expect(steppedZoom(1.249, 1)).toBe(1.5);
  });
});
