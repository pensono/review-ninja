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

/// The description with the pull request's status beside it when there's room for both, or under it when not,
/// then the discussion under them at the description's width. Takes those three views in that order.
private struct OverviewColumns: Layout {
    static let mainWidth: ClosedRange<CGFloat> = 600...880
    static let sideWidth: CGFloat = 300
    static let gap: CGFloat = 32
    static let rowGap: CGFloat = 26

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        func height(_ index: Int, _ width: CGFloat) -> CGFloat {
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        let sideHeight = height(1, Self.sideWidth)
        let wide = sideHeight > 0 && width >= Self.mainWidth.lowerBound + Self.gap + Self.sideWidth
        let mainWidth = min(wide ? width - Self.gap - Self.sideWidth : width, Self.mainWidth.upperBound)
        let main = CGRect(x: 0, y: 0, width: mainWidth, height: height(0, mainWidth))
        let side: CGRect
        var y: CGFloat
        if wide {
            side = CGRect(x: mainWidth + Self.gap, y: 0, width: Self.sideWidth, height: sideHeight)
            y = max(main.height, side.height)
        } else {
            let stackedHeight = height(1, mainWidth)
            let top = main.height + (stackedHeight > 0 ? Self.rowGap : 0)
            side = CGRect(x: 0, y: top, width: mainWidth, height: stackedHeight)
            y = side.maxY
        }
        let belowHeight = height(2, mainWidth)
        if belowHeight > 0 { y += Self.rowGap }
        let below = CGRect(x: 0, y: y, width: mainWidth, height: belowHeight)
        return ([main, side, below], CGSize(width: wide ? side.maxX : mainWidth, height: below.maxY))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? Self.mainWidth.upperBound + Self.gap + Self.sideWidth
        return arrange(width: width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews).frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// The pull request's description, status and discussion: what to read before the code.
struct OverviewView: View {
    let model: PullModel
    let detail: PullDetail
    @State private var showResolved = false

    private var stateLabel: String {
        switch detail.summary.state {
        case .merged: "Merged"
        case .closed: "Closed"
        case .open: detail.summary.isDraft ? "Draft" : "Open"
        }
    }

    var body: some View {
        let summary = detail.summary
        let open = detail.threads.filter { !$0.isResolved }
        let listed = showResolved ? detail.threads : open

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        PullStateIcon(state: summary.state, isDraft: summary.isDraft)
                        Text(stateLabel)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .overlay { Capsule().strokeBorder(Color(nsColor: .separatorColor)) }
                    Text("\(summary.ref.owner)/\(summary.ref.repo) #\(String(summary.ref.number))")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer()
                    if let url = summary.url {
                        Link(destination: url) { Label("Open on GitHub", systemImage: "arrow.up.right") }
                            .font(.system(size: 12))
                    }
                }

                Text(summary.title)
                    .font(.system(size: 22, weight: .semibold))
                    .textSelection(.enabled)
                    .padding(.top, 12)

                HStack(spacing: 6) {
                    Avatar(actor: summary.author, size: 16)
                    Text(summary.author?.login ?? "ghost").fontWeight(.medium)
                    Text("wants to merge").foregroundStyle(.secondary)
                    branch(detail.headLabel)
                    Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(.secondary)
                    branch(detail.baseRefName)
                }
                .padding(.top, 8)

                HStack(spacing: 6) {
                    Text("\(detail.commitCount) \(detail.commitCount == 1 ? "commit" : "commits")")
                    Text("·").foregroundStyle(.tertiary)
                    Text("\(detail.changedFiles) \(detail.changedFiles == 1 ? "file" : "files")")
                    DiffStat(additions: detail.additions, deletions: detail.deletions)
                    Text("·").foregroundStyle(.tertiary)
                    Text("updated \(timeAgoPhrase(summary.updatedAt))")
                }
                .foregroundStyle(.secondary)
                .padding(.top, 6)

                OverviewColumns {
                    Group {
                        if detail.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("No description provided.").foregroundStyle(.tertiary)
                        } else {
                            MarkdownView(source: detail.body, size: 14)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: OverviewColumns.rowGap) {
                        if !detail.reviewers.isEmpty {
                            SectionBox(title: "Reviewers") {
                                FlowRow(spacing: 8) {
                                    ForEach(detail.reviewers, id: \.reviewer.login) { entry in
                                        HStack(spacing: 6) {
                                            Avatar(actor: entry.reviewer, size: 18)
                                            Text(entry.reviewer.login).fontWeight(.medium)
                                            Text(reviewerLabel(entry.state))
                                                .foregroundStyle(reviewerColor(entry.state))
                                        }
                                        .padding(.leading, 4)
                                        .padding(.trailing, 10)
                                        .frame(height: 26)
                                        .overlay { Capsule().strokeBorder(Color(nsColor: .separatorColor)) }
                                    }
                                }
                            }
                        }

                        if !detail.checks.isEmpty {
                            SectionBox(title: "Checks") {
                                ChecksList(detail: detail)
                            }
                        }

                        if !detail.bots.isEmpty {
                            SectionBox(title: "Connections") {
                                BotList(bots: detail.bots)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: OverviewColumns.rowGap) {
                        if !detail.threads.isEmpty {
                            SectionBox(title: "Conversations", count: open.count) {
                                Card {
                                    VStack(alignment: .leading, spacing: 0) {
                                        ForEach(listed) { thread in
                                            conversationRow(thread)
                                            Divider()
                                        }
                                        if listed.isEmpty {
                                            Text("Every conversation is resolved.")
                                                .foregroundStyle(.tertiary)
                                                .padding(.horizontal, 12)
                                                .frame(height: 32)
                                            Divider()
                                        }
                                        let resolved = detail.threads.count - open.count
                                        if resolved > 0 {
                                            Button("\(showResolved ? "Hide" : "Show") \(resolved) resolved") {
                                                showResolved.toggle()
                                            }
                                            .buttonStyle(.plain)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 12)
                                            .frame(height: 28)
                                        }
                                    }
                                }
                            }
                        }

                        if !detail.activity.isEmpty {
                            SectionBox(title: "Activity", count: detail.activity.count) {
                                VStack(spacing: 8) {
                                    ForEach(detail.activity) { entry in
                                        ActivityRow(
                                            entry: entry,
                                            onOpenThread: { model.openThread(path: $0.path, id: $0.threadID) },
                                            onOpenCommits: { model.openCommits($0) })
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.top, 36)
            }
            .font(.system(size: 13))
            .padding(32)
            .frame(maxWidth: contentWidth + 64, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: Theme.background))
    }

    /// The widest the page gets: the header spans the description and, when there is one, the side column.
    private var contentWidth: CGFloat {
        let hasSide = !detail.reviewers.isEmpty || !detail.checks.isEmpty || !detail.bots.isEmpty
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

    private func reviewerColor(_ state: ReviewState?) -> Color {
        switch state {
        case .approved: .diffAdd
        case .changesRequested: .diffDel
        default: .secondary
        }
    }

    private func conversationRow(_ thread: ReviewThread) -> some View {
        Button {
            model.openThread(path: thread.path, id: thread.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if thread.isResolved {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.diffAdd)
                    }
                    Text(thread.path + (thread.line.map { ":\($0)" } ?? ""))
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.head)
                    if thread.isOutdated { Badge(text: "Outdated") }
                    if thread.comments.contains(where: \.isPending) { Badge(text: "Pending", color: .warning) }
                    Spacer()
                    if thread.comments.count > 1 {
                        Text("\(thread.comments.count) comments").font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.secondary)
                if let first = thread.comments.first {
                    (Text(first.author?.login ?? "ghost").fontWeight(.medium)
                        + Text(" " + Markdown.excerpt(first.body)).foregroundStyle(.secondary))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A post, push or force push; the header toggles whatever it has to show.
struct ActivityRow: View {
    let entry: ActivityEntry
    let onOpenThread: (InlineComment) -> Void
    let onOpenCommits: ([String]) -> Void
    @State private var open: Bool

    init(
        entry: ActivityEntry, onOpenThread: @escaping (InlineComment) -> Void,
        onOpenCommits: @escaping ([String]) -> Void
    ) {
        self.entry = entry
        self.onOpenThread = onOpenThread
        self.onOpenCommits = onOpenCommits
        _open = State(initialValue: !entry.collapsedByDefault)
    }

    private var hasBody: Bool { !entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var commits: [PushedCommit] {
        if case .push(let commits) = entry.kind { commits } else { [] }
    }

    private var inline: [InlineComment] {
        if case .review(_, _, let inline) = entry.kind { inline } else { [] }
    }

    private var expandable: Bool { hasBody || !commits.isEmpty || !inline.isEmpty }

    private var verb: String {
        switch entry.kind {
        case .comment: "commented"
        case .review(let state, _, _):
            switch state {
            case .approved: "approved"
            case .changesRequested: "requested changes"
            case .commented: "reviewed"
            case .dismissed: "review dismissed"
            case .pending: "pending"
            }
        case .push(let commits): "pushed \(commits.count) \(commits.count == 1 ? "commit" : "commits")"
        case .forcePush: "force-pushed"
        }
    }

    private var collapsedText: String {
        if open { return "" }
        if hasBody { return Markdown.excerpt(entry.body) }
        if commits.count == 1 { return commits[0].headline }
        return ""
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    if expandable {
                        Button { open.toggle() } label: { header.contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .accessibilityValue(open ? "Expanded" : "Collapsed")
                    } else {
                        header
                    }
                    if !commits.isEmpty {
                        Button("View Changes") { onOpenCommits(commits.map(\.oid)) }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 12)
                            .help("Show the changes of \(commits.count == 1 ? "this commit" : "these commits")")
                    }
                }
                if open && hasBody {
                    Divider()
                    MarkdownView(source: entry.body).padding(12)
                }
                if open && !inline.isEmpty {
                    ForEach(inline, id: \.comment.id) { item in
                        Divider()
                        inlineComment(item)
                    }
                }
                if open && !commits.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(commits, id: \.oid) { commit in
                            CommitRow(commit: commit) { onOpenCommits([commit.oid]) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(open ? 90 : 0))
                .opacity(expandable ? 1 : 0)
            Avatar(actor: entry.author, size: 16)
            Text(entry.author?.login ?? "ghost").fontWeight(.medium).fixedSize()
            Text(verb).foregroundStyle(.secondary).fixedSize()
            if case .forcePush(let before, let after) = entry.kind {
                Text("\(before ?? "?") → \(after ?? "?")")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Text(timeAgoPhrase(entry.date)).foregroundStyle(.tertiary).fixedSize()
            Text(collapsedText).foregroundStyle(.tertiary).lineLimit(1)
            Spacer(minLength: 0)
            if case .review(_, let count, _) = entry.kind, count > 0 {
                Text("\(count) inline \(count == 1 ? "comment" : "comments")").foregroundStyle(.tertiary).fixedSize()
            }
            if let reason = entry.hiddenReason {
                Badge(text: reason.isEmpty ? "Hidden" : "Hidden as \(reason)")
            }
            if entry.isAutomated { Badge(text: "Bot") }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }

    private func inlineComment(_ item: InlineComment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { onOpenThread(item) } label: {
                HStack(spacing: 8) {
                    Text(item.path + (item.line.map { ":\($0)" } ?? ""))
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.head)
                    if let replyTo = item.replyTo {
                        Text("replying to \(replyTo)").font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Open in the file")
            MarkdownView(source: item.comment.body)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

/// A pushed commit, which opens its changes; GitHub's page for it is a link at the end.
private struct CommitRow: View {
    let commit: PushedCommit
    let onOpen: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    Text(commit.shortOid).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                    Text(commit.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(timeAgoPhrase(commit.date)).foregroundStyle(.tertiary).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show this commit's changes")
            if let url = commit.url {
                Link(destination: url) {
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .opacity(hovered ? 1 : 0)
                .help("Open on GitHub")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 22)
        .onHover { hovered = $0 }
    }
}

/// Lays children out left to right, wrapping onto new lines as needed.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    /// The gap between lines; `spacing` when nil.
    var lineSpacing: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = arrange(width: bounds.width, subviews: subviews).positions
        for (subview, position) in zip(subviews, positions) {
            subview.place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + (lineSpacing ?? spacing)
                lineHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + lineHeight), positions)
    }
}
