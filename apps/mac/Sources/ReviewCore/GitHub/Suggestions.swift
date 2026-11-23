import Foundation

/// What a custom section's rule field can suggest.
public enum SuggestionKind: Sendable {
    case people, repos, labels
}

/// The entry being typed in comma-separated text: everything after the last comma.
public func typedEntry(_ text: String) -> String {
    let tail = text.lastIndex(of: ",").map { text[text.index(after: $0)...] } ?? text[...]
    return String(tail.drop { $0.isWhitespace })
}

/// `text` with the entry being typed replaced by `value`, ready for the next entry.
public func completeEntry(_ text: String, with value: String) -> String {
    let head = text.lastIndex(of: ",").map { String(text[...$0]) } ?? ""
    return "\(head)\(head.isEmpty ? "" : " ")\(value), "
}

/// The candidates worth offering for the entry being typed, in order: those starting with it (or whose
/// name after a slash does), then those containing it. Entries already listed are left out.
public func matchSuggestions(_ candidates: [String], text: String, limit: Int = 8) -> [String] {
    func key(_ value: some StringProtocol) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return (trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed).lowercased()
    }
    let entry = key(typedEntry(text))
    let taken = Set(text.split(separator: ",", omittingEmptySubsequences: false).dropLast().map(key))
    var seen: Set<String> = []
    var starting: [String] = []
    var containing: [String] = []
    for candidate in candidates {
        let lowered = candidate.lowercased()
        guard !taken.contains(lowered), lowered != entry, seen.insert(lowered).inserted else { continue }
        if entry.isEmpty || lowered.hasPrefix(entry) || lowered.contains("/\(entry)") {
            starting.append(candidate)
        } else if lowered.contains(entry) {
            containing.append(candidate)
        }
    }
    return Array((starting + containing).prefix(limit))
}

/// The repositories to look up labels and people in: those listed, or else the ones seen most often.
public func suggestionRepos(_ listed: [String], seen: [String], limit: Int = 5) -> [String] {
    if !listed.isEmpty { return Array(listed.prefix(limit)) }
    var counts: [String: Int] = [:]
    var order: [String] = []
    for repo in seen {
        if counts[repo] == nil { order.append(repo) }
        counts[repo, default: 0] += 1
    }
    return Array(order.enumerated().sorted { (counts[$0.1]!, -$0.0) > (counts[$1.1]!, -$1.0) }.map(\.1).prefix(limit))
}

extension GitHubClient {
    /// The repositories the viewer can reach, most recently pushed first.
    public func repoSuggestions() async throws -> [String] {
        struct Response: Decodable, Sendable {
            struct Viewer: Decodable, Sendable {
                struct Repositories: Decodable, Sendable {
                    struct Repo: Decodable, Sendable {
                        var nameWithOwner: String
                        var isArchived: Bool
                    }
                    var nodes: [Repo]
                }
                var repositories: Repositories
            }
            var viewer: Viewer
        }
        let query = """
            query {
              viewer {
                repositories(
                  first: 100
                  affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]
                  ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]
                  orderBy: { field: PUSHED_AT, direction: DESC }
                ) {
                  nodes { nameWithOwner isArchived }
                }
              }
            }
            """
        let response = try await graphql(query, as: Response.self)
        return response.viewer.repositories.nodes.filter { !$0.isArchived }.map(\.nameWithOwner)
    }

    /// People whose login matches `query`: those who can be assigned in `repos` first, as they are the
    /// likely authors there, then anyone on GitHub.
    public func peopleSuggestions(_ query: String, repos: [String]) async throws -> [String] {
        guard !query.isEmpty else { return [] }
        struct Login: Decodable, Sendable { var login: String? }
        struct Nodes: Decodable, Sendable { var nodes: [Login] }
        struct Repo: Decodable, Sendable { var assignableUsers: Nodes }
        let aliases = repoAliases(repos)
        let lookups = repos.indices.map {
            "r\($0): repository(owner: $o\($0), name: $n\($0)) { assignableUsers(first: 8, query: $q) { nodes { login } } }"
        }
        let text = """
            query($q: String!, $search: String!\(aliases.declarations.map { ", \($0)" }.joined())) {
              \(lookups.joined(separator: "\n"))
              search(type: USER, query: $search, first: 8) { nodes { ... on User { login } } }
            }
            """
        var variables = aliases.variables
        variables["q"] = .string(query)
        variables["search"] = .string("\(query) in:login")
        let response = try await graphql(text, variables: variables, as: Aliased<Repo, Nodes>.self, allowMissing: true)
        let assignable = repos.indices.flatMap { response.repos["r\($0)"]??.assignableUsers.nodes ?? [] }
        return (assignable + (response.search?.nodes ?? [])).compactMap(\.login)
    }

    /// The labels defined in `repos`, leaving out any repository GitHub cannot find.
    public func labelSuggestions(_ repos: [String]) async throws -> [String] {
        guard !repos.isEmpty else { return [] }
        struct Name: Decodable, Sendable { var name: String }
        struct Labels: Decodable, Sendable { var nodes: [Name] }
        struct Repo: Decodable, Sendable { var labels: Labels }
        let aliases = repoAliases(repos)
        let lookups = repos.indices.map {
            "r\($0): repository(owner: $o\($0), name: $n\($0)) { labels(first: 100) { nodes { name } } }"
        }
        let text = """
            query(\(aliases.declarations.joined(separator: ", "))) {
              \(lookups.joined(separator: "\n"))
            }
            """
        let response = try await graphql(
            text, variables: aliases.variables, as: Aliased<Repo, Labels>.self, allowMissing: true)
        return repos.indices.flatMap { response.repos["r\($0)"]??.labels.nodes.map(\.name) ?? [] }
    }

    /// Variables and declarations for looking up each `owner/name` under an alias of its own.
    private func repoAliases(_ repos: [String]) -> (variables: [String: JSON], declarations: [String]) {
        var variables: [String: JSON] = [:]
        var declarations: [String] = []
        for (index, repo) in repos.enumerated() {
            let parts = repo.split(separator: "/", maxSplits: 1).map(String.init)
            variables["o\(index)"] = .string(parts.first ?? "")
            variables["n\(index)"] = .string(parts.count > 1 ? parts[1] : "")
            declarations.append("$o\(index): String!, $n\(index): String!")
        }
        return (variables, declarations)
    }
}

/// A response holding a repository under each of the aliases `r0`, `r1`, …, and maybe a `search`.
private struct Aliased<Repo: Decodable & Sendable, Search: Decodable & Sendable>: Decodable, Sendable {
    var repos: [String: Repo?] = [:]
    var search: Search?

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        for key in container.allKeys {
            if key.stringValue == "search" {
                search = try container.decode(Search.self, forKey: key)
            } else {
                repos[key.stringValue] = try container.decodeIfPresent(Repo.self, forKey: key)
            }
        }
    }
}
