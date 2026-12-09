import Foundation

/// An active `@mention` token immediately before the editor's insertion point (in UTF-16 code units).
public struct MentionRange: Equatable, Sendable {
    /// UTF-16 offset of the leading `@`.
    public let start: Int
    /// UTF-16 offset of the caret at the end of the typed query.
    public let end: Int
    /// The text typed after `@`, which may be empty right after pressing `@`.
    public let query: String

    public init(start: Int, end: Int, query: String) {
        self.start = start
        self.end = end
        self.query = query
    }
}

/// Someone (or an org team) who can be `@`-mentioned in a pull request comment.
public struct MentionCandidate: Hashable, Sendable, Identifiable {
    public var id: String { isTeam ? "team:\(login.lowercased())" : login.lowercased() }
    /// GitHub username, or team slug when `isTeam` is true.
    public var login: String
    /// Display name when available.
    public var name: String?
    public var avatarURL: URL?
    public var isTeam: Bool
    /// True when the user or team is already participating in this pull request.
    public var isParticipant: Bool
    /// True when GitHub suggests this user for this pull request.
    public var suggested: Bool

    public init(
        login: String,
        name: String? = nil,
        avatarURL: URL? = nil,
        isTeam: Bool = false,
        isParticipant: Bool = false,
        suggested: Bool = false
    ) {
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
        self.isTeam = isTeam
        self.isParticipant = isParticipant
        self.suggested = suggested
    }

    /// The handle inserted after `@` (teams use `owner/slug` on GitHub).
    public func handle(owner: String) -> String {
        if isTeam, !login.contains("/"), !owner.isEmpty {
            return "\(owner)/\(login)"
        }
        return login
    }
}

private func isMentionQueryUnit(_ unit: unichar) -> Bool {
    (unit >= 0x30 && unit <= 0x39) // 0-9
        || (unit >= 0x41 && unit <= 0x5A) // A-Z
        || (unit >= 0x61 && unit <= 0x7A) // a-z
        || unit == 0x2D // -
        || unit == 0x5F // _
        || unit == 0x2F // /
}

private func isMentionBoundaryUnit(_ unit: unichar) -> Bool {
    switch unit {
    case 0x09, 0x0A, 0x0D, 0x20, // whitespace
         0x28, 0x5B, 0x7B, 0x3E, // ( [ { >
         0x22, 0x27, // " '
         0x2A, 0x7E, // * ~
         0x2C, 0x3A, 0x3B, 0x2F: // , : ; /
        true
    default:
        false
    }
}

/// Finds an active `@mention` ending at UTF-16 offset `cursor`, or `nil` when the caret is not inside one.
public func activeMention(in text: String, cursor: Int) -> MentionRange? {
    let ns = text as NSString
    let length = ns.length
    guard cursor > 0, cursor <= length else { return nil }

    var index = cursor
    var slashes = 0
    while index > 0 {
        let unit = ns.character(at: index - 1)
        if unit == 0x40 { // '@'
            let start = index - 1
            if start > 0 && !isMentionBoundaryUnit(ns.character(at: start - 1)) {
                return nil
            }
            let queryLen = cursor - index
            guard queryLen <= 64 else { return nil }
            let query = ns.substring(with: NSRange(location: index, length: queryLen))
            return MentionRange(start: start, end: cursor, query: query)
        }
        guard isMentionQueryUnit(unit) else { return nil }
        if unit == 0x2F { // '/'
            slashes += 1
            if slashes > 1 { return nil }
        }
        index -= 1
    }
    return nil
}

/// Replaces `range` in `text` with `@<handle>` (adding a trailing space unless one already follows),
/// returning the updated text and the new UTF-16 caret offset.
public func applyingMention(
    _ range: MentionRange,
    handle: String,
    in text: String
) -> (text: String, cursor: Int) {
    let ns = text as NSString
    let start = max(0, min(range.start, ns.length))
    let end = max(start, min(range.end, ns.length))

    let hasTrailingSpace: Bool = {
        guard end < ns.length else { return false }
        let next = ns.character(at: end)
        return next == 0x20 || next == 0x09 || next == 0x0A || next == 0x0D
    }()

    let insertion = hasTrailingSpace ? "@\(handle)" : "@\(handle) "
    let updated = ns.replacingCharacters(in: NSRange(location: start, length: end - start), with: insertion)
    let cursor = start + (insertion as NSString).length + (hasTrailingSpace ? 1 : 0)
    return (updated, min(cursor, (updated as NSString).length))
}

