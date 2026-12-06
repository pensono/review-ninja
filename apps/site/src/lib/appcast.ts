export interface SparkleUpdateMetadata {
  version: string;
  shortVersionString: string;
  minimumSystemVersion: string;
  assetName: string;
  length: number;
  edSignature: string;
}

export interface AppcastItem {
  title: string;
  version: string;
  shortVersionString: string;
  minimumSystemVersion: string;
  pubDate: string;
  releaseUrl: string;
  downloadUrl: string;
  length: number;
  edSignature: string;
  releaseNotesMarkdown: string;
}

export function isSparkleUpdateMetadata(value: unknown): value is SparkleUpdateMetadata {
  if (!value || typeof value !== "object") return false;
  const v = value as Record<string, unknown>;
  return (
    typeof v.version === "string" &&
    v.version.length > 0 &&
    typeof v.shortVersionString === "string" &&
    v.shortVersionString.length > 0 &&
    typeof v.minimumSystemVersion === "string" &&
    v.minimumSystemVersion.length > 0 &&
    typeof v.assetName === "string" &&
    v.assetName.length > 0 &&
    typeof v.length === "number" &&
    Number.isFinite(v.length) &&
    v.length > 0 &&
    typeof v.edSignature === "string" &&
    v.edSignature.length > 0
  );
}

function escapeXml(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

function escapeCdata(html: string): string {
  return html.replaceAll("]]>", "]]]]><![CDATA[>");
}

function formatInlineMarkdown(raw: string): string {
  // Split around inline code first so code spans aren't reformatted as bold/links.
  const segments = raw.split(/(`[^`]+`)/g);
  return segments
    .map((segment) => {
      if (segment.startsWith("`") && segment.endsWith("`") && segment.length >= 2) {
        return `<code>${escapeXml(segment.slice(1, -1))}</code>`;
      }
      let out = escapeXml(segment);
      // Markdown links with safe http(s) URLs only.
      out = out.replace(
        /\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g,
        '<a href="$2">$1</a>',
      );
      // Bold text.
      out = out.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
      return out;
    })
    .join("");
}

export function renderReleaseNotesHtml(markdown: string): string {
  // Strip HTML comments (e.g. draft editor instructions) and normalize line endings.
  const cleaned = markdown
    .replace(/<!--[\s\S]*?-->/g, "")
    .replace(/\r\n?/g, "\n")
    .trim();

  if (!cleaned) {
    return "";
  }

  const lines = cleaned.split("\n");
  const blocks: string[] = [];
  let inList = false;

  const closeList = () => {
    if (inList) {
      blocks.push("</ul>");
      inList = false;
    }
  };

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) {
      closeList();
      continue;
    }
    if (/^-{3,}$/.test(line)) {
      closeList();
      blocks.push("<hr />");
      continue;
    }
    const heading = line.match(/^(#{1,3})\s+(.+)$/);
    if (heading) {
      closeList();
      const level = Math.min(heading[1].length + 1, 4);
      blocks.push(`<h${level}>${formatInlineMarkdown(heading[2])}</h${level}>`);
      continue;
    }
    const bullet = line.match(/^[-*]\s+(.+)$/);
    if (bullet) {
      if (!inList) {
        blocks.push("<ul>");
        inList = true;
      }
      blocks.push(`<li>${formatInlineMarkdown(bullet[1])}</li>`);
      continue;
    }
    closeList();
    blocks.push(`<p>${formatInlineMarkdown(line)}</p>`);
  }
  closeList();

  return [
    "<style>",
    ":root { color-scheme: light dark; }",
    "body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 13px; line-height: 1.5; margin: 12px 16px; }",
    "h2, h3, h4 { font-size: 14px; font-weight: 600; margin: 12px 0 6px; }",
    "ul { padding-left: 18px; margin: 6px 0 10px; }",
    "li { margin: 3px 0; }",
    "code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; padding: 1px 4px; border-radius: 4px; background: rgba(127, 127, 127, 0.16); }",
    "hr { border: 0; border-top: 1px solid rgba(127, 127, 127, 0.25); margin: 12px 0; }",
    "</style>",
    ...blocks,
  ].join("\n");
}

export function buildAppcastXml(items: readonly AppcastItem[]): string {
  const renderedItems = items.map((item) => {
    const notesHtml = renderReleaseNotesHtml(item.releaseNotesMarkdown);
    const descriptionLine = notesHtml
      ? `      <description><![CDATA[${escapeCdata(notesHtml)}]]></description>\n`
      : "";
    const pubDate = new Date(item.pubDate).toUTCString();

    return [
      "    <item>",
      `      <title>${escapeXml(item.title)}</title>`,
      `      <pubDate>${escapeXml(pubDate)}</pubDate>`,
      `      <link>${escapeXml(item.releaseUrl)}</link>`,
      `${descriptionLine}      <sparkle:version>${escapeXml(item.version)}</sparkle:version>`,
      `      <sparkle:shortVersionString>${escapeXml(item.shortVersionString)}</sparkle:shortVersionString>`,
      `      <sparkle:minimumSystemVersion>${escapeXml(item.minimumSystemVersion)}</sparkle:minimumSystemVersion>`,
      `      <enclosure url="${escapeXml(item.downloadUrl)}" sparkle:edSignature="${escapeXml(item.edSignature)}" length="${item.length}" type="application/octet-stream" />`,
      "    </item>",
    ].join("\n");
  });

  const itemsSection = renderedItems.length > 0 ? `\n${renderedItems.join("\n")}\n` : "\n";

  return `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Review Ninja</title>
    <link>https://reviewninja.dev</link>
    <description>Updates for Review Ninja for macOS.</description>
    <language>en</language>${itemsSection}  </channel>
</rss>
`;
}
