/** GitHub's size limit for image attachments (10 MiB). */
export const MAX_IMAGE_BYTES = 10 * 1024 * 1024;

export const SUPPORTED_IMAGE_MIMES = new Set([
  "image/png",
  "image/jpeg",
  "image/gif",
  "image/webp",
  "image/svg+xml",
]);

/** Maps a filename extension to a supported GitHub attachment MIME type, if any. */
export function supportedImageMimeForFilename(filename: string): string | null {
  const dot = filename.lastIndexOf(".");
  if (dot < 0) return null;
  switch (filename.slice(dot + 1).toLowerCase()) {
    case "png":
      return "image/png";
    case "jpg":
    case "jpeg":
      return "image/jpeg";
    case "gif":
      return "image/gif";
    case "webp":
      return "image/webp";
    case "svg":
      return "image/svg+xml";
    default:
      return null;
  }
}

/** Sniffs image MIME type from file magic bytes, falling back to the filename extension. */
export function detectImageMime(bytes: Uint8Array, filename?: string): string | null {
  if (
    bytes.length >= 8 &&
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  ) {
    return "image/png";
  }
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return "image/jpeg";
  }
  if (
    bytes.length >= 6 &&
    bytes[0] === 0x47 &&
    bytes[1] === 0x49 &&
    bytes[2] === 0x46 &&
    bytes[3] === 0x38 &&
    (bytes[4] === 0x37 || bytes[4] === 0x39) &&
    bytes[5] === 0x61
  ) {
    return "image/gif";
  }
  if (
    bytes.length >= 12 &&
    bytes[0] === 0x52 &&
    bytes[1] === 0x49 &&
    bytes[2] === 0x46 &&
    bytes[3] === 0x46 &&
    bytes[8] === 0x57 &&
    bytes[9] === 0x45 &&
    bytes[10] === 0x42 &&
    bytes[11] === 0x50
  ) {
    return "image/webp";
  }
  if (filename) {
    const byExt = supportedImageMimeForFilename(filename);
    if (byExt) return byExt;
  }
  const head = new TextDecoder().decode(bytes.subarray(0, 512)).trim().toLowerCase();
  if (head.startsWith("<svg") || (head.startsWith("<?xml") && head.includes("<svg"))) {
    return "image/svg+xml";
  }
  return null;
}

/** Whether a browser `File` looks like a supported image for drag-and-drop / paste. */
export function isSupportedImageFile(file: Pick<File, "type" | "name">): boolean {
  if (file.type && SUPPORTED_IMAGE_MIMES.has(file.type.toLowerCase())) return true;
  return supportedImageMimeForFilename(file.name) !== null;
}

/** Builds the `uploads.github.com/user-attachments/assets` upload URL with `+` properly encoded as `%2B`. */
export function buildAttachmentUploadUrl(
  base: string,
  name: string,
  contentType: string,
  repositoryId: number,
): string {
  const root = base.replace(/\/+$/, "");
  const query = `name=${encodeURIComponent(name)}&content_type=${encodeURIComponent(contentType)}&repository_id=${repositoryId}`;
  return `${root}/user-attachments/assets?${query}`;
}

/** Clean Markdown alt text derived from a filename. */
export function altTextFromFilename(filename: string): string {
  const leaf = filename.split(/[\\/]/).pop() ?? filename;
  const dot = leaf.lastIndexOf(".");
  const base = dot > 0 ? leaf.slice(0, dot) : leaf;
  const cleaned = base.replace(/[[\]]/g, "").trim();
  return cleaned || "image";
}

/** Unique Markdown placeholder inserted while an image is uploading. */
export function attachmentPlaceholder(filename: string, token: string): string {
  const leaf = (filename.split(/[\\/]/).pop() ?? filename).replace(/[[\]]/g, "").trim();
  const label = leaf || "image";
  return `![Uploading ${label}…](#uploading-${token})`;
}

/** Final Markdown image link inserted when upload finishes. */
export function attachmentMarkdown(filename: string, url: string): string {
  return `![${altTextFromFilename(filename)}](${url})`;
}

