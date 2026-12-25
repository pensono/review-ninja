import Foundation

/// Draft visibility for a triage list.
public enum TriageDraftFilter: String, Codable, CaseIterable, Sendable, Identifiable {
    case include
    case readyOnly
    case draftsOnly

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .include: "All open"
        case .readyOnly: "Ready only"
        case .draftsOnly: "Drafts only"
        }
    }

    var qualifier: String? {
        switch self {
        case .include: nil
        case .readyOnly: "draft:false"
        case .draftsOnly: "draft:true"
        }
    }
}

/// Author / involvement scope for a triage list.
public enum TriageAuthorFilter: String, Codable, CaseIterable, Sendable, Identifiable {
    case anyone
    case excludeMe
    case onlyMe
    case reviewRequested

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .anyone: "Anyone"
        case .excludeMe: "Others"
        case .onlyMe: "Mine"
        case .reviewRequested: "Review requested"
        }
    }

    var qualifier: String? {
        switch self {
        case .anyone: nil
        case .excludeMe: "-author:@me"
        case .onlyMe: "author:@me"
        case .reviewRequested: "review-requested:@me"
        }
    }
}

/// Ordering for pull requests within a triage list.
public enum TriageSort: String, Codable, CaseIterable, Sendable, Identifiable {
    case updated
    case created

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .updated: "Recently updated"
        case .created: "Newest"
        }
    }

    var qualifier: String {
        switch self {
        case .updated: "sort:updated-desc"
        case .created: "sort:created-desc"
        }
    }
}

/// Whether a token filter includes or excludes matching pull requests.
public enum TriageFilterMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case include
    case exclude

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .include: "Include"
        case .exclude: "Exclude"
        }
    }
}

/// Visual row density for pull request lists in Triage.
public enum TriageRowStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case comfortable
    case compact

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .comfortable: "Comfortable"
        case .compact: "Compact"
        }
    }
}

