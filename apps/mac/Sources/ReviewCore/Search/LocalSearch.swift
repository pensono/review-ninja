import Foundation

/// Thread-safe cancellation handle that also terminates any active grep subprocess.
public final class SearchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        let active = process
        process = nil
        lock.unlock()
        active?.terminate()
    }

    fileprivate func attach(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return false }
        self.process = process
        return true
    }

    fileprivate func detach(_ process: Process) {
        lock.lock()
        if self.process === process { self.process = nil }
        lock.unlock()
    }
}

private enum GrepOutcome {
    case paths([String])
    case unsupported
}

private func isASCIIWordCharacter(_ character: Character?) -> Bool {
    guard let scalar = character?.unicodeScalars.first, character?.unicodeScalars.count == 1 else { return false }
    let value = scalar.value
    return (value >= 0x30 && value <= 0x39)
        || (value >= 0x41 && value <= 0x5A)
        || (value >= 0x61 && value <= 0x7A)
        || value == 0x5F
}

extension Checkout {
    private static let rgPath: String? = {
        let candidates = ["/opt/homebrew/bin/rg", "/usr/local/bin/rg", "/usr/bin/rg"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = "\(dir)/rg"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }()

    /// Searches tracked and untracked non-ignored files in a local checkout.
    ///
    /// Uses `rg` (when available) or `git grep` to quickly narrow to matching file paths, then runs `searchText`
    /// on just those files so highlight offsets, context, dedenting, and truncation match pull-request search.
    public static func search(
        in folder: String,
        query: SearchQuery,
        context: Int,
        maxMatches: Int = maxSearchMatches,
        cancellation: SearchCancellation? = nil
    ) throws -> SearchResults {
        var results = SearchResults()
        guard let regex = try compileQuery(query) else { return results }
        let context = max(0, min(maxSearchContext, context))
        let root = try root(of: folder)
        guard let realRoot = realPath(root) else { return results }
        if cancellation?.isCancelled == true { return results }

        let candidates = try matchingPaths(in: root, query: query, cancellation: cancellation)
        if cancellation?.isCancelled == true { return results }

        for relativePath in candidates {
            if cancellation?.isCancelled == true { break }
            guard isSafePath(relativePath) else { continue }
            guard let real = realPath((root as NSString).appendingPathComponent(relativePath)),
                real.hasPrefix(realRoot + "/"),
                let info = try? FileManager.default.attributesOfItem(atPath: real),
                info[.type] as? FileAttributeType == .typeRegular
            else { continue }
            if (info[.size] as? Int ?? 0) > maxTextBytes {
                results.skippedFiles += 1
                continue
            }
            guard let data = FileManager.default.contents(atPath: real) else { continue }
            guard let text = content(data).text else {
                results.skippedFiles += 1
                continue
            }
            if results.matchCount >= maxMatches {
                if regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
                    results.truncated = true
                    break
                }
                continue
            }
            guard
                let found = searchText(
                    path: relativePath, text: text, regex: regex, context: context,
                    budget: maxMatches - results.matchCount)
            else { continue }
            results.files.append(found.file)
            results.matchCount += found.file.matchCount
            if found.cut {
                results.truncated = true
                break
            }
        }
        return results
    }

