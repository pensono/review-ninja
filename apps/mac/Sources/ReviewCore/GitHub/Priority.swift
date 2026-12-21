import Foundation

/// What puts a pull request in a custom section. Any one rule is enough.
public struct PriorityRules: Codable, Equatable, Sendable {
    /// Your review was requested by name, not through a team.
    public var requestedByName = false
    /// Logins whose open pull requests all count, drafts included.
    public var people: [String] = []
    /// `owner/repo` names whose open pull requests all count, drafts included.
    public var repos: [String] = []
    /// Labels that make a pull request waiting for your review count.
    public var labels: [String] = []
    /// Any GitHub search, for whatever the rules above cannot say.
    public var query = ""

    public init(
        requestedByName: Bool = false, people: [String] = [], repos: [String] = [], labels: [String] = [],
        query: String = ""
    ) {
        self.requestedByName = requestedByName
        self.people = people
        self.repos = repos
        self.labels = labels
        self.query = query
    }

    public var isEmpty: Bool {
        !requestedByName && people.isEmpty && repos.isEmpty && labels.isEmpty
            && query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// One GitHub search per rule; a pull request matching any of them is high priority.
    /// Each person gets a search of their own, as repeated `author:` qualifiers do not
    /// reliably mean "any of".
    public var queries: [String] {
        let base = "is:pr is:open archived:false"
        let waiting = "\(base) review-requested:@me"
        let sort = "sort:updated-desc"
        var queries: [String] = []
        if requestedByName { queries.append("\(base) user-review-requested:@me \(sort)") }
        for person in people { queries.append("\(base) author:\(person) \(sort)") }
        if !repos.isEmpty {
            queries.append("\(base) \(repos.map { repoSearchQualifier($0) }.joined(separator: " ")) \(sort)")
        }
        if !labels.isEmpty {
            queries.append("\(waiting) label:\(labels.map { "\"\($0)\"" }.joined(separator: ",")) \(sort)")
        }
        let query = query.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            let sorted = query.range(of: #"\bsort:"#, options: .regularExpression) != nil
            queries.append("\(base) \(query)\(sorted ? "" : " \(sort)")")
        }
        return queries
    }
}

/// Logins from text such as "@alice, bob".
public func parsePeople(_ text: String) -> [String] {
    unique(
        words(text)
            .map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }
            .filter { $0.wholeMatch(#"[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\[bot\])?"#) })
}

/// Whether a repository entry represents all repositories in an organization (`"owner/*"`).
public func isOrgScope(_ entry: String) -> Bool {
    entry.hasSuffix("/*") && entry.count > 2
}

/// The organization login for an `"owner/*"` entry, or `nil` for a single repository.
public func orgScopeName(_ entry: String) -> String? {
    isOrgScope(entry) ? String(entry.dropLast(2)) : nil
}

/// GitHub search qualifier for a repository (`repo:owner/name`) or organization (`org:owner`), optionally negated.
public func repoSearchQualifier(_ entry: String, exclude: Bool = false) -> String {
    let prefix = exclude ? "-" : ""
    if let org = orgScopeName(entry) {
        return "\(prefix)org:\(org)"
    }
    return "\(prefix)repo:\(entry)"
}

/// `owner/repo` or `owner/*` (or `org:owner`) entries from text, ignoring anything else.
public func parseRepos(_ text: String) -> [String] {
    unique(
        words(text).compactMap { word -> String? in
            if word.lowercased().hasPrefix("org:") {
                let org = String(word.dropFirst(4))
                return org.wholeMatch(#"[\w.-]+"#) ? "\(org)/*" : nil
            }
            if word.wholeMatch(#"[\w.-]+/\*"#) || word.wholeMatch(#"[\w.-]+/[\w.-]+"#) {
                return word
            }
            return nil
        })
}

/// Labels from comma-separated text; a label may contain spaces but not quotes.
public func parseLabels(_ text: String) -> [String] {
    unique(
        text.split(separator: ",")
            .map { $0.replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
}

private func words(_ text: String) -> [String] {
    text.split { $0 == "," || $0.isWhitespace }.map(String.init)
}

private func unique(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.filter { seen.insert($0).inserted }
}

extension String {
    fileprivate func wholeMatch(_ pattern: String) -> Bool {
        range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }
}

/// Several searches' results as one list: each pull request once, the most recently
/// updated first. The total is a lower bound when a search had more than it returned.
func mergeSearches(_ results: [(total: Int, pulls: [PullSummary])], limit: Int) -> (total: Int, pulls: [PullSummary]) {
    var byID: [String: PullSummary] = [:]
    for result in results { for pull in result.pulls { byID[pull.id] = pull } }
    let pulls = byID.values.sorted { $0.updatedAt > $1.updatedAt }
    let total = max(pulls.count, results.map(\.total).max() ?? 0)
    return (total, Array(pulls.prefix(limit)))
}
