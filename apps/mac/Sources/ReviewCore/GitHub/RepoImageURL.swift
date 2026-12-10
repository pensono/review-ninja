import Foundation

/// A GitHub repository file URL embedded in Markdown (for example `github.com/<owner>/<repo>/blob/<ref>/<path>?raw=true`,
/// `github.com/<owner>/<repo>/raw/<ref>/<path>`, or `raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>`).
///
/// Unauthenticated requests to private repository blob/raw URLs return 404, so Review Ninja fetches them
/// through GitHub's authenticated Contents API (`GET /repos/<owner>/<repo>/contents/<path>?ref=<ref>`).
public struct GitHubRepoImageURL: Equatable, Hashable, Sendable {
    public let owner: String
    public let repo: String
    public let ref: String
    public let path: String
    /// True when the source URL already pointed at `raw.githubusercontent.com`.
    public let isRawHost: Bool

    public init(owner: String, repo: String, ref: String, path: String, isRawHost: Bool) {
        self.owner = owner
        self.repo = repo
        self.ref = ref
        self.path = path
        self.isRawHost = isRawHost
    }

    /// Whether `ref` looks like a full 40-character hexadecimal commit SHA (immutable).
    public var isCommitSHA: Bool {
        ref.count == 40 && ref.allSatisfy(\.isHexDigit)
    }

    /// Candidate `(ref, path)` splits to handle branch names containing slashes (e.g. `feat/foo/docs/a.png`).
    /// Always starts with the primary `(ref, path)` and, for non-SHA refs, yields up to `maxExtraSplits`
    /// progressively longer refs by shifting leading segments from `path` into `ref`.
    public func candidateSplits(maxExtraSplits: Int = 3) -> [(ref: String, path: String)] {
        var splits: [(ref: String, path: String)] = [(ref, path)]
        guard !isCommitSHA, maxExtraSplits > 0 else { return splits }

        let segments = path.split(separator: "/").map(String.init)
        guard segments.count > 1 else { return splits }

        let extraCount = min(maxExtraSplits, segments.count - 1)
        var currentRef = ref
        for i in 0..<extraCount {
            currentRef += "/" + segments[i]
            let remainingPath = segments[(i + 1)...].joined(separator: "/")
            splits.append((currentRef, remainingPath))
        }
        return splits
    }

    /// Parses a GitHub repository blob/raw URL into its `(owner, repo, ref, path)` components.
    ///
    /// Returns `nil` for non-GitHub URLs, pre-signed `raw.githubusercontent.com` URLs carrying a `token`
    /// query parameter, invalid owner/repo names, empty refs/paths, or paths containing `..` traversal segments.
    public static func parse(_ url: URL) -> GitHubRepoImageURL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased()
        else { return nil }

        let isRawHost: Bool
        switch host {
        case "github.com", "www.github.com":
            isRawHost = false
        case "raw.githubusercontent.com":
            isRawHost = true
        default:
            return nil
        }

        if isRawHost,
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           components.queryItems?.contains(where: { $0.name.lowercased() == "token" && !($0.value ?? "").isEmpty }) == true
        {
            return nil
        }

        // Split the raw percent-encoded path so `%2F` inside a segment is not misread as a separator,
        // then percent-decode each segment individually.
        let rawPath = url.path(percentEncoded: true)
        let rawSegments = rawPath.split(separator: "/", omittingEmptySubsequences: true)
        var segments: [String] = []
        segments.reserveCapacity(rawSegments.count)
        for seg in rawSegments {
            guard let decoded = String(seg).removingPercentEncoding, !decoded.isEmpty else { return nil }
            segments.append(decoded)
        }

        let owner: String
        let repo: String
        let restStart: Int

        if isRawHost {
            guard segments.count >= 4 else { return nil }
            owner = segments[0]
            repo = segments[1]
            restStart = 2
        } else {
            guard segments.count >= 5 else { return nil }
            owner = segments[0]
            repo = segments[1]
            let kind = segments[2]
            guard kind == "blob" || kind == "raw" else { return nil }
            restStart = 3
        }

        guard isValidGitHubName(owner), isValidGitHubName(repo) else { return nil }

        let rest = Array(segments[restStart...])
        let ref: String
        let pathSegments: [String]

        if rest.count >= 4, rest[0] == "refs", rest[1] == "heads" || rest[1] == "tags" {
            ref = "\(rest[0])/\(rest[1])/\(rest[2])"
            pathSegments = Array(rest[3...])
        } else if rest.count >= 2 {
            ref = rest[0]
            pathSegments = Array(rest[1...])
        } else {
            return nil
        }

        guard !ref.isEmpty,
              !pathSegments.isEmpty,
              !pathSegments.contains("."),
              !pathSegments.contains(".."),
              !ref.contains("..")
        else { return nil }

        let path = pathSegments.joined(separator: "/")
        return GitHubRepoImageURL(owner: owner, repo: repo, ref: ref, path: path, isRawHost: isRawHost)
    }

    private static func isValidGitHubName(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-" || scalar == "_" || scalar == "."
        }
    }
}