    /// Finds candidate definitions for `token` in a local checkout using `rg` or `git grep` to narrow files first.
    public static func findDefinitions(
        in folder: String,
        token: SymbolToken,
        currentPath: String,
        currentLine: Int? = nil,
        currentText: String? = nil,
        cancellation: SearchCancellation? = nil
    ) throws -> DefinitionResult {
        let root = try root(of: folder)
        guard let realRoot = realPath(root) else { return DefinitionResult() }
        if cancellation?.isCancelled == true { return DefinitionResult() }

        func readSafeFile(_ relativePath: String) -> String? {
            guard isSafePath(relativePath) else { return nil }
            guard let real = realPath((root as NSString).appendingPathComponent(relativePath)),
                real.hasPrefix(realRoot + "/"),
                let info = try? FileManager.default.attributesOfItem(atPath: real),
                info[.type] as? FileAttributeType == .typeRegular,
                (info[.size] as? Int ?? 0) <= maxTextBytes,
                let data = FileManager.default.contents(atPath: real)
            else { return nil }
            return content(data).text
        }

        let sourceText = currentText ?? readSafeFile(currentPath) ?? ""

        var candidatePaths = Set<String>()
        if !currentPath.isEmpty { candidatePaths.insert(currentPath) }

        // Resolve import paths against repository file list when clicking an import path or imported binding.
        let imports = extractImports(from: sourceText, path: currentPath)
        let relevantSpecifiers: [String] =
            if token.isImportPath {
                [token.name]
            } else {
                imports.compactMap { binding -> String? in
                    if !token.isMemberAccess, binding.localName == token.name { return binding.specifier }
                    if token.isMemberAccess, let q = token.qualifier, binding.isNamespace, binding.localName == q {
                        return binding.specifier
                    }
                    return nil
                }
            }

        var repoPaths: Set<String> = []
        if !relevantSpecifiers.isEmpty {
            let lsArgs = ["-c", "core.quotepath=off", "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
            if case .paths(let listed) = runGrep(
                executable: gitPath, directory: root, arguments: lsArgs, cancellation: cancellation)
            {
                repoPaths = Set(listed)
            }
            for spec in relevantSpecifiers {
                for resolved in resolveImportPaths(specifier: spec, from: currentPath, knownPaths: repoPaths) {
                    candidatePaths.insert(resolved)
                }
            }
        }

        if !token.isImportPath {
            let symbols = extraDefinitionSymbols(for: token, currentPath: currentPath, currentText: sourceText)
            for sym in symbols {
                if cancellation?.isCancelled == true { return DefinitionResult() }
                let query = SearchQuery(text: sym, matchCase: true, wholeWord: true, regex: false)
                let matched = try matchingPaths(in: root, query: query, cancellation: cancellation)
                candidatePaths.formUnion(matched)
            }
        }

        if cancellation?.isCancelled == true { return DefinitionResult() }

        // Read candidate files (and include any other known repo paths with nil text so import resolution knows them).
        var searchable: [SearchableFile] = []
        searchable.reserveCapacity(max(candidatePaths.count, repoPaths.count))
        for relativePath in candidatePaths.sorted() {
            if cancellation?.isCancelled == true { return DefinitionResult() }
            if relativePath == currentPath {
                searchable.append(SearchableFile(path: relativePath, text: sourceText))
            } else if let text = readSafeFile(relativePath) {
                searchable.append(SearchableFile(path: relativePath, text: text))
            }
        }
        // Follow barrel re-exports if any resolved import file is an index/barrel pointing to another file.
        if !repoPaths.isEmpty {
            for path in repoPaths where !candidatePaths.contains(path) {
                searchable.append(SearchableFile(path: path, text: nil))
            }
        }

        return ReviewCore.findDefinitions(
            in: searchable,
            token: token,
            currentPath: currentPath,
            currentLine: currentLine,
            currentText: sourceText)
    }

    private static func matchingPaths(
        in root: String, query: SearchQuery, cancellation: SearchCancellation?
    ) throws -> [String] {
        let canUseWordFlag =
            !query.regex && query.wholeWord
            && isASCIIWordCharacter(query.text.first)
            && isASCIIWordCharacter(query.text.last)

        if let rgPath {
            var args = [
                "--no-config", "--color=never", "--files-with-matches", "--null", "--no-messages",
                "--hidden", "--glob", "!.git", "--max-filesize", "\(maxTextBytes)",
            ]
            if !query.regex { args.append("--fixed-strings") }
            if !query.matchCase { args.append("--ignore-case") }
            if canUseWordFlag { args.append("--word-regexp") }
            args += ["-e", query.text, "--", "."]

            switch runGrep(executable: rgPath, directory: root, arguments: args, cancellation: cancellation) {
            case .paths(let paths): return paths
            case .unsupported: break
            }
        }

        if cancellation?.isCancelled == true { return [] }

        var gitArgs = ["-c", "core.quotepath=off", "grep", "-l", "-z", "--untracked", "-I"]
        gitArgs.append(query.regex ? "-P" : "-F")
        if !query.matchCase { gitArgs.append("-i") }
        if canUseWordFlag { gitArgs.append("-w") }
        gitArgs += ["-e", query.text, "--"]

        switch runGrep(executable: gitPath, directory: root, arguments: gitArgs, cancellation: cancellation) {
        case .paths(let paths): return paths
        case .unsupported: break
        }

        if cancellation?.isCancelled == true { return [] }

        // Fallback when grep cannot evaluate a complex regex (e.g. lookarounds on a git without PCRE2).
        let lsArgs = ["-c", "core.quotepath=off", "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
        switch runGrep(executable: gitPath, directory: root, arguments: lsArgs, cancellation: cancellation) {
        case .paths(let paths): return paths
        case .unsupported: return []
        }
    }

    private static func runGrep(
        executable: String, directory: String, arguments: [String], cancellation: SearchCancellation?
    ) -> GrepOutcome {
        if cancellation?.isCancelled == true { return .paths([]) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = environment

        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice

        guard cancellation?.attach(process) ?? true else { return .paths([]) }
        defer { cancellation?.detach(process) }

        do {
            try process.run()
        } catch {
            return .unsupported
        }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            _ = errors.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()

        if cancellation?.isCancelled == true { return .paths([]) }
        switch process.terminationStatus {
        case 0:
            let paths = data.split(separator: 0).compactMap { slice -> String? in
                var text = String(decoding: slice, as: UTF8.self)
                if text.hasPrefix("./") { text = String(text.dropFirst(2)) }
                return text.isEmpty ? nil : text
            }
            return .paths(paths.sorted())
        case 1:
            return .paths([])
        default:
            return .unsupported
        }
    }
}
