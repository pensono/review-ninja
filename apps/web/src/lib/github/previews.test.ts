import { describe, expect, it } from "vitest";

import { previewPages } from "./previews";

const web = { name: "web", url: "https://web-git-feature-acme.vercel.app" };
const docs = { name: "docs", url: "https://docs-git-feature-acme.vercel.app" };

describe("previewPages", () => {
  it("offers each deployment, then the description's links into them", () => {
    const description = [
      "See [the new results page](https://web-git-feature-acme.vercel.app/results?id=4).",
      "Docs: https://docs-git-feature-acme.vercel.app/guide/start.",
      "Unrelated: https://example.com/page and https://other-git-feature-acme.vercel.app/x",
    ].join("\n");
    expect(previewPages([web, docs], description)).toEqual([
      { label: "web", url: web.url },
      { label: "docs", url: docs.url },
      { label: "the new results page", url: "https://web-git-feature-acme.vercel.app/results?id=4" },
      { label: "/guide/start", url: "https://docs-git-feature-acme.vercel.app/guide/start" },
    ]);
  });

  it("matches the deployments of single commits of the same project and team", () => {
    const pages = previewPages(
      [web],
      "Before: https://web-k2j3h4-acme.vercel.app/a\nOther team: https://web-k2j3h4-rival.vercel.app/b",
    );
    expect(pages.map((page) => page.url)).toEqual([web.url, "https://web-k2j3h4-acme.vercel.app/a"]);
  });

  it("lists a page once, however often it is linked", () => {
    const description = `<a href="https://web-git-feature-acme.vercel.app/">Home</a> and https://web-git-feature-acme.vercel.app/`;
    expect(previewPages([web], description)).toEqual([{ label: "web", url: web.url }]);
  });

  it("labels a link written as its own URL with its path", () => {
    const description = "[web-git-feature-acme.vercel.app/a/b](https://web-git-feature-acme.vercel.app/a/b)";
    expect(previewPages([web], description)[1].label).toBe("/a/b");
  });

  it("labels a link to a deployment's root with its domain", () => {
    expect(previewPages([web], "https://web-abc123-acme.vercel.app")[1]).toEqual({
      label: "web-abc123-acme.vercel.app",
      url: "https://web-abc123-acme.vercel.app/",
    });
  });

  it("offers nothing without a deployment", () => {
    expect(previewPages([], "https://web-git-feature-acme.vercel.app/x")).toEqual([]);
  });
});
