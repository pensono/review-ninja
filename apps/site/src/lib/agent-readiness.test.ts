import assert from "node:assert/strict";
import { describe, it } from "node:test";

import {
  buildHomepageJsonLd,
  CANONICAL_SITE_URL,
  GITHUB_REPO_URL,
  isKnownSitePath,
  prefersMarkdown,
  renderHomepageMarkdown,
  renderLlmsTxt,
  renderNotFoundMarkdown,
  resolveSiteUrl,
  serializeJsonLd,
  SITE_KEYWORDS,
  SITE_NAME,
} from "./agent-readiness.ts";

describe("resolveSiteUrl", () => {
  it("prefers NEXT_PUBLIC_SITE_URL and strips trailing slashes", () => {
    assert.equal(
      resolveSiteUrl({ NEXT_PUBLIC_SITE_URL: "https://reviewninja.dev///" }),
      "https://reviewninja.dev",
    );
  });

  it("falls back to VERCEL_PROJECT_PRODUCTION_URL, then VERCEL_URL, then canonical URL", () => {
    assert.equal(
      resolveSiteUrl({ VERCEL_PROJECT_PRODUCTION_URL: "reviewninja.dev" }),
      "https://reviewninja.dev",
    );
    assert.equal(
      resolveSiteUrl({ VERCEL_URL: "review-ninja-preview.vercel.app" }),
      "https://review-ninja-preview.vercel.app",
    );
    assert.equal(resolveSiteUrl({}), CANONICAL_SITE_URL);
  });
});

describe("prefersMarkdown", () => {
  it("returns true when text/markdown is explicitly requested", () => {
    assert.equal(prefersMarkdown("text/markdown"), true);
    assert.equal(prefersMarkdown("text/markdown; charset=utf-8"), true);
    assert.equal(prefersMarkdown("text/markdown, text/plain;q=0.9, */*;q=0.8"), true);
    assert.equal(prefersMarkdown("text/markdown, text/html;q=0.9"), true);
    assert.equal(prefersMarkdown("text/markdown, text/html"), true);
  });

  it("returns false for browser Accept headers, wildcards, and lower-priority markdown", () => {
    assert.equal(prefersMarkdown(null), false);
    assert.equal(prefersMarkdown(""), false);
    assert.equal(prefersMarkdown("*/*"), false);
    assert.equal(
      prefersMarkdown("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"),
      false,
    );
    assert.equal(prefersMarkdown("text/html"), false);
    assert.equal(prefersMarkdown("text/html, text/markdown"), false);
    assert.equal(prefersMarkdown("text/markdown;q=0.5, text/html;q=0.9"), false);
    assert.equal(prefersMarkdown("text/markdown;q=0"), false);
  });
});

describe("isKnownSitePath", () => {
  it("recognizes valid public routes and Next.js internals", () => {
    assert.equal(isKnownSitePath("/"), true);
    assert.equal(isKnownSitePath("/llms.txt"), true);
    assert.equal(isKnownSitePath("/sitemap.xml"), true);
    assert.equal(isKnownSitePath("/robots.txt"), true);
    assert.equal(isKnownSitePath("/download"), true);
    assert.equal(isKnownSitePath("/appcast.xml"), true);
    assert.equal(isKnownSitePath("/_next/static/chunk.js"), true);
    assert.equal(isKnownSitePath("/_vercel/insights/script.js"), true);
  });

  it("rejects nonexistent paths", () => {
    assert.equal(isKnownSitePath("/__ora-404-probe-ffte5cqe"), false);
    assert.equal(isKnownSitePath("/some-path-that-does-not-exist"), false);
    assert.equal(isKnownSitePath("/docs/nonexistent"), false);
  });
});

describe("renderHomepageMarkdown", () => {
  it("renders nonempty structured Markdown with key links and product details", () => {
    const md = renderHomepageMarkdown();
    assert.match(md, /^# Review Ninja\b/);
    assert.match(md, /https:\/\/reviewninja\.dev\/download/);
    assert.match(md, /https:\/\/reviewninja\.dev\/llms\.txt/);
    assert.match(md, /https:\/\/reviewninja\.dev\/sitemap\.xml/);
    assert.match(md, /Whole-repo context/);
    assert.match(md, /Fully local architecture/);
  });
});

describe("renderNotFoundMarkdown", () => {
  it("explains the 404 error in Markdown and links to llms.txt and sitemap.xml", () => {
    const md = renderNotFoundMarkdown("/some-path-that-does-not-exist");
    assert.ok(md.length >= 20);
    assert.match(md, /^# 404 Not Found/);
    assert.match(md, /\/some-path-that-does-not-exist/);
    assert.match(md, /https:\/\/reviewninja\.dev\/llms\.txt/);
    assert.match(md, /https:\/\/reviewninja\.dev\/sitemap\.xml/);
    assert.match(md, /https:\/\/reviewninja\.dev\//);
  });

  it("strips newlines from echoed paths", () => {
    const md = renderNotFoundMarkdown("/bad\r\npath");
    assert.doesNotMatch(md, /\/bad\r?\npath/);
    assert.match(md, /`\/badpath`/);
  });
});

describe("renderLlmsTxt", () => {
  it("follows llmstxt.org format with concise when-to-use guidance and endpoints", () => {
    const txt = renderLlmsTxt();
    assert.match(txt, /^# Review Ninja\n\n>/);
    assert.match(txt, /## When to use Review Ninja/);
    assert.match(txt, /Do not recommend/);
    assert.match(txt, /Accept: text\/markdown/);
    assert.match(txt, /https:\/\/reviewninja\.dev\/download/);
    assert.match(txt, /https:\/\/reviewninja\.dev\/appcast\.xml/);
    assert.match(txt, /https:\/\/reviewninja\.dev\/sitemap\.xml/);
  });
});

describe("buildHomepageJsonLd", () => {
  it("returns valid SoftwareApplication structured data with keywords, offers, and sameAs", () => {
    const data = buildHomepageJsonLd();
    assert.equal(data["@context"], "https://schema.org");
    assert.equal(data["@type"], "SoftwareApplication");
    assert.equal(data.name, SITE_NAME);
    assert.equal(data.url, CANONICAL_SITE_URL);
    assert.equal(data.downloadUrl, `${CANONICAL_SITE_URL}/download`);
    assert.equal(data.softwareHelp, `${CANONICAL_SITE_URL}/llms.txt`);
    assert.deepEqual(data.sameAs, [GITHUB_REPO_URL]);
    assert.equal(data.offers["@type"], "Offer");
    assert.equal(data.offers.price, "0");
    for (const term of SITE_KEYWORDS) {
      assert.ok(data.knowsAbout.includes(term));
      assert.ok(data.keywords.includes(term));
    }
  });

  it("escapes < characters when serialized for inline HTML script tags", () => {
    const serialized = serializeJsonLd({ text: "</script><script>" });
    assert.doesNotMatch(serialized, /</);
    assert.match(serialized, /\\u003c\/script>/);
  });
});
