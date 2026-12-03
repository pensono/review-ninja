import Foundation

/// Pure helpers for naming and detecting files downloaded in the preview browser.
public enum PreviewDownloadFilename {
    private static let compoundExtensions = [
        "tar.gz", "tar.bz2", "tar.xz", "tar.zst", "tar.lz", "tar.lzma",
    ]

    /// Strips directory components and unsafe names from a browser-suggested filename.
    public static func sanitize(_ suggested: String) -> String {
        let normalized = suggested.replacingOccurrences(of: "\\", with: "/")
        let last = normalized.split(separator: "/").last.map(String.init) ?? ""
        let trimmed = last.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "download"
        }
        return trimmed.replacingOccurrences(of: ":", with: "-")
    }

    /// Splits a filename into its base stem and extension (preserving common compound extensions like `.tar.gz`).
    public static func splitExtension(_ filename: String) -> (stem: String, ext: String) {
        let lower = filename.lowercased()
        for compound in compoundExtensions {
            let suffix = ".\(compound)"
            if lower.hasSuffix(suffix), filename.count > suffix.count {
                let splitIndex = filename.index(filename.endIndex, offsetBy: -suffix.count)
                let stem = String(filename[..<splitIndex])
                let ext = String(filename[filename.index(after: splitIndex)...])
                return (stem, ext)
            }
        }
        if let dot = filename.lastIndex(of: "."), dot != filename.startIndex,
            filename.index(after: dot) < filename.endIndex
        {
            return (String(filename[..<dot]), String(filename[filename.index(after: dot)...]))
        }
        return (filename, "")
    }

    /// Returns a collision-free destination URL inside `directory`, appending ` (1)`, ` (2)`, … as needed.
    public static func uniqueURL(
        in directory: URL,
        suggestedFilename: String,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        let clean = sanitize(suggestedFilename)
        let first = directory.appendingPathComponent(clean, isDirectory: false)
        if !exists(first) { return first }
        let (stem, ext) = splitExtension(clean)
        var n = 1
        while true {
            let name = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            let candidate = directory.appendingPathComponent(name, isDirectory: false)
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    /// Whether an HTTP `Content-Disposition` header requests downloading the response as an attachment.
    public static func isAttachmentContentDisposition(_ header: String?) -> Bool {
        guard let header else { return false }
        let disposition = header.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return disposition == "attachment"
    }
}
