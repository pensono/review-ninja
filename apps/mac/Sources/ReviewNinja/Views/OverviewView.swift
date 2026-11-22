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
        .padding(.top, 26)
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)) }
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

    /// Failing and running checks first: they are the ones that need attention.
    private var checks: [CheckItem] {
        let rank = { (state: CheckState?) in state?.isFailing == true ? 0 : state == .success ? 2 : 1 }
        return detail.checks.enumerated().sorted { a, b in
            (rank(a.element.state), a.offset) < (rank(b.element.state), b.offset)
        }.map(\.element)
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

                Card {
                    Group {
                        if detail.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("No description provided.").foregroundStyle(.tertiary)
                        } else {
                            MarkdownView(source: detail.body)
                        }
                    }
                    .padding(14)
                }
                .padding(.top, 20)

                if !detail.reviewers.isEmpty {
                    SectionBox(title: "Reviewers") {
                        FlowRow(spacing: 8) {
                            ForEach(detail.reviewers, id: \.reviewer.login) { entry in
                                HStack(spacing: 6) {
                                    Avatar(actor: entry.reviewer, size: 18)
                                    Text(entry.reviewer.login).fontWeight(.medium)
                                    Text(reviewerLabel(entry.state)).foregroundStyle(reviewerColor(entry.state))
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
                    let passing = detail.checks.filter { $0.state == .success }.count
                    SectionBox(title: "Checks", count: detail.checks.count) {
                        Card {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 6) {
                                    CheckStateIcon(state: summary.checkState).font(.system(size: 10, weight: .bold))
                                    Text("\(passing) of \(detail.checks.count) passing").foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                Divider()
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 0) {
                                        ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
                                            checkRow(check)
                                        }
                                    }
                                }
                                .frame(maxHeight: 200)
                            }
                        }
                    }
                }

                if !detail.bots.isEmpty {
                    SectionBox(title: "Automated") {
                        Card {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(detail.bots.enumerated()), id: \.element.id) { index, bot in
                                    if index > 0 { Divider() }
                                    botRow(bot)
                                }
                            }
                        }
                    }
                }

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
                        VStack(spacing: 10) {
                            ForEach(detail.activity) { entry in
                                Card {
                                    VStack(alignment: .leading, spacing: 0) {
                                        HStack(spacing: 6) {
                                            Avatar(actor: entry.author, size: 16)
                                            Text(entry.author?.login ?? "ghost").fontWeight(.medium)
                                            Text(verb(entry.reviewState)).foregroundStyle(.secondary)
                                            Text(timeAgoPhrase(entry.date)).foregroundStyle(.tertiary)
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 32)
                                        if !entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            Divider()
                                            MarkdownView(source: entry.body).padding(12)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .font(.system(size: 13))
            .padding(32)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: Theme.background))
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

    private func verb(_ state: ReviewState?) -> String {
        switch state {
        case .approved: "approved"
        case .changesRequested: "requested changes"
        case .commented: "reviewed"
        case .dismissed: "review dismissed"
        case .pending: "pending"
        case nil: "commented"
        }
    }

    @ViewBuilder
    private func checkRow(_ check: CheckItem) -> some View {
        let row = HStack(spacing: 8) {
            CheckStateIcon(state: check.state).font(.system(size: 10, weight: .bold)).frame(width: 12)
            Text(check.name).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .contentShape(Rectangle())
        if let url = check.url {
            Link(destination: url) { row }.buttonStyle(.plain)
        } else {
            row
        }
    }

    private func botRow(_ bot: BotSummary) -> some View {
        let status = HStack(spacing: 6) {
            Avatar(actor: Actor(login: bot.name, avatarURL: bot.avatarURL), size: 16)
            Text(bot.name).fontWeight(.medium)
            BotStatusIcon(status: bot.status).font(.system(size: 10, weight: .bold))
            Text(bot.text).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .fixedSize()
        let links = HStack(spacing: 12) {
            ForEach(bot.links, id: \.url) { link in
                Link(link.label, destination: link.url)
            }
            Text(timeAgoPhrase(bot.date)).foregroundStyle(.tertiary)
            if let url = bot.url {
                Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                    .foregroundStyle(.tertiary)
                    .help("Open the full comment on GitHub")
            }
        }
        .fixedSize()
        // Links move under the status when the row is too narrow for both.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                status
                Spacer(minLength: 0)
                links
            }
            VStack(alignment: .trailing, spacing: 4) {
                status.frame(maxWidth: .infinity, alignment: .leading)
                links
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func conversationRow(_ thread: ReviewThread) -> some View {
        Button {
            model.select(.file(thread.path), position: .thread(thread.id))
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

private struct BotStatusIcon: View {
    let status: BotStatus

    var body: some View {
        switch status {
        case .success: Image(systemName: "checkmark").foregroundStyle(Color.diffAdd)
        case .failure: Image(systemName: "xmark").foregroundStyle(Color.diffDel)
        case .warning: Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.warning)
        case .pending: Image(systemName: "circle.dotted").foregroundStyle(Color.warning)
        case .neutral: Image(systemName: "minus").foregroundStyle(.tertiary)
        }
    }
}

/// Lays children out left to right, wrapping onto new lines as needed.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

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
                y += lineHeight + spacing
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
