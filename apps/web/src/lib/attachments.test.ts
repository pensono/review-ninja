import { describe, expect, it } from "vitest";

import {
  altTextFromFilename,
  attachmentMarkdown,
  attachmentPlaceholder,
  buildAttachmentUploadUrl,
  composeCommentWithAttachments,
  detectImageMime,
  formatPreviewComment,
  insertAttachmentSnippet,
  isSupportedImageFile,
  removeAttachmentPlaceholder,
  replaceAttachmentPlaceholder,
  splitCommentAttachments,
} from "./attachments";

describe("attachments helpers", () => {
  it("detects image MIME types from magic bytes and filename", () => {
    const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00]);
    const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0]);
    const gif = new TextEncoder().encode("GIF89a");
    const webp = new Uint8Array([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]);
    const svg = new TextEncoder().encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>');

    expect(detectImageMime(png)).toBe("image/png");
    expect(detectImageMime(jpeg)).toBe("image/jpeg");
    expect(detectImageMime(gif)).toBe("image/gif");
    expect(detectImageMime(webp)).toBe("image/webp");
    expect(detectImageMime(svg)).toBe("image/svg+xml");
    expect(detectImageMime(new TextEncoder().encode("hello"), "notes.txt")).toBeNull();
  });

  it("identifies supported browser image files", () => {
    expect(isSupportedImageFile({ type: "image/png", name: "shot.png" })).toBe(true);
    expect(isSupportedImageFile({ type: "", name: "diagram.svg" })).toBe(true);
    expect(isSupportedImageFile({ type: "application/pdf", name: "doc.pdf" })).toBe(false);
  });

  it("encodes upload URL query parameters including + in image/svg+xml", () => {
    const url = buildAttachmentUploadUrl(
      "https://uploads.github.com",
      "Screen Shot 2026-12-10.svg",
      "image/svg+xml",
      42,
    );
    expect(url).toBe(
      "https://uploads.github.com/user-attachments/assets?name=Screen%20Shot%202026-12-10.svg&content_type=image%2Fsvg%2Bxml&repository_id=42",
    );
  });

  it("inserts, replaces, and removes placeholders cleanly", () => {
    const ph = attachmentPlaceholder("Screen Shot [1].png", "abc12345");
    expect(ph).toBe("![Uploading Screen Shot 1.png…](#uploading-abc12345)");
    expect(altTextFromFilename("Screen Shot [1].png")).toBe("Screen Shot 1");

    const inserted = insertAttachmentSnippet("Looks broken:", ph, 13, 13);
    expect(inserted.text).toBe(`Looks broken:\n${ph}`);

    const md = attachmentMarkdown("Screen Shot [1].png", "https://github.com/user-attachments/assets/1234");
    expect(md).toBe("![Screen Shot 1](https://github.com/user-attachments/assets/1234)");
    expect(replaceAttachmentPlaceholder(inserted.text, ph, md)).toBe(`Looks broken:\n${md}`);
    expect(removeAttachmentPlaceholder(inserted.text, ph)).toBe("Looks broken:");

    const mid = insertAttachmentSnippet("Before\nAfter", ph, 7, 7);
    expect(mid.text).toBe(`Before\n${ph}\nAfter`);
    expect(removeAttachmentPlaceholder(mid.text, ph)).toBe("Before\nAfter");
  });

  it("splits and recomposes attachment pills without touching regular markdown links", () => {
    const raw =
      "Looks good!\n![shot](https://github.com/user-attachments/assets/1234)\n![Uploading demo.png…](#uploading-abcd)";
    const { prose, attachments } = splitCommentAttachments(raw);
    expect(prose).toBe("Looks good!");
    expect(attachments).toEqual([
      {
        label: "shot",
        url: "https://github.com/user-attachments/assets/1234",
        isUploading: false,
        rawMarkdown: "![shot](https://github.com/user-attachments/assets/1234)",
      },
      {
        label: "Uploading demo.png…",
        url: "#uploading-abcd",
        isUploading: true,
        rawMarkdown: "![Uploading demo.png…](#uploading-abcd)",
      },
    ]);
    expect(composeCommentWithAttachments("Updated note", attachments)).toBe(
      "Updated note\n![shot](https://github.com/user-attachments/assets/1234)\n![Uploading demo.png…](#uploading-abcd)",
    );
  });

  it("formats preview screenshot comments with optional page link and viewport", () => {
    expect(
      formatPreviewComment({
        text: "Button alignment looks off here",
        imageUrl: "https://github.com/user-attachments/assets/abc-123",
        filename: "preview-settings.png",
        pageUrl: "https://preview.example.com/settings/billing?tab=usage",
        viewportLabel: "iPhone 16",
        includePageUrl: true,
      }),
    ).toBe(
      "Button alignment looks off here\n\n![preview-settings](https://github.com/user-attachments/assets/abc-123)\n\n<sub>Preview: [/settings/billing?tab=usage](https://preview.example.com/settings/billing?tab=usage) (iPhone 16)</sub>",
    );

    expect(
      formatPreviewComment({
        text: "",
        imageUrl: "https://github.com/user-attachments/assets/abc-123",
        pageUrl: "https://preview.example.com/",
        includePageUrl: false,
      }),
    ).toBe("![preview-screenshot](https://github.com/user-attachments/assets/abc-123)");
  });
});
