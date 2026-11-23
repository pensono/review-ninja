import Foundation

/// Repositories bigger than this, compressed, are not downloaded for searching.
private let maxArchiveBytes = 200 * 1024 * 1024
/// Larger files are almost always generated or vendored, and are not searched.
private let maxSearchFileBytes = 1024 * 1024

extension GitHubClient {
    /// Every file of the repository at a commit, sorted by path. Binary and
    /// very large files are listed without text.
    public func repositoryFiles(_ repo: PullRef, sha: String) async throws -> [SearchableFile] {
        let (data, _) = try await restRaw("/repos/\(repo.owner)/\(repo.repo)/tarball/\(sha)", keep: false)
        guard data.count <= maxArchiveBytes else {
            throw GitHubError("This repository is too large to search", status: 413)
        }
        return try await Task.detached(priority: .userInitiated) { try extractTarball(data) }.value
    }
}

/// Unpacks a gzipped tarball as GitHub serves it: everything under one top-level directory.
func extractTarball(_ data: Data) throws -> [SearchableFile] {
    let fileManager = FileManager.default
    let scratch = fileManager.temporaryDirectory.appendingPathComponent("review-ninja-\(UUID().uuidString)")
    try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: scratch) }

    let archive = scratch.appendingPathComponent("archive.tar.gz")
    let root = scratch.appendingPathComponent("files")
    try data.write(to: archive)
    try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    // bsdtar refuses absolute paths and `..` unless told otherwise, so entries stay inside `root`.
    tar.arguments = ["-xzf", archive.path, "-C", root.path, "--strip-components", "1"]
    tar.standardOutput = FileHandle.nullDevice
    tar.standardError = FileHandle.nullDevice
    try tar.run()
    tar.waitUntilExit()
    guard tar.terminationStatus == 0 else {
        throw GitHubError("The repository's files could not be unpacked", status: 500)
    }

    let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
    guard let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
    let prefix = root.standardizedFileURL.path + "/"
    var files: [SearchableFile] = []
    for case let url as URL in walker {
        let values = try url.resourceValues(forKeys: Set(keys))
        guard values.isRegularFile == true else { continue }
        let path = String(url.standardizedFileURL.path.dropFirst(prefix.count))
        if (values.fileSize ?? 0) > maxSearchFileBytes {
            files.append(SearchableFile(path: path, text: nil))
            continue
        }
        let contents = try Data(contentsOf: url)
        files.append(SearchableFile(path: path, text: isBinary(contents) ? nil : String(decoding: contents, as: UTF8.self)))
    }
    return files.sorted { $0.path < $1.path }
}

/// The files of recently searched commits, so that each is downloaded once.
public actor RepositoryFilesCache {
    public static let shared = RepositoryFilesCache()
    private static let capacity = 3

    private var entries: [(key: String, task: Task<[SearchableFile], Error>)] = []

    public func files(
        _ repo: PullRef, sha: String, load: @escaping @Sendable () async throws -> [SearchableFile]
    ) async throws -> [SearchableFile] {
        let key = "\(repo.owner)/\(repo.repo)@\(sha)"
        let task: Task<[SearchableFile], Error>
        if let index = entries.firstIndex(where: { $0.key == key }) {
            task = entries.remove(at: index).task
        } else {
            task = Task { try await load() }
        }
        entries.append((key, task))
        if entries.count > Self.capacity { entries.removeFirst() }
        do {
            return try await task.value
        } catch {
            entries.removeAll { $0.key == key }
            throw error
        }
    }
}
