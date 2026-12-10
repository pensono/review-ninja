import { describe, expect, it } from "vitest";

import { layoutFloatingWindows } from "./floating-layout";

describe("layoutFloatingWindows", () => {
  it("stacks nearby floating windows without overlapping and anchors connectors", () => {
    const placements = layoutFloatingWindows({
      inputs: [
        { id: "a", anchorY: 100, side: "RIGHT", height: 140 },
        { id: "b", anchorY: 120, side: "RIGHT", height: 120 },
      ],
      viewportWidth: 1000,
      mode: "unified",
      splitX: 500,
      gutterWidth: 116,
    });

    expect(placements).toHaveLength(2);
    expect(placements[0].y).toBe(87);
    expect(placements[1].y).toBeGreaterThanOrEqual(placements[0].y + placements[0].height + 12);
    expect(placements[0].connector?.anchor.y).toBe(100);
    expect(placements[1].connector?.anchor.y).toBe(120);
    expect(placements[1].connector?.target.y).toBe(placements[1].y + 13);
  });

  it("places split-view comments across the divider on the opposite pane", () => {
    const placements = layoutFloatingWindows({
      inputs: [
        { id: "left", anchorY: 100, side: "LEFT", height: 120 },
        { id: "right", anchorY: 100, side: "RIGHT", height: 120 },
      ],
      viewportWidth: 1200,
      mode: "split",
      splitX: 600,
      gutterWidth: 68,
    });

    const leftSide = placements.find((p) => p.id === "left")!;
    const rightSide = placements.find((p) => p.id === "right")!;

    expect(leftSide.y).toBe(87);
    expect(rightSide.y).toBe(87);
    // Add-side (RIGHT) comment autoplaces just left of the split divider on the remove side.
    expect(rightSide.x + rightSide.width).toBe(600 - 14);
    expect(rightSide.connector?.anchor.x).toBe(602);
    expect(rightSide.connector?.target.x).toBe(rightSide.x + rightSide.width);
    // Remove-side (LEFT) comment autoplaces just right of the split divider on the add side.
    expect(leftSide.x).toBe(600 + 14);
    expect(leftSide.connector?.anchor.x).toBe(598);
    expect(leftSide.connector?.target.x).toBe(leftSide.x);
  });

  it("applies drag offsets and clamps horizontally inside the viewport", () => {
    const placements = layoutFloatingWindows({
      inputs: [
        { id: "a", anchorY: 200, side: "RIGHT", height: 120, dragOffset: { x: -250, y: 35 } },
      ],
      viewportWidth: 1000,
      mode: "unified",
      splitX: 500,
      gutterWidth: 116,
    });

    expect(placements[0].isDragged).toBe(true);
    expect(placements[0].x).toBe(placements[0].defaultX - 250);
    expect(placements[0].y).toBe(placements[0].defaultY + 35);
  });
});
