import Foundation
import Testing

@testable import ReviewCore

@Suite("CommentAttachment")
struct AttachmentsTests {
    @Test("detects image MIME types from magic bytes")
    func detectMagicBytes() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00])
        let gif = Data("GIF89a".utf8)
        let webp = Data("RIFF\u{00}\u{00}\u{00}\u{00}WEBP".utf8)
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8)

        #expect(CommentAttachment.detectImageMIME(data: png) == "image/png")
        #expect(CommentAttachment.detectImageMIME(data: jpeg) == "image/jpeg")
        #expect(CommentAttachment.detectImageMIME(data: gif) == "image/gif")
        #expect(CommentAttachment.detectImageMIME(data: webp) == "image/webp")
        #expect(CommentAttachment.detectImageMIME(data: svg) == "image/svg+xml")
        #expect(CommentAttachment.detectImageMIME(data: Data("plain text".utf8), filename: "notes.txt") == nil)
    }

    @Test("encodes upload URL query parameters including + in image/svg+xml")
    func uploadURLEncoding() {
        let url = CommentAttachment.uploadURL(
            name: "Screen Shot 2026-12-10.svg",
            contentType: "image/svg+xml",
            repositoryID: 42
        )
        #expect(
            url?.absoluteString
                == "https://uploads.github.com/user-attachments/assets?name=Screen%20Shot%202026-12-10.svg&content_type=image%2Fsvg%2Bxml&repository_id=42"
        )
    }

    @Test("inserts, replaces, and removes upload placeholders cleanly")
    func placeholderLifecycle() {
        let token = "abc12345"
        let placeholder = CommentAttachment.placeholder(filename: "Screen Shot [1].png", token: token)
        #expect(placeholder == "![Uploading Screen Shot 1.png…](#uploading-abc12345)")

        let inserted = CommentAttachment.insert(placeholder, into: "Looks broken here:", at: NSRange(location: 18, length: 0))
        #expect(inserted.text == "Looks broken here:\n\(placeholder)")

        let url = URL(string: "https://github.com/user-attachments/assets/1111-2222")!
        let md = CommentAttachment.markdown(filename: "Screen Shot [1].png", url: url)
        #expect(md == "![Screen Shot 1](https://github.com/user-attachments/assets/1111-2222)")

        let replaced = CommentAttachment.replace(placeholder: placeholder, with: md, in: inserted.text)
        #expect(replaced == "Looks broken here:\n\(md)")

        let removed = CommentAttachment.remove(placeholder: placeholder, from: inserted.text)
        #expect(removed == "Looks broken here:")

        // Removing from the middle preserves surrounding paragraphs without leaving double blank lines.
        let middle = CommentAttachment.insert(placeholder, into: "Before\nAfter", at: NSRange(location: 7, length: 0))
        #expect(middle.text == "Before\n\(placeholder)\nAfter")
        #expect(CommentAttachment.remove(placeholder: placeholder, from: middle.text) == "Before\nAfter")
    }

    @Test("parses inline attachment tokens for pill rendering without touching normal links")
    func parsesInlineSegments() {
        let raw = "See ![Screenshot 1](https://github.com/user-attachments/assets/abc-123) and ![Uploading shot.png…](#uploading-deadbeef) plus ![logo](https://example.com/logo.png)"
        let segments = CommentAttachment.parseInlineSegments(from: raw)
        #expect(segments == [
            .text("See "),
            .attachment(
                CommentAttachment.InlineAttachment(
                    label: "Screenshot 1",
                    urlString: "https://github.com/user-attachments/assets/abc-123",
                    isUploading: false,
                    rawMarkdown: "![Screenshot 1](https://github.com/user-attachments/assets/abc-123)"
                )
            ),
            .text(" and "),
            .attachment(
                CommentAttachment.InlineAttachment(
                    label: "Uploading shot.png…",
                    urlString: "#uploading-deadbeef",
                    isUploading: true,
                    rawMarkdown: "![Uploading shot.png…](#uploading-deadbeef)"
                )
            ),
            .text(" plus ![logo](https://example.com/logo.png)"),
        ])
    }

    @Test("formats preview screenshot comments with optional page link and viewport")
    func formatsPreviewComment() {
        let imageURL = URL(string: "https://github.com/user-attachments/assets/abc-123")!
        let pageURL = URL(string: "https://preview.example.com/settings/billing?tab=usage")!

        let withLink = CommentAttachment.formatPreviewComment(
            text: "Button alignment looks off here",
            imageURL: imageURL,
            filename: "preview-settings.png",
            pageURL: pageURL,
            viewportLabel: "iPhone 16",
            includePageURL: true
        )
        #expect(
            withLink
                == """
                Button alignment looks off here

                ![preview-settings](https://github.com/user-attachments/assets/abc-123)

                <sub>Preview: [/settings/billing?tab=usage](https://preview.example.com/settings/billing?tab=usage) (iPhone 16)</sub>
                """
        )

        let withoutLink = CommentAttachment.formatPreviewComment(
            text: "",
            imageURL: imageURL,
            pageURL: pageURL,
            includePageURL: false
        )
        #expect(withoutLink == "![preview-screenshot](https://github.com/user-attachments/assets/abc-123)")
    }

    @Test("rejects empty and oversized images before hitting the network")
    func validatesImageSize() async {
        let client = GitHubClient(token: "gho_test")
        await #expect(throws: GitHubError.self) {
            _ = try await client.uploadAttachment(
                owner: "acme",
                repo: "app",
                filename: "empty.png",
                contentType: "image/png",
                data: Data()
            )
        }
        let tooBig = Data(count: CommentAttachment.maxImageBytes + 1)
        await #expect(throws: GitHubError.self) {
            _ = try await client.uploadAttachment(
                owner: "acme",
                repo: "app",
                filename: "huge.png",
                contentType: "image/png",
                data: tooBig
            )
        }
    }
}