/// A configurable pull request list shown on the Triage dashboard.
public struct TriageList: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// `owner/repo` names to include or exclude. Empty (or exclude mode) scopes across all repositories.
    public var repos: [String]
    /// Whether `repos` includes or excludes those repositories.
    public var reposMode: TriageFilterMode
    /// Optional author logins; included logins run separate merged searches, excluded logins add `-author:`.
    public var people: [String]
    /// Whether `people` includes or excludes those authors.
    public var peopleMode: TriageFilterMode
    /// Optional labels; included labels match any (`label:a,b`), excluded labels reject all (`-label:a -label:b`).
    public var labels: [String]
    /// Whether `labels` includes or excludes those labels.
    public var labelsMode: TriageFilterMode
    /// Optional case-insensitive PR title substrings; include matches any, exclude rejects any.
    public var titleFilters: [String]
    /// Whether `titleFilters` includes or excludes matching PR titles.
    public var titleFiltersMode: TriageFilterMode
    public var drafts: TriageDraftFilter
    public var authors: TriageAuthorFilter
    public var sort: TriageSort
    /// Optional extra GitHub search qualifiers (e.g. `-author:dependabot[bot]`).
    public var query: String
    /// When `true`, `rawQuery` is sent verbatim instead of building queries from visual filters.
    public var useRawQuery: Bool
    /// Full editable GitHub search string (including `is:pr`, `is:open`, `sort:`, etc.) used when `useRawQuery` is `true`.
    public var rawQuery: String

    public init(
        id: String = "triage-\(UUID().uuidString)",
        name: String = "",
        repos: [String] = [],
        reposMode: TriageFilterMode = .include,
        people: [String] = [],
        peopleMode: TriageFilterMode = .include,
        labels: [String] = [],
        labelsMode: TriageFilterMode = .include,
        titleFilters: [String] = [],
        titleFiltersMode: TriageFilterMode = .include,
        drafts: TriageDraftFilter = .include,
        authors: TriageAuthorFilter = .anyone,
        sort: TriageSort = .updated,
        query: String = "",
        useRawQuery: Bool = false,
        rawQuery: String = ""
    ) {
        self.id = id
        self.name = name
        self.repos = repos
        self.reposMode = reposMode
        self.people = people
        self.peopleMode = peopleMode
        self.labels = labels
        self.labelsMode = labelsMode
        self.titleFilters = titleFilters
        self.titleFiltersMode = titleFiltersMode
        self.drafts = drafts
        self.authors = authors
        self.sort = sort
        self.query = query
        self.useRawQuery = useRawQuery
        self.rawQuery = rawQuery
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, repos, reposMode, people, peopleMode, labels, labelsMode,
            titleFilters, titleFiltersMode, drafts, authors, sort, query,
            useRawQuery, rawQuery
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        repos = try container.decodeIfPresent([String].self, forKey: .repos) ?? []
        reposMode = try container.decodeIfPresent(TriageFilterMode.self, forKey: .reposMode) ?? .include
        people = try container.decodeIfPresent([String].self, forKey: .people) ?? []
        peopleMode = try container.decodeIfPresent(TriageFilterMode.self, forKey: .peopleMode) ?? .include
        labels = try container.decodeIfPresent([String].self, forKey: .labels) ?? []
        labelsMode = try container.decodeIfPresent(TriageFilterMode.self, forKey: .labelsMode) ?? .include
        titleFilters = try container.decodeIfPresent([String].self, forKey: .titleFilters) ?? []
        titleFiltersMode = try container.decodeIfPresent(TriageFilterMode.self, forKey: .titleFiltersMode) ?? .include
        drafts = try container.decodeIfPresent(TriageDraftFilter.self, forKey: .drafts) ?? .include
        authors = try container.decodeIfPresent(TriageAuthorFilter.self, forKey: .authors) ?? .anyone
        sort = try container.decodeIfPresent(TriageSort.self, forKey: .sort) ?? .updated
        query = try container.decodeIfPresent(String.self, forKey: .query) ?? ""
        useRawQuery = try container.decodeIfPresent(Bool.self, forKey: .useRawQuery) ?? false
        rawQuery = try container.decodeIfPresent(String.self, forKey: .rawQuery) ?? ""
    }

    /// Whether the list is scoped narrowly enough to run (avoids querying all of public GitHub).
    public var isConfigured: Bool {
        if useRawQuery {
            return !rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return (!repos.isEmpty && reposMode == .include)
            || (!people.isEmpty && peopleMode == .include)
            || authors != .anyone
            || !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Label shown in the dashboard header when the user leaves `name` blank.
    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        if useRawQuery {
            let trimmedRaw = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedRaw.isEmpty ? "Custom query" : trimmedRaw
        }
        if !repos.isEmpty && reposMode == .include {
            let short = repos.map { entry -> String in
                if let org = orgScopeName(entry) { return org }
                return entry.split(separator: "/").last.map(String.init) ?? entry
            }
            if short.count <= 5 {
                return short.joined(separator: ", ")
            }
            return "\(short.prefix(5).joined(separator: ", ")) + \(short.count - 5) more"
        }
        switch authors {
        case .reviewRequested: return "Review requested"
        case .onlyMe: return "My open pull requests"
        case .excludeMe: return "Others' pull requests"
        case .anyone:
            if !people.isEmpty && peopleMode == .include { return people.joined(separator: ", ") }
            return "Untitled list"
        }
    }

    /// Short, force-capitalized label for toolbar tabs: fits whole words up to 15 characters,
    /// truncating with an ellipsis only when the first word itself exceeds the limit.
    public var tabTitle: String {
        Self.formatTabTitle(displayName)
    }

    public static func formatTabTitle(_ text: String, maxLength: Int = 15) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return "Untitled" }

        let limit = max(2, maxLength)
        let stripTrailing: (String) -> String = { value in
            var s = value
            while let last = s.last, last == "," || last == ";" || last == ":" {
                s.removeLast()
            }
            return s
        }
        let capitalizeWord: (String) -> String = { word in
            guard let first = word.first else { return word }
            return String(first).uppercased() + word.dropFirst()
        }

        let firstWord = words.count > 1 ? stripTrailing(words[0]) : words[0]
        if firstWord.count > limit {
            let truncated = String(firstWord.prefix(limit - 1)) + "…"
            return capitalizeWord(truncated)
        }

        var selected: [String] = [words[0]]
        var length = words[0].count
        var stoppedEarly = false

        for word in words.dropFirst() {
            let nextLength = length + 1 + word.count
            if nextLength <= limit {
                selected.append(word)
                length = nextLength
            } else {
                stoppedEarly = true
                break
            }
        }

        if stoppedEarly, let last = selected.popLast() {
            let cleaned = stripTrailing(last)
            if !cleaned.isEmpty { selected.append(cleaned) }
        }

        return selected.map(capitalizeWord).joined(separator: " ")
    }

    /// Default full query string seeded when switching from visual filters into raw GitHub query mode.
    public var seedRawQuery: String {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCustomSort = trimmedQuery.range(of: #"\bsort:"#, options: .regularExpression) != nil

        var parts: [String] = ["is:pr", "is:open", "archived:false"]
        parts.append(contentsOf: repos.map { repoSearchQualifier($0, exclude: reposMode == .exclude) })
        if let draft = drafts.qualifier { parts.append(draft) }
        if people.isEmpty || peopleMode == .exclude {
            if let author = authors.qualifier { parts.append(author) }
            if peopleMode == .exclude {
                parts.append(contentsOf: people.map { "-author:\($0)" })
            }
        } else {
            parts.append(contentsOf: people.map { "author:\($0)" })
            if authors == .reviewRequested, let author = authors.qualifier {
                parts.append(author)
            }
        }
        if !labels.isEmpty {
            let clean = labels.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"" }
            switch labelsMode {
            case .include:
                parts.append("label:\(clean.joined(separator: ","))")
            case .exclude:
                parts.append(contentsOf: clean.map { "-label:\($0)" })
            }
        }
        let cleanedTitles = titleFilters
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\"", with: "") }
            .filter { !$0.isEmpty }
        for term in cleanedTitles {
            parts.append(titleFiltersMode == .exclude ? "-\"\(term)\"" : "\"\(term)\"")
            parts.append("in:title")
        }
        if !trimmedQuery.isEmpty { parts.append(trimmedQuery) }
        if !hasCustomSort { parts.append(sort.qualifier) }
        return parts.joined(separator: " ")
    }

    /// Best-effort conversion from a raw GitHub search query back into visual filter fields.
    /// Unrecognized qualifiers (or mixed include+exclude pairs) are preserved in `query`.
    public func applyingRawQuery(_ raw: String) -> TriageList {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = self
        next.rawQuery = trimmed
        next.useRawQuery = false
        next.repos = []
        next.reposMode = .include
        next.people = []
        next.peopleMode = .include
        next.labels = []
        next.labelsMode = .include
        next.titleFilters = []
        next.titleFiltersMode = .include
        next.drafts = .include
        next.authors = .anyone
        next.sort = .updated
        next.query = ""

        guard !trimmed.isEmpty else { return next }

        let tokens = Self.tokenizeSearchQuery(trimmed)
        var includedRepos: [String] = []
        var excludedRepos: [String] = []
        var includedPeople: [String] = []
        var excludedPeople: [String] = []
        var includedLabels: [String] = []
        var excludedLabels: [String] = []
        var includedTitles: [String] = []
        var excludedTitles: [String] = []
        var extras: [String] = []

        func appendUnique(_ value: String, to list: inout [String]) {
            guard !value.isEmpty,
                !list.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            else { return }
            list.append(value)
        }

        func isTitleTerm(_ token: String) -> Bool {
            let body = token.hasPrefix("-") ? String(token.dropFirst()) : token
            guard !body.isEmpty else { return false }
            if body.hasPrefix("\"") && body.hasSuffix("\"") && body.count >= 2 { return true }
            return !body.contains(":")
        }

        func unquote(_ value: String) -> String {
            var s = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("\""), s.hasSuffix("\""), s.count >= 2 {
                s = String(s.dropFirst().dropLast())
            }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func splitLabelValues(_ rawValue: String) -> [String] {
            var out: [String] = []
            var current = ""
            var inQuotes = false
            for ch in rawValue {
                if ch == "\"" {
                    inQuotes.toggle()
                } else if ch == "," && !inQuotes {
                    let cleaned = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty { out.append(cleaned) }
                    current = ""
                } else {
                    current.append(ch)
                }
            }
            let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { out.append(tail) }
            return out
        }

        var idx = 0
        while idx < tokens.count {
            let token = tokens[idx]
            let lower = token.lowercased()

            // Pair `<term> in:title`
            if idx + 1 < tokens.count, tokens[idx + 1].lowercased() == "in:title", isTitleTerm(token) {
                let negated = token.hasPrefix("-")
                let value = unquote(negated ? String(token.dropFirst()) : token)
                if negated {
                    appendUnique(value, to: &excludedTitles)
                } else {
                    appendUnique(value, to: &includedTitles)
                }
                idx += 2
                continue
            }

            // Pair `in:title <term>`
            if lower == "in:title", idx + 1 < tokens.count, isTitleTerm(tokens[idx + 1]) {
                let termToken = tokens[idx + 1]
                let negated = termToken.hasPrefix("-")
                let value = unquote(negated ? String(termToken.dropFirst()) : termToken)
                if negated {
                    appendUnique(value, to: &excludedTitles)
                } else {
                    appendUnique(value, to: &includedTitles)
                }
                idx += 2
                continue
            }

            // Base qualifiers automatically supplied by visual mode.
            if lower == "is:pr" || lower == "type:pr" || lower == "is:open" || lower == "state:open"
                || lower == "archived:false"
            {
                idx += 1
                continue
            }

            if lower == "draft:false" {
                next.drafts = .readyOnly
                idx += 1
                continue
            }
            if lower == "draft:true" {
                next.drafts = .draftsOnly
                idx += 1
                continue
            }
            if lower == "sort:updated-desc" {
                next.sort = .updated
                idx += 1
                continue
            }
            if lower == "sort:created-desc" {
                next.sort = .created
                idx += 1
                continue
            }
            if lower == "-author:@me" {
                next.authors = .excludeMe
                idx += 1
                continue
            }
            if lower == "author:@me" {
                next.authors = .onlyMe
                idx += 1
                continue
            }
            if lower == "review-requested:@me" {
                next.authors = .reviewRequested
                idx += 1
                continue
            }

            let negated = token.hasPrefix("-")
            let body = negated ? String(token.dropFirst()) : token
            if let colon = body.firstIndex(of: ":") {
                let key = body[..<colon].lowercased()
                let value = String(body[body.index(after: colon)...])
                switch key {
                case "repo":
                    let cleaned = unquote(value)
                    if cleaned.contains("/") {
                        if negated {
                            appendUnique(cleaned, to: &excludedRepos)
                        } else {
                            appendUnique(cleaned, to: &includedRepos)
                        }
                        idx += 1
                        continue
                    }
                case "org":
                    let cleaned = unquote(value)
                    if !cleaned.isEmpty {
                        let scope = "\(cleaned)/*"
                        if negated {
                            appendUnique(scope, to: &excludedRepos)
                        } else {
                            appendUnique(scope, to: &includedRepos)
                        }
                        idx += 1
                        continue
                    }
                case "author":
                    var cleaned = unquote(value)
                    if cleaned.hasPrefix("@") { cleaned.removeFirst() }
                    if !cleaned.isEmpty {
                        if negated {
                            appendUnique(cleaned, to: &excludedPeople)
                        } else {
                            appendUnique(cleaned, to: &includedPeople)
                        }
                        idx += 1
                        continue
                    }
                case "label":
                    let values = splitLabelValues(value)
                    if !values.isEmpty {
                        for label in values {
                            if negated {
                                appendUnique(label, to: &excludedLabels)
                            } else {
                                appendUnique(label, to: &includedLabels)
                            }
                        }
                        idx += 1
                        continue
                    }
                default:
                    break
                }
            }

            extras.append(token)
            idx += 1
        }

        if !includedRepos.isEmpty {
            next.repos = includedRepos
            next.reposMode = .include
            extras.append(contentsOf: excludedRepos.map { repoSearchQualifier($0, exclude: true) })
        } else if !excludedRepos.isEmpty {
            next.repos = excludedRepos
            next.reposMode = .exclude
        }

        if !includedPeople.isEmpty {
            next.people = includedPeople
            next.peopleMode = .include
            extras.append(contentsOf: excludedPeople.map { "-author:\($0)" })
        } else if !excludedPeople.isEmpty {
            next.people = excludedPeople
            next.peopleMode = .exclude
        }

        if !includedLabels.isEmpty {
            next.labels = includedLabels
            next.labelsMode = .include
            extras.append(
                contentsOf: excludedLabels.map { "-label:\"\($0.replacingOccurrences(of: "\"", with: ""))\"" })
        } else if !excludedLabels.isEmpty {
            next.labels = excludedLabels
            next.labelsMode = .exclude
        }

        if !includedTitles.isEmpty {
            next.titleFilters = includedTitles
            next.titleFiltersMode = .include
            for term in excludedTitles {
                extras.append("-\"\(term.replacingOccurrences(of: "\"", with: ""))\"")
                extras.append("in:title")
            }
        } else if !excludedTitles.isEmpty {
            next.titleFilters = excludedTitles
            next.titleFiltersMode = .exclude
        }

        next.query = extras.joined(separator: " ")
        return next
    }

    private static func tokenizeSearchQuery(_ query: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in query {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// GitHub search queries implementing this list's filters.
    public var queries: [String] {
        if useRawQuery {
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [trimmed]
        }
        guard isConfigured else { return [] }
        let trimmedQuery = query.trimmingCharacters(in: .whitespaces)
        let hasCustomSort = trimmedQuery.range(of: #"\bsort:"#, options: .regularExpression) != nil

        var shared: [String] = ["is:pr", "is:open", "archived:false"]
        shared.append(contentsOf: repos.map { repoSearchQualifier($0, exclude: reposMode == .exclude) })
        if let draft = drafts.qualifier { shared.append(draft) }
        if people.isEmpty || peopleMode == .exclude {
            if let author = authors.qualifier { shared.append(author) }
            if peopleMode == .exclude {
                shared.append(contentsOf: people.map { "-author:\($0)" })
            }
        } else if authors == .reviewRequested, let author = authors.qualifier {
            shared.append(author)
        }
        if !labels.isEmpty {
            let clean = labels.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"" }
            switch labelsMode {
            case .include:
                shared.append("label:\(clean.joined(separator: ","))")
            case .exclude:
                shared.append(contentsOf: clean.map { "-label:\($0)" })
            }
        }
        if !trimmedQuery.isEmpty { shared.append(trimmedQuery) }
        if !hasCustomSort { shared.append(sort.qualifier) }

        if people.isEmpty || peopleMode == .exclude {
            return [shared.joined(separator: " ")]
        }

        // GitHub doesn't reliably OR repeated `author:` qualifiers, so run one search per person and merge.
        return people.map { person in
            var terms = shared
            terms.insert("author:\(person)", at: 3 + repos.count)
            return terms.joined(separator: " ")
        }
    }

    /// Whether a pull request title passes this list's substring filters.
    public func matchesTitle(_ title: String) -> Bool {
        guard !useRawQuery else { return true }
        let terms = titleFilters
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return true }
        let matched = terms.contains { title.localizedCaseInsensitiveContains($0) }
        return titleFiltersMode == .include ? matched : !matched
    }

    /// Filters pull requests by this list's title substring rules.
    public func filterPulls(_ pulls: [PullSummary]) -> [PullSummary] {
        guard !useRawQuery, !titleFilters.isEmpty else { return pulls }
        return pulls.filter { matchesTitle($0.title) }
    }

    /// Starter preset for a single repo or set of repos.
    public static func forRepos(_ repos: [String], name: String = "") -> TriageList {
        TriageList(name: name, repos: repos)
    }

    /// Starter preset for PRs requesting the viewer's review.
    public static func reviewRequested() -> TriageList {
        TriageList(name: "Needs your review", authors: .reviewRequested)
    }
}

