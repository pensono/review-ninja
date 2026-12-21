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
    /// The organizations (`"org/*"`) and repositories (`"owner/repo"`) the viewer can reach, most recently pushed first.
    public func repoSuggestions() async throws -> [String] {
        struct Response: Decodable, Sendable {
            struct Viewer: Decodable, Sendable {
                struct OrgNodes: Decodable, Sendable {
                    struct Org: Decodable, Sendable { var login: String }
                    var nodes: [Org]
                }
                struct Repositories: Decodable, Sendable {
                    struct Owner: Decodable, Sendable {
                        var __typename: String
                        var login: String
                    }
                    struct Repo: Decodable, Sendable {
                        var nameWithOwner: String
                        var isArchived: Bool
                        var owner: Owner?
                    }
                    var nodes: [Repo]
                }
                var organizations: OrgNodes
                var repositories: Repositories
            }
            var viewer: Viewer
        }
        let query = """
            query {
              viewer {
                organizations(first: 100) {
                  nodes { login }
                }
                repositories(
                  first: 100
                  affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]
                  ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]
                  orderBy: { field: PUSHED_AT, direction: DESC }
                ) {
                  nodes { nameWithOwner isArchived owner { __typename login } }
                }
              }
            }
            """
        let response = try await graphql(query, as: Response.self)
        let activeRepos = response.viewer.repositories.nodes.filter { !$0.isArchived }
        var seenOrgs = Set<String>()
        var orgs: [String] = []
        // Orgs seen on recently pushed repos first (most active orgs at top), then remaining viewer orgs.
        for repo in activeRepos {
            if let owner = repo.owner, owner.__typename == "Organization",
                seenOrgs.insert(owner.login.lowercased()).inserted
            {
                orgs.append("\(owner.login)/*")
            }
        }
        for org in response.viewer.organizations.nodes {
            if seenOrgs.insert(org.login.lowercased()).inserted {
                orgs.append("\(org.login)/*")
            }
        }
        return orgs + activeRepos.map(\.nameWithOwner)
    }

    /// People associated with `repos`, unified on `ReviewerCandidate`: assignable collaborators and members
    /// of each repository's organization first (`.org`), then other repository participants (`.participant`).
    public func repoPeopleCandidates(_ repos: [String]) async throws -> [ReviewerCandidate] {
        guard !repos.isEmpty else { return [] }
        struct UserNode: Decodable, Sendable {
            var login: String?
            var name: String?
            var avatarUrl: URL?
        }
        struct Nodes: Decodable, Sendable { var nodes: [UserNode] }
        struct OwnerOrg: Decodable, Sendable {
            var __typename: String
            var login: String?
        }
        struct Repo: Decodable, Sendable {
            var owner: OwnerOrg?
            var assignableUsers: Nodes
            var mentionableUsers: Nodes
        }
        struct OrgMembersResponse: Decodable, Sendable {
            struct PageInfo: Decodable, Sendable {
                var hasNextPage: Bool
                var endCursor: String?
            }
            struct PagedUsers: Decodable, Sendable {
                var pageInfo: PageInfo
                var nodes: [UserNode]
            }
            struct Org: Decodable, Sendable { var membersWithRole: PagedUsers? }
            var organization: Org?
        }

        let aliases = repoAliases(repos)
        let lookups = repos.indices.map {
            """
            r\($0): repository(owner: $o\($0), name: $n\($0)) {
              owner { __typename ... on Organization { login } }
              assignableUsers(first: 100) { nodes { login name avatarUrl(size: 64) } }
              mentionableUsers(first: 100) { nodes { login name avatarUrl(size: 64) } }
            }
            """
        }
        let text = """
            query(\(aliases.declarations.joined(separator: ", "))) {
              \(lookups.joined(separator: "\n"))
            }
            """
        let response = try await graphql(
            text, variables: aliases.variables, as: Aliased<Repo, Nodes>.self, allowMissing: true)

        var orgLogins: [String] = []
        var seenOrgs: Set<String> = []
        var assignable: [UserNode] = []
        var participants: [UserNode] = []
        for idx in repos.indices {
            guard let repo = response.repos["r\(idx)"] ?? nil else { continue }
            if let owner = repo.owner, owner.__typename == "Organization", let login = owner.login,
                seenOrgs.insert(login.lowercased()).inserted
            {
                orgLogins.append(login)
            }
            assignable.append(contentsOf: repo.assignableUsers.nodes)
            participants.append(contentsOf: repo.mentionableUsers.nodes)
        }

        // Best-effort fetch of organization members so everyone on the team appears even without a recent PR.
        let orgMembers: [UserNode] = await withTaskGroup(of: [UserNode].self) { group in
            for org in orgLogins {
                group.addTask {
                    var members: [UserNode] = []
                    var cursor: String?
                    for _ in 0..<3 {
                        var vars: [String: JSON] = ["login": .string(org)]
                        if let cursor { vars["after"] = .string(cursor) }
                        guard
                            let page = try? await self.graphql(
                                Queries.orgMembersPage, variables: vars, as: OrgMembersResponse.self),
                            let conn = page.organization?.membersWithRole
                        else { break }
                        members.append(contentsOf: conn.nodes)
                        guard conn.pageInfo.hasNextPage, let next = conn.pageInfo.endCursor else { break }
                        cursor = next
                    }
                    return members
                }
            }
            var collected: [UserNode] = []
            for await batch in group { collected.append(contentsOf: batch) }
            return collected
        }

        var seen: Set<String> = []
        var out: [ReviewerCandidate] = []
        func append(_ node: UserNode, group: ReviewerCandidate.Group) {
            guard let login = node.login, !login.isEmpty else { return }
            let key = login.lowercased()
            guard seen.insert(key).inserted else { return }
            let trimmedName = node.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(
                ReviewerCandidate(
                    login: login,
                    name: trimmedName?.isEmpty == true ? nil : trimmedName,
                    avatarURL: node.avatarUrl,
                    group: group
                )
            )
        }
        for user in assignable { append(user, group: .org) }
        for user in orgMembers { append(user, group: .org) }
        for user in participants { append(user, group: .participant) }
        return out
    }

    /// People whose login matches `query`: those who can be assigned in `repos` first, as they are the
    /// likely authors there, then anyone on GitHub.
    public func peopleSuggestions(_ query: String, repos: [String]) async throws -> [String] {
        guard !query.isEmpty else { return [] }
        async let repoPeople = (try? await repoPeopleCandidates(repos)) ?? []
        async let globalPeople = (try? await searchGitHubUsers(query, includeBots: true)) ?? []
        let combined = await repoPeople + globalPeople
        return combined.map(\.login)
    }

    /// The labels defined in `repos` (with their GitHub hex colors), leaving out any repository GitHub cannot find.
    public func repoLabels(_ repos: [String]) async throws -> [PullLabel] {
        guard !repos.isEmpty else { return [] }
        struct LabelNode: Decodable, Sendable {
            var name: String
            var color: String?
        }
        struct Labels: Decodable, Sendable { var nodes: [LabelNode] }
        struct Repo: Decodable, Sendable { var labels: Labels }
        let aliases = repoAliases(repos)
        let lookups = repos.indices.map {
            "r\($0): repository(owner: $o\($0), name: $n\($0)) { labels(first: 100) { nodes { name color } } }"
        }
        let text = """
            query(\(aliases.declarations.joined(separator: ", "))) {
              \(lookups.joined(separator: "\n"))
            }
            """
        let response = try await graphql(
            text, variables: aliases.variables, as: Aliased<Repo, Labels>.self, allowMissing: true)
        var seen: Set<String> = []
        var out: [PullLabel] = []
        for idx in repos.indices {
            for node in response.repos["r\(idx)"]??.labels.nodes ?? [] {
                guard seen.insert(node.name.lowercased()).inserted else { continue }
                out.append(PullLabel(name: node.name, color: node.color))
            }
        }
        return out
    }

    /// The label names defined in `repos`, leaving out any repository GitHub cannot find.
    public func labelSuggestions(_ repos: [String]) async throws -> [String] {
        try await repoLabels(repos).map(\.name)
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