private func isMentionableLogin(_ login: String) -> Bool {
    let trimmed = login.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let lowered = trimmed.lowercased()
    return lowered != "ghost" && !lowered.hasSuffix("[bot]")
}

/// Extracts people and teams already participating in `detail` so `@` typeahead works immediately without waiting on network.
public func pullMentionParticipants(from detail: PullDetail) -> [MentionCandidate] {
    var out: [MentionCandidate] = []
    var seen = Set<String>()

    func addActor(_ actor: Actor?) {
        guard let actor, isMentionableLogin(actor.login) else { return }
        let key = actor.login.lowercased()
        guard seen.insert(key).inserted else { return }
        out.append(
            MentionCandidate(
                login: actor.login,
                avatarURL: actor.avatarURL,
                isTeam: false,
                isParticipant: true
            )
        )
    }

    addActor(detail.summary.author)

    for reviewer in detail.reviewers {
        if let slug = reviewer.teamSlug, !slug.isEmpty {
            let key = "team:\(slug.lowercased())"
            guard seen.insert(key).inserted else { continue }
            out.append(
                MentionCandidate(
                    login: slug,
                    name: reviewer.reviewer.login != slug ? reviewer.reviewer.login : nil,
                    avatarURL: reviewer.reviewer.avatarURL,
                    isTeam: true,
                    isParticipant: true
                )
            )
        } else if !reviewer.isBot {
            addActor(reviewer.reviewer)
        }
    }

    for entry in detail.activity {
        if !entry.isAutomated {
            addActor(entry.author)
        }
        if case .review(_, _, let inline) = entry.kind {
            for item in inline {
                addActor(item.comment.author)
            }
        }
    }

    for thread in detail.threads {
        for comment in thread.comments {
            addActor(comment.author)
        }
    }

    return out
}

/// Merges instant PR participants with fetched reviewer/mentionable candidates, keeping participant priority
/// while enriching participants with display names and avatars from `remote`.
public func mergeMentionCandidates(
    participants: [MentionCandidate],
    remote: [ReviewerCandidate]
) -> [MentionCandidate] {
    var byID: [String: Int] = [:]
    var out: [MentionCandidate] = []

    for candidate in participants {
        guard isMentionableLogin(candidate.login) else { continue }
        let key = candidate.id
        if byID[key] == nil {
            byID[key] = out.count
            out.append(candidate)
        }
    }

    for candidate in remote {
        guard isMentionableLogin(candidate.login) else { continue }
        let mention = MentionCandidate(
            login: candidate.login,
            name: candidate.name,
            avatarURL: candidate.avatarURL,
            isTeam: candidate.isTeam,
            isParticipant: false,
            suggested: candidate.suggested
        )
        let key = mention.id
        if let existingIndex = byID[key] {
            var existing = out[existingIndex]
            if existing.name == nil { existing.name = candidate.name }
            if existing.avatarURL == nil { existing.avatarURL = candidate.avatarURL }
            if candidate.suggested { existing.suggested = true }
            out[existingIndex] = existing
        } else {
            byID[key] = out.count
            out.append(mention)
        }
    }

    return out
}

/// Filters and ranks mention candidates for `query` (the text typed after `@`).
public func rankMentionCandidates(
    _ candidates: [MentionCandidate],
    query: String,
    owner: String,
    limit: Int = 8
) -> [MentionCandidate] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let needle = (trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed).lowercased()

    guard !needle.isEmpty else {
        return Array(candidates.prefix(limit))
    }

    func scoreField(_ text: String, bonus: Int) -> Int? {
        guard let base = fuzzyScore(needle, text) else { return nil }
        let lowered = text.lowercased()
        let exactBonus = lowered == needle ? 40 : lowered.hasPrefix(needle) ? 24 : lowered.contains(needle) ? 12 : 0
        return base + exactBonus + bonus
    }

    let scored: [(index: Int, score: Int, candidate: MentionCandidate)] = candidates.enumerated().compactMap {
        index, candidate in
        let handle = candidate.handle(owner: owner)
        let scores = [
            scoreField(candidate.login, bonus: 6),
            handle != candidate.login ? scoreField(handle, bonus: 4) : nil,
            candidate.name.flatMap { scoreField($0, bonus: 0) },
        ].compactMap { $0 }
        guard let best = scores.max() else { return nil }
        let participantBonus = candidate.isParticipant ? 8 : (candidate.suggested ? 3 : 0)
        return (index, best + participantBonus, candidate)
    }

    return scored.sorted { a, b in
        if a.score != b.score { return a.score > b.score }
        return a.index < b.index
    }
    .prefix(limit)
    .map(\.candidate)
}
