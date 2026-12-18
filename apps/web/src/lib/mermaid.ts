import type { MermaidConfig } from "mermaid";

const MERMAID_HINT = /mermaid/i;

const CACHE_LIMIT = 100;
const dataUrlCache = new Map<string, string>();
let renderQueue: Promise<void> = Promise.resolve();
let renderCounter = 0;

function cacheKey(source: string, dark: boolean): string {
  return `${dark ? "d" : "l"}\0${source}`;
}

export function getCachedMermaidDataUrl(source: string, dark: boolean): string | undefined {
  const key = cacheKey(source, dark);
  const hit = dataUrlCache.get(key);
  if (hit !== undefined) {
    // Refresh insertion order for LRU eviction.
    dataUrlCache.delete(key);
    dataUrlCache.set(key, hit);
  }
  return hit;
}

function setCachedMermaidDataUrl(source: string, dark: boolean, dataUrl: string): void {
  const key = cacheKey(source, dark);
  dataUrlCache.delete(key);
  dataUrlCache.set(key, dataUrl);
  if (dataUrlCache.size > CACHE_LIMIT) {
    const oldest = dataUrlCache.keys().next().value;
    if (oldest !== undefined) dataUrlCache.delete(oldest);
  }
}

/**
 * Normalizes a Mermaid SVG string into a standalone XML `data:image/svg+xml` URL
 * so it can render in a standard `<img>` element (supporting native image selection and copy).
 */
