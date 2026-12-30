import ReviewCore
import SwiftUI

private struct SectionBox<Content: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if let count { Text(String(count)).font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            content
        }
    }
}

/// The description and discussion in the main column, with the pull request's status beside them when there's room
/// for two columns, or stacked between them when not. Takes those three views in that order.
private struct OverviewColumns: Layout {
    static let mainWidth: ClosedRange<CGFloat> = 600...880
    static let sideWidth: CGFloat = 300
    static let gap: CGFloat = 32
    static let rowGap: CGFloat = 26

    struct Cache {
        var width: CGFloat?
        var frames: [CGRect] = []
        var size: CGSize = .zero
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    private func arrange(width: CGFloat, subviews: Subviews, cache: inout Cache) -> (frames: [CGRect], size: CGSize) {
        if cache.width == width { return (cache.frames, cache.size) }
        func height(_ index: Int, _ width: CGFloat) -> CGFloat {
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        let sideHeight = height(1, Self.sideWidth)
        let wide = sideHeight > 0 && width >= Self.mainWidth.lowerBound + Self.gap + Self.sideWidth
        let mainWidth = min(wide ? width - Self.gap - Self.sideWidth : width, Self.mainWidth.upperBound)
        let main = CGRect(x: 0, y: 0, width: mainWidth, height: height(0, mainWidth))
        let side: CGRect
        let belowHeight = height(2, mainWidth)
        let below: CGRect
        if wide {
            side = CGRect(x: mainWidth + Self.gap, y: 0, width: Self.sideWidth, height: sideHeight)
            let belowY = main.height + (belowHeight > 0 ? Self.rowGap : 0)
            below = CGRect(x: 0, y: belowY, width: mainWidth, height: belowHeight)
        } else {
            let stackedHeight = height(1, mainWidth)
            let sideTop = main.height + (stackedHeight > 0 ? Self.rowGap : 0)
            side = CGRect(x: 0, y: sideTop, width: mainWidth, height: stackedHeight)
            let belowY = side.maxY + (belowHeight > 0 ? Self.rowGap : 0)
            below = CGRect(x: 0, y: belowY, width: mainWidth, height: belowHeight)
        }
        let frames = [main, side, below]
        let size = CGSize(width: wide ? side.maxX : mainWidth, height: max(below.maxY, side.maxY))
        cache = Cache(width: width, frames: frames, size: size)
        return (frames, size)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? Self.mainWidth.upperBound + Self.gap + Self.sideWidth
        return arrange(width: width, subviews: subviews, cache: &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews, cache: &cache).frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// The pull request's description, status and discussion: what to read before the code.
struct OverviewView: View {
    let app: AppModel
    let model: PullModel
    let detail: PullDetail
    @State private var viewportHeight: CGFloat = 0
    @State private var addingReviewer = false
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    @Environment(\.openURL) private var openURL

    private var stateLabel: String {
        switch detail.summary.state {
        case .merged: "Merged"
        case .closed: "Closed"
        case .open: detail.summary.isDraft ? "Draft" : "Open"
        }
    }

    /// `changeable` when it opens what can change the state, which a chevron says.
    private func stateBadge(changeable: Bool) -> some View {
        HStack(spacing: 5) {
            SlowSwap(slow: model.isSlow(.closed(true)) || model.isSlow(.draft(true))) {
                PullStateIcon(state: detail.summary.state, isDraft: detail.summary.isDraft, size: 12.5)
            }
            Text(stateLabel)
            if changeable {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 8)
        .frame(height: 24)
        .overlay { Capsule().strokeBorder(Color(nsColor: .separatorColor)) }
        .contentShape(Capsule())
    }

    var body: some View {
        let summary = detail.summary

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    if PullStateButtons.available(summary) {
                        Menu {
                            PullStateButtons(app: app, pull: summary)
                        } label: {
                            stateBadge(changeable: true)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Change the pull request's state")
                    } else {
                        stateBadge(changeable: false)
                    }
                    Text("\(summary.ref.owner)/\(summary.ref.repo) #\(String(summary.ref.number))")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer()
                    if let url = summary.url {
                        Link(destination: url) { Label("Open on GitHub", systemImage: "arrow.up.right") }
                            .font(.system(size: 12))
                    }
                }

                let canRename = summary.viewerCanUpdate == true && !model.isSession
                if model.editingTitle && canRename {
                    TextField("Pull request title", text: $titleDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 22, weight: .semibold))
                        .background {
                            RoundedRectangle(cornerRadius: 7)
                                .fill(Color(nsColor: .textBackgroundColor))
                                .padding(.horizontal, -8)
                                .padding(.vertical, -4)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                                .padding(.horizontal, -8)
                                .padding(.vertical, -4)
                        }
                        .focused($titleFocused)
                        .onSubmit { submitTitle() }
                        .onExitCommand { model.editingTitle = false }
                        .onAppear {
                            titleDraft = summary.title
                            DispatchQueue.main.async { titleFocused = true }
                        }
                        .onChange(of: titleFocused) { wasFocused, isFocused in
                            if wasFocused && !isFocused && model.editingTitle { submitTitle() }
                        }
                        .padding(.top, 12)
                } else {
                    Text(summary.title)
                        .font(.system(size: 22, weight: .semibold))
                        .textSelection(.enabled)
                        .onTapGesture(count: 2) {
                            if canRename { beginTitleEdit(summary.title) }
                        }
                        .nativeContextMenu {
                            guard canRename else { return [] }
                            return [
                                .action(title: "Rename Pull Request", systemImage: "pencil") {
                                    beginTitleEdit(summary.title)
                                },
                                .action(title: "Copy Title", systemImage: "doc.on.doc") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(summary.title, forType: .string)
                                },
                            ]
                        }
                        .padding(.top, 12)
                }

                HStack(spacing: 6) {
                    Avatar(actor: summary.author, size: 16)
                    Text(summary.author?.login ?? "ghost").fontWeight(.medium)
                    if detail.isPartial {
                        if !detail.headLabel.isEmpty {
                            Text("from").foregroundStyle(.secondary)
                            branch(detail.headLabel)
                        }
                    } else {
                        Text("wants to merge").foregroundStyle(.secondary)
                        branch(detail.headLabel)
                        Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(.secondary)
                        branch(detail.baseRefName)
                    }
                }
                .padding(.top, 8)

                if detail.isPartial {
                    HStack(spacing: 6) {
                        Ago(summary.updatedAt, phrase: true) { Text("updated \($0)") }
                            .foregroundStyle(.secondary)
                        if let decision = summary.reviewDecision {
                            Text("·").foregroundStyle(.tertiary)
                            switch decision {
                            case .approved:
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                                    Text("Approved")
                                }
                                .foregroundStyle(Color.diffAdd)
                            case .changesRequested:
                                HStack(spacing: 4) {
                                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11))
                                    Text("Changes requested")
                                }
                                .foregroundStyle(Color.diffDel)
                            case .reviewRequired:
                                HStack(spacing: 4) {
                                    Image(systemName: "circle.dotted").font(.system(size: 11))
                                    Text("Review required")
                                }
                                .foregroundStyle(.secondary)
                            }
                        }
                        if let checkState = summary.checkState {
                            Text("·").foregroundStyle(.tertiary)
                            HStack(spacing: 4) {
                                CheckStateIcon(state: checkState).font(.system(size: 10, weight: .bold))
                                Text(
                                    checkState == .success
                                        ? "Checks passing"
                                        : checkState.isFailing ? "Checks failing" : "Checks running"
                                )
                            }
                            .foregroundStyle(
                                checkState == .success ? Color.diffAdd : checkState.isFailing ? Color.diffDel : Color.warning
                            )
                        }
                        if let openThreads = summary.openThreadCount, openThreads > 0 {
                            Text("·").foregroundStyle(.tertiary)
                            HStack(spacing: 4) {
                                Image(systemName: "text.bubble").font(.system(size: 11))
                                Text("\(openThreads) open \(openThreads == 1 ? "comment" : "comments")")
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 6)

                    if let labels = summary.labels, !labels.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(labels, id: \.name) { label in
                                let tint = labelSwatchColor(label.color) ?? Color.secondary
                                HStack(spacing: 5) {
                                    Circle().fill(tint).frame(width: 7, height: 7)
                                    Text(label.name)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.primary.opacity(0.85))
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(tint.opacity(0.12), in: Capsule())
                            }
                        }
                        .padding(.top, 10)
                    }
                } else {
                    HStack(alignment: .center, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("\(detail.commitCount) \(detail.commitCount == 1 ? "commit" : "commits")")
                            Text("·").foregroundStyle(.tertiary)
                            Text("\(detail.changedFiles) \(detail.changedFiles == 1 ? "file" : "files")")
                            DiffStat(additions: detail.additions, deletions: detail.deletions)
                            Text("·").foregroundStyle(.tertiary)
                            Ago(summary.updatedAt, phrase: true) { Text("updated \($0)") }
                        }
                        .foregroundStyle(.secondary)
                        if !detail.reactions.isEmpty || (detail.viewerCanReact && !model.isSession) {
                            Text("·").foregroundStyle(.tertiary)
                            ReactionsBar(
                                reactions: detail.reactions,
                                canReact: detail.viewerCanReact && !model.isSession,
                                compact: true,
                                onToggle: { content, reacted in
                                    model.setReaction(subjectID: detail.summary.id, content: content, reacted)
                                }
                            )
                        }
                    }
                    .padding(.top, 6)
                }

