import { describe, expect, it } from "vitest";

import { findMermaidBlocks, hasMermaidMarkup, svgToDataUrl } from "./mermaid";

describe("hasMermaidMarkup", () => {
  it("matches case-insensitively when mermaid appears in html", () => {
    expect(hasMermaidMarkup('<div class="highlight highlight-source-mermaid"><pre>graph TD</pre></div>')).toBe(true);
    expect(hasMermaidMarkup('<pre lang="MERMAID"><code>graph TD</code></pre>')).toBe(true);
    expect(hasMermaidMarkup("<p>Plain comment without diagrams</p>")).toBe(false);
  });
});

describe("findMermaidBlocks", () => {
  // Minimal DOM mock implementing `querySelectorAll` / `contains` so tests run in node without jsdom.
  interface FakeEl {
    tag: string;
    classes: string[];
    lang?: string;
    textContent: string;
    parentElement: FakeEl | null;
    children: FakeEl[];
    contains(other: unknown): boolean;
  }

  function makeEl(
    tag: string,
    opts: { classes?: string[]; lang?: string; textContent?: string; children?: FakeEl[] } = {},
  ): FakeEl {
    const el: FakeEl = {
      tag,
      classes: opts.classes ?? [],
      lang: opts.lang,
      textContent: opts.textContent ?? "",
      parentElement: null,
      children: opts.children ?? [],
      contains(other: unknown): boolean {
        if (other === el) return true;
        return el.children.some((c) => c.contains(other));
      },
    };
    for (const child of el.children) {
      child.parentElement = el;
    }
    if (!opts.textContent && el.children.length > 0) {
      el.textContent = el.children.map((c) => c.textContent).join("");
    }
    return el;
  }

  function fakeRoot(elements: FakeEl[]): ParentNode {
    const all: FakeEl[] = [];
    const walk = (el: FakeEl) => {
      all.push(el);
      for (const child of el.children) walk(child);
    };
    for (const el of elements) walk(el);

    return {
      querySelectorAll(selector: string) {
        if (selector === "div.highlight-source-mermaid") {
          return all.filter((el) => el.tag === "div" && el.classes.includes("highlight-source-mermaid"));
        }
        if (selector === 'pre[lang="mermaid" i]') {
          return all.filter((el) => el.tag === "pre" && el.lang?.toLowerCase() === "mermaid");
        }
        if (selector === "pre > code.language-mermaid") {
          return all.filter(
            (el) =>
              el.tag === "code" &&
              el.classes.includes("language-mermaid") &&
              el.parentElement?.tag === "pre",
          );
        }
        return [];
      },
    } as unknown as ParentNode;
  }

  it("finds GitHub highlight-source-mermaid wrappers without double-matching inner pre", () => {
    const innerPre = makeEl("pre", { lang: "mermaid", textContent: "graph TD\n  A --> B" });
    const wrapper = makeEl("div", {
      classes: ["highlight", "highlight-source-mermaid"],
      children: [innerPre],
    });
    const matches = findMermaidBlocks(fakeRoot([wrapper]));
    expect(matches).toHaveLength(1);
    expect(matches[0].element).toBe(wrapper);
    expect(matches[0].source).toBe("graph TD\n  A --> B");
  });

  it("finds pre[lang=mermaid] blocks", () => {
    const pre = makeEl("pre", {
      lang: "mermaid",
      children: [makeEl("code", { textContent: "sequenceDiagram\n  A->>B: Hi" })],
    });
    const matches = findMermaidBlocks(fakeRoot([pre]));
    expect(matches).toHaveLength(1);
    expect(matches[0].element).toBe(pre);
    expect(matches[0].source).toBe("sequenceDiagram\n  A->>B: Hi");
  });

  it("finds pre > code.language-mermaid blocks and replaces the parent pre", () => {
    const code = makeEl("code", {
      classes: ["language-mermaid"],
      textContent: "pie\n  \"A\" : 1",
    });
    const pre = makeEl("pre", { children: [code] });
    const matches = findMermaidBlocks(fakeRoot([pre]));
    expect(matches).toHaveLength(1);
    expect(matches[0].element).toBe(pre);
    expect(matches[0].source).toBe('pie\n  "A" : 1');
  });

  it("ignores empty mermaid blocks and non-mermaid code blocks", () => {
    const empty = makeEl("pre", { lang: "mermaid", textContent: "   \n  " });
    const tsCode = makeEl("div", {
      classes: ["highlight", "highlight-source-ts"],
      children: [makeEl("pre", { textContent: "const mermaid = true;" })],
    });
    expect(findMermaidBlocks(fakeRoot([empty, tsCode]))).toHaveLength(0);
  });
});

describe("svgToDataUrl", () => {
  it("produces an encoded data:image/svg+xml URL", () => {
    const raw = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50"><rect width="100" height="50"/></svg>';
    const url = svgToDataUrl(raw);
    expect(url.startsWith("data:image/svg+xml;charset=utf-8,")).toBe(true);
    expect(decodeURIComponent(url.slice("data:image/svg+xml;charset=utf-8,".length))).toContain("<svg");
  });
});
