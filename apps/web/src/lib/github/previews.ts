import type { Preview, PreviewPage } from "./types";

function parse(url: string): URL | null {
  try {
    return new URL(url);
  } catch {
    return null;
  }
}

/**
 * Whether a URL is on one of the deployment's domains. Besides the branch's
 * own preview domain, Vercel serves each commit at
 * `<project>-<hash>-<team>.vercel.app`, which descriptions often link to.
 */
function onPreview(url: URL, preview: Preview): boolean {
  const home = parse(preview.url);
  if (!home) return false;
  if (url.host === home.host) return true;
  const suffix = ".vercel.app";
  if (!url.host.endsWith(suffix) || !home.host.endsWith(suffix)) return false;
  const team = home.host.slice(0, -suffix.length).split("-").at(-1);
  const label = url.host.slice(0, -suffix.length);
  return !!team && !label.includes(".") && label.startsWith(`${preview.name}-`) && label.endsWith(`-${team}`);
}

/** URLs in Markdown, with the text of the links they were written as. */
function linksIn(markdown: string): { url: string; text: string | null }[] {
  const found: { url: string; text: string | null }[] = [];
  for (const [, text, url] of markdown.matchAll(/\[([^\]]*)\]\((https?:\/\/[^)\s]+)\)/g)) {
    found.push({ url, text: text.trim() || null });
  }
  for (const [, url, text] of markdown.matchAll(/<a\s[^>]*href="(https?:\/\/[^"]+)"[^>]*>([^<]*)<\/a>/g)) {
    found.push({ url, text: text.trim() || null });
  }
  for (const [match] of markdown.matchAll(/https?:\/\/[^\s<>()"'[\]`]+/g)) {
    found.push({ url: match.replace(/[.,;:!?]+$/, ""), text: null });
  }
  return found;
}

/** Where a page is, for a label: its path and query, or the deployment's name at its root. */
function place(url: URL): string {
  const path = `${url.pathname}${url.search}${url.hash}`;
  return path === "/" ? url.host : path;
}

function toPreviewPage(label: string, url: string, preview: Preview): PreviewPage {
  const page: PreviewPage = { label, url };
  if (preview.deploymentId) page.deploymentId = preview.deploymentId;
  if (preview.deployedAt) page.deployedAt = preview.deployedAt;
  if (preview.deploymentReady !== undefined) page.deploymentReady = preview.deploymentReady;
  if (preview.inspectorUrl) page.inspectorUrl = preview.inspectorUrl;
  return page;
}

/**
 * The pages to offer in the Preview tab: each deployment, then the pages of
 * them the description links to, labelled with their link text.
 */
export function previewPages(previews: Preview[], description: string): PreviewPage[] {
  const pages: PreviewPage[] = previews.map((preview) => toPreviewPage(preview.name, preview.url, preview));
  const seen = new Set(pages.map((page) => parse(page.url)?.href));
  for (const { url, text } of linksIn(description)) {
    const parsed = parse(url);
    if (!parsed || seen.has(parsed.href)) continue;
    const preview = previews.find((item) => onPreview(parsed, item));
    if (!preview) continue;
    seen.add(parsed.href);
    // Link text that is just the URL again says less than the path does.
    const named = text && !text.includes(parsed.host);
    pages.push(toPreviewPage(named ? text : place(parsed), parsed.href, preview));
  }
  return pages;
}

/**
 * Combines preview pages detected from a pull request with additional live preview pages
 * (such as local `portless` dev servers), deduplicating by normalized URL and surfacing any
 * links in `description` that point to the additional hosts.
 */
export function combinePreviewPages(
  detected: readonly PreviewPage[],
  additional: readonly PreviewPage[],
  description = "",
): PreviewPage[] {
  const pages: PreviewPage[] = [];
  const seen = new Set<string>();

  const appendUnique = (page: PreviewPage) => {
    const key = parse(page.url)?.href ?? page.url;
    if (seen.has(key)) return;
    seen.add(key);
    pages.push(page);
  };

  for (const page of detected) appendUnique(page);
  for (const page of additional) appendUnique(page);

  if (additional.length === 0 || !description) return pages;

  const additionalHosts = new Set<string>();
  for (const page of additional) {
    const parsed = parse(page.url);
    if (parsed) additionalHosts.add(parsed.host.toLowerCase());
  }
  if (additionalHosts.size === 0) return pages;

  for (const { url, text } of linksIn(description)) {
    const parsed = parse(url);
    if (!parsed || seen.has(parsed.href)) continue;
    if (!additionalHosts.has(parsed.host.toLowerCase())) continue;
    seen.add(parsed.href);
    const named = text && !text.includes(parsed.host);
    pages.push({ label: named ? text : place(parsed), url: parsed.href });
  }

  return pages;
}
