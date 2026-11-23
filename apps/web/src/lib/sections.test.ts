import { describe, expect, it } from "vitest";

import { moveSection, orderSections } from "./sections";

describe("orderSections", () => {
  const ids = ["pinned", "recents", "high", "waiting", "mine"];

  it("keeps the given order when nothing has been arranged", () => {
    expect(orderSections([], ids)).toEqual(ids);
  });

  it("follows the arranged order and drops sections that are gone", () => {
    expect(orderSections(["mine", "gone", "pinned", "recents", "high", "waiting"], ids)).toEqual([
      "mine",
      "pinned",
      "recents",
      "high",
      "waiting",
    ]);
  });

  it("puts a new section after the one before it", () => {
    const withNew = ["pinned", "recents", "high", "new", "waiting", "mine"];
    expect(orderSections(["mine", "high", "waiting", "pinned", "recents"], withNew)).toEqual([
      "mine",
      "high",
      "new",
      "waiting",
      "pinned",
      "recents",
    ]);
    expect(orderSections(["recents"], ["pinned", "recents"])).toEqual(["pinned", "recents"]);
  });
});

describe("moveSection", () => {
  const order = ["a", "b", "c", "d"];

  it("swaps with a neighbor", () => {
    expect(moveSection(order, "b", -1)).toEqual(["b", "a", "c", "d"]);
    expect(moveSection(order, "b", 1)).toEqual(["a", "c", "b", "d"]);
  });

  it("is null at either end", () => {
    expect(moveSection(order, "a", -1)).toBeNull();
    expect(moveSection(order, "d", 1)).toBeNull();
    expect(moveSection(order, "z", 1)).toBeNull();
  });

  it("steps over hidden sections", () => {
    const shown = new Set(["a", "c", "d"]);
    expect(moveSection(order, "c", -1, shown)).toEqual(["c", "a", "b", "d"]);
    expect(moveSection(order, "a", 1, shown)).toEqual(["b", "c", "a", "d"]);
    expect(moveSection(["a", "b"], "a", 1, new Set(["a"]))).toBeNull();
  });
});
