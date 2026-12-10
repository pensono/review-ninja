import ReviewCore
import SwiftUI

/// Automations that review code, which are shown among the reviewers rather than on their own.
let reviewingBots: Set<String> = ["Codex"]

extension PullDetail {
    var reviewBots: [BotSummary] { bots.filter { reviewingBots.contains($0.name) } }

    func featured(rules: ReviewReadyRules = .default) -> FeaturedReviewers {
        featuredReviewers(
            reviewers,
            threads: threads,
            reviewingBots: reviewBots,
            headOid: headOid,
            reviewDecision: summary.reviewDecision,
            rules: rules
        )
    }
}

private func reviewLabel(_ state: ReviewState?) -> String {
    switch state {
    case .approved: "Approved"
    case .changesRequested: "Changes requested"
    case .commented: "Commented"
    case .dismissed: "Dismissed"
    case .pending: "Pending"
    case nil: "Requested"
    }
}

private struct ReviewStateIcon: View {
    let state: ReviewState?
    var muted: Bool = false

    var body: some View {
        switch state {
        case .approved: Image(systemName: "checkmark").foregroundStyle(muted ? Color.secondary : Color.diffAdd)
        case .changesRequested: Image(systemName: "xmark").foregroundStyle(Color.diffDel)
        case .commented: Image(systemName: "text.bubble").foregroundStyle(.secondary)
        default: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        }
    }
}

/// A reviewing bot's summary without the "Code review:" its row already implies.
func reviewText(_ text: String) -> String {
    let rest = text.replacing(#/^Code review: /#, with: "")
    return rest.prefix(1).uppercased() + rest.dropFirst()
}

/// A bot's logo in place of an avatar.
struct BotFace: View {
    let bot: BotSummary
    let size: CGFloat

    var body: some View {
        if let logo = BrandLogo.bots[bot.name] {
            logo.fill(.primary)
                .frame(width: size * 0.62, height: size * 0.62)
                .frame(width: size, height: size)
                .background(Color.primary.opacity(0.12), in: Circle())
                // Opaque, as the faces overlap.
                .background(Color(nsColor: .windowBackgroundColor), in: Circle())
        } else {
            Avatar(actor: Actor(login: bot.name, avatarURL: bot.avatarURL), size: size)
        }
    }
}

/// The featured reviewers' faces, overlapping.
struct ReviewFaces: View {
    let featured: FeaturedReviewers

    var body: some View {
        let faces =
            featured.people.map { AnyView(Avatar(actor: $0.reviewer, size: 18)) }
            + featured.bots.map { AnyView(BotFace(bot: $0, size: 18)) }
        if faces.isEmpty {
            Image(systemName: "list.bullet.clipboard").font(.system(size: 13)).foregroundStyle(.primary)
        } else {
            HStack(spacing: -5) {
                ForEach(Array(faces.prefix(3).enumerated()), id: \.offset) { _, face in
                    face.overlay {
                        Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5).padding(-1.5)
                    }
                }
                if faces.count > 3 {
                    Text("+\(faces.count - 3)")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                        .overlay { Capsule().fill(Color.primary.opacity(0.12)) }
                }
            }
        }
    }
}

/// A reviewing bot, highlighted under the pointer and opening its review when clicked.
private struct BotReviewRow: View {
    let bot: BotSummary
    let status: BotStatus
    @State private var hovering = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let stale = bot.status == .success && status != .success
        let label = HStack(spacing: 8) {
            BotFace(bot: bot, size: 20)
            Text(bot.name).fontWeight(.medium)
            Spacer(minLength: 8)
            BotStatusIcon(status: status).font(.system(size: 10, weight: .bold))
            Text(reviewText(bot.text)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
        .background(
            hovering && bot.url != nil ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }

        if let url = bot.url {
            Button { openURL(url) } label: { label }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(stale ? "Reviewed an earlier commit — open on GitHub" : "Open the review on GitHub")
                .handCursor()
        } else {
            label.help(stale ? "Reviewed an earlier commit" : "")
        }
    }
}

/// Everyone reviewing the pull request, people and automations alike.
struct ReviewsPopover: View {
    let model: PullModel
    let detail: PullDetail
    var rules: ReviewReadyRules = .default
    @State private var adding = false

