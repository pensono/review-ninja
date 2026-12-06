import assert from "node:assert/strict";
import { describe, it } from "node:test";

import {
  buildAppcastXml,
  isSparkleUpdateMetadata,
  renderReleaseNotesHtml,
} from "./appcast.ts";

describe("isSparkleUpdateMetadata", () => {
  it("accepts valid sparkle-update.json payloads", () => {
    assert.equal(
      isSparkleUpdateMetadata({
        version: "20261206010000",
        shortVersionString: "0.2.0",
        minimumSystemVersion: "14.0",
        assetName: "Review-Ninja-0.2.0.zip",
        length: 7123456,
        edSignature: "abc123==",
      }),
      true,
    );
  });

  it("rejects incomplete or invalid payloads", () => {
    assert.equal(isSparkleUpdateMetadata(null), false);
    assert.equal(isSparkleUpdateMetadata({ version: "1", length: 0 }), false);
  });
});

describe("renderReleaseNotesHtml", () => {
  it("strips HTML comments, formats lists/headings/links, and escapes HTML", () => {
    const html = renderReleaseNotesHtml(`
## What's New

<!-- Edit these notes before publishing -->

- Added \`Sparkle\` updates & **pretty** <script>DMG</script>
- See [full changelog](https://github.com/pensono/review-ninja/compare/v0.1.0...v0.2.0)
`);
    assert.match(html, /<h3>What&apos;s New<\/h3>/);
    assert.doesNotMatch(html, /Edit these notes/);
    assert.match(html, /<code>Sparkle<\/code>/);
    assert.match(html, /<strong>pretty<\/strong>/);
    assert.match(html, /&lt;script&gt;DMG&lt;\/script&gt;/);
    assert.match(
      html,
      /<a href="https:\/\/github\.com\/pensono\/review-ninja\/compare\/v0\.1\.0\.\.\.v0\.2\.0">full changelog<\/a>/,
    );
  });
});

describe("buildAppcastXml", () => {
  it("renders valid empty RSS channel when no releases have Sparkle metadata", () => {
    const xml = buildAppcastXml([]);
    assert.match(xml, /xmlns:sparkle="http:\/\/www\.andymatuschak\.org\/xml-namespaces\/sparkle"/);
    assert.doesNotMatch(xml, /<item>/);
  });

  it("renders enclosure, Sparkle versions, and CDATA description for items", () => {
    const xml = buildAppcastXml([
      {
        title: "Review Ninja 0.2.0",
        version: "20261206010000",
        shortVersionString: "0.2.0",
        minimumSystemVersion: "14.0",
        pubDate: "2026-12-06T01:00:00Z",
        releaseUrl: "https://github.com/pensono/review-ninja/releases/tag/v0.2.0",
        downloadUrl:
          "https://github.com/pensono/review-ninja/releases/download/v0.2.0/Review-Ninja-0.2.0.zip",
        length: 7123456,
        edSignature: "sigBase64==",
        releaseNotesMarkdown: "- Faster diffs\n- Better DMG",
      },
    ]);
    assert.match(xml, /<sparkle:version>20261206010000<\/sparkle:version>/);
    assert.match(xml, /<sparkle:shortVersionString>0\.2\.0<\/sparkle:shortVersionString>/);
    assert.match(xml, /<sparkle:minimumSystemVersion>14\.0<\/sparkle:minimumSystemVersion>/);
    assert.match(
      xml,
      /sparkle:edSignature="sigBase64==" length="7123456" type="application\/octet-stream"/,
    );
    assert.match(xml, /<li>Faster diffs<\/li>/);
  });
});