                if detail.isPartial {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            SyncSpinner(active: true, delay: .milliseconds(150), immediate: model.reloadAsked)
                            Text("Loading description and changes…")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.primary.opacity(0.05))
                                .frame(maxWidth: 460, minHeight: 12, maxHeight: 12)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.primary.opacity(0.04))
                                .frame(maxWidth: 620, minHeight: 12, maxHeight: 12)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.primary.opacity(0.03))
                                .frame(maxWidth: 340, minHeight: 12, maxHeight: 12)
                        }
                    }
                    .padding(.top, 36)
                } else {
                OverviewColumns {
                    Group {
                        if detail.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("No description provided.").foregroundStyle(.tertiary)
                        } else {
                            MarkdownView(source: detail.body, size: 14)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    let reviewBots = detail.reviewBots
                    let otherBots = detail.bots.filter { !reviewingBots.contains($0.name) }
                    let canEditReviewers = detail.summary.state == .open && !model.isSession
                    let commentsByReviewer = reviewerComments(
                        reviewers: detail.reviewers, activity: detail.activity, threads: detail.threads)
                    VStack(alignment: .leading, spacing: OverviewColumns.rowGap) {
                        if let stack = detail.stack {
                            SectionBox(title: "Stack") {
                                StackCard(
                                    stack: stack,
                                    currentNumber: summary.ref.number,
                                    owner: summary.ref.owner,
                                    repo: summary.ref.repo
                                ) { ref in
                                    app.open(ref)
                                }
                            }
                        }
                        if !detail.reviewers.isEmpty || !reviewBots.isEmpty || canEditReviewers {
                            SectionBox(title: "Reviewers") {
                                FlowRow(spacing: 8) {
                                    ForEach(detail.reviewers, id: \.reviewer.login) { entry in
                                        let approvalIsGreen = reviewerApprovalIsGreen(
                                            entry,
                                            headOid: detail.headOid,
                                            reviewDecision: detail.summary.reviewDecision,
                                            rules: app.reviewReadyRules
                                        )
                                        let staleApproval = entry.state == .approved && !approvalIsGreen
                                        let commentSummary = commentsByReviewer[entry.reviewer.login.lowercased()]
                                        OverviewReviewerPill(
                                            model: model,
                                            entry: entry,
                                            approvalIsGreen: approvalIsGreen,
                                            staleApproval: staleApproval,
                                            canEditReviewers: canEditReviewers,
                                            comments: commentSummary
                                        )
                                    }
                                    ForEach(reviewBots, id: \.id) { bot in
                                        let status = botReviewStatus(
                                            bot,
                                            headOid: detail.headOid,
                                            reviewDecision: detail.summary.reviewDecision,
                                            rule: app.botReviewReadyRule
                                        )
                                        let stale = bot.status == .success && status != .success
                                        let text = reviewText(bot.text)
                                        let pill = HStack(spacing: 6) {
                                            BotFace(bot: bot, size: 18)
                                            Text(bot.name).fontWeight(.medium)
                                            if !(status == .neutral && text.hasPrefix("👍")) {
                                                BotStatusIcon(status: status).font(.system(size: 10, weight: .bold))
                                            }
                                            Text(text)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .padding(.leading, 4)
                                        .padding(.trailing, 10)
                                        .frame(height: 26)
                                        .overlay { Capsule().strokeBorder(Color(nsColor: .separatorColor)) }
                                        .contentShape(Capsule())

                                        if let url = bot.url {
                                            Button { openURL(url) } label: { pill }
                                                .buttonStyle(.plain)
                                                .help(
                                                    stale
                                                        ? "Reviewed an earlier commit — open on GitHub"
                                                        : "Open the review on GitHub"
                                                )
                                                .handCursor()
                                        } else {
                                            pill.help(stale ? "Reviewed an earlier commit" : "")
                                        }
                                    }
                                    if canEditReviewers {
                                        let empty = detail.reviewers.isEmpty && reviewBots.isEmpty
                                        Button {
                                            addingReviewer = true
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: "plus").font(.system(size: 10.5, weight: .semibold))
                                                if empty { Text("Add reviewer") }
                                            }
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, empty ? 10 : 8)
                                            .frame(minWidth: 26, minHeight: 26)
                                            .overlay {
                                                Capsule().strokeBorder(
                                                    Color(nsColor: .separatorColor),
                                                    style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                                            }
                                            .contentShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .help("Add reviewer")
                                        .handCursor()
                                        .popover(isPresented: $addingReviewer, arrowEdge: .bottom) {
                                            AddReviewerPicker(model: model, detail: detail) {
                                                addingReviewer = false
                                            }
                                            .padding(.top, 10)
                                            .padding(.bottom, 6)
                                            .frame(width: 340, height: 380)
                                        }
                                    }
                                }
                            }
                        }

                        if !detail.checks.isEmpty {
                            SectionBox(title: "Checks") {
                                ChecksList(detail: detail)
                            }
                        }

                        if !otherBots.isEmpty {
                            SectionBox(title: "Connections") {
                                BotList(bots: otherBots)
                            }
                        }
                    }
                    SectionBox(title: "Timeline") {
                        VStack(alignment: .leading, spacing: 0) {
                            let items = Array(detail.activity.enumerated())
                            ForEach(items, id: \.element.id) { index, entry in
                                ActivityRow(
                                    model: model,
                                    entry: entry,
                                    isFirst: index == 0,
                                    isLast: index == items.count - 1,
                                    onOpenThread: { model.openThread(path: $0.path, id: $0.threadID) },
                                    onOpenComments: { model.openComments(for: $0) },
                                    onOpenCommits: { model.openCommits($0) },
                                    onReact: model.isSession
                                        ? nil
                                        : { subjectID, content, reacted in
                                            model.setReaction(subjectID: subjectID, content: content, reacted)
                                        })
                            }
                            PullCommentBox(model: model)
                                .padding(.leading, detail.activity.isEmpty ? 0 : 24)
                                .padding(.top, 10)
                        }
                    }
                }
                .padding(.top, 36)
                }
            }
            .font(.system(size: 13))
            .padding(32)
            .padding(.bottom, max(0, viewportHeight / 2 - 32))
            .frame(maxWidth: contentWidth + 64, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { viewportHeight = $0 }
        .onChange(of: summary.id) { _, _ in model.editingTitle = false }
        .onChange(of: model.editingTitle) { _, editing in
            if editing {
                titleDraft = summary.title
                DispatchQueue.main.async { titleFocused = true }
            }
        }
        .background(Color(nsColor: Theme.background))
    }

    private func beginTitleEdit(_ current: String) {
        titleDraft = current
        model.editingTitle = true
    }

    private func submitTitle() {
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        model.editingTitle = false
        guard !trimmed.isEmpty else { return }
        Task { await model.rename(trimmed) }
    }

    /// The widest the page gets: the header spans the description and, when there is one, the side column.
    private var contentWidth: CGFloat {
        let hasSide =
            detail.stack != nil || !detail.reviewers.isEmpty || !detail.checks.isEmpty || !detail.bots.isEmpty
            || (detail.summary.state == .open && !model.isSession)
        let main = OverviewColumns.mainWidth.upperBound
        return hasSide ? main + OverviewColumns.gap + OverviewColumns.sideWidth : main
    }

    private func branch(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 11.5, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            .textSelection(.enabled)
    }

    private func reviewerLabel(_ state: ReviewState?) -> String {
        switch state {
        case .approved: "Approved"
        case .changesRequested: "Changes requested"
        case .commented: "Commented"
        case .dismissed: "Dismissed"
        case .pending: "Pending"
        case nil: "Review requested"
        }
    }

    private func reviewerColor(_ state: ReviewState?, isGreen: Bool = true) -> Color {
        switch state {
        case .approved: isGreen ? .diffAdd : .secondary
        case .changesRequested: .diffDel
        default: .secondary
        }
    }

}