    private var canEditReviewers: Bool {
        detail.summary.state == .open && !model.isSession
    }

    var body: some View {
        let bots = detail.reviewBots
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Reviews").fontWeight(.semibold)
                Spacer()
                decision.font(.system(size: 12))
                if canEditReviewers {
                    Button {
                        withAnimation(.snappy(duration: 0.16)) { adding.toggle() }
                    } label: {
                        Image(systemName: adding ? "xmark" : "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(adding ? 0.1 : 0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(adding ? "Cancel" : "Add reviewer")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            if adding && canEditReviewers {
                Divider()
                AddReviewerPicker(model: model, detail: detail, listHeight: 260) {
                    withAnimation(.snappy(duration: 0.16)) { adding = false }
                }
                .padding(.vertical, 8)
                Divider()
            }

            VStack(alignment: .leading, spacing: 0) {
                let commentsByReviewer = reviewerComments(
                    reviewers: detail.reviewers, activity: detail.activity, threads: detail.threads)
                if detail.reviewers.isEmpty && bots.isEmpty {
                    Text("No reviewers yet").foregroundStyle(.tertiary).padding(.horizontal, 8).frame(height: 30)
                }
                ForEach(detail.reviewers, id: \.reviewer.login) { entry in
                    let approvalIsGreen = reviewerApprovalIsGreen(
                        entry,
                        headOid: detail.headOid,
                        reviewDecision: detail.summary.reviewDecision,
                        rules: rules
                    )
                    let staleApproval = entry.state == .approved && !approvalIsGreen
                    let summary = commentsByReviewer[entry.reviewer.login.lowercased()]
                    let hasComments = summary?.hasComments == true
                    let openCount = summary?.openThreads.count ?? 0
                    let helpText: String = {
                        var parts: [String] = []
                        if staleApproval { parts.append("Approved an earlier commit") }
                        if openCount > 0 { parts.append("\(openCount) open \(openCount == 1 ? "comment" : "comments")") }
                        if let note = summary?.approvalNote { parts.append("“\(note.text)”") }
                        return parts.joined(separator: " · ")
                    }()
                    HStack(spacing: 8) {
                        Avatar(actor: entry.reviewer, size: 20)
                        Text(entry.reviewer.login).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 8)
                        ReviewStateIcon(state: entry.state, muted: staleApproval).font(.system(size: 10, weight: .bold))
                        Text(reviewLabel(entry.state)).foregroundStyle(.secondary)
                        if hasComments {
                            HStack(spacing: 3) {
                                Image(systemName: "text.bubble")
                                    .font(.system(size: 10.5))
                                if openCount > 0 {
                                    Text(String(openCount))
                                        .font(.system(size: 11, weight: .medium))
                                        .monospacedDigit()
                                }
                            }
                            .foregroundStyle(openCount > 0 ? Color.orange : Color.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 30)
                    .contentShape(Rectangle())
                    .help(helpText)
                    .onTapGesture {
                        if let first = summary?.openThreads.first {
                            model.openThread(path: first.path, id: first.id)
                        }
                    }
                    .contextMenu {
                        if canEditReviewers {
                            ReviewerContextMenu(model: model, entry: entry)
                        }
                    }
                }
                ForEach(bots, id: \.id) { bot in
                    BotReviewRow(
                        bot: bot,
                        status: botReviewStatus(
                            bot,
                            headOid: detail.headOid,
                            reviewDecision: detail.summary.reviewDecision,
                            rule: rules.bots
                        )
                    )
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .font(.system(size: 13))
        .frame(width: 340)
    }

    private var decision: Text {
        switch detail.summary.reviewDecision {
        case .approved: Text("Approved").foregroundStyle(Color.diffAdd)
        case .changesRequested: Text("Changes requested").foregroundStyle(Color.diffDel)
        case .reviewRequired: Text("Review required").foregroundStyle(.secondary)
        case nil: Text("")
        }
    }
}

/// Right-click / Control-click menu for a human or team reviewer.
struct ReviewerContextMenu: View {
    let model: PullModel
    let entry: ReviewerState

    var body: some View {
        if entry.state == nil {
            Button(role: .destructive) {
                Task { await model.removeReviewer(entry) }
            } label: {
                Label("Remove Reviewer", systemImage: "person.badge.minus")
            }
        } else {
            Button {
                Task {
                    await model.requestReviewer(
                        entry.reviewer.login,
                        avatarURL: entry.reviewer.avatarURL,
                        isTeam: entry.teamSlug != nil)
                }
            } label: {
                Label("Re-request Review", systemImage: "arrow.clockwise")
            }
        }
    }
}

/// Searchable list of org members, repo participants, and (on demand) other GitHub users.
struct AddReviewerPicker: View {
    let model: PullModel
    let detail: PullDetail
    /// Explicit height for the scrollable candidate list when embedded inline; nil fills its container.
    var listHeight: CGFloat? = nil
    var onDone: () -> Void

    @State private var query = ""
    @State private var candidates: [ReviewerCandidate] = []
    @State private var loading = false
    @State private var githubResults: [ReviewerCandidate] = []
    @State private var githubSearchedQuery: String?
    @State private var searchingGitHub = false
    @State private var hoveredID: String?
    @FocusState private var searchFocused: Bool

    private var authorLogin: String? { detail.summary.author?.login.lowercased() }

    private var pendingKeys: Set<String> {
        Set(
            detail.reviewers.compactMap { entry in
                guard entry.state == nil else { return nil }
                if let slug = entry.teamSlug { return "team:\(slug.lowercased())" }
                return entry.reviewer.login.lowercased()
            })
    }

    private var reviewedLogins: Set<String> {
        Set(
            detail.reviewers.compactMap { entry in
                guard entry.state != nil else { return nil }
                return entry.reviewer.login.lowercased()
            })
    }

    private var strippedQuery: String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
    }

    private func pick(_ login: String, avatarURL: URL? = nil, isTeam: Bool = false) {
        onDone()
        Task { await model.requestReviewer(login, avatarURL: avatarURL, isTeam: isTeam) }
    }

    private func expandGitHubSearch() {
        let target = strippedQuery
        guard !target.isEmpty else { return }
        searchingGitHub = true
        githubSearchedQuery = target.lowercased()
        githubResults = []
        Task {
            let results = await model.searchGitHubUsers(target)
            guard strippedQuery.lowercased() == target.lowercased() else { return }
            githubResults = results
            searchingGitHub = false
        }
    }

    @ViewBuilder
    private func sectionLabel(_ title: String, topDivider: Bool) -> some View {
        if topDivider {
            Divider().padding(.vertical, 6).padding(.horizontal, 8)
        }
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 10)
            .padding(.top, topDivider ? 0 : 4)
            .padding(.bottom, 3)
    }

    @ViewBuilder
    private func candidateRow(_ candidate: ReviewerCandidate) -> some View {
        let hovered = hoveredID == candidate.id
        let reviewed = !candidate.isTeam && reviewedLogins.contains(candidate.login.lowercased())
        Button {
            pick(candidate.login, avatarURL: candidate.avatarURL, isTeam: candidate.isTeam)
        } label: {
            HStack(spacing: 8) {
                if candidate.isTeam && candidate.avatarURL == nil {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.08), in: Circle())
                } else {
                    Avatar(
                        actor: Actor(login: candidate.name ?? candidate.login, avatarURL: candidate.avatarURL),
                        size: 22)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.isTeam ? (candidate.name ?? candidate.login) : candidate.login)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    if candidate.isTeam {
                        if candidate.name != nil, candidate.name != candidate.login {
                            Text(candidate.login).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else if let name = candidate.name, !name.isEmpty, name != candidate.login {
                        Text(name).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if candidate.isTeam {
                    Text("Team").font(.system(size: 11)).foregroundStyle(.tertiary)
                } else if reviewed {
                    Text("Re-request").font(.system(size: 11)).foregroundStyle(.tertiary)
                } else if candidate.suggested {
                    Text("Suggested").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredID = $0 ? candidate.id : (hoveredID == candidate.id ? nil : hoveredID) }
    }

    var body: some View {
        let ranked = filterReviewerCandidates(
            candidates, query: query, authorLogin: authorLogin, pendingKeys: pendingKeys)
        let org = ranked.org
        let participants = ranked.participants
        let stripped = strippedQuery
        let loweredQuery = stripped.lowercased()
        let githubExpanded = !stripped.isEmpty && githubSearchedQuery == loweredQuery

        let knownLogins = Set(
            candidates.filter { !$0.isTeam }.map { $0.login.lowercased() }
        )
        let external: [ReviewerCandidate] =
            githubExpanded
            ? githubResults.filter { candidate in
                let key = candidate.login.lowercased()
                return key != authorLogin && !pendingKeys.contains(key) && !knownLogins.contains(key)
            }
            : []

        let directLogin: String? = {
            guard githubExpanded, !searchingGitHub, !stripped.isEmpty,
                stripped.range(of: #"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$"#, options: .regularExpression)
                    != nil
            else { return nil }
            guard loweredQuery != authorLogin,
                !pendingKeys.contains(loweredQuery),
                !org.contains(where: { !$0.isTeam && $0.login.lowercased() == loweredQuery }),
                !participants.contains(where: { $0.login.lowercased() == loweredQuery }),
                !external.contains(where: { $0.login.lowercased() == loweredQuery })
            else { return nil }
            return stripped
        }()

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.tertiary)
                TextField("Search org & repo reviewers…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .onExitCommand { onDone() }
                    .onSubmit {
                        if let first = org.first ?? participants.first ?? external.first {
                            pick(first.login, avatarURL: first.avatarURL, isTeam: first.isTeam)
                        } else if let directLogin {
                            pick(directLogin)
                        } else if !stripped.isEmpty && !githubExpanded {
                            expandGitHubSearch()
                        }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if loading && org.isEmpty && participants.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading reviewers…").foregroundStyle(.secondary)
                        }
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                    } else if org.isEmpty && participants.isEmpty && !githubExpanded {
                        Text(stripped.isEmpty ? "No reviewers to add" : "No matching org or repo reviewers")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }

                    ForEach(org) { candidateRow($0) }

                    if !participants.isEmpty {
                        sectionLabel("REPO PARTICIPANTS", topDivider: !org.isEmpty)
                        ForEach(participants) { candidateRow($0) }
                    }

                    if !stripped.isEmpty {
                        if !githubExpanded {
                            if !org.isEmpty || !participants.isEmpty {
                                Divider().padding(.vertical, 6).padding(.horizontal, 8)
                            }
                            let buttonID = "expand-github"
                            let hovered = hoveredID == buttonID
                            Button {
                                expandGitHubSearch()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "globe")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22)
                                    Text("Search all of GitHub for “\(stripped)”")
                                        .fontWeight(.medium)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    hovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hoveredID = $0 ? buttonID : (hoveredID == buttonID ? nil : hoveredID) }
                        } else {
                            sectionLabel("OTHER GITHUB USERS", topDivider: !org.isEmpty || !participants.isEmpty)
                            if searchingGitHub {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Searching GitHub…").foregroundStyle(.secondary)
                                }
                                .font(.system(size: 12.5))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                            } else if external.isEmpty && directLogin == nil {
                                Text("No other GitHub users found")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            } else {
                                ForEach(external) { candidateRow($0) }
                                if let directLogin {
                                    let id = "direct:\(directLogin)"
                                    let hovered = hoveredID == id
                                    Button {
                                        pick(directLogin)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "person.badge.plus")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 22)
                                            Text("Request @\(directLogin)").fontWeight(.medium).lineLimit(1)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            hovered ? Color.primary.opacity(0.08) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { hoveredID = $0 ? id : (hoveredID == id ? nil : hoveredID) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: listHeight)
            .frame(maxHeight: listHeight == nil ? .infinity : nil)
        }
        .font(.system(size: 13))
        .onAppear {
            searchFocused = true
            if let cached = model.cachedReviewerCandidates {
                candidates = cached
            }
        }
        .onChange(of: query) { _, _ in
            if githubSearchedQuery != strippedQuery.lowercased() {
                githubSearchedQuery = nil
                githubResults = []
                searchingGitHub = false
            }
        }
        .task {
            loading = candidates.isEmpty
            let fetched = await model.loadReviewerCandidates()
            guard !Task.isCancelled else { return }
            candidates = fetched
            loading = false
        }
    }
}
