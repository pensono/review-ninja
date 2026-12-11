import Foundation

/// Constants and pure helpers for uploading image attachments to GitHub comments.
public enum CommentAttachment {
    /// GitHub's size limit for image attachments (10 MiB).
    public static let maxImageBytes = 10 * 1024 * 1024

    /// Supported image MIME types for `uploads.github.com/user-attachments/assets`.
    public static let supportedImageMIMEs: Set<String> = [
        "image/png",
        "image/jpeg",
        "image/gif",
        "image/webp",
        "image/svg+xml",
    ]

    /// File extensions accepted directly (plus TIFF/HEIC which the macOS app converts to PNG before uploading).
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "tiff", "tif", "heic", "heif",
    ]

    /// Maps a file extension (with or without leading dot) to a supported upload MIME type, if any.
    public static func supportedMIME(forExtension ext: String) -> String? {
        switch ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "svg": "image/svg+xml"
        default: nil
        }
    }

    /// Sniffs the image MIME type from file magic bytes, falling back to the filename extension.
    public static func detectImageMIME(data: Data, filename: String? = nil) -> String? {
        let bytes = [UInt8](data.prefix(16))
        if bytes.count >= 8,
            bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
            bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A
        {
            return "image/png"
        }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "image/jpeg"
        }
        if bytes.count >= 6,
            bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38,
            (bytes[4] == 0x37 || bytes[4] == 0x39), bytes[5] == 0x61
        {
            return "image/gif"
        }
        if bytes.count >= 12,
            bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
            bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50
        {
            return "image/webp"
        }
        if let filename {
            let ext = (filename as NSString).pathExtension
            if let mime = supportedMIME(forExtension: ext) {
                return mime
            }
        }
        if let head = String(data: data.prefix(512), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            head.hasPrefix("<svg") || (head.hasPrefix("<?xml") && head.contains("<svg"))
        {
            return "image/svg+xml"
        }
        return nil
    }

    /// Builds the `user-attachments/assets` upload URL.
    ///
    /// Encodes `+` as `%2B` (required for `image/svg+xml` because standard `URLQueryItem` leaves `+` unencoded,
    /// which servers decode as a space).
    public static func uploadURL(
        base: URL = GitHubClient.defaultUploads,
        name: String,
        contentType: String,
        repositoryID: Int
    ) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        }
        var components = URLComponents(
            url: base.appendingPathComponent("user-attachments/assets"),
            resolvingAgainstBaseURL: true
        )
        components?.percentEncodedQuery =
            "name=\(encode(name))&content_type=\(encode(contentType))&repository_id=\(repositoryID)"
        return components?.url
    }

    /// Returns a clean Markdown alt text derived from the filename (without extension or bracket characters).
    public static func altText(fromFilename filename: String) -> String {
        let base = ((filename as NSString).lastPathComponent as NSString).deletingPathExtension
        let cleaned = base
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "image" : cleaned
    }

    /// Creates a unique Markdown placeholder shown while an image is uploading.
    public static func placeholder(filename: String, token: String) -> String {
        let name = (filename as NSString).lastPathComponent
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.isEmpty ? "image" : name
        return "![Uploading \(label)…](#uploading-\(token))"
    }

    /// Formats the final Markdown image tag once the upload succeeds.
    public static func markdown(filename: String, url: URL) -> String {
        "![\(altText(fromFilename: filename))](\(url.absoluteString))"
    }

    /// Inserts `snippet` at a UTF-16 `selection` range inside `text`, adding surrounding newlines when needed so the
    /// image sits cleanly on its own line.
    public static func insert(
        _ snippet: String,
        into text: String,
        at selection: NSRange
    ) -> (text: String, cursorUTF16: Int) {
        let ns = text as NSString
        let loc = min(max(selection.location, 0), ns.length)
        let end = min(max(loc + max(selection.length, 0), loc), ns.length)
        let before = ns.substring(to: loc)
        let after = ns.substring(from: end)

        let prefix = !before.isEmpty && !before.hasSuffix("\n") ? "\n" : ""
        let suffix = !after.isEmpty && !after.hasPrefix("\n") ? "\n" : ""
        let inserted = prefix + snippet + suffix
        let combined = before + inserted + after
        let cursor = loc + (inserted as NSString).length
        return (combined, cursor)
    }

    /// Replaces a previously inserted upload `placeholder` with `replacement`.
    /// If the user deleted the placeholder while the upload was running, appends `replacement` on a new line only
    /// when `appendIfMissing` is true.
    public static func replace(
        placeholder: String,
        with replacement: String,
        in text: String,
        appendIfMissing: Bool = false
    ) -> String {
        if let range = text.range(of: placeholder) {
            return text.replacingCharacters(in: range, with: replacement)
        }
        guard appendIfMissing else { return text }
        if text.isEmpty { return replacement }
        let sep = text.hasSuffix("\n") ? "" : "\n"
        return text + sep + replacement
    }

    /// Removes a previously inserted `placeholder` (and any empty line it created) when an upload fails.
    public static func remove(placeholder: String, from text: String) -> String {
        guard let range = text.range(of: placeholder) else { return text }
        var start = range.lowerBound
        var end = range.upperBound
        let hasNewlineBefore = start > text.startIndex && text[text.index(before: start)] == "\n"
        let hasNewlineAfter = end < text.endIndex && text[end] == "\n"
        if hasNewlineBefore && hasNewlineAfter {
            end = text.index(after: end)
        } else if hasNewlineBefore && end == text.endIndex {
            start = text.index(before: start)
        } else if start == text.startIndex && hasNewlineAfter {
            end = text.index(after: end)
        }
        return text.replacingCharacters(in: start..<end, with: "")
    }

    /// A parsed inline image attachment token inside comment Markdown.
    public struct InlineAttachment: Equatable, Sendable {
        public let label: String
        public let urlString: String
        public let isUploading: Bool
        public let rawMarkdown: String

        public init(label: String, urlString: String, isUploading: Bool, rawMarkdown: String) {
            self.label = label
            self.urlString = urlString
            self.isUploading = isUploading
            self.rawMarkdown = rawMarkdown
        }
    }

    /// Segment of a comment editor string: either plain text or an inline image attachment pill.
    public enum InlineSegment: Equatable, Sendable {
        case text(String)
        case attachment(InlineAttachment)
    }

    private static let inlineAttachmentRegex = try! NSRegularExpression(
        pattern: #"!\[([^\]]*)\]\((https://github\.com/user-attachments/assets/[^\s)]+|#uploading-[A-Za-z0-9-]+)\)"#
    )

    /// Splits Markdown comment text into plain text runs and GitHub image attachment tokens so editors can display
    /// compact inline pills instead of full `user-attachments` URLs while preserving the exact Markdown on submit.
    public static func parseInlineSegments(from text: String) -> [InlineSegment] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        let matches = inlineAttachmentRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [.text(text)] }

        var segments: [InlineSegment] = []
        var cursor = 0
        for match in matches {
            let range = match.range
            if range.location > cursor {
                segments.append(.text(ns.substring(with: NSRange(location: cursor, length: range.location - cursor))))
            }
            let alt = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let urlString = ns.substring(with: match.range(at: 2))
            let raw = ns.substring(with: range)
            let isUploading = urlString.hasPrefix("#uploading-")
            let label: String
            if isUploading {
                label = alt.isEmpty ? "Uploading…" : alt
            } else {
                label = alt.isEmpty ? "Image" : alt
            }
            segments.append(
                .attachment(
                    InlineAttachment(
                        label: label,
                        urlString: urlString,
                        isUploading: isUploading,
                        rawMarkdown: raw
                    )
                )
            )
            cursor = range.location + range.length
        }
        if cursor < ns.length {
            segments.append(.text(ns.substring(from: cursor)))
        }
        return segments
    }

    /// Formats a preview screenshot comment body with optional page URL and viewport attribution.
    public static func formatPreviewComment(
        text: String,
        imageURL: URL,
        filename: String = "preview-screenshot.png",
        pageURL: URL? = nil,
        viewportLabel: String? = nil,
        includePageURL: Bool = true
    ) -> String {
        var parts: [String] = []
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            parts.append(trimmed)
        }
        parts.append(markdown(filename: filename, url: imageURL))
        if includePageURL, let pageURL {
            let label = shortPageLabel(for: pageURL)
            let suffix = viewportLabel.map { " (\($0))" } ?? ""
            parts.append("<sub>Preview: [\(label)](\(pageURL.absoluteString))\(suffix)</sub>")
        }
        return parts.joined(separator: "\n\n")
    }

    /// Short display label for a preview URL: its path + query if non-root, otherwise host.
    public static func shortPageLabel(for url: URL) -> String {
        let path = url.path
        let query = url.query.map { "?\($0)" } ?? ""
        let combined = path + query
        if !combined.isEmpty && combined != "/" {
            return combined
        }
        return url.host ?? url.absoluteString
    }
}