/** Inserts `snippet` at `[start, end]` in `text`, putting it on its own line when surrounded by text. */
export function insertAttachmentSnippet(
  text: string,
  snippet: string,
  start: number,
  end: number,
): { text: string; cursor: number } {
  const s = Math.max(0, Math.min(start, text.length));
  const e = Math.max(s, Math.min(end, text.length));
  const before = text.slice(0, s);
  const after = text.slice(e);
  const prefix = before.length > 0 && !before.endsWith("\n") ? "\n" : "";
  const suffix = after.length > 0 && !after.startsWith("\n") ? "\n" : "";
  const inserted = `${prefix}${snippet}${suffix}`;
  return { text: `${before}${inserted}${after}`, cursor: s + inserted.length };
}

/** Replaces a previously inserted upload placeholder with the final Markdown image link. */
export function replaceAttachmentPlaceholder(
  text: string,
  placeholder: string,
  replacement: string,
): string {
  const idx = text.indexOf(placeholder);
  if (idx < 0) return text;
  return text.slice(0, idx) + replacement + text.slice(idx + placeholder.length);
}

/** Removes a previously inserted upload placeholder (and any empty line it created) when upload fails. */
export function removeAttachmentPlaceholder(text: string, placeholder: string): string {
  const idx = text.indexOf(placeholder);
  if (idx < 0) return text;
  let start = idx;
  let end = idx + placeholder.length;
  const hasBefore = start > 0 && text[start - 1] === "\n";
  const hasAfter = end < text.length && text[end] === "\n";
  if (hasBefore && hasAfter) {
    end += 1;
  } else if (hasBefore && end === text.length) {
    start -= 1;
  } else if (start === 0 && hasAfter) {
    end += 1;
  }
  return text.slice(0, start) + text.slice(end);
}

export interface CommentAttachmentToken {
  label: string;
  url: string;
  isUploading: boolean;
  rawMarkdown: string;
}

const ATTACHMENT_TOKEN_RE =
  /!\[([^\]]*)\]\((https:\/\/github\.com\/user-attachments\/assets\/[^\s)]+|#uploading-[A-Za-z0-9-]+)\)/g;

/**
 * Separates GitHub image attachment tokens from editable prose so the editor can render compact pills instead of
 * long `user-attachments` URLs while preserving the exact Markdown value for submission.
 */
export function splitCommentAttachments(text: string): {
  prose: string;
  attachments: CommentAttachmentToken[];
} {
  const attachments: CommentAttachmentToken[] = [];
  let prose = text.replace(ATTACHMENT_TOKEN_RE, (rawMarkdown, alt: string, url: string) => {
    const trimmedAlt = alt.trim();
    const isUploading = url.startsWith("#uploading-");
    attachments.push({
      label: trimmedAlt || (isUploading ? "Uploading…" : "Image"),
      url,
      isUploading,
      rawMarkdown,
    });
    return "";
  });
  if (attachments.length > 0) {
    prose = prose.replace(/\n{3,}/g, "\n\n").replace(/^\n+|\n+$/g, "");
  }
  return { prose, attachments };
}

/** Recombines editable prose with extracted attachment Markdown tokens. */
export function composeCommentWithAttachments(
  prose: string,
  attachments: readonly CommentAttachmentToken[],
): string {
  if (attachments.length === 0) return prose;
  const tail = attachments.map((a) => a.rawMarkdown).join("\n");
  if (prose.length === 0) return tail;
  return `${prose}\n${tail}`;
}

/** Short display label for a preview URL: its path + query when non-root, otherwise host. */
export function shortPreviewPageLabel(url: string): string {
  try {
    const parsed = new URL(url);
    const combined = `${parsed.pathname}${parsed.search}`;
    if (combined && combined !== "/") return combined;
    return parsed.host || url;
  } catch {
    return url;
  }
}

/** Formats a preview screenshot comment body with optional page URL and viewport attribution. */
export function formatPreviewComment(options: {
  text: string;
  imageUrl: string | null;
  filename?: string;
  pageUrl?: string | null;
  viewportLabel?: string | null;
  includePageUrl?: boolean;
}): string {
  const result: string[] = [];
  const trimmed = options.text.trim();
  if (trimmed) result.push(trimmed);
  if (options.imageUrl) {
    result.push(attachmentMarkdown(options.filename ?? "preview-screenshot.png", options.imageUrl));
  }
  if (options.includePageUrl !== false && options.pageUrl) {
    const label = shortPreviewPageLabel(options.pageUrl);
    const suffix = options.viewportLabel ? ` (${options.viewportLabel})` : "";
    result.push(`<sub>Preview: [${label}](${options.pageUrl})${suffix}</sub>`);
  }
  return result.join("\n\n");
}