private struct OverviewReviewerPill: View {
    let model: PullModel
    let entry: ReviewerState
    let approvalIsGreen: Bool
    let staleApproval: Bool
    let canEditReviewers: Bool
    let comments: ReviewerCommentSummary?
    @State private var showComments = false

    private var label: String {
        switch entry.state {
        case .approved: "Approved"
        case .changesRequested: "Changes requested"
        case .commented: "Commented"
        case .dismissed: "Dismissed"
        case .pending: "Pending"
        case nil: "Review requested"
        }
    }

    private var color: Color {
        switch entry.state {
        case .approved: approvalIsGreen ? .diffAdd : .secondary
        case .changesRequested: .diffDel
        default: .secondary
        }
    }

    private var hasComments: Bool { comments?.hasComments == true }
    private var openCount: Int { comments?.openThreads.count ?? 0 }

    private var helpText: String {
        var parts: [String] = []
        if staleApproval { parts.append("Approved an earlier commit") }
        if openCount > 0 { parts.append("\(openCount) open \(openCount == 1 ? "comment" : "comments")") }
        if let note = comments?.approvalNote { parts.append("“\(note.text)”") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let pill = HStack(spacing: 6) {
            Avatar(actor: entry.reviewer, size: 18)
            Text(entry.reviewer.login).fontWeight(.medium)
            Text(label).foregroundStyle(color)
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
        .padding(.leading, 4)
        .padding(.trailing, 10)
        .frame(height: 26)
        .overlay { Capsule().strokeBorder(Color(nsColor: .separatorColor)) }
        .contentShape(Capsule())
        .help(helpText)
        .contextMenu {
            if canEditReviewers {
                ReviewerContextMenu(model: model, entry: entry)
            }
        }

        if let comments, comments.hasComments {
            Button {
                showComments.toggle()
            } label: {
                pill
            }
            .buttonStyle(.plain)
            .handCursor()
            .popover(isPresented: $showComments, arrowEdge: .bottom) {
                let summary = MergeCommentsSummary(
                    approvalNotes: comments.approvalNote.map { [$0] } ?? [],
                    openThreads: comments.openThreads
                )
                MergeCommentsCallout(
                    comments: summary,
                    titleOverride: "\(entry.reviewer.login)'s comments"
                ) { thread in
                    showComments = false
                    model.openThread(path: thread.path, id: thread.id)
                } onOpenAll: {
                    showComments = false
                    model.showTab(.comments)
                }
                .padding(12)
                .frame(width: 340)
            }
        } else {
            pill
        }
    }
}

/// A post, push or force push on the vertical timeline rail. Compact events sit lightly beside the rail;
/// open comments and reviews with content render as cards.
struct ActivityRow: View {
    let model: PullModel
    let entry: ActivityEntry
    let isFirst: Bool
    let isLast: Bool
    let onOpenThread: (InlineComment) -> Void
    let onOpenComments: ([InlineComment]) -> Void
    let onOpenCommits: ([String]) -> Void
    var onReact: ((String, ReactionContent, Bool) -> Void)? = nil
    @State private var expanded: Bool
    private var deleting: Bool { model.isDeletingComment(entry.id) }
    private var open: Bool { expanded && !deleting }
    @State private var showBoilerplate = false
    @State private var hovered = false
    @State private var editingEntry = false
    @State private var replyingEntry = false
    @State private var editingInlineID: String?
    @State private var replyingInlineID: String?
    @State private var hoveredInlineID: String?
    @Environment(\.openPull) private var openPull
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let disclosureAnimation = Animation.snappy(duration: 0.24, extraBounce: 0)

    private func toggleOpen() {
        withAnimation(reduceMotion ? nil : Self.disclosureAnimation) {
            expanded.toggle()
        }
    }

    private func toggleBoilerplate() {
        withAnimation(reduceMotion ? nil : Self.disclosureAnimation) {
            showBoilerplate.toggle()
        }
    }

    init(
        model: PullModel,
        entry: ActivityEntry, isFirst: Bool, isLast: Bool,
        onOpenThread: @escaping (InlineComment) -> Void,
        onOpenComments: @escaping ([InlineComment]) -> Void,
        onOpenCommits: @escaping ([String]) -> Void,
        onReact: ((String, ReactionContent, Bool) -> Void)? = nil
    ) {
        self.model = model
        self.entry = entry
        self.isFirst = isFirst
        self.isLast = isLast
        self.onOpenThread = onOpenThread
        self.onOpenComments = onOpenComments
        self.onOpenCommits = onOpenCommits
        self.onReact = onReact
        _expanded = State(initialValue: !entry.collapsedByDefault)
    }

    private var editableCommentKind: CommentKind? {
        guard entry.viewerCanUpdate, !entry.isSending else { return nil }
        switch entry.kind {
        case .comment: return .issueComment
        case .review where hasBody: return .review
        default: return nil
        }
    }

    private var canQuoteReplyEntry: Bool {
        guard !model.isSession, !entry.isSending else { return false }
        switch entry.kind {
        case .comment: return true
        case .review where hasBody: return true
        default: return false
        }
    }

    private var entryReplyDraftKey: String { "quote-reply:\(entry.id)" }

    private func startReplyEntry() {
        expanded = true
        if (model.drafts[entryReplyDraftKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.drafts[entryReplyDraftKey] = quoteReplyPrefix(for: entry.body)
        }
        replyingEntry = true
    }

    private func editEntry() {
        expanded = true
        editingEntry = true
    }

    private var hasBody: Bool { !entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var commits: [PushedCommit] {
        if case .push(let commits) = entry.kind { commits } else { [] }
    }

    private var inline: [InlineComment] {
        if case .review(_, _, let inline) = entry.kind { inline } else { [] }
    }

    private var reviewInlineCount: Int {
        if case .review(_, let count, _) = entry.kind { count } else { 0 }
    }

    private var reviewState: ReviewState? {
        if case .review(let state, _, _) = entry.kind { state } else { nil }
    }

    private var authorLogin: String { entry.author?.login ?? "ghost" }
    private var authorDisplayName: String {
        entry.author.flatMap { botDisplayName($0.login) ?? $0.login } ?? "ghost"
    }

    private var cardCapable: Bool { hasBody || !inline.isEmpty || replyingEntry }
    private var expandable: Bool { !deleting && (cardCapable || !commits.isEmpty) }
    private var isCard: Bool { open && cardCapable }
    private var hidesBodyAsBoilerplate: Bool { entry.isAutomated && hasBody && !inline.isEmpty }

    private var isReplyOnly: Bool {
        reviewState == .commented && !hasBody && !inline.isEmpty && inline.allSatisfy { $0.replyTo != nil }
    }

    private var verb: String {
        switch entry.kind {
        case .opened(let draft): draft ? "opened this draft pull request" : "opened this pull request"
        case .comment: "commented"
        case .review(let state, _, _):
            switch state {
            case .approved: "approved"
            case .changesRequested: "requested changes"
            case .commented: isReplyOnly ? "replied" : "reviewed"
            case .dismissed: "review dismissed"
            case .pending: "pending"
            }
        case .push(let commits): "pushed \(commits.count) \(commits.count == 1 ? "commit" : "commits")"
        case .forcePush: "force-pushed"
        case .readyForReview: "marked as ready for review"
        case .convertedToDraft: "converted to draft"
        case .reviewRequested: "requested review from"
        case .reviewRequestRemoved: "removed review request for"
        case .reviewDismissed(let author):
            if let author { "dismissed \(author)'s review" } else { "dismissed a review" }
        case .merged(let commit, _): commit != nil ? "merged commit" : "merged"
        case .closed: "closed this pull request"
        case .reopened: "reopened this pull request"
        case .renamed: "changed the title to"
        case .baseRefChanged: "changed base branch"
        case .headRefDeleted: "deleted branch"
        case .headRefRestored: "restored the branch"
        case .autoMerge(let enabled): enabled ? "enabled auto-merge" : "disabled auto-merge"
        case .mergeQueue(let added): added ? "added to the merge queue" : "removed from the merge queue"
        case .crossReferenced: "referenced this in"
        case .labeled(_, _, let added): added ? "added label" : "removed label"
        case .assigned(_, let added): added ? "assigned" : "unassigned"
        }
    }

    private var reviewCommentSuffix: String? {
        guard reviewInlineCount > 0 else { return nil }
        return "with \(reviewInlineCount) \(reviewInlineCount == 1 ? "comment" : "comments")"
    }

    private var verbColor: Color {
        switch entry.kind {
        case .review(.approved, _, _): .diffAdd
        case .review(.changesRequested, _, _): .diffDel
        case .merged: .merged
        case .closed: .diffDel
        default: .secondary
        }
    }

    private var isEmphasizedVerb: Bool {
        switch entry.kind {
        case .review(.approved, _, _), .review(.changesRequested, _, _), .merged, .closed: true
        default: false
        }
    }

    private var headerFill: Color {
        switch reviewState {
        case .approved: Color.diffAdd.opacity(0.08)
        case .changesRequested: Color.diffDel.opacity(0.08)
        default: Color.panel
        }
    }

    private var collapsedText: String {
        if open { return "" }
        if hasBody && !hidesBodyAsBoilerplate { return Markdown.excerpt(entry.body) }
        if commits.count == 1 { return commits[0].headline }
        return ""
    }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            railNode.frame(width: 20, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    headerRow
                        .background(
                            isCard
                                ? headerFill
                                : ((expandable && hovered) ? Color.primary.opacity(0.05) : .clear)
                        )
                    if isCard {
                        cardBody
                            .transition(.opacity.combined(with: .offset(y: -4)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isCard ? Color(nsColor: .controlBackgroundColor) : .clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(isCard ? Color(nsColor: .separatorColor) : .clear)
                }

                if open && !commits.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        if commits.count == 1, let commit = commits.first {
                            CommitRow(commit: commit, actionTitle: "View Changes") {
                                onOpenCommits([commit.oid])
                            }
                        } else {
                            HStack(spacing: 8) {
                                Text("\(commits.count) commits")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 8)
                                drawerActionButton(
                                    "View Changes",
                                    help: "Show the changes of these \(commits.count) commits"
                                ) {
                                    onOpenCommits(commits.map(\.oid))
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            Divider()
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(commits, id: \.oid) { commit in
                                    CommitRow(commit: commit) { onOpenCommits([commit.oid]) }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .background(Color.panel.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7))
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.bottom, isLast ? 0 : (isCard ? 10 : 2))
        .animation(reduceMotion ? nil : Self.disclosureAnimation, value: deleting)
        .background(alignment: .topLeading) {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(isFirst ? .clear : Color.primary.opacity(0.12))
                    .frame(width: 1, height: 16)
                Rectangle()
                    .fill(isLast ? .clear : Color.primary.opacity(0.12))
                    .frame(width: 1)
            }
            .frame(width: 20)
        }
    }

    @ViewBuilder private var railNode: some View {
        Group {
            switch entry.kind {
            case .opened(let draft):
                GitIcon(draft ? .pullDraft : .pullOpen, size: 12)
                    .foregroundStyle(draft ? Color.secondary : Color.diffAdd)
            case .convertedToDraft:
                GitIcon(.pullDraft, size: 12)
                    .foregroundStyle(Color.secondary)
            case .merged:
                GitIcon(.pullMerged, size: 12)
                    .foregroundStyle(Color.merged)
            case .closed:
                GitIcon(.pullClosed, size: 12)
                    .foregroundStyle(Color.diffDel)
            case .reopened:
                GitIcon(.pullOpen, size: 12)
                    .foregroundStyle(Color.diffAdd)
            case .baseRefChanged:
                GitIcon(.branch, size: 12)
                    .foregroundStyle(Color.secondary)
            default:
                let (symbol, color): (String, Color) = switch entry.kind {
                case .push: ("arrow.up", .secondary)
                case .forcePush: ("arrow.triangle.2.circlepath", .secondary)
                case .comment: ("bubble.left", .secondary)
                case .review(.approved, _, _): ("checkmark", .diffAdd)
                case .review(.changesRequested, _, _): ("xmark", .diffDel)
                case .review(.commented, _, _) where isReplyOnly: ("arrowshape.turn.up.left", .secondary)
                case .review(.commented, _, _): ("list.bullet.clipboard", .secondary)
                case .review(.dismissed, _, _): ("minus", .secondary)
                case .review(.pending, _, _): ("clock", .secondary)
                case .readyForReview: ("eye", .diffAdd)
                case .reviewRequested: ("eye", .secondary)
                case .reviewRequestRemoved: ("eye.slash", .secondary)
                case .reviewDismissed: ("minus", .secondary)
                case .renamed: ("pencil", .secondary)
                case .headRefDeleted: ("trash", .secondary)
                case .headRefRestored: ("arrow.uturn.backward", .secondary)
                case .autoMerge(let enabled): (enabled ? "bolt" : "bolt.slash", .secondary)
                case .mergeQueue: ("list.number", .secondary)
                case .crossReferenced: ("arrow.turn.up.right", .secondary)
                case .labeled: ("tag", .secondary)
                case .assigned: ("person", .secondary)
                case .opened, .convertedToDraft, .merged, .closed, .reopened, .baseRefChanged: ("circle", .secondary)
                }
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(color)
            }
        }
        .frame(width: 20, height: 20)
        .background(Color(nsColor: Theme.background), in: Circle())
    }

    private func drawerActionButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color(nsColor: .separatorColor))
            }
        }
        .buttonStyle(.plain)
        .handCursor()
        .help(help)
    }

    private var trailingMeta: some View {
        HStack(spacing: 6) {
            if entry.isSending {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Posting…")
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                Ago(entry.date, phrase: true)
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: 10)
                .opacity(expandable ? 1 : 0)
        }
        .padding(.trailing, 10)
        .frame(height: 32)
        .contentShape(Rectangle())
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            if expandable {
                Button(action: toggleOpen) { header.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
            } else {
                header
            }
            if !editingEntry && !entry.isSending {
                // Keep the action slots in place while the body collapses for deletion.
                let pickerInBody = expanded && cardCapable && !entry.reactions.isEmpty
                CommentActions(
                    model: model, id: entry.id, visible: hovered,
                    onReply: canQuoteReplyEntry ? startReplyEntry : nil,
                    onEdit: editableCommentKind != nil ? editEntry : nil,
                    deleteKind: entry.kind == .comment && entry.viewerCanDelete ? .issueComment : nil,
                    pickerReactions: entry.viewerCanReact && !pickerInBody ? entry.reactions : nil)
                .padding(.trailing, 6)
            }
            if expandable {
                Button(action: toggleOpen) { trailingMeta }
                    .buttonStyle(.plain)
            } else {
                trailingMeta
            }
        }
        .onHover { hovered = $0 }
    }

    @ViewBuilder private var cardBody: some View {
        if hasBody || editingEntry {
            Divider()
            if hidesBodyAsBoilerplate && !editingEntry {
                boilerplateSection
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if editingEntry, let kind = editableCommentKind {
                        CommentEditBox(
                            model: model,
                            initialBody: entry.body,
                            onSave: { body in await model.updateComment(id: entry.id, kind: kind, body: body) },
                            onCancel: { editingEntry = false }
                        )
                    } else {
                        MarkdownView(source: entry.body)
                            .opacity(entry.isSending ? 0.72 : 1)
                    }
                    if !entry.reactions.isEmpty {
                        ReactionsBar(
                            reactions: entry.reactions,
                            canReact: entry.viewerCanReact && !entry.isSending,
                            onToggle: onReact.map { react in { content, reacted in react(entry.id, content, reacted) } })
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }
        } else if !entry.reactions.isEmpty {
            Divider()
            ReactionsBar(
                reactions: entry.reactions,
                canReact: entry.viewerCanReact && !entry.isSending,
                onToggle: onReact.map { react in { content, reacted in react(entry.id, content, reacted) } })
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        if !inline.isEmpty {
            Divider()
            HStack(spacing: 8) {
                Text("\(inline.count) inline \(inline.count == 1 ? "comment" : "comments")")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                drawerActionButton("Open in Reviews", help: "Open comments in the Reviews tab") {
                    onOpenComments(inline)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.panel.opacity(0.4))
            ForEach(inline, id: \.comment.id) { item in
                Divider()
                inlineComment(item)
            }
        }
        if replyingEntry {
            Divider()
            CommentReplyBox(
                model: model,
                draftKey: entryReplyDraftKey,
                placeholder: "Reply to \(authorDisplayName)…",
                onSubmit: { body in
                    replyingEntry = false
                    Task {
                        let ok = await model.postComment(body)
                        if !ok {
                            if (model.drafts[entryReplyDraftKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                model.drafts[entryReplyDraftKey] = body
                            }
                            replyingEntry = true
                        }
                    }
                },
                onCancel: { replyingEntry = false }
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(Color.panel.opacity(0.4))
        }
    }

    private var boilerplateSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggleBoilerplate) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showBoilerplate ? 90 : 0))
                    Text(showBoilerplate ? "Hide bot summary" : "Show bot summary")
                        .font(.system(size: 11.5))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showBoilerplate {
                Divider()
                MarkdownView(source: entry.body)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
    }

    private func monoPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }

    private func labelSwatch(_ hex: String?) -> Color? {
        guard let hex, hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    private var header: some View {
        let summary = collapsedText
        return HStack(spacing: 6) {
            Avatar(actor: entry.author, size: 16, invertsInDark: authorLogin == codexLogin)
            Text(authorDisplayName).fontWeight(.medium).fixedSize()
            if entry.isAutomated && reviewState == nil && botDisplayName(authorLogin) == nil {
                Badge(text: "Bot").fixedSize()
            }
            if let suffix = reviewCommentSuffix {
                (Text(verb)
                    .fontWeight(isEmphasizedVerb ? .medium : .regular)
                    .foregroundStyle(verbColor)
                    + Text(" \(suffix)").foregroundStyle(.secondary))
                    .fixedSize()
            } else {
                Text(verb)
                    .fontWeight(isEmphasizedVerb ? .medium : .regular)
                    .foregroundStyle(verbColor)
                    .fixedSize()
            }
            switch entry.kind {
            case .forcePush(let before, let after):
                monoPill("\(before ?? "?") → \(after ?? "?")")
            case .reviewRequested(let reviewer), .reviewRequestRemoved(let reviewer):
                Text(reviewer).fontWeight(.medium).fixedSize()
            case .assigned(let assignee, _):
                Text(assignee).fontWeight(.medium).fixedSize()
            case .merged(let commit, let target):
                if let commit { monoPill(commit) }
                if let target {
                    Text("into").foregroundStyle(.secondary).fixedSize()
                    monoPill(target)
                }
            case .renamed(let from, let to):
                Text("\"\(to)\"")
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .help("\"\(from)\" → \"\(to)\"")
            case .baseRefChanged(let from, let to):
                monoPill("\(from) → \(to)")
            case .headRefDeleted(let branch):
                monoPill(branch)
            case .crossReferenced(let number, let title, let repo, let url):
                let refLabel = repo.map { "\($0)#\(number)" } ?? "#\(number)"
                if let pullRef = url.flatMap(PullRef.init(pullURL:)), let openPull {
                    Button {
                        openPull(pullRef)
                    } label: {
                        Text(refLabel)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .handCursor()
                    .help(title)
                } else if let url {
                    Link(destination: url) {
                        Text(refLabel)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                    }
                    .fixedSize()
                    .help(title)
                } else {
                    monoPill(refLabel)
                }
                Text(title).foregroundStyle(.tertiary).lineLimit(1)
            case .labeled(let name, let color, _):
                HStack(spacing: 4) {
                    if let swatch = labelSwatch(color) {
                        Circle().fill(swatch).frame(width: 6, height: 6)
                    }
                    Text(name).font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .fixedSize()
            default:
                EmptyView()
            }
            if !summary.isEmpty {
                Text("·").foregroundStyle(.quaternary)
                Text(summary).foregroundStyle(.tertiary).lineLimit(1)
            }
            if !isCard && !deleting && !entry.reactions.isEmpty {
                ReactionsBar(
                    reactions: entry.reactions,
                    canReact: entry.viewerCanReact && !entry.isSending,
                    showAddButton: false,
                    compact: true,
                    onToggle: onReact.map { react in { content, reacted in react(entry.id, content, reacted) } })
            }
            Spacer(minLength: 8)
            if let reason = entry.hiddenReason {
                Badge(text: reason.isEmpty ? "Hidden" : "Hidden as \(reason)")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: 32)
    }

    private func splitPath(_ path: String) -> (dir: String, file: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        let after = path.index(after: slash)
        return (String(path[..<after]), String(path[after...]))
    }

    private func inlineComment(_ item: InlineComment) -> some View {
        let parts = splitPath(item.path)
        let deleting = model.isDeletingComment(item.comment.id)
        let isEditing = editingInlineID == item.comment.id
        let isReplying = replyingInlineID == item.comment.id
        let isHovered = hoveredInlineID == item.comment.id
        let thread = model.detail?.threads.first { $0.id == item.threadID }
        let canReply = !model.isSession && !item.comment.isSending && (thread?.viewerCanReply ?? false)
        let sendingReplies = thread?.comments.filter(\.isSending) ?? []
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { onOpenThread(item) } label: {
                    HStack(spacing: 6) {
                        HStack(spacing: 0) {
                            if !parts.dir.isEmpty {
                                Text(parts.dir)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            Text(parts.file + (item.line.map { ":\($0)" } ?? ""))
                                .fontWeight(.medium)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        if let replyTo = item.replyTo {
                            Text("replying to \(botDisplayName(replyTo) ?? replyTo)")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .fixedSize()
                        }
                        Spacer(minLength: 8)
                        if item.isResolved {
                            Label {
                                Text("Resolved").foregroundStyle(.tertiary)
                            } icon: {
                                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Color.diffAdd)
                            }
                            .labelStyle(.titleAndIcon)
                            .font(.system(size: 11))
                            .fixedSize()
                        }
                        if item.isOutdated { Badge(text: "Outdated").fixedSize() }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(item.path)")
                .disabled(deleting)
                if !isEditing || deleting {
                    CommentActions(
                        model: model,
                        comment: item.comment,
                        visible: isHovered,
                        onReply: canReply ? { replyingInlineID = item.comment.id } : nil
                    ) {
                        editingInlineID = item.comment.id
                    }
                }
            }
            if isEditing && !deleting {
                CommentEditBox(
                    model: model,
                    initialBody: item.comment.body,
                    onSave: { body in await model.updateComment(id: item.comment.id, kind: .reviewComment, body: body) },
                    onCancel: { editingInlineID = nil }
                )
            } else if !deleting {
                MarkdownView(source: item.comment.body)
            }
            if !deleting && !item.comment.reactions.isEmpty {
                ReactionsBar(
                    reactions: item.comment.reactions,
                    canReact: item.comment.viewerCanReact && !item.comment.isSending,
                    onToggle: onReact.map { react in { content, reacted in react(item.comment.id, content, reacted) } })
                    .padding(.top, 2)
            }
            if !deleting && !sendingReplies.isEmpty {
                ForEach(sendingReplies) { reply in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Avatar(actor: reply.author, size: 16)
                            Text(reply.author?.login ?? "You").fontWeight(.medium)
                            ProgressView().controlSize(.mini)
                            Text("Posting…").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                        MarkdownView(source: reply.body)
                            .opacity(0.72)
                    }
                    .padding(.top, 6)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 2)
                    }
                }
            }
            if isReplying, !deleting, let thread {
                let draftKey = "reply:\(thread.id)"
                Composer(
                    model: model,
                    draftKey: draftKey,
                    placeholder: "Reply…",
                    busyID: draftKey,
                    onSubmit: { publish in
                        replyingInlineID = nil
                        Task { await model.reply(to: thread, publish: publish) }
                    },
                    onCancel: { replyingInlineID = nil }
                )
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { over in
            if over {
                hoveredInlineID = item.comment.id
            } else if hoveredInlineID == item.comment.id {
                hoveredInlineID = nil
            }
        }
    }
}

/// A pushed commit, which opens its changes in the diff view.
private struct CommitRow: View {
    let commit: PushedCommit
    var actionTitle: String? = nil
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    Text(commit.shortOid).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                    Text(commit.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    if actionTitle == nil {
                        Ago(commit.date, phrase: true).foregroundStyle(.tertiary).fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show this commit's changes")
            if let actionTitle {
                Button(action: onOpen) {
                    HStack(spacing: 4) {
                        Text(actionTitle)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(Color(nsColor: .separatorColor))
                    }
                }
                .buttonStyle(.plain)
                .handCursor()
                .help("Show this commit's changes")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: actionTitle != nil ? 32 : 22)
    }
}

/// Lays children out left to right, wrapping onto new lines as needed.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    /// The gap between lines; `spacing` when nil.
    var lineSpacing: CGFloat?
    var verticalAlignment: VerticalAlignment = .top

    struct Cache {
        var width: CGFloat?
        var size: CGSize = .zero
        var placements: [(origin: CGPoint, size: CGSize)] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews, cache: &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let placements = arrange(width: bounds.width, subviews: subviews, cache: &cache).placements
        for (subview, placement) in zip(subviews, placements) {
            subview.place(
                at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                proposal: ProposedViewSize(width: placement.size.width, height: placement.size.height)
            )
        }
    }

    private func arrange(
        width: CGFloat,
        subviews: Subviews,
        cache: inout Cache
    ) -> (size: CGSize, placements: [(origin: CGPoint, size: CGSize)]) {
        if cache.width == width { return (cache.size, cache.placements) }
        var placements: [(origin: CGPoint, size: CGSize)] = []
        var lineItems: [(index: Int, height: CGFloat)] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        func alignLine() {
            guard verticalAlignment != .top else {
                lineItems.removeAll(keepingCapacity: true)
                return
            }
            for item in lineItems {
                let delta = lineHeight - item.height
                if delta > 0 {
                    if verticalAlignment == .center {
                        placements[item.index].origin.y += floor(delta / 2)
                    } else if verticalAlignment == .bottom {
                        placements[item.index].origin.y += delta
                    }
                }
            }
            lineItems.removeAll(keepingCapacity: true)
        }

        let itemProposal: ProposedViewSize =
            width > 0 && width.isFinite ? ProposedViewSize(width: width, height: nil) : .unspecified

        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(itemProposal)
            if x > 0, x + size.width > width {
                alignLine()
                x = 0
                y += lineHeight + (lineSpacing ?? spacing)
                lineHeight = 0
            }
            placements.append((CGPoint(x: x, y: y), size))
            lineItems.append((index, size.height))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        alignLine()
        let size = CGSize(width: widest, height: y + lineHeight)
        cache = Cache(width: width, size: size, placements: placements)
        return (size, placements)
    }
}