/// Deduplicates and sorts pull requests returned from one or more triage searches.
public func mergeTriageSearches(
    _ results: [(total: Int, pulls: [PullSummary])],
    sort: TriageSort,
    limit: Int = 50
) -> (total: Int, pulls: [PullSummary]) {
    var byID: [String: PullSummary] = [:]
    for result in results {
        for pull in result.pulls { byID[pull.id] = pull }
    }
    let pulls = byID.values.sorted { lhs, rhs in
        switch sort {
        case .updated: lhs.updatedAt > rhs.updatedAt
        case .created: lhs.createdAt > rhs.createdAt
        }
    }
    let total = max(pulls.count, results.map(\.total).max() ?? 0)
    return (total, Array(pulls.prefix(limit)))
}

/// Computes the resting leading X coordinate for each tab in `order` given variable tab widths.
public func horizontalTabOrigins<Tab: Hashable>(
    order: [Tab],
    widths: [Tab: Double],
    baseX: Double,
    spacing: Double
) -> [Tab: Double] {
    var origins: [Tab: Double] = [:]
    origins.reserveCapacity(order.count)
    var x = baseX
    for tab in order {
        origins[tab] = x
        x += (widths[tab] ?? 0) + spacing
    }
    return origins
}

/// Advances a variable-width horizontal tab strip order as `dragged` moves to `draggedMinX`.
/// Uses trailing-edge-past-midpoint rightward and leading-edge-past-midpoint leftward, which is
/// hysteresis-stable for arbitrary tab width ratios.
public func reorderedHorizontalTabs<Tab: Hashable>(
    order: [Tab],
    dragged: Tab,
    draggedMinX: Double,
    widths: [Tab: Double],
    baseX: Double,
    spacing: Double
) -> [Tab] {
    guard var idx = order.firstIndex(of: dragged), order.count > 1 else { return order }
    var nextOrder = order
    let draggedWidth = widths[dragged] ?? 0
    let draggedMaxX = draggedMinX + draggedWidth
    var origins = horizontalTabOrigins(order: nextOrder, widths: widths, baseX: baseX, spacing: spacing)

    while idx < nextOrder.count - 1 {
        let neighbor = nextOrder[idx + 1]
        let neighborWidth = widths[neighbor] ?? 0
        let neighborMidX = (origins[neighbor] ?? 0) + neighborWidth / 2
        if draggedMaxX > neighborMidX {
            nextOrder.swapAt(idx, idx + 1)
            let slotX = origins[dragged] ?? baseX
            origins[neighbor] = slotX
            origins[dragged] = slotX + neighborWidth + spacing
            idx += 1
        } else {
            break
        }
    }

    while idx > 0 {
        let neighbor = nextOrder[idx - 1]
        let neighborWidth = widths[neighbor] ?? 0
        let neighborMidX = (origins[neighbor] ?? 0) + neighborWidth / 2
        if draggedMinX < neighborMidX {
            nextOrder.swapAt(idx, idx - 1)
            let slotX = origins[neighbor] ?? baseX
            origins[dragged] = slotX
            origins[neighbor] = slotX + draggedWidth + spacing
            idx -= 1
        } else {
            break
        }
    }

    return nextOrder
}
