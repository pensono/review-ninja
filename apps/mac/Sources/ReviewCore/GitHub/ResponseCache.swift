import CryptoKit
import Foundation
import os

/// GitHub's answers kept on disk, so the app can show what it saw last time before GitHub answers again.
/// Entries are files named for a hash of the request, whose modification date is when they were last used.
/// The least recently used go first once the total passes `limit`, and any unused for `maxAge` are never read.
public actor ResponseCache {
    struct Entry: Codable {
        var headers: [String: String]
        var body: Data
    }

    struct CachedReviewerCandidates: Codable, Sendable {
        var candidates: [ReviewerCandidate]
        var updatedAt: Date
    }

    private struct MemoryState: Sendable {
        var details: [PullRef: PullDetail] = [:]
        var detailOrder: [PullRef] = []
        var summaries: [PullRef: PullSummary] = [:]
        var reviewerCandidates: [String: CachedReviewerCandidates] = [:]
    }

    private let directory: URL
    private let limit: Int
    private let maxAge: TimeInterval
    private var pruneScheduled = false
    private let memory = OSAllocatedUnfairLock(initialState: MemoryState())
    private static let detailMemoryLimit = 30

    public init(directory: URL, limit: Int = 300 << 20, maxAge: TimeInterval = 30 * 86_400) {
        self.directory = directory
        self.limit = limit
        self.maxAge = maxAge
    }

    /// Indexes synced summaries in memory so opening a known PR can hydrate immediately before full detail loads.
    public nonisolated func recordSummaries(_ summaries: [PullSummary]) {
        guard !summaries.isEmpty else { return }
        memory.withLock { state in
            for summary in summaries {
                state.summaries[summary.ref] = summary
            }
        }
    }

    /// Keeps a full `PullDetail` in memory so revisiting an opened PR renders synchronously with zero loading flash.
    public nonisolated func recordPull(_ detail: PullDetail) {
        guard !detail.isPartial else { return }
        let ref = detail.summary.ref
        memory.withLock { state in
            state.details[ref] = detail
            state.summaries[ref] = detail.summary
            state.detailOrder.removeAll { $0 == ref }
            state.detailOrder.append(ref)
            while state.detailOrder.count > Self.detailMemoryLimit {
                let evicted = state.detailOrder.removeFirst()
                state.details.removeValue(forKey: evicted)
            }
        }
    }

    /// Synchronously returns the best known state for `ref`: the full cached `PullDetail` if already synced,
    /// otherwise a partial `PullDetail` seeded from a synced `PullSummary`, or `nil` if unknown.
    public nonisolated func pull(
        for ref: PullRef,
        viewerLogin: String? = nil,
        fallbackSummary: PullSummary? = nil
    ) -> PullDetail? {
        memory.withLock { state in
            if let cached = state.details[ref] {
                return cached
            }
            if let summary = state.summaries[ref] ?? fallbackSummary {
                return .partial(from: summary, viewerLogin: viewerLogin)
            }
            return nil
        }
    }

    /// Normalizes a repository key (`owner/repo`) for repo-scoped caches.
    public static func repoKey(owner: String, repo: String) -> String {
        "\(owner.lowercased())/\(repo.lowercased())"
    }

    private static func reviewerCandidatesFileName(for repoKey: String) -> String {
        var hash = SHA256()
        hash.update(data: Data("reviewers:".utf8))
        hash.update(data: Data(repoKey.utf8))
        return "reviewers-" + hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Synchronously returns cached reviewer candidates for `owner/repo` from memory or disk, or nil if absent/expired.
    public nonisolated func reviewerCandidates(
        owner: String,
        repo: String
    ) -> (candidates: [ReviewerCandidate], updatedAt: Date)? {
        let key = Self.repoKey(owner: owner, repo: repo)
        if let hit = memory.withLock({ $0.reviewerCandidates[key] }) {
            return (hit.candidates, hit.updatedAt)
        }
        let path = directory.appending(path: Self.reviewerCandidatesFileName(for: key))
        guard let values = try? path.resourceValues(forKeys: [.contentModificationDateKey]),
            let modified = values.contentModificationDate, Date.now.timeIntervalSince(modified) < maxAge,
            let data = try? Data(contentsOf: path),
            let decoded = try? JSONDecoder().decode(CachedReviewerCandidates.self, from: data)
        else { return nil }
        memory.withLock { $0.reviewerCandidates[key] = decoded }
        return (decoded.candidates, decoded.updatedAt)
    }

    /// Keeps reviewer candidates for `owner/repo` in memory immediately and persists them to disk asynchronously.
    public nonisolated func recordReviewerCandidates(
        _ candidates: [ReviewerCandidate],
        owner: String,
        repo: String,
        updatedAt: Date = .now
    ) {
        let key = Self.repoKey(owner: owner, repo: repo)
        let entry = CachedReviewerCandidates(candidates: candidates, updatedAt: updatedAt)
        memory.withLock { $0.reviewerCandidates[key] = entry }
        Task { await self.writeReviewerCandidates(entry, for: key) }
    }

    func writeReviewerCandidates(_ entry: CachedReviewerCandidates, for key: String) {
        guard let data = try? JSONEncoder().encode(entry), data.count < limit / 4 else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file(Self.reviewerCandidatesFileName(for: key)), options: .atomic)
        } catch {
            Logger.cache.error("Could not keep reviewer candidates: \(error.localizedDescription, privacy: .public)")
            return
        }
        schedulePrune()
    }

    /// The app's cache. The folder name carries a format version: bump it when what is kept changes shape.
    public static let standard: ResponseCache = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let bundle = Bundle.main.bundleIdentifier ?? "ReviewNinja"
        return ResponseCache(directory: caches.appending(path: bundle).appending(path: "GitHub-1"))
    }()

    /// Identifies a request by everything that shapes the answer except who is asking.
    static func key(for request: URLRequest) -> String {
        var hash = SHA256()
        let parts = [
            request.httpMethod ?? "GET", request.url?.absoluteString ?? "",
            request.value(forHTTPHeaderField: "Accept") ?? "",
        ]
        for part in parts {
            hash.update(data: Data(part.utf8))
            hash.update(data: Data([0]))
        }
        if let body = request.httpBody { hash.update(data: body) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ key: String) -> URL { directory.appending(path: key) }

    func response(for key: String, url: URL) -> (Data, HTTPURLResponse)? {
        let file = file(key)
        guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
            let modified = values.contentModificationDate, Date.now.timeIntervalSince(modified) < maxAge,
            let data = try? Data(contentsOf: file),
            let entry = try? PropertyListDecoder().decode(Entry.self, from: data),
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: entry.headers)
        else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path)
        return (entry.body, response)
    }

    func store(_ body: Data, headers: [String: String], for key: String) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(Entry(headers: headers, body: body)), data.count < limit / 4 else {
            Logger.cache.debug("Not keeping an answer of \(body.count, privacy: .public) bytes")
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file(key), options: .atomic)
        } catch {
            // A full disk only means this answer is fetched again next time.
            Logger.cache.error("Could not keep an answer: \(error.localizedDescription, privacy: .public)")
            return
        }
        schedulePrune()
    }

    public func removeAll() {
        memory.withLock { $0 = MemoryState() }
        try? FileManager.default.removeItem(at: directory)
        Logger.cache.notice("Removed everything kept")
    }

    private func schedulePrune() {
        guard !pruneScheduled else { return }
        pruneScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(5))
            prune()
        }
    }

    func prune() {
        pruneScheduled = false
        let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return }
        let entries = files.compactMap { file -> CacheFile? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)), let used = values.contentModificationDate
            else { return nil }
            return CacheFile(name: file.lastPathComponent, size: values.totalFileAllocatedSize ?? 0, usedAt: used)
        }
        let dropped = Self.overLimit(entries, now: .now, limit: limit, maxAge: maxAge)
        for name in dropped {
            try? FileManager.default.removeItem(at: file(name))
        }
        if !dropped.isEmpty {
            let counts = "\(dropped.count) of \(entries.count)"
            Logger.cache.info("Dropped \(counts, privacy: .public) kept answers")
        }
    }

    struct CacheFile: Equatable {
        var name: String
        var size: Int
        var usedAt: Date
    }

    /// The files to drop so that what remains fits in `limit`, least recently used first, along with any unused
    /// for `maxAge`.
    static func overLimit(_ files: [CacheFile], now: Date, limit: Int, maxAge: TimeInterval) -> [String] {
        var total = 0
        var dropped: [String] = []
        for file in files.sorted(by: { $0.usedAt > $1.usedAt }) {
            total += file.size
            if total > limit || now.timeIntervalSince(file.usedAt) >= maxAge { dropped.append(file.name) }
        }
        return dropped
    }
}