export function svgToDataUrl(rawSvg: string): string {
  if (typeof document === "undefined" || typeof XMLSerializer === "undefined") {
    return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(rawSvg)}`;
  }

  const container = document.createElement("div");
  container.innerHTML = rawSvg;
  const svg = container.querySelector("svg");
  if (!svg) {
    return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(rawSvg)}`;
  }

  svg.setAttribute("xmlns", "http://www.w3.org/2000/svg");
  if (!svg.getAttribute("xmlns:xlink")) {
    svg.setAttribute("xmlns:xlink", "http://www.w3.org/1999/xlink");
  }

  const vb = svg
    .getAttribute("viewBox")
    ?.trim()
    .split(/[\s,]+/)
    .map(Number);
  if (vb && vb.length === 4 && vb[2] > 0 && vb[3] > 0) {
    svg.setAttribute("width", String(Math.ceil(vb[2])));
    svg.setAttribute("height", String(Math.ceil(vb[3])));
    svg.style.removeProperty("max-width");
  }

  const xml = new XMLSerializer().serializeToString(svg);
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(xml)}`;
}

export function hasMermaidMarkup(html: string): boolean {
  return MERMAID_HINT.test(html);
}

export interface MermaidBlockMatch {
  element: Element;
  source: string;
}

/**
 * Finds rendered Mermaid code blocks in GitHub's `bodyHTML` (or standard GFM HTML):
 * - `<section class="js-render-needs-enrichment" data-type="mermaid">...</section>`
 * - `<div class="highlight highlight-source-mermaid"><pre>...</pre></div>`
 * - `<pre lang="mermaid"><code>...</code></pre>`
 * - `<pre><code class="language-mermaid">...</code></pre>`
 */
export function findMermaidBlocks(root: ParentNode): MermaidBlockMatch[] {
  const seen = new Set<Element>();
  const matches: MermaidBlockMatch[] = [];

  const add = (element: Element, explicitSource?: string) => {
    // Avoid matching a nested `<pre>` when its wrapping container was already matched.
    for (const existing of seen) {
      if (existing === element || existing.contains(element)) return;
    }
    const source = (explicitSource ?? element.textContent ?? "").trim();
    if (!source) return;
    seen.add(element);
    matches.push({ element, source });
  };

  for (const el of root.querySelectorAll('section.js-render-needs-enrichment[data-type="mermaid"]')) {
    const pre = el.querySelector('pre[lang="mermaid" i], pre');
    const target = el.querySelector(".js-render-enrichment-target");
    const source = pre?.textContent ?? target?.getAttribute("data-plain") ?? "";
    add(el, source);
  }
  for (const el of root.querySelectorAll("div.highlight-source-mermaid")) {
    add(el);
  }
  for (const el of root.querySelectorAll('pre[lang="mermaid" i]')) {
    add(el);
  }
  for (const code of root.querySelectorAll("pre > code.language-mermaid")) {
    if (code.parentElement) add(code.parentElement);
  }

  return matches;
}

function mermaidConfig(dark: boolean): MermaidConfig {
  const fontFamily =
    "-apple-system, BlinkMacSystemFont, 'SF Pro Text', system-ui, sans-serif";

  return {
    startOnLoad: false,
    securityLevel: "strict",
    suppressErrorRendering: true,
    theme: "base",
    fontFamily,
    themeVariables: dark
      ? {
          darkMode: true,
          background: "#212124",
          primaryColor: "#2c2c30",
          primaryTextColor: "#f2f2f4",
          primaryBorderColor: "#4c4c54",
          secondaryColor: "#27272b",
          secondaryTextColor: "#f2f2f4",
          secondaryBorderColor: "#44444c",
          tertiaryColor: "#1c1c1f",
          tertiaryTextColor: "#f2f2f4",
          tertiaryBorderColor: "#3e3e46",
          lineColor: "#a4a4ad",
          textColor: "#f2f2f4",
          mainBkg: "#2c2c30",
          nodeBorder: "#4c4c54",
          clusterBkg: "#27272b",
          clusterBorder: "#44444c",
          titleColor: "#f2f2f4",
          edgeLabelBackground: "#212124",
          actorBkg: "#2c2c30",
          actorBorder: "#4c4c54",
          actorTextColor: "#f2f2f4",
          actorLineColor: "#6c6c75",
          signalColor: "#a4a4ad",
          signalTextColor: "#f2f2f4",
          labelBoxBkgColor: "#27272b",
          labelBoxBorderColor: "#44444c",
          labelTextColor: "#f2f2f4",
          noteBkgColor: "#2f2a1d",
          noteBorderColor: "#66562a",
          noteTextColor: "#f2f2f4",
          activationBkgColor: "#343b48",
          activationBorderColor: "#4c9aff",
          fontFamily,
          fontSize: "13px",
        }
      : {
          darkMode: false,
          background: "#f7f7f8",
          primaryColor: "#ffffff",
          primaryTextColor: "#1d1d1f",
          primaryBorderColor: "#c8c8d0",
          secondaryColor: "#efeff1",
          secondaryTextColor: "#1d1d1f",
          secondaryBorderColor: "#d0d0d8",
          tertiaryColor: "#f7f7f8",
          tertiaryTextColor: "#1d1d1f",
          tertiaryBorderColor: "#d6d6de",
          lineColor: "#62626a",
          textColor: "#1d1d1f",
          mainBkg: "#ffffff",
          nodeBorder: "#c8c8d0",
          clusterBkg: "#efeff1",
          clusterBorder: "#d0d0d8",
          titleColor: "#1d1d1f",
          edgeLabelBackground: "#f7f7f8",
          actorBkg: "#ffffff",
          actorBorder: "#c8c8d0",
          actorTextColor: "#1d1d1f",
          actorLineColor: "#9a9aa2",
          signalColor: "#62626a",
          signalTextColor: "#1d1d1f",
          labelBoxBkgColor: "#efeff1",
          labelBoxBorderColor: "#d0d0d8",
          labelTextColor: "#1d1d1f",
          noteBkgColor: "#fff8c5",
          noteBorderColor: "#d4a72c",
          noteTextColor: "#1d1d1f",
          activationBkgColor: "#e8f1ff",
          activationBorderColor: "#0a6cff",
          fontFamily,
          fontSize: "13px",
        },
  };
}

let mermaidModule: Promise<typeof import("mermaid")> | null = null;

function loadMermaid(): Promise<typeof import("mermaid")> {
  if (!mermaidModule) {
    mermaidModule = import("mermaid");
  }
  return mermaidModule;
}

/**
 * Renders Mermaid source to a standalone `data:image/svg+xml` URL using Mermaid's strict security mode.
 * Calls are serialized because Mermaid stores theme configuration globally.
 */
export function renderMermaidDataUrl(source: string, dark: boolean): Promise<string> {
  const cached = getCachedMermaidDataUrl(source, dark);
  if (cached !== undefined) return Promise.resolve(cached);

  const task = renderQueue.then(async () => {
    const hit = getCachedMermaidDataUrl(source, dark);
    if (hit !== undefined) return hit;

    const { default: mermaid } = await loadMermaid();
    mermaid.initialize(mermaidConfig(dark));

    const id = `rn-mermaid-${++renderCounter}`;
    try {
      const { svg } = await mermaid.render(id, source);
      const dataUrl = svgToDataUrl(svg);
      setCachedMermaidDataUrl(source, dark, dataUrl);
      return dataUrl;
    } finally {
      // Mermaid can leave a temporary error container in document.body on parse failure.
      document.getElementById(`d${id}`)?.remove();
    }
  });

  // Keep the queue alive even if an individual diagram fails to parse.
  renderQueue = task.then(
    () => undefined,
    () => undefined,
  );

  return task;
}