private struct RepositoryIDResponse: Decodable {
    let id: Int
}

private struct AttachmentUploadResponse: Decodable {
    let url: URL
}

extension GitHubClient {
    /// Looks up the numeric GitHub repository ID for `owner/repo` (cached by `ResponseCache`).
    func repositoryID(owner: String, repo: String) async throws -> Int {
        let encodedOwner = Self.encodePath(owner)
        let encodedRepo = Self.encodePath(repo)
        let info: RepositoryIDResponse = try await with(.cacheFirst).rest("/repos/\(encodedOwner)/\(encodedRepo)")
        return info.id
    }

    /// Uploads a binary image attachment to GitHub for use in PR and review comments.
    public func uploadAttachment(
        owner: String,
        repo: String,
        filename: String,
        contentType: String,
        data: Data
    ) async throws -> URL {
        guard !data.isEmpty else {
            throw GitHubError("The image file is empty.", status: 400)
        }
        guard data.count <= CommentAttachment.maxImageBytes else {
            throw GitHubError("Image exceeds GitHub's 10 MB limit.", status: 413)
        }
        guard CommentAttachment.supportedImageMIMEs.contains(contentType) else {
            throw GitHubError("Unsupported image format (\(contentType)).", status: 422)
        }

        let repoID = try await repositoryID(owner: owner, repo: repo)
        let cleanName = (filename as NSString).lastPathComponent
        let effectiveName = cleanName.isEmpty ? "screenshot.png" : cleanName
        guard let url = CommentAttachment.uploadURL(
            base: uploads,
            name: effectiveName,
            contentType: contentType,
            repositoryID: repoID
        ) else {
            throw GitHubError("Invalid attachment upload URL.", status: 400)
        }

        do {
            let (body, _) = try await postBinary(url, accept: "application/json", contentType: contentType, data: data)
            let decoded = try Self.decoder.decode(AttachmentUploadResponse.self, from: body)
            return decoded.url
        } catch let error as GitHubError {
            switch error.status {
            case 404:
                throw GitHubError(
                    "Uploading images requires write access to \(owner)/\(repo) and a user GitHub token.",
                    status: 404
                )
            case 413:
                throw GitHubError("Image exceeds GitHub's 10 MB limit.", status: 413)
            default:
                throw error
            }
        }
    }
}
