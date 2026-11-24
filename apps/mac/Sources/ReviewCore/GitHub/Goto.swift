import Foundation

/// The longest query GitHub's search accepts.
private let queryLimit = 256
private let textLimit = 120

private func repoName(_ ref: PullRef) -> String { "\(ref.owner)/\(ref.repo)" }

/// The repositories to search, each once: the open pull request's first, then those of `pulls` in their order.
public func gotoRepos(current: PullRef?, pulls: [PullSummary]) -> [String] {
    var seen = Set<String>()
    return ([current].compactMap { $0 } + pulls.map(\.ref)).map(repoName).filter {
        seen.insert($0.lowercased()).inserted
    }
}

/// Searches for pull requests in `repos` matching `text`, which is a number or a few words. GitHub matches a
/// number against pull request numbers as well as text. A query holds only so many repositories, so many
/// repositories take several queries.
public func gotoQueries(_ text: String, repos: [String]) -> [String] {
    var words = text.trimmingCharacters(in: .whitespaces)
    if words.hasPrefix("#"), words.dropFirst().first?.isNumber == true { words.removeFirst() }
    words = String(words.prefix(textLimit))
    guard !words.isEmpty, !repos.isEmpty else { return [] }
    let base = "is:pr \(words) sort:updated-desc"
    var queries: [String] = []
    var query = base
    for repo in repos {
        let qualifier = " repo:\(repo)"
        if query != base, query.count + qualifier.count > queryLimit {
            queries.append(query)
            query = base
        }
        query += qualifier
    }
    queries.append(query)
    return queries
}

/// The pull request number `text` is, as in "1417" or "#1417".
public func gotoNumber(_ text: String) -> Int? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    let digits = trimmed.hasPrefix("#") ? trimmed.dropFirst() : Substring(trimmed)
    guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return Int(digits)
}

/// The pull requests among `pulls`, those already at hand, that match `text` without asking GitHub: for a number,
/// those whose number starts with it; otherwise those whose repository, number and title hold every word.
public func matchKnownPulls(_ text: String, pulls: [PullSummary], current: PullRef?) -> [PullSummary] {
    let query = text.trimmingCharacters(in: .whitespaces).lowercased()
    guard !query.isEmpty else { return [] }
    let matches: [PullSummary]
    if let number = gotoNumber(query) {
        matches = pulls.filter { String($0.ref.number).hasPrefix(String(number)) }
    } else {
        let words = query.split(whereSeparator: \.isWhitespace)
        matches = pulls.filter { pull in
            let haystack = "\(pull.ref.description) \(pull.title)".lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }
    return sortGotoResults(matches, current: current, text: query)
}

/// Each pull request once, the first of any repeated. When `text` is a number, those numbered so come first, ahead
/// of those that only mention it. Then those in the open pull request's repository, then the rest, newest first.
public func sortGotoResults(_ pulls: [PullSummary], current: PullRef?, text: String = "") -> [PullSummary] {
    var seen = Set<String>()
    let unique = pulls.filter { seen.insert($0.id).inserted }
    let here = current.map { repoName($0).lowercased() }
    let number = gotoNumber(text)
    func rank(_ pull: PullSummary) -> Int {
        (pull.ref.number == number ? 0 : 2) + (repoName(pull.ref).lowercased() == here ? 0 : 1)
    }
    return unique.sorted { a, b in
        rank(a) != rank(b) ? rank(a) < rank(b) : a.updatedAt > b.updatedAt
    }
}

extension GitHubClient {
    /// Pull requests in `repos` matching a number or a few words, to go to one.
    public func gotoPulls(_ text: String, repos: [String], current: PullRef?) async throws -> [PullSummary] {
        let pulls = try await withThrowingTaskGroup(of: [PullSummary].self) { group in
            for query in gotoQueries(text, repos: repos) {
                group.addTask { try await self.searchPulls(query).pulls }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        return Array(sortGotoResults(pulls, current: current, text: text).prefix(50))
    }
}
